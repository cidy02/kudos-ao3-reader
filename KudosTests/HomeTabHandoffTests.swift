#if os(iOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// How Home and Library hand off from their skeletons (batch 4).
@MainActor
struct HomeTabHandoffTests {
    // MARK: Home's Subscriptions section

    @Test func subscriptionsLoadOnlyUntilTheirFirstAnswer() {
        func phase(_ loggedIn: Bool, rows: Bool, answer: Bool, failed: Bool) -> LoadingHandoffPhase {
            HomeSubscriptionsHandoff.phase(
                isLoggedIn: loggedIn, hasRows: rows, hasAnswer: answer, loadFailed: failed
            )
        }
        // Signed in, nothing back yet: not an empty state nobody has checked.
        #expect(phase(true, rows: false, answer: false, failed: false) == .loading)
        #expect(phase(true, rows: false, answer: true, failed: false) == .empty)
        #expect(phase(true, rows: false, answer: true, failed: true) == .failed)
        // Rows on screen stay there, whatever the account's own list is doing.
        #expect(phase(true, rows: true, answer: false, failed: false) == .loaded)
        #expect(phase(true, rows: true, answer: true, failed: true) == .loaded)
        // Signed out asks AO3 for nothing, so it never waits.
        #expect(phase(false, rows: false, answer: false, failed: false) == .empty)
        // At launch the saved session is still being read: no "Log in" yet.
        #expect(HomeSubscriptionsHandoff.phase(
            isLoggedIn: false, isRestoring: true, hasRows: false, hasAnswer: false, loadFailed: false
        ) == .loading)
    }

    @Test func aFailedRefreshIsSaidOverAnyRowsThatStayed() {
        #expect(HomeSubscriptionsHandoff.refreshNotice(failure: "Offline", rowCount: 1) == "Offline")
        #expect(HomeSubscriptionsHandoff.refreshNotice(failure: "Offline", rowCount: 0) == nil)
        #expect(HomeSubscriptionsHandoff.refreshNotice(failure: nil, rowCount: 3) == nil)
    }

    @Test func subscriptionsSkeletonNeverOutgrowsItsSection() throws {
        let suite = "HomeTabHandoffTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let limit = HomeBoardCopy.subscriptionVisibleRowLimit

        #expect(HomeSubscriptionsHandoff.skeletonCount(defaults: defaults) == limit)
        SkeletonRowCount.remember(2, key: HomeSubscriptionsHandoff.countKey, defaults: defaults)
        #expect(HomeSubscriptionsHandoff.skeletonCount(defaults: defaults) == 2)
        SkeletonRowCount.remember(90, key: HomeSubscriptionsHandoff.countKey, defaults: defaults)
        #expect(HomeSubscriptionsHandoff.skeletonCount(defaults: defaults) == limit)
    }

    /// The rows land where the skeleton's were only if both are the same height.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], WorkSymbolPlacement.allCases)
    func theSkeletonRowIsAsTallAsTheRow(size: DynamicTypeSize, placement: WorkSymbolPlacement) throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .home)
        defer { fixture.cleanUp() }
        let suite = "HomeTabHandoffTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(placement.rawValue, forKey: WorkSymbolPlacement.storageKey)
        func height(_ view: some View) -> CGFloat {
            UIHostingController(rootView: fixture.root(
                hosting: view.fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(size)
                    .defaultAppStorage(defaults)
            ))
            .sizeThatFits(in: CGSize(width: 393, height: 10_000)).height
        }
        let skeleton = height(HomeUpdateRowSkeleton())
        #expect(skeleton > 0)
        // No chapters (a subscription not looked up yet) and a Library work with bars.
        for chapters in ["", "2/3"] {
            // Short enough for one line at the largest text size.
            let work = SavedWork(title: "Salt", author: "Wren")
            work.rating = "General Audiences"
            work.chapters = chapters
            fixture.container.mainContext.insert(work)
            let row = height(HomeNewChapterRow(work: work))
            #expect(
                abs(skeleton - row) <= 1,
                "\(size), \(placement), chapters \(chapters): \(skeleton) against \(row)"
            )
        }
    }

    /// Until the skeleton shows, the section is only as tall as what is on screen, so the
    /// sections below it do not move for rows nobody saw.
    @Test func theSectionTakesNoSpaceBeforeItsSkeletonShows() async throws {
        let load = SubscriptionsLoad()
        let host = try SweepWindow(
            root: AnyView(SubscriptionsSectionHost(load: load).environment(ThemeManager())),
            size: CGSize(width: 393, height: 600)
        )
        defer { host.close() }
        for _ in 0..<100 where load.heightsAfterShow.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(load.heightsBeforeShow.allSatisfy { $0 == 0 })
        #expect(load.heightsAfterShow.last == 4 * SubscriptionsSectionHost.rowHeight)
    }

    /// Four rows remembered, one lands inside the delay.
    @Test func aFastAnswerNeverMakesTheSectionTallerThanItsRow() async throws {
        let load = SubscriptionsLoad()
        let host = try SweepWindow(
            root: AnyView(SubscriptionsSectionHost(load: load).environment(ThemeManager())),
            size: CGSize(width: 393, height: 600)
        )
        defer { host.close() }
        load.phase = .loaded
        try await Task.sleep(for: .milliseconds(500))
        let heights = load.heightsBeforeShow + load.heightsAfterShow
        #expect(heights.allSatisfy { $0 <= SubscriptionsSectionHost.rowHeight })
        #expect(heights.last == SubscriptionsSectionHost.rowHeight)
    }

    // MARK: The dashboards

    /// Nothing is drawn before the shared delay, the shell after it, then the dashboard.
    @Test func aSlowDashboardShowsItsShellOnlyAfterTheDelay() async throws {
        let model = DashboardReadiness()
        let clock = ContinuousClock()
        let start = clock.now
        let host = try SweepWindow(
            root: AnyView(DashboardReadinessHost(model: model)), size: CGSize(width: 393, height: 600)
        )
        defer { host.close() }

        var shownAfter: Duration?
        for _ in 0..<100 where shownAfter == nil {
            if try ink(in: host.window) == .shell { shownAfter = clock.now - start }
            try await Task.sleep(for: .milliseconds(15))
        }
        // A slow test host only makes this longer, so the bound cannot flake.
        #expect(try #require(shownAfter, "The shell never appeared") >= .milliseconds(140))
        #expect(!model.builtContent)

        model.isReady = true
        var landed = false
        for _ in 0..<60 where !landed {
            try await Task.sleep(for: .milliseconds(30))
            landed = try ink(in: host.window) == .dashboard
        }
        #expect(landed)
    }

    /// A dashboard that is ready when it mounts never draws the shell.
    @Test func aReadyDashboardNeverShowsItsShell() async throws {
        let model = DashboardReadiness()
        model.isReady = true
        let host = try SweepWindow(
            root: AnyView(DashboardReadinessHost(model: model)), size: CGSize(width: 393, height: 600)
        )
        defer { host.close() }
        var seen: [DashboardInk] = []
        for _ in 0..<20 {
            seen.append(try ink(in: host.window))
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!seen.contains(.shell))
        #expect(seen.last == .dashboard)
    }

    private enum DashboardInk { case blank, shell, dashboard }

    /// The dashboard under test is plain red; the shell is grey blocks on the page.
    private func ink(in window: UIWindow) throws -> DashboardInk {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let picture = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let image = try #require(picture.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let centre = (image.height / 2 * image.width + image.width / 2) * 4
        if bytes[centre] > 200, bytes[centre + 1] < 80, bytes[centre + 2] < 80 { return .dashboard }
        let greens = stride(from: 1, to: bytes.count, by: 4).map { bytes[$0] }
        let spread = Int(greens.max() ?? 0) - Int(greens.min() ?? 0)
        return spread > 6 ? .shell : .blank
    }
}

@MainActor
@Observable
private final class SubscriptionsLoad {
    var phase = LoadingHandoffPhase.loading
    @ObservationIgnored var heightsBeforeShow: [CGFloat] = []
    @ObservationIgnored var heightsAfterShow: [CGFloat] = []
}

/// Home's Subscriptions rows as `HomeView` stacks them, with a remembered count of four.
private struct SubscriptionsSectionHost: View {
    static let rowHeight: CGFloat = 50

    let load: SubscriptionsLoad
    @State private var handoff = LoadingHandoffModel()

    var body: some View {
        VStack(spacing: 0) {
            if load.phase == .loaded {
                row.handoffRow(handoff, phase: load.phase, index: 0, count: 4) { row }
            }
            HomeSubscriptionsSkeletonRows(handoff: handoff, phase: load.phase, count: 4, landed: 1) { _ in row }
        }
        .frame(maxWidth: .infinity)
        .loadingHandoff(handoff, phase: load.phase, sectionName: "Subscriptions", announces: false)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if handoff.skeletonDidShow {
                load.heightsAfterShow.append(height)
            } else {
                load.heightsBeforeShow.append(height)
            }
        }
    }

    private var row: some View { Color.gray.frame(height: Self.rowHeight) }
}

@MainActor
@Observable
private final class DashboardReadiness {
    var isReady = false
    @ObservationIgnored var builtContent = false
}

private struct DashboardReadinessHost: View {
    var model: DashboardReadiness

    var body: some View {
        DashboardTabHandoff(isReady: model.isReady, title: "Home", sectionTitles: ["Subscriptions"]) {
            DashboardUnderTest(model: model)
        }
        .environment(ThemeManager())
    }
}

private struct DashboardUnderTest: View {
    init(model: DashboardReadiness) { model.builtContent = true }

    var body: some View { Color(red: 1, green: 0, blue: 0).ignoresSafeArea() }
}
#endif
