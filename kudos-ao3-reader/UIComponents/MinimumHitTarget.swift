import SwiftUI

/// Pads a control's tappable/hit region up to Apple's HIG minimum without growing
/// its visible glyph, background, or bordered chrome — only the invisible margin
/// around the already-rendered control grows.
///
/// Apply this as the LAST modifier on an already-styled control — after
/// `.buttonStyle`, `.buttonBorderShape`, `.controlSize`, `.tint`, and any
/// `.gesture`/`.contentShape`. Applied earlier (inside a label, before the
/// button/menu closure ends), a `.frame` instead grows the size a bordered/glass
/// style measures itself against and enlarges the *visible* chrome — see
/// `ReaderView.navButton`, which intentionally does that to reach a real 44pt
/// circle. This modifier is for the opposite case: a control that must stay
/// visually small but still needs a full-size invisible tap margin.
private struct MinimumHitTargetModifier: ViewModifier {
    let size: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(minWidth: size, minHeight: size)
            .contentShape(Rectangle())
    }
}

extension View {
    /// Grows this view's hit-testable area to at least `size`×`size` points while
    /// leaving its rendered appearance untouched. Defaults to 44pt, Apple's HIG
    /// minimum for a direct tap target; pass a smaller floor (e.g. 28) only for a
    /// control deliberately boxed tightly against other small controls, where a
    /// full 44pt region would visually overlap its neighbors.
    func minimumHitTarget(_ size: CGFloat = 44) -> some View {
        modifier(MinimumHitTargetModifier(size: size))
    }
}

extension View {
    /// A 44pt tap area that takes no layout space: the control keeps its drawn
    /// size and the extra area rides in a background. For a small control in a
    /// line whose height must not grow — `minimumHitTarget` makes the whole line
    /// 44pt tall, which put a section header ~15pt further from its cards than
    /// the spec, and a comment's name below its avatar.
    func layoutFreeHitTarget(_ size: CGFloat = 44, action: @escaping () -> Void) -> some View {
        background {
            Color.clear
                .frame(minWidth: size, minHeight: size)
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// A 44pt-high tap area for one pill in a horizontal rail. A scroller only
    /// takes touches inside its own bounds, so the area has to be laid out:
    /// pair it with `pillRailHitMargin()` on the rail, which gives the height back.
    func pillHitTarget() -> some View {
        frame(minHeight: 44).contentShape(Rectangle())
    }

    /// On a rail of `pillHitTarget()` pills: cancels the height they add, so the
    /// rail sits where it did.
    func pillRailHitMargin() -> some View {
        modifier(PillRailHitMargin())
    }
}

private struct PillRailHitMargin: ViewModifier {
    /// A pill's text size; its height is that line plus 7pt above and below.
    @ScaledMetric(relativeTo: .footnote) private var textSize: CGFloat = 13

    func body(content: Content) -> some View {
        content.padding(.vertical, -PillRailHit.margin(textSize: textSize))
    }
}

nonisolated enum PillRailHit {
    static func margin(textSize: CGFloat) -> CGFloat {
        max(0, (44 - (textSize * 1.2 + 14).rounded(.up)) / 2)
    }
}
