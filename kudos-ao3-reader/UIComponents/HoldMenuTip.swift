import SwiftUI
import TipKit

/// Shown once on the Library page: a work's hold menu is easy to miss.
nonisolated struct HoldMenuTip: Tip {
    var title: Text { Text("Touch and hold a work to add it to a queue") }

    var options: [any TipOption] {
        // An explicit return: no result builder to guess at.
        return [Tips.MaxDisplayCount(1)]
    }
}

/// The tip's place above the shelves.
struct HoldMenuTipRow: View {
    var body: some View {
        TipView(HoldMenuTip())
            .padding(.horizontal, 16)
    }
}
