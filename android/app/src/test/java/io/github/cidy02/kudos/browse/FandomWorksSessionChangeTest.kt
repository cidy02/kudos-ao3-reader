package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.browse.FandomWorksSessionChange.Action
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * FIND-4: a fandom or tag works page now read in the reader's session. AGENTS rule 10 (never read
 * AO3 again because a page was shown; again after a sign-in or sign-out; never blank a page while
 * reloading) and the account rule (one account's page never shows under another, or signed out).
 * iOS has no test for this: its `FandomWorksView` / `TagWorksView` keep the page across a session
 * change (see the FIND-4 review note, possible iOS bugs).
 */
class FandomWorksSessionChangeTest {
    private fun decide(
        hasPage: Boolean = true,
        pageAccount: String? = null,
        readInFlight: Boolean = false,
        inFlightAccount: String? = null,
        inFlightKnown: Boolean = false,
        accountNow: String? = null,
        firstRun: Boolean = false
    ) = FandomWorksSessionChange.decide(
        hasPage, pageAccount, readInFlight, inFlightAccount, inFlightKnown, accountNow, firstRun
    )

    @Test fun showingAPageAgainReadsNothing() {
        assertEquals(Action.None, decide(pageAccount = "reader", accountNow = "reader", firstRun = true))
        assertEquals(Action.None, decide(pageAccount = null, accountNow = null, firstRun = true))
    }

    @Test fun theFirstOpenLoads() {
        assertEquals(Action.AskAgain, decide(hasPage = false, readInFlight = true, firstRun = true))
    }

    @Test fun aLoadTheScreenWasLeftInTheMiddleOfIsStartedAgain() {
        assertEquals(Action.AskAgain, decide(readInFlight = true, firstRun = true, accountNow = null))
    }

    @Test fun aSessionRefreshForTheSameAccountReadsNothing() {
        // A verify-refresh moves the session generation without changing who is signed in.
        assertEquals(Action.None, decide(pageAccount = "reader", accountNow = "reader"))
    }

    @Test fun signingOutClearsASignedInPageBeforeReadingAgain() {
        assertEquals(Action.ClearAndReload, decide(pageAccount = "reader", accountNow = null))
        // Also when shown again after signing out elsewhere in the app.
        assertEquals(Action.ClearAndReload, decide(pageAccount = "reader", accountNow = null, firstRun = true))
    }

    @Test fun anotherAccountClearsThePageEvenMidReload() {
        assertEquals(Action.ClearAndReload, decide(pageAccount = "first", accountNow = "second"))
        assertEquals(
            Action.ClearAndReload,
            decide(pageAccount = "first", readInFlight = true, inFlightKnown = true, inFlightAccount = "first", accountNow = "second")
        )
    }

    @Test fun signingInReadsASignedOutPageAgainAndKeepsItShown() {
        assertEquals(Action.ReloadKeepingPage, decide(pageAccount = null, accountNow = "reader"))
        assertEquals(Action.ReloadKeepingPage, decide(pageAccount = null, accountNow = "reader", firstRun = true))
    }

    @Test fun aSignedInReadFencedByTheChangeIsAskedAgain() {
        // `getAuthenticated` drops an answer whose session moved on; the read must be asked again.
        assertEquals(
            Action.AskAgain,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = "reader", accountNow = "reader")
        )
    }

    @Test fun aSignedOutReadInFlightIsAskedAgainOnceSomeoneSignsIn() {
        assertEquals(
            Action.AskAgain,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = null, accountNow = "reader")
        )
    }

    @Test fun aSignedOutReadInFlightIsLeftAloneWhileStillSignedOut() {
        assertEquals(
            Action.None,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = null, accountNow = null)
        )
    }

    @Test fun noPageAndNothingInFlightReadsNothing() {
        // The error screen waits for Try Again.
        assertEquals(Action.None, decide(hasPage = false, accountNow = "reader"))
    }
}
