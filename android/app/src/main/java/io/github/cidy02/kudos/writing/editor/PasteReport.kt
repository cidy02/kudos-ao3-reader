package io.github.cidy02.kudos.writing.editor

import io.github.cidy02.kudos.writing.DraftPasteReport
import io.github.cidy02.kudos.writing.rich.RichEditorPasteEvent
import io.github.cidy02.kudos.writing.store.WritingText

// iOS `Editor/PasteReportCard.swift` (the models) and `ChapterEditorPasteTracker` in
// `ChapterEditorScreenModel.swift`. Pastes are reported only by the Rich Text page (WRITE-4), so the card shows
// only in Rich Text.

/** One itemised category of a paste report (kept, removed or normalised). */
data class PasteChangeItem(val id: String, val label: String, val count: Int, val examples: List<String> = emptyList()) {
    val hasCount: Boolean get() = count > 0

    companion object {
        operator fun invoke(label: String, count: Int, examples: List<String> = emptyList(), id: String? = null) =
            PasteChangeItem(id ?: label, label, maxOf(0, count), examples)
    }
}

/** iOS `PasteLossReport`: what survived a paste and what AO3 can't show (§6.8, §6.9). */
data class PasteLossReport(
    val wordCount: Int,
    val sourceName: String? = null,
    val kept: List<PasteChangeItem> = emptyList(),
    val removed: List<PasteChangeItem> = emptyList(),
    val normalized: List<PasteChangeItem> = emptyList(),
) {
    val totalRemovedCount: Int get() = removed.sumOf { it.count }
    val totalNormalizedCount: Int get() = normalized.sumOf { it.count }
    val hasChangeDetails: Boolean get() = kept.isNotEmpty() || removed.isNotEmpty() || normalized.isNotEmpty()

    /** e.g. `"Pasted 2,140 words from Google Docs"`. */
    val headline: String get() {
        val words = maxOf(0, wordCount)
        val base = "Pasted ${words.grouped()} ${if (words == 1) "word" else "words"}"
        val source = sourceName?.let(WritingText::trimWhitespaceAndNewlines)?.takeIf { it.isNotEmpty() }
        return if (source != null) "$base from $source" else base
    }

    val keptSummary: String? get() {
        val names = kept.map { it.label }.filter { it.isNotEmpty() }
        return if (names.isEmpty()) null else "Kept ${joinList(names)}."
    }

    val removedSummary: String? get() {
        val nonZero = removed.filter { it.hasCount }
        if (nonZero.isEmpty()) return null
        if (nonZero.size == 1) {
            val only = nonZero.first()
            return "Removed ${only.count.grouped()} ${only.label} AO3 can’t show."
        }
        val total = nonZero.sumOf { it.count }
        return "Removed ${total.grouped()} ${if (total == 1) "item" else "items"} AO3 can’t show."
    }

    val summaryText: String get() {
        val clauses = listOfNotNull(keptSummary, removedSummary)
        if (clauses.isNotEmpty()) return clauses.joinToString(" ")
        val normalizedCount = totalNormalizedCount
        if (normalizedCount > 0) {
            return "Normalized ${normalizedCount.grouped()} markup ${if (normalizedCount == 1) "detail" else "details"} for AO3."
        }
        return "Ready for AO3."
    }

    private fun joinList(items: List<String>): String = when (items.size) {
        0 -> ""
        1 -> items[0]
        2 -> "${items[0]} and ${items[1]}"
        else -> items.dropLast(1).joinToString(", ") + " and ${items.last()}"
    }
}

/**
 * iOS `ChapterEditorPasteTracker`: the card shows only for a new paste sequence, and never again for one that was
 * dismissed.
 */
class ChapterEditorPasteTracker(lastSeenSequence: Int? = null) {
    var lastSeenSequence: Int? = lastSeenSequence
        private set
    var activeSequence: Int? = null
        private set
    var activeReport: PasteLossReport? = null
        private set

    /** True when a new card is shown. */
    fun receive(paste: DraftPasteReport?): Boolean {
        if (paste == null || paste.sequence == lastSeenSequence) return false
        lastSeenSequence = paste.sequence
        activeSequence = paste.sequence
        activeReport = makeLossReport(paste.event)
        return true
    }

    fun dismiss() {
        activeSequence = null
        activeReport = null
    }

    companion object {
        /** Never invents a source app's name. Keys sort by UTF-16 code unit, as Swift's `sorted()` does. */
        fun makeLossReport(event: RichEditorPasteEvent): PasteLossReport {
            val removed = mutableListOf<PasteChangeItem>()
            for (tag in event.loss.dropped.elements.keys.sorted()) {
                val count = event.loss.dropped.elements.getValue(tag)
                if (count <= 0) continue
                removed += PasteChangeItem("elem:$tag", if (count == 1) "<$tag> tag" else "<$tag> tags", count)
            }
            for (attribute in event.loss.dropped.attributes.keys.sorted()) {
                val count = event.loss.dropped.attributes.getValue(attribute)
                if (count <= 0) continue
                removed += PasteChangeItem("attr:$attribute",
                    if (count == 1) "$attribute attribute" else "$attribute attributes", count)
            }
            val normalized = mutableListOf<PasteChangeItem>()
            for (tag in event.loss.unwrapped.keys.sorted()) {
                val count = event.loss.unwrapped.getValue(tag)
                if (count <= 0) continue
                normalized += PasteChangeItem("unwrap:$tag", if (count == 1) "<$tag> wrapper" else "<$tag> wrappers", count)
            }
            if (event.loss.normalized > 0) {
                val count = event.loss.normalized
                normalized += PasteChangeItem("normalized", if (count == 1) "markup detail" else "markup details", count)
            }
            val styles = event.styles.orEmpty()
            for (property in styles.keys.sorted()) {
                val count = styles.getValue(property)
                if (count <= 0) continue
                removed += PasteChangeItem("style:$property", styleLabel(property), count)
            }
            val kept = mutableListOf<PasteChangeItem>()
            val pasteKept = event.kept
            if (pasteKept != null) {
                for (kind in keptOrder) {
                    val count = pasteKept[kind] ?: 0
                    if (count > 0) kept += PasteChangeItem("kept:$kind", keptLabel(kind, count), count)
                }
            } else if (event.loss.preserved > 0) {
                val count = event.loss.preserved
                kept += PasteChangeItem("preserved", if (count == 1) "preserved HTML block" else "preserved HTML blocks", count)
            }
            return PasteLossReport(maxOf(0, event.words), sourceName(event.source), kept, removed, normalized)
        }

        /** The app a paste came from, as the page told it apart; null when it can't be told. */
        fun sourceName(source: String?): String? = when (source) {
            "google-docs" -> "Google Docs"
            "word" -> "Word"
            "apple" -> "Pages or Notes"
            "ao3" -> "an AO3 work"
            "web" -> "a web page"
            else -> null
        }

        /** Formatting first, in the Format panel's order, then structure. */
        val keptOrder = listOf(
            "italic", "bold", "underline", "strikethrough", "superscript", "subscript", "smaller", "code", "link",
            "paragraph", "heading", "quote", "list", "sceneBreak", "centred", "aligned", "foldOut", "image", "preserved",
        )

        fun keptLabel(kind: String, count: Int): String {
            val one = count == 1
            return when (kind) {
                "italic" -> "italics"
                "bold" -> "bold"
                "underline" -> "underline"
                "strikethrough" -> "strikethrough"
                "superscript" -> "superscript"
                "subscript" -> "subscript"
                "smaller" -> "smaller text"
                "code" -> "code"
                "link" -> if (one) "link" else "links"
                "paragraph" -> if (one) "paragraph" else "paragraphs"
                "heading" -> if (one) "heading" else "headings"
                "quote" -> if (one) "quote" else "quotes"
                "list" -> if (one) "list" else "lists"
                "sceneBreak" -> if (one) "scene break" else "scene breaks"
                "centred" -> if (one) "centred line" else "centred lines"
                "aligned" -> if (one) "aligned paragraph" else "aligned paragraphs"
                "foldOut" -> if (one) "fold-out section" else "fold-out sections"
                "image" -> if (one) "image" else "images"
                "preserved" -> if (one) "preserved HTML block" else "preserved HTML blocks"
                else -> kind
            }
        }

        fun styleLabel(property: String): String = when (property) {
            "color" -> "text colours"
            "background", "background-color" -> "highlight colours"
            "font-family" -> "fonts"
            "font-size" -> "text sizes"
            "font-variant", "text-transform" -> "small caps and capitals"
            "letter-spacing" -> "letter spacing"
            "text-shadow" -> "text shadows"
            else -> property
        }
    }
}
