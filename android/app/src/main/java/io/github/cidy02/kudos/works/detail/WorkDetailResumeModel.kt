package io.github.cidy02.kudos.works.detail

import io.github.cidy02.kudos.ui.components.ChapterBarGeometry
import io.github.cidy02.kudos.ui.components.ChapterBarLayout
import io.github.cidy02.kudos.ui.components.ChapterBarModel
import io.github.cidy02.kudos.works.ChapterLengths
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Pure resume-card state matching iOS `ResumeCardModel` (`HomeResumeHero.swift`)
 * for Work Detail's short reading card.
 */
data class ResumeCardModel(
    val title: String,
    val fandoms: List<String>,
    val chapters: String,
    val rawProgress: Double?,
    val rawChapterProgress: Double?,
    val chapterName: String?,
    val newChapterCount: Int,
    val lastReadLabel: String? = null,
    val chapterPositions: List<Int>? = null,
    val isFinished: Boolean = false
) {
    val progress: Double? = rawProgress?.coerceIn(0.0, 1.0)
    val chapterProgress: Double? = rawChapterProgress?.coerceIn(0.0, 1.0)
    val clampedNewChapterCount: Int = maxOf(0, newChapterCount)

    val workPercent: Int get() = ((progress ?: 0.0) * 100.0).roundToInt()
    val chapterPercent: Int get() = ((chapterProgress ?: 0.0) * 100.0).roundToInt()

    /** Nil when nothing has been read; omits the chapter half when progression is absent. */
    val detailProgressLine: String?
        get() {
            if (progress == null) return null
            val work = "$workPercent% of the work"
            return if (chapterProgress == null) work else "$chapterPercent% of the chapter · $work"
        }

    fun detailPrimaryTitle(fallback: String): String =
        when {
            progress == null -> fallback
            isOneChapter -> "Resume"
            else -> "Resume Chapter $chapterNumber"
        }

    val postedChapters: Int get() = ChapterBarModel.postedChapterCount(chapters)
    val totalChapters: Int? get() = ChapterBarModel.totalChapterCount(chapters)?.takeIf { it >= postedChapters }
    val isOneChapter: Boolean get() = postedChapters == 1 && totalChapters == 1
    val postedShortLabel: String
        get() = if (postedChapters > 0) {
            "$postedChapters of ${ChapterBarModel.totalChapterCount(chapters)?.toString() ?: "?"}"
        } else {
            chapters
        }

    val chapterNumber: Int
        get() {
            chapterName?.let { name ->
                CHAPTER_NUMBER_REGEX.find(name)?.groupValues?.getOrNull(1)?.toIntOrNull()?.let {
                    return if (postedChapters > 0) it.coerceAtMost(postedChapters) else it
                }
            }
            return ChapterBarGeometry.readingChapter(
                posted = postedChapters,
                progress = progress ?: 0.0,
                weights = chapterPositions?.map(Int::toDouble)
            )
        }

    val displayedChapterName: String
        get() {
            if (chapterName != null) return chapterName
            if (progress == null || progress == 0.0) {
                return if (lastReadLabel == null) "Not started" else "Last opened"
            }
            return "Chapter $chapterNumber"
        }

    /** Version E's compact reading-card title: `Ch 7, The Salt Road`. */
    val detailChapterName: String
        get() {
            if (progress == null) return displayedChapterName
            val raw = chapterName
            if (isOneChapter && (raw == null || CHAPTER_PREFIX_REGEX.replaceFirst(raw, "").isBlank())) {
                return "One chapter"
            }
            if (raw == null) return "Ch $chapterNumber"
            if (raw.lowercase(Locale.US) in SPECIAL_CHAPTER_TITLES) return raw
            val name = CHAPTER_PREFIX_REGEX.replaceFirst(raw, "")
            return if (name.isEmpty()) "Ch $chapterNumber" else "Ch $chapterNumber, $name"
        }

    val updateChapterValue: String
        get() = if (clampedNewChapterCount == 1) "1 new chapter" else "$clampedNewChapterCount new chapters"

    fun chapterBarLayout(lengths: ChapterLengths?): ChapterBarLayout = ChapterBarModel.layout(
        chapters = chapters,
        progress = progress,
        isFinished = isFinished,
        weights = lengths?.positions,
        heights = lengths?.words,
        newChapterCount = 0
    )

    val chapterBarsLabel: String?
        get() {
            val posted = ChapterBarModel.postedChapterCount(chapters)
            val total = ChapterBarModel.totalChapterCount(chapters)
            val planned = maxOf(total ?: posted, posted)
            if (planned <= 128) return null
            val read = progress?.let { "${(it * 100.0).roundToInt()} percent read, " }.orEmpty()
            return buildString {
                append(read)
                if (total != null) {
                    append("$posted of $planned chapters posted")
                    val unposted = (planned - posted).coerceAtLeast(0)
                    if (unposted > 0) append(", $unposted not posted yet")
                } else {
                    append("$posted chapters posted, total not set by the author")
                }
                if (clampedNewChapterCount > 0) append(", $clampedNewChapterCount new")
            }
        }

    companion object {
        private val CHAPTER_NUMBER_REGEX = Regex("""(?i)\bch(?:apter)?\s*(\d+)""")
        private val CHAPTER_PREFIX_REGEX = Regex("""(?i)^ch(?:apter)?\s*\d+\s*[:.,\-]?\s*""")
        private val SPECIAL_CHAPTER_TITLES = setOf("preface", "summary", "afterword")
    }
}
