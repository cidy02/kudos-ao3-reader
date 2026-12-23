package io.github.cidy02.kudos.backup

import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.ReadingQueueMembershipStates
import io.github.cidy02.kudos.core.model.SavedSearch
import io.github.cidy02.kudos.core.model.SyncTombstone
import io.github.cidy02.kudos.core.model.SyncTombstoneRecordType
import io.github.cidy02.kudos.data.local.entity.QueueSourceEntity
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.time.Instant
import java.util.Locale
import java.util.UUID
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject

/**
 * iOS `KudosBackupQueueSource` `Codable`: a missing `id` is a new UUID, a missing `kindRaw` or
 * `targetKey` is "", a value of the wrong JSON type fails the archive (`decodeIfPresent`), and
 * every key this build does not know is kept and written back after the known ones, sorted.
 */
internal object BackupQueueSourceSerializer : KSerializer<BackupQueueSource> {
    val KNOWN_KEYS: List<String> = listOf(
        "id", "kindRaw", "targetKey", "displayName", "subtitle", "authorUsername", "authorPseud",
        "ao3SeriesID", "tagName", "tagCategoryRaw", "urlString", "dateAdded", "lastOpenedAt",
        "lastCheckedAt", "newResultCount"
    )
    private val knownKeySet = KNOWN_KEYS.toSet()

    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("BackupQueueSource") {
        KNOWN_KEYS.forEach { element(it, JsonElement.serializer().descriptor, isOptional = true) }
    }

    override fun deserialize(decoder: Decoder): BackupQueueSource {
        val json = (decoder as JsonDecoder).decodeJsonElement() as? JsonObject
            ?: throw SerializationException("A queue source must be a JSON object.")
        fun text(key: String): String? = when (val value = json[key]) {
            null, JsonNull -> null
            is JsonPrimitive -> if (value.isString) value.content else throw SerializationException("queue source $key")
            else -> throw SerializationException("queue source $key")
        }
        fun int(key: String): Int? = when (val value = json[key]) {
            null, JsonNull -> null
            is JsonPrimitive -> value.takeUnless { it.isString }?.content?.toIntOrNull()
                ?: throw SerializationException("queue source $key")
            else -> throw SerializationException("queue source $key")
        }
        val unknown = json.filterKeys { it !in knownKeySet }
        return BackupQueueSource(
            id = text("id") ?: UUID.randomUUID().toString(),
            kindRaw = text("kindRaw").orEmpty(),
            targetKey = text("targetKey").orEmpty(),
            displayName = text("displayName"),
            subtitle = text("subtitle"),
            authorUsername = text("authorUsername"),
            authorPseud = text("authorPseud"),
            ao3SeriesID = int("ao3SeriesID"),
            tagName = text("tagName"),
            tagCategoryRaw = text("tagCategoryRaw"),
            urlString = text("urlString"),
            dateAdded = text("dateAdded"),
            lastOpenedAt = text("lastOpenedAt"),
            lastCheckedAt = text("lastCheckedAt"),
            newResultCount = int("newResultCount"),
            unknownFields = unknown.takeIf { it.isNotEmpty() }?.let(::JsonObject)
        )
    }

    override fun serialize(encoder: Encoder, value: BackupQueueSource) {
        val json = buildJsonObject {
            put("id", JsonPrimitive(value.id))
            put("kindRaw", JsonPrimitive(value.kindRaw))
            put("targetKey", JsonPrimitive(value.targetKey))
            value.displayName?.let { put("displayName", JsonPrimitive(it)) }
            value.subtitle?.let { put("subtitle", JsonPrimitive(it)) }
            value.authorUsername?.let { put("authorUsername", JsonPrimitive(it)) }
            value.authorPseud?.let { put("authorPseud", JsonPrimitive(it)) }
            value.ao3SeriesID?.let { put("ao3SeriesID", JsonPrimitive(it)) }
            value.tagName?.let { put("tagName", JsonPrimitive(it)) }
            value.tagCategoryRaw?.let { put("tagCategoryRaw", JsonPrimitive(it)) }
            value.urlString?.let { put("urlString", JsonPrimitive(it)) }
            value.dateAdded?.let { put("dateAdded", JsonPrimitive(it)) }
            value.lastOpenedAt?.let { put("lastOpenedAt", JsonPrimitive(it)) }
            value.lastCheckedAt?.let { put("lastCheckedAt", JsonPrimitive(it)) }
            value.newResultCount?.let { put("newResultCount", JsonPrimitive(it)) }
            value.unknownFields?.let { extra ->
                extra.keys.sorted().filterNot { it in knownKeySet }.forEach { put(it, extra.getValue(it)) }
            }
        }
        (encoder as JsonEncoder).encodeJsonElement(json)
    }
}

/**
 * The JSON rules of iOS `ChapterTiming` (Insights D7) that a restore needs: what a transported
 * string must look like to be kept, and the union of reached chapters. The recording rules are
 * [io.github.cidy02.kudos.reader.ReadingChapterTiming] (READ-12).
 */
internal object ChapterTiming {
    const val MAXIMUM_SPINE_INDEX = 100_000
    const val MAXIMUM_CHAPTER_SECONDS = 7 * 24 * 3_600.0
    const val MAXIMUM_CHAPTER_WORDS = 10_000_000

    private fun parse(json: String?): JsonElement? {
        if (json.isNullOrEmpty()) return null
        return runCatching { Json.parseToJsonElement(json) }.getOrNull()
    }

    private fun number(element: JsonElement): JsonPrimitive? =
        (element as? JsonPrimitive)?.takeIf { !it.isString && it !is JsonNull }
            ?.takeIf { it.content != "true" && it.content != "false" }

    /** iOS `Int(key)` within 0...maximumSpineIndex. */
    private fun spineKey(key: String): Int? = key.toIntOrNull()?.takeIf { it in 0..MAXIMUM_SPINE_INDEX }

    /** Swift decodes `Int` only from a whole JSON number. */
    private fun wholeNumber(element: JsonElement): Long? = number(element)?.content?.toLongOrNull()

    private fun <V> isValidMap(json: String?, value: (JsonElement) -> V?, keep: (V) -> Boolean): Boolean {
        val raw = parse(json) as? JsonObject ?: return false
        val values = raw.mapValues { value(it.value) }
        if (values.values.any { it == null }) return false
        val rekeyed = HashSet<Int>()
        for ((key, decoded) in values) {
            val index = spineKey(key) ?: continue
            if (keep(decoded!!)) rekeyed += index
        }
        return rekeyed.size == raw.size
    }

    fun isValidSeconds(json: String?): Boolean = isValidMap(
        json, { number(it)?.content?.toDoubleOrNull() }
    ) { it.isFinite() && it >= 0 && it <= MAXIMUM_CHAPTER_SECONDS }

    fun isValidWords(json: String?): Boolean = isValidMap(
        json, { wholeNumber(it)?.takeIf { value -> value in Int.MIN_VALUE..Int.MAX_VALUE } }
    ) { it in 0..MAXIMUM_CHAPTER_WORDS }

    private fun decodeRawList(json: String?): List<Long>? {
        val array = parse(json) as? JsonArray ?: return null
        val values = array.map { wholeNumber(it) }
        if (values.any { it == null || it !in Int.MIN_VALUE..Int.MAX_VALUE }) return null
        return values.map { it!! }
    }

    fun isValidList(json: String?): Boolean =
        decodeRawList(json)?.all { it in 0..MAXIMUM_SPINE_INDEX } ?: false

    /** Distinct, in-range spine indexes, sorted. */
    fun decodeList(json: String?): List<Int> =
        decodeRawList(json).orEmpty().filter { it in 0..MAXIMUM_SPINE_INDEX }.map { it.toInt() }.distinct().sorted()

    /** iOS `encode(list:)`: a sorted JSON array, `[]` included. */
    fun encodeList(values: Collection<Int>): String = values.sorted().joinToString(",", "[", "]")
}

/** Reading-session snapshot and chapter-timing rules (iOS `restoreReadingSessions`, `apply`). */
internal object ReadingSessionRecords {
    private fun intOrNull(element: JsonElement): Int? = (element as? JsonPrimitive)?.takeUnless { it.isString }
        ?.content?.toIntOrNull()

    /** iOS `Int??`: absent keeps [local], present JSON null clears, a number sets. */
    private fun presentInt(archived: JsonElement?, local: Int?): Int? = when (archived) {
        null -> local
        JsonNull -> null
        else -> intOrNull(archived) ?: local
    }

    /** The snapshot fields, each `archived ?? local`. */
    fun ReadingSessionEntity.withSnapshot(archived: BackupReadingSession): ReadingSessionEntity = copy(
        fandoms = archived.fandoms ?: fandoms,
        relationships = archived.relationships ?: relationships,
        characters = archived.characters ?: characters,
        freeformTags = archived.freeformTags ?: freeformTags,
        rating = archived.rating ?: rating,
        warnings = archived.warnings ?: warnings,
        categories = archived.categories ?: categories,
        authorAccounts = archived.authorAccounts ?: authorAccounts,
        language = archived.language ?: language,
        isCompleteAtVisit = archived.isCompleteAtVisit ?: isCompleteAtVisit,
        metadataSnapshotRecorded = archived.metadataSnapshotRecorded ?: metadataSnapshotRecorded,
        ao3SeriesID = presentInt(archived.ao3SeriesID, ao3SeriesID),
        seriesPosition = archived.seriesPosition ?: seriesPosition,
        publishedYear = presentInt(archived.publishedYear, publishedYear)
    )

    /**
     * iOS `applyChapterTiming`: an absent or malformed key leaves what the row has. [fillOnly]
     * writes only the members the row has none of. Reached chapters are always the union.
     */
    fun ReadingSessionEntity.withChapterTiming(
        archived: BackupReadingSession,
        fillOnly: Boolean
    ): ReadingSessionEntity {
        var session = this
        if (ChapterTiming.isValidSeconds(archived.chapterSecondsJSON) && (!fillOnly || session.chapterSecondsJSON == null)) {
            session = session.copy(chapterSecondsJSON = archived.chapterSecondsJSON)
        }
        if (ChapterTiming.isValidWords(archived.chapterWordsJSON) && (!fillOnly || session.chapterWordsJSON == null)) {
            session = session.copy(chapterWordsJSON = archived.chapterWordsJSON)
        }
        if (ChapterTiming.isValidList(archived.skimmedChaptersJSON) && (!fillOnly || session.skimmedChaptersJSON == null)) {
            session = session.copy(skimmedChaptersJSON = archived.skimmedChaptersJSON)
        }
        if (ChapterTiming.isValidList(archived.reachedStoryChaptersJSON)) {
            val chapters = (ChapterTiming.decodeList(session.reachedStoryChaptersJSON) +
                ChapterTiming.decodeList(archived.reachedStoryChaptersJSON)).toSet()
            session = session.copy(reachedStoryChaptersJSON = ChapterTiming.encodeList(chapters))
        }
        if (ChapterTiming.isValidList(archived.skimmedStoryChaptersJSON) &&
            (!fillOnly || session.skimmedStoryChaptersJSON == null)
        ) {
            session = session.copy(skimmedStoryChaptersJSON = archived.skimmedStoryChaptersJSON)
        }
        if (!fillOnly || session.endedAtChapterEnd == null) {
            session = session.copy(endedAtChapterEnd = archived.endedAtChapterEnd ?: session.endedAtChapterEnd)
        }
        if (!fillOnly || session.peekedAtEnding == null) {
            session = session.copy(peekedAtEnding = archived.peekedAtEnding ?: session.peekedAtEnding)
        }
        return session
    }

    /** iOS `KudosBackupReadingSession.init(session:)`: snapshot keys only when one was recorded. */
    fun BackupReadingSession.withRecordedFields(session: ReadingSessionEntity): BackupReadingSession {
        val snapshot = session.metadataSnapshotRecorded
        return copy(
            fandoms = session.fandoms.takeIf { snapshot },
            relationships = session.relationships.takeIf { snapshot },
            characters = session.characters.takeIf { snapshot },
            freeformTags = session.freeformTags.takeIf { snapshot },
            rating = session.rating.takeIf { snapshot },
            warnings = session.warnings.takeIf { snapshot },
            categories = session.categories.takeIf { snapshot },
            authorAccounts = session.authorAccounts.takeIf { snapshot },
            language = session.language.takeIf { snapshot },
            metadataSnapshotRecorded = true.takeIf { snapshot },
            isCompleteAtVisit = session.isCompleteAtVisit.takeIf { snapshot },
            ao3SeriesID = if (snapshot) session.ao3SeriesID?.let(::JsonPrimitive) ?: JsonNull else null,
            seriesPosition = session.seriesPosition.takeIf { snapshot },
            publishedYear = if (snapshot) session.publishedYear?.let(::JsonPrimitive) ?: JsonNull else null,
            chapterSecondsJSON = session.chapterSecondsJSON,
            chapterWordsJSON = session.chapterWordsJSON,
            skimmedChaptersJSON = session.skimmedChaptersJSON,
            skimmedStoryChaptersJSON = session.skimmedStoryChaptersJSON,
            reachedStoryChaptersJSON = session.reachedStoryChaptersJSON,
            endedAtChapterEnd = session.endedAtChapterEnd,
            peekedAtEnding = session.peekedAtEnding
        )
    }
}

/** iOS `QueueSourceDraft` / `QueueSavedSearchLink` identity rules. */
internal object QueueSourceRules {
    const val SAVED_SEARCH = "savedSearch"
    private val KNOWN_KINDS = setOf(SAVED_SEARCH, "author", "series", "tag")

    fun isSavedSearchSource(source: QueueSourceEntity): Boolean =
        source.sourceKindRaw == null || source.sourceKindRaw == SAVED_SEARCH

    /** iOS `isKnownSource`: a saved search, author, series or tag (not a later build's kind). */
    fun isKnownSource(source: QueueSourceEntity): Boolean =
        isSavedSearchSource(source) || source.sourceKindRaw in KNOWN_KINDS

    fun dedupKey(kindRaw: String, targetKey: String?, fallbackId: String): String {
        val kind = kindRaw.trim().lowercase(Locale.ROOT)
        val target = targetKey.orEmpty().trim().lowercase(Locale.ROOT)
        return if (target.isNotEmpty()) "$kind|$target" else "$kind|${BackupPaths.normalizeIdForComparison(fallbackId)}"
    }

    fun derivedTargetKey(
        kindRaw: String?,
        authorUsername: String?,
        authorPseud: String?,
        ao3SeriesID: Int?,
        tagName: String?
    ): String? = when (kindRaw) {
        "author" -> authorUsername?.takeIf { it.isNotBlank() }?.let { user ->
            val name = user.trim().lowercase(Locale.ROOT)
            val pseud = authorPseud?.trim()?.takeIf { it.isNotEmpty() }
            if (pseud != null) "user:$name/pseud:${pseud.lowercase(Locale.ROOT)}" else "user:$name"
        }
        "series" -> ao3SeriesID?.takeIf { it > 0 }?.let { "series:$it" }
        "tag" -> tagName?.takeIf { it.isNotBlank() }?.let { "tag:${it.trim().lowercase(Locale.ROOT)}" }
        else -> null
    }

    fun effectiveTargetKey(source: QueueSourceEntity): String? =
        source.targetKey?.takeIf { it.isNotEmpty() } ?: derivedTargetKey(
            source.sourceKindRaw, source.authorUsername, source.authorPseud, source.ao3SeriesID, source.tagName
        )

    fun dedupKey(source: QueueSourceEntity): String {
        if (isSavedSearchSource(source)) {
            return "$SAVED_SEARCH|${BackupPaths.normalizeIdForComparison(source.searchID ?: source.id)}"
        }
        return dedupKey(source.sourceKindRaw ?: SAVED_SEARCH, effectiveTargetKey(source), source.id)
    }

    /**
     * iOS `QueueSourceDraft.tombstoneID`: the first 16 bytes of SHA-256 of
     * `queueSource|<scope>|<dedupKey>`, read as a UUID. The scope is the queue's id, lowercased,
     * or `savedForLater` for the system queue, whose id differs on every device.
     */
    fun tombstoneId(queue: ReadingQueue?, dedupKey: String): String {
        val scope = when {
            queue == null -> ""
            queue.kindRaw == ReadingQueueKind.SAVED_FOR_LATER -> "savedForLater"
            else -> BackupPaths.normalizeIdForComparison(queue.id)
        }
        val digest = MessageDigest.getInstance("SHA-256").digest("queueSource|$scope|$dedupKey".toByteArray(Charsets.UTF_8))
        val buffer = ByteBuffer.wrap(digest, 0, 16)
        return UUID(buffer.long, buffer.long).toString()
    }

    /** iOS `encodedUnknownPayloadJSON`: the extra keys as one JSON object, keys sorted. */
    fun encodeUnknownPayload(fields: JsonObject?): String? =
        fields?.takeIf { it.isNotEmpty() }?.let { sorted(it).toString() }

    fun decodeUnknownPayload(json: String?): JsonObject? {
        if (json.isNullOrEmpty()) return null
        return (runCatching { Json.parseToJsonElement(json) }.getOrNull() as? JsonObject)?.takeIf { it.isNotEmpty() }
    }

    private fun sorted(element: JsonElement): JsonElement = when (element) {
        is JsonObject -> JsonObject(element.keys.sorted().associateWith { sorted(element.getValue(it)) })
        is JsonArray -> JsonArray(element.map(::sorted))
        else -> element
    }
}

/**
 * DATA-4 queue-source and record-key rules of iOS `KudosBackupService.restore` and
 * `KudosBackupReadingQueue.init(queue:)`.
 */
internal object QueueAndSessionRecords {

    // region Validation (iOS decodes these as `Date` / `UUID`: an unreadable one fails the archive)

    fun validate(manifest: KudosBackupManifest, now: Instant): KudosBackupManifest {
        fun date(value: String?, field: String) = WorkRecordFieldsMerge.parseArchiveDate(value, field, now)
        manifest.collections?.forEachIndexed { index, collection ->
            date(collection.lastMembershipChangedAt, "collections[$index].lastMembershipChangedAt")
        }
        manifest.savedSearches?.forEachIndexed { index, search ->
            date(search.lastOpenedAt, "savedSearches[$index].lastOpenedAt")
        }
        val queues = manifest.readingQueues?.mapIndexed { index, queue ->
            date(queue.searchSourcesModifiedAt, "readingQueues[$index].searchSourcesModifiedAt")
            date(queue.sourcesModifiedAt, "readingQueues[$index].sourcesModifiedAt")
            queue.copy(
                searchSources = queue.searchSources?.mapIndexed { linkIndex, link ->
                    date(link.lastCheckedAt, "readingQueues[$index].searchSources[$linkIndex].lastCheckedAt")
                    link.copy(searchID = BackupPaths.canonicalUuid(
                        link.searchID, "readingQueues[$index].searchSources[$linkIndex].searchID"
                    ))
                },
                sources = queue.sources?.mapIndexed { sourceIndex, source ->
                    val field = "readingQueues[$index].sources[$sourceIndex]"
                    date(source.dateAdded, "$field.dateAdded")
                    date(source.lastOpenedAt, "$field.lastOpenedAt")
                    date(source.lastCheckedAt, "$field.lastCheckedAt")
                    source.copy(id = BackupPaths.canonicalUuid(source.id, "$field.id"))
                }
            )
        }
        val memberships = manifest.readingQueueMemberships?.mapIndexed { index, membership ->
            membership.copy(originSearchID = membership.originSearchID?.let {
                BackupPaths.canonicalUuid(it, "readingQueueMemberships[$index].originSearchID")
            })
        }
        manifest.readingSessions?.forEachIndexed { index, session ->
            listOf(session.ao3SeriesID to "ao3SeriesID", session.publishedYear to "publishedYear")
                .forEach { (value, key) ->
                    if (value != null && value != JsonNull &&
                        (value as? JsonPrimitive)?.takeUnless { it.isString }?.content?.toIntOrNull() == null
                    ) {
                        throw BackupError.InvalidPackage("readingSessions[$index].$key must be a whole number or null.")
                    }
                }
        }
        return manifest.copy(readingQueues = queues, readingQueueMemberships = memberships)
    }

    // endregion

    // region Export

    /** iOS `KudosBackupQueueSource(link:)`. */
    fun QueueSourceEntity.toBackupQueueSource(): BackupQueueSource = BackupQueueSource(
        id = BackupPaths.canonicalUuid(id, "queueSource.id"),
        kindRaw = sourceKindRaw ?: QueueSourceRules.SAVED_SEARCH,
        targetKey = targetKey.orEmpty(),
        displayName = displayName,
        subtitle = subtitle,
        authorUsername = authorUsername,
        authorPseud = authorPseud,
        ao3SeriesID = ao3SeriesID,
        tagName = tagName,
        tagCategoryRaw = tagCategoryRaw,
        urlString = urlString,
        dateAdded = dateAdded?.let(BackupValidator::formatInstant),
        lastOpenedAt = lastOpenedAt?.let(BackupValidator::formatInstant),
        lastCheckedAt = lastCheckedAt?.let(BackupValidator::formatInstant),
        newResultCount = newResultCount,
        unknownFields = QueueSourceRules.decodeUnknownPayload(unknownPayloadJSON)
    )

    /**
     * iOS `KudosBackupReadingQueue.init(queue:)`: a smart queue carries no sources and no stamps;
     * a list is omitted when it is empty and was never stamped. Saved-search links count only
     * while their search exists ([liveSearchIds], normalized).
     */
    fun BackupReadingQueue.withSources(
        queue: ReadingQueue,
        sources: List<QueueSourceEntity>,
        liveSearchIds: Set<String>
    ): BackupReadingQueue {
        val smart = queue.kindRaw == ReadingQueueKind.SMART
        val links = if (smart) emptyList() else sources
            .filter { QueueSourceRules.isSavedSearchSource(it) && it.searchID != null }
            .filter { BackupPaths.normalizeIdForComparison(it.searchID!!) in liveSearchIds }
            .sortedBy { BackupPaths.normalizeIdForComparison(it.searchID!!) }
        val others = if (smart) emptyList() else sources
            .filterNot(QueueSourceRules::isSavedSearchSource)
            .sortedBy(QueueSourceRules::dedupKey)
        return copy(
            searchSources = if (smart || (queue.searchSourcesModifiedAt == null && links.isEmpty())) null else links.map {
                BackupQueueSearchLink(
                    searchID = BackupPaths.canonicalUuid(it.searchID!!, "queueSource.searchID"),
                    lastCheckedAt = it.lastCheckedAt?.let(BackupValidator::formatInstant),
                    newResultCount = it.newResultCount
                )
            },
            searchSourcesModifiedAt = if (smart) null else queue.searchSourcesModifiedAt?.let(BackupValidator::formatInstant),
            sources = if (smart || (queue.sourcesModifiedAt == null && others.isEmpty())) null else others.map {
                it.toBackupQueueSource()
            },
            sourcesModifiedAt = if (smart) null else queue.sourcesModifiedAt?.let(BackupValidator::formatInstant)
        )
    }

    // endregion

    // region Restore

    class QueueSourceMerge(
        val sources: List<QueueSourceEntity>,
        val queues: List<ReadingQueue>
    )

    /**
     * iOS `restore`'s pass over each archived queue's sources (after saved searches), then the
     * smart-queue sweep.
     *
     * - `searchSources`: applied as a list when Replace or its stamp is newer than the queue's;
     *   then links are created only when applied, and each link's check moves forward.
     * - `sources` (author/series/tag/unknown kinds): a union by `dedupKey` outside Replace, with
     *   a removal honoured from its own `.queueSource` tombstone; Replace is the snapshot, and
     *   tombstones what it drops.
     *
     * [queueIdRemap] maps an archived queue id to the local one (Saved for Later is matched by
     * kind). [queues] are the merged queues and [savedSearches] the merged searches.
     */
    fun mergeQueueSources(
        current: List<QueueSourceEntity>,
        incomingQueues: List<BackupReadingQueue>?,
        queues: List<ReadingQueue>,
        queueIdRemap: Map<String, String>,
        savedSearches: List<SavedSearch>,
        tombstoneIndex: TombstoneIndex,
        mode: BackupImportMode,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ): QueueSourceMerge {
        val replace = mode == BackupImportMode.REPLACE_LIBRARY
        fun date(value: String?) = WorkRecordFieldsMerge.parseArchiveDate(value, "queueSource", now)
        fun newer(incoming: Instant?, local: Instant?) = incoming != null && (local == null || incoming.isAfter(local))
        // Normalized id to the stored id (the foreign key needs the stored spelling) and lastOpenedAt.
        val searchIds = savedSearches.associate { BackupPaths.normalizeIdForComparison(it.id) to it.id }
        val searchOpenedAt = savedSearches.associate { BackupPaths.normalizeIdForComparison(it.id) to it.lastOpenedAt }
        val queuesById = queues.associateByTo(linkedMapOf()) { BackupPaths.normalizeIdForComparison(it.id) }
        // Rows whose queue or saved search is gone go with it (the database's cascade).
        val sources = current.filter { source ->
            BackupPaths.normalizeIdForComparison(source.queueID) in queuesById &&
                (source.searchID == null || BackupPaths.normalizeIdForComparison(source.searchID) in searchIds)
        }.toMutableList()
        val usedIds = sources.mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.id) }
        fun sourcesOf(queueId: String) = sources.filter { BackupPaths.normalizeIdForComparison(it.queueID) == queueId }
        fun replaceRow(old: QueueSourceEntity, new: QueueSourceEntity) {
            sources[sources.indexOf(old)] = new
        }
        fun clearedBadge(row: QueueSourceEntity, opened: Instant?): QueueSourceEntity =
            if (opened != null && newer(opened, row.lastCheckedAt)) row.copy(newResultCount = 0) else row

        incomingQueues.orEmpty().forEach { archived ->
            val archivedId = BackupPaths.normalizeIdForComparison(archived.id)
            val queueId = queueIdRemap[archivedId] ?: return@forEach
            var queue = queuesById[queueId] ?: return@forEach
            if (queue.kindRaw == ReadingQueueKind.SMART) return@forEach
            // iOS falls back to the queue's `dateUpdated`, which every archived queue has.
            val archivedUpdated = archived.dateUpdated.takeIf { it.isNotBlank() }?.let(::date) ?: Instant.EPOCH

            archived.searchSources?.let { links ->
                val stamp = date(archived.searchSourcesModifiedAt) ?: archivedUpdated
                val applyMembership = replace || newer(stamp, queue.searchSourcesModifiedAt)
                if (applyMembership) {
                    val incomingIds = links.mapTo(HashSet()) { BackupPaths.normalizeIdForComparison(it.searchID) }
                    sources.removeAll { row ->
                        BackupPaths.normalizeIdForComparison(row.queueID) == queueId &&
                            QueueSourceRules.isSavedSearchSource(row) &&
                            row.searchID?.let { BackupPaths.normalizeIdForComparison(it) !in incomingIds } ?: true
                    }
                    queue = queue.copy(searchSourcesModifiedAt = stamp)
                }
                val seen = HashSet<String>()
                links.forEach { link ->
                    val searchId = BackupPaths.normalizeIdForComparison(link.searchID)
                    val storedSearchId = searchIds[searchId]
                    if (!seen.add(searchId) || storedSearchId == null) return@forEach
                    val existing = sourcesOf(queueId).firstOrNull {
                        QueueSourceRules.isSavedSearchSource(it) &&
                            it.searchID?.let(BackupPaths::normalizeIdForComparison) == searchId
                    }
                    if (!applyMembership && existing == null) return@forEach
                    var row = existing ?: QueueSourceEntity(
                        id = UUID.randomUUID().toString(), queueID = queue.id, searchID = storedSearchId
                    ).also { sources += it; usedIds += BackupPaths.normalizeIdForComparison(it.id) }
                    val before = row
                    val checked = date(link.lastCheckedAt)
                    if (checked != null && (replace || newer(checked, row.lastCheckedAt))) {
                        row = row.copy(lastCheckedAt = checked, newResultCount = link.newResultCount)
                    }
                    row = clearedBadge(row, searchOpenedAt[searchId])
                    if (row != before) replaceRow(before, row)
                }
            }

            if (!replace) {
                // iOS `sweepRemovedQueueSources`: a trusted removal newer than the row's dateAdded.
                sources.removeAll { row ->
                    BackupPaths.normalizeIdForComparison(row.queueID) == queueId &&
                        !QueueSourceRules.isSavedSearchSource(row) &&
                        tombstoneIndex.queueSourceResolution(
                            QueueSourceRules.tombstoneId(queue, QueueSourceRules.dedupKey(row)),
                            row.dateAdded ?: Instant.EPOCH
                        ) == TombstoneResolution.SUPPRESS_STALE
                }
            }

            archived.sources?.let { entries ->
                val stamp = date(archived.sourcesModifiedAt) ?: archivedUpdated
                fun targetKey(entry: BackupQueueSource): String = entry.targetKey.ifEmpty {
                    QueueSourceRules.derivedTargetKey(
                        entry.kindRaw, entry.authorUsername, entry.authorPseud, entry.ao3SeriesID, entry.tagName
                    ).orEmpty()
                }
                fun key(entry: BackupQueueSource, kind: String) = QueueSourceRules.dedupKey(kind, targetKey(entry), entry.id)
                val valid = entries.filter { entry ->
                    val kind = entry.kindRaw.trim()
                    kind.isNotEmpty() && kind != QueueSourceRules.SAVED_SEARCH
                }
                if (replace) {
                    val incomingKeys = valid.mapTo(HashSet()) { key(it, it.kindRaw.trim()) }
                    sources.filter { row ->
                        BackupPaths.normalizeIdForComparison(row.queueID) == queueId &&
                            !QueueSourceRules.isSavedSearchSource(row) &&
                            QueueSourceRules.dedupKey(row) !in incomingKeys
                    }.forEach { dropped ->
                        sources.remove(dropped)
                        if (QueueSourceRules.isKnownSource(dropped)) {
                            mintQueueSourceTombstone(
                                QueueSourceRules.tombstoneId(queue, QueueSourceRules.dedupKey(dropped)), now, tombstonesById
                            )
                        }
                    }
                    queue = queue.copy(sourcesModifiedAt = stamp)
                }
                val seen = HashSet<String>()
                valid.forEach { entry ->
                    val kind = entry.kindRaw.trim()
                    val dedup = key(entry, kind)
                    if (!seen.add(dedup)) return@forEach
                    val dateAdded = date(entry.dateAdded)
                    if (!replace && tombstoneIndex.queueSourceResolution(
                            QueueSourceRules.tombstoneId(queue, dedup), dateAdded ?: Instant.EPOCH
                        ) == TombstoneResolution.SUPPRESS_STALE
                    ) return@forEach
                    val opened = date(entry.lastOpenedAt)
                    val checked = date(entry.lastCheckedAt)
                    val existing = sourcesOf(queueId).firstOrNull {
                        !QueueSourceRules.isSavedSearchSource(it) && QueueSourceRules.dedupKey(it) == dedup
                    }
                    val row = if (existing != null) {
                        var updated = existing
                        if (replace) {
                            updated = updated.copy(
                                sourceKindRaw = kind,
                                targetKey = targetKey(entry),
                                displayName = entry.displayName,
                                subtitle = entry.subtitle,
                                authorUsername = entry.authorUsername,
                                authorPseud = entry.authorPseud,
                                ao3SeriesID = entry.ao3SeriesID,
                                tagName = entry.tagName,
                                tagCategoryRaw = entry.tagCategoryRaw,
                                urlString = entry.urlString,
                                dateAdded = dateAdded ?: updated.dateAdded,
                                unknownPayloadJSON = QueueSourceRules.encodeUnknownPayload(entry.unknownFields),
                                lastOpenedAt = opened,
                                lastCheckedAt = checked,
                                newResultCount = entry.newResultCount
                            )
                        } else {
                            if (opened != null && newer(opened, updated.lastOpenedAt)) {
                                updated = updated.copy(lastOpenedAt = opened)
                            }
                            if (checked != null && newer(checked, updated.lastCheckedAt)) {
                                updated = updated.copy(lastCheckedAt = checked, newResultCount = entry.newResultCount)
                            }
                        }
                        updated
                    } else {
                        // The archive's id, unless a row here already uses it for another source.
                        val entryId = BackupPaths.normalizeIdForComparison(entry.id)
                        val id = if (entryId in usedIds) UUID.randomUUID().toString() else entryId
                        usedIds += id
                        QueueSourceEntity(
                            id = id,
                            queueID = queue.id,
                            sourceKindRaw = kind,
                            targetKey = targetKey(entry),
                            displayName = entry.displayName,
                            subtitle = entry.subtitle,
                            authorUsername = entry.authorUsername,
                            authorPseud = entry.authorPseud,
                            ao3SeriesID = entry.ao3SeriesID,
                            tagName = entry.tagName,
                            tagCategoryRaw = entry.tagCategoryRaw,
                            urlString = entry.urlString,
                            lastOpenedAt = opened,
                            lastCheckedAt = checked,
                            newResultCount = entry.newResultCount,
                            dateAdded = dateAdded,
                            unknownPayloadJSON = QueueSourceRules.encodeUnknownPayload(entry.unknownFields)
                        )
                    }
                    val cleared = clearedBadge(row, row.lastOpenedAt)
                    if (existing != null) replaceRow(existing, cleared) else sources += cleared
                }
            }
            queuesById[queueId] = queue
        }

        // Smart queues never carry sources; sweep any stray rows and their clocks.
        queuesById.entries.forEach { entry ->
            val queue = entry.value
            if (queue.kindRaw != ReadingQueueKind.SMART) return@forEach
            val hadRows = sources.removeAll { BackupPaths.normalizeIdForComparison(it.queueID) == entry.key }
            if (hadRows) entry.setValue(queue.copy(searchSourcesModifiedAt = null, sourcesModifiedAt = null))
        }
        return QueueSourceMerge(sources = sources.toList(), queues = queuesById.values.toList())
    }

    /** iOS `SyncTombstones.recordDeletion(of: link, in: queue)`: reason `queueSourceDeleted`. */
    private fun mintQueueSourceTombstone(
        recordId: String,
        now: Instant,
        tombstonesById: MutableMap<String, SyncTombstone>
    ) {
        val signed = TombstoneSigning.sign(
            SyncTombstone(
                recordID = BackupPaths.normalizeIdForComparison(recordId),
                recordTypeRaw = SyncTombstoneRecordType.QUEUE_SOURCE,
                createdAt = now,
                lastModifiedAt = now,
                deletionReason = "queueSourceDeleted"
            )
        )
        tombstonesById[BackupPaths.normalizeIdForComparison(signed.id)] = signed
    }

    // endregion

    // region Memberships

    /** iOS `KudosBackupReadingQueueMembership.restoredState` / `stateWasRecorded` for a new row. */
    fun newMembershipState(archived: BackupReadingQueueMembership): Pair<String, Boolean> {
        val state = ReadingQueueMembershipStates.state(archived.stateRaw)
        val recorded = (archived.stateWasRecorded ?: (archived.stateRaw != null)) ||
            state != ReadingQueueMembershipStates.IN_LINE
        return state to recorded
    }

    // endregion
}
