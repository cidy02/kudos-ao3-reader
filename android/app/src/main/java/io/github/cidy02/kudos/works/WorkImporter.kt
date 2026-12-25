package io.github.cidy02.kudos.works

import io.github.cidy02.kudos.backup.BackupPaths
import io.github.cidy02.kudos.backup.WorkRecordFieldsMerge
import io.github.cidy02.kudos.backup.readLimitedBytes
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.files.FileWriteResult
import io.github.cidy02.kudos.files.ImportedFileFormat
import io.github.cidy02.kudos.files.TextDecoding
import io.github.cidy02.kudos.works.converters.CalibreMetadata
import io.github.cidy02.kudos.works.converters.PDFWorkConverter
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadata
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.Path
import java.time.Instant
import java.util.Locale
import java.util.zip.ZipFile
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** iOS `UserEPUBImportOutcome`: what a local file import did to the Library (SHELL-13). */
enum class LocalImportOutcome { Imported, Restored, Duplicate }

sealed interface WorkImportResult {
    data class Success(
        val work: SavedWork,
        /**
         * What a local file import did ([WorkImporter.importLocalEpub], which a website download
         * through [WorkImporter.importWebEpub] also goes through). Null for AO3 work downloads
         * and for results rebuilt elsewhere (`RemoteWorkSelection`).
         */
        val localOutcome: LocalImportOutcome? = null,
        /** The format a local file was converted from, null for an EPUB (iOS `convertedFrom`). */
        val convertedFrom: ImportedFileFormat? = null
    ) : WorkImportResult
    data class Failure(
        val work: SavedWork?,
        val error: AO3Error,
        /**
         * Why a queue preservation ([WorkImporter.preserveQueuedWork]) didn't produce a file
         * (iOS `PreservationOutcome`, T-684). [PreservationOutcome.Failed] for every other call.
         */
        val preservation: PreservationOutcome = PreservationOutcome.Failed
    ) : WorkImportResult
}

class WorkImporter(
    val workRepository: WorkRepository,
    private val metadataRepository: AO3WorkMetadataRepository,
    private val downloader: AO3EpubDownloader,
    private val fileStore: WorkFileStore,
    private val cacheDir: File,
    private val merger: WorkMetadataMerger = WorkMetadataMerger(),
    private val originalPreservationMessage: () -> String = {
        "Kudos couldn't keep a copy of the original file, so it didn't import it. Check free space and try again."
    }
) {
    private val pdfConverter get() = PDFWorkConverter(cacheDir)

    /** The one work-page read that may say a work is gone (iOS `WorkAvailability.confirm`, T-684). */
    internal val availability = WorkAvailabilityCheck(workRepository) { workId, signedIn ->
        if (signedIn == null) metadataRepository.fetch(workId) else metadataRepository.fetchSignedIn(workId, signedIn)
    }

    /**
     * [markSaved] defaults true for the ordinary explicit-save/download callers.
     * Queue-add (see `WorkDetailScreen.ensureLocalThen`) passes `markSaved = false,
     * isQueuedForLater = true` so a not-yet-saved work stays queue-only
     * (`SavedWork.isQueueOnlyWork`) instead of becoming a full Library item — an
     * already-saved match still keeps `isSaved = true` either way, since the merger
     * ORs onto the existing value rather than overwriting it.
     */
    suspend fun saveMetadataOnly(
        summary: AO3WorkSummary,
        markSaved: Boolean = true,
        isQueuedForLater: Boolean = false,
        enrichMetadata: Boolean = true
    ): WorkImportResult {
        // ReadingQueueService.swift:690–731 saves listing metadata before the EPUB.
        // A series batch must not read each work page ahead of preservation.
        val metadata = if (enrichMetadata) fetchCanonical(summary.id) else null
        // Looked up after AO3 answers, so the merge starts from the work as it is now.
        val existing = findExisting(summary)
        var work = merger.merge(
            summary = summary,
            canonical = metadata,
            existing = existing,
            markSaved = markSaved,
            hasEpub = existing?.hasEpub ?: false,
            isQueuedForLater = isQueuedForLater
        )
        
        // Ensure series data is properly preserved from summary when queuing
        if (isQueuedForLater && !summary.seriesTitle.isNullOrBlank()) {
            work = work.copy(
                seriesTitle = summary.seriesTitle,
                seriesPosition = summary.seriesPosition ?: work.seriesPosition,
                seriesUrl = summary.seriesUrl ?: work.seriesUrl
            )
        }
        
        val saved = workRepository.upsert(work.stampedIfFlagsChanged(existing))
        return WorkImportResult.Success(reviveIfNeeded(existing, saved))
    }

    /**
     * A kept or queued flag the reader just changed has to carry a newer clock than the copy in
     * the sync folder: a merge takes the newer snapshot's kept flag (iOS `apply`). The merger
     * leaves the clock alone, so a work kept through it was un-kept again by the next sync.
     */
    private fun SavedWork.stampedIfFlagsChanged(existing: SavedWork?): SavedWork =
        if (existing != null && (isSaved != existing.isSaved || isQueuedForLater != existing.isQueuedForLater)) {
            copy(lastModifiedAt = workRepository.currentInstant())
        } else {
            this
        }

    suspend fun download(summary: AO3WorkSummary, onProgress: (Double) -> Unit = {}): WorkImportResult {
        val metadata = fetchCanonical(summary.id)
        // After AO3 answers: a page read meanwhile is in the work the merge starts from.
        val existing = findExisting(summary)
        val merged = workRepository.upsert(
            merger.merge(
                summary = summary,
                canonical = metadata,
                existing = existing,
                markSaved = true,
                hasEpub = existing?.hasEpub ?: false
            ).stampedIfFlagsChanged(existing)
        )
        val base = reviveIfNeeded(existing, merged)

        // T-684: a failed download says nothing about whether the work is still on AO3 (AO3
        // answers every EPUB request with a redirect to /404 since 2026-12-04). Only a work-page
        // 404 marks a work gone, as on iOS, whose downloads never set the flag.
        return when (val download = downloader.download(summary.id, onProgress)) {
            is AO3Result.Failure -> WorkImportResult.Failure(base, download.error)
            is AO3Result.Success -> persistDownloadedEpub(base, download.value)
        }
    }

    /**
     * WorkMetadataMerger.merge already clears a revived match's soft-delete fields
     * (it's a pure function with no repository access), but that leaves the match's
     * sync tombstone in place — a later backup merge would treat the tombstone as
     * authoritative and silently re-hide the just-revived work on another device.
     * Route confirmed revivals through the repository's own restore path so the
     * tombstone is retracted and lastModifiedAt reflects the revival, same as the
     * DownloadQueue resolved-match path already does.
     */
    private suspend fun reviveIfNeeded(existing: SavedWork?, saved: SavedWork): SavedWork {
        if (existing?.isDeleted != true) return saved
        return workRepository.restoreFromRecentlyDeleted(saved.id) ?: saved
    }

    /**
     * iOS `ReadingQueueService.preserve`: await one EPUB; failed attempts are remembered too.
     *
     * T-684: a work already flagged unavailable is tried like any other (iOS never refused
     * one), so a flag set by a download 404 alone heals: the download's 404 sends one work-page
     * read through [availability], and a page that loads clears the flag. A failure's
     * [WorkImportResult.Failure.preservation] says why no file came.
     *
     * [signedIn] is the reader's session, passed only from a page the reader opened (Work
     * Detail); the availability check then reads the work page in it (see
     * [WorkAvailabilityCheck.confirm]). The download itself stays anonymous. With
     * [allowDownload] false (a restricted work, which the anonymous download cannot serve) no
     * download is attempted; a flagged work is then checked once in the session, so a
     * restricted work flagged by a download 404 alone heals as it does on iOS. Without a
     * session that case makes no request at all.
     */
    suspend fun preserveQueuedWork(
        work: SavedWork,
        allowDownload: Boolean = true,
        signedIn: io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient? = null
    ): WorkImportResult {
        val attempt = workRepository.upsert(work.copy(lastPreservationAttemptAt = workRepository.currentInstant()))
        if (attempt.hasEpub && fileStore.workEpubExists(attempt.id)) {
            val preserved = workRepository.rewriteFresh(attempt.id) { fresh ->
                fresh.copy(
                    epubPreservationStatusRaw = "preserved",
                    preservedAt = fresh.preservedAt ?: workRepository.currentInstant()
                )
            } ?: attempt
            return WorkImportResult.Success(preserved)
        }
        // A restricted listing may use an existing local EPUB, but never request a missing one.
        if (!allowDownload) {
            val failed = workRepository.upsert(attempt.copy(epubPreservationStatusRaw = "failed"))
            if (!failed.ao3Unavailable || signedIn == null) {
                return WorkImportResult.Failure(failed, AO3Error.AuthenticationRequired)
            }
            val outcome = outcomeFor(availability.confirm(failed.id, signedIn))
            val fresh = workRepository.getWork(failed.id) ?: failed
            return WorkImportResult.Failure(fresh, preservationError(outcome, AO3Error.AuthenticationRequired), outcome)
        }
        val preserving = workRepository.upsert(attempt.copy(epubPreservationStatusRaw = "preserving"))
        return try {
            when (val result = downloadExisting(preserving)) {
                is WorkImportResult.Success -> WorkImportResult.Success(workRepository.upsert(result.work.copy(
                    epubPreservationStatusRaw = "preserved", preservedAt = workRepository.currentInstant(),
                    // iOS stamps the check on a preserved download too: AO3 just served the work.
                    lastAvailabilityCheck = workRepository.currentInstant()
                )))
                is WorkImportResult.Failure -> {
                    val outcome = if (result.error == AO3Error.NotFound) {
                        downloadNotFoundOutcome(work.id, signedIn)
                    } else {
                        PreservationOutcome.Failed
                    }
                    val error = preservationError(outcome, result.error)
                    val fresh = workRepository.getWork(work.id) ?: preserving
                    WorkImportResult.Failure(
                        workRepository.upsert(fresh.copy(epubPreservationStatusRaw = "failed")), error, outcome
                    )
                }
            }
        } catch (error: kotlinx.coroutines.CancellationException) {
            // Persist the interruption without trying to finish another read or deleting the membership.
            kotlinx.coroutines.withContext(kotlinx.coroutines.NonCancellable) {
                val fresh = workRepository.getWork(work.id) ?: preserving
                workRepository.upsert(fresh.copy(epubPreservationStatusRaw =
                    if (fresh.hasEpub && fileStore.workEpubExists(fresh.id)) "preserved" else "queued"))
            }
            throw error
        } catch (error: Exception) {
            val fresh = workRepository.getWork(work.id) ?: preserving
            WorkImportResult.Failure(workRepository.upsert(fresh.copy(epubPreservationStatusRaw = "failed")),
                AO3Error.Validation(error.message ?: "The EPUB couldn't be preserved right now."))
        }
    }

    /**
     * iOS `preserve`'s `catch AO3Error.notFound` (T-684): since 2026-12-04 AO3 answers every EPUB
     * download with a redirect to /404, so a 404 there no longer means the work is gone. Only the
     * work page can say that; until it does, nothing is recorded about availability. A page
     * proven present in the last ten minutes stands in for a second read.
     */
    private suspend fun downloadNotFoundOutcome(
        workId: String,
        signedIn: io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient?
    ): PreservationOutcome {
        val current = workRepository.getWork(workId)
        val verdict = if (current != null &&
            WorkAvailabilityCheck.wasRecentlyConfirmedPresent(current, workRepository.currentInstant())
        ) {
            WorkAvailabilityCheck.Verdict.Present
        } else {
            availability.confirm(workId, signedIn)
        }
        return outcomeFor(verdict)
    }

    /** A live work's failure carries iOS's line, so no caller says "could not find that page". */
    private fun preservationError(outcome: PreservationOutcome, otherwise: AO3Error): AO3Error =
        if (outcome == PreservationOutcome.DownloadUnavailable) {
            AO3Error.Validation(PreservationOutcome.DOWNLOAD_UNAVAILABLE_MESSAGE)
        } else {
            otherwise
        }

    private fun outcomeFor(verdict: WorkAvailabilityCheck.Verdict): PreservationOutcome {
        return when (verdict) {
            WorkAvailabilityCheck.Verdict.Deleted -> PreservationOutcome.NoLongerOnAO3
            WorkAvailabilityCheck.Verdict.Present -> {
                android.util.Log.i("WorkImporter", "AO3 served no EPUB for a work whose page loads; keeping it available")
                PreservationOutcome.DownloadUnavailable
            }
            WorkAvailabilityCheck.Verdict.Inconclusive, WorkAvailabilityCheck.Verdict.Unchecked -> PreservationOutcome.Failed
        }
    }

    suspend fun downloadExisting(work: SavedWork, onProgress: (Double) -> Unit = {}): WorkImportResult {
        val resolved = workRepository.resolveLocalWork(work.id)
            ?: return WorkImportResult.Failure(null, AO3Error.Validation("This local work no longer exists."))
        val workId = WorkIdentityIndex.ao3WorkId(resolved)
            ?: return WorkImportResult.Failure(resolved, AO3Error.Validation("No AO3 work id found for this work."))

        // T-684: see [download]; a download 404 is not a missing work.
        return when (val download = downloader.download(workId, onProgress)) {
            is AO3Result.Failure -> WorkImportResult.Failure(resolved, download.error)
            is AO3Result.Success -> persistDownloadedEpub(resolved, download.value)
        }
    }

    /** Read acquires a reading copy; Download is the separate action that keeps it. */
    suspend fun prepareForReading(summary: AO3WorkSummary): WorkImportResult =
        when (val result = saveMetadataOnly(summary, markSaved = false, enrichMetadata = false)) {
            is WorkImportResult.Failure -> result
            is WorkImportResult.Success -> prepareForReading(result.work)
        }

    suspend fun prepareForReading(work: SavedWork): WorkImportResult {
        val current = workRepository.resolveLocalWork(work.id)
            ?: return WorkImportResult.Failure(null, AO3Error.Validation("This local work no longer exists."))
        return if (current.hasEpub && fileStore.workEpubExists(current.id)) {
            WorkImportResult.Success(current)
        } else {
            when (val result = downloadExisting(current)) {
                is WorkImportResult.Failure -> result
                is WorkImportResult.Success -> WorkImportResult.Success(workRepository.upsert(result.work.copy(
                    // iOS WorkReaderPreparation: a fresh file resets the paired fallback coordinates.
                    isFinished = false, lastSpineIndex = 0, lastScrollFraction = 0.0, legacyReaderProgress = null,
                    epubPreservationStatusRaw = if (result.work.isQueuedForLater) "preserved" else result.work.epubPreservationStatusRaw,
                    preservedAt = if (result.work.isQueuedForLater) workRepository.currentInstant() else result.work.preservedAt
                )))
            }
        }
    }

    /** One user-selected website download, through the same paced client as native downloads. */
    suspend fun importWebEpub(url: String): WorkImportResult = when (val result = downloader.downloadUrl(url)) {
        is AO3Result.Failure -> WorkImportResult.Failure(null, result.error)
        is AO3Result.Success -> importLocalEpub("work.epub", result.value)
    }

    /** Import a user-picked local file (SAF), including OPF/AO3 metadata for EPUBs. */
    suspend fun importLocalEpub(
        displayName: String?,
        bytes: ByteArray,
        downloadedAt: Instant = workRepository.currentInstant()
    ): WorkImportResult {
        if (bytes.isEmpty()) {
            return WorkImportResult.Failure(
                null,
                AO3Error.Validation("The selected file was empty.")
            )
        }

        // Sniff the real format rather than trusting the extension (for example fic.epub.zip).
        val format = ImportedFileFormat.sniff(bytes, displayName)
        if (format == ImportedFileFormat.EPUB) return importLocalDocument(displayName, bytes, format, downloadedAt)
        if (!format.isConvertible) {
            return WorkImportResult.Failure(null, AO3Error.Validation(unsupportedMessage(format, displayName)))
        }

        return withContext(Dispatchers.IO) {
            val staged = try {
                fileStore.stageOriginal(bytes)
            } catch (error: IOException) {
                return@withContext originalPreservationFailure(error)
            }
            try {
                val stagedBytes = try {
                    Files.readAllBytes(staged)
                } catch (error: IOException) {
                    return@withContext originalPreservationFailure(error)
                }
                importLocalDocument(displayName, stagedBytes, format, downloadedAt, staged)
            } finally {
                fileStore.discardStagedOriginal(staged)
            }
        }
    }

    private suspend fun importLocalDocument(
        displayName: String?,
        bytes: ByteArray,
        format: ImportedFileFormat,
        downloadedAt: Instant,
        staged: Path? = null
    ): WorkImportResult {
        val title = titleFromDisplayName(displayName)
        // One PdfBox read gives both the EPUB and the label block's raw lines.
        var pdfOutcome: PDFWorkConverter.Outcome? = null
        val finalBytes = when (format) {
            ImportedFileFormat.EPUB -> bytes
            ImportedFileFormat.PDF -> pdfConverter.convertDocument(title, bytes)
                .also { pdfOutcome = it }
                .let { it as? PDFWorkConverter.Outcome.Converted }
                ?.epub
            ImportedFileFormat.HTML ->
                io.github.cidy02.kudos.works.converters.HTMLWorkConverter().convert(title, bytes)
            ImportedFileFormat.TEXT ->
                io.github.cidy02.kudos.works.converters.PlainTextWorkConverter().convert(title, bytes)
            ImportedFileFormat.ZIP -> try {
                io.github.cidy02.kudos.works.converters.ArchiveWorkConverter.convert(title, bytes)
            } catch (tooLarge: io.github.cidy02.kudos.works.converters.ArchiveWorkConverter.TooLargeException) {
                return WorkImportResult.Failure(null, AO3Error.Validation(tooLarge.message.orEmpty()))
            }
            else -> null
        } ?: return WorkImportResult.Failure(
            null,
            AO3Error.Validation(pdfFailureMessage(pdfOutcome) ?: unsupportedMessage(format, displayName))
        )

        // Every path above either passes an EPUB through or builds one, so the
        // result must be a ZIP by the time it reaches the file store.
        if (!looksLikeZip(finalBytes)) {
            return WorkImportResult.Failure(
                null,
                AO3Error.Validation("Not a valid EPUB (file is not a ZIP archive).")
            )
        }

        // calibre / FanFicFare exports carry a label block; recovering it means a
        // converted work keeps its real title, tags and — most usefully — the
        // source URL, instead of being stranded with no origin.
        //
        // A PDF's label block has to come from the extractor's *line* granularity:
        // the bytes are binary, and assembled paragraphs merge `Label: value` rows
        // into one blob.
        val exportedLines = if (format == ImportedFileFormat.PDF) {
            (pdfOutcome as? PDFWorkConverter.Outcome.Converted)
                ?.metadataLines.orEmpty()
        } else {
            TextDecoding.decode(bytes)?.lineSequence()?.take(40)?.toList().orEmpty()
        }
        val exported = exportedLines.takeIf { it.isNotEmpty() }?.let(CalibreMetadata::parse)
        val epubMetadata = if (format == ImportedFileFormat.EPUB) {
            EpubImportMetadata.inspect(finalBytes)
        } else {
            null
        }
        // iOS imports a converted document through its EPUB path, so what the converter wrote
        // (the page's own title, language, subjects, word count, chapters) reaches the work.
        val convertedMetadata = if (format in METADATA_CONVERSIONS) EpubImportMetadata.inspect(finalBytes) else null

        var work = SavedWork(
            title = exported?.title?.takeIf { it.isNotBlank() }
                ?: convertedMetadata?.title?.takeIf { it.isNotBlank() }
                ?: title,
            author = exported?.author.orEmpty(),
            sourceUrl = exported?.sourceUrl.orEmpty(),
            summary = exported?.summary.orEmpty(),
            rating = exported?.rating.orEmpty(),
            workFandoms = exported?.fandoms.orEmpty(),
            workFreeforms = exported?.freeforms.orEmpty(),
            hasEpub = true,
            isSaved = true,
            downloadedAt = downloadedAt,
            lastModifiedAt = workRepository.currentInstant()
        )
        // Fill only: a calibre/FanFicFare label block, when present, stays authoritative.
        if (convertedMetadata != null) work = convertedMetadata.applyTo(work, fillOnly = true)
        if (epubMetadata != null) {
            val existing = WorkIdentityIndex.findImportedEpub(
                sourceUrl = epubMetadata.sourceUrl,
                title = epubMetadata.title,
                author = epubMetadata.author,
                sourceSize = finalBytes.size.toLong(),
                loadWorks = workRepository::listWorksForIdentity,
                epubSize = fileStore::workEpubSize
            )
            if (existing != null) {
                // DATA-2, iOS `replaceEPUB`: the digest of bytes written here, so counts measured
                // from other bytes go (null when the existing file is kept).
                var writtenDigest: String? = null
                // iOS `importUserEPUB`: a revived or re-filed copy is Restored, otherwise Duplicate.
                var revived = false
                if (!existing.hasEpub || !fileStore.workEpubExists(existing.id)) {
                    when (val write = fileStore.writeWorkEpub(existing.id, finalBytes)) {
                        // Fix round 2, review N4: never the store's raw text or internal path.
                        is FileWriteResult.Failure -> return WorkImportResult.Failure(
                            existing,
                            AO3Error.Validation(ImportFailureText.couldNotSave(displayName, write.cause))
                        )
                        is FileWriteResult.Success -> writtenDigest = BackupPaths.sha256(finalBytes)
                    }
                }
                val saved = workRepository.rewriteFresh(existing.id) { current ->
                    revived = current.isDeleted
                    val live = if (current.isDeleted) {
                        workRepository.restoreFromRecentlyDeleted(current.id) ?: current
                    } else {
                        current
                    }
                    val restored = writtenDigest
                        ?.let { WorkRecordFieldsMerge.clearCountsIfBytesChanged(live, live.epubDigest, it) }
                        ?: live
                    epubMetadata.applyTo(
                        restored.copy(
                            isSaved = true,
                            hasEpub = true,
                            remoteEpubPending = false,
                            downloadedAt = restored.downloadedAt ?: downloadedAt,
                            lastModifiedAt = workRepository.currentInstant()
                        ),
                        fillOnly = true
                    ).withImportedAo3Ids()
                } ?: return WorkImportResult.Failure(
                    existing,
                    AO3Error.Validation("This local work no longer exists.")
                )
                val outcome = if (writtenDigest != null || revived) {
                    LocalImportOutcome.Restored
                } else {
                    LocalImportOutcome.Duplicate
                }
                return WorkImportResult.Success(saved, localOutcome = outcome)
            }
            work = epubMetadata.applyTo(work, fillOnly = false).withImportedAo3Ids()
        }

        if (staged != null) {
            return saveConvertedImport(work.withImportedAo3Ids(), finalBytes, staged, format, displayName ?: title)
        }
        return when (val write = fileStore.writeWorkEpub(work.id, finalBytes)) {
            is FileWriteResult.Failure -> WorkImportResult.Failure(
                work, AO3Error.Validation(ImportFailureText.couldNotSave(displayName, write.cause))
            )
            is FileWriteResult.Success -> WorkImportResult.Success(
                workRepository.upsert(work),
                localOutcome = LocalImportOutcome.Imported,
                convertedFrom = format.takeIf { it != ImportedFileFormat.EPUB }
            )
        }
    }

    private suspend fun saveConvertedImport(
        imported: SavedWork, epub: ByteArray, staged: Path, format: ImportedFileFormat, name: String
    ): WorkImportResult {
        return try {
            fileStore.withFileUndo { undo ->
                workRepository.withImportTransaction {
                    val duplicate = WorkIdentityIndex.findImportedEpub(
                        imported.sourceUrl, imported.title, imported.author, epub.size.toLong(),
                        workRepository::listWorksForIdentity, fileStore::workEpubSize
                    )
                    val workId = duplicate?.id ?: imported.id
                    val replacesEpub = duplicate?.hasEpub != true || !fileStore.workEpubExists(workId)
                    val record = WorkConversionRecord(
                        converterVersion = if (replacesEpub) WorkConversionRecord.CURRENT_VERSION else 0,
                        format = WorkConversionRecord.formatName(format),
                        originalFileName = name,
                        convertedAt = WorkConversionRecord.appleDate(workRepository.currentInstant()),
                        converterPlatform = "android"
                    )
                    try {
                        fileStore.installOriginal(workId, record.originalPathExtension, staged, record.encode(), undo)
                    } catch (error: IOException) {
                        throw OriginalPreservationException(error)
                    }

                    if (replacesEpub) {
                        undo.beforeWrite(fileStore.workEpubPath(workId), keepInPlace = true)
                        val write = fileStore.writeWorkEpub(workId, epub)
                        if (write is FileWriteResult.Failure) throw IOException(write.message, write.cause)
                    }
                    val existing = duplicate?.let {
                        if (it.isDeleted) workRepository.restoreFromRecentlyDeleted(workId) else it
                    }?.let {
                        // DATA-2, iOS `replaceEPUB`: counts measured from the old bytes go.
                        if (replacesEpub) {
                            WorkRecordFieldsMerge.clearCountsIfBytesChanged(it, it.epubDigest, BackupPaths.sha256(epub))
                        } else {
                            it
                        }
                    }
                    val work = existing?.copy(
                        isSaved = true,
                        hasEpub = true,
                        remoteEpubPending = false,
                        downloadedAt = existing.downloadedAt ?: imported.downloadedAt,
                        lastModifiedAt = workRepository.currentInstant()
                    ) ?: imported
                    val outcome = when {
                        duplicate == null -> LocalImportOutcome.Imported
                        replacesEpub || duplicate.isDeleted -> LocalImportOutcome.Restored
                        else -> LocalImportOutcome.Duplicate
                    }
                    WorkImportResult.Success(workRepository.upsert(work), localOutcome = outcome, convertedFrom = format)
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (error: OriginalPreservationException) {
            originalPreservationFailure(error)
        } catch (error: Exception) {
            android.util.Log.w("WorkImporter", "Could not save the converted import", error)
            WorkImportResult.Failure(null, AO3Error.Validation("Could not save the imported work."))
        }
    }

    private class OriginalPreservationException(cause: IOException) : IOException(cause)

    private fun originalPreservationFailure(cause: IOException): WorkImportResult.Failure {
        android.util.Log.w("WorkImporter", "Couldn't preserve the original import", cause)
        return WorkImportResult.Failure(null, AO3Error.Validation(originalPreservationMessage()))
    }

    /**
     * True when this work was converted from a non-EPUB source we still hold, so
     * the UI can offer "Rebuild from Original" (iOS `WorkReconversion.candidate`).
     */
    suspend fun canRebuildFromOriginal(work: SavedWork): Boolean =
        fileStore.originalExists(work.id)

    /** Older conversions may have lost both the original and its record. */
    internal suspend fun shouldShowMissingOriginal(work: SavedWork): Boolean = withContext(Dispatchers.IO) {
        !fileStore.originalExists(work.id) &&
            (WorkConversionRecord.decode(fileStore.readConversionRecord(work.id)) != null || hasConvertedPackage(work.id))
    }

    private fun hasConvertedPackage(workId: String): Boolean = runCatching {
        ZipFile(fileStore.workEpubPath(workId).toFile()).use { zip ->
            fun read(name: String): String? = zip.getEntry(name)?.let { entry ->
                zip.getInputStream(entry).use { it.readLimitedBytes(name, 128 * 1024L).decodeToString() }
            }
            val container = read("META-INF/container.xml") ?: return@use false
            val packagePath = "OEBPS/content.opf"
            if (!container.contains("full-path=\"$packagePath\"")) return@use false
            val opf = read(packagePath) ?: return@use false
            val iosConversion = zip.getEntry("OEBPS/nav.xhtml") != null &&
                zip.getEntry("OEBPS/chapter-1.xhtml") != null && opf.contains("unique-identifier=\"bookid\"") &&
                opf.contains("<item id=\"nav\" href=\"nav.xhtml\"") &&
                opf.contains("<item id=\"chapter-1\" href=\"chapter-1.xhtml\"")
            val androidConversion = zip.getEntry("OEBPS/content.html") != null &&
                zip.getEntry("OEBPS/toc.ncx") != null && opf.contains("unique-identifier=\"pub-id\"") &&
                opf.contains("<dc:identifier id=\"pub-id\">urn:uuid:12345</dc:identifier>") &&
                opf.contains("<item id=\"content\" href=\"content.html\"")
            iosConversion || androidConversion
        }
    }.getOrDefault(false)

    suspend fun conversionIsStale(work: SavedWork): Boolean =
        canRebuildFromOriginal(work) && WorkConversionRecord.isStale(
            WorkConversionRecord.decode(fileStore.readConversionRecord(work.id))
        )

    private suspend fun recordConversion(
        workId: String, format: ImportedFileFormat, originalName: String, convertedAt: Double
    ) {
        // A rebuild already has a preserved source. Refresh its converter stamp, not its date: the
        // date orders originals across devices (iOS WorkReconversion keeps it too).
        fileStore.writeConversionRecord(workId, WorkConversionRecord(
            format = WorkConversionRecord.formatName(format),
            originalFileName = originalName,
            convertedAt = convertedAt,
            converterPlatform = "android"
        ).encode())
    }

    /**
     * Re-runs the current converters over the archived source and replaces the
     * EPUB (iOS `WorkReconversion.rebuildFromOriginal`).
     *
     * Reading progress and every other local field are untouched — only the file
     * is replaced — so a rebuild never costs the reader their place.
     */
    suspend fun rebuildFromOriginal(work: SavedWork): WorkImportResult {
        val (extension, bytes) = fileStore.readOriginal(work.id)
            ?: return WorkImportResult.Failure(
                work,
                AO3Error.Validation("No archived original for this work.")
            )
        val format = ImportedFileFormat.sniff(bytes, "original.$extension")
        var pdfOutcome: PDFWorkConverter.Outcome? = null
        val rebuilt = when (format) {
            ImportedFileFormat.PDF -> pdfConverter.convertDocument(work.title, bytes)
                .also { pdfOutcome = it }
                .let { it as? PDFWorkConverter.Outcome.Converted }
                ?.epub
            ImportedFileFormat.HTML ->
                io.github.cidy02.kudos.works.converters.HTMLWorkConverter().convert(work.title, bytes)
            ImportedFileFormat.TEXT ->
                io.github.cidy02.kudos.works.converters.PlainTextWorkConverter().convert(work.title, bytes)
            ImportedFileFormat.ZIP -> try {
                io.github.cidy02.kudos.works.converters.ArchiveWorkConverter.convert(work.title, bytes)
            } catch (tooLarge: io.github.cidy02.kudos.works.converters.ArchiveWorkConverter.TooLargeException) {
                return WorkImportResult.Failure(work, AO3Error.Validation(tooLarge.message.orEmpty()))
            }
            ImportedFileFormat.EPUB -> bytes
            else -> null
        } ?: return WorkImportResult.Failure(
            work,
            AO3Error.Validation(pdfFailureMessage(pdfOutcome) ?: unsupportedMessage(format))
        )

        return when (val write = fileStore.writeWorkEpub(work.id, rebuilt)) {
            is FileWriteResult.Failure -> WorkImportResult.Failure(work, AO3Error.Validation(write.message))
            is FileWriteResult.Success -> {
                val current = workRepository.getWork(work.id)
                    ?: return WorkImportResult.Failure(null, AO3Error.Validation("This local work no longer exists."))
                // DATA-2, iOS `replaceEPUB`: chapter counts measured from the old bytes go.
                val refreshed = WorkRecordFieldsMerge.clearCountsIfBytesChanged(
                    current, current.epubDigest, BackupPaths.sha256(rebuilt)
                ).copy(hasEpub = true, remoteEpubPending = false, lastModifiedAt = Instant.now())
                // A rebuilt EPUB often knows more than the old one (a word count, chapters,
                // subjects); fill the gaps without overwriting anything the work already has.
                val saved = workRepository.upsert(
                    if (format in METADATA_CONVERSIONS) {
                        EpubImportMetadata.inspect(rebuilt).applyTo(refreshed, fillOnly = true)
                    } else {
                        refreshed
                    }
                )
                val previous = WorkConversionRecord.decode(fileStore.readConversionRecord(work.id))
                recordConversion(
                    work.id, format, previous?.originalFileName ?: "${work.id}.$extension",
                    // A legacy original without a record dates from the work's import (iOS: dateAdded).
                    previous?.convertedAt ?: WorkConversionRecord.appleDate(work.dateAdded)
                )
                WorkImportResult.Success(saved)
            }
        }
    }

    private suspend fun persistDownloadedEpub(work: SavedWork, bytes: ByteArray): WorkImportResult {
        return when (val write = fileStore.writeWorkEpub(work.id, bytes)) {
            is FileWriteResult.Failure -> WorkImportResult.Failure(
                work,
                AO3Error.Validation(write.message)
            )
            is FileWriteResult.Success -> {
                // Preserve local user state (isFinished, favorite, progress); only the
                // file-backed flags change here. A re-download of a finished work must
                // not silently clear the user's Finished marker.
                //
                // isSaved is deliberately NOT forced true here (it used to be) - a
                // queue-only work (T-89) whose EPUB preserve-download completes here
                // must not have that silently flip it into a full Library item. Every
                // caller that actually wants isSaved=true already produced a `work`
                // with isSaved=true before reaching this point (download()'s merge step
                // runs markSaved=true; downloadExisting()'s callers redownload an
                // already-saved work), so omitting it from the copy and letting it keep
                // `work.isSaved` as-is is a no-op for them and the fix for queue-only.
                //
                // `downloadExisting` (the DownloadQueue resolved-match path) hands this
                // `work` straight through without going via WorkMetadataMerger, so a
                // soft-deleted match reaching here can still have isDeleted=true (the
                // DownloadQueue caller already revives via restoreFromRecentlyDeleted
                // before calling in, but that isn't guaranteed for every caller) —
                // restore it through the repository so the tombstone is retracted too,
                // not just the local fields, before writing the download-specific ones.
                if (work.isDeleted) {
                    workRepository.restoreFromRecentlyDeleted(work.id)
                }
                // Both callers hand in a work already stored; read it again after the
                // download, so the progress, Finished mark or favourite set while the file
                // came down is what is kept.
                val current = workRepository.getWork(work.id) ?: work
                val now = workRepository.currentInstant()
                // DATA-2, iOS `replaceEPUB`: chapter counts measured from the old bytes go.
                val updated = workRepository.upsert(
                    WorkRecordFieldsMerge.clearCountsIfBytesChanged(current, current.epubDigest, BackupPaths.sha256(bytes)).copy(
                        hasEpub = true,
                        remoteEpubPending = false,
                        downloadedAt = current.downloadedAt ?: now,
                        isDeleted = false,
                        deletedAt = null,
                        permanentDeletionScheduledAt = null,
                        lastModifiedAt = now
                    )
                )
                WorkImportResult.Success(updated)
            }
        }
    }

    private suspend fun findExisting(summary: AO3WorkSummary): SavedWork? {
        return WorkIdentityIndex.findExisting(
            candidateSourceUrl = summary.workUrl,
            loadWorks = workRepository::listWorksForIdentity
        )
    }

    private suspend fun fetchCanonical(workId: Long): AO3WorkMetadata? {
        return when (val metadata = metadataRepository.fetch(workId)) {
            is AO3Result.Failure -> null
            is AO3Result.Success -> metadata.value.takeUnless { it.isEmpty }
        }
    }

    private fun SavedWork.withImportedAo3Ids(): SavedWork {
        val workId = ao3WorkID ?: WorkTags.ao3WorkIdFromUrl(sourceUrl)
            ?.takeIf { it in Int.MIN_VALUE.toLong()..Int.MAX_VALUE.toLong() }
            ?.toInt()
        val seriesId = ao3SeriesID ?: Regex("/series/(\\d+)")
            .find(seriesUrl)
            ?.groupValues
            ?.getOrNull(1)
            ?.toIntOrNull()
        return copy(ao3WorkID = workId, ao3SeriesID = seriesId)
    }

    companion object {
        /** Formats built by [io.github.cidy02.kudos.works.converters.EpubBuilder.archive], whose metadata is read back. */
        private val METADATA_CONVERSIONS = setOf(ImportedFileFormat.HTML, ImportedFileFormat.TEXT, ImportedFileFormat.ZIP)

        /** ZIP local-file-header magic — a real EPUB is a ZIP container. */
        private val ZIP_MAGIC = byteArrayOf(0x50, 0x4B, 0x03, 0x04)

        /**
         * iOS `ImportedDocumentConverter.ConversionError` copy for a PDF that didn't
         * convert; null when [outcome] isn't a PDF failure.
         */
        internal fun pdfFailureMessage(
            outcome: PDFWorkConverter.Outcome?
        ): String? {
            val failed = outcome as? PDFWorkConverter.Outcome.Failed
                ?: return null
            return when (failed.failure) {
                PDFWorkConverter.Failure.UNREADABLE ->
                    "This PDF couldn't be opened. It may be corrupt or incomplete."
                PDFWorkConverter.Failure.PASSWORD_PROTECTED ->
                    "This PDF is password-protected. Remove the password and import it again."
                PDFWorkConverter.Failure.NO_TEXT ->
                    unsupportedMessage(ImportedFileFormat.PDF)
            }
        }

        /** Format-specific guidance instead of one generic rejection string. */
        internal fun unsupportedMessage(format: ImportedFileFormat, fileName: String? = null): String = when (format) {
            ImportedFileFormat.PDF ->
                "This PDF's text couldn't be extracted — it may be a scanned " +
                    "(image-only) PDF with no real text layer. " +
                    "Try exporting it as EPUB, HTML, or plain text first."
            ImportedFileFormat.ZIP ->
                "Couldn't find anything readable in that archive. It needs an EPUB, " +
                    "or HTML/text files to build one from."
            ImportedFileFormat.DOCX, ImportedFileFormat.ODT, ImportedFileFormat.RTF -> {
                val name = when (format) {
                    ImportedFileFormat.DOCX -> "Word document"
                    ImportedFileFormat.ODT -> "OpenDocument text"
                    else -> "RTF"
                }
                "$name import is coming in a later update. For now, convert it " +
                    "to EPUB (calibre, or Word's \"Save as\") and import that."
            }
            ImportedFileFormat.MOBI ->
                "Kindle files aren't supported yet. Convert it to EPUB with calibre and import that."
            ImportedFileFormat.RAR, ImportedFileFormat.SEVEN_ZIP -> {
                val name = if (format == ImportedFileFormat.RAR) "RAR" else "7-Zip"
                "${name} archives aren't supported yet. Unpack it first, then import the files inside."
            }
            ImportedFileFormat.UNKNOWN -> {
                val extension = fileName?.substringAfterLast('/')?.substringAfterLast('\\')
                    ?.substringAfterLast('.', "")?.takeIf { it.isNotBlank() }
                val reason = extension?.let { "This ${it.uppercase(Locale.ROOT)} file isn't a format Kudos can read." }
                    ?: "This file isn't a format Kudos can read."
                "$reason Try an EPUB, HTML, or text file."
            }
            else -> "Unsupported file type. Kudos can import EPUB, PDF, HTML, and TXT files."
        }

        fun isSupportedFileName(fileName: String?): Boolean {
            if (fileName.isNullOrBlank()) return false
            val last = fileName.substringAfterLast('/').substringAfterLast('\\')
            val ext = last.substringAfterLast('.', missingDelimiterValue = "")
                .lowercase(Locale.ROOT)
            return ext in listOf("epub", "pdf", "html", "htm", "txt")
        }

        fun looksLikeZip(bytes: ByteArray): Boolean {
            if (bytes.size < ZIP_MAGIC.size) return false
            return bytes[0] == ZIP_MAGIC[0] &&
                bytes[1] == ZIP_MAGIC[1] &&
                bytes[2] == ZIP_MAGIC[2] &&
                bytes[3] == ZIP_MAGIC[3]
        }

        /** Filename-minus-extension title, same style as Settings font import. */
        fun titleFromDisplayName(displayName: String?): String {
            val nameWithoutExt = displayName
                ?.substringAfterLast('/')
                ?.substringAfterLast('\\')
                ?.substringBeforeLast('.')
                ?.trim()
                .orEmpty()
            return nameWithoutExt.ifBlank { "Imported EPUB" }
        }
    }
}
