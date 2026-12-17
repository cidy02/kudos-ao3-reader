package io.github.cidy02.kudos.core.model

import java.time.Instant
import java.util.UUID

/** Matches Apple `SyncTombstoneRecordType` raw values. */
object SyncTombstoneRecordType {
    const val SAVED_WORK = "savedWork"
    const val WORK_COLLECTION = "workCollection"
    const val READING_QUEUE = "readingQueue"
    const val READING_QUEUE_MEMBERSHIP = "readingQueueMembership"
    const val WORK_COLLECTION_MEMBERSHIP = "workCollectionMembership"
    const val READING_ANNOTATION = "readingAnnotation"
    const val BOOKMARK = "bookmark"
    const val SAVED_SEARCH = "savedSearch"
    const val READING_SESSION = "readingSession"
    const val READING_FAVORITE = "readingFavorite"
    const val FANDOM_READ_WATERMARK = "fandomReadWatermark"

    // DATA-3: applied since this build stores followed tags, tag aliases and insights events.
    const val FOLLOWED_TAG = "followedTag"
    const val TAG_ALIAS = "tagAlias"
    const val CHAPTER_UPDATE_EVENT = "chapterUpdateEvent"
    const val OWN_AO3_ACTION_EVENT = "ownAO3ActionEvent"

    // DATA-4: applied since this build stores queue sources (it was pass-through after DATA-1).
    const val QUEUE_SOURCE = "queueSource"

    /** Kinds this build applies. A later app's kind is kept but not applied, see [isPassThrough]. */
    val KNOWN: Set<String> = setOf(
        SAVED_WORK, WORK_COLLECTION, READING_QUEUE, READING_QUEUE_MEMBERSHIP, WORK_COLLECTION_MEMBERSHIP,
        READING_ANNOTATION, BOOKMARK, SAVED_SEARCH, READING_SESSION, READING_FAVORITE, FANDOM_READ_WATERMARK,
        FOLLOWED_TAG, TAG_ALIAS, CHAPTER_UPDATE_EVENT, OWN_AO3_ACTION_EVENT, QUEUE_SOURCE
    )

    /**
     * Apple `SyncTombstoneRecordType.isInsightsEvent`. These markers travel under the
     * manifest's `insightsEventTombstones` key, never in `tombstones`, so an older importer
     * that refuses an unfamiliar kind in the shared list never meets them.
     */
    fun isInsightsEvent(kind: String): Boolean {
        val trimmed = kind.trim()
        return trimmed == CHAPTER_UPDATE_EVENT || trimmed == OWN_AO3_ACTION_EVENT
    }

    /**
     * A non-blank kind this build does not apply: a later app's kind.
     * Such a marker is kept (when signed by a trusted key, the rule for every kind) and written
     * back out unchanged, so a third device still sees the deletion, but it never touches local
     * data (DATA-1). A blank kind is not one:
     * it still fails the import.
     */
    fun isPassThrough(kind: String): Boolean {
        val trimmed = kind.trim()
        return trimmed.isNotEmpty() && trimmed !in KNOWN
    }
}

/**
 * Deterministic, order-independent UUID for a collection↔work membership tombstone,
 * matching iOS `collectionMembershipID`: XOR of the two UUIDs' 16 RFC 4122
 * big-endian bytes (the same layout as [UUID.toString] / [UUID.fromString]).
 *
 * XOR is commutative, so `collectionMembershipRecordId(a, b) ==
 * collectionMembershipRecordId(b, a)`.
 */
fun collectionMembershipRecordId(collectionId: String, workId: String): String {
    val collection = UUID.fromString(collectionId)
    val work = UUID.fromString(workId)
    return UUID(
        collection.mostSignificantBits xor work.mostSignificantBits,
        collection.leastSignificantBits xor work.leastSignificantBits
    ).toString()
}

/**
 * android-v0.2.1-alpha wrote membership tombstones as `"$collectionId:$workId"`.
 * Kept for dual-delete of those legacy rows after upgrade.
 */
fun legacyCollectionMembershipRecordId(collectionId: String, workId: String): String =
    "$collectionId:$workId"

/**
 * Canonical (XOR-UUID) form of a WORK_COLLECTION_MEMBERSHIP tombstone recordID.
 *
 * Accepts either:
 * - the current / iOS XOR-UUID form, or
 * - the legacy android-v0.2.1-alpha colon form `"$collectionId:$workId"`.
 *
 * Used on merge lookup and export so rows already persisted by the shipped
 * release keep suppressing resurrection and do not crash [canonicalUuid].
 *
 * @throws IllegalArgumentException if [recordId] is neither a UUID nor a
 * well-formed colon pair of UUIDs.
 */
fun canonicalizeCollectionMembershipRecordId(recordId: String): String {
    val trimmed = recordId.trim()
    try {
        return UUID.fromString(trimmed).toString()
    } catch (_: IllegalArgumentException) {
        // fall through — may be the shipped colon form
    }
    val separator = trimmed.indexOf(':')
    if (separator <= 0 || separator >= trimmed.lastIndex) {
        throw IllegalArgumentException(
            "Not a collection-membership record id: $recordId"
        )
    }
    val left = trimmed.substring(0, separator).trim()
    val right = trimmed.substring(separator + 1).trim()
    // Reject extra colons / garbage after the pair (UUIDs use hyphens only).
    if (right.contains(':')) {
        throw IllegalArgumentException(
            "Not a collection-membership record id: $recordId"
        )
    }
    return collectionMembershipRecordId(left, right)
}

/**
 * Durable marker for an explicit local deletion. Backup restore consults these so
 * an older archive does not resurrect a deleted work (Apple SyncTombstone).
 */
data class SyncTombstone(
    val id: String = UUID.randomUUID().toString(),
    val recordID: String,
    val recordTypeRaw: String = SyncTombstoneRecordType.SAVED_WORK,
    val createdAt: Instant = Instant.now(),
    val lastModifiedAt: Instant = createdAt,
    val sourceURL: String = "",
    val ao3WorkID: Int? = null,
    val deletedOnDeviceID: String = "",
    val deletionReason: String = "",
    val signerPublicKey: String = "",
    val signature: String = ""
)

/** Matches Apple `ReadingQueueKind` raw values. */
object ReadingQueueKind {
    const val SAVED_FOR_LATER = "savedForLater"
    const val CUSTOM = "custom"
    /** iOS T-533 smart queue: works come from its rules, never from stored memberships or sources. */
    const val SMART = "smart"
    const val SAVED_FOR_LATER_NAME = "Saved for Later"

    /**
     * Apple `ReadingQueueService.ensureSavedForLaterQueue` pins the system
     * queue at -1000 so it sorts before every custom queue. Custom queues
     * start at 0. Not a schema migration: [io.github.cidy02.kudos.library.ReadingQueueRepository.ensureSavedForLaterQueue]
     * rewrites an existing row the next time it is opened.
     */
    const val SAVED_FOR_LATER_SORT_ORDER = -1000
}

data class ReadingQueue(
    val id: String = UUID.randomUUID().toString(),
    val name: String,
    val kindRaw: String = ReadingQueueKind.CUSTOM,
    val sortOrder: Int = 0,
    val dateCreated: Instant = Instant.now(),
    val dateUpdated: Instant = dateCreated,
    val lastMembershipChangedAt: Instant? = null,
    val deletedAt: Instant? = null,
    val isDeleted: Boolean = false,
    val permanentDeletionScheduledAt: Instant? = null,
    val hue: Double? = null,
    val colorHex: String? = null,
    val isPinned: Boolean = false,
    val keepsWorksOffline: Boolean? = null,
    val notes: String? = null,
    /** DATA-4, iOS T-533: the smart-queue rules document, raw. */
    val smartRulesJSON: String? = null,
    /** DATA-4, iOS: when this queue's saved-search sources / other sources last changed. */
    val searchSourcesModifiedAt: Instant? = null,
    val sourcesModifiedAt: Instant? = null
) {
    val displayName: String
        get() = if (kindRaw == ReadingQueueKind.SAVED_FOR_LATER) {
            ReadingQueueKind.SAVED_FOR_LATER_NAME
        } else {
            name
        }
}

data class ReadingQueueMembership(
    val id: String = UUID.randomUUID().toString(),
    val queueID: String,
    val workID: String,
    val queuedAt: Instant = Instant.now(),
    val lastModifiedAt: Instant? = null,
    val sortOrderInQueue: Int = 0,
    val note: String = "",
    /** DATA-4, iOS `ReadingQueueMembershipState` raw value (`new` / `inLine`). */
    val stateRaw: String = ReadingQueueMembershipStates.IN_LINE,
    val stateWasRecorded: Boolean = false,
    val originKindRaw: String? = null,
    val originSearchID: String? = null,
    val originLabel: String? = null
)

/** Matches iOS `ReadingQueueMembershipState` and `ReadingQueueMembershipOriginKind` raw values. */
object ReadingQueueMembershipStates {
    const val NEW = "new"
    const val IN_LINE = "inLine"
    val ALL: Set<String> = setOf(NEW, IN_LINE)
    val ORIGIN_KINDS: Set<String> = setOf("search", "link", "source", "manual")

    /** iOS `ReadingQueueMembership.state`: an unknown raw value reads as `inLine`. */
    fun state(raw: String?): String = raw?.takeIf { it in ALL } ?: IN_LINE

    /**
     * iOS `ReadingQueueMembershipOrigin.normalized`: the label trimmed (blank is none); a known
     * kind keeps its kind; with no known kind, a search id makes it `search`, a label alone
     * `manual`; with neither, there is no origin. Returns kind, search id, label.
     */
    fun normalizedOrigin(kindRaw: String?, searchID: String?, label: String?): Triple<String, String?, String?>? {
        val cleanLabel = label?.trim()?.takeIf { it.isNotEmpty() }
        if (kindRaw != null && kindRaw in ORIGIN_KINDS) return Triple(kindRaw, searchID, cleanLabel)
        if (searchID != null || cleanLabel != null) {
            return Triple(if (searchID != null) "search" else "manual", searchID, cleanLabel)
        }
        return null
    }
}

/** In-book annotation (Apple ReadingAnnotation / BackupAnnotation). */
data class ReadingAnnotation(
    val id: String = UUID.randomUUID().toString(),
    val workID: String,
    val kindRaw: String = "bookmark",
    val colorRaw: String = "",
    val locatorString: String = "",
    val selectedText: String = "",
    val note: String = "",
    val progression: Double = 0.0,
    val spineIndex: Int = 0,
    val chapterTitle: String = "",
    val createdAt: Instant = Instant.now(),
    val lastModifiedAt: Instant? = null,
    val deletedAt: Instant? = null,
    val isPendingDeletion: Boolean = false
) {
    val effectiveLastModifiedAt: Instant
        get() = lastModifiedAt ?: createdAt
}
