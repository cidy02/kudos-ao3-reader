package io.github.cidy02.kudos.writing.studio

import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.writing.store.WritingDocumentStore
import io.github.cidy02.kudos.writing.store.WritingText
import io.github.cidy02.kudos.writing.store.uuidString
import java.time.Duration
import java.time.Instant
import java.util.UUID

/** Top-level sections in the Writing Studio bar (iOS `StudioSection`, `Studio-Overview`, `Studio-Offline`). */
enum class StudioSection(val rawValue: String, val title: String) {
    Overview("overview", "Overview"),
    Documents("documents", "Documents"),
    Comments("comments", "Comments"),
    Stats("stats", "Stats");

    /** True for sections that need a signed-in AO3 account (`Studio-Offline`). */
    val requiresAccount: Boolean get() = this == Comments || this == Stats

    val signedOutHeadline: String get() = when (this) {
        Overview -> "Writing Studio"
        Documents -> "Documents"
        Comments -> "Comments need an AO3 account"
        Stats -> "Stats need an AO3 account"
    }

    val signedOutDescription: String get() = when (this) {
        Overview, Documents ->
            "Your documents, editor, word counts and goals work on this device without an account."
        Comments ->
            "Sign in to AO3 to read reader comments, answer from your inbox, and review moderated threads."
        Stats ->
            "Sign in to AO3 to see kudos, hits, bookmarks, subscriptions and totals across your posted works."
    }

    companion object {
        fun fromRaw(raw: String?): StudioSection? = entries.firstOrNull { it.rawValue == raw }
    }
}

/**
 * iOS `StudioSectionStore`: the last selected section, under `writingStudioSelectedSection`. iOS keeps it in
 * `UserDefaults.standard`; here it is a device-local key in [io.github.cidy02.kudos.data.preferences.SettingsRepository],
 * outside backups and sync, as iOS.
 */
object StudioSectionStore {
    const val STORAGE_KEY = "writingStudioSelectedSection"

    /** An unknown or missing value reads as Overview. */
    fun load(raw: String?): StudioSection = StudioSection.fromRaw(raw) ?: StudioSection.Overview

    fun save(section: StudioSection): String = section.rawValue
}

/** iOS `StudioAO3Load`: when Writing Studio may read AO3 again. Showing the tab, a section or a card is not a reason. */
object StudioAO3Load {
    val FRESHNESS_WINDOW: Duration = Duration.ofMinutes(15)

    data class Stamp(
        val loadedAt: Instant? = null,
        val sessionGeneration: Int? = null,
        val username: String? = null,
        val reloadToken: Int = 0,
    )

    fun shouldLoad(
        stamp: Stamp,
        now: Instant,
        sessionGeneration: Int,
        username: String?,
        reloadToken: Int,
        force: Boolean,
    ): Boolean {
        if (force) return true
        if (stamp.sessionGeneration != sessionGeneration || stamp.username != username) return true
        val loadedAt = stamp.loadedAt ?: return true
        if (stamp.reloadToken != reloadToken) return true
        return Duration.between(loadedAt, now) >= FRESHNESS_WINDOW
    }
}

/** iOS `StudioHTMLText`: a plain-text excerpt of a chapter body for the Continue card. */
object StudioHTMLText {
    fun excerpt(html: String, maxCharacters: Int = 360): String {
        if (html.isEmpty()) return ""
        // Bound scanning on very large chapters so Overview stays responsive.
        val prefixLimit = maxOf(maxCharacters * 8, 2_048)
        val slice = if (html.length > prefixLimit) html.take(prefixLimit) else html

        val result = StringBuilder()
        var insideTag = false
        val tagBuffer = StringBuilder()
        var lastWasSpace = true

        fun appendSpaceIfNeeded() {
            if (!lastWasSpace) {
                result.append(' ')
                lastWasSpace = true
            }
        }

        for (char in slice) {
            if (char == '<') {
                insideTag = true
                tagBuffer.setLength(0)
                continue
            }
            if (insideTag) {
                if (char == '>') {
                    insideTag = false
                    val tag = WritingText.trimWhitespaceAndNewlines(tagBuffer.toString()).lowercase()
                    if (tag.startsWith("br") || tag.startsWith("/p") || tag.startsWith("/div") ||
                        tag.startsWith("/li") || tag.startsWith("/blockquote") || tag.startsWith("/h")
                    ) {
                        appendSpaceIfNeeded()
                    }
                } else if (tagBuffer.length < 24) {
                    tagBuffer.append(char)
                }
                continue
            }
            if (char.isWhitespace()) {
                appendSpaceIfNeeded()
            } else {
                result.append(char)
                lastWasSpace = false
            }
            if (result.length >= maxCharacters * 2) break
        }

        val decoded = WritingText.trimWhitespaceAndNewlines(decodeBasicEntities(result.toString()))
        if (decoded.length <= maxCharacters) return decoded
        val clipped = decoded.take(maxCharacters)
        val lastSpace = clipped.indexOfLast { it.isWhitespace() }
        return if (lastSpace >= 0) clipped.substring(0, lastSpace) + "…" else "$clipped…"
    }

    private val replacements = listOf(
        "&nbsp;" to " ",
        "&amp;" to "&",
        "&lt;" to "<",
        "&gt;" to ">",
        "&quot;" to "\"",
        "&#39;" to "'",
        "&apos;" to "'",
        "&mdash;" to "—",
        "&ndash;" to "–",
        "&hellip;" to "…",
        "&lsquo;" to "‘",
        "&rsquo;" to "’",
        "&ldquo;" to "“",
        "&rdquo;" to "”",
    )

    private fun decodeBasicEntities(text: String): String {
        if ('&' !in text) return text
        var output = text
        for ((entity, value) in replacements) {
            if (entity in output) output = output.replace(entity, value)
        }
        return output
    }
}

/** iOS `StudioLocalDocumentTarget`: a manuscript chapter to open in the whole-chapter editor. */
data class StudioLocalDocumentTarget(
    val workID: UUID,
    val chapterID: UUID,
    val title: String,
    val ao3WorkID: Int? = null,
) {
    val id: String get() = "${workID.uuidString}:${chapterID.uuidString}"
}

/** iOS `StudioLocalDocumentSummary`: one local manuscript as Overview shows it. */
data class StudioLocalDocumentSummary(
    val workID: UUID,
    val chapterID: UUID,
    val workTitle: String,
    val chapterTitle: String,
    val chapterNumber: Int,
    val totalChapters: Int,
    val wordCount: Int,
    val totalWordCount: Int,
    val updatedAt: Instant,
    val excerpt: String,
    val ao3WorkID: Int?,
) {
    val displayWorkTitle: String get() = WritingText.trimWhitespaceAndNewlines(workTitle).ifEmpty { "Untitled" }

    fun target(): StudioLocalDocumentTarget =
        StudioLocalDocumentTarget(workID = workID, chapterID = chapterID, title = workTitle, ao3WorkID = ao3WorkID)
}

/** iOS `StudioContinueItem`: the Continue card's subject, a manuscript here or the newest AO3 draft. */
sealed interface StudioContinueItem {
    val id: String
    val sortDate: Instant

    data class Local(val document: StudioLocalDocumentSummary) : StudioContinueItem {
        override val id: String get() = "local:${document.workID.uuidString}:${document.chapterID.uuidString}"
        override val sortDate: Instant get() = document.updatedAt
    }

    data class AO3Draft(val work: AO3WorkSummary, val deletion: java.time.LocalDate?) : StudioContinueItem {
        override val id: String get() = "ao3-draft:${work.id}"
        override val sortDate: Instant get() = StudioDateCopy.ao3Instant(work.updatedDate) ?: Instant.MIN
    }
}

/** iOS `StudioRecentEntry`: one paper card in the Overview Recent strip. */
data class StudioRecentEntry(
    val id: String,
    val title: String,
    val subtitle: String,
    val wordCount: Int?,
    val editedAt: Instant?,
    val editedFallback: String?,
    val lineWidths: List<Double>,
    val action: Action,
) {
    sealed interface Action {
        data class Local(val target: StudioLocalDocumentTarget) : Action
        data class AO3Draft(val workID: Long) : Action
        data class AO3Work(val work: AO3WorkSummary) : Action
    }

    companion object {
        fun lineWidths(wordCount: Int?): List<Double> {
            val count = wordCount ?: 0
            return when {
                count < 1 -> listOf(0.72, 0.45)
                count < 500 -> listOf(0.96, 1.0, 0.70)
                count < 2_000 -> listOf(1.0, 0.92, 1.0, 0.84, 0.96, 0.60)
                else -> listOf(1.0, 1.0, 0.88, 1.0, 0.94, 1.0, 0.72)
            }
        }
    }
}

/** iOS `StudioLocalLibraryLoader`: the newest manuscripts for Overview, off the main thread (the store's own lane). */
object StudioLocalLibraryLoader {
    suspend fun loadRecent(store: WritingDocumentStore, limit: Int = 8): List<StudioLocalDocumentSummary> {
        val works = store.listWorks()
        val results = mutableListOf<StudioLocalDocumentSummary>()
        for (work in works.take(limit)) {
            val chapters = runCatching { store.listChapters(work.id) }.getOrDefault(emptyList())
            // iOS `max(by:)` keeps the first of equal maxima.
            val latest = chapters.reduceOrNull { best, next -> if (next.updatedAt > best.updatedAt) next else best }
                ?: continue
            val chapterNumber = chapters.indexOfFirst { it.id == latest.id } + 1
            val totalWords = chapters.sumOf { it.wordCount }
            val excerpt = if (results.isEmpty()) {
                runCatching { store.loadChapter(work.id, latest.id) }.getOrNull()
                    ?.let { StudioHTMLText.excerpt(it.bodyHTML) }.orEmpty()
            } else {
                ""
            }
            results += StudioLocalDocumentSummary(
                workID = work.id,
                chapterID = latest.id,
                workTitle = work.title,
                chapterTitle = latest.title,
                chapterNumber = chapterNumber,
                totalChapters = chapters.size,
                wordCount = latest.wordCount,
                totalWordCount = totalWords,
                updatedAt = maxOf(work.updatedAt, latest.updatedAt),
                excerpt = excerpt,
                ao3WorkID = work.ao3WorkID,
            )
        }
        return results.sortedByDescending { it.updatedAt }
    }
}
