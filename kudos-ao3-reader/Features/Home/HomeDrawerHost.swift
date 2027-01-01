#if os(iOS)
import SwiftUI
import UIKit

extension View {
    /// Puts Home's sidebar underneath the tabs. They move aside as one page, at full size, and stay
    /// the same views throughout.
    func homeDrawerHost() -> some View { modifier(HomeDrawerHost()) }

    /// On Home's first page. A page can open over it while the sidebar is out: a book that was still
    /// downloading when the sidebar was opened. It is not in Home's path, so the router does not know of it.
    func closesHomeDrawerUnderAnotherPage() -> some View { modifier(HomeDrawerFirstPage()) }
}

private struct HomeDrawerFirstPage: ViewModifier {
    @Environment(HomeDrawerModel.self) private var model: HomeDrawerModel?

    func body(content: Content) -> some View {
        content.onDisappear { model?.letGoAndClose() }
    }
}

/// Decides whether this window has the sidebar and when it must close, and leaves the drawing and
/// the movement to `HomeDrawerStage`.
private struct HomeDrawerHost: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(PrivacyGate.self) private var gate
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = HomeDrawerModel(clock: HomeDrawerDisplayClock())
    @State private var width: CGFloat = 0

    private var isOffered: Bool {
        HomeDrawerMetrics.isOffered(
            width: width,
            isPhone: UIDevice.current.userInterfaceIdiom == .phone,
            isDuo: !duoLayout.isMeasured || duoLayout.isDuo
        )
    }

    func body(content: Content) -> some View {
        HomeDrawerStage(
            model: model,
            windowWidth: width,
            canPull: isOffered && router.isHomeAtRest,
            reduceMotion: reduceMotion
        ) { content }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onChange(of: isOffered, initial: true) { _, offered in model.setOffered(offered) }
            // A link or a notification took the reader elsewhere.
            .onChange(of: router.isHomeAtRest) { _, atRest in
                if !atRest { model.closeAtOnce() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { model.closeAtOnce() }
            }
            // Covered works were hidden again. Start from the plain page.
            .onChange(of: gate.revealGeneration) { model.closeAtOnce() }
            .onAppear {
                // VoiceOver looks for its place again, and finds the sidebar: the page is hidden from it.
                model.onOpen = { UIAccessibility.post(notification: .screenChanged, argument: nil) }
                model.onShortcut = { [router] in router.openLibraryShelf($0.shelf) }
                // VoiceOver goes back to the page it left, from the top, where the button is.
                model.onCancel = { UIAccessibility.post(notification: .screenChanged, argument: nil) }
            }
    }
}

/// The sidebar and the page in front of it.
struct HomeDrawerStage<Front: View>: View {
    let model: HomeDrawerModel
    let windowWidth: CGFloat
    /// A pull from the leading edge opens the sidebar. Off wherever the app's root knows of a page or a
    /// sheet over Home. `HomeDrawerPan` looks for itself whether there is a way back under the finger.
    let canPull: Bool
    let reduceMotion: Bool
    @ViewBuilder let front: Front

    @Environment(ThemeManager.self) private var theme
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let drawerWidth = HomeDrawerMetrics.drawerWidth(in: windowWidth)
        ZStack(alignment: .topLeading) {
            // The container stays when the sidebar goes, so Reduce Motion has something to fade.
            ZStack(alignment: .topLeading) {
                if model.isPresented {
                    HomeDrawerPanel(model: model, width: drawerWidth, coversPage: reduceMotion)
                }
            }
            .modifier(HomeDrawerPanelFade(model: model, isOn: reduceMotion))
            // Reduce Motion: the page stays where it is and the sidebar lies over it.
            .zIndex(reduceMotion ? 1 : 0)

            front
                .environment(model)
                .modifier(HomeDrawerFront(
                    model: model,
                    distance: reduceMotion ? 0 : drawerWidth,
                    isRightToLeft: layoutDirection == .rightToLeft
                ))
                .gesture(pan(.fromEdge, isEnabled: canPull, width: drawerWidth))
                .zIndex(0.5)
        }
        // A flick can carry the page a few points past the sidebar. What shows there is this, and not the
        // bare window.
        .background { theme.appTheme.contentBackdrop.ignoresSafeArea() }
        .gesture(pan(.anywhere, isEnabled: model.isPresented, width: drawerWidth))
        .onChange(of: reduceMotion, initial: true) { _, reduce in model.reduceMotion = reduce }
    }

    private func pan(_ reach: HomeDrawerReach, isEnabled: Bool, width: CGFloat) -> HomeDrawerPan {
        HomeDrawerPan(
            reach: reach, isEnabled: isEnabled, isRightToLeft: layoutDirection == .rightToLeft,
            width: width, model: model
        )
    }
}

// MARK: - The page in front

/// The one view that reads `progress`. Everything it moves is handed to it ready made.
private struct HomeDrawerFront: ViewModifier {
    let model: HomeDrawerModel
    let distance: CGFloat
    let isRightToLeft: Bool
    @Environment(ThemeManager.self) private var theme

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(model.isPresented)
            .overlay {
                // Takes every tap on the page while the sidebar is out, the tab bar's included.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { model.close() }
                    .allowsHitTesting(model.isPresented)
                    .accessibilityHidden(true)
                    .ignoresSafeArea()
            }
            .modifier(HomeDrawerShift(
                progress: model.progress,
                distance: isRightToLeft ? -distance : distance,
                ground: theme.appTheme.contentBackdrop
            ))
    }
}

/// Moves the page.
private struct HomeDrawerShift: ViewModifier {
    let progress: CGFloat
    let distance: CGFloat
    let ground: Color
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        content
            .overlay {
                HomeDrawerEdge(progress: progress, ground: distance == 0 ? nil : ground)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // `distance` has its sign already. Whether `offset` mirrors it once more is not something
            // to depend on, so it is applied left to right and the page keeps its own direction.
            .environment(\.layoutDirection, layoutDirection)
            .offset(x: distance * progress)
            .environment(\.layoutDirection, .leftToRight)
    }
}

/// The page's light dimming and its rounded leading corners.
///
/// The corners are painted in the sidebar's own colour, not cut out of the page: a mask over the tabs
/// would draw everything in them a second time, and the glass bars would lose what shows through.
private struct HomeDrawerEdge: View {
    let progress: CGFloat
    /// Nil when the page stays in place and keeps its corners.
    let ground: Color?

    static let radius: CGFloat = 38
    static let dimming: Double = 0.16

    var body: some View {
        // Round almost at once: at the start the screen's own corner still hides this one.
        let radius = Self.radius * min(1, progress * 5)
        ZStack {
            Color.black.opacity(Self.dimming * min(1, progress))
            if let ground, progress > 0 {
                HomeDrawerCorners(radius: radius)
                    .fill(ground)
                    .flipsForRightToLeftLayoutDirection(true)
                HomeDrawerEdgeLine(radius: radius)
                    .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                    .flipsForRightToLeftLayoutDirection(true)
            }
        }
        .ignoresSafeArea()
    }
}

/// The two pieces outside a rounded leading edge.
private struct HomeDrawerCorners: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX, y: rect.minY + radius), radius: radius
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX + radius, y: rect.maxY), radius: radius
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

private struct HomeDrawerEdgeLine: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.minY),
            tangent2End: CGPoint(x: rect.minX, y: rect.minY + radius), radius: radius
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
        path.addArc(
            tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
            tangent2End: CGPoint(x: rect.minX + radius, y: rect.maxY), radius: radius
        )
        return path
    }
}

// MARK: - The sidebar

/// Reduce Motion's stand-in for the movement: the sidebar fades over a page that stays put.
private struct HomeDrawerPanelFade: ViewModifier {
    let model: HomeDrawerModel
    let isOn: Bool

    func body(content: Content) -> some View {
        content.opacity(isOn ? Double(model.progress) : 1)
    }
}

/// A quiet list of places. It names no work and counts nothing, so it can never show what a covered
/// work would.
private struct HomeDrawerPanel: View {
    let model: HomeDrawerModel
    let width: CGFloat
    /// It lies over the page and must hide it, and not only show from behind it.
    let coversPage: Bool

    @Environment(ThemeManager.self) private var theme

    var body: some View {
        // A scroll view keeps a touch to itself for a moment, in case it is a scroll, and the row under the
        // finger lights up late. So there is one only where the list is taller than the window.
        ViewThatFits(in: .vertical) {
            HomeDrawerList(model: model)
            ScrollView { HomeDrawerList(model: model) }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            theme.appTheme.contentBackdrop
                .overlay(alignment: .trailing) {
                    if coversPage {
                        Color.primary.opacity(0.14).frame(width: 1)
                    }
                }
                .ignoresSafeArea()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.close() }
    }
}

private struct HomeDrawerList: View {
    let model: HomeDrawerModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let isLargest = dynamicTypeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Text("Reading")
                    .font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { model.close() } label: {
                    Label("Close Sidebar", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondaryInk)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.cardPress)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, HomeDrawerMetrics.rowInset(isAccessibilitySize: isLargest))
            .padding(.bottom, 8)

            ForEach(HomeDrawerShortcut.allCases) { shortcut in
                Button { model.choose(shortcut) } label: {
                    HomeDrawerRow(shortcut: shortcut)
                }
                .buttonStyle(HomeDrawerRowStyle())
            }
        }
        .padding(.horizontal, HomeDrawerMetrics.listInset(isAccessibilitySize: isLargest))
        .padding(.top, 8)
        .padding(.bottom, 24)
    }
}

private struct HomeDrawerRow: View {
    let shortcut: HomeDrawerShortcut
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 14) {
            // At accessibility sizes the words need the whole width.
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: shortcut.systemImage)
                    .foregroundStyle(.secondaryInk)
                    .frame(width: 26)
                    .accessibilityHidden(true)
            }
            Text(shortcut.title)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.body.weight(.medium))
        .padding(.horizontal, HomeDrawerMetrics.rowInset(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize))
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The row lights up under the finger at once, and stays its own size.
private struct HomeDrawerRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.1 : 0),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
    }
}

/// Home's button for the sidebar, first in its bar. Nothing in a window without one.
struct HomeDrawerToolbarItem: ToolbarContent {
    @Environment(HomeDrawerModel.self) private var model: HomeDrawerModel?

    var body: some ToolbarContent {
        if let model, model.isOffered {
            ToolbarItem(placement: .topBarLeading) {
                ToolbarIconButton(title: "Open Sidebar", systemImage: "sidebar.leading") { model.open() }
            }
        }
    }
}

// MARK: - The finger

/// Follows the finger into and out of the sidebar.
///
/// Opening takes a real screen-edge recognizer, so a shelf, a list swipe or a text selection that
/// starts anywhere else keeps its touch. Only at the very edge do scroll views wait for it. Once the
/// sidebar shows, a sideways pan anywhere takes hold of the page, also while it is still settling.
struct HomeDrawerPan: UIGestureRecognizerRepresentable {
    let reach: HomeDrawerReach
    let isEnabled: Bool
    let isRightToLeft: Bool
    let width: CGFloat
    let model: HomeDrawerModel

    /// Whether the page under a touch is the first of its stack. A page over it has its own Back gesture
    /// at this edge. Not every such page is in Home's path: a work read from a Subscriptions card's menu
    /// is pushed beside it.
    static func isOnFirstPage(_ touched: UIResponder?) -> Bool {
        var responder = touched
        while let current = responder {
            if let stack = current as? UINavigationController { return stack.viewControllers.count <= 1 }
            responder = current.next
        }
        return true
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private let model: HomeDrawerModel

        init(model: HomeDrawerModel) { self.model = model }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer is UIScreenEdgePanGestureRecognizer else { return true }
            // While the sidebar is out, the other pan has every touch. What lies under the finger then is
            // the shield, which does not know which page it covers.
            return !model.isPresented && HomeDrawerPan.isOnFirstPage(touch.view)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  !(pan is UIScreenEdgePanGestureRecognizer) else { return true }
            // The way so far, and not the speed: a slow finger can report none at this moment.
            let way = pan.translation(in: pan.view)
            return abs(way.x) > abs(way.y)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            guard gestureRecognizer is UIScreenEdgePanGestureRecognizer,
                  let scrollView = other.view as? UIScrollView else { return false }
            return other === scrollView.panGestureRecognizer
        }
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator { Coordinator(model: model) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = reach == .fromEdge ? UIScreenEdgePanGestureRecognizer() : UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        update(pan)
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context _: Context) { update(pan) }

    private func update(_ pan: UIPanGestureRecognizer) {
        if pan.isEnabled != isEnabled { pan.isEnabled = isEnabled }
        if let edgePan = pan as? UIScreenEdgePanGestureRecognizer {
            edgePan.edges = isRightToLeft ? .right : .left
        }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context _: Context) {
        // In the window: the page itself moves under the finger.
        let share = (isRightToLeft ? -1 : 1) / max(width, 1)
        switch pan.state {
        case .began:
            pan.setTranslation(.zero, in: nil)
            model.beginDrag(reach)
        case .changed:
            model.drag(reach, by: pan.translation(in: nil).x * share)
        case .ended:
            model.drag(reach, by: pan.translation(in: nil).x * share)
            model.endDrag(reach, velocity: pan.velocity(in: nil).x * share)
        case .cancelled, .failed:
            model.cancelDrag(reach)
        default:
            break
        }
    }
}
#endif
