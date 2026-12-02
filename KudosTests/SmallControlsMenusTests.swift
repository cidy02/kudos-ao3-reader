import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Pure logic added in T-603 across queue rows, queue tag management, series
/// part numbers, AO3 account list links, and the in-app web browser.
@MainActor
struct SmallControlsMenusTests {
    // MARK: - Queue.dc.html

    @Test func queueOfflineRowLabelMatchesDownloadState() {
        #expect(ReadingQueueBrowserView.offlineRowLabel(isDownloaded: true) == "Offline")
        #expect(ReadingQueueBrowserView.offlineRowLabel(isDownloaded: false) == "Not downloaded")
    }

    @Test func queueMoveStepAvailabilityRespectsBounds() {
        let single = ReadingQueueBrowserView.moveStepAvailability(index: 0, count: 1)
        #expect(!single.up && !single.down)

        let first = ReadingQueueBrowserView.moveStepAvailability(index: 0, count: 3)
        #expect(!first.up && first.down)

        let middle = ReadingQueueBrowserView.moveStepAvailability(index: 1, count: 3)
        #expect(middle.up && middle.down)

        let last = ReadingQueueBrowserView.moveStepAvailability(index: 2, count: 3)
        #expect(last.up && !last.down)

        let missing = ReadingQueueBrowserView.moveStepAvailability(index: nil, count: 3)
        #expect(!missing.up && !missing.down)
    }

    // MARK: - Queues.dc.html

    @Test func allQueuesTagManagerCountsAndRemovesOnlyFromQueues() throws {
        let context = try makeContext()
        let first = ReadingQueueService.createQueue(named: "Train", in: context)
        let second = ReadingQueueService.createQueue(named: "Night", in: context)
        let work = SavedWork(title: "Small Gods", author: "hearthwitch")
        context.insert(work)

        let tag = try #require(first.addTag(named: "fluff", in: context))
        _ = second.addTag(named: "fluff", in: context)
        work.tags.append(tag)

        let counts = QueueTagManagerView.queueCountsByTag(in: [first, second])
        #expect(counts[tag.persistentModelID] == 2)
        #expect(QueueTagManagerView.allQueuesTally(tagCount: 0, queueCount: 2) == "No tags on your queues yet")
        #expect(QueueTagManagerView.allQueuesTally(tagCount: 1, queueCount: 2) == "1 tag across 2 queues")
        #expect(QueueTagManagerView.allQueuesTally(tagCount: 3, queueCount: 1) == "3 tags across 1 queue")

        QueueTagManagerView.removeTagFromQueues(tag, in: [first, second])
        #expect(first.tags.isEmpty)
        #expect(second.tags.isEmpty)
        #expect(work.tags.contains { $0.persistentModelID == tag.persistentModelID })
    }

    @Test func renamingTagReindexesTaggedWorksWithoutBumpingModifiedStamp() throws {
        let context = try makeContext()
        let work = SavedWork(title: "Small Gods", author: "hearthwitch")
        let tag = Tag(name: "quiet-fluff")
        context.insert(work)
        context.insert(tag)
        work.tags.append(tag)
        WorkSearchIndex.reindex(work)
        let originalModifiedAt = work.lastModifiedAt
        #expect(work.searchText.contains("quiet-fluff"))

        QueueTagManagerView.renameTag(tag, to: "cozy-hearth")

        #expect(tag.name == "cozy-hearth")
        #expect(work.searchText.contains("cozy-hearth"))
        #expect(!work.searchText.contains("quiet-fluff"))
        #expect(work.lastModifiedAt == originalModifiedAt)
    }

    // MARK: - Series.dc.html

    @Test func seriesPartNumberUsesParsedPositionForCurrentSeriesAndRespectsPrivacy() {
        let partTwo = makeWorkSummary(
            id: 202,
            title: "Part Two",
            seriesURL: "https://archiveofourown.org/series/321",
            seriesPosition: 2
        )
        let otherSeries = makeWorkSummary(
            id: 303,
            title: "Other Series",
            seriesURL: "https://archiveofourown.org/series/999",
            seriesPosition: 1
        )
        let missingPosition = makeWorkSummary(
            id: 404,
            title: "Omitted Series Blurb",
            seriesURL: nil,
            seriesPosition: nil
        )
        let zeroPosition = makeWorkSummary(
            id: 505,
            title: "Invalid Position",
            seriesURL: "https://archiveofourown.org/series/321",
            seriesPosition: 0
        )

        #expect(AO3SeriesDetailView.partNumber(for: partTwo, seriesID: 321) == 2)
        #expect(AO3SeriesDetailView.partNumber(for: partTwo, seriesID: 321, isCovered: true) == nil)
        #expect(AO3SeriesDetailView.partNumber(for: otherSeries, seriesID: 321) == nil)
        #expect(AO3SeriesDetailView.partNumber(for: missingPosition, seriesID: 321) == nil)
        #expect(AO3SeriesDetailView.partNumber(for: zeroPosition, seriesID: 321) == nil)
    }

    @Test func selectionAccessibilityValueCombinesPartNumberAndSelectionState() {
        #expect(
            SensitiveWorkRow.selectionAccessibilityValue(position: "Part 2", isSelected: true)
                == "Part 2, Selected"
        )
        #expect(
            SensitiveWorkRow.selectionAccessibilityValue(position: "Part 2", isSelected: false)
                == "Part 2, Not selected"
        )
        #expect(
            SensitiveWorkRow.selectionAccessibilityValue(position: nil, isSelected: true)
                == "Selected"
        )
        #expect(
            SensitiveWorkRow.selectionAccessibilityValue(position: "", isSelected: false)
                == "Not selected"
        )
    }

    @Test func seriesManageRowsConcealMissingAmbiguousAndAdultRatingsAndHideMetadataUntilReveal() {
        let defaults = UserDefaults.standard
        let previous = defaults.object(forKey: "requireBiometricToReveal")
        defaults.set(false, forKey: "requireBiometricToReveal")
        defer {
            if let previous {
                defaults.set(previous, forKey: "requireBiometricToReveal")
            } else {
                defaults.removeObject(forKey: "requireBiometricToReveal")
            }
        }

        let manageRows = [
            AO3SeriesWorkRow(workID: nil, serialWorkID: 1, title: "Safe Work", position: 1),
            AO3SeriesWorkRow(workID: nil, serialWorkID: 2, title: "Mature Work", position: 2),
            AO3SeriesWorkRow(workID: nil, serialWorkID: 3, title: "Page Two Work", position: 3),
            AO3SeriesWorkRow(workID: nil, serialWorkID: 4, title: "Interlude", position: 4),
            AO3SeriesWorkRow(workID: nil, serialWorkID: 5, title: "Interlude", position: 5)
        ]
        let loadedBlurbs = [
            makeWorkSummary(id: 10, title: "Safe Work", rating: "General Audiences"),
            makeWorkSummary(id: 20, title: "Mature Work", rating: "Mature"),
            makeWorkSummary(id: 40, title: "Interlude", rating: "General Audiences")
        ]

        let joined = AO3SeriesWorkRow.attachingBlurbs(loadedBlurbs, to: manageRows)
        let gate = PrivacyGate()

        let safeRow = joined[0]
        let matureRow = joined[1]
        let unloadedRow = joined[2]
        let ambiguousOne = joined[3]
        let ambiguousTwo = joined[4]

        #expect(!gate.isConcealed(safeRow, enabled: true))
        #expect(SeriesRemoveWorksView.displayMetadataText(for: safeRow, concealed: false) != nil)

        #expect(gate.isConcealed(matureRow, enabled: true))
        #expect(SeriesRemoveWorksView.displayMetadataText(for: matureRow, concealed: true) == nil)
        #expect(SeriesRemoveWorksView.displayMetadataText(for: matureRow, concealed: false) != nil)

        // Missing rating (page 2 unloaded) and ambiguous duplicate titles stay concealed.
        #expect(gate.isConcealed(unloadedRow, enabled: true))
        #expect(ambiguousOne.rating.isEmpty && ambiguousOne.sourceWorkID == nil)
        #expect(ambiguousTwo.rating.isEmpty && ambiguousTwo.sourceWorkID == nil)
        #expect(gate.isConcealed(ambiguousOne, enabled: true))
        #expect(gate.isConcealed(ambiguousTwo, enabled: true))

        // Reveals work both with and without a matched remote work ID.
        gate.reveal(unloadedRow)
        #expect(!gate.isConcealed(unloadedRow, enabled: true))
        #expect(gate.isConcealed(matureRow, enabled: true))

        gate.reveal(matureRow)
        #expect(!gate.isConcealed(matureRow, enabled: true))
        #expect(gate.isRevealed(remoteID: 20))
    }

    // MARK: - AO3-Lists.dc.html

    @Test func accountListOpenOnAO3URLOnlyTargetsMarkedForLaterBookmarksAndHistory() {
        #expect(
            AO3AccountWorksList.openOnAO3URL(kind: .history, username: "reader", page: 1)?.absoluteString
                == "https://archiveofourown.org/users/reader/readings"
        )
        #expect(
            AO3AccountWorksList.openOnAO3URL(kind: .history, username: "reader", page: 3)?.absoluteString
                == "https://archiveofourown.org/users/reader/readings?page=3"
        )
        #expect(
            AO3AccountWorksList.openOnAO3URL(kind: .markedForLater, username: "reader", page: 1)?.absoluteString
                == "https://archiveofourown.org/users/reader/readings?show=to-read"
        )
        #expect(
            AO3AccountWorksList.openOnAO3URL(kind: .bookmarks, username: "reader", page: 2)?.absoluteString
                == "https://archiveofourown.org/users/reader/bookmarks?page=2"
        )
        #expect(
            AO3AccountWorksList.openOnAO3URL(kind: .subscriptions, username: "reader", page: 1) == nil
        )
        #expect(
            AO3AccountWorksList.openOnAO3URL(
                kind: .collection(name: "yuletide", title: "Yuletide"), username: "reader", page: 1
            ) == nil
        )
        #expect(AO3AccountWorksList.openOnAO3URL(kind: .history, username: nil, page: 1) == nil)
    }

    // MARK: - AO3-Web.dc.html

    @Test func externalBrowserURLAcceptsOnlyLiveWebURLs() {
        let ao3 = URL(string: "https://archiveofourown.org/invitations")!
        #expect(
            AO3WebBrowserView.externalBrowserURL(currentURL: ao3, addressBarText: "", isDemo: false) == ao3
        )
        #expect(
            AO3WebBrowserView.externalBrowserURL(
                currentURL: nil,
                addressBarText: "https://archiveofourown.org/works/42",
                isDemo: false
            )?.absoluteString == "https://archiveofourown.org/works/42"
        )
        #expect(
            AO3WebBrowserView.externalBrowserURL(
                currentURL: URL(string: "about:blank"),
                addressBarText: "",
                isDemo: false
            ) == nil
        )
        #expect(
            AO3WebBrowserView.externalBrowserURL(
                currentURL: URL(string: "javascript:alert(1)"),
                addressBarText: "",
                isDemo: false
            ) == nil
        )
        #expect(
            AO3WebBrowserView.externalBrowserURL(currentURL: ao3, addressBarText: "", isDemo: true) == nil
        )
    }

    // MARK: - Helpers

    private func makeWorkSummary(
        id: Int,
        title: String,
        rating: String = "General Audiences",
        seriesURL: String? = nil,
        seriesPosition: Int? = nil
    ) -> AO3WorkSummary {
        AO3WorkSummary(
            id: id,
            title: title,
            authors: ["inkwell_moth"],
            fandoms: ["Original Work"],
            rating: rating,
            warnings: [],
            categories: ["Gen"],
            isComplete: true,
            dateUpdated: "2026-10-23",
            tags: [],
            summary: "",
            language: "English",
            words: 1000,
            chapters: "1/1",
            comments: nil,
            kudos: nil,
            bookmarks: nil,
            hits: nil,
            seriesTitle: nil,
            seriesURL: seriesURL,
            seriesPosition: seriesPosition
        )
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
}
