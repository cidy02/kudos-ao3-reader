package io.github.cidy02.kudos.core.model

import java.time.Duration

/** iOS `FollowedTag`'s limits and its `seenWorkIDsRaw` codec (Models/FollowedTag.swift). */
object FollowedTagRules {
    /** Local hard limit matching AO3 networking policy for foreground feed checks. */
    const val MAX_FOLLOWED_COUNT = 20

    /** Minimum spacing between two check attempts for the same tag. */
    val CHECK_INTERVAL: Duration = Duration.ofHours(6)

    /** Seen work IDs kept per tag, so works rotating through the feed's top 25 are not alerted twice. */
    const val SEEN_ID_RETENTION_LIMIT = 100

    /** iOS `FollowedTagStore.canFollow`: already followed (editing), or strictly below the cap. */
    fun canFollow(existingCount: Int, isAlreadyFollowed: Boolean): Boolean =
        isAlreadyFollowed || existingCount < MAX_FOLLOWED_COUNT

    /** iOS `decodeSeenWorkIDs`: positive, first occurrence, at most [SEEN_ID_RETENTION_LIMIT]. */
    fun decodeSeenWorkIDs(raw: String?): List<Int> {
        if (raw.isNullOrEmpty()) return emptyList()
        val seen = HashSet<Int>()
        val result = ArrayList<Int>()
        for (token in raw.split(',')) {
            // Swift `Int("12")` refuses signs other than a leading one and any whitespace.
            val id = token.takeIf { it.isNotEmpty() && it.trim() == it }?.toIntOrNull() ?: continue
            if (id <= 0 || !seen.add(id)) continue
            result += id
            if (result.size >= SEEN_ID_RETENTION_LIMIT) break
        }
        return result
    }

    /** iOS `encodeSeenWorkIDs`: null when nothing is left to store. */
    fun encodeSeenWorkIDs(ids: List<Int>): String? {
        if (ids.isEmpty()) return null
        val seen = HashSet<Int>()
        val ordered = ArrayList<String>()
        for (id in ids) {
            if (id <= 0 || !seen.add(id)) continue
            ordered += id.toString()
            if (ordered.size >= SEEN_ID_RETENTION_LIMIT) break
        }
        return ordered.takeIf { it.isNotEmpty() }?.joinToString(",")
    }

    /** iOS `FollowedTag.init` trims these two and stores an empty result as nil. */
    fun trimmedOrNull(value: String?): String? = value?.trim()?.takeIf { it.isNotEmpty() }
}

/** iOS `TagAliasKind` raw values (otwarchive `Tag::USER_DEFINED`). */
enum class TagAliasKind(val rawValue: String) {
    FANDOM("fandom"), RELATIONSHIP("relationship"), CHARACTER("character"), FREEFORM("freeform");

    companion object {
        /** iOS `TagAlias.kind`: an unknown raw value reads as freeform. */
        fun fromRaw(raw: String): TagAliasKind = entries.firstOrNull { it.rawValue == raw } ?: FREEFORM
    }
}

/** iOS `LearnedTagAlias.normalizedParentFandoms` and `TagAlias.normalizedKey`. */
object TagAliasRules {
    fun normalizedParentFandoms(raw: List<String>): List<String> {
        val seen = HashSet<String>()
        val result = ArrayList<String>()
        for (entry in raw) {
            val trimmed = entry.trim()
            if (trimmed.isEmpty() || !seen.add(trimmed)) continue
            result += trimmed
        }
        return result
    }

    /** Composite natural key (`kind|name`) enforcing per-(name, kind) uniqueness. */
    fun normalizedKey(name: String, kind: TagAliasKind): String = "${kind.rawValue}|${name.trim()}"
}

/** iOS `SavedSeries.normalizedPartWorkIDs` and the device-local list codec. */
object SavedSeriesRules {
    /** Deduplicates work IDs, keeping AO3's series order and dropping invalid IDs. */
    fun normalizedPartWorkIDs(workIDs: List<Int>): List<Int> {
        val seen = HashSet<Int>()
        return workIDs.filter { it > 0 && seen.add(it) }
    }

    fun encodePartWorkIDs(ids: List<Int>): String = normalizedPartWorkIDs(ids).joinToString(",")

    fun decodePartWorkIDs(raw: String): List<Int> =
        normalizedPartWorkIDs(raw.split(',').mapNotNull { it.trim().toIntOrNull() })
}
