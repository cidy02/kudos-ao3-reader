#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

/// Where Work Detail's skeleton sits against the page it hands off to, and that
/// the waiting line moves nothing. Same suite as the clock tests.
extension SkeletonHandoffTests {
    /// The handoff adds nothing above its skeleton, whether or not AO3 is pacing,
    /// and it hands the skeleton the line's opacity.
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility5], [false, true])
    func theHandoffStartsTheSkeletonAtItsOwnTop(size: DynamicTypeSize, waiting: Bool) async throws {
        let seen = SkeletonProbeReadings()
        let handoff = LoadingHandoff(
            phase: .loading,
            sectionName: "Work",
            waitingOnAO3: waiting,
            skeleton: { SkeletonHandoffProbe(seen: seen) },
            content: { Color.clear },
            failure: { EmptyView() },
            empty: { EmptyView() }
        )
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { seen.handoffTop = $0 }
        .environment(ThemeManager())
        .dynamicTypeSize(size)

        let host = try SweepWindow(root: AnyView(handoff))
        defer { host.close() }
        for _ in 0..<50 where seen.skeletonTop == nil || seen.lineOpacity != (waiting ? 1 : 0) {
            try await Task.sleep(for: .milliseconds(40))
        }
        let handoffTop = try #require(seen.handoffTop)
        let skeletonTop = try #require(seen.skeletonTop)
        #expect(abs(skeletonTop - handoffTop) < 0.5)
        #expect(seen.lineOpacity == (waiting ? 1 : 0))
    }

    /// The first thing drawn is inside the heading's first line, not a row below it.
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theSkeletonStartsOnThePagesFirstLineAndTheWaitingLineMovesNoRow(size: DynamicTypeSize) throws {
        // Everything here is in pixels of one renderer. `ScaledMetric` rounds to the
        // display scale, so a slot measured at another scale is another height.
        let plain = try pixelRows(WorkDetailSkeleton(), waiting: 0, size: size)
        let held = try pixelRows(WorkDetailSkeleton(), waiting: 1, size: size)
        let slot = try pixelRows(WorkDetailSkeletonKicker(), waiting: 0, size: size).count
        let line = try pixelRows(
            Text("Waiting on AO3…").font(.footnote).lineLimit(1), waiting: 0, size: size
        ).count
        let top = Int(WorkDetailPresentation.headingTopInset * renderScale)

        let first = try #require(plain.firstIndex(where: isDrawn))
        #expect(first >= top)
        #expect(first < top + slot / 2)

        // The line is drawn and stays inside its slot: nothing shows between the
        // slot and the title, with or without it. From the title down, every row
        // is the same pixels. (Bools, so a failure does not print the images.)
        // Counts before any slice. An index taken from `plain` traps the test
        // process when `held` is shorter, instead of failing this test.
        let slotEnd = top + slot
        try #require(plain.count == held.count)
        try #require(slotEnd <= plain.count)
        let title = try #require(plain.indices.dropFirst(slotEnd).first { isDrawn(plain[$0]) })
        try #require(title <= held.count)
        let lineShows = plain.prefix(slotEnd) != held.prefix(slotEnd)
        let lineLeavesSlot = held[slotEnd ..< title].contains(where: isDrawn)
        let rowsBelowMatch = plain.dropFirst(title) == held.dropFirst(title)
        #expect(title > slotEnd)
        #expect(lineShows)
        #expect(!lineLeavesSlot)
        #expect(rowsBelowMatch)
        #expect(line <= slot)
    }

    /// An author's Works, Gifts and Bookmarks draw the shared work row with a place for
    /// the line in its title. The row is the other lists' row until the line shows,
    /// and then only the title changes. A list that did not ask never draws it.
    @MainActor @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility5])
    func anAuthorsWorkRowGivesOnlyItsTitleToTheWaitingLine(size: DynamicTypeSize) throws {
        let shared = try pixelRows(AO3WorkRowSkeleton(), waiting: 0, size: size)
        let sharedStaysPut = try pixelRows(AO3WorkRowSkeleton(), waiting: 1, size: size) == shared
        #expect(sharedStaysPut)

        // The row's 12 pt inset, then one 17 pt bar, or both at the accessibility sizes.
        let title: ClosedRange<CGFloat> = size.isAccessibilitySize ? 12...52 : 12...29
        let gap: CGFloat = 6
        for tab in [AO3AuthorProfileTab.works, .gifts, .bookmarks] {
            let plain = try pixelRows(AuthorTabRowSkeleton(tab: tab), waiting: 0, size: size)
            let held = try pixelRows(AuthorTabRowSkeleton(tab: tab), waiting: 1, size: size)
            let looksShared = plain == shared
            #expect(looksShared, "\(tab)")
            try #require(plain.count == held.count)
            let changed = plain.indices.filter { plain[$0] != held[$0] }
            let first = try #require(changed.first, "\(tab) draws no line")
            let last = try #require(changed.last)
            #expect(CGFloat(first) >= (title.lowerBound - gap) * renderScale, "\(tab): \(first)")
            #expect(CGFloat(last) <= (title.upperBound + gap) * renderScale, "\(tab): \(last)")
        }
    }

    /// One window, one handoff, from the skeleton to the real page: the heading is in
    /// the same place on the screen in both. Measured from what is drawn, so an inset
    /// added on either side shows, wherever it is added.
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func theRealPagesHeadingLandsWhereTheSkeletonsWas(size: DynamicTypeSize) async throws {
        let fixture = try ConcealedWorkSweepFixture(screen: .remoteDetails)
        defer { fixture.cleanUp() }
        // The landing waits on its skeleton while the session is being restored.
        try #require(fixture.auth.status == .restoring)
        let host = try SweepWindow(
            root: fixture.root(hosting: LinkedWorkLandingView(workID: 9_616_781).dynamicTypeSize(size)),
            size: CGSize(width: 393, height: 852)
        )
        defer { host.close() }

        var placeholder: CGFloat?
        for _ in 0..<50 where placeholder == nil {
            try await Task.sleep(for: .milliseconds(40))
            placeholder = try headingRuleTop(in: host.window)
        }
        let skeletonTop = try #require(placeholder, "The skeleton's heading never appeared")

        // The sign-in makes the landing look again, and it finds this copy in the
        // library. A recent tag refresh keeps the page from asking AO3 for anything.
        let work = SavedWork(
            title: "Salt Road", author: "Wren", sourceURL: AO3Client.workURL(workID: 9_616_781).absoluteString
        )
        work.ao3WorkID = 9_616_781
        work.rating = "General Audiences"
        work.workFandoms = ["Dune"]
        work.workTagsFetched = true
        work.lastTagRefreshAttemptAt = .now
        fixture.container.mainContext.insert(work)
        try fixture.container.mainContext.save()
        await fixture.auth.login(username: "reader", password: "stub")
        // Past the fade, so only the page is on screen.
        try await Task.sleep(for: .milliseconds(600))
        let page = try await host.read(until: "Salt Road", attempts: 12)
        try #require(page.contains("Salt Road"))
        let pageTop = try #require(try headingRuleTop(in: host.window), "The page's heading was not found")
        #expect(abs(skeletonTop - pageTop) < 0.5, "skeleton \(skeletonTop) against page \(pageTop)")
    }

    /// The top of the 16×2.5 rule under the fandom line, in window points. Both
    /// surfaces draw it, and nothing else there is one flat colour across 12 pt
    /// and ends before x = 36.
    @MainActor private func headingRuleTop(in window: UIWindow) throws -> CGFloat? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = renderScale
        format.preferredRange = .standard
        let picture = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let rows = try rgbaRows(try #require(picture.cgImage))
        func pixel(_ row: Data, at x: Int) -> [Int] {
            let start = row.startIndex + x * Int(renderScale) * 4
            return (0..<3).map { Int(row[start + $0]) }
        }
        func apart(_ first: [Int], _ second: [Int]) -> Int {
            zip(first, second).map { abs($0 - $1) }.reduce(0, +)
        }
        func isRule(_ row: Data) -> Bool {
            let ink = pixel(row, at: 18)
            // The skeleton's grey is faint on the light page, and fainter mid-pulse.
            return apart(ink, pixel(row, at: 36)) > 12 && apart(ink, pixel(row, at: 8)) > 12
                && (19...30).allSatisfy { apart(ink, pixel(row, at: $0)) <= 3 }
        }
        var start: Int?
        for (index, row) in rows.enumerated() {
            if isRule(row) {
                start = start ?? index
            } else if let first = start {
                let height = CGFloat(index - first) / renderScale
                if abs(height - SubjectMetrics.kickerRuleHeight) <= 1 { return CGFloat(first) / renderScale }
                start = nil
            }
        }
        return nil
    }

    /// Each block is as tall as what replaces it, so the next one starts in place too.
    @MainActor @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func everyBlockIsAsTallAsThePagePartItStandsFor(size: DynamicTypeSize) {
        let header = WorkDetailIdentityHeader(
            title: "Salt Road", authors: ["Wren"], identities: [], fandoms: ["Dune"],
            palette: ReaderTheme.light.subjectPalette(hue: 0.5)
        )
        // The page's header carries its own gutters; the skeleton's come from the handoff.
        expectSameHeight(
            WorkDetailSkeletonHeading(), header, size: size,
            realWidth: contentWidth + 2 * SubjectMetrics.gutter, "heading"
        )

        let symbols = WorkStatusIconGrid(
            completion: .complete, tileSize: 22, announcesToVoiceOver: true,
            arrangement: WorkStatusIconGrid.workDetailArrangement(for: size)
        )
        expectSameHeight(WorkDetailSkeletonSymbols(), symbols, size: size, "symbols")

        let model = ResumeCardModel(
            coverRecipe: SavedWork(title: "Salt Road", author: "Wren").generatedCoverRecipe,
            title: "Salt Road", authors: ["Wren"], authorIdentities: [], fandoms: ["Dune"],
            rating: "", categories: [], warnings: [], completion: .inProgress,
            words: nil, kudos: nil, chapters: "1/2", progress: nil, chapterProgress: nil,
            chapterName: "Preface", published: "", updated: "", newChapterCount: 0
        )
        let resume = WorkDetailResumeCard(
            actionTitle: "Read", model: model, localWork: nil, isBusy: false,
            action: {}, readAloud: {}, contents: {}, updateDownload: nil
        )
        expectSameHeight(WorkDetailSkeletonResume(), resume, size: size, "resume card")

        let stats = WorkDetailStatsCard(cells: WorkDetailStats.cells(
            words: 2, chapters: "1/2", kudos: 3, kudosGiven: false, hits: 4,
            comments: 5, bookmarks: 6, published: "", updated: "", language: "English"
        ))
        expectSameHeight(WorkDetailSkeletonStats(), stats, size: size, "stats card")
    }

    /// The opening screen as drawn: the reader's custom paper, with bars that show on
    /// it. Each paper is the preset's own bar colour, where they used to disappear.
    @MainActor @Test(arguments: ReaderTheme.allCases)
    func theOpeningSkeletonShowsOnACustomPaper(theme: ReaderTheme) throws {
        let defaults = UserDefaults.standard
        let saved = ["appTheme", "readerTheme", ThemeManager.paperKey].map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let manager = ThemeManager()
        manager.readerTheme = theme
        let paper = theme.skeletonFillHex(increaseContrast: false)
        manager.readerCustomPaperHex = paper

        let rows = try pixelRows(
            ReaderOpeningSkeleton().frame(height: 400).environment(manager), waiting: 0, size: .large
        )
        func color(_ row: Data, at x: CGFloat) -> Color {
            let start = row.startIndex + Int(x * renderScale) * 4
            func channel(_ offset: Int) -> Double { Double(row[start + offset]) / 255 }
            return Color(red: channel(0), green: channel(1), blue: channel(2))
        }
        // The gutter is bare page; the heading bar and every line cross x = 40.
        let page = color(try #require(rows.last), at: 4)
        #expect(page.contrastRatio(on: try #require(Color(hex: paper))) < 1.02)
        let strongest = rows.map { color($0, at: 40).contrastRatio(on: page) }.max() ?? 1
        #expect(strongest > 1.15, "\(theme): \(strongest)")
    }

    /// One column, the page's own cap. At the cap the bars run to both edges
    /// (the column fits). Wider than the cap, they stay in the centred column.
    @MainActor @Test func theSkeletonUsesTheReadableColumnWhereOneFits() throws {
        let cap = WorkDetailPresentation.skeletonColumnMaxWidth
        let slack = Int(2 * renderScale)
        let fitted = try drawnXRange(WorkDetailSkeleton(), width: cap)
        #expect(fitted.min <= slack)
        #expect(fitted.max >= Int(cap * renderScale) - 1 - slack)

        let wide: CGFloat = 960
        let clamped = try drawnXRange(WorkDetailSkeleton(), width: wide)
        let inset = Int(((wide - cap) / 2) * renderScale)
        let last = Int(wide * renderScale) - 1
        #expect(clamped.min >= inset - slack)
        #expect(clamped.max <= last - inset + slack)
        #expect(clamped.min <= inset + slack)
        #expect(clamped.max >= last - inset - slack)
    }

    /// The handoff's scroll view clips. It does not scroll: that offset is not
    /// the page's list, so a drag would be discarded when the work arrives.
    @MainActor @Test func theDecorativeSkeletonDoesNotScroll() async throws {
        let host = try SweepWindow(
            root: AnyView(
                LoadingHandoff(
                    phase: .loading,
                    sectionName: "Work",
                    skeleton: { Color.clear.frame(height: 4_000) },
                    content: { Color.clear },
                    failure: { EmptyView() },
                    empty: { EmptyView() }
                )
                .environment(ThemeManager())
            ),
            size: CGSize(width: 393, height: 400)
        )
        defer { host.close() }
        var scrolls: [UIScrollView] = []
        for _ in 0..<50 where scrolls.isEmpty {
            try await Task.sleep(for: .milliseconds(40))
            scrolls = scrollViews(in: host.window).filter { $0.contentSize.height > $0.bounds.height + 1 }
        }
        let found = try #require(scrolls.first)
        #expect(!found.isScrollEnabled)
        #expect(scrolls.allSatisfy { !$0.isScrollEnabled })
    }

    /// Pacing can clear on the same turn the load resolves. The line that was
    /// up stays up for the fade; it does not snap back to the placeholder.
    @MainActor @Test func theWaitingLineHoldsWhenPacingEndsOnTheResolvingTurn() async throws {
        let seen = SkeletonProbeReadings()
        let model = WaitingLineFlip()
        let host = try SweepWindow(
            root: AnyView(WaitingLineFlipHost(model: model, seen: seen)),
            size: CGSize(width: 393, height: 400)
        )
        defer { host.close() }
        for _ in 0..<50 where seen.lineOpacity != 1 {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(seen.lineOpacity == 1)
        #expect(!seen.pulseFrozen)
        model.phase = .loaded
        model.waiting = false
        // `pulseFrozen` flips on the first fade frame, which is the frame that
        // used to put the placeholder back.
        for _ in 0..<40 where !seen.pulseFrozen {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(seen.pulseFrozen)
        #expect(seen.lineOpacity == 1)
    }

    private var contentWidth: CGFloat { 361 }

    @MainActor private func expectSameHeight(
        _ skeleton: some View, _ real: some View, size: DynamicTypeSize,
        realWidth: CGFloat? = nil, _ name: String
    ) {
        let placeholder = height(skeleton, size: size)
        let page = height(real, size: size, width: realWidth)
        #expect(placeholder > 0)
        #expect(abs(placeholder - page) <= 1, "\(name) at \(size): \(placeholder) against \(page)")
    }

    /// The height a `List` row or a scroll view gives the view: its own. Neither
    /// offers a height, and the stats card's column rules fill any that is offered.
    @MainActor private func height(_ view: some View, size: DynamicTypeSize, width: CGFloat? = nil) -> CGFloat {
        let host = UIHostingController(rootView: view
            .fixedSize(horizontal: false, vertical: true)
            .environment(ThemeManager())
            .environment(AppRouter())
            .environment(DownloadQueue())
            .dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width ?? contentWidth, height: 10_000)).height
    }

    /// A phone's own scale.
    private var renderScale: CGFloat { 3 }

    /// Any pixel past the faint edge antialiasing leaves beside a rounded bar.
    private func isDrawn(_ row: Data) -> Bool {
        stride(from: row.startIndex + 3, to: row.endIndex, by: 4).contains { row[$0] > 8 }
    }

    /// The view's RGBA pixels, one `Data` per pixel row, with the pulse held at rest.
    /// Leftmost and rightmost drawn pixel, in renderer pixels.
    @MainActor private func drawnXRange(_ view: some View, width: CGFloat) throws -> (min: Int, max: Int) {
        let rows = try pixelRows(view, waiting: 0, size: .large, width: width)
        var minX = Int.max
        var maxX = Int.min
        for row in rows {
            let pixels = row.count / 4
            for x in 0..<pixels where row[row.startIndex + x * 4 + 3] > 8 {
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        try #require(minX <= maxX)
        return (minX, maxX)
    }

    @MainActor private func pixelRows(
        _ view: some View, waiting: Double, size: DynamicTypeSize, width: CGFloat? = nil
    ) throws -> [Data] {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let content = view
            // Leading, so a column the skeleton forgot to centre stays at the
            // left edge and the wide-screen check can see it.
            .frame(width: width ?? contentWidth, alignment: .leading)
            .environment(\.skeletonWaitingLine, SkeletonWaitingLineState(opacity: waiting, fadeDuration: nil))
            .environment(\.skeletonPulseClock, SkeletonPulseClock(
                startedAt: now, now: now, frozen: true, reduceMotion: true
            ))
            .environment(ThemeManager())
            .dynamicTypeSize(size)
        let renderer = ImageRenderer(content: content)
        renderer.scale = renderScale
        // ImageRenderer's first pass can be blank.
        _ = renderer.cgImage
        return try rgbaRows(try #require(renderer.cgImage))
    }

    private func rgbaRows(_ image: CGImage) throws -> [Data] {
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
        let rowLength = image.width * 4
        return (0..<image.height).map { Data(bytes[$0 * rowLength ..< ($0 + 1) * rowLength]) }
    }
}

@MainActor
private final class SkeletonProbeReadings {
    var handoffTop: CGFloat?
    var skeletonTop: CGFloat?
    var lineOpacity: Double?
    var pulseFrozen = false
}

/// Flips the load and the pacing flag together, the way one turn can.
@MainActor
@Observable
private final class WaitingLineFlip {
    var phase: LoadingHandoffPhase = .loading
    var waiting = true
}

private struct WaitingLineFlipHost: View {
    var model: WaitingLineFlip
    let seen: SkeletonProbeReadings

    var body: some View {
        LoadingHandoff(
            phase: model.phase,
            sectionName: "Work",
            waitingOnAO3: model.waiting,
            skeleton: { SkeletonHandoffProbe(seen: seen) },
            content: { Color.clear },
            failure: { EmptyView() },
            empty: { EmptyView() }
        )
        .environment(ThemeManager())
    }
}

private struct SkeletonProbeSample: Equatable {
    var frozen: Bool
    var opacity: Double
}

/// Stands where a screen's skeleton does and records what the handoff gives it.
private struct SkeletonHandoffProbe: View {
    let seen: SkeletonProbeReadings
    @Environment(\.skeletonWaitingLine) private var line
    @Environment(\.skeletonPulseClock) private var clock

    var body: some View {
        Color.clear
            .frame(height: 100)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { seen.skeletonTop = $0 }
            .onChange(of: SkeletonProbeSample(
                frozen: clock?.frozen ?? false, opacity: line?.opacity ?? 0
            ), initial: true) { _, sample in
                seen.pulseFrozen = sample.frozen
                seen.lineOpacity = sample.opacity
            }
    }
}

@MainActor
private func scrollViews(in view: UIView) -> [UIScrollView] {
    var found: [UIScrollView] = []
    if let scroll = view as? UIScrollView { found.append(scroll) }
    for subview in view.subviews {
        found.append(contentsOf: scrollViews(in: subview))
    }
    return found
}
#endif
