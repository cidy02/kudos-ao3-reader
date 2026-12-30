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
            size: DynamicTypeSize = .large, width: CGFloat = 393,
            animate: HomeDrawerModel.Animate? = nil, front: ((Page) -> AnyView)? = nil
        ) throws {
            model = HomeDrawerModel(animate: animate)
            model.setOffered(true)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 852)
            let shown = front?(page) ?? AnyView(FrontPage(page: page))
            window.rootViewController = UIHostingController(rootView: HomeDrawerStage(
                model: model, windowWidth: width, canPull: true, reduceMotion: reduceMotion
            ) { shown }
                .environment(ThemeManager())
                .environment(\.layoutDirection, direction)
                .dynamicTypeSize(size))
            window.isHidden = false
            window.layoutIfNeeded()
        }

        var view: UIView { window }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }

        func wait(_ what: String, until done: () -> Bool) async throws {
            for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            #expect(done(), "\(what): progress \(model.live.value), page \(page.frame)")
        }
    }

    private let drawer = HomeDrawerMetrics.drawerWidth(in: 393)

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func thePageMovesAsideAtFullSizeAndIsNeverBuiltAgain(direction: LayoutDirection) async throws {
        let stage = try Stage(direction: direction)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        let atRest = stage.page.frame
        let bodies = stage.page.bodies

        stage.model.open()
        try await stage.wait("open") {
            abs(stage.page.frame.minX - atRest.minX) >= drawer - 0.5 && stage.model.live.value == 1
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

    @Test func aFingerCanTakeTheSpringOverHalfWay() async throws {
        // Slow and even, so a busy Mac still sees the middle of it.
        let stage = try Stage(animate: { _, changes, end in
            withAnimation(.linear(duration: 3), completionCriteria: .logicallyComplete, changes, completion: end)
        })
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        stage.model.open()
        try await stage.wait("under way") { stage.model.live.value > 0.1 }
        let taken = stage.model.live.value
        stage.model.beginDrag()
        try #require(taken < 0.95, "The spring was over before it could be taken")
        #expect(abs(stage.model.progress - taken) < 0.1)

        // It stays under the finger: the old spring does not go on.
        let held = stage.model.progress
        try await Task.sleep(for: .milliseconds(500))
        #expect(abs(stage.model.live.value - held) < 0.001)
        stage.model.drag(by: 0.02)
        try await stage.wait("follows") { abs(stage.model.live.value - held - 0.02) < 0.001 }
        #expect(abs(stage.page.frame.minX - drawer * (held + 0.02)) < 1)
        stage.model.endDrag(velocity: -3)
        try await stage.wait("closed") { !stage.model.isPresented }
    }

    private static let slowly: HomeDrawerModel.Animate = { _, changes, end in
        withAnimation(.linear(duration: 3), completionCriteria: .logicallyComplete, changes, completion: end)
    }

    @Test func aReleaseGoesOnFromTheFingerAndDoesNotJump() async throws {
        let stage = try Stage(animate: Self.slowly)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        stage.model.beginDrag()
        stage.model.drag(by: 0.3)
        try await stage.wait("follows") { abs(stage.model.live.value - 0.3) < 0.001 }
        // The finger's last step and its release reach the app together.
        stage.model.drag(by: 0.35)
        stage.model.endDrag(at: 0.4, velocity: 2)
        var seen: [CGFloat] = []
        while seen.last ?? 0 < 1, seen.count < 600 {
            try await Task.sleep(for: .milliseconds(10))
            seen.append(stage.model.live.value)
        }
        #expect(seen.last == 1)
        #expect(seen.contains { $0 > 0.4 && $0 < 0.95 }, "It jumped to its end: \(seen.prefix(5))")
    }

    @Test func aLinkThatArrivesWhileItClosesPutsThePageBackAtOnce() async throws {
        let stage = try Stage(animate: Self.slowly)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        let atRest = stage.page.frame
        stage.model.beginDrag()
        stage.model.drag(by: 1)
        stage.model.endDrag(velocity: 0)
        try await stage.wait("open") { stage.page.frame.minX > drawer - 0.5 }
        stage.model.close()
        try await stage.wait("closing") { stage.model.live.value < 0.95 }
        try #require(stage.model.live.value > 0.3, "It had closed already")
        stage.model.closeAtOnce()
        try await Task.sleep(for: .milliseconds(200))
        #expect(stage.page.frame == atRest, "The page is still on its way at \(stage.page.frame.minX)")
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
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        try await Task.sleep(for: .milliseconds(500))
        let gathered = stage.page.gathered
        stage.model.beginDrag()
        for step in 1...20 {
            stage.model.drag(by: CGFloat(step) / 20)
            try await Task.sleep(for: .milliseconds(20))
        }
        try await stage.wait("moved") { stage.page.frame.minX > drawer - 0.5 }
        stage.model.endDrag(velocity: -4)
        try await stage.wait("closed") { !stage.model.isPresented && stage.page.frame.minX < 0.5 }
        let more = stage.page.gathered - gathered
        if knowsOfTheSidebar {
            #expect(more == 0, "Home was built \(more) more times")
        } else {
            #expect(more > 5, "This test can no longer see the page being built again")
        }
    }

    private struct DashboardProbe: View {
        let page: Page
        var body: some View {
            Color.white.frame(height: 200)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { page.frame = $0 }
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

    @Test func underReduceMotionThePageStaysPut() async throws {
        let stage = try Stage(reduceMotion: true)
        defer { stage.close() }
        try await stage.wait("first layout") { stage.page.frame.width > 0 }
        let atRest = stage.page.frame
        stage.model.open()
        try await stage.wait("open") { stage.model.live.value == 1 }
        #expect(stage.page.frame == atRest)
        #expect(stage.model.isPresented)
        stage.model.close()
        try await stage.wait("closed") { !stage.model.isPresented }
        #expect(stage.page.frame == atRest)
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
