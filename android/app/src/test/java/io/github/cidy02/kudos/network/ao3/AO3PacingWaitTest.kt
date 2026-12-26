package io.github.cidy02.kudos.network.ao3

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * WORK-16: the read-only pacing signal behind Work Detail's "Waiting on AO3…" line, mirroring the
 * "AO3 pacing signal (no network)" tests in iOS `KudosTests/SkeletonHandoffTests.swift`. The
 * coordinator's clock and wait are fakes; the HTTP stack answers from an interceptor and never
 * opens a connection.
 */
@OptIn(ExperimentalCoroutinesApi::class)
class AO3PacingWaitTest {
    private class Clock(var now: Long = 0L) : AO3Clock {
        override fun nowMillis(): Long = now
    }

    /** A coordinator whose next start is already booked, so the next request has to wait. */
    private suspend fun bookedCoordinator(hub: AO3PacingWaitHub, delay: AO3Delay): AO3RequestCoordinator {
        val coordinator = AO3RequestCoordinator(
            config = AO3NetworkConfig(minDelayBetweenRequestsMillis = 2_000),
            clock = Clock(),
            delay = delay,
            notice = {},
            pacingWait = hub
        )
        coordinator.coordinate { }
        return coordinator
    }

    // iOS scopedPaceHoldIsVisibleOnlyWhileThatRequestSleeps
    @Test fun scopedWaitIsVisibleOnlyWhileThatRequestWaits() = runTest {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        val other = AO3PacingWaitToken(hub)
        var slept = false
        val coordinator = bookedCoordinator(hub) {
            slept = true
            assertTrue(hub.isWaiting(screen.id))
            assertFalse(hub.isWaiting(other.id))
        }
        screen.scoped { coordinator.coordinate { } }
        assertTrue(slept)
        assertFalse(hub.isWaiting(screen.id))
        assertFalse(screen.refresh())
        assertFalse(other.refresh())
    }

    // iOS paceWithoutAWaitDoesNotHoldTheToken
    @Test fun aFreeSlotDoesNotHoldTheToken() = runTest {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        val coordinator = AO3RequestCoordinator(
            clock = Clock(), delay = { fail("paced when the slot was already free") }, notice = {}, pacingWait = hub
        )
        screen.scoped { coordinator.coordinate { } }
        assertFalse(screen.refresh())
        assertFalse(hub.isWaiting(screen.id))
    }

    // iOS joinedFetchLightsTheWaitingLineWhileThatRequestSleeps (hub half)
    @Test fun aWatcherOfTheWaitingFetchLightsAndAStrangerDoesNot() = runTest {
        val hub = AO3PacingWaitHub()
        val primary = AO3PacingWaitToken(hub)
        val joiner = AO3PacingWaitToken(hub)
        val key = "https://example.invalid/works/123?view_adult=true"
        val otherKey = "$key|other-session"
        val late = hub.allocate()
        hub.watch(key, joiner.id)
        val coordinator = bookedCoordinator(hub) {
            assertTrue(hub.isWaiting(joiner.id))
            assertTrue(hub.isWaiting(primary.id))
            val stranger = AO3PacingWaitToken(hub)
            hub.watch(otherKey, stranger.id)
            assertFalse(hub.isWaiting(stranger.id))
            hub.unwatch(otherKey, stranger.id)
            // A screen that attaches during the wait lights, and goes dark again when it leaves,
            // while the wait itself continues.
            hub.watch(key, late)
            assertTrue(hub.isWaiting(late))
            hub.unwatch(key, late)
            assertFalse(hub.isWaiting(late))
            assertTrue(hub.isWaiting(primary.id))
        }
        kotlinx.coroutines.withContext(AO3PacingFetchKey(key)) {
            primary.scoped { coordinator.coordinate { } }
        }
        hub.unwatch(key, joiner.id)
        assertFalse(primary.refresh())
        assertFalse(joiner.refresh())
        assertFalse(hub.isWaiting(late))
    }

    // iOS backgroundPaceDoesNotHoldAnotherScreensToken
    @Test fun anUnscopedWaitDoesNotHoldAScreensToken() = runTest {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        var slept = false
        val coordinator = bookedCoordinator(hub) {
            slept = true
            assertFalse(hub.isWaiting(screen.id))
        }
        coordinator.coordinate { }
        assertTrue(slept)
        assertFalse(screen.refresh())
    }

    // iOS cancelledPaceClearsTheHold
    @Test fun aCancelledWaitClearsTheHold() = runTest {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        val coordinator = bookedCoordinator(hub) {
            assertTrue(hub.isWaiting(screen.id))
            throw CancellationException("left the screen")
        }
        try {
            screen.scoped { coordinator.coordinate { fail("ran after a cancelled wait") } }
            fail("expected the wait to be cancelled")
        } catch (expected: CancellationException) {
            assertEquals("left the screen", expected.message)
        }
        assertFalse(hub.isWaiting(screen.id))
        assertFalse(screen.refresh())
    }

    // iOS refreshCopiesTheHubTheScreenReads
    @Test fun refreshCopiesTheHubTheScreenReads() {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        hub.beginWait(screen.id, null)
        assertFalse(screen.isWaiting)
        assertTrue(screen.refresh())
        assertTrue(screen.isWaiting)
        val other = AO3PacingWaitToken(hub)
        hub.beginWait(other.id, null)
        hub.endWait(other.id, null)
        screen.refresh()
        other.refresh()
        assertTrue(screen.isWaiting)
        assertFalse(other.isWaiting)
        hub.endWait(screen.id, null)
        screen.refresh()
        assertFalse(screen.isWaiting)
    }

    /**
     * Android only: requests take the spacing turn one at a time, so a request queued behind one
     * that is waiting is waiting on the pacer too (iOS books every reservation at once and sleeps
     * through them all, with its line lit). The spacing itself is unchanged: two waits, in order.
     */
    @Test fun aRequestQueuedBehindAnotherWaitLightsWhileItIsQueued() = runTest {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        val firstSleeping = CompletableDeferred<Unit>()
        val releaseFirst = CompletableDeferred<Unit>()
        val waits = mutableListOf<Long>()
        val coordinator = bookedCoordinator(hub) { millis ->
            waits += millis
            if (waits.size == 1) {
                firstSleeping.complete(Unit)
                releaseFirst.await()
            }
        }
        val background = async { coordinator.coordinate { } }
        firstSleeping.await()
        assertFalse(hub.isWaiting(screen.id))
        val scoped = async { screen.scoped { coordinator.coordinate { } } }
        runCurrent()
        assertTrue(hub.isWaiting(screen.id))
        releaseFirst.complete(Unit)
        background.await()
        scoped.await()
        assertFalse(hub.isWaiting(screen.id))
        // The clock stands still, so the second start is booked after the first: 2 s, then 4 s.
        assertEquals(listOf(2_000L, 4_000L), waits)
    }

    /** The coalesced GET: a screen that started or joined the shared fetch lights while it waits. */
    @Test fun aCoalescedReadLightsEveryScreenOnItAndNotAnotherSession() = runTest {
        val hub = AO3PacingWaitHub()
        val first = AO3PacingWaitToken(hub)
        val joiner = AO3PacingWaitToken(hub)
        val signedIn = AO3PacingWaitToken(hub)
        val sleeping = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        var gated = false
        val coordinator = bookedCoordinator(hub) {
            if (gated) {
                sleeping.complete(Unit)
                release.await()
            }
        }
        val http = OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body("<html>invented</html>".toResponseBody()).build()
        }.build()
        val client = OkHttpAO3Client(
            okHttpClient = http,
            coordinator = coordinator,
            coalescer = AO3RequestCoalescer(this),
            isAllowedUrl = { true },
            pacingWait = hub
        )
        val url = "https://example.invalid/works/42"
        gated = true
        val a = async { first.scoped { client.get(url) } }
        sleeping.await()
        val b = async { joiner.scoped { client.get(url) } }
        val c = async { signedIn.scoped { client.get(url, mapOf("Cookie" to "invented=1")) } }
        runCurrent()
        assertTrue(hub.isWaiting(first.id))
        assertTrue(hub.isWaiting(joiner.id))
        // A different session's read of the same address is its own fetch, queued behind this one.
        assertTrue(hub.isWaiting(signedIn.id))
        gated = false
        release.complete(Unit)
        assertTrue(a.await() is AO3Result.Success)
        assertTrue(b.await() is AO3Result.Success)
        assertTrue(c.await() is AO3Result.Success)
        assertFalse(first.refresh())
        assertFalse(joiner.refresh())
        assertFalse(signedIn.refresh())
    }

    /** A plain unscoped read of the same address never lights a screen that only watches another key. */
    @Test fun anAnonymousFetchDoesNotLightASignedInWatcher() {
        val hub = AO3PacingWaitHub()
        val screen = AO3PacingWaitToken(hub)
        val anonymous = AO3RequestKey.get("https://example.invalid/works/42")
        val signedIn = AO3RequestKey.get("https://example.invalid/works/42", mapOf("Cookie" to "invented=1"))
        hub.watch(signedIn, screen.id)
        hub.beginWait(null, anonymous)
        assertFalse(screen.refresh())
        hub.endWait(null, anonymous)
        hub.beginWait(null, signedIn)
        assertTrue(screen.refresh())
        hub.endWait(null, signedIn)
        hub.unwatch(signedIn, screen.id)
        assertFalse(screen.refresh())
    }
}
