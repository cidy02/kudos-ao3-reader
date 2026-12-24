package io.github.cidy02.kudos.comments

import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorModerationKind
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorWebAction
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentAuthor
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentMute
import io.github.cidy02.kudos.network.ao3.writes.AO3AuthenticatedClient
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Port of iOS `KudosTests/CommentMuteTests.swift`: who the comment menu offers "Mute <name>" for,
 * the AO3 page it reads, and the flow from that page to AO3's one POST. All content is invented,
 * and the session is a fake: nothing here reaches AO3.
 */
class CommentMuteTest {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)

    @After fun tearDown() { scope.cancel() }

    private fun comment(
        author: String = "Commenter",
        isGuest: Boolean = false,
        isAnonymousCreator: Boolean = false,
        userPath: String? = "/users/CommenterAccount/pseuds/Commenter",
        editPath: String? = null,
        deletePath: String? = null,
        isDeleted: Boolean = false,
        isThreadCutoff: Boolean = false
    ) = AO3Comment(
        id = "comment_42",
        author = AO3CommentAuthor(
            name = author,
            // The parser keeps the byline link as an absolute address (Jsoup `absUrl`).
            profileUrl = userPath?.let { "https://archiveofourown.org$it" },
            username = userPath?.removePrefix("/users/")?.substringBefore('/')
        ),
        date = "",
        body = "Invented comment body.",
        isGuest = isGuest,
        isAnonymousCreator = isAnonymousCreator,
        editPath = editPath,
        deletePath = deletePath,
        isDeletedOrHidden = isDeleted,
        isThreadCutoff = isThreadCutoff
    )

    private fun handlers(signedIn: Boolean, username: String?, wired: Boolean = true) =
        CommentThreadHandlers({}, {}, {}, {}, {}, {}, {}, isSignedIn = signedIn,
            currentUsername = username, onMute = if (wired) { _ -> } else null)

    // iOS `muteItemIsAbsentWhenSignedOutOrUnwired`
    @Test fun muteItemIsAbsentWhenSignedOutOrUnwired() {
        val comment = comment(author = "Avery Writes")
        assertNull(comment.muteTargetRoute(isLoggedIn = false, currentUsername = null))
        assertNull(comment.muteTargetRoute(isLoggedIn = false, currentUsername = "Reader"))
        assertNull(comment.muteTargetRoute(isLoggedIn = true, currentUsername = null))
        assertNull(comment.muteTargetRoute(isLoggedIn = true, currentUsername = "  "))

        assertNull(commentMuteMenuItem(comment, handlers(signedIn = false, username = null)))
        assertNull("no way to send it, no item", commentMuteMenuItem(comment,
            handlers(signedIn = true, username = "Reader", wired = false)))
    }

    // iOS `muteItemIsAbsentForAnonymousAndGuestCommenters`
    @Test fun muteItemIsAbsentForAnonymousAndGuestCommenters() {
        val guest = comment(author = "Guest", isGuest = true, userPath = null)
        val guestWithPath = comment(author = "Guest", isGuest = true, userPath = "/users/Someone")
        val anonCreator = comment(author = "Anonymous Creator", isAnonymousCreator = true, userPath = null)
        val anonWithPath = comment(author = "Anonymous Creator", isAnonymousCreator = true, userPath = "/users/SecretCreator")
        val unlinked = comment(author = "Anonymous", userPath = null)
        val orphan = comment(author = "orphan_account", userPath = "/users/orphan_account")
        for (each in listOf(guest, guestWithPath, anonCreator, anonWithPath, unlinked, orphan)) {
            assertNull(each.author.name, each.muteTargetRoute(isLoggedIn = true, currentUsername = "Reader"))
            assertNull(each.author.name, commentMuteMenuItem(each, handlers(signedIn = true, username = "Reader")))
        }
    }

    // iOS `muteItemIsAbsentForOwnAndTombstoneComments`
    @Test fun muteItemIsAbsentForOwnAndTombstoneComments() {
        val ownByUsername = comment(author = "MyOtherPseud", userPath = "/users/reader/pseuds/MyOtherPseud")
        val ownWithoutEditAfterReply = comment(author = "MyOtherPseud", userPath = "/users/reader/pseuds/MyOtherPseud",
            editPath = null, deletePath = "/comments/42")
        val ownByEditAction = comment(author = "AnotherName", userPath = "/users/AnotherName", editPath = "/comments/42/edit")
        val deleted = comment(isDeleted = true)
        val cutoff = comment(isThreadCutoff = true)
        for (each in listOf(ownByUsername, ownWithoutEditAfterReply, ownByEditAction, deleted, cutoff)) {
            assertNull(each.muteTargetRoute(isLoggedIn = true, currentUsername = "Reader"))
            assertNull(commentMuteMenuItem(each, handlers(signedIn = true, username = "Reader")))
        }
    }

    // iOS `workOwnerCanStillMuteOtherCommenterWhenDeletePathIsPresent`
    @Test fun workOwnerCanStillMuteOtherCommenterWhenDeletePathIsPresent() {
        // A work's creator receives a Delete link on other readers' comments.
        val onOwnersWork = comment(author = "Avery Writes", userPath = "/users/Avery_Archive/pseuds/Avery%20Writes",
            editPath = null, deletePath = "/comments/42")
        val route = onOwnersWork.muteTargetRoute(isLoggedIn = true, currentUsername = "WorkOwner")!!
        assertEquals("Avery_Archive", route.username)
        assertEquals(CommentMuteMenuItem("Mute Avery Writes", route),
            commentMuteMenuItem(onOwnersWork, handlers(signedIn = true, username = "WorkOwner")))
    }

    // iOS `muteItemTargetsSameConfirmRouteAsOtwarchiveAndProfile`
    @Test fun muteItemTargetsSameConfirmRouteAsOtwarchiveAndProfile() {
        val comment = comment(author = "Avery Writes", userPath = "/users/Avery_Archive/pseuds/Avery%20Writes")
        val route = comment.muteTargetRoute(isLoggedIn = true, currentUsername = "Reader")!!
        assertEquals("Avery_Archive", route.username)
        assertEquals("Avery Writes", route.pseud)

        val action = AO3CommentMute.muteAction(route, "Reader")
        assertEquals(AO3AuthorWebAction.Kind.Mute, action.kind)
        val url = action.url.toHttpUrl()
        assertEquals("archiveofourown.org", url.host)
        assertEquals("/users/Reader/muted/users/confirm_mute", url.encodedPath)
        assertEquals(listOf("muted_id" to "Avery_Archive"),
            url.queryParameterNames.map { it to url.queryParameter(it) })

        assertEquals(CommentMuteMenuItem("Mute Avery Writes", route),
            commentMuteMenuItem(comment, handlers(signedIn = true, username = "Reader")))
    }

    @Test fun theOwnAccountIsComparedWithoutCaseAndTheMuterWithoutSpaces() {
        val comment = comment(author = "Avery Writes", userPath = "/users/Avery_Archive/pseuds/Avery%20Writes")
        assertNull(comment.muteTargetRoute(isLoggedIn = true, currentUsername = " avery_archive "))
        // An address off AO3 is no author page, and so nobody to mute.
        val offSite = comment.copy(author = comment.author.copy(profileUrl = "https://example.org/users/Avery_Archive"))
        assertNull(offSite.muteTargetRoute(isLoggedIn = true, currentUsername = "Reader"))
    }

    // iOS `commentMuteFlowReachesSubmitSuccessWithoutReloadingProfileHeader`
    @Test fun commentMuteFlowReachesSubmitSuccessWithoutReloadingProfileHeader() = runBlocking {
        val session = MuteSession(fixture("ao3_author_confirm_mute"))
        val forgotten = mutableListOf<Triple<String, String, Int>>()
        val flow = CommentMuteFlow(AO3WriteRepository(session), scope, { session.name to session.generation }) { u, v, g ->
            forgotten += Triple(u, v, g)
        }
        val route = comment(author = "Avery Writes", userPath = "/users/Avery_Archive/pseuds/Avery%20Writes")
            .muteTargetRoute(isLoggedIn = true, currentUsername = "Reader")!!
        val action = AO3CommentMute.muteAction(route, "Reader")

        flow.begin(route)
        flow.awaitIdle()
        assertEquals(AO3AuthorModerationKind.Mute, flow.pending.value?.kind)
        assertEquals("Mute Avery_Archive", flow.pending.value?.title)
        assertEquals("Yes, Mute User", flow.pending.value?.submitLabel)
        assertTrue("reading the page sends nothing", session.posts.isEmpty())

        flow.confirm()
        flow.awaitIdle()
        val (url, fields, headers) = session.posts.single()
        assertEquals("/users/me/muted/users", url.toHttpUrl().encodedPath)
        assertTrue("muted_id" to "Avery_Archive" in fields)
        assertEquals(action.url, headers["Referer"])
        assertEquals("Muted.", flow.message.value)
        assertNull(flow.pending.value)
        // Only the confirm page was read: no profile header afterwards (`reloadsHeaderAfterModeration: false`).
        assertEquals(listOf(action.url), session.gets)
        // The muted account's kept pages are forgotten, in the scope the mute was sent in.
        assertEquals(listOf(Triple("Avery_Archive", "Reader", 1)), forgotten)
    }

    // iOS `commentMuteFlowSurfacesRejectionFailure`
    @Test fun commentMuteFlowSurfacesRejectionFailure() = runBlocking {
        val session = MuteSession("<html><body><div class='flash error'>You have already muted this user.</div></body></html>")
        val flow = CommentMuteFlow(AO3WriteRepository(session), scope, { session.name to session.generation }) { _, _, _ -> }
        val route = AO3AuthorRoute("Avery_Archive")
        flow.begin(route)
        flow.awaitIdle()
        assertEquals(listOf(AO3CommentMute.muteAction(route, "Reader").url), session.gets)
        assertNull(flow.pending.value)
        assertEquals("You have already muted this user.", flow.message.value)
        flow.confirm()
        flow.awaitIdle()
        assertTrue("nothing to confirm, nothing sent", session.posts.isEmpty())
    }

    companion object {
        fun fixture(name: String): String = listOf("src/debug/assets", "app/src/debug/assets", "android/app/src/debug/assets")
            .map { File(it, "fixtures/$name.html") }.first { it.exists() }.readText()

        suspend fun CommentMuteFlow.awaitIdle() = withTimeout(10_000) { busy.first { !it } }
    }
}

/** A signed-in session that answers from invented pages and records every request. */
internal class MuteSession(private val page: String) : AO3AuthenticatedClient {
    @Volatile var name: String? = "Reader"
    @Volatile var generation = 1
    val gets = java.util.Collections.synchronizedList(mutableListOf<String>())
    val posts = java.util.Collections.synchronizedList(
        mutableListOf<Triple<String, List<Pair<String, String>>, Map<String, String>>>())
    @Volatile var reply = "<div class='flash notice'>You have muted the user Avery_Archive.</div>"
    /** When set, the confirm page waits for it; [entered] completes as the read starts. */
    @Volatile var gate: kotlinx.coroutines.CompletableDeferred<Unit>? = null
    val entered = kotlinx.coroutines.CompletableDeferred<Unit>()
    @Volatile var pageResult: AO3Result<AO3HttpResponse>? = null
    /** When set, AO3's answer to the POST waits for it; [posting] completes as the POST is made. */
    @Volatile var postGate: kotlinx.coroutines.CompletableDeferred<Unit>? = null
    val posting = kotlinx.coroutines.CompletableDeferred<Unit>()

    override fun username() = name
    override fun sessionGeneration(): Int = generation
    override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
        gets += url
        entered.complete(Unit)
        gate?.await()
        return pageResult ?: AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), page))
    }
    override suspend fun postAuthenticated(
        url: String, formFields: List<Pair<String, String>>, headers: Map<String, String>
    ): AO3Result<AO3HttpResponse> {
        posts += Triple(url, formFields, headers)
        posting.complete(Unit)
        postGate?.await()
        return AO3Result.Success(AO3HttpResponse(url, 200, emptyMap(), reply))
    }
}
