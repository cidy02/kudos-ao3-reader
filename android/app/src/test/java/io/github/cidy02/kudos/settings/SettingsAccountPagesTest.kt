package io.github.cidy02.kudos.settings

import android.app.Application
import android.content.Context
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.account.AboutScreen
import io.github.cidy02.kudos.auth.AO3AuthRepository
import io.github.cidy02.kudos.auth.AO3Session
import io.github.cidy02.kudos.auth.AO3StoredCookie
import io.github.cidy02.kudos.auth.MemoryCookieStore
import io.github.cidy02.kudos.auth.MemorySessionStore
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.network.ao3.browse.AO3Fandom
import io.github.cidy02.kudos.network.ao3.browse.FandomCatalogCache
import io.github.cidy02.kudos.ui.components.ActionToastCenter
import io.github.cidy02.kudos.ui.components.LocalActionToastCenter
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.WorkRepository
import io.github.cidy02.kudos.works.converters.EpubBuilder
import java.nio.file.Files
import java.util.UUID
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * DATA-11: Settings › AO3 Account, Settings › Privacy and Settings › About against iOS
 * `SettingsAccountPages.swift`, `LocalDataClearDialogs.swift` and `AboutView.swift`. Every AO3
 * session here is a local fake; nothing reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "en-rUS-w411dp-h2400dp")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SettingsAccountPagesTest {
    @get:Rule val compose = createComposeRule()
    private val root = Files.createTempDirectory("kudos-settings-account")
    private lateinit var database: KudosDatabase
    private lateinit var works: WorkRepository
    private lateinit var files: WorkFileStore
    private lateinit var cache: FandomCatalogCache
    private lateinit var scanner: LocalDataFootprintScanner
    private val store = MemorySessionStore()
    private val cookies = MemoryCookieStore()
    private val repository = SettingsRepository(object : DataStore<Preferences> {
        override val data = MutableStateFlow(emptyPreferences())
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(data.value).also { data.value = it }
    })
    private var toasts: ActionToastCenter? = null

    @Before fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java).build()
        files = WorkFileStore(root)
        works = WorkRepository(database, files)
        cache = FandomCatalogCache(root.resolve("cache"))
        scanner = LocalDataFootprintScanner(database, works, root, root.resolve("cache"))
    }

    // As in PrivacyDataScreenTest, the in-memory database stays open: a measure may still be running.
    @After fun tearDown() { root.toFile().deleteRecursively() }

    private fun show(content: @Composable (KudosSettings) -> Unit) {
        compose.setContent {
            val scope = rememberCoroutineScope()
            val center = ActionToastCenter(scope).also { toasts = it }
            val settings by repository.settings.collectAsState(initial = KudosSettings.Defaults)
            KudosTheme(KudosThemeMode.Light) {
                CompositionLocalProvider(LocalActionToastCenter provides center) { content(settings) }
            }
        }
    }

    private fun await(text: String) {
        compose.waitUntil(15_000) { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }
    }

    private fun reach(text: String) {
        compose.onAllNodes(hasScrollAction()).onFirst().performScrollToNode(hasText(text))
    }

    private fun top(matcher: SemanticsMatcher): Float =
        compose.onNode(matcher, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot.top

    /** Each pair is compared after reaching the upper one, since positions move as the list scrolls. */
    private fun assertOrder(vararg labels: String) {
        labels.toList().zipWithNext().forEach { (upper, lower) ->
            reach(upper)
            val a = top(hasText(upper))
            val b = top(hasText(lower))
            assertTrue("$upper should be above $lower ($a, $b)", a < b)
        }
    }

    private suspend fun signedIn(username: String = "saltwindow"): AO3AuthRepository {
        store.session = AO3Session(username, listOf(AO3StoredCookie(
            name = AO3StoredCookie.SessionCookieName, value = "local-test")))
        return AO3AuthRepository(store, cookies).also { it.restoreSession() }
    }

    // MARK: Copy (iOS SettingsBoardCopyTests, SystemBoardCopyTests)

    /** Mirrors iOS `SettingsBoardCopyTests.accountCopyMatchesBoard`. */
    @Test fun accountCopyMatchesBoard() {
        assertEquals("Logged in as saltwindow", SettingsAccountCopy.loggedInTitle("saltwindow"))
        assertEquals("Session stored on this iPhone only", SettingsAccountCopy.sessionSubtitle("iPhone"))
        assertEquals("Session stored on this device only", SettingsAccountCopy.sessionSubtitle(SettingsThisDeviceName))
        assertEquals("S", SettingsAccountCopy.avatarInitial("saltwindow"))
        assertEquals("É", SettingsAccountCopy.avatarInitial("élan"))
        // A character outside the BMP is one initial, not half of a surrogate pair.
        assertEquals("\uD83D\uDC31", SettingsAccountCopy.avatarInitial("\uD83D\uDC31cat"))
        assertEquals("?", SettingsAccountCopy.avatarInitial(""))
    }

    /** Mirrors iOS `SystemBoardCopyTests.privacyNamesBothModesAndUsesTheSizeOfEligibleDownloads`. */
    @Test fun privacyNamesBothModesAndUsesTheSizeOfEligibleDownloads() {
        assertEquals("Blur", SettingsPrivacyCopy.modeTitle(MatureContentMode.Obscure))
        assertEquals("Hide Completely", SettingsPrivacyCopy.modeTitle(MatureContentMode.Hide))
        assertEquals("Applies to your Library, Home and history. Revealed works hide again when Kudos locks.",
            SettingsPrivacyCopy.matureFooter(hidingMature = true))
        assertEquals("You see Mature and Explicit works normally.", SettingsPrivacyCopy.matureFooter(hidingMature = false))
        assertEquals("0 works", LocalDataClearCopy.downloadDetail(0, 0))
        assertEquals("1 work", LocalDataClearCopy.downloadDetail(1, null))
        val bytes = 1_200_000_000L
        assertEquals("74 works · ${LocalStorageFootprint.formatted(bytes)}", LocalDataClearCopy.downloadDetail(74, bytes))
        assertEquals("Data on this device", SettingsPrivacyCopy.dataHeader)
    }

    /** iOS `LocalDataClearDialogs` and `WorkActionUndo.softDeleteMessage`, as independent literals. */
    @Test fun clearDialogsAskTheSameQuestionWithTheSameWords() {
        assertEquals("Clear Reading History?", LocalDataClearCopy.title(LocalDataClear.History))
        assertEquals("Free Up Space?", LocalDataClearCopy.title(LocalDataClear.Downloads))
        assertEquals("Clear Reading Positions?", LocalDataClearCopy.title(LocalDataClear.Positions))
        assertEquals("Clear Browse Cache?", LocalDataClearCopy.title(LocalDataClear.BrowseCache))
        assertEquals("Moves works that only remain in your reading history to Recently Deleted for 90 days. " +
            "Your saved and downloaded works stay where they are, and you can download these works from AO3 again.",
            LocalDataClearCopy.message(LocalDataClear.History))
        assertEquals("Clear 1 Work", LocalDataClearCopy.confirm(LocalDataClear.History, 1, "—"))
        assertEquals("Free 3 Files", LocalDataClearCopy.confirm(LocalDataClear.Downloads, 3, "—"))
        assertEquals("Clear 2 Positions", LocalDataClearCopy.confirm(LocalDataClear.Positions, 2, "—"))
        assertEquals("Clear 118 KB", LocalDataClearCopy.confirm(LocalDataClear.BrowseCache, 0, "118 KB"))
        assertEquals("Clear", LocalDataClearCopy.confirm(LocalDataClear.BrowseCache, 0, ""))
        assertEquals("Moved to Recently Deleted.", LocalDataClearCopy.softDeleteMessage(1))
        assertEquals("Moved 4 works to Recently Deleted.", LocalDataClearCopy.softDeleteMessage(4))
    }

    // MARK: AO3 Account

    @Test fun accountShowsASkeletonWhileTheSessionRestores() {
        val auth = AO3AuthRepository(store, cookies) // Not restored yet: Restoring.
        show { SettingsAccountPage(auth, onLogin = {}) }
        compose.onNodeWithTag(SettingsAccountRestoringTag, useUnmergedTree = true).assertExists()
        compose.onAllNodesWithText("Log In to AO3…").assertCountEquals(0)
        compose.onAllNodesWithText("Log Out").assertCountEquals(0)
        compose.onNodeWithText("AO3").assertExists()
    }

    @Test fun signedOutOffersTheLogInRowAndTheFooter() = runBlocking<Unit> {
        val auth = AO3AuthRepository(store, cookies).also { it.restoreSession() }
        var logins = 0
        show { SettingsAccountPage(auth, onLogin = { logins++ }) }
        compose.onNodeWithText(SettingsAccountCopy.FOOTER).assertExists()
        compose.onNodeWithText("Log In to AO3…").performClick()
        assertEquals(1, logins)
        compose.onAllNodesWithText("AO3 Preferences").assertCountEquals(0)
    }

    @Test fun signedInShowsWhoWhereAndOpensAO3PreferencesAndAsksBeforeLoggingOut() = runBlocking<Unit> {
        val auth = signedIn()
        var preferences = 0
        show { SettingsAccountPage(auth, onLogin = {}, onOpenAO3Preferences = { preferences++ }) }
        val identity = hasContentDescription("Logged in as saltwindow") and
            SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "Session stored on this device only")
        compose.onNode(identity).assertExists()
        assertTrue(top(identity) < top(hasText("AO3 Preferences")))
        assertTrue(top(hasText("AO3 Preferences")) < top(hasText("Log Out")))
        compose.onNodeWithText("AO3 Preferences").performClick()
        assertEquals(1, preferences)
        compose.onNodeWithText("Log Out").performClick()
        compose.onNodeWithText("Log out of AO3?").assertExists()
        compose.onNodeWithText("Cancel").performClick()
        assertNotNull(store.session)
    }

    // MARK: Privacy

    private suspend fun seedLocalData(): Triple<SavedWork, SavedWork, SavedWork> {
        val finished = SavedWork(id = UUID.randomUUID().toString(), title = "Finished copy", author = "Reader",
            sourceUrl = "https://archiveofourown.org/works/1", hasEpub = true, isFinished = true,
            lastSpineIndex = 2, lastScrollFraction = 0.5)
        files.writeWorkEpub(finished.id, EpubBuilder.buildEpub(finished.title, "<p>Invented text</p>"))
        works.upsert(finished)
        val history = works.upsert(finished.copy(id = UUID.randomUUID().toString(), title = "History only",
            sourceUrl = "https://archiveofourown.org/works/2", hasEpub = false, lastSpineIndex = 0, lastScrollFraction = 0.0))
        val saved = works.upsert(finished.copy(id = UUID.randomUUID().toString(), title = "Saved, no copy",
            sourceUrl = "https://archiveofourown.org/works/3", hasEpub = false, isSaved = true,
            lastSpineIndex = 0, lastScrollFraction = 0.0))
        cache.save(mapOf("TV" to FandomCatalogCache.Entry(listOf(AO3Fandom("Invented Fandom", 42)), 1)))
        return Triple(finished, history, saved)
    }

    private fun showPrivacy(onOpen: () -> Unit = {}) = show { settings ->
        SettingsPrivacySettingsPage(repository, settings, onOpenPrivacyData = onOpen, workRepository = works,
            fandomCatalogCache = cache, footprintScanner = scanner)
    }

    @Test fun privacyHasTheMaturePanelTheDataPanelAndTheLinkInIosOrder() = runBlocking<Unit> {
        seedLocalData()
        var opened = 0
        showPrivacy { opened++ }
        val freeableIds = works.observeFreeableCopies().first().map { it.id }
        await("1 work · " + LocalStorageFootprint.formatted(scanner.copyBytes(freeableIds)!!))
        // Blur and Hide Completely are the two halves of one segmented control, side by side.
        assertEquals(top(hasText("Blur")), top(hasText("Hide Completely")))
        assertOrder("Mature and Explicit works", "Hide mature content", "Blur",
            "Require biometric to reveal",
            "Applies to your Library, Home and history. Revealed works hide again when Kudos locks.",
            "Data on this device", "Browse cache", "Reading history", "Reading positions",
            "Downloads of finished works", SettingsPrivacyCopy.DATA_FOOTER, "Privacy and Local Data")
        compose.onNodeWithText(LocalStorageFootprint.formatted(scanner.cacheBytes())).assertExists()
        // Reading history counts only the work that is history alone, not the saved one.
        compose.onAllNodesWithText("1 work").assertCountEquals(2)
        reach("Privacy and Local Data")
        compose.onNodeWithText("Privacy and Local Data").performClick()
        assertEquals(1, opened)
    }

    @Test fun turningHidingOffHidesItsControlsAndChangesTheFooter() {
        showPrivacy()
        compose.onNodeWithContentDescription("Hide mature content").performClick()
        compose.waitUntil(5_000) { runBlocking { !repository.snapshot().privacy.hideMatureContent } }
        await("You see Mature and Explicit works normally.")
        compose.onAllNodesWithText("Hide Completely").assertCountEquals(0)
        compose.onAllNodesWithText("Require biometric to reveal").assertCountEquals(0)
    }

    @Test fun clearingHistoryAsksMovesItToRecentlyDeletedAndOffersUndo() = runBlocking<Unit> {
        val (finished, history, saved) = seedLocalData()
        showPrivacy()
        reach("Reading history")
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("Clear… Reading history") and isEnabled()).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithContentDescription("Clear… Reading history").performClick()
        compose.onNodeWithText("Clear Reading History?").assertExists()
        compose.onNodeWithText("Clear 1 Work").performClick()
        compose.waitUntil(15_000) { runBlocking { works.getWork(history.id)!!.isDeleted } }
        assertFalse(works.getWork(saved.id)!!.isDeleted)
        assertFalse(works.getWork(finished.id)!!.isDeleted)
        compose.waitUntil(5_000) { toasts?.current != null }
        assertEquals("Moved to Recently Deleted.", toasts?.current?.message)
        compose.runOnIdle { toasts!!.performUndo() }
        compose.waitUntil(15_000) { runBlocking { !works.getWork(history.id)!!.isDeleted } }
        assertNull(toasts?.current)
    }

    @Test fun eachClearAsksFirstAndCancelKeepsEverything() = runBlocking<Unit> {
        val (finished, history, _) = seedLocalData()
        showPrivacy()
        for ((label, title) in listOf("Clear Browse cache" to "Clear Browse Cache?",
            "Clear… Reading history" to "Clear Reading History?",
            "Clear… Reading positions" to "Clear Reading Positions?",
            "Free… Downloads of finished works" to "Free Up Space?")) {
            compose.waitUntil(15_000) {
                compose.onAllNodes(hasContentDescription(label) and isEnabled()).fetchSemanticsNodes().isNotEmpty()
            }
            compose.onNodeWithContentDescription(label).performScrollTo().performClick()
            compose.onNodeWithText(title).assertExists()
            compose.onNodeWithText("Cancel").performClick()
        }
        assertTrue(files.workEpubExists(finished.id))
        assertEquals(2, works.getWork(finished.id)!!.lastSpineIndex)
        assertFalse(works.getWork(history.id)!!.isDeleted)
        assertTrue(cache.load().isNotEmpty())
    }

    @Test fun clearingTheBrowseCacheSaysClearedAndFreeingRemovesOnlyTheFinishedCopy() = runBlocking<Unit> {
        val (finished, _, _) = seedLocalData()
        showPrivacy()
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("Clear Browse cache") and isEnabled()).fetchSemanticsNodes().isNotEmpty()
        }
        val size = LocalStorageFootprint.formatted(scanner.cacheBytes())
        compose.onNodeWithContentDescription("Clear Browse cache").performClick()
        compose.onNodeWithText("Clear $size").performClick()
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("Cleared Browse cache")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithContentDescription("Cleared Browse cache").assertIsNotEnabled()
        assertTrue(cache.load().isEmpty())
        await("0 bytes")

        compose.onNodeWithContentDescription("Free… Downloads of finished works").performScrollTo().performClick()
        compose.onNodeWithText("Free 1 File").performClick()
        compose.waitUntil(15_000) { runBlocking { !files.workEpubExists(finished.id) } }
        compose.waitUntil(15_000) {
            compose.onAllNodes(hasContentDescription("Free… Downloads of finished works") and isNotEnabled())
                .fetchSemanticsNodes().isNotEmpty()
        }
    }

    // MARK: Repository undo (iOS WorkActionUndo.undoSoftDelete)

    @Test fun undoRestoresOnlyWorksStillInRecentlyDeleted() = runBlocking<Unit> {
        val (_, history, _) = seedLocalData()
        val other = works.upsert(history.copy(id = UUID.randomUUID().toString(), title = "Another history work",
            sourceUrl = "https://archiveofourown.org/works/4"))
        val ids = works.softDeleteHistoryOnlyWorks()
        assertEquals(setOf(history.id, other.id), ids.toSet())
        // One was restored by hand meanwhile; Undo leaves it as it is and brings the other back.
        works.restoreFromRecentlyDeleted(other.id)
        val restoredAt = works.getWork(other.id)!!.lastModifiedAt
        assertTrue(works.undoSoftDelete(ids))
        assertFalse(works.getWork(history.id)!!.isDeleted)
        assertEquals(restoredAt, works.getWork(other.id)!!.lastModifiedAt)
        // A second Undo finds nothing to do.
        assertFalse(works.undoSoftDelete(ids))
    }

    // MARK: About

    @Test fun settingsAboutIsTheAboutScreenWithAndroidRowsUnderTheLinks() {
        show { AboutScreen(onReportBug = {}, extraItems = { item { Text("Android extra") } }) }
        assertOrder("What's New", "Help & Feedback", "Legal Notices", "Android extra",
            "Kudos is a fan-made, open-source app. It is not affiliated with the Organization for " +
                "Transformative Works or Archive of Our Own.")
        reach("Legal Notices")
        compose.onNodeWithText("Legal Notices").performClick()
        await("Third-Party Notices")
    }
}
