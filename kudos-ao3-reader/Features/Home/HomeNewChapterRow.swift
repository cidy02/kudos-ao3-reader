import Foundation
import SwiftData
import SwiftUI

struct HomeNewChapterRow: View {
    var work: SavedWork?
    var remote: AO3WorkSummary?
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelection: (() -> Void)?
    var onSelect: (() -> Void)?
    var onEnriched: ((AO3WorkSummary) -> Void)?

    static let barSlotHeight: CGFloat = 16

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PrivacyGate.self) private var gate
    @Environment(DownloadQueue.self) private var downloads
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var mode: MaturePrivacyMode = .obscure
    @AppStorage(WorkSymbolPlacement.storageKey) private var symbolPlacement: WorkSymbolPlacement = .defaultValue

    @State private var enrichedRemote: AO3WorkSummary?
    /// Measured chapter lengths for a downloaded work (word-count bar heights).
    @State private var chapterLengths: ChapterLengths?

    init(
        work: SavedWork,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        onToggleSelection: (() -> Void)? = nil,
        onSelect: (() -> Void)? = nil
    ) {
        self.work = work
        self.remote = nil
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
        self.onSelect = onSelect
        self.onEnriched = nil
    }

    init(
        remote: AO3WorkSummary,
        onSelect: (() -> Void)? = nil,
        onEnriched: ((AO3WorkSummary) -> Void)? = nil
    ) {
        self.work = nil
        self.remote = remote
        self.isSelecting = false
        self.isSelected = false
        self.onToggleSelection = nil
        self.onSelect = onSelect
        self.onEnriched = onEnriched
    }

    private var displayedRemote: AO3WorkSummary? {
        enrichedRemote ?? remote
    }

    private var blurred: Bool {
        if let work {
            return gate.isBlurred(work, enabled: hideMature, mode: mode)
        }
        return displayedRemote.map { gate.isBlurred($0, enabled: hideMature, mode: mode) } ?? false
    }

    private var isHidden: Bool {
        if let work {
            return gate.isHidden(work, enabled: hideMature, mode: mode)
        }
        return displayedRemote.map { gate.isHidden($0, enabled: hideMature, mode: mode) } ?? false
    }

    private var newCount: Int {
        if let work {
            return max(0, work.postedChapterCount - work.knownChapterCount)
        }
        if let displayedRemote {
            return SubscriptionWatermarks.newChapterCount(
                for: displayedRemote,
                watermarks: SubscriptionWatermarks.load()
            )
        }
        return 0
    }

    private var rowTitle: String {
        work?.title ?? displayedRemote?.title ?? ""
    }

    private var downloadStatus: String? {
        guard let work, !gate.isConcealed(work, enabled: hideMature) else { return nil }
        return downloads.rowStatus(for: work)
    }

    private var rowRating: String? {
        if let rating = work?.rating, !rating.isEmpty { return rating }
        if let rating = displayedRemote?.rating, !rating.isEmpty { return rating }
        return nil
    }

    private var rowCategories: [String] {
        work?.workCategories ?? displayedRemote?.categories ?? []
    }

    private var rowWarnings: [String] {
        work?.workWarnings ?? displayedRemote?.warnings ?? []
    }

    private var rowCompletion: WorkCompletionStatus {
        if let status = work?.completionStatus { return status }
        if let displayedRemote {
            return WorkCompletionStatus(isComplete: displayedRemote.isComplete)
        }
        return .unknown
    }

    private var metaText: String {
        if let work {
            let author = work.author.trimmingCharacters(in: .whitespacesAndNewlines)
            let fandom = work.workFandoms.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(FandomDisplayName.bareTitle)
            let storedDate = work.dateUpdated.trimmingCharacters(in: .whitespacesAndNewlines)
            let when = storedDate.isEmpty ? nil : WorkStat.displayDate(storedDate)
            return [author.isEmpty ? nil : author, fandom, when]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        if let remote = displayedRemote {
            let author = remote.authorText.trimmingCharacters(in: .whitespacesAndNewlines)
            let fandom = remote.fandoms.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .map(FandomDisplayName.bareTitle)
            let storedDate = remote.dateUpdated.trimmingCharacters(in: .whitespacesAndNewlines)
            let when = storedDate.isEmpty ? nil : WorkStat.displayDate(storedDate)
            return [author.isEmpty ? nil : author, fandom, when]
                .compactMap { $0 }
                .joined(separator: " · ")
        }
        return ""
    }

    private var chapterBarLayout: ChapterBarLayout {
        if let work {
            return Self.chapterBarLayout(for: work, chapterLengths: chapterLengths, newCount: newCount)
        }
        if let remote = displayedRemote {
            return ChapterBarModel.layout(
                chapters: remote.chapters,
                progress: nil,
                weights: nil,
                newChapterCount: newCount,
                scale: .row
            )
        }
        return ChapterBarLayout()
    }

    static func chapterBarLayout(
        for work: SavedWork,
        chapterLengths: ChapterLengths? = nil,
        newCount: Int = 0
    ) -> ChapterBarLayout {
        ChapterBarModel.layout(
            chapters: work.chapters,
            progress: work.startedReadingProgress,
            isFinished: work.isFinished,
            weights: chapterLengths?.positions,
            heights: chapterLengths?.words,
            newChapterCount: newCount,
            scale: .row
        )
    }

    var body: some View {
        Group {
            if isHidden {
                EmptyView()
            } else if let work {
                localBody(work: work)
            } else if let remote = displayedRemote {
                remoteBody(remote: remote)
            }
        }
        .task(id: remote?.id) {
            if let remote {
                let result = await AO3SparseWorkEnricher.shared.enrich(remote)
                enrichedRemote = result
                if let result { onEnriched?(result) }
            }
        }
    }

    @ViewBuilder
    private func localBody(work: SavedWork) -> some View {
        Group {
            if blurred {
                obscuredBody { gate.reveal(work) }
            } else if isSelecting {
                Button { onToggleSelection?() } label: { rowContent }
                    .buttonStyle(.plain)
                    .localWorkContextMenu(work: work, onSelect: onSelect)
                    .accessibilityLabel([work.title, downloadStatus].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityValue(isSelected ? "Selected" : "Not selected")
                    .accessibilityHint("Double-tap to \(isSelected ? "deselect" : "select") this work.")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                NavigationLink(value: LocalWorkDestination.reader(work)) {
                    rowContent
                }
                .buttonStyle(.plain)
                .localWorkContextMenu(work: work, onSelect: onSelect)
            }
        }
        .downloadDimmed(work)
        .task(id: ChapterLengthCache.taskKey(for: work)) {
            chapterLengths = await ChapterLengthCache.lengths(for: work)
        }
    }

    @ViewBuilder
    private func remoteBody(remote: AO3WorkSummary) -> some View {
        if blurred {
            obscuredBody { gate.reveal(remote) }
        } else {
            NavigationLink(value: remote) {
                rowContent
            }
            .buttonStyle(.plain)
            .remoteWorkContextMenu(work: remote)
        }
    }

    @ViewBuilder
    private func obscuredBody(reveal: @escaping () -> Void) -> some View {
        rowContent.concealedForPrivacy(true, reveal: reveal)
    }

    private func rowSymbols(_ arrangement: WorkStatusIconGrid.Arrangement) -> some View {
        WorkStatusIconGrid(
            rating: rowRating,
            categories: rowCategories,
            warnings: rowWarnings,
            completion: rowCompletion,
            tileSize: arrangement == .row ? 18 : 24,
            announcesToVoiceOver: true,
            arrangement: arrangement,
            backed: true
        )
    }

    private var rowContent: some View {
        HStack(alignment: .center, spacing: 12) {
            if isSelecting {
                WorkSelectionBubble(isSelected: isSelected)
                    .opacity(blurred ? 0 : 1)
            }

            if symbolPlacement == .beside {
                rowSymbols(.grid)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: rowTitle)
                    : rowTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                if symbolPlacement == .underTitle {
                    rowSymbols(.row)
                }

                // The slot keeps its height with no bars, so a row whose bars arrive
                // later (or never) is as tall as its skeleton and does not move.
                ChapterBars(
                    layout: chapterBarLayout,
                    scale: .row,
                    height: Self.barSlotHeight
                )
                .frame(maxWidth: .infinity, minHeight: Self.barSlotHeight, alignment: .leading)

                Text(dynamicTypeSize.isAccessibilitySize
                    ? AccessibilitySoftBreak.opportunities(in: metaText)
                    : metaText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)

                if let downloadStatus {
                    Text(downloadStatus).font(.caption.weight(.medium)).foregroundStyle(.accentInk)
                }
                if let preservation = work?.preservationState.badgeLabel {
                    WorkStateBadge(text: preservation, symbol: work?.preservationState.badgeSymbol ?? "")
                        .font(.caption2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            WorkPlusBadge(count: newCount)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }
}
