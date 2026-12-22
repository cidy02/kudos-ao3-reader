package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.ui.subject.SubjectSkeletonList
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material3.Text
import io.github.cidy02.kudos.ui.components.navigationEntryState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.data.local.dao.ReadingLogDao
import io.github.cidy02.kudos.data.local.entity.FandomReadWatermarkEntity
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseUrls
import io.github.cidy02.kudos.network.ao3.browse.AO3Fandom
import io.github.cidy02.kudos.network.ao3.browse.AO3MediaCategory
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.components.KudosRefreshBox
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.works.WorkRepository
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

internal data class BrowseDerived(
    val stats: Map<String, CategoryStats> = emptyMap(),
    val jumpBackIn: List<JumpBackIn.Pick> = emptyList(),
    /** The library works it was derived from, by id. */
    val fromWorkIds: Set<String> = emptySet()
) {
    /**
     * What may be drawn while [current] is the Library Browse may read now. A pass made from a
     * work that is covered now (a relock, Hide Mature turned on) waits for the next pass: until
     * then no figure or fandom from the Library is drawn, as iOS withholds them on the first
     * frame after a relock (`CategoryStats.withoutLibraryMetadata`, T-630). AO3's own counts stay.
     */
    fun drawable(current: io.github.cidy02.kudos.library.LibraryMetadataWorks): BrowseDerived =
        if (current.exposedIds.containsAll(fromWorkIds)) this
        else copy(
            stats = stats.mapValues { (_, value) -> value.copy(savedCount = 0, recentFandoms = emptyList()) },
            jumpBackIn = emptyList()
        )
}

@Composable
fun BrowseScreen(
    onOpenCategory: (AO3MediaCategory) -> Unit,
    onOpenWebFallback: (String) -> Unit,
    onOpenFandom: (String) -> Unit = {},
    workRepository: WorkRepository? = null,
    readingLogDao: ReadingLogDao? = null,
    repository: AO3BrowseRepository = remember { AO3BrowseRepository() },
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository? = null,
    privacyGate: io.github.cidy02.kudos.app.PrivacyGate? = null
) {
    var state by navigationEntryState<BrowseCategoriesState>("browse:state") { BrowseCategoriesState.Loading }
    var fandomLists by navigationEntryState<Map<String, List<AO3Fandom>>>("browse:fandomLists") { emptyMap() }
    val scope = rememberCoroutineScope()
    val catalogLoader = remember(repository) { BrowseCatalogLoader(repository) }
    val listState = rememberLazyListState()
    val libraryFlow = remember(workRepository) {
        workRepository?.observeLibraryWorks() ?: flowOf(emptyList())
    }
    val allLibrary by libraryFlow.collectAsState(initial = emptyList())
    // Browse reads the Library to mark fandoms: only works Hide Mature leaves uncovered, in Blur
    // as in Hide (iOS `MediaBrowserView.library`, T-630; audit A38 dropped Hide only).
    val libraryMetadata = io.github.cidy02.kudos.library.rememberLibraryMetadata(allLibrary, settingsRepository, privacyGate)
    val library = libraryMetadata.works
    // Read as state below. The flow is started once, and a plain value captured then was the
    // Library as it stood on the first frame, empty: no category ever counted a download or
    // marked a fandom read, and Jump Back In knew only visits.
    val currentLibrary by rememberUpdatedState(library)
    val watermarkFlow = remember(readingLogDao) {
        readingLogDao?.observeWatermarks() ?: flowOf(emptyList())
    }
    val watermarks by watermarkFlow.collectAsState(initial = emptyList())
    val categories = (state as? BrowseCategoriesState.Loaded)?.categories.orEmpty()
    // `produceState` restarted on every fandom-list arrival and cancelled the
    // assignment, so the screen stayed on the first featured-only result.
    // `collect` finishes each pass; snapshotFlow keeps only the newest inputs.
    var derived by remember { mutableStateOf(BrowseDerived()) }
    LaunchedEffect(Unit) {
        snapshotFlow {
            BrowseInputs(
                categories = (state as? BrowseCategoriesState.Loaded)?.categories.orEmpty(),
                lists = fandomLists,
                library = currentLibrary,
                watermarks = watermarks
            )
        }.collect { tick ->
            if (tick.categories.isEmpty()) {
                derived = BrowseDerived()
                return@collect
            }
            val snapshots = tick.library.map { it.toBrowseSnapshot() }
            val visits = tick.watermarks.map { JumpBackIn.Visit(it.fandomName, it.lastVisitedAt) }
            val fromIds = tick.library.mapTo(HashSet()) { it.id }
            derived = withContext(Dispatchers.Default) {
                val inputs = tick.categories.map { category ->
                    val list = tick.lists[category.name]
                    CategoryStatsInput(
                        id = category.name,
                        fandoms = list ?: category.featuredFandoms.map { AO3Fandom(name = it) },
                        hasFullList = list != null
                    )
                }
                BrowseDerived(
                    stats = CategoryStatsCalculator.computeStats(inputs, snapshots),
                    jumpBackIn = CategoryStatsCalculator.rankJumpBackIn(inputs, snapshots, visits),
                    fromWorkIds = fromIds
                )
            }
        }
    }

    val shown = remember(derived, libraryMetadata) { derived.drawable(libraryMetadata) }

    suspend fun loadNow() {
        if (state !is BrowseCategoriesState.Loaded) {
            state = BrowseCategoriesState.Loading
            fandomLists = emptyMap()
        }
        when (val result = repository.categories()) {
            is AO3Result.Success -> {
                state = BrowseCategoriesState.Loaded(result.value)
                catalogLoader.loadMissing(result.value) { name, list ->
                    fandomLists = fandomLists + (name to list)
                }
            }
            is AO3Result.Failure -> {
                state = BrowseCategoriesState.Error(result.error.displayMessage())
            }
        }
    }

    /**
     * Pull to refresh (iOS `MediaBrowserView` `.refreshable`): lifts a maintenance hold for one
     * probe, reads the media index again and asks AO3 again for the categories on screen past the
     * catalog's week. Loading by itself never did either, so a pull showed the same cached lists.
     * A failed read keeps the categories on screen (rule 10: never blank data while reloading).
     */
    suspend fun refreshNow() {
        val onScreen = (state as? BrowseCategoriesState.Loaded)?.categories.orEmpty()
        val error = catalogLoader.refreshRoot(
            categoriesOnScreen = onScreen,
            visibleNames = {
                listState.layoutInfo.visibleItemsInfo.mapNotNullTo(mutableSetOf()) { it.key as? String }
            },
            listedNames = { fandomLists.keys },
            onCategories = { state = BrowseCategoriesState.Loaded(it) },
            onLoaded = { name, list -> fandomLists = fandomLists + (name to list) }
        )
        if (error != null) state = BrowseCategoriesState.Error(error.displayMessage())
    }

    fun load() { scope.launch { loadNow() } }

    fun openFandom(name: String) {
        // The visit write lives in the caller's scope. This screen's scope is
        // cancelled as soon as navigation leaves Browse, which dropped the insert
        // and, when it raced the caller's write, inserted a second watermark row.
        onOpenFandom(name)
    }

    LaunchedEffect(Unit) { if (state == BrowseCategoriesState.Loading) loadNow() }

    KudosRefreshBox(onRefresh = { refreshNow() }, modifier = Modifier.fillMaxSize()) {
        Column(modifier = Modifier.fillMaxSize()) {
            when (val current = state) {
                BrowseCategoriesState.Loading -> SubjectSkeletonList(
                    "Loading AO3 media categories", count = 11,
                    shape = io.github.cidy02.kudos.ui.subject.SubjectSkeletonShape.Category
                )
                is BrowseCategoriesState.Error -> Column(
                    modifier = Modifier.padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(18.dp)
                ) {
                    JumpBackInSection(shown.jumpBackIn, categories, ::openFandom)
                    BrowseErrorBlock(
                        message = current.message,
                        onRetry = ::load,
                        onWebFallback = { onOpenWebFallback(AO3BrowseUrls.mediaIndexUrl()) },
                        title = "Couldn't load fandoms",
                        retryLabel = "Try Again"
                    )
                }
                is BrowseCategoriesState.Loaded -> {
                    if (current.categories.isEmpty()) {
                        EmptyStateCard(
                            title = "No fandom categories",
                            message = "AO3 did not return any fandom categories."
                        )
                    } else {
                        LazyColumn(
                            state = listState,
                            modifier = Modifier.fillMaxWidth(),
                            contentPadding = PaddingValues(bottom = 24.dp)
                        ) {
                            // Always reserve the slot. Adding it only once picks
                            // exist meant a list built while ranking was still
                            // empty never gained the carousel. Spacing lives on
                            // the children so an empty slot adds no gap.
                            item(key = "jump-back-in") {
                                JumpBackInSlot(shown.jumpBackIn, current.categories, ::openFandom)
                            }
                            items(current.categories, key = { it.name }) { category ->
                                CategoryPanel(
                                    category = category,
                                    stats = shown.stats[category.name] ?: CategoryStats(),
                                    onOpen = { onOpenCategory(category) },
                                    onOpenFandom = ::openFandom,
                                    modifier = Modifier.padding(bottom = 12.dp)
                                )
                            }
                            item(key = "open-website") {
                                OpenAo3WebsiteRow {
                                    onOpenWebFallback(AO3BrowseUrls.mediaIndexUrl())
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private data class BrowseInputs(
    val categories: List<AO3MediaCategory>,
    val lists: Map<String, List<AO3Fandom>>,
    val library: List<SavedWork>,
    val watermarks: List<FandomReadWatermarkEntity>
)

private sealed interface BrowseCategoriesState {
    data object Loading : BrowseCategoriesState
    data class Loaded(val categories: List<AO3MediaCategory>) : BrowseCategoriesState
    data class Error(val message: String) : BrowseCategoriesState
}
