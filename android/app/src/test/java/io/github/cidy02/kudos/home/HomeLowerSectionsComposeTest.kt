package io.github.cidy02.kudos.home

import android.app.Application
import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.ReadingQueue
import io.github.cidy02.kudos.core.model.ReadingQueueKind
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.core.model.WorkCollection
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.LibraryDisplayItem
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.library.LibrarySnapshot
import io.github.cidy02.kudos.library.LibraryWorkListItem
import io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary
import io.github.cidy02.kudos.ui.subject.SubjectWorkCoverCard
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w390dp-h1500dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class HomeLowerSectionsComposeTest {
    @get:Rule val compose = createComposeRule()

    @Test
    fun belowReadingUsesPhoneOrderAndKeepsPinnedCollectionOrder() {
        val shelves = HomeCollections.shelves(
            listOf(
                WorkCollection("b", "Second pin", showsOnHome = true, sortOrder = 2),
                WorkCollection("other", "Unpinned", sortOrder = 0),
                WorkCollection("deleted", "Deleted pin", showsOnHome = true, isDeleted = true),
                WorkCollection("a", "First pin", showsOnHome = true, sortOrder = 1)
            ),
            emptyList()
        )
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                LazyColumn {
                    item { HomeReadingHeader("Also Reading") }
                    homeBelowReading(
                        collections = shelves,
                        subscriptions = { LowerHomeFollowing(HomeUiState()) },
                        newChapters = { HomeNewChaptersSection(emptyList(), {}) {} },
                        queues = { LowerHomeQueues(HomeQueuePreview()) },
                        pinnedShelf = { HomePinnedShelf(it, {}, ::LowerHomeCover) }
                    )
                }
            }
        }

        val headings = listOf("Also Reading", "Subscriptions", "New Chapters", "Queues", "First pin", "Second pin")
        val tops = headings.map { text(it).fetchSemanticsNode().boundsInRoot.top }
        assertTrue(tops.zipWithNext().all { (above, below) -> above < below })
        text("Unpinned").assertDoesNotExist()
        text("Deleted pin").assertDoesNotExist()
        compose.onAllNodesWithContentDescription("Pinned to Home").assertCountEquals(2)
    }

    @Test
    fun followingShowsFourRowsAndRoutesBothOverflowControlsAndTheRemoteRow() {
        val remote = (1L..16L).map(::lowerHomeFollowingWork)
        val state = mutableStateOf(HomeUiState(subscriptions = remote, subscriptionsExactCount = remote.size, isSignedIn = true))
        val opened = mutableListOf<Long>()
        var following = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                LowerHomeFollowing(state.value, onOpen = { opened += it.id }, onFollowing = { following++ })
            }
        }

        headerCount("Subscriptions", "16").assertExists()
        remote.take(4).forEach { text(it.title).assertExists() }
        remote.drop(4).forEach { text(it.title).assertDoesNotExist() }
        text("Following 1", unmerged = false).performClick()
        compose.onNodeWithContentDescription("See All Subscriptions").performClick()
        text("12 more", unmerged = false).performClick()
        compose.runOnIdle {
            assertEquals(listOf(1L), opened)
            assertEquals(2, following)
            state.value = state.value.copy(subscriptions = remote.take(4), subscriptionsExactCount = 4)
        }
        headerCount("Subscriptions", "4").assertExists()
        compose.onNodeWithContentDescription("See All Subscriptions").assertDoesNotExist()
        text("12 more").assertDoesNotExist()
        compose.runOnIdle { state.value = state.value.copy(subscriptions = remote.take(5), subscriptionsExactCount = 5) }
        text("1 more").assertExists()
        compose.runOnIdle { state.value = state.value.copy(subscriptions = remote, subscriptionsExactCount = null) }
        headerCount("Subscriptions", "16").assertDoesNotExist()
        text("More subscriptions", unmerged = false).performClick()
        compose.runOnIdle { assertEquals(3, following) }
    }

    @Test
    fun followingDistinguishesLoadingFailureAndEmptyAndKeepsStaleRowsDuringRefresh() {
        val state = mutableStateOf(HomeUiState())
        compose.setContent {
            KudosTheme(KudosThemeMode.Dark) { LowerHomeFollowing(state.value) }
        }
        text(HomeSubscriptionsCopy.emptyMessage(false, false)).assertExists()
        compose.runOnIdle { state.value = HomeUiState(isSignedIn = true, subscriptionsLoading = true) }
        compose.onNodeWithContentDescription("Loading Subscriptions").assertExists()
        text(HomeSubscriptionsCopy.emptyMessage(true, false)).assertDoesNotExist()
        compose.runOnIdle { state.value = HomeUiState(isSignedIn = true, subscriptionsLoadFailed = true) }
        text(HomeSubscriptionsCopy.emptyMessage(true, true)).assertExists()
        compose.runOnIdle { state.value = HomeUiState(isSignedIn = true, subscriptionsExactCount = 0) }
        headerCount("Subscriptions", "0").assertExists()
        text(HomeSubscriptionsCopy.emptyMessage(true, false)).assertExists()
        compose.runOnIdle {
            state.value = HomeUiState(
                isSignedIn = true, subscriptionsLoading = true,
                subscriptions = listOf(lowerHomeFollowingWork(1)), subscriptionsExactCount = 1
            )
        }
        text("Following 1").assertExists()
        compose.onNodeWithContentDescription("Loading Subscriptions").assertDoesNotExist()
        compose.runOnIdle { state.value = state.value.copy(isSignedIn = false) }
        text("Following 1").assertDoesNotExist()
        headerCount("Subscriptions", "1").assertDoesNotExist()
        text(HomeSubscriptionsCopy.emptyMessage(false, false)).assertExists()
    }

    @Test
    fun followingUsesTheSavedCopyAndAppliesPrivacyBeforeCountingRows() {
        val local = lowerHomeChapterWork(1, "Saved edition").copy(sourceUrl = "https://archiveofourown.org/works/1")
        val remote = (1L..5L).map(::lowerHomeFollowingWork).map { if (it.id == 2L) it.copy(rating = "Explicit") else it }
        val state = HomeUiState(
            dashboard = lowerHomeDashboard(listOf(local)),
            subscriptions = remote,
            subscriptionsExactCount = remote.size,
            isSignedIn = true
        )
        val opened = mutableListOf<String>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                HomeSubscriptionsSection(
                    state = state,
                    reveal = PrivacyRevealState(),
                    downloadQueue = null,
                    onOpenRemote = { opened += "remote/${it.id}" },
                    onRevealRemote = {},
                    onOpenFollowing = {}
                ) { item, obscured ->
                    val work = item.item.work
                    Box(Modifier.clickable { opened += "local/${work.id}" }) {
                        HomeChapterWorkRow(work, obscured, null)
                    }
                }
            }
        }
        headerCount("Subscriptions", "4").assertExists()
        text("Following 1").assertDoesNotExist()
        text("Following 2").assertDoesNotExist()
        compose.onNodeWithContentDescription("See All Subscriptions").assertDoesNotExist()
        text("Saved edition", unmerged = false).performClick()
        text("Following 5", unmerged = false).performClick()
        compose.runOnIdle { assertEquals(listOf("local/${local.id}", "remote/5"), opened) }
    }

    @Test
    fun newChaptersShowsThreeLibraryRowsInCheckOrderAndBothOverflowControlsOpenTheList() {
        val works = (1..15).map { lowerHomeChapterWork(it, "Chapter update $it") }
        val hidden = lowerHomeChapterWork(0, "Hidden update").copy(rating = "Explicit")
        val queueOnly = lowerHomeChapterWork(-1, "Queue-only update").copy(isQueuedForLater = true, isSaved = false)
        val dashboard = lowerHomeDashboard(works.reversed() + listOf(hidden, queueOnly))
        val items = mutableStateOf(dashboard.recentlyUpdated)
        var listOpens = 0
        var workOpened: String? = null
        val context = ApplicationProvider.getApplicationContext<Context>()
        val directory = Files.createTempDirectory("home-lower-chapters")
        val database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).build()
        try {
            val repository = WorkRepository(database, WorkFileStore(directory))
            val controller = HomeWorkController()
            compose.setContent {
                KudosTheme(KudosThemeMode.Light) {
                    HomeNewChaptersSection(items.value, { listOpens++ }) { item ->
                        val work = item.item.work
                        HomeLocalWorkFrame(
                            work = work, obscured = false, allowSelect = true, isSelecting = false,
                            controller = controller, workRepository = repository, queueRepository = null,
                            downloadQueue = null, workImporter = null, onOpen = { workOpened = it.id },
                            onDetails = {}, onComments = {}, onReveal = {}, onToggleSelected = {}, onEnterSelect = {}
                        ) {
                            HomeChapterWorkRow(work, false, null, isNewChapter = true)
                        }
                    }
                }
            }
            headerCount("New Chapters", "15").assertExists()
            val titles = works.take(3).map { text(it.title).fetchSemanticsNode().boundsInRoot.top }
            assertTrue(titles.zipWithNext().all { (above, below) -> above < below })
            (works.drop(3) + listOf(hidden, queueOnly)).forEach { text(it.title).assertDoesNotExist() }
            compose.onAllNodesWithContentDescription("+3 new", useUnmergedTree = true).assertCountEquals(3)
            text(works[0].title, unmerged = false).performClick()
            compose.onNodeWithContentDescription("See All New Chapters").performClick()
            text("12 more updates", unmerged = false).performClick()
            compose.runOnIdle {
                assertEquals(works[0].id, workOpened)
                assertEquals(2, listOpens)
                items.value = dashboard.recentlyUpdated.take(3)
            }
            headerCount("New Chapters", "3").assertExists()
            compose.onNodeWithContentDescription("See All New Chapters").assertDoesNotExist()
            text("12 more updates").assertDoesNotExist()
            compose.runOnIdle { items.value = dashboard.recentlyUpdated.take(4) }
            text("1 more update").assertExists()
            compose.runOnIdle { items.value = emptyList() }
            headerCount("New Chapters", "0").assertExists()
            text(HomeSectionKind.RecentlyUpdated.emptyMessage).assertExists()
        } finally {
            database.close()
            directory.toFile().deleteRecursively()
        }
    }

    @Test
    fun chapterRowsUseUpdatedFallbackAndConcealTitleAndUpdateCountUntilReveal() {
        val concealed = mutableStateOf(true)
        val work = lowerHomeChapterWork(1, "The unseen update")
        compose.setContent {
            KudosTheme(KudosThemeMode.Dark) {
                Column {
                    HomeChapterWorkRow(work.copy(title = "Fallback", knownChapterCount = null), false, null, isNewChapter = true)
                    Box(Modifier.clickable { concealed.value = false }) {
                        HomeChapterWorkRow(work, concealed.value, null, isNewChapter = true)
                    }
                }
            }
        }
        compose.onNodeWithContentDescription("Updated", useUnmergedTree = true).assertExists()
        text(work.title).assertDoesNotExist()
        compose.onNodeWithContentDescription("+3 new", useUnmergedTree = true).assertDoesNotExist()
        compose.onNodeWithContentDescription(LibraryPrivacy.HIDDEN_WORK_TITLE).performClick()
        text(work.title).assertExists()
        compose.onNodeWithContentDescription("+3 new", useUnmergedTree = true).assertExists()
    }

    @Test
    fun queuesLoadOnlyThreePreviewsKeepTheUncappedTotalAndRouteQuickStartSeparately() {
        val queues = (1..15).map { ReadingQueue("q$it", "Queue $it", sortOrder = it) }
        val custom = queues.reversed() + listOf(
            ReadingQueue("built-in", "Saved", ReadingQueueKind.SAVED_FOR_LATER, -3),
            ReadingQueue("deleted", "Deleted queue", sortOrder = -2, isDeleted = true),
            ReadingQueue("smart", "Smart queue", "smart", -1)
        )
        val works = queueWorks()
        val loadedIds = mutableListOf<String>()
        val preview = runBlocking {
            HomeQueuePreview.load(custom) { id ->
                loadedIds += id
                works[id].orEmpty()
            }
        }
        assertEquals(listOf("q1", "q2", "q3"), loadedIds)
        val state = mutableStateOf(preview)
        val destinations = mutableListOf<String>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                LowerHomeQueues(
                    state.value,
                    visibility = { LibraryPrivacy.visibility(it, obscuring) },
                    onOrganise = { destinations += "organiser" },
                    onOpen = { destinations += "queue/$it" },
                    onStart = { destinations += "work/${it.id}" }
                )
            }
        }

        queues.take(3).forEach { text(it.name).assertExists() }
        queues.drop(3).forEach { text(it.name).assertDoesNotExist() }
        listOf("Saved for Later", "Deleted queue", "Smart queue", "Concealed title", "Finished title")
            .forEach { text(it).assertDoesNotExist() }
        text("2 to go").assertExists()
        text("All finished").assertExists()
        text("Queue 1", unmerged = false).performClick()
        compose.onNodeWithContentDescription("Resume A place to return").assertHeightIsAtLeast(48.dp).performClick()
        compose.onNodeWithContentDescription("Start Begin at the end").performClick()
        compose.onNodeWithContentDescription("Organise Queues").performClick()
        text("12 more queues", unmerged = false).performClick()
        compose.runOnIdle {
            assertEquals(listOf("queue/q1", "work/resume", "work/start", "organiser", "organiser"), destinations)
            state.value = preview.copy(total = 3)
        }
        text("12 more queues").assertDoesNotExist()
        compose.onNodeWithContentDescription("Organise Queues").assertExists()
        compose.runOnIdle { state.value = preview.copy(total = 4) }
        text("1 more queue").assertExists()
        compose.runOnIdle { state.value = HomeQueuePreview() }
        text("No reading queues yet.").assertExists()
        compose.onNodeWithContentDescription("Organise Queues").assertDoesNotExist()
    }

    @Test
    fun pinnedShelfCountsPrivacyEligibleWorksInReadingOrderAndRoutesHeaderAndTile() {
        val visible = (1..14).map { lowerHomeChapterWork(it, "Shelf work $it") }
        val hidden = lowerHomeChapterWork(15, "Private shelf work").copy(rating = "Explicit")
        val deleted = lowerHomeChapterWork(16, "Deleted shelf work").copy(isDeleted = true)
        val order = listOf(visible[3], visible[1], visible[2], visible[0]) + visible.drop(4)
        val collection = WorkCollection(
            "pinned", "Pinned stories",
            workIds = (listOf(hidden, deleted) + order).map { it.id },
            showsOnHome = true,
            workOrderRaw = (listOf(hidden, deleted) + order).joinToString(",") { it.id }
        )
        val shelf = lowerHomeDashboard(visible + listOf(hidden, deleted), listOf(collection)).homeCollections.single()
        assertEquals(order.map { it.id }, shelf.works.map { it.item.work.id })
        val state = mutableStateOf(shelf)
        val routes = mutableListOf<String>()
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                HomePinnedShelf(state.value, { routes += "collection/${shelf.id}" }) { item, width ->
                    Box(Modifier.clickable { routes += "work/${item.item.work.id}" }) { LowerHomeCover(item, width) }
                }
            }
        }

        headerCount(shelf.name, "14").assertExists()
        compose.onNodeWithContentDescription("Pinned to Home").assertExists()
        compose.onNodeWithContentDescription("See All ${shelf.name}").performClick()
        val first = compose.onNodeWithTag(order[0].id, useUnmergedTree = true)
        first.performScrollTo().assertIsDisplayed()
        assertTrue(first.fetchSemanticsNode().boundsInRoot.left <
            compose.onNodeWithTag(order[1].id, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.left)
        compose.onNode(hasClickAction() and hasAnyDescendant(hasTestTag(order[0].id)), useUnmergedTree = true).performClick()
        order.take(4).forEach { compose.onNodeWithTag(it.id, useUnmergedTree = true).assertExists() }
        (order.drop(4) + listOf(hidden, deleted)).forEach {
            compose.onNodeWithTag(it.id, useUnmergedTree = true).assertDoesNotExist()
        }
        compose.onNodeWithContentDescription("10 more in ${shelf.name}").performScrollTo().performClick()
        compose.runOnIdle {
            assertEquals(listOf("collection/pinned", "work/${order[0].id}", "collection/pinned"), routes)
            state.value = shelf.copy(works = shelf.works.take(4))
        }
        headerCount(shelf.name, "4").assertExists()
        compose.onNodeWithContentDescription("See All ${shelf.name}").assertDoesNotExist()
        compose.onNodeWithContentDescription("10 more in ${shelf.name}").assertDoesNotExist()
        compose.runOnIdle { state.value = shelf.copy(works = emptyList()) }
        text("Add works to this collection to see them here.").assertExists()
        compose.onNodeWithContentDescription("Pinned to Home").assertExists()
    }

    @Test
    fun largestFontStacksActionsWithoutClippingAt320Dp() {
        val title = "A very long work title that wraps across lines on a narrow phone"
        val work = lowerHomeChapterWork(1, title)
        val items = listOf(LibraryDisplayItem(LibraryWorkListItem(work)))
        val queue = ReadingQueue("q1", "A long queue name about things to read")
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(KudosThemeMode.Sepia) {
                    Column(Modifier.width(320.dp).testTag("home-lower-narrow").verticalScroll(rememberScrollState())) {
                        LowerHomeFollowing(
                            HomeUiState(isSignedIn = true, subscriptions = (1L..5L).map(::lowerHomeFollowingWork), subscriptionsExactCount = 5)
                        )
                        HomeNewChaptersSection(items, {}) { HomeChapterWorkRow(it.item.work, false, null, isNewChapter = true) }
                        LowerHomeQueues(HomeQueuePreview(listOf(queue to listOf(work)), 12))
                        HomePinnedShelf(HomeCollectionShelf("pin", "A pinned collection with a long name", List(5) { index ->
                            LibraryDisplayItem(LibraryWorkListItem(lowerHomeChapterWork(index, "Shelf $index")))
                        }), {}, ::LowerHomeCover)
                    }
                }
            }
        }

        compose.onNodeWithTag("home-lower-narrow").assertWidthIsEqualTo(320.dp)
        listOf("Subscriptions", "New Chapters", "Queues", queue.name).forEach { label ->
            assertUnclipped(text(label).performScrollTo())
        }
        compose.onAllNodesWithText(title, useUnmergedTree = true).assertCountEquals(2)
        compose.onAllNodesWithText(title, useUnmergedTree = true)[1].performScrollTo().let(::assertUnclipped)
        val action = compose.onNodeWithContentDescription("Start $title").performScrollTo()
        val queueName = text(queue.name).fetchSemanticsNode().boundsInRoot
        assertTrue(queueName.bottom < action.fetchSemanticsNode().boundsInRoot.top)
        action.assertHeightIsAtLeast(48.dp).assertWidthIsAtLeast(48.dp)
        val organise = compose.onNodeWithContentDescription("Organise Queues").performScrollTo()
        assertTrue(text("Queues").fetchSemanticsNode().boundsInRoot.bottom <= organise.fetchSemanticsNode().boundsInRoot.top)
        assertUnclipped(text("11 more queues").performScrollTo())
        assertUnclipped(text("A pinned collection with a long name").performScrollTo())
    }

    private fun text(label: String, unmerged: Boolean = true) = compose.onNodeWithText(label, useUnmergedTree = unmerged)

    private fun headerCount(title: String, count: String) =
        compose.onNode(hasText(count) and hasAnySibling(hasText(title)), useUnmergedTree = true)

    private fun assertUnclipped(node: SemanticsNodeInteraction) {
        val layouts = mutableListOf<TextLayoutResult>()
        node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(layouts) }
        assertTrue(layouts.isNotEmpty())
        val layout = layouts.single()
        val label = layout.layoutInput.text
        assertFalse("Vertically clipped: $label", layout.didOverflowHeight)
        // Compose can wrap a Text tighter than its paragraph's layout width. Check the drawn lines.
        for (line in 0 until layout.lineCount) {
            assertFalse("Ellipsized: $label", layout.isLineEllipsized(line))
            assertTrue(
                "Horizontally clipped: $label",
                layout.getLineLeft(line) >= -1f && layout.getLineRight(line) <= layout.size.width + 1f
            )
        }
    }
}

private val home2Date = Instant.parse("2026-11-29T12:00:00Z")
private val obscuring = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)

internal fun lowerHomeChapterWork(index: Int, title: String) = SavedWork(
    id = "local-$index", title = title, author = "Ink and Paper",
    dateAdded = home2Date.minusSeconds(index.toLong()), lastUpdateCheck = home2Date.minusSeconds(index.toLong()),
    isSaved = true, hasEpub = true, rating = "Teen And Up Audiences",
    chapters = "8/12", knownChapterCount = 5, wordCount = 24_000, dateUpdated = "2026-11-23",
    workFandoms = listOf("Original Work"), workCategories = listOf("Gen"),
    workWarnings = listOf("No Archive Warnings Apply"), ao3WorkID = 1000 + index
)

internal fun lowerHomeFollowingWork(id: Long) = AO3WorkSummary(
    id, "Following $id", listOf("Ink and Paper"), listOf("Original Work"),
    "General Audiences", listOf("No Archive Warnings Apply"), listOf("Gen"), chapters = "7/?",
    isComplete = false, updatedDate = "2026-11-22"
)

private fun queueWorks() = mapOf(
    "q1" to listOf(
        lowerHomeChapterWork(0, "Concealed title").copy(rating = "Explicit"),
        lowerHomeChapterWork(1, "Finished title").copy(isFinished = true),
        lowerHomeChapterWork(2, "A place to return").copy(id = "resume", readiumLocator = """{"locations":{"totalProgression":0.25}}""")
    ),
    "q2" to listOf(lowerHomeChapterWork(3, "Begin at the end").copy(id = "start", hasEpub = false)),
    // LIB-5, iOS `ReadingQueueFacts.section`: only a finished *and complete* work leaves In line for
    // Finished; a finished WIP stays In line and becomes up next, so this one is complete.
    "q3" to listOf(lowerHomeChapterWork(4, "Finished volume").copy(isFinished = true, isComplete = true, chapters = "12/12"))
)

internal fun lowerHomeDashboard(works: List<SavedWork>, collections: List<WorkCollection> = emptyList()) = HomeDashboard.buildState(
    LibrarySnapshot(
        items = works.map { LibraryWorkListItem(it) }, userTags = emptyList(), collections = collections,
        privacy = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Hide)
    )
)

@Composable
internal fun LowerHomeFollowing(state: HomeUiState, onOpen: (AO3WorkSummary) -> Unit = {}, onFollowing: () -> Unit = {}) {
    HomeSubscriptionsSection(state, PrivacyRevealState(), null, onOpen, {}, onFollowing) { item, obscured ->
        HomeChapterWorkRow(item.item.work, obscured, null)
    }
}

@Composable
internal fun LowerHomeQueues(
    preview: HomeQueuePreview,
    visibility: (SavedWork) -> LibraryPrivacyVisibility = { LibraryPrivacyVisibility.Visible },
    onOrganise: () -> Unit = {},
    onOpen: (String) -> Unit = {},
    onStart: (SavedWork) -> Unit = {}
) {
    HomeQueuesSection(preview, visibility, onOrganise, onOpen, onStart, {}, {}, {})
}

@Composable
internal fun LowerHomeCover(item: LibraryDisplayItem, width: Dp) {
    val work = item.item.work
    Box(Modifier.width(width).testTag(work.id)) {
        SubjectWorkCoverCard(
            work = work,
            obscured = item.privacyVisibility == LibraryPrivacyVisibility.Obscured,
            downloadFraction = null,
            useChapterLengths = true
        )
    }
}
