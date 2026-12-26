package io.github.cidy02.kudos.reader

import kotlin.math.roundToInt

/**
 * Formats live reading progress for the immersive bottom chrome.
 *
 * Whole-work percent is the navigator's rounded total progression, as on iOS.
 *
 * Chapter labels use normalized [ReaderSection]s so Preface/Summary/Afterword
 * are never shown as fake numbered chapters, and the denominator is the real
 * story-chapter count only.
 */
object ReaderProgressDisplay {

    fun percent(progress: ReaderProgress?): Int? {
        if (progress == null) return null
        return ((progress.totalProgression ?: 0.0).coerceIn(0.0, 1.0) * 100.0).roundToInt()
    }

    fun label(progress: ReaderProgress?, sections: List<ReaderSection>, chapters: String = ""): String {
        val pct = percent(progress)
        val sectionPart = progress?.let { sectionLabel(it, sections, chapters) }
        return when {
            pct != null && sectionPart != null -> "$sectionPart · $pct% of work"
            pct != null -> "$pct% of work"
            sectionPart != null -> sectionPart
            else -> ""
        }
    }

    /** Compact section pill only: P/S/A or chapter/total; absent/other means percent-only. */
    fun pillLabel(progress: ReaderProgress?, sections: List<ReaderSection>, chapters: String = ""): String? {
        val section = sections.getOrNull(progress?.spineIndex ?: return null) ?: return null
        return section.pillLabel(storyTotal(sections, chapters)).takeIf { it.isNotEmpty() }
    }

    private fun storyTotal(sections: List<ReaderSection>, chapters: String): Int {
        val parts = chapters.split('/')
        return if (parts.size == 2) parts[1].trim().toIntOrNull() ?: sections.storyChapterCount
            else sections.storyChapterCount
    }

    fun minutesForPositions(count: Int): Int = (count.coerceAtLeast(0) * 55.0 / 60).roundToInt()

    fun durationLabel(minutes: Int): String {
        val value = minutes.coerceAtLeast(0)
        if (value < 60) return "$value min"
        val hours = value / 60
        val remainder = value % 60
        return if (remainder == 0) "$hours hr" else "$hours hr $remainder min"
    }

    fun sliderValue(page: Int, pageCount: Int): Float =
        if (pageCount > 1) (page.coerceIn(1, pageCount) - 1).toFloat() / (pageCount - 1) else 1f

    fun scrubPage(value: Float, pageCount: Int): Int =
        if (pageCount > 1) (value.coerceIn(0f, 1f) * (pageCount - 1)).roundToInt() + 1 else 1

    fun chapterRemainingPositions(page: Int, pageCount: Int, positionCount: Int): Int =
        if (pageCount <= 0 || positionCount <= 0) 0 else
            ((pageCount - page.coerceIn(1, pageCount)).toDouble() / pageCount * positionCount).roundToInt()

    /**
     * READ-18 (iOS `compactPositionLine` with `.merged`): the line under the merged controls'
     * slider. A chapter's end keeps its page; The End and caught-up say "Last page". While a scrub
     * shows another page the usual page and time line comes back.
     */
    fun mergedLine(
        page: Int,
        pageCount: Int,
        kind: ReaderEndState.Kind,
        chapterRemainingMinutes: Int? = null,
        emphasized: Boolean = false
    ): String {
        val pageText = if (page >= 1 && pageCount >= 1) "Page $page of $pageCount" else "Page …"
        if (!emphasized) {
            return if (kind is ReaderEndState.Kind.Chapter) "$pageText · ${kind.heading}" else "Last page · ${kind.heading}"
        }
        return chapterRemainingMinutes?.let { "$pageText · ${durationLabel(it)} left" } ?: pageText
    }

    fun pageLabel(page: Int, pageCount: Int): String =
        if (page < 1 || pageCount < 1) "Measuring pages" else "Page $page of $pageCount"

    private fun sectionLabel(progress: ReaderProgress, sections: List<ReaderSection>, chapters: String): String? {
        if (sections.isEmpty()) return null
        val idx = progress.spineIndex.coerceIn(0, sections.lastIndex)
        val section = sections[idx]
        val storyTotal = storyTotal(sections, chapters)
        return when (section.kind) {
            ReaderSectionKind.PREFACE -> "Preface"
            ReaderSectionKind.SUMMARY -> "Summary"
            ReaderSectionKind.AFTERWORD -> "Afterword"
            ReaderSectionKind.CHAPTER -> {
                val i = section.storyChapterIndex ?: 1
                val total = maxOf(storyTotal, i)
                "Chapter $i of $total"
            }
            ReaderSectionKind.OTHER -> null
        }
    }
}
