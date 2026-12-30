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
            size: DynamicTypeSize = .large, animate: HomeDrawerModel.Animate? = nil
        ) throws {
            model = HomeDrawerModel(animate: animate)
            model.setOffered(true)
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.rootViewController = UIHostingController(rootView: HomeDrawerStage(
                model: model, windowWidth: 393, canPull: true, reduceMotion: reduceMotion
            ) { FrontPage(page: page) }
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
        try await stage.wait("open") { abs(stage.page.frame.minX - atRest.minX) >= drawer - 0.5 && stage.model.live.value == 1 }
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

    /// Every shortcut can be reached at the largest text size: it fits, or it scrolls into view.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func everyShortcutCanBeReached(size: DynamicTypeSize) async throws {
        let stage = try Stage(size: size)
        defer { stage.close() }
        stage.model.open()
        try await stage.wait("open") { stage.model.live.value == 1 }
        try await Task.sleep(for: .milliseconds(200))
        let scrollView = try #require(scrollView(in: stage.view), "No list in the sidebar")
        #expect(scrollView.contentSize.width <= drawer + 0.5)
        let visible = scrollView.bounds.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom
        #expect(scrollView.contentSize.height <= visible || scrollView.isScrollEnabled)
        // Four rows of at least 52 points and the heading.
        #expect(scrollView.contentSize.height > 4 * 52)
    }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let found = view as? UIScrollView { return found }
        return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
}
#endif
