import Foundation

/// What `MediaBrowserView` asks `LoadingHandoff` to draw for the category grid.
enum BrowseCategoryLoading {
    /// Cards once the names are in and the counts have caught up, or the grace
    /// period has. A failed first read is the error. An empty answer is not left
    /// on the skeleton: the live parser throws when AO3 lists none, and a
    /// preloaded empty list still has to say so.
    static func phase(
        failed: Bool, categoryCount: Int, countsSettled: Bool, everyCountKnown: Bool
    ) -> LoadingHandoffPhase {
        if categoryCount > 0, countsSettled || everyCountKnown { return .loaded }
        if failed { return .failed }
        if categoryCount == 0, countsSettled { return .empty }
        return .loading
    }

    /// Nil unless the categories stayed on screen and the refresh that kept them failed.
    static func keptRefreshFailure(message: String?, showingCategories: Bool) -> String? {
        guard showingCategories, let message, !message.isEmpty else { return nil }
        return message
    }
}
