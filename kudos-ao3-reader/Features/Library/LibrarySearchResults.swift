import SwiftUI

/// The Library page while it is searched: every match in the Library, wherever it is
/// shelved, as the same rows the shelves draw.
struct LibrarySearchResults<Row: View>: View {
    let works: [SavedWork]
    let query: String
    let row: (SavedWork) -> Row

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(works) { work in
                    row(work)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .noSearchMatches(works.isEmpty, query: query)
    }
}
