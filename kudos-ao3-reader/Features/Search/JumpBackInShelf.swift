import SwiftUI

/// Board 13: Jump Back In, a row of fandom chips under its heading.
struct JumpBackInShelf: View {
    let picks: [MediaBrowserView.JumpBackInPick]
    var foldPaneWidth: CGFloat?
    let onSelect: (String) -> Void

    var body: some View {
        if !picks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Jump Back In")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.isHeader)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(picks, id: \.fandom) { pick in
                            JumpBackInCard(pick: pick, peers: picks.map(\.fandom), foldPaneWidth: foldPaneWidth) {
                                onSelect(pick.fandom)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .horizontalScrollViewport(preservesShadows: true, cardGutter: 16)
            }
        }
    }
}
