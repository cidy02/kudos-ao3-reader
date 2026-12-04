import SwiftUI

@MainActor
struct SearchFilterPanelActions {
    let isDocked: Bool
    @Binding var filters: AO3SearchFilters
    @Binding var draft: AO3SearchFilters
    @Binding var showsDockedFilters: Bool
    let resetSearch: () -> Void
    let runSearch: () -> Void

    func apply() {
        if isDocked {
            let committed = SearchDockedFilterDraft.committed(draft: draft, query: filters.query)
            filters = committed
            draft = committed
            showsDockedFilters = false
        }
        runSearch()
    }

    func reset() {
        let reset = SearchDockedFilterDraft.resetDraft(query: filters.query)
        if isDocked {
            draft = reset
            // Apply is disabled once there's nothing to search. Clear here so
            // a tag-only search can return to Browse on Reset alone.
            guard !reset.isSearchable else { return }
        }
        filters = reset
        resetSearch()
    }
}
