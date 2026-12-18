package io.github.cidy02.kudos.search

import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.search.AO3ResultSummary
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.search.KudosStringStore
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRank
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanker
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanking
import io.github.cidy02.kudos.works.CanonicalWork
import java.text.NumberFormat
import java.time.LocalDate
import java.util.Locale
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal data class RankedSearchRow(val work: CanonicalWork, val signal: String?)

/** The ranked rows and the grey line above them ("Ranked 12 loaded works by …"). */
internal data class RankedSearchResults(val rows: List<RankedSearchRow>, val caption: String?)

/** Reorders the works already on screen. A new page is just a new list passed in. */
internal fun rankSearchWorks(
    works: List<CanonicalWork>,
    settings: LoadedWorksRanking,
    previousKudos: Map<Long, Int> = emptyMap(),
    now: LocalDate = LocalDate.now()
): List<RankedSearchRow> = rankSearchResults(works, settings, previousKudos, now).rows

/**
 * [rankSearchWorks] plus the caption iOS shows above ranked results: how many works the
 * rank placed, and for Momentum how many of the loaded works were seen before.
 */
internal fun rankSearchResults(
    works: List<CanonicalWork>,
    settings: LoadedWorksRanking,
    previousKudos: Map<Long, Int> = emptyMap(),
    now: LocalDate = LocalDate.now()
): RankedSearchResults {
    val remote = works.map { it.remote }
    val ranked = LoadedWorksRanker.rank(remote, settings, previousKudos, now)
    val byId = LinkedHashMap<Long, CanonicalWork>()
    for (work in works) byId.putIfAbsent(work.remote.id, work)
    val rows = ranked.map { entry ->
        val signal = if (settings.isActive && settings.showsSignal) entry.signal else null
        RankedSearchRow(byId.getValue(entry.work.id), signal)
    }
    val caption = if (settings.isActive) {
        RankedWorksCaptionCopy.line(
            loaded = ranked.count { !it.isSetAside && it.score != null },
            rank = settings.rank,
            seenBeforeLine = LoadedWorksRanker.seenBeforeLine(remote, settings, previousKudos, now)
        )
    } else {
        null
    }
    return RankedSearchResults(rows, caption)
}

/**
 * iOS `ReaderResponseCopy.rankedWorksLine` (WorkSignal.swift). null while AO3's own order
 * is on or nothing was ranked. Momentum appends "N of 40 seen before".
 */
internal object RankedWorksCaptionCopy {
    fun line(loaded: Int, rank: LoadedWorksRank, seenBeforeLine: String?): String? {
        if (rank == LoadedWorksRank.AO3_ORDER || loaded <= 0) return null
        val noun = if (loaded == 1) "work" else "works"
        val by = when (rank) {
            LoadedWorksRank.AO3_ORDER -> return null
            LoadedWorksRank.KUDOS_PER_HIT_ADJUSTED -> "by kudos per hit against similar works"
            LoadedWorksRank.SAVES_PER_KUDOS -> "by saves per kudos"
            LoadedWorksRank.COMMENTS_PER_KUDOS -> "by comments per kudos"
            LoadedWorksRank.MOMENTUM -> "by kudos growth since you last saw them"
            LoadedWorksRank.KUDOS_PER_THOUSAND_WORDS -> "by kudos per 1,000 words"
        }
        var line = "Ranked ${NumberFormat.getIntegerInstance(Locale.US).format(loaded)} loaded $noun $by"
        if (!seenBeforeLine.isNullOrEmpty()) line += ". $seenBeforeLine"
        return line
    }
}

internal class SharedPreferencesKudosStringStore(
    private val preferences: SharedPreferences
) : KudosStringStore {
    override fun get(key: String): String? = preferences.getString(key, null)

    override fun set(key: String, value: String?) {
        val editor = preferences.edit()
        if (value == null) editor.remove(key) else editor.putString(key, value)
        editor.apply()
    }
}

/** The first five pages the reader has already reached through the normal pager. */
internal class RankTopSearchPages {
    private val pages = mutableMapOf<Int, AO3SearchPage>()
    var rankedWorks by mutableStateOf<List<AO3WorkSummary>?>(null)
        private set
    var status by mutableStateOf<String?>(null)
        private set
    var isRunning by mutableStateOf(false)
        private set
    private var generation = 0

    fun record(page: AO3SearchPage) {
        leaveRanking()
        if (pages.values.any { it.summary?.total != page.summary?.total || it.totalPages != page.totalPages }) {
            pages.clear()
        }
        if (page.currentPage in 1..pageCount(page) && page.works.isNotEmpty()) pages[page.currentPage] = page
    }

    fun leaveRanking() {
        generation++
        rankedWorks = null
        status = null
        isRunning = false
    }

    suspend fun rank(page: AO3SearchPage) {
        if (isRunning || page.totalPages < 2) return
        val firstPages = 1..pageCount(page)
        val loaded = firstPages.mapNotNull(pages::get)
        if (loaded.size < firstPages.last) {
            status = "Open pages 1–${firstPages.last} to rank the top 100."
            return
        }
        val request = ++generation
        isRunning = true
        status = "Ranking the top 100…"
        try {
            val works = withContext(Dispatchers.Default) {
                loaded.flatMap { it.works }.distinctBy { it.id }.take(100)
            }
            if (request == generation) rankedWorks = works
        } finally {
            if (request == generation) {
                isRunning = false
                status = null
            }
        }
    }

    private fun pageCount(page: AO3SearchPage): Int =
        minOf(page.totalPages, 100 / AO3ResultSummary.WORKS_PER_PAGE)
}
