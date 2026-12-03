import Foundation

nonisolated enum InsightsActivityFigures {
    struct ActivityScope {
        let kudosAO3IDs: Set<Int>
        let attributedKudosAO3IDs: Set<Int>
        let coveredAO3IDs: Set<Int>

        func includes(_ work: SavedWork) -> Bool {
            guard let id = InsightsEventIdentity.ao3ID(for: work) else { return false }
            return !coveredAO3IDs.contains(id)
        }
    }

    static func canShowKudos(for work: SavedWork, activity: ActivityScope?) -> Bool {
        work.origin == .archiveOfOurOwn && work.preservationState == .available && (activity?.includes(work) ?? true)
    }

    static func hasKudos(on work: SavedWork, activity: ActivityScope?) -> Bool {
        guard let activity else { return work.hasGivenKudos }
        guard let id = InsightsEventIdentity.ao3ID(for: work) else { return false }
        return activity.kudosAO3IDs.contains(id) || (work.hasGivenKudos && !activity.attributedKudosAO3IDs.contains(id))
    }

    struct NewChapters: Equatable, Sendable {
        let count: Int
        let medianDays: Double
    }

    struct Feedback: Equatable, Sendable {
        let finished: Int
        /// Uses the available AO3 works denominator from ReadingLibraryInsights.
        let kudosLeftPercent: Int?
        let publicBookmarks: Int
        let privateBookmarks: Int
        let unknownVisibilityBookmarks: Int
        let commented: Int

        var bookmarked: Int { publicBookmarks + privateBookmarks + unknownVisibilityBookmarks }

        func percent(_ count: Int) -> Int {
            finished == 0 ? 0 : Int(Double(count) / Double(finished) * 100)
        }
    }

    /// The period belongs to the first qualifying sitting, using the same reading day
    /// as the rest of Habits. A later reread does not become another first read.
    static func newChapters(
        observations: [ChapterUpdateObservation], sessions: [ReadingSession],
        works: [SavedWork], period: DateInterval, calendar: Calendar
    ) -> NewChapters? {
        let workIDs = Dictionary(
            works.compactMap { work in InsightsEventIdentity.ao3ID(for: work).map { (work.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let byWork = Dictionary(grouping: observations.filter(\.isValid), by: \.ao3WorkID)
        var firstReads: [Int: [Int: ReadingSession]] = [:]
        for session in sessions {
            guard let id = workIDs[session.workID], byWork[id] != nil else { continue }
            for number in ChapterTiming.decodeList(session.reachedStoryChaptersJSON) {
                let first = firstReads[id]?[number]
                if session.startedAt < (first?.startedAt ?? .distantFuture) {
                    firstReads[id, default: [:]][number] = session
                }
            }
        }

        var delays: [Double] = []
        for (id, chapters) in firstReads {
            for (number, session) in chapters {
                guard ReadingInsights.isInPeriod(session, period: period, calendar: calendar),
                      let posted = postingTime(for: number, from: byWork[id] ?? []),
                      session.startedAt >= posted
                else { continue }
                delays.append(session.startedAt.timeIntervalSince(posted) / 86_400)
            }
        }
        guard !delays.isEmpty else { return nil }
        let sorted = delays.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return NewChapters(count: sorted.count, medianDays: median)
    }

    private static func postingTime(for chapter: Int, from observations: [ChapterUpdateObservation]) -> Date? {
        var known: Date?
        var detected: Date?
        for observation in observations
        where chapter > observation.previousChapterCount && chapter <= observation.chapterCount {
            detected = min(detected ?? observation.detectedAt, observation.detectedAt)
            if chapter == observation.chapterCount, let posted = observation.postedDate {
                known = min(known ?? posted, posted)
            }
        }
        return known ?? detected
    }

    static func feedback(
        works: [SavedWork], observations: [OwnAO3ActionObservation], kudosLeftPercent: Int?
    ) -> Feedback {
        let finishedIDs = Set(works.lazy.filter(\.isFinished).compactMap {
            InsightsEventIdentity.ao3ID(for: $0)
        })
        let byID = Dictionary(
            observations.lazy.filter { finishedIDs.contains($0.ao3WorkID) }.map { ($0.id, $0) },
            uniquingKeysWith: { $0.merged(with: $1) }
        )
        var publicBookmarks = 0
        var privateBookmarks = 0
        var unknownVisibility = 0
        var commented = 0
        for action in byID.values {
            switch OwnAO3ActionKind(rawValue: action.kindRaw) {
            case .comment: commented += 1
            case .bookmark:
                switch action.bookmarkIsPrivate {
                case true?: privateBookmarks += 1
                case false?: publicBookmarks += 1
                case nil: unknownVisibility += 1
                }
            case .kudos, nil: break
            }
        }
        return Feedback(
            finished: finishedIDs.count, kudosLeftPercent: kudosLeftPercent, publicBookmarks: publicBookmarks,
            privateBookmarks: privateBookmarks, unknownVisibilityBookmarks: unknownVisibility, commented: commented
        )
    }
}
