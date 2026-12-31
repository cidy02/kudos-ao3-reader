import SwiftUI

/// The place of a line above a section's rows (counts, a tally) that is not one of
/// its skeleton rows. When nothing takes the place, as when the load fails, it
/// fades with them and its space closes with theirs. A line that does arrive wears
/// `.handoffRow` with the same placeholder instead.
struct HandoffPlaceholderLine<Line: View>: View {
    let handoff: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    @ViewBuilder var line: () -> Line

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        line()
            .environment(\.skeletonPulseSource, handoff)
            .opacity(opacity)
            .accessibilityHidden(true)
    }

    private var opacity: Double {
        switch handoff.stage(for: phase) {
        case .waiting, .settled: 0
        case .skeleton: 1
        case .fading: handoff.visual(phase: phase, reduceMotion: reduceMotion).skeletonOpacity
        }
    }
}

extension LoadingHandoffModel {
    /// Whether a `HandoffPlaceholderLine` still has its place in the list.
    func keepsPlaceholder(for phase: LoadingHandoffPhase) -> Bool {
        phase == .loading || stage(for: phase) == .fading
    }
}
