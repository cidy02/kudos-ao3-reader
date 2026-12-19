package io.github.cidy02.kudos.reader

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.emptyPreferences
import androidx.lifecycle.viewModelScope
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import io.github.cidy02.kudos.network.ao3.writes.FakeAuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.success
import io.github.cidy02.kudos.network.ao3.writes.writeResource
import io.github.cidy02.kudos.works.WorkRepository
import java.nio.file.Files
import java.time.Instant
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filterIsInstance
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The end-of-work card's actions through the real ReaderViewModel and AO3WriteRepository, on a
 * fake AO3 transport with invented pages (iOS `AO3WorkActionsModel` as the end card uses it).
 */
@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ReaderEndCardActionsTest {
    private lateinit var database: KudosDatabase
    private lateinit var workRepository: WorkRepository
    private lateinit var fileStore: WorkFileStore
    private val directory = Files.createTempDirectory("kudos-reader-end-card-test").toFile()
    private val models = mutableListOf<ReaderViewModel>()
    private var clock = Instant.parse("2026-12-01T12:00:00Z")

    @Before
    fun setUp() {
        Dispatchers.setMain(UnconfinedTestDispatcher())
        val context = ApplicationProvider.getApplicationContext<Context>()
        database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries().build()
        fileStore = WorkFileStore(directory.toPath())
        workRepository = WorkRepository(database, fileStore)
    }

    @After
    fun tearDown() {
        runBlocking { models.forEach { it.viewModelScope.coroutineContext[Job]?.cancelAndJoin() } }
        database.close()
        Dispatchers.resetMain()
        directory.deleteRecursively()
    }

    private val current = SavedWork(
        id = "44444444-4444-4444-4444-444444444444",
        title = "The Tide Table", author = "Author", ao3WorkID = 123, hasEpub = true, chapters = "3/?"
    )

    private suspend fun open(
        client: FakeAuthenticatedClient,
        queues: ReadingQueueRepository? = null
    ): ReaderViewModel {
        workRepository.upsert(current)
        fileStore.writeWorkEpub(current.id, byteArrayOf(0x50, 0x4B, 0x03, 0x04))
        val preferences = object : DataStore<Preferences> {
            override val data = MutableStateFlow(emptyPreferences())
            override suspend fun updateData(transform: suspend (Preferences) -> Preferences): Preferences =
                transform(data.value).also { data.value = it }
        }
        val model = ReaderViewModel(
            repository = ReaderRepository(workRepository, fileStore, settingsProvider = { KudosSettings.Defaults }),
            readingLogService = ReadingLogService(database.readingLogDao()),
            settingsRepository = SettingsRepository(preferences),
            annotationRepository = AnnotationRepository(database.annotationDao(), database.syncTombstoneDao()),
            workId = current.id,
            writeRepository = AO3WriteRepository(client),
            readingQueueRepository = queues
        )
        models += model
        withTimeout(5_000) { model.state.filterIsInstance<ReaderUiState.Reading>().first() }
        return model
    }

    private suspend fun ReaderViewModel.settled(): ReaderEndCardState =
        withTimeout(5_000) { endCard.first { !it.ao3Working } }

    @Test
    fun subscribeFromTheEndCardSendsOneWriteAndThenKnowsTheAnswer() = runBlocking {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("""<div class="flash notice">You are now following Tide.</div>"""))
        )
        val model = open(client)
        // Nothing is read when the card appears: the state is unknown until a tap.
        assertNull(model.knownSubscribed())
        assertTrue(client.gets.isEmpty())

        model.toggleSubscribeFromEndCard()
        val card = withTimeout(5_000) { model.endCard.first { it.subscribed != null && !it.ao3Working } }

        assertEquals(true, card.subscribed)
        assertEquals(true, model.knownSubscribed())
        assertEquals(1, client.posts.size)
        assertEquals("https://archiveofourown.org/users/AO3_Reader/subscriptions", client.posts.single().url)

        // Another sign-in never inherits the answer (iOS `switchingAccountsNeverInheritsASubscribedAnswer`).
        client.currentGeneration = 2
        assertNull(model.knownSubscribed())
    }

    @Test
    fun bookmarkOpensTheComposerFilledFromAO3AndSendsNothingUntilSave() = runBlocking {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_bookmarked.html"))),
            postResults = emptyList()
        )
        val model = open(client)
        assertFalse(model.isBookmarkedOnAO3())

        model.startBookmarkFromEndCard()
        val card = withTimeout(5_000) { model.endCard.first { it.bookmarkComposer?.ready == true } }

        assertTrue(card.bookmarkComposer!!.isEdit)
        assertTrue(model.isBookmarkedOnAO3())
        assertEquals(1, client.gets.size)
        assertTrue(client.posts.isEmpty())

        // Closing sends nothing, and a second open reuses this session's answer without a read.
        model.closeBookmarkComposer()
        assertNull(model.endCard.value.bookmarkComposer)
        model.startBookmarkFromEndCard()
        assertEquals(true, model.endCard.value.bookmarkComposer?.ready)
        assertEquals(1, client.gets.size)
        assertTrue(client.posts.isEmpty())
    }

    @Test
    fun aSignedOutBookmarkOpensNothingAndSaysTheSessionExpired() = runBlocking {
        val client = FakeAuthenticatedClient(emptyList(), emptyList(), username = null)
        val model = open(client)

        model.startBookmarkFromEndCard()
        val card = model.settled()

        assertNull(card.bookmarkComposer)
        assertEquals("Your AO3 session expired. Log in again to continue.", model.writeMessage.value)
        assertTrue(client.gets.isEmpty())
        assertTrue(client.posts.isEmpty())
    }

    @Test
    fun reachingTheEndOffersTheNextUnfinishedWorkInItsQueue() = runBlocking {
        val queues = ReadingQueueRepository(database, clock = { clock.also { clock = clock.plusSeconds(1) } })
        val finished = SavedWork(title = "Read already", author = "B", isFinished = true)
        val next = SavedWork(title = "Harbour Lights", author = "C", wordCount = 10_000)
        workRepository.upsert(current)
        workRepository.upsert(finished)
        workRepository.upsert(next)
        val queue = queues.createQueue("Beach reads")
        listOf(current, finished, next).forEach { queues.addWork(queue.id, it.id, enqueueMissingEpub = false) }
        val model = open(FakeAuthenticatedClient(emptyList(), emptyList()), queues)
        model.setSpineCount(3)

        // Not at the end yet: nothing is looked up.
        model.onViewport(ReaderViewport(spineIndex = 1, page = 4, pageCount = 4))
        assertNull(model.endCard.value.upNext)

        model.onViewport(ReaderViewport(spineIndex = 2, page = 4, pageCount = 4))
        val card = withTimeout(5_000) { model.endCard.first { it.upNext != null } }
        assertEquals("Beach reads", card.upNext?.queueName)
        assertEquals(next.id, card.upNext?.nextWork?.id)
    }
}
