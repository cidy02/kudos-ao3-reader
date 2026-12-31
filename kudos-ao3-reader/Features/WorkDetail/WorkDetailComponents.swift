import SwiftUI

// Building blocks for the Work Details hub: the Overview quick-action grid tile
// and the pure label/state helpers behind it. Visual language matches the
// Account tab where the two hubs are playing the same role — the segmented
// section Picker uses Account's own `accountControlCardRow()` chrome, and
// `WorkQuickActionTile` shares `AccountShortcutGridTile`'s card corner —
// but work-content cards (tag/status/stats sections) deliberately keep the
// Library's standard `.cardRow()` geometry instead, exactly as
// `AccountControlStyle.swift` documents ("Work cards deliberately retain the
// library's standard geometry"). The two hubs are siblings in
// navigation-chrome, not in every card radius.
//
// The work's own identity — header, figure strip, resume card — moved to
// `WorkDetailIdentityBlock.swift` when it took artboard 1a's treatment: it is
// no longer a card, so it no longer belongs in a file about card chrome.

/// One state-aware shortcut tile for the Overview quick-action grid. Same card
/// chrome as `AccountShortcutGridTile`; `detail` carries the current state
/// ("In 2 Queues"), and `isBusy` swaps the glyph for a spinner while a
/// download/import is in flight.
struct WorkQuickActionTile: View {
    @Environment(ThemeManager.self) private var theme

    let title: String
    let systemImage: String
    var detail: String?
    var isBusy = false

    private let cornerRadius: CGFloat = SubjectMetrics.cornerRadius

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(.accentFill.opacity(0.12))
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .accentFill()
                } else {
                    Image(systemName: systemImage)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 36, height: 36)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            if let detail {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondaryInk)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, minHeight: 88)
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(theme.appTheme.cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(theme.appTheme.cardBorder, lineWidth: 0.5)
                )
                .shadow(
                    color: theme.appTheme.cardShadow.color,
                    radius: theme.appTheme.cardShadow.radius,
                    x: 0,
                    y: theme.appTheme.cardShadow.y
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        // .combine (not .isButton) — this tile's only call site (quickAction(_:)
        // in WorkDetailOverviewSections.swift) already wraps it in a real Button,
        // which supplies the trait on its own; adding it again here doubled the
        // "Button" announcement (HIG audit UI-2).
        .accessibilityElement(children: .combine)
    }
}

/// Pure label/state derivations for the Work Details quick actions and Library
/// rows, extracted from the old single-list view so the moved logic stays
/// unit-testable.
enum WorkDetailPresentation {
    /// Above the page's heading. `WorkDetailSkeleton` starts at the same place.
    static let headingTopInset: CGFloat = 20

    /// Widest single column. `readablePane` centres a region no wider than this.
    static let readablePaneWidth: CGFloat = 720

    /// Skeleton blocks under the handoff's gutter. That gutter sits inside the
    /// pane, so the column is the pane minus one gutter on each side.
    static var skeletonColumnMaxWidth: CGFloat {
        readablePaneWidth - 2 * SubjectMetrics.gutter
    }

    /// Read never says it downloads (owner, 2026-10-01): a copy fetched to
    /// read is bookkeeping, and "Download" means keeping a work.
    static func readAction(working: Bool, continueReading: Bool = false) -> (title: String, systemImage: String) {
        if working { return ("Opening…", "book") }
        return continueReading ? ("Continue Reading", "book") : ("Read", "book")
    }

    /// Continue Reading only while a reader holds a place (`SavedWork.hasReadingPosition`),
    /// the rule Home's "Start"/"Resume" uses. A last-opened date alone, which Clear
    /// Reading Positions keeps, reopens at the start: that is Read.
    static func continuesReading(_ work: SavedWork?) -> Bool {
        guard let work, !work.isFinished else { return false }
        return work.hasReadingPosition
    }

    /// The resume card's ring: nil unless a reader holds a place, so a remote work or
    /// a cleared one draws none. A held place with no fraction is honestly at 0%.
    static func resumeProgress(_ work: SavedWork?) -> Double? {
        guard let work, work.hasReadingPosition else { return nil }
        return work.readingProgress ?? 0
    }

    /// The completion chip. A saved copy uses `SavedWork.completionStatus` unless
    /// that is unknown; the remote flag answers only then. A complete import with
    /// no AO3 id is `.complete`, the same rule Home and Library draw.
    static func completionChip(work: SavedWork?, remoteIsComplete: Bool?) -> WorkCompletionStatus {
        if let status = work?.completionStatus, status != .unknown { return status }
        if let remoteIsComplete { return WorkCompletionStatus(isComplete: remoteIsComplete) }
        return .unknown
    }

    /// The download tile and row: whether the EPUB is on this device
    /// (`WorkDownload`), not the keep flag. Nil means not local yet — Download.
    struct DownloadState: Equatable {
        let title: String
        let systemImage: String
        let isOn: Bool
        let isEnabled: Bool
    }

    static func downloadState(_ action: WorkDownload.Action?) -> DownloadState {
        let filled = WorkActionLabels.downloadedSymbol
        return switch action {
        case nil, .download:
            DownloadState(
                title: "Download", systemImage: WorkActionLabels.downloadEmptySymbol, isOn: false, isEnabled: true
            )
        case .removeDownload:
            DownloadState(title: "Downloaded", systemImage: filled, isOn: true, isEnabled: true)
        case .keptBy:
            DownloadState(title: "Kept Offline", systemImage: filled, isOn: true, isEnabled: false)
        }
    }

    /// Compact tile labels; the Library row uses `WorkActionLabels.savedForLater`'s
    /// full wording for the same toggle. Icons match that pair (clock, not bookmark).
    static func laterAction(isQueued: Bool) -> (title: String, systemImage: String) {
        let icons = WorkActionLabels.savedForLater(isQueued: isQueued)
        return (
            isQueued ? "Remove from Want to Read" : "Want to Read",
            icons.systemImage
        )
    }

    /// The one line under "My copy" — spec 1a's "Downloaded · 2 queues · 1 tag".
    /// Only states what is true: a work in no queues says nothing about queues
    /// rather than "0 queues", and a work with nothing local at all says so in
    /// as many words instead of showing an empty line.
    static func myCopySummary(
        isDownloaded: Bool,
        queueCount: Int,
        tagCount: Int,
        collectionCount: Int
    ) -> String {
        var segments: [String] = []
        if isDownloaded {
            segments.append("Downloaded")
        }
        if queueCount > 0 {
            segments.append(pluralised(queueCount, "queue"))
        }
        if collectionCount > 0 {
            segments.append(pluralised(collectionCount, "collection"))
        }
        if tagCount > 0 {
            segments.append(pluralised(tagCount, "tag"))
        }
        if segments.isEmpty {
            return "You haven't saved anything on this device yet"
        }
        return segments.joined(separator: " · ")
    }

    /// One row of the page's My copy card (board 19): what this device holds about
    /// the work, with the one action that changes it where there is one.
    struct MyCopyRow: Equatable, Identifiable {
        enum Kind: Hashable { case progress, downloaded, tags, collections, queues, file }

        enum Action: Equatable {
            case edit, add

            var title: String {
                switch self {
                case .edit: "Edit"
                case .add: "Add"
                }
            }
        }

        let kind: Kind
        let label: String
        let value: String
        let action: Action?

        var id: Kind { kind }
    }

    /// The card's six rows in the board's order. Names are listed as given
    /// (callers sort them); an empty list says "None" rather than leaving the
    /// value blank, since the Add beside it needs something to answer.
    static func myCopyRows(
        progress: Double?, chapterNumber: Int?, downloadedAt: Date?,
        tags: [String], collections: [String], queues: [String],
        hasFile: Bool, fileSize: String?, fileKind: String = "EPUB"
    ) -> [MyCopyRow] {
        // Board 19's "Ch 7 · 58%": the chapter the Resume card above names, then the work.
        var progressValue = "Not started"
        if let percent = WorkReadingPosition.cardProgressLabel(progress: progress) {
            progressValue = chapterNumber.map { "Ch \($0) · " + percent } ?? percent
        }
        var fileValue = "Not on this device"
        if hasFile {
            fileValue = fileSize.map { fileKind + " · " + $0 } ?? fileKind
        }
        return [
            MyCopyRow(kind: .progress, label: "Progress", value: progressValue, action: nil),
            MyCopyRow(
                kind: .downloaded, label: "Downloaded",
                value: downloadedAt.map { WorkStat.displayDate($0) } ?? "Not recorded",
                action: .edit
            ),
            MyCopyRow(kind: .tags, label: "Your Tags", value: listed(tags), action: .add),
            MyCopyRow(kind: .collections, label: "Collections", value: listed(collections), action: .add),
            MyCopyRow(kind: .queues, label: "Queues", value: listed(queues), action: .add),
            MyCopyRow(kind: .file, label: "File", value: fileValue, action: nil)
        ]
    }

    private static func listed(_ names: [String]) -> String {
        names.isEmpty ? "None" : names.joined(separator: ", ")
    }

    private static func pluralised(_ count: Int, _ noun: String) -> String {
        if count == 1 {
            return "1 " + noun
        }
        return String(count) + " " + noun + "s"
    }

    static func queueLabel(count: Int) -> String {
        count == 0 ? "Add to Queue" : "In \(count) Queue\(count == 1 ? "" : "s")"
    }

    static func collectionLabel(count: Int) -> String {
        count == 0 ? "Add to Collection" : "In \(count) Collection\(count == 1 ? "" : "s")"
    }

    /// What the detail should do after "Remove from Later" possibly soft-deleted
    /// a queue-only record: keep showing the (still-live) local work, fall back
    /// to remote/AO3 state, or — only when there is nothing left to show — dismiss
    /// so the screen can't keep mutating a Recently Deleted record.
    enum PostRemovalAction: Equatable {
        case keepLocal
        case showRemote
        case dismiss
    }

    static func postRemovalAction(
        isPendingDeletion: Bool, hasRemoteSource: Bool
    ) -> PostRemovalAction {
        guard isPendingDeletion else { return .keepLocal }
        return hasRemoteSource ? .showRemote : .dismiss
    }

    /// Sparse AO3 blurb built from a local record so Work Details can stay open
    /// after a queue-only remove soft-deletes the local copy (opened from Library
    /// with no separate `remote` payload).
    static func summaryFromLocal(_ work: SavedWork) -> AO3WorkSummary? {
        guard let id = work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL) else {
            return nil
        }
        let authors = work.author
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return AO3WorkSummary(
            id: id,
            title: work.title,
            authors: authors,
            authorIdentities: work.verifiedAuthorIdentities,
            fandoms: work.workFandoms,
            rating: work.rating,
            warnings: work.workWarnings,
            categories: work.workCategories,
            relationships: work.workRelationships,
            characters: work.workCharacters,
            isComplete: work.isComplete,
            dateUpdated: work.dateUpdated,
            tags: work.workFreeforms,
            summary: work.summary,
            language: work.language,
            words: work.wordCount > 0 ? work.wordCount : nil,
            chapters: work.chapters,
            comments: work.comments > 0 ? work.comments : nil,
            kudos: work.kudos > 0 ? work.kudos : nil,
            bookmarks: work.bookmarks > 0 ? work.bookmarks : nil,
            hits: work.hits > 0 ? work.hits : nil,
            seriesTitle: work.seriesTitle.isEmpty ? nil : work.seriesTitle,
            seriesURL: work.seriesURL.isEmpty ? nil : work.seriesURL,
            seriesPosition: work.seriesPosition > 0 ? work.seriesPosition : nil
        )
    }

    /// The label for this work: on the phone test build an HTML copy on the device
    /// is offline, whatever the EPUB status says.
    static func preservationStatusLabel(for work: SavedWork) -> String {
        if !WorkReaderPreparation.hasReadableEPUB(for: work), AO3HTMLLibraryStore.hasReadableHTML(for: work) {
            return "Offline (HTML copy)"
        }
        if work.epubPreservationStatus == .preserving, !ReadingQueueService.isPreservingNow(work) {
            return preservationStatusLabel(.queued)
        }
        return preservationStatusLabel(work.epubPreservationStatus)
    }

    /// The copy on the device: the EPUB, or on the phone test build the HTML file.
    static func localCopy(for work: SavedWork) -> (url: URL, kind: String)? {
        if WorkReaderPreparation.hasReadableEPUB(for: work) { return (work.fileURL, "EPUB") }
        if AO3HTMLLibraryStore.hasReadableHTML(for: work) { return (AO3HTMLLibraryStore.htmlURL(for: work), "HTML") }
        return nil
    }

    static func preservationStatusLabel(_ status: EPUBPreservationStatus) -> String {
        switch status {
        case .preserved: "Preserved offline"
        case .preserving: "Preserving…"
        case .queued: "Preservation queued"
        case .failed, .missingFile: "Needs restore"
        case .notPreserved: "Not preserved"
        }
    }

    /// On-disk EPUB size, formatted, or nil when the file doesn't exist.
    static func fileSizeLabel(forFileAt url: URL) -> String? {
        guard let value = try? FileManager.default.attributesOfItem(atPath: url.path)[.size],
              let bytes = (value as? NSNumber)?.int64Value
        else { return nil }
        return LocalStorageFootprint.formatted(bytes: bytes)
    }
}
