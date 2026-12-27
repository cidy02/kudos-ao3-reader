import Foundation
import SwiftData
import SwiftUI

struct HomeQueueRow: View {
    let queue: ReadingQueue
    var precomputedSmartWorks: [SavedWork]?
    var horizontalPadding: CGFloat = 16
    let onOpenQueue: () -> Void
    let onStartWork: (SavedWork) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PrivacyGate.self) private var gate
    @Environment(ThemeManager.self) private var themeManager
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Environment(\.accentFill) private var accentFill

    init(
        queue: ReadingQueue,
        precomputedSmartWorks: [SavedWork]? = nil,
        horizontalPadding: CGFloat = 16,
        onOpenQueue: @escaping () -> Void,
        onStartWork: @escaping (SavedWork) -> Void
    ) {
        self.queue = queue
        self.precomputedSmartWorks = precomputedSmartWorks
        self.horizontalPadding = horizontalPadding
        self.onOpenQueue = onOpenQueue
        self.onStartWork = onStartWork
    }

    /// The up-next work's measured chapters, so its "Ch N" matches its bars elsewhere.
    @State private var upNextLengths: ChapterLengths?

    private struct ResolvedState {
        let upNextWork: SavedWork?
        let worksBehind: [SavedWork]
        let emptyUpNextLabel: String
        let leftCount: Int
        let queueProgress: ReadingQueueFacts.Progress
        let queueFills: [Double]

        var isResume: Bool {
            // Not `readingProgress`: it guesses 1/N from AO3's chapter count for a work never opened.
            QueueUpNextAction.continues(upNextWork)
        }

        var actionTitle: String {
            QueueUpNextAction.title(for: upNextWork)
        }
    }

    private func resolveState() -> ResolvedState {
        let memberships = queue.kind == .smart ? [] : ReadingQueueService.orderedMemberships(in: queue)
        let queuedWorks: [SavedWork] = if queue.kind == .smart {
            precomputedSmartWorks ?? ReadingQueueService.orderedWorks(in: queue)
        } else {
            memberships.compactMap(\.work)
        }
        let visibleWorks = LibraryWorkSwipePrivacy.actionableWorks(queuedWorks, gate: gate, hideMature: hideMature)
        let visibleIDs = Set(visibleWorks.map(\.id))
        let visibleMemberships = memberships.filter { $0.work.map { visibleIDs.contains($0.id) } ?? false }
        let upNextWork: SavedWork?
        let worksBehind: [SavedWork]
        let emptyLabel: String
        let noVisibleWorks = visibleWorks.isEmpty ? ReadingQueueFacts.noVisibleWorksLabel(
            kind: queue.kind, works: queuedWorks, gate: gate, hideMature: hideMature, mode: matureMode
        ) : nil
        if queue.kind == .smart {
            upNextWork = visibleWorks.first { !$0.isFinished }
            if let first = upNextWork {
                let rest = visibleWorks.filter { $0.id != first.id }
                worksBehind = Array(([first] + rest).prefix(CoverStackLayout.maxBacks))
            } else {
                worksBehind = Array(visibleWorks.prefix(CoverStackLayout.maxBacks))
            }
            emptyLabel = noVisibleWorks ?? "All finished"
        } else {
            let split = ReadingQueueFacts.upNext(inMemberships: visibleMemberships)
            upNextWork = split.upNext
            var ordered = split.inLine
            if let upNext = split.upNext { ordered.insert(upNext, at: 0) }
            worksBehind = Array(ordered.prefix(CoverStackLayout.maxBacks))
            if let noVisibleWorks {
                emptyLabel = noVisibleWorks
            } else {
                let partition = ReadingQueueFacts.partition(memberships: visibleMemberships)
                if !partition.new.isEmpty {
                    emptyLabel = partition.new.count == 1
                        ? "1 new to sort"
                        : "\(partition.new.count) new to sort"
                } else if !partition.waiting.isEmpty {
                    emptyLabel = "Waiting for new chapters"
                } else {
                    emptyLabel = "All finished"
                }
            }
        }
        return ResolvedState(
            upNextWork: upNextWork,
            worksBehind: worksBehind,
            emptyUpNextLabel: emptyLabel,
            leftCount: visibleWorks.count { !$0.isFinished },
            queueProgress: ReadingQueueFacts.progress(of: visibleWorks.map(\.readingState)),
            queueFills: visibleWorks.map { ReadingQueueFacts.segmentFill(for: $0) }
        )
    }

    private func metaLine(for state: ResolvedState) -> String {
        guard let work = state.upNextWork else { return "No works" }
        var parts: [String] = []
        let author = work.author.trimmingCharacters(in: .whitespacesAndNewlines)
        if !author.isEmpty { parts.append(author) }
        if state.isResume {
            if let progress = work.readingProgress, progress > 0 {
                parts.append(WorkCoverMetadata.reading(
                    chapters: work.chapters, progress: progress, weights: upNextLengths?.positions
                ))
            } else if !work.chapters.isEmpty {
                parts.append("Ch \(work.chapters)")
            }
        } else {
            if work.wordCount > 0 {
                parts.append("\(work.wordCount.formatted()) words")
                if let estimate = ReadingQueueFacts.readingTimeEstimate(wordCount: work.wordCount) {
                    parts.append(estimate)
                }
            }
            if !work.hasEPUB {
                parts.append("not downloaded")
            }
        }
        return parts.joined(separator: " · ")
    }

    private var palette: SubjectPalette {
        themeManager.appTheme.subjectPalette(hue: queue.displayHue, pickedHex: queue.colorHex)
    }

    var body: some View {
        let state = resolveState()
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        coverButton(worksBehind: state.worksBehind)
                        detailsButton(state: state)
                    }
                    if state.upNextWork != nil {
                        HStack {
                            Spacer(minLength: 0)
                            startButton(state: state)
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    coverButton(worksBehind: state.worksBehind)
                    detailsButton(state: state)
                    startButton(state: state)
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, 11)
        .modifier(QueueCardMenu(queue: queue))
        .task(id: ChapterLengthCache.taskKey(for: state.upNextWork)) {
            guard let upNextWork = state.upNextWork else { upNextLengths = nil; return }
            upNextLengths = await ChapterLengthCache.lengths(for: upNextWork)
        }
    }

    private func coverButton(worksBehind: [SavedWork]) -> some View {
        Button(action: onOpenQueue) {
            StackedWorkCover(
                kind: .queue,
                name: queue.displayName,
                identity: queue.id,
                hue: queue.hue,
                pickedHex: queue.colorHex,
                backs: worksBehind,
                size: CGSize(width: 52, height: 52)
            )
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }

    private func detailsButton(state: ResolvedState) -> some View {
        Button(action: onOpenQueue) {
            VStack(alignment: .leading, spacing: 1) {
                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: queue.displayName)
                    : queue.displayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                if let work = state.upNextWork {
                    Text(dynamicTypeSize.isAccessibilitySize
                        ? AccessibilitySoftBreak.opportunities(in: work.title)
                        : work.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                    HStack(spacing: 8) {
                        QueueProgressStrip(
                            progress: state.queueProgress,
                            palette: palette,
                            fills: state.queueFills,
                            height: 4,
                            gap: 3
                        )
                        .frame(maxWidth: .infinity)

                        Text("\(state.leftCount) to go")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                    }
                    .padding(.vertical, 2)

                    Text(metaLine(for: state))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                } else {
                    Text(state.emptyUpNextLabel)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func startButton(state: ResolvedState) -> some View {
        if let work = state.upNextWork {
            Button {
                guard LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature) else { return }
                onStartWork(work)
            } label: {
                Text(state.actionTitle)
                    .font(.subheadline.weight(.semibold))
                    // The theme's app colour (Sepia brown), not the fixed asset red.
                    .foregroundStyle(.accentInk)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(accentFill.opacity(0.10), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(state.actionTitle) \(work.title)")
        }
    }
}
