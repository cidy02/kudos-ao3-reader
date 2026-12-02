import SwiftUI

/// The row being swiped in one list, so the rows beside it can hide the line
/// they share with it. `cardList()` and `tracksListSwipes()` scope it to one list.
@MainActor
@Observable
final class ListSwipeTracker {
    fileprivate(set) var swiped: (row: ObjectIdentifier, frame: CGRect)?
}

extension EnvironmentValues {
    @Entry var listSwipeTracker: ListSwipeTracker?
    /// Edges of this row that show no line, because it or the row there is
    /// being swiped. `WorkRowSeparator` and the panels' lines read it.
    @Entry var hiddenRowSeparators: VerticalEdge.Set = []
}

extension View {
    /// Shares swipe state within a List that keeps its own style.
    func tracksListSwipes() -> some View {
        modifier(ListSwipeTracking())
    }

    /// A row line at `edge` that goes while a swipe touches it.
    func hidesWhileSwiped(_ edge: VerticalEdge.Set) -> some View {
        modifier(SwipeHiddenSeparator(edge: edge))
    }

    /// The row's background, and what Mail and Messages do to a row under a
    /// swipe: the lines above and below go, it takes a lighter fill, and its
    /// edges round. iOS does this for its own cells; a row with its own
    /// background and lines has to do it itself.
    ///
    /// Takes the row's insets too: they go outside the measuring.
    func swipeLiftRow(
        insets: EdgeInsets, radius: CGFloat = ListSwipeLift.radius, gutter: CGFloat = 0, fillTop: CGFloat = 0,
        @ViewBuilder background: @escaping (_ hiddenSeparators: VerticalEdge.Set) -> some View
    ) -> some View {
        modifier(SwipeLiftRow(
            insets: insets, radius: radius, gutter: gutter, fillTop: fillTop, background: background
        ))
    }

    /// Keeps a grouped List's own insets, outer corners and separators at rest.
    /// A nil fill uses the native row background.
    func groupedSwipeLiftRow(fill: Color? = nil, highlight: Color = .clear) -> some View {
        #if os(iOS)
        modifier(SwipeLiftRow(
            insets: nil, radius: ListSwipeLift.radius, gutter: 0, fillTop: 0,
            hidesNativeSeparators: true, usesNativeBackground: fill == nil
        ) { hidden in
            let shape = UnevenRoundedRectangle(cornerRadii: ListSwipeLift.cornerRadii(rounding: hidden))
            return shape.fill(fill ?? Color(uiColor: .secondarySystemGroupedBackground))
                .overlay { shape.fill(highlight) }
        })
        #else
        listRowBackground(fill)
        #endif
    }
}

enum ListSwipeLift {
    /// Messages, iOS 27 (measured on the simulator).
    static let radius: CGFloat = 26
    static let lift: Animation = .easeOut(duration: 0.18)
    /// iOS sets a closing row's final position at once and only animates the
    /// drawing, so the fade runs alongside the slide.
    static let settle: Animation = .easeIn(duration: 0.4)

    /// Which lines a row with `frame` shows while `swiped` is being swiped.
    static func hiddenSeparators(of frame: CGRect, swiped: CGRect?, isSwiped: Bool) -> VerticalEdge.Set {
        guard let swiped else { return [] }
        if isSwiped { return .all }
        var edges: VerticalEdge.Set = []
        if abs(frame.maxY - swiped.minY) < 2 { edges.insert(.bottom) }
        if abs(frame.minY - swiped.maxY) < 2 { edges.insert(.top) }
        return edges
    }

    /// Round each edge opened by a swipe, including the edge on its neighbour.
    static func cornerRadii(rounding edges: VerticalEdge.Set) -> RectangleCornerRadii {
        let top = edges.contains(.top) ? radius : 0
        let bottom = edges.contains(.bottom) ? radius : 0
        return RectangleCornerRadii(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top)
    }
}

extension ReaderTheme {
    /// Lighter than a dark page, darker than a light one, as Messages. Sepia's takes
    /// less: its secondary ink is 5.0:1 on the page and has to stay above 4.5:1.
    var swipeLiftFill: Color { glassFill(self == .sepia ? 0.08 : 0.16) }
}

private struct ListSwipeTracking: ViewModifier {
    @State private var tracker = ListSwipeTracker()

    func body(content: Content) -> some View {
        content.environment(\.listSwipeTracker, tracker)
    }
}

private struct SwipeHiddenSeparator: ViewModifier {
    let edge: VerticalEdge.Set
    @Environment(\.hiddenRowSeparators) private var hidden

    func body(content: Content) -> some View {
        content.opacity(hidden.contains(edge) ? 0 : 1)
    }
}

private struct SwipeLiftRow<Background: View>: ViewModifier {
    let insets: EdgeInsets?
    let radius: CGFloat
    let gutter: CGFloat
    let fillTop: CGFloat
    var hidesNativeSeparators = false
    var usesNativeBackground = false
    let background: (VerticalEdge.Set) -> Background

    @Environment(ThemeManager.self) private var theme: ThemeManager?
    @Environment(\.listSwipeTracker) private var tracker
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var place = RowPlace()
    @State private var isSwiped = false

    @ViewBuilder
    func body(content: Content) -> some View {
        let swiped = tracker?.swiped
        let hidden = swiped == nil ? [] : ListSwipeLift.hiddenSeparators(
            of: place.frame ?? .null, swiped: swiped?.frame, isSwiped: isSwiped
        )
        // Measured before the row traits: a geometry modifier between them and
        // the List drops the insets (T-292).
        let row = content
            .environment(\.hiddenRowSeparators, hidden)
            .background { RowProbe(place: place) }
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minX }, action: { _ in track() })
            .onDisappear { setSwiped(false) }
            // The last event of a closing swipe can come before the cell is back.
            .task(id: isSwiped) {
                while isSwiped, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                    guard !Task.isCancelled else { return }
                    track()
                }
            }
            .listRowInsets(insets)
        let rowBackground = ZStack {
            background(hidden)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                // A system-coloured row follows the sheet's own light or dark (the reader's
                // sheets can be dark under a Light app); an explicit fill follows the app theme.
                .fill(usesNativeBackground ? Color.primary.opacity(0.16) : (theme?.appTheme ?? .light).swipeLiftFill)
                .padding(.horizontal, gutter)
                .padding(.top, fillTop)
                .opacity(isSwiped ? 1 : 0)
        }
        .environment(\.hiddenRowSeparators, hidden)

        if hidesNativeSeparators {
            row
                .listRowSeparator(.hidden, edges: hidden)
                .listRowBackground(usesNativeBackground && hidden.isEmpty ? nil : rowBackground)
        } else {
            row.listRowBackground(rowBackground)
        }
    }

    /// The row moved sideways on screen: a swipe, or a push, a pop or a sheet
    /// taking the whole list along. The cell knows which.
    private func track() {
        setSwiped(place.isSwiped)
    }

    private func setSwiped(_ swiped: Bool) {
        guard swiped != isSwiped, let tracker else { return }
        withAnimationUnlessReduced(
            swiped ? ListSwipeLift.lift : ListSwipeLift.settle, reduceMotion: reduceMotion
        ) {
            isSwiped = swiped
            if swiped, let frame = place.frame {
                tracker.swiped = (ObjectIdentifier(place), frame)
            } else if tracker.swiped?.row == ObjectIdentifier(place) {
                tracker.swiped = nil
            }
        }
    }
}

/// The list cell a row is in. Not observed: it is read when something moves.
@MainActor
private final class RowPlace {
    #if os(iOS)
    weak var probe: UIView?

    private var cell: UICollectionViewCell? {
        probe.flatMap { sequence(first: $0, next: \.superview).lazy.compactMap { $0 as? UICollectionViewCell }.first }
    }

    var isSwiped: Bool { cell?.configurationState.isSwiped == true }
    /// In the list's content. A swipe moves the cell, but not up or down.
    var frame: CGRect? { cell?.frame }
    #else
    let isSwiped = false
    let frame: CGRect? = nil
    #endif
}

#if os(iOS)
private struct RowProbe: UIViewRepresentable {
    let place: RowPlace

    func makeUIView(context _: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        place.probe = view
        return view
    }

    func updateUIView(_: UIView, context _: Context) {}
}
#else
private struct RowProbe: View {
    let place: RowPlace
    var body: some View { EmptyView() }
}
#endif
