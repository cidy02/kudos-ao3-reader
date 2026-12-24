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
        let plain = try drawnRows(waiting: 0, size: size)
        let held = try drawnRows(waiting: 1, size: size)
        let slot = height(WorkDetailSkeletonKicker(), size: size)
        let top = WorkDetailPresentation.headingTopInset

        let first = try #require(plain.firstIndex { row in row.contains { $0 > 8 } })
        #expect(CGFloat(first) >= top)
        #expect(CGFloat(first) < top + slot / 2)

        // The line is drawn, it stays inside its slot, and every row under it is
        // the same pixels.
        #expect(plain.count == held.count)
        let slotEnd = Int((top + slot).rounded(.up))
        #expect(plain.prefix(slotEnd) != held.prefix(slotEnd))
        #expect(plain.dropFirst(slotEnd) == held.dropFirst(slotEnd))
        #expect(height(Text("Waiting on AO3…").font(.footnote).lineLimit(1), size: size) <= slot)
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

    @MainActor private func height(_ view: some View, size: DynamicTypeSize, width: CGFloat? = nil) -> CGFloat {
        let host = UIHostingController(rootView: view
            .environment(ThemeManager())
            .environment(AppRouter())
            .environment(DownloadQueue())
            .dynamicTypeSize(size))
        return host.sizeThatFits(in: CGSize(width: width ?? contentWidth, height: 10_000)).height
    }

    /// The skeleton's alpha, one array per point row, with the pulse held at rest.
    @MainActor private func drawnRows(waiting: Double, size: DynamicTypeSize) throws -> [[UInt8]] {
        let now = Date(timeIntervalSinceReferenceDate: 10_000)
        let content = WorkDetailSkeleton()
            .frame(width: contentWidth)
            .environment(\.skeletonWaitingLine, SkeletonWaitingLineState(opacity: waiting, fadeDuration: nil))
            .environment(\.skeletonPulseClock, SkeletonPulseClock(
                startedAt: now, now: now, frozen: true, reduceMotion: true
            ))
            .environment(ThemeManager())
            .dynamicTypeSize(size)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 1
        // ImageRenderer's first pass can be blank.
        _ = renderer.cgImage
        let image = try #require(renderer.cgImage)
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
        return (0..<image.height).map { row in
            (0..<image.width).map { bytes[(row * image.width + $0) * 4 + 3] }
        }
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
