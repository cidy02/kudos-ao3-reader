import Foundation

// Search's small rules, kept out of the view so tests can call them.

/// What closing the filter panel without Apply puts back: the filters of the results on
/// screen or, during a search's first load, of the request on its way. The typed query is
/// not the panel's, and stays. In Browse there is no search to go back to, so the panel's
/// edits stand: nil.
enum SearchPanelClose {
    static func restored(
        live: AO3SearchFilters, loaded: AO3SearchFilters?, requested: AO3SearchFilters?,
        isIdle: Bool
    ) -> AO3SearchFilters? {
        guard !isIdle, var restored = loaded ?? requested else { return nil }
        restored.query = live.query
        return restored
    }
}

/// Which page Try Again reloads after a failed search load. With results on
/// screen the failure was a next-page load or refresh, so the page asked for (or,
/// failing that, the one showing) is retried; `runSearch` would drop the reader
/// back on page 1. With nothing on screen the first load failed, and nil tells
/// the caller to run the search again from the top.
enum SearchRetry {
    static func page(requested: Int?, current: Int, hasResults: Bool) -> Int? {
        guard hasResults else { return nil }
        return requested ?? current
    }
}

/// Pure rules separating the docked Duo Filters draft from the applied search on screen:
/// panel edits stay in `draft` until Show Works commits them, while results, pagination,
/// refresh and results-toolbar Save remain bound to `applied`.
enum SearchDockedFilterDraft {
    static func syncedDraft(_ draft: AO3SearchFilters, query: String) -> AO3SearchFilters {
        var updated = draft
        updated.query = query
        return updated
    }

    static func committed(draft: AO3SearchFilters, query: String) -> AO3SearchFilters {
        var committed = draft
        committed.query = query
        return committed
    }

    static func resetDraft(query: String) -> AO3SearchFilters {
        AO3SearchFilters(query: query)
    }

    /// Result filter chips open `.searchFilters` when Filters is presented on demand,
    /// but never claim router panel ownership in the Duo's docked layout
    /// (which would leave `AppRouter.openAO3Link` waiting for a dismissal).
    static func shouldOpenRouterPanel(isFiltersDocked: Bool) -> Bool {
        !isFiltersDocked
    }
}
