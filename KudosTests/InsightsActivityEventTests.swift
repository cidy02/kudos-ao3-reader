import Foundation
import SwiftData
import Testing
@testable import Kudos

extension PersistenceGateSuites {
@MainActor
@Suite(.serialized)
struct InsightsActivityEventTests {
    private let posted = Date(timeIntervalSince1970: 1_760_000_000)

    @Test func aStoreCreatedBeforeT625KeepsItsWorksAndSittingsOnUpgrade() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Library.store")
        let oldSchema = Schema(
            libraryModels.filter { $0 != ReadingSession.self } + [PreT625ReadingSessionSchema.ReadingSession.self]
        )
        let oldSession = try #require(oldSchema.entitiesByName[Schema.entityName(for: ReadingSession.self)])
        #expect(!oldSession.attributes.contains { $0.name == "reachedStoryChaptersJSON" })
        let savedID = try addLegacyWorkAndSitting(to: url, schema: oldSchema)
        let newSchema = Schema(libraryModels + [ChapterUpdateEvent.self, OwnAO3ActionEvent.self])
        let upgraded = try ModelContainer(for: newSchema, configurations: [ModelConfiguration(schema: newSchema, url: url)])
        let context = upgraded.mainContext
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.id) == [savedID])
        let sessions = try context.fetch(FetchDescriptor<ReadingSession>())
        #expect(sessions.count == 1)
        let session = try #require(sessions.first)
        #expect(session.workID == savedID)
        #expect(session.durationSeconds == 600)
        #expect(session.chapterSecondsJSON == #"{"3":600}"#)
        #expect(session.reachedStoryChaptersJSON == nil)
        session.reachedStoryChaptersJSON = ChapterTiming.encode(list: [4])
        try context.save()
        let reloaded = try #require(try ModelContext(upgraded).fetch(FetchDescriptor<ReadingSession>()).first)
        #expect(ChapterTiming.decodeList(reloaded.reachedStoryChaptersJSON) == [4])
        #expect(try context.fetchCount(FetchDescriptor<ChapterUpdateEvent>()) == 0)
        #expect(try context.fetchCount(FetchDescriptor<OwnAO3ActionEvent>()) == 0)
    }

    private func addLegacyWorkAndSitting(to url: URL, schema: Schema) throws -> UUID {
        let legacy = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
        let saved = work(42)
        legacy.mainContext.insert(saved)
        let session = PreT625ReadingSessionSchema.ReadingSession()
        session.workID = saved.id
        session.durationSeconds = 600
        session.chapterSecondsJSON = #"{"3":600}"#
        legacy.mainContext.insert(session)
        try legacy.mainContext.save()
        return saved.id
    }

    @Test func streamedBackupRoundTripsIntoAnEmptyStoreAndOlderReplaceLeavesObservationsAlone() throws {
        let source = try makeContainer()
        let context = source.mainContext
        let saved = work(42)
        context.insert(saved)
        let session = sitting(on: saved, after: 2, chapters: [4])
        session.reachedStoryChaptersJSON = ChapterTiming.encode(list: [4, 5])
        context.insert(session)
        try writeChapter(on: saved, in: context)
        writeActions(for: 42, in: context)
        let chapters = try InsightsEventStore.snapshot(ChapterUpdateEvent.self, in: context)
        let actions = try InsightsEventStore.snapshot(OwnAO3ActionEvent.self, in: context)
        #expect(chapters?.count == 1)
        #expect(actions?.count == 3)

        let plan = try KudosBackupService.makeExportPlan(
            works: [saved], bookmarks: [], fonts: [], readingQueues: [], readingSessions: [session],
            chapterUpdateEvents: chapters, ownAO3ActionEvents: actions
        )
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Insights.kudosbackup")
        try KudosBackupService.writeArchive(plan, to: url)
        let archive = try KudosBackupContents.read(from: url)
        #expect(archive.manifest.version == 8)
        let destination = try makeContainer()
        let defaults = try testDefaults()
        _ = try KudosBackupService.restore(archive, into: destination.mainContext, defaults: defaults)
        let restored = ModelContext(destination)
        #expect(try InsightsEventStore.snapshot(ChapterUpdateEvent.self, in: restored) == chapters)
        #expect(Set(try restored.fetch(FetchDescriptor<OwnAO3ActionEvent>()).map(\.id)) == Set((actions ?? []).map(\.id)))
        let restoredActions = try #require(try InsightsEventStore.snapshot(OwnAO3ActionEvent.self, in: restored))
        for action in try #require(actions) {
            #expect(restoredActions.first { $0.id == action.id } == action)
        }
        let restoredSession = try #require(try restored.fetch(FetchDescriptor<ReadingSession>()).first)
        #expect(restoredSession.reachedStoryChaptersJSON == session.reachedStoryChaptersJSON)

        // Simulate a reader whose supported fields predate the additive keys.
        let legacyProjection = try JSONDecoder().decode(LegacyManifestHeader.self, from: archive.manifestData())
        #expect(legacyProjection.version == 8)
        let older = try KudosBackupService.makeContents(
            works: [saved], bookmarks: [], fonts: [], readingQueues: [], readingSessions: [session], defaults: defaults
        )
        let decodedOlder = try KudosBackupContents(zipData: older.zipData())
        #expect(decodedOlder.manifest.chapterUpdateEvents == nil)
        #expect(decodedOlder.manifest.ownAO3ActionEvents == nil)
        _ = try KudosBackupService.restore(
            decodedOlder, into: destination.mainContext, defaults: defaults, mode: .replaceLibrary
        )
        let afterReplace = ModelContext(destination)
        #expect(try afterReplace.fetchCount(FetchDescriptor<ChapterUpdateEvent>()) == 1)
        #expect(try afterReplace.fetchCount(FetchDescriptor<OwnAO3ActionEvent>()) == 3)
    }

    @Test(arguments: [true, false])
    func folderSyncMergesNewerPrivacyAndSweepsRowsDeletedByReplace(newerIsPrivate: Bool) async throws {
        let source = try makeContainer()
        let target = try makeContainer()
        let sourceDefaults = try testDefaults()
        let targetDefaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: sourceDefaults) }
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: sourceDefaults)
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let work = work(42)
        try writeChapter(on: work, in: source.mainContext)
        InsightsEventStore.recordAction(.bookmark, ao3WorkID: 42, username: "Alice",
                                        bookmarkIsPrivate: !newerIsPrivate, at: posted, in: source.mainContext)
        let newerStamp = posted.addingTimeInterval(100)
        InsightsEventStore.recordAction(.bookmark, ao3WorkID: 42, username: "Alice",
                                        bookmarkIsPrivate: newerIsPrivate, at: newerStamp, in: target.mainContext)

        _ = try await FolderSyncService.syncNow(in: source.mainContext, defaults: sourceDefaults)
        _ = try await FolderSyncService.syncNow(in: target.mainContext, defaults: targetDefaults)
        _ = try await FolderSyncService.syncDown(in: source.mainContext, defaults: sourceDefaults)
        for device in [target, source] {
            let snapshot = ModelContext(device)
            #expect(try snapshot.fetchCount(FetchDescriptor<ChapterUpdateEvent>()) == 1)
            let actions = try snapshot.fetch(FetchDescriptor<OwnAO3ActionEvent>())
            #expect(actions.count == 1)
            let bookmark = try #require(actions.first)
            #expect(bookmark.bookmarkIsPrivate == newerIsPrivate)
            #expect(bookmark.lastModifiedAt == newerStamp)
        }

        let empty = try KudosBackupService.makeContents(
            works: [], bookmarks: [], fonts: [], readingQueues: [],
            chapterUpdateEvents: [], ownAO3ActionEvents: [], defaults: sourceDefaults
        )
        _ = try KudosBackupService.restore(empty, into: source.mainContext, defaults: sourceDefaults, mode: .replaceLibrary)
        let tombstones = try ModelContext(source).fetch(FetchDescriptor<SyncTombstone>())
        #expect(Set(tombstones.map(\.recordType)) == [.chapterUpdateEvent, .ownAO3ActionEvent])
        for tombstone in tombstones {
            #expect(TombstoneSigning.verify(KudosBackupTombstone(tombstone: tombstone)))
            #expect(TombstoneTrustStore.isTrusted(tombstone.signerPublicKey, defaults: targetDefaults))
        }

        _ = try await FolderSyncService.syncNow(in: source.mainContext, defaults: sourceDefaults)
        let manifestURL = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.manifestFileName)
        let manifest = try KudosBackupContents.decodeManifest(Data(contentsOf: manifestURL))
        #expect(manifest.tombstones.isEmpty)
        #expect(manifest.insightsEventTombstones?.count == 2)
        _ = try await FolderSyncService.syncNow(in: target.mainContext, defaults: targetDefaults)
        let afterDeletion = ModelContext(target)
        #expect(try afterDeletion.fetchCount(FetchDescriptor<ChapterUpdateEvent>()) == 0)
        #expect(try afterDeletion.fetchCount(FetchDescriptor<OwnAO3ActionEvent>()) == 0)
    }

    @Test func gatheredFiguresUseFirstStoryChapterReadsAndOnlyTheCurrentAccountsVisibleWorks() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let general = work(1)
        let explicit = work(2, rating: "Explicit")
        let unknown = work(3, rating: "")
        let generalWithoutActions = work(4)
        let imported = work(5)
        imported.sourceURL = "https://example.com/works/5"
        for saved in [general, explicit, unknown, generalWithoutActions, imported] {
            context.insert(saved)
            try writeChapter(on: saved, in: context)
        }
        InsightsEventStore.recordChapters(
            ao3WorkID: 1, workID: UUID(), previous: 2, posted: 4, detectedAt: posted,
            postedDate: posted, in: container
        )
        for saved in [general, explicit, unknown, imported] {
            context.insert(sitting(on: saved, after: 2, chapters: [4]))
            context.insert(sitting(on: saved, after: 5, chapters: [4]))
            writeActions(for: saved.ao3WorkID ?? 0, in: context)
        }
        InsightsEventStore.recordAction(
            .bookmark, ao3WorkID: 4, username: "Bob", bookmarkIsPrivate: false, at: posted, in: context
        )
        let calendar = Calendar(identifier: .gregorian)
        let period = DateInterval(start: posted.addingTimeInterval(-86_400), duration: 10 * 86_400)
        let actor = InsightsGatherActor(modelContainer: container)
        let alice = try await actor.gather(.init(
            period: period, calendar: calendar, hideMature: true, ao3Account: "ALICE", batchSize: 1
        ))
        let newChapters = try #require(alice.main.newChapters)
        #expect(newChapters.count == 1)
        #expect(newChapters.medianDays == 2)
        let feedback = try #require(alice.main.ao3Feedback)
        #expect(feedback.bookmarked == 1)
        #expect(feedback.kudosLeftPercent == 50)
        #expect(feedback.commented == 1)
        #expect(feedback.privateBookmarks == 1)
        #expect(feedback.publicBookmarks == 0)

        let bob = try await actor.gather(.init(period: period, hideMature: true, ao3Account: "bob"))
        #expect(bob.main.ao3Feedback?.publicBookmarks == 1)
        #expect(bob.main.ao3Feedback?.privateBookmarks == 0)
        #expect(bob.main.ao3Feedback?.commented == 0)
        let signedOut = try await actor.gather(.init(period: period, hideMature: true))
        #expect(signedOut.main.ao3Feedback == nil)
    }

    @Test func readingLogKeepsMeasuredStoryNumbersInsteadOfSpinePositions() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let saved = work(42)
        saved.chapters = "4/?"
        context.insert(saved)
        ReadingLogService.startSession(for: saved, now: posted)
        ReadingLogService.noteActivity(
            for: saved, chapter: .init(spineIndex: 6, storyChapter: 4), now: posted
        )
        ReadingLogService.noteActivity(for: saved, now: posted.addingTimeInterval(30))
        ReadingLogService.endSession(for: saved, now: posted.addingTimeInterval(30))

        let session = try #require(try context.fetch(FetchDescriptor<ReadingSession>()).first)
        #expect(ChapterTiming.decodeList(session.reachedStoryChaptersJSON) == [4])
    }

    private struct LegacyManifestHeader: Decodable {
        let version: Int
    }

    private var libraryModels: [any PersistentModel.Type] {
        [
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self, WorkCollection.self, ReadingQueue.self,
            ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self, ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
            TagAlias.self, FollowedTag.self, SavedSeries.self
        ]
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(libraryModels + [ChapterUpdateEvent.self, OwnAO3ActionEvent.self])
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    private func work(_ id: Int, rating: String = "General Audiences") -> SavedWork {
        let work = SavedWork(title: "Work \(id)", author: "Reader", sourceURL: "https://archiveofourown.org/works/\(id)")
        work.ao3WorkID = id
        work.isSaved = true
        work.isFinished = true
        work.rating = rating
        return work
    }

    private func sitting(on work: SavedWork, after days: Int, chapters: [Int]) -> ReadingSession {
        let startedAt = posted.addingTimeInterval(Double(days) * 86_400)
        let session = ReadingSession(
            workID: work.id, ao3WorkID: work.ao3WorkID, sourceURL: work.sourceURL,
            workTitle: work.title, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(600),
            durationSeconds: 600, tzOffsetSeconds: 0
        )
        session.reachedStoryChaptersJSON = ChapterTiming.encode(list: chapters)
        return session
    }

    private func writeChapter(on work: SavedWork, in context: ModelContext) throws {
        try context.save()
        InsightsEventStore.recordChapters(
            ao3WorkID: work.ao3WorkID ?? 0, workID: work.id, previous: 3, posted: 4,
            detectedAt: posted.addingTimeInterval(300), postedDate: posted, in: context.container
        )
    }

    private func writeActions(for id: Int, in context: ModelContext) {
        InsightsEventStore.recordAction(.bookmark, ao3WorkID: id, username: "Alice",
                                        bookmarkIsPrivate: true, at: posted, in: context)
        InsightsEventStore.recordAction(.kudos, ao3WorkID: id, username: "Alice", at: posted, in: context)
        InsightsEventStore.recordAction(.comment, ao3WorkID: id, username: "Alice", at: posted, in: context)
    }

    private func testDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "InsightsActivityEventTests.\(UUID())"))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
}
