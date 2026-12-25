package io.github.cidy02.kudos.backup

import androidx.core.content.edit
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import androidx.documentfile.provider.DocumentFile
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.files.FontFileStore
import io.github.cidy02.kudos.works.WorkConversionRecord
import io.github.cidy02.kudos.works.WorkIdentityIndex
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.file.Files
import java.nio.file.Path
import java.text.Normalizer
import java.time.Instant
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject

private const val SYNC_WORK_NAME = "FolderSyncWorker"

/**
 * A manifest this build cannot read that is whole JSON: a newer version's, or one that lists more
 * than this build allows. Nothing in the folder is written or deleted (DATA-16, iOS T-685).
 */
internal const val NEWER_MANIFEST_MESSAGE =
    "This version of Kudos cannot read the sync folder's manifest. Its files were kept."

/** A manifest, live or `.bak`, that is there and that this device cannot read: offline, or over the limit. */
internal const val UNREADABLE_MANIFEST_MESSAGE =
    "The sync folder's manifest could not be read. Its files were kept."

/**
 * DATA-6: the digest of the last manifest this build published, kept beside
 * `nativeManifestDigest`. A folder manifest with this digest holds only recovery copies this
 * device already had; one an older build wrote may hold copies it carried but never restored.
 */
internal const val WRITING_RECOVERY_MANIFEST_DIGEST = "writingRecoveryManifestDigest"
private val SYNC_INTERVAL = 6L to TimeUnit.HOURS

class SyncRepository(
    private val context: Context,
    private val settingsRepository: SettingsRepository,
    private val backupRepository: BackupRepository,
    private val workFileStore: WorkFileStore,
    private val fontFileStore: FontFileStore,
    private val persistenceGate: PersistenceGate,
    private val clock: () -> Instant = { Instant.now() },
    /** How many bytes of EPUBs one sync-down pass holds in memory at once. */
    private val maxEpubBatchBytes: Long = 32L * 1024 * 1024,
    /** How many bytes of fonts one sync-down may install (iOS `maxTotalFontBytes`). */
    private val maxFontPassBytes: Long = BackupLimits.MAX_TOTAL_FONT_BYTES,
    internal val beforeManifestCommit: suspend () -> Unit = {},
    internal val scheduleBackgroundSync: ((Boolean) -> Unit)? = null
) {
    /**
     * Whole-run single-flight for [runSync]. [PersistenceGate] only serializes
     * the later import/export portions; without this, lifecycle 0→1 / 1→0 kicks
     * (or a rapid background-then-foreground) can overlap on manifest discovery
     * and directory creation at the start of the run.
     */
    private val runSyncMutex = Mutex()
    private var folderGeneration = 0L

    /**
     * Set for an automatic run only, inside [runSyncMutex]. Replace pauses sync by
     * storing the flag; an import that already passed the start-of-run check still
     * has to read it again once it holds the persistence gate.
     */
    private var declineImportWhenPaused = false

    private val lastManifestStore = SyncLastManifestStore(
        workFileStore.worksDirectory.parent ?: workFileStore.worksDirectory
    )
    private val recoveryHold = FolderSyncRecoveryHold(context)
    private val pendingImportManifestStore = SyncLastManifestStore(
        workFileStore.worksDirectory.parent ?: workFileStore.worksDirectory,
        fileName = BackupRepository.PENDING_IMPORT_MANIFEST_FILE
    )

    suspend fun isSyncEnabled(): Boolean {
        return settingsRepository.settings.first().sync.isEnabled
    }

    suspend fun getSyncFolderUri(): Uri? {
        return settingsRepository.settings.first().sync.folderUri?.let { Uri.parse(it) }
    }

    suspend fun connect(uri: Uri) = runSyncMutex.withLock {
        context.contentResolver.takePersistableUriPermission(
            uri,
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        )
        // The pending import overlay is this device's own and follows whichever folder syncs next.
        settingsRepository.updateSyncFolderUri(uri.toString())
        // iOS records any connected folder as configured, wherever it was chosen, so a later
        // Disconnect does not bring the first-run sync prompt back (A75 #11).
        settingsRepository.setHasConfiguredSyncFolder(true)
        settingsRepository.updateSyncLastError(null)
        settingsRepository.updateSyncLastManifestDigest(null)
        // The on-device store stays. It is the fallback until this folder's own manifest
        // is read or written once; that read or write then replaces it.
        settingsRepository.updateSyncIsEnabled(true)
        folderGeneration++
        updateBackgroundSyncSchedule(true)
    }

    /**
     * iOS `setAutoSyncEnabled`: off keeps the folder and stops the lifecycle and background
     * runs; Sync Now still works.
     */
    suspend fun setAutoSync(enabled: Boolean) {
        settingsRepository.updateSyncIsEnabled(enabled)
        updateBackgroundSyncSchedule(enabled)
    }

    suspend fun disconnect() = runSyncMutex.withLock {
        getSyncFolderUri()?.let { uri ->
            runCatching {
                context.contentResolver.releasePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                )
            }
        }
        settingsRepository.updateSyncIsEnabled(false)
        settingsRepository.updateSyncFolderUri(null)
        settingsRepository.updateSyncLastError(null)
        // iOS forgets when the folder last synced too: "Last Synced" no longer names a folder.
        settingsRepository.updateSyncLastSyncAt(null)
        settingsRepository.updateSyncLastManifestDigest(null)
        folderGeneration++
        updateBackgroundSyncSchedule(false)
    }

    private fun updateBackgroundSyncSchedule(enabled: Boolean) {
        scheduleBackgroundSync?.let {
            it(enabled)
            return
        }
        if (enabled) {
            scheduleWorker()
        } else {
            WorkManager.getInstance(context).cancelUniqueWork(SYNC_WORK_NAME)
        }
    }

    private fun scheduleWorker() {
        val constraints = Constraints.Builder()
            .setRequiresBatteryNotLow(true)
            .build()
        val (amount, unit) = SYNC_INTERVAL
        val request = PeriodicWorkRequestBuilder<FolderSyncWorker>(amount, unit)
            .setConstraints(constraints)
            .build()
        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            SYNC_WORK_NAME,
            ExistingPeriodicWorkPolicy.UPDATE,
            request
        )
    }

    /**
     * The lifecycle and background runs. Null, without syncing, while Auto Sync is off
     * (Settings, or Replace's "Pause Library Sync", which leaves the worker scheduled: a run
     * would bring the works a Replace removed back from the folder) or no folder is chosen.
     */
    suspend fun runAutoSync(): SyncResult? {
        if (!isSyncEnabled() || getSyncFolderUri() == null) return null
        return runSync(stopWhenPaused = true)
    }

    suspend fun runSync(): SyncResult = runSync(stopWhenPaused = false)

    private suspend fun runSync(stopWhenPaused: Boolean): SyncResult = withContext(Dispatchers.IO) {
        // Opportunistic best-effort: skip if another run is already in flight
        // (lifecycle + WorkManager + manual Sync Now can all race). Prefer
        // tryLock over await so callers are never stuck behind a long SAF run.
        if (!runSyncMutex.tryLock()) {
            return@withContext SyncResult.SkippedAlreadyRunning
        }
        declineImportWhenPaused = stopWhenPaused
        try {
            val result = try {
                runSyncLocked()
            } catch (error: CancellationException) {
                throw error
            } catch (_: ImportDeclined) {
                // Replace paused sync while this run waited on the gate. Nothing was
                // imported, and the worker must not retry it as a failure.
                SyncResult.Success()
            } catch (error: Exception) {
                SyncResult.Error(error.message ?: "Sync failed.")
            }
            when (result) {
                is SyncResult.Error -> settingsRepository.updateSyncLastError(result.message)
                is SyncResult.Success -> settingsRepository.updateSyncLastError(result.warning)
                SyncResult.SkippedAlreadyRunning -> Unit
            }
            return@withContext result
        } finally {
            declineImportWhenPaused = false
            runSyncMutex.unlock()
        }
    }

    private suspend fun folderImportStillAllowed(): Boolean =
        !declineImportWhenPaused || isSyncEnabled()

    private suspend fun runSyncLocked(): SyncResult {
        val generation = folderGeneration
        val uri = getSyncFolderUri() ?: return SyncResult.Error("No sync folder selected.")
        val root = DocumentFile.fromTreeUri(context, uri)
            ?: return SyncResult.Error("Could not access sync folder.")

        try {
            var syncDir = root.findFile("KudosLibrary")
            if (syncDir == null) {
                syncDir = root.createDirectory("KudosLibrary")
            }
            if (syncDir == null) return SyncResult.Error("Could not create KudosLibrary directory.")

            // 1. Import first, folding in any conflict copies.
            //
            // A SAF provider that loses a write race leaves "manifest (1).json"
            // beside the real one. The newest exportedAt is the primary, then the
            // newer file time, then the live name. Every other copy still contributes
            // a key the primary lacks; only a newer stamp removes one. The folded
            // copies are deleted once this run's own manifest, which now lists what
            // they held, is in the folder. Deleted before that, a run that then
            // failed left their records in no index at all.
            val conflicts = syncDir.listFiles().filter { file ->
                val name = file.name ?: return@filter false
                name.startsWith("manifest") && name.endsWith(".json") &&
                    name != BackupPaths.MANIFEST &&
                    name != BackupPaths.MANIFEST_BACKUP &&
                    !name.startsWith(BackupPaths.MANIFEST_TEMP)
            }
            val manifestBytesAtRead = readLiveManifest(syncDir)
            // One parse gives the typed manifest and the raw tree.
            var live = manifestBytesAtRead?.let { bytes ->
                runCatching { BackupValidator.decodeManifestWithRaw(bytes) }.getOrNull()
            }
            // The typed copy is dropped once it is imported (below): only the tree is carried on.
            var decodedLive = live?.first
            val liveReadable = decodedLive != null
            // Whole JSON this build cannot read was written by a version of Kudos that knows
            // more than this one, or lists more than this one allows. It is not damage, and
            // writing over it would drop what that version listed. A manifest cut short by an
            // interrupted write is damage: no device can read it, and this run repairs it.
            if (!liveReadable && manifestBytesAtRead != null && isWholeJsonObject(manifestBytesAtRead)) {
                throw IOException(NEWER_MANIFEST_MESSAGE)
            }
            // DATA-16 fix round 1 (review P2-1): files a recovery publish could not account for
            // stay until another device writes over that manifest. A live manifest that decodes
            // and is not one this device wrote under the hold is that device's view, and ends it.
            val folderKey = uri.toString()
            val heldBefore = recoveryHold.load(folderKey)
            val liveDigestAtRead = manifestBytesAtRead?.let(BackupPaths::sha256)
            val holdInForce = heldBefore?.takeUnless { liveReadable && liveDigestAtRead !in it.digests }
            val backupManifest = syncDir.findFile(BackupPaths.MANIFEST_BACKUP)
            val foldedConflicts = mutableListOf<DocumentFile>()
            var absorbed = SyncResult.Success()
            // Fonts in the folder that this run could not take: unreadable, or over a limit.
            // This device has no row for them, so its own manifest would stop listing them
            // and the next device to prune would delete another device's font. They go back
            // into the manifest as they were found.
            val pendingFonts = linkedMapOf<String, BackupFont>()
            val originalDownloads = OriginalDownloads()
            val originalRetryWorks = linkedMapOf<String, BackupWork>()
            fun trackOriginals(manifest: KudosBackupManifest, downloads: OriginalDownloads) {
                originalDownloads.pending += downloads.pending
                originalDownloads.failed += downloads.failed
                val unavailable = downloads.unavailable
                manifest.works.forEach { work ->
                    val id = BackupPaths.normalizeIdForComparison(work.id)
                    if (id in unavailable) originalRetryWorks[id] = work
                }
            }
            // Pruning needs a current and complete view of the folder (iOS `performSyncUp`,
            // `viewIsCurrent`): this run read the live manifest, took what it lists, and left
            // no conflict copy unfolded. Without that view the run still publishes, and only
            // never deletes. Refusing to publish instead would leave a folder whose manifest
            // was lost or cut short unable to sync again, and an interrupted first sync is
            // enough to leave one: files in the folder and no manifest yet.
            var folderViewIsCurrent = false
            var readManifestJson: JsonObject? = live?.second
            live = null
            var hasUsableFolderManifest = liveReadable
            // Live is a candidate only when it decoded. Its .bak is not, so a live file that
            // removed a key is not restored from the previous bak. .bak joins only below,
            // when the live file did not decode.
            val manifestCopies = mutableListOf<RawManifestCopy>()
            val liveJson = readManifestJson
            if (liveJson != null) {
                manifestCopies += RawManifestCopy(
                    json = liveJson,
                    modifiedAtMillis = syncDir.findFile(BackupPaths.MANIFEST)?.lastModified() ?: 0L,
                    liveName = true
                )
            }

            if (manifestBytesAtRead != null || backupManifest != null || conflicts.isNotEmpty()) {
                // The .bak is the previous manifest: enough to recover this device's records
                // when the live one is missing or damaged, never proof of what the folder
                // lists now. A run that read only the .bak prunes nothing.
                // iOS skips the restore when the manifest is the one this device last wrote or
                // restored, by its date (`lastRestoredRemoteStampKey`). A date is not a safe
                // signal on a provider, so this compares a digest of the bytes. Nothing in such
                // a manifest is news. Merged again every time, as it was, it brought back a
                // download the reader had just removed: this device's own last manifest still
                // said the work had one.
                val liveDigest = liveDigestAtRead
                val nativeDigest = context.getSharedPreferences("pronunciation-sync", Context.MODE_PRIVATE)
                    .getString("nativeManifestDigest", null)
                val ownPronunciations = liveReadable && liveDigest == nativeDigest
                val ownManifest = liveReadable && liveDigest ==
                    settingsRepository.settings.first().sync.lastManifestDigest
                if (ownManifest) {
                    val manifest = decodedLive
                    // An older Android wrote these as unknown keys. Its digest can match
                    // without ever having restored them into the newly added local store.
                    if (!ownPronunciations) {
                        backupRepository.applyPronunciations(
                            manifest.pronunciations,
                            fromSync = true,
                            archiveDate = SyncedSettingsPayload.archiveDate(manifest)
                        )
                    }
                    // DATA-6: the same holds for writing recovery copies, which an older Android
                    // carried as an unknown key. A manifest this build wrote holds only copies
                    // this device had, so it is skipped, as iOS skips its own: applying it again
                    // would bring back copies the reader has since cleared here.
                    val ownRecovery = liveDigest != null && liveDigest == context
                        .getSharedPreferences("pronunciation-sync", Context.MODE_PRIVATE)
                        .getString(WRITING_RECOVERY_MANIFEST_DIGEST, null)
                    if (!ownRecovery) backupRepository.applyWritingRecovery(manifest.writingRecovery)
                    folderViewIsCurrent = true
                    // Files can land in the folder after the manifest that lists their work.
                    trackOriginals(manifest, importOriginals(syncDir, manifest))
                } else {
                    val fallbackBackup = if (!liveReadable) decodeBackupManifestOrRefuse(backupManifest) else null
                    val manifest = decodedLive ?: fallbackBackup?.first
                    if (fallbackBackup != null) hasUsableFolderManifest = true
                    val bakJson = if (!liveReadable) fallbackBackup?.second else null
                    if (bakJson != null) {
                        readManifestJson = bakJson
                        manifestCopies += RawManifestCopy(
                            json = bakJson,
                            modifiedAtMillis = backupManifest?.lastModified() ?: 0L,
                            liveName = false
                        )
                    }
                    manifest?.let {
                        // Asset retries must not replay our older corrections over local edits/deletions.
                        val incoming = if (ownPronunciations) it.copy(
                            pronunciations = io.github.cidy02.kudos.reader.speech.PronunciationCorrections()
                        ) else it
                        val outcome = importManifest(syncDir, incoming)
                        pendingFonts += outcome.pendingFonts
                        trackOriginals(incoming, outcome.originals)
                        absorbed = absorbed.absorb(outcome.summary)
                        folderViewIsCurrent = liveReadable && outcome.complete
                    }
                }

                conflicts.forEach { file ->
                    val decodedConflict = decodeManifestWithRawOrNull(file)
                    val outcome = decodedConflict?.first?.let { importManifest(syncDir, it) }
                    if (outcome != null) {
                        hasUsableFolderManifest = true
                        pendingFonts += outcome.pendingFonts
                        trackOriginals(decodedConflict.first, outcome.originals)
                        absorbed = absorbed.absorb(outcome.summary)
                        decodedConflict.second?.let { conflictJson ->
                            manifestCopies += RawManifestCopy(
                                json = conflictJson,
                                modifiedAtMillis = file.lastModified(),
                                liveName = false
                            )
                        }
                    }
                    if (outcome?.complete == true) {
                        foldedConflicts += file
                    } else {
                        // Unreadable, or a file it lists could not be read yet (iOS
                        // `foldConflictVersions` leaves such a version unresolved). It stays
                        // where it is, and nothing is pruned while it is there: deleting it
                        // would discard what the other device wrote.
                        folderViewIsCurrent = false
                    }
                }
                if (manifestCopies.isNotEmpty()) {
                    readManifestJson = foldManifestCopies(manifestCopies)
                }
            } else {
                root.findFile("Kudos.kudosbackup")?.let { remoteBackup ->
                    // Copied to the cache and read in place, never into memory (DATA-8).
                    val staged = BackupStagingFiles.newFile(context.cacheDir, "sync-")
                    try {
                        val copied = context.contentResolver.openInputStream(remoteBackup.uri)?.use { input ->
                            BackupStagingFiles.copyBounded(input, staged, null)
                            true
                        } ?: false
                        if (copied && staged.length() > 0L) {
                            val summary = backupRepository.importV2ZipFileReplacingStore(
                                staged,
                                admit = this::folderImportStillAllowed,
                                folderUri = uri.toString()
                            )
                            absorbed = absorbed.absorb(summary)
                            if (summary.pronunciationsRestoreFailed) {
                                throw IOException("Could not save pronunciation corrections. The sync folder was kept; try again.")
                            }
                            originalRestoreWarning(summary.failedOriginalIds.size)?.let { throw IOException(it) }
                            extractManifestJsonFromZip(staged)?.let { zipJson ->
                                readManifestJson = zipJson
                                hasUsableFolderManifest = true
                            }
                        }
                    } finally {
                        staged.delete()
                    }
                }
                // A folder with nothing in it is a first write, and has nothing to prune.
                // One that holds files and no manifest is not: see above.
                folderViewIsCurrent = syncDir.listFiles().isEmpty()
            }
            decodedLive = null

            // 2. Export incrementally
            val omittedOriginalTitles = mutableListOf<String>()
            val pronunciationsUnreadable = persistenceGate.withLock {
                // iOS holds its gate for the whole run, so a Replace can never come between a
                // run's check and its write-up. Here the gate is taken again for the export: a
                // Replace that paused sync meanwhile must not have its library published or the
                // folder pruned by works it removed (review of 3fy, F7).
                if (!folderImportStillAllowed()) throw ImportDeclined()
                val pendingImport = pendingImportManifestStore.load()
                val effectiveReadManifestJson = when {
                    readManifestJson != null && pendingImport != null ->
                        // A newer import record that merely lacks an opaque field is not evidence
                        // the folder dropped it: live opaque keys stay unless the import writes them.
                        carryUnknownRecordKeys(mergeImportedManifestJson(pendingImport, readManifestJson), readManifestJson)
                    else -> readManifestJson
                }
                // The cache is written only after the publish below succeeds.
                val snapshot = backupRepository.captureLibrarySnapshot()
                // Same single-source rule as the User-Agent: a hardcoded version here
                // drifts silently and lands in every archive the user exports.
                val manifestOut = snapshot.toV2Manifest(
                    exportedAt = clock(),
                    appVersion = BuildConfig.VERSION_NAME
                )
                
                var worksDir = syncDir.findFile("Works")
                if (worksDir == null) worksDir = syncDir.createDirectory("Works")
                
                var fontsDir = syncDir.findFile("Fonts")
                if (fontsDir == null) fontsDir = syncDir.createDirectory("Fonts")

                val expectedWorks = mutableSetOf<String>()
                val expectedFonts = mutableSetOf<String>()
                // The listings taken before this run writes, by key (for the recovery hold).
                var listedWorks: Map<String, DocumentFile> = emptyMap()
                var listedFonts: Array<out DocumentFile> = emptyArray()
                val epubDigests = mutableMapOf<String, String>()

                // Assets first, manifest last: the manifest is the commit point, so
                // it can never reference an asset file that was not already written.
                if (worksDir != null) {
                    // iOS keeps the EPUB of every work the manifest lists, whether or not this
                    // device holds a copy, so one device can never discard an EPUB another
                    // preserved (`FolderSyncService`, after its commit point).
                    manifestOut.works.forEach { expectedWorks.add(BackupPaths.iosEpubAssetIdentifier(it.id)) }
                    val remoteWorks = worksDir.childrenByLowercaseName()
                    listedWorks = remoteWorks
                    snapshot.works.filter { it.hasEpub }.forEach { work ->
                        val localPath = workFileStore.workEpubPath(work.id)
                        if (Files.isRegularFile(localPath)) {
                            // iOS's name: the UUID in capitals.
                            val epubName = BackupPaths.iosEpubAssetIdentifier(work.id)
                            val bytes = Files.readAllBytes(localPath)
                            // The digest of the bytes this device uploads (iOS
                            // `Storage.fileDigest`). Android keeps none of its own, and the
                            // one it carries from another device's manifest can describe an
                            // older copy: a sync-down that trusted it would skip a changed book.
                            epubDigests[BackupPaths.normalizeIdForComparison(work.id)] = BackupPaths.sha256(bytes)
                            writeIfChanged(
                                worksDir, epubName, "application/epub+zip", bytes,
                                existing = remoteWorks[epubName.lowercase(Locale.ROOT)],
                                recase = true
                            )
                        }
                    }
                }

                if (fontsDir != null) {
                    // As iOS: every font the manifest lists is kept.
                    manifestOut.fonts.forEach { expectedFonts.add(it.fileName) }
                    pendingFonts.values.forEach { expectedFonts.add(it.fileName) }
                    val remoteFonts = fontsDir.listFiles()
                    listedFonts = remoteFonts
                    snapshot.fonts.forEach { font ->
                        val bytes = fontFileStore.readFont(font.fileName)
                        if (bytes != null && bytes.isNotEmpty()) {
                            writeIfChanged(
                                fontsDir, font.fileName, "application/octet-stream", bytes,
                                existing = remoteFonts.fontNamed(font.fileName)
                            )
                        }
                    }
                }

                val originalsDir = syncDir.findFile(BackupPaths.ORIGINALS_DIRECTORY)
                    ?: syncDir.createDirectory(BackupPaths.ORIGINALS_DIRECTORY)
                val originalGroups = originalsDir?.let(::listOriginals)
                val unavailableOriginals = originalDownloads.unavailable
                val identities = WorkIdentityIndex.snapshot(snapshot.works)
                val heldOriginalIds = unavailableOriginals.mapTo(HashSet()) { id ->
                    // The incoming work may have merged into a different local UUID.
                    val incoming = originalRetryWorks[id]
                    identities.existingWork(incoming?.ao3WorkID?.toLong(), incoming?.sourceURL, id)
                        ?.id?.let(BackupPaths::normalizeIdForComparison) ?: id
                }
                snapshot.works.forEach { work ->
                    val id = BackupPaths.normalizeIdForComparison(work.id)
                    if (id in heldOriginalIds) return@forEach
                    try {
                        val source = workFileStore.originalFile(id)
                        if (source != null) {
                            if (originalsDir == null || originalGroups == null) {
                                throw IOException("Could not open Originals")
                            }
                            writeSyncOriginal(originalsDir, originalGroups, id, source)
                        } else if (Files.exists(workFileStore.conversionRecordPath(id))) {
                            throw IOException("Original is missing for $id")
                        }
                    } catch (error: IOException) {
                        omittedOriginalTitles += work.title.ifBlank { work.id }
                        android.util.Log.w("SyncRepository", "An imported original could not be included", error)
                    }
                }
                val localWorkIds = manifestOut.works.mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }
                val retryWorks = originalRetryWorks.filterKeys { it !in localWorkIds }.values
                retryWorks.forEach { expectedWorks.add(BackupPaths.iosEpubAssetIdentifier(it.id)) }
                val keptOriginalIds = localWorkIds + originalRetryWorks.keys

                // DATA-16 fix round 1 (review P2-1). With no live manifest it could read, this run
                // publishes what it recovered, and the folder's files this manifest does not list
                // may be another device's: the manifest that listed them is what was lost. They
                // are kept from every prune until another device writes over this manifest
                // ([FolderSyncRecoveryHold]); any other orphan is still pruned.
                val recoveredHold = if (!liveReadable) {
                    val expectedWorkKeys = expectedWorks.mapTo(HashSet(), BackupPaths::fontFileNameKey)
                    val expectedFontKeys = expectedFonts.mapTo(HashSet(), BackupPaths::fontFileNameKey)
                    FolderSyncRecoveryHold.Held(
                        digests = emptySet(),
                        works = listedWorks.filter { (key, file) ->
                            key !in expectedWorkKeys && file.name?.let(BackupPaths::isSyncEpubFileName) == true
                        }.keys,
                        fonts = listedFonts.mapNotNull { it.name }
                            .filter(BackupPaths::isSyncFontFileName)
                            .map(BackupPaths::fontFileNameKey)
                            .filterTo(HashSet()) { it !in expectedFontKeys },
                        originals = originalGroups?.groups?.keys.orEmpty().filterTo(HashSet()) { it !in keptOriginalIds }
                    )
                } else null
                val holdAfter = when {
                    holdInForce != null && recoveredHold != null -> holdInForce.adding(recoveredHold)
                    holdInForce != null -> holdInForce
                    recoveredHold != null && !recoveredHold.protectsNothing -> recoveredHold
                    else -> null
                }

                // iOS `performSyncUp` needs a current index. A provider's dates can be
                // absent, coarse, or the time of a download, so compare the bytes: if another
                // device wrote the manifest after this run read it, the manifest about to be
                // written does not know what that one lists. Writing it would drop those
                // records from the folder's only index. This run stops, and the next reads
                // the new manifest first.
                // The commit point.
                val localFontKeys = manifestOut.fonts.mapTo(HashSet()) { BackupPaths.fontFileNameKey(it.fileName) }
                val manifestJson = BackupJson.encodeToJsonElement(
                    KudosBackupManifest.serializer(),
                    manifestOut.copy(
                        works = manifestOut.works.map { work ->
                            epubDigests[BackupPaths.normalizeIdForComparison(work.id)]
                                ?.let { work.copy(epubDigest = it) } ?: work
                        } + retryWorks,
                        fonts = manifestOut.fonts + pendingFonts.values.filter {
                            BackupPaths.fontFileNameKey(it.fileName) !in localFontKeys
                        }
                    )
                ).jsonObject
                // What the folder's manifest held that this build does not know stays in the
                // manifest this build writes. A folder whose own manifest is unreadable and
                // has no usable .bak only falls back to the store if that store already
                // belonged to this folder. An empty folder is no exception: the synced store
                // is folder-scoped. The pending manual import is this device's own and still
                // reaches every destination, folded over the store when there is one.
                val storeBase = lastManifestStore.takeIf {
                    !hasUsableFolderManifest && it.belongsToFolder(uri.toString())
                }?.load()
                val replacedJson = effectiveReadManifestJson ?: when {
                    storeBase != null && pendingImport != null -> mergeImportedManifestJson(pendingImport, storeBase)
                    else -> storeBase ?: pendingImport
                }
                fun encode(replaced: JsonObject?) = BackupJson.encodeToString(
                    JsonObject.serializer(),
                    carryUnknownRecordKeys(manifestJson, replaced)
                ).toByteArray(Charsets.UTF_8)
                var manifestBytes = encode(replacedJson)
                // Over the read cap, carry only what the folder's manifest already held (what parity
                // carried) and keep the pending import for a later sync. Never refuse: parity
                // publishes whatever it builds.
                var pendingHeldBack = false
                if (manifestBytes.size.toLong() > BackupLimits.manifestReadLimit() && pendingImport != null) {
                    pendingHeldBack = true
                    manifestBytes = encode(readManifestJson)
                    android.util.Log.w("SyncRepository", "Pending import data held back: the manifest would exceed the read cap")
                }
                beforeManifestCommit()
                if (!liveManifestUnchanged(syncDir, manifestBytesAtRead)) {
                    throw IOException("Sync folder changed during sync. Try syncing again.")
                }
                if (generation != folderGeneration || getSyncFolderUri() != uri) {
                    throw IOException("Sync folder changed during sync. Try syncing again.")
                }
                val publishedDigest = BackupPaths.sha256(manifestBytes)
                // Before the write: a run that stops between the write and the record below must
                // not leave this device's own manifest looking like another device's.
                holdAfter?.let { recoveryHold.save(folderKey, it.copy(digests = it.digests + publishedDigest)) }
                writeManifest(syncDir, manifestBytes, backup = manifestBytesAtRead.takeIf { liveReadable })
                if (generation != folderGeneration || getSyncFolderUri() != uri) {
                    throw IOException("Sync folder changed during sync. Try syncing again.")
                }
                when {
                    holdAfter != null -> recoveryHold.save(
                        folderKey,
                        holdAfter.copy(
                            digests = setOfNotNull(
                                publishedDigest,
                                liveDigestAtRead?.takeIf { holdInForce != null && it in holdInForce.digests }
                            )
                        )
                    )
                    heldBefore != null -> recoveryHold.clear(folderKey)
                }
                lastManifestStore.save(manifestBytes, folderUri = uri.toString())
                if (!pendingHeldBack) pendingImportManifestStore.clear()
                foldedConflicts.forEach { it.delete() }
                // Remembered only when nothing is outstanding (iOS withholds its stamp the same
                // way): a work still owed an EPUB, or one whose file has gone missing from this
                // device, is looked for again by the next sync.
                val settled = folderViewIsCurrent && unavailableOriginals.isEmpty() && omittedOriginalTitles.isEmpty() &&
                    snapshot.works.none { work ->
                        work.remoteEpubPending ||
                            (work.hasEpub && BackupPaths.normalizeIdForComparison(work.id) !in snapshot.epubWorkIds)
                    }
                // Written before the sync reports success, hence commit.
                context.getSharedPreferences("pronunciation-sync", Context.MODE_PRIVATE).edit(commit = true) {
                    putString("nativeManifestDigest", BackupPaths.sha256(manifestBytes))
                    // DATA-6: written by a build that carries writing recovery copies itself.
                    putString(WRITING_RECOVERY_MANIFEST_DIGEST, BackupPaths.sha256(manifestBytes))
                }
                settingsRepository.updateSyncLastManifestDigest(
                    if (settled) BackupPaths.sha256(manifestBytes) else null
                )

                // Only now drop asset files that no manifest record references any
                // more. Pruning *before* the commit point, as this used to, means a
                // crash in between leaves assets deleted while the manifest still
                // lists them — iOS prunes after its own commit for exactly this
                // reason.
                if (folderViewIsCurrent) {
                    // DATA-16 (iOS T-685): only files shaped like the ones this app writes. An
                    // HTML copy, another format or anything else in these folders is another
                    // version's or someone else's, and stays.
                    // Fix round 1 (P2-1): and none a recovery publish could not account for.
                    worksDir?.let {
                        removeOrphans(it, expectedWorks + holdAfter?.works.orEmpty(), BackupPaths::isSyncEpubFileName)
                    }
                    fontsDir?.let {
                        removeOrphans(it, expectedFonts + holdAfter?.fonts.orEmpty(), BackupPaths::isSyncFontFileName)
                    }
                    originalsDir?.takeIf { omittedOriginalTitles.isEmpty() }?.let { directory ->
                        removeOrphanedOriginals(directory, keptOriginalIds + holdAfter?.originals.orEmpty())
                    }
                }
                snapshot.pronunciationsUnreadable
            }

            settingsRepository.updateSyncLastSyncAt(clock())
            settingsRepository.updateSyncHasPendingChanges(
                originalDownloads.unavailable.isNotEmpty() || omittedOriginalTitles.isNotEmpty()
            )
            val waitingCount = (originalDownloads.pending - originalDownloads.failed).size
            val subject = if (waitingCount == 1) "original file is" else "original files are"
            return absorbed.copy(
                foldedConflicts = foldedConflicts.size,
                warning = listOfNotNull(
                    PRONUNCIATIONS_EXPORT_WARNING.takeIf { pronunciationsUnreadable },
                    originalRestoreWarning(originalDownloads.failed.size),
                    "$waitingCount $subject still waiting to sync.".takeIf { waitingCount > 0 },
                    originalExportWarning(omittedOriginalTitles.sorted())
                ).takeIf { it.isNotEmpty() }?.joinToString("\n")
            )
        } catch (e: CancellationException) {
            throw e
        } catch (_: ImportDeclined) {
            return SyncResult.Success()
        } catch (e: Exception) {
            return SyncResult.Error(e.message ?: "Sync failed.")
        }
    }
    
    private fun writeIfChanged(
        dir: DocumentFile,
        fileName: String,
        mimeType: String,
        data: ByteArray,
        existing: DocumentFile? = dir.findFile(fileName),
        recase: Boolean = false
    ) {
        var file = existing
        // An EPUB an older Android build named in lowercase is replaced by one under iOS's
        // name, not kept: a released iOS build looks for the exact name, and neither reads nor
        // keeps another. Deleted and written again, not renamed: a phone's shared storage
        // ignores letter case, and a rename that changes only the case is refused there or
        // lands on a "name (1)" copy. If the write then fails the folder is without the file
        // until the next sync; this device holds the bytes, and the run fails loudly.
        if (recase && file != null && file.name != fileName) {
            file.delete()
            file = null
        }
        if (file != null && file.length() == data.size.toLong()) {
            // Equal length is not equal content. Skipping on length alone means an
            // edit that happens to keep the byte count — a typo fix, a same-width
            // metadata tweak — never syncs at all. The length check is kept as the
            // cheap reject, so the read below only happens when it cannot already
            // prove a difference.
            val existing = runCatching {
                context.contentResolver.openInputStream(file.uri)?.use { it.readBytes() }
            }.getOrNull()
            if (existing != null && existing.contentEquals(data)) return
        }
        if (file == null) {
            file = dir.createFile(mimeType, fileName)
        }
        val target = file ?: throw IOException("Could not create $fileName.")
        val output = context.contentResolver.openOutputStream(target.uri, "wt")
            ?: throw IOException("Could not write $fileName.")
        output.use { it.write(data) }
    }

    /**
     * The `.bak`, read because the live manifest is missing or cut short: null when it is absent,
     * cannot be read, or is cut short too. Whole JSON that does not decode is refused as the
     * live manifest is (DATA-16, iOS T-685): it is a newer version's record of what the folder
     * lists, and the manifest this run would write from its own library would drop that.
     */
    private fun decodeBackupManifestOrRefuse(file: DocumentFile?): Pair<KudosBackupManifest, JsonObject?>? {
        if (file == null) return null
        val bytes = try {
            context.contentResolver.openInputStream(file.uri)?.use { input ->
                input.readLimitedBytes(BackupPaths.MANIFEST_BACKUP, BackupLimits.manifestReadLimit())
            }
        } catch (_: BackupError.EntryTooLarge) {
            // Fix round 1 (review P3-1): more than this device reads is not "no manifest". It may
            // list what the lost live manifest did; a manifest written from this library would
            // drop that. The run stops as it does for a live manifest over the limit.
            throw IOException(UNREADABLE_MANIFEST_MESSAGE)
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            null
        } ?: return null
        val decoded = runCatching { BackupValidator.decodeManifestWithRaw(bytes) }.getOrNull()
        if (decoded == null && isWholeJsonObject(bytes)) throw IOException(NEWER_MANIFEST_MESSAGE)
        return decoded
    }

    /** Decodes a manifest document and keeps its raw JSON object, or null if absent/unreadable. */
    private fun decodeManifestWithRawOrNull(file: DocumentFile?): Pair<KudosBackupManifest, JsonObject?>? {
        if (file == null) return null
        return runCatching {
            val bytes = context.contentResolver.openInputStream(file.uri)?.use { input ->
                input.readLimitedBytes(BackupPaths.MANIFEST, BackupLimits.manifestReadLimit())
            } ?: return@runCatching null
            BackupValidator.decodeManifestWithRaw(bytes)
        }.getOrNull()
    }

    private fun extractManifestJsonFromZip(zipFile: java.io.File): JsonObject? = runCatching {
        BackupZipArchive.open(zipFile).use { zip ->
            val entry = zip.entry(BackupPaths.MANIFEST) ?: return@use null
            if (entry.uncompressedSize > BackupLimits.manifestReadLimit()) return@use null
            parseJsonObjectOrNull(zip.readBytes(entry, BackupLimits.manifestReadLimit()))
        }
    }.getOrNull()

    /**
     * The live manifest's bytes, null when the folder has none. A manifest that is there and
     * cannot be read (a provider that is offline, a file over the limit) throws: it is not a
     * missing one, and what was not read is not written over.
     */
    private fun readLiveManifest(syncDir: DocumentFile): ByteArray? {
        val file = syncDir.findFile(BackupPaths.MANIFEST) ?: return null
        return try {
            (context.contentResolver.openInputStream(file.uri) ?: throw IOException()).use {
                it.readLimitedBytes(BackupPaths.MANIFEST, BackupLimits.manifestReadLimit())
            }
        } catch (error: Exception) {
            throw IOException(UNREADABLE_MANIFEST_MESSAGE)
        }
    }

    /** [readLiveManifest] compared to [expected] as it streams: a second copy of the file is never held. */
    private fun liveManifestUnchanged(syncDir: DocumentFile, expected: ByteArray?): Boolean {
        val file = syncDir.findFile(BackupPaths.MANIFEST) ?: return expected == null
        if (expected == null) return false
        return try {
            (context.contentResolver.openInputStream(file.uri) ?: throw IOException()).use { it.hasExactly(expected) }
        } catch (error: Exception) {
            throw IOException(UNREADABLE_MANIFEST_MESSAGE)
        }
    }

    // Strict JSON, not `BackupJson`: that one is lenient, and reads a bare word as a value.
    private fun isWholeJsonObject(bytes: ByteArray): Boolean = isStrictJsonObject(bytes)

    /** What importing one manifest left in the folder untaken. */
    private class ImportOutcome(
        /** False when a file the manifest lists is in the folder and could not be taken. */
        val complete: Boolean,
        /** The fonts among those, by file name. */
        val pendingFonts: Map<String, BackupFont>,
        /**
         * The first batch's summary. Later batches re-merge the same manifest,
         * so absorbing each one would count every work again.
         */
        val summary: BackupRestoreSummary,
        val originals: OriginalDownloads
    )

    /**
     * Merges [manifest] and the files it lists that are in the folder. A file the manifest
     * lists and the folder does not hold is nothing to fetch, as on iOS
     * (`readChangedRemoteAssets`): it may arrive later or be gone for good, and counting it as
     * outstanding would hold every later sync back for a file that never comes.
     */
    private suspend fun importManifest(syncDir: DocumentFile, manifest: KudosBackupManifest): ImportOutcome {
        val fontFiles = mutableMapOf<String, ByteArray>()
        val pendingFonts = linkedMapOf<String, BackupFont>()
        var totalFontBytes = 0L
        var complete = true

        val remoteFonts = syncDir.findFile(BackupPaths.FONTS_DIRECTORY)?.listFiles().orEmpty()
        manifest.fonts.forEach { font ->
            val file = remoteFonts.fontNamed(font.fileName) ?: return@forEach
            val path = "${BackupPaths.FONTS_DIRECTORY}/${font.fileName}"
            // iOS `readChangedRemoteAssets`: a font over the per-file limit, or one that
            // cannot be read, is left out of this pass and must not block the rest of the
            // manifest. Throwing here, as this used to, failed the whole sync every time
            // the folder held such a font.
            val bytes = runCatching {
                context.contentResolver.openInputStream(file.uri)?.use { it.readFontBytes(path) }
            }.getOrNull()
            if (bytes == null) {
                pendingFonts[font.fileName] = font
                return@forEach
            }
            // A font this device already holds byte for byte is not offered to the merge at
            // all (iOS leaves it out of the incoming set): the restore validator caps the
            // whole set it is given, so counting settled fonts against it meant a library
            // larger than one pass's allowance never finished arriving. One that would take
            // the pass over the allowance waits for the next sync.
            if (fontFileStore.readFont(font.fileName)?.contentEquals(bytes) == true) return@forEach
            if (totalFontBytes + bytes.size > maxFontPassBytes) {
                pendingFonts[font.fileName] = font
                return@forEach
            }
            totalFontBytes += bytes.size
            fontFiles[font.fileName] = bytes
        }

        // iOS writes the UUID in capitals; older Android builds wrote it lowercase.
        val remoteWorks = syncDir.findFile(BackupPaths.WORKS_DIRECTORY)?.childrenByLowercaseName().orEmpty()
        // Only the EPUBs that differ from this device's copies are read (iOS
        // `readChangedRemoteAssets`), and only a batch at a time. Reading every listed EPUB into
        // one map, as this used to, held a whole library in memory at once on every sync. The
        // manifest is merged again with each batch: a merge that brings nothing new changes
        // nothing, and each work is offered once.
        var next = 0
        var countedThisManifest = false
        var manifestSummary = BackupRestoreSummary()
        do {
            val epubFiles = mutableMapOf<String, ByteArray>()
            var batchBytes = 0L
            while (next < manifest.works.size && batchBytes < maxEpubBatchBytes) {
                val work = manifest.works[next++]
                if (!work.hasEPUB) continue
                val file = remoteWorks[BackupPaths.iosEpubAssetIdentifier(work.id).lowercase(Locale.ROOT)]
                    ?: continue
                if (isUnchangedLocally(work, file)) continue
                // There and not readable, or larger than an archive entry may be: outstanding,
                // as on iOS. Read whole and unbounded, as this used to be, one oversized file
                // named like an EPUB ended the app.
                val bytes = runCatching {
                    context.contentResolver.openInputStream(file.uri)?.use {
                        it.readLimitedBytes(file.name.orEmpty(), BackupLimits.inMemoryEntryLimit())
                    }
                }.getOrNull()
                if (bytes == null) {
                    complete = false
                    continue
                }
                epubFiles[work.id] = bytes
                batchBytes += bytes.size
            }
            // The batches are one restore; only the last marks queued works preserved
            // (see `BackupMergeService.merge`).
            val summary = backupRepository.importPackage(
                KudosBackupPackage(manifest, epubFiles, fontFiles),
                normalizeQueuePreservation = next >= manifest.works.size,
                admit = this::folderImportStillAllowed,
                fromSync = true
            )
            if (!countedThisManifest) {
                manifestSummary = summary
                countedThisManifest = true
            }
            if (summary.pronunciationsRestoreFailed) {
                throw IOException("Could not save pronunciation corrections. The sync folder was kept; try again.")
            }
            // Fonts are restored once per manifest, with the first batch (iOS
            // `readChangedRemoteAssets`). Offered again with each batch, a font whose name
            // collides with a local one gained another suffixed copy every time.
            fontFiles.clear()
        } while (next < manifest.works.size)

        val originals = importOriginals(syncDir, manifest)
        return ImportOutcome(
            complete && pendingFonts.isEmpty() && originals.unavailable.isEmpty(),
            pendingFonts, manifestSummary, originals
        )
    }

    private class OriginalDownloads {
        val pending = mutableSetOf<String>()
        val failed = mutableSetOf<String>()
        val unavailable: Set<String> get() = pending + failed
    }

    private class OriginalListing(
        val files: Map<String, DocumentFile>,
        val groups: Map<String, BackupPaths.OriginalEntries>
    )

    private fun listOriginals(directory: DocumentFile): OriginalListing {
        val files = directory.listFiles().mapNotNull { file -> file.name?.let { it to file } }.toMap()
        val names = files.keys.mapNotNull { name ->
            when {
                name.startsWith(".") && name.endsWith(".icloud") -> name.removePrefix(".").removeSuffix(".icloud")
                name.startsWith(".") -> null
                else -> name
            }
        }.toSet()
        return OriginalListing(files, BackupPaths.groupOriginalFiles(names))
    }

    private fun readOriginalDocument(listing: OriginalListing, name: String): ByteArray =
        withOriginalInput(listing, name) { it.readLimitedBytes(name, BackupLimits.inMemoryEntryLimit()) }

    private fun <T> withOriginalInput(listing: OriginalListing, name: String, read: (InputStream) -> T): T {
        val file = listing.files[name] ?: throw IOException("Waiting for $name")
        if (!file.isFile || file.length() > BackupLimits.inMemoryEntryLimit()) throw IOException("Cannot read $name")
        return try {
            context.contentResolver.openInputStream(file.uri)?.use(read) ?: throw IOException("Cannot read $name")
        } catch (error: BackupError.EntryTooLarge) {
            throw IOException(error.message, error)
        } catch (error: SecurityException) {
            throw IOException("Cannot read $name", error)
        }
    }

    private suspend fun importOriginals(syncDir: DocumentFile, manifest: KudosBackupManifest): OriginalDownloads {
        val result = OriginalDownloads()
        val directory = syncDir.findFile(BackupPaths.ORIGINALS_DIRECTORY) ?: return result
        val listing = listOriginals(directory)
        val listed = manifest.works.mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }
        var batch = mutableMapOf<String, ByteArray>()
        var batchBytes = 0L
        suspend fun flush() {
            if (batch.isEmpty()) return
            result.failed += backupRepository.importOriginalFiles(manifest, batch, admit = this::folderImportStillAllowed)
            batch = mutableMapOf()
            batchBytes = 0L
        }
        listing.groups.forEach { (id, entries) ->
            if (id !in listed) return@forEach
            val record = try {
                entries.record?.let { readOriginalDocument(listing, it) }
            } catch (error: IOException) {
                result.pending += id
                null
            }
            try {
                val incoming = WorkConversionRecord.decode(record)
                // Use the folder's ID here. An original under a different UUID still has
                // to go through BackupRepository's identity remap before its alias can be pruned.
                val local = workFileStore.originalFile(id)
                val localRecord = local?.let { WorkConversionRecord.decode(workFileStore.readConversionRecord(id)) }
                if (localRecord != null && (incoming == null || incoming.convertedAt <= localRecord.convertedAt)) {
                    return@forEach
                }
                val name = entries.documentName(id, incoming)
                    ?: throw IOException("Waiting for original of $id")
                if (local != null && localRecord == null) {
                    // A late record can be attached only if its source matches the local file.
                    val remote = listing.files[name] ?: throw IOException("Waiting for $name")
                    if (record == null || remote.length() != Files.size(local)) return@forEach
                }
                val bytes = readOriginalDocument(listing, name)
                batch[name] = bytes
                batchBytes += bytes.size
                if (entries.record != null && record != null) {
                    batch[entries.record] = record
                    batchBytes += record.size
                }
            } catch (error: IOException) {
                result.pending += id
            }
            if (batchBytes >= maxEpubBatchBytes) flush()
        }
        flush()
        return result
    }

    /**
     * iOS `readChangedRemoteAssets`: size is the change signal, and when the sizes are equal the
     * manifest's digest settles it. A manifest with no digest was written before digests
     * existed, and the byte count is all there is.
     */
    private fun isUnchangedLocally(work: BackupWork, remote: DocumentFile): Boolean {
        val local = workFileStore.workEpubPath(work.id)
        if (!Files.isRegularFile(local) || Files.size(local) != remote.length()) return false
        val remoteDigest = work.epubDigest.orEmpty()
        return remoteDigest.isEmpty() || remoteDigest == BackupPaths.sha256(Files.readAllBytes(local))
    }

    private fun InputStream.readFontBytes(path: String): ByteArray =
        readLimitedBytes(path, BackupLimits.MAX_FONT_ENTRY_BYTES)


    /**
     * Writes the manifest over the one that is there, and never takes it away first.
     *
     * This used to demote the live manifest to `.bak` and rename a temp into its place, which
     * left the folder with no `manifest.json` in between. iOS reads a folder with files and no
     * manifest as a first write: it publishes its own library and prunes every file that
     * library does not list. A manifest that is cut short instead cannot be read by either
     * app, and neither prunes by what it could not read; the next run repairs it. So the
     * manifest this run read goes to `.bak` as a copy ([backup], null when it was unreadable),
     * and the live file is then written in place.
     *
     * A folder with no manifest yet still gets a temp renamed into place: there is nothing to
     * take away, and a first manifest is then never seen half-written.
     */
    private fun writeManifest(syncDir: DocumentFile, bytes: ByteArray, backup: ByteArray?) {
        val live = syncDir.findFile(BackupPaths.MANIFEST)
        if (live != null) {
            if (backup != null) {
                val copy = syncDir.findFile(BackupPaths.MANIFEST_BACKUP)
                    ?: syncDir.createFile("application/octet-stream", BackupPaths.MANIFEST_BACKUP)
                    ?: throw IOException("Could not create the manifest's backup copy.")
                writeDurably(copy, backup)
            }
            writeDurably(live, bytes)
            return
        }

        // A first write that died leaves a temp behind. It is never authoritative, so drop
        // it rather than let it look like a conflict copy.
        syncDir.listFiles().forEach { file ->
            if (file.name?.startsWith(BackupPaths.MANIFEST_TEMP) == true) file.delete()
        }
        // createDocument may append its own extension for the MIME type, so the
        // temp is never looked up by name again — we keep the handle we were given.
        val temp = syncDir.createFile("application/json", BackupPaths.MANIFEST_TEMP)
            ?: throw IOException("Could not create a temporary manifest.")
        try {
            writeDurably(temp, bytes)
        } catch (error: Exception) {
            temp.delete()
            throw error
        }
        DocumentsContract.renameDocument(context.contentResolver, temp.uri, BackupPaths.MANIFEST)
    }

    /** Writes [bytes] as the whole of [file], and has them on disk before returning. */
    private fun writeDurably(file: DocumentFile, bytes: ByteArray) = writeDurably(file) { it.write(bytes) }

    private fun writeDurably(file: DocumentFile, write: (OutputStream) -> Unit) {
        val descriptor = context.contentResolver.openFileDescriptor(file.uri, "wt")
            ?: throw IOException("Could not open ${file.name} for writing.")
        ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
            write(output)
            output.flush()
            descriptor.fileDescriptor.sync()
        }
    }

    private fun writeSyncOriginal(
        directory: DocumentFile, listing: OriginalListing, id: String, source: Path
    ) {
        val sourceSize = Files.size(source)
        if (sourceSize !in 1..BackupLimits.inMemoryEntryLimit()) throw IOException("Cannot read ${source.fileName}")
        val extension = source.fileName.toString().substringAfterLast('.', "")
        val name = BackupPaths.iosOriginalFileName(id, extension)
        val recordName = BackupPaths.iosConversionRecordFileName(id)
        val recordPath = workFileStore.conversionRecordPath(id)
        val recordBytes = try {
            if (Files.notExists(recordPath)) null else {
                if (!Files.isRegularFile(recordPath) || Files.size(recordPath) > BackupLimits.inMemoryEntryLimit()) {
                    throw IOException("Cannot read $recordName")
                }
                Files.readAllBytes(recordPath)
            }
        } catch (error: IOException) {
            android.util.Log.w("SyncRepository", "An original's conversion record could not be read", error)
            null
        }
        val record = WorkConversionRecord.decode(recordBytes)
        val previous = listing.groups[id]
        val previousRecordName = previous?.record
        val previousRecordBytes = previousRecordName?.let { readOriginalDocument(listing, it) }
        val previousRecord = WorkConversionRecord.decode(previousRecordBytes)
        // Sync-down can have read an older revision of the folder.
        val order = if (previousRecord != null && record != null) {
            record.convertedAt.compareTo(previousRecord.convertedAt)
        } else null
        if (order != null && order < 0) return
        val previousName = previous?.documentName(id, previousRecord)
        if (previousName == null && !previous?.documents.isNullOrEmpty()) throw IOException("Ambiguous original for $id")
        val previousSize = previousName?.let {
            val file = listing.files[it] ?: throw IOException("Waiting for $it")
            if (!file.isFile) throw IOException("Cannot read $it")
            file.length()
        }
        val recordsMatch = previousRecordBytes.contentEquals(recordBytes) || order == 0
        // DATA-7 (X-16), iOS `writeSyncOriginal`: the folder's copy is the same original only when
        // its bytes are, not its length. A size the provider reports that differs rules a match out;
        // an equal (or unreported, 0) size is settled by reading both.
        val sameBytes by lazy {
            previousName != null && (previousSize == 0L || previousSize == sourceSize) &&
                withOriginalInput(listing, previousName) { it.hasExactly(source) }
        }
        if (recordsMatch && sameBytes) return

        fun stillHasExpectedRecord(): Boolean {
            if (previousRecordName == null || previousRecordBytes == null) return true
            return readOriginalDocument(listing, previousRecordName).contentEquals(previousRecordBytes)
        }
        // A missing or unreadable date cannot order different records: the same bytes keep the
        // folder's original and only a missing record is written.
        if (order == null && !recordsMatch && sameBytes) {
            if (recordBytes != null && previousRecordBytes == null) {
                val recordWrite = OriginalRecordWrite(recordName, recordBytes, previous = null)
                writeOriginalPair(directory, listing, record = recordWrite)
            }
            return
        }
        val canRefill = previousName == null && record != null && record == previousRecord
        if (previous != null && (order == null || order <= 0) && !canRefill) {
            throw IOException("Cannot order originals for $id")
        }
        val destination = previousName?.takeIf { it.equals(name, ignoreCase = true) } ?: name
        val recordWrite = recordBytes?.takeUnless { previousRecordBytes?.contentEquals(it) == true }?.let {
            OriginalRecordWrite(previousRecordName ?: recordName, it, previousRecordBytes)
        }
        if (!stillHasExpectedRecord()) return
        writeOriginalPair(
            directory, listing,
            source = destination to source,
            record = recordWrite,
            obsoleteSource = previousName?.takeIf { it != destination }?.let(listing.files::getValue),
            canWriteSource = ::stillHasExpectedRecord
        )
    }

    private data class OriginalRecordWrite(val name: String, val bytes: ByteArray, val previous: ByteArray?)

    /** SAF has no atomic replace. Restore touched documents if publishing either half fails. */
    private fun writeOriginalPair(
        directory: DocumentFile,
        listing: OriginalListing,
        source: Pair<String, Path>? = null,
        record: OriginalRecordWrite? = null,
        obsoleteSource: DocumentFile? = null,
        canWriteSource: () -> Boolean = { true }
    ) {
        val undo = mutableListOf<() -> Unit>()
        var stagedCopy: Path? = null
        fun write(name: String, restore: (DocumentFile) -> Unit, content: (OutputStream) -> Unit) {
            val existing = listing.files[name]
            val target = existing ?: directory.createFile("application/octet-stream", name)
                ?: throw IOException("Could not create $name")
            undo += {
                if (existing == null) {
                    if (!target.delete()) throw IOException("Could not remove $name")
                } else {
                    restore(target)
                }
            }
            writeDurably(target, content)
        }
        try {
            source?.let { (name, path) ->
                val staged = if (name in listing.files) {
                    // Keep a disk copy for rollback before replacing a provider's document.
                    Files.createTempFile(context.cacheDir.toPath(), ".original-sync-", ".tmp").also { temp ->
                        stagedCopy = temp
                        withOriginalInput(listing, name) { input ->
                            Files.newOutputStream(temp).use { input.copyLimitedTo(it, name, BackupLimits.inMemoryEntryLimit()) }
                        }
                    }
                } else null
                if (!canWriteSource()) throw IOException("Conversion record changed while preparing $name")
                write(name, restore = { target ->
                    writeDurably(target) { output -> Files.newInputStream(checkNotNull(staged)).use { it.copyTo(output) } }
                }) { output -> Files.newInputStream(path).use { it.copyTo(output) } }
            }
            record?.let { (name, bytes, previous) ->
                write(name, restore = { target -> writeDurably(target, checkNotNull(previous)) }) { it.write(bytes) }
            }
            if (obsoleteSource != null && !obsoleteSource.delete()) throw IOException("Could not remove old original")
        } catch (error: IOException) {
            undo.asReversed().forEach { restore ->
                runCatching(restore).onFailure(error::addSuppressed)
            }
            throw error
        } finally {
            stagedCopy?.let { runCatching { Files.deleteIfExists(it) } }
        }
    }

    /**
     * iOS `removeOrphanedOriginals`: by the work a file belongs to, since a work can have two
     * files here and the extension is whatever was imported. Anything not shaped like one of
     * ours is left strictly alone.
     */
    private fun removeOrphanedOriginals(directory: DocumentFile, keepingWorkIds: Set<String>) {
        directory.listFiles().forEach { file ->
            val name = file.name ?: return@forEach
            if (name.startsWith(".")) return@forEach
            val (workId, isRecord) = BackupPaths.parseOriginalFileName(name) ?: return@forEach
            // Legacy suffixed files can be restored, but iOS only prunes canonical paths.
            if (!isRecord && !name.substringBeforeLast('.').equals(workId, ignoreCase = true)) return@forEach
            if (workId !in keepingWorkIds) file.delete()
        }
    }

    /**
     * The font in a folder listing called [name]: as written, else by its composed form (iOS
     * compares names so). Letter case is not folded: two fonts can differ only by it.
     */
    private fun Array<out DocumentFile>.fontNamed(name: String): DocumentFile? {
        firstOrNull { it.name == name }?.let { return it }
        val composed = Normalizer.normalize(name, Normalizer.Form.NFC)
        return firstOrNull { file -> file.name?.let { Normalizer.normalize(it, Normalizer.Form.NFC) } == composed }
    }

    /**
     * Deletes the files in [directory] that [isOurs] recognises and [expected] does not list.
     * DATA-16 (iOS T-685): this used to delete every file the run did not list, which took an
     * iOS HTML copy (`Works/<uuid>.html`, `docs/html-library/DESIGN.md`) or any format this
     * build does not know along with the EPUBs no work owns any more. A file this app would not
     * have written is never this app's to remove.
     */
    private fun removeOrphans(directory: DocumentFile, expected: Set<String>, isOurs: (String) -> Boolean) {
        // An expected file under another case is still that file.
        val keep = expected.mapTo(HashSet()) { BackupPaths.fontFileNameKey(it) }
        directory.listFiles().forEach { file ->
            val name = file.name ?: return@forEach
            if (name.startsWith(".")) return@forEach // hidden and system files, as iOS skips them
            if (!isOurs(name) || !file.isFile) return@forEach
            if (BackupPaths.fontFileNameKey(name) !in keep) file.delete()
        }
    }

    /**
     * One listing of a folder, by lowercase name: a `findFile` per work lists it every time.
     * Storage that tells letter case apart can hold an old lowercase EPUB beside iOS's; the
     * one in capitals sorts first and is the one taken, as it is the one iOS reads.
     */
    private fun DocumentFile.childrenByLowercaseName(): Map<String, DocumentFile> =
        listFiles().filter { it.name != null }.sortedByDescending { it.name }
            .associateBy { BackupPaths.fontFileNameKey(it.name!!) }
}

sealed interface SyncResult {
    /**
     * [foldedConflicts] counts the conflict manifests merged in on this run
     * (iOS `FolderSyncResult.foldedConflicts`). Two devices quietly colliding is
     * exactly the situation a user needs told about, and the fold is silent
     * otherwise — nothing else in the UI would ever hint it happened.
     */
    data class Success(
        val foldedConflicts: Int = 0,
        val warning: String? = null,
        /** iOS `FolderSyncResult.restoredWorks`. */
        val restoredWorks: Int = 0,
        val suppressedQueues: Int = 0,
        val revivedQueues: Int = 0,
        val ambiguousQueueConflicts: Int = 0
    ) : SyncResult {
        /**
         * iOS `FolderSyncResult.absorb`. Android has no read/write flags, so
         * this sums the five counts and keeps this result's warning.
         */
        fun absorb(other: Success): Success = copy(
            foldedConflicts = foldedConflicts + other.foldedConflicts,
            restoredWorks = restoredWorks + other.restoredWorks,
            suppressedQueues = suppressedQueues + other.suppressedQueues,
            revivedQueues = revivedQueues + other.revivedQueues,
            ambiguousQueueConflicts = ambiguousQueueConflicts + other.ambiguousQueueConflicts
        )

        fun absorb(summary: BackupRestoreSummary): Success = absorb(
            Success(
                restoredWorks = summary.worksRestored,
                suppressedQueues = summary.suppressedQueues,
                revivedQueues = summary.revivedQueues,
                ambiguousQueueConflicts = summary.ambiguousQueueConflicts
            )
        )

        /**
         * The sync footnote. iOS lists the same counts on Sync Details
         * (Conflicts Folded, Works Restored, Queues Suppressed, Queues Revived,
         * Ambiguous Queue Conflicts). A zero stays off the page.
         */
        fun footnoteLines(): List<String> = buildList {
            if (foldedConflicts > 0) {
                add(
                    if (foldedConflicts == 1) {
                        "Merged 1 conflicting copy from another device."
                    } else {
                        "Merged $foldedConflicts conflicting copies from other devices."
                    }
                )
            }
            if (restoredWorks > 0) {
                add(
                    if (restoredWorks == 1) {
                        "Restored 1 work from another device."
                    } else {
                        "Restored $restoredWorks works from other devices."
                    }
                )
            }
            if (suppressedQueues > 0) {
                add(
                    if (suppressedQueues == 1) {
                        "Skipped 1 previously deleted queue."
                    } else {
                        "Skipped $suppressedQueues previously deleted queues."
                    }
                )
            }
            if (revivedQueues > 0) {
                add(
                    if (revivedQueues == 1) {
                        "Restored 1 queue with newer changes than a previous deletion."
                    } else {
                        "Restored $revivedQueues queues with newer changes than a previous deletion."
                    }
                )
            }
            if (ambiguousQueueConflicts > 0) {
                add(
                    if (ambiguousQueueConflicts == 1) {
                        "Preserved 1 queue conflict because the state was ambiguous."
                    } else {
                        "Preserved $ambiguousQueueConflicts queue conflicts because the state was ambiguous."
                    }
                )
            }
        }
    }
    data class Error(val message: String) : SyncResult

    /**
     * A concurrent [SyncRepository.runSync] is already in flight; this call did
     * nothing. Treated as non-failure by lifecycle / WorkManager callers.
     */
    data object SkippedAlreadyRunning : SyncResult
}

internal fun InputStream.readLimitedBytes(path: String, limit: Long): ByteArray {
    val output = ByteArrayOutputStream()
    copyLimitedTo(output, path, limit)
    return output.toByteArray()
}

private fun InputStream.copyLimitedTo(output: OutputStream, path: String, limit: Long) {
    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
    var total = 0L
    while (true) {
        val count = read(buffer)
        if (count < 0) break
        total += count
        if (total > limit) {
            throw BackupError.EntryTooLarge(path)
        }
        output.write(buffer, 0, count)
    }
}

/** True when the stream holds exactly [expected], read in blocks. */
internal fun InputStream.hasExactly(expected: ByteArray): Boolean {
    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
    var offset = 0
    while (true) {
        val count = read(buffer)
        if (count < 0) return offset == expected.size
        if (offset + count > expected.size) return false
        for (i in 0 until count) if (buffer[i] != expected[offset + i]) return false
        offset += count
    }
}

private fun InputStream.hasExactly(expected: Path): Boolean {
    val actual = DataInputStream(this)
    val actualBytes = ByteArray(DEFAULT_BUFFER_SIZE)
    val expectedBytes = ByteArray(DEFAULT_BUFFER_SIZE)
    Files.newInputStream(expected).use { local ->
        while (true) {
            val count = local.read(expectedBytes)
            if (count < 0) return actual.read() < 0
            try {
                actual.readFully(actualBytes, 0, count)
            } catch (_: EOFException) {
                return false
            }
            for (i in 0 until count) if (actualBytes[i] != expectedBytes[i]) return false
        }
    }
}
