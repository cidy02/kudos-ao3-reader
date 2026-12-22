package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.network.ao3.browse.AO3Fandom
import io.github.cidy02.kudos.network.ao3.browse.AO3MediaCategory
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.sync.withPermit

/**
 * The Browse root's fandom lists for the category cards, and its pull to refresh.
 * Port of iOS `FandomCatalog.loadMissing` / `refresh` and `MediaBrowserView.refresh()`.
 *
 * - [loadMissing] serves each category from the fandom catalog while it is fresh (7 days)
 *   and asks AO3 only for the missing or stale ones.
 * - [refreshRoot] is the reader's pull: it lifts a maintenance hold for one probe, reads the
 *   media index again, then asks AO3 again for the categories on screen whatever their age.
 *   A failure never blanks what is already on screen.
 *
 * A category already being read is never asked for twice at once, and at most [width]
 * category pages are read at the same time by this loader, across every pass: a pull while the
 * first open's [loadMissing] is still reading shares the same permits (FIND-4 review P3-1).
 */
internal class BrowseCatalogLoader(
    private val repository: AO3BrowseRepository,
    private val width: Int = 2
) {
    private val inFlight = mutableSetOf<String>()

    /** One gate for the loader, not per pass. */
    private val gate = Semaphore(permits = width)

    /** Missing or stale categories only (iOS `loadMissing(for:)`). */
    suspend fun loadMissing(
        categories: List<AO3MediaCategory>,
        onLoaded: (String, List<AO3Fandom>) -> Unit
    ) = fetch(categories, bypassCache = false, onLoaded = onLoaded)

    /**
     * Every given category, past the catalog's freshness (iOS `refresh(_:)`). A category whose
     * read fails keeps the list it had: [onLoaded] is called only for answers.
     */
    suspend fun refresh(
        categories: List<AO3MediaCategory>,
        onLoaded: (String, List<AO3Fandom>) -> Unit
    ) = fetch(categories, bypassCache = true, onLoaded = onLoaded)

    /**
     * Pull to refresh on the Browse root (iOS `.refreshable { invalidateCachedResponses(); refresh() }`).
     *
     * Returns the error to show only when nothing is on screen to keep; with categories on screen
     * a failed read leaves them as they are and returns null, as iOS does.
     *
     * [visibleNames] are the categories the reader can see now: those are refreshed, or the first
     * four when none is (iOS `visible.isEmpty ? loaded.prefix(4) : visible`). [listedNames] are the
     * categories that already have a list in memory; any other category that was not just
     * refreshed is then loaded as on first open (no request while its cached list is fresh), so a
     * card whose first read failed does not stay without counts.
     */
    suspend fun refreshRoot(
        categoriesOnScreen: List<AO3MediaCategory>,
        visibleNames: () -> Set<String>,
        listedNames: () -> Set<String>,
        onCategories: (List<AO3MediaCategory>) -> Unit,
        onLoaded: (String, List<AO3Fandom>) -> Unit
    ): AO3Error? {
        repository.invalidateCachedResponses()
        val loaded = when (val result = repository.categories()) {
            is AO3Result.Failure -> return if (categoriesOnScreen.isEmpty()) result.error else null
            is AO3Result.Success -> result.value
        }
        onCategories(loaded)
        val targets = categoriesToRefresh(loaded, visibleNames())
        refresh(targets, onLoaded)
        val listed = listedNames()
        val targetNames = targets.mapTo(mutableSetOf()) { it.name }
        loadMissing(loaded.filter { it.name !in listed && it.name !in targetNames }, onLoaded)
        return null
    }

    private suspend fun fetch(
        categories: List<AO3MediaCategory>,
        bypassCache: Boolean,
        onLoaded: (String, List<AO3Fandom>) -> Unit
    ) {
        val pending = synchronized(inFlight) {
            categories
                .distinctBy { it.name }
                .filter { it.fandomsPath.isNotBlank() && it.name !in inFlight }
                .onEach { inFlight += it.name }
        }
        if (pending.isEmpty()) return
        // The names this pass still holds. Freed as each read ends, so the clean-up below never
        // frees a name that a later pass has claimed since.
        val held = pending.mapTo(mutableSetOf()) { it.name }
        val emitLock = Mutex()
        try {
            coroutineScope {
                pending.map { category ->
                    async {
                        try {
                            gate.withPermit {
                                when (val result = repository.fandoms(category, bypassCache = bypassCache)) {
                                    is AO3Result.Success -> emitLock.withLock { onLoaded(category.name, result.value) }
                                    is AO3Result.Failure -> Unit
                                }
                            }
                        } finally {
                            synchronized(inFlight) {
                                inFlight -= category.name
                                held -= category.name
                            }
                        }
                    }
                }.awaitAll()
            }
        } finally {
            // A cancelled pass (Browse left) frees every name it claimed, started or not.
            synchronized(inFlight) {
                inFlight -= held
                held.clear()
            }
        }
    }

    companion object {
        /** iOS refreshes the visible categories, or the first four when none is visible. */
        const val FALLBACK_REFRESH_COUNT = 4

        fun categoriesToRefresh(
            loaded: List<AO3MediaCategory>,
            visibleNames: Set<String>
        ): List<AO3MediaCategory> {
            val visible = loaded.filter { it.name in visibleNames }
            return visible.ifEmpty { loaded.take(FALLBACK_REFRESH_COUNT) }
        }
    }
}
