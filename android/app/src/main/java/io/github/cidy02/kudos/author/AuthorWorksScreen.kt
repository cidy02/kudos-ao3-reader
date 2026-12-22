package io.github.cidy02.kudos.author

import io.github.cidy02.kudos.ui.subject.SubjectSkeletonList
import androidx.compose.material3.IconButton
import androidx.compose.material3.Icon
import androidx.compose.material.icons.outlined.Checklist
import androidx.compose.material.icons.Icons
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import io.github.cidy02.kudos.ui.components.navigationEntryState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.cidy02.kudos.browse.BrowseLocalIndicator
import io.github.cidy02.kudos.browse.BrowseLocalIndicators
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorWorksRepository
import io.github.cidy02.kudos.network.ao3.search.AO3SearchPage
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.ui.components.LocalWorkRowEnvironment
import io.github.cidy02.kudos.ui.components.SensitiveWorkRow
import io.github.cidy02.kudos.ui.components.withoutHiddenRemote
import io.github.cidy02.kudos.ui.components.EmptyStateCard
import io.github.cidy02.kudos.ui.components.ErrorStateCard
import io.github.cidy02.kudos.ui.components.KudosScreenHeader
import io.github.cidy02.kudos.ui.components.KudosSectionHeader
import io.github.cidy02.kudos.ui.components.MetadataChipRow
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.WorkImporter
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.ui.components.rememberRemoteWorkSelection
import io.github.cidy02.kudos.ui.components.SelectableRemoteWorkRow
import kotlinx.coroutines.launch
import io.github.cidy02.kudos.network.ao3.displayMessage

/**
 * Simple MD3 author works list: AO3 search by creator + [AO3WorkCard] results.
 */
@Composable
fun AuthorWorksScreen(
    authorName: String,
    workRepository: WorkRepository,
    onOpenWork: (AO3WorkSummary) -> Unit,
    workImporter: WorkImporter? = null,
    readingQueueRepository: ReadingQueueRepository? = null,
    repository: AO3AuthorWorksRepository = remember { AO3AuthorWorksRepository() },
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository? = null,
    privacyGate: io.github.cidy02.kudos.app.PrivacyGate? = null
) {
    var state by navigationEntryState<AuthorWorksState>("author:$authorName:state") { AuthorWorksState.Loading }
    // Guards a fast Previous/Next double-tap from letting the first (older) page's
    // response land after the second (newer) one and overwrite it.
    var loadGeneration by navigationEntryState("author:$authorName:loadGeneration") { 0 }
    val scope = rememberCoroutineScope()
    // The badge on a result you already have is drawn from the Library: only from a work Hide
    // Mature leaves uncovered, in Blur as in Hide (audit A38; iOS `worksExposingMetadata`, T-630).
    val allSavedWorks by workRepository.observeSavedWorks().collectAsState(initial = emptyList())
    val libraryMetadata = io.github.cidy02.kudos.library.rememberLibraryMetadata(allSavedWorks, settingsRepository, privacyGate)
    val savedByUrl = remember(libraryMetadata) { BrowseLocalIndicators.index(libraryMetadata.works) }
    val selection = rememberRemoteWorkSelection()

    fun load(page: Int = 1) {
        state = AuthorWorksState.Loading
        val generation = ++loadGeneration
        scope.launch {
            val result = when (val result = repository.worksForAuthor(authorName, page)) {
                is AO3Result.Success -> AuthorWorksState.Loaded(result.value)
                is AO3Result.Failure -> AuthorWorksState.Error(result.error.displayMessage(), page)
            }
            if (generation == loadGeneration) state = result
        }
    }

    LaunchedEffect(authorName) { if (state == AuthorWorksState.Loading) load() }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .padding(horizontal = 20.dp, vertical = 16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        KudosScreenHeader(
            title = authorName,
            subtitle = "Works by this author on AO3.",
            trailing = if (workImporter == null) null else {
                {
                    IconButton(
                        onClick = { if (selection.isSelecting) selection.exit() else selection.enter() }
                    ) {
                        Icon(
                            imageVector = Icons.Outlined.Checklist,
                            contentDescription = if (selection.isSelecting) "Exit selection" else "Select works"
                        )
                    }
                }
            }
        )

        when (val current = state) {
            AuthorWorksState.Loading -> SubjectSkeletonList("Loading author works", count = 4)
            is AuthorWorksState.Error -> ErrorStateCard(
                title = "Author works failed",
                message = current.message,
                primaryActionLabel = "Retry",
                onPrimaryAction = { load(current.page) }
            )
            is AuthorWorksState.Loaded -> {
                val listed = current.page.works.withoutHiddenRemote(LocalWorkRowEnvironment.current, selection.isSelecting)
                if (current.page.works.isEmpty()) {
                    EmptyStateCard(
                        title = "No works found",
                        message = "AO3 returned no works for this author."
                    )
                } else {
                    LazyColumn(
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                        // weight(fill = false) so the selection bar below keeps its
                        // space when selecting, without stretching the list otherwise.
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f, fill = false)
                    ) {
                        item {
                            KudosSectionHeader(
                                title = "Works",
                                subtitle = "Page ${current.page.currentPage} of ${current.page.totalPages}"
                            )
                        }
                        items(listed, key = { it.id }) { work ->
                            if (selection.isSelecting) {
                                SelectableRemoteWorkRow(
                                    work = work,
                                    selected = selection.isSelected(work.id),
                                    onToggle = { selection.toggle(work.id) }
                                )
                                return@items
                            }
                            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                LocalIndicatorRow(
                                    BrowseLocalIndicators.forWork(
                                        work, savedByUrl, libraryMetadata.privacy, libraryMetadata.reveal
                                    )
                                )
                                SensitiveWorkRow(work = work, onOpenWork = onOpenWork)
                            }
                        }
                        item {
                            PaginationRow(page = current.page, onPage = { load(it) })
                        }
                    }

                    if (workImporter != null) {
                        io.github.cidy02.kudos.ui.components.RemoteWorkSelectionActions(
                            selection, current.page.works, workImporter, readingQueueRepository)
                    }

                }
            }
        }
    }


}

@Composable
private fun LocalIndicatorRow(indicator: BrowseLocalIndicator) {
    if (!indicator.any) return
    val labels = buildList {
        // isSaved ("kept permanently") is a finer distinction than hasEpub ("file is
        // present") that belongs on Work Detail's own toggle, not a scan-list chip —
        // showing both here read as a stale duplicate "Downloaded" after the isSaved
        // wording rename (both used to say different things: "Saved" vs "Downloaded").
        if (indicator.isDownloaded) add("Downloaded")
        if (indicator.isFavorite) add("Favorite")
        if (indicator.isFinished) add("Finished")
    }
    MetadataChipRow(labels = labels, prominent = true)
}

@Composable
private fun PaginationRow(page: AO3SearchPage, onPage: (Int) -> Unit) {
    if (io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale()) { io.github.cidy02.kudos.ui.components.LargeTextPager(page.currentPage, page.totalPages, onPage); return }
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        OutlinedButton(enabled = page.currentPage > 1, onClick = { onPage(page.currentPage - 1) }) {
            Text("Previous")
        }
        Text(
            text = "Page ${page.currentPage} of ${page.totalPages}",
            style = MaterialTheme.typography.labelLarge,
            modifier = Modifier.padding(top = 12.dp)
        )
        OutlinedButton(
            enabled = page.currentPage < page.totalPages,
            onClick = { onPage(page.currentPage + 1) }
        ) {
            Text("Next")
        }
    }
}

private sealed interface AuthorWorksState {
    data object Loading : AuthorWorksState
    data class Loaded(val page: AO3SearchPage) : AuthorWorksState
    data class Error(val message: String, val page: Int) : AuthorWorksState
}
