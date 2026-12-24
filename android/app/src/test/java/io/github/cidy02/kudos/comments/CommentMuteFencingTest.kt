package io.github.cidy02.kudos.comments

import io.github.cidy02.kudos.comments.CommentMuteTest.Companion.awaitIdle
import io.github.cidy02.kudos.comments.CommentMuteTest.Companion.fixture
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorModerationKind
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of iOS `KudosTests/AO3AuthorActionFencingTests.swift` for the Comments screen's mute: the
 * read of AO3's confirm page and the send of its form are fenced by the reader (name and session
 * count) captured before each request, so an answer that outlives an account switch never touches
 * the screen of the account that replaced it. The session is a fake; nothing reaches AO3.
 *
 * iOS's two `authenticationRequired` tests (the captured session expires; a stale refusal cannot
 * log out the replacement) are the shared client's on Android
 * (`DefaultAO3AuthenticatedClient.getAuthenticated` expires only the generation it read in); here
 * only "the flow says nothing of it" is checked.
 */
class CommentMuteFencingTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
    private val target = AO3AuthorRoute("Avery_Archive")
    /** The screen's reader, which a test moves to stand for a sign-out and a new sign-in. */
    @Volatile private var reader: Pair<String?, Int> = "alice" to 1

    @After fun tearDown() { scope.cancel() }

    private fun session(page: String = fixture("ao3_author_confirm_mute")) =
        MuteSession(page).apply { name = "alice"; generation = 1 }

    private fun flow(session: MuteSession, forgotten: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf())) =
        CommentMuteFlow(AO3WriteRepository(session), scope, { reader }) { username, _, _ -> forgotten += username }

    /** Another account signs in while a request is out: the reader and the client's session both move. */
    private fun switchAccount(session: MuteSession) {
        reader = "bob" to 2
        session.name = "bob"
        session.generation = 2
    }

    // iOS `moderationFormStagesForTheContextThatRequestedIt`
    @Test fun moderationFormStagesForTheContextThatRequestedIt() = runBlocking {
        val flow = flow(session())
        flow.begin(target)
        flow.awaitIdle()
        assertEquals(AO3AuthorModerationKind.Mute, flow.pending.value?.kind)
        assertNull(flow.message.value)
        assertFalse(flow.busy.value)
    }

    // iOS `staleGenerationSuppressesModerationFormStaging`
    @Test fun staleGenerationSuppressesModerationFormStaging() = runBlocking {
        val session = session().apply { gate = CompletableDeferred() }
        val flow = flow(session)
        flow.begin(target)
        withTimeout(10_000) { session.entered.await() }
        switchAccount(session)
        session.gate!!.complete(Unit)
        flow.awaitIdle()
        // The page was read, but for a session that has gone: nothing staged, nothing said.
        assertNull(flow.pending.value)
        assertNull(flow.message.value)
        assertFalse(flow.busy.value)
        flow.confirm()
        assertTrue(session.posts.isEmpty())
    }

    @Test fun anotherReaderOfTheSameSessionCountAlsoGetsNothingStaged() = runBlocking {
        // The flow's own fence, apart from the repository's session check.
        val session = session().apply { gate = CompletableDeferred() }
        val flow = flow(session)
        flow.begin(target)
        withTimeout(10_000) { session.entered.await() }
        reader = "carol" to 1
        session.gate!!.complete(Unit)
        flow.awaitIdle()
        assertNull(flow.pending.value)
        assertNull(flow.message.value)
    }

    // iOS `authenticationRequiredExpiresTheSessionThatWasCaptured`, the flow's part.
    @Test fun authenticationRequiredStagesNothingAndSaysNothing() = runBlocking {
        val session = session().apply { pageResult = AO3Result.Failure(AO3Error.AuthenticationRequired) }
        val flow = flow(session)
        flow.begin(target)
        flow.awaitIdle()
        assertNull(flow.pending.value)
        assertNull("the session's own expiry shows log in again, not this screen", flow.message.value)
    }

    // iOS `failureMessageBelongsOnlyToTheContextThatFailed`
    @Test fun failureMessageBelongsOnlyToTheContextThatFailed() = runBlocking {
        val failing = session().apply { pageResult = AO3Result.Failure(AO3Error.Network("The request timed out.")) }
        val current = flow(failing)
        current.begin(target)
        current.awaitIdle()
        assertNotNull(current.message.value)

        reader = "alice" to 1
        val gated = session().apply {
            pageResult = AO3Result.Failure(AO3Error.Network("The request timed out."))
            gate = CompletableDeferred()
        }
        val stale = flow(gated)
        stale.begin(target)
        withTimeout(10_000) { gated.entered.await() }
        switchAccount(gated)
        gated.gate!!.complete(Unit)
        stale.awaitIdle()
        assertNull(stale.message.value)
    }

    // iOS `alertDismissKeepsTheSubmitSnapshotForConfirm`. Compose calls no dismiss before a button's
    // own action, so Android has no separate snapshot: the dialog's button sends the form it showed,
    // once, and a second press finds nothing to send.
    @Test fun confirmSendsTheStagedFormOnceAndOnlyOnce() = runBlocking {
        val session = session()
        val flow = flow(session)
        flow.begin(target)
        flow.awaitIdle()
        val staged = flow.pending.value!!
        flow.confirm()
        flow.confirm()
        flow.awaitIdle()
        flow.confirm()
        flow.awaitIdle()
        val (url, fields, _) = session.posts.single()
        assertEquals(staged.actionUrl, url)
        assertEquals(staged.fields, fields)
        assertEquals("one read, the tap's", 1, session.gets.size)
        assertEquals("Muted.", flow.message.value)
    }

    // iOS `explicitCancelDropsBothStagedForms`
    @Test fun explicitCancelDropsTheStagedForm() = runBlocking {
        val session = session()
        val flow = flow(session)
        flow.begin(target)
        flow.awaitIdle()
        assertNotNull(flow.pending.value)
        flow.cancel()
        assertNull(flow.pending.value)
        flow.confirm()
        flow.awaitIdle()
        assertTrue(session.posts.isEmpty())
    }

    @Test fun aFormReadForAnotherReaderIsNeverSent() = runBlocking {
        val session = session()
        val flow = flow(session)
        flow.begin(target)
        flow.awaitIdle()
        assertNotNull(flow.pending.value)
        // Signed out and back in under another account while the dialog was up, before the screen noticed.
        switchAccount(session)
        flow.confirm()
        flow.awaitIdle()
        assertTrue(session.posts.isEmpty())
        assertNull(flow.pending.value)
        assertNull(flow.message.value)
    }

    // iOS `successAfterARouteSwitchToAnotherAuthorIsDropped`: on Comments the context that can move
    // under a send is the reader, and the screen resets the flow when it does.
    @Test fun successAfterTheReaderChangedIsNotShownButTheKeptPagesAreStillForgotten() = runBlocking {
        val session = session().apply { postGate = CompletableDeferred() }
        val forgotten = java.util.Collections.synchronizedList(mutableListOf<String>())
        val flow = flow(session, forgotten)
        flow.begin(target)
        flow.awaitIdle()
        flow.confirm()
        withTimeout(10_000) { session.posting.await() }
        assertTrue(flow.busy.value)
        flow.reset() // The screen saw another reader while AO3 answered.
        session.postGate!!.complete(Unit)
        withTimeout(10_000) { while (forgotten.isEmpty()) kotlinx.coroutines.delay(10) }
        assertNull(flow.message.value)
        assertEquals(listOf("Avery_Archive"), forgotten.toList())
        assertEquals("a send that started is not cut short", 1, session.posts.size)
    }

    // iOS `successForTheUnchangedContextRuns`
    @Test fun successForTheUnchangedContextRuns() = runBlocking {
        val session = session()
        val forgotten = mutableListOf<String>()
        val flow = flow(session, forgotten)
        flow.begin(target)
        flow.awaitIdle()
        flow.confirm()
        flow.awaitIdle()
        assertEquals("Muted.", flow.message.value)
        assertEquals(listOf("Avery_Archive"), forgotten)
    }

    @Test fun aSecondTapWhileTheFirstIsOutAsksNothingMore() = runBlocking {
        val session = session().apply { gate = CompletableDeferred() }
        val flow = flow(session)
        flow.begin(target)
        withTimeout(10_000) { session.entered.await() }
        flow.begin(AO3AuthorRoute("Someone_Else"))
        session.gate!!.complete(Unit)
        flow.awaitIdle()
        assertEquals(1, session.gets.size)
        assertEquals("Avery_Archive", flow.pending.value?.targetUsername)
    }

    @Test fun leavingTheScreenStopsTheReadAndDropsTheForm() = runBlocking {
        val session = session().apply { gate = CompletableDeferred() }
        val flow = flow(session)
        flow.begin(target)
        withTimeout(10_000) { session.entered.await() }
        flow.leave()
        session.gate!!.complete(Unit)
        flow.awaitIdle()
        assertNull(flow.pending.value)
        flow.confirm()
        assertTrue(session.posts.isEmpty())
    }

    @Test fun signedOutOwnOrOrphanTapsReadNothing() = runBlocking {
        val session = session()
        val flow = flow(session)
        flow.begin(AO3AuthorRoute("Alice"))
        flow.begin(AO3AuthorRoute("orphan_account"))
        reader = null to 1
        flow.begin(target)
        flow.awaitIdle()
        assertTrue(session.gets.isEmpty())
        val unwired = CommentMuteFlow(null, scope, { "alice" to 1 })
        assertFalse(unwired.isAvailable)
        unwired.begin(target)
        assertNull(unwired.pending.value)
    }
}
