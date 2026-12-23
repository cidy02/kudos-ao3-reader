package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.entity.ReadingSessionEntity
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorIdentities
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle
import java.util.Locale

/**
 * iOS `ReadingSession.snapshot(from:)` and `hasMetadataSnapshot` (T-536): the work's metadata as
 * a sitting saw it, written once per sitting by [ReadingLogService], so Insights can count a
 * fandom or rating as it was when it was read even after AO3 retags the work.
 */
object ReadingSessionSnapshot {
    /** iOS `hasMetadataSnapshot`: recorded, or any snapshot value differs from the default. */
    fun hasMetadataSnapshot(session: ReadingSessionEntity): Boolean = with(session) {
        metadataSnapshotRecorded || fandoms.isNotEmpty() || relationships.isNotEmpty() ||
            characters.isNotEmpty() || freeformTags.isNotEmpty() || rating.isNotEmpty() ||
            warnings.isNotEmpty() || categories.isNotEmpty() || authorAccounts.isNotEmpty() ||
            language.isNotEmpty() || isCompleteAtVisit || ao3SeriesID != null || seriesPosition > 0 ||
            publishedYear != null
    }

    /** iOS `snapshot(from:)`. */
    fun ReadingSessionEntity.withSnapshot(work: SavedWork): ReadingSessionEntity {
        val verified = AO3AuthorIdentities.displayNames(work.authorIdentitiesJSON)
        return copy(
            metadataSnapshotRecorded = true,
            fandoms = work.workFandoms,
            relationships = work.workRelationships,
            characters = work.workCharacters,
            freeformTags = work.workFreeforms,
            rating = work.rating,
            warnings = work.workWarnings,
            categories = work.workCategories,
            authorAccounts = verified.ifEmpty { bylineAccounts(work.author) },
            language = work.language,
            isCompleteAtVisit = work.isComplete,
            ao3SeriesID = work.ao3SeriesID,
            seriesPosition = work.seriesPosition,
            publishedYear = publishedYear(work.datePublished)
        )
    }

    /**
     * iOS `work.author.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }`.
     * Swift's `split` drops empty pieces before trimming, so "A,,B" is two names but "A, ,B"
     * keeps an empty one, as iOS does. `.whitespaces` excludes line breaks.
     */
    internal fun bylineAccounts(author: String): List<String> =
        author.split(',').filter { it.isNotEmpty() }.map { piece ->
            piece.trim { it.isWhitespace() && it != '\n' && it != '\r' }
        }

    /**
     * The year of AO3's published date in UTC (iOS `WorkStat.date(from:)` then the UTC year),
     * or null when the text is not one of AO3's date forms.
     */
    internal fun publishedYear(datePublished: String): Int? {
        val trimmed = datePublished.trim()
        if (trimmed.isEmpty()) return null
        for (formatter in PUBLISHED_FORMATS) {
            runCatching { LocalDate.parse(trimmed, formatter) }.getOrNull()?.let { return it.year }
        }
        return null
    }

    private val PUBLISHED_FORMATS: List<DateTimeFormatter> =
        listOf("uuuu-MM-dd", "dd MMM uuuu", "d MMM uuuu", "d MMMM uuuu").map {
            DateTimeFormatter.ofPattern(it, Locale.US).withResolverStyle(ResolverStyle.STRICT)
        }

    /**
     * iOS `SavedWork.wordUnit == .words`: the recorded unit, else the one the language implies
     * (`wordUnit(forLanguage:)`). Chapters of a work counted in characters are never judged.
     */
    fun countsWords(work: SavedWork): Boolean = when (work.wordUnitRaw) {
        "words" -> true
        "characters" -> false
        else -> !languageCountsCharacters(work.language)
    }

    /** iOS `SavedWork.wordUnit(forLanguage:) == .characters`. */
    internal fun languageCountsCharacters(language: String): Boolean {
        val trimmed = language.trim()
        if (trimmed.isEmpty()) return false
        val lower = trimmed.lowercase(Locale.ROOT)
        val code = lower.replace('_', '-')
            .split('-', ' ', '\t', '\n', '\r')
            .firstOrNull { it.isNotEmpty() } ?: lower
        if (code in CHARACTER_CODES) return true
        return CHARACTER_INDICATORS.any { lower.contains(it) }
    }

    private val CHARACTER_CODES = setOf(
        "zh", "zho", "chi", "cmn", "yue", "hak", "nan", "wuu", "ja", "jpn", "th", "tha"
    )
    private val CHARACTER_INDICATORS = listOf(
        "中文", "chinese", "mandarin", "cantonese", "hokkien", "hakka",
        "日本語", "japanese", "ไทย", "thai"
    )
}
