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

    // MARK: - Series.dc.html

    @Test func seriesPartNumbersKeepOriginalPositions() {
        let works = [
            makeWorkSummary(id: 101, title: "Part One"),
            makeWorkSummary(id: 202, title: "Part Two"),
            makeWorkSummary(id: 303, title: "Part Three")
        ]
        let numbers = AO3SeriesDetailView.partNumbers(for: works)
        #expect(numbers[101] == 1)
        #expect(numbers[202] == 2)
        #expect(numbers[303] == 3)
        #expect(numbers[999] == nil)
    }

    // MARK: - AO3-Lists.dc.html

    @Test func accountListOpenOnAO3URLMatchesKindAndPage() {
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
            AO3AccountWorksList.openOnAO3URL(
                kind: .subscriptions, username: "reader", page: 1, subscriptionsTab: .ao3(.series)
            )?.absoluteString == "https://archiveofourown.org/users/reader/subscriptions?type=series"
        )
        #expect(
            AO3AccountWorksList.openOnAO3URL(
                kind: .collection(name: "yuletide", title: "Yuletide"), username: nil, page: 0
            )?.absoluteString == "https://archiveofourown.org/collections/yuletide/works"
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

    private func makeWorkSummary(id: Int, title: String) -> AO3WorkSummary {
        AO3WorkSummary(
            id: id,
            title: title,
            authors: ["inkwell_moth"],
            fandoms: ["Original Work"],
            rating: "General Audiences",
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
            seriesURL: nil,
            seriesPosition: nil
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
