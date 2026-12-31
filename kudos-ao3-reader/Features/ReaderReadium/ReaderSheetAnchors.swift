#if os(iOS)
import SwiftUI

/// The reader controls a sheet or the Duo settings panel grows out of.
enum ReaderSheetOrigin: Hashable {
    /// The ••• button, for everything asked from the fan or the Duo's More menu.
    case more
    case contents
    /// The Duo bars' Aa.
    case settings
    /// The Read Aloud bar's waveform.
    case speech

    init?(itemID: String) {
        switch itemID {
        case "contents": self = .contents
        case "settings": self = .settings
        default: return nil
        }
    }
}

/// Where those controls stand. The reader's chrome is drawn inside its own hosting controller
/// (`ReaderDismissPeelHost`), out of reach of the namespace its sheets use, so each control
/// reports its frame here and `ReaderSheetAnchorLayer` stands in for it beside the sheets.
@MainActor @Observable
final class ReaderSheetAnchors {
    /// The reader card's own space; it fills the host, as the stand-in layer does.
    nonisolated static let space = "readerCard"

    private(set) var frames: [ReaderSheetOrigin: CGRect] = [:]

    /// What each sheet grows out of, fixed while it is up. Nil is a plain sheet: nothing on
    /// screen asked for it (a link, a debug route).
    var panel: ReaderSheetOrigin?
    var speech: ReaderSheetOrigin?
    var workDetail: ReaderSheetOrigin?

    struct FocusReturn: Equatable {
        let origin: ReaderSheetOrigin
        let count: Int
    }

    /// The control VoiceOver goes back to once what it opened has closed.
    private(set) var focusReturn: FocusReturn?

    func report(_ origin: ReaderSheetOrigin, frame: CGRect) {
        guard frame.width > 0, frame.height > 0, frames[origin] != frame else { return }
        frames[origin] = frame
    }

    /// `origin`, if it is somewhere a sheet can grow out of.
    func placed(_ origin: ReaderSheetOrigin) -> ReaderSheetOrigin? {
        frames[origin] == nil ? nil : origin
    }

    /// The panel (the sheet, or the Duo's settings panel) has closed: VoiceOver goes back to
    /// whichever control asked for it.
    func panelClosed(returnsFocus: Bool = true) {
        if returnsFocus { returnFocus(to: panel) }
        panel = nil
    }

    func returnFocus(to origin: ReaderSheetOrigin?) {
        guard let origin else { return }
        focusReturn = FocusReturn(origin: origin, count: (focusReturn?.count ?? 0) + 1)
    }
}

extension EnvironmentValues {
    /// Set on the reader card's content; read by its controls.
    @Entry var readerSheetAnchors: ReaderSheetAnchors? = nil
}

extension View {
    /// Reports where this control stands. Nil: not a control anything grows out of.
    @ViewBuilder
    func readerSheetAnchor(_ origin: ReaderSheetOrigin?) -> some View {
        if let origin { modifier(ReaderSheetAnchorModifier(origin: origin)) } else { self }
    }

    /// Takes VoiceOver's focus back when what this control opened closes.
    @ViewBuilder
    func readerSheetFocus(_ origin: ReaderSheetOrigin?) -> some View {
        if let origin { modifier(ReaderSheetFocusModifier(origin: origin)) } else { self }
    }

    /// Both, for a control that is its own accessibility element.
    func readerSheetControl(_ origin: ReaderSheetOrigin?) -> some View {
        readerSheetFocus(origin).readerSheetAnchor(origin)
    }
}

private struct ReaderSheetAnchorModifier: ViewModifier {
    @Environment(\.readerSheetAnchors) private var anchors
    let origin: ReaderSheetOrigin

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(ReaderSheetAnchors.space))
        } action: { frame in
            anchors?.report(origin, frame: frame)
        }
    }
}

private struct ReaderSheetFocusModifier: ViewModifier {
    @Environment(\.readerSheetAnchors) private var anchors
    @AccessibilityFocusState private var isFocused: Bool
    let origin: ReaderSheetOrigin

    func body(content: Content) -> some View {
        content
            .accessibilityFocused($isFocused)
            .onChange(of: anchors?.focusReturn) { _, request in
                if request?.origin == origin { isFocused = true }
            }
    }
}

/// Invisible stand-ins at the controls' places, in the tree that presents the sheets.
struct ReaderSheetAnchorLayer: View {
    let anchors: ReaderSheetAnchors

    var body: some View {
        ZStack {
            ForEach(anchors.frames.map { ($0.key, $0.value) }, id: \.0) { origin, frame in
                Color.clear
                    .frame(width: frame.width, height: frame.height)
                    .sheetOrigin(origin)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// How the Duo's Themes & Settings panel comes out of Aa and folds back into it
/// (origin-aware menus, section 4). The panel is two layers, the card and its contents, so the
/// contents can fade first on close while the card is still on its way to the button.
struct ReaderPanelGrowTransition: Transition {
    enum Layer { case card, contents }

    static let openingScale: CGFloat = 0.6
    static let foldedScale: CGFloat = 0.12
    static let quickFade: TimeInterval = 0.1

    let layer: Layer
    /// Both in the full host the panel layer fills.
    let points: Points
    let reduceMotion: Bool

    struct Points: Equatable {
        /// Aa's centre, held to the panel's edge: where the panel grows from.
        var open: UnitPoint
        /// Aa's own centre: where the card folds away to.
        var fold: UnitPoint

        /// Without a known control the panel grows from its own middle.
        static func resolve(control: CGRect?, panel: CGRect, container: CGSize) -> Points {
            guard container.width > 0, container.height > 0 else { return Points(open: .center, fold: .center) }
            let target = control.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: panel.midX, y: panel.midY)
            func unit(_ point: CGPoint) -> UnitPoint {
                UnitPoint(x: point.x / container.width, y: point.y / container.height)
            }
            let held = CGPoint(
                x: min(max(target.x, panel.minX), panel.maxX), y: min(max(target.y, panel.minY), panel.maxY)
            )
            return Points(open: unit(held), fold: unit(target))
        }
    }

    static func scale(for phase: TransitionPhase, reduceMotion: Bool) -> CGFloat {
        guard !reduceMotion else { return 1 }
        switch phase {
        case .willAppear: return openingScale
        case .identity: return 1
        case .didDisappear: return foldedScale
        }
    }

    func body(content: Content, phase: TransitionPhase) -> some View {
        // The closing card fades along the whole fold; everything else fades quickly.
        let fadesWithFold = reduceMotion || (layer == .card && phase == .didDisappear)
        content
            .scaleEffect(
                Self.scale(for: phase, reduceMotion: reduceMotion),
                anchor: phase == .didDisappear ? points.fold : points.open
            )
            .animation(fadesWithFold ? nil : .easeOut(duration: Self.quickFade)) {
                $0.opacity(phase.isIdentity || fadesWithFold ? 1 : 0)
            }
            .opacity(phase.isIdentity || !fadesWithFold ? 1 : 0)
    }
}
#endif
