import Darwin
import Foundation
import OSLog
import SwiftData

extension Notification.Name {
    /// Posted by SettingsView when a UserDefaults value included in the backup/sync
    /// manifest (reader/privacy preferences) changes, so ContentView's folder-sync
    /// lifecycle — which only observes SwiftData @Query state directly — knows to mark
    /// the sync folder dirty too.
    nonisolated static let kudosSyncRelevantSettingChanged = Notification.Name("kudosSyncRelevantSettingChanged")
}

/// A reader's change to data that travels in the snapshot but lives outside SwiftData and
/// UserDefaults (drafts, pronunciations, mail choices, subscription scans), so Folder Sync uploads
/// it (T-541, fifth review). Never posted by a restore's own writes: two devices would ping-pong.
nonisolated enum LocalSnapshotChange {
    static func post() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .kudosSyncRelevantSettingChanged, object: nil)
        }
    }
}

struct FolderSyncSnapshot: Equatable {
    var isConnected: Bool
    var folderDisplayName: String
    var folderPath: String
    var lastSyncAt: Date?
    var lastError: String
    var isDirty: Bool
    var autoSyncEnabled: Bool
}

struct FolderSyncResult: Equatable {
    var didReadRemoteFile = false
    var didWriteRemoteFile = false
    var missingRemoteFile = false
    var skippedUnchanged = false
    var foldedConflicts = 0
    var restoredWorks = 0
    var suppressedQueues = 0
    var revivedQueues = 0
    var ambiguousQueueConflicts = 0
    var failedOriginalIDs: Set<UUID> = []
    var pendingOriginalIDs: Set<UUID> = []
    var omittedOriginalTitles: [String] = []
    /// Fonts in the folder that could not be installed here, and fonts here that were left
    /// out of the folder, by name (`KudosBackupFonts`).
    var leftOutFonts: [String] = []
    var omittedFontNames: [String] = []

    var unavailableOriginalIDs: Set<UUID> { pendingOriginalIDs.union(failedOriginalIDs) }
    var hasPendingOriginals: Bool { !failedOriginalIDs.isEmpty || !pendingOriginalIDs.isEmpty }

    mutating func absorb(_ summary: KudosBackupRestoreSummary) {
        restoredWorks += summary.works
        suppressedQueues += summary.suppressedQueues
        revivedQueues += summary.revivedQueues
        ambiguousQueueConflicts += summary.ambiguousQueueConflicts
        failedOriginalIDs.formUnion(summary.failedOriginalIDs)
        addLeftOutFonts(summary.leftOutFonts)
    }

    /// The legacy package, the folder and its conflict versions can all carry the same font.
    private mutating func addLeftOutFonts(_ names: [String]) {
        leftOutFonts += names.filter { !leftOutFonts.contains($0) }
    }

    /// Folds another result's counts into this one — used when a sub-step (e.g. resolving
    /// File-Provider conflict versions, or the legacy-package migration fold) already
    /// accumulated its own `FolderSyncResult` and the caller needs those counts reflected
    /// in its own total rather than discarded. The read/write flags merge as ORs; the
    /// outer-level flags (`missingRemoteFile`, `skippedUnchanged`) stay the caller's.
    mutating func absorb(_ other: FolderSyncResult) {
        restoredWorks += other.restoredWorks
        suppressedQueues += other.suppressedQueues
        revivedQueues += other.revivedQueues
        ambiguousQueueConflicts += other.ambiguousQueueConflicts
        failedOriginalIDs.formUnion(other.failedOriginalIDs)
        pendingOriginalIDs.formUnion(other.pendingOriginalIDs)
        omittedOriginalTitles += other.omittedOriginalTitles
        addLeftOutFonts(other.leftOutFonts)
        omittedFontNames += other.omittedFontNames
        foldedConflicts += other.foldedConflicts
        didReadRemoteFile = didReadRemoteFile || other.didReadRemoteFile
        didWriteRemoteFile = didWriteRemoteFile || other.didWriteRemoteFile
    }
}

enum FolderSyncError: LocalizedError, Equatable {
    case notConnected
    case couldNotAccessFolder
    case operationInProgress(String)
    case unreadableSyncFile
    /// A sync-folder asset (or the manifest) is a symlink. `Data(contentsOf:)`
    /// would follow it out of the folder (M12).
    case symlinkedAsset

    var errorDescription: String? {
        switch self {
        case .notConnected:
            "Choose a Library Sync Folder first."
        case .couldNotAccessFolder:
            "Kudos couldn't access the selected sync folder. Choose it again in Settings."
        case let .operationInProgress(operation):
            "Kudos is already running \(operation). Try again when it finishes."
        case .unreadableSyncFile:
            "Kudos couldn't read the Library Sync Folder backup file."
        case .symlinkedAsset:
            "A Library Sync Folder file was a symlink and was not read."
        }
    }
}

@MainActor
enum FolderSyncService {
    /// The live sync payload: a plain directory of per-record files, so iCloud
    /// Drive uploads/downloads only what actually changed instead of the whole
    /// library. `manifest.json` is the commit point — assets are written before
    /// it, so a manifest always describes files that already exist.
    nonisolated static let syncDirectoryName = "KudosLibrary"
    nonisolated static let manifestFileName = "manifest.json"
    /// Android's copy of the manifest it last replaced. iOS writes none.
    nonisolated static let manifestBackupFileName = "manifest.json.bak"
    nonisolated static let worksSubdirectoryName = "Works"
    nonisolated static let fontsSubdirectoryName = "Fonts"
    /// The documents converted works were made from. A sync folder is a backup,
    /// so it carries the same insurance a `.kudosbackup` does.
    nonisolated static let originalsSubdirectoryName = "Originals"

    /// The pre-2026 payload: the whole library as one `.kudosbackup` directory
    /// package. Strictly read-only now — folded into local state during
    /// sync-down (so not-yet-updated devices' changes still arrive) but never
    /// written or deleted, which makes the migration idempotent and immune to
    /// interruption.
    nonisolated static let legacySyncFileName = "KudosLibrary.kudosbackup"

    /// `lstat` (does not follow) — true when the path itself is an `S_IFLNK`
    /// node. Used to refuse folder-sync asset reads that would otherwise
    /// `Data(contentsOf:)` a file outside the sync folder (M12).
    nonisolated static func isSymbolicLink(at url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { pointer in
            guard let pointer else { return false }
            var info = stat()
            guard lstat(pointer, &info) == 0 else { return false }
            return (info.st_mode & S_IFMT) == S_IFLNK
        }
    }

    /// The file's date as it is now. A `URL` keeps the values it has read for a while, so the date
    /// read after a write could be the one from before it. The device then took its own manifest
    /// for another's at the next sync, and read back in what the reader had removed meanwhile.
    nonisolated static func modificationDateNow(of url: URL) -> Date? {
        var url = url
        url.removeAllCachedResourceValues()
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Reads file bytes only when `url` is not a symlink. Internal so the
    /// regression test can invert the original `Data(contentsOf:)` follow.
    nonisolated static func readRegularFileData(from url: URL) throws -> Data {
        guard !isSymbolicLink(at: url) else { throw FolderSyncError.symlinkedAsset }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static let bookmarkDataKey = "folderSyncBookmarkData"
    private static let folderDisplayNameKey = "folderSyncFolderDisplayName"
    private static let folderPathKey = "folderSyncFolderPath"
    private static let lastSyncAtKey = "folderSyncLastSyncAt"
    private static let lastErrorKey = "folderSyncLastError"
    private static let originalExportWarningKey = "folderSyncOriginalExportWarning"
    /// Kept until the folder is read again: a sync that skips an unchanged folder says nothing new.
    private static let fontRestoreWarningKey = "folderSyncFontRestoreWarning"
    private static let dirtyFlagKey = "hasPendingFolderSyncChanges"
    private static let autoSyncEnabledKey = "folderSyncAutoSyncEnabled"
    // Re-read once after upgrading from a build that skipped corrected originals.
    private static let lastRestoredRemoteStampKey = "folderSyncLastRestoredRemoteStampWithOriginalVersions"
    private static let lastRestoredLegacyStampKey = "folderSyncLastRestoredLegacyStampWithOriginalVersions"
    /// The legacy package's date when a build from before the plain-directory layout last wrote
    /// or read it, and the plain directory manifest's date when a build from Jul 23 to Nov 28 last
    /// did. Never written now: it says whose settings that file holds.
    private static let oldBuildStampKey = "folderSyncLastRestoredRemoteStamp"
    /// Where builds from Jul 23 to Nov 28 kept the legacy package's date when they last read it.
    /// They kept the plain directory's date under `oldBuildStampKey`. Never written now either.
    private static let oldBuildLegacyStampKey = "folderSyncLastRestoredLegacyStamp"
    /// Set when a sync-down couldn't fetch every asset the remote manifest
    /// references (typically not-yet-uploaded iCloud files). This forces the
    /// next sync-down to retry even when the manifest stamp still matches.
    private static let pendingRemoteAssetsKey = "folderSyncPendingRemoteAssets"
    /// Font records read from conflict copies of the manifest, which are removed once merged.
    /// Kept until a sync-up has written them on: the app also syncs down alone. One whose file
    /// has not reached the folder yet waits for it (`SyncDirectoryWrite.waitingConflictFonts`).
    private static let conflictFontRecordsKey = "folderSyncConflictFontRecords"
    /// How many sync-ups each waiting conflict font record, by file name in lower case, has found
    /// no file for. One is dropped at the `maxConflictFontWaits`th: a file that never comes must
    /// not keep its record here for good. The device that has the font lists it itself.
    private static let conflictFontWaitsKey = "folderSyncConflictFontWaits"
    nonisolated static let maxConflictFontWaits = 10
    /// Every custom font file name this device has had installed while the folder was connected,
    /// in lower case, with the date that font was added. One it lists no longer is a font the
    /// reader removed here, until a sync-down reads another font of that name, of another date.
    private static let fontsInstalledHereKey = "folderSyncFontsInstalledHere"

    static func snapshot(defaults: UserDefaults = .standard) -> FolderSyncSnapshot {
        let bookmarkData = defaults.data(forKey: bookmarkDataKey)
        return FolderSyncSnapshot(
            isConnected: bookmarkData?.isEmpty == false,
            folderDisplayName: defaults.string(forKey: folderDisplayNameKey) ?? "",
            folderPath: defaults.string(forKey: folderPathKey) ?? "",
            lastSyncAt: defaults.object(forKey: lastSyncAtKey) as? Date,
            lastError: [lastErrorKey, originalExportWarningKey, fontRestoreWarningKey]
                .compactMap { defaults.string(forKey: $0) }
                .filter { !$0.isEmpty }.joined(separator: "\n\n"),
            isDirty: defaults.bool(forKey: dirtyFlagKey),
            // Defaults to on: once a folder is connected, automatic sync is the
            // expected experience unless the user explicitly turns it off.
            autoSyncEnabled: defaults.object(forKey: autoSyncEnabledKey) == nil
                ? true
                : defaults.bool(forKey: autoSyncEnabledKey)
        )
    }

    /// Test seam invoked after `performSyncUp` clears the dirty flag and captures
    /// the local snapshot, before it reads the manifest's date and the detached
    /// write commits it: where another device's write lands after the sync-down.
    static var beforeSyncUpWriteForTesting: (@MainActor () -> Void)?

    /// Marks local state as having changes not yet written to the sync folder.
    /// Durable (UserDefaults-backed) so a change survives a force-quit before the
    /// debounced sync-up fires — the next launch/foreground/background trigger will
    /// still attempt to catch it up instead of silently losing it.
    static func markDirty(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: dirtyFlagKey)
    }

    static func setAutoSyncEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: autoSyncEnabledKey)
    }

    static func connect(to folderURL: URL, defaults: UserDefaults = .standard) throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
        let bookmark = try bookmarkData(for: folderURL)
        defaults.set(bookmark, forKey: bookmarkDataKey)
        defaults.set(folderURL.lastPathComponent, forKey: folderDisplayNameKey)
        defaults.set(folderURL.path, forKey: folderPathKey)
        defaults.set("", forKey: lastErrorKey)
        defaults.removeObject(forKey: originalExportWarningKey)
        defaults.removeObject(forKey: fontRestoreWarningKey)
        // Connecting a folder *is* configuring one, so record it here rather
        // than at the call sites. Settings and onboarding both connect, but
        // only onboarding used to record it, which left the welcome cover
        // reappearing on every launch for anyone who chose their folder in
        // Settings. Keeping it at the single point every caller routes through
        // is what stops a third caller reintroducing that.
        FolderSyncOnboardingState.recordConfigured(defaults: defaults)
    }

    static func disconnect(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: bookmarkDataKey)
        defaults.removeObject(forKey: folderDisplayNameKey)
        defaults.removeObject(forKey: folderPathKey)
        defaults.removeObject(forKey: lastSyncAtKey)
        defaults.removeObject(forKey: lastErrorKey)
        defaults.removeObject(forKey: originalExportWarningKey)
        defaults.removeObject(forKey: fontRestoreWarningKey)
        defaults.removeObject(forKey: dirtyFlagKey)
        defaults.removeObject(forKey: lastRestoredRemoteStampKey)
        defaults.removeObject(forKey: lastRestoredLegacyStampKey)
        defaults.removeObject(forKey: oldBuildStampKey)
        defaults.removeObject(forKey: oldBuildLegacyStampKey)
        defaults.removeObject(forKey: pendingRemoteAssetsKey)
        defaults.removeObject(forKey: conflictFontRecordsKey)
        defaults.removeObject(forKey: conflictFontWaitsKey)
        defaults.removeObject(forKey: fontsInstalledHereKey)
    }

    /// Earlier test builds kept the names alone; those read as added at the earliest date.
    private static func fontsInstalledHereDates(defaults: UserDefaults) -> [String: Date] {
        if let dates = defaults.dictionary(forKey: fontsInstalledHereKey) as? [String: Date] { return dates }
        let names = defaults.stringArray(forKey: fontsInstalledHereKey) ?? []
        return Dictionary(names.map { ($0, Date.distantPast) }, uniquingKeysWith: { first, _ in first })
    }

    private static func fontsInstalledHere(defaults: UserDefaults) -> Set<String> {
        Set(fontsInstalledHereDates(defaults: defaults).keys)
    }

    /// Notes the fonts installed here now. `readRecords` are the font records a sync-down has just
    /// read: one added over a second before or after the font this device had under that file name
    /// is another font, put there by another device, and not one the reader removed here. Its
    /// name is forgotten unless that font is installed now, so the folder's copy is not pruned.
    private static func noteFontsInstalledHere(
        _ installed: [(fileName: String, dateAdded: Date)],
        readRecords: [KudosBackupFont] = [],
        defaults: UserDefaults
    ) {
        let known = fontsInstalledHereDates(defaults: defaults)
        var all = known
        for record in readRecords {
            let name = record.fileName.lowercased()
            if let had = all[name], abs(record.dateAdded.timeIntervalSince(had)) > 1 { all[name] = nil }
        }
        for font in installed { all[font.fileName.lowercased()] = font.dateAdded }
        guard all != known else { return }
        defaults.set(all, forKey: fontsInstalledHereKey)
    }

    private static func conflictFontRecords(defaults: UserDefaults) -> [KudosBackupFont] {
        defaults.data(forKey: conflictFontRecordsKey)
            .flatMap { try? JSONDecoder().decode([KudosBackupFont].self, from: $0) } ?? []
    }

    /// Keeps the conflict font records still waiting for their file, and counts the sync-up. One
    /// that has waited `maxConflictFontWaits` sync-ups is dropped.
    private static func keepWaitingConflictFonts(_ fonts: [KudosBackupFont], defaults: UserDefaults) {
        let waits = defaults.dictionary(forKey: conflictFontWaitsKey) as? [String: Int] ?? [:]
        var counts: [String: Int] = [:]
        for font in fonts {
            let name = font.fileName.lowercased()
            counts[name] = (waits[name] ?? 0) + 1
        }
        counts = counts.filter { $0.value < maxConflictFontWaits }
        let waiting = fonts.filter { counts[$0.fileName.lowercased()] != nil }
        if waiting.isEmpty {
            defaults.removeObject(forKey: conflictFontRecordsKey)
            defaults.removeObject(forKey: conflictFontWaitsKey)
        } else {
            defaults.set(try? JSONEncoder().encode(waiting), forKey: conflictFontRecordsKey)
            defaults.set(counts, forKey: conflictFontWaitsKey)
        }
    }

    @discardableResult
    static func syncNow(
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) async throws -> FolderSyncResult {
        try await runGuarded(defaults: defaults) {
            let (download, originalRetryRecords) = try await performSyncDown(in: context, defaults: defaults)
            let upload = try await performSyncUp(
                in: context,
                excludingOriginalIDs: download.unavailableOriginalIDs,
                originalRetryRecords: originalRetryRecords,
                defaults: defaults
            )
            var result = download
            result.absorb(upload)
            recordSuccess(result, defaults: defaults)
            return result
        }
    }

    @discardableResult
    static func syncDown(
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) async throws -> FolderSyncResult {
        guard snapshot(defaults: defaults).isConnected else { return FolderSyncResult() }
        return try await runGuarded(defaults: defaults) {
            let (result, _) = try await performSyncDown(in: context, defaults: defaults)
            recordSuccess(result, defaults: defaults)
            return result
        }
    }

    @discardableResult
    static func syncUp(
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) async throws -> FolderSyncResult {
        guard snapshot(defaults: defaults).isConnected else { return FolderSyncResult() }
        // The automatic uploader calls this alone, seven seconds after a local
        // change. Writing without reading first published a manifest that did
        // not list what another device had added since. This device then
        // stamped its own write, skipped the next read, and on the sync after
        // that pruned the other device's EPUB by a manifest that never knew of
        // it. Android's sync reads before it writes on every run, too.
        return try await syncNow(in: context, defaults: defaults)
    }

    @discardableResult
    static func foldConflictContents(
        _ conflictContents: [KudosBackupContents],
        into context: ModelContext,
        defaults: UserDefaults = .standard
    ) throws -> FolderSyncResult {
        var result = FolderSyncResult()
        for contents in conflictContents {
            let summary = try KudosBackupService.restore(contents, into: context, defaults: defaults, fromSync: true)
            result.absorb(summary)
            result.foldedConflicts += 1
            let fonts = contents.manifest.fonts
            if !fonts.isEmpty {
                let known = conflictFontRecords(defaults: defaults)
                defaults.set(
                    try JSONEncoder().encode(known + fonts.filter { !known.contains($0) }),
                    forKey: conflictFontRecordsKey
                )
            }
        }
        return result
    }

    private static func runGuarded(
        defaults: UserDefaults,
        operation: @MainActor () async throws -> FolderSyncResult
    ) async throws -> FolderSyncResult {
        do {
            guard PersistenceOperationGate.begin(.folderSync) else {
                throw FolderSyncError.operationInProgress(
                    PersistenceOperationGate.active?.title ?? "another persistence operation"
                )
            }
            defer { PersistenceOperationGate.end(.folderSync) }
            return try await operation()
        } catch {
            // Record even a gate-rejection, not just "real" failures — otherwise a sync
            // that silently loses a contention race leaves no trace anywhere the user
            // or a developer could see, unlike every other failure mode.
            recordError(error, defaults: defaults)
            throw error
        }
    }

    private static func performSyncDown(
        in context: ModelContext,
        defaults: UserDefaults
    ) async throws -> (FolderSyncResult, [KudosBackupWork]) {
        var result = FolderSyncResult()
        var originalRetryRecords: [KudosBackupWork] = []
        var readFontRecords: [KudosBackupFont] = []
        let folderURL = try resolveFolder(defaults: defaults)
        try await withFolderAccess(folderURL) {
            result.absorb(await foldLegacyPackageIfPresent(
                in: folderURL,
                into: context,
                defaults: defaults
            ))

            let syncDirectoryURL = folderURL.appendingPathComponent(
                syncDirectoryName,
                isDirectory: true
            )
            let manifestURL = syncDirectoryURL.appendingPathComponent(manifestFileName)
            requestDownloadIfNeeded(manifestURL)
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                // A legacy-only folder isn't "missing" — its fold above already
                // carried the data; the next sync-up creates the new layout.
                let legacyURL = folderURL.appendingPathComponent(legacySyncFileName)
                if !FileManager.default.fileExists(atPath: legacyURL.path) {
                    result.missingRemoteFile = true
                }
                return
            }
            // Skip the restore when the manifest hasn't changed since the last
            // successful sync-down or this device's own write. Never skip while
            // asset fetches are still outstanding or unresolved conflict
            // versions exist — both can need work without the manifest's
            // modification date moving.
            var remoteStamp = try? await Task.detached {
                try coordinatedContentModificationDate(of: manifestURL)
            }.value
            if let storedStamp = defaults.object(forKey: lastRestoredRemoteStampKey) as? Date,
               let remoteStamp,
               remoteStamp == storedStamp,
               !defaults.bool(forKey: pendingRemoteAssetsKey),
               NSFileVersion.unresolvedConflictVersionsOfItem(at: manifestURL)?.isEmpty ?? true {
                result.skippedUnchanged = true
                return
            }
            // A manifest that was cut short gives this device no view of what
            // the folder lists. With the stamp withheld, the sync-up that
            // follows writes a whole manifest and prunes nothing; stopping here
            // instead would leave the folder unable to sync for good.
            let read = try await Task.detached {
                try coordinatedReadManifestOrBackup(in: syncDirectoryURL)
            }.value
            if read?.isLive != true {
                remoteStamp = nil
                defaults.removeObject(forKey: lastRestoredRemoteStampKey)
            }
            guard let manifest = read?.manifest else { return }
            // Still the date a build from Jul 23 to Nov 28 kept for it: this device wrote or
            // already read this manifest, and settings chosen here since have no stamp to beat
            // its values with. Its library content is read all the same; its settings are not.
            let isAlreadyKnown = remoteStamp != nil
                && remoteStamp == defaults.object(forKey: oldBuildStampKey) as? Date
            readFontRecords = manifest.fonts
            // Fetch only assets that are missing or changed relative to local
            // state — unchanged EPUBs never leave disk, unlike the old
            // whole-package read that materialized every blob in memory.
            // Built here rather than inside the detached read: these come from
            // SwiftData, which is the main actor's.
            let localDigests = Dictionary(
                ((try? context.fetch(FetchDescriptor<SavedWork>())) ?? [])
                    .map { ($0.id, $0.epubDigest) },
                uniquingKeysWith: { first, _ in first }
            )
            var assets = await Task.detached {
                readChangedRemoteAssets(
                    in: syncDirectoryURL, manifest: manifest, localDigests: localDigests
                )
            }.value
            result.didReadRemoteFile = true
            let missingMainAssets = assets.missingAssetCount
            result.pendingOriginalIDs.formUnion(assets.pendingOriginalIDs)
            result.absorb(try KudosBackupService.restore(
                KudosBackupContents(
                    manifest: manifest, epubFiles: assets.epubFiles,
                    fontFiles: assets.fontFiles, unusableFontFiles: assets.unusableFontFiles,
                    originalFiles: assets.originalFiles
                ),
                into: context, defaults: defaults, fromSync: true, keepsLocalSettings: isAlreadyKnown
            ))
            assets.epubFiles.removeAll(keepingCapacity: false)
            assets.fontFiles.removeAll(keepingCapacity: false)
            assets.originalFiles.removeAll(keepingCapacity: false)

            let conflictFold = try await foldConflictVersions(
                at: manifestURL,
                into: context,
                defaults: defaults,
                read: { url in
                    let conflictManifest = try coordinatedReadManifest(from: url)
                    let assets = readChangedRemoteAssets(
                        in: syncDirectoryURL,
                        manifest: conflictManifest,
                        localDigests: localDigests
                    )
                    return ConflictVersionRead(
                        contents: KudosBackupContents(
                            manifest: conflictManifest,
                            epubFiles: assets.epubFiles,
                            fontFiles: assets.fontFiles,
                            unusableFontFiles: assets.unusableFontFiles,
                            originalFiles: assets.originalFiles
                        ),
                        missingAssetCount: assets.missingAssetCount,
                        pendingOriginalIDs: assets.pendingOriginalIDs
                    )
                }
            )
            result.absorb(conflictFold.result)
            let missingAssetCount = missingMainAssets + conflictFold.missingAssetCount
            let unavailable = result.unavailableOriginalIDs
            originalRetryRecords = manifest.works.filter { unavailable.contains($0.id) }
            defaults.set(missingAssetCount > 0 || !unavailable.isEmpty, forKey: pendingRemoteAssetsKey)
            // A pending original still needs retry, but the read manifest can
            // safely guide pruning once the original's work ID is carried forward.
            if missingAssetCount == 0, let remoteStamp {
                defaults.set(remoteStamp, forKey: lastRestoredRemoteStampKey)
            } else {
                defaults.removeObject(forKey: lastRestoredRemoteStampKey)
            }
        }
        // A font this restored can be removed before the next sync-up looks.
        noteFontsInstalledHere(
            ((try? context.fetch(FetchDescriptor<CustomFont>())) ?? [])
                .map { (fileName: $0.fileName, dateAdded: $0.dateAdded) },
            readRecords: readFontRecords + conflictFontRecords(defaults: defaults),
            defaults: defaults
        )
        return (result, originalRetryRecords)
    }

    private static func performSyncUp(
        in context: ModelContext,
        excludingOriginalIDs: Set<UUID>,
        originalRetryRecords: [KudosBackupWork],
        defaults: UserDefaults
    ) async throws -> FolderSyncResult {
        var result = FolderSyncResult()
        let folderURL = try resolveFolder(defaults: defaults)
        // Clear BEFORE capturing the snapshot so any edit (e.g. a cover shuffle)
        // arriving while the upload is in flight re-arms the flag rather than being wiped
        // when `syncNow` finishes. Restore it if the upload throws.
        let hadPendingChanges = defaults.bool(forKey: dirtyFlagKey)
        defaults.set(false, forKey: dirtyFlagKey)
        do {
            let contents = try makeLocalContents(
                in: context, excludingOriginalIDs: excludingOriginalIDs,
                originalRetryRecords: originalRetryRecords, defaults: defaults
            )
            try await withFolderAccess(folderURL) {
                let syncDirectoryURL = folderURL.appendingPathComponent(
                    syncDirectoryName,
                    isDirectory: true
                )
                let manifestURL = syncDirectoryURL.appendingPathComponent(manifestFileName)
                beforeSyncUpWriteForTesting?()
                // Orphan pruning is only safe when this device's view of the folder
                // is current.
                //
                // The automatic path (`FolderSyncObserver.scheduleFolderSyncUp`)
                // calls `syncUp` ALONE, seven seconds after any local change — no
                // sync-down first. So a device that never learned about another
                // device's new work published a manifest without it, and the prune
                // below deleted that work's remote EPUB: the local copy survived,
                // the backup copy did not. Pruning by manifest membership is right,
                // but only when the manifest being published is informed.
                //
                // "Current" means the remote manifest has not moved since the last
                // one this device restored or wrote. A missing manifest is the
                // first write and has nothing to lose. When the view is stale the
                // prune is skipped and stale files simply remain — a later sync
                // from an informed device clears them, and leftover bytes are not
                // a data loss.
                let storedStamp = defaults.object(forKey: lastRestoredRemoteStampKey) as? Date
                let remoteStampBeforeWrite = modificationDateNow(of: manifestURL)
                // Only a folder with nothing in it is a first write. One that holds
                // files and no manifest is not: older Android builds rename the
                // manifest away for a moment while they replace it, a manifest that
                // iCloud has not downloaded is not at its path, and an interrupted
                // first sync leaves its files without one. Read as a first write, as
                // it was, this device pruned every file its own library did not
                // list. It writes its manifest and prunes nothing; refusing to write
                // would leave such a folder unable to sync for good. A manifest
                // whose date cannot be read is not known to be the one last read.
                let viewIsCurrent = FileManager.default.fileExists(atPath: manifestURL.path)
                    ? remoteStampBeforeWrite != nil && remoteStampBeforeWrite == storedStamp
                    : syncDirectoryHoldsNothing(syncDirectoryURL)

                let conflictFonts = conflictFontRecords(defaults: defaults)
                let installedHere = fontsInstalledHere(defaults: defaults)
                noteFontsInstalledHere(
                    contents.manifest.fonts.map { (fileName: $0.fileName, dateAdded: $0.dateAdded) },
                    defaults: defaults
                )
                let write = try await Task.detached {
                    try coordinatedWriteSyncDirectory(
                        contents,
                        to: syncDirectoryURL,
                        conflictFonts: conflictFonts,
                        fontsInstalledHere: installedHere,
                        pruneOrphans: viewIsCurrent
                    )
                }.value
                let writeOmissions = write.omittedOriginals
                keepWaitingConflictFonts(write.waitingConflictFonts, defaults: defaults)
                result.didWriteRemoteFile = true
                result.omittedOriginalTitles = (contents.omittedOriginalTitles + writeOmissions).sorted()
                // Not dirty for a font: a later sync cannot carry it either.
                result.omittedFontNames = contents.omittedFontNames
                if !result.omittedOriginalTitles.isEmpty { markDirty(defaults: defaults) }
                // Stamp our own manifest write so the next sync-down can skip it
                // once all asset fetches finish.
                if writeOmissions.isEmpty, !write.carriesFontsNotInstalledHere,
                   !defaults.bool(forKey: pendingRemoteAssetsKey),
                   let stamp = modificationDateNow(of: manifestURL) {
                    defaults.set(stamp, forKey: lastRestoredRemoteStampKey)
                } else if !writeOmissions.isEmpty || write.carriesFontsNotInstalledHere {
                    defaults.removeObject(forKey: lastRestoredRemoteStampKey)
                }
            }
            return result
        } catch {
            if hadPendingChanges { defaults.set(true, forKey: dirtyFlagKey) }
            throw error
        }
    }

    private static func makeLocalContents(
        in context: ModelContext,
        excludingOriginalIDs: Set<UUID>,
        originalRetryRecords: [KudosBackupWork],
        defaults: UserDefaults
    ) throws -> KudosBackupContents {
        let works = try context.fetch(FetchDescriptor<SavedWork>())
        var heldBackIDs = excludingOriginalIDs
        var retainedRecords: [KudosBackupWork] = []
        if !originalRetryRecords.isEmpty {
            let localIDs = Set(works.map(\.id))
            let identity = WorkIdentityIndex(works)
            // A merged work can have a different local UUID. Keep the shared
            // UUID listed until its original can be restored and uploaded under
            // the local UUID. The next download finds originals via the manifest.
            for archived in originalRetryRecords where !localIDs.contains(archived.id) {
                guard let local = identity.existingWork(
                    ao3WorkID: archived.ao3WorkID, sourceURL: archived.sourceURL, recordID: archived.id
                ) else { continue }
                heldBackIDs.insert(local.id)
                retainedRecords.append(archived)
            }
        }
        return try KudosBackupService.makeContents(
            works: works,
            bookmarks: context.fetch(FetchDescriptor<Bookmark>()),
            fonts: context.fetch(FetchDescriptor<CustomFont>()),
            collections: context.fetch(FetchDescriptor<WorkCollection>()),
            readingQueues: context.fetch(FetchDescriptor<ReadingQueue>()),
            annotations: context.fetch(FetchDescriptor<ReadingAnnotation>()),
            savedSearches: context.fetch(FetchDescriptor<SavedSearch>()),
            readingSessions: (try? context.fetch(FetchDescriptor<ReadingSession>())) ?? [],
            readingFavorites: (try? context.fetch(FetchDescriptor<ReadingFavorite>())) ?? [],
            fandomReadWatermarks: (try? context.fetch(FetchDescriptor<FandomReadWatermark>())) ?? [],
            followedTags: (try? context.fetch(FetchDescriptor<FollowedTag>())) ?? [],
            tagAliases: (try? context.fetch(FetchDescriptor<TagAlias>())) ?? [],
            chapterUpdateEvents: InsightsEventStore.snapshot(ChapterUpdateEvent.self, in: context),
            ownAO3ActionEvents: InsightsEventStore.snapshot(OwnAO3ActionEvent.self, in: context),
            tombstones: context.fetch(FetchDescriptor<SyncTombstone>()),
            excludingOriginalIDs: heldBackIDs,
            additionalWorkRecords: retainedRecords,
            defaults: defaults
        )
    }

    /// Reads the pre-archive `KudosLibrary.kudosbackup` directory package, if
    /// one exists, and folds it into local state. The package is strictly
    /// read-only: not-yet-updated devices keep writing it and their changes
    /// keep flowing in here, while updated devices only ever write the new
    /// directory layout — so an interrupted or repeated migration can never
    /// corrupt or destroy the old data. Failures are logged and swallowed: a
    /// damaged legacy package must not block syncing of the current layout,
    /// and with its stamp unset the fold retries on the next sync anyway.
    private static func foldLegacyPackageIfPresent(
        in folderURL: URL,
        into context: ModelContext,
        defaults: UserDefaults
    ) async -> FolderSyncResult {
        var result = FolderSyncResult()
        let legacyURL = folderURL.appendingPathComponent(legacySyncFileName)
        guard FileManager.default.fileExists(atPath: legacyURL.path) else { return result }
        requestDownloadIfNeeded(legacyURL)
        let legacyStamp = try? await Task.detached {
            try coordinatedContentModificationDate(of: legacyURL)
        }.value
        if let storedStamp = defaults.object(forKey: lastRestoredLegacyStampKey) as? Date,
           let legacyStamp,
           legacyStamp == storedStamp,
           NSFileVersion.unresolvedConflictVersionsOfItem(at: legacyURL)?.isEmpty ?? true {
            return result
        }
        do {
            let contents = try await Task.detached {
                try coordinatedReadLegacyContents(from: legacyURL)
            }.value
            // The old build wrote or already read this very file, so its settings are this
            // device's own from then, and anything chosen here since has no stamp to beat them
            // with. The library content is read again all the same (corrected originals). A
            // file another device wrote later has another date, and its settings apply.
            let isAlreadyKnown = legacyStamp != nil && [oldBuildStampKey, oldBuildLegacyStampKey].contains {
                legacyStamp == defaults.object(forKey: $0) as? Date
            }
            let summary = try KudosBackupService.restore(
                contents, into: context, defaults: defaults, fromSync: true, keepsLocalSettings: isAlreadyKnown
            )
            result.absorb(summary)
            result.didReadRemoteFile = true
            let conflictFold = try await foldConflictVersions(
                at: legacyURL,
                into: context,
                defaults: defaults,
                read: { url in
                    ConflictVersionRead(
                        contents: try coordinatedReadLegacyContents(from: url),
                        missingAssetCount: 0
                    )
                }
            )
            result.absorb(conflictFold.result)
            if !result.hasPendingOriginals, let legacyStamp {
                defaults.set(legacyStamp, forKey: lastRestoredLegacyStampKey)
            } else {
                defaults.removeObject(forKey: lastRestoredLegacyStampKey)
            }
        } catch {
            Log.library.notice(
                "Legacy sync package fold failed: \(error.localizedDescription, privacy: .private)"
            )
        }
        return result
    }

    private struct ConflictVersionRead: Sendable {
        let contents: KudosBackupContents
        let missingAssetCount: Int
        var pendingOriginalIDs: Set<UUID> = []
    }

    private struct ConflictFoldResult: Sendable {
        var result = FolderSyncResult()
        var missingAssetCount = 0
    }

    /// Folds every unresolved File-Provider conflict version of a sync file
    /// into `context`, one restore per version. Returns the accumulated
    /// `FolderSyncResult` (not just a bare count) so a caller's own totals —
    /// e.g. the counts `SettingsView` displays — reflect works/queues restored
    /// from a folded conflict instead of silently dropping them.
    private static func foldConflictVersions(
        at url: URL,
        into context: ModelContext,
        defaults: UserDefaults,
        read: @escaping @Sendable (URL) throws -> ConflictVersionRead
    ) async throws -> ConflictFoldResult {
        guard let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: url),
              !versions.isEmpty
        else { return ConflictFoldResult() }

        var outcome = ConflictFoldResult()
        for version in versions {
            let conflictURL = version.url
            let readResult = try await Task.detached {
                try read(conflictURL)
            }.value
            let folded = try foldConflictContents([readResult.contents], into: context, defaults: defaults)
            outcome.result.absorb(folded)
            outcome.missingAssetCount += readResult.missingAssetCount
            outcome.result.pendingOriginalIDs.formUnion(readResult.pendingOriginalIDs)
            if readResult.missingAssetCount == 0, readResult.pendingOriginalIDs.isEmpty, !folded.hasPendingOriginals {
                version.isResolved = true
            }
        }

        if outcome.missingAssetCount == 0, !outcome.result.hasPendingOriginals,
           outcome.result.foldedConflicts == versions.count {
            try? NSFileVersion.removeOtherVersionsOfItem(at: url)
        }
        return outcome
    }

    private static func resolveFolder(defaults: UserDefaults) throws -> URL {
        guard let storedBookmarkData = defaults.data(forKey: bookmarkDataKey),
              !storedBookmarkData.isEmpty
        else {
            throw FolderSyncError.notConnected
        }
        var isStale = false
        let url = try resolveBookmarkData(storedBookmarkData, isStale: &isStale)
        if isStale {
            defaults.set(try bookmarkData(for: url), forKey: bookmarkDataKey)
            defaults.set(url.lastPathComponent, forKey: folderDisplayNameKey)
            defaults.set(url.path, forKey: folderPathKey)
        }
        return url
    }

    private static func withFolderAccess(
        _ folderURL: URL,
        operation: @MainActor () async throws -> Void
    ) async throws {
        let accessed = folderURL.startAccessingSecurityScopedResource()
        defer { if accessed { folderURL.stopAccessingSecurityScopedResource() } }
        guard accessed || FileManager.default.isReadableFile(atPath: folderURL.path) else {
            throw FolderSyncError.couldNotAccessFolder
        }
        try await operation()
    }

    private static func recordSuccess(_ result: FolderSyncResult, defaults: UserDefaults) {
        defaults.set(Date(), forKey: lastSyncAtKey)
        let failed = KudosBackupRestoreSummary.originalRestoreWarning(result.failedOriginalIDs.count)
        let pending = result.pendingOriginalIDs.subtracting(result.failedOriginalIDs).count
        let subject = pending == 1 ? "original file is" : "original files are"
        let waiting = pending == 0 ? nil : "\(pending.formatted()) \(subject) still waiting to sync."
        defaults.set([failed, waiting].compactMap { $0 }.joined(separator: "\n"), forKey: lastErrorKey)
        if result.didWriteRemoteFile {
            let warnings = [
                KudosBackupOriginalFiles.exportWarning(for: result.omittedOriginalTitles),
                KudosBackupContents.fontExportWarning(for: result.omittedFontNames)
            ].compactMap { $0 }
            defaults.set(
                warnings.isEmpty ? nil : warnings.joined(separator: "\n\n"), forKey: originalExportWarningKey
            )
        }
        if result.didReadRemoteFile {
            defaults.set(
                KudosBackupContents.fontRestoreWarning(for: result.leftOutFonts), forKey: fontRestoreWarningKey
            )
        }
    }

    private static func recordError(_ error: Error, defaults: UserDefaults) {
        let message = error.localizedDescription
        defaults.set(message, forKey: lastErrorKey)
        Log.library.error("Library folder sync failed: \(message, privacy: .private)")
    }

    private static func bookmarkData(for url: URL) throws -> Data {
        // iOS marks `.withSecurityScope` unavailable for bookmarks; the resolved
        // URL is still accessed with `startAccessingSecurityScopedResource()`.
        #if os(macOS)
        try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #else
        try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        #endif
    }

    private static func resolveBookmarkData(_ data: Data, isStale: inout Bool) throws -> URL {
        #if os(macOS)
        try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        #else
        try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        #endif
    }
}

/// Reads the legacy directory-package sync payload (read-only migration path).
nonisolated private func coordinatedReadLegacyContents(from url: URL) throws -> KudosBackupContents {
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var coordinationError: NSError?
    var readResult: Result<KudosBackupContents, Error>?
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
        readResult = Result { try KudosBackupContents.readLegacyDirectory(from: coordinatedURL) }
    }
    if let coordinationError { throw coordinationError }
    guard let readResult else { throw FolderSyncError.unreadableSyncFile }
    return try readResult.get()
}

nonisolated private func coordinatedReadData(from url: URL, maxBytes: Int? = nil) throws -> Data {
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var coordinationError: NSError?
    var readResult: Result<Data, Error>?
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
        readResult = Result {
            // RC merge (WP-A × WP-B, review finding F4): both trees changed these
            // six lines and both changes are wanted. WP-A added the `maxBytes`
            // branch (the font path); WP-B added M12's symlink refusal via
            // `readRegularFileData`. The symlink guard must sit ABOVE the branch,
            // not inside the `else`: `FileHandle(forReadingFrom:)` follows a
            // symlink exactly as `Data(contentsOf:)` does, so guarding only the
            // else-branch would leave the font read following a link out of the
            // sync folder and writing the followed bytes into `Storage.fontsDirectory`.
            guard !FolderSyncService.isSymbolicLink(at: coordinatedURL) else {
                throw FolderSyncError.symlinkedAsset
            }
            if let maxBytes {
                let handle = try FileHandle(forReadingFrom: coordinatedURL)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
                guard data.count <= maxBytes else { throw KudosBackupError.invalidPackage }
                return data
            }
            // Re-checks the symlink itself; kept as defence in depth.
            return try FolderSyncService.readRegularFileData(from: coordinatedURL)
        }
    }
    if let coordinationError { throw coordinationError }
    guard let readResult else { throw FolderSyncError.unreadableSyncFile }
    return try readResult.get()
}

nonisolated private func coordinatedReadManifest(from url: URL) throws -> KudosBackupManifest {
    try KudosBackupContents.decodeManifest(coordinatedReadData(from: url))
}

/// The manifest a sync-down restores from. `isLive` is false when the live
/// manifest was cut short and Android's backup copy stood in for it; the result
/// is nil when there was no backup copy to read either.
///
/// A manifest that is not JSON at all was cut short by a write that died:
/// Android writes its manifest in place, so an interrupted write leaves one,
/// and no device can read it. Android keeps the manifest it replaced beside
/// the live one, and that is the best record there is of what the folder
/// listed. A manifest that is whole JSON and does not decode is another app
/// version's, and still throws: writing over it would drop what that version
/// listed.
nonisolated private func coordinatedReadManifestOrBackup(
    in syncDirectoryURL: URL
) throws -> (manifest: KudosBackupManifest, isLive: Bool)? {
    let data = try coordinatedReadData(
        from: syncDirectoryURL.appendingPathComponent(FolderSyncService.manifestFileName)
    )
    if (try? JSONSerialization.jsonObject(with: data)) != nil {
        return (try KudosBackupContents.decodeManifest(data), true)
    }
    let backupURL = syncDirectoryURL.appendingPathComponent(FolderSyncService.manifestBackupFileName)
    return (try? coordinatedReadManifest(from: backupURL)).map { ($0, false) }
}

/// Whether a sync folder holds nothing but hidden files. Only then is writing
/// to a folder with no manifest a first write.
nonisolated private func syncDirectoryHoldsNothing(_ url: URL) -> Bool {
    ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [])
        .allSatisfy { $0.hasPrefix(".") }
}

/// The subset of remote assets a sync-down actually needs to move: files that
/// are missing locally or differ from the local copy. `missingAssetCount`
/// tracks manifest-referenced assets that couldn't be fetched or fit in this
/// bounded batch, so the caller can withhold the skip-unchanged stamp and retry
/// them on the next sync.
nonisolated private struct RemoteAssetSelection: Sendable {
    var epubFiles: [UUID: Data] = [:]
    var fontFiles: [String: Data] = [:]
    /// Fonts no retry can bring in. Not counted as missing: the folder is read as far as it can be.
    var unusableFontFiles: Set<String> = []
    var originalFiles: [String: Data] = [:]
    var pendingOriginalIDs: Set<UUID> = []
    var missingAssetCount = 0
}

nonisolated private func readChangedRemoteAssets(
    in syncDirectoryURL: URL,
    manifest: KudosBackupManifest,
    localDigests: [UUID: String] = [:]
) -> RemoteAssetSelection {
    let worksDirectory = syncDirectoryURL.appendingPathComponent(
        FolderSyncService.worksSubdirectoryName,
        isDirectory: true
    )
    let fontsDirectory = syncDirectoryURL.appendingPathComponent(
        FolderSyncService.fontsSubdirectoryName,
        isDirectory: true
    )
    let localFontFileNames = Set(
        (try? FileManager.default.contentsOfDirectory(atPath: Storage.fontsDirectory.path)) ?? []
    )

    var selection = RemoteAssetSelection()
    for work in manifest.works where work.hasEPUB {
        // Released Android builds wrote lowercase UUIDs. As archive restore already
        // does (`KudosBackupContents`), read either case and keep both during pruning.
        let canonicalURL = worksDirectory.appendingPathComponent("\(work.id.uuidString).epub")
        let lowercaseURL = worksDirectory.appendingPathComponent("\(work.id.uuidString.lowercased()).epub")
        let remoteURL = remoteAssetExists(canonicalURL) ? canonicalURL : lowercaseURL
        let localURL = Storage.workAssetURL(
            identifier: work.assetIdentifier ?? "",
            fallbackID: work.id
        )
        // Genuinely absent remotely (not even an iCloud placeholder): nothing
        // to fetch. The manifest can claim an EPUB that no longer exists
        // anywhere (`hasEPUB` outliving a lost file) — restore records that
        // miss locally, exactly like the old whole-package path, rather than
        // retrying forever. A late upload is picked up when it materializes as
        // a placeholder or on the next manifest change.
        //
        // Deliberately NOT counted as an outstanding asset. Doing that was
        // tried: it withholds the skip stamp, and a remote EPUB that is gone
        // for good then keeps every later sync-down doing a full manifest read
        // and restore, for ever — which is what
        // `syncDownSkipsUnchangedRemotePackage` and
        // `syncDownConvergesWhenFontLibraryExceedsAggregateCap` exist to stop.
        // The case worth catching is already caught one line down: iCloud
        // publishes a placeholder for a file it has not finished downloading,
        // `remoteAssetExists` sees it, the read below fails, and THAT counts as
        // outstanding — see `syncDownRetriesManifestReferencedEPUBOnceItAppears`.
        // What is left uncovered is only the window where a manifest is visible
        // and its EPUB is not yet listed at all, which ends as soon as the
        // directory listing catches up or anything edits the manifest again.
        guard remoteAssetExists(remoteURL) else { continue }
        // Size is the change signal: EPUB replacements virtually never keep the
        // exact byte count, and the restore path re-validates whatever arrives.
        let localSize = fileSize(of: localURL)
        if let localSize, let remoteSize = fileSize(of: remoteURL), localSize == remoteSize {
            // Equal size is not equal content — the font branch below says so in
            // as many words and compares bytes. When both sides know their
            // digest that settles it; when either does not, this is a manifest
            // written before digests existed and the byte count is all there is.
            let localDigest = localDigests[work.id] ?? ""
            let remoteDigest = work.epubDigest ?? ""
            if localDigest.isEmpty || remoteDigest.isEmpty || localDigest == remoteDigest {
                continue
            }
        }
        requestDownloadIfNeeded(remoteURL)
        if let data = try? coordinatedReadData(from: remoteURL) {
            selection.epubFiles[work.id] = data
        } else {
            // Exists but not readable yet (typically a not-yet-downloaded
            // iCloud file): outstanding, so the skip stamp is withheld and the
            // next sync-down retries the fetch.
            selection.missingAssetCount += 1
        }
    }
    var totalFontBytes = 0
    for font in manifest.fonts where KudosBackupContents.isSafeFileName(font.fileName) {
        // Always fetch each remote font within the per-entry cap before deciding
        // whether it needs restore. Equal size is not equal content, while an exact
        // byte match is already converged and consumes none of the batch aggregate.
        let remoteURL = fontsDirectory.appendingPathComponent(font.fileName)
        guard remoteAssetExists(remoteURL) else { continue }
        // From its size alone, so a font over the limit is neither downloaded nor read.
        guard KudosBackupContents.fontRejectionReason(
            fileName: font.fileName, byteCount: fileSize(of: remoteURL) ?? 0
        ) == nil else {
            selection.unusableFontFiles.insert(font.fileName)
            continue
        }
        requestDownloadIfNeeded(remoteURL)
        do {
            let data = try coordinatedReadData(
                from: remoteURL,
                maxBytes: KudosBackupContents.maxFontEntryBytes
            )
            guard KudosBackupContents.fontRejectionReason(fileName: font.fileName, data: data) == nil else {
                selection.unusableFontFiles.insert(font.fileName)
                continue
            }
            let localURL = Storage.fontsDirectory.appendingPathComponent(font.fileName)
            if localFontFileNames.contains(font.fileName),
               fileSize(of: localURL) == data.count,
               let localData = try? Data(contentsOf: localURL, options: .mappedIfSafe),
               localData == data {
                continue
            }
            guard totalFontBytes <= KudosBackupContents.maxTotalFontBytes - data.count else {
                selection.missingAssetCount += 1
                continue
            }
            totalFontBytes += data.count
            selection.fontFiles[font.fileName] = data
        } catch {
            // A temporarily unreadable iCloud file makes this pass incomplete, but
            // must not block unrelated manifest state. Withholding the stamp makes
            // a later pass retry.
            selection.missingAssetCount += 1
        }
    }

    readRemoteOriginals(in: syncDirectoryURL, manifest: manifest, into: &selection)
    return selection
}

nonisolated private func readRemoteOriginals(
    in syncDirectoryURL: URL,
    manifest: KudosBackupManifest,
    into selection: inout RemoteAssetSelection
) {
    let originalsDirectory = syncDirectoryURL.appendingPathComponent(
        FolderSyncService.originalsSubdirectoryName, isDirectory: true
    )
    let manifestWorkIDs = Set(manifest.works.map(\.id))
    let remoteNames = Set((try? FileManager.default.contentsOfDirectory(atPath: originalsDirectory.path)) ?? [])
    let groups = KudosBackupOriginalFiles.grouped(remoteNames.compactMap(remoteAssetName))
    var localOriginals: [UUID: URL]?
    func readOriginal(_ name: String) throws -> Data {
        let url = originalsDirectory.appendingPathComponent(name)
        requestDownloadIfNeeded(url, knownPlaceholder: remoteNames.contains(".\(name).icloud"))
        return try coordinatedReadData(from: url)
    }
    for (workID, files) in groups where manifestWorkIDs.contains(workID) {
        let recordData: Data?
        do {
            recordData = try files.record.map(readOriginal)
        } catch {
            selection.pendingOriginalIDs.insert(workID)
            recordData = nil
        }
        do {
            let record = recordData.flatMap { try? JSONDecoder().decode(WorkConversionRecord.self, from: $0) }
            guard let name = files.documentName(for: workID, record: record) else {
                // A sender can repair a sidecar-only folder from its own
                // matching or newer source instead of waiting on itself.
                if files.documents.isEmpty, let record {
                    if localOriginals == nil { localOriginals = Storage.existingOriginalDocumentURLs() }
                    if let local = localOriginals?[workID],
                       (try? local.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                       let localRecord = WorkConversionRecord.read(for: workID),
                       localRecord == record || localRecord.convertedAt > record.convertedAt {
                        continue
                    }
                }
                selection.pendingOriginalIDs.insert(workID)
                continue
            }
            selection.originalFiles[name] = try readOriginal(name)
            if let recordName = files.record, let recordData {
                selection.originalFiles[recordName] = recordData
            }
        } catch {
            // The listing saw the file or its placeholder. Try both parts
            // again next time, without publishing a potentially stale copy.
            selection.pendingOriginalIDs.insert(workID)
        }
    }
}

/// Maps a legacy iCloud placeholder to the asset it represents. Other hidden
/// entries, including temporary files, are not assets.
nonisolated private func remoteAssetName(_ name: String) -> String? {
    guard name.hasPrefix(".") else { return name }
    guard name.hasSuffix(".icloud") else { return nil }
    let realName = String(name.dropFirst().dropLast(".icloud".count))
    return realName.isEmpty || realName.hasPrefix(".") ? nil : realName
}

/// Whether a remote asset exists in any form — as a materialized file or as a
/// legacy-style iCloud placeholder (".name.icloud") standing in for content
/// that hasn't downloaded yet.
nonisolated private func remoteAssetExists(_ url: URL) -> Bool {
    let fileManager = FileManager.default
    if fileManager.fileExists(atPath: url.path) { return true }
    let placeholder = url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).icloud")
    return fileManager.fileExists(atPath: placeholder.path)
}

nonisolated private struct SyncDirectoryWrite: Sendable {
    var omittedOriginals: [String]
    /// Conflict copies' font records not written on because their file has not reached the
    /// folder yet. They are kept for a later sync-up.
    var waitingConflictFonts: [KudosBackupFont]
    /// The manifest lists a conflict copy's font this device has not installed, or one a stale view
    /// kept that a current one would prune. Its date is then not stamped, so the next sync-down
    /// reads it and installs the font before any prune.
    var carriesFontsNotInstalledHere: Bool
}

nonisolated private func coordinatedWriteSyncDirectory(
    _ contents: KudosBackupContents,
    to directoryURL: URL,
    conflictFonts: [KudosBackupFont],
    fontsInstalledHere: Set<String>,
    pruneOrphans: Bool = true
) throws -> SyncDirectoryWrite {
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var coordinationError: NSError?
    var writeResult: Result<SyncDirectoryWrite, Error>?
    coordinator.coordinate(
        writingItemAt: directoryURL,
        options: .forMerging,
        error: &coordinationError
    ) { coordinatedURL in
        writeResult = Result {
            try writeSyncDirectoryContents(
                contents, at: coordinatedURL, conflictFonts: conflictFonts,
                fontsInstalledHere: fontsInstalledHere, pruneOrphans: pruneOrphans
            )
        }
    }
    if let coordinationError { throw coordinationError }
    guard let writeResult else { throw FolderSyncError.couldNotAccessFolder }
    return try writeResult.get()
}

nonisolated private func writeSyncDirectoryContents(
    _ contents: KudosBackupContents,
    at directoryURL: URL,
    conflictFonts: [KudosBackupFont],
    fontsInstalledHere: Set<String>,
    pruneOrphans: Bool
) throws -> SyncDirectoryWrite {
    let fileManager = FileManager.default
    let worksDirectory = directoryURL.appendingPathComponent(
        FolderSyncService.worksSubdirectoryName,
        isDirectory: true
    )
    let fontsDirectory = directoryURL.appendingPathComponent(
        FolderSyncService.fontsSubdirectoryName,
        isDirectory: true
    )
    let originalsDirectory = directoryURL.appendingPathComponent(
        FolderSyncService.originalsSubdirectoryName,
        isDirectory: true
    )
    try fileManager.createDirectory(at: worksDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: fontsDirectory, withIntermediateDirectories: true)
    try fileManager.createDirectory(at: originalsDirectory, withIntermediateDirectories: true)

    // Assets first, manifest last: the manifest is the commit point, so a
    // manifest never references an asset file that wasn't already written.
    // Each write is individually atomic and unchanged files are left alone
    // entirely (same inode), which is what lets iCloud Drive upload only the
    // delta. An interruption leaves the previous manifest — and therefore the
    // previous consistent view — in place.
    for (id, data) in contents.epubFiles {
        try writeIfChanged(data, to: worksDirectory.appendingPathComponent("\(id.uuidString).epub"))
    }
    for (fileName, data) in contents.fontFiles
    where KudosBackupContents.isSafeFileName(fileName) {
        try writeIfChanged(data, to: fontsDirectory.appendingPathComponent(fileName))
    }
    let omittedOriginals = try writeSyncOriginals(contents, to: originalsDirectory)

    // A font file that stays keeps its record. Without it the next device, which may read the
    // font well, would take the file for one the reader had removed, and prune it.
    // A font the reader removed here is never carried, whatever the folder still holds of it:
    // the next sync-down would read its record and install it again.
    let ownFonts = Set(contents.manifest.fonts.map { $0.fileName.lowercased() })
    let conflictNames = Set(conflictFonts.map { $0.fileName.lowercased() })
    let keptFonts = fontsToKeep(
        in: fontsDirectory, notIn: ownFonts.union(fontsInstalledHere),
        listedBy: conflictNames, pruning: pruneOrphans
    )
    var published = contents
    published.manifest.fonts += fontRecords(in: directoryURL, for: keptFonts, orFrom: conflictFonts)
    // A conflict copy's record waits for its file, unless it is this device's own font, one
    // removed here, or one whose file is in the folder: that one was just written on (a link
    // in its place is no font, and carries no record).
    let folderFonts = Set(
        ((try? fileManager.contentsOfDirectory(atPath: fontsDirectory.path)) ?? [])
            .compactMap { remoteAssetName($0)?.lowercased() }
    )
    let waitingConflictFonts = conflictFonts.filter {
        let name = $0.fileName.lowercased()
        return !folderFonts.contains(name) && !ownFonts.contains(name) && !fontsInstalledHere.contains(name)
    }
    // A record written on for a font this device has not installed: until it reads the manifest
    // it now writes, and installs the font, it must not take the font for one removed here.
    // So must one kept only because the view is stale, such as a font another device listed since
    // the last read: a current sync-up would take it for one removed here, and prune it.
    let carriesFontsNotInstalledHere = conflictFonts.contains { keptFonts.contains($0.fileName.lowercased()) }
        || (!pruneOrphans && !keptFonts.isSubset(of: fontsToKeep(
            in: fontsDirectory, notIn: ownFonts.union(fontsInstalledHere),
            listedBy: conflictNames, pruning: true
        )))

    try published.manifestData().write(
        to: directoryURL.appendingPathComponent(FolderSyncService.manifestFileName),
        options: .atomic
    )

    // After the commit point: drop asset files no manifest record references
    // anymore (permanent deletions). Best-effort — a failure is retried by any
    // later sync-up. A work still listed in the manifest keeps its remote EPUB
    // even when this device holds no local copy, so one device can never
    // discard an EPUB another device preserved.
    if pruneOrphans {
        removeOrphans(
            in: worksDirectory,
            keeping: Set(contents.manifest.works.map { "\($0.id.uuidString).epub" })
        )
        // Keep both files for every listed work, including originals held back
        // from this upload while a download or restore is pending.
        if contents.omittedOriginalTitles.isEmpty, omittedOriginals.isEmpty {
            removeOrphanedOriginals(
                in: originalsDirectory,
                keepingWorkIDs: Set(contents.manifest.works.map { $0.id.uuidString.lowercased() })
            )
        }
        removeOrphans(in: fontsDirectory, keeping: ownFonts.union(keptFonts))
    }
    return SyncDirectoryWrite(
        omittedOriginals: omittedOriginals, waitingConflictFonts: waitingConflictFonts,
        carriesFontsNotInstalledHere: carriesFontsNotInstalledHere
    )
}

/// The font files in the folder that this device does not list and yet must leave there, in lower
/// case. When it prunes, those are the fonts another device put there that this app will not
/// install: not listing one is not the same as the reader having removed it. One whose bytes
/// aren't on this device yet counts too: nothing can be said about it, so nothing is deleted.
/// A font it could install and does not have is one the reader removed, unless a merged conflict
/// copy lists it (`conflictFonts`): another device has it, and this one has not installed it yet.
/// When it doesn't prune, every file stays but a link. `ownFonts` also holds the fonts the reader
/// removed here, which are never kept.
nonisolated private func fontsToKeep(
    in directory: URL, notIn ownFonts: Set<String>, listedBy conflictFonts: Set<String>, pruning: Bool
) -> Set<String> {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return Set(names.compactMap { name -> String? in
        guard let realName = remoteAssetName(name), !ownFonts.contains(realName.lowercased())
        else { return nil }
        let url = directory.appendingPathComponent(name)
        // Never read through a link (M12). It is no font: no record goes on, and pruning drops it.
        if FolderSyncService.isSymbolicLink(at: url) { return nil }
        if conflictFonts.contains(realName.lowercased()) { return realName.lowercased() }
        let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?
            .ubiquitousItemDownloadingStatus
        if pruning, realName == name, status != .notDownloaded,
           case .usable = KudosBackupContents.installedFont(fileName: name, at: url) { return nil }
        return realName.lowercased()
    })
}

/// The records the manifest now in the folder has for these files, exactly as they were read, or
/// else those a merged conflict copy of it had. Called inside the coordinated write, so it reads
/// without coordinating again.
nonisolated private func fontRecords(
    in directoryURL: URL, for fileNames: Set<String>, orFrom conflictFonts: [KudosBackupFont]
) -> [KudosBackupFont] {
    guard !fileNames.isEmpty else { return [] }
    func manifest(_ name: String) -> KudosBackupManifest? {
        let url = directoryURL.appendingPathComponent(name)
        guard let data = try? FolderSyncService.readRegularFileData(from: url) else { return nil }
        return try? KudosBackupContents.decodeManifest(data)
    }
    let previous = manifest(FolderSyncService.manifestFileName)
        ?? manifest(FolderSyncService.manifestBackupFileName)
    // One record a name, the live manifest's first: a restore rejects a manifest that lists two.
    var wanted = fileNames
    return ((previous?.fonts ?? []) + conflictFonts).filter { wanted.remove($0.fileName.lowercased()) != nil }
}

nonisolated private func writeSyncOriginals(_ contents: KudosBackupContents, to directory: URL) throws -> [String] {
    let localGroups = KudosBackupOriginalFiles.grouped(Array(contents.originalFiles.keys))
    guard !localGroups.isEmpty else { return [] }
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    let remoteGroups = KudosBackupOriginalFiles.grouped(names.compactMap(remoteAssetName))
    var omitted: [String] = []
    for work in contents.manifest.works {
        guard let files = localGroups[work.id], let name = files.documents.first,
              let data = contents.originalFiles[name]
        else { continue }
        let recordData = files.record.flatMap { contents.originalFiles[$0] }
        do {
            try writeSyncOriginal(
                data, named: name, recordData: recordData, for: work.id,
                previous: remoteGroups[work.id], in: directory
            )
        } catch {
            omitted.append(work.title)
            Log.library.notice("An imported original could not be included in the sync folder.")
        }
    }
    return omitted
}

nonisolated private func writeSyncOriginal(
    _ data: Data,
    named name: String,
    recordData: Data?,
    for id: UUID,
    previous: KudosBackupOriginalFiles?,
    in directory: URL
) throws {
    let previousRecordName = previous?.record
    let recordURL = previousRecordName.map { directory.appendingPathComponent($0) }
        ?? WorkConversionRecord.url(for: id, in: directory)
    let previousRecordData = try previousRecordName.map { _ in
        try FolderSyncService.readRegularFileData(from: recordURL)
    }
    let previousRecord = previousRecordData.flatMap {
        try? JSONDecoder().decode(WorkConversionRecord.self, from: $0)
    }
    let record = recordData.flatMap { try? JSONDecoder().decode(WorkConversionRecord.self, from: $0) }
    // The folder's copy can advance between the download and this write.
    if let previousRecord, let record, previousRecord.convertedAt > record.convertedAt { return }
    let previousName = previous?.documentName(for: id, record: previousRecord)
    if let previous, previousName == nil, !previous.documents.isEmpty {
        throw FolderSyncError.unreadableSyncFile
    }
    let previousURL = previousName.map { directory.appendingPathComponent($0) }
    let previousData = try previousURL.map { try FolderSyncService.readRegularFileData(from: $0) }
    let isNewer = if let record, let previousRecord {
        record.convertedAt > previousRecord.convertedAt
    } else {
        false
    }
    if previousData == data {
        if let recordData, previousRecordData == nil || isNewer {
            try writeIfChanged(recordData, to: recordURL)
        }
        return
    }
    // Another device may have advanced the shared copy since sync-down. A
    // differing file is only safe to replace when both copies can be ordered.
    let canRefill = previousURL == nil && record != nil && record == previousRecord
    guard previous == nil || isNewer || canRefill else { throw FolderSyncError.unreadableSyncFile }
    let destination = if let previousURL, previousName?.caseInsensitiveCompare(name) == .orderedSame {
        previousURL
    } else {
        directory.appendingPathComponent(name)
    }
    try KudosBackupOriginalFiles.install(
        data, at: destination, replacing: previousURL, previousData: previousData,
        record: recordData.map { (url: recordURL, data: $0) }
    )
}

nonisolated private func writeIfChanged(_ data: Data, to url: URL) throws {
    // Equal length is not equal content. Skipping on size alone means an edit that
    // happens to keep the byte count — a typo fix, a same-width metadata tweak —
    // never syncs at all. The size check stays as the cheap reject, so the read
    // below only happens when size cannot already prove a difference, and a read
    // that fails falls through to writing rather than silently skipping.
    if let existingSize = fileSize(of: url), existingSize == data.count,
       let existing = try? Data(contentsOf: url, options: .mappedIfSafe),
       existing == data {
        return
    }
    try data.write(to: url, options: .atomic)
}

nonisolated private func fileSize(of url: URL) -> Int? {
    (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
}

/// Drops originals for works no manifest record mentions any more.
///
/// Prefix-matched rather than exact-name, because one work can have two files
/// here and the extension is whatever the reader imported. Runs under the same
/// staleness gate as the other sweeps, so a device with an out-of-date view of
/// the folder never prunes anything.
nonisolated private func removeOrphanedOriginals(in directory: URL, keepingWorkIDs: Set<String>) {
    let fileManager = FileManager.default
    guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
    for name in names where !name.hasPrefix(".") {
        let base = (name as NSString).deletingPathExtension
        let workIDText = base.hasSuffix(".conversion")
            ? String(base.dropLast(".conversion".count))
            : base
        // Anything not shaped like one of ours is left strictly alone.
        guard UUID(uuidString: workIDText) != nil else { continue }
        guard !keepingWorkIDs.contains(workIDText.lowercased()) else { continue }
        try? fileManager.removeItem(at: directory.appendingPathComponent(name))
    }
}

nonisolated private func removeOrphans(in directory: URL, keeping expected: Set<String>) {
    let fileManager = FileManager.default
    let foldedExpected = Set(expected.map { $0.lowercased() })
    guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
    for name in names {
        guard let realName = remoteAssetName(name) else { continue }
        guard !foldedExpected.contains(realName.lowercased()) else { continue }
        try? fileManager.removeItem(at: directory.appendingPathComponent(name))
    }
}

nonisolated private func requestDownloadIfNeeded(_ url: URL, knownPlaceholder: Bool = false) {
    if knownPlaceholder {
        // Resource values for the real name can be unavailable until iCloud
        // materializes it, even though the placeholder is already listed.
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return
    }
    let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
    guard let values = try? url.resourceValues(forKeys: keys),
          values.isUbiquitousItem == true,
          values.ubiquitousItemDownloadingStatus != .current
    else { return }
    try? FileManager.default.startDownloadingUbiquitousItem(at: url)
}

nonisolated private func coordinatedContentModificationDate(of url: URL) throws -> Date? {
    let coordinator = NSFileCoordinator(filePresenter: nil)
    var coordinationError: NSError?
    var dateResult: Result<Date?, Error>?
    coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
        dateResult = Result {
            try coordinatedURL.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
        }
    }
    if let coordinationError { throw coordinationError }
    guard let dateResult else { throw FolderSyncError.unreadableSyncFile }
    return try dateResult.get()
}
