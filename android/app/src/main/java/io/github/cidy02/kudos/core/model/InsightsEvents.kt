package io.github.cidy02.kudos.core.model

import java.nio.ByteBuffer
import java.security.MessageDigest
import java.time.Instant
import java.util.Locale
import java.util.UUID

/**
 * iOS `InsightsEventSnapshot` (Models/InsightsEventRecords.swift). An observation's id is
 * derived from its AO3 identity, so two devices that saw the same thing write the same row.
 */
sealed interface InsightsEventObservation<T : InsightsEventObservation<T>> {
    val id: String
    val lastModifiedAt: Instant
    val isValid: Boolean
    fun withLastModifiedAt(at: Instant): T
    fun merged(incoming: T): T
    fun replacing(incoming: T): T = incoming
}

/**
 * iOS `ChapterUpdateObservation`: AO3 posted chapters `previousChapterCount + 1 ... chapterCount`
 * of a work. [workID] is the local work's id when one was saved, provenance only.
 */
data class ChapterUpdateObservation(
    val workID: String? = null,
    val ao3WorkID: Int,
    val previousChapterCount: Int,
    val chapterCount: Int,
    val detectedAt: Instant,
    /** When known, dates the last chapter in the range only. */
    val postedDate: Instant? = null,
    override val lastModifiedAt: Instant
) : InsightsEventObservation<ChapterUpdateObservation> {
    override val id: String
        get() = InsightsEventIdentity.id("chapter|$ao3WorkID|$previousChapterCount|$chapterCount")

    override val isValid: Boolean
        get() = ao3WorkID > 0 && previousChapterCount > 0 && chapterCount > previousChapterCount &&
            (postedDate?.let { !it.isAfter(detectedAt) } ?: true)

    override fun withLastModifiedAt(at: Instant) = copy(lastModifiedAt = at)

    override fun replacing(incoming: ChapterUpdateObservation): ChapterUpdateObservation =
        merged(incoming).copy(lastModifiedAt = incoming.lastModifiedAt)

    override fun merged(incoming: ChapterUpdateObservation): ChapterUpdateObservation {
        val posted = when {
            postedDate != null && incoming.postedDate != null -> minOf(postedDate, incoming.postedDate)
            postedDate != null -> postedDate
            else -> incoming.postedDate
        }
        // iOS compares `uuidString`, which is upper case.
        val work = listOfNotNull(workID, incoming.workID).minByOrNull { it.uppercase(Locale.ROOT) }
        val firstDetection = minOf(detectedAt, incoming.detectedAt)
        return ChapterUpdateObservation(
            workID = work,
            ao3WorkID = ao3WorkID,
            previousChapterCount = previousChapterCount,
            chapterCount = chapterCount,
            detectedAt = maxOf(firstDetection, posted ?: firstDetection),
            postedDate = posted,
            lastModifiedAt = maxOf(lastModifiedAt, incoming.lastModifiedAt)
        )
    }
}

/** iOS `OwnAO3ActionKind` raw values. */
enum class OwnAO3ActionKind(val rawValue: String) {
    KUDOS("kudos"), BOOKMARK("bookmark"), COMMENT("comment");

    companion object {
        fun fromRaw(raw: String): OwnAO3ActionKind? = entries.firstOrNull { it.rawValue == raw }
    }
}

/** iOS `OwnAO3ActionObservation`: the signed-in [account] left kudos, a bookmark or a comment. */
data class OwnAO3ActionObservation(
    val ao3WorkID: Int,
    val account: String,
    val kindRaw: String,
    val bookmarkIsPrivate: Boolean? = null,
    override val lastModifiedAt: Instant
) : InsightsEventObservation<OwnAO3ActionObservation> {
    override val id: String
        get() = InsightsEventIdentity.id("action|$ao3WorkID|$kindRaw|$account")

    override val isValid: Boolean
        get() = ao3WorkID > 0 && InsightsEventIdentity.account(account) == account &&
            OwnAO3ActionKind.fromRaw(kindRaw) != null

    override fun withLastModifiedAt(at: Instant) = copy(lastModifiedAt = at)

    override fun merged(incoming: OwnAO3ActionObservation): OwnAO3ActionObservation {
        if (lastModifiedAt == incoming.lastModifiedAt) {
            // At equal times retain the more private claim so both devices converge.
            if (bookmarkIsPrivate == true) return this
            if (incoming.bookmarkIsPrivate == null) return this
        }
        // iOS `SyncMerge.shouldApplyIncoming`: the incoming copy wins at an equal or later clock.
        return if (!incoming.lastModifiedAt.isBefore(lastModifiedAt)) incoming else this
    }
}

/** iOS `InsightsEventIdentity`. */
object InsightsEventIdentity {
    /** The AO3 user name an action is filed under: trimmed, lower case, never the placeholder. */
    fun account(username: String?): String? {
        val name = username?.trim()?.lowercase(Locale.ROOT) ?: return null
        if (name.isEmpty() || name == "ao3 account") return null
        return name
    }

    /** The first 16 bytes of SHA-256 of [key], read as a UUID (iOS `UUID(uuid:)`, no version bits set). */
    fun id(key: String): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(key.toByteArray(Charsets.UTF_8))
        val buffer = ByteBuffer.wrap(digest, 0, 16)
        return UUID(buffer.long, buffer.long).toString()
    }
}
