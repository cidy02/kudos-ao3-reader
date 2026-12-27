import Foundation
import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

/// T-610: Reading Insights figures, drill-downs, completion dating/population, reading-day
/// clock, Discreet Mode masking, and mature-content privacy boundaries.
/// Plain values and in-memory SwiftData containers only: no launch routes, no shot state.
@Suite(.serialized)
@MainActor
struct T610InsightsFiguresTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private func day(
        _ dayOfMonth: Int,
        month: Int = 10,
        year: Int = 2026,
        hour: Int = 12,
        minute: Int = 0,
        offsetHours: Int = 0
    ) -> Date {
        var zoneCal = Calendar(identifier: .gregorian)
        zoneCal.timeZone = TimeZone(secondsFromGMT: offsetHours * 3_600) ?? .gmt
        let components = DateComponents(
            year: year, month: month, day: dayOfMonth, hour: hour, minute: minute
        )
        return zoneCal.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private func fact(
        work: UUID = UUID(),
        at start: Date,
        endedAt: Date? = nil,
        minutes: Double = 30,
        words: Int = 1_000,
        didFinish: Bool = false,
        fandom: String = "",
        tzOffsetSeconds: Int? = nil
    ) -> ReadingSessionFacts {
        ReadingSessionFacts(
            workID: work,
            startedAt: start,
            endedAt: endedAt,
            durationSeconds: minutes * 60,
            wordCount: max(words, 1_000),
            didFinish: didFinish,
            fandom: fandom,
            wordsRead: words,
            sessionID: UUID(),
            tzOffsetSeconds: tzOffsetSeconds
        )
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
            TagAlias.self, SavedSeries.self, ReadingAnnotation.self
        ])
        return try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
    }

    private func withoutBiometricGate(_ body: () -> Void) {
        let key = "requireBiometricToReveal"
        let previous = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(false, forKey: key)
        defer {
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        body()
    }

    // MARK: - P1 #1 & #2: Discreet Mode and Privacy Cover on Drill-Downs & Stopped Sheet

    @Test func drillDownRowsAndStandaloneStoppedSheetRespectDiscreetModeAndPrivacyCover() {
        withoutBiometricGate {
            let work = SavedWork(
                title: "Letters Never Sent",
                author: "quietharbor",
                sourceURL: "https://archiveofourown.org/works/401"
            )
            work.rating = "General Audiences"
            work.workFandoms = ["Persuasion"]
            work.workWarnings = ["Major Character Death"]
            work.workFreeforms = ["Slow Burn", "Pining"]
            work.chapters = "7/12"
            work.wordCount = 21_880
            work.lastSpineIndex = 6
            work.readiumLocator = #"{"href":"ch7.xhtml","title":"Anne and Frederick","locations":{"totalProgression":0.58}}"#

            // Standalone Stopped sheet (Work Detail / context menu) builds a work-scoped masker:
            // masks fandom, title, Readium chapter title, and gives each tag a distinct code.
            let standalone = InsightsStoppedSheet.summaryPresentation(for: work, discreetMode: true)
            #expect(standalone.fandom == "Fandom A")
            #expect(standalone.title == "Work A")
            #expect(standalone.progress.contains("Chapter 7 of 12"))
            #expect(!standalone.progress.contains("Anne and Frederick"))
            #expect(standalone.tagChoices.map(\.label) == ["Tag A", "Tag B", "Tag C"])

            // Drill-down rows mask saved, remote-sequel, and deleted historical works in Discreet Mode.
            let historical = ReadingLibraryInsights.HistoricalWork(
                workID: UUID(),
                title: "Deleted Story",
                author: "deleted_writer",
                fandom: "Sherlock Holmes",
                wordCount: 9_140,
                wordsRead: 9_140,
                isFinished: true,
                lastReadAt: day(10),
                rating: "General Audiences",
                ao3WorkID: 801
            )
            var builder = InsightsDiscreetMasker.Builder()
            builder.registerWork(id: work.id, title: work.title)
            builder.registerWork(id: historical.workID, title: historical.title)
            builder.registerFandom("Persuasion")
            builder.registerFandom("Sherlock Holmes")
            builder.registerAuthor("quietharbor")
            builder.registerAuthor("deleted_writer")
            builder.registerSeries("The Bath Letters")
            let masker = builder.build()
            let worksByID = [work.id: work]

            let savedLabels = InsightsRowPrivacy.discreetDrillDownLabels(
                for: .saved(work.id), worksByID: worksByID, discreetMode: true, masker: masker
            )
            #expect(savedLabels?.fandom == "Fandom A")
            #expect(savedLabels?.title == "Work A")
            #expect(savedLabels?.author == "Author A")
            #expect(savedLabels?.isNavigable == true)

            let remoteLabels = InsightsRowPrivacy.discreetDrillDownLabels(
                for: .remoteNextPart(ao3WorkID: 999, seriesTitle: "The Bath Letters", partNumber: 2),
                worksByID: worksByID, discreetMode: true, masker: masker
            )
            #expect(remoteLabels?.fandom == "Series A")
            #expect(remoteLabels?.title == "Part 2")
            #expect(remoteLabels?.isNavigable == true)

            let histLabels = InsightsRowPrivacy.discreetDrillDownLabels(
                for: .historical(historical), worksByID: worksByID, discreetMode: true, masker: masker
            )
            #expect(histLabels?.fandom == "Fandom B")
            #expect(histLabels?.title == "Work B")
            #expect(histLabels?.author == "Author B")
            #expect(histLabels?.isNavigable == false)

            // Privacy cover: missing AO3 ratings are undetermined (covered, never safe), while
            // known adult works hide in Hide mode and conceal under a cover in Blur mode.
            let gate = PrivacyGate()
            let adult = SavedWork(title: "Adult", author: "A", sourceURL: "https://archiveofourown.org/works/402")
            adult.rating = "Explicit"
            #expect(InsightsRowPrivacy.isHidden(work: adult, gate: gate, hideMature: true, mode: .hide))
            #expect(!InsightsRowPrivacy.isHidden(work: adult, gate: gate, hideMature: true, mode: .obscure))
            #expect(InsightsRowPrivacy.isConcealed(work: adult, gate: gate, hideMature: true, mode: .obscure))

            let remoteItem = ReadingLibraryInsights.DrillDownItem.remoteNextPart(
                ao3WorkID: 555, seriesTitle: "The Bath Letters", partNumber: 2
            )
            #expect(!InsightsRowPrivacy.isHidden(remoteItem, worksByID: [:], gate: gate, hideMature: true, mode: .hide))
            let remoteSummary = InsightsRowPrivacy.remoteSummary(
                ao3WorkID: 555, seriesTitle: "The Bath Letters", partNumber: 2, discreetMode: true, masker: masker
            )
            #expect(remoteSummary.id == 555)
            #expect(gate.isBlurred(remoteSummary, enabled: true, mode: .hide))
            #expect(!remoteSummary.title.contains("The Bath Letters"))

            work.rating = ""
            #expect(!InsightsRowPrivacy.canNameAuthorWork(
                .saved(work.id), worksByID: worksByID, gate: gate, hideMature: true
            ))
            // Deleted AO3 work with a blank rating stays undetermined (covered in both modes).
            #expect(InsightsRowPrivacy.isConcealedSnapshot(
                workID: historical.workID, rating: "", ao3WorkID: 801, sourceURL: "",
                gate: gate, hideMature: true, mode: .hide
            ))
            // Deleted local file / old non-AO3 log with a blank rating stays uncovered like its live copy.
            #expect(!InsightsRowPrivacy.isConcealedSnapshot(
                workID: historical.workID, rating: "", ao3WorkID: nil, sourceURL: "",
                gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(!InsightsRowPrivacy.isConcealedSnapshot(
                workID: historical.workID, rating: "", ao3WorkID: nil, sourceURL: "",
                gate: gate, hideMature: true, mode: .hide
            ))
            // Deleted local work with an adult rating conceals in Blur and reveals only itself via workID.
            let secondDeletedLocalID = UUID()
            #expect(InsightsRowPrivacy.isConcealedSnapshot(
                workID: historical.workID, rating: "Explicit", ao3WorkID: nil, sourceURL: "",
                gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(InsightsRowPrivacy.isHiddenSnapshot(
                workID: historical.workID, rating: "Explicit", ao3WorkID: nil, sourceURL: "",
                gate: gate, hideMature: true, mode: .hide
            ))
            gate.reveal(workID: historical.workID)
            #expect(!gate.revealAll)
            #expect(!InsightsRowPrivacy.isConcealedSnapshot(
                workID: historical.workID, rating: "Explicit", ao3WorkID: nil, sourceURL: "",
                gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(InsightsRowPrivacy.isConcealedSnapshot(
                workID: secondDeletedLocalID, rating: "Explicit", ao3WorkID: nil, sourceURL: "",
                gate: gate, hideMature: true, mode: .obscure
            ))

            #expect(InsightsStoppedSheet.effectiveDiscreetMode(override: nil, stored: true))
            #expect(!InsightsStoppedSheet.effectiveDiscreetMode(override: false, stored: true))
            #expect(InsightsStoppedSheet.effectiveDiscreetMode(override: true, stored: false))
        }
    }

    @Test func openStoppedSheetConcealsAndBlocksSavesOnRelockOrSyncRatingChange() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            gate.noteSignedInAccount("reader_one")

            let work = SavedWork(
                title: "Revealed Mature",
                author: "Writer",
                sourceURL: "https://archiveofourown.org/works/777"
            )
            work.rating = "Explicit"
            work.lastReadDate = day(10)
            gate.reveal(work)

            let sheet = InsightsStoppedSheet(work: work) {}
            #expect(sheet.privacyTarget.concealedTarget(gate: gate, enabled: true) == nil)
            var didWriteBeforeRelock = false
            let savedBeforeRelock = InsightsStoppedSheet.performSaveIfAllowed(
                work: work,
                gate: gate,
                hideMature: true
            ) {
                didWriteBeforeRelock = true
            }
            #expect(savedBeforeRelock)
            #expect(didWriteBeforeRelock)

            // Account change or backgrounding clears the reveal while the sheet is open.
            gate.noteSignedInAccount("reader_two")
            #expect(sheet.privacyTarget.concealedTarget(gate: gate, enabled: true) != nil)

            var didWriteAfterRelock = false
            let savedAfterRelock = InsightsStoppedSheet.performSaveIfAllowed(
                work: work,
                gate: gate,
                hideMature: true
            ) {
                didWriteAfterRelock = true
            }
            #expect(!savedAfterRelock)
            #expect(!didWriteAfterRelock)

            // A General work re-rated Explicit by sync while open becomes concealed and blocks save.
            let syncedWork = SavedWork(title: "Synced", author: "Writer")
            syncedWork.rating = "General Audiences"
            syncedWork.lastReadDate = day(11)
            let syncedSheet = InsightsStoppedSheet(work: syncedWork) {}
            #expect(syncedSheet.privacyTarget.concealedTarget(gate: gate, enabled: true) == nil)
            syncedWork.rating = "Explicit"
            #expect(syncedSheet.privacyTarget.concealedTarget(gate: gate, enabled: true) != nil)
            var didWriteAfterSync = false
            let savedAfterSync = InsightsStoppedSheet.performSaveIfAllowed(
                work: syncedWork,
                gate: gate,
                hideMature: true
            ) {
                didWriteAfterSync = true
            }
            #expect(!savedAfterSync)
            #expect(!didWriteAfterSync)

            // A stale General local copy paired with an Explicit remote twin is concealed and blocks save.
            let localTwin = SavedWork(
                title: "Paired", author: "Writer", sourceURL: "https://archiveofourown.org/works/778"
            )
            localTwin.rating = "General Audiences"
            localTwin.lastReadDate = day(11)
            var remoteTwin = AO3WorkSummary.subscription(id: 778, title: "Paired", authors: ["Writer"])
            remoteTwin.rating = "Explicit"
            let pairedSheet = InsightsStoppedSheet(work: localTwin, remote: remoteTwin) {}
            #expect(pairedSheet.privacyTarget.concealedTarget(gate: gate, enabled: true) != nil)
            var didWritePaired = false
            let savedPaired = InsightsStoppedSheet.performSaveIfAllowed(
                work: localTwin,
                remote: remoteTwin,
                gate: gate,
                hideMature: true
            ) {
                didWritePaired = true
            }
            #expect(!savedPaired)
            #expect(!didWritePaired)
        }
    }

    // MARK: - P1 #3: Finished Dates and Orders Completions by Completion Time Under 04:00 Rule

    @Test func finishedOrdersAndDatesByRecordedEndAcrossFourAmAndTimeZones() throws {
        // Start 03:45 Nov 1, finish 04:15 Nov 1: activity belongs to Oct 31, completion to Nov 1.
        let oct = DateInterval(start: day(1, month: 10, hour: 0), end: day(1, month: 11, hour: 0))
        let nov = DateInterval(start: day(1, month: 11, hour: 0), end: day(1, month: 12, hour: 0))

        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext

        let boundaryWork = SavedWork(title: "Across Four AM", author: "A")
        boundaryWork.rating = "General Audiences"
        boundaryWork.wordCount = 10_000
        boundaryWork.isFinished = true
        context.insert(boundaryWork)

        let session = ReadingSession(
            workID: boundaryWork.id,
            workTitle: boundaryWork.title,
            startedAt: day(1, month: 11, hour: 3, minute: 45),
            endedAt: day(1, month: 11, hour: 4, minute: 15),
            durationSeconds: 30 * 60,
            tzOffsetSeconds: 0,
            startProgress: 0,
            endingProgress: 1.0,
            wordCount: 10_000,
            didFinish: true
        )
        session.rating = "General Audiences"
        context.insert(session)
        try context.save()

        let octGathered = ReadingLogService.gatherInsights(
            for: oct, previousPeriod: nil, works: [boundaryWork],
            calendar: calendar, context: context, now: day(2, month: 11, hour: 12)
        )
        #expect(octGathered.insights.totalWordsRead == 10_000)
        #expect(octGathered.insights.finishedWorksCount == 0)
        #expect(octGathered.finishedCompletions.isEmpty)

        let novGathered = ReadingLogService.gatherInsights(
            for: nov, previousPeriod: oct, works: [boundaryWork],
            calendar: calendar, context: context, now: day(2, month: 11, hour: 12)
        )
        #expect(novGathered.insights.totalWordsRead == 0)
        #expect(novGathered.insights.finishedWorksCount == 1)
        #expect(novGathered.finishedCompletions.count == 1)
        #expect(novGathered.finishedCompletions.first?.finishedOn == calendar.startOfDay(for: day(1, month: 11)))

        // Two overlapping sittings from separate devices sort by completion (`endedAt`), not `startedAt`.
        let startedEarlierFinishedLater = UUID()
        let startedLaterFinishedEarlier = UUID()
        let overlapping = [
            fact(
                work: startedEarlierFinishedLater,
                at: day(20, hour: 10, minute: 0),
                endedAt: day(20, hour: 11, minute: 0),
                didFinish: true
            ),
            fact(
                work: startedLaterFinishedEarlier,
                at: day(20, hour: 10, minute: 30),
                endedAt: day(20, hour: 10, minute: 45),
                didFinish: true
            )
        ]
        let ordered = ReadingInsights.finishesNewestFirst(overlapping, calendar: calendar)
        #expect(ordered.map(\.workID) == [startedEarlierFinishedLater, startedLaterFinishedEarlier])

        // Non-UTC sitting offset (+09:00): 2026-11-01 05:00 +09:00 is 2026-10-31 20:00 UTC,
        // and its local completion reading day is Nov 1.
        let tokyoWork = UUID()
        let tokyoFinish = fact(
            work: tokyoWork,
            at: day(1, month: 11, hour: 3, minute: 30, offsetHours: 9),
            endedAt: day(1, month: 11, hour: 5, minute: 0, offsetHours: 9),
            didFinish: true,
            tzOffsetSeconds: 9 * 3_600
        )
        #expect(ReadingInsights.isFinishInPeriod(tokyoFinish, period: nov, calendar: calendar))
        #expect(!ReadingInsights.isFinishInPeriod(tokyoFinish, period: oct, calendar: calendar))
        let tokyoOrdered = ReadingInsights.finishesNewestFirst([tokyoFinish], calendar: calendar)
        #expect(tokyoOrdered.first?.finishedOn == calendar.startOfDay(for: day(1, month: 11)))
    }

    @Test func finishedRowDetailCarriesTheFinishDay() {
        let meta = InsightsBoardCopy.finishedWorkMeta(
            wordCount: 21_880, finishCount: 2, finishedOn: day(24),
            calendar: calendar, locale: Locale(identifier: "en_US")
        )
        #expect(meta == "\(21_880.formatted()) words · Oct 24 · Read ×2")
    }

    // MARK: - P1 #4: Finished Headline Count and See All Agree

    @Test func finishedHeadlineAndSeeAllAgreeAfterMarkStillReadingAndDeletedCopy() throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let oct = DateInterval(start: day(1, month: 10, hour: 0), end: day(1, month: 11, hour: 0))

        let returnedWork = SavedWork(title: "Returned to Reading", author: "A")
        returnedWork.rating = "General Audiences"
        returnedWork.workFandoms = ["Persuasion"]
        returnedWork.wordCount = 18_000
        returnedWork.isFinished = true
        context.insert(returnedWork)

        let s1 = ReadingSession(
            workID: returnedWork.id,
            workTitle: returnedWork.title,
            startedAt: day(12, hour: 14),
            endedAt: day(12, hour: 15),
            durationSeconds: 3_600,
            startProgress: 0,
            endingProgress: 1.0,
            wordCount: 18_000,
            didFinish: true
        )
        s1.rating = "General Audiences"
        s1.fandoms = ["Persuasion"]
        context.insert(s1)

        // Deleted historical completion: log row survives without a local SavedWork.
        let deletedID = UUID()
        let s2 = ReadingSession(
            workID: deletedID,
            ao3WorkID: 909,
            sourceURL: "https://archiveofourown.org/works/909",
            workTitle: "Deleted Completion",
            startedAt: day(18, hour: 20),
            endedAt: day(18, hour: 21),
            durationSeconds: 3_600,
            startProgress: 0,
            endingProgress: 1.0,
            wordCount: 12_500,
            didFinish: true
        )
        s2.rating = "General Audiences"
        s2.fandoms = ["Jane Eyre"]
        context.insert(s2)
        try context.save()

        WorkLifecycle.markStillReading(returnedWork, in: context)
        #expect(!returnedWork.isFinished)

        let gathered = ReadingLogService.gatherInsights(
            for: oct, previousPeriod: nil, works: [returnedWork],
            calendar: calendar, context: context, now: day(25)
        )
        #expect(gathered.insights.finishedWorksCount == 2)
        #expect(gathered.finishedCompletions.count == gathered.insights.finishedWorksCount)
        #expect(gathered.finishedCompletions.map(\.workID) == [deletedID, returnedWork.id])
        #expect(gathered.finishedWorksInPeriod.map(\.id) == [returnedWork.id])
        #expect(gathered.finishedCompletions.first?.title == "Deleted Completion")

        let gate = PrivacyGate()
        let worksByID = [returnedWork.id: returnedWork]
        let visible = InsightsRowPrivacy.visibleCompletions(
            gathered.finishedCompletions, worksByID: worksByID, gate: gate,
            hideMature: true, mode: .obscure, includesHidden: false
        )
        #expect(visible.map(\.workID) == [deletedID, returnedWork.id])
        returnedWork.rating = "Explicit"
        let afterRatingChange = InsightsRowPrivacy.visibleCompletions(
            gathered.finishedCompletions, worksByID: worksByID, gate: gate,
            hideMature: true, mode: .obscure, includesHidden: false
        )
        #expect(afterRatingChange.map(\.workID) == [deletedID])
    }

    // MARK: - P1 #5: Next Part Waiting Resolves Sequel & Excludes Hidden Sequel

    @Test func nextPartWaitingResolvesActualSequelAndNeverCountsHiddenSequel() throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let oct = DateInterval(start: day(1, hour: 0), end: day(31, hour: 0))

        // Series 1: General Part 1 finished, unsaved Part 2 in cached series snapshot.
        let s1Part1 = SavedWork(
            title: "Series 1 Part 1", author: "A", sourceURL: "https://archiveofourown.org/works/101"
        )
        s1Part1.ao3WorkID = 101
        s1Part1.ao3SeriesID = 1
        s1Part1.seriesPosition = 1
        s1Part1.seriesTitle = "First Series"
        s1Part1.rating = "General Audiences"
        s1Part1.isSaved = true
        s1Part1.isFinished = true
        context.insert(s1Part1)

        // Series 2: Part 1 exists only in the log (deleted locally), unsaved Part 2 on AO3.
        let deletedPart1ID = UUID()
        let deletedSeriesSession = ReadingSession(
            workID: deletedPart1ID,
            ao3WorkID: 201,
            sourceURL: "https://archiveofourown.org/works/201",
            workTitle: "Deleted Part 1",
            startedAt: day(5, hour: 12),
            endedAt: day(5, hour: 13),
            durationSeconds: 3_600,
            startProgress: 0,
            endingProgress: 1.0,
            wordCount: 8_000,
            didFinish: true
        )
        deletedSeriesSession.rating = "General Audiences"
        deletedSeriesSession.ao3SeriesID = 2
        deletedSeriesSession.seriesPosition = 1
        context.insert(deletedSeriesSession)

        // Series 3: General Part 1 finished, Explicit Part 2 saved locally while Hide Mature is on.
        let s3Part1 = SavedWork(
            title: "Series 3 Part 1", author: "A", sourceURL: "https://archiveofourown.org/works/301"
        )
        s3Part1.ao3WorkID = 301
        s3Part1.ao3SeriesID = 3
        s3Part1.seriesPosition = 1
        s3Part1.rating = "General Audiences"
        s3Part1.isSaved = true
        s3Part1.isFinished = true
        context.insert(s3Part1)

        let s3Part2Explicit = SavedWork(
            title: "Series 3 Part 2 Explicit", author: "A", sourceURL: "https://archiveofourown.org/works/302"
        )
        s3Part2Explicit.ao3WorkID = 302
        s3Part2Explicit.ao3SeriesID = 3
        s3Part2Explicit.seriesPosition = 2
        s3Part2Explicit.rating = "Explicit"
        s3Part2Explicit.isSaved = true
        context.insert(s3Part2Explicit)

        // Series 4: General Part 1 finished, unread General Part 2 saved locally and matched by AO3 ID.
        let s4Part1 = SavedWork(
            title: "Series 4 Part 1", author: "A", sourceURL: "https://archiveofourown.org/works/401"
        )
        s4Part1.ao3WorkID = 401
        s4Part1.ao3SeriesID = 4
        s4Part1.seriesPosition = 1
        s4Part1.rating = "General Audiences"
        s4Part1.isSaved = true
        s4Part1.isFinished = true
        context.insert(s4Part1)

        let s4Part2Saved = SavedWork(
            title: "Series 4 Part 2", author: "A", sourceURL: "https://archiveofourown.org/works/402"
        )
        s4Part2Saved.ao3WorkID = 402
        s4Part2Saved.rating = "General Audiences"
        s4Part2Saved.isSaved = true
        context.insert(s4Part2Saved)

        // An old local series position must not override the next part's cached AO3 ID.
        let stalePart = SavedWork(title: "Wrong Part", author: "A")
        stalePart.ao3WorkID = 403
        stalePart.ao3SeriesID = 4
        stalePart.seriesPosition = 2
        stalePart.rating = "General Audiences"
        stalePart.isSaved = true
        context.insert(stalePart)

        try context.save()

        let snapshots = [
            SavedSeriesSnapshot(ao3SeriesID: 1, title: "First Series", partCount: 2, isComplete: true, wordCount: 20_000, partWorkIDs: [101, 102]),
            SavedSeriesSnapshot(ao3SeriesID: 2, title: "Log Only Series", partCount: 2, isComplete: true, wordCount: 16_000, partWorkIDs: [201, 202]),
            SavedSeriesSnapshot(ao3SeriesID: 3, title: "Mixed Rating Series", partCount: 2, isComplete: true, wordCount: 30_000, partWorkIDs: [301, 302]),
            SavedSeriesSnapshot(ao3SeriesID: 4, title: "Saved Sequel Series", partCount: 2, isComplete: true, wordCount: 25_000, partWorkIDs: [401, 402])
        ]

        let allLiveWorks = [s1Part1, s3Part1, s3Part2Explicit, s4Part1, s4Part2Saved, stalePart]
        let mainScope = HomeReadingStats.insightsScope(
            .main, from: allLiveWorks, hideMature: true, revealed: false
        )
        let gathered = ReadingLogService.gatherInsights(
            for: oct,
            previousPeriod: nil,
            scope: mainScope,
            calendar: calendar,
            context: context,
            seriesSnapshots: snapshots,
            now: day(27)
        )

        let waitingItems = gathered.library.drillDownItems[.nextPartWaiting] ?? []
        #expect(gathered.library.seriesNextWaitingCount == 3)
        #expect(waitingItems.count == gathered.library.seriesNextWaitingCount)
        #expect(waitingItems == [
            .remoteNextPart(ao3WorkID: 102, seriesTitle: "First Series", partNumber: 2),
            .remoteNextPart(ao3WorkID: 202, seriesTitle: "Log Only Series", partNumber: 2),
            .saved(s4Part2Saved.id)
        ])

        s3Part2Explicit.isPendingDeletion = true
        try context.save()
        let afterDeletion = ReadingLogService.gatherInsights(
            for: oct, previousPeriod: nil,
            scope: HomeReadingStats.insightsScope(.main, from: allLiveWorks, hideMature: true, revealed: false),
            calendar: calendar, context: context, seriesSnapshots: snapshots, now: day(27)
        )
        #expect(afterDeletion.library.drillDownItems[.nextPartWaiting] == waitingItems)
    }

    @Test func openNextPartListUsesTheLiveSequelWhenSyncSavesIt() {
        let remote = ReadingLibraryInsights.DrillDownItem.remoteNextPart(
            ao3WorkID: 102, seriesTitle: "The Bath Letters", partNumber: 2
        )
        let gate = PrivacyGate()
        func resolve(_ works: [UUID: SavedWork]) -> [ReadingLibraryInsights.DrillDownItem] {
            InsightsRowPrivacy.nextWaitingItems(
                [remote], worksByID: works, gate: gate, hideMature: true, mode: .hide, includesHidden: false
            )
        }
        let sequel = SavedWork(title: "Part Two", author: "A", sourceURL: "https://archiveofourown.org/works/102")
        let works = [sequel.id: sequel]
        sequel.rating = "General Audiences"
        #expect(resolve([:]) == [remote])
        #expect(resolve(works) == [.saved(sequel.id)])
        sequel.rating = "Explicit"
        #expect(resolve(works).isEmpty)
    }

    // MARK: - P1 #6: Authors Drill-Down Includes Scoped Deleted Works

    @Test func authorsDrillDownIncludesDeletedHistoricalWorksMatchingTotals() {
        let queued = SavedWork(title: "Queued Live", author: "raw_pseud")
        queued.isQueuedForLater = true
        queued.verifiedAuthorIdentities = [
            AO3AuthorIdentity(route: AO3AuthorRoute(username: "live_writer")!)
        ]
        var queuedFact = fact(work: queued.id, at: day(2), words: 1_500, didFinish: true)
        queuedFact.authorAccounts = ["live_writer"]

        let deletedID = UUID()
        var deletedFact = fact(work: deletedID, at: day(3), words: 2_000, didFinish: true, fandom: "Persuasion")
        deletedFact.title = "Deleted Masterpiece"
        deletedFact.ao3WorkID = 801
        deletedFact.rating = "General Audiences"
        deletedFact.authorAccounts = ["deleted_writer"]

        let library = ReadingLibraryInsights.make(
            works: [],
            readingWorks: [queued],
            facts: [queuedFact, deletedFact],
            allFacts: [queuedFact, deletedFact],
            periodInterval: DateInterval(start: day(1, hour: 0), end: day(31, hour: 0)),
            calendar: calendar,
            now: day(27)
        )

        #expect(library.authors.map(\.name) == ["deleted_writer", "live_writer"])
        for author in library.authors {
            let items = library.drillDownItems[.author(author.name)] ?? []
            #expect(items.count == author.works)
        }
        let deletedItems = library.drillDownItems[.author("deleted_writer")] ?? []
        if case .historical(let historical) = deletedItems.first {
            #expect(historical.workID == deletedID)
            #expect(historical.title == "Deleted Masterpiece")
            #expect(historical.wordsRead == 2_000)
            #expect(historical.isFinished)
            #expect(historical.ao3WorkID == 801)
        } else {
            Issue.record("Expected an inert historical row for deleted_writer")
        }
    }

    // MARK: - P2 #1 & #3: Concealed Finished/Rereads Rows & Reread-In-Progress Visibility

    @Test func rereadInProgressShowsTimeShareAndConcealedRowsRequireReveal() {
        withoutBiometricGate {
            let gate = PrivacyGate()
            let work = SavedWork(
                title: "Second Read", author: "A", sourceURL: "https://archiveofourown.org/works/610"
            )
            work.rating = "Explicit"

            let s1 = UUID()
            let s2 = UUID()
            var firstFinish = fact(work: work.id, at: day(2, month: 9), minutes: 30, words: 5_000, didFinish: true)
            firstFinish.sessionID = s1
            var secondInProgress = fact(work: work.id, at: day(5, month: 10), minutes: 20, words: 2_000, didFinish: false)
            secondInProgress.sessionID = s2

            let oct = DateInterval(start: day(1, month: 10, hour: 0), end: day(1, month: 11, hour: 0))
            let habits = ReadingHabitsInsights.make(
                works: [work],
                facts: [secondInProgress],
                allFacts: [firstFinish, secondInProgress],
                periodInterval: oct,
                calendar: calendar,
                now: day(10, month: 10)
            )
            #expect(habits.rereads.isEmpty)
            #expect(habits.rereadTimeShare == 1.0)
            #expect(HabitsRereadsCard.shouldShow(
                rereads: habits.rereads, rereadTimeShare: habits.rereadTimeShare,
                works: [work.id: work], gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(!HabitsRereadsCard.shouldShow(
                rereads: [], rereadTimeShare: 0,
                works: [:], gate: gate, hideMature: true, mode: .obscure
            ))

            // Completed mature reread and finish conceal in Blur mode until revealed.
            let completion = ReadingInsights.FinishedCompletion(
                workID: work.id, title: work.title, fandom: "Persuasion",
                wordCount: 5_000, finishedOn: day(2, month: 9), finishCount: 2,
                rating: "Explicit", ao3WorkID: 610
            )
            let reread = ReadingHabitsInsights.RereadWork(
                id: work.id, title: work.title, fandom: "Persuasion",
                totalWordsAcrossReads: 10_000, finishCount: 2, rating: "Explicit", ao3WorkID: 610
            )
            #expect(InsightsRowPrivacy.isConcealed(
                completion: completion, liveWork: work, gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(InsightsRowPrivacy.isConcealed(
                reread: reread, liveWork: work, gate: gate, hideMature: true, mode: .obscure
            ))
            gate.reveal(work)
            #expect(!InsightsRowPrivacy.isConcealed(
                completion: completion, liveWork: work, gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(!InsightsRowPrivacy.isConcealed(
                reread: reread, liveWork: work, gate: gate, hideMature: true, mode: .obscure
            ))
            gate.clearReveals()
            #expect(InsightsRowPrivacy.isConcealed(
                completion: completion, liveWork: work, gate: gate, hideMature: true, mode: .obscure
            ))
            #expect(InsightsRowPrivacy.isConcealed(
                reread: reread, liveWork: work, gate: gate, hideMature: true, mode: .obscure
            ))
        }
    }

    // MARK: - P2 #4: Unified 04:00 Reading-Day Clock for Chart Cutoff, Elapsed Days, and Streak

    @Test func chartCutoffElapsedDaysAndStreakShareTheFourAmReadingDayClock() throws {
        let oct = DateInterval(start: day(1, month: 10, hour: 0), end: day(1, month: 11, hour: 0))
        let oct1Sitting = fact(at: day(1, month: 10, hour: 21), words: 4_000)

        // At 02:00 on Oct 2, the reading day is still Oct 1: 1 bar, divisor 1, streak 1.
        let oct2AtTwoAm = day(2, month: 10, hour: 2)
        let rangeBeforeFour = try #require(ReadingInsights.chartDays(for: oct, now: oct2AtTwoAm, calendar: calendar))
        let insightsBeforeFour = ReadingInsights.make(facts: [oct1Sitting], dayRange: rangeBeforeFour, calendar: calendar)
        let elapsedBeforeFour = ReadingInsights.elapsedDays(
            for: .month, referenceDate: day(1, month: 10), now: oct2AtTwoAm, calendar: calendar
        )
        #expect(insightsBeforeFour.dailyWords.count == 1)
        #expect(elapsedBeforeFour == 1)
        #expect(ReadingInsights.averageWordsPerDay(insightsBeforeFour.dailyWords, elapsedDays: elapsedBeforeFour) == 4_000)
        #expect(ReadingInsights.currentStreak(of: [oct1Sitting], now: oct2AtTwoAm, calendar: calendar) == 1)
        #expect(ReadingInsights.nextReadingDayBoundary(after: oct2AtTwoAm, calendar: calendar) == day(2, month: 10, hour: 4))

        // At 04:00 on Oct 2, the reading day advances to Oct 2: 2 bars, divisor 2, reload key changes.
        let oct2AtFourAm = day(2, month: 10, hour: 4)
        let rangeAtFour = try #require(ReadingInsights.chartDays(for: oct, now: oct2AtFourAm, calendar: calendar))
        let insightsAtFour = ReadingInsights.make(facts: [oct1Sitting], dayRange: rangeAtFour, calendar: calendar)
        let elapsedAtFour = ReadingInsights.elapsedDays(
            for: .month, referenceDate: day(1, month: 10), now: oct2AtFourAm, calendar: calendar
        )
        #expect(insightsAtFour.dailyWords.count == 2)
        #expect(elapsedAtFour == 2)
        #expect(ReadingInsights.averageWordsPerDay(insightsAtFour.dailyWords, elapsedDays: elapsedAtFour) == 2_000)

        let keyBefore = InsightsReloadKey.make(
            range: "month", referenceDate: day(1), hideMature: true, revealAll: false,
            includeHidden: false, countRereads: true, countReadAloud: true,
            askAboutUntouched: true, untouchedDays: 21, optionsRevision: 0,
            libraryCount: 1, libraryDigest: "d",
            readingDay: ReadingInsights.currentReadingDay(at: oct2AtTwoAm, calendar: calendar)
        )
        let keyAfter = InsightsReloadKey.make(
            range: "month", referenceDate: day(1), hideMature: true, revealAll: false,
            includeHidden: false, countRereads: true, countReadAloud: true,
            askAboutUntouched: true, untouchedDays: 21, optionsRevision: 0,
            libraryCount: 1, libraryDigest: "d",
            readingDay: ReadingInsights.currentReadingDay(at: oct2AtFourAm, calendar: calendar)
        )
        #expect(keyBefore != keyAfter)
    }

    // MARK: - P2 #5: Zero-Word Visits Excluded from Where the Words Went & Unattributed Separate

    @Test func zeroWordVisitsDoNotInflateFandomCountAndUnattributedWordsStaySeparate() {
        var facts = ["A", "B", "C", "D"].enumerated().map { index, name in
            fact(at: day(index + 1), words: 1_000 * (index + 1), fandom: name)
        }
        // Fifth fandom opened with 0 net words read: must neither increment header nor add "1 other fandom".
        facts.append(fact(at: day(6), words: 0, fandom: "ZeroWordFandom"))

        let fourFandomInsights = ReadingInsights.make(facts: facts, calendar: calendar)
        #expect(fourFandomInsights.distinctFandomCount == 4)
        #expect(fourFandomInsights.fandomWordsShares.count == 4)
        #expect(fourFandomInsights.fandomWordsShares.filter(\.isRemainder).isEmpty)

        // Add four more positive-word fandoms (8 named total) plus unattributed words:
        // Folded fandoms and words whose fandom is unknown stay separate.
        for (offset, name) in ["E", "F", "G", "H"].enumerated() {
            facts.append(fact(at: day(10 + offset), words: 500, fandom: name))
        }
        facts.append(fact(at: day(20), words: 1_500, fandom: ""))

        let eightFandomInsights = ReadingInsights.make(facts: facts, calendar: calendar)
        #expect(eightFandomInsights.distinctFandomCount == 8)
        #expect(eightFandomInsights.fandomWordsShares.map(\.name) == [
            "D", "C", "B", "A", "4 other fandoms", "Fandom not recorded"
        ])
    }

    // MARK: - Sittings: Median Chapters Extracted from Real Spans & Merged Sittings

    @Test func chaptersEachExtractsSpansFromSessionsAndTakesTheMedian() {
        let workID = UUID()
        let spans = [(0, 0), (1, 1), (2, 3), (0, 9)] // 1, 1, 2, 10 chapters entered
        let sessions = spans.enumerated().map { index, pair in
            ReadingSession(
                workID: workID,
                startedAt: day(index + 1),
                endedAt: day(index + 1, hour: 12, minute: 30),
                durationSeconds: 1_800,
                startSpineIndex: pair.0,
                lastSpineIndex: pair.1
            )
        }
        let figure = InsightsProvenance.chapterTiming(sessions: sessions)
        #expect(figure.chapterSpansMeasured == 4)
        #expect(figure.chaptersEntered == 14)
        #expect(figure.averageChaptersEach == 3.5)
        #expect(figure.medianChaptersEach == 1.5)
    }

    @Test func typicalSittingCountsJoinedVisitsAsOneSitting() {
        let facts = [
            fact(at: day(1, hour: 12), minutes: 10),
            fact(at: day(1, hour: 12, minute: 14), minutes: 10),
            fact(at: day(2), minutes: 30)
        ]
        let insights = ReadingInsights.make(facts: facts, calendar: calendar)
        #expect(insights.sittingsCount == 2)
        #expect(InsightsBoardCopy.paceDetail(isCharacters: false) == "words an hour")
    }

    // MARK: - P2 #6: Fandom Timeline New This Year & First Year of Log

    @Test func fandomTimelineSupportsPriorYearBaselineAndLaterMonthInFirstYear() {
        let multiYearFacts = [
            fact(at: day(10, month: 12, year: 2025), fandom: "Persuasion"),
            fact(at: day(3, month: 2, year: 2026), fandom: "Persuasion"),
            fact(at: day(8, month: 7, year: 2026), fandom: "Jane Eyre")
        ]
        let afterPriorYear = ReadingHabitsInsights.newThisYear(
            lanes: ["Persuasion", "Jane Eyre"], allFacts: multiYearFacts, year: 2026, calendar: calendar
        )
        #expect(afterPriorYear == ReadingHabitsInsights.NewFandom(name: "Jane Eyre", month: 7, isFirstYearOfLog: false))
        #expect(InsightsBoardCopy.newThisYearLine(
            fandom: "Jane Eyre", month: 7, isCurrentYear: true, year: 2026,
            isFirstYearOfLog: false, calendar: calendar, locale: Locale(identifier: "en_US")
        ) == "New this year: Jane Eyre, from July")

        // First year of the log: logging began in February ("Persuasion"), "Jane Eyre" began in July.
        let firstYearFacts = Array(multiYearFacts.dropFirst())
        let firstYearNew = ReadingHabitsInsights.newThisYear(
            lanes: ["Persuasion", "Jane Eyre"], allFacts: firstYearFacts, year: 2026, calendar: calendar
        )
        #expect(firstYearNew == ReadingHabitsInsights.NewFandom(name: "Jane Eyre", month: 7, isFirstYearOfLog: true))
        #expect(InsightsBoardCopy.newThisYearLine(
            fandom: "Jane Eyre", month: 7, isCurrentYear: true, year: 2026,
            isFirstYearOfLog: true, calendar: calendar, locale: Locale(identifier: "en_US")
        ) == "First recorded: Jane Eyre, from July")

        // Fandoms read in the log's very first month are not called new.
        #expect(ReadingHabitsInsights.newThisYear(
            lanes: ["Persuasion"], allFacts: firstYearFacts, year: 2026, calendar: calendar
        ) == nil)
    }

    // MARK: - P2 #7 & Status Drill-Downs: WIP Freshness & Library Rows

    @Test func wipFreshnessRequiresAnAO3UpdateDateRegardlessOfChapterCount() {
        let updatedWIP = SavedWork(title: "Updated", author: "A")
        updatedWIP.isComplete = false
        updatedWIP.chapters = "5/10"
        updatedWIP.dateUpdated = "2026-10-01"

        let multiChapterNoUpdate = SavedWork(title: "Multi Unrefreshed", author: "A")
        multiChapterNoUpdate.isComplete = false
        multiChapterNoUpdate.chapters = "3/10"
        multiChapterNoUpdate.datePublished = "2024-01-10"

        let singleChapterWIP = SavedWork(title: "Single Chapter WIP", author: "A")
        singleChapterWIP.isComplete = false
        singleChapterWIP.chapters = "1/?"
        singleChapterWIP.datePublished = "2026-09-15"

        let freshness = ReadingInsights.wipFreshness(
            works: [updatedWIP, multiChapterNoUpdate, singleChapterWIP],
            now: day(27),
            calendar: calendar
        )
        #expect(freshness.active == 1)
        #expect(freshness.dormant == 0)
        #expect(freshness.notChecked == 2)
        #expect(freshness.total == 3)
    }

    @Test func eachStatusRowOpensTheWorksItCounts() {
        let finished = SavedWork(title: "F", author: "A")
        finished.isFinished = true
        let later = SavedWork(title: "L", author: "A")
        later.isQueuedForLater = true
        let library = ReadingLibraryInsights.make(
            works: [finished, later], facts: [],
            periodInterval: DateInterval(start: day(1), end: day(28)), calendar: calendar, now: day(27)
        )
        #expect(library.drillDowns[.finished] == [finished.id])
        #expect(library.drillDownItems[.finished] == [.saved(finished.id)])
        #expect(library.drillDowns[.finished]?.count == library.statuses.finishedCount)
        #expect((library.drillDowns[.savedForLater] ?? []).count == library.statuses.savedForLaterCount)
    }

    // MARK: - P2 #8: Stopped Eligibility & Editing an Existing Stop

    @Test func stoppedReadingRequiresStartedWorkAndEditingPreservesOriginalStopDate() {
        let untouched = SavedWork(title: "Untouched", author: "A")
        #expect(!InsightsStoppedSheet.canOfferStoppedReading(for: untouched))

        let started = SavedWork(title: "Started", author: "A")
        started.lastReadDate = day(5)
        #expect(InsightsStoppedSheet.canOfferStoppedReading(for: started))
        #expect(InsightsStoppedSheet.menuTitle(for: started) == "Stopped Reading?…")
        #expect(InsightsStoppedSheet.primaryActionTitle(for: started) == "Mark as Stopped")

        let septemberStop = day(12, month: 9)
        started.recordStopped(reason: "tooLong", tag: "", note: "Paused in Sep", at: septemberStop)
        #expect(started.stoppedAt == septemberStop)
        #expect(InsightsStoppedSheet.canOfferStoppedReading(for: started))
        #expect(InsightsStoppedSheet.menuTitle(for: started) == "Edit Stopped Reason…")
        #expect(InsightsStoppedSheet.primaryActionTitle(for: started) == "Save")

        // Editing the reason/note in October preserves September's `stoppedAt`.
        let octoberEdit = day(20, month: 10)
        started.recordStopped(reason: "tagDealbreaker", tag: "Slow Burn", note: "Updated note", at: octoberEdit)
        #expect(started.stoppedAt == septemberStop)
        #expect(started.statusChangedAt == octoberEdit)
        #expect(started.stopReasonRaw == "tagDealbreaker")
        #expect(started.stopTag == "Slow Burn")
        #expect(started.stopNote == "Updated note")

        let finished = SavedWork(title: "Done", author: "A")
        finished.lastReadDate = day(6)
        finished.isFinished = true
        #expect(!InsightsStoppedSheet.canOfferStoppedReading(for: finished))

        #expect(InsightsStoppedSheet.Draft.asksForTag(reason: "tagDealbreaker"))
        #expect(!InsightsStoppedSheet.Draft.asksForTag(reason: "lostInterest"))
        #expect(!InsightsStoppedSheet.Draft.asksForTag(reason: ""))
    }

    @Test func theCurrentStreakEndsTodayOrYesterday() {
        let oct1 = fact(at: day(1, month: 10, hour: 12))
        let oct2 = fact(at: day(2, month: 10, hour: 12))
        let oct3 = fact(at: day(3, month: 10, hour: 12))
        #expect(ReadingInsights.currentStreak(of: [oct1, oct2, oct3], now: day(3, month: 10, hour: 15), calendar: calendar) == 3)
        #expect(ReadingInsights.currentStreak(of: [oct1, oct2, oct3], now: day(4, month: 10, hour: 15), calendar: calendar) == 3)
        #expect(ReadingInsights.currentStreak(of: [oct1, oct2, oct3], now: day(5, month: 10, hour: 15), calendar: calendar) == 0)
        let oct3Noon = fact(at: day(3, month: 10, hour: 12))
        let oct4ThreeAm = fact(at: day(4, month: 10, hour: 3))
        #expect(ReadingInsights.currentStreak(of: [oct3Noon, oct4ThreeAm], now: day(4, month: 10, hour: 15), calendar: calendar) == 1)
        #expect(ReadingInsights.currentStreak(of: [], now: day(3, month: 10, hour: 15), calendar: calendar) == 0)
    }

    @Test func theStreakFooterNamesTheCurrentRunOnlyWhenThereIsOne() {
        #expect(InsightsBoardCopy.streakFooter(longest: 11, current: 1) == "Longest streak 11 days · now 1 day")
        #expect(InsightsBoardCopy.streakFooter(longest: 11, current: nil) == "Longest streak 11 days")
        #expect(InsightsBoardCopy.streakFooter(longest: 11, current: 0) == "Longest streak 11 days")
        #expect(InsightsBoardCopy.streakFooter(longest: 1, current: 3) == "Longest streak 1 day · now 3 days")
    }

    @Test func aYearAveragesOverElapsedDaysNotReadingDays() {
        let now = day(1, month: 3, year: 2026, hour: 12)
        let jan15 = day(15, month: 1, year: 2026)
        let elapsed = ReadingInsights.elapsedDays(for: .year, referenceDate: jan15, now: now, calendar: calendar)
        #expect(elapsed == 60)
        let readingDays: [ReadingInsights.DailyWordsBucket] = [
            ReadingInsights.DailyWordsBucket(date: day(1, month: 1, year: 2026), dayNumber: 1, words: 3_000, isMax: false, hasReading: true),
            ReadingInsights.DailyWordsBucket(date: day(1, month: 2, year: 2026), dayNumber: 32, words: 3_000, isMax: false, hasReading: true)
        ]
        #expect(ReadingInsights.averageWordsPerDay(readingDays, elapsedDays: elapsed) == 100.0)
        #expect(ReadingInsights.elapsedDays(for: .year, referenceDate: day(1, month: 6, year: 2025), now: now, calendar: calendar) == 365)
        #expect(ReadingInsights.elapsedDays(for: .year, referenceDate: day(1, month: 1, year: 2027), now: now, calendar: calendar) == 0)
        #expect(ReadingInsights.averageWordsPerDay([], elapsedDays: 0) == 0)
    }

    #if os(iOS)
    // MARK: - T-621 Hosted Wiring Tests

    private func withDefaults(_ overrides: [String: Any], body: () async throws -> Void) async throws {
        var previous: [String: Any?] = [:]
        for (key, value) in overrides {
            previous[key] = UserDefaults.standard.object(forKey: key)
            UserDefaults.standard.set(value, forKey: key)
        }
        defer {
            for (key, oldValue) in previous {
                if let oldValue {
                    UserDefaults.standard.set(oldValue, forKey: key)
                } else {
                    UserDefaults.standard.removeObject(forKey: key)
                }
            }
        }
        try await body()
    }

    private func makeHostedRoot<Content: View>(
        _ content: Content,
        container: ModelContainer,
        gate: PrivacyGate
    ) -> AnyView {
        AnyView(
            content
                .environment(ThemeManager())
                .environment(gate)
                .environment(AppRouter())
                .environment(DownloadQueue())
                .modelContainer(container)
        )
    }

    private func findFirstEditableTextView(in root: UIView) -> UIView? {
        if let textView = root as? UITextView, textView.isEditable, !textView.isHidden { return textView }
        if let textField = root as? UITextField, textField.isEnabled, !textField.isHidden { return textField }
        for subview in root.subviews {
            if let found = findFirstEditableTextView(in: subview) { return found }
        }
        return nil
    }

    @Test func deletedLocalWorkStaysUncoveredAndAdultCoverRevealsSingleRowOnly() async throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let gate = PrivacyGate()

        try await withDefaults([
            "requireBiometricToReveal": false,
            "hideMatureContent": true,
            "matureContentMode": MaturePrivacyMode.obscure.rawValue
        ]) {
            let localBlankID = UUID()
            let firstAdultID = UUID()
            let secondAdultID = UUID()
            let completions = [
                ReadingInsights.FinishedCompletion(
                    workID: localBlankID, title: "My Personal EPUB", fandom: "Original",
                    wordCount: 4_200, finishedOn: day(10), finishCount: 1,
                    rating: "", ao3WorkID: nil, sourceURL: ""
                ),
                ReadingInsights.FinishedCompletion(
                    workID: firstAdultID, title: "First Deleted Mature", fandom: "Original",
                    wordCount: 8_100, finishedOn: day(11), finishCount: 1,
                    rating: "Explicit", ao3WorkID: nil, sourceURL: ""
                ),
                ReadingInsights.FinishedCompletion(
                    workID: secondAdultID, title: "Second Deleted Mature", fandom: "Original",
                    wordCount: 9_300, finishedOn: day(12), finishCount: 1,
                    rating: "Explicit", ao3WorkID: nil, sourceURL: ""
                )
            ]

            let host = try SweepWindow(root: makeHostedRoot(
                NavigationStack {
                    ScrollView {
                        FinishedInPeriodSection(
                            completions: completions,
                            worksByID: [:],
                            discreetMode: false,
                            includesHidden: true
                        )
                    }
                },
                container: container,
                gate: gate
            ))
            defer { host.close() }

            let initial = try await host.read(
                until: "My Personal EPUB", alsoContaining: "Reveal hidden mature work", attempts: 12
            )
            #expect(initial.contains("My Personal EPUB"))
            #expect(!initial.contains("First Deleted Mature"))
            #expect(!initial.contains("Second Deleted Mature"))
            #expect(!initial.contains("Show All Mature Works"))
            #expect(initial.contains("Reveal hidden mature work"))

            let tapped = try await host.activate("Reveal hidden mature work")
            #expect(tapped)

            let afterReveal = try await host.read(until: "First Deleted Mature", attempts: 10)
            #expect(!gate.revealAll)
            #expect(gate.revealedIDs == [firstAdultID])
            #expect(afterReveal.contains("First Deleted Mature"))
            #expect(!afterReveal.contains("Second Deleted Mature"))
        }
    }

    @Test func standaloneStoppedSheetPresentersRespectStoredDiscreetMode() async throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let gate = PrivacyGate()

        let work = SavedWork(
            title: "Letters Never Sent",
            author: "quietharbor",
            sourceURL: "https://archiveofourown.org/works/401"
        )
        work.rating = "General Audiences"
        work.workFandoms = ["Persuasion"]
        work.workWarnings = ["Major Character Death"]
        work.workFreeforms = ["Slow Burn"]
        work.chapters = "7/12"
        work.lastSpineIndex = 6
        work.lastReadDate = day(10)
        work.readiumLocator = #"{"href":"ch7.xhtml","title":"Anne and Frederick","locations":{"totalProgression":0.58}}"#
        context.insert(work)
        try context.save()

        try await withDefaults([
            InsightsOptions.Keys.discreetMode: true,
            "hideMatureContent": true
        ]) {
            let detailSheet = WorkDetailView.stoppedSheet(for: work, remote: nil)
            let detailHost = try SweepWindow(root: makeHostedRoot(detailSheet, container: container, gate: gate))
            let detailSurface = try await detailHost.read(until: "Work A", attempts: 12)
            detailHost.close()
            #expect(detailSurface.contains("Work A"))
            #expect(detailSurface.contains("Fandom A"))
            #expect(detailSurface.contains("Chapter 7 of 12"))
            #expect(!detailSurface.contains("Letters Never Sent"))
            #expect(!detailSurface.contains("Persuasion"))
            #expect(!detailSurface.contains("Anne and Frederick"))

            let menuSheet = LocalWorkContextMenuModifier(work: work).stoppedSheet()
            let menuHost = try SweepWindow(root: makeHostedRoot(menuSheet, container: container, gate: gate))
            let menuSurface = try await menuHost.read(until: "Work A", attempts: 12)
            menuHost.close()
            #expect(menuSurface.contains("Work A"))
            #expect(menuSurface.contains("Fandom A"))
            #expect(menuSurface.contains("Chapter 7 of 12"))
            #expect(!menuSurface.contains("Letters Never Sent"))
            #expect(!menuSurface.contains("Persuasion"))
            #expect(!menuSurface.contains("Anne and Frederick"))
        }
    }

    @Test func drillDownListSwitchesBetweenSensitiveWorkRowAndDiscreetRows() async throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let gate = PrivacyGate()

        let general = SavedWork(
            title: "Letters Never Sent",
            author: "quietharbor",
            sourceURL: "https://archiveofourown.org/works/401"
        )
        general.rating = "General Audiences"
        general.workFandoms = ["Persuasion"]
        general.wordCount = 21_880
        general.chapters = "12/12"
        general.summary = "Unique ledger summary marker."
        general.isFavorite = true
        context.insert(general)

        let adult = SavedWork(
            title: "Secret Explicit Work",
            author: "hidden_writer",
            sourceURL: "https://archiveofourown.org/works/402"
        )
        adult.rating = "Explicit"
        adult.workFandoms = ["Jane Eyre"]
        context.insert(adult)
        try context.save()

        var builder = InsightsDiscreetMasker.Builder()
        builder.registerWork(id: general.id, title: general.title)
        builder.registerFandom("Persuasion")
        builder.registerAuthor("quietharbor")
        let masker = builder.build()

        let route = InsightsWorkListRoute(
            title: "Finished",
            items: [.saved(general.id), .saved(adult.id)]
        )
        let worksByID = [general.id: general, adult.id: adult]

        // Discreet Mode OFF: draws SensitiveWorkRow (with favorite mark + raw metadata) and cover for Explicit.
        try await withDefaults([
            InsightsOptions.Keys.discreetMode: false,
            "hideMatureContent": true,
            "matureContentMode": MaturePrivacyMode.obscure.rawValue
        ]) {
            let host = try SweepWindow(root: makeHostedRoot(
                NavigationStack {
                    InsightsWorkListView(route: route, worksByID: worksByID, discreetMasker: masker)
                },
                container: container,
                gate: gate
            ))
            defer { host.close() }

            let surface = try await host.read(
                until: "Letters Never Sent", alsoContaining: "Unique ledger summary marker.", attempts: 12
            )
            #expect(surface.contains("Letters Never Sent"))
            #expect(surface.contains("quietharbor"))
            // SensitiveWorkRow (.ledger) renders the work's summary; drillDownMetadataRow never does.
            #expect(surface.contains("Unique ledger summary marker."))
            #expect(surface.contains("Reveal hidden mature work"))
            #expect(!surface.contains("Secret Explicit Work"))
        }

        // Discreet Mode ON: masks saved rows instead of drawing SensitiveWorkRow, still conceals Explicit.
        try await withDefaults([
            InsightsOptions.Keys.discreetMode: true,
            "hideMatureContent": true,
            "matureContentMode": MaturePrivacyMode.obscure.rawValue
        ]) {
            let host = try SweepWindow(root: makeHostedRoot(
                NavigationStack {
                    InsightsWorkListView(route: route, worksByID: worksByID, discreetMasker: masker)
                },
                container: container,
                gate: gate
            ))
            defer { host.close() }

            let surface = try await host.read(until: "Work A", attempts: 12)
            #expect(surface.contains("Work A"))
            #expect(surface.contains("Fandom A"))
            #expect(surface.contains("Author A"))
            #expect(surface.contains("Reveal hidden mature work"))
            #expect(!surface.contains("Letters Never Sent"))
            #expect(!surface.contains("quietharbor"))
            #expect(!surface.contains("Persuasion"))
            #expect(!surface.contains("Unique ledger summary marker."))
            #expect(!surface.contains("Secret Explicit Work"))
        }
    }

    @Test func hostedStoppedSheetConcealsOnRelockAndSyncAndSaveStatusBlocksStaleTap() async throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext

        try await withDefaults([
            "requireBiometricToReveal": false,
            "hideMatureContent": true,
            InsightsOptions.Keys.discreetMode: false
        ]) {
            // 1. Account change while open: stale tap on "Mark as Stopped" before teardown is blocked by saveStatus,
            // and the next render conceals the sheet body.
            let gate = PrivacyGate()
            gate.noteSignedInAccount("reader_one")

            let work = SavedWork(
                title: "Revealed Mature",
                author: "Writer",
                sourceURL: "https://archiveofourown.org/works/777"
            )
            work.rating = "Explicit"
            work.lastReadDate = day(10)
            context.insert(work)
            try context.save()
            gate.reveal(work)

            let host = try SweepWindow(root: makeHostedRoot(
                InsightsStoppedSheet(work: work) {},
                container: container,
                gate: gate
            ))
            let beforeRelock = try await host.read(until: "Mark as Stopped", attempts: 12)
            #expect(beforeRelock.contains("Revealed Mature"))
            let staleSaveButton = try #require(
                beforeRelock.buttons["Mark as Stopped"]?.first ?? beforeRelock.named["Mark as Stopped"]?.first
            )

            // Relock synchronously and fire the already-captured button before SwiftUI tears it down.
            gate.noteSignedInAccount("reader_two")
            _ = staleSaveButton.accessibilityActivate()
            #expect(work.insightsReadingStatus != .stopped)

            let afterRelock = try await host.read(until: "Hidden mature work", attempts: 12)
            host.close()
            #expect(afterRelock.contains("Hidden mature work"))
            #expect(!afterRelock.contains("Revealed Mature"))
            #expect(!afterRelock.contains("Mark as Stopped"))

            // 2. Sync re-rating a General work to Explicit while open blocks stale saveStatus and conceals body.
            let syncedWork = SavedWork(title: "Synced Story", author: "Writer")
            syncedWork.rating = "General Audiences"
            syncedWork.lastReadDate = day(11)
            context.insert(syncedWork)
            try context.save()

            let syncHost = try SweepWindow(root: makeHostedRoot(
                InsightsStoppedSheet(work: syncedWork) {},
                container: container,
                gate: gate
            ))
            let beforeSync = try await syncHost.read(until: "Mark as Stopped", attempts: 12)
            let staleSyncSave = try #require(
                beforeSync.buttons["Mark as Stopped"]?.first ?? beforeSync.named["Mark as Stopped"]?.first
            )

            syncedWork.rating = "Explicit"
            _ = staleSyncSave.accessibilityActivate()
            #expect(syncedWork.insightsReadingStatus != .stopped)

            let afterSync = try await syncHost.read(until: "Hidden mature work", attempts: 12)
            syncHost.close()
            #expect(afterSync.contains("Hidden mature work"))
            #expect(!afterSync.contains("Synced Story"))

            // 3. Control: an allowed tap on "Mark as Stopped" actually runs saveStatus and saves .stopped.
            let allowedWork = SavedWork(title: "Allowed Story", author: "Writer")
            allowedWork.rating = "General Audiences"
            allowedWork.lastReadDate = day(12)
            context.insert(allowedWork)
            try context.save()

            let allowedHost = try SweepWindow(root: makeHostedRoot(
                InsightsStoppedSheet(work: allowedWork) {},
                container: container,
                gate: gate
            ))
            let allowedSurface = try await allowedHost.read(until: "Mark as Stopped", attempts: 12)
            let allowedSave = try #require(
                allowedSurface.buttons["Mark as Stopped"]?.first ?? allowedSurface.named["Mark as Stopped"]?.first
            )
            _ = allowedSave.accessibilityActivate()
            try await Task.sleep(for: .milliseconds(80))
            allowedHost.close()
            #expect(allowedWork.insightsReadingStatus == .stopped)
        }
    }

    @Test func insightsLibraryTabShowsAndOpensStorageLink() async throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let gate = PrivacyGate()

        let work = SavedWork(
            title: "Library Sample",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/505"
        )
        work.rating = "General Audiences"
        work.wordCount = 5_000
        context.insert(work)
        try context.save()

        try await withDefaults([
            "hideMatureContent": true,
            InsightsOptions.Keys.discreetMode: false
        ]) {
            let host = try SweepWindow(root: makeHostedRoot(
                NavigationStack {
                    ReadingInsightsView(libraryWorks: [work])
                },
                container: container,
                gate: gate
            ))
            defer { host.close() }

            _ = try await host.read(until: "Library", attempts: 12)
            let switched = try await host.activate("Library")
            #expect(switched)

            let librarySurface = try await host.read(
                until: "Storage and Library Health", attempts: 15, scrolling: true
            )
            #expect(librarySurface.contains("Storage and Library Health"))

            let openedStorage = try await host.activate("Storage and Library Health")
            #expect(openedStorage)

            let storageSurface = try await host.read(until: "Check Availability", attempts: 15, scrolling: true)
            #expect(storageSurface.contains("Storage"))
            #expect(storageSurface.contains("Check Availability"))
        }
    }

    @Test func standaloneStoppedSheetCachesDiscreetMaskerAcrossPrivateNoteKeystrokes() async throws {
        let container = try makeContainer()
        defer { withExtendedLifetime(container) {} }
        let context = container.mainContext
        let gate = PrivacyGate()

        let work = SavedWork(
            title: "Letters Never Sent",
            author: "quietharbor",
            sourceURL: "https://archiveofourown.org/works/401"
        )
        work.rating = "General Audiences"
        work.workFandoms = ["Persuasion"]
        work.workFreeforms = ["Slow Burn", "Pining"]
        work.lastReadDate = day(10)
        context.insert(work)

        // Two freeforms aliased to one canonical tag so the cached alias-resolved masker
        // differs visibly from an alias-free fallback (both resolve to "Tag A").
        context.insert(TagAlias(name: "Slow Burn", canonicalName: "Burn", kind: .freeform))
        context.insert(TagAlias(name: "Pining", canonicalName: "Burn", kind: .freeform))
        try context.save()

        try await withDefaults([
            InsightsOptions.Keys.discreetMode: true,
            "hideMatureContent": true
        ]) {
            var buildCount = 0
            var sheet = InsightsStoppedSheet(work: work) {}
            sheet.maskerBuilder = { targetWork, modelContext in
                buildCount += 1
                return InsightsStoppedSheet.makeStandaloneMasker(for: targetWork, in: modelContext)
            }

            let host = try SweepWindow(root: makeHostedRoot(sheet, container: container, gate: gate))
            defer { host.close() }

            _ = try await host.read(until: "Work A", attempts: 12)
            #expect(buildCount == 1)

            // Open the Which Tag section to confirm alias-resolved masking matches makeStandaloneMasker.
            let selectedDealbreaker = try await host.activate("Tag Dealbreaker")
            #expect(selectedDealbreaker)
            let tagSurface = try await host.read(until: "Tag A", attempts: 10)
            #expect(tagSurface.contains("Work A"))
            #expect(tagSurface.contains("Fandom A"))
            #expect(tagSurface.contains("Tag A"))
            #expect(!tagSurface.contains("Tag B"))
            #expect(!tagSurface.contains("Slow Burn"))
            #expect(!tagSurface.contains("Pining"))
            #expect(!tagSurface.contains("Letters Never Sent"))
            #expect(buildCount == 1)

            // Type multiple keystrokes into Private Note; each keystroke re-evaluates body.
            let editable = try #require(findFirstEditableTextView(in: host.window))
            for char in ["a", "b", "c", "d", "e"] {
                if let textView = editable as? UITextView {
                    textView.insertText(char)
                } else if let textField = editable as? UITextField {
                    textField.insertText(char)
                    textField.sendActions(for: .editingChanged)
                }
                try await Task.sleep(for: .milliseconds(30))
            }

            let afterTyping = try await host.read(until: "abcde", attempts: 10)
            #expect(afterTyping.contains("abcde"))
            #expect(buildCount == 1)
        }
    }
    #endif
}
