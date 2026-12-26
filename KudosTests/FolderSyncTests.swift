import CoreText
import Foundation
import SwiftData
import Testing
@testable import Kudos

// Nested under PersistenceGateSuites (see its doc comment): every sync call here
// takes PersistenceOperationGate, a process-wide static lock, so this suite must
// serialize against the other gate-taking suites too, not just within itself.
extension PersistenceGateSuites {
@MainActor
@Suite(.serialized)
struct FolderSyncTests {
    /// Files and no manifest: what an older Android build leaves for a moment
    /// while it replaces its manifest, and what an interrupted first sync
    /// leaves for good. Read as a first write, this device pruned every file
    /// its own library did not list.
    @Test func aFolderWithFilesAndNoManifestIsWrittenToAndNothingInItIsPruned() async throws {
        let container = try container()
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }
        let payload = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let works = payload.appendingPathComponent(FolderSyncService.worksSubdirectoryName)
        try FileManager.default.createDirectory(at: works, withIntermediateDirectories: true)
        let epub = works.appendingPathComponent("\(UUID().uuidString).epub")
        try Data("only remote copy".utf8).write(to: epub)
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try await FolderSyncService.syncNow(in: container.mainContext, defaults: defaults)

        #expect(try Data(contentsOf: epub) == Data("only remote copy".utf8))
        // Written to, not refused: a folder left like this must be able to sync again.
        _ = try KudosBackupContents.decodeManifest(
            Data(contentsOf: payload.appendingPathComponent(FolderSyncService.manifestFileName))
        )
    }

    /// A manifest cut short by a write that died is not JSON, and no device can
    /// read it. This device recovers what Android's `.bak` lists, writes a
    /// whole manifest, and prunes nothing: it never saw what the folder listed.
    @Test func aManifestCutShortIsRepairedFromTheBackupAndNothingIsPruned() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }
        let payload = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let works = payload.appendingPathComponent(FolderSyncService.worksSubdirectoryName)
        try FileManager.default.createDirectory(at: works, withIntermediateDirectories: true)
        let listed = SavedWork(title: "In the backup manifest", author: "Writer")
        let previous = try KudosBackupService.makeContents(
            works: [listed], bookmarks: [], fonts: [], readingQueues: [], defaults: defaults
        ).manifestData()
        let manifestURL = payload.appendingPathComponent(FolderSyncService.manifestFileName)
        try previous.prefix(previous.count / 2).write(to: manifestURL)
        try previous.write(to: payload.appendingPathComponent(FolderSyncService.manifestBackupFileName))
        let unlisted = works.appendingPathComponent("\(UUID().uuidString).epub")
        try Data("listed only by the manifest that was cut short".utf8).write(to: unlisted)
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try await FolderSyncService.syncNow(in: context, defaults: defaults)

        let repaired = try KudosBackupContents.decodeManifest(Data(contentsOf: manifestURL))
        #expect(repaired.works.contains { $0.id == listed.id })
        #expect(FileManager.default.fileExists(atPath: unlisted.path))
    }

    /// Whole JSON this build cannot decode is another app version's manifest,
    /// not damage. It is left as it is and the sync reports the failure.
    @Test func aManifestThisBuildCannotReadIsNotWrittenOver() async throws {
        let container = try container()
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }
        let payload = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        let newer = Data(#"{"version": 99, "exportedAt": "2026-06-01T00:00:00Z", "works": []}"#.utf8)
        let manifestURL = payload.appendingPathComponent(FolderSyncService.manifestFileName)
        try newer.write(to: manifestURL)
        try FolderSyncService.connect(to: folder, defaults: defaults)

        await #expect(throws: (any Error).self) {
            try await FolderSyncService.syncUp(in: container.mainContext, defaults: defaults)
        }

        #expect(try Data(contentsOf: manifestURL) == newer)
    }

    @Test(.caseSensitiveFontVolume) func aListedLowercaseAndroidEPUBIsKeptAndRead() async throws {
        try await CaseSensitiveFontTestVolume.withFontsDirectory {
            let container = try container()
            let context = container.mainContext
            let defaults = try testDefaults()
            let folder = Storage.fontsDirectory.appendingPathComponent("SharedSync", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            defer { FolderSyncService.disconnect(defaults: defaults) }
            let work = SavedWork(id: try #require(UUID(uuidString: "abcdabcd-abcd-4bcd-8bcd-abcdabcdabcd")),
                                 title: "Android copy", author: "Writer")
            work.hasEPUB = true
            defer { try? FileManager.default.removeItem(at: work.fileURL) }
            let contents = try KudosBackupService.makeContents(
                works: [work], bookmarks: [], fonts: [], readingQueues: [], defaults: defaults
            )
            let payload = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
            let works = payload.appendingPathComponent(FolderSyncService.worksSubdirectoryName)
            try FileManager.default.createDirectory(at: works, withIntermediateDirectories: true)
            let lowercase = works.appendingPathComponent("\(work.id.uuidString.lowercased()).epub")
            let bytes = try Data(contentsOf: EPUBTests.sampleEPUB)
            try bytes.write(to: lowercase)
            try contents.manifestData().write(to: payload.appendingPathComponent("manifest.json"))
            try FolderSyncService.connect(to: folder, defaults: defaults)
            _ = try await FolderSyncService.syncDown(in: context, defaults: defaults)
            let restored = try #require(try context.fetch(FetchDescriptor<SavedWork>()).first)
            #expect(restored.hasEPUB)
            #expect(try Data(contentsOf: restored.fileURL) == bytes)
            _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
            #expect(try Data(contentsOf: lowercase) == bytes)
        }
    }

    /// The welcome cover asking the reader to enable sync kept reappearing on
    /// every launch for anyone who chose their folder in **Settings** rather
    /// than in onboarding: `connect` stored the bookmark, but only
    /// onboarding's call site recorded the flag the cover reads. Recording it
    /// inside `connect` is what makes every caller — and any future one —
    /// agree that a connected folder is a configured one.
    @Test func connectingAFolderRecordsItAsConfigured() throws {
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        #expect(!defaults.bool(forKey: FolderSyncOnboardingState.configuredKey))

        try FolderSyncService.connect(to: folder, defaults: defaults)

        #expect(defaults.bool(forKey: FolderSyncOnboardingState.configuredKey))
        #expect(FolderSyncService.snapshot(defaults: defaults).isConnected)
    }

    /// Disconnecting deliberately must not re-arm the prompt: the reader has
    /// already answered the question once, and asking again would read as the
    /// app second-guessing them. `isConnected` goes false, the flag stays.
    @Test func disconnectingDoesNotReArmTheOnboardingPrompt() throws {
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        try FolderSyncService.connect(to: folder, defaults: defaults)
        FolderSyncService.disconnect(defaults: defaults)

        #expect(!FolderSyncService.snapshot(defaults: defaults).isConnected)
        #expect(defaults.bool(forKey: FolderSyncOnboardingState.configuredKey))
    }

    @Test func syncUpWritesReadableSyncDirectory() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        let work = SavedWork(
            title: "Folder Sync Work",
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/1001"
        )
        work.ao3WorkID = 1001
        work.isFavorite = true
        context.insert(work)
        try context.save()

        try FolderSyncService.connect(to: folder, defaults: defaults)
        let result = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        // The live payload is a plain directory (manifest + per-asset files),
        // not an archive — that's what lets iCloud sync per-file deltas. Its
        // layout matches the legacy package's, so the shared reader can verify it.
        let syncDirectoryURL = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(
            atPath: syncDirectoryURL.path,
            isDirectory: &isDirectory
        ))
        #expect(isDirectory.boolValue)
        let contents = try KudosBackupContents.read(from: syncDirectoryURL)
        #expect(result.didWriteRemoteFile)
        #expect(contents.manifest.works.count == 1)
        #expect(contents.manifest.works.first?.title == "Folder Sync Work")
        #expect(contents.manifest.works.first?.isFavorite == true)
        #expect(FolderSyncService.snapshot(defaults: defaults).lastSyncAt != nil)
    }

    @Test func syncDownRestoresWorkQueueAndCollection() async throws {
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let sourceDefaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: sourceDefaults) }

        let seed = try insertLibraryFixture(into: sourceContext)
        try FolderSyncService.connect(to: folder, defaults: sourceDefaults)
        _ = try await FolderSyncService.syncUp(in: sourceContext, defaults: sourceDefaults)

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let result = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)

        let restoredWork = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        let restoredQueue = try #require(try targetContext.fetch(FetchDescriptor<ReadingQueue>())
            .first { $0.id == seed.queueID })
        let restoredCollection = try #require(try targetContext.fetch(FetchDescriptor<WorkCollection>())
            .first { $0.id == seed.collectionID })

        #expect(result.didReadRemoteFile)
        #expect(result.restoredWorks == 1)
        #expect(restoredWork.id == seed.workID)
        #expect(restoredQueue.name == "Weekend Reads")
        #expect(restoredQueue.memberships.count == 1)
        #expect(restoredCollection.name == "Comfort Shelf")
        #expect(restoredCollection.works.map(\.id) == [seed.workID])
    }

    /// A5-F3: folder sync's restore path is the same `KudosBackupService.restore`
    /// used by manual backup import, so a corrupt synced EPUB must be rejected the
    /// same way — never overwriting a valid local copy.
    @Test func syncDownRejectsInvalidEPUBWithoutOverwritingLocalCopy() async throws {
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let sourceDefaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: sourceDefaults) }

        let workID = UUID()
        let sourceWork = SavedWork(id: workID, title: "Corrupt Sync Work", author: "Writer")
        sourceWork.hasEPUB = true
        sourceContext.insert(sourceWork)
        try Data("not-an-epub".utf8).write(to: sourceWork.fileURL)
        try sourceContext.save()
        defer { try? FileManager.default.removeItem(at: sourceWork.fileURL) }

        try FolderSyncService.connect(to: folder, defaults: sourceDefaults)
        _ = try await FolderSyncService.syncUp(in: sourceContext, defaults: sourceDefaults)

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let targetWork = SavedWork(id: workID, title: "Corrupt Sync Work", author: "Writer")
        targetWork.hasEPUB = true
        targetContext.insert(targetWork)
        let validEPUB = try Data(contentsOf: EPUBTests.sampleEPUB)
        try validEPUB.write(to: targetWork.fileURL)
        try targetContext.save()
        defer { try? FileManager.default.removeItem(at: targetWork.fileURL) }

        _ = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)

        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        #expect(restored.hasEPUB)
        #expect(try Data(contentsOf: restored.fileURL) == validEPUB)
    }

    /// Someone who upgraded in place still has a font the old build let them install. The folder
    /// must not get it, the reader must hear of it, and another device must be able to read the rest.
    @Test func syncUpLeavesOutAnInstalledFontOverTheLimit() async throws {
        let sourceContainer = try container()
        let context = sourceContainer.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        let font = CustomFont(name: "Big Font", fileName: "big-\(UUID().uuidString).ttf")
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { try? FileManager.default.removeItem(at: font.fileURL) }
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try insertWork(into: context, title: "Beside The Font", ao3WorkID: 6920)
        context.insert(font)
        try context.save()
        try FileManager.default.createDirectory(at: Storage.fontsDirectory, withIntermediateDirectories: true)
        try Data(repeating: 0, count: KudosBackupContents.maxFontEntryBytes + 1).write(to: font.fileURL)
        try FolderSyncService.connect(to: folder, defaults: defaults)

        let up = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        let remoteFont = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.fontsSubdirectoryName).appendingPathComponent(font.fileName)
        #expect(up.omittedFontNames == ["Big Font"])
        #expect(!FileManager.default.fileExists(atPath: remoteFont.path))
        let status = FolderSyncService.snapshot(defaults: defaults)
        #expect(status.lastError == "1 custom font couldn't be included.\n• Big Font")
        #expect(!status.isDirty)

        let otherContainer = try container()
        let otherContext = otherContainer.mainContext
        let otherDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: otherDefaults) }
        try FolderSyncService.connect(to: folder, defaults: otherDefaults)
        let down = try await FolderSyncService.syncDown(in: otherContext, defaults: otherDefaults)
        #expect(down.restoredWorks == 1)
        #expect(FolderSyncService.snapshot(defaults: otherDefaults).lastError.isEmpty)
    }

    @Test func syncDownLeavesOutAnInvalidFontWithoutPersistenceOrSelectorChange() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        targetDefaults.set("custom:local-font.ttf", forKey: "readerFontID")
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }

        let fileName = "invalid-\(UUID().uuidString).ttf"
        let installedURL = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installedURL) }
        let manifest = try fontManifest(fileName: fileName, readerFontID: "custom:\(fileName)")
        let invalidBytes = Data([0x00, 0x01, 0x00, 0x00]) + Data("not a font".utf8)
        try writeRemoteFont(manifest: manifest, fileName: fileName, data: invalidBytes, to: folder)
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let result = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)

        #expect(result.leftOutFonts == ["Remote"])
        #expect(FolderSyncService.snapshot(defaults: targetDefaults).lastError
            == "1 custom font couldn't be restored: Remote.")
        #expect(try targetContext.fetch(FetchDescriptor<CustomFont>()).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: installedURL.path))
        #expect(targetDefaults.string(forKey: "readerFontID") == "custom:local-font.ttf")
    }

    /// A font this app can't read may be fine where it came from: sync-up must not take its
    /// absence from this device's manifest for a deletion. A font it can read is still pruned.
    @Test func syncUpKeepsAnotherDevicesFontItCannotReadAndPrunesOneItCan() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }

        let fileName = "unreadable-\(UUID().uuidString).ttf"
        let bytes = Data([0x00, 0x01, 0x00, 0x00]) + Data("not a font".utf8)
        let manifest = try fontManifest(fileName: fileName, readerFontID: "custom:\(fileName)")
        try writeRemoteFont(manifest: manifest, fileName: fileName, data: bytes, to: folder)
        let fonts = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
        // Unlisted: one this app reads, and one iCloud has not brought down.
        let (validData, ext) = try validFontData()
        let removed = fonts.appendingPathComponent("removed-\(UUID().uuidString).\(ext)")
        try validData.write(to: removed)
        let placeholder = fonts.appendingPathComponent(".waiting-\(UUID().uuidString).ttf.icloud")
        try Data("placeholder".utf8).write(to: placeholder)
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let result = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(result.leftOutFonts == ["Remote"])
        _ = try await FolderSyncService.syncUp(in: targetContext, defaults: targetDefaults)

        #expect(try Data(contentsOf: fonts.appendingPathComponent(fileName)) == bytes)
        #expect(FileManager.default.fileExists(atPath: placeholder.path))
        #expect(!FileManager.default.fileExists(atPath: removed.path), "Pruning ran, and took only the readable font.")
    }

    /// A link in the fonts folder is not another device's font: pruning drops it, whatever it
    /// points at, and leaves the target alone.
    @Test func syncUpDropsOrphanFontLinksAndLeavesTheirTargets() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let target = try container()
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: target.mainContext, defaults: defaults)

        let fonts = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
        let secret = outside.appendingPathComponent("secret.ttf")
        try Data("not a font".utf8).write(to: secret)
        let font = outside.appendingPathComponent("font.ttf")
        let fontBytes = try validFontData().0
        try fontBytes.write(to: font)
        let missing = outside.appendingPathComponent("missing.ttf")
        for (name, destination) in [("a.ttf", secret), ("b.ttf", font), ("c.ttf", missing)] {
            try FileManager.default.createSymbolicLink(
                at: fonts.appendingPathComponent(name), withDestinationURL: destination
            )
        }
        _ = try await FolderSyncService.syncUp(in: target.mainContext, defaults: defaults)

        #expect(try FileManager.default.contentsOfDirectory(atPath: fonts.path).isEmpty)
        #expect(try Data(contentsOf: secret) == Data("not a font".utf8))
        #expect(try Data(contentsOf: font) == fontBytes)
    }

    /// The live manifest lists a font whose file in the folder is a link. A reader refuses the
    /// link and leaves the view stale, so the sync-up after it must not carry the record on:
    /// every device would find the same link at every sync, and its view would never be current.
    @Test func aListedFontWhoseFileIsALinkLosesItsRecordAndThenTheLink() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let outside = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let (bytes, ext) = try validFontData()
        let fileName = "linked-\(UUID().uuidString).\(ext)"
        let link = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let target = outside.appendingPathComponent("font.\(ext)")
        try bytes.write(to: target)
        defer { try? FileManager.default.removeItem(at: Storage.fontsDirectory.appendingPathComponent(fileName)) }
        func listed() throws -> [String] {
            try KudosBackupContents.decodeManifest(
                Data(contentsOf: directory.appendingPathComponent(FolderSyncService.manifestFileName))
            ).fonts.map(\.fileName)
        }
        try writeRemoteFonts(
            manifest: fontManifest(fileName: fileName, readerFontID: "system"), fontFiles: [:], to: folder
        )
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let device = try container()
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(try listed().isEmpty, "The stale sync-up carries no record for a link.")
        #expect(FolderSyncService.isSymbolicLink(at: link), "A stale view prunes nothing.")

        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(try listed().isEmpty)
        #expect(!FolderSyncService.isSymbolicLink(at: link), "The current one drops the link.")
        #expect(try Data(contentsOf: target) == bytes)
        #expect(try device.mainContext.fetch(FetchDescriptor<CustomFont>()).isEmpty)
    }

    /// Three devices, one folder: A adds a font, B can't read it (its font system refuses the
    /// bytes, or iCloud has not brought them down) and syncs, C can. C must get it, not prune
    /// it. Then C's reader removes it, and it goes for good, B's next sync included.
    @Test(arguments: [false, true])
    func aFontOneDeviceCannotReadReachesTheNextAndStillGoesWhenRemoved(notDownloaded: Bool) async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let (bytes, ext) = try validFontData()
        let fileName = "three-devices-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let placeholder = remote.deletingLastPathComponent().appendingPathComponent(".\(fileName).icloud")
        // The three share this process's fonts folder, so it is emptied between them.
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [KudosBackupFont] {
            try KudosBackupContents.decodeManifest(
                Data(contentsOf: directory.appendingPathComponent(FolderSyncService.manifestFileName))
            ).fonts
        }
        let devices = try (0..<3).map { _ in (container: try container(), defaults: try testDefaults()) }
        defer { devices.forEach { FolderSyncService.disconnect(defaults: $0.defaults) } }
        for device in devices { try FolderSyncService.connect(to: folder, defaults: device.defaults) }
        func sync(_ index: Int) async throws {
            let device = devices[index]
            _ = try await FolderSyncService.syncUp(in: device.container.mainContext, defaults: device.defaults)
        }

        try bytes.write(to: installed)
        devices[0].container.mainContext.insert(CustomFont(name: "Shared", fileName: fileName))
        try devices[0].container.mainContext.save()
        try await sync(0)
        let record = try listed()
        #expect(record.map(\.fileName) == [fileName])
        try FileManager.default.removeItem(at: installed)

        if notDownloaded {
            try FileManager.default.moveItem(at: remote, to: placeholder)
        } else {
            try Data("not a font".utf8).write(to: remote)
        }
        try await sync(1)
        #expect(try listed() == record, "B passes on A's record as it was.")
        if notDownloaded { try FileManager.default.moveItem(at: placeholder, to: remote) }
        try bytes.write(to: remote)

        try await sync(2)
        #expect(try Data(contentsOf: remote) == bytes)
        #expect(try listed().map(\.fileName) == [fileName])
        let context = devices[2].container.mainContext
        let fonts = try context.fetch(FetchDescriptor<CustomFont>())
        #expect(fonts.map(\.fileName) == [fileName])

        fonts.forEach(context.delete)
        try context.save()
        try FileManager.default.removeItem(at: installed)
        try await sync(2)
        #expect(!FileManager.default.fileExists(atPath: remote.path))
        #expect(try listed().isEmpty)
        try await sync(1)
        #expect(try listed().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: remote.path))
    }

    /// A's font is listed only by a conflict copy of the manifest; the live one was written by a
    /// device that had not seen it. B, which can't read the font, merges the copy and syncs. C
    /// must get the font. Once C's reader removes it, B merging the same copy again must not
    /// bring it back.
    @Test func aFontListedOnlyByAMergedConflictCopyReachesTheNextDevice() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let manifestURL = directory.appendingPathComponent(FolderSyncService.manifestFileName)
        let (bytes, ext) = try validFontData()
        let fileName = "conflict-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [KudosBackupFont] {
            try KudosBackupContents.decodeManifest(Data(contentsOf: manifestURL)).fonts
        }
        // As read from a file, whose dates are in milliseconds.
        let copy = try KudosBackupContents.decodeManifest(
            KudosBackupContents(manifest: fontManifest(fileName: fileName, readerFontID: "system")).manifestData()
        )
        var live = copy
        live.fonts = []
        try writeRemoteFont(manifest: live, fileName: fileName, data: Data("not a font".utf8), to: folder)
        let (b, c) = (try container(), try container())
        let (bDefaults, cDefaults) = (try testDefaults(), try testDefaults())
        defer { [bDefaults, cDefaults].forEach { FolderSyncService.disconnect(defaults: $0) } }
        try FolderSyncService.connect(to: folder, defaults: bDefaults)
        try FolderSyncService.connect(to: folder, defaults: cDefaults)
        let conflict = KudosBackupContents(manifest: copy, unusableFontFiles: [fileName])

        _ = try FolderSyncService.foldConflictContents([conflict], into: b.mainContext, defaults: bDefaults)
        // The app syncs down alone on opening; the records must outlast that.
        _ = try await FolderSyncService.syncDown(in: b.mainContext, defaults: bDefaults)
        _ = try await FolderSyncService.syncUp(in: b.mainContext, defaults: bDefaults)
        #expect(try listed() == copy.fonts)

        try bytes.write(to: remote)
        _ = try await FolderSyncService.syncUp(in: c.mainContext, defaults: cDefaults)
        let fonts = try c.mainContext.fetch(FetchDescriptor<CustomFont>())
        #expect(fonts.map(\.fileName) == [fileName])
        #expect(try Data(contentsOf: remote) == bytes)

        fonts.forEach(c.mainContext.delete)
        try c.mainContext.save()
        try FileManager.default.removeItem(at: installed)
        _ = try await FolderSyncService.syncUp(in: c.mainContext, defaults: cDefaults)
        #expect(!FileManager.default.fileExists(atPath: remote.path))
        _ = try FolderSyncService.foldConflictContents([conflict], into: b.mainContext, defaults: bDefaults)
        _ = try await FolderSyncService.syncUp(in: b.mainContext, defaults: bDefaults)
        #expect(try listed().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: remote.path))
    }

    /// The reader removes a font here while the folder's copy is one iCloud has not brought down,
    /// or while this device's view of the folder is stale. Its record must not be carried on, or
    /// the next read of the manifest installs it again once the bytes arrive.
    @Test(arguments: [false, true])
    func aFontRemovedHereIsNotCarriedOnAndDoesNotComeBack(stale: Bool) async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let (bytes, ext) = try validFontData()
        let fileName = "removed-here-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let placeholder = remote.deletingLastPathComponent().appendingPathComponent(".\(fileName).icloud")
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [String] {
            try KudosBackupContents.decodeManifest(
                Data(contentsOf: directory.appendingPathComponent(FolderSyncService.manifestFileName))
            ).fonts.map(\.fileName)
        }
        let device = try container()
        let context = device.mainContext
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FileManager.default.createDirectory(at: Storage.fontsDirectory, withIntermediateDirectories: true)
        try bytes.write(to: installed)
        context.insert(CustomFont(name: "Removed", fileName: fileName))
        try context.save()
        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed() == [fileName])

        try context.fetch(FetchDescriptor<CustomFont>()).forEach(context.delete)
        try context.save()
        try FileManager.default.removeItem(at: installed)
        try FileManager.default.moveItem(at: remote, to: placeholder)
        // The read before the write then can't fetch the font, so the view is stale.
        if stale { defaults.set(true, forKey: "folderSyncPendingRemoteAssets") }
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed().isEmpty)

        try? FileManager.default.removeItem(at: placeholder)
        try bytes.write(to: remote)
        defaults.set(true, forKey: "folderSyncPendingRemoteAssets")
        _ = try await FolderSyncService.syncDown(in: context, defaults: defaults)
        #expect(try context.fetch(FetchDescriptor<CustomFont>()).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: installed.path))
    }

    /// A merged conflict copy lists a font whose file has not reached the folder at the first
    /// sync-up after it. Its record must wait for the file, not go with those written on. When the
    /// file arrives the view is current, so a font this device can read must not be pruned as one
    /// the reader removed, then or at the next sync-up, before this device has installed it.
    @Test(arguments: [true, false])
    func aMergedConflictCopysFontRecordWaitsForItsFile(readable: Bool) async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let manifestURL = directory.appendingPathComponent(FolderSyncService.manifestFileName)
        let (validBytes, ext) = try validFontData()
        let bytes = readable ? validBytes : Data("not a font".utf8)
        let fileName = "late-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [KudosBackupFont] {
            try KudosBackupContents.decodeManifest(Data(contentsOf: manifestURL)).fonts
        }
        // As read from a file, whose dates are in milliseconds.
        let copy = try KudosBackupContents.decodeManifest(
            KudosBackupContents(manifest: fontManifest(fileName: fileName, readerFontID: "system")).manifestData()
        )
        var live = copy
        live.fonts = []
        try writeRemoteFonts(manifest: live, fontFiles: [:], to: folder)
        let device = try container()
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try FolderSyncService.foldConflictContents(
            [KudosBackupContents(manifest: copy)], into: device.mainContext, defaults: defaults
        )
        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(try listed().isEmpty)

        // It arrives. Nothing else has written, so the sync-down before the write is skipped.
        try bytes.write(to: remote)
        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(try listed() == copy.fonts)
        #expect(try Data(contentsOf: remote) == bytes)

        // The next one reads what it wrote and installs a font it can read; one it can't stays.
        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(try listed().map(\.fileName) == [fileName])
        #expect(try Data(contentsOf: remote) == bytes)
        let fonts = try device.mainContext.fetch(FetchDescriptor<CustomFont>())
        #expect(fonts.map(\.fileName) == (readable ? [fileName] : []))
    }

    /// A font removed here stays removed, but another device can later put another font of the
    /// same file name in the folder, added later or earlier. One this device cannot install is then
    /// another device's font, kept with its record, and not pruned as the one the reader removed here.
    @Test(arguments: [5.0, -5.0])
    func aFontFromAnotherDeviceWithARemovedFontsNameIsKept(addedSecondsAfter: TimeInterval) async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let (bytes, ext) = try validFontData()
        let fileName = "reused-name-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [String] {
            try KudosBackupContents.decodeManifest(
                Data(contentsOf: directory.appendingPathComponent(FolderSyncService.manifestFileName))
            ).fonts.map(\.fileName)
        }
        let device = try container()
        let context = device.mainContext
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FileManager.default.createDirectory(at: Storage.fontsDirectory, withIntermediateDirectories: true)
        try bytes.write(to: installed)
        let font = CustomFont(name: "Removed", fileName: fileName)
        font.dateAdded = Date(timeIntervalSince1970: 1_700_000_000)
        context.insert(font)
        try context.save()
        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed() == [fileName])

        try context.fetch(FetchDescriptor<CustomFont>()).forEach(context.delete)
        try context.save()
        try FileManager.default.removeItem(at: installed)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: remote.path))

        // Another device's font, under the same name, in bytes this one can't read.
        let otherBytes = Data([0x00, 0x01, 0x00, 0x00]) + Data("not a font".utf8)
        let otherAdded = Date(timeIntervalSince1970: 1_700_000_000 + addedSecondsAfter)
        try writeRemoteFont(
            manifest: fontManifest(fileName: fileName, readerFontID: "system", dateAdded: otherAdded),
            fileName: fileName, data: otherBytes, to: folder
        )
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed() == [fileName])
        #expect(try Data(contentsOf: remote) == otherBytes)
    }

    /// Another device lists a new font, and puts its file in the folder, after this device's
    /// sync-down and before its sync-up. The sync-up's view is stale, so it prunes nothing and
    /// carries the font's record on. It must not stamp that write as read: the next sync-down
    /// would be skipped, and the current sync-up after it would prune the font as one removed here.
    @Test func aFontListedByAnotherDeviceDuringASyncIsInstalledAndNotPrunedNextTime() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let (bytes, ext) = try validFontData()
        let fileName = "during-sync-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [String] {
            try KudosBackupContents.decodeManifest(
                Data(contentsOf: directory.appendingPathComponent(FolderSyncService.manifestFileName))
            ).fonts.map(\.fileName)
        }
        let device = try container()
        let context = device.mainContext
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        defer { FolderSyncService.beforeSyncUpWriteForTesting = nil }
        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed().isEmpty)

        let other = try fontManifest(fileName: fileName, readerFontID: "system")
        var otherWrote = false
        FolderSyncService.beforeSyncUpWriteForTesting = {
            FolderSyncService.beforeSyncUpWriteForTesting = nil
            do {
                try writeRemoteFont(manifest: other, fileName: fileName, data: bytes, to: folder)
                // A date of its own, so it cannot match the one this device kept.
                try FileManager.default.setAttributes(
                    [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                    ofItemAtPath: directory.appendingPathComponent(FolderSyncService.manifestFileName).path
                )
                otherWrote = true
            } catch {}
        }
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(otherWrote)
        #expect(try listed() == [fileName], "The stale write carries the other device's record on.")
        #expect(try Data(contentsOf: remote) == bytes)

        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(try listed() == [fileName])
        #expect(try Data(contentsOf: remote) == bytes)
        #expect(try context.fetch(FetchDescriptor<CustomFont>()).map(\.fileName) == [fileName])
    }

    /// A merged conflict copy lists a font whose file never reaches the folder. Its record waits
    /// for a few sync-ups only. After that a file of that name that no manifest lists is one
    /// this device can read and does not have, so it is pruned like any other.
    @Test func aConflictFontRecordWhoseFileNeverComesStopsWaiting() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let manifestURL = directory.appendingPathComponent(FolderSyncService.manifestFileName)
        let (bytes, ext) = try validFontData()
        let fileName = "never-\(UUID().uuidString).\(ext)"
        let remote = directory.appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
            .appendingPathComponent(fileName)
        let installed = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installed) }
        func listed() throws -> [String] {
            try KudosBackupContents.decodeManifest(Data(contentsOf: manifestURL)).fonts.map(\.fileName)
        }
        let copy = try KudosBackupContents.decodeManifest(
            KudosBackupContents(manifest: fontManifest(fileName: fileName, readerFontID: "system")).manifestData()
        )
        var live = copy
        live.fonts = []
        try writeRemoteFonts(manifest: live, fontFiles: [:], to: folder)
        let device = try container()
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try FolderSyncService.foldConflictContents(
            [KudosBackupContents(manifest: copy)], into: device.mainContext, defaults: defaults
        )
        for _ in 1..<FolderSyncService.maxConflictFontWaits {
            _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        }
        #expect(defaults.data(forKey: "folderSyncConflictFontRecords") != nil, "It still waits.")
        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(defaults.data(forKey: "folderSyncConflictFontRecords") == nil)
        #expect(defaults.object(forKey: "folderSyncConflictFontWaits") == nil)
        #expect(try listed().isEmpty)

        try bytes.write(to: remote)
        _ = try await FolderSyncService.syncUp(in: device.mainContext, defaults: defaults)
        #expect(try listed().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: remote.path))
        #expect(try device.mainContext.fetch(FetchDescriptor<CustomFont>()).isEmpty)
    }

    /// The date a device keeps for the manifest it has just written must be the new one, though
    /// the same `URL` was asked for the date before the write.
    @Test func theManifestsDateIsReadAfreshAfterAWrite() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(FolderSyncService.manifestFileName)
        try Data("one".utf8).write(to: file)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        #expect(FolderSyncService.modificationDateNow(of: file) == old)
        _ = try file.resourceValues(forKeys: [.contentModificationDateKey])

        let new = old.addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: new], ofItemAtPath: file.path)
        #expect(FolderSyncService.modificationDateNow(of: file) == new)
    }

    @Test func theLiveManifestsFontRecordWinsOverAConflictCopys() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileName = "both-\(UUID().uuidString).ttf"
        let live = try fontManifest(fileName: fileName, readerFontID: "system")
        var copy = live
        copy.fonts = [KudosBackupFont(font: CustomFont(name: "Older name", fileName: fileName.uppercased()))]
        try writeRemoteFont(manifest: live, fileName: fileName, data: Data("not a font".utf8), to: folder)
        let target = try container()
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try FolderSyncService.foldConflictContents(
            [KudosBackupContents(manifest: copy)], into: target.mainContext, defaults: defaults
        )
        _ = try await FolderSyncService.syncUp(in: target.mainContext, defaults: defaults)
        let written = try KudosBackupContents.decodeManifest(Data(contentsOf: folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.manifestFileName)))
        #expect(written.fonts.map(\.name) == ["Remote"])
        #expect(written.fonts.map(\.fileName) == [fileName])
    }

    @Test func syncDownSkipsOversizedFontAndRestoresUnrelatedState() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }

        let fileName = "oversized-\(UUID().uuidString).ttf"
        let installedURL = Storage.fontsDirectory.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: installedURL) }
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let font = CustomFont(name: "Oversized", fileName: fileName)
        let bookmark = Bookmark(title: "Unrelated Bookmark", urlString: "https://example.com/safe")
        sourceContext.insert(font)
        sourceContext.insert(bookmark)
        try sourceContext.save()
        let manifest = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [bookmark],
            fonts: [font],
            readingQueues: [],
            defaults: try testDefaults()
        ).manifest
        try writeRemoteFont(
            manifest: manifest,
            fileName: fileName,
            data: Data(repeating: 0, count: KudosBackupContents.maxFontEntryBytes + 1),
            to: folder
        )
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let result: FolderSyncResult
        do {
            result = try await FolderSyncService.syncDown(
                in: targetContext,
                defaults: targetDefaults
            )
        } catch {
            #expect(Bool(false), "Oversized font bytes must not abort sync-down.")
            return
        }

        #expect(result.didReadRemoteFile, "Oversized font bytes must not abort sync-down.")
        #expect(
            try targetContext.fetch(FetchDescriptor<CustomFont>()).isEmpty,
            "An oversized font must not persist a CustomFont row."
        )
        #expect(!FileManager.default.fileExists(atPath: installedURL.path))
        let restoredBookmarks = try targetContext.fetch(FetchDescriptor<Bookmark>())
        #expect(
            restoredBookmarks.map(\.title) == ["Unrelated Bookmark"],
            "Sync-down must restore unrelated manifest state after skipping an oversized font."
        )

        // No retry can bring it in, so the folder counts as read. The reader is still told.
        #expect(result.leftOutFonts == ["Oversized"])
        let second = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(second.skippedUnchanged)
        #expect(FolderSyncService.snapshot(defaults: targetDefaults).lastError
            == "1 custom font couldn't be restored: Oversized.")

        // This device's manifest cannot list the font, which is not a deletion: it stays in the
        // folder for the device that put it there.
        _ = try await FolderSyncService.syncUp(in: targetContext, defaults: targetDefaults)
        #expect(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
                .appendingPathComponent(FolderSyncService.fontsSubdirectoryName)
                .appendingPathComponent(fileName).path
        ))
    }

    @Test func syncDownPreservesCollidingFontBytesAndLocalSelector() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }

        let (fontData, fileExtension) = try validFontData()
        let localData = fontData + Data(repeating: 0, count: 16)
        let incomingData = fontData + Data(repeating: 0, count: 15) + Data([1])
        let fileName = "collision-\(UUID().uuidString).\(fileExtension)"
        let suffixName = (fileName as NSString).deletingPathExtension
            + "-restored-1.\((fileName as NSString).pathExtension)"
        let localURL = Storage.fontsDirectory.appendingPathComponent(fileName)
        let suffixURL = Storage.fontsDirectory.appendingPathComponent(suffixName)
        defer {
            try? FileManager.default.removeItem(at: localURL)
            try? FileManager.default.removeItem(at: suffixURL)
        }
        try FileManager.default.createDirectory(at: Storage.fontsDirectory, withIntermediateDirectories: true)
        try localData.write(to: localURL)
        targetContext.insert(CustomFont(name: "Local", fileName: fileName))
        try targetContext.save()
        targetDefaults.set("custom:\(fileName)", forKey: "readerFontID")

        let manifest = try fontManifest(fileName: fileName, readerFontID: "custom:remote.ttf")
        try writeRemoteFont(manifest: manifest, fileName: fileName, data: incomingData, to: folder)
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let result = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)

        #expect(result.didReadRemoteFile)
        #expect(try Data(contentsOf: localURL) == localData)
        let restoredCollisionData = try? Data(contentsOf: suffixURL)
        #expect(
            restoredCollisionData == incomingData,
            "Equal-size different font bytes must be restored under a collision-safe suffix."
        )
        #expect(Set(try targetContext.fetch(FetchDescriptor<CustomFont>()).map(\.fileName)) == [fileName, suffixName])
        #expect(targetDefaults.string(forKey: "readerFontID") == "custom:\(fileName)")
    }

    @Test func syncDownFollowsTheSelectedFontToItsCollisionSafeName() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }

        let (fontData, fileExtension) = try validFontData()
        let localData = fontData + Data(repeating: 0, count: 16)
        let incomingData = fontData + Data(repeating: 0, count: 15) + Data([1])
        let fileName = "collision-\(UUID().uuidString).\(fileExtension)"
        let suffixName = (fileName as NSString).deletingPathExtension
            + "-restored-1.\((fileName as NSString).pathExtension)"
        let localURL = Storage.fontsDirectory.appendingPathComponent(fileName)
        let suffixURL = Storage.fontsDirectory.appendingPathComponent(suffixName)
        defer {
            try? FileManager.default.removeItem(at: localURL)
            try? FileManager.default.removeItem(at: suffixURL)
        }
        try FileManager.default.createDirectory(at: Storage.fontsDirectory, withIntermediateDirectories: true)
        try localData.write(to: localURL)
        targetContext.insert(CustomFont(name: "Local", fileName: fileName))
        try targetContext.save()
        targetDefaults.set("custom:\(fileName)", forKey: "readerFontID")

        let manifest = try fontManifest(fileName: fileName, readerFontID: "custom:\(fileName)")
        try writeRemoteFont(manifest: manifest, fileName: fileName, data: incomingData, to: folder)
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let result = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)

        #expect(result.didReadRemoteFile)
        #expect(try Data(contentsOf: localURL) == localData)
        let restoredCollisionData = try? Data(contentsOf: suffixURL)
        #expect(
            restoredCollisionData == incomingData,
            "Equal-size different font bytes must be restored under a collision-safe suffix."
        )
        #expect(Set(try targetContext.fetch(FetchDescriptor<CustomFont>()).map(\.fileName)) == [fileName, suffixName])
        // T-541, Codex's fourth review: the snapshot selected the font that landed under the
        // collision-safe name, so the reader follows it there, not to the local font of that name.
        #expect(targetDefaults.string(forKey: "readerFontID") == "custom:\(suffixName)")
    }

    @Test func syncDownConvergesWhenFontLibraryExceedsAggregateCap() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }

        let (fontData, fileExtension) = try validFontData()
        let paddedData = fontData + Data(
            repeating: 0,
            count: KudosBackupContents.maxFontEntryBytes - fontData.count
        )
        var fontFiles: [String: Data] = [:]
        var archivedFonts: [CustomFont] = []
        for index in 0..<9 {
            let fileName = "aggregate-\(UUID().uuidString)-\(index).\(fileExtension)"
            archivedFonts.append(CustomFont(name: "Aggregate \(index)", fileName: fileName))
            fontFiles[fileName] = paddedData
        }
        defer {
            for fileName in fontFiles.keys {
                try? FileManager.default.removeItem(
                    at: Storage.fontsDirectory.appendingPathComponent(fileName)
                )
            }
        }
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let work = try insertWork(
            into: sourceContext,
            title: "Aggregate-Safe Work",
            ao3WorkID: 9010
        )
        let bookmark = Bookmark(
            title: "Aggregate-Safe Bookmark",
            urlString: "https://example.com/aggregate-safe"
        )
        sourceContext.insert(bookmark)
        try sourceContext.save()
        let manifest = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [bookmark],
            fonts: archivedFonts,
            readingQueues: [],
            defaults: try testDefaults()
        ).manifest
        try writeRemoteFonts(manifest: manifest, fontFiles: fontFiles, to: folder)
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let first: FolderSyncResult
        do {
            first = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        } catch {
            #expect(Bool(false), "Aggregate exhaustion must not abort sync-down.")
            return
        }
        #expect(first.didReadRemoteFile, "Aggregate exhaustion must not abort sync-down.")
        #expect(try targetContext.fetch(FetchDescriptor<CustomFont>()).count == 8)
        #expect(
            try targetContext.fetch(FetchDescriptor<SavedWork>()).map(\.title)
                == ["Aggregate-Safe Work"],
            "Aggregate exhaustion must not roll back an unrelated work."
        )
        #expect(
            try targetContext.fetch(FetchDescriptor<Bookmark>()).map(\.title)
                == ["Aggregate-Safe Bookmark"],
            "Aggregate exhaustion must not roll back an unrelated bookmark."
        )

        let second = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(
            try targetContext.fetch(FetchDescriptor<CustomFont>()).count == 9,
            "Already-installed identical fonts must cost no aggregate bytes on retry."
        )
        #expect(
            second.didReadRemoteFile,
            "An incomplete aggregate pass must re-read the unchanged manifest."
        )
        #expect(
            second.skippedUnchanged == false,
            "An incomplete aggregate pass must withhold the unchanged stamp and retry."
        )

        let third = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(third.skippedUnchanged, "A converged font library must regain the unchanged stamp.")
    }

    @Test(.caseSensitiveFontVolume) func syncDownPreservesEveryCaseFoldedDatabaseRow() async throws {
        try await CaseSensitiveFontTestVolume.withFontsDirectory {
            let folder = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let targetContainer = try container()
            let targetContext = targetContainer.mainContext
            let targetDefaults = try testDefaults()
            defer { FolderSyncService.disconnect(defaults: targetDefaults) }

            let (incomingData, fileExtension) = try validFontData()
            let baseName = "sync-case-\(UUID().uuidString)"
            let archivedFileName = "\(baseName.uppercased()).\(fileExtension.uppercased())"
            let localFileName = "\(baseName.lowercased()).\(fileExtension.uppercased())"
            let incomingFileName = "\(baseName.lowercased()).\(fileExtension.lowercased())"
            let suffixName = (incomingFileName as NSString).deletingPathExtension
                + "-restored-1.\((incomingFileName as NSString).pathExtension)"
            let localURL = Storage.fontsDirectory.appendingPathComponent(localFileName)
            let archivedURL = Storage.fontsDirectory.appendingPathComponent(archivedFileName)
            let suffixURL = Storage.fontsDirectory.appendingPathComponent(suffixName)
            defer {
                try? FileManager.default.removeItem(at: localURL)
                try? FileManager.default.removeItem(at: archivedURL)
                try? FileManager.default.removeItem(at: suffixURL)
            }
            try FileManager.default.createDirectory(
                at: Storage.fontsDirectory,
                withIntermediateDirectories: true
            )
            try incomingData.write(to: localURL)
            try incomingData.write(to: archivedURL)
            let archivedCaseRow = CustomFont(name: "Archived Case", fileName: archivedFileName)
            let localCaseRow = CustomFont(name: "Local Case", fileName: localFileName)
            targetContext.insert(archivedCaseRow)
            targetContext.insert(localCaseRow)
            try targetContext.save()
            targetDefaults.set("custom:\(archivedFileName)", forKey: "readerFontID")

            let manifest = try fontManifest(
                fileName: incomingFileName,
                readerFontID: "custom:\(archivedFileName)"
            )
            try writeRemoteFont(
                manifest: manifest,
                fileName: incomingFileName,
                data: incomingData,
                to: folder
            )
            try FolderSyncService.connect(to: folder, defaults: targetDefaults)

            let result = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)

            #expect(result.didReadRemoteFile)
            let rows = try targetContext.fetch(FetchDescriptor<CustomFont>())
            #expect(
                Set(rows.map(\.fileName)) == [archivedFileName, localFileName, suffixName],
                "Ambiguous case-fold matches must preserve every DB row and install a suffixed font."
            )
            #expect(try Data(contentsOf: localURL) == incomingData)
            #expect(try Data(contentsOf: archivedURL) == incomingData)
            #expect(try Data(contentsOf: suffixURL) == incomingData)
            #expect(targetDefaults.string(forKey: "readerFontID") == "custom:\(archivedFileName)")
        }
    }

    @Test(.caseSensitiveFontVolume) func syncDownTreatsTwoLocalFilesAsAmbiguousWhenIncomingMatchesDatabaseFile() async throws {
        try await CaseSensitiveFontTestVolume.withFontsDirectory {
            let folder = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: folder) }
            let targetContainer = try container()
            let targetContext = targetContainer.mainContext
            let targetDefaults = try testDefaults()
            defer { FolderSyncService.disconnect(defaults: targetDefaults) }

            let (incomingData, fileExtension) = try validFontData()
            let orphanData = Data("case-variant-orphan".utf8)
            let baseName = "sync-local-ambiguity-\(UUID().uuidString)"
            let archivedFileName = "\(baseName.uppercased()).\(fileExtension.lowercased())"
            let orphanFileName = "\(baseName.lowercased()).\(fileExtension.uppercased())"
            let incomingFileName = "\(baseName.lowercased()).\(fileExtension.lowercased())"
            let suffixName = (incomingFileName as NSString).deletingPathExtension
                + "-restored-1.\((incomingFileName as NSString).pathExtension)"
            let archivedURL = Storage.fontsDirectory.appendingPathComponent(archivedFileName)
            let orphanURL = Storage.fontsDirectory.appendingPathComponent(orphanFileName)
            let suffixURL = Storage.fontsDirectory.appendingPathComponent(suffixName)
            defer {
                try? FileManager.default.removeItem(at: archivedURL)
                try? FileManager.default.removeItem(at: orphanURL)
                try? FileManager.default.removeItem(at: suffixURL)
            }
            try FileManager.default.createDirectory(
                at: Storage.fontsDirectory,
                withIntermediateDirectories: true
            )
            try incomingData.write(to: archivedURL)
            try orphanData.write(to: orphanURL)
            let existingRow = CustomFont(name: "Existing", fileName: archivedFileName)
            targetContext.insert(existingRow)
            try targetContext.save()
            targetDefaults.set("custom:\(archivedFileName)", forKey: "readerFontID")

            let manifest = try fontManifest(
                fileName: incomingFileName,
                readerFontID: "custom:\(archivedFileName)"
            )
            try writeRemoteFont(
                manifest: manifest,
                fileName: incomingFileName,
                data: incomingData,
                to: folder
            )
            try FolderSyncService.connect(to: folder, defaults: targetDefaults)

            let result = try await FolderSyncService.syncDown(
                in: targetContext,
                defaults: targetDefaults
            )

            #expect(result.didReadRemoteFile)
            #expect(
                (try? Data(contentsOf: suffixURL)) == incomingData,
                "Local-file ambiguity must force a suffixed folder-sync restore."
            )
            #expect(existingRow.fileName == archivedFileName)
            #expect(try Data(contentsOf: archivedURL) == incomingData)
            #expect(try Data(contentsOf: orphanURL) == orphanData)
            #expect(
                Set(try targetContext.fetch(FetchDescriptor<CustomFont>()).map(\.fileName))
                    == [archivedFileName, suffixName],
                "Folder sync must retain the row-owned font and add a suffixed incoming row."
            )
            #expect(targetDefaults.string(forKey: "readerFontID") == "custom:\(archivedFileName)")
        }
    }

    @Test func syncUpThenSyncDownConvergesWithoutDuplicates() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let firstContainer = try container()
        let firstContext = firstContainer.mainContext
        let firstDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: firstDefaults) }
        try insertWork(into: firstContext, title: "Device A Work", ao3WorkID: 2001)
        try FolderSyncService.connect(to: folder, defaults: firstDefaults)
        _ = try await FolderSyncService.syncUp(in: firstContext, defaults: firstDefaults)

        let secondContainer = try container()
        let secondContext = secondContainer.mainContext
        let secondDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: secondDefaults) }
        try FolderSyncService.connect(to: folder, defaults: secondDefaults)
        _ = try await FolderSyncService.syncDown(in: secondContext, defaults: secondDefaults)
        try insertWork(into: secondContext, title: "Device B Work", ao3WorkID: 2002)
        _ = try await FolderSyncService.syncNow(in: secondContext, defaults: secondDefaults)

        _ = try await FolderSyncService.syncDown(in: firstContext, defaults: firstDefaults)

        let firstWorks = try firstContext.fetch(FetchDescriptor<SavedWork>())
        let secondWorks = try secondContext.fetch(FetchDescriptor<SavedWork>())
        #expect(firstWorks.count == 2)
        #expect(secondWorks.count == 2)
        #expect(Set(firstWorks.compactMap(\.ao3WorkID)) == [2001, 2002])
        #expect(Set(secondWorks.compactMap(\.ao3WorkID)) == [2001, 2002])
    }

    @Test func syncDownMissingFileIsNoop() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        try FolderSyncService.connect(to: folder, defaults: defaults)
        let result = try await FolderSyncService.syncDown(in: context, defaults: defaults)

        #expect(result.missingRemoteFile)
        #expect(result.didReadRemoteFile == false)
        #expect(try context.fetch(FetchDescriptor<SavedWork>()).isEmpty)
    }

    @Test func operationGatePreventsInterleavedFolderSync() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        try FolderSyncService.connect(to: folder, defaults: defaults)
        #expect(PersistenceOperationGate.begin(.backupImport))
        defer { PersistenceOperationGate.end(.backupImport) }

        do {
            _ = try await FolderSyncService.syncNow(in: context, defaults: defaults)
            Issue.record("Expected folder sync to respect the active backup import gate.")
        } catch let error as FolderSyncError {
            #expect(error == .operationInProgress(PersistenceOperationKind.backupImport.title))
        }
        // A gate-rejected attempt must still be visible, not silently dropped, since it
        // isn't a "real" failure like a bad bookmark or a read error.
        #expect(!FolderSyncService.snapshot(defaults: defaults).lastError.isEmpty)
    }

    @Test func dirtyFlagOnlyClearsAfterAnActualWrite() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        try FolderSyncService.connect(to: folder, defaults: defaults)
        FolderSyncService.markDirty(defaults: defaults)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)

        // A pure sync-down (nothing to read yet) must not clear it — dirty means "local
        // changes not yet written out", and no write happened.
        _ = try await FolderSyncService.syncDown(in: context, defaults: defaults)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)

        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty == false)
    }

    @Test func shuffleDuringSyncNowKeepsDirtyFlagSetForFollowUpUpload() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }
        defer { FolderSyncService.beforeSyncUpWriteForTesting = nil }

        let work = SavedWork(title: "Concurrent Shuffle", author: "Writer")
        work.pinCover(salt: 0, automatic: true)
        context.insert(work)
        try context.save()

        try FolderSyncService.connect(to: folder, defaults: defaults)
        FolderSyncService.markDirty(defaults: defaults)

        var sawClearedDirtyBeforeWrite = false
        FolderSyncService.beforeSyncUpWriteForTesting = {
            FolderSyncService.beforeSyncUpWriteForTesting = nil
            sawClearedDirtyBeforeWrite = !FolderSyncService.snapshot(defaults: defaults).isDirty
            work.pinCover(salt: 1)
            FolderSyncService.markDirty(defaults: defaults)
        }

        _ = try await FolderSyncService.syncNow(in: context, defaults: defaults)
        #expect(sawClearedDirtyBeforeWrite)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty)

        // The second sync publishes the shuffled cover and clears the dirty flag cleanly.
        _ = try await FolderSyncService.syncNow(in: context, defaults: defaults)
        #expect(FolderSyncService.snapshot(defaults: defaults).isDirty == false)
        let manifestURL = folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName, isDirectory: true)
            .appendingPathComponent(FolderSyncService.manifestFileName)
        let manifest = try KudosBackupContents.decodeManifest(try Data(contentsOf: manifestURL))
        let syncedRecipe = try #require(manifest.works.first?.coverRecipeJSON)
        #expect(GeneratedCoverRecipe.supportedPin(in: syncedRecipe)?.salt == 1)
    }

    @Test func foldConflictContentsMergesAllInputs() throws {
        let defaults = try testDefaults()
        let first = try backupContents(title: "Conflict A", ao3WorkID: 3001)
        let second = try backupContents(title: "Conflict B", ao3WorkID: 3002)
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext

        let result = try FolderSyncService.foldConflictContents([first, second], into: targetContext, defaults: defaults)

        let works = try targetContext.fetch(FetchDescriptor<SavedWork>())
        #expect(result.foldedConflicts == 2)
        #expect(result.restoredWorks == 2)
        #expect(Set(works.compactMap(\.ao3WorkID)) == [3001, 3002])
    }

    @Test func foldConflictContentsDoesNotAdoptIncomingUnsignedTombstones() throws {
        let defaults = try testDefaults()
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let work = try insertWork(into: sourceContext, title: "From remote", ao3WorkID: 4242)
        let hostile = SyncTombstone(recordID: work.id, recordType: .savedWork, ao3WorkID: 4242)
        sourceContext.insert(hostile)
        try sourceContext.save()
        let remote = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            tombstones: [hostile],
            defaults: defaults
        )
        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        _ = try FolderSyncService.foldConflictContents([remote], into: targetContext, defaults: defaults)
        #expect(
            try targetContext.fetch(FetchDescriptor<SyncTombstone>()).isEmpty,
            "folder-sync fold must not insert the remote unsigned tombstone"
        )
        #expect(
            try targetContext.fetch(FetchDescriptor<SavedWork>()).contains { $0.ao3WorkID == 4242 },
            "folder-sync fold must still insert a work present in the remote snapshot"
        )
    }

    /// `foldFileProviderConflicts` (the private, `performSyncDown`-only path) folds its
    /// own `FolderSyncResult` into the caller's via this overload rather than discarding
    /// it — regression coverage for the undercount §6.3 of the ponytail audit found:
    /// conflict-restore counts must reach the totals `SettingsView` displays, not just
    /// the raw folded-version count.
    @Test func folderSyncResultAbsorbsAnotherResultsCountsRatherThanDiscardingThem() {
        var total = FolderSyncResult()
        total.restoredWorks = 1
        total.suppressedQueues = 1

        var conflictFold = FolderSyncResult()
        conflictFold.restoredWorks = 2
        conflictFold.suppressedQueues = 3
        conflictFold.revivedQueues = 1
        conflictFold.ambiguousQueueConflicts = 1
        conflictFold.foldedConflicts = 2

        total.absorb(conflictFold)

        #expect(total.restoredWorks == 3)
        #expect(total.suppressedQueues == 4)
        #expect(total.revivedQueues == 1)
        #expect(total.ambiguousQueueConflicts == 1)
        #expect(total.foldedConflicts == 2)
    }

    /// A work explicitly removed from a collection must not be silently re-added by a
    /// stale sync file that still lists it — the same resurrection bug class fixed for
    /// deleted works/queues, now closed for collection membership too.
    @Test func removedCollectionMembershipIsNotResurrectedByStaleSync() async throws {
        let defaults = try testDefaults()
        let container = try container()
        let context = container.mainContext

        let work = try insertWork(into: context, title: "Shelved Work", ao3WorkID: 5001)
        let collection = WorkCollection(name: "Comfort Shelf")
        collection.id = UUID(uuidString: "00000000-0000-0000-0000-0000000C0111")!
        collection.markModified(Date(timeIntervalSince1970: 100))
        collection.works.append(work)
        work.collections.append(collection)
        context.insert(collection)
        try context.save()

        // The stale manifest: a snapshot from before the removal, still listing the work.
        let staleContents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            collections: [collection],
            readingQueues: [],
            defaults: defaults
        )

        // The user removes the work from the collection at t=150 — after the stale
        // manifest's t=100, so that snapshot must not resurrect it. Constructed directly
        // (rather than via the real-"now"-stamping helper) for a meaningful boundary
        // comparison rather than "any real date dwarfs a synthetic epoch timestamp".
        context.insert(SyncTombstone(
            recordID: SyncTombstone.collectionMembershipID(collectionID: collection.id, workID: work.id),
            recordType: .workCollectionMembership,
            createdAt: Date(timeIntervalSince1970: 150)
        ))
        collection.works.removeAll { $0.id == work.id }
        work.collections.removeAll { $0.id == collection.id }
        collection.markModified(Date(timeIntervalSince1970: 200))
        try context.save()

        _ = try KudosBackupService.restore(staleContents, into: context, defaults: defaults)

        let restored = try #require(try context.fetch(FetchDescriptor<WorkCollection>()).first)
        #expect(restored.works.isEmpty)
    }

    /// A collection snapshot demonstrably newer than the removal (e.g. the work was
    /// re-added on another device afterward) must still be allowed through.
    @Test func newerCollectionSnapshotRevivesRemovedMembership() async throws {
        let defaults = try testDefaults()
        let container = try container()
        let context = container.mainContext

        let work = try insertWork(into: context, title: "Re-shelved Work", ao3WorkID: 5002)
        let collection = WorkCollection(name: "Comfort Shelf")
        collection.id = UUID(uuidString: "00000000-0000-0000-0000-0000000C0222")!
        collection.markModified(Date(timeIntervalSince1970: 100))
        context.insert(collection)
        try context.save()

        // The user removes the work at t=150 — constructed directly (rather than via
        // SyncTombstones.recordCollectionMembershipRemoval, which stamps real "now") so
        // the timestamp is comparable against the synthetic t=300 archive below.
        context.insert(SyncTombstone(
            recordID: SyncTombstone.collectionMembershipID(collectionID: collection.id, workID: work.id),
            recordType: .workCollectionMembership,
            createdAt: Date(timeIntervalSince1970: 150)
        ))
        try context.save()

        // A newer snapshot (t=300) re-adds the work — newer than the removal, so it wins.
        collection.works.append(work)
        collection.markModified(Date(timeIntervalSince1970: 300))
        let newerContents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            collections: [collection],
            readingQueues: [],
            defaults: defaults
        )
        collection.works.removeAll { $0.id == work.id }
        collection.markModified(Date(timeIntervalSince1970: 100))
        try context.save()

        _ = try KudosBackupService.restore(newerContents, into: context, defaults: defaults)

        let restored = try #require(try context.fetch(FetchDescriptor<WorkCollection>()).first)
        #expect(restored.works.map(\.id) == [work.id])
    }

    /// The queue-conflict path reports suppressed/revived/ambiguous counts to the user;
    /// collections now must too, rather than resolving conflicts invisibly.
    @Test func collectionTombstoneConflictsAreReportedInRestoreSummary() throws {
        let defaults = try testDefaults()

        // Build the stale archived collection in a throwaway source container, mirroring
        // how every other test in this file builds KudosBackup* structs from real models.
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let staleCollection = WorkCollection(name: "Long Gone")
        let suppressedID = UUID(uuidString: "00000000-0000-0000-0000-0000000C0333")!
        staleCollection.id = suppressedID
        staleCollection.markModified(Date(timeIntervalSince1970: 100))
        sourceContext.insert(staleCollection)
        try sourceContext.save()
        let staleContents = try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [],
            collections: [staleCollection],
            readingQueues: [],
            defaults: defaults
        )

        let container = try container()
        let context = container.mainContext
        context.insert(SyncTombstone(
            recordID: suppressedID,
            recordType: .workCollection,
            createdAt: Date(timeIntervalSince1970: 500)
        ))
        try context.save()

        let summary = try KudosBackupService.restore(staleContents, into: context, defaults: defaults)

        #expect(summary.suppressedCollections == 1)
        #expect(try context.fetch(FetchDescriptor<WorkCollection>()).isEmpty)
        #expect(summary.conflictMessage.contains("previously deleted collection"))
    }

    @Test func syncUpDoesNotChangeLocalModificationDates() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        let modifiedAt = Date(timeIntervalSince1970: 400)
        let work = SavedWork(title: "Stable Work", author: "Writer")
        work.markModified(modifiedAt)
        let collection = WorkCollection(name: "Stable Shelf")
        collection.markModified(modifiedAt)
        context.insert(work)
        context.insert(collection)
        try context.save()

        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        #expect(work.lastModifiedAt == modifiedAt)
        #expect(collection.lastModifiedAt == modifiedAt)
    }

    /// A failed sync-up write must never destroy the existing remote manifest — the
    /// previous copy is the only cloud copy, so other devices must still be able to
    /// restore from it.
    @Test func failedSyncUpWritePreservesExistingRemoteManifest() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        try insertWork(into: context, title: "Survivor Work", ao3WorkID: 7001)
        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        // A read-only sync directory makes the manifest's atomic replacement fail
        // mid-write — exactly the window where a non-atomic writer would have
        // already truncated or removed the previous copy.
        let syncDirectoryURL = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o555],
            ofItemAtPath: syncDirectoryURL.path
        )
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: syncDirectoryURL.path
            )
        }

        try insertWork(into: context, title: "Doomed Update", ao3WorkID: 7002)
        await #expect(throws: (any Error).self) {
            _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)
        }

        let contents = try KudosBackupContents.read(from: syncDirectoryURL)
        #expect(contents.manifest.works.count == 1)
        #expect(contents.manifest.works.first?.title == "Survivor Work")
    }

    /// Migration: a folder that still holds the pre-archive
    /// `KudosLibrary.kudosbackup` directory package is folded read-only — its
    /// data arrives, the new plain-directory layout is written alongside, and
    /// the legacy package itself is never modified or deleted, so an
    /// old-version device (or an interrupted migration) can still rely on it.
    @Test func legacySyncPackageIsFoldedReadOnlyAndLeftUntouched() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        // Build the legacy on-disk shape by hand — production code no longer writes it.
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let work = try insertWork(into: sourceContext, title: "Legacy Survivor", ao3WorkID: 8001)
        let legacyContents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let legacyManifestData = try legacyContents.manifestData()
        let legacyURL = folder.appendingPathComponent(FolderSyncService.legacySyncFileName)
        let wrapper = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: legacyManifestData),
            "Works": FileWrapper(directoryWithFileWrappers: [:]),
            "Fonts": FileWrapper(directoryWithFileWrappers: [:])
        ])
        try wrapper.write(to: legacyURL, options: .atomic, originalContentsURL: nil)

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let first = try await FolderSyncService.syncNow(in: targetContext, defaults: targetDefaults)
        #expect(first.restoredWorks == 1)
        #expect(first.didReadRemoteFile)
        #expect(first.missingRemoteFile == false)

        // The new layout now exists; the legacy package is byte-identical.
        let newManifestURL = folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.manifestFileName)
        #expect(FileManager.default.fileExists(atPath: newManifestURL.path))
        let legacyManifestAfter = try Data(
            contentsOf: legacyURL.appendingPathComponent("manifest.json")
        )
        #expect(legacyManifestAfter == legacyManifestData)

        // Idempotent: a repeat sync neither duplicates records nor re-reads.
        let second = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(second.skippedUnchanged)
        #expect(try targetContext.fetch(FetchDescriptor<SavedWork>()).count == 1)
    }

    private struct LegacyFoldOutcome {
        let titles: [String]
        let theme: String?
        let pronunciation: String?
    }

    /// The first sync after an upgrade: the old build's package holds "sepia" and one
    /// pronunciation, and both were changed here since, before edits were stamped.
    /// `storedStamp` is given the package's date and returns what the old build left behind, under
    /// `key`; `otherStamps` are what it left under other keys.
    private func foldLegacyPackage(
        under key: String = "folderSyncLastRestoredRemoteStamp",
        besides otherStamps: [String: Date] = [:],
        storedStamp: (Date) -> Date?
    ) async throws -> LegacyFoldOutcome {
        let restoreStorage = try CrossPlatformFixtureFields.isolateStorage()
        defer { restoreStorage() }
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }

        let sourceContainer = try container()
        let work = try insertWork(into: sourceContainer.mainContext, title: "In The Old File", ao3WorkID: 6921)
        let sourceDefaults = try testDefaults()
        sourceDefaults.set("sepia", forKey: "appTheme")
        try KokoroPronunciationStore().save(.init(version: 1, global: ["Nico": "old"], fandoms: [:], works: [:]))
        let legacyURL = folder.appendingPathComponent(FolderSyncService.legacySyncFileName)
        try FileManager.default.createDirectory(at: legacyURL, withIntermediateDirectories: true)
        try KudosBackupService.makeContents(
            works: [work], bookmarks: [], fonts: [], readingQueues: [], defaults: sourceDefaults
        ).manifestData().write(to: legacyURL.appendingPathComponent("manifest.json"))

        defaults.set("dark", forKey: "appTheme")
        try KokoroPronunciationStore().save(.init(version: 1, global: ["Nico": "new"], fandoms: [:], works: [:]))
        let date = try #require(
            try legacyURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        )
        defaults.set(storedStamp(date), forKey: key)
        for (otherKey, stamp) in otherStamps { defaults.set(stamp, forKey: otherKey) }
        let targetContainer = try container()
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try await FolderSyncService.syncDown(in: targetContainer.mainContext, defaults: defaults)

        return LegacyFoldOutcome(
            titles: try targetContainer.mainContext.fetch(FetchDescriptor<SavedWork>()).map(\.title),
            theme: defaults.string(forKey: "appTheme"),
            pronunciation: KokoroPronunciationStore().load().global["Nico"]
        )
    }

    @Test func theDevicesOwnOldSyncFileFoldsItsWorksAndLeavesSettingsAlone() async throws {
        let outcome = try await foldLegacyPackage { $0 }
        #expect(outcome.titles == ["In The Old File"])
        #expect(outcome.theme == "dark")
        #expect(outcome.pronunciation == "new")
    }

    @Test func anOldSyncFileAnotherDeviceWroteLaterStillAppliesItsSettings() async throws {
        let outcome = try await foldLegacyPackage { $0.addingTimeInterval(-60) }
        #expect(outcome.titles == ["In The Old File"])
        #expect(outcome.theme == "sepia")
        #expect(outcome.pronunciation == "old")
    }

    /// Builds from Jul 23 to Nov 28 kept the legacy package's date under its own key, and the plain
    /// directory manifest's date under the key the builds before them used for the package.
    @Test func theDevicesOwnOldSyncFileReadByABuildWithBothLayoutsLeavesSettingsAlone() async throws {
        let outcome = try await foldLegacyPackage(
            under: "folderSyncLastRestoredLegacyStamp",
            besides: ["folderSyncLastRestoredRemoteStamp": Date(timeIntervalSince1970: 1_700_000_000)]
        ) { $0 }
        #expect(outcome.titles == ["In The Old File"])
        #expect(outcome.theme == "dark")
        #expect(outcome.pronunciation == "new")
    }

    @Test func disconnectingForgetsTheOldBuildsStamps() throws {
        let defaults = try testDefaults()
        for key in ["folderSyncLastRestoredRemoteStamp", "folderSyncLastRestoredLegacyStamp"] {
            defaults.set(Date(timeIntervalSince1970: 1_700_000_000), forKey: key)
        }
        FolderSyncService.disconnect(defaults: defaults)
        #expect(defaults.object(forKey: "folderSyncLastRestoredRemoteStamp") == nil)
        #expect(defaults.object(forKey: "folderSyncLastRestoredLegacyStamp") == nil)
    }

    /// A folder connected for the first time on this device has no stamp, so nothing is its own.
    @Test func anOldSyncFileThisDeviceNeverReadAppliesItsSettings() async throws {
        let outcome = try await foldLegacyPackage { _ in nil }
        #expect(outcome.theme == "sepia")
        #expect(outcome.pronunciation == "old")
    }

    /// Builds from Jul 23 to Nov 28 kept the plain directory manifest's date under the old key. On
    /// the first sync after upgrading from one, a manifest still of that date is this device's own:
    /// its works are read, and the theme chosen here since stays. Another date applies as usual.
    @Test(arguments: [true, false])
    func theDevicesOwnOldManifestLeavesSettingsAlone(isOwn: Bool) async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceContainer = try container()
        _ = try insertWork(into: sourceContainer.mainContext, title: "In The Old Manifest", ao3WorkID: 6922)
        let sourceDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: sourceDefaults) }
        sourceDefaults.set("sepia", forKey: "appTheme")
        try FolderSyncService.connect(to: folder, defaults: sourceDefaults)
        _ = try await FolderSyncService.syncUp(in: sourceContainer.mainContext, defaults: sourceDefaults)
        let manifestURL = folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName, isDirectory: true)
            .appendingPathComponent(FolderSyncService.manifestFileName)
        let date = try #require(FolderSyncService.modificationDateNow(of: manifestURL))

        let defaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: defaults) }
        defaults.set("dark", forKey: "appTheme")
        defaults.set(isOwn ? date : date.addingTimeInterval(-60), forKey: "folderSyncLastRestoredRemoteStamp")
        let targetContainer = try container()
        try FolderSyncService.connect(to: folder, defaults: defaults)

        _ = try await FolderSyncService.syncDown(in: targetContainer.mainContext, defaults: defaults)

        let titles = try targetContainer.mainContext.fetch(FetchDescriptor<SavedWork>()).map(\.title)
        #expect(titles == ["In The Old Manifest"])
        #expect(defaults.string(forKey: "appTheme") == (isOwn ? "dark" : "sepia"))
    }

    /// The point of the plain-directory payload: an unchanged EPUB is not
    /// rewritten by later sync-ups, so iCloud Drive never re-uploads it.
    @Test func syncUpLeavesUnchangedEPUBFilesAlone() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        let work = try insertWork(into: context, title: "Stable EPUB", ao3WorkID: 9001)
        work.hasEPUB = true
        let epub = try Data(contentsOf: EPUBTests.sampleEPUB)
        try epub.write(to: work.fileURL)
        defer { try? FileManager.default.removeItem(at: work.fileURL) }
        try context.save()

        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        let remoteEPUBURL = folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.worksSubdirectoryName)
            .appendingPathComponent("\(work.id.uuidString).epub")
        #expect(FileManager.default.fileExists(atPath: remoteEPUBURL.path))
        // Backdate the remote copy so any rewrite is detectable.
        let sentinelDate = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: sentinelDate],
            ofItemAtPath: remoteEPUBURL.path
        )

        try insertWork(into: context, title: "Unrelated Addition", ao3WorkID: 9002)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        let modified = try #require(
            try FileManager.default.attributesOfItem(atPath: remoteEPUBURL.path)[.modificationDate]
                as? Date
        )
        #expect(modified == sentinelDate)
    }

    /// Orphaned asset files (no manifest record references them anymore) are
    /// removed after the manifest commit; a remote EPUB whose work is still in
    /// the manifest survives even when this device holds no local copy, and
    /// unrelated hidden files are left alone.
    @Test func syncUpRemovesOrphanedAssetsButKeepsManifestReferencedOnes() async throws {
        let container = try container()
        let context = container.mainContext
        let defaults = try testDefaults()
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        defer { FolderSyncService.disconnect(defaults: defaults) }

        let work = try insertWork(into: context, title: "Referenced Work", ao3WorkID: 9101)
        try FolderSyncService.connect(to: folder, defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        let worksDirectory = folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.worksSubdirectoryName)
        let orphanURL = worksDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        try Data("orphan".utf8).write(to: orphanURL)
        // Another device preserved this work's EPUB; this device has no local copy.
        let keptURL = worksDirectory.appendingPathComponent("\(work.id.uuidString).epub")
        try Data("kept-remote-epub".utf8).write(to: keptURL)
        let hiddenURL = worksDirectory.appendingPathComponent(".DS_Store")
        try Data("hidden".utf8).write(to: hiddenURL)

        FolderSyncService.markDirty(defaults: defaults)
        _ = try await FolderSyncService.syncUp(in: context, defaults: defaults)

        #expect(!FileManager.default.fileExists(atPath: orphanURL.path))
        #expect(FileManager.default.fileExists(atPath: keptURL.path))
        #expect(FileManager.default.fileExists(atPath: hiddenURL.path))
    }

    /// A manifest can sync down while an EPUB is still an undownloaded iCloud
    /// placeholder. The work must still restore (without the EPUB), the skip
    /// stamp must stay withheld, and the EPUB must be fetched by a later sync
    /// even though the manifest never changes again.
    @Test func syncDownRetriesManifestReferencedEPUBOnceItAppears() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        // Remote state by hand: a manifest listing an EPUB-bearing work, but no
        // EPUB file uploaded yet.
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let work = try insertWork(into: sourceContext, title: "Late EPUB", ao3WorkID: 9201)
        work.hasEPUB = true
        try sourceContext.save()
        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let syncDirectoryURL = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let worksDirectory = syncDirectoryURL
            .appendingPathComponent(FolderSyncService.worksSubdirectoryName)
        try FileManager.default.createDirectory(
            at: worksDirectory,
            withIntermediateDirectories: true
        )
        try contents.manifestData().write(
            to: syncDirectoryURL.appendingPathComponent(FolderSyncService.manifestFileName),
            options: .atomic
        )
        // The EPUB itself is still only an iCloud placeholder — present in the
        // listing, contents not yet downloaded.
        let placeholderURL = worksDirectory
            .appendingPathComponent(".\(work.id.uuidString).epub.icloud")
        try Data().write(to: placeholderURL)

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let first = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        defer { try? FileManager.default.removeItem(at: restored.fileURL) }
        #expect(first.didReadRemoteFile)
        #expect(restored.hasEPUB == false)

        // The EPUB materializes later, with no manifest change at all.
        let epub = try Data(contentsOf: EPUBTests.sampleEPUB)
        try epub.write(to: worksDirectory.appendingPathComponent("\(work.id.uuidString).epub"))
        try FileManager.default.removeItem(at: placeholderURL)

        let second = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(second.skippedUnchanged == false)
        #expect(second.didReadRemoteFile)
        #expect(restored.hasEPUB)
        #expect(FileManager.default.fileExists(atPath: restored.fileURL.path))

        // Once everything has arrived, the skip stamp finally engages.
        let third = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(third.skippedUnchanged)
    }

    /// A4 / M12: a regular sync folder whose EPUB asset is a symlink to a file
    /// outside the folder must not import that file's bytes.
    ///
    /// The symlink target is a *valid* EPUB (`EPUBTests.sampleEPUB`). A5-F3's
    /// restore-time validator would accept those bytes, so `hasEPUB == false`
    /// after `syncDown` can only come from `readRegularFileData`'s `lstat` /
    /// `S_IFLNK` reject — not from the EPUB validator discarding garbage.
    @Test func syncDownRejectsSymlinkedEPUBAsset() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let work = try insertWork(into: sourceContext, title: "Symlink Bait", ao3WorkID: 9301)
        work.hasEPUB = true
        try sourceContext.save()
        let contents = try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
        let syncDirectoryURL = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let worksDirectory = syncDirectoryURL
            .appendingPathComponent(FolderSyncService.worksSubdirectoryName)
        try FileManager.default.createDirectory(
            at: worksDirectory,
            withIntermediateDirectories: true
        )
        try contents.manifestData().write(
            to: syncDirectoryURL.appendingPathComponent(FolderSyncService.manifestFileName),
            options: .atomic
        )

        let secretDirectory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: secretDirectory) }
        let secretURL = secretDirectory.appendingPathComponent("secret.epub")
        let secretBytes = try Data(contentsOf: EPUBTests.sampleEPUB)
        try secretBytes.write(to: secretURL)
        // A5-F3 would accept these bytes if the symlink were followed.
        _ = try EPUBDocument.inspectPackage(ofEPUBAt: secretURL)
        let remoteEPUB = worksDirectory.appendingPathComponent("\(work.id.uuidString).epub")
        try FileManager.default.createSymbolicLink(at: remoteEPUB, withDestinationURL: secretURL)
        #expect(FolderSyncService.isSymbolicLink(at: remoteEPUB))
        #expect(throws: FolderSyncError.symlinkedAsset) {
            try FolderSyncService.readRegularFileData(from: remoteEPUB)
        }
        #expect(try Data(contentsOf: remoteEPUB) == secretBytes)

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        _ = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        let restored = try #require(try targetContext.fetch(FetchDescriptor<SavedWork>()).first)
        defer { try? FileManager.default.removeItem(at: restored.fileURL) }

        #expect(restored.hasEPUB == false)
        #expect(FileManager.default.fileExists(atPath: restored.fileURL.path) == false)
        if FileManager.default.fileExists(atPath: restored.fileURL.path) {
            let imported = try Data(contentsOf: restored.fileURL)
            #expect(imported != secretBytes)
        }
    }

    @Test func syncDownSkipsUnchangedRemotePackage() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let sourceDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: sourceDefaults) }
        try insertWork(into: sourceContext, title: "Skip Candidate", ao3WorkID: 6001)
        try FolderSyncService.connect(to: folder, defaults: sourceDefaults)
        _ = try await FolderSyncService.syncUp(in: sourceContext, defaults: sourceDefaults)

        // The writing device must not fully re-restore its own just-written file.
        let ownDown = try await FolderSyncService.syncDown(in: sourceContext, defaults: sourceDefaults)
        #expect(ownDown.skippedUnchanged)
        #expect(ownDown.didReadRemoteFile == false)

        let targetContainer = try container()
        let targetContext = targetContainer.mainContext
        let targetDefaults = try testDefaults()
        defer { FolderSyncService.disconnect(defaults: targetDefaults) }
        try FolderSyncService.connect(to: folder, defaults: targetDefaults)

        let first = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(first.didReadRemoteFile)
        #expect(first.skippedUnchanged == false)
        #expect(first.restoredWorks == 1)

        let second = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(second.skippedUnchanged)
        #expect(second.didReadRemoteFile == false)
        #expect(second.restoredWorks == 0)
        #expect(second.foldedConflicts == 0)

        // A genuine remote change makes the next sync-down restore again. The explicit
        // modification-date bump guards against filesystem timestamp granularity.
        try insertWork(into: sourceContext, title: "Second Work", ao3WorkID: 6002)
        _ = try await FolderSyncService.syncUp(in: sourceContext, defaults: sourceDefaults)
        let manifestURL = folder
            .appendingPathComponent(FolderSyncService.syncDirectoryName)
            .appendingPathComponent(FolderSyncService.manifestFileName)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(10)],
            ofItemAtPath: manifestURL.path
        )

        let third = try await FolderSyncService.syncDown(in: targetContext, defaults: targetDefaults)
        #expect(third.skippedUnchanged == false)
        #expect(third.didReadRemoteFile)
        let targetWorks = try targetContext.fetch(FetchDescriptor<SavedWork>())
        #expect(Set(targetWorks.compactMap(\.ao3WorkID)) == [6001, 6002])
    }

    private func container() throws -> ModelContainer {
        let schema = Schema([
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, SyncTombstone.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [configuration])
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func testDefaults() throws -> UserDefaults {
        let name = "FolderSyncTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func validFontData(excluding excludedData: Data? = nil) throws -> (Data, String) {
        let names = CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? []
        for name in names {
            let descriptor = CTFontDescriptorCreateWithNameAndSize(name as CFString, 12)
            guard let url = CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute) as? URL,
                  ["ttf", "otf"].contains(url.pathExtension.lowercased()),
                  let data = try? Data(contentsOf: url),
                  data.count <= KudosBackupContents.maxFontEntryBytes,
                  data != excludedData
            else { continue }
            return (data, url.pathExtension.lowercased())
        }
        throw KudosBackupError.invalidPackage
    }

    private func fontManifest(
        fileName: String, readerFontID: String, dateAdded: Date? = nil
    ) throws -> KudosBackupManifest {
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let font = CustomFont(name: "Remote", fileName: fileName)
        if let dateAdded { font.dateAdded = dateAdded }
        sourceContext.insert(font)
        try sourceContext.save()
        let defaults = try testDefaults()
        defaults.set(readerFontID, forKey: "readerFontID")
        return try KudosBackupService.makeContents(
            works: [],
            bookmarks: [],
            fonts: [font],
            readingQueues: [],
            defaults: defaults
        ).manifest
    }

    private func writeRemoteFont(
        manifest: KudosBackupManifest,
        fileName: String,
        data: Data,
        to folder: URL
    ) throws {
        try writeRemoteFonts(manifest: manifest, fontFiles: [fileName: data], to: folder)
    }

    private func writeRemoteFonts(
        manifest: KudosBackupManifest,
        fontFiles: [String: Data],
        to folder: URL
    ) throws {
        let syncDirectory = folder.appendingPathComponent(FolderSyncService.syncDirectoryName)
        let fontsDirectory = syncDirectory.appendingPathComponent(
            FolderSyncService.fontsSubdirectoryName,
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
        try KudosBackupContents(manifest: manifest).manifestData().write(
            to: syncDirectory.appendingPathComponent(FolderSyncService.manifestFileName),
            options: .atomic
        )
        for (fileName, data) in fontFiles {
            try data.write(to: fontsDirectory.appendingPathComponent(fileName), options: .atomic)
        }
    }

    @discardableResult
    private func insertWork(
        into context: ModelContext,
        title: String,
        ao3WorkID: Int
    ) throws -> SavedWork {
        let work = SavedWork(
            title: title,
            author: "Writer",
            sourceURL: "https://archiveofourown.org/works/\(ao3WorkID)"
        )
        work.ao3WorkID = ao3WorkID
        work.markModified(Date(timeIntervalSince1970: TimeInterval(ao3WorkID)))
        context.insert(work)
        try context.save()
        return work
    }

    private func insertLibraryFixture(into context: ModelContext) throws -> (
        workID: UUID,
        queueID: UUID,
        collectionID: UUID
    ) {
        let work = try insertWork(into: context, title: "Synced Fixture", ao3WorkID: 4001)
        let queue = ReadingQueue(
            name: "Weekend Reads",
            dateCreated: Date(timeIntervalSince1970: 100),
            dateUpdated: Date(timeIntervalSince1970: 100)
        )
        let membership = ReadingQueueMembership(
            queue: queue,
            work: work,
            queuedAt: Date(timeIntervalSince1970: 101),
            sortOrderInQueue: 0
        )
        let collection = WorkCollection(name: "Comfort Shelf")
        collection.works.append(work)
        work.collections.append(collection)
        context.insert(queue)
        context.insert(membership)
        context.insert(collection)
        queue.memberships.append(membership)
        work.queueMemberships.append(membership)
        try context.save()
        return (work.id, queue.id, collection.id)
    }

    private func backupContents(title: String, ao3WorkID: Int) throws -> KudosBackupContents {
        let sourceContainer = try container()
        let sourceContext = sourceContainer.mainContext
        let work = try insertWork(into: sourceContext, title: title, ao3WorkID: ao3WorkID)
        return try KudosBackupService.makeContents(
            works: [work],
            bookmarks: [],
            fonts: [],
            readingQueues: [],
            defaults: try testDefaults()
        )
    }
}
}
