package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.auth.AO3AuthState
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
        firstRun: Boolean = false,
        authNow: AO3AuthState? = null,
        showsSignInError: Boolean = false
    ) = FandomWorksSessionChange.decide(
        hasPage, pageAccount, readInFlight, inFlightAccount, inFlightKnown, accountNow, firstRun,
        authNow, showsSignInError
    )

    private val expired = AO3AuthState.Expired()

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

    // Review round 1, P1-1: AO3 refusing the cookie (`sessionDidExpire`) is not a sign-out. A
    // signed-in read is never read again anonymously by itself (AO3_NETWORKING_POLICY; DECISIONS
    // 2026-10-15, A59 #1). iOS `FandomWorksView.load` shows `.failed(errorDescription)` with Try
    // Again and does not react to the session change. Each case below read anonymously before.

    @Test fun anExpiredSessionWithAPageOnScreenShowsTheSignInErrorAndReadsNothing() {
        // Was ClearAndReload: page 1 read anonymously, the refusal never shown.
        assertEquals(Action.ShowSignInError, decide(pageAccount = "reader", accountNow = null, authNow = expired))
        // The page was paging or refreshing when AO3 refused it.
        assertEquals(
            Action.ShowSignInError,
            decide(pageAccount = "reader", readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = expired)
        )
        // Also when the page is shown again after expiring elsewhere in the app.
        assertEquals(
            Action.ShowSignInError,
            decide(pageAccount = "reader", accountNow = null, firstRun = true, authNow = expired)
        )
    }

    @Test fun anExpiredSessionBeforeTheFirstPageShowsTheSignInErrorAndReadsNothing() {
        // The first load, read as the account, is still in flight (or was fenced) when the state
        // turns Expired. Was AskAgain: the same page read anonymously.
        assertEquals(
            Action.ShowSignInError,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = expired)
        )
        // The refusal already on screen stays there until Try Again.
        assertEquals(Action.None, decide(hasPage = false, accountNow = null, authNow = expired, showsSignInError = true))
    }

    @Test fun aSessionChangeWithAReadInFlightWaitsForTheAuthState() {
        // `clearSessionLocked` moves the generation and drops the session, then suspends (disk,
        // WebView cookies) before the state says Expired or SignedOut. In that window nothing
        // read as the account is asked again or cleared. Was AskAgain / ClearAndReload: read
        // anonymously.
        val stillSignedIn = AO3AuthState.SignedIn("reader")
        assertEquals(
            Action.None,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = stillSignedIn)
        )
        assertEquals(
            Action.None,
            decide(pageAccount = "reader", readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = stillSignedIn)
        )
        assertEquals(Action.None, decide(pageAccount = "reader", accountNow = null, authNow = stillSignedIn))
    }

    @Test fun anExpiryWhileTheSavedSessionIsCheckedWaitsForTheAuthState() {
        // FIND-4 review round 2, P2-1: at launch the state reads Restoring with the saved session
        // already back, so pages are read as the account. When AO3 refuses that cookie the session
        // is cleared while the state still reads Restoring. Was ClearAndReload / AskAgain: read
        // anonymously, and then None under Expired, so the expiry never showed.
        val restoring = AO3AuthState.Restoring
        assertEquals(Action.None, decide(pageAccount = "reader", accountNow = null, authNow = restoring))
        assertEquals(
            Action.None,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = restoring)
        )
        assertEquals(
            Action.None,
            decide(pageAccount = "reader", readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = restoring)
        )
        // Restoring with nothing read as an account still loads, signed out as before.
        assertEquals(
            Action.AskAgain,
            decide(hasPage = false, readInFlight = true, firstRun = true, accountNow = null, authNow = restoring)
        )
        // Restoring with the saved session back reads as it.
        assertEquals(
            Action.AskAgain,
            decide(hasPage = false, readInFlight = true, firstRun = true, accountNow = "reader", authNow = restoring)
        )
        assertEquals(Action.None, decide(pageAccount = "reader", accountNow = "reader", authNow = restoring))
    }

    @Test fun aRealSignOutStillClearsAndReadsAgain() {
        val signedOut = AO3AuthState.SignedOut
        assertEquals(Action.ClearAndReload, decide(pageAccount = "reader", accountNow = null, authNow = signedOut))
        // A read fenced by the sign-out is asked again, now signed out.
        assertEquals(
            Action.AskAgain,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = "reader",
                accountNow = null, authNow = signedOut)
        )
    }

    @Test fun anAccountSwitchStillClearsAndReadsAgain() {
        assertEquals(
            Action.ClearAndReload,
            decide(pageAccount = "first", accountNow = "second", authNow = AO3AuthState.SignedIn("second"))
        )
    }

    @Test fun signingInAgainAfterAnExpiryReadsThePage() {
        assertEquals(
            Action.AskAgain,
            decide(hasPage = false, accountNow = "reader", authNow = AO3AuthState.SignedIn("reader"), showsSignInError = true)
        )
        // Any other error screen waits for Try Again.
        assertEquals(
            Action.None,
            decide(hasPage = false, accountNow = "reader", authNow = AO3AuthState.SignedIn("reader"))
        )
    }

    @Test fun anExpiryLeavesASignedOutPageAlone() {
        // Nothing on screen was read as the account.
        assertEquals(Action.None, decide(pageAccount = null, accountNow = null, authNow = expired))
        assertEquals(
            Action.None,
            decide(hasPage = false, readInFlight = true, inFlightKnown = true, inFlightAccount = null,
                accountNow = null, authNow = expired)
        )
    }
}
