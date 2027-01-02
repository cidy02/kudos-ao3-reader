import Charts
import Combine
import Dispatch
import Foundation
import SwiftData
import SwiftUI

/// Reading History as a timeline (T-462; board 02, with the older History-Month
/// and History-Year boards for the other two scopes).
///
/// Week / Month / Year, the period's time with its works, finishes and streak,
/// the scope's chart, then each day's sittings on a rail. Every figure comes
/// from `ReadingSession` through `ReadingHistoryTimeline`; nothing new is
/// recorded.
///
/// Each sitting keeps the History row it replaces — the ledger `WorkRow`, with
/// its author line and four-symbol tray — and adds the sitting under it, so no
/// AO3 metadata leaves the page (AGENTS.md "UI Consistency"). Selection, the
/// swipes and their asks are the section page's own, passed in, so they behave
/// exactly as they did on the grouped list.
struct ReadingHistoryTimelineList<Header: View, OffTimelineRow: View>: View {
    /// The History shelf after the page's filters and privacy gate: the only
    /// works this page may name.
    let works: [SavedWork]
    let isSelecting: Bool
    @Binding var selection: Set<UUID>
    @Binding var pendingDelete: PendingLibraryDelete?
    @Binding var pendingRemoval: PendingLibraryRemoval?
    /// A row's "Select" menu item: enter select mode with that work picked.
    let onSelect: (SavedWork) -> Void
    /// The section page's header rows (kicker, title, tally, filter chips).
    let header: () -> Header
    /// The page's ordinary row, for works the timeline cannot place.
    let offTimelineRow: (SavedWork, WorkReadingSummary?) -> OffTimelineRow

    @Environment(\.modelContext) private var context
    @Environment(ThemeManager.self) private var themeManager
    @Environment(PrivacyGate.self) private var gate
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("library.history.scope") private var savedScope: ReadingHistoryScope = .week
    @AppStorage(InsightsOptions.Keys.hideReadingTime) private var hideReadingTime = false
    /// The scope on screen. Home's weekly line starts it on Week without saving that.
    @State private var scope: ReadingHistoryScope
    @Binding private var opensOnWeek: Bool
    /// Any day in the period on screen; the arrows step it a period at a time.
    @State private var anchor = ReadingInsights.currentReadingDay(at: Date(), calendar: .current)
    @State private var sessionRevision = 0
    @State private var loadedTimeline: LoadedTimeline?
    @State private var loadedOffTimeline: (filter: OffTimelineFilter, value: ReadingHistoryTimeline.OffTimeline)?

    @ScaledMetric(relativeTo: .caption) private var timeColumnWidth: CGFloat = 54

    private nonisolated struct TimelineWindow: Equatable {
        let scope: ReadingHistoryScope
        let period: DateInterval
        let workIDs: Set<UUID>
        let coveredWorkIDs: Set<UUID>
    }

    private nonisolated struct TimelineRequest: Equatable {
        let window: TimelineWindow
        let calendar: Calendar
        let day: Date
        let sessionRevision: Int
    }

    private nonisolated struct OffTimelineFilter: Equatable {
        let workIDs: Set<UUID>
        let abandonedIDs: Set<UUID>
    }

    private nonisolated struct OffTimelineRequest: Equatable {
        let filter: OffTimelineFilter
        let sessionRevision: Int
    }

    private struct LoadedTimeline {
        let window: TimelineWindow
        let value: ReadingHistoryTimeline
        let workInputs: [TimelineWorkInput]
    }

    /// Live fallbacks and chapter-credit inputs for the works on the rail.
    private nonisolated struct TimelineWorkInput: Equatable {
        let title: String
        let fandom: String?
        let chapterCount: Int
        let chapterWordCountsJSON: String
        let wordCount: Int
        let wordUnit: SavedWork.WordUnit

        @MainActor
        init(_ work: SavedWork) {
            title = work.title
            fandom = work.workFandoms.first { !$0.isEmpty }
            chapterCount = work.postedChapterCount
            chapterWordCountsJSON = work.chapterWordCountsJSON
            wordCount = work.wordCount
            wordUnit = work.wordUnit
        }
    }

    /// Written out so the two builders take `@ViewBuilder` closures and the three
    /// bindings arrive as bindings.
    init(
        works: [SavedWork],
        opensOnWeek: Binding<Bool> = .constant(false),
        isSelecting: Bool,
        selection: Binding<Set<UUID>>,
        pendingDelete: Binding<PendingLibraryDelete?>,
        pendingRemoval: Binding<PendingLibraryRemoval?>,
        onSelect: @escaping (SavedWork) -> Void,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder offTimelineRow: @escaping (SavedWork, WorkReadingSummary?) -> OffTimelineRow
    ) {
        self.works = works
        self.isSelecting = isSelecting
        _selection = selection
        _pendingDelete = pendingDelete
        _pendingRemoval = pendingRemoval
        self.onSelect = onSelect
        self.header = header
        self.offTimelineRow = offTimelineRow
        _opensOnWeek = opensOnWeek
        _scope = State(initialValue: opensOnWeek.wrappedValue ? .week : _savedScope.wrappedValue)
    }

    var body: some View {
        let now = Date()
        let reference = anchor
        let actionable = LibraryWorkSwipePrivacy.actionableWorks(works, gate: gate, hideMature: hideMature)
        let byID = Dictionary(actionable.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let coveredWorks = works.filter { byID[$0.id] == nil }
        let window = TimelineWindow(
            scope: scope, period: ReadingHistoryTimeline.interval(for: scope, containing: reference, calendar: calendar),
            workIDs: Set(byID.keys), coveredWorkIDs: Set(coveredWorks.map(\.id))
        )
        let timelineRequest = TimelineRequest(
            window: window, calendar: calendar,
            day: ReadingInsights.currentReadingDay(at: now, calendar: calendar), sessionRevision: sessionRevision
        )
        // Only draw a snapshot for the selected period and currently visible works.
        let current = loadedTimeline?.window == window ? loadedTimeline?.value : nil
        let timeline = current ?? ReadingHistoryTimeline.make(
            scope: scope, containing: reference, facts: [], now: now, calendar: calendar
        )
        let workInputs = current.map { timelineWorkInputs($0, byID: byID) }
        let abandoned = actionable.filter { ReadingLogService.isAbandoned(work: $0, now: now) }
        let coveredAbandonedIDs = Set(coveredWorks.filter { ReadingLogService.isAbandoned(work: $0, now: now) }.map(\.id))
        let offTimelineFilter = OffTimelineFilter(
            workIDs: window.workIDs.union(window.coveredWorkIDs.subtracting(coveredAbandonedIDs)),
            abandonedIDs: Set(abandoned.map(\.id))
        )
        let offTimelineRequest = OffTimelineRequest(filter: offTimelineFilter, sessionRevision: sessionRevision)
        let offTimeline = loadedOffTimeline?.filter == offTimelineFilter ? loadedOffTimeline?.value : nil
        let unlogged = actionable.filter { offTimeline?.unloggedWorkIDs.contains($0.id) == true }
        let coveredIDs = timeline.coveredWorkIDs.union(coveredAbandonedIDs).union(offTimeline?.unloggedWorkIDs ?? [])
        let covered = coveredWorks.filter { coveredIDs.contains($0.id) }

        return historyList(
            timeline, byID: byID, abandoned: abandoned, unlogged: unlogged, covered: covered,
            summaries: offTimeline?.summaries ?? [:], hasLoadedPeriod: current != nil
        )
        .onChange(of: scope) { _, picked in
            savedScope = picked
            opensOnWeek = false
        }
        .onChange(of: savedScope) { _, saved in scope = saved }
        .task(id: timelineRequest) {
            guard !Task.isCancelled else { return }
            loadTimeline(window: window, reference: reference, now: now, byID: byID)
        }
        .task(id: offTimelineRequest) {
            guard !Task.isCancelled else { return }
            if let value = try? ReadingHistoryTimeline.OffTimeline.load(
                visibleWorkIDs: offTimelineFilter.workIDs,
                abandonedWorkIDs: offTimelineFilter.abandonedIDs,
                in: context
            ) {
                loadedOffTimeline = (offTimelineFilter, value)
            }
        }
        .onChange(of: workInputs) { _, inputs in
            guard let inputs, let loadedTimeline, inputs != loadedTimeline.workInputs else { return }
            loadTimeline(window: window, reference: reference, now: now, byID: byID)
        }
        .onReceive(
            NotificationCenter.default.publisher(for: ModelContext.didSave)
                .receive(on: DispatchQueue.main)
        ) { notification in
            if ReadingLogService.saveAffectsSessions(notification) {
                sessionRevision &+= 1
            }
        }
    }

    private func historyList(
        _ timeline: ReadingHistoryTimeline,
        byID: [UUID: SavedWork],
        abandoned: [SavedWork],
        unlogged: [SavedWork],
        covered: [SavedWork],
        summaries: [UUID: WorkReadingSummary],
        hasLoadedPeriod: Bool
    ) -> some View {
        List {
            header()

            Section {
                periodSummary(timeline)
                    .pageBodyRow(top: 4, gutter: SubjectMetrics.gutter)
                ReadingHistoryChart(
                    timeline: timeline,
                    summary: timeline.chartSummary(
                        periodName: spokenPeriodName(timeline), calendar: calendar, hidingTime: hideReadingTime
                    ),
                    hidesTime: hideReadingTime
                )
                .pageBodyRow(top: 22, gutter: SubjectMetrics.gutter)
                if scope == .month {
                    mostRead(timeline, byID: byID)
                }
                if scope == .year, timeline.totalSeconds > 0 {
                    yearFacts(timeline)
                        .pageBodyRow(top: 22, gutter: SubjectMetrics.gutter)
                }
            }

            if hasLoadedPeriod, timeline.days.isEmpty, timeline.coveredWorkIDs.isEmpty {
                Section {
                    Text("Nothing read \(periodNoun(timeline)).")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryInk)
                        .pageBodyRow(top: 22, gutter: SubjectMetrics.gutter)
                }
            }

            ForEach(timeline.days) { day in
                Section {
                    dayHeader(
                        title: dayTitle(day.start),
                        duration: timeLabel(day.totalSeconds)
                    )
                    .pageBodyRow(top: 22, gutter: 0)
                    ForEach(day.sittings) { sitting in
                        if let work = byID[sitting.workID] {
                            sittingRow(sitting, work: work, isLast: sitting.id == day.sittings.last?.id)
                        }
                    }
                }
            }

            // Not period-bound, so after every period's days. These are works the
            // grouped list showed and the rail cannot place, kept rather than lost.
            offTimelineSection(
                "Abandoned", works: abandoned,
                note: "In progress, untouched for \(Int(ReadingLogService.defaultAbandonedThreshold / 86_400)) days",
                summaries: summaries
            )
            offTimelineSection(
                "No reading time recorded", works: unlogged,
                note: "Read before Kudos kept time"
            )
            if !covered.isEmpty {
                Section {
                    ForEach(covered) { work in offTimelineRow(work, nil) }
                } header: {
                    SectionRuleHeader(title: "Hidden works")
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                        .padding(.top, 22)
                        .padding(.bottom, 10)
                }
            }
        }
        .cardList()
    }

    private func loadTimeline(window: TimelineWindow, reference: Date, now: Date, byID: [UUID: SavedWork]) {
        let loaded = try? ReadingHistoryTimeline.make(
            scope: window.scope, containing: reference, works: Array(byID.values), coveredWorkIDs: window.coveredWorkIDs,
            in: context, now: now, calendar: calendar
        )
        if loaded == nil, loadedTimeline?.window == window { return }
        let value = loaded ?? ReadingHistoryTimeline.make(
            scope: window.scope, containing: reference, facts: [], now: now, calendar: calendar
        )
        loadedTimeline = LoadedTimeline(window: window, value: value, workInputs: timelineWorkInputs(value, byID: byID))
    }

    private func timelineWorkInputs(_ timeline: ReadingHistoryTimeline, byID: [UUID: SavedWork]) -> [TimelineWorkInput] {
        timeline.mostRead.compactMap { entry in
            byID[entry.workID].map { TimelineWorkInput($0) }
        }
    }

    // MARK: Summary

    private func periodSummary(_ timeline: ReadingHistoryTimeline) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            SubjectSegmentedControl(
                options: ReadingHistoryScope.allCases,
                title: \.title,
                selection: $scope
            )
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(periodName(timeline))
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                    Text(timeLabel(timeline.totalSeconds))
                        .font(.title.bold())
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .accessibilityLabel(
                            hideReadingTime ? "Reading time hidden" : timeLabel(timeline.totalSeconds)
                        )
                    Text(timeline.summaryLine(locale: locale))
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    stepButton(-1, systemImage: "chevron.left", label: "Previous \(scope.title.lowercased())")
                    stepButton(1, systemImage: "chevron.right", label: "Next \(scope.title.lowercased())")
                        .disabled(timeline.isCurrent)
                }
            }
        }
    }

    @ViewBuilder
    private func dayHeader(title: String, duration: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(duration)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondaryInk)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(duration)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, SubjectMetrics.gutter)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func stepButton(_ delta: Int, systemImage: String, label: String) -> some View {
        ReadingHistoryStepButton(systemImage: systemImage, label: label) {
            anchor = calendar.date(byAdding: scope.component, value: delta, to: anchor) ?? anchor
        }
    }

    // MARK: Month and Year extras

    /// History-Month's "Most Read": the month's three works by time, a list row
    /// each so each opens its own work.
    @ViewBuilder
    private func mostRead(_ timeline: ReadingHistoryTimeline, byID: [UUID: SavedWork]) -> some View {
        // A blurred mature work cannot be named here; the rail below draws it blurred.
        let entries = Array(timeline.mostRead
            .filter { entry in byID[entry.workID].map { !gate.isConcealed($0, enabled: hideMature) } ?? false }
            .prefix(3))
        if !entries.isEmpty {
            SectionRuleHeader(title: "Most Read")
                .pageBodyRow(top: 22, gutter: 0)
            ForEach(Array(entries.enumerated()), id: \.element.id) { rank, entry in
                if let work = byID[entry.workID] {
                    mostReadRow(entry, rank: rank + 1, work: work, showsSeparator: rank > 0)
                        .pageBodyRow(top: rank == 0 ? 4 : 0, gutter: SubjectMetrics.gutter)
                }
            }
        }
    }

    private func mostReadRow(
        _ entry: ReadingHistoryTimeline.WorkTime, rank: Int, work: SavedWork, showsSeparator: Bool
    ) -> some View {
        let time = timeLabel(entry.seconds)
        return VStack(alignment: .leading, spacing: 0) {
            if showsSeparator {
                SubjectRowSeparator(inset: 0)
            }
            HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                Text("\(rank)")
                    .font(.subheadline.bold())
                    .monospacedDigit()
                    .foregroundStyle(.secondaryInk)
                    .frame(minWidth: 18, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    if !entry.fandom.isEmpty {
                        Text(FandomDisplayName.bareTitle(entry.fandom).uppercased())
                            .font(.caption.weight(.semibold))
                            .tracking(0.6)
                            .foregroundStyle(fandomPalette(work).accent)
                            .lineLimit(1)
                    }
                    Text(entry.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    if dynamicTypeSize.isAccessibilitySize {
                        Text(time)
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(.secondaryInk)
                    }
                }
                Spacer(minLength: 8)
                if !dynamicTypeSize.isAccessibilitySize {
                    Text(time)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondaryInk)
                }
            }
            .padding(.vertical, 9)
        }
        .contentShape(Rectangle())
        .subjectRowNavigation(
            to: LocalWorkDestination.reader(work),
            accessibilityLabel: hideReadingTime ? "\(rank). \(entry.title)" : "\(rank). \(entry.title), \(time)"
        )
    }

    /// History-Year's four facts about the year.
    private func yearFacts(_ timeline: ReadingHistoryTimeline) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 10, alignment: .leading),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
        )
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ForEach(timeline.yearFacts(calendar: calendar, locale: locale)) { fact in
                factCell(fact.label, fact.value)
            }
        }
    }

    private func factCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondaryInk)
            Text(value)
                .font(.headline.bold())
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                .fill(themeManager.appTheme.shelfTileSurface)
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: The rail

    @ViewBuilder
    private func sittingRow(
        _ sitting: ReadingHistoryTimeline.Sitting, work: SavedWork, isLast: Bool
    ) -> some View {
        // Flat on the wash and flush top to bottom, so one row's rail meets the next.
        let row = railRow(sitting, work: work, isLast: isLast)
            .pageBodyRow(top: 0, gutter: SubjectMetrics.gutter)
        // As on the grouped list: swipes give way to a plain selectable row.
        if isSelecting {
            row
        } else {
            row.libraryWorkSwipeActions(
                work,
                kind: .history,
                isFavoritesList: false,
                pendingDelete: $pendingDelete,
                pendingRemoval: $pendingRemoval
            )
        }
    }

    private func railRow(
        _ sitting: ReadingHistoryTimeline.Sitting, work: SavedWork, isLast: Bool
    ) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let time = sitting.startedAt.formatted(date: .omitted, time: .shortened)
        return HStack(alignment: .top, spacing: 10) {
            if !stacked {
                Text(time)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryInk)
                    .frame(width: timeColumnWidth, alignment: .trailing)
                    .padding(.top, 14)
                    .accessibilityHidden(true)
            }
            railDot(finished: sitting.didFinish)
                .frame(width: 14)
                .padding(.top, 15)
            VStack(alignment: .leading, spacing: 8) {
                if stacked {
                    Text(time)
                        .font(.caption)
                        .foregroundStyle(.secondaryInk)
                        .accessibilityHidden(true)
                }
                SensitiveWorkRow(
                    work: work,
                    openMode: .reader,
                    onSelect: { onSelect(work) },
                    isSelecting: isSelecting,
                    isSelected: LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
                        && selection.contains(work.id),
                    onToggleSelection: { toggle(work) },
                    presentation: .ledger,
                    scopedRemoval: .libraryShelf(work, kind: .history, isFavoritesList: false) { pendingRemoval = $0 }
                )
                // Chapters and minutes describe the work, so a covered row shows none (T-609).
                if !gate.isConcealed(work, enabled: hideMature) {
                    sittingFacts(sitting, time: time)
                }
                if !isLast {
                    SubjectRowSeparator(inset: 0)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, isLast ? 4 : 0)
        }
        .background(alignment: .topLeading) {
            // The rail runs the row's height, stopping at the day's last dot.
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 2, height: isLast ? 21 : nil)
                .padding(.leading, (stacked ? 0 : timeColumnWidth + 10) + 6)
                .accessibilityHidden(true)
        }
    }

    /// Filled green for a sitting that finished the work, an accent ring otherwise (`Library-Section` board).
    private func railDot(finished: Bool) -> some View {
        let strokeTint = finished ? themeManager.appTheme.includeColor : themeManager.accentInk
        return Circle()
            .fill(finished ? themeManager.appTheme.includeColor : themeManager.appTheme.cardSurface)
            .overlay(Circle().strokeBorder(strokeTint, lineWidth: 2))
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
    }

    /// The sitting itself: chapter cells, "Chapters 3–4 · 35 min", and its badge,
    /// read by VoiceOver as one stop.
    private func sittingFacts(_ sitting: ReadingHistoryTimeline.Sitting, time: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        let spoken = [
            "Read at \(time)",
            sitting.chapters?.accessibilityLabel,
            sitting.detailLine(hidingTime: hideReadingTime),
            sitting.badge?.title
        ]
        return VStack(alignment: .leading, spacing: 6) {
            if let chapters = sitting.chapters {
                ChapterCells(span: chapters, current: themeManager.accentInk)
            }
            layout {
                Text(sitting.detailLine(hidingTime: hideReadingTime))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let badge = sitting.badge {
                    sittingBadge(badge)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken.compactMap { $0 }.joined(separator: ", "))
    }

    private func sittingBadge(_ badge: ReadingHistoryTimeline.Badge) -> some View {
        let foreground: Color = badge == .finished ? themeManager.appTheme.includeColor : .primary
        let background: Color = badge == .finished
            ? themeManager.appTheme.includeColor.opacity(0.14)
            : themeManager.appTheme.shelfTileSurface
        return Text(badge.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
    }

    // MARK: Off the timeline

    @ViewBuilder
    private func offTimelineSection(
        _ title: String, works: [SavedWork], note: String, summaries: [UUID: WorkReadingSummary] = [:]
    ) -> some View {
        if !works.isEmpty {
            Section {
                ForEach(works) { work in
                    offTimelineRow(work, summaries[work.id])
                }
            } header: {
                SectionRuleHeader(title: title, count: works.count, note: note)
                    .textCase(nil)
                    .listRowInsets(EdgeInsets())
                    .padding(.top, 22)
                    .padding(.bottom, 10)
            }
        }
    }

    // MARK: Labels

    private func timeLabel(_ seconds: Double) -> String {
        hideReadingTime ? "—" : ReadingInsights.durationLabel(seconds)
    }

    private func toggle(_ work: SavedWork) {
        // A covered row asks to be revealed before it can be picked.
        guard LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature) else {
            gate.reveal(work)
            return
        }
        if selection.contains(work.id) {
            selection.remove(work.id)
        } else {
            selection.insert(work.id)
        }
    }

    private func fandomPalette(_ work: SavedWork) -> SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: CoverArt.workHue(fandoms: work.workFandoms, title: work.title))
    }

    /// "Oct 20 – 26", "October 2026", "2026 so far".
    private func periodName(_ timeline: ReadingHistoryTimeline) -> String {
        let period = timeline.period
        switch scope {
        case .week:
            let lastDay = period.end.addingTimeInterval(-1)
            return (period.start..<lastDay).formatted(.interval.month(.abbreviated).day())
        case .month:
            return period.start.formatted(.dateTime.month(.wide).year())
        case .year:
            let year = period.start.formatted(.dateTime.year())
            return timeline.isCurrent ? "\(year) so far" : year
        }
    }

    private func spokenPeriodName(_ timeline: ReadingHistoryTimeline) -> String {
        guard timeline.isCurrent else { return periodName(timeline) }
        return "This \(scope.title.lowercased())"
    }

    /// "this week", "in October 2026", for the empty period's line.
    private func periodNoun(_ timeline: ReadingHistoryTimeline) -> String {
        timeline.isCurrent ? "this \(scope.title.lowercased())" : "in \(periodName(timeline))"
    }

    /// Board 02's "Today" and "Yesterday", then the weekday and date.
    private func dayTitle(_ day: Date) -> String {
        let today = ReadingInsights.currentReadingDay(at: Date(), calendar: calendar)
        if calendar.isDate(day, inSameDayAs: today) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
           calendar.isDate(day, inSameDayAs: yesterday) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}

/// The scope's chart: board 02's week of bars with its average, History-Month's
/// calendar, History-Year's months. VoiceOver reads it as `summary`, one
/// sentence, rather than a stop per bar or day.
private struct ReadingHistoryChart: View {
    let timeline: ReadingHistoryTimeline
    let summary: String
    let hidesTime: Bool

    @Environment(ThemeManager.self) private var themeManager
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var chartHeight: CGFloat = 112
    @ScaledMetric(relativeTo: .body) private var yearChartHeight: CGFloat = 140
    @ScaledMetric(relativeTo: .footnote) private var monthCellHeight: CGFloat = 42

    var body: some View {
        Group {
            switch timeline.scope {
            case .week: weekChart
            case .month: monthCalendar
            case .year: yearChart
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary)
    }

    /// Board 02: a bar a day, the latest day solid, and the average as a dashed rule.
    private var weekChart: some View {
        let tint = themeManager.accentInk
        let latest = timeline.buckets.last { !$0.isFuture }?.start
        let average = timeline.averageBucketSeconds
        return Chart {
            ForEach(timeline.buckets) { bucket in
                BarMark(
                    x: .value("Day", bucket.start, unit: .day),
                    y: .value("Minutes", bucket.seconds / 60)
                )
                .foregroundStyle(bucket.start == latest ? tint : tint.opacity(0.55))
                .cornerRadius(4)
            }
            RuleMark(y: .value("Baseline", 0.0))
                .foregroundStyle(Color.primary.opacity(0.15))
                .lineStyle(StrokeStyle(lineWidth: 0.5))
            if average > 0 {
                RuleMark(y: .value("Average", average / 60))
                    .foregroundStyle(.secondaryInk)
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .trailing, spacing: 2) {
                        if !hidesTime {
                            Text("avg \(ReadingInsights.durationLabel(average))")
                                .font(.caption2)
                                .foregroundStyle(.secondaryInk)
                        }
                    }
            }
        }
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: .stride(by: .day)) { _ in
                AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
            }
        }
        .frame(height: chartHeight)
    }

    /// History-Month: the month as a calendar, each day shaded by time read.
    private var monthCalendar: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)
        let firstWeekday = calendar.firstWeekday
        let initials = calendar.veryShortWeekdaySymbols
        let leading = timeline.buckets.first.map {
            (calendar.component(.weekday, from: $0.start) - firstWeekday + 7) % 7
        } ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(0..<7, id: \.self) { offset in
                    let symbol = (firstWeekday - 1 + offset) % 7
                    Text(initials.indices.contains(symbol) ? initials[symbol] : "")
                        .font(.caption2)
                        .foregroundStyle(.secondaryInk)
                }
                ForEach(0..<leading, id: \.self) { _ in
                    Color.clear.frame(height: 1)
                }
                ForEach(timeline.buckets) { bucket in
                    monthCell(bucket)
                }
            }
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                Text("Less")
                ForEach([0.0, 15, 45, 75], id: \.self) { minutes in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(dayShade(minutes * 60))
                        .frame(width: 12, height: 12)
                }
                Text("More")
            }
            .font(.caption2)
            .foregroundStyle(.secondaryInk)
        }
    }

    private func monthCell(_ bucket: ReadingHistoryTimeline.Bucket) -> some View {
        let strong = bucket.seconds >= 3_600
        let isToday = calendar.isDate(
            bucket.start, inSameDayAs: ReadingInsights.currentReadingDay(at: Date(), calendar: calendar)
        )
        return VStack(spacing: 1) {
            Text("\(calendar.component(.day, from: bucket.start))")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(bucket.isFuture ? AnyShapeStyle(.tertiary) : AnyShapeStyle(strong
                    ? ThemeManager.label(on: themeManager.accentInk) : Color.primary))
            if bucket.seconds > 0, !hidesTime, !dynamicTypeSize.isAccessibilitySize {
                Text("\(Int((bucket.seconds / 60).rounded())) min")
                    .font(.caption2)
                    .foregroundStyle(strong ? AnyShapeStyle(ThemeManager.label(on: themeManager.accentInk).opacity(0.85)) : AnyShapeStyle(.secondaryInk))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity, minHeight: monthCellHeight)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(bucket.isFuture ? Color.clear : dayShade(bucket.seconds))
        )
        .overlay {
            if isToday {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(themeManager.accentInk, lineWidth: 2)
            }
        }
    }

    /// History-Month's four steps: none, under half an hour, under an hour, more.
    private func dayShade(_ seconds: Double) -> Color {
        let tint = themeManager.accentInk
        switch seconds {
        case ..<1: return themeManager.appTheme.glassFill(0.08)
        case ..<1_800: return tint.opacity(0.55)
        case ..<3_600: return tint.opacity(0.7)
        default: return tint.opacity(0.9)
        }
    }

    /// History-Year: hours a month, the works finished in it over each bar.
    ///
    /// The board stacks finished works *inside* the hours bar, two units on one
    /// scale; here the bar is hours alone and the finish count is its label.
    private var yearChart: some View {
        let tint = themeManager.accentInk
        let latest = timeline.buckets.last { !$0.isFuture }?.start
        return VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(timeline.buckets) { bucket in
                    BarMark(
                        x: .value("Month", bucket.start, unit: .month),
                        y: .value("Hours", bucket.seconds / 3_600)
                    )
                    .foregroundStyle(bucket.start == latest ? tint : tint.opacity(0.55))
                    .cornerRadius(3)
                    .annotation(position: .top, spacing: 2) {
                        if bucket.finishedCount > 0 {
                            Text("\(bucket.finishedCount)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(themeManager.accentInk)
                        }
                    }
                }
                RuleMark(y: .value("Baseline", 0.0))
                    .foregroundStyle(Color.primary.opacity(0.15))
                    .lineStyle(StrokeStyle(lineWidth: 0.5))
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { value in
                    AxisValueLabel(centered: true) {
                        if let date = value.as(Date.self) {
                            let isLatest = latest.map {
                                calendar.isDate(date, equalTo: $0, toGranularity: .month)
                            } ?? false
                            Text(date.formatted(.dateTime.month(.narrow)))
                                .font(.caption2.weight(isLatest ? .bold : .regular))
                                .foregroundStyle(
                                    isLatest
                                        ? AnyShapeStyle(themeManager.accentInk)
                                        : AnyShapeStyle(.secondaryInk)
                                )
                        }
                    }
                }
            }
            .frame(height: yearChartHeight)

            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(tint.opacity(0.55))
                        .frame(width: 10, height: 10)
                    Text("Hours read")
                }
                Text("Number above a bar = works finished")
            }
            .font(.caption2)
            .foregroundStyle(.secondaryInk)
        }
    }
}

/// A sitting's chapters as board 02's cells: read before in grey, this sitting
/// in the app colour, still to come pale. Past thirty chapters the gaps close
/// and the cells read as three runs, which is what they are at that size.
private struct ChapterCells: View {
    let span: ReadingHistoryTimeline.ChapterSpan
    let current: Color

    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = 6

    var body: some View {
        Canvas { context, size in
            let total = CGFloat(span.total)
            let gap: CGFloat = span.total > 30 ? 0 : 2
            let cell = min(28, max(0, (size.width - gap * (total - 1)) / total))
            for index in 0..<span.total {
                let chapter = index + 1
                let colour: Color = chapter < span.first
                    ? Color.secondary.opacity(0.55)
                    : chapter <= span.last ? current : Color.primary.opacity(0.1)
                let rect = CGRect(x: CGFloat(index) * (cell + gap), y: 0, width: cell, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: min(2, cell / 2)), with: .color(colour))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
