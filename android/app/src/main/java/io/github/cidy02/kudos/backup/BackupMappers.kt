package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.BackupSettings as CoreBackupSettings
import io.github.cidy02.kudos.core.model.Bookmark
import io.github.cidy02.kudos.core.model.CustomFont
import io.github.cidy02.kudos.core.model.ReadingAnnotation
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembership
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.core.model.canonicalizeCollectionMembershipRecordId
import io.github.cidy02.kudos.data.local.entity.FandomReadWatermarkEntity
import io.github.cidy02.kudos.data.local.entity.ReadingFavoriteEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.works.WorkRepository
import java.time.Instant
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject

fun BackupLibrarySnapshot.toV2Manifest(
    exportedAt: Instant,
    appVersion: String = "0.1.0"
): KudosBackupManifest {
    val collectionIdsByWork = collections
        .flatMap { collection -> collection.workIds.map { workId -> workId to collection.id } }
        .groupBy({ BackupPaths.normalizeIdForComparison(it.first) }, { it.second })
    // DATA-4: each queue's sources ride in its record; a saved-search link counts only while its search exists.
    val sourcesByQueue = queueSources.groupBy { BackupPaths.normalizeIdForComparison(it.queueID) }
    val liveSearchIds = savedSearches.mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }

    return KudosBackupManifest(
        version = BackupVersion.CURRENT,
        pronunciations = pronunciations,
        // iOS writes the key only when there is a copy.
        writingRecovery = writingRecovery.takeIf { it.isNotEmpty() },
        exportedAt = BackupValidator.formatInstant(exportedAt),
        exportedBy = BackupExportedBy(
            platform = "android",
            appVersion = appVersion,
            schemaVersion = BackupVersion.CURRENT
        ),
        works = works
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { work ->
                val normalizedWorkId = BackupPaths.normalizeIdForComparison(work.id)
                work.toBackupWork(
                    userTags = userTagsByWorkId[work.id]
                        ?: userTagsByWorkId[normalizedWorkId].orEmpty(),
                    collectionIds = collectionIdsByWork[normalizedWorkId].orEmpty()
                )
            },
        bookmarks = bookmarks.sortedBy { it.urlString }.map { it.toBackupBookmark() },
        fonts = fonts.sortedBy { it.fileName }.map { it.toBackupFont() },
        collections = collections
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupCollection() },
        savedSearches = savedSearches
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupSavedSearch() },
        readingQueues = readingQueues
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { queue ->
                with(QueueAndSessionRecords) {
                    queue.toBackupReadingQueue(
                        queueTagNamesByQueueId[queue.id]
                            ?: queueTagNamesByQueueId[BackupPaths.normalizeIdForComparison(queue.id)]
                            .orEmpty()
                    ).withSources(
                        queue,
                        sourcesByQueue[BackupPaths.normalizeIdForComparison(queue.id)].orEmpty(),
                        liveSearchIds
                    )
                }
            },
        readingQueueMemberships = readingQueueMemberships
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupReadingQueueMembership() },
        annotations = annotations
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupAnnotation() },
        readingSessions = readingSessions
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupReadingSession() },
        readingFavorites = readingFavorites
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupReadingFavorite() },
        fandomReadWatermarks = fandomReadWatermarks
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupFandomReadWatermark() },
        // DATA-3, iOS `KudosBackupManifest.init`: followed tags and aliases are omitted when there
        // are none; the insights events are always written, `[]` included.
        followedTags = with(TagAndInsightsRecords) {
            followedTags.sortedBy { BackupPaths.normalizeIdForComparison(it.id) }.map { it.toBackup() }
        }.takeIf { it.isNotEmpty() },
        tagAliases = with(TagAndInsightsRecords) {
            tagAliases.sortedBy { BackupPaths.normalizeIdForComparison(it.id) }.map { it.toBackup() }
        }.takeIf { it.isNotEmpty() },
        chapterUpdateEvents = with(TagAndInsightsRecords) {
            chapterUpdateEvents.sortedBy { BackupPaths.normalizeIdForComparison(it.id) }.map { it.toBackup() }
        },
        ownAO3ActionEvents = with(TagAndInsightsRecords) {
            ownAO3ActionEvents.sortedBy { BackupPaths.normalizeIdForComparison(it.id) }.map { it.toBackup() }
        },
        // iOS `KudosBackupManifest.init` splits the list the same way: insights-event markers
        // go under their own key (absent when there are none), every other kind stays here.
        tombstones = tombstones
            .filterNot { SyncTombstoneRecordType.isInsightsEvent(it.recordTypeRaw) }
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupTombstone() },
        insightsEventTombstones = tombstones
            .filter { SyncTombstoneRecordType.isInsightsEvent(it.recordTypeRaw) }
            .sortedBy { BackupPaths.normalizeIdForComparison(it.id) }
            .map { it.toBackupTombstone() }
            .takeIf { it.isNotEmpty() },
        settings = settings.toBackupSettingsPayload()
    )
}

data class RestoredDeletionState(
    val isDeleted: Boolean,
    val permanentDeletionScheduledAt: Instant?
)

fun restoredDeletionState(archivedIsDeleted: Boolean?): RestoredDeletionState {
    val deleted = archivedIsDeleted == true
    return RestoredDeletionState(
        isDeleted = deleted,
        permanentDeletionScheduledAt = if (deleted) {
            Instant.now().plus(WorkRepository.RECOVERY_WINDOW)
        } else {
            null
        }
    )
}

/**
 * iOS `archivedDeletionState`: a record already counting down on this device keeps its
 * countdown. Restarted every time the deleted flag came back round through sync, as it was,
 * the date moved out for ever and the record never left Recently Deleted.
 */
fun keptDeletionSchedule(incoming: Instant?, localIsDeleted: Boolean, local: Instant?): Instant? =
    if (incoming != null && localIsDeleted && local != null) local else incoming

fun SavedWork.toBackupWork(
    userTags: List<String> = emptyList(),
    collectionIds: List<String> = emptyList()
): BackupWork {
    return BackupWork(
        id = BackupPaths.canonicalUuid(id, "work.id"),
        title = title,
        author = author,
        summary = summary,
        sourceURL = sourceUrl,
        dateAdded = BackupValidator.formatInstant(dateAdded),
        downloadedAt = downloadedAt?.let(BackupValidator::formatInstant),
        createdAt = createdAt?.let(BackupValidator::formatInstant),
        isFavorite = isFavorite,
        hasGivenKudos = hasGivenKudos,
        isSaved = isSaved,
        isQueuedForLater = isQueuedForLater,
        isFinished = isFinished,
        hasEPUB = hasEpub || remoteEpubPending,
        isComplete = isComplete,
        rating = rating,
        language = language,
        wordCount = wordCount,
        chapters = chapters,
        kudos = kudos,
        comments = comments,
        hits = hits,
        workWarnings = workWarnings,
        workCategories = workCategories,
        seriesTitle = seriesTitle,
        seriesPosition = seriesPosition,
        seriesURL = seriesUrl,
        lastSpineIndex = lastSpineIndex,
        lastScrollFraction = lastScrollFraction,
        lastReadDate = lastReadDate?.let(BackupValidator::formatInstant),
        knownChapterCount = knownChapterCount,
        lastUpdateCheck = lastUpdateCheck?.let(BackupValidator::formatInstant),
        workTags = workTags,
        workFandoms = workFandoms,
        workCharacters = workCharacters,
        workRelationships = workRelationships,
        workFreeforms = workFreeforms,
        workTagsFetched = workTagsFetched,
        userTags = userTags.normalizedNames(),
        collectionIDs = collectionIds.map { BackupPaths.canonicalUuid(it, "collection.id") },
        readiumLocator = readiumLocator,
        lastModifiedAt = (lastModifiedAt ?: dateAdded).let(BackupValidator::formatInstant),
        progressModifiedAt = progressModifiedAt?.let(BackupValidator::formatInstant)
            ?: lastReadDate?.let(BackupValidator::formatInstant),
        ao3Unavailable = ao3Unavailable,
        lastAvailabilityCheck = lastAvailabilityCheck?.let(BackupValidator::formatInstant),
        isDeleted = isDeleted,
        deletedAt = deletedAt?.let(BackupValidator::formatInstant),
        permanentDeletionScheduledAt = permanentDeletionScheduledAt
            ?.let(BackupValidator::formatInstant),
        // Pass-through only — do not default null to "notPreserved" (would rewrite iOS data).
        epubPreservationStatusRaw = epubPreservationStatusRaw,
        metadataSyncStatusRaw = metadataSyncStatusRaw,
        preservedAt = preservedAt?.let(BackupValidator::formatInstant),
        lastPreservationAttemptAt = lastPreservationAttemptAt?.let(BackupValidator::formatInstant),
        keepInProgressOverride = keepInProgressOverride,
        bookmarks = bookmarks ?: 0,
        epubDigest = epubDigest.ifBlank { null },
        legacyReaderProgress = legacyReaderProgress?.let { JsonPrimitive(it) } ?: JsonNull,
        hiddenFromHistoryAt = hiddenFromHistoryAt?.let {
            JsonPrimitive(BackupValidator.formatInstant(it))
        } ?: JsonNull,
        datePublished = datePublished,
        dateUpdated = dateUpdated,
        ao3SeriesID = ao3SeriesID,
        ao3WorkID = ao3WorkID,
        assetIdentifier = assetIdentifier.ifBlank { null },
        coverArtPreference = coverArtPreferenceRaw,
        coverArtPreferenceChangedAt = coverArtPreferenceChangedAt?.let(BackupValidator::formatInstant)
    ).withRecordFields(this)
}

/**
 * DATA-2: the iOS `KudosBackupWork(work:)` keys for the typed work fields. The status group is
 * written only for a recorded status and then in full (a cleared date as JSON null); every other
 * key only when it has a value, so a work that never had one writes nothing.
 */
private fun BackupWork.withRecordFields(work: SavedWork): BackupWork {
    val recorded = work.hasRecordedStatus
    fun date(value: Instant?): JsonElement = value?.let { JsonPrimitive(BackupValidator.formatInstant(it)) } ?: JsonNull
    return copy(
        readingStatusRaw = work.readingStatusRaw.takeIf { recorded },
        statusChangedAt = if (recorded) date(work.statusChangedAt) else null,
        stoppedAt = if (recorded) date(work.stoppedAt) else null,
        stopReasonRaw = work.stopReasonRaw.takeIf { recorded },
        stopTag = work.stopTag.takeIf { recorded },
        stopNote = work.stopNote.takeIf { recorded },
        stackThreshold = work.stackThreshold.takeIf { recorded },
        stackBaselineChapterCount = work.stackBaselineChapterCount.takeIf { recorded },
        statusWasRecorded = true.takeIf { recorded },
        authorIdentitiesJSON = work.authorIdentitiesJSON.ifEmpty { null },
        coverRecipeJSON = work.coverRecipeJSON,
        chapterWordCountsJSON = work.chapterWordCountsJSON.ifEmpty { null },
        wordUnitRaw = work.wordUnitRaw.ifEmpty { null },
        importSourceRaw = work.importSourceRaw,
        importSourceSince = work.importSourceSince?.let(BackupValidator::formatInstant),
        kudosAtSave = work.kudosAtSave,
        hitsAtSave = work.hitsAtSave,
        bookmarksAtSave = work.bookmarksAtSave,
        statsSavedAt = work.statsSavedAt?.let(BackupValidator::formatInstant),
        ageDaysAtSave = work.ageDaysAtSave,
        fandomWorksAtSave = work.fandomWorksAtSave
    )
}

fun BackupWork.toSavedWork(
    hasEpub: Boolean,
    exportedAt: Instant? = null,
    now: Instant = Instant.now()
): SavedWork {
    val added = if (dateAdded.isNotBlank()) {
        BackupValidator.parseInstant(dateAdded, "work.dateAdded", exportedAt)
    } else {
        java.time.Instant.now()
    }
    val lastModified = BackupValidator.parseNullableInstant(
        lastModifiedAt?.takeIf { it.isNotBlank() },
        "work.lastModifiedAt",
        exportedAt
    ) ?: added
    val deletionState = restoredDeletionState(isDeleted)
    val readerProgress = when (val element = legacyReaderProgress) {
        null, is JsonNull -> null
        is JsonPrimitive -> element.content.toDoubleOrNull()
        else -> null
    }
    val hiddenAt = when (val element = hiddenFromHistoryAt) {
        null, is JsonNull -> null
        is JsonPrimitive -> BackupValidator.parseNullableInstant(
            element.content.takeIf { it.isNotBlank() },
            "work.hiddenFromHistoryAt",
            exportedAt
        )
        else -> null
    }
    return SavedWork(
        id = BackupPaths.canonicalUuid(id, "work.id"),
        title = title,
        author = author,
        summary = summary,
        sourceUrl = io.github.cidy02.kudos.works.WorkTags.canonicalAO3WorkURL(sourceURL)
            ?: sourceURL,
        dateAdded = added,
        downloadedAt = BackupValidator.parseNullableInstant(
            downloadedAt?.takeIf { it.isNotBlank() },
            "work.downloadedAt",
            exportedAt
        ),
        createdAt = BackupValidator.parseNullableInstant(
            createdAt?.takeIf { it.isNotBlank() },
            "work.createdAt",
            exportedAt
        ),
        isFavorite = isFavorite,
        hasGivenKudos = hasGivenKudos,
        // Honour the archive's flag exactly, as iOS does (`KudosBackup.swift`
        // `work.isSaved = incomingWins ? archived.isSaved : work.isSaved`).
        // Forcing saved whenever an EPUB was present destroyed the queue-only
        // state on the way in: a work you had queued but deliberately not saved
        // came back sitting on the Library shelves. Owner decision — Android
        // adopts iOS's queue-only concept rather than the other way round.
        isSaved = isSaved,
        isQueuedForLater = isQueuedForLater ?: false,
        isFinished = isFinished,
        hasEpub = hasEpub,
        isComplete = isComplete,
        rating = rating,
        language = language,
        wordCount = wordCount,
        chapters = chapters,
        kudos = kudos,
        seriesTitle = seriesTitle,
        seriesPosition = seriesPosition,
        seriesUrl = seriesURL,
        lastSpineIndex = lastSpineIndex,
        lastScrollFraction = lastScrollFraction,
        lastReadDate = BackupValidator.parseNullableInstant(
            lastReadDate?.takeIf { it.isNotBlank() },
            "work.lastReadDate",
            exportedAt
        ),
        workWarnings = workWarnings,
        workCategories = workCategories,
        workTags = workTags,
        workFandoms = workFandoms,
        workCharacters = workCharacters,
        workRelationships = workRelationships,
        workFreeforms = workFreeforms,
        workTagsFetched = workTagsFetched,
        readiumLocator = readiumLocator,
        comments = comments,
        hits = hits,
        knownChapterCount = knownChapterCount,
        lastUpdateCheck = BackupValidator.parseNullableInstant(
            lastUpdateCheck?.takeIf { it.isNotBlank() },
            "work.lastUpdateCheck",
            exportedAt
        ),
        lastModifiedAt = lastModified,
        progressModifiedAt = BackupValidator.parseNullableInstant(
            progressModifiedAt?.takeIf { it.isNotBlank() },
            "work.progressModifiedAt",
            exportedAt
        ),
        ao3Unavailable = ao3Unavailable ?: false,
        lastAvailabilityCheck = BackupValidator.parseNullableInstant(
            lastAvailabilityCheck?.takeIf { it.isNotBlank() },
            "work.lastAvailabilityCheck",
            exportedAt
        ),
        isDeleted = deletionState.isDeleted,
        deletedAt = if (deletionState.isDeleted) {
            BackupValidator.parseNullableInstant(
                deletedAt?.takeIf { it.isNotBlank() },
                "work.deletedAt",
                exportedAt
            )
        } else null,
        permanentDeletionScheduledAt = deletionState.permanentDeletionScheduledAt,
        // Pass-through: blank/absent stays null (never invent "notPreserved").
        epubPreservationStatusRaw = epubPreservationStatusRaw?.takeIf { it.isNotBlank() },
        metadataSyncStatusRaw = metadataSyncStatusRaw?.takeIf { it.isNotBlank() },
        preservedAt = BackupValidator.parseNullableInstant(
            preservedAt?.takeIf { it.isNotBlank() },
            "work.preservedAt",
            exportedAt
        ),
        lastPreservationAttemptAt = BackupValidator.parseNullableInstant(
            lastPreservationAttemptAt?.takeIf { it.isNotBlank() },
            "work.lastPreservationAttemptAt",
            exportedAt
        ),
        keepInProgressOverride = keepInProgressOverride ?: false,
        hiddenFromHistoryAt = hiddenAt,
        datePublished = datePublished.orEmpty(),
        dateUpdated = dateUpdated.orEmpty(),
        bookmarks = bookmarks,
        ao3SeriesID = ao3SeriesID,
        // DATA-7 (X-2d), iOS `apply`: `archived.ao3WorkID ?? WorkTags.ao3WorkID(from: archived.sourceURL)`
        // for a row this device does not have yet; an existing row keeps its own (local-first).
        ao3WorkID = ao3WorkID ?: iosAo3WorkIdFromUrl(sourceURL),
        legacyReaderProgress = readerProgress,
        epubDigest = epubDigest.orEmpty(),
        assetIdentifier = assetIdentifier.orEmpty(),
        coverArtPreferenceRaw = coverArtPreference,
        coverArtPreferenceChangedAt = if (coverArtPreference != null) {
            BackupValidator.parseClampedOptionalInstant(coverArtPreferenceChangedAt, now)
        } else {
            null
        }
    ).let { fresh ->
        // A new row is iOS `apply` with `isNewRecord`: every rule adopts what the record carries.
        WorkRecordFieldsMerge.merge(
            into = fresh, local = fresh, archived = this, incomingWins = true, replaces = false, now = now
        )
    }
}

fun Bookmark.toBackupBookmark(): BackupBookmark {
    return BackupBookmark(
        title = title,
        urlString = urlString,
        dateAdded = BackupValidator.formatInstant(dateAdded),
        id = BackupPaths.canonicalUuid(id, "bookmark.id")
    )
}

fun BackupBookmark.toBookmark(exportedAt: Instant? = null): Bookmark {
    return Bookmark(
        id = id?.takeIf { it.isNotBlank() }?.let {
            BackupPaths.canonicalUuid(it, "bookmark.id")
        } ?: java.util.UUID.randomUUID().toString(),
        title = title,
        urlString = urlString,
        dateAdded = BackupValidator.parseInstant(dateAdded, "bookmark.dateAdded", exportedAt)
    )
}

fun CustomFont.toBackupFont(): BackupFont {
    return BackupFont(
        name = name,
        fileName = fileName,
        dateAdded = BackupValidator.formatInstant(dateAdded)
    )
}

fun BackupFont.toCustomFont(
    fileNameOverride: String = fileName,
    exportedAt: Instant? = null
): CustomFont {
    return CustomFont(
        name = name,
        fileName = fileNameOverride,
        dateAdded = BackupValidator.parseInstant(dateAdded, "font.dateAdded", exportedAt)
    )
}

fun WorkCollection.toBackupCollection(): BackupCollection {
    return BackupCollection(
        id = BackupPaths.canonicalUuid(id, "collection.id"),
        name = name,
        dateAdded = BackupValidator.formatInstant(dateAdded),
        createdAt = createdAt?.let(BackupValidator::formatInstant),
        workIDs = workIds.map { BackupPaths.canonicalUuid(it, "collection.workId") },
        description = description,
        sortOrder = sortOrder,
        lastModifiedAt = lastModifiedAt?.let { BackupValidator.formatInstant(it) },
        syncStatusRaw = syncStatusRaw,
        deletedAt = deletedAt?.let { BackupValidator.formatInstant(it) },
        isDeleted = isDeleted,
        permanentDeletionScheduledAt = permanentDeletionScheduledAt
            ?.let { BackupValidator.formatInstant(it) },
        hue = hue,
        colorHex = colorHex,
        keepsWorksOffline = keepsWorksOffline,
        showsOnHome = showsOnHome,
        workOrderRaw = workOrderRaw,
        lastMembershipChangedAt = lastMembershipChangedAt?.let(BackupValidator::formatInstant)
    )
}

fun BackupCollection.toWorkCollection(
    nameOverride: String = name,
    exportedAt: Instant? = null
): WorkCollection {
    val deletionState = restoredDeletionState(isDeleted)
    return WorkCollection(
        id = BackupPaths.canonicalUuid(id, "collection.id"),
        name = nameOverride,
        dateAdded = BackupValidator.parseInstant(dateAdded, "collection.dateAdded", exportedAt),
        createdAt = BackupValidator.parseNullableInstant(
            createdAt?.takeIf { it.isNotBlank() },
            "collection.createdAt",
            exportedAt
        ),
        workIds = workIDs.map { BackupPaths.canonicalUuid(it, "collection.workId") },
        description = description,
        sortOrder = sortOrder,
        lastModifiedAt = lastModifiedAt?.takeIf { it.isNotBlank() }
            ?.let { BackupValidator.parseInstant(it, "collection.lastModifiedAt", exportedAt) },
        syncStatusRaw = syncStatusRaw,
        isDeleted = deletionState.isDeleted,
        deletedAt = if (deletionState.isDeleted) {
            deletedAt?.takeIf { it.isNotBlank() }?.let {
                BackupValidator.parseInstant(it, "collection.deletedAt", exportedAt)
            }
        } else null,
        permanentDeletionScheduledAt = deletionState.permanentDeletionScheduledAt,
        hue = hue,
        colorHex = colorHex,
        keepsWorksOffline = keepsWorksOffline,
        showsOnHome = showsOnHome ?: false,
        workOrderRaw = workOrderRaw.orEmpty(),
        lastMembershipChangedAt = WorkRecordFieldsMerge.parseArchiveDate(
            lastMembershipChangedAt, "collection.lastMembershipChangedAt"
        )
    )
}

fun SavedSearch.toBackupSavedSearch(): BackupSavedSearch {
    return BackupSavedSearch(
        id = BackupPaths.canonicalUuid(id, "savedSearch.id"),
        name = name,
        dateAdded = BackupValidator.formatInstant(dateAdded),
        filters = filtersJson.toJsonObjectOrEmpty(),
        lastOpenedAt = lastOpenedAt?.let(BackupValidator::formatInstant)
    )
}

fun BackupSavedSearch.toSavedSearch(
    nameOverride: String = name,
    exportedAt: Instant? = null
): SavedSearch {
    return SavedSearch(
        id = BackupPaths.canonicalUuid(id, "savedSearch.id"),
        name = nameOverride,
        dateAdded = BackupValidator.parseInstant(dateAdded, "savedSearch.dateAdded", exportedAt),
        filtersJson = filters.toString(),
        lastOpenedAt = WorkRecordFieldsMerge.parseArchiveDate(lastOpenedAt, "savedSearch.lastOpenedAt")
    )
}

fun CoreBackupSettings.toBackupSettingsPayload(): BackupSettingsPayload {
    return BackupSettingsPayload(
        readerFontID = readerFontID,
        readerMode = readerMode,
        readerTwoPage = readerTwoPage,
        readerCustomize = readerCustomize,
        readerBoldText = readerBoldText,
        readerFontPt = readerFontPt,
        readerLineHeight = readerLineHeight,
        readerLetterSpacing = readerLetterSpacing,
        readerWordSpacing = readerWordSpacing,
        readerMargin = readerMargin,
        readerJustify = readerJustify,
        confirmBeforeDelete = confirmBeforeDelete,
        hideMatureContent = hideMatureContent,
        matureContentMode = matureContentMode,
        requireBiometricToReveal = requireBiometricToReveal,
        appTheme = appTheme,
        readerTheme = readerTheme,
        matchAppReaderTheme = matchAppReaderTheme,
        accentColorHex = accentColorHex,
        workSymbolPlacement = workSymbolPlacement,
        autoPreserveSmallSeriesOnSaveForLater = autoPreserveSmallSeriesOnSaveForLater,
        autoPreserveSeriesWorkThreshold = autoPreserveSeriesWorkThreshold,
        libraryPageArrangement = libraryPageArrangement?.toJson(),
        useEmbeddedCoverArt = useEmbeddedCoverArt,
        readerPageTurn = readerPageTurn?.let(::JsonPrimitive),
        // iOS `capture`: nil when empty, so a device with no edits writes neither key.
        modifiedAt = modifiedAt.takeIf { it.isNotEmpty() }?.let { stamps ->
            JsonObject(stamps.mapValues { JsonPrimitive(BackupValidator.formatInstant(it.value)) })
        },
        extras = extras.takeIf { it.isNotEmpty() }?.let(::JsonObject)
    )
}

fun BackupSettingsPayload.toCoreBackupSettings(): CoreBackupSettings {
    return CoreBackupSettings(
        readerFontID = readerFontID,
        readerMode = readerMode,
        readerTwoPage = readerTwoPage,
        readerCustomize = readerCustomize,
        readerBoldText = readerBoldText,
        readerFontPt = readerFontPt,
        readerLineHeight = readerLineHeight,
        readerLetterSpacing = readerLetterSpacing,
        readerWordSpacing = readerWordSpacing,
        readerMargin = readerMargin,
        readerJustify = readerJustify,
        confirmBeforeDelete = confirmBeforeDelete,
        hideMatureContent = hideMatureContent,
        matureContentMode = matureContentMode,
        requireBiometricToReveal = requireBiometricToReveal,
        appTheme = appTheme,
        readerTheme = readerTheme,
        matchAppReaderTheme = matchAppReaderTheme,
        accentColorHex = accentColorHex,
        workSymbolPlacement = workSymbolPlacement,
        autoPreserveSmallSeriesOnSaveForLater = autoPreserveSmallSeriesOnSaveForLater,
        autoPreserveSeriesWorkThreshold = autoPreserveSeriesWorkThreshold,
        libraryPageArrangement = io.github.cidy02.kudos.core.model.LibraryPageArrangement
            .fromJson(libraryPageArrangement),
        useEmbeddedCoverArt = useEmbeddedCoverArt,
        readerPageTurn = pageTurnText(readerPageTurn)
    )
}

/**
 * READ-10: iOS decodes `readerPageTurn` as `String?` with `try?`, so a JSON string is the stored
 * value and anything else (null, a number, an object) reads as no value.
 */
internal fun pageTurnText(element: JsonElement?): String? =
    (element as? JsonPrimitive)?.takeIf { it.isString }?.content

fun ReadingQueue.toBackupReadingQueue(tagNames: List<String> = emptyList()): BackupReadingQueue {
    return BackupReadingQueue(
        id = BackupPaths.canonicalUuid(id, "queue.id"),
        name = name,
        kindRaw = kindRaw,
        sortOrder = sortOrder,
        dateCreated = BackupValidator.formatInstant(dateCreated),
        dateUpdated = BackupValidator.formatInstant(dateUpdated),
        lastMembershipChangedAt = lastMembershipChangedAt?.let(BackupValidator::formatInstant),
        deletedAt = deletedAt?.let(BackupValidator::formatInstant),
        isDeleted = isDeleted,
        permanentDeletionScheduledAt = permanentDeletionScheduledAt
            ?.let(BackupValidator::formatInstant),
        hue = hue,
        colorHex = colorHex,
        tagNames = tagNames.normalizedNames().sorted(),
        isPinned = isPinned,
        // iOS: a smart queue never keeps works offline.
        keepsWorksOffline = if (kindRaw == ReadingQueueKind.SMART) false else keepsWorksOffline,
        notes = notes,
        // iOS: rules travel only on a queue whose kind uses them.
        smartRulesJSON = smartRulesJSON.takeUnless {
            kindRaw == ReadingQueueKind.CUSTOM || kindRaw == ReadingQueueKind.SAVED_FOR_LATER
        }
    )
}

fun ReadingSessionEntity.toBackupReadingSession(): BackupReadingSession {
    // A sitting from before A-516/T-516 or an older build (rulesVersion 0) recorded none of
    // these. Leave the keys out, so such an archive re-exports unchanged.
    val recorded = rulesVersion > 0
    return BackupReadingSession(
        id = BackupPaths.canonicalUuid(id, "readingSession.id"),
        workID = BackupPaths.canonicalUuid(workID, "readingSession.workID"),
        ao3WorkID = ao3WorkID,
        sourceURL = sourceURL,
        workTitle = workTitle,
        startedAt = BackupValidator.formatInstant(startedAt),
        endedAt = BackupValidator.formatInstant(endedAt),
        durationSeconds = durationSeconds,
        tzOffsetSeconds = tzOffsetSeconds,
        startProgress = startProgress,
        startSpineIndex = startSpineIndex,
        modeRaw = if (recorded) modeRaw else null,
        playbackRate = playbackRate,
        activeSeconds = activeSeconds,
        deviceID = deviceID.ifEmpty { null },
        rulesVersion = if (recorded) rulesVersion else null,
        lastSpineIndex = lastSpineIndex,
        chapterTitle = chapterTitle,
        endingProgress = endingProgress,
        wordCount = wordCount,
        chapterCountAtVisit = chapterCountAtVisit,
        didFinish = didFinish,
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
    ).let { with(ReadingSessionRecords) { it.withRecordedFields(this@toBackupReadingSession) } }
}

fun BackupReadingSession.toReadingSession(exportedAt: Instant? = null): ReadingSessionEntity {
    val started = startedAt.takeIf { it.isNotBlank() }?.let {
        BackupValidator.parseInstant(it, "readingSession.startedAt", exportedAt)
    } ?: Instant.now()
    val ended = endedAt.takeIf { it.isNotBlank() }?.let {
        BackupValidator.parseInstant(it, "readingSession.endedAt", exportedAt)
    } ?: started
    return ReadingSessionEntity(
        id = BackupPaths.canonicalUuid(id, "readingSession.id"),
        workID = workID.takeIf { it.isNotBlank() }?.let {
            BackupPaths.canonicalUuid(it, "readingSession.workID")
        } ?: java.util.UUID.randomUUID().toString(),
        ao3WorkID = ao3WorkID,
        sourceURL = sourceURL,
        workTitle = workTitle,
        startedAt = started,
        endedAt = ended,
        durationSeconds = durationSeconds.coerceAtLeast(0.0),
        tzOffsetSeconds = tzOffsetSeconds,
        startProgress = startProgress,
        startSpineIndex = startSpineIndex,
        modeRaw = modeRaw ?: io.github.cidy02.kudos.data.local.entity.ReadingSessionMode.READ.rawValue,
        playbackRate = playbackRate,
        activeSeconds = activeSeconds,
        deviceID = deviceID.orEmpty(),
        rulesVersion = rulesVersion ?: 0,
        lastSpineIndex = lastSpineIndex,
        chapterTitle = chapterTitle,
        endingProgress = endingProgress.coerceIn(0.0, 1.0),
        wordCount = wordCount,
        chapterCountAtVisit = chapterCountAtVisit,
        didFinish = didFinish,
        lastModifiedAt = lastModifiedAt.takeIf { it.isNotBlank() }?.let {
            BackupValidator.parseInstant(it, "readingSession.lastModifiedAt", exportedAt)
        } ?: ended
    ).let { session ->
        // DATA-4, iOS new-session restore: the snapshot over the defaults, then the chapter timing.
        with(ReadingSessionRecords) {
            session.withSnapshot(this@toReadingSession).withChapterTiming(this@toReadingSession, fillOnly = false)
        }
    }
}

fun ReadingFavoriteEntity.toBackupReadingFavorite(): BackupReadingFavorite = BackupReadingFavorite(
    id = BackupPaths.canonicalUuid(id, "readingFavorite.id"),
    kindRaw = kindRaw,
    targetKey = targetKey,
    displayName = displayName,
    createdAt = BackupValidator.formatInstant(createdAt),
    lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
)

fun BackupReadingFavorite.toReadingFavorite(exportedAt: Instant? = null): ReadingFavoriteEntity {
    val created = createdAt.takeIf { it.isNotBlank() }?.let {
        BackupValidator.parseInstant(it, "readingFavorite.createdAt", exportedAt)
    } ?: Instant.now()
    return ReadingFavoriteEntity(
        id = BackupPaths.canonicalUuid(id, "readingFavorite.id"),
        kindRaw = when (kindRaw) {
            "work", "author", "fandom", "tag" -> kindRaw
            else -> "work"
        },
        targetKey = targetKey,
        displayName = displayName,
        createdAt = created,
        lastModifiedAt = lastModifiedAt.takeIf { it.isNotBlank() }?.let {
            BackupValidator.parseInstant(it, "readingFavorite.lastModifiedAt", exportedAt)
        } ?: created
    )
}

fun FandomReadWatermarkEntity.toBackupFandomReadWatermark(): BackupFandomReadWatermark =
    BackupFandomReadWatermark(
        id = BackupPaths.canonicalUuid(id, "fandomReadWatermark.id"),
        fandomName = fandomName,
        lastVisitedAt = BackupValidator.formatInstant(lastVisitedAt),
        newestWorkIDSeen = newestWorkIDSeen,
        newestWorkTitleSeen = newestWorkTitleSeen,
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt)
    )

fun BackupFandomReadWatermark.toFandomReadWatermark(
    exportedAt: Instant? = null
): FandomReadWatermarkEntity {
    val visited = lastVisitedAt.takeIf { it.isNotBlank() }?.let {
        BackupValidator.parseInstant(it, "fandomReadWatermark.lastVisitedAt", exportedAt)
    } ?: Instant.now()
    return FandomReadWatermarkEntity(
        id = BackupPaths.canonicalUuid(id, "fandomReadWatermark.id"),
        fandomName = fandomName,
        lastVisitedAt = visited,
        newestWorkIDSeen = newestWorkIDSeen,
        newestWorkTitleSeen = newestWorkTitleSeen,
        lastModifiedAt = lastModifiedAt.takeIf { it.isNotBlank() }?.let {
            BackupValidator.parseInstant(it, "fandomReadWatermark.lastModifiedAt", exportedAt)
        } ?: visited
    )
}

fun BackupReadingQueue.toReadingQueue(exportedAt: Instant? = null): ReadingQueue {
    val created = if (dateCreated.isNotBlank()) {
        BackupValidator.parseInstant(dateCreated, "queue.dateCreated", exportedAt)
    } else {
        Instant.now()
    }
    val updated = if (dateUpdated.isNotBlank()) {
        BackupValidator.parseInstant(dateUpdated, "queue.dateUpdated", exportedAt)
    } else {
        created
    }
    val deletionState = restoredDeletionState(isDeleted)
    return ReadingQueue(
        id = BackupPaths.canonicalUuid(id, "queue.id"),
        name = name,
        kindRaw = kindRaw.ifBlank { "custom" },
        sortOrder = sortOrder,
        dateCreated = created,
        dateUpdated = updated,
        lastMembershipChangedAt = BackupValidator.parseNullableInstant(
            lastMembershipChangedAt?.takeIf { it.isNotBlank() },
            "queue.lastMembershipChangedAt",
            exportedAt
        ),
        deletedAt = if (deletionState.isDeleted) {
            BackupValidator.parseNullableInstant(
                deletedAt?.takeIf { it.isNotBlank() },
                "queue.deletedAt",
                exportedAt
            )
        } else null,
        isDeleted = deletionState.isDeleted,
        permanentDeletionScheduledAt = deletionState.permanentDeletionScheduledAt,
        hue = hue,
        colorHex = colorHex,
        isPinned = isPinned ?: false,
        keepsWorksOffline = if (kindRaw == ReadingQueueKind.SMART) false else keepsWorksOffline,
        notes = notes,
        // DATA-4, iOS: a custom queue or Saved for Later never stores rules. The source clocks are
        // set by the queue-source pass, not here.
        smartRulesJSON = smartRulesJSON.takeUnless {
            kindRaw.ifBlank { ReadingQueueKind.CUSTOM } == ReadingQueueKind.CUSTOM ||
                kindRaw == ReadingQueueKind.SAVED_FOR_LATER
        }
    )
}

fun ReadingQueueMembership.toBackupReadingQueueMembership(): BackupReadingQueueMembership {
    return BackupReadingQueueMembership(
        id = BackupPaths.canonicalUuid(id, "membership.id"),
        queueID = BackupPaths.canonicalUuid(queueID, "membership.queueID"),
        workID = BackupPaths.canonicalUuid(workID, "membership.workID"),
        queuedAt = BackupValidator.formatInstant(queuedAt),
        lastModifiedAt = lastModifiedAt?.let(BackupValidator::formatInstant),
        sortOrderInQueue = sortOrderInQueue,
        note = note
    ).let { backup ->
        // DATA-4, iOS `init?(membership:)`: the state only when recorded or not `inLine`, and the
        // origin as `ReadingQueueMembershipOrigin.normalized` reads it.
        val state = ReadingQueueMembershipStates.state(stateRaw)
        val recorded = stateWasRecorded || state != ReadingQueueMembershipStates.IN_LINE
        val origin = ReadingQueueMembershipStates.normalizedOrigin(originKindRaw, originSearchID, originLabel)
        backup.copy(
            stateRaw = state.takeIf { recorded },
            stateWasRecorded = true.takeIf { recorded },
            originKindRaw = origin?.first,
            originSearchID = origin?.second?.let { runCatching { BackupPaths.canonicalUuid(it) }.getOrNull() },
            originLabel = origin?.third
        )
    }
}

fun BackupReadingQueueMembership.toReadingQueueMembership(
    exportedAt: Instant? = null
): ReadingQueueMembership {
    val queued = if (queuedAt.isNotBlank()) {
        BackupValidator.parseInstant(queuedAt, "membership.queuedAt", exportedAt)
    } else {
        Instant.now()
    }
    return ReadingQueueMembership(
        id = BackupPaths.canonicalUuid(id, "membership.id"),
        queueID = BackupPaths.canonicalUuid(queueID, "membership.queueID"),
        workID = BackupPaths.canonicalUuid(workID, "membership.workID"),
        queuedAt = queued,
        lastModifiedAt = BackupValidator.parseNullableInstant(
            lastModifiedAt?.takeIf { it.isNotBlank() },
            "membership.lastModifiedAt",
            exportedAt
        ) ?: queued,
        sortOrderInQueue = sortOrderInQueue,
        note = note
    ).let { membership ->
        // DATA-4, iOS new-membership restore: `restoredState`, recorded as the archive says (or
        // whenever it is not `inLine`), and the normalized origin.
        val (state, recorded) = QueueAndSessionRecords.newMembershipState(this)
        val origin = ReadingQueueMembershipStates.normalizedOrigin(originKindRaw, originSearchID, originLabel)
        membership.copy(
            stateRaw = state,
            stateWasRecorded = recorded,
            originKindRaw = origin?.first,
            originSearchID = origin?.second,
            originLabel = origin?.third
        )
    }
}

fun ReadingAnnotation.toBackupAnnotation(): BackupAnnotation {
    return BackupAnnotation(
        id = BackupPaths.canonicalUuid(id, "annotation.id"),
        workID = BackupPaths.canonicalUuid(workID, "annotation.workID"),
        kindRaw = kindRaw,
        colorRaw = colorRaw,
        locatorString = locatorString,
        selectedText = selectedText,
        note = note,
        progression = progression,
        spineIndex = spineIndex,
        chapterTitle = chapterTitle,
        createdAt = BackupValidator.formatInstant(createdAt),
        lastModifiedAt = lastModifiedAt?.let(BackupValidator::formatInstant),
        deletedAt = deletedAt?.let(BackupValidator::formatInstant),
        isPendingDeletion = isPendingDeletion
    )
}

fun BackupAnnotation.toReadingAnnotation(exportedAt: Instant? = null): ReadingAnnotation {
    val created = if (createdAt.isNotBlank()) {
        BackupValidator.parseInstant(createdAt, "annotation.createdAt", exportedAt)
    } else {
        Instant.now()
    }
    return ReadingAnnotation(
        id = BackupPaths.canonicalUuid(id, "annotation.id"),
        workID = BackupPaths.canonicalUuid(workID, "annotation.workID"),
        kindRaw = kindRaw.ifBlank { "bookmark" },
        colorRaw = colorRaw,
        locatorString = locatorString,
        selectedText = selectedText,
        note = note,
        progression = progression,
        spineIndex = spineIndex,
        chapterTitle = chapterTitle,
        createdAt = created,
        lastModifiedAt = BackupValidator.parseNullableInstant(
            lastModifiedAt?.takeIf { it.isNotBlank() },
            "annotation.lastModifiedAt",
            exportedAt
        ) ?: created,
        deletedAt = BackupValidator.parseNullableInstant(
            deletedAt?.takeIf { it.isNotBlank() },
            "annotation.deletedAt",
            exportedAt
        ),
        isPendingDeletion = isPendingDeletion
    )
}

fun SyncTombstone.toBackupTombstone(): BackupTombstone {
    return BackupTombstone(
        id = BackupPaths.canonicalUuid(id, "tombstone.id"),
        recordID = BackupPaths.canonicalUuid(
            membershipRecordIdForExport(recordID, recordTypeRaw),
            "tombstone.recordID"
        ),
        recordTypeRaw = recordTypeRaw,
        createdAt = BackupValidator.formatInstant(createdAt),
        lastModifiedAt = BackupValidator.formatInstant(lastModifiedAt),
        sourceURL = sourceURL,
        ao3WorkID = ao3WorkID,
        deletedOnDeviceID = deletedOnDeviceID,
        deletionReason = deletionReason,
        signerPublicKey = signerPublicKey,
        signature = signature
    )
}

fun BackupTombstone.toSyncTombstone(exportedAt: Instant? = null): SyncTombstone {
    val created = if (createdAt.isNotBlank()) {
        BackupValidator.parseInstant(createdAt, "tombstone.createdAt", exportedAt)
    } else {
        Instant.now()
    }
    // lastModifiedAt is unsigned and the adopt path pins it to createdAt
    // (TOMB-1). A hostile 2099 wire value must not reject the whole package.
    val modified = if (lastModifiedAt.isNotBlank()) {
        try {
            BackupValidator.parseInstant(lastModifiedAt, "tombstone.lastModifiedAt", exportedAt)
        } catch (_: BackupError.InvalidDate) {
            created
        }
    } else {
        created
    }
    val type = recordTypeRaw.trim()
    if (type.isEmpty() || type !in io.github.cidy02.kudos.core.model.SyncTombstoneRecordType.KNOWN) {
        throw IllegalArgumentException("Invalid or unknown tombstone recordTypeRaw: $recordTypeRaw")
    }
    return SyncTombstone(
        id = BackupPaths.canonicalUuid(id, "tombstone.id"),
        recordID = BackupPaths.canonicalUuid(
            membershipRecordIdForExport(recordID, type),
            "tombstone.recordID"
        ),
        recordTypeRaw = type,
        createdAt = created,
        lastModifiedAt = modified,
        sourceURL = sourceURL,
        ao3WorkID = ao3WorkID,
        deletedOnDeviceID = deletedOnDeviceID,
        deletionReason = deletionReason,
        signerPublicKey = signerPublicKey,
        signature = signature
    )
}

/**
 * A marker of a kind this build keeps but does not apply ([SyncTombstoneRecordType.isPassThrough]),
 * as iOS `KudosBackupService.makeTombstone` builds it: every signed field exactly as written
 * (`createdAt` is not capped at `exportedAt`, or the signature would stop verifying), and
 * `lastModifiedAt`, which is unsigned, pinned to `createdAt` and then clamped to the
 * manifest's `exportedAt` (TOMB-1, G5).
 *
 * Null when the marker cannot be kept: a known or blank kind, an id or record id that is not
 * a UUID, or a `createdAt` that is missing, unreadable or more than 24h ahead of [now]. Such
 * a marker is skipped on its own, as it was before DATA-1; it never fails the import.
 */
fun BackupTombstone.toPassThroughSyncTombstone(
    exportedAt: Instant?,
    now: Instant = Instant.now()
): SyncTombstone? {
    val kind = recordTypeRaw.trim()
    if (!SyncTombstoneRecordType.isPassThrough(kind)) return null
    return try {
        val created = BackupValidator.parseInstant(createdAt, "tombstone.createdAt", exportedAt = null, now = now)
        val pinned = if (exportedAt != null && created.isAfter(exportedAt)) exportedAt else created
        SyncTombstone(
            id = BackupPaths.canonicalUuid(id, "tombstone.id"),
            recordID = BackupPaths.canonicalUuid(recordID, "tombstone.recordID"),
            recordTypeRaw = kind,
            createdAt = created,
            lastModifiedAt = pinned,
            sourceURL = sourceURL,
            ao3WorkID = ao3WorkID,
            deletedOnDeviceID = deletedOnDeviceID,
            deletionReason = deletionReason,
            signerPublicKey = signerPublicKey,
            signature = signature
        )
    } catch (_: BackupError) {
        null
    }
}

/**
 * Membership tombstones may still be the android-v0.2.1-alpha colon form on
 * disk; rewrite to the XOR-UUID form before [BackupPaths.canonicalUuid] so
 * export/import does not throw [BackupError.InvalidUuid].
 */
private fun membershipRecordIdForExport(recordId: String, recordTypeRaw: String): String {
    if (recordTypeRaw != SyncTombstoneRecordType.WORK_COLLECTION_MEMBERSHIP) {
        return recordId
    }
    return try {
        canonicalizeCollectionMembershipRecordId(recordId)
    } catch (_: IllegalArgumentException) {
        recordId
    }
}

internal fun List<String>.normalizedNames(): List<String> {
    val seen = linkedSetOf<String>()
    forEach { raw ->
        val trimmed = raw.trim()
        if (trimmed.isNotEmpty()) seen += trimmed
    }
    return seen.toList()
}

private fun String.toJsonObjectOrEmpty(): JsonObject {
    return try {
        BackupJson.parseToJsonElement(this).jsonObject
    } catch (_: IllegalArgumentException) {
        buildJsonObject {}
    }
}
