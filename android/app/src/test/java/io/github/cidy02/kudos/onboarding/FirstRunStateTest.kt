package io.github.cidy02.kudos.onboarding

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.support.ChangelogEntry
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import androidx.compose.ui.graphics.Color
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class FirstRunStateTest {
    private val preferences = object : DataStore<Preferences> {
        override val data = MutableStateFlow(emptyPreferences())
        override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
            transform(data.value).also { data.value = it }
    }
    private val store = SettingsRepository(preferences)
    private val releases = listOf(
        ChangelogEntry("3.0", "Third"), ChangelogEntry("2.0", "Second"), ChangelogEntry("1.0", "First")
    )

    @Test
    fun welcomeThenOptionalSyncAndTemporarySkipReappearsNextLaunch() = runBlocking {
        var state = store.firstRunState.first()
        assertFalse(state.welcomeCompleted)
        assertFalse(state.showsSync(false))
        store.setHasCompletedOnboarding(true)
        state = store.firstRunState.first()
        assertTrue(state.welcomeCompleted)
        assertTrue(state.showsSync(false))
        // Unticked Not Now makes no store writes; only the session flag changes.
        assertFalse(state.showsSync(true))
        val nextLaunch = SettingsRepository(preferences).firstRunState.first()
        assertTrue(nextLaunch.showsSync(false))
        assertFalse(nextLaunch.syncConfigured)
        assertFalse(nextLaunch.syncPermanentlyDismissed)
    }

    @Test
    fun permanentSkipAndSuccessfulSetupSurviveRelaunch() = runBlocking {
        store.setHasCompletedOnboarding(true)
        store.setHasPermanentlyDismissedSyncFolderOnboarding(true)
        assertFalse(SettingsRepository(preferences).firstRunState.first().showsSync(false))
        store.setHasPermanentlyDismissedSyncFolderOnboarding(false)
        store.setHasConfiguredSyncFolder(true)
        assertFalse(SettingsRepository(preferences).firstRunState.first().showsSync(false))
        // Disconnecting does not undo the historic configured flag.
        store.updateSyncIsEnabled(false)
        store.updateSyncFolderUri(null)
        assertFalse(store.firstRunState.first().showsSync(false))
    }

    @Test
    fun folderConnectedInSettingsSuppressesOfferWithoutHistoricFlag() = runBlocking {
        store.setHasCompletedOnboarding(true)
        store.updateSyncFolderUri("content://example/tree/library")
        assertTrue(store.firstRunState.first().showsSync(false))
        store.updateSyncIsEnabled(true)
        val state = store.firstRunState.first()
        assertFalse(state.syncConfigured)
        assertTrue(state.syncConnected)
        assertFalse(state.showsSync(false))
    }

    @Test
    fun firstChangelogReadSeedsVersionWithoutShowingNotes() = runBlocking {
        assertNull(store.lastSeenChangelogVersion.first())
        assertEquals(emptyList<ChangelogEntry>(), store.unseenChangelogEntries("1.0", releases))
        assertEquals("1.0", store.lastSeenChangelogVersion.first())
        assertEquals(emptyList<ChangelogEntry>(), store.unseenChangelogEntries("1.0", releases))
    }

    @Test
    fun updateShowsUnseenNewestFirstAndOnlyDoneRemembersVersion() = runBlocking {
        store.markChangelogSeen("1.0")
        assertEquals(releases.take(2), store.unseenChangelogEntries("3.0", releases))
        // Dismiss/Back only drops the UI list, without markChangelogSeen.
        assertEquals("1.0", store.lastSeenChangelogVersion.first())
        assertEquals(releases.take(2),
            SettingsRepository(preferences).unseenChangelogEntries("3.0", releases))
        store.markChangelogSeen("3.0")
        assertEquals(emptyList<ChangelogEntry>(),
            SettingsRepository(preferences).unseenChangelogEntries("3.0", releases))
    }

    @Test
    fun unknownPreviousVersionShowsAllAndNoNewerEntryShowsNothing() = runBlocking {
        store.markChangelogSeen("old-with-no-entry")
        assertEquals(releases, store.unseenChangelogEntries("3.0", releases))
        store.markChangelogSeen("3.0")
        assertEquals(emptyList<ChangelogEntry>(), store.unseenChangelogEntries("3.1", releases))
        // iOS also leaves lastSeen untouched if a build has no newer entry.
        assertEquals("3.0", store.lastSeenChangelogVersion.first())
    }

    @Test
    fun replacingBackupSettingsDoesNotResetWelcomeSkipOrSeenVersion() = runBlocking {
        store.setHasCompletedOnboarding(true)
        store.setHasPermanentlyDismissedSyncFolderOnboarding(true)
        store.markChangelogSeen("3.0")
        store.replaceAll(KudosSettings.Defaults)
        val state = store.firstRunState.first()
        assertTrue(state.welcomeCompleted)
        assertTrue(state.syncPermanentlyDismissed)
        assertEquals("3.0", store.lastSeenChangelogVersion.first())
    }

    /** iOS `SystemBoardCopyTests.welcomeDescribesTheRunningPlatform` (SHELL-7), adapted for Android. */
    @Test
    fun welcomeCopyIsIOSWordingWithAndroidDeviceAndLock() {
        assertEquals("Welcome to", WelcomeBoardCopy.TITLE_LEAD)
        assertEquals("Kudos", WelcomeBoardCopy.TITLE_NAME)
        assertEquals(
            listOf("Read anywhere", "All of AO3, native", "Yours, on this device"),
            WelcomeBoardCopy.points.map { it.title }
        )
        assertEquals("Download works and read them offline, with themes, fonts and Read Aloud.",
            WelcomeBoardCopy.points[0].message)
        assertEquals("Search, browse fandoms, leave kudos and comments, and keep up with subscriptions.",
            WelcomeBoardCopy.points[1].message)
        // iOS: "...stay on your iPhone. Mature works can hide behind Face ID."
        assertEquals("Your library, queues and history stay on your device. " +
            "Mature works can hide behind device unlock.", WelcomeBoardCopy.points[2].message)
        // The strapline moved from under the title to the footer, with the disclaimer.
        assertEquals("Free to use · Ad-free · Built by fans. " +
            "Kudos is open source and not affiliated with the OTW or AO3.", WelcomeBoardCopy.FOOTER)
        WelcomeBoardCopy.points.forEach { point ->
            assertFalse("No Face ID or iPhone on Android: ${point.message}",
                point.message.contains("Face ID") || point.message.contains("iPhone"))
        }
        val title = WelcomeBoardCopy.title(Color.Black, Color.Red)
        assertEquals("Welcome to\nKudos", title.text)
        val kudos = title.spanStyles.single { title.text.substring(it.start, it.end) == "Kudos" }
        assertEquals(Color.Red, kudos.item.color)
    }

    /** iOS `SystemBoardCopyTests.syncOnboardingOneTapDismissWritesExistingPreference` (copy part). */
    @Test
    fun syncOnboardingRowsAreIOSSentenceCaseWithTheAndroidPicker() {
        assertEquals(
            listOf("Choose a folder", "Works fully offline", "Changes take a moment", "More than one device?"),
            SyncOnboardingBoardCopy.points.map { it.title }
        )
        // Sentence case: only the first letter of each title is upper case (iOS SyncOnboardingBoardCopy).
        SyncOnboardingBoardCopy.points.forEach { point ->
            assertTrue(point.title, point.title.drop(1).none { it.isUpperCase() })
        }
        val folder = SyncOnboardingBoardCopy.points[0].message
        assertTrue(folder.contains("system folder picker"))
        assertTrue(folder.contains("a second copy of your library"))
        assertFalse(folder.contains("iCloud") || folder.contains("Apple"))
        assertEquals("Skip this and Kudos still works; nothing needs the internet.",
            SyncOnboardingBoardCopy.points[1].message)
        assertEquals("Kudos saves the same file as a backup. Updates are not instant.",
            SyncOnboardingBoardCopy.points[2].message)
        assertEquals("Point each one at the same folder, then pair them in Settings.",
            SyncOnboardingBoardCopy.points[3].message)
        assertEquals("Optional. You can set this up any time in Settings.", SyncOnboardingBoardCopy.SUBTITLE)
        assertEquals("Protect Your Library", SyncOnboardingBoardCopy.TITLE)
    }

    /** iOS `SyncFolderOnboardingView.iconBlue` / `heroTileFill`. */
    @Test
    fun syncOnboardingBlueFollowsTheThemesScheme() {
        assertEquals(Color(0xFF007AFF), SyncOnboardingBoardCopy.iconBlue(ReaderTheme.Light))
        assertEquals(Color(0xFF007AFF), SyncOnboardingBoardCopy.iconBlue(ReaderTheme.Sepia))
        assertEquals(Color(0xFF0A84FF), SyncOnboardingBoardCopy.iconBlue(ReaderTheme.Dark))
        assertEquals(Color(0xFF0A84FF), SyncOnboardingBoardCopy.iconBlue(ReaderTheme.Oled))
        assertEquals(Color(0xFFE5F1FF), SyncOnboardingBoardCopy.heroTileFill(ReaderTheme.Light))
        assertEquals(Color(0xFF0A84FF).copy(alpha = 0.18f), SyncOnboardingBoardCopy.heroTileFill(ReaderTheme.Oled))
    }

    @Test
    fun allPreviewRoutesRequireDebugAndDemoAndResolveTheirScreen() {
        val routes = mapOf(
            "nav:welcome" to FirstRunDemoScreen.Welcome,
            "nav:sync-onboarding" to FirstRunDemoScreen.SyncOnboarding,
            "nav:whats-new" to FirstRunDemoScreen.WhatsNew,
            "nav:login" to FirstRunDemoScreen.Login
        )
        routes.forEach { (route, screen) ->
            assertEquals(screen, firstRunDemoScreen(route, debug = true, demo = true))
            assertNull(firstRunDemoScreen(route, debug = false, demo = true))
            assertNull(firstRunDemoScreen(route, debug = true, demo = false))
        }
        assertNull(firstRunDemoScreen("nav:library", debug = true, demo = true))
        assertNull(firstRunDemoScreen(null, debug = true, demo = true))
    }
}
