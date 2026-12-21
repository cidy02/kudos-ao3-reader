package io.github.cidy02.kudos.browse

/**
 * What a fandom or tag works page does when it is shown and when the AO3 session changes (FIND-4).
 *
 * Signed in, these pages are read in the reader's session, as iOS `FandomWorksView` and
 * `TagWorksView` do, so they can hold restricted works. Two rules meet here:
 *
 * - AGENTS rule 10: load once; read AO3 again only on a pull, after a write, a sign-in or
 *   sign-out, or past a freshness window, and never blank a page already on screen while
 *   reloading. Showing the page again is never a reason.
 * - A page read as one account must not stay on screen under another account, or signed out.
 *   That page is cleared first, then read again from page 1.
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
        ClearAndReload
    }

    /**
     * @param hasPage a page of works is on screen (settled or being reloaded).
     * @param pageAccount the account that page was read as; null when read signed out.
     * @param readInFlight the screen is loading (first load, paging, filters or a refresh).
     * @param inFlightAccount the account the read in flight was started as, when known.
     * @param inFlightKnown this screen started the read in flight since it was last shown.
     * @param accountNow the account reads go out as now; null when signed out.
     * @param firstRun the screen has just been shown (first composition of this entry).
     */
    fun decide(
        hasPage: Boolean,
        pageAccount: String?,
        readInFlight: Boolean,
        inFlightAccount: String?,
        inFlightKnown: Boolean,
        accountNow: String?,
        firstRun: Boolean
    ): Action {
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
        return Action.None
    }
}
