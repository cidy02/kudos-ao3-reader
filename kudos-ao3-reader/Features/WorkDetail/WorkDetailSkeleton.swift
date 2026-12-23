import SwiftUI

// Work Detail's first-load shape, built from the skeleton kit (blocks and lines)
// to match the landed page: identity, the symbol strip, the detail Resume card,
// the stats card, and the start of the summary. No board file shipped with this
// pilot, so spacing follows `SubjectMetrics` and the page's own accessibility
// branches (`WorkStatusIconGrid.workDetailArrangement`, the stats card's stacked
// list) instead of inventing a second layout.
//
// The skeleton names nothing about the work. A concealed work never reaches it:
// `workPrivacyBoundary` replaces the page with the cover.

struct WorkDetailSkeleton: View {
    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var kickerHeight: CGFloat = 12
    @ScaledMetric(relativeTo: .title) private var titleHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var authorHeight: CGFloat = 17
    @ScaledMetric(relativeTo: .caption2) private var statLabelHeight: CGFloat = 11
    @ScaledMetric(relativeTo: .headline) private var statValueHeight: CGFloat = 17

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            identity
            symbols
            resumeCard
            stats
            summary
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .skeletonShimmer()
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonTextLine(height: kickerHeight, width: 120)
            SkeletonTextLine(height: titleHeight, width: 240)
            SkeletonTextLine(height: authorHeight, width: 160)
        }
    }

    @ViewBuilder
    private var symbols: some View {
        if WorkStatusIconGrid.workDetailArrangement(for: dynamicTypeSize) == .verticalList {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<4, id: \.self) { _ in
                    HStack(spacing: 8) {
                        SkeletonBlock(height: 22, width: 22, cornerRadius: 6)
                        SkeletonTextLine(height: authorHeight, width: 140)
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { _ in
                    SkeletonBlock(height: 22, width: 22, cornerRadius: 6)
                }
            }
        }
    }

    private var resumeCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                if dynamicTypeSize.isAccessibilitySize {
                    SkeletonTextLine(height: authorHeight, width: 180)
                } else {
                    HStack(spacing: 12) {
                        SkeletonBlock(height: 40, width: 40, cornerRadius: 20)
                        SkeletonTextLine(height: authorHeight, width: 180)
                    }
                }
                SkeletonBlock(height: ResumeCardVariant.detail.barsHeight, cornerRadius: 8)
                resumeActions
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var resumeActions: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                SkeletonBlock(height: ResumeCardVariant.detail.primaryHeight, cornerRadius: 22)
                SkeletonBlock(height: ResumeCardVariant.detail.primaryHeight, cornerRadius: 22)
            }
        } else {
            HStack(spacing: 10) {
                SkeletonBlock(height: ResumeCardVariant.detail.primaryHeight, cornerRadius: 22)
                SkeletonBlock(height: 44, width: 44, cornerRadius: 22)
                SkeletonBlock(height: 44, width: 44, cornerRadius: 22)
            }
        }
    }

    @ViewBuilder
    private var stats: some View {
        card {
            // The stats card already stacks one labelled row per figure at
            // accessibility sizes (`SubjectFormRow`: label over value, 12×14).
            // A side-by-side pair clips the figure at AX5, which is why this
            // branch stays.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 0) {
                    ForEach(0..<9, id: \.self) { _ in
                        statRow
                    }
                }
            } else {
                VStack(spacing: 14) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 8) {
                            ForEach(0..<3, id: \.self) { _ in
                                VStack(spacing: 4) {
                                    SkeletonTextLine(height: statLabelHeight, width: 52)
                                    SkeletonTextLine(height: statValueHeight, width: 36)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
        }
    }

    private var statRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            SkeletonTextLine(height: authorHeight, width: 88)
            SkeletonTextLine(height: authorHeight, width: 48)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonTextLine(height: authorHeight, width: 96)
            SkeletonTextLine(height: kickerHeight, width: nil)
            SkeletonTextLine(height: kickerHeight, width: 220)
        }
    }

    /// Same panel as `WorkDetailStatsCard`: `subjectPanelFill`, and the light
    /// hairline. `cardSurface` is white on the light page, so the cards vanished.
    private var cardFill: Color {
        themeManager?.appTheme.subjectPanelFill ?? Color.primary.opacity(0.05)
    }

    private var cardHairline: Color {
        guard themeManager?.appTheme == .light else { return .clear }
        return themeManager?.appTheme.glassStroke(0.13) ?? .clear
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
        return content()
            .background { shape.fill(cardFill) }
            .overlay { shape.strokeBorder(cardHairline, lineWidth: 0.5) }
    }
}

/// Debug-only hold so a reviewer can see Work Detail's skeleton on the demo
/// library, where the network is blocked and a saved work is ready immediately.
/// Release builds report no delay.
enum WorkDetailDebugDelay {
    #if DEBUG
    /// Launch argument `-KudosDebugWorkDetailDelay <seconds>`. UserDefaults
    /// maps that argument; this type only reads it.
    static let defaultsKey = "KudosDebugWorkDetailDelay"

    static var seconds: TimeInterval {
        let value = UserDefaults.standard.double(forKey: defaultsKey)
        return value > 0 ? value : 0
    }
    #else
    static var seconds: TimeInterval { 0 }
    #endif

    static func phase(forDelay seconds: TimeInterval) -> LoadingHandoffPhase {
        seconds > 0 ? .loading : .loaded
    }
}
