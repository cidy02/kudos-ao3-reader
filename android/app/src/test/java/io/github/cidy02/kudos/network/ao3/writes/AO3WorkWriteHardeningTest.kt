package io.github.cidy02.kudos.network.ao3.writes

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.account.AO3CollectionFields
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * WORK-1: the safety checks iOS's `AO3WriteActions` makes before a work-page write
 * (KudosTests/AO3WriteActionsTests.swift). Every answer here is a fake; nothing reaches AO3.
 */
class AO3WorkWriteHardeningTest {
    private val parser = AO3WriteFormParser()
    private val pageNotRecognised = AO3Error.Parse(AO3WriteRepository.PAGE_NOT_RECOGNISED)

    private fun client(page: String, vararg posts: String, status: Int = 200) = FakeAuthenticatedClient(
        getResults = listOf(success(page)),
        postResults = posts.map { success(it, status = status) }
    )

    private fun workSubscribeHtml(subscriptionId: Int? = null): String {
        val form = if (subscriptionId != null) """
            <form action="/users/AO3_Reader/subscriptions/$subscriptionId" method="post">
              <input type="hidden" name="_method" value="delete">
              <input type="submit" value="Unsubscribe">
            </form>
        """ else """
            <form action="/users/AO3_Reader/subscriptions" method="post">
              <input type="hidden" name="subscription[subscribable_id]" value="42">
              <input type="hidden" name="subscription[subscribable_type]" value="Work">
              <input type="submit" value="Subscribe">
            </form>
        """
        return """<html><head><meta name="csrf-token" content="work-csrf"></head><body class="logged-in">$form</body></html>"""
    }

    private val loggedOutSubscribePage = """
        <html><head><meta name="csrf-token" content="guest"></head><body class="works-show">
          <div id="header"><a href="/users/login">Log In</a></div>
        </body></html>
    """

    private val formlessPage = """
        <html><head><meta name="csrf-token" content="tok"></head><body class="logged-in">
          <p class="caution notice">This work could have adult content.</p>
        </body></html>
    """

    private fun failure(result: AO3Result<AO3WriteOutcome>): AO3Error = (result as AO3Result.Failure).error

    // MARK: Subscribe

    /** iOS `workSubscribeIntentDoesNotSendTheOppositeWrite`. */
    @Test fun subscribeIntentDoesNotSendTheOppositeWrite() = runTest {
        val notSubscribed = client(workSubscribeHtml())
        val unsubscribed = AO3WriteRepository(notSubscribed).toggleSubscribe(42, want = false)
        assertEquals("Unsubscribed.", (unsubscribed as AO3Result.Success).value.message)
        assertEquals(AO3WriteActionKind.Unsubscribe, unsubscribed.value.kind)
        assertEquals(1, notSubscribed.gets.size)
        assertTrue(notSubscribed.posts.isEmpty())

        val subscribed = client(workSubscribeHtml(subscriptionId = 789))
        val already = AO3WriteRepository(subscribed).toggleSubscribe(42, want = true)
        assertEquals("You're already subscribed.", (already as AO3Result.Success).value.message)
        assertEquals(AO3WriteActionKind.Subscribe, already.value.kind)
        assertTrue(subscribed.posts.isEmpty())
    }

    /** iOS `workSubscribePostsCreateAndDeleteWithWorkType`. */
    @Test fun subscribePostsCreateAndDeleteAndNeedsAO3sConfirmation() = runTest {
        // 1. Create POST for a Work, confirmed by AO3's notice.
        val create = client(workSubscribeHtml(), """<div class="flash notice">You are now following A Quiet Harbour.</div>""")
        val subscribed = AO3WriteRepository(create).toggleSubscribe(42, want = true)
        assertEquals("Subscribed.", (subscribed as AO3Result.Success).value.message)
        assertEquals(listOf("https://archiveofourown.org/works/42?view_adult=true"), create.gets)
        val post = create.posts.single()
        assertEquals("https://archiveofourown.org/users/AO3_Reader/subscriptions", post.url)
        assertEquals("https://archiveofourown.org/works/42?view_adult=true", post.headers["Referer"])
        assertEquals("work-csrf", post.headers["X-CSRF-Token"])
        val fields = post.fields.toMap()
        assertEquals("work-csrf", fields["authenticity_token"])
        assertEquals("42", fields["subscription[subscribable_id]"])
        assertEquals("Work", fields["subscription[subscribable_type]"])

        // 2. A flashless 200 whose prose says "already subscribed" is not AO3 confirming anything.
        val flashless = client(workSubscribeHtml(), "<div class='summary'><p>Reader note: already subscribed.</p></div>")
        val unconfirmed = AO3WriteRepository(flashless).toggleSubscribe(42, want = true)
        assertEquals(AO3Error.Validation(AO3CollectionFields.UNCONFIRMED), failure(unconfirmed))
        assertEquals(1, flashless.posts.size) // never sent again

        // 3. AO3's own refusal saying "already subscribed" is the benign answer.
        val refused = client(workSubscribeHtml(), """<div class="flash error">You have already subscribed to this work.</div>""",
            status = 422)
        val already = AO3WriteRepository(refused).toggleSubscribe(42, want = true)
        assertEquals("You're already subscribed.", (already as AO3Result.Success).value.message)

        // 4. Delete POST for a Work.
        val delete = client(workSubscribeHtml(subscriptionId = 789),
            """<div class="flash notice">You have successfully unsubscribed from A Quiet Harbour.</div>""")
        val unsubscribed = AO3WriteRepository(delete).toggleSubscribe(42, want = false)
        assertEquals("Unsubscribed.", (unsubscribed as AO3Result.Success).value.message)
        assertEquals("https://archiveofourown.org/users/AO3_Reader/subscriptions/789", delete.posts.single().url)
        assertEquals(listOf("_method" to "delete", "authenticity_token" to "work-csrf"), delete.posts.single().fields)
    }

    /** iOS `workSubscribeUsesViewAdultToBypassAdultInterstitial`, on the same trimmed live page. */
    @Test fun subscribeReadsTheViewAdultPageAndUsesItsUnsubscribeForm() = runTest {
        val page = writeResource("ao3/writes/ios_work_bookmarked_subscribed.html")
        val states = FakeAuthenticatedClient(listOf(success(page)), emptyList())
        val read = (AO3WriteRepository(states).fetchWorkActionStates(42) as AO3Result.Success).value
        assertTrue(read.first.isSubscribed)
        assertEquals("/bookmarks/2997787566", read.second.existingBookmark?.editPath)

        val write = client(page, """<div class="flash notice">Unsubscribed.</div>""")
        val result = AO3WriteRepository(write).toggleSubscribe(42, want = false)
        assertEquals("Unsubscribed.", (result as AO3Result.Success).value.message)
        assertEquals(listOf("https://archiveofourown.org/works/42?view_adult=true"), write.gets)
        assertEquals("https://archiveofourown.org/users/AddictedFicLover/subscriptions/757074859",
            write.posts.single().url)
    }

    /** iOS `workSubscribeLoggedOutAndUnrecognisedPagesWriteNothing` and `...NilIntentFormlessPageDoesNotPost`. */
    @Test fun subscribeOnASignedOutOrFormlessPageWritesNothing() = runTest {
        for (want in listOf(null, false, true)) {
            val loggedOut = client(loggedOutSubscribePage)
            assertEquals(AO3Error.AuthenticationRequired,
                failure(AO3WriteRepository(loggedOut).toggleSubscribe(42, want = want)))
            assertEquals(1, loggedOut.gets.size)
            assertTrue(loggedOut.posts.isEmpty())

            val formless = client(formlessPage)
            assertEquals(pageNotRecognised, failure(AO3WriteRepository(formless).toggleSubscribe(42, want = want)))
            assertTrue(formless.posts.isEmpty())
        }
    }

    /** iOS `malformedDeleteFormAndUntrustedDeletePathNeverClaimOrCreate`. */
    @Test fun malformedDeleteFormAndUntrustedDeletePathNeverClaimOrCreate() = runTest {
        val missingDeleteMethod = """
            <html><head><meta name="csrf-token" content="tok"></head><body class="logged-in">
              <form action="/users/alice/subscriptions/789" method="post">
                <input type="submit" value="Unsubscribe">
              </form>
            </body></html>
        """
        assertFalse(parser.hasSubscribeForm(missingDeleteMethod))
        assertFalse(parser.hasSubscribeForm("""<form action="/users/alice/subscriptions/confirm_delete_all" method="post"></form>"""))
        assertTrue(parser.hasSubscribeForm("""<form action="/users/alice/subscriptions?locale=en" method="post"></form>"""))

        for (want in listOf(false, true)) {
            val client = client(missingDeleteMethod)
            assertEquals(pageNotRecognised, failure(AO3WriteRepository(client).toggleSubscribe(42, want = want)))
            assertTrue(client.posts.isEmpty())
        }

        for (badAction in listOf("https://evil.example/users/alice/subscriptions/789", "http://[/subscriptions/789")) {
            val html = """
                <html><head><meta name="csrf-token" content="tok"></head><body class="logged-in">
                  <form action="$badAction" method="post"><input type="hidden" name="_method" value="delete"></form>
                </body></html>
            """
            for (want in listOf(null, false, true)) {
                val client = client(html)
                assertEquals(pageNotRecognised, failure(AO3WriteRepository(client).toggleSubscribe(42, want = want)))
                assertTrue(client.posts.isEmpty())
            }
        }
    }

    // MARK: Bookmark

    /** iOS `readsExistingBookmarkFromWorkPageEditForm` and `createOnlyBookmarkFormMeansNoExistingBookmark`. */
    @Test fun recognisesTheEditFormAndOnlyThisWorksCreateForm() {
        val bookmarked = writeResource("ao3/writes/ios_work_bookmarked_subscribed.html")
        val existing = parser.parseBookmarkState(bookmarked).existingBookmark!!
        assertEquals("/bookmarks/2997787566", existing.editPath)
        assertEquals("Test bookmark", existing.notes)
        assertTrue(existing.tags.isEmpty())
        assertTrue(existing.isPrivate)
        assertFalse(existing.isRecommendation)
        assertTrue(existing.collectionNames.isEmpty())

        val unbookmarked = writeResource("ao3/writes/ios_work_unbookmarked.html")
        assertNull(parser.parseBookmarkState(unbookmarked).existingBookmark)
        assertTrue(parser.hasCreateBookmarkForm(unbookmarked, 61214008))
        assertFalse(parser.parseSubscription(unbookmarked).isSubscribed)

        assertFalse(parser.hasCreateBookmarkForm(bookmarked, 61214008))
        assertTrue(parser.hasCreateBookmarkForm("""<form action="/works/42/bookmarks?locale=en" method="post"></form>""", 42))
        assertFalse(parser.hasCreateBookmarkForm("""<form action="/works/42/bookmarks" method="get"></form>""", 42))
        assertFalse(parser.hasCreateBookmarkForm(
            """<form action="/works/42/bookmarks" method="post"><input type="hidden" name="_method" value="put"></form>""", 42))
        assertFalse(parser.hasCreateBookmarkForm("""<form action="/bookmarks/99" method="post"></form>""", 42))
        assertFalse(parser.hasCreateBookmarkForm("""<form action="/users/alice/bookmarks" method="post"></form>""", 42))
    }

    /** iOS `bookmarkDiscoveredAtSubmitIsShownForReviewBeforeAnyPost`. */
    @Test fun aBookmarkFoundAtSubmitIsReturnedForReviewAndNothingIsSent() = runTest {
        val bookmarked = writeResource("ao3/writes/ios_work_bookmarked_subscribed.html")
        val client = client(bookmarked)
        // The composer's read failed or saw none, so it showed blank fields.
        val result = AO3WriteRepository(client).saveBookmark(42, AO3BookmarkInput(), expected = null)
        val changed = result as AO3BookmarkSaveResult.Changed
        assertEquals(parser.parseBookmarkState(bookmarked).existingBookmark, changed.current.existingBookmark)
        assertEquals("Test bookmark", changed.current.input.notes)
        assertTrue(changed.current.input.isPrivate)
        assertEquals(1, client.gets.size)
        assertTrue(client.posts.isEmpty())
    }

    /** Audit WORK-1 device check: a bookmark edited elsewhere since the composer read it. */
    @Test fun aBookmarkEditedElsewhereIsNotOverwritten() = runTest {
        val bookmarked = writeResource("ao3/writes/ios_work_bookmarked_subscribed.html")
        val shown = parser.parseBookmarkState(bookmarked).existingBookmark!!.copy(notes = "What the phone read earlier")
        val client = client(bookmarked)
        val result = AO3WriteRepository(client).saveBookmark(42, AO3BookmarkInput(notes = "Phone edit"), expected = shown)
        assertEquals("Test bookmark", (result as AO3BookmarkSaveResult.Changed).current.input.notes)
        assertTrue(client.posts.isEmpty())

        // And one deleted elsewhere is not quietly created again.
        val unbookmarked = client(writeResource("ao3/writes/ios_work_unbookmarked.html"))
        val gone = AO3WriteRepository(unbookmarked).saveBookmark(61214008, AO3BookmarkInput(notes = "x"), expected = shown)
        assertNull((gone as AO3BookmarkSaveResult.Changed).current.existingBookmark)
        assertTrue(unbookmarked.posts.isEmpty())
    }

    /** iOS `adultBookmarkEditPostsPutAfterViewAdultGet`. */
    @Test fun anAdultBookmarkEditPostsPutAfterTheViewAdultRead() = runTest {
        val bookmarked = writeResource("ao3/writes/ios_work_bookmarked_subscribed.html")
        val client = client(bookmarked, """<div class="flash notice">Bookmark was successfully updated.</div>""")
        val result = AO3WriteRepository(client).saveBookmark(
            42, AO3BookmarkInput(notes = "adult-note", isPrivate = true),
            expected = parser.parseBookmarkState(bookmarked).existingBookmark
        )
        assertEquals("Bookmark updated.", (result as AO3BookmarkSaveResult.Saved).outcome.message)
        val formUrl = "https://archiveofourown.org/works/42?view_adult=true"
        assertEquals(listOf(formUrl), client.gets)
        val post = client.posts.single()
        assertEquals("https://archiveofourown.org/bookmarks/2997787566", post.url)
        assertEquals(formUrl, post.headers["Referer"])
        val fields = post.fields.toMap()
        assertEquals("put", fields["_method"])
        assertEquals("adult-note", fields["bookmark[bookmarker_notes]"])
        assertEquals("3515343", fields["bookmark[pseud_id]"])
    }

    /** iOS `bookmarkLookupAndSaveRejectLoggedOutAndFormlessPublicPages`. */
    @Test fun lookupAndSaveRejectSignedOutAndFormlessPages() = runTest {
        val loggedOut = """
            <html><head><meta name="csrf-token" content="guest"></head><body class="logged-out">
              <div id="header"><a href="/users/login">Log In</a></div>
              <div class="userstuff"><p><a href="/users/logout">A link in the work</a></p></div>
              <form action="/works/42/bookmarks" method="post"></form>
            </body></html>
        """
        val malformedEdit = """
            <html><head><meta name="csrf-token" content="tok"></head><body class="logged-in">
              <form action="/bookmarks/99" method="post"></form>
            </body></html>
        """
        for ((page, error) in listOf(
            loggedOut to AO3Error.AuthenticationRequired,
            formlessPage to pageNotRecognised,
            malformedEdit to pageNotRecognised
        )) {
            val read = client(page)
            assertEquals(error, (AO3WriteRepository(read).fetchWorkActionStates(42) as AO3Result.Failure).error)
            val save = client(page)
            val result = AO3WriteRepository(save).saveBookmark(42, AO3BookmarkInput(notes = "draft"), expected = null)
            assertEquals(error, (result as AO3BookmarkSaveResult.Failed).error)
            assertEquals(1, save.gets.size)
            assertTrue(save.posts.isEmpty())
        }

        val unbookmarked = writeResource("ao3/writes/ios_work_unbookmarked.html")
        val states = (AO3WriteRepository(client(unbookmarked)).fetchWorkActionStates(61214008) as AO3Result.Success).value
        assertNull(states.second.existingBookmark)
        assertFalse(states.first.isSubscribed)

        val create = client(unbookmarked, """<div class="flash notice">Bookmark was successfully created.</div>""")
        val created = AO3WriteRepository(create).saveBookmark(61214008, AO3BookmarkInput(notes = "new note"), expected = null)
        assertEquals("Bookmarked.", (created as AO3BookmarkSaveResult.Saved).outcome.message)
        assertEquals("https://archiveofourown.org/works/61214008/bookmarks", create.posts.single().url)
        assertTrue(create.posts.single().fields.none { it.first == "_method" })
    }

    /** iOS `bookmarkFormForAnotherWorkDoesNotAuthorizeAPost`. */
    @Test fun aBookmarkFormForAnotherWorkDoesNotAuthorizeAPost() = runTest {
        val unbookmarked = writeResource("ao3/writes/ios_work_unbookmarked.html")
        val read = client(unbookmarked)
        assertEquals(pageNotRecognised, (AO3WriteRepository(read).fetchWorkActionStates(42) as AO3Result.Failure).error)
        val save = client(unbookmarked)
        val result = AO3WriteRepository(save).saveBookmark(42, AO3BookmarkInput(notes = "Wrong work"), expected = null)
        assertEquals(pageNotRecognised, (result as AO3BookmarkSaveResult.Failed).error)
        assertTrue(save.posts.isEmpty())
    }

    /** iOS `saveBookmark`'s failure words: an update that fails says so. */
    @Test fun aRefusedUpdateUsesTheUpdateFallback() = runTest {
        val bookmarked = writeResource("ao3/writes/ios_work_bookmarked_subscribed.html")
        val client = client(bookmarked, "Server error", status = 500)
        val result = AO3WriteRepository(client).saveBookmark(
            42, AO3BookmarkInput(notes = "n"), expected = parser.parseBookmarkState(bookmarked).existingBookmark)
        assertEquals(AO3Error.Validation("Couldn't update the bookmark."), (result as AO3BookmarkSaveResult.Failed).error)
        assertEquals(1, client.posts.size)
    }

    // MARK: Session captured at the tap (iOS `requireSessionGeneration`)

    @Test fun aSessionThatMovesDuringTheReadSendsNoWrite() = runTest {
        val writes: List<suspend (AO3WriteRepository) -> Unit> = listOf(
            { it.giveKudos(42, expectedGeneration = 1) },
            { it.toggleSubscribe(42, want = true, expectedGeneration = 1) },
            { it.saveBookmark(42, AO3BookmarkInput(notes = "n"), expected = null, expectedGeneration = 1) }
        )
        for (write in writes) {
            val client = client(workSubscribeHtml(), "ok")
            client.afterGet = { client.currentGeneration = 2 }
            try {
                write(AO3WriteRepository(client))
                fail("A write prepared in one session must not finish in another")
            } catch (_: CancellationException) {
            }
            assertEquals(1, client.gets.size)
            assertTrue(client.posts.isEmpty())
        }
    }

    @Test fun aWriteForASessionThatAlreadyEndedReadsNothing() = runTest {
        val client = client(workSubscribeHtml(), "ok", currentGeneration = 3)
        try {
            AO3WriteRepository(client).giveKudos(42, expectedGeneration = 2)
            fail("The tap's session has gone")
        } catch (_: CancellationException) {
        }
        assertTrue(client.gets.isEmpty())
    }

    /** iOS `giveKudos`: no account, no read and no write. */
    @Test fun signedOutKudosReadsNothing() = runTest {
        val client = FakeAuthenticatedClient(emptyList(), emptyList(), username = null)
        assertEquals(AO3Error.AuthenticationRequired, failure(AO3WriteRepository(client).giveKudos(42)))
        assertTrue(client.gets.isEmpty())
    }

    private fun client(page: String, post: String, currentGeneration: Int) = FakeAuthenticatedClient(
        getResults = listOf(success(page)), postResults = listOf(success(post)), currentGeneration = currentGeneration
    )
}
