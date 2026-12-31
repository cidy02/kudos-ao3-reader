import Foundation
import SwiftUI

/// The pure decisions behind artboards 1h / Queue details, kept out of the views
/// so each one can be handed fixtures: the progress strip's counts, the "Last
/// read" row, and the kicker path.
enum ReadingQueueFacts {
    /// The design's queue rows estimate silent reading at 200 words per minute
    /// and round to five minutes so the line stays useful rather than precise.
    static let wordsPerMinute: Double = 200

    static func noVisibleWorksLabel(
        kind: ReadingQueueKind, works: [SavedWork], gate: PrivacyGate, hideMature: Bool, mode: MaturePrivacyMode
    ) -> String {
        if mode == .obscure, works.contains(where: { gate.isBlurred($0, enabled: hideMature, mode: mode) }) {
            return "Hidden works"
        }
        return kind == .smart ? "No matches" : "Empty queue"
    }

    /// Alert copy when a queue drag cannot be saved. Avoids advising another row
    /// (tied sort orders can refuse every row while a work is covered), and only
    /// suggests revealing hidden works in Blur mode where placeholders are already shown.
    static func reorderFailureCopy(
        _ works: [SavedWork], gate: PrivacyGate, hideMature: Bool, mode: MaturePrivacyMode
    ) -> String {
        if mode == .obscure, works.contains(where: { gate.isBlurred($0, enabled: hideMature, mode: mode) }) {
            return "Kudos couldn’t save this order. Reveal hidden works to reorder this queue."
        }
        return "Kudos couldn’t save this order."
    }

    static func rowDetail(workCount: Int, totalWordCount: Int, offlineCount: Int) -> String {
        rowDetail(
            workCount: workCount,
            timeEstimate: readingTimeEstimate(wordCount: totalWordCount),
            offlineCount: offlineCount
        )
    }

    /// Count the queue's listed members, including privacy placeholders.
    /// Withhold the estimate entirely if any counted work is covered, since
    /// comparing the totals before and after Reveal would give away its time.
    struct SummaryPopulation {
        let counted: [SavedWork]
        let uncovered: [SavedWork]

        var showsReadingTime: Bool { counted.count == uncovered.count }
        var progress: Progress { ReadingQueueFacts.progress(of: uncovered) }
        var progressLegend: String? {
            uncovered.isEmpty ? nil : ReadingQueueFacts.progressLegend(progress)
        }
        var segmentFills: [Double] {
            uncovered.map { ReadingQueueFacts.segmentFill(for: $0) }
        }

        init(_ works: [SavedWork], gate: PrivacyGate, hideMature: Bool, mode: MaturePrivacyMode) {
            counted = works.filter { !gate.isHidden($0, enabled: hideMature, mode: mode) }
            uncovered = gate.worksExposingMetadata(in: counted, enabled: hideMature)
        }

        func planDetail(offlineCount: Int) -> String {
            ReadingQueueFacts.planDetail(
                for: counted, offlineCount: offlineCount, showsReadingTime: showsReadingTime
            )
        }

        func planFacts(fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> String {
            planDetail(offlineCount: uncovered.count {
                ($0.hasEPUB && fileExists($0.fileURL)) || AO3HTMLLibraryStore.hasCopy(forWorkID: $0.id)
            })
        }

        func headerDetail(offlineCount: Int) -> String {
            ReadingQueueFacts.headerDetail(
                for: counted, offlineCount: offlineCount, showsReadingTime: showsReadingTime
            )
        }
    }

    /// The page counts Blur placeholders. Covers, offline counts and progress
    /// still use only the uncovered works.
    static func headerPopulation(
        works: [SavedWork], preservedIDs: Set<UUID>, gate: PrivacyGate, hideMature: Bool, mode: MaturePrivacyMode
    ) -> (population: SummaryPopulation, preservedIDs: Set<UUID>) {
        let population = SummaryPopulation(works, gate: gate, hideMature: hideMature, mode: mode)
        return (population, preservedIDs.intersection(population.uncovered.map(\.id)))
    }

    /// Computes the queue header detail line using each work's remaining reading
    /// time so the queue header and What Fits read the same time-left rule.
    static func headerDetail(for works: [SavedWork], offlineCount: Int, showsReadingTime: Bool = true) -> String {
        let timeEstimate = showsReadingTime
            ? remainingMinutes(for: works).flatMap { readingTimeEstimate(minutes: $0) }
            : nil
        return rowDetail(
            workCount: works.count,
            timeEstimate: timeEstimate,
            offlineCount: offlineCount
        )
    }

    private static func rowDetail(workCount: Int, timeEstimate: String?, offlineCount: Int) -> String {
        guard workCount > 0 else { return "No works yet" }
        var parts = ["\(workCount) work\(workCount == 1 ? "" : "s")"]
        if let timeEstimate {
            parts.append(timeEstimate)
        }
        let offline = min(max(offlineCount, 0), workCount)
        if offline == workCount {
            parts.append("all offline")
        } else if offline > 0 {
            parts.append("\(offline) offline")
        }
        return parts.joined(separator: " · ")
    }

    /// Computes the queue plan facts line ("8 works · about 9 h 40 min · 6 offline")
    /// from a list of saved works, matching the queue organizer and shelf cards.
    static func planFacts(
        for works: [SavedWork],
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> String {
        let offlineCount = works.filter {
            ($0.hasEPUB && fileExists($0.fileURL)) || AO3HTMLLibraryStore.hasCopy(forWorkID: $0.id)
        }.count
        return planDetail(for: works, offlineCount: offlineCount, showsReadingTime: true)
    }

    private static func planDetail(for works: [SavedWork], offlineCount: Int, showsReadingTime: Bool) -> String {
        let estimate = showsReadingTime ? planReadingTime(for: works) : nil
        return rowDetail(
            workCount: works.count,
            timeEstimate: estimate,
            offlineCount: offlineCount
        )
    }

    private static func planReadingTime(for works: [SavedWork]) -> String? {
        guard works.allSatisfy({ $0.wordCount > 0 }) else { return nil }
        return readingTimeEstimate(wordCount: works.reduce(0) { $0 + $1.wordCount })
    }

    /// Unrounded reading time in minutes at `wordsPerMinute` (200 wpm), or nil
    /// when `wordCount <= 0` so works without word counts are never guessed.
    static func estimatedMinutes(wordCount: Int) -> Double? {
        guard wordCount > 0 else { return nil }
        return Double(wordCount) / wordsPerMinute
    }

    /// Unread share of a work (`0` when finished, `1` while no reader holds a place,
    /// as after Clear Reading Positions, `1 - clampedProgress` otherwise).
    static func unreadShare(for work: SavedWork) -> Double {
        if work.isFinished { return 0 }
        guard work.hasReadingPosition else { return 1 }
        let progress = min(max(work.startedReadingProgress ?? 0, 0), 1)
        return max(0, 1 - progress)
    }

    /// Remaining reading minutes for a single work using `estimatedMinutes` and
    /// `unreadShare`, or nil when `wordCount <= 0`.
    static func minutesLeft(for work: SavedWork) -> Double? {
        guard let total = estimatedMinutes(wordCount: work.wordCount) else { return nil }
        return total * unreadShare(for: work)
    }

    /// Total remaining minutes across a queue's works; withholds the estimate
    /// (`nil`) if any unfinished work lacks a word count or nothing remains.
    static func remainingMinutes(for works: [SavedWork]) -> Double? {
        guard !works.isEmpty,
              works.allSatisfy({ $0.isFinished || $0.wordCount > 0 })
        else { return nil }
        let total = works.reduce(0.0) { $0 + (minutesLeft(for: $1) ?? 0) }
        return total > 0 ? total : nil
    }

    static func readingTimeEstimate(wordCount: Int) -> String? {
        guard let rawMinutes = estimatedMinutes(wordCount: wordCount) else { return nil }
        return readingTimeEstimate(minutes: rawMinutes)
    }

    static func readingTimeEstimate(minutes rawMinutes: Double) -> String? {
        guard rawMinutes > 0 else { return nil }
        let minutes = max(5, Int((rawMinutes / 5).rounded()) * 5)
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours > 0 {
            return "about \(hours) h" + (remainder > 0 ? " \(remainder) min" : "")
        }
        return "about \(minutes) min"
    }

    /// 1h's strip and its legend. Three buckets that always sum to the queue's
    /// size: a work with no copy on disk (`.freedHistory`) is neither finished nor
    /// being read, so it counts as unread rather than dropping out of the total.
    struct Progress: Equatable {
        var finished = 0
        var inProgress = 0
        var unread = 0

        var total: Int { finished + inProgress + unread }
    }

    static func progress(of states: [SavedWork.ReadingState]) -> Progress {
        states.reduce(into: Progress()) { progress, state in
            switch state {
            case .finished: progress.finished += 1
            case .inProgress: progress.inProgress += 1
            case .unread, .freedHistory: progress.unread += 1
            }
        }
    }

    /// The buckets for strips drawn with `segmentFill(for:)`: a cleared work is still
    /// `.inProgress` but holds no place (`hasReadingPosition`), so it counts as to go,
    /// as its empty segment and "Start" show.
    static func progress(of works: [SavedWork]) -> Progress {
        progress(of: works.map(stripState))
    }

    /// The segment a work gets, for the strip, its legend and the Unread filter alike.
    static func stripState(of work: SavedWork) -> SavedWork.ReadingState {
        work.readingState == .inProgress && !work.hasReadingPosition ? .unread : work.readingState
    }

    /// One queue-bar segment follows its work, rather than grouping finished
    /// and started works together. Unknown legacy progress keeps the old 45% cue.
    static func segmentFill(state: SavedWork.ReadingState, progress: Double?) -> Double {
        switch state {
        case .finished: 1
        case .inProgress: min(max(progress ?? 0.45, 0), 1)
        case .unread, .freedHistory: 0
        }
    }

    /// A cleared work is still `.inProgress` but holds no place (`hasReadingPosition`), so it fills nothing.
    static func segmentFill(for work: SavedWork) -> Double {
        segmentFill(state: work.readingState, progress: work.hasReadingPosition ? work.readingProgress : 0)
    }

    /// Spec 1b's "next up 3": the 1-based place of the first work not yet
    /// finished, in queue order. Nil when every work is finished (or none).
    static func nextUpPosition(states: [SavedWork.ReadingState]) -> Int? {
        states.firstIndex { $0 != .finished }.map { $0 + 1 }
    }

    /// The one "Up next" rule for the queue page and the covers waiting behind
    /// its identity card: the first work not yet finished, else the first (a
    /// fully read queue). `inLine` is everything else, in queue order.
    static func upNext(in works: [SavedWork]) -> (upNext: SavedWork?, inLine: [SavedWork]) {
        let states = works.map(\.readingState)
        guard let index = nextUpPosition(states: states).map({ $0 - 1 }) ?? (works.isEmpty ? nil : 0)
        else { return (nil, []) }
        var inLine = works
        return (inLine.remove(at: index), inLine)
    }

    /// Compact queue footer used outside the redesigned row: "7 works · next up 3".
    static func cardFooter(states: [SavedWork.ReadingState], workCount: Int? = nil) -> String {
        let total = workCount ?? states.count
        let count = "\(total) work\(total == 1 ? "" : "s")"
        guard let position = nextUpPosition(states: states) else { return count }
        return "\(count) · next up \(position)"
    }

    /// Queue details' "Last read": the latest of the member works' own dates.
    static func lastRead(_ dates: [Date?]) -> Date? {
        dates.compactMap(\.self).max()
    }

    /// "Home › Queues" or "Library › Queues", plus "› Queue details" one level in.
    static func kicker(origin: String, isDetails: Bool = false) -> String {
        "\(origin) › Queues" + (isDetails ? " › Queue details" : "")
    }

    /// Whether the queue page's drag handles are live. Reorder always shows the
    /// whole queue (filters step aside), so its drag is live. 1bg: selecting
    /// keeps the handle live too — select and reorder are no longer exclusive —
    /// except under a filter, whose narrowed order can't be written back.
    static func isDragLive(isReordering: Bool, isSelecting: Bool, isNarrowed: Bool) -> Bool {
        isReordering || (isSelecting && !isNarrowed)
    }

    /// The strip's legend — spec 1h: "2 finished · 1 in progress · 9 unread ·
    /// 9 of 12 kept offline".
    static func legend(_ progress: Progress, offlineCount: Int) -> String {
        let offline = offlineCount == progress.total
            ? "all \(progress.total) kept offline"
            : "\(offlineCount) of \(progress.total) kept offline"
        return "\(progress.finished) finished · \(progress.inProgress) in progress · "
            + "\(progress.unread) unread · \(offline)"
    }

    /// Redesigned queue page status legend (T-491, board 04):
    /// "2 finished · 1 in progress · 5 to go".
    static func progressLegend(_ progress: Progress) -> String {
        var parts: [String] = []
        if progress.finished > 0 {
            parts.append("\(progress.finished) finished")
        }
        if progress.inProgress > 0 {
            parts.append("\(progress.inProgress) in progress")
        }
        if progress.unread > 0 {
            parts.append("\(progress.unread) to go")
        }
        if parts.isEmpty {
            return progress.total > 0 ? "All finished" : "Empty queue"
        }
        return parts.joined(separator: " · ")
    }

    /// Preview subtitle on the New Queue sheet (`Queues.dc.html`):
    /// `"2 works · about 3 h 50 min"`, omitting the offline tally before creation.
    static func previewSubtitle(for works: [SavedWork], showsReadingTime: Bool = true) -> String {
        guard !works.isEmpty else { return "No works yet" }
        var parts = ["\(works.count) work\(works.count == 1 ? "" : "s")"]
        if showsReadingTime, let estimate = planReadingTime(for: works) {
            parts.append(estimate)
        }
        return parts.joined(separator: " · ")
    }

    /// Context-card kicker on Edit Queue and Sources sheets (`Queue-Edit`, `Queue-Sources`):
    /// `"Queue · 8 works"`.
    static func contextCardKicker(workCount: Int) -> String {
        "Queue · \(workCount) work\(workCount == 1 ? "" : "s")"
    }

    /// Context-card meta line on Edit Queue and Sources sheets (`Queue-Edit`, `Queue-Sources`):
    /// `"About 9 h 40 min · 2 finished · 6 offline"`.
    static func contextCardMeta(
        workCount: Int,
        totalWordCount: Int,
        finishedCount: Int,
        offlineCount: Int
    ) -> String {
        contextCardMeta(
            workCount: workCount,
            timeEstimate: readingTimeEstimate(wordCount: totalWordCount),
            finishedCount: finishedCount,
            offlineCount: offlineCount
        )
    }

    /// Live context-card meta line matching the queue header's remaining-time rule.
    static func contextCardMeta(for population: SummaryPopulation, offlineCount: Int) -> String {
        let timeEstimate = population.showsReadingTime
            ? remainingMinutes(for: population.counted).flatMap { readingTimeEstimate(minutes: $0) }
            : nil
        let finishedCount = population.uncovered.count { $0.readingState == .finished }
        return contextCardMeta(
            workCount: population.counted.count,
            timeEstimate: timeEstimate,
            finishedCount: finishedCount,
            offlineCount: offlineCount
        )
    }

    private static func contextCardMeta(
        workCount: Int,
        timeEstimate: String?,
        finishedCount: Int,
        offlineCount: Int
    ) -> String {
        guard workCount > 0 else { return "No works yet" }
        var parts: [String] = []
        if let timeEstimate {
            parts.append(timeEstimate)
        }
        if finishedCount > 0 {
            parts.append("\(finishedCount) finished")
        }
        let offline = min(max(offlineCount, 0), workCount)
        if offline == workCount {
            parts.append("all offline")
        } else if offline > 0 {
            parts.append("\(offline) offline")
        }
        if parts.isEmpty {
            parts.append("0 offline")
        }
        return capitalizedSentenceStart(parts.joined(separator: " · "))
    }

    /// Subtitle on the single-queue Find More bar (`Queue.dc.html`, `Queue-Sections.dc.html`):
    /// `"Holmes casefic under 20k"` or `"Holmes casefic under 20k + 4 more"`.
    static func findMoreSubtitle(sourceNames: [String]) -> String {
        guard let first = sourceNames.first else { return "" }
        guard sourceNames.count > 1 else { return first }
        return "\(first) + \(sourceNames.count - 1) more"
    }

    static func findMoreSubtitle(sources: [QueueSavedSearchLink]) -> String {
        findMoreSubtitle(sourceNames: sources.map(\.effectiveDisplayName))
    }

    /// Combined new-works pill on the single-queue Find More bar (`"3 new"`, `"9 new"`, `"20+ new"`).
    static func findMoreBadge(counts: [Int]) -> String? {
        let positive = counts.filter { $0 > 0 }
        guard !positive.isEmpty else { return nil }
        if positive.count == 1 {
            return QueueSourceChecks.badge(positive[0])
        }
        let total = positive.reduce(0, +)
        return positive.contains(where: { $0 >= 20 }) ? "\(total)+ new" : "\(total) new"
    }

    /// Spoken label for the queue page's Find More bar (`Queue.dc.html`, `Queue-Sections.dc.html`).
    static func findMoreAccessibilityLabel(sourceNames: [String], newCounts: [Int]) -> String {
        let target: String = if sourceNames.count == 1, let first = sourceNames.first {
            first
        } else {
            "\(sourceNames.count) source\(sourceNames.count == 1 ? "" : "s")"
        }
        if let badge = findMoreBadge(counts: newCounts) {
            return "Find more works: \(target), \(badge) on AO3"
        }
        return "Find more works: \(target) on AO3"
    }

    /// Title of the New-section triage banner (`Queue-Sections.dc.html`).
    static let newBannerTitle = "New, not sorted yet"

    /// Subtitle of the New-section triage banner (`Queue-Sections.dc.html`).
    static func newBannerSubtitle(count: Int, allAddedToday: Bool, fromFindMore: Bool) -> String {
        if allAddedToday && fromFindMore {
            return "Added today from Find More"
        }
        if allAddedToday {
            return "Added today"
        }
        if fromFindMore {
            return "Added from Find More"
        }
        return count == 1 ? "1 work waiting to sort" : "\(count) works waiting to sort"
    }

    static func newBannerSubtitle(
        for entries: [ReadingQueueSectionEntry],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let allAddedToday = !entries.isEmpty && entries.allSatisfy {
            calendar.isDate($0.membership.queuedAt, inSameDayAs: now)
        }
        // Every work, not any one of them: a mixed batch must not claim Find More.
        let fromFindMore = !entries.isEmpty && entries.allSatisfy {
            let kind = $0.membership.originKind
            return kind == .search || kind == .source
        }
        return newBannerSubtitle(
            count: entries.count,
            allAddedToday: allAddedToday,
            fromFindMore: fromFindMore
        )
    }

    /// Series source row subtitle (`Queue-Sources.dc.html`):
    /// `"Series · 2 parts, not finished"` or `"Series · 2 parts"`.
    static func seriesSourceSubtitle(partCount: Int, isComplete: Bool) -> String {
        guard partCount > 0 else { return "Series" }
        let unit = partCount == 1 ? "part" : "parts"
        return isComplete ? "Series · \(partCount) \(unit)" : "Series · \(partCount) \(unit), not finished"
    }

    /// Finished disclosure row count (`Queue-Sections.dc.html`): `"1 work"` / `"2 works"`.
    static func finishedSectionCount(_ count: Int) -> String {
        count == 1 ? "1 work" : "\(count) works"
    }

    /// Offline toggle subtitle on Edit Queue (`Queue-Edit.dc.html`):
    /// `"6 of 8 downloaded · 41 MB"`.
    static func offlineDownloadSubtitle(
        offlineCount: Int,
        totalCount: Int,
        byteCount: Int64
    ) -> String? {
        guard totalCount > 0 else { return nil }
        let clamped = min(max(offlineCount, 0), totalCount)
        return "\(clamped) of \(totalCount) downloaded · \(queueByteCountString(byteCount))"
    }

    static func capitalizedSentenceStart(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }
}

/// 1h's quick filters: All · Unread · Offline · WIP, each with its count. Shaped
/// like `FavoriteQuickFilter`; Unread is the strip's unread bucket and Offline is
/// the header's "kept offline" set, so the chip counts agree with both.
enum QueueQuickFilter: String, CaseIterable, Identifiable {
    case all
    case unread
    case offline
    case wip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .offline: "Offline"
        case .wip: "WIP"
        }
    }

    /// `preservedIDs` is the caller's on-disk check (`hasEPUB` and the file
    /// exists), passed in so this stays a rule rather than a file-system read.
    func apply(to works: [SavedWork], preservedIDs: Set<UUID>) -> [SavedWork] {
        switch self {
        case .all: works
        case .unread: works.filter { [.unread, .freedHistory].contains(ReadingQueueFacts.stripState(of: $0)) }
        case .offline: works.filter { preservedIDs.contains($0.id) }
        // AO3's posted status, as in `FavoriteQuickFilter.wip`.
        case .wip: works.filter { !$0.isComplete }
        }
    }

    static func counts(in works: [SavedWork], preservedIDs: Set<UUID>) -> [QueueQuickFilter: Int] {
        Dictionary(uniqueKeysWithValues: allCases.map {
            ($0, $0.apply(to: works, preservedIDs: preservedIDs).count)
        })
    }
}

/// 1h's strip: one segment per work. Page summaries default to finished / 45%
/// started / unread; queue rows pass each work's real progress. A `Canvas` keeps
/// a long queue to one view; past 40 works the gaps close and it reads as one bar.
struct QueueProgressStrip: View {
    let progress: ReadingQueueFacts.Progress
    let palette: SubjectPalette
    /// Per-work fill in queue order. Nil keeps the page strip's bucket summary.
    var fills: [Double]? = nil
    /// 1h's page strip; 1b's queue card draws a thinner one (3.5, 2.5 apart).
    var height: CGFloat = 5
    var gap: CGFloat = 3

    var body: some View {
        Canvas { context, size in
            let segmentFills = fills ?? Array(repeating: 1.0, count: progress.finished)
                + Array(repeating: 0.45, count: progress.inProgress)
                + Array(repeating: 0.0, count: progress.unread)
            let count = segmentFills.count
            guard count > 0 else { return }
            let spacing: CGFloat = count > 40 ? 0 : gap
            let width = (size.width - spacing * CGFloat(count - 1)) / CGFloat(count)
            let radius = spacing == 0 ? 0 : size.height / 2
            for index in 0 ..< count {
                let rect = CGRect(x: CGFloat(index) * (width + spacing), y: 0, width: width, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: radius), with: .color(palette.accent.opacity(0.20)))
                let fill = CGFloat(min(max(segmentFills[index], 0), 1))
                guard fill > 0 else { continue }
                var filled = rect
                filled.size.width *= fill
                context.fill(Path(roundedRect: filled, cornerRadius: radius), with: .color(palette.accent))
            }
        }
        .frame(height: height)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityLabel(
            "\(progress.finished) of \(progress.total) finished, \(progress.inProgress) in progress, \(progress.unread) to go"
        )
    }
}

/// Redesigned queue page header (T-491, board 04):
/// Cover stack (96×96) in queue colour, title (Title 1, 28pt bold), description/notes,
/// detail line ("8 works · about 9 h 40 min · 6 offline"),
/// segmented bar in the queue colour,
/// legend ("2 finished · 1 in progress · 5 to go") + neutral tag chips.
struct QueuePageHeader<FilterRail: View>: View {
    let queue: ReadingQueue
    let population: ReadingQueueFacts.SummaryPopulation
    let preservedIDs: Set<UUID>
    let palette: SubjectPalette
    let onAddTag: () -> Void
    let onOpenSource: (QueueSavedSearchLink) -> Void
    let onManageSources: () -> Void
    let onRemoveSource: (QueueSavedSearchLink) -> Void
    @ViewBuilder var filterRail: () -> FilterRail

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var themeManager

    var body: some View {
        let progress = population.progress
        let fills = population.segmentFills
        let detailLine = population.headerDetail(offlineCount: preservedIDs.count)

        VStack(alignment: .leading, spacing: 16) {
            headerTop(detailLine: detailLine)

            if let legend = population.progressLegend {
                VStack(alignment: .leading, spacing: 6) {
                    QueueProgressStrip(
                        progress: progress,
                        palette: palette,
                        fills: fills,
                        height: 5,
                        gap: 3
                    )

                    progressAndTagsRow(legend: legend)
                }
            }

            if queue.kind != .smart, !queue.allVisibleSources.isEmpty {
                findMoreBar(sources: queue.allVisibleSources)
            }

            filterRail()
        }
    }

    private func findMoreBar(sources: [QueueSavedSearchLink]) -> some View {
        let subtitle = ReadingQueueFacts.findMoreSubtitle(sources: sources)
        let newCounts = sources.compactMap(\.displayedNewCount)
        let badge = ReadingQueueFacts.findMoreBadge(counts: newCounts)
        let spoken = ReadingQueueFacts.findMoreAccessibilityLabel(
            sourceNames: sources.map(\.effectiveDisplayName),
            newCounts: newCounts
        )
        let soleSource = sources.count == 1 ? sources.first : nil
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))

        return Button {
            if let soleSource {
                onOpenSource(soleSource)
            } else {
                onManageSources()
            }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondaryInk)
                    .accessibilityHidden(true)

                layout {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Find More")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondaryInk)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 4) }
                    if let badge {
                        QueueNewCountBadge(text: badge)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondaryInk)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(
                themeManager.appTheme.glassFill(0.10),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken)
        .accessibilityAction(named: "Manage sources") {
            onManageSources()
        }
        .modifier(QueueSingleSourceRemoveAction(source: soleSource, onRemove: onRemoveSource))
        .contextMenu {
            if let soleSource, let kind = soleSource.knownSourceKind {
                Button { onOpenSource(soleSource) } label: {
                    Label("Open on AO3", systemImage: kind.symbolName)
                }
            }
            Button(action: onManageSources) {
                Label("Manage Sources", systemImage: "square.stack.3d.up")
            }
            if let soleSource {
                Divider()
                Button(role: .destructive) { onRemoveSource(soleSource) } label: {
                    Label("Remove Source", systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func headerTop(detailLine: String) -> some View {
        let titleBlock = VStack(alignment: .leading, spacing: 2) {
            Text(queue.displayName)
                .font(.title.bold())
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .subjectOwnHeadingScrollEffect()

            if let notes = queue.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                Text(notes)
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(detailLine)
                .font(.footnote)
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                coverStack
                titleBlock
            }
        } else {
            HStack(alignment: .center, spacing: 14) {
                coverStack
                titleBlock
                Spacer(minLength: 0)
            }
        }
    }

    private var coverStack: some View {
        StackedWorkCover(
            kind: .queue,
            name: queue.displayName,
            identity: queue.id,
            hue: queue.hue,
            pickedHex: queue.colorHex,
            // StackedWorkCover's rule: a concealed work's fandom colour stays out.
            backs: Array(population.uncovered.prefix(CoverStackLayout.maxBacks)),
            size: CGSize(width: 96, height: 96)
        )
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func progressAndTagsRow(legend: String) -> some View {
        let sortedTags = queue.tags.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 6) {
                Text(legend)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .lineLimit(1)

                Spacer(minLength: 8)

                tagChips(sortedTags)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(legend)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)

                tagChips(sortedTags)
            }
        }
    }

    @ViewBuilder
    private func tagChips(_ sortedTags: [Tag]) -> some View {
        FlowLayout(spacing: 6, rowSpacing: 6) {
            ForEach(sortedTags) { tag in
                TagChip(text: tag.name)
            }
            Button(action: onAddTag) {
                TagChip(text: "+ Tag")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Add tag to queue")
            // What the queue page's tag sheet grows out of.
            .sheetOrigin("queueTags")
        }
    }
}

/// Under 1h's header, straight on the wash: the strip and its legend, the
/// queue's tags ending in a dashed "+ Tag" (`onAddTag` opens `QueueTagSheet`),
/// the quick filters with their counts, then `filterRail` — the Library's
/// active-filter labels, which the queue page passes only while they narrow.
struct QueueHeaderDetails<FilterRail: View>: View {
    let works: [SavedWork]
    /// The page's on-disk check, so Offline agrees with the header tally.
    let preservedIDs: Set<UUID>
    let tags: [Tag]
    let palette: SubjectPalette
    @Binding var quickFilter: QueueQuickFilter
    let onAddTag: () -> Void
    @ViewBuilder var filterRail: () -> FilterRail

    @ScaledMetric(relativeTo: .caption) private var legendSize: CGFloat = 11.5

    var body: some View {
        let progress = ReadingQueueFacts.progress(of: works)
        let counts = QueueQuickFilter.counts(in: works, preservedIDs: preservedIDs)
        VStack(alignment: .leading, spacing: 8) {
            if !works.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    QueueProgressStrip(progress: progress, palette: palette)
                    Text(ReadingQueueFacts.legend(progress, offlineCount: preservedIDs.count))
                        .font(.system(size: legendSize))
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, SubjectMetrics.gutter)
            }
            // The same tag label the organizer's rows draw (1h, 1i).
            FlowLayout(spacing: 6, rowSpacing: 6) {
                ForEach(tags.sorted { $0.name < $1.name }) { tag in
                    QueueRowTagLabel(text: tag.name)
                }
                Button(action: onAddTag) {
                    QueueRowTagLabel(text: "+ Tag", dashed: true)
                }
                .buttonStyle(.plain)
                // The chip follows Dynamic Type; the tap area never drops below 44pt.
                .layoutFreeHitTarget(action: onAddTag)
                .accessibilityLabel("Add a tag to this queue")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SubjectMetrics.gutter)
            .padding(.bottom, 4)
            SubjectPillRail(
                options: QueueQuickFilter.allCases,
                title: { "\($0.title) \((counts[$0] ?? 0).compactCount)" },
                selection: $quickFilter
            )
            .padding(.horizontal, SubjectMetrics.gutter)
            filterRail()
        }
    }
}

/// Spec 1bg: the queue's own name, a hairline, then "N / total" in the same
/// tabular-monospace figure the queue page's other counts use.
struct QueueSelectionStatusRow: View {
    let queueName: String
    let selectedCount: Int
    let total: Int

    @ScaledMetric(relativeTo: .caption) private var queueNameSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var countSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 8) {
            Text(queueName.uppercased())
                .font(.system(size: queueNameSize, weight: .bold))
                .tracking(11 * 0.13)
                .foregroundStyle(.secondaryInk)
                .lineLimit(1)
            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(height: 0.5)
            Text("\(selectedCount) / \(total)")
                .font(.system(size: countSize, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondaryInk)
        }
        .combinedAccessibilityRow("\(queueName), \(selectedCount) of \(total) selected")
    }
}

/// A standalone ledger row used to sit on this wash. T-478 draws no card: the
/// row pads itself. The type stays so a caller can keep the slot.
struct WorkLedgerCardBackground: View {
    let work: SavedWork

    var body: some View {
        let _ = work.id
        return Color.clear.accessibilityHidden(true)
    }
}

/// Filled accent pill for new-result counts on the Find More bar and Sources sheet
/// (`Queue.dc.html`, `Queue-Sections.dc.html`, `Queue-Sources.dc.html`).
struct QueueNewCountBadge: View {
    let text: String

    @Environment(\.accentFill) private var accentFill

    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(ThemeManager.label(on: accentFill))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(accentFill, in: Capsule())
    }
}

/// Rounded square icon tile matching `FormScreen` rows on `Queue-Edit` and `Queue-Sources`.
struct QueueSourceIconTile: View {
    let symbolName: String
    var fill: Color = .gray

    var body: some View {
        Image(systemName: symbolName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Shared `FormScreen` context card for Edit Queue (`Queue-Edit.dc.html`) and
/// Sources (`Queue-Sources.dc.html`): cover stack, queue-coloured `"Queue · N works"`
/// kicker, title, and `"About … · N finished · N offline"` meta line.
struct QueueContextCard: View {
    let name: String
    let identity: UUID
    let hue: Double?
    let pickedHex: String?
    let works: [SavedWork]
    let offlineCount: Int
    var isUserQueue = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var themeManager
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    init(
        name: String,
        identity: UUID,
        hue: Double?,
        pickedHex: String?,
        works: [SavedWork],
        offlineCount: Int,
        isUserQueue: Bool = true
    ) {
        self.name = name
        self.identity = identity
        self.hue = hue
        self.pickedHex = pickedHex
        self.works = works
        self.offlineCount = offlineCount
        self.isUserQueue = isUserQueue
    }

    init(queue: ReadingQueue, works: [SavedWork], offlineCount: Int) {
        self.init(
            name: queue.displayName,
            identity: queue.id,
            hue: queue.hue,
            pickedHex: queue.colorHex,
            works: works,
            offlineCount: offlineCount,
            isUserQueue: queue.isUserQueue
        )
    }

    private var palette: SubjectPalette {
        guard isUserQueue else { return themeManager.scopePalette }
        let resolvedHue = hue ?? CoverArt.hue(for: name)
        return themeManager.appTheme.subjectPalette(hue: resolvedHue, pickedHex: pickedHex)
    }

    var body: some View {
        let population = ReadingQueueFacts.SummaryPopulation(
            works, gate: gate, hideMature: hideMature, mode: matureMode
        )
        let visibleBacks = Array(population.uncovered.prefix(CoverStackLayout.maxBacks))
        let kicker = ReadingQueueFacts.contextCardKicker(workCount: population.counted.count)
        let meta = ReadingQueueFacts.contextCardMeta(for: population, offlineCount: offlineCount)
        let cover = StackedWorkCover(
            kind: .queue,
            name: name,
            identity: identity,
            hue: hue,
            pickedHex: pickedHex,
            backs: visibleBacks,
            size: CGSize(width: 56, height: 56)
        )
        .accessibilityHidden(true)

        let info = VStack(alignment: .leading, spacing: 2) {
            Text(kicker)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.accent)
                .fixedSize(horizontal: false, vertical: true)
            Text(name)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(meta)
                .font(.caption)
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    cover
                    info
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    cover
                    info
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(name), \(kicker), \(meta)")
    }
}

private struct QueueSingleSourceRemoveAction: ViewModifier {
    let source: QueueSavedSearchLink?
    let onRemove: (QueueSavedSearchLink) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if let source {
            content.accessibilityAction(named: "Remove source") {
                onRemove(source)
            }
        } else {
            content
        }
    }
}
