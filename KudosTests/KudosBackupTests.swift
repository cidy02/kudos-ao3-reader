import CoreText
import Foundation
import SwiftData
import os
import Testing
@testable import Kudos

// Nested under PersistenceGateSuites (see its doc comment): these tests exercise
// PersistenceOperationGate, a process-wide static gate, so they must serialize
// against FolderSyncTests/PersistenceSyncTests/PreservedWorkTests too, not just
// within this suite.
extension PersistenceGateSuites {
@MainActor
@Suite(.serialized)
struct KudosBackupTests {
    /// A ModelContext does not keep its container alive; a freed container traps on insert.
    nonisolated(unsafe) private static var liveContainers: [ModelContainer] = []

    private func coverContext() throws -> ModelContext {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let container = try ModelContainer(for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        Self.liveContainers.append(container)
        return container.mainContext
    }

    private func coverContents(_ work: SavedWork) throws -> KudosBackupContents {
        try KudosBackupService.makeContents(works: [work], bookmarks: [], fonts: [],
                                            readingQueues: [], defaults: testDefaults())
    }

    @Test func shuffleSurvivesLaterUnrelatedWorkEditAndTwoWaySync() throws {
        let id = UUID()
        let phone = try coverContext()
        let ipad = try coverContext()
        let shuffled = SavedWork(id: id, title: "Shared", author: "Author")
        let edited = SavedWork(id: id, title: "Shared", author: "Author")
        ipad.insert(edited)
        edited.pinCover(salt: 0)
        let initialJSON = try #require(edited.coverRecipeJSON)
        var initialPin = try #require(JSONSerialization.jsonObject(with: Data(initialJSON.utf8)) as? [String: Any])
        initialPin["pinnedAt"] = Date().timeIntervalSince1970 - 60
        edited.coverRecipeJSON = try #require(String(
            data: JSONSerialization.data(withJSONObject: initialPin), encoding: .utf8
        ))
        phone.insert(shuffled)
        let workClock = shuffled.lastModifiedAt
        shuffled.pinCover(salt: 1)
        let shuffledJSON = shuffled.coverRecipeJSON
        #expect(shuffled.lastModifiedAt == workClock)

        edited.title = "Later unrelated edit"
        edited.markModified(Date().addingTimeInterval(60))
        _ = try KudosBackupService.restore(coverContents(edited), into: phone, defaults: testDefaults())
        #expect(shuffled.title == edited.title)
        #expect(shuffled.coverRecipeJSON == shuffledJSON)

        _ = try KudosBackupService.restore(coverContents(shuffled), into: ipad, defaults: testDefaults())
        #expect(edited.coverRecipeJSON == shuffledJSON)
        #expect(edited.generatedCoverRecipe.salt == 1)
    }

    @Test func equalClockRemotePinDoesNotUndoAO3RefreshedShuffle() throws {
        let id = UUID()
        let phone = try coverContext()
        let ipad = try coverContext()
        let work = SavedWork(id: id, title: "Shared", author: "Author")
        phone.insert(work)
        work.pinCover(salt: 1)
        let stalePin = try #require(work.coverRecipeJSON)
        _ = try KudosBackupService.restore(coverContents(work), into: ipad, defaults: testDefaults())
        let remote = try #require(try ipad.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(remote.coverRecipeJSON == stalePin)

        work.wordCount = 92_000
        work.isComplete = true
        work.refreshCoverAfterMetadataUpdate(hadEmptyFandoms: false, hadZeroWords: true)
        work.markModified(Date().addingTimeInterval(60))
        let refreshedPin = try #require(work.coverRecipeJSON)
        #expect(GeneratedCoverRecipe.supportedPin(in: refreshedPin)?.tier == 2)
        #expect(GeneratedCoverRecipe.supportedPin(in: refreshedPin)?.closedRing == true)
        #expect(GeneratedCoverRecipe.pinnedAt(in: refreshedPin) == GeneratedCoverRecipe.pinnedAt(in: stalePin))

        _ = try KudosBackupService.restore(coverContents(remote), into: phone, defaults: testDefaults())
        #expect(work.wordCount == 92_000)
        #expect(work.isComplete)
        #expect(work.coverRecipeJSON == refreshedPin)
    }

    @Test func laterRemoteShuffleWinsAndKeepsRefreshedTierAndRing() throws {
        let id = UUID()
        let phone = try coverContext()
        let ipad = try coverContext()
        let work = SavedWork(id: id, title: "Shared", author: "Author")
        phone.insert(work)
        work.pinCover(salt: 1)
        _ = try KudosBackupService.restore(coverContents(work), into: ipad, defaults: testDefaults())
        let remote = try #require(try ipad.fetch(FetchDescriptor<SavedWork>()).first)

        work.wordCount = 92_000
        work.isComplete = true
        work.refreshCoverAfterMetadataUpdate(hadEmptyFandoms: false, hadZeroWords: true)
        work.markModified(Date().addingTimeInterval(60))
        let workClock = work.lastModifiedAt
        let priorPin = try #require(work.coverRecipeJSON)
        remote.pinCover(salt: 2)
        let laterPin = try #require(remote.coverRecipeJSON)
        let laterRecipe = try #require(GeneratedCoverRecipe.supportedPin(in: laterPin))
        let priorTime = try #require(GeneratedCoverRecipe.supportedPin(in: priorPin)?.pinnedAt)
        let laterTime = try #require(laterRecipe.pinnedAt)
        #expect(laterTime > priorTime)
        #expect(laterRecipe.tier == 0)
        #expect(!laterRecipe.closedRing)

        _ = try KudosBackupService.restore(coverContents(remote), into: phone, defaults: testDefaults())
        let mergedPin = try #require(work.coverRecipeJSON)
        let merged = try #require(GeneratedCoverRecipe.supportedPin(in: mergedPin))
        #expect(merged.salt == 2)
        #expect(merged.pinnedAt == laterRecipe.pinnedAt)
        #expect(merged.motif == laterRecipe.motif)
        #expect(merged.hues == laterRecipe.hues)
        #expect(merged.tier == 2)
        #expect(merged.closedRing)
        #expect(work.lastModifiedAt == workClock)
    }

    @Test func nilLocalPinAdoptsIncomingDespiteNewerWorkClock() throws {
        let id = UUID()
        let context = try coverContext()
        let local = SavedWork(id: id, title: "Local", author: "Author")
        local.markModified(Date().addingTimeInterval(60))
        context.insert(local)
        let incoming = SavedWork(id: id, title: "Older", author: "Author")
        incoming.pinCover(salt: 3)

        _ = try KudosBackupService.restore(coverContents(incoming), into: context, defaults: testDefaults())
        #expect(local.title == "Local")
        #expect(local.coverRecipeJSON == incoming.coverRecipeJSON)
    }

    @Test func laterBackfillDoesNotOverwriteEarlierShuffleAndTwoBackfillsConverge() async throws {
        let id = UUID()
        let phone = try coverContext()
        let ipad = try coverContext()
        let shuffled = SavedWork(id: id, title: "Shared", author: "Author")
        phone.insert(shuffled)
        shuffled.pinCover(salt: 1)
        let shuffledPin = try #require(shuffled.coverRecipeJSON)

        let stale = SavedWork(id: id, title: "Shared", author: "Author")
        ipad.insert(stale)
        try ipad.save()
        await PersistenceMigrationService.backfillCoverRecipes(in: ipad, defaults: try testDefaults())
        #expect(GeneratedCoverRecipe.isAutomaticPin(in: stale.coverRecipeJSON))

        _ = try KudosBackupService.restore(coverContents(stale), into: phone, defaults: try testDefaults())
        #expect(shuffled.coverRecipeJSON == shuffledPin)
        _ = try KudosBackupService.restore(coverContents(shuffled), into: ipad, defaults: try testDefaults())
        #expect(stale.coverRecipeJSON == shuffledPin)

        // Two automatic pins converge deterministically on the richer pin rather than ping-ponging.
        let bareID = UUID()
        let plainCtx = try coverContext()
        let richCtx = try coverContext()
        let plain = SavedWork(id: bareID, title: "Converge", author: "Author")
        plain.pinCover(salt: 0, automatic: true)
        plainCtx.insert(plain)
        let rich = SavedWork(id: bareID, title: "Converge", author: "Author")
        rich.workFandoms = ["Sherlock Holmes"]
        rich.wordCount = 92_000
        rich.isComplete = true
        rich.pinCover(salt: 0, automatic: true)
        let richPin = try #require(rich.coverRecipeJSON)
        richCtx.insert(rich)

        _ = try KudosBackupService.restore(coverContents(plain), into: richCtx, defaults: try testDefaults())
        #expect(rich.coverRecipeJSON == richPin)
        _ = try KudosBackupService.restore(coverContents(rich), into: plainCtx, defaults: try testDefaults())
        #expect(plain.coverRecipeJSON == richPin)
    }

    @Test func replaceLibraryRestoresArchivedCoverOverNewerLocalShuffle() throws {
        let id = UUID()
        let archivedContext = try coverContext()
        let archivedWork = SavedWork(id: id, title: "Snapshot", author: "Author")
        archivedContext.insert(archivedWork)
        archivedWork.pinCover(salt: 0)
        let snapshotRaw = try #require(archivedWork.coverRecipeJSON)
        var snapshotObj = try #require(
            JSONSerialization.jsonObject(with: Data(snapshotRaw.utf8)) as? [String: Any]
        )
        snapshotObj["pinnedAt"] = Date().timeIntervalSince1970 - 600
        archivedWork.coverRecipeJSON = try #require(String(
            data: JSONSerialization.data(withJSONObject: snapshotObj), encoding: .utf8
        ))
        let snapshotPin = archivedWork.coverRecipeJSON

        let localContext = try coverContext()
        let localWork = SavedWork(id: id, title: "Snapshot", author: "Author")
        localContext.insert(localWork)
        localWork.pinCover(salt: 2)
        let localPin = try #require(localWork.coverRecipeJSON)

        _ = try KudosBackupService.restore(
            coverContents(archivedWork), into: localContext, defaults: try testDefaults(), mode: .replaceLibrary
        )
        #expect(localWork.coverRecipeJSON == snapshotPin)

        // An archive without the key still keeps the stored local pin in Replace mode.
        localWork.coverRecipeJSON = localPin
        archivedWork.coverRecipeJSON = nil
        _ = try KudosBackupService.restore(
            coverContents(archivedWork), into: localContext, defaults: try testDefaults(), mode: .replaceLibrary
        )
        #expect(localWork.coverRecipeJSON == localPin)
    }

    @Test func futureSkewedIncomingPinIsClampedDuringBackupRestore() throws {
        let id = UUID()
        let incomingContext = try coverContext()
        let incoming = SavedWork(id: id, title: "Skewed", author: "Author")
        incomingContext.insert(incoming)
        incoming.pinCover(salt: 1)
        let rawIncoming = try #require(incoming.coverRecipeJSON)
        var obj = try #require(
            JSONSerialization.jsonObject(with: Data(rawIncoming.utf8)) as? [String: Any]
        )
        obj["pinnedAt"] = 32_503_680_000.0 // Year 3000
        incoming.coverRecipeJSON = try #require(
            String(data: JSONSerialization.data(withJSONObject: obj), encoding: .utf8)
        )

        let targetContext = try coverContext()
        _ = try KudosBackupService.restore(
            coverContents(incoming), into: targetContext, defaults: try testDefaults()
        )
        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        let ceiling = Date().addingTimeInterval(KudosBackupContents.maxFutureTimestampSkew)
        let twoDaysLater = Date().addingTimeInterval(2 * 24 * 60 * 60)
        let storedPinTime = try #require(GeneratedCoverRecipe.pinnedAt(in: restored.coverRecipeJSON, now: twoDaysLater))
        #expect(storedPinTime <= ceiling)
        #expect(restored.generatedCoverRecipe.salt == 1)
    }

    @Test func reconciledPinReachesFolderSyncOnlyAfterTheRestoreSaves() throws {
        let id = UUID()
        let context = try coverContext()
        let local = SavedWork(id: id, title: "Shared", author: "Author")
        local.wordCount = 1_000
        context.insert(local)
        local.pinCover(salt: 1)
        try context.save()
        let pinBefore = local.coverRecipeJSON
        let incoming = SavedWork(id: id, title: "Shared", author: "Author")
        incoming.wordCount = 92_000 // another length tier, so the restore reconciles the pin
        incoming.isComplete = true
        incoming.markModified(Date().addingTimeInterval(60))

        let posts = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(
            forName: .kudosSyncRelevantSettingChanged, object: nil, queue: nil) { _ in posts.withLock { $0 += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }

        // The work merges (and its pin reconciles) before the fonts are checked, so this restore
        // fails after the pin changed and rolls it back.
        let defaults = try testDefaults()
        let base = try KudosBackupService.makeContents(
            works: [incoming], bookmarks: [], fonts: [CustomFont(name: "Bad", fileName: "bad.txt")],
            readingQueues: [], defaults: defaults)
        let failing = KudosBackupContents(manifest: base.manifest, fontFiles: ["bad.txt": Data(repeating: 0x41, count: 16)])
        #expect(throws: KudosBackupError.self) {
            _ = try KudosBackupService.restore(failing, into: context, defaults: defaults)
        }
        #expect(local.coverRecipeJSON == pinBefore)
        #expect(posts.withLock { $0 } == 0)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty == false)

        let summary = try KudosBackupService.restore(coverContents(incoming), into: context, defaults: defaults)
        #expect(summary.reconciledCoverPins == 1)
        #expect(local.coverRecipeJSON != pinBefore)
        #expect(posts.withLock { $0 } == 1)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)
    }

    @Test func futureUndecodablePinPassesThroughRestoreAndActions() throws {
        let id = UUID()
        let context = try coverContext()
        let local = SavedWork(id: id, title: "Shared", author: "Author")
        context.insert(local)
        local.pinCover(salt: 0)
        let incoming = SavedWork(id: id, title: "Shared", author: "Author")
        incoming.pinCover(salt: 1)
        let json = try #require(incoming.coverRecipeJSON)
        var object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        object["rendererVersion"] = 2
        object["ground"] = 99
        object["futureField"] = "keep me"
        object["pinnedAt"] = Date().timeIntervalSince1970 + 60
        let raw = try #require(String(data: JSONSerialization.data(withJSONObject: object), encoding: .utf8))
        incoming.coverRecipeJSON = raw

        local.wordCount = 92_000
        local.isComplete = true
        local.markModified(Date().addingTimeInterval(60))

        _ = try KudosBackupService.restore(coverContents(incoming), into: context, defaults: testDefaults())
        #expect(local.coverRecipeJSON == raw)
        #expect(local.generatedCoverRecipe.rendererVersion == 1)
        local.pinCover(salt: local.generatedCoverRecipe.salt + 1) // Shuffle
        local.pinCover(salt: 0) // Reset and Update Covers
        local.refreshCoverIfNeeded() // Completion/tier refresh
        #expect(local.coverRecipeJSON == raw)

        let roundTripped = try KudosBackupContents.decodeManifest(coverContents(local).manifestData())
        #expect(roundTripped.works.first?.coverRecipeJSON == raw)
        let third = try coverContext()
        _ = try KudosBackupService.restore(KudosBackupContents(manifest: roundTripped),
                                            into: third, defaults: testDefaults())
        #expect(try third.fetch(FetchDescriptor<SavedWork>()).first?.coverRecipeJSON == raw)
    }

    @Test func coverKeysAreAdditiveAndOlderArchivesKeepThePreference() throws {
        let work = SavedWork(title: "Older work", author: "Author")
        let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(KudosBackupWork(work: work)))
            as? [String: Any]
        #expect(old?["coverRecipeJSON"] == nil)
        let decoded = try JSONDecoder().decode(KudosBackupWork.self,
            from: JSONSerialization.data(withJSONObject: old ?? [:]))
        #expect(decoded.coverRecipeJSON == nil)

        let defaults = try testDefaults()
        let settings = KudosBackupSettings.capture(defaults: defaults)
        #expect(settings.useEmbeddedCoverArt == nil)
        let oldSettings = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings))
            as? [String: Any]
        #expect(oldSettings?["useEmbeddedCoverArt"] == nil)
        defaults.set(false, forKey: "useEmbeddedCoverArt")
        let switched = KudosBackupSettings.capture(defaults: defaults)
        #expect(switched.useEmbeddedCoverArt == false)
        let roundTripped = try JSONDecoder().decode(KudosBackupSettings.self,
            from: JSONEncoder().encode(switched))
        #expect(roundTripped.useEmbeddedCoverArt == false)
        defaults.set(true, forKey: "useEmbeddedCoverArt")
        settings.apply(to: defaults)
        #expect(defaults.bool(forKey: "useEmbeddedCoverArt"))
        switched.apply(to: defaults)
        #expect(defaults.bool(forKey: "useEmbeddedCoverArt") == false)
    }

    @Test func archiveRoundTripPreservesManifestAndAssets() throws {
        let defaults = try testDefaults()
        defaults.set("sepia", forKey: "appTheme")
        defaults.set(21.0, forKey: "readerFontPt")

        let work = SavedWork(title: "Backup Work", author: "Archivist")
        work.isSaved = true
        work.wordCount = 42_000
        work.workFandoms = ["Archive Test"]
        work.pinCover(salt: 2)
        work.tags = [Tag(name: "Comfort Read")]
        work.kudos = 890
        work.bookmarks = 56
        work.downloadedAt = Date(timeIntervalSince1970: 1_700_000_000)
        let epub = Data("epub-data".utf8)
        try epub.write(to: work.fileURL)

        let bookmark = Bookmark(
            title: "AO3",
            urlString: "https://archiveofourown.org/works/123"
        )
        let font = CustomFont(
            name: "Backup Font",
            fileName: "\(UUID().uuidString).ttf"
        )
        let fontData = Data("font-data".utf8)
        try fontData.write(to: font.fileURL)
        defer {
            try? FileManager.default.removeItem(at: work.fileURL)
            try? FileManager.default.removeItem(at: font.fileURL)
        }

        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [bookmark],
            fonts: [font],
            readingQueues: [],
            defaults: defaults
        )
        let backupURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("kudosbackup")
        try contents.zipData().write(to: backupURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: backupURL) }
        let decoded = try KudosBackupContents.read(from: backupURL)

        // The `.kudosbackup` on disk is a single regular file — a real ZIP.
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: backupURL.path, isDirectory: &isDirectory))
        #expect(!isDirectory.boolValue)
        #expect(decoded.manifest.version == KudosBackupManifest.currentVersion)
        #expect(decoded.manifest.works.first?.title == "Backup Work")
        #expect(decoded.manifest.works.first?.userTags == ["Comfort Read"])
        // AO3 stat counts survive the archive. `bookmarks` was added to
        // `KudosBackupWork` without a manifest version bump, on the basis that
        // `decodeIfPresent` keeps it compatible both ways — so it needs to
        // actually round-trip, not just decode.
        #expect(decoded.manifest.works.first?.kudos == 890)
        #expect(decoded.manifest.works.first?.bookmarks == 56)
        #expect(decoded.manifest.works.first?.downloadedAt == work.downloadedAt)
        #expect(decoded.manifest.works.first?.coverRecipeJSON == work.coverRecipeJSON)
        #expect(decoded.manifest.bookmarks.first?.urlString == bookmark.urlString)
        #expect(decoded.manifest.bookmarks.first?.id == bookmark.id)
        #expect(decoded.manifest.fonts.first?.fileName == font.fileName)
        #expect(decoded.manifest.settings.appTheme == "sepia")
        #expect(decoded.manifest.settings.readerFontPt == 21)
        #expect(decoded.epubData(for: work.id) == epub)
        #expect(
            decoded.fontFiles.isEmpty,
            "ZIP fonts must stay unextracted at read; use fontData(for:)"
        )
        #expect(decoded.fontData(for: font.fileName) == fontData)
    }

    @Test func authorIdentityTravelsInTheBackupWithoutAVersionBump() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let sourceConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let sourceContainer = try ModelContainer(
            for: schema,
            configurations: [sourceConfiguration]
        )
        let sourceContext = ModelContext(sourceContainer)
        let route = try #require(AO3AuthorRoute(
            username: "Avery_Archive",
            pseud: "Avery Writes"
        ))
        let identity = AO3AuthorIdentity(route: route, displayName: "Avery Writes")
        let work = SavedWork(title: "Identity Work", author: "Avery Writes")
        work.verifiedAuthorIdentities = [identity]
        sourceContext.insert(work)
        try sourceContext.save()

        let persisted = try #require(sourceContext.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(persisted.verifiedAuthorIdentities == [identity])

        let contents = try KudosBackupService.makeContents(
            works: [persisted],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let targetConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let targetContainer = try ModelContainer(
            for: schema,
            configurations: [targetConfiguration]
        )
        let targetContext = ModelContext(targetContainer)

        _ = try KudosBackupService.restore(
            contents,
            into: targetContext,
            defaults: try testDefaults()
        )

        let restored = try #require(targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.author == "Avery Writes")
        // T-541: the bylines as AO3 accounts travel, so they stay tappable after a restore.
        #expect(restored.verifiedAuthorIdentities == [identity])
        #expect(contents.manifest.version == KudosBackupManifest.currentVersion)
    }

    @Test func downloadedAtUsesRecencyAndAnAbsentKeyNeverClearsIt() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let id = UUID()
        let localDate = Date(timeIntervalSince1970: 100)

        let local = SavedWork(id: id, title: "Local", author: "Writer")
        local.downloadedAt = localDate
        local.lastModifiedAt = Date(timeIntervalSince1970: 200)
        local.hasEPUB = false
        context.insert(local)
        try context.save()

        let absent = SavedWork(id: id, title: "Incoming", author: "Writer")
        absent.downloadedAt = nil
        absent.lastModifiedAt = Date(timeIntervalSince1970: 300)
        absent.hasEPUB = false
        let absentContents = try KudosBackupService.makeContents(
            works: [absent], bookmarks: [], fonts: [], readingQueues: [], defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(absentContents, into: context, defaults: try testDefaults())
        #expect(local.downloadedAt == localDate)

        let incomingDate = Date(timeIntervalSince1970: 250)
        let present = SavedWork(id: id, title: "Newest", author: "Writer")
        present.downloadedAt = incomingDate
        present.lastModifiedAt = Date(timeIntervalSince1970: 400)
        present.hasEPUB = false
        let presentContents = try KudosBackupService.makeContents(
            works: [present], bookmarks: [], fonts: [], readingQueues: [], defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(presentContents, into: context, defaults: try testDefaults())
        #expect(local.downloadedAt == incomingDate)
    }

    @Test func restoreMergesRecordsTagsAssetsAndSettings() throws {
        let sourceDefaults = try testDefaults()
        sourceDefaults.set(false, forKey: "hideMatureContent")
        sourceDefaults.set("dark", forKey: "appTheme")
        let olderLocalDate = Date(timeIntervalSince1970: 100)
        let newerArchiveDate = Date(timeIntervalSince1970: 200)

        let archivedWork = SavedWork(title: "Restored Work", author: "Writer")
        archivedWork.isFavorite = true
        archivedWork.isFinished = true
        archivedWork.wordCount = 99_001
        archivedWork.lastSpineIndex = 4
        archivedWork.tags = [Tag(name: "Re-read")]
        archivedWork.markProgressModified(newerArchiveDate)
        let epub = try Data(contentsOf: EPUBTests.sampleEPUB)
        try epub.write(to: archivedWork.fileURL)

        let archivedBookmark = Bookmark(
            title: "Restored Link",
            urlString: "https://archiveofourown.org/works/456"
        )
        defer { try? FileManager.default.removeItem(at: archivedWork.fileURL) }

        let contents = try KudosBackupService.makeContents(
            works: [archivedWork],
            bookmarks: [archivedBookmark],
            fonts: [],
            readingQueues: [],
            defaults: sourceDefaults
        )

        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let existing = SavedWork(
            id: archivedWork.id,
            title: "Old Title",
            author: "Old Author"
        )
        existing.pinCover(salt: 1)
        let localCover = existing.coverRecipeJSON
        existing.markModified(olderLocalDate)
        context.insert(existing)
        let targetDefaults = try testDefaults()

        let summary = try KudosBackupService.restore(
            contents,
            into: context,
            defaults: targetDefaults
        )

        let restoredWorks = try context.fetch(FetchDescriptor<SavedWork>())
        let restored = try #require(restoredWorks.first)
        let restoredBookmarks = try context.fetch(FetchDescriptor<Bookmark>())
        let restoredTags = try context.fetch(FetchDescriptor<Kudos.Tag>())

        // The local pin's tier follows the restored word count, so the restore reconciles it once.
        #expect(summary == .init(works: 1, bookmarks: 1, fonts: 0, reconciledCoverPins: 1))
        #expect(restoredWorks.count == 1)
        #expect(restored.title == "Restored Work")
        #expect(restored.author == "Writer")
        // The local Shuffle wins (salt and pinnedAt kept); its length tier follows the merged
        // word count, so a stale pin cannot hide a refresh (Codex's final T-524c review).
        let localJSON = try #require(localCover)
        let restoredJSON = try #require(restored.coverRecipeJSON)
        let localPin = try #require(GeneratedCoverRecipe.supportedPin(in: localJSON))
        let restoredPin = try #require(GeneratedCoverRecipe.supportedPin(in: restoredJSON))
        #expect(restoredPin.salt == localPin.salt)
        #expect(restoredPin.pinnedAt == localPin.pinnedAt)
        #expect(restoredPin.tier == restored.coverTier)
        #expect(restored.isFavorite)
        #expect(restored.isFinished)
        #expect(restored.wordCount == 99_001)
        #expect(restored.lastSpineIndex == 4)
        #expect(restored.tags.map(\.name) == ["Re-read"])
        #expect(restored.hasEPUB)
        #expect(try Data(contentsOf: restored.fileURL) == epub)
        #expect(restoredBookmarks.first?.title == "Restored Link")
        #expect(restoredTags.map { $0.name } == ["Re-read"])
        #expect(targetDefaults.bool(forKey: "hideMatureContent") == false)
        #expect(targetDefaults.string(forKey: "appTheme") == "dark")

        try? FileManager.default.removeItem(at: restored.fileURL)
    }

    /// M15a/M20 regression: the final font-write failure happens after restore has
    /// already changed the work and inserted its tag, bookmark, saved-for-later
    /// queue, and font row. Saving the caller after the throw emulates its next
    /// autosave tick; before the isolated-context boundary, that save persisted all
    /// of those partial mutations and this test failed.
    @Test func failedRestoreLeavesNoSwiftDataMutationsVisibleAfterCallerAutosave() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let workID = UUID()

        let localWork = SavedWork(id: workID, title: "Local Title", author: "Local Author")
        localWork.markModified(Date(timeIntervalSince1970: 100))
        context.insert(localWork)
        try context.save()

        let archivedWork = SavedWork(
            id: workID,
            title: "Archive Title",
            author: "Archive Author"
        )
        archivedWork.tags = [Tag(name: "archive-tag")]
        archivedWork.markModified(Date(timeIntervalSince1970: 200))
        let archivedBookmark = Bookmark(
            title: "Archive Bookmark",
            urlString: "https://archiveofourown.org/works/12345"
        )
        let baseName = "conflict-\(UUID().uuidString)"
        let safeName = "\(baseName).ttf"
        let occupiedURL = Storage.fontsDirectory.appendingPathComponent(safeName)
        let conflictURL = Storage.fontsDirectory.appendingPathComponent(
            "\(baseName)-restored-1.ttf"
        )
        defer {
            try? FileManager.default.removeItem(at: occupiedURL)
            try? FileManager.default.removeItem(at: conflictURL)
        }
        try Data("occupied".utf8).write(to: occupiedURL)
        try FileManager.default.createDirectory(at: conflictURL, withIntermediateDirectories: true)

        let archivedFont = CustomFont(name: "Archive Font", fileName: safeName)
        let baseContents = try KudosBackupService.makeContents(
            works: [archivedWork],
            bookmarks: [archivedBookmark],
            fonts: [archivedFont],
            readingQueues: [],
            defaults: try testDefaults()
        )

        let descriptor = CTFontDescriptorCreateWithNameAndSize("Helvetica" as CFString, 12.0)
        let fontURL = try #require(CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL)
        let validFontData = try Data(contentsOf: fontURL)

        let contents = KudosBackupContents(
            manifest: baseContents.manifest,
            fontFiles: [safeName: validFontData]
        )

        var restoreError: NSError?
        do {
            _ = try KudosBackupService.restore(
                contents,
                into: context,
                defaults: try testDefaults()
            )
            Issue.record("Expected the font write onto an occupied restored-name directory to fail")
        } catch {
            restoreError = error as NSError
        }
        // Prove this reached the intended late failure, rather than passing because
        // archive construction or an earlier restore phase threw for another reason.
        #expect(restoreError?.domain == NSCocoaErrorDomain)
        // An atomic write onto a directory: Cocoa calls it fileWriteUnknown (512) on some
        // systems and fileNoSuchFile (4) on others (the iOS 27 simulator). Either is the
        // write this test means to fail; pinned to 512 alone, the test failed on the OS, not
        // on the code.
        #expect([512, 4].contains(restoreError?.code ?? -1))

        try context.save()
        let observer = ModelContext(container)
        let works = try observer.fetch(FetchDescriptor<SavedWork>())
        let persistedWork = try #require(works.first)
        #expect(works.count == 1)
        #expect(persistedWork.title == "Local Title")
        #expect(persistedWork.author == "Local Author")
        #expect(persistedWork.tags.isEmpty)
        #expect(try observer.fetch(FetchDescriptor<Kudos.Tag>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<Bookmark>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<CustomFont>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<WorkCollection>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<ReadingQueue>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<ReadingQueueMembership>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<SavedSearch>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<SyncTombstone>()).isEmpty)
        #expect(try observer.fetch(FetchDescriptor<ReadingAnnotation>()).isEmpty)
    }

    @Test func backupRestoresReadingQueuesAndPreservedEPUBs() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let sourceContainer = try ModelContainer(for: schema, configurations: [configuration])
        let sourceContext = ModelContext(sourceContainer)

        let work = SavedWork(
            title: "Queued Work",
            author: "Queue Writer",
            sourceURL: "https://archiveofourown.org/works/789"
        )
        work.hasEPUB = true
        work.ao3WorkID = 789
        sourceContext.insert(work)
        let queuedEPUB = try Data(contentsOf: EPUBTests.sampleEPUB)
        try queuedEPUB.write(to: work.fileURL)
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: sourceContext)
        ReadingQueueService.add(work, to: queue, in: sourceContext)
        work.epubPreservationStatus = .preserved
        try sourceContext.save()

        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [queue],
            defaults: try testDefaults()
        )

        let targetContainer = try ModelContainer(for: schema, configurations: [configuration])
        let targetContext = ModelContext(targetContainer)
        let summary = try KudosBackupService.restore(
            contents,
            into: targetContext,
            defaults: try testDefaults()
        )

        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        let restoredQueues = try targetContext.fetch(FetchDescriptor<ReadingQueue>())
        let restoredQueue = try #require(restoredQueues.first { $0.kind == .savedForLater })

        #expect(summary.works == 1)
        #expect(restored.ao3WorkID == 789)
        #expect(restored.isQueuedForLater)
        #expect(restored.isInSavedForLaterQueue)
        #expect(restored.epubPreservationStatus == .preserved)
        #expect(restoredQueue.memberships.count == 1)
        #expect(try Data(contentsOf: restored.fileURL) == queuedEPUB)

        try? FileManager.default.removeItem(at: restored.fileURL)
    }

    @Test func restoreMergesByAO3WorkIDBeforeUUID() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let olderLocalDate = Date(timeIntervalSince1970: 100)
        let newerArchiveDate = Date(timeIntervalSince1970: 200)

        let archivedWork = SavedWork(
            title: "Archived AO3 Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/13579"
        )
        archivedWork.ao3WorkID = 13_579
        archivedWork.markModified(newerArchiveDate)
        let contents = try KudosBackupService.makeContents(
            works: [archivedWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )

        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let existing = SavedWork(
            title: "Existing AO3 Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/13579?view_full_work=true"
        )
        existing.ao3WorkID = 13_579
        existing.markModified(olderLocalDate)
        context.insert(existing)

        _ = try KudosBackupService.restore(
            contents,
            into: context,
            defaults: try testDefaults()
        )

        let works = try context.fetch(FetchDescriptor<SavedWork>())
        let restored = try #require(works.first)
        #expect(works.count == 1)
        #expect(restored.id == existing.id)
        #expect(restored.title == "Archived AO3 Work")
    }

    @Test func restoreMergesByCanonicalAO3URLBeforeUUID() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let olderLocalDate = Date(timeIntervalSince1970: 100)
        let newerArchiveDate = Date(timeIntervalSince1970: 200)

        let archivedWork = SavedWork(
            title: "Archived URL Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/downloads/24680/work.epub"
        )
        archivedWork.markModified(newerArchiveDate)
        let contents = try KudosBackupService.makeContents(
            works: [archivedWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )

        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let existing = SavedWork(
            title: "Existing URL Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/24680?view_full_work=true#main"
        )
        existing.markModified(olderLocalDate)
        context.insert(existing)

        _ = try KudosBackupService.restore(
            contents,
            into: context,
            defaults: try testDefaults()
        )

        let works = try context.fetch(FetchDescriptor<SavedWork>())
        let restored = try #require(works.first)
        #expect(works.count == 1)
        #expect(restored.id == existing.id)
        #expect(restored.title == "Archived URL Work")
    }

    @Test func restorePreservedStatusWithMissingEPUBBecomesMissingFile() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let sourceContainer = try ModelContainer(for: schema, configurations: [configuration])
        let sourceContext = ModelContext(sourceContainer)

        let work = SavedWork(
            title: "Missing Preserved EPUB",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/8642"
        )
        work.hasEPUB = true
        work.ao3WorkID = 8_642
        sourceContext.insert(work)
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: sourceContext)
        ReadingQueueService.add(work, to: queue, in: sourceContext)
        work.epubPreservationStatus = .preserved
        try? FileManager.default.removeItem(at: work.fileURL)
        try sourceContext.save()

        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [queue],
            defaults: try testDefaults()
        )

        let targetContainer = try ModelContainer(for: schema, configurations: [configuration])
        let targetContext = ModelContext(targetContainer)
        _ = try KudosBackupService.restore(
            contents,
            into: targetContext,
            defaults: try testDefaults()
        )

        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.isQueuedForLater)
        #expect(!restored.hasEPUB)
        #expect(restored.epubPreservationStatus == .missingFile)
    }

    @Test func restoreSkipsMembershipReferencingMissingWork() throws {
        let queueID = UUID()
        let missingWorkID = UUID()
        let membershipID = UUID()
        let manifest = """
        {
          "version": 2,
          "exportedAt": "2026-06-30T00:00:00Z",
          "works": [],
          "bookmarks": [],
          "fonts": [],
          "readingQueues": [
            {
              "id": "\(queueID.uuidString)",
              "name": "Broken Queue",
              "kindRaw": "custom",
              "sortOrder": 3,
              "dateCreated": "2026-06-30T00:00:00Z",
              "dateUpdated": "2026-06-30T00:00:00Z"
            }
          ],
          "readingQueueMemberships": [
            {
              "id": "\(membershipID.uuidString)",
              "queueID": "\(queueID.uuidString)",
              "workID": "\(missingWorkID.uuidString)",
              "queuedAt": "2026-06-30T00:00:00Z",
              "sortOrderInQueue": 0,
              "note": ""
            }
          ],
          "settings": {}
        }
        """
        let wrapper = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: Data(manifest.utf8))
        ])
        let contents = try KudosBackupContents(fileWrapper: wrapper)
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<ReadingQueueMembership>()).isEmpty)
    }

    @Test func versionOneBackupDefaultsQueueFields() throws {
        let manifest = """
        {
          "version": 1,
          "exportedAt": "2026-06-30T00:00:00Z",
          "works": [
            { "id": "\(UUID().uuidString)", "title": "Old Work", "author": "Someone", "kudos": 890 }
          ],
          "bookmarks": [],
          "fonts": [],
          "settings": {}
        }
        """
        let wrapper = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: Data(manifest.utf8))
        ])

        let contents = try KudosBackupContents(fileWrapper: wrapper)

        #expect(contents.manifest.version == 1)
        #expect(contents.manifest.readingQueues.isEmpty)
        #expect(contents.manifest.readingQueueMemberships.isEmpty)
        #expect(contents.manifest.settings.autoPreserveSmallSeriesOnSaveForLater == false)
        #expect(contents.manifest.settings.autoPreserveSeriesWorkThreshold == 5)
        // An archive written before `bookmarks` existed must still decode, with
        // the field absent rather than defaulted-over-a-real-value. This is the
        // half of the no-version-bump argument that the round-trip test can't
        // reach, since the current writer always emits the key.
        #expect(contents.manifest.works.first?.kudos == 890)
        #expect(contents.manifest.works.first?.bookmarks == 0)
    }

    @Test func unsupportedBackupVersionIsRejected() throws {
        let manifest = KudosBackupManifest(
            version: 99,
            works: [],
            bookmarks: [],
            fonts: [],
            settings: .capture(defaults: try testDefaults())
        )
        let zipData = try KudosBackupContents(manifest: manifest).zipData()

        #expect(throws: KudosBackupError.self) {
            _ = try KudosBackupContents(zipData: zipData)
        }
    }

    /// The current writer produces a single ZIP file, but backups exported by
    /// pre-archive versions are directory packages — those must remain
    /// importable forever via the same `read(from:)` entry point.
    @Test func legacyDirectoryPackageBackupRemainsReadable() throws {
        let defaults = try testDefaults()
        let work = SavedWork(title: "Legacy Work", author: "Archivist")
        let epub = Data("legacy-epub-data".utf8)
        try epub.write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )

        // Write the old on-disk shape by hand — production code no longer can.
        let packageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("kudosbackup")
        let wrapper = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: try contents.manifestData()),
            "Works": FileWrapper(directoryWithFileWrappers: [
                "\(work.id.uuidString).epub": FileWrapper(regularFileWithContents: epub)
            ]),
            "Fonts": FileWrapper(directoryWithFileWrappers: [:])
        ])
        try wrapper.write(to: packageURL, options: .atomic, originalContentsURL: nil)
        defer { try? FileManager.default.removeItem(at: packageURL) }

        let decoded = try KudosBackupContents.read(from: packageURL)
        #expect(decoded.manifest.works.first?.title == "Legacy Work")
        #expect(decoded.epubData(for: work.id) == epub)
    }

    /// A truncated archive — the partially-written state an interrupted copy
    /// or crash could leave behind — must never decode as a valid backup.
    @Test func truncatedArchiveIsRejectedAsInvalid() throws {
        let manifest = KudosBackupManifest(
            works: [],
            bookmarks: [],
            fonts: [],
            settings: .capture(defaults: try testDefaults())
        )
        let zipData = try KudosBackupContents(manifest: manifest).zipData()

        let truncated = zipData.prefix(zipData.count / 2)
        #expect(throws: KudosBackupError.self) {
            _ = try KudosBackupContents(zipData: Data(truncated))
        }
    }

    /// The streaming exporter (makeExportPlan + writeArchive) must produce an
    /// archive equivalent to the in-memory path: same entry names in the same
    /// order, identical asset bytes, and a manifest differing only in its
    /// `exportedAt` timestamp. Also covers the lenient-asset rule — a work
    /// whose EPUB file is missing is skipped without failing the export.
    @Test func streamedExportMatchesTheInMemoryArchive() throws {
        let defaults = try testDefaults()
        let work = SavedWork(title: "Streamed Work", author: "Archivist")
        work.hasEPUB = true
        let epub = Data("streamed-epub-data".utf8)
        try epub.write(to: work.fileURL)
        let ghost = SavedWork(title: "Ghost Work", author: "Archivist")
        ghost.hasEPUB = true // claims an EPUB, but no file exists on disk
        defer { try? FileManager.default.removeItem(at: work.fileURL) }

        let inMemory = try KudosBackupService.makeContents(
            works: [work, ghost],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        ).zipData()

        let plan = try KudosBackupService.makeExportPlan(
            works: [work, ghost],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("kudosbackup")
        defer { try? FileManager.default.removeItem(at: destination) }
        try KudosBackupService.writeArchive(plan, to: destination)

        let streamed = try Data(contentsOf: destination)
        let inMemoryZip = try MiniZip(data: inMemory, limits: .backup)
        let streamedZip = try MiniZip(data: streamed, limits: .backup)
        #expect(streamedZip.names == inMemoryZip.names)
        for name in streamedZip.names where name != "manifest.json" {
            #expect(streamedZip.data(named: name) == inMemoryZip.data(named: name))
        }

        // Same decoded manifest contents (the two exports differ only in
        // their independently-captured `exportedAt` timestamps).
        let decoded = try KudosBackupContents.read(from: destination)
        let reference = try KudosBackupContents(zipData: inMemory)
        #expect(decoded.manifest.works == reference.manifest.works)
        #expect(decoded.manifest.settings == reference.manifest.settings)
        #expect(decoded.epubData(for: work.id) == epub)
        #expect(decoded.epubData(for: ghost.id) == nil)
    }

    /// The streaming writer itself has no ceilings (ZIP64), so `writeArchive`
    /// must refuse — before writing anything — any export the reader's
    /// `.backup` limits would reject on import: entry count, per-file size,
    /// and total size all stay symmetric between export and restore.
    @Test func exportRefusesArchivesTheReaderWouldReject() throws {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExportCaps-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let assetURL = staging.appendingPathComponent("asset.epub")
        try Data(count: 100).write(to: assetURL)
        let plan = KudosBackupExportPlan(
            manifestData: Data(#"{"version":7}"#.utf8),
            assets: [.init(entryName: "Works/asset.epub", fileURL: assetURL)]
        )
        let destination = staging.appendingPathComponent("out.kudosbackup")

        func limits(entries: Int = 10, single: Int = 1_000, total: Int = 1_000) -> MiniZip.Limits {
            MiniZip.Limits(
                maxEntryCount: entries,
                maxSingleEntryUncompressedSize: single,
                maxTotalUncompressedSize: total,
                maxCompressionRatio: 1100
            )
        }

        // Manifest + 1 asset = 2 entries > 1; the 100-byte asset > 50; and
        // 13-byte manifest + 100-byte asset > 60.
        #expect(throws: KudosBackupExportError.self) {
            try KudosBackupService.writeArchive(plan, to: destination, limits: limits(entries: 1))
        }
        #expect(throws: KudosBackupExportError.self) {
            try KudosBackupService.writeArchive(plan, to: destination, limits: limits(single: 50))
        }
        #expect(throws: KudosBackupExportError.self) {
            try KudosBackupService.writeArchive(plan, to: destination, limits: limits(total: 60))
        }
        // Preflight failures never create the destination file at all.
        #expect(!FileManager.default.fileExists(atPath: destination.path))

        // The same plan passes under the real `.backup` limits, and the
        // resulting archive parses under the same reader profile.
        try KudosBackupService.writeArchive(plan, to: destination)
        let written = try MiniZip(data: Data(contentsOf: destination), limits: .backup)
        #expect(written.names == ["manifest.json", "Works/asset.epub"])
    }

    // MARK: - A2-F1: stale-archive tag-merge safety

    /// A2-F1 regression: a stale archive (older than the local tag) must never remove
    /// a tag the user added since. There's no per-tag tombstone, so the only safe
    /// policy is to never infer removal from absence.
    @Test func staleArchiveWithoutTagsDoesNotRemoveNewerLocalTag() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let olderArchiveDate = Date(timeIntervalSince1970: 100)
        let newerLocalDate = Date(timeIntervalSince1970: 200)
        let workID = UUID()

        let sourceConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let sourceContainer = try ModelContainer(for: schema, configurations: [sourceConfiguration])
        let sourceContext = ModelContext(sourceContainer)
        let staleWork = SavedWork(id: workID, title: "Tagged Work", author: "Writer")
        staleWork.markModified(olderArchiveDate)
        sourceContext.insert(staleWork)
        try sourceContext.save()
        let staleContents = try KudosBackupService.makeContents(
            works: [staleWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )

        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let localWork = SavedWork(id: workID, title: "Tagged Work", author: "Writer")
        localWork.tags = [Tag(name: "fluff")]
        localWork.markModified(newerLocalDate)
        context.insert(localWork)
        try context.save()

        _ = try KudosBackupService.restore(
            staleContents,
            into: context,
            defaults: try testDefaults()
        )

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.tags.map(\.name) == ["fluff"])
    }

    /// A2-F1: restoring the same archive twice must not duplicate the tags it adds.
    @Test func repeatedRestoreOfArchiveTagsIsIdempotent() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let archivedWork = SavedWork(title: "Idempotent Work", author: "Writer")
        archivedWork.tags = [Tag(name: "found family")]
        let contents = try KudosBackupService.makeContents(
            works: [archivedWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )

        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.tags.map(\.name) == ["found family"])
        #expect(try context.fetch(FetchDescriptor<Kudos.Tag>()).count == 1)
    }

    // MARK: - A5-F3: backup EPUB validation before replacement

    /// A5-F3 regression: corrupt/untrusted incoming EPUB bytes must be preflighted
    /// through the hardened validator and skipped without touching the existing
    /// valid file, `hasEPUB`, or preservation state.
    @Test func invalidBackupEPUBLeavesValidLocalEPUBUnchanged() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let workID = UUID()
        // The archive is deliberately NEWER than the local record. Byte
        // replacement now also requires the incoming record to be the fresher
        // one (review finding 2), and this case is about the VALIDATOR: the
        // hostile bytes have to be allowed as far as the preflight, or the
        // thing under test never runs and the assertion below would pass for
        // the wrong reason.
        let newerArchiveDate = Date(timeIntervalSince1970: 900)
        let olderLocalDate = Date(timeIntervalSince1970: 100)

        let sourceWork = SavedWork(id: workID, title: "Corrupted Restore", author: "Writer")
        sourceWork.markModified(newerArchiveDate)
        let baseContents = try KudosBackupService.makeContents(
            works: [sourceWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let corruptContents = KudosBackupContents(
            manifest: baseContents.manifest,
            epubFiles: [workID: Data("not-an-epub".utf8)],
            fontFiles: [:]
        )

        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let localWork = SavedWork(id: workID, title: "Corrupted Restore", author: "Writer")
        localWork.hasEPUB = true
        localWork.markModified(olderLocalDate)
        context.insert(localWork)
        let validEPUB = try Data(contentsOf: EPUBTests.sampleEPUB)
        try validEPUB.write(to: localWork.fileURL)
        // Preservation status is only meaningful alongside a queue membership
        // (ReadingQueueService.normalize resets un-queued works to .notPreserved,
        // called as part of every restore) — queue it (after the file exists, so
        // normalize's own file check doesn't downgrade it) so this assertion
        // reflects a real, stable state rather than one the app's own
        // normalization pass would immediately correct regardless of the
        // backup-validation fix under test.
        let queue = ReadingQueueService.ensureSavedForLaterQueue(in: context)
        ReadingQueueService.add(localWork, to: queue, in: context)
        // Deliberately NOT `.preserved`. D7 (`mayReplaceEPUB`) now refuses to replace a
        // preserved work's bytes at all, so with `.preserved` the corrupt payload would never
        // reach `EPUBDocument.inspectPackage` and this test would pass without exercising the
        // A5-F3 validator it exists to test — green for the wrong reason. The preserved case
        // has its own coverage in ArchiveTrustBoundaryTests; this fixture keeps the validator
        // on the hook.
        localWork.epubPreservationStatus = .notPreserved
        // Queueing the work stamps it "modified now", which made the local record the newer
        // one: `mayReplaceEPUB` then refused the bytes before the validator saw them, and the
        // count below stayed 0. Put the older clock back so the archive is the fresher copy,
        // as the comment at the top of this test requires.
        localWork.markModified(olderLocalDate)
        try context.save()
        defer { try? FileManager.default.removeItem(at: localWork.fileURL) }

        let summary = try KudosBackupService.restore(
            corruptContents,
            into: context,
            defaults: try testDefaults()
        )

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.hasEPUB)
        #expect(try Data(contentsOf: restored.fileURL) == validEPUB)
        #expect(summary.skippedInvalidEPUBs == 1)
    }

    /// Validator/extractor-asymmetry regression: a backup EPUB can be
    /// structurally valid — readable container/OPF/spine — while carrying one
    /// extra entry, unsafely named, that the OPF never references.
    /// `EPUBDocument.inspectPackage` (the A5-F3 preflight) only reads
    /// container/OPF/spine by exact name, so if entry-name safety were only
    /// checked during real extraction/`unzip`, this archive would pass
    /// preflight, overwrite the valid local EPUB, and only fail later when the
    /// reader actually opened it — after the original, possibly
    /// non-redownloadable EPUB was already gone. `MiniZip` now validates every
    /// entry's name while parsing the central directory (not just at `unzip`
    /// time), so this whole archive is rejected at preflight and the local
    /// EPUB is left untouched.
    @Test func backupEPUBWithUnreferencedHostileEntryLeavesValidLocalEPUBUnchanged() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let workID = UUID()

        // The archive is deliberately NEWER than the local record. Byte
        // replacement now also requires the incoming record to be the fresher
        // one (review finding 2), and this case is about the VALIDATOR: the
        // hostile bytes have to be allowed as far as the preflight, or the
        // thing under test never runs and the assertion below would pass for
        // the wrong reason.
        let sourceWork = SavedWork(id: workID, title: "Hostile Blob", author: "Writer")
        sourceWork.markModified(Date(timeIntervalSince1970: 900))
        let baseContents = try KudosBackupService.makeContents(
            works: [sourceWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let hostileEPUB = HostileZipFixture.build(
            HostileZipFixture.minimalValidEPUBEntries + [
                HostileZipFixture.Entry(name: "../evil.txt", payload: Data("hostile".utf8))
            ]
        )
        let hostileContents = KudosBackupContents(
            manifest: baseContents.manifest,
            epubFiles: [workID: hostileEPUB],
            fontFiles: [:]
        )

        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let localWork = SavedWork(id: workID, title: "Hostile Blob", author: "Writer")
        localWork.markModified(Date(timeIntervalSince1970: 100))
        localWork.hasEPUB = true
        context.insert(localWork)
        let validEPUB = try Data(contentsOf: EPUBTests.sampleEPUB)
        try validEPUB.write(to: localWork.fileURL)
        try context.save()
        defer { try? FileManager.default.removeItem(at: localWork.fileURL) }

        let summary = try KudosBackupService.restore(
            hostileContents,
            into: context,
            defaults: try testDefaults()
        )

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.hasEPUB)
        #expect(try Data(contentsOf: restored.fileURL) == validEPUB)
        #expect(summary.skippedInvalidEPUBs == 1)
    }

    /// A5-F3: a tombstone-suppressed (explicitly deleted) work must never write its
    /// archived EPUB blob to disk, even when the archive carries valid bytes.
    @Test func tombstoneSuppressedWorkDoesNotWriteEPUBBlob() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let workID = UUID()
        let olderArchiveDate = Date(timeIntervalSince1970: 100)
        let deletionDate = Date(timeIntervalSince1970: 200)
        // No real bytes are ever written to `workID`'s on-disk path during setup
        // (the archive's EPUB is injected directly into the manifest below), so
        // the "never written" assertion at the end only reflects what restore()
        // itself did — not test setup.
        let staleWork = SavedWork(id: workID, title: "Deleted Work", author: "Writer")
        staleWork.markModified(olderArchiveDate)
        let baseContents = try KudosBackupService.makeContents(
            works: [staleWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let staleContents = KudosBackupContents(
            manifest: baseContents.manifest,
            epubFiles: [workID: try Data(contentsOf: EPUBTests.sampleEPUB)],
            fontFiles: [:]
        )

        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        context.insert(SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            createdAt: deletionDate
        ))
        try context.save()

        _ = try KudosBackupService.restore(
            staleContents,
            into: context,
            defaults: try testDefaults()
        )

        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)
        let neverWrittenPath = SavedWork(id: workID, title: "x", author: "y").fileURL.path
        #expect(!FileManager.default.fileExists(atPath: neverWrittenPath))
    }

    @Test func collectionDescriptionAndSortOrderSurviveExportImportRoundTrip() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let collectionID = UUID(uuidString: "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff")!
        let dateAdded = Date(timeIntervalSince1970: 1_719_403_200) // 2024-06-26T12:00:00Z

        let sourceConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let sourceContainer = try ModelContainer(for: schema, configurations: [sourceConfiguration])
        let sourceContext = ModelContext(sourceContainer)
        let collection = WorkCollection(name: "Comfort shelf")
        collection.id = collectionID
        collection.dateAdded = dateAdded
        collection.createdAt = dateAdded
        collection.lastModifiedAt = dateAdded
        // Passthrough fields — iOS never edits these in UI, but must keep them.
        collection.collectionDescription = "Android-written shelf notes"
        collection.sortOrder = 7
        sourceContext.insert(collection)
        try sourceContext.save()

        let contents = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            collections: [collection],
            readingQueues: [],
            defaults: try testDefaults()
        )
        #expect(contents.manifest.collections.count == 1)
        #expect(contents.manifest.collections.first?.id == collectionID)
        #expect(contents.manifest.collections.first?.description == "Android-written shelf notes")
        #expect(contents.manifest.collections.first?.sortOrder == 7)

        // Wire keys match Android exactly (property names on KudosBackupCollection).
        let manifestJSON = try JSONSerialization.jsonObject(
            with: contents.manifestData()
        ) as? [String: Any]
        let collectionsArray = try #require(manifestJSON?["collections"] as? [[String: Any]])
        let firstJSON = try #require(collectionsArray.first)
        #expect(firstJSON["description"] as? String == "Android-written shelf notes")
        #expect(firstJSON["sortOrder"] as? Int == 7)

        let targetConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let targetContainer = try ModelContainer(for: schema, configurations: [targetConfiguration])
        let targetContext = ModelContext(targetContainer)
        _ = try KudosBackupService.restore(
            contents,
            into: targetContext,
            defaults: try testDefaults()
        )
        let restored = try #require(
            try targetContext.fetch(FetchDescriptor<WorkCollection>()).first
        )
        #expect(restored.id == collectionID)
        #expect(restored.name == "Comfort shelf")
        #expect(restored.collectionDescription == "Android-written shelf notes")
        #expect(restored.sortOrder == 7)

        // Re-export must keep the values (not collapse them to nil/"").
        let reexported = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            collections: [restored],
            readingQueues: [],
            defaults: try testDefaults()
        )
        #expect(reexported.manifest.collections.first?.description == "Android-written shelf notes")
        #expect(reexported.manifest.collections.first?.sortOrder == 7)
    }

    @Test func collectionWithoutDescriptionOrSortOrderKeysStillDecodes() throws {
        // Backward compat: pre-passthrough iOS archives and any writer that omits
        // the optional keys must still load. Android BackupJson uses
        // `explicitNulls = false`, so a null description is also absent on the wire.
        let minimal = """
        {
          "version": 8,
          "exportedAt": "2026-06-26T12:00:00Z",
          "works": [],
          "bookmarks": [],
          "fonts": [],
          "collections": [
            {
              "id": "cccccccc-dddd-4eee-8fff-000000000001",
              "name": "No extras",
              "dateAdded": "2026-06-26T12:00:00Z",
              "workIDs": []
            }
          ],
          "settings": {
            "readerFontID": "system",
            "readerMode": "scroll",
            "readerTwoPage": false,
            "readerCustomize": false,
            "readerBoldText": false,
            "readerFontPt": 18,
            "readerLineHeight": 1.65,
            "readerLetterSpacing": 0,
            "readerWordSpacing": 0,
            "readerMargin": 28,
            "readerJustify": false,
            "confirmBeforeDelete": true,
            "hideMatureContent": true,
            "matureContentMode": "obscure",
            "requireBiometricToReveal": false,
            "appTheme": "light",
            "readerTheme": "light",
            "matchAppReaderTheme": true,
            "accentColorHex": "#990000",
            "autoPreserveSmallSeriesOnSaveForLater": false,
            "autoPreserveSeriesWorkThreshold": 5
          }
        }
        """
        let manifest = try decodeManifestJSON(minimal)
        let collection = try #require(manifest.collections.first)
        #expect(collection.name == "No extras")
        #expect(collection.description == nil)
        #expect(collection.sortOrder == nil)

        // Re-export path must not invent "" for a missing description.
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let wrapper = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: Data(minimal.utf8))
        ])
        let contents = try KudosBackupContents(fileWrapper: wrapper)
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())
        let restored = try #require(try context.fetch(FetchDescriptor<WorkCollection>()).first)
        #expect(restored.collectionDescription == nil)
        #expect(restored.sortOrder == nil)

        let reexported = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            collections: [restored],
            readingQueues: [],
            defaults: try testDefaults()
        )
        #expect(reexported.manifest.collections.first?.description == nil)
        #expect(reexported.manifest.collections.first?.sortOrder == nil)
        let reexportJSON = try JSONSerialization.jsonObject(
            with: reexported.manifestData()
        ) as? [String: Any]
        let reexportCollections = try #require(reexportJSON?["collections"] as? [[String: Any]])
        let reexportFirst = try #require(reexportCollections.first)
        // encodeIfPresent + Android explicitNulls=false: absent, not "".
        #expect(reexportFirst["description"] == nil)
        #expect(reexportFirst["sortOrder"] == nil)
        #expect((reexportFirst["description"] as? String) != "")
    }

    @Test func androidCollectionJSONShapeDecodesAndReexportsUnchanged() throws {
        // Hand-written from Kotlin `BackupCollection` — not produced by our own
        // encoder — so this proves cross-platform decode. Contract
        // (BackupManifest.kt ~114-127):
        //   id: String, name: String, dateAdded: String,
        //   workIDs: List<String> = emptyList(),
        //   description: String? = null, sortOrder: Int? = null,
        //   createdAt/lastModifiedAt/deletedAt/isDeleted/
        //   permanentDeletionScheduledAt/syncStatusRaw: optional.
        let androidManifest = """
        {
          "version": 8,
          "exportedAt": "2026-06-26T12:00:00Z",
          "works": [],
          "bookmarks": [],
          "fonts": [],
          "collections": [
            {
              "id": "11111111-2222-4333-8444-555555555555",
              "name": "Android shelf",
              "dateAdded": "2026-06-26T12:00:00Z",
              "workIDs": [],
              "description": "Notes from the Android library",
              "sortOrder": 3,
              "createdAt": "2026-06-26T12:00:00Z",
              "lastModifiedAt": "2026-06-26T13:00:00Z",
              "deletedAt": null,
              "isDeleted": false,
              "permanentDeletionScheduledAt": null,
              "syncStatusRaw": "localOnly"
            },
            {
              "id": "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
              "name": "Null description shelf",
              "dateAdded": "2026-06-26T12:30:00Z",
              "workIDs": [],
              "description": null,
              "sortOrder": null
            }
          ],
          "settings": {
            "readerFontID": "system",
            "readerMode": "scroll",
            "readerTwoPage": false,
            "readerCustomize": false,
            "readerBoldText": false,
            "readerFontPt": 18,
            "readerLineHeight": 1.65,
            "readerLetterSpacing": 0,
            "readerWordSpacing": 0,
            "readerMargin": 28,
            "readerJustify": false,
            "confirmBeforeDelete": true,
            "hideMatureContent": true,
            "matureContentMode": "obscure",
            "requireBiometricToReveal": false,
            "appTheme": "light",
            "readerTheme": "light",
            "matchAppReaderTheme": true,
            "accentColorHex": "#990000",
            "autoPreserveSmallSeriesOnSaveForLater": false,
            "autoPreserveSeriesWorkThreshold": 5
          }
        }
        """
        let manifest = try decodeManifestJSON(androidManifest)
        #expect(manifest.collections.count == 2)

        let first = try #require(manifest.collections.first)
        #expect(first.id == UUID(uuidString: "11111111-2222-4333-8444-555555555555"))
        #expect(first.name == "Android shelf")
        #expect(first.description == "Notes from the Android library")
        #expect(first.sortOrder == 3)

        let second = try #require(manifest.collections.last)
        #expect(second.name == "Null description shelf")
        #expect(second.description == nil)
        #expect(second.sortOrder == nil)

        // Restore into a store, re-export, and confirm values (and nulls) survive.
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let wrapper = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: Data(androidManifest.utf8))
        ])
        let contents = try KudosBackupContents(fileWrapper: wrapper)
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let restored = try context.fetch(FetchDescriptor<WorkCollection>())
            .sorted { $0.name < $1.name }
        #expect(restored.count == 2)
        let androidShelf = try #require(restored.first { $0.name == "Android shelf" })
        #expect(androidShelf.collectionDescription == "Notes from the Android library")
        #expect(androidShelf.sortOrder == 3)
        let nullShelf = try #require(restored.first { $0.name == "Null description shelf" })
        #expect(nullShelf.collectionDescription == nil)
        #expect(nullShelf.sortOrder == nil)

        let reexported = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            collections: restored,
            readingQueues: [],
            defaults: try testDefaults()
        )
        let byName = Dictionary(
            uniqueKeysWithValues: reexported.manifest.collections.map { ($0.name, $0) }
        )
        #expect(byName["Android shelf"]?.description == "Notes from the Android library")
        #expect(byName["Android shelf"]?.sortOrder == 3)
        #expect(byName["Null description shelf"]?.description == nil)
        #expect(byName["Null description shelf"]?.sortOrder == nil)

        let reexportJSON = try JSONSerialization.jsonObject(
            with: reexported.manifestData()
        ) as? [String: Any]
        let reexportCollections = try #require(reexportJSON?["collections"] as? [[String: Any]])
        let nullJSON = try #require(
            reexportCollections.first { ($0["name"] as? String) == "Null description shelf" }
        )
        #expect(nullJSON["description"] == nil)
        #expect(nullJSON["sortOrder"] == nil)
    }

    @Test func savedSearchSurvivesExportImportRoundTrip() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self, ReadingAnnotation.self
        ])
        let searchID = UUID(uuidString: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")!
        let dateAdded = Date(timeIntervalSince1970: 1_719_403_200) // 2024-06-26T12:00:00Z
        var filters = AO3SearchFilters()
        filters.query = "hurt/comfort"
        filters.fandom = "The Untamed"
        filters.rating = .teen
        filters.completion = .complete
        filters.wordsFrom = "1000"
        filters.language = try #require(AO3SearchFilters.Language.allCases.first { $0.id == "en" })
        filters.sort = .kudos

        let sourceConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let sourceContainer = try ModelContainer(for: schema, configurations: [sourceConfiguration])
        let sourceContext = ModelContext(sourceContainer)
        let saved = SavedSearch(name: "Comfort reads", filters: filters)
        saved.id = searchID
        saved.dateAdded = dateAdded
        sourceContext.insert(saved)
        try sourceContext.save()

        let contents = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            savedSearches: [saved],
            defaults: try testDefaults()
        )
        #expect(contents.manifest.savedSearches.count == 1)
        #expect(contents.manifest.savedSearches.first?.id == searchID)
        #expect(contents.manifest.savedSearches.first?.name == "Comfort reads")
        #expect(contents.manifest.savedSearches.first?.dateAdded == dateAdded)
        #expect(contents.manifest.savedSearches.first?.filters.query == "hurt/comfort")
        #expect(contents.manifest.savedSearches.first?.filters.fandom == "The Untamed")
        #expect(contents.manifest.savedSearches.first?.filters.rating == .teen)
        #expect(contents.manifest.savedSearches.first?.filters.completion == .complete)
        #expect(contents.manifest.savedSearches.first?.filters.wordsFrom == "1000")
        #expect(contents.manifest.savedSearches.first?.filters.language.id == "en")
        #expect(contents.manifest.savedSearches.first?.filters.sort == .kudos)

        // filters must encode as a nested JSON *object*, not a string (Android
        // `BackupSavedSearch.filters: JsonObject`).
        let manifestJSON = try JSONSerialization.jsonObject(
            with: contents.manifestData()
        ) as? [String: Any]
        let savedArray = try #require(manifestJSON?["savedSearches"] as? [[String: Any]])
        let first = try #require(savedArray.first)
        #expect(first["filters"] is [String: Any])
        #expect(!(first["filters"] is String))

        let targetConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let targetContainer = try ModelContainer(for: schema, configurations: [targetConfiguration])
        let targetContext = ModelContext(targetContainer)
        _ = try KudosBackupService.restore(
            contents,
            into: targetContext,
            defaults: try testDefaults()
        )
        let restored = try #require(
            try targetContext.fetch(FetchDescriptor<SavedSearch>()).first
        )
        #expect(restored.id == searchID)
        #expect(restored.name == "Comfort reads")
        #expect(restored.dateAdded == dateAdded)
        #expect(restored.filters.query == "hurt/comfort")
        #expect(restored.filters.fandom == "The Untamed")
        #expect(restored.filters.rating == .teen)
        #expect(restored.filters.completion == .complete)
        #expect(restored.filters.wordsFrom == "1000")
        #expect(restored.filters.language.id == "en")
        #expect(restored.filters.sort == .kudos)
    }

    @Test func manifestWithoutSavedSearchesKeyStillDecodes() throws {
        // Backward compat: v1–v8 archives that predate (or Android builds that
        // omit) the key must not fail to decode.
        let minimal = """
        {
          "version": 8,
          "exportedAt": "2026-06-26T12:00:00Z",
          "works": [],
          "bookmarks": [],
          "fonts": [],
          "settings": {
            "readerFontID": "system",
            "readerMode": "scroll",
            "readerTwoPage": false,
            "readerCustomize": false,
            "readerBoldText": false,
            "readerFontPt": 18,
            "readerLineHeight": 1.65,
            "readerLetterSpacing": 0,
            "readerWordSpacing": 0,
            "readerMargin": 28,
            "readerJustify": false,
            "confirmBeforeDelete": true,
            "hideMatureContent": true,
            "matureContentMode": "obscure",
            "requireBiometricToReveal": false,
            "appTheme": "light",
            "readerTheme": "light",
            "matchAppReaderTheme": true,
            "accentColorHex": "#990000",
            "autoPreserveSmallSeriesOnSaveForLater": false,
            "autoPreserveSeriesWorkThreshold": 5
          }
        }
        """
        let manifest = try decodeManifestJSON(minimal)
        #expect(manifest.savedSearches.isEmpty)
    }

    @Test func androidSavedSearchJSONShapeDecodes() throws {
        // Hand-written from Kotlin `BackupSavedSearch` — not produced by our
        // own encoder — so this actually proves cross-platform decode.
        // Android: id = UUID string (lowercase), dateAdded = ISO-8601 instant,
        // filters = JsonObject (nested object, may be empty or a partial DTO).
        let androidManifest = """
        {
          "version": 8,
          "exportedAt": "2026-06-26T12:00:00Z",
          "works": [],
          "bookmarks": [],
          "fonts": [],
          "savedSearches": [
            {
              "id": "11111111-2222-4333-8444-555555555555",
              "name": "Android comfort",
              "dateAdded": "2026-06-26T12:00:00Z",
              "filters": {
                "query": "found family",
                "fandom": "Good Omens",
                "characters": "",
                "relationships": "",
                "additionalTags": "",
                "excludedFandoms": "",
                "excludedCharacters": "",
                "excludedRelationships": "",
                "excludedAdditionalTags": "",
                "rating": "teen",
                "ratingMatch": "exact",
                "includeNotRated": true,
                "warnings": [],
                "excludedWarnings": [],
                "categories": ["mm"],
                "excludedCategories": [],
                "crossover": "any",
                "completion": "complete",
                "wordsFrom": "5000",
                "wordsTo": "",
                "updated": "any",
                "language": "en",
                "sort": "kudos"
              }
            },
            {
              "id": "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
              "name": "Empty filters",
              "dateAdded": "2026-06-26T13:30:00.123Z",
              "filters": {}
            }
          ],
          "settings": {
            "readerFontID": "system",
            "readerMode": "scroll",
            "readerTwoPage": false,
            "readerCustomize": false,
            "readerBoldText": false,
            "readerFontPt": 18,
            "readerLineHeight": 1.65,
            "readerLetterSpacing": 0,
            "readerWordSpacing": 0,
            "readerMargin": 28,
            "readerJustify": false,
            "confirmBeforeDelete": true,
            "hideMatureContent": true,
            "matureContentMode": "obscure",
            "requireBiometricToReveal": false,
            "appTheme": "light",
            "readerTheme": "light",
            "matchAppReaderTheme": true,
            "accentColorHex": "#990000",
            "autoPreserveSmallSeriesOnSaveForLater": false,
            "autoPreserveSeriesWorkThreshold": 5
          }
        }
        """
        let manifest = try decodeManifestJSON(androidManifest)
        #expect(manifest.savedSearches.count == 2)

        let first = try #require(manifest.savedSearches.first)
        #expect(first.id == UUID(uuidString: "11111111-2222-4333-8444-555555555555"))
        #expect(first.name == "Android comfort")
        #expect(first.filters.query == "found family")
        #expect(first.filters.fandom == "Good Omens")
        #expect(first.filters.rating == .teen)
        #expect(first.filters.categories == [.mm])
        #expect(first.filters.completion == .complete)
        #expect(first.filters.wordsFrom == "5000")
        #expect(first.filters.language.id == "en")
        #expect(first.filters.sort == .kudos)

        let second = try #require(manifest.savedSearches.last)
        #expect(second.name == "Empty filters")
        #expect(second.filters == AO3SearchFilters())
    }

    @Test func incomingUnsignedTombstonesAreNotAdoptedOnMerge() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let victimID = UUID()
        let hostile = SyncTombstone(recordID: victimID, recordType: .savedWork, ao3WorkID: 99)
        let seedWork = SavedWork(id: UUID(), title: "Seed", author: "A")
        context.insert(seedWork)
        try context.save()

        let victim = SavedWork(id: victimID, title: "Victim", author: "B")
        victim.ao3WorkID = 99
        let attack = try KudosBackupService.makeContents(
            works: [victim],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [hostile],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(attack, into: context, defaults: try testDefaults(), mode: .merge)

        let storedTombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(storedTombstones.isEmpty, "Incoming unsigned tombstone was persisted")
        let titles = Set(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title))
        #expect(titles.contains("Seed"))
        #expect(titles.contains("Victim"), "Merge should add the work the file also tombstoned")
    }

    @Test func replaceDoesNotLeaveStandingTombstonesThatBlockLaterMerge() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let keepID = UUID()
        let dropID = UUID()
        let localKeep = SavedWork(id: keepID, title: "Keep", author: "A")
        let localDrop = SavedWork(id: dropID, title: "Drop", author: "B")
        context.insert(localKeep)
        context.insert(localDrop)
        try context.save()

        let hostile = SyncTombstone(recordID: dropID, recordType: .savedWork)
        let snapshot = SavedWork(id: keepID, title: "Keep From File", author: "A")
        let replaceContents = try KudosBackupService.makeContents(
            works: [snapshot],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [hostile],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(
            replaceContents, into: context, defaults: try testDefaults(), mode: .replaceLibrary
        )

        #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).isEmpty)
        let afterReplace = try context.fetch(FetchDescriptor<SavedWork>())
        #expect(afterReplace.filter { !$0.isPendingDeletion }.map(\.id) == [keepID])

        let comeBack = SavedWork(id: dropID, title: "Drop Restored", author: "B")
        let later = try KudosBackupService.makeContents(
            works: [comeBack],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(later, into: context, defaults: try testDefaults(), mode: .merge)
        let active = try context.fetch(FetchDescriptor<SavedWork>()).filter { !$0.isPendingDeletion }
        #expect(
            active.contains { $0.id == dropID },
            "Later merge was blocked by a standing tombstone or leftover pending delete"
        )
    }

    /// File-import Merge is add-only: an active overlapping work keeps its local
    /// title, progress, and user tags even when the file is lastModifiedAt-newer.
    @Test func fileMergeDoesNotOverwriteActiveOverlapTitleProgressOrUserTags() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let olderLocalDate = Date(timeIntervalSince1970: 100)
        let newerArchiveDate = Date(timeIntervalSince1970: 200)

        let local = SavedWork(id: workID, title: "Local Title", author: "Local Author")
        local.lastSpineIndex = 7
        local.tags = [Tag(name: "local-note")]
        local.markProgressModified(olderLocalDate)
        local.markModified(olderLocalDate)
        context.insert(local)
        try context.save()

        let incoming = SavedWork(id: workID, title: "Hostile Title", author: "Hostile Author")
        incoming.lastSpineIndex = 1
        incoming.tags = [Tag(name: "hostile-tag")]
        incoming.markProgressModified(newerArchiveDate)
        incoming.markModified(newerArchiveDate)
        let contents = try KudosBackupService.makeContents(
            works: [incoming],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(
            contents,
            into: context,
            defaults: try testDefaults(),
            mode: .merge
        )

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.id == workID)
        #expect(restored.title == "Local Title", "File Merge must not overwrite an active overlap title")
        #expect(restored.lastSpineIndex == 7, "File Merge must not overwrite local progress")
        #expect(
            restored.tags.map(\.name) == ["local-note"],
            "File Merge must not overwrite or union incoming user tags onto an active overlap"
        )
    }

    /// Folder-sync / default restore stays last-writer-wins on overlap so progress
    /// and metadata still cross devices. Explicit `.reconcile` is the same path.
    @Test func defaultReconcileAppliesLastWriterWinsOnOverlap() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let olderLocalDate = Date(timeIntervalSince1970: 100)
        let newerArchiveDate = Date(timeIntervalSince1970: 200)

        let local = SavedWork(id: workID, title: "Local Title", author: "Local Author")
        local.lastSpineIndex = 3
        local.markProgressModified(olderLocalDate)
        local.markModified(olderLocalDate)
        context.insert(local)
        try context.save()

        let incoming = SavedWork(id: workID, title: "Remote Title", author: "Remote Author")
        incoming.lastSpineIndex = 9
        incoming.markProgressModified(newerArchiveDate)
        incoming.markModified(newerArchiveDate)
        let contents = try KudosBackupService.makeContents(
            works: [incoming],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        // Omit `mode` so this hits the default `.reconcile` folder-sync path.
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults())

        let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.id == workID)
        #expect(restored.title == "Remote Title", "Default reconcile must LWW-apply a newer overlap title")
        #expect(restored.lastSpineIndex == 9, "Default reconcile must LWW-apply newer progress")
    }

    /// Folder-sync invariant: default restore drops incoming unsigned tombstones
    /// and must not skip a work present in the same remote snapshot.
    @Test func defaultReconcileDropsIncomingUnsignedTombstonesAndStillInsertsPresentWork() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let olderWorkDate = Date(timeIntervalSince1970: 100)
        let newerTombstoneDate = Date(timeIntervalSince1970: 200)

        let remoteWork = SavedWork(id: workID, title: "Present In Snapshot", author: "Peer")
        remoteWork.ao3WorkID = 4_242
        remoteWork.markModified(olderWorkDate)
        let hostile = SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            ao3WorkID: 4_242,
            createdAt: newerTombstoneDate
        )
        let snapshot = try KudosBackupService.makeContents(
            works: [remoteWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [hostile],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(snapshot, into: context, defaults: try testDefaults())

        let storedTombstones = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(storedTombstones.isEmpty, "Incoming unsigned tombstone was persisted on reconcile")
        let titles = Set(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title))
        #expect(
            titles.contains("Present In Snapshot"),
            "Reconcile must still insert a work present in the same remote snapshot"
        )
    }

    /// A73-7: Saved for Later is matched by kind, not id, so a backup's system queue (another id)
    /// must not lower this library's newer membership clock.
    @Test(arguments: [BackupImportMode.merge, .reconcile])
    func existingSavedForLaterKeepsItsNewerMembershipClock(mode: BackupImportMode) throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let defaults = try testDefaults()
        // Created long ago: Saved for Later's own repair raises its clock to at least its creation.
        let created = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 3_000)
        let local = ReadingQueue(name: "Saved for Later", kind: .savedForLater)
        local.dateCreated = created
        local.lastMembershipChangedAt = newer
        context.insert(local)
        try context.save()
        let archived = ReadingQueue(name: "Saved for Later", kind: .savedForLater)
        archived.dateCreated = created
        archived.lastMembershipChangedAt = Date(timeIntervalSince1970: 2_000)
        #expect(archived.id != local.id)
        let contents = try KudosBackupService.makeContents(
            works: [], bookmarks: [], fonts: [], collections: [], readingQueues: [archived], defaults: defaults
        )
        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: mode)
        let queues = try context.fetch(FetchDescriptor<ReadingQueue>()).filter { $0.kind == .savedForLater }
        #expect(queues.count == 1)
        #expect(queues.first?.lastMembershipChangedAt == newer)
    }

    @Test func repeatedFileMergeKeepsArchivedDeletionsAndLocalRecoveryDeadlines() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)
        let defaults = try testDefaults()
        let deletedAt = Date(timeIntervalSince1970: 50)
        let archiveDeadline = Date(timeIntervalSince1970: 100)
        let work = SavedWork(title: "Deleted work", author: "A")
        work.isPendingDeletion = true
        work.deletedAt = deletedAt
        work.permanentDeletionScheduledAt = archiveDeadline
        let collection = WorkCollection(name: "Deleted collection")
        collection.isPendingDeletion = true
        collection.deletedAt = deletedAt
        collection.permanentDeletionScheduledAt = archiveDeadline
        let queue = ReadingQueue(name: "Deleted queue", kind: .custom)
        queue.isPendingDeletion = true
        queue.deletedAt = deletedAt
        queue.permanentDeletionScheduledAt = archiveDeadline
        let contents = try KudosBackupService.makeContents(
            works: [work], bookmarks: [], fonts: [], collections: [collection],
            readingQueues: [queue], defaults: defaults
        )
        _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .merge)
        let localWork = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first { $0.id == work.id })
        let localCollection = try #require(
            try context.fetch(FetchDescriptor<WorkCollection>()).first { $0.id == collection.id }
        )
        let localQueue = try #require(
            try context.fetch(FetchDescriptor<ReadingQueue>()).first { $0.id == queue.id }
        )
        let workDeadline = try #require(localWork.permanentDeletionScheduledAt)
        let collectionDeadline = try #require(localCollection.permanentDeletionScheduledAt)
        let queueDeadline = try #require(localQueue.permanentDeletionScheduledAt)
        #expect(localWork.isPendingDeletion)
        #expect(localCollection.isPendingDeletion)
        #expect(localQueue.isPendingDeletion)
        #expect(workDeadline > archiveDeadline)
        #expect(collectionDeadline > archiveDeadline)
        #expect(queueDeadline > archiveDeadline)
        // A local suppressor must survive imports that affirm the deletion.
        let tombstone = SyncTombstone(recordID: work.id, recordType: .savedWork)
        let tombstoneID = tombstone.id
        context.insert(tombstone)
        try context.save()
        for _ in 0..<2 {
            _ = try KudosBackupService.restore(contents, into: context, defaults: defaults, mode: .merge)
            #expect(localWork.isPendingDeletion)
            #expect(localCollection.isPendingDeletion)
            #expect(localQueue.isPendingDeletion)
            #expect(localWork.deletedAt == deletedAt)
            #expect(localCollection.deletedAt == deletedAt)
            #expect(localQueue.deletedAt == deletedAt)
            #expect(localWork.permanentDeletionScheduledAt == workDeadline)
            #expect(localCollection.permanentDeletionScheduledAt == collectionDeadline)
            #expect(localQueue.permanentDeletionScheduledAt == queueDeadline)
            #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).contains { $0.id == tombstoneID })
        }
    }

    @Test func fileMergeUndeletesPendingDeletion() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let local = SavedWork(id: workID, title: "Recently Deleted", author: "A")
        local.isPendingDeletion = true
        local.deletedAt = Date(timeIntervalSince1970: 50)
        context.insert(local)
        try context.save()

        let incoming = SavedWork(id: workID, title: "Restored From File", author: "A")
        let contents = try KudosBackupService.makeContents(
            works: [incoming],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults(), mode: .merge)
        let stored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(stored.isPendingDeletion == false)
        #expect(stored.title == "Restored From File")
    }

    @Test func repeatedFileMergeUndoesReplaceParkingForWorksCollectionsAndQueues() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let work = SavedWork(id: UUID(), title: "Keep", author: "A")
        context.insert(work)
        let collection = WorkCollection(name: "Slow burn")
        collection.works.append(work)
        context.insert(collection)
        let queue = ReadingQueue(name: "TBR", kind: .custom)
        context.insert(queue)
        try context.save()

        let realBackup = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            collections: [collection],
            readingQueues: [queue],
            defaults: try testDefaults()
        )
        let replaceSnapshot = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            collections: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(
            replaceSnapshot, into: context, defaults: try testDefaults(), mode: .replaceLibrary
        )
        let afterReplaceCollection = try #require(
            try context.fetch(FetchDescriptor<WorkCollection>()).first { $0.id == collection.id }
        )
        let afterReplaceQueue = try #require(
            try context.fetch(FetchDescriptor<ReadingQueue>()).first { $0.id == queue.id }
        )
        #expect(work.isPendingDeletion)
        #expect(afterReplaceCollection.isPendingDeletion)
        #expect(afterReplaceQueue.isPendingDeletion)

        for _ in 0..<2 {
            _ = try KudosBackupService.restore(
                realBackup, into: context, defaults: try testDefaults(), mode: .merge
            )
            #expect(!work.isPendingDeletion)
            #expect(work.deletedAt == nil)
            #expect(work.permanentDeletionScheduledAt == nil)
            #expect(!afterReplaceCollection.isPendingDeletion)
            #expect(afterReplaceCollection.deletedAt == nil)
            #expect(afterReplaceCollection.permanentDeletionScheduledAt == nil)
            #expect(!afterReplaceQueue.isPendingDeletion)
            #expect(afterReplaceQueue.deletedAt == nil)
            #expect(afterReplaceQueue.permanentDeletionScheduledAt == nil)
        }
        let restoredCollection = try #require(
            try context.fetch(FetchDescriptor<WorkCollection>()).first { $0.id == collection.id }
        )
        let restoredQueue = try #require(
            try context.fetch(FetchDescriptor<ReadingQueue>()).first { $0.id == queue.id }
        )
        #expect(restoredCollection.isPendingDeletion == false)
        #expect(restoredCollection.deletedAt == nil)
        #expect(restoredCollection.permanentDeletionScheduledAt == nil)
        #expect(
            restoredCollection.works.contains { $0.id == work.id },
            "Undeleted collection must keep the restored work as a member"
        )
        #expect(restoredQueue.isPendingDeletion == false)
        #expect(restoredQueue.deletedAt == nil)
        #expect(restoredQueue.permanentDeletionScheduledAt == nil)
    }

    @Test func fileMergeAddsNewAnnotationIDsWithoutOverwritingExisting() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let existingNoteID = UUID()
        let newNoteID = UUID()
        let local = SavedWork(id: workID, title: "Annotated", author: "A")
        context.insert(local)
        let localNote = ReadingAnnotation(
            id: existingNoteID,
            work: local,
            kind: .highlight,
            locatorString: "loc-1",
            note: "Keep me"
        )
        context.insert(localNote)
        try context.save()

        let incomingWork = SavedWork(id: workID, title: "Annotated", author: "A")
        let overwritten = ReadingAnnotation(
            id: existingNoteID,
            work: incomingWork,
            kind: .highlight,
            locatorString: "loc-1",
            note: "Hostile overwrite"
        )
        overwritten.lastModifiedAt = Date(timeIntervalSince1970: 999)
        let added = ReadingAnnotation(
            id: newNoteID,
            work: incomingWork,
            kind: .highlight,
            locatorString: "loc-2",
            note: "New from file"
        )
        let contents = try KudosBackupService.makeContents(
            works: [incomingWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            annotations: [overwritten, added],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults(), mode: .merge)
        let notes = try context.fetch(FetchDescriptor<ReadingAnnotation>())
        #expect(notes.contains { $0.id == existingNoteID && $0.note == "Keep me" })
        #expect(notes.contains { $0.id == newNoteID && $0.note == "New from file" })
    }

    @Test func replaceSnapshotsBookmarksAndSavedSearches() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SyncTombstone.self,
            ReadingAnnotation.self, SavedSearch.self, QueueSavedSearchLink.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let keepWork = SavedWork(id: UUID(), title: "Keep", author: "A")
        context.insert(keepWork)
        let dropLink = Bookmark(title: "Local only", urlString: "https://archiveofourown.org/works/1")
        context.insert(dropLink)
        let keepLink = Bookmark(title: "In both", urlString: "https://archiveofourown.org/works/2")
        context.insert(keepLink)
        let dropSearch = SavedSearch(name: "Local search", filters: AO3SearchFilters())
        context.insert(dropSearch)
        try context.save()
        let dropLinkID = dropLink.id

        let fileLink = Bookmark(title: "From file", urlString: "https://archiveofourown.org/works/2")
        let fileSearch = SavedSearch(name: "File search", filters: AO3SearchFilters())
        let contents = try KudosBackupService.makeContents(
            works: [keepWork],
            bookmarks: [fileLink],
            fonts: [],
            readingQueues: [],
            savedSearches: [fileSearch],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(
            contents, into: context, defaults: try testDefaults(), mode: .replaceLibrary
        )
        let urls = Set(try context.fetch(FetchDescriptor<Bookmark>()).map(\.urlString))
        #expect(urls == ["https://archiveofourown.org/works/2"])
        let searches = try context.fetch(FetchDescriptor<SavedSearch>())
        #expect(searches.map(\.id) == [fileSearch.id])
        #expect(searches.map(\.name) == ["File search"])
        let minted = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(minted.contains {
            $0.recordType == .bookmark && $0.recordID == dropLinkID && !$0.signature.isEmpty
        })
        #expect(minted.contains {
            $0.recordType == .savedSearch && $0.recordID == dropSearch.id && !$0.signature.isEmpty
        })
    }

    /// Production entry: `restore(.replaceLibrary)` then `restore(.merge)`.
    /// The omitted bookmark/search must stay gone after a later Merge of the
    /// pre-Replace snapshot. Reverting the Replace-mode `recordDeletion` call
    /// makes this assertion fail.
    @Test func replaceThenMergeDoesNotResurrectOmittedBookmarkOrSavedSearch() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SyncTombstone.self, ReadingAnnotation.self, SavedSearch.self, QueueSavedSearchLink.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let keepWork = SavedWork(id: UUID(), title: "Keep", author: "A")
        context.insert(keepWork)
        let dropLink = Bookmark(title: "Local only", urlString: "https://archiveofourown.org/works/1")
        let dropSearch = SavedSearch(name: "Local search", filters: AO3SearchFilters())
        context.insert(dropLink)
        context.insert(dropSearch)
        try context.save()
        let dropLinkID = dropLink.id
        let dropSearchID = dropSearch.id

        let stale = try KudosBackupService.makeContents(
            works: [keepWork],
            bookmarks: [dropLink],
            fonts: [],
            readingQueues: [],
            savedSearches: [dropSearch],
            defaults: try testDefaults()
        )
        let replaceSnapshot = try KudosBackupService.makeContents(
            works: [keepWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            savedSearches: [],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(
            replaceSnapshot, into: context, defaults: try testDefaults(), mode: .replaceLibrary
        )
        _ = try KudosBackupService.restore(
            stale, into: context, defaults: try testDefaults(), mode: .merge
        )

        #expect(try context.fetch(FetchDescriptor<Bookmark>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SavedSearch>()).isEmpty)
        let tombs = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombs.contains { $0.recordType == .bookmark && $0.recordID == dropLinkID })
        #expect(tombs.contains { $0.recordType == .savedSearch && $0.recordID == dropSearchID })
    }

    @Test func mergeDoesNotResurrectBookmarkOrSavedSearchWithLocalTombstone() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SyncTombstone.self, ReadingAnnotation.self, SavedSearch.self, QueueSavedSearchLink.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let bookmarkID = UUID()
        let searchID = UUID()
        let bookmark = Bookmark(title: "Deleted link", urlString: "https://archiveofourown.org/works/9")
        bookmark.id = bookmarkID
        bookmark.dateAdded = Date(timeIntervalSince1970: 100)
        let search = SavedSearch(name: "Deleted search", filters: AO3SearchFilters())
        search.id = searchID
        search.dateAdded = Date(timeIntervalSince1970: 100)
        let stale = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [bookmark],
            fonts: [],
            readingQueues: [],
            savedSearches: [search],
            defaults: try testDefaults()
        )

        let bookmarkTomb = SyncTombstone(
            recordID: bookmarkID,
            recordType: .bookmark,
            createdAt: Date(timeIntervalSince1970: 9_000)
        )
        let searchTomb = SyncTombstone(
            recordID: searchID,
            recordType: .savedSearch,
            createdAt: Date(timeIntervalSince1970: 9_000)
        )
        TombstoneSigning.sign(bookmarkTomb, defaults: try testDefaults())
        TombstoneSigning.sign(searchTomb, defaults: try testDefaults())
        context.insert(bookmarkTomb)
        context.insert(searchTomb)
        try context.save()

        _ = try KudosBackupService.restore(
            stale, into: context, defaults: try testDefaults(), mode: .merge
        )
        #expect(try context.fetch(FetchDescriptor<Bookmark>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SavedSearch>()).isEmpty)
    }

    @Test func mergeDoesNotResurrectBookmarkOrSavedSearchSuppressedByIncomingTrustedTombstone() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        let peerPub = TombstoneSigning.publicKeyHex(of: peer)
        #expect(TombstoneTrustStore.add(peerPub, defaults: defaults))

        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SyncTombstone.self, ReadingAnnotation.self, SavedSearch.self, QueueSavedSearchLink.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let bookmarkID = UUID()
        let searchID = UUID()
        let bookmark = Bookmark(title: "Peer deleted", urlString: "https://archiveofourown.org/works/8")
        bookmark.id = bookmarkID
        bookmark.dateAdded = Date(timeIntervalSince1970: 100)
        let search = SavedSearch(name: "Peer deleted search", filters: AO3SearchFilters())
        search.id = searchID
        search.dateAdded = Date(timeIntervalSince1970: 100)
        let bookmarkTomb = SyncTombstone(
            recordID: bookmarkID,
            recordType: .bookmark,
            createdAt: Date(timeIntervalSince1970: 400)
        )
        let searchTomb = SyncTombstone(
            recordID: searchID,
            recordType: .savedSearch,
            createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(bookmarkTomb, key: peer)
        TombstoneSigning.sign(searchTomb, key: peer)

        let snapshot = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [bookmark],
            fonts: [],
            readingQueues: [],
            savedSearches: [search],
            tombstones: [bookmarkTomb, searchTomb],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(snapshot, into: context, defaults: defaults, mode: .merge)

        #expect(try context.fetch(FetchDescriptor<Bookmark>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SavedSearch>()).isEmpty)
        let stored = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(stored.contains { $0.recordType == .bookmark && $0.recordID == bookmarkID })
        #expect(stored.contains { $0.recordType == .savedSearch && $0.recordID == searchID })
    }

    @Test func inAppDeleteThenMergeDoesNotResurrectBookmarkOrSavedSearch() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SyncTombstone.self, ReadingAnnotation.self, SavedSearch.self, QueueSavedSearchLink.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let bookmark = Bookmark(title: "Mine", urlString: "https://archiveofourown.org/works/3")
        let search = SavedSearch(name: "Mine", filters: AO3SearchFilters())
        context.insert(bookmark)
        context.insert(search)
        try context.save()
        let bookmarkID = bookmark.id
        let searchID = search.id

        let stale = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [bookmark],
            fonts: [],
            readingQueues: [],
            savedSearches: [search],
            defaults: try testDefaults()
        )

        // Same sequence SearchView.deleteSavedSearches now uses (and the
        // bookmark helper that any future in-app delete must call).
        SyncTombstones.recordDeletion(of: bookmark, in: context)
        context.delete(bookmark)
        SyncTombstones.recordDeletion(of: search, in: context)
        context.delete(search)
        try context.save()

        _ = try KudosBackupService.restore(
            stale, into: context, defaults: try testDefaults(), mode: .merge
        )
        #expect(try context.fetch(FetchDescriptor<Bookmark>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SavedSearch>()).isEmpty)
        let tombs = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(tombs.contains { $0.recordType == .bookmark && $0.recordID == bookmarkID })
        #expect(tombs.contains { $0.recordType == .savedSearch && $0.recordID == searchID })
    }

    // MARK: T-691: links that shared one id

    private func link(_ name: String, id: UUID) -> Bookmark {
        let bookmark = Bookmark(title: name, urlString: "https://archiveofourown.org/works/\(name)")
        bookmark.id = id
        bookmark.dateAdded = Date(timeIntervalSince1970: 100)
        return bookmark
    }

    /// The id the opener gives `name` in place of `shared`.
    private func ownID(_ name: String, _ shared: UUID) -> UUID {
        BookmarkIdentity.ownID(
            for: "https://archiveofourown.org/works/\(name)", title: name,
            dateAdded: Date(timeIntervalSince1970: 100), sharedID: shared
        )
    }

    /// Two links to one address, named "Alpha" and "Beta", with the ids the opener gave them.
    private func siblings(_ shared: UUID) -> [Bookmark] {
        ["Alpha", "Beta"].map { title in
            let bookmark = Bookmark(title: title, urlString: "https://archiveofourown.org/works/1")
            bookmark.dateAdded = Date(timeIntervalSince1970: 100)
            bookmark.id = BookmarkIdentity.ownID(
                for: bookmark.urlString, title: title, dateAdded: bookmark.dateAdded, sharedID: shared
            )
            return bookmark
        }
    }

    /// The archive still lists the deleted link, so its address is judged as well. The
    /// other link at that address is not the deleted one.
    @Test func aDeletionOfOneLinkLeavesTheOtherLinkToItsAddress() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))
        let context = try coverContext()
        let shared = UUID()
        siblings(shared).forEach(context.insert)
        try context.save()
        let deleted = siblings(shared)[0]
        let deletion = SyncTombstone(
            recordID: deleted.id, recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(deletion, key: peer)
        let archive = try linkArchive([deleted], tombstones: [deletion], defaults: defaults)
        _ = try KudosBackupService.restore(archive, into: context, defaults: defaults, mode: .merge)
        #expect(try context.fetch(FetchDescriptor<Bookmark>()).map(\.title) == ["Beta"])
    }

    /// Both orders, because either link here may be the first one found at the address.
    @Test(arguments: [false, true])
    func linksToOneAddressKeepTheirOwnTitlesInAMerge(isReversed: Bool) throws {
        let defaults = try testDefaults()
        let context = try coverContext()
        let shared = UUID()
        siblings(shared).forEach(context.insert)
        try context.save()
        let links = isReversed ? siblings(shared).reversed() : siblings(shared)
        let archive = try linkArchive(links, defaults: defaults)
        _ = try KudosBackupService.restore(archive, into: context, defaults: defaults, mode: .merge)
        let found = try context.fetch(FetchDescriptor<Bookmark>())
        #expect(Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0.title) })
            == Dictionary(uniqueKeysWithValues: links.map { ($0.id, $0.title) }))
    }

    /// Only "Alpha" is here. An archive with both adds "Beta" beside it, not over it, so a
    /// deletion of "Alpha" that arrives later leaves "Beta".
    @Test func aMergeAddsTheOtherLinkInsteadOfWritingOverOne() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))
        let context = try coverContext()
        let shared = UUID()
        context.insert(siblings(shared)[0])
        try context.save()
        let both = try linkArchive(siblings(shared), defaults: defaults)
        for _ in 1...2 {
            _ = try KudosBackupService.restore(both, into: context, defaults: defaults, mode: .merge)
            #expect(try context.fetch(FetchDescriptor<Bookmark>()).map(\.title).sorted() == ["Alpha", "Beta"])
        }
        let deletion = SyncTombstone(
            recordID: siblings(shared)[0].id, recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(deletion, key: peer)
        let later = try linkArchive([siblings(shared)[1]], tombstones: [deletion], defaults: defaults)
        _ = try KudosBackupService.restore(later, into: context, defaults: defaults, mode: .merge)
        #expect(try context.fetch(FetchDescriptor<Bookmark>()).map(\.title) == ["Beta"])
    }

    /// Renumbered here. An older archive lists it alone, with the shared id, another title
    /// and a deletion of the shared id, which must not reach it. Whether the archive's link
    /// is the same one is not known, so it is added: one too many is the safe side.
    @Test func aChangedLinkIsStillKnownToAnOlderArchive() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))
        let context = try coverContext()
        let shared = UUID()
        context.insert(link("1", id: ownID("1", shared)))
        try context.save()
        let older = link("1", id: shared)
        older.title = "Older"
        let deletion = SyncTombstone(
            recordID: shared, recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(deletion, key: peer)
        let archive = try linkArchive([older], tombstones: [deletion], defaults: defaults)
        for _ in 1...2 {
            _ = try KudosBackupService.restore(archive, into: context, defaults: defaults, mode: .merge)
            let found = try context.fetch(FetchDescriptor<Bookmark>())
            #expect(found.map(\.title).sorted() == ["1", "Older"])
            #expect(found.first { $0.title == "1" }?.id == ownID("1", shared))
        }
    }

    private func linkArchive(
        _ links: [Bookmark], tombstones: [SyncTombstone] = [], defaults: UserDefaults
    ) throws -> KudosBackupContents {
        try KudosBackupService.makeContents(
            works: [], bookmarks: links, fonts: [], readingQueues: [], tombstones: tombstones, defaults: defaults
        )
    }

    /// "9" is not in the archive but has the archive's shared id; "8" has the id of "3".
    @Test(arguments: [BackupImportMode.merge, .replaceLibrary])
    func archivedLinksThatShareAnIDRestoreWithTheirOwn(mode: BackupImportMode) throws {
        let defaults = try testDefaults()
        let context = try coverContext()
        let shared = UUID()
        let taken = UUID()
        context.insert(link("9", id: shared))
        context.insert(link("8", id: taken))
        try context.save()
        let archive = try linkArchive(
            [link("1", id: shared), link("2", id: shared), link("3", id: taken)], defaults: defaults
        )
        _ = try KudosBackupService.restore(archive, into: context, defaults: defaults, mode: mode)
        let links = try context.fetch(FetchDescriptor<Bookmark>())
        #expect(links.map(\.title).sorted() == (mode == .merge ? ["1", "2", "3", "8", "9"] : ["1", "2", "3"]))
        #expect(Set(links.map(\.id)).count == links.count)
        #expect(!links.contains { $0.id == shared || $0.id == taken })
    }

    /// An archive written before the links were renumbered, with a deletion recorded for
    /// the id they shared. One of them may be the only one the archive still lists.
    @Test(arguments: [["1", "2"], ["1"]])
    func aDeletionOfASharedIDDoesNotReachRenumberedLinks(archived: [String]) throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))
        let context = try coverContext()
        let shared = UUID()
        for name in ["1", "2"] { context.insert(link(name, id: ownID(name, shared))) }
        try context.save()
        let deletion = SyncTombstone(
            recordID: shared, recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(deletion, key: peer)
        let archive = try linkArchive(
            archived.map { link($0, id: shared) }, tombstones: [deletion], defaults: defaults
        )
        for _ in 1...2 {
            _ = try KudosBackupService.restore(archive, into: context, defaults: defaults, mode: .merge)
            #expect(try context.fetch(FetchDescriptor<Bookmark>()).map(\.title).sorted() == ["1", "2"])
        }
    }

    /// One link removed on another device after both renumbered theirs. It goes here too,
    /// and an archive from before the renumbering does not bring it back.
    @Test func aDeletionOfOneRenumberedLinkStillTravels() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))
        let context = try coverContext()
        let shared = UUID()
        for name in ["1", "2"] { context.insert(link(name, id: ownID(name, shared))) }
        try context.save()
        let deletion = SyncTombstone(
            recordID: ownID("1", shared), recordType: .bookmark, createdAt: Date(timeIntervalSince1970: 400)
        )
        TombstoneSigning.sign(deletion, key: peer)
        let current = try linkArchive(
            [link("2", id: ownID("2", shared))], tombstones: [deletion], defaults: defaults
        )
        let older = try linkArchive([link("1", id: shared), link("2", id: shared)], defaults: defaults)
        let oldest = try linkArchive([link("1", id: shared)], defaults: defaults)
        for archive in [current, older, oldest] {
            _ = try KudosBackupService.restore(archive, into: context, defaults: defaults, mode: .merge)
            #expect(try context.fetch(FetchDescriptor<Bookmark>()).map(\.title) == ["2"])
        }
    }

    @Test func preG6BookmarkJSONWithoutIDStillDecodes() throws {
        let json = """
        {
          "version": 8,
          "exportedAt": "2026-01-01T00:00:00Z",
          "works": [],
          "bookmarks": [
            {
              "title": "Legacy link",
              "urlString": "https://archiveofourown.org/works/1",
              "dateAdded": "2026-01-01T00:00:00Z"
            }
          ],
          "fonts": [],
          "settings": {
            "readerFontID": "system",
            "readerMode": "scroll",
            "readerTwoPage": false,
            "readerCustomize": false,
            "readerBoldText": false,
            "readerFontPt": 18,
            "readerLineHeight": 1.65,
            "readerLetterSpacing": 0,
            "readerWordSpacing": 0,
            "readerMargin": 28,
            "readerJustify": false,
            "confirmBeforeDelete": true,
            "hideMatureContent": true,
            "matureContentMode": "obscure",
            "requireBiometricToReveal": false,
            "appTheme": "light",
            "readerTheme": "light",
            "matchAppReaderTheme": true,
            "accentColorHex": "#990000",
            "autoPreserveSmallSeriesOnSaveForLater": false,
            "autoPreserveSeriesWorkThreshold": 5
          }
        }
        """
        let manifest = try decodeManifestJSON(json)
        #expect(manifest.bookmarks.count == 1)
        #expect(manifest.bookmarks.first?.title == "Legacy link")
        #expect(manifest.bookmarks.first?.urlString == "https://archiveofourown.org/works/1")
    }

    @Test func trustedSignedIncomingTombstoneIsAdoptedAndSuppressesWork() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        let peerPub = TombstoneSigning.publicKeyHex(of: peer)
        #expect(TombstoneTrustStore.add(peerPub, defaults: defaults))

        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let workDate = Date(timeIntervalSince1970: 100)
        let deletedAt = Date(timeIntervalSince1970: 200)
        let remoteWork = SavedWork(id: workID, title: "Should Stay Deleted", author: "Peer")
        remoteWork.ao3WorkID = 7_001
        remoteWork.sourceURL = "https://archiveofourown.org/works/7001"
        remoteWork.markModified(workDate)
        let tomb = SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/7001",
            ao3WorkID: 7_001,
            createdAt: deletedAt
        )
        TombstoneSigning.sign(tomb, key: peer)
        let snapshot = try KudosBackupService.makeContents(
            works: [remoteWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [tomb],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(snapshot, into: context, defaults: defaults)

        let stored = try context.fetch(FetchDescriptor<SyncTombstone>())
        #expect(stored.contains { $0.recordID == workID && $0.signature == tomb.signature })
        #expect(
            try context.fetch(FetchDescriptor<SavedWork>()).isEmpty,
            "Trusted signed tombstone must suppress the work in the same snapshot"
        )

        let later = try KudosBackupService.makeContents(
            works: [remoteWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(later, into: context, defaults: defaults)
        #expect(
            try context.fetch(FetchDescriptor<SavedWork>()).isEmpty,
            "Adopted trusted tombstone must still suppress a later restore of that work"
        )
    }

    @Test func trustedSignedTombstoneForgedLastModifiedAtCannotPermanentlySuppressWork() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        let peerPub = TombstoneSigning.publicKeyHex(of: peer)
        #expect(TombstoneTrustStore.add(peerPub, defaults: defaults))

        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let createdAt = Date(timeIntervalSince1970: 1_704_067_200) // 2024-01-01Z
        let laterWorkDate = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01Z
        let forgedLastModified = Date(timeIntervalSince1970: 4_071_513_600) // 2099-01-01Z
        let tomb = SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/7005",
            ao3WorkID: 7_005,
            createdAt: createdAt
        )
        TombstoneSigning.sign(tomb, key: peer)
        tomb.lastModifiedAt = forgedLastModified
        let hostile = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [tomb],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(hostile, into: context, defaults: defaults)

        let storedTomb = try #require(try context.fetch(FetchDescriptor<SyncTombstone>()).first)
        #expect(storedTomb.signature == tomb.signature)
        #expect(
            storedTomb.lastModifiedAt == storedTomb.createdAt,
            "Adopted lastModifiedAt must be pinned to the signed createdAt"
        )
        #expect(storedTomb.lastModifiedAt < forgedLastModified)

        let laterWork = SavedWork(id: workID, title: "Re-saved after delete", author: "Peer")
        laterWork.ao3WorkID = 7_005
        laterWork.sourceURL = "https://archiveofourown.org/works/7005"
        laterWork.markModified(laterWorkDate)
        let later = try KudosBackupService.makeContents(
            works: [laterWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(later, into: context, defaults: defaults)
        #expect(
            try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Re-saved after delete"],
            "Forged unsigned lastModifiedAt must not permanently suppress a later snapshot"
        )
    }

    @Test func untrustedButValidSignedTombstoneIsDropped() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let remoteWork = SavedWork(id: workID, title: "Keep Me", author: "Peer")
        remoteWork.ao3WorkID = 7_002
        remoteWork.sourceURL = "https://archiveofourown.org/works/7002"
        remoteWork.markModified(Date(timeIntervalSince1970: 100))
        let tomb = SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/7002",
            ao3WorkID: 7_002,
            createdAt: Date(timeIntervalSince1970: 200)
        )
        TombstoneSigning.sign(tomb, key: peer)
        let snapshot = try KudosBackupService.makeContents(
            works: [remoteWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [tomb],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(snapshot, into: context, defaults: defaults)

        #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Keep Me"])
        #expect(!TombstoneTrustStore.isTrusted(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))
    }

    @Test func forgedSignatureOnTrustedKeyIsDropped() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        #expect(TombstoneTrustStore.add(TombstoneSigning.publicKeyHex(of: peer), defaults: defaults))

        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let remoteWork = SavedWork(id: workID, title: "Keep Forged", author: "Peer")
        remoteWork.ao3WorkID = 7_003
        remoteWork.sourceURL = "https://archiveofourown.org/works/7003"
        remoteWork.markModified(Date(timeIntervalSince1970: 100))
        let tomb = SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/7003",
            ao3WorkID: 7_003,
            createdAt: Date(timeIntervalSince1970: 200)
        )
        TombstoneSigning.sign(tomb, key: peer)
        tomb.signature = flipSignatureHex(tomb.signature)
        let snapshot = try KudosBackupService.makeContents(
            works: [remoteWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [tomb],
            defaults: defaults
        )
        _ = try KudosBackupService.restore(snapshot, into: context, defaults: defaults)

        #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).map(\.title) == ["Keep Forged"])
    }

    @Test func restoreDoesNotAddIncomingSignerPublicKeyToTrustStore() throws {
        let defaults = try testDefaults()
        let peer = TombstoneSigning.makePrivateKey()
        let peerPub = TombstoneSigning.publicKeyHex(of: peer)

        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let workID = UUID()
        let remoteWork = SavedWork(id: workID, title: "No TOFU", author: "Peer")
        let tomb = SyncTombstone(
            recordID: workID,
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/7004",
            ao3WorkID: 7_004,
            createdAt: Date(timeIntervalSince1970: 200)
        )
        TombstoneSigning.sign(tomb, key: peer)
        #expect(!tomb.signerPublicKey.isEmpty)
        let snapshot = try KudosBackupService.makeContents(
            works: [remoteWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [tomb],
            defaults: defaults
        )
        #expect(snapshot.manifest.tombstones.first?.signerPublicKey == peerPub)
        _ = try KudosBackupService.restore(snapshot, into: context, defaults: defaults)

        #expect(!TombstoneTrustStore.isTrusted(peerPub, defaults: defaults))
        #expect(!(defaults.stringArray(forKey: TombstoneTrustStore.localKeysKey) ?? []).contains(peerPub))
        #expect(
            !(UserDefaults.standard.stringArray(forKey: TombstoneTrustStore.localKeysKey) ?? [])
                .contains(peerPub),
            "restore leaked a signer pub into standard defaults"
        )
    }

    @Test func retractTombstoneMatchesAO3OrCanonicalURLNotOnlyRecordID() throws {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self, SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self,
            ReadingAnnotation.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        let context = ModelContext(container)

        let localID = UUID()
        let foreignTombstoneID = UUID()
        let local = SavedWork(id: localID, title: "Recently Deleted", author: "A")
        local.ao3WorkID = 8_008
        local.sourceURL = "https://archiveofourown.org/works/8008"
        local.isPendingDeletion = true
        context.insert(local)
        let planted = SyncTombstone(
            recordID: foreignTombstoneID,
            recordType: .savedWork,
            sourceURL: "https://archiveofourown.org/works/8008?view_full_work=true",
            ao3WorkID: 8_008
        )
        context.insert(planted)
        try context.save()

        let incoming = SavedWork(id: localID, title: "Restored From File", author: "A")
        incoming.ao3WorkID = 8_008
        incoming.sourceURL = "https://archiveofourown.org/works/8008"
        let contents = try KudosBackupService.makeContents(
            works: [incoming],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        _ = try KudosBackupService.restore(contents, into: context, defaults: try testDefaults(), mode: .merge)

        #expect(try context.fetch(FetchDescriptor<SyncTombstone>()).isEmpty)
        let stored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(stored.isPendingDeletion == false)
    }

    @Test func replaceDeltaMatchesWorksByAO3IdentityNotUUID() throws {
        let localID = UUID()
        let fileID = UUID()
        let local = SavedWork(id: localID, title: "Local", author: "A")
        local.ao3WorkID = 4242
        local.sourceURL = "https://archiveofourown.org/works/4242"
        let incomingWork = SavedWork(id: fileID, title: "File", author: "A")
        incomingWork.ao3WorkID = 4242
        incomingWork.sourceURL = "https://archiveofourown.org/works/4242"
        let contents = try KudosBackupService.makeContents(
            works: [incomingWork],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let delta = BackupReplaceWorkDelta.classify(
            localWorks: [local],
            incoming: contents.manifest.works
        )
        #expect(delta.willAdd == 0)
        #expect(delta.willRemove == 0)
        #expect(delta.inBoth == 1)
    }

    /// Decode a hand-written manifest JSON blob with the same date strategy the
    /// real archive path uses (fractional seconds + whole-second fallback).
    private func decodeManifestJSON(_ json: String) throws -> KudosBackupManifest {
        try KudosBackupContents.decodeManifest(Data(json.utf8))
    }

    private func flipSignatureHex(_ hex: String) -> String {
        guard let last = hex.last else { return hex }
        return String(hex.dropLast()) + String(last == "0" ? "1" : "0")
    }

    private func testDefaults() throws -> UserDefaults {
        let name = "KudosBackupTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
    @Test func backupArchiveIsLazy() throws {
        let savedWork = SavedWork(title: "Title", author: "Author")
        let fakeWork = KudosBackupWork(work: savedWork)
        let workID = savedWork.id
        let manifest = KudosBackupManifest(works: [fakeWork], bookmarks: [], fonts: [], settings: KudosBackupSettings.capture())
        let manifestData = try KudosBackupContents(manifest: manifest).manifestData()

        let epubData = Data("dummy".utf8)
        let zipData = HostileZipFixture.build([
            HostileZipFixture.Entry(name: "manifest.json", payload: manifestData),
            HostileZipFixture.Entry(name: "Works/\(workID.uuidString).epub", payload: epubData)
        ])

        let contents = try KudosBackupContents(zipData: zipData)
        #expect(contents.epubFiles.isEmpty, "Extraction is lazy: epubFiles dictionary should not be pre-populated")
        #expect(
            contents.extractedZipEntryNames == ["manifest.json"],
            "init(zipData:) must extract only the manifest; Works/* stays unread"
        )
        #expect(contents.epubData(for: workID) == epubData, "EPUB bytes should be retrievable on demand")
        // The accessor must not MEMOISE. Without this, a future "optimisation" that
        // caches each inflated entry into `epubFiles` would reintroduce F1 — the
        // unbounded [UUID: Data] growth this whole fix exists to remove — and both
        // assertions above would still pass, because they only observe the state
        // BEFORE any call.
        #expect(contents.epubFiles.isEmpty, "epubData(for:) must not memoise into epubFiles")
        #expect(
            contents.extractedZipEntryNames.contains("Works/\(workID.uuidString).epub"),
            "epubData(for:) is the first extract of the work payload"
        )
    }

    @Test @MainActor func directoryPreConfirmDoesNotMaterializeEPUBs() throws {
        let dirURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dirURL) }

        let savedWork = SavedWork(title: "Title", author: "Author")
        let fakeWork = KudosBackupWork(work: savedWork)
        let workID = savedWork.id
        let manifest = KudosBackupManifest(works: [fakeWork], bookmarks: [], fonts: [], settings: KudosBackupSettings.capture())
        let manifestData = try KudosBackupContents(manifest: manifest).manifestData()
        try manifestData.write(to: dirURL.appendingPathComponent("manifest.json"))

        let worksDir = dirURL.appendingPathComponent("Works")
        try FileManager.default.createDirectory(at: worksDir, withIntermediateDirectories: true)

        let epubURL = worksDir.appendingPathComponent("\(workID.uuidString).epub")
        try Data("dummy".utf8).write(to: epubURL)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: worksDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worksDir.path) }

        let readManifest = try KudosBackupContents.preConfirmManifest(from: dirURL)
        #expect(readManifest.version == KudosBackupManifest.currentVersion)
    }
}
}
