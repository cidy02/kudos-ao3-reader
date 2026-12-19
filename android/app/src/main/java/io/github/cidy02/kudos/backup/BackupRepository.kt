package io.github.cidy02.kudos.backup

import androidx.room.withTransaction
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.local.entity.CollectionWorkCrossRef
import io.github.cidy02.kudos.data.local.entity.QueueTagCrossRef
import io.github.cidy02.kudos.data.local.entity.TagEntity
import io.github.cidy02.kudos.data.local.entity.WorkTagCrossRef
import io.github.cidy02.kudos.data.local.entity.toDomain
import io.github.cidy02.kudos.data.local.entity.toEntity
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.FileWriteResult
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.works.WorkConversionRecord
import io.github.cidy02.kudos.works.WorkIdentityIndex
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkSearchIndex
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject

/**
 * Captures the local library into a `.kudosbackup` ZIP and restores
 * from SAF-picked archives. Session/cookie stores are never read or written.
 */
class BackupRepository(
    private val database: KudosDatabase,
    private val workFileStore: WorkFileStore,
    private val fontFileStore: FontFileStore,
    private val settingsRepository: SettingsRepository,
    private val persistenceGate: PersistenceGate,
    private val clock: () -> Instant = { Instant.now() },
    private val uuidFactory: () -> String = { UUID.randomUUID().toString() },
    private val appVersion: String = "0.1.0",
    private val pronunciationStore: io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore =
        io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore(workFileStore.worksDirectory.parent.toFile()),
    private val cacheDirectory: File? = null,
    /** DATA-6: the editor's recovery folder (`filesDir/WritingTextRecovery`), carried as `writingRecovery`. */
    private val writingRecovery: io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery =
        io.github.cidy02.kudos.network.ao3.writing.recovery.WritingTextRecovery.inFilesDir(
            workFileStore.worksDirectory.parent ?: workFileStore.worksDirectory
        )
) {
    private val lastImportedManifestStore = SyncLastManifestStore(
        workFileStore.worksDirectory.parent ?: workFileStore.worksDirectory
    )
    private val pendingImportManifestStore = SyncLastManifestStore(
        workFileStore.worksDirectory.parent ?: workFileStore.worksDirectory,
        fileName = PENDING_IMPORT_MANIFEST_FILE
    )
    init {
        val legacy = SyncLastManifestStore(
            workFileStore.worksDirectory.parent ?: workFileStore.worksDirectory,
            fileName = "backup-last-manifest.json"
        )
        if (lastImportedManifestStore.load() == null) {
            legacy.load()?.let(lastImportedManifestStore::save)
        }
        if (lastImportedManifestStore.load() != null) legacy.clear()
    }

    internal fun lastImportedManifestJson(): JsonObject? = lastImportedManifestStore.load()
    val metadataCheck = SyncMetadataCheck(now = clock) {
        persistenceGate.withLock {
            withContext(Dispatchers.IO) {
                val manifest = captureLibrarySnapshot(includeWritingRecovery = false)
                    .toV2Manifest(exportedAt = clock(), appVersion = appVersion)
                BackupValidator.validateManifest(manifest, now = clock())
            }
        }
    }

    fun suggestedExportFileName(now: Instant = clock()): String {
        val day = DateTimeFormatter.ofPattern("yyyy-MM-dd")
            .withZone(ZoneOffset.systemDefault())
            .format(now)
        return "Kudos-$day.kudosbackup"
    }

    // Gated so a manual export/import can never race a background folder sync
    // (SyncRepository.runSync -> this) writing the same local state.
    suspend fun exportV2ZipBytes(): ByteArray = exportV2Zip().bytes

    /** The archive in memory: tests and small libraries. The app streams to a file ([exportV2ZipToFile]). */
    suspend fun exportV2Zip(): BackupExportResult {
        val output = java.io.ByteArrayOutputStream()
        val result = exportV2ZipTo(output)
        val bytes = output.toByteArray()
        return result.copy(bytes = bytes, archiveSize = bytes.size.toLong())
    }

    /**
     * iOS `exportBackup()` / `writeArchive`: the archive is streamed to [destination] (a file in the app's
     * cache) and the system's file picker copies it from there, so no EPUB or original is ever held in
     * memory. A failure removes the partial file. [durable] forces the bytes to the disk before this
     * returns (the Replace undo copy: a crash just after Replace must not leave it empty).
     */
    suspend fun exportV2ZipToFile(
        destination: File,
        durable: Boolean = false
    ): BackupExportResult = withContext(Dispatchers.IO) {
        try {
            val file = java.io.FileOutputStream(destination)
            val result = java.io.BufferedOutputStream(file).use { output ->
                exportV2ZipTo(output).also {
                    output.flush()
                    if (durable) file.fd.sync()
                }
            }
            result.copy(archiveSize = destination.length())
        } catch (error: Throwable) {
            destination.delete()
            throw error
        }
    }

    private suspend fun exportV2ZipTo(output: java.io.OutputStream): BackupExportResult = persistenceGate.withLock {
        withContext(Dispatchers.IO) {
            val snapshot = captureLibrarySnapshot()
            val titles = snapshot.works.associate { BackupPaths.normalizeIdForComparison(it.id) to it.title.ifBlank { it.id } }
            val epubFiles = linkedMapOf<String, BackupExportAsset>()
            val omittedBooks = mutableListOf<String>()
            snapshot.works.forEach { work ->
                if (!work.hasEpub) return@forEach
                val asset = BackupExportAsset.of(workFileStore.workEpubPath(work.id))
                if (asset != null) {
                    epubFiles[BackupPaths.normalizeIdForComparison(work.id)] = asset
                } else {
                    omittedBooks += work.title.ifBlank { work.id }
                }
            }
            val fontFiles = linkedMapOf<String, ByteArray>()
            val omittedFonts = mutableListOf<String>()
            snapshot.fonts.forEach { font ->
                val bytes = fontFileStore.readFont(font.fileName)
                if (bytes != null && bytes.isNotEmpty()) {
                    fontFiles[font.fileName] = bytes
                } else {
                    omittedFonts += font.name.ifBlank { font.fileName }
                }
            }
            val originalFiles = linkedMapOf<String, BackupExportAsset>()
            val omittedOriginals = mutableListOf<String>()
            snapshot.works.forEach { work ->
                try {
                    originalFiles += originalSourcesOf(work.id)
                } catch (error: IOException) {
                    omittedOriginals += work.title.ifBlank { work.id }
                }
            }
            val skipped = BackupExporter.writeV2(
                manifest = snapshot.toV2Manifest(exportedAt = clock(), appVersion = appVersion),
                epubs = epubFiles,
                fonts = fontFiles,
                originals = originalFiles,
                output = output,
                baseManifestJson = lastImportedManifestStore.load()
            )
            // A file that went away after it was planned (iOS `skippedEntries`).
            skipped.forEach { path ->
                val name = path.substringAfter('/')
                when {
                    path.startsWith("${BackupPaths.WORKS_DIRECTORY}/") ->
                        omittedBooks += titles[BackupPaths.normalizeIdForComparison(name.removeSuffix(".epub"))]
                            ?: name
                    path.startsWith("${BackupPaths.ORIGINALS_DIRECTORY}/") -> {
                        val original = BackupPaths.parseOriginalFileName(name)
                        // A skipped record follows its skipped document: one title, once.
                        if (original != null && !original.second) {
                            omittedOriginals += titles[BackupPaths.normalizeIdForComparison(original.first)] ?: name
                        }
                    }
                }
            }
            BackupExportResult(
                ByteArray(0),
                omittedBooks,
                omittedFonts,
                pronunciationsUnreadable = snapshot.pronunciationsUnreadable,
                omittedOriginalTitles = omittedOriginals.sorted()
            )
        }
    }

    /**
     * Import a ZIP archive (bytes from SAF). Default is [BackupImportMode.RECONCILE]
     * (folder-sync LWW). File Merge uses [BackupImportMode.MERGE] (add-only).
     * [BackupImportMode.REPLACE_LIBRARY] replaces the library data carried by
     * the snapshot without persisting the file's tombstones.
     */
    suspend fun importV2ZipBytes(
        bytes: ByteArray,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        admit: suspend () -> Boolean = { true }
    ): BackupRestoreSummary = importV2ZipInternal(
        { BackupImporter.importV2Zip(bytes, cacheDirectory) }, mode, admit, replacePassthroughStore = false
    )

    /**
     * Import a `.kudosbackup` file in place (a cached copy of what the picker returned). Only its
     * manifest and fonts are read up front; each EPUB and original is read when it is checked and
     * when it is installed (iOS `KudosBackupContents.read(from:)`).
     */
    suspend fun importV2ZipFile(
        file: File,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        admit: suspend () -> Boolean = { true }
    ): BackupRestoreSummary = importV2ZipFileInternal(file, mode, admit, replacePassthroughStore = false)

    internal suspend fun importV2ZipBytesReplacingStore(
        bytes: ByteArray,
        admit: suspend () -> Boolean = { true },
        folderUri: String? = null
    ): BackupRestoreSummary = importV2ZipInternal(
        open = { BackupImporter.importV2Zip(bytes, cacheDirectory) },
        mode = BackupImportMode.RECONCILE,
        admit = admit,
        replacePassthroughStore = true,
        folderUri = folderUri
    )

    internal suspend fun importV2ZipFileReplacingStore(
        file: File,
        admit: suspend () -> Boolean = { true },
        folderUri: String? = null
    ): BackupRestoreSummary = importV2ZipFileInternal(
        file, BackupImportMode.RECONCILE, admit, replacePassthroughStore = true, folderUri = folderUri
    )

    private suspend fun importV2ZipFileInternal(
        file: File,
        mode: BackupImportMode,
        admit: suspend () -> Boolean,
        replacePassthroughStore: Boolean,
        folderUri: String? = null
    ): BackupRestoreSummary {
        var opened: BackupImporter.OpenedBackup? = null
        try {
            return importV2ZipInternal(
                { BackupImporter.openV2Zip(file, cacheDirectory).also { opened = it }.pack },
                mode, admit, replacePassthroughStore, folderUri
            )
        } finally {
            opened?.close()
        }
    }

    private suspend fun importV2ZipInternal(
        open: () -> KudosBackupPackage,
        mode: BackupImportMode,
        admit: suspend () -> Boolean,
        replacePassthroughStore: Boolean,
        folderUri: String? = null
    ): BackupRestoreSummary = persistenceGate.withLock {
        if (!admit()) throw ImportDeclined()
        withContext(Dispatchers.IO) {
            val pack = open()
            prepareForImport(mode)
            val current = captureLibrarySnapshot(
                pack.fontFilesByFileName.keys, pack.fontFilesByFileName, includeWritingRecovery = false
            )
            val merge = mergePackage(current, pack, mode)
            val overlaysBefore = overlaysBeforeReplace(mode)
            withOverlaysAside(mode) {
                applyMergeResultLocked(
                    merge, pack.originalFilesByName, fromSync = replacePassthroughStore,
                    settingsFromSync = replacePassthroughStore
                )
            }.let { summary ->
                val withReadFailures = summary.copy(
                    failedOriginalIds = summary.failedOriginalIds + pack.unreadableOriginalIds
                )
                recordAfterCommit(withReadFailures) {
                    recordImportedManifest(pack.rawManifestJson, mode, replacePassthroughStore, folderUri, overlaysBefore)
                }
            }
        }
    }

    suspend fun importPackage(
        pack: KudosBackupPackage,
        mode: BackupImportMode = BackupImportMode.RECONCILE,
        normalizeQueuePreservation: Boolean = true,
        admit: suspend () -> Boolean = { true },
        /** True for the Library Sync Folder: settings and corrections then go by recency (T-541). */
        fromSync: Boolean = false
    ): BackupRestoreSummary = persistenceGate.withLock {
        if (!admit()) throw ImportDeclined()
        withContext(Dispatchers.IO) {
            BackupFontValidator.validate(pack.fontFilesByFileName, cacheDirectory)
            prepareForImport(mode)
            val current = captureLibrarySnapshot(
                pack.fontFilesByFileName.keys, pack.fontFilesByFileName, includeWritingRecovery = false
            )
            val merge = mergePackage(current, pack, mode, normalizeQueuePreservation)
            val overlaysBefore = overlaysBeforeReplace(mode)
            withOverlaysAside(mode) {
                applyMergeResultLocked(merge, pack.originalFilesByName, settingsFromSync = fromSync)
            }.let { summary ->
                recordAfterCommit(summary) {
                    recordImportedManifest(pack.rawManifestJson, mode, overlaysBefore = overlaysBefore)
                }
            }
        }
    }

    /**
     * Replace changes the whole library, so the old library's opaque data must not outlive it. Both
     * overlays are set aside by rename before the Room transaction; once it commits the asides are
     * deleted and the new overlays written, and if it fails the asides go back. A crash in between
     * leaves only asides, which the next start deletes (opaque fields lost, as before A-541, never
     * paired with the wrong works).
     */
    private suspend fun <T> withOverlaysAside(mode: BackupImportMode, apply: suspend () -> T): T {
        if (mode != BackupImportMode.REPLACE_LIBRARY) return apply()
        val stores = listOf(lastImportedManifestStore, pendingImportManifestStore)
        val staged = mutableListOf<SyncLastManifestStore>()
        try {
            stores.forEach { it.setAside(); staged += it }
            afterOverlaysStaged?.invoke()
            return apply().also { stores.forEach { it.dropAside() } }
        } catch (error: Throwable) {
            // Safe to put back only if the new overlays were never written; they are written after this.
            // A cancellation can surface after Room committed (withTransaction's prompt cancellation),
            // so it drops the asides instead: opaque fields lost, as before A-541, never put over new works.
            if (error is kotlinx.coroutines.CancellationException) {
                staged.forEach { runCatching { it.dropAside() } }
            } else {
                staged.forEach { runCatching { it.restoreAside() } }
            }
            throw error
        }
    }

    /** The library has committed: a failed overlay write must not read as a failed import. */
    private suspend fun recordAfterCommit(summary: BackupRestoreSummary, record: suspend () -> Unit): BackupRestoreSummary {
        try {
            record()
            return summary
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            android.util.Log.w("BackupRepository", "Opaque manifest data was not saved after the import committed", error)
            return summary.copy(opaqueDataNotSaved = true)
        }
    }

    /** The two overlays as they were before a Replace sets them aside (DATA-6 keeps their data files). */
    private class OverlaysBefore(val last: JsonObject?, val pending: JsonObject?)

    private fun overlaysBeforeReplace(mode: BackupImportMode): OverlaysBefore? =
        if (mode != BackupImportMode.REPLACE_LIBRARY) null else runCatching {
            OverlaysBefore(lastImportedManifestStore.load(), pendingImportManifestStore.load())
        }.getOrNull()

    private suspend fun recordImportedManifest(
        rawJson: JsonObject?,
        mode: BackupImportMode,
        replacePassthroughStore: Boolean = false,
        folderUri: String? = null,
        overlaysBefore: OverlaysBefore? = null
    ) {
        val connectedFolderUri = folderUri ?: settingsRepository.settings.first().sync.folderUri
        // A folder's Kudos.kudosbackup: the sync saves its cache itself, after it publishes.
        if (replacePassthroughStore) return
        val keepFolderTag = connectedFolderUri?.takeIf { lastImportedManifestStore.belongsToFolder(it) }
        // A manual import belongs to this device's library: its pending overlay is never
        // tagged, and a tag left by an older build is dropped in the same save (data kept).
        if (mode == BackupImportMode.REPLACE_LIBRARY) {
            if (rawJson != null) {
                val now = clock()
                lastImportedManifestStore.save(
                    carryDocumentsAcrossReplace(rawJson, overlaysBefore?.last, now), folderUri = keepFolderTag
                )
                pendingImportManifestStore.save(
                    carryDocumentsAcrossReplace(rawJson, overlaysBefore?.pending, now), clearStaleFolderTag = true
                )
            } else {
                lastImportedManifestStore.clear()
                pendingImportManifestStore.clear()
            }
        } else if (rawJson != null) {
            // Load, merge and save under the store lock, so no other save lands in between.
            lastImportedManifestStore.update(folderUri = keepFolderTag) { mergeImportedManifestJson(rawJson, it) }
            pendingImportManifestStore.update(clearStaleFolderTag = true) { mergeImportedManifestJson(rawJson, it) }
        }
    }

    internal companion object {
        /** Test hook: runs after the overlays are set aside and before the Room transaction. */
        internal var afterOverlaysStaged: (() -> Unit)? = null

        internal const val PENDING_IMPORT_MANIFEST_FILE = "sync-pending-import-manifest.json"
    }

    private suspend fun prepareForImport(mode: BackupImportMode) {
        // Replace does not need signed local suppressors. Leave migration to launch or
        // reconcile so a failed Replace cannot change tombstones before its transaction.
        if (mode == BackupImportMode.REPLACE_LIBRARY) {
            recoverReplaceFiles()
        } else {
            TombstoneLocalMigration.runIfNeeded(database, settingsRepository)
        }
    }

    internal fun applyPronunciations(
        corrections: io.github.cidy02.kudos.reader.speech.PronunciationCorrections,
        fromSync: Boolean = false,
        archiveDate: Instant? = null
    ) {
        pronunciationStore.apply(corrections, fromSync = fromSync, archiveDate = archiveDate, now = clock())
    }

    internal suspend fun recoverInterruptedReplace() = persistenceGate.withLock {
        recoverReplaceFiles()
    }

    private suspend fun recoverReplaceFiles() = withContext(Dispatchers.IO) {
        BackupFileUndo.recover(
            workFileStore.worksDirectory, fontFileStore.fontsDirectory, workFileStore.originalsDirectory
        )
        // Asides left by a Replace that died: Room's state is not cheaply known, so they are dropped.
        lastImportedManifestStore.dropAside()
        pendingImportManifestStore.dropAside()
    }

    /**
     * The original and its record under the names iOS uses, as files to stream, or an omission to report.
     * An original past the per-entry limit is an omission, as it always was here (iOS refuses the export).
     */
    internal suspend fun originalSourcesOf(workId: String): Map<String, BackupExportAsset> = withContext(Dispatchers.IO) {
        val file = workFileStore.originalFile(workId)
        val record = workFileStore.conversionRecordPath(workId)
        if (file == null) {
            if (Files.exists(record)) throw IOException("Original is missing for $workId")
            return@withContext emptyMap()
        }
        val extension = file.fileName.toString().substringAfterLast('.', "")
        val name = BackupPaths.iosOriginalFileName(workId, extension)
        val source = BackupExportAsset.of(file) ?: throw IOException("Original is empty for $workId")
        if (source.size > BackupLimits.MAX_ENTRY_BYTES) throw IOException("Cannot read ${file.fileName}")
        buildMap {
            put(name, source)
            // The source is useful even if its record cannot be read.
            val recordSource = BackupExportAsset.of(record)
            if (recordSource != null && recordSource.size <= BackupLimits.MAX_ENTRY_BYTES) {
                put(BackupPaths.iosConversionRecordFileName(workId), recordSource)
            } else if (Files.exists(record)) {
                android.util.Log.w("BackupRepository", "An original's conversion record could not be read")
            }
        }
    }

    private fun readOriginalAsset(path: java.nio.file.Path): ByteArray {
        if (!Files.isRegularFile(path) || Files.size(path) > BackupLimits.inMemoryEntryLimit()) {
            throw IOException("Cannot read ${path.fileName}")
        }
        return Files.readAllBytes(path)
    }

    /** Restore folder assets even when this device already merged the manifest. */
    internal suspend fun importOriginalFiles(
        manifest: KudosBackupManifest,
        files: Map<String, ByteArray>,
        admit: suspend () -> Boolean = { true }
    ): Set<String> = persistenceGate.withLock {
        if (!admit()) throw ImportDeclined()
        val works = database.workDao().getAllIncludingDeleted().map { it.toDomain() }
        val identity = WorkIdentityIndex.snapshot(works)
        val remap = manifest.works.mapNotNull { archived ->
            identity.existingWork(archived.ao3WorkID?.toLong(), archived.sourceURL, archived.id)
                ?.let { BackupPaths.normalizeIdForComparison(archived.id) to it.id }
        }.toMap()
        restoreOriginals(files, remap, fromSync = true).failed
    }

    private data class OriginalRestore(val failed: Set<String>, val deferred: Set<String>)

    private suspend fun restoreOriginals(
        files: Map<String, ByteArray>,
        workIdRemap: Map<String, String>,
        blockedWorkIds: Set<String> = emptySet(),
        expectedWorks: Map<String, SavedWork> = emptyMap(),
        captured: BackupLibrarySnapshot? = null,
        fileUndo: BackupFileUndo? = null,
        fromSync: Boolean = false
    ): OriginalRestore {
        val failed = mutableSetOf<String>()
        val deferred = mutableSetOf<String>()
        BackupPaths.groupOriginalFiles(files.keys).forEach { (archivedId, entries) ->
            val workId = workIdRemap[archivedId] ?: return@forEach
            suspend fun restore(undo: BackupFileUndo) = database.withTransaction {
                val entity = database.workDao().getById(workId)
                val local = workFileStore.originalFile(workId)
                val originalRemoved = captured != null && workId in captured.originalWorkIds && local == null
                val downloadRemoved = captured != null && workId in captured.epubWorkIds &&
                    !workFileStore.workEpubExists(workId)
                val recordPath = workFileStore.conversionRecordPath(workId)
                val hasRecord = Files.isRegularFile(recordPath)
                if (workId in blockedWorkIds || entity == null || originalRemoved || downloadRemoved ||
                    (entity.isDeleted && expectedWorks[workId]?.isDeleted == false) ||
                    (captured != null && workId in captured.conversionRecordWorkIds && !hasRecord)
                ) {
                    deferred += workId
                    if (fromSync) failed += archivedId
                    return@withTransaction
                }
                if (local != null && !fromSync && hasRecord) return@withTransaction
                val recordBytes = entries.record?.let(files::getValue)
                val incoming = WorkConversionRecord.decode(recordBytes)
                val localRecord = WorkConversionRecord.decode(workFileStore.readConversionRecord(workId))
                val newer = incoming != null && localRecord != null && incoming.convertedAt > localRecord.convertedAt
                if (local != null && fromSync && incoming != null && localRecord != null &&
                    localRecord.convertedAt > incoming.convertedAt
                ) {
                    if (archivedId != workId) readOriginalAsset(local)
                    return@withTransaction
                }

                val name = entries.documentName(archivedId, incoming)
                if (name == null) {
                    if (entries.documents.isNotEmpty() || fromSync) throw IOException("No unambiguous original for $archivedId")
                    if (!hasRecord && recordBytes != null) {
                        undo.beforeWrite(recordPath, keepInPlace = true)
                        workFileStore.writeConversionRecordAtomically(recordPath, recordBytes)
                    }
                    return@withTransaction
                }
                val bytes = files.getValue(name)
                if (local != null) {
                    val identical = Files.size(local) == bytes.size.toLong() &&
                        Files.newInputStream(local).use { it.hasExactly(bytes) }
                    if (identical) {
                        if (recordBytes != null && (!hasRecord || (fromSync && incoming != null && (localRecord == null || newer))) &&
                            workFileStore.readConversionRecord(workId)?.contentEquals(recordBytes) != true
                        ) {
                            undo.beforeWrite(recordPath, keepInPlace = true)
                            workFileStore.writeConversionRecordAtomically(recordPath, recordBytes)
                        }
                        return@withTransaction
                    }
                    if (!fromSync || !newer) {
                        if (fromSync && archivedId != workId) throw IOException("Cannot order originals for $archivedId")
                        if (captured != null && workId !in captured.originalWorkIds) deferred += workId
                        return@withTransaction
                    }
                }
                val staged = workFileStore.stageOriginal(bytes)
                try {
                    workFileStore.installOriginal(
                        workId, name.substringAfterLast('.'), staged, recordBytes, undo,
                        clearMissingRecord = !fromSync
                    )
                } finally {
                    workFileStore.discardStagedOriginal(staged)
                }
            }
            try {
                if (fileUndo != null) restore(fileUndo) else workFileStore.withFileUndo { restore(it) }
            } catch (error: IOException) {
                // Replace already promises to roll back every asset on failure.
                if (fileUndo != null) throw error
                failed += archivedId
                android.util.Log.w("BackupRepository", "An imported original in this backup could not be restored", error)
            }
        }
        return OriginalRestore(failed, deferred)
    }

    private fun FileWriteResult.orThrow() {
        if (this is FileWriteResult.Failure) throw IOException(message, cause)
    }

    private suspend fun mergePackage(
        current: BackupLibrarySnapshot,
        pack: KudosBackupPackage,
        mode: BackupImportMode,
        normalizeQueuePreservation: Boolean = true
    ): BackupMergeResult {
        val trusted = TombstoneTrustStore(settingsRepository).trustedPublicKeys()
        val result = BackupMergeService.merge(
            current = current,
            backup = pack,
            mode = mode,
            trustedPublicKeys = trusted,
            normalizeQueuePreservation = normalizeQueuePreservation,
            cacheDirectory = cacheDirectory
        )
        // Feeds the pairing sheet's count-only unknown-signer badge. See
        // SettingsRepository.recordUnknownSignerTombstoneIds.
        settingsRepository.recordUnknownSignerTombstoneIds(
            newIds = result.unknownSignerTombstoneIds,
            adoptedIds = result.adoptedIncomingTombstoneIds
        )
        return result
    }

    suspend fun previewImport(pack: KudosBackupPackage): BackupImportPreview {
        val current = captureLibrarySnapshot(includeWritingRecovery = false)
        return BackupMergeService.preview(current, pack)
    }

    fun suggestedSafetyBackupFileName(now: Instant = clock()): String {
        val stamp = DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmmss")
            .withZone(ZoneOffset.systemDefault())
            .format(now)
        return "Kudos-before-replace-$stamp.kudosbackup"
    }

    /**
     * [includeWritingRecovery] reads every recovery copy in full (iOS `makeContents` does so for
     * each export). Only a snapshot that becomes a manifest needs them; a merge's view of the
     * library does not.
     */
    suspend fun captureLibrarySnapshot(
        incomingFontFileNames: Set<String> = emptySet(),
        incomingFontFiles: Map<String, ByteArray> = emptyMap(),
        includeWritingRecovery: Boolean = true
    ): BackupLibrarySnapshot = withContext(Dispatchers.IO) {
        val stored = captureStoredRows()
        val works = stored.works
        // iOS `KudosBackupSettings.capture`: the values, this device's edit stamps and its extras.
        val settings = settingsRepository.captureBackupSettings()
        // iOS `KudosBackupService.mayReplaceEPUB` protects preserved local files;
        // a stale false flag must not hide real bytes from that protection.
        val epubWorkIds = works
            .map { BackupPaths.normalizeIdForComparison(it.id) }
            .filter { id ->
                runCatching { Files.isRegularFile(workFileStore.workEpubPath(id)) }.getOrDefault(false)
            }
            .toSet()
        // Include orphan-but-valid local filenames in the collision set. Restore
        // must never overwrite bytes merely because their DB row is missing.
        val fontFiles = fontFileStore.readAllFontFiles(incomingFontFileNames, incomingFontFiles)

        val originalWorkIds = works.filter { workFileStore.originalFile(it.id) != null }
            .mapTo(mutableSetOf()) { it.id }
        val conversionRecordWorkIds = works.filter { workFileStore.conversionRecordExists(it.id) }
            .mapTo(mutableSetOf()) { it.id }
        // An unreadable corrections file must not block the library or be overwritten with empty data.
        val pronunciations = runCatching { pronunciationStore.load().corrections() }
        stored.copy(
            pronunciations = pronunciations.getOrDefault(io.github.cidy02.kudos.reader.speech.PronunciationCorrections()),
            pronunciationsUnreadable = pronunciations.isFailure,
            settings = settings,
            originalWorkIds = originalWorkIds,
            conversionRecordWorkIds = conversionRecordWorkIds,
            epubWorkIds = epubWorkIds,
            fontFilesByFileName = fontFiles,
            writingRecovery = if (includeWritingRecovery) BackupRecoveryCopies.capture(writingRecovery) else emptyList()
        )
    }

    /** Database reads only: safe to call inside apply's Room transaction. */
    private suspend fun captureStoredRows(): BackupLibrarySnapshot {
        // Include soft-deleted works so export carries Recently Deleted state.
        val works = database.workDao().getAllIncludingDeleted().map { it.toDomain() }
        val userTagsByWorkId = works.associate { work ->
            work.id to database.tagDao().getTagsForWork(work.id).map { it.name }
        }
        val bookmarks = database.bookmarkDao().getAll().map { it.toDomain() }
        val fonts = database.customFontDao().getAll().map { it.toDomain() }
        val collections = database.collectionDao().getAllIncludingDeleted().map { entity ->
            entity.toDomain(database.collectionDao().getWorkIdsForCollection(entity.id))
        }
        val savedSearches = database.savedSearchDao().getAll().map { it.toDomain() }
        val tombstones = database.syncTombstoneDao().getAll().map { it.toDomain() }
        val readingQueues = database.readingQueueDao().getAllQueues().map { it.toDomain() }
        val memberships = database.readingQueueDao().getAllMemberships().map { it.toDomain() }
        val annotations = database.annotationDao().getAll().map { it.toDomain() }
        val readingSessions = database.readingLogDao().getAllSessions()
        val readingFavorites = database.readingLogDao().getAllFavorites()
        val fandomReadWatermarks = database.readingLogDao().getAllWatermarks()
        val followedTags = database.followedTagDao().getAll()
        val tagAliases = database.tagAliasDao().getAll()
        val chapterUpdateEvents = database.insightsEventDao().getAllChapterUpdates()
        val ownAO3ActionEvents = database.insightsEventDao().getAllOwnActions()
        val queueSources = database.readingQueueDao().getAllSources()
        val tagNamesById = database.tagDao().getAll().associate { it.id to it.name }
        val queueTagNamesByQueueId = database.readingLogDao().getAllQueueTags()
            .groupBy({ it.queueId }, { tagNamesById[it.tagId] })
            .mapValues { (_, names) -> names.filterNotNull() }
        return BackupLibrarySnapshot(
            works = works, userTagsByWorkId = userTagsByWorkId, bookmarks = bookmarks,
            fonts = fonts, collections = collections, savedSearches = savedSearches,
            tombstones = tombstones, readingQueues = readingQueues,
            readingQueueMemberships = memberships, annotations = annotations,
            readingSessions = readingSessions, readingFavorites = readingFavorites,
            fandomReadWatermarks = fandomReadWatermarks, queueTagNamesByQueueId = queueTagNamesByQueueId,
            followedTags = followedTags, tagAliases = tagAliases,
            chapterUpdateEvents = chapterUpdateEvents, ownAO3ActionEvents = ownAO3ActionEvents,
            queueSources = queueSources
        )
    }

    internal suspend fun applyMergeResult(
        merge: BackupMergeResult,
        originalFiles: Map<String, ByteArray> = emptyMap()
    ): BackupRestoreSummary = persistenceGate.withLock {
        if (merge.mode == BackupImportMode.REPLACE_LIBRARY) recoverReplaceFiles()
        applyMergeResultLocked(merge, originalFiles)
    }

    /** Public import entry points already hold the non-reentrant gate. */
    private suspend fun applyMergeResultLocked(
        merge: BackupMergeResult,
        originalFiles: Map<String, ByteArray>,
        fromSync: Boolean = false,
        settingsFromSync: Boolean = false
    ): BackupRestoreSummary {
        if (merge.mode != BackupImportMode.REPLACE_LIBRARY) {
            val summary = applyMergeResultWithFiles(
                merge, originalFiles, fromSync = fromSync, settingsFromSync = settingsFromSync
            )
            return restorePronunciations(summary, merge, settingsFromSync)
        }
        val fileUndo = BackupFileUndo()
        val summary = try {
            // Nested per-file transactions join this transaction: no rows commit until
            // every required asset is installed. A failed commit also undoes the files.
            database.withTransaction {
                try {
                    applyMergeResultWithFiles(merge, originalFiles, fileUndo)
                } catch (error: Throwable) {
                    fileUndo.rollback(error)
                    throw error
                }
            }
        } catch (error: Throwable) {
            fileUndo.rollback(error)
            // The screen promises "not replaced" only when that is so (A53 F1).
            if (!fileUndo.isUndone && error !is kotlinx.coroutines.CancellationException) {
                throw BackupError.ReplaceNotUndone(error)
            }
            throw error
        }
        fileUndo.discard()
        // iOS merges corrections even for Replace; never sweep local-only words.
        return restorePronunciations(summary, merge, settingsFromSync)
    }

    /**
     * DATA-6, iOS `KudosBackupRecoveryCopy.apply`, in every mode, Replace included: unpublished
     * writing is not library content, and each copy only ever adds or replaces with a newer save.
     * A failure loses no library data and is not reported (iOS logs it).
     */
    internal suspend fun applyWritingRecovery(copies: List<BackupRecoveryCopy>?) {
        if (copies.isNullOrEmpty()) return
        try {
            BackupRecoveryCopies.apply(copies, writingRecovery, now = clock())
        } catch (cancelled: kotlinx.coroutines.CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // Each copy is already tried on its own; this is the folder itself failing.
        }
    }

    private suspend fun restorePronunciations(
        summary: BackupRestoreSummary,
        merge: BackupMergeResult,
        fromSync: Boolean
    ): BackupRestoreSummary {
        applyWritingRecovery(merge.sourceManifest.writingRecovery)
        return restorePronunciationsOnly(summary, merge, fromSync)
    }

    private fun restorePronunciationsOnly(
        summary: BackupRestoreSummary,
        merge: BackupMergeResult,
        fromSync: Boolean
    ): BackupRestoreSummary =
        try {
            // iOS `KudosBackupPronunciations.apply`: a sync takes each correction by its stamp.
            pronunciationStore.apply(
                merge.sourceManifest.pronunciations,
                fromSync = fromSync,
                archiveDate = SyncedSettingsPayload.archiveDate(merge.sourceManifest),
                now = clock()
            )
            summary.copy(pronunciationsUnreadable = merge.capturedSnapshot.pronunciationsUnreadable)
        } catch (_: Exception) {
            // The library has committed. Do not report a failed/rolled-back Replace.
            summary.copy(pronunciationsRestoreFailed = true,
                pronunciationsUnreadable = merge.capturedSnapshot.pronunciationsUnreadable)
        }

    private suspend fun applyMergeResultWithFiles(
        merge: BackupMergeResult,
        originalFiles: Map<String, ByteArray>,
        fileUndo: BackupFileUndo? = null,
        fromSync: Boolean = false,
        settingsFromSync: Boolean = false
    ): BackupRestoreSummary {
        val (applied, beforeApply, writtenWorks) = database.withTransaction {
            val stored = captureStoredRows()
            val refreshed = BackupMergeService.refreshForApply(merge, stored)
            applyStoredMerge(refreshed)
            // "Unchanged since this import wrote it" is judged against the row as stored, read
            // back here, not as planned: the two differ wherever the write normalizes a field,
            // and a planned row that never equals the stored one made every last-batch EPUB of
            // a queued work look edited, and so refused.
            val written = refreshed.epubFilesToWriteByWorkId.keys.mapNotNull { id ->
                database.workDao().getById(id)?.toDomain()
            }.associateBy { it.id }
            Triple(refreshed, stored.works.associateBy { it.id }, written)
        }
        val snapshot = applied.snapshot
        val installedWorks = snapshot.works.associateBy { it.id }
        val capturedWorks = merge.capturedSnapshot.works.associateBy { it.id }
        val deferredFiles = mutableSetOf<String>()
        val blockedWorkIds = beforeApply.values.filter {
            it.isDeleted && capturedWorks[it.id]?.isDeleted == false
        }.mapTo(mutableSetOf()) { it.id }

        // Keys first: an archive entry is read only when it is about to be written (DATA-8).
        applied.epubFilesToWriteByWorkId.keys.forEach { workId ->
            // Each file rechecks inside a transaction (Replace joins the outer one).
            // Ordinary file writers do not hold it; see 5h-result.md for that window.
            database.withTransaction {
                val expected = writtenWorks[workId] ?: installedWorks[workId]
                val entity = database.workDao().getById(workId)
                if (expected == null || entity == null) {
                    deferredFiles += "work:$workId"
                    blockedWorkIds += workId
                    return@withTransaction null
                }
                val live = entity.toDomain()
                val before = beforeApply[workId]
                val captured = capturedWorks[workId]
                val hasFile = workFileStore.workEpubExists(workId)
                val removedMeanwhile = !hasFile && (workId in merge.capturedSnapshot.epubWorkIds ||
                    (expected.hasEpub && !live.hasEpub && !live.remoteEpubPending) ||
                    (captured != null && (captured.hasEpub || captured.remoteEpubPending) &&
                        before != null && !before.hasEpub && !before.remoteEpubPending))
                val deletedMeanwhile = workId in blockedWorkIds || (live.isDeleted && !expected.isDeleted)
                // Row merge has already advanced clocks and normalized preservation. Those
                // import-owned changes must not reject the same restore's pending file.
                // Retain the pre-apply policy fields only where our written value is still
                // present; an edit after commit uses the freshly read value instead.
                val policyLocal = if (before == null && live == expected) null else live.copy(
                    lastModifiedAt = if (live.lastModifiedAt == expected.lastModifiedAt && before != null) {
                        before.effectiveLastModifiedAt
                    } else live.lastModifiedAt,
                    epubPreservationStatusRaw = if (live == expected) {
                        before?.epubPreservationStatusRaw
                    } else live.epubPreservationStatusRaw
                )
                val mode = if (applied.mode == BackupImportMode.REPLACE_LIBRARY &&
                    (before != captured || live != expected)
                ) BackupImportMode.RECONCILE else applied.mode
                val allowed = !removedMeanwhile && !deletedMeanwhile && mayRestoreEpub(
                    policyLocal, hasFile, mode, applied.epubIncomingModifiedAtByWorkId[workId]
                )
                val write = if (allowed) {
                    fileUndo?.beforeWrite(workFileStore.workEpubPath(workId))
                    val bytes = applied.epubFilesToWriteByWorkId[workId]
                        ?: throw IOException("A book in this backup could not be read")
                    workFileStore.writeWorkEpub(workId, bytes)
                } else null
                if (!allowed) {
                    deferredFiles += "work:$workId"
                    if (removedMeanwhile || deletedMeanwhile) blockedWorkIds += workId
                }
                val hasInstalledFile = workFileStore.workEpubExists(workId)
                database.workDao().upsert(entity.copy(
                    hasEpub = hasInstalledFile,
                    remoteEpubPending = when {
                        write is FileWriteResult.Success -> false
                        !hasInstalledFile -> true // A skipped/failed install still owes the promised bytes.
                        else -> entity.remoteEpubPending
                    }
                ))
                // Merge/reconcile commit accurate flags on failure; Replace rolls them back.
                write
            }?.orThrow()
        }

        applied.fontFilesToWriteByFileName.forEach { (fileName, bytes) ->
            val fontId = merge.snapshot.fonts.first { it.fileName == fileName }.id
            val deferredKey = "font:${BackupPaths.normalizeIdForComparison(fontId)}"
            database.withTransaction {
                // Font merge only fills unoccupied names; never overwrite a newly arrived
                // local file, or recreate bytes for a font row removed since capture.
                if (database.customFontDao().getByFileName(fileName) == null) {
                    deferredFiles += deferredKey
                } else if (fontFileStore.fontExists(fileName)) {
                    if (fontFileStore.readFont(fileName)?.contentEquals(bytes) != true) {
                        deferredFiles += deferredKey
                    }
                } else {
                    fileUndo?.beforeWrite(fontFileStore.fontPath(fileName))
                    fontFileStore.writeFont(fileName, bytes).orThrow()
                }
            }
        }
        val originals = restoreOriginals(
            originalFiles, applied.workIdRemap, blockedWorkIds, installedWorks, merge.capturedSnapshot, fileUndo, fromSync
        )
        deferredFiles += originals.deferred.map { "work:$it" }

        if (applied.mode != BackupImportMode.REPLACE_LIBRARY) {
            // iOS `KudosBackupSettings.apply(to:fromSync:archiveDate:)` (T-541): a sync takes a
            // setting only when it is newer than this device's; an explicit restore takes the
            // file's values. Privacy gates are only ever tightened either way.
            val source = merge.sourceManifest
            settingsRepository.applyBackupSettings(
                SyncedSettingsPayload.incoming(source.settings, snapshot.settings, clock()),
                fromSync = settingsFromSync,
                archiveDate = SyncedSettingsPayload.archiveDate(source)
            )
        }
        return applied.summary.copy(
            failedOriginalIds = originals.failed,
            concurrentRowsDeferred = applied.summary.concurrentRowsDeferred +
                (deferredFiles - applied.deferredRecordKeysForApply).size
        )
    }

    /** Caller holds the Room transaction across refresh, checks and writes. */
    private suspend fun applyStoredMerge(merge: BackupMergeResult) {
        val snapshot = merge.snapshot

        if (merge.mode == BackupImportMode.REPLACE_LIBRARY) {
            removeRecordsAbsentFromReplaceSnapshot(merge)
        }

        // Works first so cross-refs have targets.
        snapshot.works.forEach { work ->
            database.workDao().upsert(work.toEntity())
        }

        // User tags (merge-add only).
        snapshot.userTagsByWorkId.forEach { (workId, tagNames) ->
            tagNames.forEach { name ->
                val trimmed = name.trim()
                if (trimmed.isEmpty()) return@forEach
                val tag = database.tagDao().getByNameCaseInsensitive(trimmed)
                    ?: TagEntity(
                        id = uuidFactory(),
                        name = trimmed,
                        dateCreated = clock()
                    ).also { database.tagDao().upsert(it) }
                database.tagDao().addToWork(WorkTagCrossRef(workId = workId, tagId = tag.id))
            }
        }

        // The derived index must include the final metadata and the tags just attached above.
        snapshot.works.forEach { work ->
            val tags = database.tagDao().getTagsForWork(work.id).map { it.name }
            database.workDao().upsert(WorkSearchIndex.reindex(work, tags).toEntity())
        }

        if (merge.mode != BackupImportMode.REPLACE_LIBRARY) {
            // The same captured-row guard as saved searches. Never sweep rows
            // merely because a stale snapshot does not list them.
            merge.removedBookmarks.forEach { captured ->
                val held = database.bookmarkDao().getById(captured.id)?.toDomain()
                if (held == captured) database.bookmarkDao().deleteById(captured.id)
            }
            merge.removedAnnotations.forEach { captured ->
                val held = database.annotationDao().getById(captured.id)?.toDomain()
                if (held == captured) database.annotationDao().deleteById(captured.id)
            }
            val retainedMembershipIds = snapshot.readingQueueMemberships.mapTo(mutableSetOf()) { it.id }
            val removedMemberships = merge.capturedSnapshot.readingQueueMemberships.filter { it.id !in retainedMembershipIds }
            if (removedMemberships.isNotEmpty()) {
                val heldById = database.readingQueueDao().getAllMemberships().associateBy { it.id }
                for (captured in removedMemberships) {
                    if (heldById[captured.id]?.toDomain() == captured) {
                        database.readingQueueDao().deleteMembershipById(captured.id)
                    }
                }
            }
        }

        snapshot.bookmarks.forEach { database.bookmarkDao().upsert(it.toEntity()) }

        snapshot.fonts.forEach { database.customFontDao().upsert(it.toEntity()) }

        snapshot.collections.forEach { collection ->
            database.collectionDao().upsert(collection.toEntity())
            if (merge.mode == BackupImportMode.REPLACE_LIBRARY) {
                val desired = collection.workIds
                    .map(BackupPaths::normalizeIdForComparison)
                    .toSet()
                database.collectionDao().getWorkIdsForCollection(collection.id).forEach { workId ->
                    if (BackupPaths.normalizeIdForComparison(workId) !in desired) {
                        database.collectionDao().removeWork(collection.id, workId)
                    }
                }
            }
            collection.workIds.forEach { workId ->
                database.collectionDao().addWork(
                    CollectionWorkCrossRef(collectionId = collection.id, workId = workId)
                )
            }
        }

        // iOS `KudosBackupService.applyTombstonesToExisting` removes captured targets,
        // not anything missing from an earlier snapshot. Ordinary search saves do not
        // take PersistenceGate, so protect later-created/changed rows at apply time.
        database.withTransaction {
            merge.removedSavedSearches.forEach { captured ->
                val held = database.savedSearchDao().getById(captured.id)?.toDomain()
                if (held == captured) database.savedSearchDao().deleteById(captured.id)
            }
        }
        snapshot.savedSearches.forEach { database.savedSearchDao().upsert(it.toEntity()) }

        // Snapshot tombstones are the pre-import local set plus any incoming
        // rows that verified and were already trusted. Unsigned / untrusted
        // incoming never reach here. File import does not write the trust store.
        // WP-F (M2b): additionally refuse to persist an unrecognised record
        // type rather than letting it through to the DAO. DATA-1: a kind this build
        // keeps but does not apply is recognised here; the merge adopted it only
        // under the same signed-and-trusted rule, and nothing reads it but export.
        fun storable(kind: String) = kind in io.github.cidy02.kudos.core.model.SyncTombstoneRecordType.KNOWN ||
            io.github.cidy02.kudos.core.model.SyncTombstoneRecordType.isPassThrough(kind)
        if (merge.mode == BackupImportMode.MERGE) {
            // File Merge restored a deleted work and retracted its markers in the
            // snapshot. Persist precisely those retractions; retain a deletion
            // made after capture, whose clock/signature no longer equals it.
            val retainedIds = snapshot.tombstones.mapTo(mutableSetOf()) { it.id }
            val retracted = merge.capturedSnapshot.tombstones.filter {
                it.recordTypeRaw == io.github.cidy02.kudos.core.model.SyncTombstoneRecordType.SAVED_WORK && it.id !in retainedIds
            }
            if (retracted.isNotEmpty()) {
                val heldById = database.syncTombstoneDao().getAll().associateBy { it.id }
                for (captured in retracted) {
                    if (heldById[captured.id]?.toDomain() == captured) {
                        database.syncTombstoneDao().deleteById(captured.id)
                    }
                }
            }
        }
        snapshot.tombstones.forEach { tombstone ->
            if (storable(tombstone.recordTypeRaw)) {
                database.syncTombstoneDao().upsert(tombstone.toEntity())
            }
        }

        // Queues before memberships (FK).
        snapshot.readingQueues.forEach { database.readingQueueDao().upsertQueue(it.toEntity()) }
        snapshot.queueTagNamesByQueueId.forEach { (queueId, tagNames) ->
            val desiredTagIds = tagNames.normalizedNames().mapTo(mutableSetOf()) { name ->
                val tag = database.tagDao().getByName(name)
                    ?: TagEntity(
                        id = uuidFactory(),
                        name = name,
                        dateCreated = clock()
                    ).also { database.tagDao().upsert(it) }
                database.readingLogDao().upsertQueueTag(
                    QueueTagCrossRef(queueId = queueId, tagId = tag.id)
                )
                tag.id
            }
            if (merge.mode == BackupImportMode.REPLACE_LIBRARY) {
                database.readingLogDao().getQueueTags(queueId).forEach { ref ->
                    if (ref.tagId !in desiredTagIds) {
                        database.readingLogDao().deleteQueueTag(queueId, ref.tagId)
                    }
                }
            }
        }
        snapshot.readingQueueMemberships.forEach {
            database.readingQueueDao().upsertMembership(it.toEntity())
        }
        if (merge.mode == BackupImportMode.REPLACE_LIBRARY && merge.sourceManifest.readingQueueMemberships != null) {
            val keepMemberships = snapshot.readingQueueMemberships
                .map { BackupPaths.normalizeIdForComparison(it.id) }
                .toSet()
            // Omitted queues remain recoverable with their memberships. The system
            // queue is never cleared by Replace's absence cleanup either.
            val replacedQueueIds = snapshot.readingQueues
                .filter { it.kindRaw != ReadingQueueKind.SAVED_FOR_LATER }
                .mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }
            val capturedMemberships = merge.capturedSnapshot.readingQueueMemberships.associateBy { it.id }
            database.readingQueueDao().getAllMemberships().forEach { membership ->
                if (BackupPaths.normalizeIdForComparison(membership.queueID) in replacedQueueIds &&
                    BackupPaths.normalizeIdForComparison(membership.id) !in keepMemberships &&
                    membership.toDomain() == capturedMemberships[membership.id]
                ) {
                    database.readingQueueDao().deleteMembershipById(membership.id)
                }
            }
        }

        // DATA-4: queue sources after their queues and saved searches (foreign keys). A row the
        // merge dropped goes only if it is unchanged since capture; a row whose queue or search
        // was deleted meanwhile is not written back.
        database.withTransaction {
            val heldSources = database.readingQueueDao().getAllSources().associateBy { it.id }
            merge.removedQueueSources.forEach { captured ->
                if (heldSources[captured.id] == captured) database.readingQueueDao().deleteSourceById(captured.id)
            }
            val liveQueueIds = database.readingQueueDao().getAllQueues().mapTo(HashSet()) { it.id }
            val liveSearchIds = database.savedSearchDao().getAll().mapTo(HashSet()) { it.id }
            snapshot.queueSources.forEach { source ->
                if (source.queueID in liveQueueIds && (source.searchID == null || source.searchID in liveSearchIds)) {
                    database.readingQueueDao().upsertSource(source)
                }
            }
        }

        snapshot.annotations.forEach { database.annotationDao().upsert(it.toEntity()) }

        // As for saved searches: only the rows the merge removed from the snapshot it was
        // given, and only if they are unchanged. Reading does not take the persistence gate,
        // so a session, favorite or watermark can be made while an import runs. Swept
        // because it was absent from the merged set, as it was, it was deleted.
        database.withTransaction {
            val heldSessions = database.readingLogDao().getAllSessions().associateBy { it.id }
            merge.removedReadingSessions.forEach { captured ->
                if (heldSessions[captured.id] == captured) database.readingLogDao().deleteSession(captured.id)
            }
            val heldFavorites = database.readingLogDao().getAllFavorites().associateBy { it.id }
            merge.removedReadingFavorites.forEach { captured ->
                if (heldFavorites[captured.id] == captured) database.readingLogDao().deleteFavorite(captured.id)
            }
            val heldWatermarks = database.readingLogDao().getAllWatermarks().associateBy { it.id }
            merge.removedFandomReadWatermarks.forEach { captured ->
                if (heldWatermarks[captured.id] == captured) database.readingLogDao().deleteWatermark(captured.id)
            }
        }
        snapshot.readingSessions.forEach { database.readingLogDao().upsertSession(it) }
        snapshot.readingFavorites.forEach { database.readingLogDao().upsertFavorite(it) }
        snapshot.fandomReadWatermarks.forEach { database.readingLogDao().upsertWatermark(it) }

        // DATA-3, the same guard: only rows the merge removed, and only if unchanged since capture
        // (a feed check or an AO3 action can write while an import runs).
        database.withTransaction {
            val heldTags = database.followedTagDao().getAll().associateBy { it.id }
            merge.removedFollowedTags.forEach { captured ->
                if (heldTags[captured.id] == captured) database.followedTagDao().deleteById(captured.id)
            }
            val heldAliases = database.tagAliasDao().getAll().associateBy { it.id }
            merge.removedTagAliases.forEach { captured ->
                if (heldAliases[captured.id] == captured) database.tagAliasDao().deleteById(captured.id)
            }
            val events = database.insightsEventDao()
            val heldChapters = events.getAllChapterUpdates().associateBy { it.id }
            merge.removedChapterUpdateEvents.forEach { captured ->
                if (heldChapters[captured.id] == captured) events.deleteChapterUpdate(captured.id)
            }
            val heldActions = events.getAllOwnActions().associateBy { it.id }
            merge.removedOwnAO3ActionEvents.forEach { captured ->
                if (heldActions[captured.id] == captured) events.deleteOwnAction(captured.id)
            }
        }
        snapshot.followedTags.forEach { database.followedTagDao().upsert(it) }
        snapshot.tagAliases.forEach { database.tagAliasDao().upsert(it) }
        snapshot.chapterUpdateEvents.forEach { database.insightsEventDao().upsertChapterUpdate(it) }
        snapshot.ownAO3ActionEvents.forEach { database.insightsEventDao().upsertOwnAction(it) }
    }

    /**
     * Replace is this-device-only. Works omitted from the snapshot go to
     * Recently Deleted (no EPUB delete, no SyncTombstone). Bookmarks and
     * saved searches are hard-deleted after merge has minted immediate-delete
     * tombstones. Omitted collections and custom queues keep their memberships
     * for 90 days; annotations keep their rows marked pending deletion (iOS).
     */
    private suspend fun removeRecordsAbsentFromReplaceSnapshot(merge: BackupMergeResult) {
        val now = clock()
        // Works are already sent to Recently Deleted by merge. Saved searches use the
        // existing guarded removal below. Neither needs a second absence sweep here.
        database.withTransaction {
            merge.removedBookmarks.forEach { captured ->
                val held = database.bookmarkDao().getById(captured.id)?.toDomain()
                if (held == captured) database.bookmarkDao().deleteById(captured.id)
            }
            merge.removedCollections.forEach { captured ->
                val entity = database.collectionDao().getById(captured.id) ?: return@forEach
                if (!entity.isDeleted) {
                    database.collectionDao().upsert(entity.copy(
                        isDeleted = true,
                        deletedAt = now,
                        permanentDeletionScheduledAt = now.plus(WorkRepository.RECOVERY_WINDOW)
                    ))
                }
            }
            merge.removedReadingQueues.forEach { captured ->
                val entity = database.readingQueueDao().getQueueById(captured.id) ?: return@forEach
                if (entity.kindRaw != ReadingQueueKind.SAVED_FOR_LATER && !entity.isDeleted) {
                    database.readingQueueDao().upsertQueue(entity.copy(
                        isDeleted = true,
                        deletedAt = now,
                        permanentDeletionScheduledAt = now.plus(WorkRepository.RECOVERY_WINDOW)
                    ))
                }
            }
            merge.removedAnnotations.forEach { captured ->
                val entity = database.annotationDao().getById(captured.id) ?: return@forEach
                if (!entity.isPendingDeletion) {
                    database.annotationDao().upsert(entity.copy(isPendingDeletion = true, deletedAt = now))
                }
            }
        }
    }
}

fun BackupRestoreSummary.toUserMessage(): String {
    val parts = buildList {
        originalRestoreWarning(failedOriginalIds.size)?.let(::add)
        if (pronunciationsUnreadable) {
            add("local pronunciation corrections could not be read; their file was kept")
        }
        if (pronunciationsRestoreFailed) {
            add("pronunciation corrections could not be saved; import again to retry them")
        }
        if (opaqueDataNotSaved) {
            add("some extra iOS data could not be kept; import again to retry it")
        }
        if (worksCreated > 0) add("$worksCreated work(s) added")
        if (worksUpdated > 0) add("$worksUpdated work(s) updated")
        if (worksRemoved > 0) add("$worksRemoved work(s) removed from this library")
        if (worksSuppressed > 0) add("$worksSuppressed previously deleted work(s) skipped")
        if (worksMissingPromisedEPUB > 0) {
            val n = worksMissingPromisedEPUB
            add(
                "$n work${if (n == 1) "" else "s"} restored without " +
                    "${if (n == 1) "its" else "their"} EPUB — the backup " +
                    "listed the file but did not contain readable bytes for it"
            )
        }
        if (bookmarksCreated + bookmarksUpdated > 0) {
            add("${bookmarksCreated + bookmarksUpdated} bookmark(s)")
        }
        if (fontsCreated + fontsUpdated > 0) {
            add("${fontsCreated + fontsUpdated} font(s)")
        }
        if (collectionsCreated + collectionsUpdated > 0) {
            add("${collectionsCreated + collectionsUpdated} collection(s)")
        }
        if (savedSearchesCreated + savedSearchesUpdated > 0) {
            add("${savedSearchesCreated + savedSearchesUpdated} saved search(es)")
        }
        if (queuesCreated + queuesUpdated > 0) {
            add("${queuesCreated + queuesUpdated} queue(s)")
        }
        if (membershipsCreated + membershipsUpdated > 0) {
            add("${membershipsCreated + membershipsUpdated} queue membership(s)")
        }
        if (annotationsCreated + annotationsUpdated > 0) {
            add("${annotationsCreated + annotationsUpdated} annotation(s)")
        }
        if (annotationsSuppressed > 0) {
            add("$annotationsSuppressed deleted annotation(s) skipped")
        }
        // A row changed while the import ran and merged again needs no telling. One whose backup
        // value was held back does: a backup file is not read again unless the reader asks.
        if (concurrentRowsDeferred > 0) {
            add("$concurrentRowsDeferred item(s) you changed during the import kept your version; import again to take the backup's")
        }
    }
    return if (parts.isEmpty()) {
        "Import finished — nothing new to merge."
    } else {
        "Import finished: ${parts.joinToString(", ")}."
    }
}
