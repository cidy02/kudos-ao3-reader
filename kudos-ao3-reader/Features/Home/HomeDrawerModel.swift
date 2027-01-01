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

/// How the page settles once the finger lets go, or a button was pressed.
enum HomeDrawerMotion {
    /// How far ahead a release looks, in seconds: a flick decides more than the place it ended. As far as a
    /// scroll view would glide, so a short, light flick is enough here too.
    static let lookAhead: CGFloat = 0.5
    /// Closer than this is there: half a point.
    static let near: CGFloat = 0.0015
    /// The most the page gives past the open end, however far the finger goes. Less than the strip has.
    static let give: CGFloat = 0.12
    /// How closely it follows the finger there at first.
    static let following: CGFloat = 0.55

    /// Where the page is under a finger that has come this far. Past the open end it follows less and less.
    /// At the other end is its own place, and it goes no further.
    static func place(ofPull pull: CGFloat) -> CGFloat {
        guard pull > 1 else { return max(0, pull) }
        let over = (pull - 1) * following
        return 1 + over * give / (give + over)
    }

    /// And back: how far a finger has come that takes hold of the page here.
    static func pull(at place: CGFloat) -> CGFloat {
        guard place > 1 else { return place }
        let over = min(place - 1, give * 0.99)
        return 1 + over * give / (give - over) / following
    }

    static func settlesOpen(at progress: CGFloat, velocity: CGFloat) -> Bool {
        progress + velocity * lookAhead > 0.5
    }

    private static func releaseSpring(for velocity: CGFloat) -> Spring {
        velocity == 0 ? AppMotion.drawerSpring : AppMotion.thrownDrawerSpring
    }

    /// Held to what the spring can take without shooting far past its end.
    static func releaseVelocity(from start: CGFloat, to target: CGFloat, velocity: CGFloat) -> CGFloat {
        let spring = releaseSpring(for: velocity)
        let decay = 2 * Double.pi / spring.response * spring.dampingRatio
        let most = CGFloat(decay) * abs(target - start)
        return min(most, max(-most, velocity))
    }

    /// Where the page is, `time` seconds on its way. Nil once it is there.
    static func position(
        from start: CGFloat, to target: CGFloat, velocity: CGFloat, after time: TimeInterval
    ) -> CGFloat? {
        let spring = releaseSpring(for: velocity), way = target - start
        let speed = releaseVelocity(from: start, to: target, velocity: velocity)
        let position = start + spring.value(target: way, initialVelocity: speed, time: time)
        // Home again: it goes no further, however fast it came.
        if target == 0 { return position < near ? nil : position }
        let isResting = abs(spring.velocity(target: way, initialVelocity: speed, time: time)) < 0.05
        return abs(target - position) < near && isResting || time > 2 ? nil : position
    }

    /// Reduce Motion: the sidebar fades, and nothing moves.
    static func fade(from start: CGFloat, to target: CGFloat, after time: TimeInterval) -> CGFloat? {
        let share = time / SkeletonHandoffTiming.reduceMotionCrossFade
        return share < 1 ? start + (target - start) * share : nil
    }
}

/// Home's sidebar: open or closed, how far, and what happens once it has closed.
///
/// The page in front follows `progress` alone, and only the small view that moves it reads that, so a
/// drag draws neither Home nor the tabs again (`DashboardRegionHost`, which measures its place in the
/// window, has a rule for it). A finger that takes hold, or a page that must be back at once, stops the
/// clock, and with it whatever was to happen at the end of the way. A shortcut waits for no end: its page
/// opens while the sidebar closes over it.
@Observable
final class HomeDrawerModel {
    /// This window has the sidebar. Home draws its button from it.
    private(set) var isOffered = false
    /// The sidebar is in the tree and the page is out of its place: from the first movement until it is
    /// back.
    private(set) var isPresented = false
    /// Open, or on its way there.
    private(set) var isOpen = false
    /// 0 is closed and 1 is open. This is what is on screen, also half way and a little past the end.
    private(set) var progress: CGFloat = 0

    @ObservationIgnored var reduceMotion = false
    /// Runs once the sidebar has come to rest open.
    @ObservationIgnored var onOpen: () -> Void = {}
    /// Runs the moment a shortcut is chosen.
    @ObservationIgnored var onShortcut: (HomeDrawerShortcut) -> Void = { _ in }
    /// Runs once it has closed, on a shortcut or without one.
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored private let clock: any HomeDrawerClock
    /// Another page is in front of Home: until the sidebar is closed, nothing opens it or takes hold of it.
    @ObservationIgnored private var isLettingGo = false
    /// That page is a shortcut's.
    @ObservationIgnored private var isLeaving = false
    @ObservationIgnored private var hand: HomeDrawerReach?
    @ObservationIgnored private var dragStart: CGFloat = 0
    @ObservationIgnored private var dragged: CGFloat = 0
    /// Sidebar widths a second, while the clock moves the page.
    @ObservationIgnored private var speed: CGFloat = 0

    init(clock: any HomeDrawerClock) {
        self.clock = clock
    }

    func setOffered(_ offered: Bool) {
        guard offered != isOffered else { return }
        isOffered = offered
        if !offered { closeAtOnce() }
    }

    func open() {
        guard isOffered, !isOpen, hand == nil, !isLettingGo else { return }
        settle(open: true)
    }

    func close() {
        guard isOpen, hand == nil else { return }
        settle(open: false)
    }

    /// Opens the section and closes over it, in one movement. A second tap while it closes does nothing.
    func choose(_ shortcut: HomeDrawerShortcut) {
        guard isOpen, hand == nil else { return }
        isLettingGo = true
        isLeaving = true
        settle(open: false)
        onShortcut(shortcut)
    }

    /// Closes also out of a hand that still holds it. What a hand does after that counts for nothing.
    func letGoAndClose() {
        guard isPresented else { return }
        isLettingGo = true
        guard isOpen || hand != nil else { return }
        hand = nil
        settle(open: false)
    }

    /// Home is no longer in front. On its way out to a shortcut's page the sidebar goes on closing. Any
    /// other page finds itself in its place at once.
    func homeWasLeft() {
        if !isLeaving { closeAtOnce() }
    }

    /// The way out without a movement.
    func closeAtOnce() {
        guard isPresented else { return }
        halt()
        hand = nil
        isOpen = false
        show(0, presented: false)
    }

    // MARK: Dragging

    /// Takes hold of the page where it is, also half way.
    func beginDrag(_ reach: HomeDrawerReach = .fromEdge) {
        guard isOffered, hand == nil, !isLettingGo else { return }
        halt()
        hand = reach
        // Reduce Motion: nothing follows the finger. The release fades it one way or the other.
        let place: CGFloat = reduceMotion ? (isOpen ? 1 : 0) : progress
        dragStart = HomeDrawerMotion.pull(at: place)
        dragged = dragStart
        show(place)
    }

    /// `distance` since the drag began, as a share of the sidebar's width, positive towards open.
    func drag(_ reach: HomeDrawerReach = .fromEdge, by distance: CGFloat) {
        guard hand == reach else { return }
        dragged = max(0, dragStart + distance)
        if !reduceMotion { show(HomeDrawerMotion.place(ofPull: dragged)) }
    }

    /// `velocity` in sidebar widths a second, positive towards open.
    func endDrag(_ reach: HomeDrawerReach = .fromEdge, velocity: CGFloat) {
        guard hand == reach else { return }
        hand = nil
        settle(open: HomeDrawerMotion.settlesOpen(at: dragged, velocity: velocity), velocity: velocity)
    }

    func cancelDrag(_ reach: HomeDrawerReach = .fromEdge) {
        guard hand == reach else { return }
        hand = nil
        settle(open: isOpen)
    }

    // MARK: Settling

    /// Without a `velocity` it turns round with the speed it has.
    private func settle(open: Bool, velocity: CGFloat? = nil) {
        let start = progress, target: CGFloat = open ? 1 : 0
        let velocity = velocity ?? speed
        let fades = reduceMotion
        var shownAt: TimeInterval = 0
        isOpen = open
        show(start)
        clock.run { [weak self, weak clock = clock] time in
            guard let self else { clock?.stop(); return }
            guard let next = fades
                ? HomeDrawerMotion.fade(from: start, to: target, after: time)
                : HomeDrawerMotion.position(from: start, to: target, velocity: velocity, after: time)
            else { return arrive() }
            if time > shownAt { speed = (next - progress) / (time - shownAt) }
            shownAt = time
            show(next)
        }
    }

    private func halt() {
        clock.stop()
        speed = 0
        isLettingGo = false
        isLeaving = false
    }

    private func arrive() {
        halt()
        show(isOpen ? 1 : 0, presented: isOpen)
        if isOpen { onOpen() } else { onClose() }
    }

    /// Always just a new place. An animation that somebody else has under way does not reach the page.
    private func show(_ progress: CGFloat, presented: Bool = true) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            self.progress = progress
            if isPresented != presented { isPresented = presented }
        }
    }
}
