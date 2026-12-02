import SwiftUI

/// The pieces the Subscriptions boards (canvas page "Subscriptions": Subs-Main,
/// Subs-MainMail, Subs-Works, Subs-Cold) draw every row and header from, shared by
/// Waiting, Following, Tidy up and Home's Subscriptions section (T-597).

/// What a row is about. The boards colour each kind: a work in the app colour
/// ("The Work row uses Home's red"), a series blue, an author purple, a tag green.
enum SubscriptionKind: CaseIterable, Equatable {
    case work, series, author, tag, other

    init(_ source: SubscriptionUpdate.Source) {
        switch source {
        case .work: self = .work
        case .series: self = .series
        case .author: self = .author
        case .tag: self = .tag
        case .unknown: self = .other
        }
    }

    var word: String {
        switch self {
        case .work: "Work"
        case .series: "Series"
        case .author: "Author"
        case .tag: "Tag"
        case .other: "Update"
        }
    }

    /// "3 works", "1 series", "2 tags": the mix bar's legend.
    func counted(_ count: Int) -> String {
        let noun: String = switch self {
        case .work: count == 1 ? "work" : "works"
        case .series: "series"
        case .author: count == 1 ? "author" : "authors"
        case .tag: count == 1 ? "tag" : "tags"
        case .other: count == 1 ? "update" : "updates"
        }
        return "\(count.formatted()) \(noun)"
    }

    /// The board's colour for every kind but a work, which takes the app colour.
    var boardColour: Color? {
        switch self {
        case .work: nil
        case .series: Color(red: 0x1E / 255, green: 0x63 / 255, blue: 0xC8 / 255)
        case .author: Color(red: 0x7B / 255, green: 0x3F / 255, blue: 0xA0 / 255)
        case .tag: Color(red: 0x2F / 255, green: 0x7A / 255, blue: 0x4A / 255)
        case .other: Color(red: 0x6C / 255, green: 0x6C / 255, blue: 0x70 / 255)
        }
    }

    /// The colour as text, a dot or a line on `page`: the board's colour where it
    /// already reads at 4.5:1, a step of it that does where it would not (purple on
    /// Dark and OLED). A work uses the app's accent ink, held to the same line: a
    /// custom accent can be white.
    func ink(accentInk: Color, on page: Color) -> Color {
        (boardColour ?? accentInk).legible(on: page)
    }
}

/// The mix bar's counts, in the boards' order, zero kinds left out.
enum SubscriptionMix {
    static func counts(_ updates: [SubscriptionUpdate]) -> [(kind: SubscriptionKind, count: Int)] {
        let kinds = updates.map { SubscriptionKind($0.source) }
        return SubscriptionKind.allCases.compactMap { kind in
            let count = kinds.filter { $0 == kind }.count
            return count > 0 ? (kind, count) : nil
        }
    }

    static func spokenLabel(_ counts: [(kind: SubscriptionKind, count: Int)]) -> String {
        "What is waiting: " + counts.map { $0.kind.counted($0.count) }.joined(separator: ", ") + "."
    }
}

/// What the reader's own copy says about a followed work: where they are in it
/// and its four symbols. Built from the library, never from AO3, so a row for a
/// work that is not saved simply has none of it. Only a copy with a book on the
/// device or a reading history counts: a queue entry with no download says nothing
/// about the reader.
struct SubscriptionLibraryFacts: Equatable {
    /// The reader has opened it (or marked it finished).
    var hasStarted: Bool
    /// The chapter the reader is in, counted in the copy they have: 0 before they
    /// start, the copy's last chapter once finished, nil when the copy's own chapter
    /// lengths are not recorded. Weighted by those lengths (word counts read from the
    /// book), never by equal shares: a long first chapter keeps the reader in it.
    var readingChapter: Int?
    /// 0…1 through the copy they have.
    var progress: Double
    var isFinished: Bool
    /// Chapters in the reader's copy, from the book itself (0 when not recorded),
    /// and AO3's count as the library last saw it.
    var copyChapters: Int
    var postedChapters: Int
    var rating: String
    var categories: [String]
    var warnings: [String]
    var completion: WorkCompletionStatus
    var fandom: String?

    @MainActor init(work: SavedWork) {
        let started = work.hasStartedReading || work.isFinished
        // The book's own chapters: `knownChapterCount` and `chapters` both move with AO3.
        let lengths = work.chapterWordCounts.filter { $0 > 0 }
        let copy = lengths.count
        let progress = work.isFinished ? 1 : (started ? (work.readingProgress.map { min(max($0, 0), 1) } ?? 0) : 0)
        hasStarted = started
        isFinished = work.isFinished
        copyChapters = copy
        postedChapters = work.postedChapterCount
        self.progress = progress
        if !started {
            readingChapter = 0
        } else if copy > 0 {
            readingChapter = work.isFinished
                ? copy
                : ChapterBarGeometry.readingChapter(posted: copy, progress: progress, weights: lengths.map(Double.init))
        } else {
            readingChapter = nil
        }
        rating = work.rating
        categories = work.workCategories
        warnings = work.workWarnings
        completion = work.completionStatus
        fandom = work.workFandoms.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    init(
        hasStarted: Bool = true, readingChapter: Int?, progress: Double, isFinished: Bool = false,
        copyChapters: Int, postedChapters: Int? = nil,
        rating: String = "", categories: [String] = [], warnings: [String] = [],
        completion: WorkCompletionStatus = .unknown, fandom: String? = nil
    ) {
        self.hasStarted = hasStarted
        self.readingChapter = readingChapter
        self.progress = progress
        self.isFinished = isFinished
        self.copyChapters = copyChapters
        self.postedChapters = postedChapters ?? copyChapters
        self.rating = rating
        self.categories = categories
        self.warnings = warnings
        self.completion = completion
        self.fandom = fandom
    }

    /// One saved copy per AO3 work, for `ids` only: the one read most recently, then
    /// one with any reading at all, then a fixed order, so the pick never depends on
    /// fetch order.
    @MainActor static func index(_ works: [SavedWork], ids: Set<Int>) -> [Int: SubscriptionLibraryFacts] {
        guard !ids.isEmpty else { return [:] }
        var best: [Int: SavedWork] = [:]
        for work in works where !work.isPendingDeletion {
            guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL), ids.contains(id),
                  work.hasEPUB || work.hasStartedReading || work.isFinished else { continue }
            if let kept = best[id], !isBetter(work, than: kept) { continue }
            best[id] = work
        }
        return best.mapValues { SubscriptionLibraryFacts(work: $0) }
    }

    @MainActor private static func isBetter(_ work: SavedWork, than kept: SavedWork) -> Bool {
        let read = work.lastReadDate ?? .distantPast, keptRead = kept.lastReadDate ?? .distantPast
        if read != keptRead { return read > keptRead }
        if work.isFinished != kept.isFinished { return work.isFinished }
        if work.hasStartedReading != kept.hasStartedReading { return work.hasStartedReading }
        return work.id.uuidString < kept.id.uuidString
    }

    /// AO3's count: the row's own when it has one (a fresh scan can be lower: chapters
    /// get deleted), else the library's.
    private func total(_ posted: Int?) -> Int { posted ?? max(postedChapters, copyChapters) }

    /// "15/20": the chapter the reader is in over AO3's count. "—/20" when where they
    /// are in chapters is not known.
    func gutter(posted: Int?) -> String {
        let total = total(posted)
        guard total > 0 else { return "—" }
        guard let readingChapter else { return "—/\(total)" }
        return "\(min(readingChapter, total))/\(total)"
    }

    /// The line's fill: how far through the copy, against AO3's newer count, so
    /// chapters the copy does not have show as unread line.
    func railProgress(posted: Int?) -> Double {
        let total = total(posted)
        guard copyChapters > 0, total > 0, total != copyChapters else { return progress }
        return min(progress * Double(copyChapters) / Double(total), 1)
    }

    /// Chapters AO3 has that the reader's copy does not.
    func newSinceCopy(posted: Int?) -> Int {
        guard copyChapters > 0 else { return 0 }
        return max(total(posted) - copyChapters, 0)
    }

    var hasSymbols: Bool { !rating.isEmpty }

    /// The gutter in words, for VoiceOver and for large text, where the gutter is
    /// gone. Without a copy nothing is said about the reader: only AO3's count.
    static func spokenChapters(library: SubscriptionLibraryFacts?, posted: Int?) -> String {
        let total = posted ?? library.map { max($0.postedChapters, $0.copyChapters) } ?? 0
        guard total > 0 else { return "Chapters not known" }
        let posted = total == 1 ? "1 chapter posted" : "\(total.formatted()) chapters posted"
        guard let library, let chapter = library.readingChapter else { return posted }
        if chapter == 0 { return "Not started, \(total.formatted()) posted" }
        return "Chapter \(min(chapter, total).formatted()) of \(total.formatted())"
    }
}

/// The 40 pt column at the leading edge of every row: a time, or the chapter the
/// reader is in over the chapters posted. Gone at accessibility sizes, where
/// the row puts the value in its text instead.
struct SubscriptionGutterText: View {
    let text: String
    var spoken: String?

    var body: some View {
        Text(text)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondaryInk)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 40, alignment: .trailing)
            .padding(.top, 13)
            .accessibilityLabel(spoken ?? text)
    }
}

/// The 14 pt line beside each row: a track, filled in the row's colour as far
/// as the reader has read, with a ring where they are. A hedged row (the work
/// is AO3's but what changed is not) draws a grey ring and no fill, which is the
/// one distinction the old timeline dot carried.
struct SubscriptionProgressRail: View {
    var progress: Double
    var colour: Color
    var isHedged = false
    /// The board leaves 10 pt above the track and below it.
    static let inset: CGFloat = 10

    @Environment(ThemeManager.self) private var theme

    var body: some View {
        GeometryReader { geo in
            let x = geo.size.width / 2
            let length = max(geo.size.height - Self.inset * 2, 0)
            let fraction = isHedged ? 0 : min(max(progress, 0), 1)
            Capsule()
                .fill(theme.appTheme.threadSpine)
                .frame(width: 3, height: length)
                .position(x: x, y: Self.inset + length / 2)
            if fraction > 0 {
                Capsule()
                    .fill(colour)
                    .frame(width: 3, height: length * fraction)
                    .position(x: x, y: Self.inset + length * fraction / 2)
            }
            Circle()
                .fill(theme.appTheme.contentBackdrop)
                .overlay(Circle().strokeBorder(isHedged ? Color.secondary : colour, lineWidth: 3))
                .frame(width: 11, height: 11)
                .position(x: x, y: Self.inset + length * fraction)
        }
        .frame(width: 14)
        .accessibilityHidden(true)
    }
}

/// A section's heading: 20 pt bold, its count at the far edge (the boards'
/// "Ready to read   3", "Still going   12").
struct SubscriptionSectionHeader: View {
    let title: String
    var count: Int?
    var countText: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let shown = countText ?? count.map({ $0.formatted() }) {
                Text(shown)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondaryInk)
            }
        }
        .textCase(nil)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The top of Waiting: where the updates come from, how many are waiting, how
/// many follows, and a quiet capsule to check the rest.
struct SubscriptionsSummaryHeader: View {
    var caption: String?
    let headline: String
    var detail: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var notes: [String] = []

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 1) {
                    if let caption {
                        Text(caption)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(headline)
                        .font(.title.bold())
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                if let actionTitle {
                    Button(actionTitle) { action?() }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 32)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                        .buttonStyle(.plain)
                        .minimumHitTarget(44)
                        .disabled(action == nil)
                }
            }
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The bar under the count: one segment per kind, as wide as its share, and a
/// legend under it. One VoiceOver stop that reads the counts.
struct SubscriptionMixBar: View {
    let counts: [(kind: SubscriptionKind, count: Int)]

    @Environment(ThemeManager.self) private var theme
    @Environment(\.accentInk) private var accentInk

    var body: some View {
        let total = max(counts.reduce(0) { $0 + $1.count }, 1)
        let page = theme.appTheme.contentBackdrop
        VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geo in
                let gaps = CGFloat(max(counts.count - 1, 0)) * 2
                let width = max(geo.size.width - gaps, 0)
                HStack(spacing: 2) {
                    ForEach(counts, id: \.kind) { entry in
                        Rectangle()
                            .fill(entry.kind.ink(accentInk: accentInk, on: page))
                            .frame(width: width * CGFloat(entry.count) / CGFloat(total))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(Capsule())
            FlowLayout(spacing: 10, rowSpacing: 4) {
                ForEach(counts, id: \.kind) { entry in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(entry.kind.ink(accentInk: accentInk, on: page))
                            .frame(width: 7, height: 7)
                        Text(entry.kind.counted(entry.count))
                            .font(.caption)
                            .foregroundStyle(.secondaryInk)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SubscriptionMix.spokenLabel(counts))
    }
}

/// How much of the first look is done (board Subs-Cold): the checked share in the
/// app colour, the rest a quiet track.
struct SubscriptionCheckBar: View {
    let checked: Int
    let total: Int

    @Environment(ThemeManager.self) private var theme
    @Environment(\.accentInk) private var accentInk

    var body: some View {
        GeometryReader { geo in
            let fraction = total > 0 ? min(Double(checked) / Double(total), 1) : 0
            HStack(spacing: 2) {
                if fraction > 0 {
                    Rectangle()
                        .fill(SubscriptionKind.work.ink(accentInk: accentInk, on: theme.appTheme.contentBackdrop))
                        .frame(width: max((geo.size.width - 2) * fraction, 0))
                }
                Rectangle().fill(Color.primary.opacity(0.08))
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(checked.formatted()) of \(total.formatted()) follows checked")
    }
}
