import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Home's week counts the works Reading History lists.
@MainActor
@Suite(.serialized)
struct HomeCountedWorksTests {
    @Test func homeCountsWhatReadingHistoryLists() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self
        ])
        let context = ModelContext(try ModelContainer(
            for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 8, day: 5, hour: 12)))

        let listed = SavedWork(title: "Listed", author: "A")
        let removed = SavedWork(title: "Removed from History", author: "A")
        removed.hiddenFromHistoryAt = now
        let mature = SavedWork(title: "Mature", author: "A")
        mature.rating = "Explicit"
        for work in [listed, removed, mature] {
            work.isFinished = true
            context.insert(work)
            context.insert(ReadingSession(
                workID: work.id, startedAt: now, endedAt: now + 600, durationSeconds: 600, didFinish: true
            ))
        }
        try context.save()
        let works = [listed, removed, mature]

        let counted = HomeReadingStats.countedWorkIDs(from: works, hideMature: true)
        #expect(counted == [listed.id])
        #expect(HomeReadingStats.countedWorkIDs(from: works, hideMature: false) == [listed.id, mature.id])

        let home = try HomeReadingStats.calculate(in: context, now: now, calendar: calendar, counting: counted)
        #expect(home.durationSeconds == 600)
        #expect(home.finishedCount == 1)
    }
}
