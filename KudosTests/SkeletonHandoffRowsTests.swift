#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// The handoff inside a `List`: remembered counts, leftover rows, one pulse, and the
/// pacing hold of a screen that left a shared fetch.
@MainActor
struct SkeletonHandoffRowsTests {
    // MARK: Row-count memory

    @Test func rowCountsAreClampedAndSeparatePerKey() throws {
        let suite = "SkeletonHandoffRowsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(SkeletonRowCount.rows(key: "a", screenful: 7, defaults: defaults) == 7)
        SkeletonRowCount.remember(0, key: "a", defaults: defaults)
        SkeletonRowCount.remember(9_000, key: "b", defaults: defaults)
        SkeletonRowCount.remember(3, key: "c", defaults: defaults)
        #expect(SkeletonRowCount.rows(key: "a", screenful: 7, defaults: defaults) == 1)
        #expect(SkeletonRowCount.rows(key: "b", screenful: 7, defaults: defaults) == 7)
        #expect(SkeletonRowCount.rows(key: "c", screenful: 7, defaults: defaults) == 3)
        #expect(SkeletonRowCount.rows(key: nil, screenful: 7, defaults: defaults) == 7)
    }

    @Test func aScreenfulCoversTheViewport() {
        #expect(SkeletonRowCount.screenful(viewport: 801, rowHeight: 200) == 5)
        #expect(SkeletonRowCount.screenful(viewport: 40, rowHeight: 200) == 1)
        #expect(SkeletonRowCount.screenful(viewport: nil, rowHeight: 200) == SkeletonRowCount.unmeasuredScreenful)
    }

    // MARK: Leftover rows

    @Test func onlyRowsNothingReplacedStayForTheFade() {
        func range(_ phase: LoadingHandoffPhase, _ stage: LoadingHandoffStage, landed: Int) -> Range<Int> {
            LoadingHandoffSkeletonRows<EmptyView>.range(phase: phase, stage: stage, count: 5, landed: landed)
        }
        #expect(range(.loading, .waiting, landed: 0) == 0 ..< 5)
        #expect(range(.loading, .skeleton, landed: 0) == 0 ..< 5)
        #expect(range(.loaded, .fading, landed: 2) == 2 ..< 5)
        #expect(range(.loaded, .fading, landed: 9).isEmpty)
        #expect(range(.loaded, .settled, landed: 2).isEmpty)
    }

    @Test func aSectionGoesFromSkeletonThroughOneFadeToSettled() async {
        let model = LoadingHandoffModel(phase: .loading)
        #expect(model.stage(for: .loading) == .waiting)
        model.noteSkeletonPainted()
        #expect(model.stage(for: .loading) == .skeleton)
        model.phaseBecame(.loaded, waitingOnAO3: false)
        #expect(model.stage(for: .loaded) == .fading)
        await model.followClock(
            phase: .loaded, waitingOnAO3: false, reduceMotion: false, closesRows: true, refreshWaiting: {}
        )
        #expect(model.stage(for: .loaded) == .settled)

        // A reload starts over, before the driver has run as well as after.
        #expect(model.stage(for: .loading) == .waiting)
        model.phaseBecame(.loading, waitingOnAO3: false)
        #expect(model.stage(for: .loading) == .waiting)
    }

    @Test func contentInsideTheShowDelayNeverFades() async {
        let model = LoadingHandoffModel()
        model.phaseBecame(.loading, waitingOnAO3: false)
        model.phaseBecame(.loaded, waitingOnAO3: false)
        #expect(model.stage(for: .loaded) == .settled)
        #expect(model.visual(phase: .loaded, reduceMotion: false).passesThrough)
    }

    @Test func arrivalIsSaidOnceAndFocusReplacesIt() {
        let announced = LoadingHandoffModel(phase: .loading)
        announced.phaseBecame(.loaded, waitingOnAO3: false)
        #expect(announced.arrive(phase: .loaded, sectionName: "Search", resultCount: 1_284) != nil)
        #expect(announced.arrive(phase: .loaded, sectionName: "Search", resultCount: 1_284) == nil)
        #expect(!announced.contentFocused)

        let focused = LoadingHandoffModel(phase: .loading)
        focused.noteLoadingFocus(true, phase: .loading)
        focused.phaseBecame(.loaded, waitingOnAO3: false)
        #expect(focused.arrive(phase: .loaded, sectionName: "Search", resultCount: nil) == nil)
        #expect(focused.contentFocused)
    }

    /// A pull to refresh keeps the empty page up, so results land without a loading
    /// frame between. They are still heard.
    /// The driver arrives on `phaseBecame`'s answer, so no painted skeleton is needed.
    @Test func resultsStraightAfterTheEmptyPageAreAnnounced() {
        let model = LoadingHandoffModel(phase: .loading)
        // The empty page landed inside the show delay: nothing was painted.
        #expect(!model.phaseBecame(.empty, waitingOnAO3: false))
        #expect(model.phaseBecame(.loaded, waitingOnAO3: false))
        #expect(!model.skeletonDidShow)
        #expect(model.arrive(phase: .loaded, sectionName: "Search", resultCount: 3) == "3 results")
        // Back to the empty page, or results after a load, is no such move.
        #expect(!model.phaseBecame(.empty, waitingOnAO3: false))
        model.phaseBecame(.loading, waitingOnAO3: false)
        #expect(!model.phaseBecame(.loaded, waitingOnAO3: false))
    }

    // MARK: One pulse

    @Test func loadsThatOverlapPulseFromOneInstant() {
        let anchor = SkeletonPulseAnchor()
        let first = Date(timeIntervalSinceReferenceDate: 100)
        let second = first.addingTimeInterval(0.4)
        #expect(anchor.join(startedAt: first) == first)
        #expect(anchor.join(startedAt: second) == first)
        anchor.leave()
        anchor.leave()
        #expect(anchor.join(startedAt: second) == second)
    }

    // MARK: Hosted

    /// Four skeleton rows, two real ones: the two left over are gone after the fade
    /// and the new count is remembered.
    @Test func leftoverRowsCloseAndTheCountIsRemembered() async throws {
        let key = "test.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: SkeletonRowCount.keyPrefix + key) }
        SkeletonRowCount.remember(4, key: key)
        let load = SkeletonSectionLoad()
        let host = try SweepWindow(
            root: AnyView(SkeletonSectionHost(load: load, countKey: key).environment(ThemeManager())),
            size: CGSize(width: 393, height: 800)
        )
        defer { host.close() }
        #expect(try await rows(in: host.window, become: 4))
        try await Task.sleep(for: .milliseconds(300))
        load.phase = .loaded
        #expect(try await rows(in: host.window, become: 2))
        #expect(SkeletonRowCount.rows(key: key, screenful: 50) == 2)
    }

    private func rows(in window: UIWindow, become count: Int) async throws -> Bool {
        for _ in 0..<60 {
            if let list = collectionView(in: window),
               (0 ..< list.numberOfSections).reduce(0, { $0 + list.numberOfItems(inSection: $1) }) == count {
                return true
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    private func collectionView(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        return view.subviews.lazy.compactMap { collectionView(in: $0) }.first
    }

    /// Where the page has two panes the summary leads the second one, level with the
    /// heading. In one centred column nothing is drawn there.
    @Test func workDetailsSkeletonFillsTheSecondPane() async throws {
        let host = try SweepWindow(
            root: AnyView(WorkDetailSkeletonPage().background(Color.white).environment(ThemeManager())),
            size: CGSize(width: 1_100, height: 900)
        )
        defer { host.close() }
        try await Task.sleep(for: .milliseconds(200))
        let window = host.window
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        // The header's bar: x from the second pane's gutter, 20 pt down.
        let bar = CGRect(x: 582, y: window.safeAreaInsets.top + 20, width: 60, height: 24)
        let crop = try #require(picture.cgImage?.cropping(to: bar))
        var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: crop.width, height: crop.height, bitsPerComponent: 8,
            bytesPerRow: crop.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        let reds = stride(from: 0, to: bytes.count, by: 4).map { Int(bytes[$0]) }
        #expect((reds.max() ?? 0) - (reds.min() ?? 0) > 8)
    }

    // MARK: Pacing

    /// Two screens share one fetch and the first leaves while it waits its turn. Its
    /// line goes dark at once; the other's stays. Nothing is requested: the wait
    /// ends in an error.
    @Test func aCancelledCallersHoldEndsWhileTheSharedFetchStillWaits() async throws {
        struct Stop: Error {}
        let hub = AO3PacingWaitHub.shared
        let leaver = AO3PacingWaitToken()
        let stayer = AO3PacingWaitToken()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let now = Date()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            nextAllowedRequestAt: now.addingTimeInterval(2),
            paceSleep: { _ in
                for await _ in gate {}
                throw Stop()
            },
            clock: { now }
        )
        let url = try #require(URL(string: "https://archiveofourown.org/works/9616781?lane=\(UUID().uuidString)"))
        let first = Task { try await leaver.scoped { try await client.getHTML(url) } }
        try await becomes { hub.isWaiting(leaver.id) }
        let second = Task { try await stayer.scoped { try await client.getHTML(url) } }
        try await becomes { hub.isWaiting(stayer.id) }
        // The joiner is counted by the coalescer just after its watch.
        try await Task.sleep(for: .milliseconds(50))

        first.cancel()
        try await becomes { !hub.isWaiting(leaver.id) }
        #expect(hub.isWaiting(stayer.id))

        open.finish()
        _ = await first.result
        _ = await second.result
        #expect(!hub.isWaiting(stayer.id))
    }

    /// Try Again, or a refresh, asks for the page the same screen was already waiting for: the
    /// load it replaces leaves without taking the new one's line with it.
    @Test func aLoadReplacedByTheSamePageKeepsItsScreensLine() async throws {
        struct Stop: Error {}
        let hub = AO3PacingWaitHub.shared
        let screen = AO3PacingWaitToken()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let now = Date()
        let client = AO3Client(
            session: URLSession(configuration: .ephemeral),
            nextAllowedRequestAt: now.addingTimeInterval(2),
            paceSleep: { _ in
                for await _ in gate {}
                throw Stop()
            },
            clock: { now }
        )
        let url = try #require(URL(string: "https://archiveofourown.org/works/9616782?lane=\(UUID().uuidString)"))
        let first = Task { try await screen.scoped { try await client.getHTML(url) } }
        try await becomes { hub.isWaiting(screen.id) }
        let second = Task { try await screen.scoped { try await client.getHTML(url) } }
        try await Task.sleep(for: .milliseconds(100))
        first.cancel()
        // It returns only when the shared fetch does, which the second one keeps waiting.
        try await Task.sleep(for: .milliseconds(100))
        #expect(hub.isWaiting(screen.id))

        open.finish()
        _ = await first.result
        _ = await second.result
        #expect(!hub.isWaiting(screen.id))
    }

    private func becomes(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}

@MainActor
@Observable
private final class SkeletonSectionLoad {
    var phase: LoadingHandoffPhase = .loading
}

private struct SkeletonSectionHost: View {
    let load: SkeletonSectionLoad
    let countKey: String
    @State private var handoff = LoadingHandoffModel()

    var body: some View {
        let landed = load.phase == .loaded ? 2 : 0
        let count = handoff.skeletonCount(key: countKey, rowHeight: 60)
        List {
            ForEach(0 ..< landed, id: \.self) { index in
                Text("Row \(index)")
                    .handoffRow(handoff, phase: load.phase, index: index, count: count) { SkeletonListRow() }
            }
            LoadingHandoffSkeletonRows(
                handoff, phase: load.phase, sectionName: "Rows", count: count, landed: landed
            ) { _ in SkeletonListRow() }
        }
        .loadingHandoff(
            handoff, phase: load.phase, sectionName: "Rows", countKey: countKey, rowCount: landed
        )
    }
}
#endif
