import SwiftUI

/// The Library pages' search: the title, author, fandom and the reader's own tags of
/// what a page lists, narrowed in place. A covered or hidden work never matches, so it
/// is never counted until it is revealed.
enum LibrarySearch {
    static func isSearching(_ query: String) -> Bool {
        !WorkSearchIndex.terms(from: query).isEmpty
    }

    /// `works` with only those holding every word of `query`. An empty query changes nothing.
    static func narrow(_ works: [SavedWork], to query: String, gate: PrivacyGate, hideMature: Bool) -> [SavedWork] {
        let terms = WorkSearchIndex.terms(from: query)
        guard !terms.isEmpty else { return works }
        return works.filter { work in
            !gate.isConcealed(work, enabled: hideMature)
                && holds(terms, in: [work.title, work.author] + work.workFandoms + work.tags.map(\.name))
        }
    }

    /// Collections, queues, authors and tags are found by their names.
    static func matches(name: String, query: String) -> Bool {
        holds(WorkSearchIndex.terms(from: query), in: [name])
    }

    private static func holds(_ terms: [String], in parts: [String]) -> Bool {
        let text = WorkSearchIndex.normalize(parts.joined(separator: "\n"))
        return terms.allSatisfy { text.contains($0) }
    }
}

extension View {
    /// The system search field of a Library page. `alwaysShown` keeps it in view from
    /// the start; other pages show it when pulled down. `noMatches` says the page has
    /// works but none holds the words.
    @ViewBuilder
    func librarySearch(_ query: Binding<String>, alwaysShown: Bool = false, noMatches: Bool = false) -> some View {
        let page = noSearchMatches(noMatches, query: query.wrappedValue)
        #if os(iOS)
        page.searchable(
            text: query,
            placement: .navigationBarDrawer(displayMode: alwaysShown ? .always : .automatic),
            prompt: "Search"
        )
        #else
        page.searchable(text: query, prompt: "Search")
        #endif
    }

    /// The system's "No Results" over a list that a search has emptied.
    func noSearchMatches(_ empty: Bool, query: String) -> some View {
        overlay {
            if empty, LibrarySearch.isSearching(query) {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}
