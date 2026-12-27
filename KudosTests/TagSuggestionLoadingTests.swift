import Testing
@testable import Kudos

/// What `TagPickerView` asks `LoadingHandoff` to draw for its suggestion rows.
/// The view calls `TagSuggestionLoading.phase` with whether that fetch is running
/// and how many rows it has. Nothing here contacts AO3.
struct TagSuggestionLoadingTests {
    @Test func aFetchWithNoRowsYetIsTheSkeleton() {
        #expect(TagSuggestionLoading.phase(isLoading: true, rowCount: 0) == .loading)
        // The last term's rows are still stored, and they are not this search.
        #expect(TagSuggestionLoading.phase(isLoading: true, rowCount: 4) == .loading)
    }

    @Test func rowsArriveAndAnEmptyAnswerIsTheMessage() {
        #expect(TagSuggestionLoading.phase(isLoading: false, rowCount: 3) == .loaded)
        #expect(TagSuggestionLoading.phase(isLoading: false, rowCount: 0) == .empty)
    }

    @Test func anEmptyListKeepsThePromptItHad() {
        // Popular tags came back with none: the search prompt, not "no results".
        #expect(TagSuggestionLoading.placeholder(
            showsPopular: true, searchInactive: true, kind: .character, hasFandomNamed: true
        ) == .searchPrompt)
        // Nothing typed, and no fandom to draw from: say why.
        #expect(TagSuggestionLoading.placeholder(
            showsPopular: false, searchInactive: true, kind: .relationship, hasFandomNamed: false
        ) == .needsFandom)
        // The fandom field has no parent. It keeps the plain prompt.
        #expect(TagSuggestionLoading.placeholder(
            showsPopular: false, searchInactive: true, kind: .fandom, hasFandomNamed: false
        ) == .searchPrompt)
        // A search that matched nothing.
        #expect(TagSuggestionLoading.placeholder(
            showsPopular: false, searchInactive: false, kind: .freeform, hasFandomNamed: true
        ) == .noResults)
    }
}
