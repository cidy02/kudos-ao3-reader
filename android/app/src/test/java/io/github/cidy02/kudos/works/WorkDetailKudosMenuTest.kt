package io.github.cidy02.kudos.works

import android.app.Application
import android.content.Context
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import io.github.cidy02.kudos.app.LocalPushedShellChrome
import io.github.cidy02.kudos.app.PushedShellChrome
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.local.KudosDatabase
import io.github.cidy02.kudos.files.WorkFileStore
import io.github.cidy02.kudos.library.ReadingQueueRepository
import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.series.AO3SeriesRepository
import io.github.cidy02.kudos.network.ao3.work.AO3EpubDownloader
import io.github.cidy02.kudos.network.ao3.work.AO3WorkMetadataRepository
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import java.util.Collections
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * WORK-1: iOS `AO3WorkActionsMenu` disables Kudos once given ("Kudos Given"), so a second tap
 * can never post again. Every AO3 answer is a fake; nothing reaches AO3.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class, qualifiers = "w411dp-h1200dp")
class WorkDetailKudosMenuTest {
    @get:Rule val compose = createComposeRule()

    private class SignedInWrites : AO3AuthenticatedClient {
        val gets: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val posts: MutableList<String> = Collections.synchronizedList(mutableListOf())
        override fun username(): String = "Reader"
        override fun sessionGeneration(): Int = 1
        override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
            gets += url
            return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), """
                <html><head><meta name="csrf-token" content="fake-token"></head><body class="logged-in">
                  <form action="/users/Reader/subscriptions" method="post"><input type="submit" value="Subscribe"></form>
                  <form action="/works/123/bookmarks" method="post"></form>
                </body></html>
            """))
        }
        override suspend fun postAuthenticated(
            url: String, formFields: List<Pair<String, String>>, headers: Map<String, String>
        ): AO3Result<AO3HttpResponse> {
            posts += url
            return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), "ok"))
        }
    }

    private fun withWorkDetail(work: SavedWork, writes: SignedInWrites, block: (WorkRepository) -> Unit) {
        val context = ApplicationProvider.getApplicationContext<Context>()
        val database = Room.inMemoryDatabaseBuilder(context, KudosDatabase::class.java)
            .allowMainThreadQueries().build()
        val store = WorkFileStore(java.nio.file.Files.createTempDirectory("kudos-menu").toFile().toPath())
        val offline = object : AO3Client {
            override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> =
                error("Unexpected network request: $url")
        }
        val repository = WorkRepository(database, store)
        val importer = WorkImporter(repository, AO3WorkMetadataRepository(offline), AO3EpubDownloader(offline),
            store, context.cacheDir)
        val series = AO3SeriesRepository(offline)
        val chrome = PushedShellChrome()
        var showing by mutableStateOf(true)
        try {
            runBlocking { repository.upsert(work) }
            compose.setContent {
                MaterialTheme {
                    CompositionLocalProvider(LocalPushedShellChrome provides chrome) {
                        if (showing) Column {
                            Row { chrome.trailingContent?.invoke(this) }
                            WorkDetailScreen(
                                source = WorkDetailSource.LocalWork(work.id),
                                workRepository = repository,
                                workImporter = importer,
                                downloadQueue = DownloadQueue(importer, repository, series),
                                writeRepository = AO3WriteRepository(writes),
                                readingQueueRepository = ReadingQueueRepository(database),
                                seriesRepository = series,
                                onLogin = {}, onOpenComments = {}, onOpenReader = { true }
                            )
                        }
                    }
                }
            }
            compose.waitUntil(5_000) { compose.onAllNodesWithText(work.title).fetchSemanticsNodes().isNotEmpty() }
            block(repository)
        } finally {
            compose.runOnIdle { showing = false }
            compose.waitForIdle()
            database.close()
        }
    }

    @Test fun kudosIsDisabledOnceGivenAndASecondTapCannotPostAgain() {
        val work = SavedWork(title = "Kudos Menu Work", author = "A", sourceUrl = "https://archiveofourown.org/works/123")
        val writes = SignedInWrites()
        withWorkDetail(work, writes) { repository ->
            compose.onNodeWithContentDescription("More actions").performClick()
            compose.onNodeWithText("Give Kudos").performScrollTo().assertIsEnabled().performClick()
            compose.waitUntil(5_000) { writes.posts.size == 1 && runBlocking { repository.getWork(work.id) }?.hasGivenKudos == true }

            compose.onNodeWithContentDescription("More actions").performClick()
            compose.waitUntil(5_000) { compose.onAllNodesWithText("Kudos Given").fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithText("Kudos Given").performScrollTo().assertIsNotEnabled().performClick()
            compose.waitForIdle()
            assertEquals(listOf("https://archiveofourown.org/kudos.js"), writes.posts.toList())
        }
    }

    @Test fun aWorkAlreadyGivenKudosOffersNoKudosTap() {
        val work = SavedWork(title = "Given Work", author = "A", sourceUrl = "https://archiveofourown.org/works/123",
            hasGivenKudos = true)
        val writes = SignedInWrites()
        withWorkDetail(work, writes) {
            compose.onNodeWithContentDescription("More actions").performClick()
            compose.onNodeWithText("Kudos Given").performScrollTo().assertIsNotEnabled()
            compose.onNodeWithText("Give Kudos").assertDoesNotExist()
            compose.waitForIdle()
            assertTrue(writes.posts.isEmpty())
        }
    }
}
