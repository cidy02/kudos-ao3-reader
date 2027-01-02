import SwiftUI

extension View {
    /// A tap on the four squares lists what they mean, in the words VoiceOver
    /// already reads.
    func explainsOnTap(_ words: [String]) -> some View {
        modifier(StatusSquaresExplainer(words: words))
    }
}

private struct StatusSquaresExplainer: ViewModifier {
    let words: [String]
    @State private var isShowing = false

    func body(content: Content) -> some View {
        Button { isShowing = true } label: { content }
            .buttonStyle(.plain)
            .layoutFreeHitTarget { isShowing = true }
            .accessibilityHint("Shows what the squares mean")
            .popover(isPresented: $isShowing) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(words.enumerated(), id: \.offset) { _, word in
                        Text(word)
                    }
                }
                .font(.subheadline)
                .padding(16)
                .presentationCompactAdaptation(.popover)
            }
    }
}
