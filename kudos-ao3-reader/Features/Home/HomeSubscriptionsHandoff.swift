import SwiftUI

/// How Home's Subscriptions section loads. It is the only section that waits on AO3, so
/// it hands off on its own: slow or failed, the sections around it are left alone.
enum HomeSubscriptionsHandoff {
    static let countKey = "home.subscriptions"

    /// `hasAnswer` is false until this session's list has loaded or failed once. After
    /// that a refresh keeps what is on screen, the empty and failed states included:
    /// pull to refresh has its own spinner.
    ///
    /// While the saved session is being restored at launch, nobody knows yet whether to
    /// ask the reader to log in.
    static func phase(
        isLoggedIn: Bool, isRestoring: Bool = false, hasRows: Bool, hasAnswer: Bool, loadFailed: Bool
    ) -> LoadingHandoffPhase {
        if hasRows { return .loaded }
        guard isLoggedIn else { return isRestoring ? .loading : .empty }
        guard hasAnswer else { return .loading }
        return loadFailed ? .failed : .empty
    }

    /// What the notice over kept rows says. With no rows the failed state says it instead.
    static func refreshNotice(failure: String?, rowCount: Int) -> String? {
        rowCount > 0 ? failure : nil
    }

    /// As many rows as last time, never more than the section shows.
    static func skeletonCount(defaults: UserDefaults = .standard) -> Int {
        SkeletonRowCount.rows(
            key: countKey, screenful: HomeBoardCopy.subscriptionVisibleRowLimit, defaults: defaults
        )
    }
}

/// The section's skeleton rows. They take no space until the skeleton has shown: four
/// remembered rows would push the sections below down, and a fast answer of one row
/// would pull them back up.
struct HomeSubscriptionsSkeletonRows<Row: View>: View {
    let handoff: LoadingHandoffModel
    let phase: LoadingHandoffPhase
    let count: Int
    let landed: Int
    @ViewBuilder let row: (Int) -> Row

    var body: some View {
        if handoff.skeletonDidShow, handoff.stage(for: phase) != .waiting {
            LoadingHandoffSkeletonRows(
                handoff, phase: phase, sectionName: "Subscriptions", count: count, landed: landed, row: row
            )
        }
    }
}

/// `HomeNewChapterRow` as AO3's subscriptions page fills it: symbols, title and byline,
/// each as tall as the real one at every text size, and an empty chapter-bar slot the
/// height the real row keeps whether or not its bars are known yet.
struct HomeUpdateRowSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(WorkSymbolPlacement.storageKey) private var symbolPlacement: WorkSymbolPlacement = .defaultValue

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if symbolPlacement == .beside {
                symbols(.grid, tileSize: 24)
            }
            VStack(alignment: .leading, spacing: 4) {
                SkeletonWaitingSlot {
                    SkeletonLineBox(font: .body.weight(.semibold), height: 17, width: 200)
                }
                if symbolPlacement == .underTitle {
                    symbols(.row, tileSize: 18)
                }
                // The real row's chapter-bar slot.
                Color.clear.frame(height: HomeNewChapterRow.barSlotHeight)
                SkeletonLineBox(font: .footnote, height: 13, width: 220)
                    .skeletonShimmer()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .accessibilityHidden(true)
    }

    /// The real grid, hidden, so the block is exactly its size.
    private func symbols(_ arrangement: WorkStatusIconGrid.Arrangement, tileSize: CGFloat) -> some View {
        WorkStatusIconGrid(
            rating: nil,
            categories: [],
            warnings: [],
            completion: .unknown,
            tileSize: tileSize,
            announcesToVoiceOver: false,
            arrangement: arrangement,
            backed: true
        )
        .hidden()
        .overlay {
            RoundedRectangle(
                cornerRadius: WorkStatusIconGrid.backingCornerRadius(tileSize: tileSize), style: .continuous
            )
            .fill(SkeletonBlock.fill(theme: themeManager?.appTheme, increaseContrast: contrast == .increased))
        }
        .skeletonShimmer()
    }
}
