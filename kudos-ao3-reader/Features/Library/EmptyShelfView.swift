import SwiftUI

/// A shelf page with nothing on it: the state, one line, and the next step where one helps.
struct EmptyShelfView: View {
    let kind: LibrarySectionKind

    @Environment(AppRouter.self) private var router

    var body: some View {
        ContentUnavailableView {
            Label(kind.emptyTitle, systemImage: kind.emptyIcon)
        } description: {
            Text(kind.emptyLine)
        } actions: {
            if kind.offersBrowse {
                Button("Browse AO3") { router.selection = .browse }
                    .buttonStyle(.kudosPrimary)
            }
        }
    }
}
