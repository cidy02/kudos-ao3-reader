import SwiftUI

/// Owner, 2026-10-01: scrolling down hides the top chrome and scrolling back up
/// (or returning to the top) brings it back, as other apps do. The tab bar's
/// half is `tabBarMinimizeBehavior` on the root `TabView`, only while something plays.
///
/// With `isHidden` bound, the caller hides its own chrome (Account floats a gear
/// over a bar-less page) and the navigation bar is left alone.
struct ScrollAwayTopChrome: ViewModifier {
    var external: Binding<Bool>?
    @State private var own = false
    /// How far the scroll has gone one way. Not read by `body`, so it redraws nothing.
    @State private var distance: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isHidden: Bool { external?.wrappedValue ?? own }

    func body(content: Content) -> some View {
        #if os(iOS)
        if external == nil {
            observed(content).toolbarVisibility(isHidden ? .hidden : .visible, for: .navigationBar)
        } else {
            observed(content)
        }
        #else
        content
        #endif
    }

    #if os(iOS)
    private func observed(_ content: Content) -> some View {
        content
            // Direction from the raw offset: only scrolling moves it. Hiding the
            // bar changes the top inset, and an inset-based reading fed that back
            // as a scroll and toggled the bar forever at the bottom of a list.
            .onScrollGeometryChange(for: Position.self) { geometry in
                Position(
                    offset: geometry.contentOffset.y,
                    fromTop: geometry.contentOffset.y + geometry.contentInsets.top
                )
            } action: { old, new in
                let next = Self.scrolled(
                    Travel(isHidden: isHidden, distance: distance),
                    from: old.offset, to: new.offset, fromTop: new.fromTop
                )
                distance = next.distance
                guard next.isHidden != isHidden else { return }
                // Reduce Motion keeps a short fade.
                withAnimation(reduceMotion ? .linear(duration: 0.15) : .easeInOut(duration: 0.22)) {
                    if let external { external.wrappedValue = next.isHidden } else { own = next.isHidden }
                }
            }
    }
    #endif

    struct Position: Equatable {
        let offset: CGFloat
        let fromTop: CGFloat
    }

    /// Whether the chrome is hidden, and how far the scroll has gone since it last
    /// turned round: down counts up, up counts down.
    nonisolated struct Travel: Equatable, Sendable {
        var isHidden = false
        var distance: CGFloat = 0
    }

    /// Hides after 32 points down and shows after 24 points up, slow or fast; near
    /// the top it always shows.
    nonisolated static func scrolled(
        _ travel: Travel, from old: CGFloat, to new: CGFloat, fromTop: CGFloat
    ) -> Travel {
        guard fromTop > 44 else { return Travel() }
        let delta = new - old
        var next = travel
        // A wobble of a point or less does not start the count again.
        next.distance = delta * travel.distance < 0 && abs(delta) > 1 ? delta : travel.distance + delta
        next.distance = min(32, max(-24, next.distance))
        if next.distance >= 32 { next.isHidden = true }
        if next.distance <= -24 { next.isHidden = false }
        return next
    }
}

extension View {
    /// For a tab's root scroll view (see `ScrollAwayTopChrome`).
    func scrollAwayTopChrome(isHidden: Binding<Bool>? = nil) -> some View {
        modifier(ScrollAwayTopChrome(external: isHidden))
    }
}
