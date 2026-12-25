import Foundation
import SwiftData

/// Pure logic and formatting for the Reader's End of Work screen (board 34, T-496).
enum ReaderEndOfWorkFacts {
    /// Heading: "The End" for completed works, "You're caught up" for WIPs.
    static func heading(isComplete: Bool, copyBehind: Bool = false) -> String {
        if isComplete { return "The End" }
        return copyBehind ? "End of this copy" : "You're caught up"
    }

    /// Reaching the end of the book finishes only a completed work. A work in progress stays
    /// Reading (caught up) until the reader moves it themselves.
    static func shouldAutoFinish(isComplete: Bool, isFinished: Bool) -> Bool {
        isComplete && !isFinished
    }

    /// What reaching the end of the publication does to the work. A completed work is finished
    /// (stamped like any progress change); a work in progress is left as it is, except that a
    /// never-seen chapter count is learned. Never touches the saved locator.
    /// An HTML copy finishes the work without the progress stamp: its place stays on this
    /// device, and a newer stamp would win over another device's EPUB place in sync.
    @MainActor
    static func applyPublicationEnd(
        to work: SavedWork, at date: Date = Date(), copy: ReaderCopy = .epub
    ) {
        guard shouldAutoFinish(isComplete: work.isComplete, isFinished: work.isFinished) else {
            if !work.isComplete, work.knownChapterCount == 0, work.postedChapterCount > 0 {
                work.knownChapterCount = work.postedChapterCount
            }
            return
        }
        work.isFinished = true
        // Full stamp: Continue Reading + lastModifiedAt for folder-sync dirty.
        if copy == .html { work.markModified(date) } else { work.markProgressModified(date) }
    }

    /// Formats logged reading time in minutes or hours and minutes: e.g. "1 h 20 min", "45 min".
    /// Nil when nothing was logged: the end card never invents a time.
    static func durationString(seconds: Double) -> String? {
        guard seconds > 0 else { return nil }
        let totalMinutes = seconds >= 60 ? Int((seconds / 60).rounded()) : 1
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return minutes > 0 ? "\(hours) h \(minutes) min" : "\(hours) h"
        }
        return "\(totalMinutes) min"
    }

    /// Subtitle under the title on the End of Work screen, or nil when there is nothing to say.
    /// Logged time and finished: "Read in 1 h 20 min over 3 evenings · moved to Finished"
    /// Logged time only: "Read in 1 h 20 min" (the board's "over N evenings" needs two days or more)
    /// Finished with no logged time: "Moved to Finished"
    static func subtitle(durationSeconds: Double, isFinished: Bool, readingDays: Int = 0) -> String? {
        let over = readingDays > 1 ? " over \(readingDays) evenings" : ""
        let read = durationString(seconds: durationSeconds).map { "Read in \($0)\(over)" }
        switch (read, isFinished) {
        case let (read?, true): return "\(read) · moved to Finished"
        case let (read?, false): return read
        case (nil, true): return "Moved to Finished"
        case (nil, false): return nil
        }
    }

    /// What the end card says about the reading, read once on arrival at the end (never while
    /// the card renders): logged time, and the reading days it spans ("over 3 evenings").
    struct ReadingLog: Equatable {
        var durationSeconds: Double = 0
        var readingDays = 0
    }

    static func readingLog(
        of workID: UUID, in context: ModelContext, now: Date = Date(), calendar: Calendar = .current
    ) -> ReadingLog {
        ReadingLog(
            durationSeconds: ReadingLogService.currentTotalDuration(of: workID, in: context, now: now),
            readingDays: readingDayCount(of: workID, in: context, now: now, calendar: calendar)
        )
    }

    /// Reading days as Habits counts them: each sitting's 4:00-to-4:00 day in the zone it was
    /// read in (`ReadingInsights.readingDay`). The open sitting has no row yet; its day counts
    /// once the reading log would keep it, so a quick reopen at the end adds no evening.
    static func readingDayCount(
        of workID: UUID, in context: ModelContext, now: Date = Date(), calendar: Calendar = .current
    ) -> Int {
        let descriptor = FetchDescriptor<ReadingSession>(predicate: #Predicate { $0.workID == workID })
        var days = Set(((try? context.fetch(descriptor)) ?? []).map {
            ReadingInsights.readingDay(for: $0, calendar: calendar)
        })
        if let open = ReadingLogService.openSittingReadingDay(of: workID, now: now, calendar: calendar) {
            days.insert(open)
        }
        return days.count
    }

    /// Reading time estimate for a work: "about 50 min" or "about 1 h 20 min".
    static func readingTimeEstimate(wordCount: Int) -> String {
        ReadingQueueFacts.readingTimeEstimate(wordCount: wordCount) ?? "about 1 min"
    }

    /// Next work metadata line: "author · 12,400 words · about 50 min"
    static func nextWorkMeta(author: String, wordCount: Int) -> String {
        var parts: [String] = []
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAuthor.isEmpty {
            parts.append(trimmedAuthor)
        }
        if wordCount > 0 {
            let formattedWords = NumberFormatter.localizedString(from: NSNumber(value: wordCount), number: .decimal)
            parts.append("\(formattedWords) words")
            parts.append(readingTimeEstimate(wordCount: wordCount))
        }
        return parts.joined(separator: " · ")
    }

    /// Next work in the queue relative to the current work.
    /// Skips finished works, works pending deletion, and works ineligible under privacy;
    /// nil when nothing unfinished remains.
    static func nextWorkInQueue(
        orderedWorks: [SavedWork],
        currentWorkID: UUID,
        isEligible: (SavedWork) -> Bool = { _ in true }
    ) -> SavedWork? {
        guard let currentIndex = orderedWorks.firstIndex(where: { $0.id == currentWorkID }) else {
            return nil
        }
        // Unfinished works after the current one first, then wrap to the earlier ones.
        let wrapped = orderedWorks[(currentIndex + 1)...] + orderedWorks[..<currentIndex]
        return wrapped.first { candidate in
            candidate.id != currentWorkID && !candidate.isPendingDeletion
                && !candidate.isFinished && isEligible(candidate)
        }
    }

    /// Finds candidate next work from the active queues containing `work`.
    /// Prefers custom/specific queues over generic `savedForLater`.
    @MainActor
    static func findUpNext(
        for work: SavedWork,
        isEligible: (SavedWork) -> Bool = { _ in true }
    ) -> (queueName: String, nextWork: SavedWork)? {
        let sortedMemberships = work.activeQueueMemberships.sorted { m1, m2 in
            let q1Later = m1.queue?.kind == .savedForLater ? 1 : 0
            let q2Later = m2.queue?.kind == .savedForLater ? 1 : 0
            return q1Later < q2Later
        }
        for membership in sortedMemberships {
            guard let queue = membership.queue, !queue.isPendingDeletion else { continue }
            let ordered = ReadingQueueService.orderedWorks(in: queue)
            if let next = nextWorkInQueue(orderedWorks: ordered, currentWorkID: work.id, isEligible: isEligible) {
                return (queue.displayName, next)
            }
        }
        return nil
    }
}
