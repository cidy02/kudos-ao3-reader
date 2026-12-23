import Foundation
import SwiftData
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Kudos

#if os(iOS)
/// The Resume button as hosted. `width` and `height` are the button, not the card.
private struct HostedResumeButton {
    var frame: CGRect
    var width: CGFloat { frame.width }
    var height: CGFloat { frame.height }
}
#endif

/// T-477: bar widths (I-15), read / current / posted / unposted, and the
/// chapter-length cache dropping a record when the file changes.
struct ChapterBarsTests {
    @Test func oneSevenAndFortyBarsKeepTheirWidthUntilTheLineIsFull() {
        let one = ChapterBarGeometry.metrics(count: 1, availableWidth: 400, nominalWidth: 6, gap: 2)
        #expect(one.width == 6)
        #expect(one.radius == 3)

        let seven = ChapterBarGeometry.metrics(count: 7, availableWidth: 400, nominalWidth: 6, gap: 2)
        #expect(seven.width == 6)
        #expect(seven.gap == 2)
        #expect(seven.radius == 3)

        // 40 × 6 + 39 × 2 = 318, which still fits in 400.
        let forty = ChapterBarGeometry.metrics(count: 40, availableWidth: 400, nominalWidth: 6, gap: 2)
        #expect(forty.width == 6)
        #expect(forty.gap == 2)
        #expect(forty.radius == min(3, forty.width / 2))

        let cramped = ChapterBarGeometry.metrics(count: 40, availableWidth: 120, nominalWidth: 6, gap: 2)
        #expect(cramped.width < 6)
        #expect(cramped.gap == 2)
        #expect(cramped.radius == min(3, cramped.width / 2))

        let card = ChapterBarGeometry.metrics(count: 7, availableWidth: 800, nominalWidth: 14, gap: 4)
        #expect(card.width == 14)
        #expect(card.gap == 4)
        #expect(card.radius == 3)
    }

    @Test func barsMarkReadCurrentUnreadAndUnposted() {
        let oneRead = ChapterBarGeometry.items(planned: nil, posted: 1, progress: 1, weights: nil)
        #expect(oneRead == [ChapterBarItem(role: .read, weight: 1)])

        let oneCurrent = ChapterBarGeometry.items(planned: nil, posted: 1, progress: 0.4, weights: nil)
        #expect(oneCurrent == [ChapterBarItem(role: .current(fill: 0.4), weight: 1)])

        let oneUnread = ChapterBarGeometry.items(planned: nil, posted: 1, progress: nil, weights: nil)
        #expect(oneUnread == [ChapterBarItem(role: .postedUnread, weight: 1)])

        let seven = ChapterBarGeometry.items(planned: 7, posted: 5, progress: 0.5, weights: nil)
        #expect(seven.map(\.role) == [
            .read, .read, .current(fill: 0.5), .postedUnread, .postedUnread, .notPosted, .notPosted
        ])

        let forty = ChapterBarGeometry.items(planned: 40, posted: 10, progress: nil, weights: nil)
        #expect(forty.count == 40)
        #expect(forty.prefix(10).allSatisfy { $0.role == .postedUnread })
        #expect(forty.dropFirst(10).allSatisfy { $0.role == .notPosted })
    }

    @Test func newChaptersAreMarkedAndLengthsSetTheHeights() {
        let fresh = ChapterBarGeometry.items(
            planned: 7, posted: 5, progress: 0.5, weights: nil, newChapterCount: 2
        )
        #expect(fresh[3].role == .newChapter)
        #expect(fresh[4].role == .newChapter)
        #expect(fresh[0].role == .read)
        #expect(fresh[5].role == .notPosted)

        let sized = ChapterBarGeometry.items(
            planned: 3, posted: 2, progress: nil, weights: [1, 3]
        )
        #expect(sized.map(\.weight) == [1, 3, 2])
        #expect(sized.map(\.role) == [.postedUnread, .postedUnread, .notPosted])
    }

    @Test func progressLabelNamesTheChapterAndThePercent() {
        #expect(ChapterBarGeometry.progressLabel(chapters: "12/20", progress: 0.58, isFinished: false) == "Ch 7 · 58%")
        #expect(ChapterBarGeometry.progressLabel(chapters: "12/20", progress: 0, isFinished: false) == nil)
        #expect(ChapterBarGeometry.progressLabel(chapters: "12/20", progress: nil, isFinished: true) == "Ch 12 · 100%")
    }

    @Test func aChangedFileDropsTheCachedChapterLengths() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapter-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("work.epub")
        try Data("not an epub".utf8).write(to: file)
        let id = UUID()
        ChapterLengthCache.store(workID: id, fileURL: file, weights: [4, 9], directory: directory)
        #expect(ChapterLengthCache.weights(workID: id, fileURL: file, directory: directory) == [4, 9])

        try Data("not an epub anymore".utf8).write(to: file)
        #expect(ChapterLengthCache.weights(workID: id, fileURL: file, directory: directory) == nil)
    }

    @Test func measuredChaptersFollowTheEPUBAndANewFileMeasuresAgain() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapter-measure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.epub")
        let short = "<p>Hi.</p>"
        let long = "<p>\(String(repeating: "word ", count: 800))</p>"
        try EPUBBuilder.archive(
            metadata: .init(title: "Measured", author: "A", identifier: "measured"),
            chapters: [
                .init(title: "Chapter 1", bodyXHTML: short),
                .init(title: "Chapter 2", bodyXHTML: long)
            ]
        ).write(to: file)

        let id = UUID()
        let weights = try #require(ChapterLengthCache.weights(workID: id, fileURL: file, directory: directory))
        #expect(weights.count == 2)
        #expect(weights[1] > weights[0])

        let again = ChapterLengthCache.weights(workID: id, fileURL: file, directory: directory)
        #expect(again == weights)

        try Data("replaced".utf8).write(to: file)
        #expect(ChapterLengthCache.weights(workID: id, fileURL: file, directory: directory) == nil)
    }

    /// Word counts draw the bars; positions (what reading progress is measured in) still
    /// decide which bar is read, current or unread.
    @Test func wordCountsSetBarHeightsWhilePositionsPlaceTheReader() {
        let items = ChapterBarGeometry.items(
            planned: 4, posted: 3, progress: 0.5, weights: [1, 1, 2], heights: [100, 300, 50]
        )
        #expect(items.map(\.weight) == [100, 300, 50, 150])
        #expect(items.map(\.role) == [.read, .read, .postedUnread, .notPosted])

        let noWords = ChapterBarGeometry.items(planned: 2, posted: 2, progress: nil, weights: [2, 6])
        #expect(noWords.map(\.weight) == [2, 6])
    }

    /// The "Ch N" label counts the same measured chapters as the bars, not equal ones.
    @Test func progressLabelUsesTheMeasuredChapters() {
        #expect(ChapterBarGeometry.progressLabel(chapters: "3/3", progress: 0.5, isFinished: false) == "Ch 2 · 50%")
        #expect(
            ChapterBarGeometry.progressLabel(chapters: "3/3", progress: 0.5, isFinished: false, weights: [1, 1, 2])
                == "Ch 3 · 50%"
        )
        #expect(WorkCoverMetadata.reading(chapters: "3/3", progress: 0.5, weights: [1, 1, 2]) == "Ch 3 of 3 · 50%")
    }

    @Test func wordCountSkipsTheHeadAndTags() {
        let xhtml = "<html><head><title>Ch 1: A Long Title</title></head>"
            + "<body><h2>One</h2><p>two <em>three</em></p></body></html>"
        #expect(EPUBDocument.wordCount(ofXHTML: xhtml) == 3)
    }

    @Test func measuredChaptersCarryWordCountsAndOldRecordsMeasureAgain() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapter-words-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("book.epub")
        try EPUBBuilder.archive(
            metadata: .init(title: "Words", author: "A", identifier: "words"),
            chapters: [
                .init(title: "Chapter 1", bodyXHTML: "<p>Hi.</p>"),
                .init(title: "Chapter 2", bodyXHTML: "<p>\(String(repeating: "word ", count: 800))</p>")
            ]
        ).write(to: file)

        // A record from before word counts (positions only) measures again for lengths.
        let id = UUID()
        ChapterLengthCache.store(workID: id, fileURL: file, weights: [1, 1], directory: directory)
        #expect(ChapterLengthCache.weights(workID: id, fileURL: file, directory: directory) == [1, 1])
        let lengths = try #require(ChapterLengthCache.lengths(workID: id, fileURL: file, directory: directory))
        #expect(lengths.words.count == 2)
        #expect(lengths.words[1] - lengths.words[0] == 799)
        #expect(ChapterLengthCache.lengths(workID: id, fileURL: file, directory: directory) == lengths)
    }

    @Test func defaultTwelveOfTwentyCardIsUnchanged() {
        let layout = ChapterBarGeometry.layout(
            planned: 20,
            posted: 12,
            read: 6,
            chapterProgress: 0.22,
            scale: .card,
            availableWidth: 326
        )
        #expect(layout.bars.count == 20)
        #expect(layout.bars.prefix(6).allSatisfy { $0.role == .read })
        #expect(layout.bars[6].role == .current(fill: 0.22))
        #expect(layout.bars[7 ..< 12].allSatisfy { $0.role == .postedUnread })
        #expect(layout.bars.dropFirst(12).allSatisfy { $0.role == .notPosted })
        #expect(layout.trackFill == nil)
        #expect(!layout.showsOpenTotalDots)
        #expect(layout.chaptersPerBar == 1)
        #expect(layout.groupNote == nil)
        #expect(layout.metrics.width == CGFloat(326 - 19 * 4) / 20) // 12.5: unrounded, as before T-514

        let model = ResumeCardModel(
            coverRecipe: GeneratedCoverRecipe(id: nil, title: "The Cartographer's Daughter", author: "", fandoms: []),
            title: "The Cartographer's Daughter",
            authors: ["inkwell_moth"],
            authorIdentities: [],
            fandoms: ["Original Work"],
            rating: "T",
            categories: ["F/M"],
            warnings: [],
            completion: .inProgress,
            words: 84_210,
            kudos: 3_104,
            chapters: "12/20",
            progress: 0.58,
            chapterProgress: 0.22,
            chapterName: "Ch 7, The Salt Road",
            published: "Mar 3",
            updated: "Oct 21",
            newChapterCount: 0
        )
        let cardLayout = model.chapterBarLayout(lengths: nil)
        #expect(cardLayout.bars.count == 20)
        #expect(cardLayout.bars.prefix(6).allSatisfy { $0.role == .read })
        #expect(cardLayout.bars.dropFirst(12).allSatisfy { $0.role == .notPosted })
        #expect(!cardLayout.showsOpenTotalDots)
        #expect(cardLayout.trackFill == nil)
        #expect(model.postedLabel == "12 of 20 posted")
        #expect(model.postedShortLabel == "12 of 20")
        // Work Detail passes "Continue Reading" for an in-progress work. The short
        // form is what the pill's ViewThatFits tries when "Chapter" will not fit.
        #expect(model.detailPrimaryTitle(fallback: "Continue Reading") == "Resume Chapter 7")
        #expect(model.detailPrimaryTitle(fallback: "Continue Reading", short: true) == "Resume Ch 7")
    }

    /// The demo's shared two-chapter book never matched a 4/6 work, so its bars fell back to one
    /// height. A generated book measures one uneven chapter per posted chapter.
    @Test func demoBookForAMultiChapterWorkMeasuresOneUnevenChapterPerPostedChapter() throws {
        let work = SavedWork(title: "Winter Garden", author: "frostbitten")
        work.chapters = "4/6"
        let data = try #require(DebugLaunchRoute.chapteredEPUB(for: work))
        let url = FileManager.default.temporaryDirectory.appending(path: "demo-\(UUID().uuidString).epub")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let lengths = try EPUBDocument.storyChapterLengths(ofEPUBAt: url)
        // Each chapter's words plus its two-word "Chapter N" heading.
        #expect(lengths.words == [402, 1_102, 202, 702])
        #expect(lengths.positions.count == 4)
        work.chapters = "2/3"
        #expect(DebugLaunchRoute.chapteredEPUB(for: work) == nil)
    }

    @Test func unknownTotalDrawsPostedBarsAndThreeFadingDotsWithoutDashedBars() {
        let layout = ChapterBarModel.layout(
            chapters: "12/?",
            read: 6,
            chapterProgress: 0.22,
            progress: nil,
            weights: nil,
            scale: .card
        )
        #expect(layout.bars.count == 12)
        #expect(!layout.bars.contains { $0.role == .notPosted })
        #expect(layout.bars.prefix(6).allSatisfy { $0.role == .read })
        #expect(layout.bars[6].role == .current(fill: 0.22))
        #expect(layout.bars.dropFirst(7).allSatisfy { $0.role == .postedUnread })
        #expect(layout.showsOpenTotalDots)
        #expect(layout.trackFill == nil)
        #expect(layout.accessibilityLabel == "Chapters: 6 read, 12 posted, total not set by the author")
    }

    @Test func oneChapterWorkDrawsATrackWithNoBarsAndButtonReadsResume() {
        let card = ChapterBarModel.layout(
            chapters: "1/1",
            progress: 0.38,
            weights: nil,
            scale: .card
        )
        #expect(card.bars.isEmpty)
        #expect(card.trackFill == 0.38)
        #expect(!card.showsOpenTotalDots)
        #expect(card.accessibilityLabel == "One chapter, 38 percent read")

        let row = ChapterBarModel.layout(
            chapters: "1/1",
            progress: nil,
            weights: nil,
            newChapterCount: 1,
            scale: .row
        )
        #expect(row.bars.isEmpty)
        #expect(row.trackFill == 1)
        #expect(row.accessibilityLabel == "New work, one chapter")

        let model = ResumeCardModel(
            coverRecipe: GeneratedCoverRecipe(id: nil, title: "One-shot", author: "", fandoms: []),
            title: "One-shot",
            authors: ["wren"],
            authorIdentities: [],
            fandoms: ["Original Work"],
            rating: "G",
            categories: ["Gen"],
            warnings: [],
            completion: .complete,
            words: 4_200,
            kudos: 120,
            chapters: "1/1",
            progress: 0.38,
            chapterProgress: 0.38,
            chapterName: "Chapter 1",
            published: "Mar 3",
            updated: "Mar 3",
            newChapterCount: 0
        )
        #expect(model.detailPrimaryTitle(fallback: "Continue Reading") == "Resume")
        #expect(model.detailPrimaryTitle(fallback: "Continue Reading", short: true) == "Resume")
        #expect(model.postedLabel == "One chapter")
    }

    @Test func moreChaptersThanFitGroupIntoEqualBarsWithANote() {
        let longCard = ChapterBarGeometry.layout(
            planned: 200,
            posted: 143,
            read: 61,
            chapterProgress: 0.40,
            scale: .card,
            fit: 37
        )
        #expect(longCard.chaptersPerBar == 6)
        #expect(longCard.bars.count == 34)
        #expect(longCard.groupNote == "Each bar is 6 chapters")
        #expect(!longCard.showsOpenTotalDots)
        #expect(longCard.bars.prefix(10).allSatisfy { $0.role == .read })
        #expect(longCard.bars[10].role == .current(fill: 1.4 / 6.0))
        // Group 23 covers chapters 138..<144 (5 posted, 1 unposted) and counts as posted.
        #expect(longCard.bars[23].role == .postedUnread)
        #expect(longCard.bars.dropFirst(24).allSatisfy { $0.role == .notPosted })

        let longOpen = ChapterBarGeometry.layout(
            planned: nil,
            posted: 312,
            read: 100,
            scale: .card
        )
        #expect(longOpen.chaptersPerBar == 7)
        #expect(longOpen.bars.count == 45)
        #expect(longOpen.showsOpenTotalDots)
        #expect(!longOpen.bars.contains { $0.role == .notPosted })
        #expect(longOpen.groupNote == "Each bar is 7 chapters")

        let longRow = ChapterBarGeometry.layout(
            planned: nil,
            posted: 214,
            newChapterCount: 2,
            scale: .row,
            availableWidth: 204
        )
        #expect(longRow.chaptersPerBar == 6)
        #expect(longRow.bars.count == 36)
        #expect(longRow.showsOpenTotalDots)
        #expect(longRow.bars.last?.role == .current(fill: 0.5))
    }

    @Test func fewChaptersCapBarWidthAtTwentySevenPoints() {
        let layout = ChapterBarGeometry.layout(
            planned: 4,
            posted: 3,
            read: 1,
            chapterProgress: 0.60,
            scale: .card,
            availableWidth: 326
        )
        #expect(layout.bars.count == 4)
        #expect(layout.bars.map(\.role) == [.read, .current(fill: 0.60), .postedUnread, .notPosted])
        #expect(layout.metrics.width == 27)
    }

    @Test func unknownLengthsGiveEveryBarOneHeight() {
        let layout = ChapterBarGeometry.layout(
            planned: 20,
            posted: 12,
            read: 0,
            weights: nil,
            heights: nil,
            scale: .card
        )
        #expect(layout.bars.count == 20)
        #expect(layout.bars.allSatisfy { $0.weight == 1 })
    }

    @Test func readCountIsCappedAtPostedChapters() {
        let layout = ChapterBarGeometry.layout(
            planned: 20,
            posted: 12,
            read: 16,
            chapterProgress: 0.5,
            scale: .card
        )
        #expect(layout.bars.count == 20)
        #expect(layout.bars.prefix(12).allSatisfy { $0.role == .read })
        #expect(layout.bars.dropFirst(12).allSatisfy { $0.role == .notPosted })
        #expect(layout.accessibilityLabel == "Chapters: 12 read, 12 posted, 8 not posted yet")
    }

    @Test func voiceOverSummaryDescribesTheWholeImage() {
        let usual = ChapterBarGeometry.layout(planned: 20, posted: 12, read: 6, scale: .card)
        #expect(usual.accessibilityLabel == "Chapters: 6 read, 12 posted, 8 not posted yet")

        let openTotal = ChapterBarGeometry.layout(planned: nil, posted: 12, read: 6, scale: .card)
        #expect(openTotal.accessibilityLabel == "Chapters: 6 read, 12 posted, total not set by the author")

        let grouped = ChapterBarGeometry.layout(planned: 200, posted: 143, read: 61, scale: .card, fit: 37)
        #expect(grouped.accessibilityLabel == "Chapters: 61 read, 143 posted, 57 not posted yet. Each bar is 6 chapters")

        let rowFresh = ChapterBarGeometry.layout(planned: 30, posted: 15, newChapterCount: 3, scale: .row)
        #expect(rowFresh.accessibilityLabel == "3 new chapters, 15 posted, 15 not posted yet")

        let rowOpenFresh = ChapterBarGeometry.layout(planned: nil, posted: 5, newChapterCount: 1, scale: .row)
        #expect(rowOpenFresh.accessibilityLabel == "1 new chapter, 5 posted, total not set by the author")
    }

    /// Deletes `chapteredEPUB` from `installFixtureEPUBs` (or its early return when
    /// `-KudosFixtureDir` / `demo_work.epub` is missing) and a placeholder stays flat.
    /// Reads `KudosFixtureDir` from the defaults argument. Writing the key on
    /// `UserDefaults.standard` instead races `DebugShotRouteTests`.
    @Test func installFixtureEPUBsWritesGeneratedChaptersWhenTheFixtureBookIsMissing() throws {
        let suite = "rd-feel1-fixture-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let empty = FileManager.default.temporaryDirectory
            .appending(path: "fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: empty) }
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)

        let work = SavedWork(title: "Winter Garden", author: "frostbitten")
        work.chapters = "4/6"
        let url = work.fileURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: url) }

        try Data(repeating: 0, count: 2_048).write(to: url)
        DebugLaunchRoute.installFixtureEPUBs(in: [work], defaults: defaults)
        let missingDirectory = try EPUBDocument.storyChapterLengths(ofEPUBAt: url)
        #expect(missingDirectory.words == [402, 1_102, 202, 702])

        defaults.set(empty.path, forKey: "KudosFixtureDir")
        try Data(repeating: 0, count: 2_048).write(to: url)
        DebugLaunchRoute.installFixtureEPUBs(in: [work], defaults: defaults)
        let missingBook = try EPUBDocument.storyChapterLengths(ofEPUBAt: url)
        #expect(missingBook.words == [402, 1_102, 202, 702])
    }

    /// Deletes `?? twoChapterDemoEPUB(for:)` in `installFixtureEPUBs` and Night Market
    /// stays 2,048 zero bytes, so its bars are one height. `chapteredEPUB(for:)` stays
    /// nil at two chapters. A present `demo_work.epub` is still preferred over this book.
    @Test func twoChapterDemoWorkMeasuresUnevenChaptersWithoutAFixture() throws {
        let suite = "rd-feel1-two-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let work = SavedWork(title: "Night Market", author: "lanternlight")
        work.chapters = "2/3"
        #expect(DebugLaunchRoute.chapteredEPUB(for: work) == nil)
        #expect(DebugLaunchRoute.twoChapterDemoEPUB(for: work) != nil)
        let url = work.fileURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0, count: 2_048).write(to: url)
        DebugLaunchRoute.installFixtureEPUBs(in: [work], defaults: defaults)
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: url).words == [402, 1_102])

        let fixtureDir = FileManager.default.temporaryDirectory
            .appending(path: "fix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDir) }
        let sharedBook = Data("PK\u{3}\u{4}shared-demo-work".utf8)
        try sharedBook.write(to: fixtureDir.appendingPathComponent("demo_work.epub"))
        defaults.set(fixtureDir.path, forKey: "KudosFixtureDir")
        try Data(repeating: 0, count: 2_048).write(to: url)
        DebugLaunchRoute.installFixtureEPUBs(in: [work], defaults: defaults)
        #expect(try Data(contentsOf: url) == sharedBook)
    }

    /// Deletes `installDemoChapterBooks` from a later `seedIfRequested` (or `chapteredEPUB`
    /// from `writePlaceholder`) and Home, Library and Queues keep one-height bars.
    /// `KudosDemoLibrary` is set on a private suite. `seedIfRequested` reads that
    /// argument; `UserDefaults.standard` would race the other launch-route tests.
    @Test @MainActor func freshDemoLaunchMeasuresUnevenChaptersWithoutAFixtureDirectory() throws {
        let suite = "rd-feel1-seed-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "KudosDemoLibrary")

        let schema = Schema([
            SavedWork.self, ReadingQueue.self, SavedSearch.self, QueueSavedSearchLink.self,
            WorkCollection.self, Tag.self, ReadingSession.self
        ])
        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext
        defer {
            let seeded = (try? context.fetch(FetchDescriptor<SavedWork>())) ?? []
            for work in seeded { try? FileManager.default.removeItem(at: work.fileURL) }
        }
        DemoLibrary.seedIfRequested(in: context, defaults: defaults)
        let works = try context.fetch(FetchDescriptor<SavedWork>())
        let winter = try #require(works.first { $0.title == "Winter Garden" })
        let sodium = try #require(works.first { $0.title == "Sodium Lights" })
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: winter.fileURL).words == [402, 1_102, 202, 702])
        #expect(try sodium.fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize == 2_048)

        try Data(repeating: 0, count: 2_048).write(to: winter.fileURL)
        DemoLibrary.seedIfRequested(in: context, defaults: defaults)
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: winter.fileURL).words == [402, 1_102, 202, 702])
    }

    /// Deletes `readerEndSeed(for:)`'s last-chapter math and `shot:readerend` opens
    /// chapter 2 of the 30-chapter book for "What the River Keeps".
    @Test func readerEndSeedUsesTheLastChapterOfTheGeneratedBook() {
        let river = SavedWork(title: "What the River Keeps", author: "undertow")
        river.chapters = "30/30"
        let seed = DebugLaunchRoute.readerEndSeed(for: river)
        #expect(seed.spineIndex == 29)
        #expect(seed.locator == #"{"href":"ch30.xhtml","locations":{"progression":1.0,"totalProgression":1.0}}"#)

        let two = SavedWork(title: "Sodium Lights", author: "nine_of_wands")
        two.chapters = "2/2"
        let short = DebugLaunchRoute.readerEndSeed(for: two)
        #expect(short.spineIndex == 1)
        #expect(short.locator.contains("ch2.xhtml"))
    }

    /// Deletes `WorkDetailPresentation.completionChip`'s use of `completionStatus` and a
    /// complete import with no AO3 id shows "?" again.
    @Test func completeImportWithoutAnAO3IDShowsTheCheck() {
        let imported = SavedWork(title: "Local", author: "a", sourceURL: "file:///tmp/x.epub")
        imported.isComplete = true
        #expect(imported.ao3WorkID == nil)
        #expect(WorkDetailPresentation.completionChip(work: imported, remoteIsComplete: nil) == .complete)

        let unknown = SavedWork(title: "Undated", author: "a")
        #expect(unknown.completionStatus == .unknown)
        #expect(WorkDetailPresentation.completionChip(work: unknown, remoteIsComplete: nil) == .unknown)
        #expect(WorkDetailPresentation.completionChip(work: unknown, remoteIsComplete: true) == .complete)
        #expect(WorkDetailPresentation.completionChip(work: unknown, remoteIsComplete: false) == .inProgress)
        #expect(WorkDetailPresentation.completionChip(work: nil, remoteIsComplete: nil) == .unknown)

        let wip = SavedWork(title: "Serial", author: "a", sourceURL: "https://archiveofourown.org/works/42")
        wip.ao3WorkID = 42
        wip.isComplete = false
        #expect(WorkDetailPresentation.completionChip(work: wip, remoteIsComplete: true) == .inProgress)
    }

    /// Deletes `QueueUpNextAction.continues` (Home's queue card and the Up next card) and
    /// an unopened "2/3" work says "Resume", because `readingProgress` guesses 1/3.
    @Test func unopenedMultiChapterQueueCardSaysStart() {
        let work = SavedWork(title: "Night Market", author: "lanternlight")
        work.chapters = "2/3"
        #expect(work.hasStartedReading == false)
        #expect(work.readingProgress != nil)
        #expect(QueueUpNextAction.continues(work) == false)
        #expect(QueueUpNextAction.title(for: work) == "Start")
        #expect(QueueUpNextAction.title(for: nil) == "Start")
        work.lastReadDate = Date()
        #expect(QueueUpNextAction.continues(work))
        #expect(QueueUpNextAction.title(for: work) == "Resume")
    }

    /// Deletes the `hasStartedReading` guard in `ResumeCardModel.init(work:)` and the Up next
    /// card draws a filled Chapter 1, "Chapter 1", and "33 percent read" beside "Start".
    @Test @MainActor func unopenedMultiChapterCardDrawsNoProgress() {
        let work = SavedWork(title: "Night Market", author: "lanternlight")
        work.chapters = "2/3"
        #expect(work.readingProgress != nil)
        let model = ResumeCardModel(work: work)
        #expect(model.progress == nil)
        #expect(model.displayedChapterName == "Not started")
        #expect(model.workPercent == 0)
        #expect(model.chapterBarLayout(lengths: nil).bars.map(\.role) == [
            .postedUnread, .postedUnread, .notPosted
        ])
        work.lastReadDate = Date()
        let opened = ResumeCardModel(work: work)
        #expect(opened.progress != nil)
        #expect(opened.displayedChapterName != "Not started")
    }

    /// Deletes `startedReadingProgress` on `WorkRow`, `WorkCoverCard`, or
    /// `HomeNewChapterRow` and an unopened 2/3 work fills Chapter 1 / prints "Ch 1 · 33%".
    /// Deletes `QueueUpNextAction.title(for:)` in `ReaderEndCard.upNextButtonCopy(for:)`
    /// and macOS Up next still says "Start" for an in-progress work.
    @Test @MainActor func unopenedMultiChapterRowsCoversAndReaderEndUpNextMatchStartedState() {
        let work = SavedWork(title: "Three Chapters", author: "Author")
        work.chapters = "2/3"
        #expect(work.hasStartedReading == false)
        #expect(work.readingProgress != nil)
        #expect(work.startedReadingProgress == nil)

        #expect(WorkRow.chapterBarLayout(for: work).bars.map(\.role) == [
            .postedUnread, .postedUnread, .notPosted
        ])
        #expect(WorkRow.chapterProgressLabel(for: work) == nil)
        #expect(WorkRow.standardProgress(for: work) == nil)
        #expect(WorkCoverCard.resolvedProgress(for: work) == nil)
        #expect(HomeNewChapterRow.chapterBarLayout(for: work, newCount: 1).bars.map(\.role) == [
            .postedUnread, .newChapter, .notPosted
        ])
        let unopenedCopy = ReaderEndCard.upNextButtonCopy(for: work)
        #expect(unopenedCopy.title == "Start")
        #expect(unopenedCopy.accessibilityLabel == "Start reading Three Chapters")

        work.lastReadDate = Date()
        #expect(work.startedReadingProgress != nil)
        #expect(WorkRow.chapterBarLayout(for: work).bars.first?.role != .postedUnread)
        #expect(WorkRow.chapterProgressLabel(for: work) != nil)
        #expect(WorkRow.standardProgress(for: work) != nil)
        #expect(WorkCoverCard.resolvedProgress(for: work) != nil)
        #expect(HomeNewChapterRow.chapterBarLayout(for: work).bars.first?.role != .postedUnread)
        let startedCopy = ReaderEndCard.upNextButtonCopy(for: work)
        #expect(startedCopy.title == "Resume")
        #expect(startedCopy.accessibilityLabel == "Resume reading Three Chapters")
    }

    #if os(iOS)
    /// Deletes the detail `ViewThatFits` in `primaryLabelContent` (or its `"Resume"`
    /// compact candidate) and the narrow Resume pill wraps "Resume Chapter N" again.
    /// The accessibility-size case still has to reach that label inside the card.
    @Test @MainActor func detailResumePillStaysOneLineAndReachable() async throws {
        let model = resumeCard(chapters: "20/40", progress: 0.4, chapterName: "Chapter 20")
        let full = "Resume Chapter 20"
        let short = "Resume Ch 20"
        #expect(model.detailPrimaryTitle(fallback: "Continue Reading") == full)
        #expect(model.detailPrimaryTitle(fallback: "Continue Reading", short: true) == short)
        #expect(model.detailCompactPrimaryTitle(fallback: "Continue Reading") == "Resume")

        let traits = UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge)
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
        func textWidth(_ text: String) -> CGFloat {
            (text as NSString).size(withAttributes: [.font: font]).width
        }
        let fullWidth = textWidth(full)
        let shortWidth = textWidth(short)
        #expect(shortWidth + 8 < fullWidth)

        let wideProbe = try await hostedResumeButton(model, width: 640, height: 900, size: .xxxLarge, label: full)
        let chrome = 640 - wideProbe.width
        // Button padding and the play icon sit inside the measured button.
        let interior: CGFloat = 76
        let slot = shortWidth + (fullWidth - shortWidth) * 0.35
        let narrowCard = slot + interior + chrome
        let narrow = try await hostedResumeButton(
            model, width: narrowCard, height: 900, size: .xxxLarge, label: full
        )
        let wide = try await hostedResumeButton(
            model, width: 900, height: 900, size: .xxxLarge, label: full
        )
        // The full title does not fit this button on one line. ViewThatFits takes
        // "Resume Ch 20" instead, so the button stays as short as the wide one.
        #expect(abs(narrow.height - wide.height) < 2)
        #expect(narrow.frame.minX >= -1)
        #expect(narrow.frame.maxX <= narrowCard + 1)

        // Three circle buttons (Contents, Read Aloud, Update) on a 375 pt iPhone
        // (343 pt card) and upright Duo (320 pt card) leave no room for "Resume Ch 123".
        // ViewThatFits must try one-line "Resume" before wrapping "Resume Chapter 123".
        let updated = resumeCard(
            chapters: "123/200", progress: 0.6, chapterName: "Chapter 123", newChapterCount: 2
        )
        let updatedFull = "Resume Chapter 123"
        let wideThree = try await hostedResumeButton(
            updated, width: 640, height: 900, size: .large, label: updatedFull, onUpdate: {}
        )
        for cardWidth in [CGFloat(343), CGFloat(320)] {
            let narrowThree = try await hostedResumeButton(
                updated, width: cardWidth, height: 900, size: .large, label: updatedFull, onUpdate: {}
            )
            #expect(abs(narrowThree.height - wideThree.height) < 2)
            #expect(narrowThree.frame.minX >= -1)
            #expect(narrowThree.frame.maxX <= cardWidth + 1)
        }

        let accessible = try await hostedResumeButton(
            model, width: 320, height: 2_400, size: .accessibility5, label: full
        )
        #expect(accessible.frame.minX >= -1)
        #expect(accessible.frame.maxX <= 321)
        #expect(accessible.frame.minY >= -1)
        #expect(accessible.frame.maxY <= 2_401)
        #expect(accessible.height > 20)
    }
    #endif

    /// Deletes `isDemoOwnedEPUB(at:)`'s guard in `installFixtureEPUBs` and a debug
    /// route replaces a downloaded EPUB — including one titled like a demo sample.
    @Test func installLeavesADownloadedEPUBAndRewritesOnlyDemoOwnedFiles() throws {
        let real = SavedWork(title: "Winter Garden", author: "frostbitten")
        real.chapters = "4/6"
        let placeholder = SavedWork(title: "Ashfall", author: "TempusFugit")
        placeholder.chapters = "4/6"
        let generated = SavedWork(title: "The Long Way Down", author: "velvetstatic")
        generated.chapters = "4/6"
        let urls = [real.fileURL, placeholder.fileURL, generated.fileURL]
        for url in urls {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        }
        defer { for url in urls { try? FileManager.default.removeItem(at: url) } }

        let downloaded = Data("PK\u{3}\u{4}real-downloaded-epub".utf8) + Data(repeating: 0xAB, count: 400)
        try downloaded.write(to: real.fileURL)
        try Data(repeating: 0, count: 2_048).write(to: placeholder.fileURL)
        let original = try #require(DebugLaunchRoute.chapteredEPUB(for: generated))
        try original.write(to: generated.fileURL)
        generated.chapters = "8/8"

        DebugLaunchRoute.installFixtureEPUBs(in: [real, placeholder, generated])

        #expect(try Data(contentsOf: real.fileURL) == downloaded)
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: placeholder.fileURL).words == [
            402, 1_102, 202, 702
        ])
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: generated.fileURL).words == [
            402, 1_102, 202, 702, 602, 902, 302, 1_302
        ])
        #expect(DebugLaunchRoute.demoOwnedWorks([real, placeholder]).map(\.title) == ["Ashfall"])
    }

    /// Deletes the `shared` byte match or `urn:uuid:kudos-demo-work` OPF check in
    /// `isDemoOwnedEPUB` and a simulator previously seeded with `-KudosFixtureDir`
    /// keeps the flat 2-chapter `demo_work.epub` and blocks `shot:readerchapterendnote`.
    @Test func installUpgradesPreviouslySeededDemoWorkEPUBAndEndNoteShot() throws {
        let suite = "rd-feel1-upgrade-demo-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let fixtureDir = FileManager.default.temporaryDirectory
            .appending(path: "fix-upgrade-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixtureDir) }

        let customFixture = Data("PK\u{3}\u{4}custom-fixture-demo-work".utf8)
        try customFixture.write(to: fixtureDir.appendingPathComponent("demo_work.epub"))
        defaults.set(fixtureDir.path, forKey: "KudosFixtureDir")

        let seededWithCustom = SavedWork(title: "Winter Garden", author: "frostbitten")
        seededWithCustom.chapters = "4/6"
        let river = SavedWork(title: "What the River Keeps", author: "saltmarsh")
        river.chapters = "2/2"
        let seededWithoutDir = SavedWork(title: "Ashfall", author: "TempusFugit")
        seededWithoutDir.chapters = "4/6"
        let real = SavedWork(title: "Real Book", author: "real")
        real.chapters = "4/6"

        let works = [seededWithCustom, river, seededWithoutDir, real]
        for work in works {
            try FileManager.default.createDirectory(
                at: work.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        }
        defer { for work in works { try? FileManager.default.removeItem(at: work.fileURL) } }

        let bundledDemoWork = try EPUBBuilder.archive(
            metadata: .init(title: "Sodium Lights", author: "nine_of_wands", identifier: "urn:uuid:kudos-demo-work"),
            chapters: [
                .init(title: "Chapter 1", bodyXHTML: "<p>One.</p>"),
                .init(title: "Chapter 2", bodyXHTML: "<p>Two.</p>")
            ]
        )
        let downloaded = Data("PK\u{3}\u{4}real-downloaded-epub".utf8) + Data(repeating: 0xCD, count: 300)

        try customFixture.write(to: seededWithCustom.fileURL)
        try customFixture.write(to: river.fileURL)
        try bundledDemoWork.write(to: seededWithoutDir.fileURL)
        try downloaded.write(to: real.fileURL)

        #expect(
            DebugLaunchRoute.demoOwnedWorks(works, defaults: defaults).map(\.title)
                == ["Winter Garden", "What the River Keeps", "Ashfall"]
        )

        defaults.set("shot:readerchapterendnote", forKey: "KudosDebugRoute")
        DebugLaunchRoute.installFixtureEPUBs(in: [seededWithCustom, river, real], defaults: defaults)
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: seededWithCustom.fileURL).words == [
            402, 1_102, 202, 702
        ])
        let riverData = try Data(contentsOf: river.fileURL)
        #expect(riverData.range(of: Data("chapter-end-note-shot".utf8)) != nil)
        #expect(try Data(contentsOf: real.fileURL) == downloaded)

        // Even without -KudosFixtureDir, a file carrying urn:uuid:kudos-demo-work upgrades.
        defaults.removeObject(forKey: "KudosFixtureDir")
        defaults.removeObject(forKey: "KudosDebugRoute")
        DebugLaunchRoute.installFixtureEPUBs(in: [seededWithoutDir, real], defaults: defaults)
        #expect(try EPUBDocument.storyChapterLengths(ofEPUBAt: seededWithoutDir.fileURL).words == [
            402, 1_102, 202, 702
        ])
        #expect(try Data(contentsOf: real.fileURL) == downloaded)
    }

    #if os(iOS)
    /// Hosts the real Work Detail card in `SweepWindow` (which enables simulator
    /// accessibility automation and locks the window frame to the requested size)
    /// and returns the Resume button's frame. The spoken label stays "Resume Chapter N"
    /// even when the pill draws "Resume Ch N" or "Resume", so height is what shows a wrap.
    @MainActor
    private func hostedResumeButton(
        _ model: ResumeCardModel,
        width: CGFloat,
        height: CGFloat,
        size: DynamicTypeSize,
        label: String,
        onUpdate: (() -> Void)? = nil
    ) async throws -> HostedResumeButton {
        let suite = "rd-feel1-resume-pill-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let card = WorkResumeCard(
            model: model,
            localWork: nil,
            variant: .detail,
            primaryLabel: "Continue Reading",
            isInteractive: true,
            onPrimary: {},
            onReadAloud: {},
            onContents: {},
            onUpdate: onUpdate
        )
        .environment(AppRouter(writingStateStore: WritingTabStateStore(defaults: defaults)))
        .environment(DownloadQueue())
        .environment(ThemeManager())
        .environment(\.dynamicTypeSize, size)
        .frame(width: width, height: height, alignment: .top)

        let host = try SweepWindow(root: AnyView(card), size: CGSize(width: width, height: height))
        defer { host.close() }
        host.window.rootViewController?.traitOverrides.preferredContentSizeCategory = contentSizeCategory(size)
        host.window.layoutIfNeeded()

        let frames = try await host.frames(of: [label], scrolling: false)
        let frame = try #require(frames[label], "No Resume button labeled \(label)")
        return HostedResumeButton(frame: frame)
    }

    private func contentSizeCategory(_ size: DynamicTypeSize) -> UIContentSizeCategory {
        return switch size {
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        default: .large
        }
    }
    #endif

    /// Deletes the "Read" / "Opening…" guard in `detailPrimaryTitle` and a finished or
    /// busy Work Detail pill says "Resume Chapter N". Deletes the `short` or compact
    /// branch and narrow pills lose their one-line fallbacks.
    @Test func detailPillKeepsReadAndOpeningAndShortensALongResume() {
        let reading = resumeCard(chapters: "12/20", progress: 0.58, chapterName: "Ch 7, The Salt Road")
        #expect(reading.detailPrimaryTitle(fallback: "Continue Reading") == "Resume Chapter 7")
        #expect(reading.detailPrimaryTitle(fallback: "Continue Reading", short: true) == "Resume Ch 7")
        #expect(reading.detailCompactPrimaryTitle(fallback: "Continue Reading") == "Resume")
        #expect(reading.detailPrimaryTitle(fallback: "Read") == "Read")
        #expect(reading.detailPrimaryTitle(fallback: "Read", short: true) == "Read")
        #expect(reading.detailCompactPrimaryTitle(fallback: "Read") == nil)
        #expect(reading.detailPrimaryTitle(fallback: "Opening…") == "Opening…")
        #expect(reading.detailPrimaryTitle(fallback: "Opening…", short: true) == "Opening…")
        #expect(reading.detailCompactPrimaryTitle(fallback: "Opening…") == nil)

        let unread = resumeCard(chapters: "4/6", progress: nil, chapterName: nil)
        #expect(unread.detailPrimaryTitle(fallback: "Continue Reading") == "Continue Reading")
        #expect(unread.detailPrimaryTitle(fallback: "Continue Reading", short: true) == "Continue Reading")
        #expect(unread.detailCompactPrimaryTitle(fallback: "Continue Reading") == nil)

        let one = resumeCard(chapters: "1/1", progress: 0.38, chapterName: "Chapter 1")
        #expect(one.isOneChapter)
        #expect(one.detailPrimaryTitle(fallback: "Continue Reading") == "Resume")
        #expect(one.detailPrimaryTitle(fallback: "Continue Reading", short: true) == "Resume")
        #expect(one.detailCompactPrimaryTitle(fallback: "Continue Reading") == nil)
        #expect(one.detailPrimaryTitle(fallback: "Read") == "Read")
    }

    private func resumeCard(
        chapters: String,
        progress: Double?,
        chapterName: String?,
        newChapterCount: Int = 0
    ) -> ResumeCardModel {
        ResumeCardModel(
            coverRecipe: GeneratedCoverRecipe(id: nil, title: "Card", author: "", fandoms: []),
            title: "Card",
            authors: ["wren"],
            authorIdentities: [],
            fandoms: ["Original Work"],
            rating: "T",
            categories: ["Gen"],
            warnings: [],
            completion: .inProgress,
            words: 1_000,
            kudos: 10,
            chapters: chapters,
            progress: progress,
            chapterProgress: nil,
            chapterName: chapterName,
            published: "Mar 3",
            updated: "Oct 21",
            newChapterCount: newChapterCount
        )
    }
}
