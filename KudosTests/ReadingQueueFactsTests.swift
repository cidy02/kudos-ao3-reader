import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Artboard 1h's queue page and Queue details: the strip's buckets, the quick
/// filter counts, "Last read", the kicker path, and 1j's tags on create.
@MainActor
struct ReadingQueueFactsTests {
    @Test func queueSummaryKeepsBlurCountAndOnlyTimesUncoveredPopulations() {
        let gate = PrivacyGate()
        let explicit = SavedWork(title: "Explicit", author: "Author")
        explicit.rating = "Explicit"
        explicit.wordCount = 20_000
        explicit.hasEPUB = true
        let general = SavedWork(title: "General", author: "Author")
        general.rating = "General Audiences"
        general.wordCount = 10_000
        general.hasEPUB = true
        let unknown = SavedWork(title: "Unknown", author: "Author", sourceURL: "https://archiveofourown.org/works/123")
        unknown.wordCount = 5_000
        unknown.hasEPUB = true
        let all = [explicit, general, unknown]

        let blur = ReadingQueueFacts.SummaryPopulation(all, gate: gate, hideMature: true, mode: .obscure)
        #expect(blur.counted.map(\.id) == all.map(\.id))
        #expect(blur.uncovered.map(\.id) == [general.id])
        #expect(blur.planFacts(fileExists: { _ in true }) == "3 works · 1 offline")
        let preview = ReadingQueueFacts.previewSubtitle(for: blur.counted, showsReadingTime: blur.showsReadingTime)
        #expect(preview == "3 works")
        #expect(ReadingQueueFacts.contextCardMeta(for: blur, offlineCount: 0) == "0 offline")

        let hide = ReadingQueueFacts.SummaryPopulation(all, gate: gate, hideMature: true, mode: .hide)
        #expect(hide.counted.map(\.id) == [general.id, unknown.id])
        #expect(hide.planDetail(offlineCount: 0) == "2 works")

        let hideKnown = ReadingQueueFacts.SummaryPopulation(
            [explicit, general], gate: gate, hideMature: true, mode: .hide
        )
        #expect(hideKnown.planDetail(offlineCount: 0) == ReadingQueueFacts.planFacts(for: [general]))
        let privacyOff = ReadingQueueFacts.SummaryPopulation(all, gate: gate, hideMature: false, mode: .obscure)
        #expect(privacyOff.planFacts(fileExists: { _ in true })
            == ReadingQueueFacts.planFacts(for: all, fileExists: { _ in true }))
    }

    @Test func summaryPopulationMatchesCardAndQueuePageInBlurAndHide() {
        let gate = PrivacyGate()
        let explicit = SavedWork(title: "Explicit", author: "Author")
        explicit.rating = "Explicit"
        explicit.wordCount = 20_000
        explicit.hasEPUB = true

        let finished = SavedWork(title: "Finished", author: "Author")
        finished.rating = "General Audiences"
        finished.wordCount = 10_000
        finished.isFinished = true
        finished.hasEPUB = true

        let unread = SavedWork(title: "Unread", author: "Author")
        unread.rating = "General Audiences"
        unread.wordCount = 10_000
        unread.hasEPUB = false

        let mixed = ReadingQueueFacts.SummaryPopulation(
            [explicit, finished, unread], gate: gate, hideMature: true, mode: .obscure
        )
        #expect(mixed.planFacts(fileExists: { _ in true }) == "3 works · 1 offline")
        #expect(mixed.headerDetail(offlineCount: 1) == "3 works · 1 offline")
        #expect(mixed.progressLegend == "1 finished · 1 to go")

        let twoWorks = ReadingQueueFacts.SummaryPopulation(
            [explicit, finished], gate: gate, hideMature: true, mode: .obscure
        )
        #expect(twoWorks.planFacts(fileExists: { _ in true }) == "2 works · 1 offline")
        #expect(twoWorks.headerDetail(offlineCount: 1) == "2 works · 1 offline")
        #expect(twoWorks.progressLegend == "1 finished")

        let onlyCoveredBlur = ReadingQueueFacts.SummaryPopulation(
            [explicit], gate: gate, hideMature: true, mode: .obscure
        )
        #expect(onlyCoveredBlur.planFacts(fileExists: { _ in true }) == "1 work")
        #expect(onlyCoveredBlur.headerDetail(offlineCount: 0) == "1 work")
        #expect(onlyCoveredBlur.progressLegend == nil)

        let onlyCoveredHide = ReadingQueueFacts.SummaryPopulation(
            [explicit], gate: gate, hideMature: true, mode: .hide
        )
        #expect(onlyCoveredHide.planFacts(fileExists: { _ in true }) == "No works yet")
        #expect(onlyCoveredHide.headerDetail(offlineCount: 0) == "No works yet")
        #expect(onlyCoveredHide.progressLegend == nil)
    }

    @Test func rowDetailIncludesRoundedReadingTimeAndOfflineCount() {
        #expect(ReadingQueueFacts.rowDetail(workCount: 0, totalWordCount: 0, offlineCount: 0) == "No works yet")
        #expect(ReadingQueueFacts.rowDetail(workCount: 8, totalWordCount: 116_000, offlineCount: 6)
            == "8 works · about 9 h 40 min · 6 offline")
        #expect(ReadingQueueFacts.rowDetail(workCount: 5, totalWordCount: 49_000, offlineCount: 5)
            == "5 works · about 4 h 5 min · all offline")
        #expect(ReadingQueueFacts.readingTimeEstimate(wordCount: 6_700) == "about 35 min")
        #expect(ReadingQueueFacts.readingTimeEstimate(wordCount: 0) == nil)
    }

    @Test func planFactsComputesWorkCountTotalWordsAndOfflineFromSavedWorks() {
        // 0 works
        #expect(ReadingQueueFacts.planFacts(for: []) == "No works yet")

        // 8 works, total 116,000 words, 6 offline
        let works: [SavedWork] = (1 ... 8).map { i in
            let work = SavedWork(title: "Work \(i)", author: "Author")
            work.wordCount = 14_500 // 8 * 14_500 = 116_000
            work.hasEPUB = i <= 6
            return work
        }
        let detail = ReadingQueueFacts.planFacts(for: works, fileExists: { _ in true })
        #expect(detail == "8 works · about 9 h 40 min · 6 offline")

        // 5 works, total 49,000 words, all 5 offline
        let allOfflineWorks: [SavedWork] = (1 ... 5).map { i in
            let work = SavedWork(title: "Work \(i)", author: "Author")
            work.wordCount = 9_800 // 5 * 9_800 = 49_000
            work.hasEPUB = true
            return work
        }
        let allOfflineDetail = ReadingQueueFacts.planFacts(for: allOfflineWorks, fileExists: { _ in true })
        #expect(allOfflineDetail == "5 works · about 4 h 5 min · all offline")

        // If one work has missing word count (0), estimate is withheld
        works[0].wordCount = 0
        let withoutEstimate = ReadingQueueFacts.planFacts(for: works, fileExists: { _ in true })
        #expect(withoutEstimate == "8 works · 6 offline")
    }

    @Test func segmentFillFollowsEachWorksOwnProgress() {
        #expect(ReadingQueueFacts.segmentFill(state: .finished, progress: 0.2) == 1)
        #expect(ReadingQueueFacts.segmentFill(state: .inProgress, progress: 0.6) == 0.6)
        #expect(ReadingQueueFacts.segmentFill(state: .inProgress, progress: nil) == 0.45)
        #expect(ReadingQueueFacts.segmentFill(state: .inProgress, progress: 2) == 1)
        #expect(ReadingQueueFacts.segmentFill(state: .unread, progress: 0.8) == 0)
        #expect(ReadingQueueFacts.segmentFill(state: .freedHistory, progress: nil) == 0)
    }

    /// Clear Reading Positions keeps `lastReadDate`, so a cleared 2/3 work is still `.inProgress`.
    /// Its queue-bar segment filled 33% and its minutes left counted a third as read.
    @Test func clearedWorkFillsNoSegmentAndCountsAllItsTimeLeft() throws {
        let context = try makeContext()
        let cleared = work(in: context, title: "Cleared")
        cleared.hasEPUB = true
        cleared.chapters = "2/3"
        cleared.wordCount = 6_000 // 30 min at 200 wpm
        cleared.lastReadDate = Date()
        #expect(cleared.readingState == .inProgress)
        #expect(cleared.readingProgress != nil)
        #expect(ReadingQueueFacts.segmentFill(for: cleared) == 0)
        #expect(ReadingQueueFacts.unreadShare(for: cleared) == 1)
        #expect(ReadingQueueFacts.minutesLeft(for: cleared) == 30)

        // A real saved place keeps its fill and its share read.
        cleared.readiumLocator = #"{"href":"c1.xhtml","locations":{"totalProgression":0.5}}"#
        #expect(ReadingQueueFacts.segmentFill(for: cleared) == 0.5)
        #expect(ReadingQueueFacts.unreadShare(for: cleared) == 0.5)
        #expect(ReadingQueueFacts.minutesLeft(for: cleared) == 15)
        // A place with no measurable progress keeps the old 45% cue.
        cleared.chapters = ""
        cleared.readiumLocator = #"{"href":"c1.xhtml"}"#
        #expect(ReadingQueueFacts.segmentFill(for: cleared) == 0.45)
    }

    /// The legend agrees with the empty segment and "Start": a cleared `.inProgress`
    /// work counts as to go, while one a reader still holds a place in stays in progress.
    @Test func clearedWorkCountsAsToGoInTheQueueLegend() throws {
        let context = try makeContext()
        let cleared = work(in: context, title: "Cleared")
        cleared.hasEPUB = true
        cleared.chapters = "2/3"
        cleared.lastReadDate = Date()
        let reading = work(in: context, title: "Reading")
        reading.hasEPUB = true
        reading.chapters = "2/3"
        reading.lastReadDate = Date()
        reading.lastSpineIndex = 1
        try #require(cleared.readingState == .inProgress)
        try #require(!cleared.hasReadingPosition)
        try #require(reading.hasReadingPosition)

        let progress = ReadingQueueFacts.progress(of: [cleared, reading])
        #expect(progress == ReadingQueueFacts.Progress(finished: 0, inProgress: 1, unread: 1))
        let population = ReadingQueueFacts.SummaryPopulation(
            [cleared, reading], gate: PrivacyGate(), hideMature: false, mode: .obscure
        )
        #expect(population.progressLegend == "1 in progress · 1 to go")
    }

    @Test func stripBucketsSumToTheQueueWithFreedCopiesAsUnread() {
        let progress = ReadingQueueFacts.progress(of: [.finished, .finished, .inProgress, .unread, .freedHistory])
        #expect(progress == ReadingQueueFacts.Progress(finished: 2, inProgress: 1, unread: 2))
        #expect(progress.total == 5)
    }

    @Test func progressLegendSummarizesQueueReadingStates() {
        let sample = ReadingQueueFacts.Progress(finished: 2, inProgress: 1, unread: 5)
        #expect(ReadingQueueFacts.progressLegend(sample) == "2 finished · 1 in progress · 5 to go")

        let allUnread = ReadingQueueFacts.Progress(finished: 0, inProgress: 0, unread: 4)
        #expect(ReadingQueueFacts.progressLegend(allUnread) == "4 to go")

        let inProgressOnly = ReadingQueueFacts.Progress(finished: 0, inProgress: 1, unread: 2)
        #expect(ReadingQueueFacts.progressLegend(inProgressOnly) == "1 in progress · 2 to go")

        let allFinished = ReadingQueueFacts.Progress(finished: 3, inProgress: 0, unread: 0)
        #expect(ReadingQueueFacts.progressLegend(allFinished) == "3 finished")

        let empty = ReadingQueueFacts.Progress(finished: 0, inProgress: 0, unread: 0)
        #expect(ReadingQueueFacts.progressLegend(empty) == "Empty queue")
    }

    @Test func lastReadIsTheLatestDateIgnoringUnread() {
        let early = Date(timeIntervalSince1970: 100)
        let late = Date(timeIntervalSince1970: 900)
        #expect(ReadingQueueFacts.lastRead([early, nil, late]) == late)
        #expect(ReadingQueueFacts.lastRead([nil, nil]) == nil)
    }

    /// 1b.5: "7 works · next up 3" — the first work not yet finished.
    @Test func cardFooterNamesTheFirstUnfinishedPlace() {
        let states: [SavedWork.ReadingState] = [.finished, .finished, .inProgress, .unread]
        #expect(ReadingQueueFacts.nextUpPosition(states: states) == 3)
        #expect(ReadingQueueFacts.cardFooter(states: states) == "4 works · next up 3")
        #expect(ReadingQueueFacts.cardFooter(states: [.unread]) == "1 work · next up 1")
        // Nothing left to read, or nothing queued: no "next up".
        #expect(ReadingQueueFacts.cardFooter(states: [.finished, .finished]) == "2 works")
        #expect(ReadingQueueFacts.cardFooter(states: []) == "0 works")
    }

    /// The queue page and the covers behind its identity card share one rule.
    /// For [finished A, unread B], B is next and A stays In line.
    @Test func queuePageAndCoverStackAgreeOnUpNext() throws {
        let context = try makeContext()
        let finished = work(in: context, title: "A")
        finished.isFinished = true
        let unread = work(in: context, title: "B")
        let later = work(in: context, title: "C")

        let split = ReadingQueueFacts.upNext(in: [finished, unread, later])
        #expect(split.upNext?.title == "B")
        #expect(split.inLine.map(\.title) == ["A", "C"])
        let states = [finished, unread, later].map(\.readingState)
        #expect(ReadingQueueFacts.cardFooter(states: states) == "3 works · next up 2")

        later.isFinished = true
        unread.isFinished = true
        let allRead = ReadingQueueFacts.upNext(in: [finished, unread, later])
        #expect(allRead.upNext?.title == "A")
        #expect(allRead.inLine.map(\.title) == ["B", "C"])
        #expect(ReadingQueueFacts.upNext(in: []).upNext == nil)
    }

    @Test func kickerNamesTheOriginTab() {
        #expect(ReadingQueueFacts.kicker(origin: "Home") == "Home › Queues")
        #expect(ReadingQueueFacts.kicker(origin: "Library") == "Library › Queues")
        #expect(ReadingQueueFacts.kicker(origin: "Home", isDetails: true) == "Home › Queues › Queue details")
    }

    /// 1bg: select and reorder are no longer exclusive — selecting keeps the
    /// drag handle live, except under a filter, whose narrowed order can't be
    /// written back. Reorder shows the whole queue, so it is always live.
    @Test func selectKeepsTheDragLiveUnlessFiltered() {
        #expect(ReadingQueueFacts.isDragLive(isReordering: false, isSelecting: true, isNarrowed: false))
        #expect(!ReadingQueueFacts.isDragLive(isReordering: false, isSelecting: true, isNarrowed: true))
        #expect(ReadingQueueFacts.isDragLive(isReordering: true, isSelecting: false, isNarrowed: true))
        #expect(!ReadingQueueFacts.isDragLive(isReordering: false, isSelecting: false, isNarrowed: false))
    }

    @Test func quickFilterCountsAgreeWithTheStripAndTheOfflineSet() throws {
        let context = try makeContext()
        let unread = work(in: context, title: "Unread")
        let reading = work(in: context, title: "Reading")
        reading.lastReadDate = Date(timeIntervalSince1970: 50)
        reading.lastSpineIndex = 2
        // Its position was cleared: opened once, but its button says Start.
        let cleared = work(in: context, title: "Cleared")
        cleared.lastReadDate = Date(timeIntervalSince1970: 50)
        let finished = work(in: context, title: "Finished")
        finished.isFinished = true
        finished.isComplete = true
        let freed = work(in: context, title: "Freed")
        freed.hasEPUB = false
        freed.isComplete = true
        let works = [unread, reading, cleared, finished, freed]

        let counts = QueueQuickFilter.counts(in: works, preservedIDs: [unread.id, reading.id])
        #expect(counts == [.all: 5, .unread: 3, .offline: 2, .wip: 3])
        // Unread is exactly the strip's unread bucket.
        #expect(counts[.unread] == ReadingQueueFacts.progress(of: works).unread)
    }

    @Test func minutesLeftAndHeaderDetailShareTheSameTimeRule() throws {
        let context = try makeContext()

        let finished = work(in: context, title: "Finished")
        finished.wordCount = 20_000
        finished.isFinished = true

        let inProgress = work(in: context, title: "In Progress")
        inProgress.wordCount = 10_000 // 50 min at 200 wpm
        inProgress.readiumLocator = #"{"href":"c1.xhtml","locations":{"totalProgression":0.5}}"#

        let unreadMultiChapter = work(in: context, title: "Unread Multi")
        unreadMultiChapter.wordCount = 7_000 // 35 min at 200 wpm
        unreadMultiChapter.chapters = "5/10" // must stay 100% unread before reading starts

        let noWords = work(in: context, title: "No Words")
        noWords.wordCount = 0

        #expect(ReadingQueueFacts.unreadShare(for: finished) == 0)
        #expect(ReadingQueueFacts.minutesLeft(for: finished) == 0)
        #expect(ReadingQueueFacts.unreadShare(for: inProgress) == 0.5)
        #expect(ReadingQueueFacts.minutesLeft(for: inProgress) == 25)
        #expect(ReadingQueueFacts.unreadShare(for: unreadMultiChapter) == 1)
        #expect(ReadingQueueFacts.minutesLeft(for: unreadMultiChapter) == 35)
        #expect(ReadingQueueFacts.minutesLeft(for: noWords) == nil)

        // Queue header totals the exact minutes left across works (0 + 25 + 35 = 60 min -> "about 1 h")
        let queueWorks = [finished, inProgress, unreadMultiChapter]
        #expect(ReadingQueueFacts.remainingMinutes(for: queueWorks) == 60)
        #expect(ReadingQueueFacts.headerDetail(for: queueWorks, offlineCount: 3)
            == "3 works · about 1 h · all offline")

        // An unfinished work missing its word count withholds the header's estimate
        #expect(ReadingQueueFacts.remainingMinutes(for: queueWorks + [noWords]) == nil)
        #expect(ReadingQueueFacts.headerDetail(for: queueWorks + [noWords], offlineCount: 3)
            == "4 works · 3 offline")
    }

    @Test func createQueueTagsReuseAnExistingTagIgnoringCase() throws {
        let context = try makeContext()
        let existing = Kudos.Tag(name: "Rereads")
        context.insert(existing)

        let queue = ReadingQueueService.createQueue(
            named: "Neon", tagNames: ["rereads", "Long fic", "long fic"], in: context
        )

        #expect(queue.tags.map(\.name).sorted() == ["Long fic", "Rereads"])
        #expect(queue.tags.contains { $0.persistentModelID == existing.persistentModelID })
        #expect(try context.fetch(FetchDescriptor<Kudos.Tag>()).count == 2)
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        return ModelContext(container)
    }

    private func work(in context: ModelContext, title: String) -> SavedWork {
        let work = SavedWork(title: title, author: "Writer")
        context.insert(work)
        return work
    }
}
