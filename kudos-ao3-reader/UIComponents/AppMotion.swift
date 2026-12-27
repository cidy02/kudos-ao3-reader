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

extension EnvironmentValues {
    /// Pins Reduce Motion for this subtree. Nil follows the system. The system value cannot be
    /// overridden from a test, so a test sets this instead.
    @Entry var motionReduceMotionOverride: Bool? = nil
}

private struct MotionModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.motionReduceMotionOverride) private var reduceMotionOverride
    let motion: AppMotion
    let value: Value

    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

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
