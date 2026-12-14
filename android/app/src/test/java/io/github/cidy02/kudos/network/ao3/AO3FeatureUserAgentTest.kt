package io.github.cidy02.kudos.network.ao3

import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The `feature=` User-Agent tag and the 3 s update-check spacing (iOS `AO3RequestDefaults`, `paceUpdateCheck`). */
class AO3FeatureUserAgentTest {
    // iOS AO3AuthService.swift `AO3AutomatedFeature`: same tokens and phrases on both apps.
    @Test fun featureTokensAndPhrasesMatchIos() {
        val expected = mapOf(
            AO3AutomatedFeature.RankTop100 to ("feature=rank-top-100" to "reader-requested pages 2-5"),
            AO3AutomatedFeature.QueueSourceCounts to ("feature=queue-source-counts" to "queue-open first-page counts"),
            AO3AutomatedFeature.FollowedTagFeeds to ("feature=followed-tag-feeds" to "followed-tag foreground feed checks"),
            AO3AutomatedFeature.SavedSeriesChecks to ("feature=saved-series-checks" to "weekly saved-series first-page checks"),
            AO3AutomatedFeature.UpdateChecks to ("feature=update-checks" to "home foreground work update checks"),
            AO3AutomatedFeature.UpdateSearch to ("feature=update-search" to "batched work update search"),
            AO3AutomatedFeature.HitCounts to ("feature=hit-counts" to "work-open hit counts"),
            AO3AutomatedFeature.FavoriteAuthorsSearch to
                ("feature=favorite-authors-search" to "batched favorite-author newest-work search")
        )
        assertEquals(AO3AutomatedFeature.entries.toSet(), expected.keys)
        for ((feature, tokenAndPhrase) in expected) {
            assertEquals(tokenAndPhrase.first, feature.token)
            assertEquals(tokenAndPhrase.second, feature.phrase)
        }
    }

    /** The tag wrapper must not change cancellation: a finished read is kept, and a cancel reaches the caller. */
    @Test fun featureScopeKeepsAFinishedAnswerAndPassesCancellationOn() = runTest {
        var tagged: AO3AutomatedFeature? = null
        var answer: String? = null
        var activeAfter = true
        val job = launch {
            answer = withAO3Feature(AO3AutomatedFeature.UpdateChecks) {
                tagged = currentAO3Feature()
                currentCoroutineContext()[Job]!!.cancel()
                "read"
            }
            activeAfter = currentCoroutineContext().isActive
        }
        job.join()
        assertEquals(AO3AutomatedFeature.UpdateChecks, tagged)
        assertEquals("read", answer)
        assertFalse(activeAfter)
        assertTrue(job.isCancelled)
    }

    // iOS `userAgent(feature:)`: the tag sits inside the KudosReader comment; nil is the plain UA.
    @Test fun featureUserAgentAppendsInsideTheKudosReaderComment() {
        assertEquals(AO3UserAgent.VALUE, AO3UserAgent.value(null))
        assertTrue(AO3UserAgent.VALUE.endsWith("(+https://github.com/cidy02/kudos-ao3-reader)"))
        assertEquals(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
                "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15 " +
                "KudosReader/${AO3UserAgent.APP_VERSION} (+https://github.com/cidy02/kudos-ao3-reader; " +
                "feature=update-checks; home foreground work update checks)",
            AO3UserAgent.value(AO3AutomatedFeature.UpdateChecks)
        )
    }

    @Test fun clientSendsThePlainUserAgentUnlessAFeatureIsNamed() = runTest {
        val stack = FakeAO3Stack()
        val client = stack.client()
        client.get("https://archiveofourown.org/works/1")
        withAO3Feature(AO3AutomatedFeature.UpdateSearch) { client.get("https://archiveofourown.org/works/2") }
        withAO3Feature(AO3AutomatedFeature.UpdateChecks) { client.getBytes("https://archiveofourown.org/works/3") }
        // A caller's own header never replaces the app's identity.
        client.get("https://archiveofourown.org/works/4", mapOf("User-Agent" to "something else"))

        assertEquals(
            listOf(
                AO3UserAgent.VALUE,
                AO3UserAgent.value(AO3AutomatedFeature.UpdateSearch),
                AO3UserAgent.value(AO3AutomatedFeature.UpdateChecks),
                AO3UserAgent.VALUE
            ),
            stack.sent.map { it.second }
        )
    }

    // iOS WorkUpdateCheckerTests.productionFetchSendsUpdateChecksUserAgentAndPacesThreeSecondsApart
    @Test fun updateCheckReadsStartThreeSecondsApartAndOtherReadsKeepTheShortGap() = runTest {
        val stack = FakeAO3Stack()
        val client = stack.client()
        withAO3Feature(AO3AutomatedFeature.UpdateSearch) { client.get("https://archiveofourown.org/works/search?a=1") }
        withAO3Feature(AO3AutomatedFeature.UpdateChecks) { client.get("https://archiveofourown.org/works/11") }
        withAO3Feature(AO3AutomatedFeature.UpdateChecks) { client.get("https://archiveofourown.org/works/12") }
        client.get("https://archiveofourown.org/works/13")

        assertEquals(listOf(0L, 3_000L, 6_000L, 6_600L), stack.sent.map { it.first })
    }

    @Test fun aMaintenanceHoldStopsAnUpdateCheckBeforeItsSpacingWait() = runTest {
        val stack = FakeAO3Stack()
        val client = stack.client()
        withAO3Feature(AO3AutomatedFeature.UpdateChecks) { client.get("https://archiveofourown.org/works/21") }
        client.holdForMaintenance()
        val held = withAO3Feature(AO3AutomatedFeature.UpdateChecks) { client.get("https://archiveofourown.org/works/22") }
        assertEquals(AO3Result.Failure(AO3Error.Maintenance), held)
        assertEquals(1, stack.sent.size)
        assertTrue("a held update check books no wait", stack.waits.delays.isEmpty())
    }
}

/**
 * An OkHttp stack that answers every call itself and never opens a connection, with a
 * virtual clock moved only by the coordinator's waits.
 */
internal class FakeAO3Stack(
    private val beforeWait: (Long) -> Unit = {},
    private val body: (String) -> Pair<Int, String> = { 200 to "<html></html>" }
) {
    class Clock : AO3Clock {
        @Volatile var now = 0L
        override fun nowMillis(): Long = now
    }

    class Waits(private val clock: Clock, private val beforeWait: (Long) -> Unit) : AO3Delay {
        val delays = mutableListOf<Long>()
        override suspend fun delay(millis: Long) {
            beforeWait(millis)
            delays += millis
            clock.now += millis
        }
    }

    val clock = Clock()
    val waits = Waits(clock, beforeWait)

    /** (virtual start time, User-Agent) for each call, plus its address in [urls]. */
    val sent = mutableListOf<Pair<Long, String>>()
    val urls = mutableListOf<String>()

    private val okHttp = OkHttpClient.Builder()
        .addInterceptor { chain ->
            val request = chain.request()
            synchronized(this) {
                sent += clock.now to request.header("User-Agent").orEmpty()
                urls += request.url.toString()
            }
            val (code, text) = body(request.url.toString())
            Response.Builder()
                .request(request)
                .protocol(Protocol.HTTP_1_1)
                .code(code)
                .message("fake")
                .body(text.toResponseBody())
                .build()
        }
        .build()

    fun client(config: AO3NetworkConfig = AO3NetworkConfig()): OkHttpAO3Client =
        OkHttpAO3Client(
            okHttpClient = okHttp,
            config = config,
            coordinator = AO3RequestCoordinator(config, clock, waits, notice = {}),
            delay = waits
        )
}
