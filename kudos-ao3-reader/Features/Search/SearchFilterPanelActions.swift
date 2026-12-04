import SwiftUI

@MainActor
struct SearchFilterPanelActions {
    let isDocked: Bool
    @Binding var filters: AO3SearchFilters
    @Binding var draft: AO3SearchFilters
    @Binding var showsDockedFilters: Bool
    @Binding var results: [AO3WorkSummary]
    @Binding var phase: SearchView.Phase
    @Binding var loadedFilters: AO3SearchFilters?
    @Binding var requestedFilters: AO3SearchFilters?
    let resetHistory: () -> Void
    let dismissClearedSearch: () -> Void
    let runSearch: () -> Void

    func apply() {
        if isDocked {
            let committed = SearchDockedFilterDraft.committed(draft: draft, query: filters.query)
            filters = committed
            draft = committed
            showsDockedFilters = false
            if !committed.isSearchable {
                resetSearch()
                return
            }
        }
        runSearch()
    }

    func reset() {
        let reset = SearchDockedFilterDraft.resetDraft(query: filters.query)
        if isDocked {
            draft = reset
        } else {
            filters = reset
            resetSearch()
        }
    }

    private func resetSearch() {
        resetHistory()
        guard !filters.isSearchable else { return }
        results = []
        phase = .idle
        loadedFilters = nil
        requestedFilters = nil
        dismissClearedSearch()
    }
}
