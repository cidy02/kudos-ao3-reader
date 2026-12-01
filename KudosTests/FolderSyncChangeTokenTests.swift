import Foundation
import SwiftData
import Testing
@testable import Kudos

/// Audit #9: the folder-sync observer reads a count + newest stamp per table after each
/// save instead of holding seven whole-table queries. Same signal as before.
extension PersistenceGateSuites {
@MainActor
@Suite(.serialized)
struct FolderSyncChangeTokenTests {
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        ))
    }

    @Test func tokenMovesWithRowsAndWholeSecondStampsOnly() throws {
        let context = try makeContext()
        let empty = FolderSyncObserver.changeToken(in: context)

        let work = SavedWork(title: "Token", author: "Writer")
        work.lastModifiedAt = Date(timeIntervalSince1970: 1_000)
        context.insert(work)
        try context.save()
        let one = FolderSyncObserver.changeToken(in: context)
        #expect(one != empty)

        work.lastModifiedAt = Date(timeIntervalSince1970: 1_000.4) // sub-second churn
        try context.save()
        #expect(FolderSyncObserver.changeToken(in: context) == one)

        work.lastModifiedAt = Date(timeIntervalSince1970: 1_002)
        try context.save()
        let later = FolderSyncObserver.changeToken(in: context)
        #expect(later != one)

        context.delete(work)
        try context.save()
        #expect(FolderSyncObserver.changeToken(in: context) == empty)
    }

    /// A work dated ahead of this clock must not hide edits to the others.
    @Test func aRowDatedAheadHidesNoLocalEdit() throws {
        let context = try makeContext()
        let now = Date(timeIntervalSince1970: 10_000)
        let ahead = SavedWork(title: "Ahead", author: "Writer")
        ahead.lastModifiedAt = now.addingTimeInterval(3_600)
        let local = SavedWork(title: "Local", author: "Writer")
        local.lastModifiedAt = now.addingTimeInterval(-60)
        context.insert(ahead)
        context.insert(local)
        try context.save()
        let before = FolderSyncObserver.changeToken(in: context, now: now)

        local.lastModifiedAt = now
        try context.save()
        #expect(FolderSyncObserver.changeToken(in: context, now: now) != before)
    }
}
}
