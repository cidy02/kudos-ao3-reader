#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// The sidebar's own views in a window: the page moves, and it is still the same page.
@MainActor
struct HomeDrawerStageTests {
    /// What the page in front reports about itself.
    private final class Page {
        var frame = CGRect.zero
        var bodies = 0
        var lives = Set<UUID>()
        private(set) var gathered = 0

        /// Stands for the work of building Home's sections. The same answer every time.
        func gather() -> Int {
            gathered += 1
            return 0
        }
    }

    private struct FrontPage: View {
        let page: Page
        @State private var life = UUID()

        var body: some View {
            page.bodies += 1
            page.lives.insert(life)
            return Color.white
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { page.frame = $0 }
        }
    }

    private final class Stage {
        let model: HomeDrawerModel
        let page = Page()
        private let window: UIWindow

        init(
            direction: LayoutDirection = .leftToRight, reduceMotion: Bool = false,
            size: CGSize = CGSize(width: 393, height: 852), typeSize: DynamicTypeSize = .large,
            clock: (any HomeDrawerClock)? = nil, front: ((Page) -> AnyView)? = nil
        ) throws {
            model = HomeDrawerModel(clock: clock ?? HomeDrawerDisplayClock())
            model.setOffered(true)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            let shown = front?(page) ?? AnyView(FrontPage(page: page))
            window.rootViewController = UIHostingController(rootView: HomeDrawerStage(
                model: model, windowWidth: size.width, canPull: true, reduceMotion: reduceMotion
            ) { shown }
                .environment(ThemeManager())
                .environment(\.layoutDirection, direction)
                .dynamicTypeSize(typeSize))
            window.isHidden = false
            window.layoutIfNeeded()
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        /// What the page measures itself by, for a failure to tell.
        var surroundings: String {
            let turned = window.windowScene?.effectiveGeometry.interfaceOrientation.rawValue ?? -1
            return "window \(window.frame), safe area \(window.safeAreaInsets), orientation \(turned)"
        }

        var hasScrollView: Bool {
            func holdsOne(_ view: UIView) -> Bool { view is UIScrollView || view.subviews.contains(where: holdsOne) }
            return holdsOne(window)
        }

        /// The first layout, and then nothing new for a while.
        func settle() async throws {
            try await wait("first layout") { page.frame.width > 0 }
            var before = (-1, -1), quiet = 0
            for _ in 0..<200 where quiet < 8 {
                try await Task.sleep(for: .milliseconds(50))
                let now = (page.bodies, page.gathered)
                quiet = now == before ? quiet + 1 : 0
                before = now
            }
            #expect(quiet >= 8, "The page is never quiet, before anything has moved")
        }

        func wait(_ what: String, until done: () -> Bool) async throws {
            for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            #expect(done(), "\(what): progress \(model.progress), page \(page.frame)")
        }
    }

    private let drawer = HomeDrawerMetrics.drawerWidth(in: 393)

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func thePageMovesAsideAtFullSizeAndIsNeverBuiltAgain(direction: LayoutDirection) async throws {
        let stage = try Stage(direction: direction)
        defer { stage.close() }
        try await stage.settle()
        let atRest = stage.page.frame
        let bodies = stage.page.bodies

        stage.model.open()
        try await stage.wait("open") {
            abs(stage.page.frame.minX - atRest.minX) >= drawer - 0.5 && stage.model.progress == 1
        }
        // Away from the leading edge: right in English, left in Arabic.
        let away: CGFloat = direction == .rightToLeft ? -drawer : drawer
        #expect(abs(stage.page.frame.minX - atRest.minX - away) < 0.5)
        #expect(stage.page.frame.size == atRest.size)

        var chosen: [HomeDrawerShortcut] = []
        stage.model.onShortcut = { chosen.append($0) }
        stage.model.choose(.readingQueues)
        try await stage.wait("closed") { !stage.model.isPresented }
        #expect(chosen == [.readingQueues])
        try await stage.wait("back in place") { stage.page.frame == atRest }

        #expect(stage.page.bodies == bodies, "Moving the page built it \(stage.page.bodies - bodies) more times")
        #expect(stage.page.lives.count == 1, "The page was replaced")
    }

    /// On the screen, and not only in the model: what is drawn stops with the clock.
    @Test func aFingerCanTakeThePageHalfWay() async throws {
        let clock = HandClock()
        let stage = try Stage(clock: clock)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        stage.model.open()
        clock.show(0.1)
        let halfWay = drawer * stage.model.progress
        #expect(halfWay > 40 && halfWay < drawer - 40)
        try await stage.wait("half way") { abs(stage.page.frame.minX - halfWay) < 0.5 }

        stage.model.beginDrag()
        try await Task.sleep(for: .milliseconds(300))
        #expect(abs(stage.page.frame.minX - halfWay) < 0.5, "It went on without the finger")
        stage.model.drag(by: 0.1)
        try await stage.wait("follows") { abs(stage.page.frame.minX - halfWay - drawer * 0.1) < 0.5 }
        stage.model.endDrag(velocity: -3)
        clock.finish()
        try await stage.wait("closed") { !stage.model.isPresented && stage.page.frame.minX == 0 }
    }

    @Test func aLinkThatArrivesWhileItClosesPutsThePageBackAtOnce() async throws {
        let clock = HandClock()
        let stage = try Stage(clock: clock)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        let atRest = stage.page.frame
        stage.model.open()
        clock.finish()
        stage.model.close()
        clock.show(0.1)
        try await stage.wait("closing") { stage.page.frame.minX > 40 && stage.page.frame.minX < drawer - 40 }
        stage.model.closeAtOnce()
        try await stage.wait("back in place") { stage.page.frame == atRest }
        #expect(!clock.isRunning)
    }

    /// The screen's own beat drives it there, and then leaves it alone.
    @Test func theScreensClockRunsOnlyWhileThePageMoves() async throws {
        let clock = HomeDrawerDisplayClock()
        var frames: [TimeInterval] = []
        clock.run { frames.append($0) }
        for _ in 0..<500 where frames.count < 5 { try await Task.sleep(for: .milliseconds(10)) }
        clock.stop()
        try #require(frames.count >= 5)
        #expect(frames[0] >= 0 && frames[0] < 0.1)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $0 < $1 })
        let stopped = frames.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(frames.count == stopped)
    }

    /// A page that takes long to build holds the screen up. The sidebar then goes on from where it was seen.
    @Test func aLateFrameLeavesNoGapInTheWay() async throws {
        let clock = HomeDrawerDisplayClock()
        var frames: [TimeInterval] = []
        clock.run { time in
            frames.append(time)
            if frames.count == 3 { Thread.sleep(forTimeInterval: 0.3) }
        }
        for _ in 0..<500 where frames.count < 7 { try await Task.sleep(for: .milliseconds(10)) }
        clock.stop()
        try #require(frames.count >= 7)
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $1 - $0 <= HomeDrawerDisplayClock.longestStep + 0.001 })
    }

    /// Home's own layout measures where it is in the window. Moving it must not gather its works again.
    @Test(arguments: [true, false])
    func aPullDoesNotBuildHomesDashboardAgain(knowsOfTheSidebar: Bool) async throws {
        let stage = try Stage(front: { page in
            let dashboard = DashboardRegionHost {
                DuoFoldAdaptiveScrollHost(
                    leading: { EmptyView() }, trailing: { EmptyView() },
                    fallback: { DashboardProbe(page: page).id(page.gather()) }
                )
            }
            return AnyView(TabView {
                NavigationStack {
                    // The second time as it was before: the page does not know why it moves.
                    if knowsOfTheSidebar { dashboard } else { dashboard.environment(nil as HomeDrawerModel?) }
                }
                .tabItem { Label("Home", systemImage: "house") }
            })
        })
        defer { stage.close() }
        try await stage.settle()
        let gathered = stage.page.gathered
        stage.model.beginDrag()
        for step in 1...20 {
            stage.model.drag(by: CGFloat(step) / 20)
            try await Task.sleep(for: .milliseconds(20))
        }
        try await stage.wait("moved") { stage.page.frame.minX > drawer - 0.5 }
        stage.model.endDrag(velocity: -6)
        try await stage.wait("closed") { !stage.model.isPresented && stage.page.frame.minX < 0.5 }
        let more = stage.page.gathered - gathered
        if knowsOfTheSidebar {
            #expect(more == 0, "Home was built \(more) more times: \(stage.surroundings)")
        } else {
            #expect(more > 2, "This test can no longer see the page being built again")
        }
    }

    /// The same on the real Home, with the real sidebar.
    /// Revert line: `if hasSidebar, let last, …  { return last }` in `DashboardPlace.keep`.
    @Test func aPullDoesNotBuildTheRealHomeAgain() async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        var layout = DuoLayoutSignal()
        layout.width = 393
        let host = try SweepWindow(
            root: AnyView(fixture.root(hosting: HomeView().homeDrawerHost().environment(\.duoLayout, layout))),
            size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }
        fixture.router.selection = .home
        let builtBefore = HomeView.dashboardBuilds
        _ = try await host.read(until: "Open Sidebar", attempts: 40)
        var builds = -1, quiet = 0
        for _ in 0..<200 where quiet < 20 {
            try await Task.sleep(for: .milliseconds(50))
            quiet = HomeView.dashboardBuilds == builds ? quiet + 1 : 0
            builds = HomeView.dashboardBuilds
        }
        try #require(quiet >= 20, "Home is never quiet, before anything has moved")
        try #require(builds > builtBefore, "The count does not count Home")

        let opened = try await host.activate("Open Sidebar")
        try #require(opened)
        let out = try await host.read(until: "Close Sidebar", attempts: 40)
        try #require(out.contains("Close Sidebar"))
        try await Task.sleep(for: .milliseconds(900))
        let closed = try await host.activate("Close Sidebar")
        try #require(closed)
        let back = try await host.read(until: "Open Sidebar", attempts: 40)
        try #require(back.contains("Open Sidebar"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(HomeView.dashboardBuilds == builds, "Home was built \(HomeView.dashboardBuilds - builds) more times")
    }

    /// The readings of a turn to landscape and back, as they came on an iPhone with a Dynamic Island: the
    /// first one in the new size still has the camera at the side. The next one counts.
    /// Revert line: `new.isMovedAside || last.regions.panes == new.regions.panes` in `DashboardPlace.keep`.
    @Test func aReadingFromTheMiddleOfATurnIsNotKept() {
        func reading(camera: CGRect?, x: CGFloat = 0) -> DashboardPlace.Reading {
            .init(
                regions: AdaptiveContentRegions(
                    bounds: CGRect(x: 0, y: 0, width: 402, height: 675),
                    reservations: camera.map { [.init(frame: $0, kind: .occlusion)] } ?? []
                ),
                pageMinX: x
            )
        }
        let place = DashboardPlace()
        let turning = place.keep(reading(camera: CGRect(x: 0, y: 11, width: 62, height: 148)), hasSidebar: true)
        #expect(turning.regions.viewport.minX == 62)
        let upright = place.keep(reading(camera: nil), hasSidebar: true)
        #expect(upright.regions.viewport == CGRect(x: 0, y: 0, width: 402, height: 675))
        // A pull moves the page and leaves it the same room: the reading stays, and Home is not built.
        #expect(place.keep(reading(camera: nil, x: 200), hasSidebar: true).globalMinX == 0)
        // Nor does it matter where the camera is in a page that is moved aside. Back in its place, it does.
        let seen = place.keep(reading(camera: CGRect(x: -38, y: 11, width: 62, height: 148), x: 200), hasSidebar: true)
        #expect(seen.regions == upright.regions && seen.globalMinX == 0)
        let turned = place.keep(reading(camera: CGRect(x: 0, y: 11, width: 62, height: 148)), hasSidebar: true)
        #expect(turned.regions.viewport.minX == 62)
        #expect(place.keep(reading(camera: nil), hasSidebar: true).regions == upright.regions)
        #expect(place.keep(reading(camera: nil, x: 200), hasSidebar: false).globalMinX == 200)
    }

    private struct DashboardProbe: View {
        let page: Page
        var body: some View {
            Color.white.frame(height: 200)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { page.frame = $0 }
        }
    }

    /// A book that comes late opens over Home while the sidebar is out.
    @Test func aPageThatOpensOverHomeClosesIt() async throws {
        let late = Late()
        let stage = try Stage(front: { page in AnyView(LatePage(page: page, late: late)) })
        defer { stage.close() }
        try await stage.settle()
        stage.model.open()
        try await stage.wait("open") { stage.model.progress == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(stage.model.isOpen)
        late.isThere = true
        try await stage.wait("closed") { !stage.model.isPresented }
        #expect(stage.model.progress == 0)
    }

    @Observable final class Late { var isThere = false }

    private struct LatePage: View {
        let page: Page
        @Bindable var late: Late

        var body: some View {
            NavigationStack {
                FrontPage(page: page)
                    .closesHomeDrawerUnderAnotherPage()
                    .navigationDestination(isPresented: $late.isThere) { Text("Late") }
            }
        }
    }

    /// A pull from the edge belongs to the sidebar only on the first page of a stack.
    @Test func aPageOverHomeKeepsTheEdgeForItsBackGesture() {
        let first = UIViewController(), second = UIViewController()
        let stack = UINavigationController(rootViewController: first)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = stack
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        #expect(HomeDrawerPan.isOnFirstPage(first.view))
        stack.setViewControllers([first, second], animated: false)
        window.layoutIfNeeded()
        #expect(!HomeDrawerPan.isOnFirstPage(second.view))
        #expect(HomeDrawerPan.isOnFirstPage(UIView()))
        #expect(HomeDrawerPan.isOnFirstPage(nil))
    }

    /// The shield over the page is in no stack, so a touch on it says nothing of the page under it.
    @Test func whileTheSidebarIsOutTheEdgeTakesNoTouch() {
        let clock = HandClock()
        let model = HomeDrawerModel(clock: clock)
        model.setOffered(true)
        let hand = HomeDrawerPan.Coordinator(model: model)
        let edge = UIScreenEdgePanGestureRecognizer(), anywhere = UIPanGestureRecognizer()
        #expect(hand.gestureRecognizer(edge, shouldReceive: UITouch()))
        model.open()
        clock.finish()
        #expect(!hand.gestureRecognizer(edge, shouldReceive: UITouch()))
        #expect(hand.gestureRecognizer(anywhere, shouldReceive: UITouch()))
        model.letGoAndClose()
        clock.show(0.1)
        #expect(!hand.gestureRecognizer(edge, shouldReceive: UITouch()))
        clock.finish()
        #expect(hand.gestureRecognizer(edge, shouldReceive: UITouch()))
    }

    @Test func underReduceMotionThePageStaysPut() async throws {
        let stage = try Stage(reduceMotion: true)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        let atRest = stage.page.frame
        #expect(stage.model.reduceMotion, "The setting never reached the model")
        stage.model.open()
        try await stage.wait("open") { stage.model.progress == 1 }
        #expect(stage.page.frame == atRest)
        #expect(stage.model.isPresented)
        stage.model.close()
        try await stage.wait("closed") { !stage.model.isPresented }
        #expect(stage.page.frame == atRest)
    }

    /// A row lights up as soon as the finger is on it, which it can't do in a scroll view. On the smallest
    /// screen at the largest text size the list needs one all the same.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theListScrollsOnlyWhereItMust(typeSize: DynamicTypeSize) async throws {
        let stage = try Stage(size: CGSize(width: 320, height: 568), typeSize: typeSize)
        defer { stage.close() }
        try await stage.settle()
        #expect(!stage.hasScrollView, "The page in front has one, so this test sees nothing")
        stage.model.open()
        try await stage.wait("open") { stage.model.progress == 1 }
        #expect(stage.hasScrollView == typeSize.isAccessibilitySize)
    }

    /// "Collections" is the longest single word in the list, and it stays in one piece.
    @Test(arguments: [320.0, 375, 393, 440], [false, true])
    func noShortcutBreaksInsideAWord(width: Double, isLargest: Bool) {
        let traits = UITraitCollection(
            preferredContentSizeCategory: isLargest ? .accessibilityExtraExtraExtraLarge : .large
        )
        let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
        let font = UIFont.systemFont(ofSize: size, weight: .medium)
        let icon: CGFloat = isLargest ? 0 : 26 + 14
        let room = HomeDrawerMetrics.drawerWidth(in: width) - icon
            - 2 * HomeDrawerMetrics.listInset(isAccessibilitySize: isLargest)
            - 2 * HomeDrawerMetrics.rowInset(isAccessibilitySize: isLargest)
        for word in HomeDrawerShortcut.allCases.flatMap({ $0.title.split(separator: " ") }) {
            let needs = (String(word) as NSString).size(withAttributes: [.font: font]).width
            // The narrowest phone has no room for it at the very largest size, whatever the margins.
            guard width > 320 || !isLargest else { continue }
            #expect(needs <= room, "\(word) needs \(needs) of \(room)")
        }
    }
}
#endif
