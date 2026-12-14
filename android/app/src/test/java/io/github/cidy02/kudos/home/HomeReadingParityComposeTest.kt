package io.github.cidy02.kudos.home

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.width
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
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.LibraryDisplayItem
import io.github.cidy02.kudos.library.LibraryPrivacyVisibility
import io.github.cidy02.kudos.library.LibrarySnapshot
import io.github.cidy02.kudos.library.LibraryWorkListItem
import io.github.cidy02.kudos.library.readingProgressFraction
import io.github.cidy02.kudos.ui.subject.SubjectWorkCoverCard
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import java.time.Instant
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
class HomeReadingParityComposeTest {
    @get:Rule val compose = createComposeRule()

    @Test
    fun heroPutsCoverAndIdentityAboveChapterBarsAndSeparateReaderActions() {
        val work = readingWork("hero", "The Cartographer’s Daughter", 0)
        var resume = 0
        var aloud = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                Column {
                    HomeResumeHero(
                        work, null, false, false, false, now = clock,
                        onResume = { resume++ }, onReadAloud = { aloud++ }
                    )
                    HomeReadingStrip(HomeReadingShelf(display(work, readingWork("other", "Second work", 1))), {}) { item, width ->
                        ReadingCard(item, width)
                    }
                }
            }
        }

        val title = text(work.title).bounds()
        val ring = compose.onNode(
            hasContentDescription("Reading progress") and hasAnyDescendant(hasText("58%")),
            useUnmergedTree = true
        ).bounds()
        val caption = text("Chapter 7, The Salt Road · 12 of 20 posted").bounds()
        val bars = compose.onNodeWithContentDescription("Chapters: 6 read, 12 posted, 8 not posted yet", useUnmergedTree = true)
        val primary = compose.onNodeWithContentDescription("Resume")
        val speaker = compose.onNodeWithContentDescription("Read Aloud")
        val cover = compose.onNodeWithTag("homeResumeGeneratedCover", useUnmergedTree = true).bounds()
        assertTrue(ring.right < title.left)
        assertTrue(title.bottom < bars.bounds().top)
        assertTrue(bars.bounds().bottom <= caption.top)
        assertTrue(caption.bottom < primary.bounds().top)
        assertTrue(primary.bounds().bottom < text("Also Reading").bounds().top)
        assertTrue(cover.contains(title.topLeft) && cover.contains(primary.bounds().bottomCenter))
        listOf("ORIGINAL WORK", "inkwell_moth").forEach { label ->
            assertTrue(compose.onAllNodesWithText(label, useUnmergedTree = true).fetchSemanticsNodes()
                .any { it.boundsInRoot.bottom <= bars.bounds().top })
        }
        text("84,210 words · ♥ 3,104").assertExists()
        text("Updated Oct 21, 2026").assertExists()

        primary.assertHasClickAction().assertHeightIsAtLeast(48.dp).assertWidthIsAtLeast(48.dp).performClick()
        speaker.assertHasClickAction().assertHeightIsAtLeast(48.dp).assertWidthIsAtLeast(48.dp).performClick()
        compose.runOnIdle {
            assertEquals(1, resume)
            assertEquals(1, aloud)
        }
    }

    @Test
    fun zeroProgressAndInFlightDownloadUseTheResumeDialCopy() {
        val work = readingWork("hero", "One-shot", 0).copy(
            chapters = "1/1",
            readiumLocator = """{"title":"Chapter 1: The Arcade","locations":{"totalProgression":0}}"""
        )
        val download = mutableStateOf<Double?>(null)
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                HomeResumeHero(work, download.value, false, false, false, now = clock)
            }
        }

        text("0%").assertExists()
        text("READ").assertExists()
        text("Chapter 1: The Arcade · 1 chapter").assertExists()
        compose.runOnIdle { download.value = 0.65 }
        text("65%").assertExists()
        text("DOWNLOAD").assertExists()
        compose.onNodeWithContentDescription("Download progress", useUnmergedTree = true).assertExists()
        text("READ").assertDoesNotExist()
    }

    @Test
    fun shelfCountsEveryWorkBelowTheHeroAfterPrivacyFinishAndHeroDeduplication() {
        val hero = readingWork("hero", "Hero", 0)
        val first = readingWork("first", "First", 1)
        val second = readingWork("second", "Second", 2)
        val third = readingWork("third", "Third", 3)
        val fourth = readingWork("fourth", "Fourth", 4)
        val hidden = readingWork("hidden", "Hidden", -5).copy(rating = "Explicit")
        val finished = readingWork("finished", "Finished", -4).copy(isFinished = true)
        val queueOnly = readingWork("queued", "Queue only", -3).copy(isQueuedForLater = true, isSaved = false)
        val snapshot = LibrarySnapshot(
            items = listOf(third, hero, second, first, fourth, hero, hidden, finished, queueOnly)
                .map { LibraryWorkListItem(it) },
            userTags = emptyList(),
            collections = emptyList(),
            privacy = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Hide)
        )
        val shelf = HomeReadingShelf(HomeDashboard.buildState(snapshot).visibleItems)
        var opens = 0
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                HomeReadingStrip(shelf, { opens++ }) { item, width -> ReadingCard(item, width) }
            }
        }

        assertEquals(hero.id, shelf.hero?.item?.work?.id)
        // iOS T-551: four eligible works below the hero; three cards and "+1 more".
        compose.onNodeWithTag("homeReadingShownCount").assertTextEquals("4")
        compose.onNodeWithContentDescription("See All Also Reading").assertHeightIsAtLeast(48.dp).performClick()
        val cards = listOf(first, second, third)
        cards.forEach { compose.onNodeWithTag(it.id, useUnmergedTree = true).assertExists() }
        assertTrue(cardLeft(first) < cardLeft(second))
        val more = compose.onNodeWithContentDescription("1 more in Also Reading")
        more.performScrollTo().assertIsDisplayed().performClick()
        cards.drop(1).forEach { compose.onNodeWithTag(it.id, useUnmergedTree = true).assertIsDisplayed() }
        assertTrue(cardLeft(second) < cardLeft(third))
        listOf(hero, fourth, hidden, finished, queueOnly).forEach {
            compose.onNodeWithTag(it.id, useUnmergedTree = true).assertDoesNotExist()
        }
        compose.runOnIdle { assertEquals(2, opens) }
    }

    @Test
    fun shelfDisappearsWithOnlyTheHeroAndOmitsOverflowWhenAllCardsFit() {
        val hero = readingWork("hero", "Hero", 0)
        val other = readingWork("other", "Second work", 1)
        val items = mutableStateOf(display(hero))
        compose.setContent {
            KudosTheme(KudosThemeMode.Light) {
                HomeReadingStrip(HomeReadingShelf(items.value), {}) { item, width -> ReadingCard(item, width) }
            }
        }

        text("Also Reading").assertDoesNotExist()
        items.value = display(hero, other)
        compose.onNodeWithTag("homeReadingShownCount").assertTextEquals("1")
        text("See All").assertDoesNotExist()
        text("more").assertDoesNotExist()
    }

    @Test
    fun obscuredHeroAndShelfShowOnlyConcealedPlaceholdersUntilReveal() {
        val hiddenHero = readingWork("private-hero", "Private Hero Title", 0).copy(rating = "Explicit")
        val hiddenCard = readingWork("private-card", "Private Shelf Title", 1).copy(rating = "Mature")
        val settings = PrivacySettings(hideMatureContent = true, matureContentMode = MatureContentMode.Obscure)
        val snapshot = LibrarySnapshot(listOf(hiddenHero, hiddenCard).map { LibraryWorkListItem(it) },
            emptyList(), emptyList(), settings)
        val shelf = HomeReadingShelf(HomeDashboard.buildState(snapshot).visibleItems)
        val obscured = mutableStateOf(true)
        val selecting = mutableStateOf(false)
        var toggles = 0
        val context = ApplicationProvider.getApplicationContext<Context>()
        val directory = Files.createTempDirectory("home-reading-parity")
        val database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).build()
        val repository = WorkRepository(database, WorkFileStore(directory))
        val controller = HomeWorkController()
        var opens = 0
        try {
            compose.setContent {
                KudosTheme(KudosThemeMode.Light) {
                    Column {
                        HomeLocalWorkFrame(
                            hiddenHero, obscured.value, allowSelect = true, isSelecting = selecting.value,
                            controller, repository, queueRepository = null, downloadQueue = null,
                            workImporter = null, onOpen = { opens++ }, onDetails = {}, onComments = {},
                            onReveal = { obscured.value = false }, onToggleSelected = { toggles++ }, onEnterSelect = {}
                        ) {
                            HomeResumeHero(
                                hiddenHero, null, obscured.value, selecting.value, false,
                                now = clock, onResume = { opens++ }
                            )
                        }
                        HomeReadingStrip(shelf, {}) { item, width -> ReadingCard(item, width) }
                    }
                }
            }
            text(hiddenHero.title).assertDoesNotExist()
            text(hiddenCard.title).assertDoesNotExist()
            text("Chapter 7, The Salt Road · 12 of 20 posted").assertDoesNotExist()
            text("Resume").assertDoesNotExist()
            compose.onNodeWithTag("homeResumeGeneratedCover", useUnmergedTree = true).assertDoesNotExist()
            compose.onNodeWithTag("homeReadingShownCount").assertTextEquals("1")
            compose.onAllNodesWithText("Tap to Reveal", useUnmergedTree = true).assertCountEquals(2)
            val reveal = compose.onNode(
                hasContentDescription("Hidden mature work", substring = true) and hasClickAction()
            )
            reveal.assert(SemanticsMatcher.keyNotDefined(SemanticsActions.OnLongClick)).performClick()
            text(hiddenHero.title).assertExists()
            text(hiddenCard.title).assertDoesNotExist()
            compose.runOnIdle { assertEquals(0, opens) }
            compose.onNodeWithContentDescription("Resume").performTouchInput { click() }
            compose.runOnIdle {
                assertEquals(1, opens)
                obscured.value = true
                selecting.value = true
            }
            compose.onNode(hasContentDescription("Hidden mature work") and hasClickAction()).performClick()
            text(hiddenHero.title).assertDoesNotExist()
            compose.onAllNodesWithText("Tap to Reveal", useUnmergedTree = true).assertCountEquals(1)
            compose.runOnIdle { assertEquals(1, toggles) }
        } finally {
            database.close()
            directory.toFile().deleteRecursively()
        }
    }

    @Test
    fun largestFontStacksIdentityCaptionAndShelfActionWithoutClippingOnANarrowPhone() {
        val work = readingWork(
            "hero",
            "The Cartographer’s Daughter and the Long Road Over the Mountains to the Sea",
            0
        ).copy(workFandoms = listOf("A Fandom With a Very Long Name Across Several Lines", "Second fandom"))
        val other = readingWork("first", "Morning at Sea", 1)
        val extras = (2..4).map { readingWork("work-$it", "Other Work $it", it.toLong()) }
        val shelf = HomeReadingShelf(display(work, other, *extras.toTypedArray()))
        compose.setContent {
            val density = LocalDensity.current
            CompositionLocalProvider(LocalDensity provides Density(density.density, 2f)) {
                KudosTheme(KudosThemeMode.Sepia) {
                    Column(Modifier.width(320.dp).testTag("narrow-home").verticalScroll(rememberScrollState())) {
                        HomeResumeHero(work, null, false, false, false, now = clock)
                        HomeReadingStrip(shelf, {}) { item, width -> ReadingCard(item, width) }
                    }
                }
            }
        }

        val container = compose.onNodeWithTag("narrow-home").bounds()
        val title = text(work.title)
        val fandom = text(work.workFandoms.first().uppercase())
        val chapter = text("Chapter 7, The Salt Road · 12 of 20 posted")
        val updated = text("Updated Oct 21, 2026")
        val shelfTitle = text("Also Reading")
        val seeAll = text("See All")
        val resume = compose.onNodeWithContentDescription("Resume")
        val aloud = compose.onNodeWithContentDescription("Read Aloud")
        assertTrue(text("58%").bounds().bottom < fandom.bounds().top)
        assertTrue(fandom.bounds().bottom < title.bounds().top)
        assertTrue(chapter.bounds().bottom <= updated.bounds().top)
        assertTrue(shelfTitle.bounds().bottom < seeAll.bounds().top)
        assertFalse(resume.bounds().overlaps(aloud.bounds()))
        assertTrue(textLayout(title).lineCount > 2)
        listOf(title, fandom, chapter, updated, shelfTitle, seeAll, text("Resume")).forEach { node ->
            assertTextFits(node)
            assertTrue(node.bounds().left >= container.left && node.bounds().right <= container.right)
        }
        listOf(resume, aloud, seeAll).forEach {
            it.assertIsDisplayed().assertHeightIsAtLeast(48.dp).assertWidthIsAtLeast(48.dp)
        }
        val firstCardProgress = compose.onNode(
            hasText("Ch 7 of 20 · 58%") and hasAnyAncestor(hasTestTag(other.id)),
            useUnmergedTree = true
        )
        compose.onNodeWithTag("narrow-home").performSemanticsAction(SemanticsActions.ScrollBy) {
            it(0f, 400f)
        }
        firstCardProgress.assertIsDisplayed()
        assertTextFits(firstCardProgress)
        assertTrue(firstCardProgress.bounds().left >= container.left && firstCardProgress.bounds().right <= container.right)
    }

    private fun assertTextFits(node: SemanticsNodeInteraction) {
        val layout = textLayout(node)
        assertFalse("${layout.layoutInput.text} is clipped vertically", layout.didOverflowHeight)
        // The text engine reports fractional pixels, while the Compose node rounds its width.
        assertTrue(
            "${layout.layoutInput.text} is wider than its node",
            (0 until layout.lineCount).all { layout.getLineRight(it) <= layout.size.width + 0.5f }
        )
    }

    private fun cardLeft(work: SavedWork): Float =
        compose.onNodeWithTag(work.id, useUnmergedTree = true).bounds().left

    private fun text(value: String) = compose.onNodeWithText(value, useUnmergedTree = true)

    private fun SemanticsNodeInteraction.bounds() = fetchSemanticsNode().boundsInRoot

    private fun textLayout(node: SemanticsNodeInteraction): TextLayoutResult {
        val results = mutableListOf<TextLayoutResult>()
        node.performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(results) }
        return results.single()
    }
}

private val clock = Instant.parse("2026-11-29T12:00:00Z")

private fun readingWork(id: String, title: String, age: Long) = SavedWork(
    id = id,
    title = title,
    author = "inkwell_moth",
    dateAdded = clock.minusSeconds(86_400L),
    lastReadDate = clock.minusSeconds(3600 + age),
    hasEpub = true,
    isSaved = true,
    rating = "Teen And Up Audiences",
    workFandoms = listOf("Original Work"),
    workCategories = listOf("F/M"),
    workWarnings = listOf("No Archive Warnings Apply"),
    isComplete = false,
    chapters = "12/20",
    wordCount = 84_210,
    kudos = 3_104,
    dateUpdated = "2026-10-21",
    readiumLocator = """{"href":"ch7.xhtml","title":"Chapter 7, The Salt Road","locations":{"progression":0.37,"totalProgression":0.58}}"""
)

private fun display(vararg works: SavedWork) = works.map { LibraryDisplayItem(LibraryWorkListItem(it)) }

@Composable
private fun ReadingCard(item: LibraryDisplayItem, width: Dp) {
    val work = item.item.work
    Box(Modifier.width(width).testTag(work.id)) {
        SubjectWorkCoverCard(
            work = work,
            obscured = item.privacyVisibility == LibraryPrivacyVisibility.Obscured,
            downloadFraction = null,
            progress = work.readingProgressFraction(),
            useChapterLengths = true
        )
    }
}
