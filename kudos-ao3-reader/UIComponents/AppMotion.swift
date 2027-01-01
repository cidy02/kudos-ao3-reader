import SwiftUI

/// The app's named motion values (UI consensus: "named motion values that wrap
/// ReduceMotion.swift"). Each carries what Reduce Motion gets instead, so a call site
/// that names a motion cannot forget it. Screens read these; they do not spell the
/// numbers again.
struct AppMotion {
    let full: Animation
    /// nil: the change is immediate under Reduce Motion.
    let reduced: Animation?

    /// Something growing out of a control, and shrinking back into it: one curve both ways.
    static let grow = AppMotion(full: .spring(response: 0.44, dampingFraction: 0.88), reduced: reducedFade)

    /// A drawer that a button moves: quick, and it stops where it belongs. The springs themselves, because
    /// they carry on the speed a finger lets go with.
    static let drawerSpring = Spring(response: 0.3, dampingRatio: 0.88)
    /// A drawer that was thrown, which may run a few points past its place.
    static let thrownDrawerSpring = Spring(response: 0.3, dampingRatio: 0.8)

    /// A selected pill's background sliding to the pill just tapped
    /// (`SubjectSegmentedControl`'s value). Under Reduce Motion it is simply there.
    static let pillGlide = AppMotion(full: .snappy(duration: 0.25), reduced: nil)

    /// The cross-fade Reduce Motion gets in place of movement, at the skeleton
    /// handoff's length so the two never drift apart.
    static let reducedFade: Animation = .easeOut(duration: SkeletonHandoffTiming.reduceMotionCrossFade)

    func resolved(reduceMotion: Bool) -> Animation? { reduceMotion ? reduced : full }
}

/// `withAnimationUnlessReduced` for a named motion: Reduce Motion runs the motion's own
/// stand-in. The view must also swap its scale or offset for opacity there: a fade curve
/// on a scale still scales.
func withMotion(_ motion: AppMotion, reduceMotion: Bool, _ body: () -> Void) {
    if reduceMotion, let reduced = motion.reduced {
        withAnimation(reduced, body)
    } else {
        withAnimationUnlessReduced(motion.full, reduceMotion: reduceMotion, body)
    }
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let motion: AppMotion
    let value: Value

    func body(content: Content) -> some View {
        content.animation(motion.resolved(reduceMotion: reduceMotion), value: value)
    }
}

extension View {
    /// The declarative counterpart to `withMotion`; reads Reduce Motion itself.
    func motion<Value: Equatable>(_ motion: AppMotion, value: Value) -> some View {
        modifier(MotionModifier(motion: motion, value: value))
    }
}
