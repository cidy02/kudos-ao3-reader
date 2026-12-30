import SwiftUI

/// The sidebar's reading shortcuts, in the order it lists them. Each opens a Library section.
enum HomeDrawerShortcut: String, CaseIterable, Identifiable {
    case readingNow
    case wantToRead
    case readingQueues
    case collections

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readingNow: "Reading Now"
        case .wantToRead: "Want to Read"
        case .readingQueues: "Reading Queues"
        case .collections: "Collections"
        }
    }

    var systemImage: String {
        switch self {
        case .readingNow: "book"
        case .wantToRead: "bookmark"
        case .readingQueues: "line.3.horizontal"
        case .collections: "rectangle.stack"
        }
    }

    var shelf: LibraryShelfID {
        switch self {
        case .readingNow: .readingNow
        case .wantToRead: .wantToRead
        case .readingQueues: .queues
        case .collections: .collections
        }
    }
}

/// How wide the sidebar is, and which windows have one.
enum HomeDrawerMetrics {
    /// The sidebar's share of the window. The rest stays visible as the strip that closes it.
    static let share: CGFloat = 0.82
    static let minimumStrip: CGFloat = 44
    /// Wider than any iPhone held upright. A wider window keeps its ordinary layout.
    static let widestWindow: CGFloat = 500

    static func drawerWidth(in width: CGFloat) -> CGFloat {
        max(0, min(width * share, width - minimumStrip)).rounded(.down)
    }

    static func isOffered(width: CGFloat, isPhone: Bool, isDuo: Bool) -> Bool {
        isPhone && !isDuo && width > 0 && width <= widestWindow
    }

    /// Space beside the list and beside the words in a row. At the largest text sizes "Collections" is
    /// nearly as wide as the sidebar, and it must not break inside the word.
    static func listInset(isAccessibilitySize: Bool) -> CGFloat { isAccessibilitySize ? 4 : 12 }
    static func rowInset(isAccessibilitySize: Bool) -> CGFloat { isAccessibilitySize ? 8 : 12 }
}

/// Which of the two pulls has hold of the page. The other one waits its turn: a second finger must not
/// move the page too, or let go of it.
enum HomeDrawerReach {
    case fromEdge
    case anywhere
}

/// How the sidebar settles once the finger lets go.
enum HomeDrawerMotion {
    /// How far ahead a release looks, in seconds: a flick decides more than the place it ended.
    static let lookAhead: CGFloat = 0.2

    static func settlesOpen(at progress: CGFloat, velocity: CGFloat) -> Bool {
        progress + velocity * lookAhead > 0.5
    }

    /// The spring's own `initialVelocity`: the release speed as a share of the way that is left.
    /// Held to what the spring can take without shooting past its end.
    static func relativeVelocity(from progress: CGFloat, to target: CGFloat, velocity: CGFloat) -> Double {
        let distance = target - progress
        guard abs(distance) > 0.001 else { return 0 }
        let most = 2 * Double.pi / AppMotion.growSpring.response * AppMotion.growSpring.dampingRatio
        return min(most, max(-most, Double(velocity / distance)))
    }

    static func settle(from progress: CGFloat, to target: CGFloat, velocity: CGFloat) -> Animation {
        let relative = relativeVelocity(from: progress, to: target, velocity: velocity)
        guard relative != 0 else { return AppMotion.grow.full }
        return .interpolatingSpring(AppMotion.growSpring, initialVelocity: relative)
            .logicallyComplete(after: AppMotion.growSpring.response)
    }
}

/// What is on screen right now, which during a spring is not what the model says. Written while the
/// front page is drawn and read when a finger takes hold of it again, so it is not observed.
final class HomeDrawerLiveProgress {
    private(set) var value: CGFloat = 0

    func record(_ progress: CGFloat) { value = progress }
}

/// Home's sidebar: open or closed, how far, and what happens once it has closed.
///
/// The page in front follows `progress` alone, and only the small view that moves it reads that, so a
/// drag draws neither Home nor the tabs again. Home's dashboard, which measures its place in the
/// window, looks at `isPageAside` for the same reason. Every movement takes a new `turn`. A spring's
/// end counts only if nothing has moved since it began.
@Observable
final class HomeDrawerModel {
    typealias Animate = @MainActor (
        _ animation: Animation, _ changes: () -> Void, _ completion: @escaping () -> Void
    ) -> Void

    /// This window has the sidebar. Home draws its button from it.
    private(set) var isOffered = false
    /// The sidebar is in the tree: from the first movement until it has closed again.
    private(set) var isPresented = false
    /// Open, or on its way there.
    private(set) var isOpen = false
    /// 0 is closed and 1 is open.
    private(set) var progress: CGFloat = 0

    @ObservationIgnored let live = HomeDrawerLiveProgress()
    @ObservationIgnored var reduceMotion = false
    /// Runs once the sidebar has come to rest open.
    @ObservationIgnored var onOpen: () -> Void = {}
    /// Runs once it has closed on a shortcut.
    @ObservationIgnored var onShortcut: (HomeDrawerShortcut) -> Void = { _ in }
    /// Runs once it has closed without one.
    @ObservationIgnored var onCancel: () -> Void = {}
    @ObservationIgnored private let animate: Animate
    @ObservationIgnored private var pendingShortcut: HomeDrawerShortcut?
    @ObservationIgnored private var hand: HomeDrawerReach?
    @ObservationIgnored private var dragStart: CGFloat = 0
    @ObservationIgnored private var dragged: CGFloat = 0
    @ObservationIgnored private var turn = 0

    /// The page is out of its place, or about to be. It has no news about its own layout until it is back.
    var isPageAside: Bool { isPresented || live.value > 0 }

    init(animate: Animate? = nil) {
        self.animate = animate ?? { animation, changes, completion in
            withAnimation(animation, completionCriteria: .logicallyComplete, changes, completion: completion)
        }
    }

    func setOffered(_ offered: Bool) {
        guard offered != isOffered else { return }
        isOffered = offered
        if !offered { closeAtOnce() }
    }

    func open() {
        guard isOffered, !isOpen, hand == nil else { return }
        pendingShortcut = nil
        settle(open: true)
    }

    func close() {
        guard isOpen, hand == nil else { return }
        settle(open: false)
    }

    /// Closes, then opens the section. A second tap while it closes does nothing.
    func choose(_ shortcut: HomeDrawerShortcut) {
        guard isOpen, hand == nil else { return }
        pendingShortcut = shortcut
        settle(open: false)
    }

    /// The way out when the page under the finger is no longer Home's own: no animation, and a
    /// shortcut that was waiting is dropped.
    func closeAtOnce() {
        guard isPresented else { return }
        turn += 1
        pendingShortcut = nil
        hand = nil
        isOpen = false
        withoutAnimation {
            // While it closes, `progress` is 0 already and the page is not. Only another value stops
            // the spring. The page is never drawn past its place, so this one means 0 as well.
            progress = progress == 0 ? -0.0001 : 0
            isPresented = false
        }
        live.record(0)
    }

    // MARK: Dragging

    /// Takes hold of the page where it is, also in the middle of a spring.
    func beginDrag(_ reach: HomeDrawerReach = .fromEdge) {
        guard isOffered, hand == nil else { return }
        hand = reach
        turn += 1
        pendingShortcut = nil
        let position: CGFloat = reduceMotion ? (isOpen ? 1 : 0) : min(1, max(0, live.value))
        dragStart = position
        dragged = position
        withoutAnimation {
            isPresented = true
            progress = position
        }
    }

    /// `distance` since the drag began, as a share of the sidebar's width, positive towards open.
    func drag(_ reach: HomeDrawerReach = .fromEdge, by distance: CGFloat) {
        guard hand == reach else { return }
        dragged = min(1, max(0, dragStart + distance))
        // Reduce Motion: nothing follows the finger. The release fades it one way or the other.
        guard !reduceMotion else { return }
        withoutAnimation { progress = dragged }
    }

    /// `velocity` in sidebar widths a second, positive towards open. The last bit of the way, up to
    /// `distance`, belongs to the spring. Moving the page there first would be a second change in the
    /// same frame, without an animation, and the page could jump to its end.
    func endDrag(_ reach: HomeDrawerReach = .fromEdge, at distance: CGFloat? = nil, velocity: CGFloat) {
        guard hand == reach else { return }
        hand = nil
        if let distance { dragged = min(1, max(0, dragStart + distance)) }
        settle(open: HomeDrawerMotion.settlesOpen(at: dragged, velocity: velocity), velocity: velocity)
    }

    func cancelDrag(_ reach: HomeDrawerReach = .fromEdge) {
        guard hand == reach else { return }
        hand = nil
        settle(open: isOpen)
    }

    // MARK: Settling

    private func settle(open: Bool, velocity: CGFloat = 0) {
        turn += 1
        let turn = turn
        let target: CGFloat = open ? 1 : 0
        let animation = reduceMotion
            ? AppMotion.reducedFade
            : HomeDrawerMotion.settle(from: progress, to: target, velocity: velocity)
        // All in one go. A view draws once for all of it, with the animation of whatever changed first.
        animate(animation, {
            isPresented = true
            isOpen = open
            progress = target
        }, { [weak self] in self?.settled(turn) })
    }

    private func settled(_ turn: Int) {
        guard turn == self.turn else { return }
        guard !isOpen else { return onOpen() }
        isPresented = false
        if let shortcut = pendingShortcut {
            pendingShortcut = nil
            onShortcut(shortcut)
        } else {
            onCancel()
        }
    }

    private func withoutAnimation(_ changes: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, changes)
    }
}
