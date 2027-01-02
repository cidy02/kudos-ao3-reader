import SwiftData
import SwiftUI

/// 1ai: an Abandoned row's "one-tap way back to In progress". Writes the stored
/// override (`WorkLifecycle.keepInProgress`) so the threshold cannot re-abandon it.
struct MoveBackToInProgressButton: View {
    let work: SavedWork
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true

    @ScaledMetric(relativeTo: .footnote) private var buttonLabelSize: CGFloat = 12.5

    var body: some View {
        Button {
            Self.moveBack(work, in: context, gate: gate, hideMature: hideMature)
        } label: {
            Label("Move back to In progress", systemImage: "arrow.uturn.backward")
                .font(.system(size: buttonLabelSize, weight: .medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    SubjectMetrics.controlShape(dynamicTypeSize)
                        .fill(Color.primary.opacity(0.08))
                        .strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5)
                )
        }
        // Borderless so the row's own navigation link does not take the tap.
        .buttonStyle(.borderless)
        .minimumHitTarget()
        .foregroundStyle(.primary)
    }

    static func canMoveBack(_ work: SavedWork, gate: PrivacyGate, hideMature: Bool) -> Bool {
        LibraryWorkSwipePrivacy.allowsRowActions(for: work, gate: gate, hideMature: hideMature)
            && ReadingLogService.isAbandoned(work: work)
    }

    static func moveBack(_ work: SavedWork, in context: ModelContext, gate: PrivacyGate, hideMature: Bool) {
        guard work.modelContext != nil, !work.isPendingDeletion, canMoveBack(work, gate: gate, hideMature: hideMature)
        else { return }
        WorkLifecycle.keepInProgress(work, in: context)
    }
}

/// The three facts spec **1ah** puts under a history row: how long this work has
/// been read for, how many times it has been finished, and whether AO3 has posted
/// anything since the last visit.
///
/// These are the facts a history row has that a library row does not, which is the
/// whole reason History is its own surface rather than a filter — so they are drawn
/// as their own strip rather than folded into the shared `WorkRow` metadata line,
/// where they would appear on six other screens that have no log behind them.
struct ReadingHistoryFactsStrip: View {
    /// Which of the three facts to draw.
    ///
    /// A style rather than a second view: 1ah and 1aj draw the same footer and
    /// differ only in whether the changed-since fact appears, so the alternative
    /// is the same rules written twice.
    enum Style: Equatable {
        /// 1ah: time read, reread count, and what is new since the last visit.
        case history
        /// 1aj: time read and the reread count. Favorites drops the changed-since
        /// fact and nothing else — the two artboards draw an identical footer
        /// otherwise, down to the hairline above it.
        case favorites
    }

    let summary: WorkReadingSummary
    /// AO3's current posted-chapter count, against `summary.chapterCountAtLastVisit`.
    /// Unused by `.rereadOnly`, which draws no chapter fact.
    let postedChapterCount: Int
    let palette: SubjectPalette
    var style: Style = .history
    /// 'Hide Reading Time', which Reading History follows.
    var hidesTime = false

    @ScaledMetric(relativeTo: .caption) private var factSize: CGFloat = 11.5

    /// 1ah: "What this page adds sits on a hairline underneath" — tinted
    /// words on the rule, not boxed chips.
    var body: some View {
        // With the time hidden, a row with nothing else to say draws nothing.
        if !hidesTime || summary.finishCount > 1 || (style == .history && newChapterCount > 0) {
            VStack(alignment: .leading, spacing: 8) {
                SubjectRowSeparator(inset: 0)
                facts
            }
        }
    }

    private var facts: some View {
        FlowLayout(spacing: 12, rowSpacing: 6) {
            if summary.totalSeconds > 0, !hidesTime {
                fact(ReadingInsights.durationLabel(summary.totalSeconds))
            }
            // "Read ×2" is the *finish* count, not the visit count: two sittings of
            // one read-through is one read, and the spec's own note ties the reread
            // count to finishing sessions.
            if summary.finishCount > 1 {
                fact("Read ×\(summary.finishCount)", tint: .subjectFavoriteGold)
            }
            if style == .history, newChapterCount > 0 {
                fact(
                    newChapterCount == 1 ? "1 new chapter" : "\(newChapterCount) new chapters",
                    tint: palette.accent
                )
            }
        }
    }

    /// Only counts up. AO3 chapter counts can fall — a chapter is deleted, or an
    /// orphaned work is re-imported — and "−2 new chapters" is not a thing. A zero
    /// baseline means the visit predates chapter-count recording, where the honest
    /// answer is to say nothing rather than to claim every chapter is new.
    private var newChapterCount: Int {
        guard summary.chapterCountAtLastVisit > 0 else { return 0 }
        return max(0, postedChapterCount - summary.chapterCountAtLastVisit)
    }

    private func fact(_ text: String, tint: Color? = nil) -> some View {
        Text(text)
            .font(.system(size: factSize, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondaryInk))
    }
}
