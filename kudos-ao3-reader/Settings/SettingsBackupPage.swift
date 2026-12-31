import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private final class SecurityScopedURL: Sendable {
    let url: URL
    let accessed: Bool

    init(_ url: URL) {
        self.url = url
        accessed = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if accessed {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

/// Confirm-time handle: scoped URL + manifest + identity. Full contents
/// are read only at execute so a hostile archive cannot sit decoded in
/// `@State` for the whole Merge/Replace extra step.
private struct PendingBackupImport: Identifiable {
    let id = UUID()
    let scopedURL: SecurityScopedURL
    let manifest: KudosBackupManifest
    let identity: KudosBackupContents.SourceIdentity
}

/// The import that is running, and what came of it. Kept outside the page: putting HTML copies
/// back takes a while, and the reader can leave the page or look at it in another window.
@MainActor
@Observable
final class BackupImportActivity {
    static let shared = BackupImportActivity()

    private(set) var isRunning = false
    /// Shown by the Backup page, now or when it is next opened.
    var notice: SettingsNotice?

    private static let unfinishedKey = "backup.importUnfinished"

    #if os(iOS)
    @ObservationIgnored private var assertion = UIBackgroundTaskIdentifier.invalid
    #endif

    /// Whether the app was closed during an import. Said once, at the next launch.
    func takeUnfinished(defaults: UserDefaults = .standard) -> Bool {
        guard !isRunning, defaults.bool(forKey: Self.unfinishedKey) else { return false }
        defaults.removeObject(forKey: Self.unfinishedKey)
        return true
    }

    func begin() {
        isRunning = true
        UserDefaults.standard.set(true, forKey: Self.unfinishedKey)
        #if os(iOS)
        // Time to go on when the reader locks the phone or leaves the app.
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Backup import") { [weak self] in
            self?.endAssertion()
        }
        #endif
    }

    func end() {
        isRunning = false
        UserDefaults.standard.removeObject(forKey: Self.unfinishedKey)
        #if os(iOS)
        endAssertion()
        #endif
    }

    #if os(iOS)
    private func endAssertion() {
        if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) }
        assertion = .invalid
    }
    #endif
}

/// Settings › Library & Sync › Backup: export and import of `.kudosbackup`
/// archives, moved as-is from the old single Settings page.
struct SettingsBackupPage: View {
    @Environment(\.modelContext) private var context
    @Environment(ThemeManager.self) private var themeManager
    @Query(sort: \CustomFont.dateAdded) private var customFonts: [CustomFont]
    @Query(sort: \SavedWork.dateAdded) private var works: [SavedWork]
    @Query(sort: \Bookmark.dateAdded) private var bookmarks: [Bookmark]
    @Query(sort: \WorkCollection.dateAdded) private var collections: [WorkCollection]
    @Query(sort: \ReadingQueue.sortOrder) private var readingQueues: [ReadingQueue]
    @Query private var syncTombstones: [SyncTombstone]
    @Query(sort: \ReadingAnnotation.createdAt) private var readingAnnotations: [ReadingAnnotation]
    @Query(sort: \SavedSearch.dateAdded, order: .reverse) private var savedSearches: [SavedSearch]
    @Query(sort: \ReadingSession.startedAt) private var readingSessions: [ReadingSession]
    @Query(sort: \ReadingFavorite.createdAt) private var readingFavorites: [ReadingFavorite]
    @Query(sort: \FandomReadWatermark.lastVisitedAt)
    private var fandomReadWatermarks: [FandomReadWatermark]
    @Query(sort: \FollowedTag.followedAt)
    private var followedTags: [FollowedTag]
    @Query(sort: \TagAlias.learnedAt)
    private var tagAliases: [TagAlias]

    @State private var isChoosingBackup = false
    @State private var exportingBackup = false
    @State private var backupExportURL: URL?
    @State private var isPreparingBackupExport = false
    private let importActivity = BackupImportActivity.shared
    /// The copy made before a Replace, for the one made when Replace is opened again.
    @State private var undoCopy: (importID: UUID?, writing: Task<Result<URL, any Error>, Never>)?
    /// Pre-confirm holds the scoped URL + manifest only. Full contents are
    /// read at execute inside `restorePendingBackup` (M4). The identity
    /// snapshot refuses a swapped file between confirm and restore (FIX-5).
    @State private var pendingImport: PendingBackupImport?
    @State private var backupNotice: SettingsNotice?
    /// Assets `writeArchive` had to skip, carried to the export confirmation.
    @State private var backupExportResult: KudosBackupArchiveExportResult?
    /// Read for the Replace sheet's "pause sync" offer.
    @State private var folderSyncStatus = FolderSyncService.snapshot()

    /// Whether Replace has anything to take away, which decides whether it is
    /// offered at all.
    ///
    /// Asking only "are there works?" was too narrow: saved links, saved
    /// searches, collections and the reader's own queues all outlive the last
    /// work and are all pruned by Replace. A library emptied of works but still
    /// holding those was shown Merge alone — and Merge cannot remove anything,
    /// so there was no way left to make the library match the file. The
    /// built-in Saved for Later queue is excluded: it always exists, so
    /// counting it would make this permanently true.
    private var hasAnythingReplaceWouldRemove: Bool {
        works.contains { !$0.isPendingDeletion }
            || !bookmarks.isEmpty
            || !savedSearches.isEmpty
            || !collections.isEmpty
            || readingQueues.contains { $0.kind != .savedForLater }
    }

    var body: some View {
        SettingsPageForm(route: .backup) {
            // Board 49's Sync folder card, as one summary row. The controls stay on
            // the Sync Folder page (board 47 lists it as its own row). Board 49's
            // "Last backup" row has nothing to read: no export date is stored.
            Section {
                NavigationLink(value: SettingsRoute.syncFolder) {
                    SettingsRowSummary(
                        title: "Sync Folder",
                        status: SettingsHubValue.syncFolder(folderSyncStatus),
                        detail: BackupSyncSummary.detail(folderSyncStatus)
                    )
                }
            } header: {
                Text("Sync folder")
            }
            BackupSettingsSection(
                isPreparingExport: isPreparingBackupExport,
                isImporting: importActivity.isRunning,
                onExport: exportBackup,
                onImport: { isChoosingBackup = true }
            )
        }
        .onAppear { folderSyncStatus = FolderSyncService.snapshot() }
        // `.folder` keeps the pre-archive directory-form backups from older
        // versions selectable — `KudosBackupContents.read(from:)` handles both
        // formats, and a plain directory is exactly what such a backup resolves
        // to. It cannot be narrowed to a package type: nothing declares
        // `.kudosbackup` as a package, so the system types those directories as
        // `public.folder` (verified on a real legacy backup). The previous
        // `UTType(filenameExtension:conformingTo: .package)` matched neither
        // them nor anything else, so legacy import was silently broken too.
        .fileImporter(
            isPresented: $isChoosingBackup,
            allowedContentTypes: [.kudosBackup, .folder],
            allowsMultipleSelection: false
        ) { result in
            importBackup(result)
        }
        // Item-based exporter: the archive is already streamed to a temp file,
        // so saving is a file copy — the archive never lives in memory.
        .fileExporter(
            isPresented: $exportingBackup,
            item: backupExportURL.map(KudosBackupArchiveFile.init),
            contentTypes: [.kudosBackup],
            // Derived from the archive's own filename so the two can never
            // disagree — that URL is what this exporter actually presents.
            defaultFilename: backupExportURL?.deletingPathExtension().lastPathComponent
        ) { result in
            cleanUpBackupExportFile()
            switch result {
            case .success:
                backupNotice = SettingsNotice(
                    title: "Backup Exported",
                    message: Self.exportSuccessMessage(
                        recordCount: works.count,
                        result: backupExportResult
                    )
                )
            case let .failure(error):
                backupNotice = SettingsNotice(
                    title: "Couldn't Export Backup",
                    message: error.localizedDescription
                )
            }
        } onCancellation: {
            cleanUpBackupExportFile()
        }
        // An `.alert`, not a `.confirmationDialog`, and only one: see
        // `settingsNoticeAlert`.
        .settingsNoticeAlert(Binding(
            get: { importActivity.notice ?? backupNotice },
            set: { notice in
                if importActivity.notice != nil { importActivity.notice = notice } else { backupNotice = notice }
            }
        ))
        // One sheet for the whole import decision. It replaces an alert on an
        // empty library, a confirmation dialog on a non-empty one, and the
        // separate sheet Replace used to open on top of that. Presenting is
        // simply `pendingImport` being non-nil, so nothing can get out of step
        // with it — which is what the old boolean-plus-optional pairing did.
        #if DEBUG
        .task {
            guard DebugLaunchRoute.takeSheet("backupimport"),
                  let directory = DemoNetworkBlock.fixtureDirectory
            else { return }
            let url = directory.appendingPathComponent("cross-platform/android-export.kudosbackup")
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            importBackup(.success([url]))
        }
        #endif
        .sheet(item: $pendingImport) { pending in
            BackupImportSheet(
                manifest: pending.manifest,
                archiveByteCount: pending.identity.isDirectory ? nil : pending.identity.rootFileSize,
                localWorks: works.filter { !$0.isPendingDeletion },
                hasReplaceableRecords: hasAnythingReplaceWouldRemove,
                syncIsConnected: folderSyncStatus.isConnected,
                onMerge: { restorePendingBackup(mode: .merge) },
                onReplace: { pauseSync in
                    if pauseSync {
                        FolderSyncService.setAutoSyncEnabled(false)
                        folderSyncStatus = FolderSyncService.snapshot()
                    }
                    restorePendingBackup(mode: .replaceLibrary)
                },
                onCancel: { pendingImport = nil },
                makePreReplaceBackup: makePreReplaceBackup
            )
        }
    }

    /// What the archive actually contains, including what it does not.
    ///
    private static func exportSuccessMessage(recordCount: Int, result: KudosBackupArchiveExportResult?) -> String {
        var parts = ["\(recordCount.formatted()) Library works were included in the backup."]
        if let result, let warning = KudosBackupOriginalFiles.exportWarning(for: result.omittedOriginalTitles) {
            parts.append(warning)
        }
        let missingAssets = result?.skippedOtherAssetCount ?? 0
        if missingAssets > 0 {
            let subject = missingAssets == 1 ? "file was" : "files were"
            parts.append("\(missingAssets.formatted()) \(subject) unreadable and left out. "
                + "You may need to download or import the missing files again after restoring "
                + "this backup.")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: Backup export / import

    private func exportBackup() {
        guard !isPreparingBackupExport else { return }
        let plan: KudosBackupExportPlan
        do {
            plan = try KudosBackupService.makeExportPlan(
                works: works,
                bookmarks: bookmarks,
                fonts: customFonts,
                collections: collections,
                readingQueues: readingQueues,
                annotations: readingAnnotations,
                savedSearches: savedSearches,
                readingSessions: readingSessions,
                readingFavorites: readingFavorites,
                fandomReadWatermarks: fandomReadWatermarks,
                followedTags: followedTags,
                tagAliases: tagAliases,
                chapterUpdateEvents: InsightsEventStore.snapshot(ChapterUpdateEvent.self, in: context),
                ownAO3ActionEvents: InsightsEventStore.snapshot(OwnAO3ActionEvent.self, in: context),
                tombstones: syncTombstones
            )
        } catch {
            backupNotice = SettingsNotice(
                title: "Couldn't Create Backup",
                message: error.localizedDescription
            )
            return
        }

        // The archive streams to a temp file off the main actor — constant
        // memory and no UI stall, however large the library is. The exporter
        // sheet is presented only once the file is complete.
        //
        // The temp file is given the name the user should see in the save
        // sheet, because the item-based `fileExporter` takes the presented
        // filename from the exported file's URL — `defaultFilename:` below is
        // not consulted for it. The UUID therefore lives in a wrapping
        // *directory* rather than in the filename, so concurrent or same-day
        // exports still can't collide while the file itself stays readable.
        let exportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KudosBackupExport-\(UUID().uuidString)", isDirectory: true)
        let destination = exportDirectory
            .appendingPathComponent("Kudos Backup \(Self.backupDateFormatter.string(from: Date()))")
            .appendingPathExtension("kudosbackup")
        do {
            try FileManager.default.createDirectory(
                at: exportDirectory, withIntermediateDirectories: true
            )
        } catch {
            backupNotice = SettingsNotice(
                title: "Couldn't Create Backup",
                message: error.localizedDescription
            )
            return
        }
        isPreparingBackupExport = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try KudosBackupService.writeArchive(plan, to: destination) }
            }.value
            isPreparingBackupExport = false
            switch result {
            case let .success(export):
                backupExportResult = export
                backupExportURL = destination
                exportingBackup = true
            case let .failure(error):
                backupNotice = SettingsNotice(
                    title: "Couldn't Create Backup",
                    message: error.localizedDescription
                )
            }
        }
    }

    private func cleanUpBackupExportFile() {
        if let url = backupExportURL {
            // Removes the per-export wrapping directory, not just the archive
            // inside it (see `exportBackup()`), so nothing is left behind in tmp.
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        backupExportURL = nil
    }

    private func importBackup(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            // Keep the security scope alive across the confirm UI; the
            // execute Task captures the same helper so access is not dropped
            // when `@State` is niled at the start of restore.
            let scoped = SecurityScopedURL(url)
            let manifest = try KudosBackupContents.preConfirmManifest(from: scoped.url)
            let identity = try KudosBackupContents.sourceIdentity(
                of: scoped.url,
                manifest: manifest
            )
            pendingImport = PendingBackupImport(
                scopedURL: scoped,
                manifest: manifest,
                identity: identity
            )
            // Presenting is `pendingImport` being non-nil — one sheet, which
            // asks the question and owns Replace's gate as its second step.
        } catch {
            pendingImport = nil
            backupNotice = SettingsNotice(
                title: "Couldn't Read Backup",
                message: error.localizedDescription
            )
        }
    }

    /// Posts a backup alert from inside the confirmation alert's own button.
    ///
    /// Through a `Task` for exactly the reason the success path is — see below.
    /// A notice assigned synchronously from that button races the confirmation
    /// alert's dismissal, SwiftUI drops the second presentation, and the failure
    /// becomes as silent as the bug this whole path exists to report. Yielding
    /// once lets the confirmation finish dismissing first.
    private func postBackupNotice(_ title: String, _ message: String) {
        Task { @MainActor in
            backupNotice = SettingsNotice(title: title, message: message)
        }
    }

    /// Runs the merge and reports what changed.
    ///
    /// Deliberately hops through a `Task` before doing any work. The call site
    /// is the confirmation alert's own button, and setting `backupNotice`
    /// straight from there raced that alert's dismissal — SwiftUI dropped the
    /// second presentation, so the "Backup Imported" summary silently never
    /// appeared and an import looked like it had done nothing. Yielding once
    /// lets the confirmation finish dismissing, after which the result alert
    /// presents reliably. The hop also gives the progress indicator on the
    /// Import row a chance to render before the merge begins.
    private func restorePendingBackup(mode: BackupImportMode = .merge) {
        let pending = pendingImport
        pendingImport = nil
        guard let pending else {
            // Never silent. Returning empty-handed here is precisely how a
            // failed restore looked like a no-op: the reader tapped Restore,
            // nothing happened, and nothing said why.
            postBackupNotice(
                "Couldn't Import Backup",
                "Kudos lost track of the backup you chose before the restore "
                    + "began. Pick the file again."
            )
            return
        }
        guard PersistenceOperationGate.begin(.backupImport) else {
            postBackupNotice(
                "Import Already Busy",
                "Kudos is already running "
                    + "\(PersistenceOperationGate.active?.title ?? "another persistence operation")."
            )
            return
        }
        importActivity.begin()
        Task { @MainActor in
            // Hold the security scope open for the duration of the read+restore.
            // Clearing `@State` above would otherwise drop the last reference
            // and stop access before `readForConfirmedImport` runs.
            let scopedURL = pending.scopedURL
            defer {
                _ = scopedURL
                PersistenceOperationGate.end(.backupImport)
                importActivity.end()
            }
            do {
                let backup = try KudosBackupContents.readForConfirmedImport(
                    from: scopedURL.url,
                    expectedIdentity: pending.identity,
                    manifest: pending.manifest
                )
                let summary = try await KudosBackupService.restoreFile(
                    backup, into: context, mode: mode
                )
                if mode != .replaceLibrary {
                    applyRestoredTheme(pending.manifest.settings)
                }
                let verb = mode == .replaceLibrary ? "Replaced" : "Merged"
                let title = mode == .replaceLibrary ? "Library Replaced" : "Backup Imported"
                let conflictMessage = summary.conflictMessage
                importActivity.notice = SettingsNotice(
                    title: title,
                    message: "\(verb) into your library.\n\(summary.changeMessage)"
                        + (conflictMessage.isEmpty ? "" : "\n\n\(conflictMessage)")
                )
            } catch {
                importActivity.notice = SettingsNotice(
                    title: "Couldn't Import Backup",
                    message: error.localizedDescription
                )
            }
        }
    }

    /// Writes a copy of the current library so Replace can be undone by importing
    /// that file. Returns a user-visible filename or the error to show.
    ///
    /// **This is the only undo a Replace has**, so it is written defensively:
    ///
    /// - The name carries a time, not just a date, and the write refuses to
    ///   overwrite. It used to be `yyyy-MM-dd` written with plain `.atomic`, so
    ///   *opening* the Replace sheet a second time on the same day — this runs
    ///   from `onAppear`, and cancelling still ran it — silently wrote the
    ///   ALREADY-REPLACED library over the original copy. The one file that
    ///   could undo the first replace was destroyed by considering a second.
    /// - It retries. A single failure is not proof that the disk cannot take a
    ///   copy, and the alternative to a copy is an unrecoverable replace.
    ///
    /// `PreReplaceBackupNaming` owns the naming so it can be tested without a
    /// SwiftUI view.
    /// The file is written off the main actor: it holds every EPUB, HTML copy and picture. Each
    /// opening of Replace makes a new one, since the library can have changed, and then takes
    /// away the one made for the same import before: nothing has been replaced in between.
    private func makePreReplaceBackup() async -> Result<String, any Error> {
        let earlier = undoCopy
        let importID = pendingImport?.id
        let writing = Task { @MainActor in
            let old = await earlier?.writing.value
            let new = await writePreReplaceBackup()
            guard earlier?.importID == importID, case let .success(url)? = old else { return new }
            // No room for a second one, say: the first still undoes the Replace.
            guard case .success = new else { return .success(url) }
            try? FileManager.default.removeItem(at: url)
            return new
        }
        undoCopy = (importID, writing)
        return await writing.value.map(\.lastPathComponent)
    }

    private func writePreReplaceBackup() async -> Result<URL, any Error> {
        var lastError: (any Error)?
        for attempt in 0 ..< PreReplaceBackupNaming.attemptLimit {
            do {
                let plan = try KudosBackupService.makeExportPlan(
                    works: works,
                    bookmarks: bookmarks,
                    fonts: customFonts,
                    collections: collections,
                    readingQueues: readingQueues,
                    annotations: readingAnnotations,
                    savedSearches: savedSearches,
                    readingSessions: readingSessions,
                    readingFavorites: readingFavorites,
                    fandomReadWatermarks: fandomReadWatermarks,
                    followedTags: followedTags,
                    tagAliases: tagAliases,
                    chapterUpdateEvents: InsightsEventStore.snapshot(ChapterUpdateEvent.self, in: context),
                    ownAO3ActionEvents: InsightsEventStore.snapshot(OwnAO3ActionEvent.self, in: context),
                    tombstones: syncTombstones
                )
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                let url = PreReplaceBackupNaming.url(in: docs, at: Date(), attempt: attempt)
                // Staged, then moved into place.
                //
                // This used to be `write(options: [.atomic, .withoutOverwriting])`,
                // which looks like it gives both guarantees and in fact gives
                // neither: Foundation TRAPS on that combination — "withoutOverwriting
                // is not supported with atomic" — so the one path that exists to
                // protect the only undo a Replace has would have taken the app down
                // instead of writing a copy.
                //
                // `writeArchive` streams to a scratch name, as Export does, and removes what it
                // has written when it fails. `moveItem` refuses an existing destination, so even
                // two attempts inside the same second cannot clobber each other.
                let staged = FileManager.default.temporaryDirectory
                    .appendingPathComponent(
                        "\(UUID().uuidString).\(PreReplaceBackupNaming.fileExtension)"
                    )
                try await Task.detached(priority: .userInitiated) {
                    _ = try KudosBackupService.writeArchive(plan, to: staged)
                }.value
                do {
                    try FileManager.default.moveItem(at: staged, to: url)
                } catch {
                    try? FileManager.default.removeItem(at: staged)
                    throw error
                }
                return .success(url)
            } catch {
                lastError = error
            }
        }
        return .failure(lastError ?? CocoaError(.fileWriteUnknown))
    }

    private func applyRestoredTheme(_ settings: KudosBackupSettings) {
        themeManager.matchAppAndReader = false
        themeManager.appTheme = ReaderTheme(rawValue: settings.appTheme) ?? .light
        themeManager.readerTheme = ReaderTheme(rawValue: settings.readerTheme) ?? .light
        themeManager.matchAppAndReader = settings.matchAppReaderTheme
        // Replace-mode restores never reach here, same as the themes above.
        // `apply` skips an absent key and `#990000`. Assigning either here
        // would write it back through `accentHex`.
        if let accentColorHex = settings.accentColorHex,
           !ThemeManager.isLegacyUnchosenAccent(accentColorHex) {
            themeManager.accentHex = accentColorHex
        }
    }

    private static let backupDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
}

/// The detail line under the Sync Folder summary row, from what
/// `FolderSyncService.snapshot()` already holds.
enum BackupSyncSummary {
    static func detail(_ sync: FolderSyncSnapshot) -> String {
        guard sync.isConnected else { return "No folder connected" }
        let name = sync.folderDisplayName
        guard let date = sync.lastSyncAt else { return name.isEmpty ? "Not synced yet" : "\(name) · Not synced yet" }
        let synced = "Synced \(WorkStat.displayDate(date, time: .shortened))"
        return name.isEmpty ? synced : "\(name) · \(synced)"
    }
}

/// Title with a trailing status and a secondary line; stacks at accessibility sizes.
struct SettingsRowSummary: View {
    let title: String
    let status: String
    let detail: String

    var body: some View {
        LabeledContent {
            Text(status)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondaryInk)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct BackupSettingsSection: View {
    var isPreparingExport = false
    var isImporting = false
    let onExport: () -> Void
    let onImport: () -> Void

    static let footerText =
        "A .kudosbackup holds your works, progress, tags, queues, collections and fonts. "
        + "Importing merges by default; you can replace your library instead, after a preview "
        + "and an undo copy. Your AO3 sign-in is never included."

    /// The rest of what is in the file, for whoever passes it on.
    static var alsoHeld: String {
        " The file also has your unsaved writing and mail updates"
            + (AO3HTMLLibraryGate.isEnabled ? ", and HTML downloads with their pictures." : ".")
    }

    private var isBusy: Bool {
        isPreparingExport || isImporting
    }

    var body: some View {
        Section {
            Button(action: onExport) {
                HStack(spacing: 12) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.body)
                        .foregroundStyle(.accentInk)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text("Export Backup…")
                        .foregroundStyle(.accentInk)
                    if isPreparingExport {
                        Spacer()
                        ProgressView().accentFill()
                    }
                }
            }
            .disabled(isBusy)
            .accessibilityLabel("Export Backup…")
            Button(action: onImport) {
                HStack(spacing: 12) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.body)
                        .foregroundStyle(.accentInk)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    Text("Import Backup…")
                        .foregroundStyle(.accentInk)
                    if isImporting {
                        Spacer()
                        ProgressView().accentFill()
                    }
                }
            }
            .disabled(isBusy)
            .accessibilityLabel("Import Backup…")
            // A full-width bar while either side is working. Indeterminate on
            // purpose: neither `writeArchive` nor `restore` reports per-record
            // progress today, and a bar that invented a percentage would be
            // lying about how far along the merge actually is.
            if isBusy {
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel(isImporting ? "Importing backup" : "Preparing backup")
                    .accentFill()
            }
        } header: {
            Text("Backup file")
        } footer: {
            Text(Self.footerText + Self.alsoHeld)
        }
    }
}
