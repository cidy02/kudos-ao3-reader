package io.github.cidy02.kudos.network.ao3.writes

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3HttpResponse
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.account.AO3CollectionFields
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class AO3KudosRepositoryTest {
    @Test
    fun kudosFetchesTokenThenPostsExactlyOneAjaxRequest() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("ok"))
        )
        val repository = AO3WriteRepository(client)

        val outcome = (repository.giveKudos(123) as AO3Result.Success).value

        assertEquals(AO3WriteActionKind.Kudos, outcome.kind)
        assertEquals("Kudos left.", outcome.message)
        assertEquals(1, client.posts.size)
        assertEquals("https://archiveofourown.org/kudos.js", client.posts.single().url)
        assertEquals(
            listOf(
                "authenticity_token" to "token-from-input",
                "kudo[commentable_id]" to "123",
                "kudo[commentable_type]" to "Work"
            ),
            client.posts.single().fields
        )
        assertEquals("XMLHttpRequest", client.posts.single().headers["X-Requested-With"])
    }

    @Test
    fun kudosAlreadyLeftIsSuccessfulStateNotFakeRepeat() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("You have already left kudos here.", status = 422))
        )
        val repository = AO3WriteRepository(client)

        val outcome = (repository.giveKudos(123) as AO3Result.Success).value

        assertEquals("You've already left kudos here.", outcome.message)
        assertEquals(1, client.posts.size)
    }
}

class AO3SubscribeRepositoryTest {
    @Test
    fun fetchSubscriptionStateReportsSubscribedFromWorkPage() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_subscribed.html"))),
            postResults = emptyList()
        )
        val repository = AO3WriteRepository(client)

        val state = (repository.fetchSubscriptionState(123) as AO3Result.Success).value

        assertTrue(state.isSubscribed)
        assertEquals("/users/AO3_Reader/subscriptions/789", state.unsubscribePath)
        assertTrue(client.posts.isEmpty())
    }

    @Test
    fun fetchSubscriptionStateReportsUnsubscribedFromWorkPage() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = emptyList()
        )
        val repository = AO3WriteRepository(client)

        val state = (repository.fetchSubscriptionState(123) as AO3Result.Success).value

        assertTrue(!state.isSubscribed)
        assertEquals(null, state.unsubscribePath)
        assertTrue(client.posts.isEmpty())
    }

    @Test
    fun subscribedStatePostsDeleteToUnsubscribePath() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_subscribed.html"))),
            postResults = listOf(success("""<div class="flash notice">You have successfully unsubscribed from Tide.</div>"""))
        )
        val repository = AO3WriteRepository(client)

        val outcome = (repository.toggleSubscribe(123) as AO3Result.Success).value

        assertEquals(AO3WriteActionKind.Unsubscribe, outcome.kind)
        assertEquals("https://archiveofourown.org/users/AO3_Reader/subscriptions/789", client.posts.single().url)
        assertEquals(
            listOf("_method" to "delete", "authenticity_token" to "subscribed-token"),
            client.posts.single().fields
        )
    }

    @Test
    fun unsubscribedStatePostsSubscribeBodyWithCurrentUsername() = runTest {
        // Subscribing needs AO3's notice (iOS `readingsWriteResult`), not just a 200.
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("""<div class="flash notice">You are now following Tide.</div>"""))
        )
        val repository = AO3WriteRepository(client)

        val outcome = (repository.toggleSubscribe(123) as AO3Result.Success).value

        assertEquals(AO3WriteActionKind.Subscribe, outcome.kind)
        assertEquals("https://archiveofourown.org/users/AO3_Reader/subscriptions", client.posts.single().url)
        assertTrue(client.posts.single().fields.contains("subscription[subscribable_id]" to "123"))
    }
}

class AO3MarkForLaterRepositoryTest {
    @Test
    fun markForLaterPostsOnlyTheFreshToken() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("""<div class="flash notice">This work was added to your Marked for Later list.</div>"""))
        )
        val repository = AO3WriteRepository(client)

        val outcome = (repository.markForLater(123) as AO3Result.Success).value

        assertEquals(AO3WriteActionKind.MarkForLater, outcome.kind)
        assertEquals("https://archiveofourown.org/works/123/mark_for_later", client.posts.single().url)
        assertEquals(listOf("_method" to "patch", "authenticity_token" to "token-from-input"), client.posts.single().fields)
    }
}

class AO3BookmarkRepositoryTest {
    @Test
    fun workActionLabelsShareOnePageAndSignedOutDoesNotRead() = runTest {
        val signedIn = FakeAuthenticatedClient(listOf(success(writeResource("ao3/writes/work_bookmarked.html"))), emptyList())
        val result = (AO3WriteRepository(signedIn).fetchWorkActionStates(123) as AO3Result.Success).value
        assertEquals(false, result.first.isSubscribed)
        assertTrue(result.second.exists)
        assertEquals(1, signedIn.gets.size)
        val signedOut = FakeAuthenticatedClient(emptyList(), emptyList(), username = null)
        assertEquals(AO3Error.AuthenticationRequired,
            (AO3WriteRepository(signedOut).fetchWorkActionStates(123) as AO3Result.Failure).error)
        assertTrue(signedOut.gets.isEmpty())
    }

    @Test
    fun bookmarkRefusalPreservesExactFieldsAndReturnsAO3ReasonWithoutRetry() = runTest {
        val notes = "n".repeat(5001)
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("<div id='error'><ul><li>Notes must be less than 5000 characters long.</li></ul></div>"))
        )
        val input = AO3BookmarkInput(notes, " keep, spaces & 星 ", true, true, "99")
        val result = AO3WriteRepository(client).saveBookmark(123, input, expected = null)
        assertEquals("Notes must be less than 5000 characters long.",
            ((result as AO3BookmarkSaveResult.Failed).error as AO3Error.Validation).message)
        assertEquals(1, client.gets.size)
        assertEquals(1, client.posts.size)
        val fields = client.posts.single().fields.toMap()
        assertEquals(notes, fields["bookmark[bookmarker_notes]"])
        assertEquals(input.tags, fields["bookmark[tag_string]"])
        assertEquals("1", fields["bookmark[private]"])
        assertEquals("1", fields["bookmark[rec]"])
        // iOS: a pseud id is only ever scraped from the form, never sent when the form did not
        // offer it. 99 is not on this page, so its default goes instead.
        assertEquals("44", fields["bookmark[pseud_id]"])
    }

    @Test
    fun createBookmarkPostsNativeCreateFieldsWhereFeasible() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
            postResults = listOf(success("ok"))
        )
        val repository = AO3WriteRepository(client)

        val outcome = (repository.saveBookmark(
            123,
            AO3BookmarkInput(notes = "Loved it", tags = "favorite", isPrivate = true),
            expected = null
        ) as AO3BookmarkSaveResult.Saved).outcome

        assertEquals(AO3WriteActionKind.Bookmark, outcome.kind)
        assertEquals("Bookmarked.", outcome.message)
        assertEquals("https://archiveofourown.org/works/123/bookmarks", client.posts.single().url)
        assertTrue(client.posts.single().fields.contains("bookmark[bookmarker_notes]" to "Loved it"))
        assertTrue(client.posts.single().fields.contains("bookmark[tag_string]" to "favorite"))
        assertTrue(client.posts.single().fields.contains("bookmark[private]" to "1"))
        assertTrue(client.posts.single().fields.contains("bookmark[pseud_id]" to "44"))
        assertTrue(client.posts.single().fields.none { it.first == "_method" })
    }

    @Test
    fun fetchBookmarkStateReturnsPrefillWhenAlreadyBookmarked() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_bookmarked.html"))),
            postResults = emptyList()
        )
        val repository = AO3WriteRepository(client)

        val state = (repository.fetchBookmarkState(123) as AO3Result.Success).value

        assertTrue(state.exists)
        assertEquals("/bookmarks/456", state.editPath)
        assertEquals("Loved chapter 3", state.input.notes)
        assertEquals("favorite, reread", state.input.tags)
        assertTrue(state.input.isPrivate)
        assertTrue(state.input.isRecommendation)
        assertEquals(0, client.posts.size)
    }

    @Test
    fun existingBookmarkPostsPutToEditPath() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success(writeResource("ao3/writes/work_bookmarked.html"))),
            postResults = listOf(success("ok"))
        )
        val repository = AO3WriteRepository(client)

        val shown = AO3WriteFormParser().parseBookmarkState(writeResource("ao3/writes/work_bookmarked.html"))
        val outcome = (repository.saveBookmark(
            123,
            AO3BookmarkInput(
                notes = "Updated notes",
                tags = "favorite",
                isPrivate = false,
                isRecommendation = true
            ),
            expected = shown.existingBookmark
        ) as AO3BookmarkSaveResult.Saved).outcome

        assertEquals(AO3WriteActionKind.Bookmark, outcome.kind)
        assertEquals("Bookmark updated.", outcome.message)
        assertEquals("https://archiveofourown.org/bookmarks/456", client.posts.single().url)
        assertEquals(
            listOf(
                "_method" to "put",
                "authenticity_token" to "bookmarked-token",
                "bookmark[bookmarker_notes]" to "Updated notes",
                "bookmark[tag_string]" to "favorite",
                "bookmark[collection_names]" to "",
                "bookmark[private]" to "0",
                "bookmark[rec]" to "1",
                "bookmark[pseud_id]" to "44"
            ),
            client.posts.single().fields
        )
    }
}

/** Audit A4-6 and A4-3: what counts as AO3 saying yes, and what as AO3 saying no. */
class AO3WriteVerdictTest {
    private fun later(answer: String) = FakeAuthenticatedClient(
        getResults = listOf(success(writeResource("ao3/writes/work_with_forms.html"))),
        postResults = listOf(success(answer))
    )

    @Test
    fun aPageWithNoNoticeIsNotAO3ConfirmingMarkForLater() = runTest {
        val client = later("<html><body><p>The Archive is down for maintenance.</p></body></html>")
        val result = AO3WriteRepository(client).markForLater(123)
        assertEquals(AO3CollectionFields.UNCONFIRMED, ((result as AO3Result.Failure).error as AO3Error.Validation).message)
        assertEquals(1, client.posts.size) // never sent again
    }

    @Test
    fun ao3sValidationListIsARefusalWithItsReason() = runTest {
        val refused = """<div id="main"><div id="error" class="error"><h4>Sorry! We couldn't save this bookmark because:</h4>
            <ul><li>Notes must be less than 5000 characters long.</li></ul></div>
            <form><textarea>They finished successfully.</textarea></form></div>"""
        assertEquals("Notes must be less than 5000 characters long.", AO3WriteFormParser().writeErrorMessage(refused))
        val result = AO3WriteRepository(later(refused)).markForLater(123)
        assertEquals("Notes must be less than 5000 characters long.",
            ((result as AO3Result.Failure).error as AO3Error.Validation).message)
    }
}

class AO3WriteValidationErrorTest {
    @Test
    fun missingTokenReturnsTypedValidationErrorWithoutPosting() = runTest {
        val client = FakeAuthenticatedClient(
            getResults = listOf(success("<html></html>")),
            postResults = emptyList()
        )
        val repository = AO3WriteRepository(client)

        val result = repository.markForLater(123)

        assertTrue((result as AO3Result.Failure).error is AO3Error.Validation)
        assertEquals(0, client.posts.size)
    }
}

internal data class RecordedPost(
    val url: String,
    val fields: List<Pair<String, String>>,
    val headers: Map<String, String>
)

internal class FakeAuthenticatedClient(
    getResults: List<AO3Result<AO3HttpResponse>>,
    postResults: List<AO3Result<AO3HttpResponse>>,
    private val username: String? = "AO3_Reader",
    var currentGeneration: Int = 1
) : AO3AuthenticatedClient {
    private val getQueue = ArrayDeque<AO3Result<AO3HttpResponse>>().apply { addAll(getResults) }
    private val postQueue = ArrayDeque<AO3Result<AO3HttpResponse>>().apply { addAll(postResults) }
    val posts = mutableListOf<RecordedPost>()
    val gets = mutableListOf<String>()
    var afterGet: (String) -> Unit = {}

    override fun username(): String? = username
    override fun sessionGeneration(): Int = currentGeneration

    override suspend fun getAuthenticated(url: String): AO3Result<AO3HttpResponse> {
        gets += url
        val result = getQueue.removeFirst()
        afterGet(url)
        return result
    }

    override suspend fun postAuthenticated(
        url: String,
        formFields: List<Pair<String, String>>,
        headers: Map<String, String>
    ): AO3Result<AO3HttpResponse> {
        posts += RecordedPost(url, formFields, headers)
        return postQueue.removeFirst()
    }
}

internal fun success(
    body: String,
    status: Int = 200,
    url: String = AO3WriteUrls.workUrl(123)
): AO3Result.Success<AO3HttpResponse> {
    return AO3Result.Success(
        AO3HttpResponse(
            url = url,
            statusCode = status,
            headers = emptyMap(),
            body = body
        )
    )
}
