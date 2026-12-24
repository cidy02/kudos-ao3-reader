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
        let slotEnd = top + slot
        let title = try #require(plain.indices.dropFirst(slotEnd).first { isDrawn(plain[$0]) })
        let lineShows = plain.prefix(slotEnd) != held.prefix(slotEnd)
        let lineLeavesSlot = held[slotEnd ..< title].contains(where: isDrawn)
        let rowsBelowMatch = plain.dropFirst(title) == held.dropFirst(title)
        #expect(plain.count == held.count)
        #expect(title > slotEnd)
        #expect(lineShows)
        #expect(!lineLeavesSlot)
        #expect(rowsBelowMatch)
        #expect(line <= slot)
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
    @MainActor private func pixelRows(
        _ view: some View, waiting: Double, size: DynamicTypeSize
    ) throws -> [Data] {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let content = view
            .frame(width: contentWidth)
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
}

/// Stands where a screen's skeleton does and records what the handoff gives it.
private struct SkeletonHandoffProbe: View {
    let seen: SkeletonProbeReadings
    @Environment(\.skeletonWaitingLine) private var line

    var body: some View {
        Color.clear
            .frame(height: 100)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { seen.skeletonTop = $0 }
            .onChange(of: line?.opacity, initial: true) { _, opacity in seen.lineOpacity = opacity }
    }
}
#endif
