import Foundation
import SwiftData
import Testing
@testable import Kudos

// Nested under PersistenceGateSuites (see its doc comment): these tests exercise
// PersistenceOperationGate, a process-wide static gate, so they must serialize
// against the other gate-taking suites too, not just within this suite.
extension PersistenceGateSuites {
@MainActor
@Suite(.serialized)
struct PersistenceSyncTests {
    private func container() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    @Test func coverBackfillPinsNilRowsEachLaunchWithoutChangingWorkClocks() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let work = SavedWork(title: "Before covers", author: "Writer")
        let originalClock = Date(timeIntervalSince1970: 1_700_000_000)
        work.lastModifiedAt = originalClock
        context.insert(work)
        try context.save()

        await PersistenceMigrationService.backfillCoverRecipes(in: context, defaults: defaults)
        let pin = try #require(work.coverRecipeJSON)
        #expect(GeneratedCoverRecipe.pinnedAt(in: pin) == Date(timeIntervalSince1970: 0))
        #expect(GeneratedCoverRecipe.isAutomaticPin(in: pin))
        #expect(work.lastModifiedAt == originalClock)

        // A later nil-cover row (e.g. restored from a pre-T-524c backup or synced from
        // Android) is still picked up on the next launch pass without touching existing pins.
        let lateArrival = SavedWork(title: "Restored later", author: "Writer")
        let lateClock = Date(timeIntervalSince1970: 1_700_000_500)
        lateArrival.lastModifiedAt = lateClock
        context.insert(lateArrival)
        try context.save()

        await PersistenceMigrationService.backfillCoverRecipes(in: context, defaults: defaults)
        #expect(work.coverRecipeJSON == pin)
        #expect(work.lastModifiedAt == originalClock)
        #expect(GeneratedCoverRecipe.pinnedAt(in: lateArrival.coverRecipeJSON) == Date(timeIntervalSince1970: 0))
        #expect(lateArrival.lastModifiedAt == lateClock)
    }

    @Test func migrationIsIdempotentAndMarksMissingEPUBRecoverable() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let work = SavedWork(id: UUID(uuidString: "00000000-0000-0000-0000-000000000111")!,
                             title: "Missing File",
                             author: "Writer",
                             sourceURL: "https://archiveofourown.org/works/111")
        work.assetIdentifier = ""
        work.hasEPUB = true
        work.epubPreservationStatus = .preserved
        context.insert(work)

        let firstRun = await PersistenceMigrationService.run(in: context, defaults: defaults)
        #expect(firstRun == .completed)
        let firstAssetIdentifier = work.assetIdentifier
        #expect(firstAssetIdentifier == "00000000-0000-0000-0000-000000000111.epub")
        #expect(work.ao3WorkID == 111)
        #expect(work.hasEPUB == false)
        #expect(work.epubPreservationStatus == .missingFile)
        #expect(work.syncStatus == .assetsMissing)

        let secondRun = await PersistenceMigrationService.runIfNeeded(in: context, defaults: defaults)
        #expect(secondRun == .completed)
        #expect(work.assetIdentifier == firstAssetIdentifier)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).count == 1)
    }

    @Test func progressMergeDoesNotRegressToOlderSnapshot() throws {
        let work = SavedWork(title: "Progress", author: "Writer")
        let oldDate = Date(timeIntervalSince1970: 100)
        let newDate = Date(timeIntervalSince1970: 200)
        work.lastSpineIndex = 4
        work.lastScrollFraction = 0.8
        work.markProgressModified(newDate)

        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: 1,
                lastScrollFraction: 0.1,
                readiumLocator: "",
                lastReadDate: oldDate,
                modifiedAt: oldDate
            ),
            to: work
        )
        #expect(work.lastSpineIndex == 4)
        #expect(work.lastScrollFraction == 0.8)

        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: 6,
                lastScrollFraction: 0.95,
                readiumLocator: "{\"locations\":{\"totalProgression\":0.95}}",
                lastReadDate: newDate.addingTimeInterval(10),
                modifiedAt: newDate.addingTimeInterval(10)
            ),
            to: work
        )
        #expect(work.lastSpineIndex == 6)
        #expect(work.lastScrollFraction == 0.95)
    }

    @Test func backupRestoreKeepsNewerLocalProgress() throws {
        let defaults = try testDefaults()
        let archived = SavedWork(title: "Shared Work",
                                 author: "Writer",
                                 sourceURL: "https://archiveofourown.org/works/222")
        archived.ao3WorkID = 222
        archived.lastSpineIndex = 1
        archived.lastScrollFraction = 0.2
        archived.markProgressModified(Date(timeIntervalSince1970: 100))
        let contents = try KudosBackupService.makeContents(
            works: [archived],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        let container = try container()
        let context = container.mainContext
        let local = SavedWork(title: "Shared Work",
                              author: "Writer",
                              sourceURL: "https://archiveofourown.org/works/222")
        local.ao3WorkID = 222
        local.lastSpineIndex = 5
        local.lastScrollFraction = 0.9
        local.markProgressModified(Date(timeIntervalSince1970: 200))
        context.insert(local)

        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults)

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.lastSpineIndex == 5)
        #expect(restored.lastScrollFraction == 0.9)
    }

    // MARK: legacyReaderProgress — the macOS reader's card percent

    private func progressWork(mac: Double?, locatorTotal: Double?, at seconds: TimeInterval) -> SavedWork {
        let work = SavedWork(title: "Mac Read", author: "Writer",
                             sourceURL: "https://archiveofourown.org/works/444")
        work.ao3WorkID = 444
        work.lastSpineIndex = 3
        work.readiumLocator = locatorTotal.map {
            #"{"href":"ch.xhtml","type":"application/xhtml+xml","locations":{"totalProgression":\#($0)}}"#
        } ?? ""
        work.legacyReaderProgress = mac
        work.markProgressModified(Date(timeIntervalSince1970: seconds))
        return work
    }

    /// Restores `archived` over `local` through the manifest's JSON bytes, so a
    /// field left out of `CodingKeys` is lost exactly as it would be on disk.
    /// `dropping` removes that key from the work's JSON first, as an older build or
    /// Android (which strips unknown keys) would have written it.
    private func restore(
        _ archived: SavedWork, over local: SavedWork, in context: ModelContext, dropping key: String? = nil
    ) throws -> SavedWork {
        let defaults = try testDefaults()
        let contents = try KudosBackupService.makeContents(
            works: [archived], bookmarks: [], fonts: [], readingQueues: [], defaults: defaults
        )
        var manifest = try contents.manifestData()
        if let key {
            var root = try #require(try JSONSerialization.jsonObject(with: manifest) as? [String: Any])
            var works = try #require(root["works"] as? [[String: Any]])
            #expect(works[0].removeValue(forKey: key) != nil)
            root["works"] = works
            manifest = try JSONSerialization.data(withJSONObject: root)
        }
        let decoded = KudosBackupContents(manifest: try KudosBackupContents.decodeManifest(manifest))
        context.insert(local)
        _ = try KudosBackupService.restore(decoded, into: context, defaults: defaults)
        return try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
    }

    @Test func newerMacPercentSurvivesBackupAndBeatsTheLocator() throws {
        let container = try container()
        let restored = try restore(
            progressWork(mac: 0.37, locatorTotal: 0.2, at: 200),
            over: progressWork(mac: nil, locatorTotal: 0.8, at: 100),
            in: container.mainContext
        )
        #expect(restored.legacyReaderProgress == 0.37)
        #expect(restored.publicationProgress == 0.37)
    }

    @Test func olderMacPercentLeavesNewerLocalProgress() throws {
        let container = try container()
        let restored = try restore(
            progressWork(mac: 0.37, locatorTotal: nil, at: 100),
            over: progressWork(mac: 0.6, locatorTotal: nil, at: 200),
            in: container.mainContext
        )
        #expect(restored.legacyReaderProgress == 0.6)
    }

    /// iOS read last: its snapshot carries no Mac percent, and that nil must win.
    @Test func newerSnapshotWithoutMacPercentClearsIt() throws {
        let container = try container()
        let restored = try restore(
            progressWork(mac: nil, locatorTotal: 0.8, at: 200),
            over: progressWork(mac: 0.37, locatorTotal: 0.2, at: 100),
            in: container.mainContext
        )
        #expect(restored.legacyReaderProgress == nil)
        #expect(restored.publicationProgress == 0.8)
    }

    /// An older build or Android re-exported the work without the key, progress
    /// untouched: same timestamp, so the snapshot applies — but absent is not a clear.
    @Test func keylessSnapshotAtTheSameTimeKeepsTheMacPercent() throws {
        let container = try container()
        let restored = try restore(
            progressWork(mac: nil, locatorTotal: 0.2, at: 100),
            over: progressWork(mac: 0.42, locatorTotal: 0.2, at: 100),
            in: container.mainContext,
            dropping: "legacyReaderProgress"
        )
        #expect(restored.legacyReaderProgress == 0.42)
    }

    /// An older build or Android read further and exported no Mac-percent key.
    /// The card prefers that percent, so a locator that moved has to clear it.
    /// The same key missing while the locator stays put — or moves by less than
    /// the Readium delta — still leaves the percent alone.
    @Test func newerKeylessSnapshotClearsTheMacPercentWhenTheLocatorMoves() throws {
        let movedContainer = try container()
        let moved = try restore(
            progressWork(mac: nil, locatorTotal: 0.8, at: 200),
            over: progressWork(mac: 0.42, locatorTotal: 0.2, at: 100),
            in: movedContainer.mainContext,
            dropping: "legacyReaderProgress"
        )
        #expect(moved.readiumProgress == 0.8)
        #expect(moved.legacyReaderProgress == nil)
        #expect(moved.publicationProgress == 0.8)

        let heldContainer = try container()
        let held = try restore(
            progressWork(mac: nil, locatorTotal: 0.2, at: 200),
            over: progressWork(mac: 0.42, locatorTotal: 0.2, at: 100),
            in: heldContainer.mainContext,
            dropping: "legacyReaderProgress"
        )
        #expect(held.legacyReaderProgress == 0.42)

        let noiseContainer = try container()
        let noise = try restore(
            progressWork(mac: nil, locatorTotal: 0.2005, at: 200),
            over: progressWork(mac: 0.42, locatorTotal: 0.2, at: 100),
            in: noiseContainer.mainContext,
            dropping: "legacyReaderProgress"
        )
        #expect(noise.legacyReaderProgress == 0.42)

        // A Mac-only read has no locator here; the other device's locator moved.
        let macOnlyContainer = try container()
        let macOnly = try restore(
            progressWork(mac: nil, locatorTotal: 0.8, at: 200),
            over: progressWork(mac: 0.42, locatorTotal: nil, at: 100),
            in: macOnlyContainer.mainContext,
            dropping: "legacyReaderProgress"
        )
        #expect(macOnly.legacyReaderProgress == nil)
        #expect(macOnly.publicationProgress == 0.8)
    }

    /// Clear Reading Positions on one device clears the others, also when Android passed
    /// the manifest on without the percent's key.
    @Test(arguments: [false, true])
    func clearedPositionsReachTheOtherDevices(throughAndroid: Bool) throws {
        let source = try container()
        let cleared = progressWork(mac: 0.42, locatorTotal: 0.2, at: 100)
        source.mainContext.insert(cleared)
        #expect(LocalDataClearing.clearReadingPositions(from: [cleared], in: source.mainContext) == 1)

        let target = try container()
        let restored = try restore(
            cleared, over: progressWork(mac: 0.42, locatorTotal: 0.2, at: 200),
            in: target.mainContext, dropping: throughAndroid ? "legacyReaderProgress" : nil
        )
        #expect(!restored.hasReadingPosition)
        #expect(restored.startedReadingProgress == nil)
        #expect(restored.lastReadDate != nil)
    }

    @Test func clearedMacPercentIsExportedAsNull() throws {
        let contents = try KudosBackupService.makeContents(
            works: [progressWork(mac: nil, locatorTotal: 0.8, at: 100)],
            bookmarks: [], fonts: [], readingQueues: [], defaults: try testDefaults()
        )
        let root = try #require(
            try JSONSerialization.jsonObject(with: contents.manifestData()) as? [String: Any]
        )
        let works = try #require(root["works"] as? [[String: Any]])
        #expect(works[0]["legacyReaderProgress"] is NSNull)
        let manifest = try KudosBackupContents.decodeManifest(contents.manifestData())
        #expect(manifest.works.first?.legacyReaderProgress == .some(nil))
    }

    @Test func manifestWithoutTheMacPercentKeyDecodesItAsNil() throws {
        let contents = try KudosBackupService.makeContents(
            works: [progressWork(mac: 0.37, locatorTotal: nil, at: 100)],
            bookmarks: [], fonts: [], readingQueues: [], defaults: try testDefaults()
        )
        var root = try #require(
            try JSONSerialization.jsonObject(with: contents.manifestData()) as? [String: Any]
        )
        var works = try #require(root["works"] as? [[String: Any]])
        #expect(works[0]["legacyReaderProgress"] as? Double == 0.37)
        works[0].removeValue(forKey: "legacyReaderProgress")
        root["works"] = works
        let manifest = try KudosBackupContents.decodeManifest(try JSONSerialization.data(withJSONObject: root))
        #expect(manifest.works.first?.legacyReaderProgress == nil)
    }

    @Test func deletingWorkCreatesTombstone() throws {
        let container = try container()
        let context = container.mainContext
        let work = SavedWork(title: "Deleted", author: "Writer", sourceURL: "https://archiveofourown.org/works/333")
        context.insert(work)

        WorkLifecycle.hardDelete(work, in: context)

        let tombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombstones.count == 1)
        #expect(tombstones.first?.recordType == .savedWork)
        #expect(tombstones.first?.ao3WorkID == 333)
    }

    @Test func deletingWorkThenImportingOlderBackupDoesNotResurrectIt() throws {
        let defaults = try testDefaults()
        let container = try container()
        let context = container.mainContext

        let work = SavedWork(title: "Deleted Work", author: "Writer",
                             sourceURL: "https://archiveofourown.org/works/444")
        context.insert(work)
        WorkLifecycle.hardDelete(work, in: context)
        #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).count == 1)

        // An older snapshot of the same work, from before it was deleted.
        let archived = SavedWork(title: "Deleted Work", author: "Writer",
                                 sourceURL: "https://archiveofourown.org/works/444")
        archived.ao3WorkID = 444
        archived.markModified(Date(timeIntervalSince1970: 100))
        let contents = try KudosBackupService.makeContents(
            works: [archived],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults)

        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)
    }

    @Test func backupImportDoesNotResurrectExplicitlyUnfavoritedWork() throws {
        let defaults = try testDefaults()
        let container = try container()
        let context = container.mainContext

        let local = SavedWork(title: "Shared Work", author: "Writer",
                              sourceURL: "https://archiveofourown.org/works/555")
        local.ao3WorkID = 555
        local.isFavorite = true
        local.markModified(Date(timeIntervalSince1970: 100))
        context.insert(local)

        // Backup captured while the work was still favorited...
        let archived = SavedWork(title: "Shared Work", author: "Writer",
                                 sourceURL: "https://archiveofourown.org/works/555")
        archived.ao3WorkID = 555
        archived.isFavorite = true
        archived.markModified(Date(timeIntervalSince1970: 100))
        let contents = try KudosBackupService.makeContents(
            works: [archived],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        // ...but the user unfavorited it locally afterward, making local strictly newer.
        local.isFavorite = false
        local.markModified(Date(timeIntervalSince1970: 200))

        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults)

        let works = try context.fetch(FetchDescriptor<SavedWork>())
        #expect(works.count == 1)
        let restored = try #require(works.first)
        #expect(restored.isFavorite == false)
    }

    /// Delete → re-download → delete leaves several tombstones sharing one AO3 identity.
    /// The newest deletion must decide suppression regardless of tombstone fetch order —
    /// here the archived snapshot (t=200) falls between a stale tombstone (t=50) and the
    /// latest deletion (t=300), so it must stay suppressed.
    @Test func newestTombstoneDecidesSuppressionWhenSeveralShareAO3Identity() throws {
        let defaults = try testDefaults()
        let container = try container()
        let context = container.mainContext

        context.insert(SyncTombstone(
            recordID: UUID(),
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/777",
            ao3WorkID: 777,
            createdAt: Date(timeIntervalSince1970: 300)
        ))
        context.insert(SyncTombstone(
            recordID: UUID(),
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/777",
            ao3WorkID: 777,
            createdAt: Date(timeIntervalSince1970: 50)
        ))
        try context.save()

        let archived = SavedWork(title: "Twice Deleted", author: "Writer",
                                 sourceURL: "https://archiveofourown.org/works/777")
        archived.ao3WorkID = 777
        archived.markModified(Date(timeIntervalSince1970: 200))
        let contents = try KudosBackupService.makeContents(
            works: [archived],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults)

        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)
    }

    /// A membership whose queue was tombstoned locally must be dropped with the queue —
    /// never silently re-homed into Saved for Later — even when the membership's own
    /// UUID was never seen on this device (second device / shared backup file).
    @Test func suppressedQueueMembershipsAreNotRehomedIntoSavedForLater() throws {
        let defaults = try testDefaults()
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext

        let queueID = UUID(uuidString: "00000000-0000-0000-0000-00000000AAAA")!
        let work = SavedWork(title: "Queued Elsewhere", author: "Writer",
                             sourceURL: "https://archiveofourown.org/works/888")
        work.ao3WorkID = 888
        let queue = ReadingQueue(id: queueID, name: "Deleted Queue", kind: .custom,
                                 sortOrder: 0, dateCreated: Date(timeIntervalSince1970: 100),
                                 dateUpdated: Date(timeIntervalSince1970: 100))
        sourceContext.insert(work)
        sourceContext.insert(queue)
        let membership = ReadingQueueMembership(
            queue: queue,
            work: work,
            queuedAt: Date(timeIntervalSince1970: 100),
            sortOrderInQueue: 0
        )
        sourceContext.insert(membership)
        queue.memberships.append(membership)
        work.queueMemberships.append(membership)
        try sourceContext.save()

        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [queue],
            defaults: defaults
        )

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        // The user deleted this queue on the target device; the membership's UUID is
        // foreign here (created on the source device), so only the queue is tombstoned.
        targetContext.insert(SyncTombstone(recordID: queueID, recordType: .readingQueue))
        try targetContext.save()

        let summary = try KudosBackupService.restore(contents, into: targetContext, defaults: defaults)

        let queues = try targetContext.fetch(FetchDescriptor<ReadingQueue>())
        #expect(queues.allSatisfy { $0.kind == .savedForLater })
        #expect(queues.flatMap(\.memberships).isEmpty)
        let restoredWork = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restoredWork.isQueuedForLater == false)
        #expect(summary.suppressedQueues == 1)
        #expect(summary.suppressedQueueMemberships == 1)
        #expect(summary.revivedQueues == 0)
    }

    @Test func newerMembershipChangeRevivesOlderQueueTombstone() throws {
        let tombstoneDate = Date(timeIntervalSince1970: 100)
        let membershipDate = Date(timeIntervalSince1970: 200)
        let queueID = UUID(uuidString: "00000000-0000-0000-0000-00000000BBBB")!
        let contents = try backupWithQueuedWork(
            queueID: queueID,
            queueName: "Edited Elsewhere",
            queueDateUpdated: Date(timeIntervalSince1970: 50),
            lastMembershipChangedAt: membershipDate,
            membershipModifiedAt: membershipDate,
            exportedAt: Date(timeIntervalSince1970: 50)
        )

        let targetContainer = try container()
        let context = targetContainer.mainContext
        context.insert(SyncTombstone(
            recordID: queueID,
            recordType: .readingQueue,
            createdAt: tombstoneDate
        ))

        let summary = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let queues = try context.fetch(FetchDescriptor<ReadingQueue>())
        let revived = try #require(queues.first { $0.id == queueID })
        #expect(revived.displayName == "Edited Elsewhere")
        #expect(revived.memberships.count == 1)
        #expect(summary.revivedQueues == 1)
        #expect(summary.restoredRevivedQueueMemberships == 1)
        #expect(summary.suppressedQueues == 0)
    }

    @Test func newerQueueMetadataRevivesOlderQueueTombstone() throws {
        let tombstoneDate = Date(timeIntervalSince1970: 100)
        let queueDate = Date(timeIntervalSince1970: 250)
        let queueID = UUID(uuidString: "00000000-0000-0000-0000-00000000CCCC")!
        let contents = try backupWithQueuedWork(
            queueID: queueID,
            queueName: "Renamed Elsewhere",
            queueDateUpdated: queueDate,
            lastMembershipChangedAt: Date(timeIntervalSince1970: 50),
            membershipModifiedAt: Date(timeIntervalSince1970: 50),
            exportedAt: Date(timeIntervalSince1970: 50)
        )

        let targetContainer = try container()
        let context = targetContainer.mainContext
        context.insert(SyncTombstone(
            recordID: queueID,
            recordType: .readingQueue,
            createdAt: tombstoneDate
        ))

        let summary = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let revived = try #require(try context.fetch(FetchDescriptor<ReadingQueue>())
            .first { $0.id == queueID })
        #expect(revived.name == "Renamed Elsewhere")
        #expect(summary.revivedQueues == 1)
        #expect(summary.restoredRevivedQueueMemberships == 1)
    }

    @Test func ambiguousQueueTimestampsPreserveDataForSafety() throws {
        let resolution = SyncMerge.tombstoneResolution(
            incomingModifiedAt: nil,
            tombstoneDeletedAt: Date(timeIntervalSince1970: 100)
        )
        #expect(resolution == .preserveAmbiguous)
    }

    @Test func newestQueueTombstoneSuppressesDeterministically() throws {
        let queueID = UUID(uuidString: "00000000-0000-0000-0000-00000000DDDD")!
        let contents = try backupWithQueuedWork(
            queueID: queueID,
            queueName: "Between Deletes",
            queueDateUpdated: Date(timeIntervalSince1970: 200),
            lastMembershipChangedAt: Date(timeIntervalSince1970: 200),
            membershipModifiedAt: Date(timeIntervalSince1970: 200),
            exportedAt: Date(timeIntervalSince1970: 200)
        )

        let targetContainer = try container()
        let context = targetContainer.mainContext
        context.insert(SyncTombstone(
            recordID: queueID,
            recordType: .readingQueue,
            createdAt: Date(timeIntervalSince1970: 50)
        ))
        context.insert(SyncTombstone(
            recordID: queueID,
            recordType: .readingQueue,
            createdAt: Date(timeIntervalSince1970: 300)
        ))

        let summary = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let queues = try context.fetch(FetchDescriptor<ReadingQueue>())
        #expect(queues.allSatisfy { $0.kind == .savedForLater })
        #expect(summary.suppressedQueues == 1)
        #expect(summary.suppressedQueueMemberships == 1)
    }

    @Test func oldQueueTombstoneDoesNotSuppressFreshQueueID() throws {
        let oldQueueID = UUID(uuidString: "00000000-0000-0000-0000-00000000EEEE")!
        let newQueueID = UUID(uuidString: "00000000-0000-0000-0000-00000000EEEF")!
        let contents = try backupWithQueuedWork(
            queueID: newQueueID,
            queueName: "Fresh Queue",
            queueDateUpdated: Date(timeIntervalSince1970: 200),
            lastMembershipChangedAt: Date(timeIntervalSince1970: 200),
            membershipModifiedAt: Date(timeIntervalSince1970: 200),
            exportedAt: Date(timeIntervalSince1970: 200)
        )

        let targetContainer = try container()
        let context = targetContainer.mainContext
        context.insert(SyncTombstone(
            recordID: oldQueueID,
            recordType: .readingQueue,
            createdAt: Date(timeIntervalSince1970: 300)
        ))

        let summary = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let restored = try #require(try context.fetch(FetchDescriptor<ReadingQueue>())
            .first { $0.id == newQueueID })
        #expect(restored.name == "Fresh Queue")
        #expect(summary.suppressedQueues == 0)
    }

    @Test func membershipChangesUpdateQueueFreshnessSignal() throws {
        let container = try container()
        let context = container.mainContext
        let queue = ReadingQueue(name: "Freshness")
        let work = SavedWork(title: "Queued", author: "Writer")
        context.insert(queue)
        context.insert(work)

        let originalFreshness = queue.lastMembershipChangedAt
        let membership = ReadingQueueService.add(work, to: queue, in: context)
        #expect(queue.lastMembershipChangedAt >= membership.lastModifiedAt)
        #expect(queue.lastMembershipChangedAt >= originalFreshness)
        let afterAdd = queue.lastMembershipChangedAt

        ReadingQueueService.removeFromQueue(work, from: queue, in: context)
        #expect(queue.lastMembershipChangedAt >= afterAdd)
    }

    /// A fresh install (or any restore into a database with no matching local record) has
    /// no prior state to protect — the archived flags must come through untouched, even
    /// though a freshly-created placeholder's own lastModifiedAt is "now" and so would
    /// otherwise always look newer than the archive.
    @Test func freshInstallRestoreAdoptsArchivedFlagsWithNoExistingLocalRecord() throws {
        let defaults = try testDefaults()
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext

        let archived = SavedWork(title: "Brand New To This Device", author: "Writer",
                                 sourceURL: "https://archiveofourown.org/works/666")
        archived.ao3WorkID = 666
        archived.isFavorite = true
        archived.isSaved = true
        archived.isFinished = true
        archived.isComplete = true
        archived.markModified(Date(timeIntervalSince1970: 100))
        sourceContext.insert(archived)
        let contents = try KudosBackupService.makeContents(
            works: [archived],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext

        _ = try KudosBackupService.restore(contents, into: targetContext, defaults: defaults)

        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.isFavorite == true)
        #expect(restored.isSaved == true)
        #expect(restored.isFinished == true)
        #expect(restored.isComplete == true)
    }

    /// A backup file's own export wall-clock time has no bearing on whether the queue's
    /// content actually changed. A queue whose real content (dateUpdated/membership
    /// activity) predates the tombstone must stay suppressed even if the file it's
    /// bundled in was written long after the deletion.
    @Test func exportedAtAloneDoesNotReviveContentStaleQueue() throws {
        let queueID = UUID(uuidString: "00000000-0000-0000-0000-00000000FFFF")!
        let contents = try backupWithQueuedWork(
            queueID: queueID,
            queueName: "Stale Content",
            queueDateUpdated: Date(timeIntervalSince1970: 50),
            lastMembershipChangedAt: Date(timeIntervalSince1970: 50),
            membershipModifiedAt: Date(timeIntervalSince1970: 50),
            exportedAt: Date(timeIntervalSince1970: 100_000)
        )

        let targetContainer = try container()
        let context = targetContainer.mainContext
        context.insert(SyncTombstone(
            recordID: queueID,
            recordType: .readingQueue,
            createdAt: Date(timeIntervalSince1970: 500)
        ))

        let summary = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let queues = try context.fetch(FetchDescriptor<ReadingQueue>())
        #expect(queues.allSatisfy { $0.kind == .savedForLater })
        #expect(summary.suppressedQueues == 1)
        #expect(summary.revivedQueues == 0)
    }

    /// Tombstones must travel with a backup so a fresh install/reinstall inherits the
    /// source device's deletion history — otherwise a later import of an older backup
    /// (made before the deletion) would resurrect the deleted work with zero local
    /// tombstone history to stop it.
    @Test func tombstoneSurvivesBackupRoundTripIntoFreshInstall() throws {
        let defaults = try testDefaults()
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext

        let work = SavedWork(title: "Deleted Before Reinstall", author: "Writer",
                             sourceURL: "https://archiveofourown.org/works/909")
        sourceContext.insert(work)
        WorkLifecycle.hardDelete(work, in: sourceContext)
        let sourceTombstones = try sourceContext.fetch(FetchDescriptor<SyncTombstone>())
        #expect(sourceTombstones.count == 1)

        // The source device's current backup: the work is already gone, but the
        // tombstone recording its deletion is included.
        let carrierContents = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: sourceTombstones,
            defaults: defaults
        )

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        _ = try KudosBackupService.restore(carrierContents, into: targetContext, defaults: defaults)
        // The fresh install now has the tombstone, though it never deleted anything itself.
        #expect(try targetContext.fetch(FetchDescriptor<SyncTombstone>()).count == 1)

        // A separate, older backup still contains the work as it was before deletion.
        let staleArchive = SavedWork(title: "Deleted Before Reinstall", author: "Writer",
                                     sourceURL: "https://archiveofourown.org/works/909")
        staleArchive.markModified(Date(timeIntervalSince1970: 100))
        let staleContents = try KudosBackupService.makeContents(
            works: [staleArchive],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        _ = try KudosBackupService.restore(staleContents, into: targetContext, defaults: defaults)

        #expect(try targetContext.fetch(FetchDescriptor<SavedWork>()).isEmpty)
    }

    // MARK: T-613 — progress ties across different EPUB digests

    @Test func progressMergeTieAcrossDifferentEPUBDigestsKeepsLocalWhileSameDigestAndNewerRemoteApply() {
        let tieDate = Date(timeIntervalSince1970: 1_700_000_000)
        let newerDate = tieDate.addingTimeInterval(30)
        let localUpdatedLocator =
            #"{"href":"OEBPS/ch1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.4,"totalProgression":0.41}}"#
        let remoteOldLocator =
            #"{"href":"OEBPS/ch1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.4,"totalProgression":0.58}}"#
        let remoteNewerLocator =
            #"{"href":"OEBPS/ch2.xhtml","type":"application/xhtml+xml","locations":{"progression":0.8,"totalProgression":0.72}}"#

        // 1. Tie + different digests keeps local locator and Mac percent.
        let tiedDifferent = SavedWork(title: "Updated Locally", author: "Writer")
        tiedDifferent.epubDigest = "digest-new"
        tiedDifferent.lastSpineIndex = 1
        tiedDifferent.lastScrollFraction = 0.4
        tiedDifferent.readiumLocator = localUpdatedLocator
        tiedDifferent.legacyReaderProgress = 0.41
        tiedDifferent.markProgressModified(tieDate)

        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: 3,
                lastScrollFraction: 0.9,
                readiumLocator: remoteOldLocator,
                lastReadDate: tieDate,
                modifiedAt: tieDate,
                legacyReaderProgress: .some(0.58),
                epubDigest: "digest-old"
            ),
            to: tiedDifferent
        )
        #expect(tiedDifferent.readiumLocator == localUpdatedLocator)
        #expect(tiedDifferent.readiumProgress == 0.41)
        #expect(tiedDifferent.legacyReaderProgress == 0.41)
        #expect(tiedDifferent.lastSpineIndex == 1)
        #expect(tiedDifferent.lastScrollFraction == 0.4)

        // 2. Tie + same digest preserves existing tie behaviour (incoming applies).
        let tiedSame = SavedWork(title: "Same Copy", author: "Writer")
        tiedSame.epubDigest = "digest-same"
        tiedSame.lastSpineIndex = 1
        tiedSame.lastScrollFraction = 0.4
        tiedSame.readiumLocator = localUpdatedLocator
        tiedSame.legacyReaderProgress = 0.41
        tiedSame.markProgressModified(tieDate)

        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: 3,
                lastScrollFraction: 0.9,
                readiumLocator: remoteOldLocator,
                lastReadDate: tieDate,
                modifiedAt: tieDate,
                legacyReaderProgress: .some(0.58),
                epubDigest: "digest-same"
            ),
            to: tiedSame
        )
        #expect(tiedSame.readiumLocator == remoteOldLocator)
        #expect(tiedSame.readiumProgress == 0.58)
        #expect(tiedSame.legacyReaderProgress == 0.58)
        #expect(tiedSame.lastSpineIndex == 3)
        #expect(tiedSame.lastScrollFraction == 0.9)

        // 3. Newer remote still wins even when EPUB digests differ.
        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: 4,
                lastScrollFraction: 0.8,
                readiumLocator: remoteNewerLocator,
                lastReadDate: newerDate,
                modifiedAt: newerDate,
                legacyReaderProgress: .some(nil),
                epubDigest: "digest-old"
            ),
            to: tiedDifferent
        )
        #expect(tiedDifferent.readiumLocator == remoteNewerLocator)
        #expect(tiedDifferent.readiumProgress == 0.72)
        #expect(tiedDifferent.legacyReaderProgress == nil)
        #expect(tiedDifferent.lastSpineIndex == 4)
        #expect(tiedDifferent.lastScrollFraction == 0.8)

        // 4. Tie + missing incoming digest (older build / Android) keeps existing tie behaviour.
        let tiedMissingDigest = SavedWork(title: "Legacy Peer", author: "Writer")
        tiedMissingDigest.epubDigest = "digest-new"
        tiedMissingDigest.lastSpineIndex = 1
        tiedMissingDigest.lastScrollFraction = 0.4
        tiedMissingDigest.readiumLocator = localUpdatedLocator
        tiedMissingDigest.legacyReaderProgress = 0.41
        tiedMissingDigest.markProgressModified(tieDate)

        SyncMerge.applyProgress(
            SyncMerge.ProgressSnapshot(
                lastSpineIndex: 3,
                lastScrollFraction: 0.9,
                readiumLocator: remoteOldLocator,
                lastReadDate: tieDate,
                modifiedAt: tieDate,
                legacyReaderProgress: .some(0.58),
                epubDigest: nil
            ),
            to: tiedMissingDigest
        )
        #expect(tiedMissingDigest.readiumLocator == remoteOldLocator)
        #expect(tiedMissingDigest.readiumProgress == 0.58)
        #expect(tiedMissingDigest.legacyReaderProgress == 0.58)
    }

    @Test func folderSyncTieAcrossDifferentEPUBDigestsKeepsUpdatedPercentAndConvergesPeer() async throws {
        let restoreStorage = try CrossPlatformFixtureFields.isolateStorage()
        defer { restoreStorage() }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("T613SyncTie-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let oldEPUB = try EPUBBuilder.archive(
            metadata: .init(title: "WIP Work", sourceURL: "https://archiveofourown.org/works/6130", identifier: "t613"),
            chapters: [.init(title: "Chapter One", bodyXHTML: "<p>Short first chapter.</p>")],
            modified: Date(timeIntervalSince1970: 0)
        )
        let newEPUBURL = try EPUBTests.sampleEPUB
        let newEPUB = try Data(contentsOf: newEPUBURL)

        let unpacked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: unpacked, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: unpacked) }
        let newLengths = try EPUBDocument.open(epubURL: newEPUBURL, into: unpacked).spineEntryLengths
        let recomputedTotal = try #require(
            WorkReadingPosition.publicationProgress(spineIndex: 0, chapterFraction: 0.4, resourceLengths: newLengths)
        )
        #expect(recomputedTotal != 0.58)

        let sharedID = UUID()
        let readAt = Date(timeIntervalSince1970: 1_700_000_000)
        let oldLocator =
            #"{"href":"OEBPS/ch1.xhtml","locations":{"progression":0.4,"totalProgression":0.58},"type":"application/xhtml+xml"}"#

        // Device B publishes the old EPUB and 58% at `readAt`.
        let containerB = try container()
        let contextB = containerB.mainContext
        let defaultsB = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaultsB) }
        let workB = SavedWork(id: sharedID, title: "WIP Work", author: "Writer",
                              sourceURL: "https://archiveofourown.org/works/6130")
        workB.ao3WorkID = 6_130
        workB.chapters = "5/10"
        workB.knownChapterCount = 5
        contextB.insert(workB)
        let stagedOldB = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try oldEPUB.write(to: stagedOldB, options: .atomic)
        try ReadingQueueService.replaceEPUB(for: workB, with: stagedOldB)
        workB.hasEPUB = true
        let oldDigest = workB.epubDigest
        workB.lastScrollFraction = 0.4
        workB.readiumLocator = oldLocator
        workB.legacyReaderProgress = 0.58
        workB.markProgressModified(readAt)
        try contextB.save()
        defer { try? FileManager.default.removeItem(at: workB.fileURL) }

        try FolderSyncService.connect(to: folder, defaults: defaultsB)
        _ = try await FolderSyncService.syncUp(in: contextB, defaults: defaultsB)

        // Device A (own storage directory via a separate work asset identifier so
        // two in-process stores do not share one disk path) starts from the same
        // state, runs Update Download (recomputing at `readAt`), then syncs.
        let containerA = try container()
        let contextA = containerA.mainContext
        let defaultsA = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaultsA) }
        let workA = SavedWork(id: sharedID, title: "WIP Work", author: "Writer",
                              sourceURL: "https://archiveofourown.org/works/6130")
        workA.assetIdentifier = "\(UUID().uuidString).epub"
        workA.ao3WorkID = 6_130
        workA.chapters = "8/10"
        workA.knownChapterCount = 5
        contextA.insert(workA)
        let stagedOldA = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try oldEPUB.write(to: stagedOldA, options: .atomic)
        try ReadingQueueService.replaceEPUB(for: workA, with: stagedOldA)
        workA.hasEPUB = true
        workA.lastScrollFraction = 0.4
        workA.readiumLocator = oldLocator
        workA.legacyReaderProgress = 0.58
        workA.markProgressModified(readAt)
        try contextA.save()
        defer { try? FileManager.default.removeItem(at: workA.fileURL) }

        let stagedUpdate = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try newEPUB.write(to: stagedUpdate, options: .atomic)
        try await WorkReaderPreparation.updateDownloadedEPUB(
            for: workA,
            in: contextA,
            downloadEPUB: { _ in stagedUpdate }
        )
        let newDigest = workA.epubDigest
        #expect(newDigest != oldDigest)
        #expect(workA.progressModifiedAt == readAt)
        #expect(workA.readiumProgress == recomputedTotal)
        #expect(workA.legacyReaderProgress == recomputedTotal)

        // A pulls B's manifest before pushing: tie + different digests must keep A's recomputed percent.
        try FolderSyncService.connect(to: folder, defaults: defaultsA)
        _ = try await FolderSyncService.syncNow(in: contextA, defaults: defaultsA)
        #expect(workA.epubDigest == newDigest)
        #expect(workA.readiumProgress == recomputedTotal)
        #expect(workA.legacyReaderProgress == recomputedTotal)

        // B now syncs down: B adopts the newer EPUB (`newDigest`), so digests match after
        // asset replacement and B converges on the recomputed percent too.
        _ = try await FolderSyncService.syncDown(in: contextB, defaults: defaultsB)
        #expect(workB.epubDigest == newDigest)
        #expect(workB.readiumProgress == recomputedTotal)
        #expect(workB.legacyReaderProgress == recomputedTotal)

        // A `.preserved` peer C keeping `oldDigest` at the same timestamp keeps its 58% locator.
        let containerC = try container()
        let contextC = containerC.mainContext
        let defaultsC = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaultsC) }
        let workC = SavedWork(id: sharedID, title: "WIP Work", author: "Writer",
                              sourceURL: "https://archiveofourown.org/works/6130")
        workC.assetIdentifier = "\(UUID().uuidString).epub"
        workC.ao3WorkID = 6_130
        contextC.insert(workC)
        let stagedOldC = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try oldEPUB.write(to: stagedOldC, options: .atomic)
        try ReadingQueueService.replaceEPUB(for: workC, with: stagedOldC)
        workC.hasEPUB = true
        workC.epubPreservationStatus = .preserved
        workC.lastScrollFraction = 0.4
        workC.readiumLocator = oldLocator
        workC.legacyReaderProgress = 0.58
        workC.markProgressModified(readAt)
        workC.lastModifiedAt = readAt
        try contextC.save()
        defer { try? FileManager.default.removeItem(at: workC.fileURL) }

        try FolderSyncService.connect(to: folder, defaults: defaultsC)
        _ = try await FolderSyncService.syncDown(in: contextC, defaults: defaultsC)
        #expect(workC.epubDigest == oldDigest)
        #expect(workC.readiumProgress == 0.58)
        #expect(workC.legacyReaderProgress == 0.58)
    }

    private func testDefaults() throws -> UserDefaults {
        let name = "PersistenceSyncTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func backupWithQueuedWork(
        queueID: UUID,
        queueName: String,
        queueDateUpdated: Date,
        lastMembershipChangedAt: Date,
        membershipModifiedAt: Date,
        exportedAt: Date
    ) throws -> KudosBackupContents {
        let sourceContainer = try container()
        let context = sourceContainer.mainContext
        let workID = 424_242
        let work = SavedWork(
            title: "Queued Conflict Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/\(workID)"
        )
        work.ao3WorkID = workID
        work.markModified(queueDateUpdated)
        let queue = ReadingQueue(
            id: queueID,
            name: queueName,
            kind: .custom,
            sortOrder: 0,
            dateCreated: Date(timeIntervalSince1970: 10),
            dateUpdated: queueDateUpdated
        )
        queue.lastMembershipChangedAt = lastMembershipChangedAt
        let membership = ReadingQueueMembership(
            queue: queue,
            work: work,
            queuedAt: Date(timeIntervalSince1970: 20),
            sortOrderInQueue: 0
        )
        membership.lastModifiedAt = membershipModifiedAt
        context.insert(work)
        context.insert(queue)
        context.insert(membership)
        queue.memberships.append(membership)
        work.queueMemberships.append(membership)
        try context.save()

        let queueArchive = KudosBackupReadingQueue(queue: queue)
        let membershipArchive = try #require(KudosBackupReadingQueueMembership(membership: membership))
        return KudosBackupContents(manifest: KudosBackupManifest(
            exportedAt: exportedAt,
            works: [KudosBackupWork(work: work)],
            bookmarks: [],
            fonts: [],
            readingQueues: [queueArchive],
            readingQueueMemberships: [membershipArchive],
            settings: .capture(defaults: try testDefaults())
        ))
    }
}
}
