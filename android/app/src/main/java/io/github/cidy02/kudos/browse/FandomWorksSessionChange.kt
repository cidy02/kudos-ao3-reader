package io.github.cidy02.kudos.browse

import io.github.cidy02.kudos.auth.AO3AuthState

/**
 * What a fandom or tag works page does when it is shown and when the AO3 session changes (FIND-4).
 *
 * Signed in, these pages are read in the reader's session, as iOS `FandomWorksView` and
 * `TagWorksView` do, so they can hold restricted works. Three rules meet here:
 *
 * - AGENTS rule 10: load once; read AO3 again only on a pull, after a write, a sign-in or
 *   sign-out, or past a freshness window, and never blank a page already on screen while
 *   reloading. Showing the page again is never a reason.
 * - A page read as one account must not stay on screen under another account, or signed out.
 *   That page is cleared first, then read again from page 1.
 * - A signed-in read is never retried publicly (AO3_NETWORKING_POLICY; Android DECISIONS
 *   2026-10-15, A59 #1). When AO3 refuses the session (`sessionDidExpire`, auth state
 *   [AO3AuthState.Expired]), a page read as the account is cleared and the sign-in-again error
 *   is shown with Try Again; nothing is read until the reader taps it or signs in again.
 *
 * A page read signed out stays on screen while it is read again after a sign-in: it holds
 * nothing of any account's.
 */
internal object FandomWorksSessionChange {
    enum class Action {
        /** Nothing to read. */
        None,

        /** Ask again for the read that was in flight (first load, or a read the session fenced). */
        AskAgain,

        /** Read the page on screen again in the new session, keeping it shown meanwhile. */
        ReloadKeepingPage,

        /** Clear the page on screen (another account's) and read page 1 in the new session. */
        ClearAndReload,

        /**
         * The session expired: clear what was read as the account, drop any read in flight and
         * show the sign-in-again error with Try Again. Read nothing.
         */
        ShowSignInError
    }

    /**
     * @param hasPage a page of works is on screen (settled or being reloaded).
     * @param pageAccount the account that page was read as; null when read signed out.
     * @param readInFlight the screen is loading (first load, paging, filters or a refresh).
     * @param inFlightAccount the account the read in flight was started as, when known.
     * @param inFlightKnown this screen started the read in flight since it was last shown.
     * @param accountNow the account reads go out as now; null when signed out.
     * @param firstRun the screen has just been shown (first composition of this entry).
     * @param authNow the auth state now; null when the screen is given none (then an account
     *   leaving is taken as a sign-out, as before).
     * @param showsSignInError the screen shows the sign-in-again error and no page.
     */
    fun decide(
        hasPage: Boolean,
        pageAccount: String?,
        readInFlight: Boolean,
        inFlightAccount: String?,
        inFlightKnown: Boolean,
        accountNow: String?,
        firstRun: Boolean,
        authNow: AO3AuthState? = null,
        showsSignInError: Boolean = false
    ): Action {
        val readAsAccount = (hasPage && pageAccount != null) ||
            (readInFlight && inFlightKnown && inFlightAccount != null)

        // Mid-change: `clearSessionLocked` moves the generation and drops the session before the
        // auth state says why (expired or signed out), and it suspends in between (disk, WebView
        // cookies). Until the state catches up, nothing read as the account may be cleared or
        // asked again: an expiry seen here as a sign-out would be read again anonymously. The
        // state's own change runs this again.
        //
        // At launch the state reads Restoring while the saved session is already back and pages
        // are read as it. If AO3 refuses that cookie, the session is cleared while the state still
        // reads Restoring (FIND-4 review round 2, P2-1). Restoring with nobody signed in and
        // something read as the account exists only inside that window: the removal-pending and
        // no-saved-session branches never had a session to read as.
        val midChange = (authNow is AO3AuthState.SignedIn && authNow.username != accountNow) ||
            (authNow is AO3AuthState.Restoring && accountNow == null)
        if (midChange && readAsAccount) return Action.None

        // AO3 refused the cookie. Never read the page again anonymously by itself.
        if (authNow is AO3AuthState.Expired && accountNow == null && readAsAccount) {
            return Action.ShowSignInError
        }

        if (hasPage && pageAccount != null && pageAccount != accountNow) return Action.ClearAndReload
        if (readInFlight) {
            // Shown again with a read that the screen left behind (its scope went with it), or the
            // first load: start it. Otherwise only a read the change touched is asked again: a
            // signed-in read is fenced by any session change, and a signed-out one was read as
            // the wrong account once someone is signed in.
            if (firstRun || !inFlightKnown) return Action.AskAgain
            return if (inFlightAccount != null || accountNow != null) Action.AskAgain else Action.None
        }
        if (hasPage && pageAccount != accountNow) return Action.ReloadKeepingPage
        // The sign-in-again error, and now someone is signed in: read the page in that session.
        if (!hasPage && showsSignInError && accountNow != null) return Action.AskAgain
        return Action.None
    }
}
