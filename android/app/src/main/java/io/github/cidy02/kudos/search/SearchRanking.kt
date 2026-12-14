package io.github.cidy02.kudos.search

import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.search.AO3ResultSummary
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.network.ao3.search.KudosStringStore
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanker
import io.github.cidy02.kudos.network.ao3.search.LoadedWorksRanking
import io.github.cidy02.kudos.works.CanonicalWork
import java.time.LocalDate
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal data class RankedSearchRow(val work: CanonicalWork, val signal: String?)

/** Reorders the works already on screen. A new page is just a new list passed in. */
internal fun rankSearchWorks(
    works: List<CanonicalWork>,
    settings: LoadedWorksRanking,
    previousKudos: Map<Long, Int> = emptyMap(),
    now: LocalDate = LocalDate.now()
): List<RankedSearchRow> {
    val ranked = LoadedWorksRanker.rank(works.map { it.remote }, settings, previousKudos, now)
    val byId = LinkedHashMap<Long, CanonicalWork>()
    for (work in works) byId.putIfAbsent(work.remote.id, work)
    return ranked.map { entry ->
        val signal = if (settings.isActive && settings.showsSignal) entry.signal else null
        RankedSearchRow(byId.getValue(entry.work.id), signal)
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
