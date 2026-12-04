import Foundation
import SwiftData
import Testing
@testable import Kudos

@MainActor
struct ReaderEndOfWorkTests {
    @Test func headingMatchesCompletionState() {
        #expect(ReaderEndOfWorkFacts.heading(isComplete: true) == "The End")
        #expect(ReaderEndOfWorkFacts.heading(isComplete: false) == "You're caught up")
    }

    @Test func reachingTheEndNeverFinishesAWorkInProgress() {
        #expect(ReaderEndOfWorkFacts.shouldAutoFinish(isComplete: true, isFinished: false))
        #expect(!ReaderEndOfWorkFacts.shouldAutoFinish(isComplete: true, isFinished: true))
        #expect(!ReaderEndOfWorkFacts.shouldAutoFinish(isComplete: false, isFinished: false))
    }

    @Test func reachingTheEndLeavesAWorkInProgressUnfinishedAndFinishesACompleteOne() {
        let wip = SavedWork(title: "WIP", author: "a")
        wip.isComplete = false
        wip.chapters = "5/?"
        ReaderEndOfWorkFacts.applyPublicationEnd(to: wip)
        #expect(!wip.isFinished)
        #expect(wip.knownChapterCount == 5)

        let done = SavedWork(title: "Done", author: "a")
        done.isComplete = true
        ReaderEndOfWorkFacts.applyPublicationEnd(to: done)
        #expect(done.isFinished)
    }

    @Test func durationFormattingHandlesVariousIntervals() {
        #expect(ReaderEndOfWorkFacts.durationString(seconds: 4800) == "1 h 20 min")
        #expect(ReaderEndOfWorkFacts.durationString(seconds: 3600) == "1 h")
        #expect(ReaderEndOfWorkFacts.durationString(seconds: 7200) == "2 h")
        #expect(ReaderEndOfWorkFacts.durationString(seconds: 1500) == "25 min")
        // Logged time under a minute rounds up to 1 min.
        #expect(ReaderEndOfWorkFacts.durationString(seconds: 45) == "1 min")
        // No logged time: nothing is invented.
        #expect(ReaderEndOfWorkFacts.durationString(seconds: 0) == nil)
    }

    @Test func subtitleOmitsReadInWithoutLoggedTimeAndNeedsFinishedForMoved() {
        #expect(
            ReaderEndOfWorkFacts.subtitle(durationSeconds: 4800, isFinished: true)
            == "Read in 1 h 20 min · moved to Finished"
        )
        #expect(ReaderEndOfWorkFacts.subtitle(durationSeconds: 4800, isFinished: false) == "Read in 1 h 20 min")
        #expect(ReaderEndOfWorkFacts.subtitle(durationSeconds: 0, isFinished: true) == "Moved to Finished")
        #expect(ReaderEndOfWorkFacts.subtitle(durationSeconds: 0, isFinished: false) == nil)
    }

    /// Reader-End: "Read in 1 h 20 min over 3 evenings · moved to Finished" (T-627).
    @Test func subtitleSaysOverHowManyEveningsOnceTheReadingSpansTwoDays() {
        #expect(
            ReaderEndOfWorkFacts.subtitle(durationSeconds: 4800, isFinished: true, readingDays: 3)
            == "Read in 1 h 20 min over 3 evenings · moved to Finished"
        )
        #expect(
            ReaderEndOfWorkFacts.subtitle(durationSeconds: 4800, isFinished: false, readingDays: 2)
            == "Read in 1 h 20 min over 2 evenings"
        )
        // One day is not "over 1 evening".
        #expect(
            ReaderEndOfWorkFacts.subtitle(durationSeconds: 4800, isFinished: false, readingDays: 1)
            == "Read in 1 h 20 min"
        )
        // No logged time: no count of evenings either.
        #expect(ReaderEndOfWorkFacts.subtitle(durationSeconds: 0, isFinished: true, readingDays: 3) == "Moved to Finished")
    }

    private static let hour = 3600.0
    private static let day = 86_400.0
    /// 2025-12-01 00:00 UTC, a Monday.
    private static let monday = Date(timeIntervalSince1970: 1_764_547_200)

    private static func utc() throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        return calendar
    }

    /// Half-hour sittings of one work, each `start` seconds after Monday 00:00 UTC, recorded in
    /// `tz` (seconds east of UTC; nil = not recorded).
    private static func log(_ sittings: [(start: Double, tz: Int?)], workID: UUID) throws -> ModelContext {
        let schema = Schema([ReadingSession.self])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
        for sitting in sittings {
            let start = monday.addingTimeInterval(sitting.start)
            context.insert(ReadingSession(
                workID: workID, startedAt: start, endedAt: start.addingTimeInterval(1800),
                durationSeconds: 1800, tzOffsetSeconds: sitting.tz
            ))
        }
        try context.save()
        return context
    }

    private static func evenings(_ sittings: [(start: Double, tz: Int?)]) throws -> Int {
        let workID = UUID()
        let context = try log(sittings, workID: workID)
        return ReaderEndOfWorkFacts.readingDayCount(
            of: workID, in: context, now: monday.addingTimeInterval(7 * day), calendar: try utc()
        )
    }

    /// Evenings are Habits' reading days: 4:00 to 4:00, in the zone each sitting was read in
    /// (T-627 review 2).
    @Test func eveningsAreHabitsReadingDays() throws {
        // Monday 23:30 and 01:00 that night: one evening.
        #expect(try Self.evenings([(23.5 * Self.hour, nil), (Self.day + Self.hour, nil)]) == 1)
        // 03:59 still belongs to the evening before; 04:01 is a new day.
        #expect(try Self.evenings([(20 * Self.hour, nil), (Self.day + 3 * Self.hour + 59 * 60, nil)]) == 1)
        #expect(try Self.evenings([(20 * Self.hour, nil), (Self.day + 4 * Self.hour + 60, nil)]) == 2)
        // Tuesday 06:00 UTC read at UTC-8 was Monday 22:00 there: the same evening as Monday 20:00.
        #expect(try Self.evenings([(20 * Self.hour, nil), (Self.day + 6 * Self.hour, -8 * 3600)]) == 1)
    }

    /// A quick reopen at the end adds no evening; the open sitting counts once the reading log
    /// would keep it (T-627 review 6).
    @Test func theOpenSittingCountsOnceTheReadingLogWouldKeepIt() throws {
        let calendar = try Self.utc()
        let work = SavedWork(title: "Reopened", author: "a")
        let context = try Self.log([(20 * Self.hour, nil)], workID: work.id)
        let opened = Self.monday.addingTimeInterval(2 * Self.day + 20 * Self.hour)
        ReadingLogService.startSession(for: work, now: opened, timeZone: calendar.timeZone)
        defer { ReadingLogService.endSession(for: work, now: opened) }

        let brief = opened.addingTimeInterval(ReadingLogService.minimumPersistableDuration - 1)
        #expect(ReaderEndOfWorkFacts.readingDayCount(of: work.id, in: context, now: brief, calendar: calendar) == 1)
        let kept = opened.addingTimeInterval(ReadingLogService.minimumPersistableDuration)
        #expect(ReaderEndOfWorkFacts.readingDayCount(of: work.id, in: context, now: kept, calendar: calendar) == 2)
    }

    /// The card the reader builds from the log it reads on arrival (T-627 review 5).
    @Test func theEndCardSaysOverTwoEveningsFromTheReadingLog() throws {
        let workID = UUID()
        let context = try Self.log([(20 * Self.hour, nil), (Self.day + 21 * Self.hour, nil)], workID: workID)
        let log = ReaderEndOfWorkFacts.readingLog(
            of: workID, in: context, now: Self.monday.addingTimeInterval(7 * Self.day), calendar: try Self.utc()
        )
        #expect(log == .init(durationSeconds: 3600, readingDays: 2))
        let card = ReaderEndCard(title: "Two evenings", log: log, isFinished: true)
        #expect(card.subtitle == "Read in 1 h over 2 evenings · moved to Finished")
    }

    @Test func readingTimeEstimateCalculatesEstimatedTime() {
        // 10,000 words / 200 = 50 min
        #expect(ReaderEndOfWorkFacts.readingTimeEstimate(wordCount: 10000) == "about 50 min")
        // 12,400 words / 200 = 62 min -> rounded to 5-min step is 60 min = 1 h
        #expect(ReaderEndOfWorkFacts.readingTimeEstimate(wordCount: 12400) == "about 1 h")
        // 0 words
        #expect(ReaderEndOfWorkFacts.readingTimeEstimate(wordCount: 0) == "about 1 min")
    }

    @Test func nextWorkMetaFormatsAuthorAndStats() {
        let meta = ReaderEndOfWorkFacts.nextWorkMeta(author: "hearthwitch", wordCount: 12400)
        #expect(meta.contains("hearthwitch"))
        #expect(meta.contains("words"))
        #expect(meta.contains("about 1 h"))

        let authorOnly = ReaderEndOfWorkFacts.nextWorkMeta(author: "hearthwitch", wordCount: 0)
        #expect(authorOnly == "hearthwitch")

        let wordsOnly = ReaderEndOfWorkFacts.nextWorkMeta(author: "", wordCount: 10000)
        #expect(wordsOnly.contains("words"))
        #expect(wordsOnly.contains("about 50 min"))
    }

    @Test func nextWorkInQueueSelectsSubsequentUnfinishedWork() {
        let work1 = SavedWork(title: "Work 1", author: "Author 1")
        let work2 = SavedWork(title: "Work 2", author: "Author 2")
        let work3 = SavedWork(title: "Work 3", author: "Author 3")
        work1.isFinished = true
        work2.isFinished = false
        work3.isFinished = false

        let queue = [work1, work2, work3]

        // When finishing work 1, work 2 is next
        let next = ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: queue, currentWorkID: work1.id)
        #expect(next?.id == work2.id)

        // When finishing work 2, work 3 is next
        let nextAfter2 = ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: queue, currentWorkID: work2.id)
        #expect(nextAfter2?.id == work3.id)
    }

    @Test func nextWorkInQueueWrapsToEarlierUnfinishedWorkIfSubsequentAllFinished() {
        let work1 = SavedWork(title: "Work 1", author: "Author 1")
        let work2 = SavedWork(title: "Work 2", author: "Author 2")
        let work3 = SavedWork(title: "Work 3", author: "Author 3")
        work1.isFinished = false
        work2.isFinished = true
        work3.isFinished = true

        let queue = [work1, work2, work3]

        // Work 3 is finished, so it wraps to work 1 (which is unfinished)
        let next = ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: queue, currentWorkID: work2.id)
        #expect(next?.id == work1.id)
    }

    @Test func nextWorkInQueueIsNilWhenEveryOtherWorkIsFinished() {
        let work1 = SavedWork(title: "Work 1", author: "Author 1")
        let work2 = SavedWork(title: "Work 2", author: "Author 2")
        work1.isFinished = false
        work2.isFinished = true

        #expect(ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: [work1, work2], currentWorkID: work1.id) == nil)
    }

    @Test func nextWorkInQueueReturnsNilWhenSingleWorkOrNotFound() {
        let work1 = SavedWork(title: "Work 1", author: "Author 1")
        let unknownWork = SavedWork(title: "Other", author: "Other")

        #expect(ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: [work1], currentWorkID: work1.id) == nil)
        #expect(ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: [work1], currentWorkID: unknownWork.id) == nil)
    }

    @Test func nextWorkInQueueSkipsPendingDeletionWorks() {
        let work1 = SavedWork(title: "Work 1", author: "Author 1")
        let work2 = SavedWork(title: "Work 2", author: "Author 2")
        let work3 = SavedWork(title: "Work 3", author: "Author 3")
        work1.isFinished = true
        work2.isPendingDeletion = true
        work3.isFinished = false

        let queue = [work1, work2, work3]
        let next = ReaderEndOfWorkFacts.nextWorkInQueue(orderedWorks: queue, currentWorkID: work1.id)
        #expect(next?.id == work3.id)
    }

    @Test func nextWorkInQueueRespectsEligibilityFilter() {
        let work1 = SavedWork(title: "Work 1", author: "Author 1")
        let work2 = SavedWork(title: "Work 2", author: "Author 2")
        let work3 = SavedWork(title: "Work 3", author: "Author 3")
        work1.isFinished = true
        work2.isFinished = false
        work3.isFinished = false

        let queue = [work1, work2, work3]
        // Filter out work2 (e.g. concealed mature work)
        let next = ReaderEndOfWorkFacts.nextWorkInQueue(
            orderedWorks: queue,
            currentWorkID: work1.id,
            isEligible: { $0.id != work2.id }
        )
        #expect(next?.id == work3.id)
    }
}
