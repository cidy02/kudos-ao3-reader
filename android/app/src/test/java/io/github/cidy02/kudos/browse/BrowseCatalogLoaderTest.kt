package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.network.ao3.AO3Client
import io.github.cidy02.kudos.network.ao3.AO3Clock
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3NetworkConfig
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.OkHttpAO3Client
import io.github.cidy02.kudos.network.ao3.browse.AO3BrowseRepository
import io.github.cidy02.kudos.network.ao3.browse.AO3Fandom
import io.github.cidy02.kudos.network.ao3.browse.AO3MediaCategory
import io.github.cidy02.kudos.network.ao3.browse.FandomCatalogCache
import io.github.cidy02.kudos.network.ao3.search.AO3SearchRepository
import java.nio.file.Files
import java.nio.file.Path
import java.time.Duration
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

private fun loaderFixture(path: String): String {
    val stream = BrowseCatalogLoaderTest::class.java.classLoader!!.getResourceAsStream(path)
        ?: error("Missing fixture: $path")
    return stream.bufferedReader().use { it.readText() }
}

/** Answers locally; records every read and every pull's hold lift, in order. Never reaches AO3. */
private class LoaderFakeClient(
    private val responder: suspend (String) -> AO3Result<AO3HttpResponse>
) : AO3Client {
    val events = mutableListOf<String>()
    val requestedUrls = mutableListOf<String>()

    override fun invalidateCachedResponses() {
        events += "invalidate"
    }

    override suspend fun get(url: String, headers: Map<String, String>): AO3Result<AO3HttpResponse> {
        events += url
        requestedUrls += url
        return responder(url)
    }
}

private fun page(body: String): AO3Result<AO3HttpResponse> = AO3Result.Success(
    AO3HttpResponse(url = "https://archiveofourown.org/x", statusCode = 200, headers = emptyMap(), body = body)
)

private const val MEDIA_INDEX = "https://archiveofourown.org/media"

/**
 * FIND-4: the Browse root's pull to refresh. Mirrors iOS `MediaBrowserView.refresh()` with
 * `FandomCatalog.refresh` / `loadMissing` (no iOS unit test covers the view's refresh; the
 * catalog's staleness rule is `FandomCatalogCacheTests.stalenessHonorsMaxAge`, and the hold lift
 * is `AO3MaintenanceTests` "a pull to refresh lifts the hold").
 */
class BrowseCatalogLoaderTest {
    private val directories = mutableListOf<Path>()

    @After fun cleanUp() {
        directories.forEach { it.toFile().deleteRecursively() }
    }

    private fun cache(): FandomCatalogCache =
        FandomCatalogCache(Files.createTempDirectory("find4-catalog").also { directories.add(it) })

    private fun category(name: String) = AO3MediaCategory(name, "/media/$name/fandoms")

    private fun repository(client: AO3Client, cache: FandomCatalogCache?, nowMillis: Long = 0L) =
        AO3BrowseRepository(
            client = client,
            searchRepository = AO3SearchRepository(client),
            cache = cache,
            clock = AO3Clock { nowMillis },
            demoActive = { false }
        )

    private fun mediaIndexAnd(fandoms: (String) -> AO3Result<AO3HttpResponse>): suspend (String) -> AO3Result<AO3HttpResponse> = { url ->
        if (url == MEDIA_INDEX) page(loaderFixture("ao3/browse/categories.html")) else fandoms(url)
    }

    @Test fun aPullLiftsTheHoldBeforeItReadsTheMediaIndex() = runTest {
        val client = LoaderFakeClient(mediaIndexAnd { page(loaderFixture("ao3/browse/fandom_list.html")) })
        val loader = BrowseCatalogLoader(repository(client, cache()))

        loader.refreshRoot(emptyList(), { emptySet() }, { emptySet() }, {}, { _, _ -> })

        assertEquals("invalidate", client.events.first())
        assertEquals(MEDIA_INDEX, client.events[1])
    }

    @Test fun aPullAsksAgainForTheVisibleCategoriesPastAFreshCatalog() = runTest {
        // The fixture's two categories are "Anime & Manga" and "TV Shows"; both lists are fresh.
        val cache = cache()
        cache.save(mapOf(
            "Anime & Manga" to FandomCatalogCache.Entry(listOf(AO3Fandom("Old Anime")), 0L),
            "TV Shows" to FandomCatalogCache.Entry(listOf(AO3Fandom("Old TV")), 0L)
        ))
        val client = LoaderFakeClient(mediaIndexAnd { page(loaderFixture("ao3/browse/fandom_list.html")) })
        val loaded = mutableMapOf<String, List<String>>()
        var shown: List<AO3MediaCategory>? = null

        val error = BrowseCatalogLoader(repository(client, cache)).refreshRoot(
            categoriesOnScreen = emptyList(),
            visibleNames = { setOf("TV Shows", "open-website") },
            listedNames = { setOf("Anime & Manga", "TV Shows") },
            onCategories = { shown = it },
            onLoaded = { name, list -> loaded[name] = list.map { it.name } }
        )

        assertNull(error)
        assertEquals(listOf("Anime & Manga", "TV Shows"), shown?.map { it.name })
        // Only the visible category is asked again, though its list is fresh; the other card keeps
        // its list without a request.
        assertEquals(listOf(MEDIA_INDEX, "https://archiveofourown.org/media/TV%20Shows/fandoms"), client.requestedUrls)
        assertEquals(setOf("TV Shows"), loaded.keys)
        assertEquals(listOf("Naruto", "Bleach", "Example Fandom"), loaded["TV Shows"])
        assertEquals(listOf("Old Anime"), cache.load()["Anime & Manga"]?.fandoms?.map { it.name })
        assertTrue(cache.load()["TV Shows"]!!.fandoms.none { it.name == "Old TV" })
    }

    @Test fun withNoCategoryVisibleThePullRefreshesTheFirstFour() {
        val loaded = (1..6).map { category("C$it") }
        assertEquals(listOf("C1", "C2", "C3", "C4"), BrowseCatalogLoader.categoriesToRefresh(loaded, emptySet()).map { it.name })
        assertEquals(listOf("C1", "C2", "C3", "C4"), BrowseCatalogLoader.categoriesToRefresh(loaded, setOf("jump-back-in")).map { it.name })
        // Visible ones keep the media index's order.
        assertEquals(listOf("C2", "C5"), BrowseCatalogLoader.categoriesToRefresh(loaded, setOf("C5", "C2")).map { it.name })
    }

    @Test fun aFailedPullKeepsTheCategoriesOnScreen() = runTest {
        val client = LoaderFakeClient { AO3Result.Failure(AO3Error.Maintenance) }
        var shown = false
        val error = BrowseCatalogLoader(repository(client, cache())).refreshRoot(
            categoriesOnScreen = listOf(category("Books")),
            visibleNames = { setOf("Books") },
            listedNames = { emptySet() },
            onCategories = { shown = true },
            onLoaded = { _, _ -> shown = true }
        )
        assertNull("the categories on screen stay; no error replaces them", error)
        assertEquals(false, shown)
        assertEquals(listOf("invalidate", MEDIA_INDEX), client.events)
    }

    @Test fun aFailedPullWithNothingOnScreenShowsTheError() = runTest {
        val client = LoaderFakeClient { AO3Result.Failure(AO3Error.Forbidden) }
        val error = BrowseCatalogLoader(repository(client, cache())).refreshRoot(
            emptyList(), { emptySet() }, { emptySet() }, {}, { _, _ -> }
        )
        assertEquals(AO3Error.Forbidden, error)
    }

    @Test fun aCategoryWhoseRefreshFailsKeepsItsList() = runTest {
        val cache = cache()
        cache.save(mapOf("TV Shows" to FandomCatalogCache.Entry(listOf(AO3Fandom("Kept")), 0L)))
        val client = LoaderFakeClient(mediaIndexAnd { AO3Result.Failure(AO3Error.Network("offline")) })
        val loaded = mutableListOf<String>()
        BrowseCatalogLoader(repository(client, cache)).refreshRoot(
            emptyList(), { setOf("TV Shows") }, { setOf("Anime & Manga", "TV Shows") }, {}, { name, _ -> loaded += name }
        )
        assertTrue(loaded.isEmpty())
        assertEquals(listOf("Kept"), cache.load()["TV Shows"]?.fandoms?.map { it.name })
    }

    @Test fun aCardWithoutAListIsLoadedAsOnFirstOpenAfterThePull() = runTest {
        // "Anime & Manga" never loaded (its first read failed), and is off screen. Its cached list
        // is stale, so it is read once; a fresh one would be served without a request.
        val eightDays = Duration.ofDays(8).toMillis()
        val cache = cache()
        cache.save(mapOf("Anime & Manga" to FandomCatalogCache.Entry(listOf(AO3Fandom("Stale")), 0L)))
        val client = LoaderFakeClient(mediaIndexAnd { page(loaderFixture("ao3/browse/fandom_list.html")) })
        val loaded = mutableListOf<String>()
        BrowseCatalogLoader(repository(client, cache, nowMillis = eightDays)).refreshRoot(
            emptyList(), { setOf("TV Shows") }, { setOf("TV Shows") }, {}, { name, _ -> loaded += name }
        )
        assertEquals(listOf("TV Shows", "Anime & Manga"), loaded)
        assertEquals(3, client.requestedUrls.size)

        val fresh = LoaderFakeClient(mediaIndexAnd { page(loaderFixture("ao3/browse/fandom_list.html")) })
        val freshLoaded = mutableListOf<String>()
        BrowseCatalogLoader(repository(fresh, cache, nowMillis = eightDays)).refreshRoot(
            emptyList(), { setOf("TV Shows") }, { setOf("TV Shows") }, {}, { name, _ -> freshLoaded += name }
        )
        // Now fresh on disk: served for the card without asking AO3.
        assertEquals(listOf("TV Shows", "Anime & Manga"), freshLoaded)
        assertEquals(2, fresh.requestedUrls.size)
    }

    @Test fun firstOpenReadsOnlyMissingOrStaleCategories() = runTest {
        // iOS `loadMissing(for:)`.
        val eightDays = Duration.ofDays(8).toMillis()
        val cache = cache()
        cache.save(mapOf(
            "Fresh" to FandomCatalogCache.Entry(listOf(AO3Fandom("F")), eightDays),
            "Stale" to FandomCatalogCache.Entry(listOf(AO3Fandom("S")), 0L)
        ))
        val client = LoaderFakeClient { page(loaderFixture("ao3/browse/fandom_list.html")) }
        val loaded = mutableMapOf<String, Int>()
        BrowseCatalogLoader(repository(client, cache, nowMillis = eightDays)).loadMissing(
            listOf(category("Fresh"), category("Stale"), category("Missing"))
        ) { name, list -> loaded[name] = list.size }
        assertEquals(setOf("Fresh", "Stale", "Missing"), loaded.keys)
        assertEquals(1, loaded["Fresh"])
        assertEquals(
            listOf("https://archiveofourown.org/media/Stale/fandoms", "https://archiveofourown.org/media/Missing/fandoms"),
            client.requestedUrls.sorted().reversed()
        )
    }

    @Test fun aCategoryAlreadyBeingReadIsNotAskedForTwice() = runTest {
        val gate = CompletableDeferred<Unit>()
        val client = LoaderFakeClient { url ->
            if (url.endsWith("/Slow/fandoms")) gate.await()
            page(loaderFixture("ao3/browse/fandom_list.html"))
        }
        val loader = BrowseCatalogLoader(repository(client, cache = null))
        val first = launch { loader.loadMissing(listOf(category("Slow"))) { _, _ -> } }
        runCurrent()
        assertEquals(1, client.requestedUrls.size)

        loader.refresh(listOf(category("Slow"), category("Other"))) { _, _ -> }
        assertEquals(listOf("/media/Slow/fandoms", "/media/Other/fandoms"),
            client.requestedUrls.map { it.removePrefix("https://archiveofourown.org") })

        gate.complete(Unit)
        first.join()
        // Once the first read is done, a later pull may ask for it again.
        loader.refresh(listOf(category("Slow"))) { _, _ -> }
        assertEquals(3, client.requestedUrls.size)
    }

    @Test fun leavingBrowseFreesEveryCategoryThePassHeld() = runTest {
        val gate = CompletableDeferred<Unit>()
        val client = LoaderFakeClient { gate.await(); page(loaderFixture("ao3/browse/fandom_list.html")) }
        val loader = BrowseCatalogLoader(repository(client, cache = null), width = 1)
        val pass = launch { loader.loadMissing(listOf(category("A"), category("B"))) { _, _ -> } }
        runCurrent()
        assertEquals(1, client.requestedUrls.size)
        pass.cancel()
        pass.join()

        gate.complete(Unit)
        loader.refresh(listOf(category("A"), category("B"))) { _, _ -> }
        assertEquals(3, client.requestedUrls.size)
    }

    @Test fun atMostTwoCategoryPagesAreReadAtOnce() = runTest {
        val gate = CompletableDeferred<Unit>()
        var running = 0
        var most = 0
        val client = LoaderFakeClient {
            running++
            most = maxOf(most, running)
            gate.await()
            running--
            page(loaderFixture("ao3/browse/fandom_list.html"))
        }
        val loader = BrowseCatalogLoader(repository(client, cache = null))
        val pass = async { loader.refresh((1..5).map { category("C$it") }) { _, _ -> } }
        runCurrent()
        assertEquals(2, most)
        gate.complete(Unit)
        pass.await()
        assertEquals(5, client.requestedUrls.size)
        assertEquals(2, most)
    }

    /**
     * Review round 1, P3-1: the limit is the loader's, not each pass's. A pull's [refresh] that
     * starts while the first open's [loadMissing] is still reading waits for the same two
     * permits (four pages at once with a gate per pass).
     */
    @Test fun twoPassesAtOnceStillReadAtMostTwoCategoryPages() = runTest {
        val gate = CompletableDeferred<Unit>()
        var running = 0
        var most = 0
        val client = LoaderFakeClient {
            running++
            most = maxOf(most, running)
            gate.await()
            running--
            page(loaderFixture("ao3/browse/fandom_list.html"))
        }
        val loader = BrowseCatalogLoader(repository(client, cache = null))
        val firstOpen = async { loader.loadMissing((1..3).map { category("Open$it") }) { _, _ -> } }
        runCurrent()
        val pull = async { loader.refresh((1..3).map { category("Pull$it") }) { _, _ -> } }
        runCurrent()
        assertEquals(2, most)
        assertEquals(2, client.requestedUrls.size)
        gate.complete(Unit)
        firstOpen.await()
        pull.await()
        assertEquals(6, client.requestedUrls.size)
        assertEquals(2, most)
    }

    @Test fun aCategoryWithNoFandomIndexIsNeverAsked() = runTest {
        val client = LoaderFakeClient { page("") }
        BrowseCatalogLoader(repository(client, cache = null))
            .refresh(listOf(AO3MediaCategory("Uncategorized", ""))) { _, _ -> }
        assertTrue(client.requestedUrls.isEmpty())
    }

    /**
     * End to end through the real client: during AO3's maintenance hold every read fails fast
     * without a request; the Browse pull lifts it for one probe. Answered by a local interceptor.
     */
    @Test fun thePullProbesAO3DuringAMaintenanceHold() = runTest {
        var calls = 0
        var maintenance = true
        val okHttp = OkHttpClient.Builder().addInterceptor { chain ->
            calls++
            val html = if (maintenance) loaderFixture("ao3/maintenance.html") else loaderFixture("ao3/browse/categories.html")
            Response.Builder()
                .request(chain.request())
                .protocol(Protocol.HTTP_1_1)
                .code(if (maintenance) 418 else 200)
                .message("local")
                .body(html.toResponseBody("text/html".toMediaType()))
                .build()
        }.build()
        val client = OkHttpAO3Client(
            okHttpClient = okHttp,
            config = AO3NetworkConfig(maxRetries = 0, minDelayBetweenRequestsMillis = 0)
        )
        val repository = repository(client, cache())
        assertEquals(AO3Result.Failure(AO3Error.Maintenance), repository.categories())
        assertEquals(1, calls)
        assertEquals(AO3Result.Failure(AO3Error.Maintenance), repository.categories())
        assertEquals("held: no request", 1, calls)

        maintenance = false
        var shown: List<AO3MediaCategory>? = null
        val error = BrowseCatalogLoader(repository).refreshRoot(
            emptyList(), { emptySet() }, { setOf("Anime & Manga", "TV Shows") }, { shown = it }, { _, _ -> }
        )
        assertNull(error)
        assertEquals(listOf("Anime & Manga", "TV Shows"), shown?.map { it.name })
    }
}
