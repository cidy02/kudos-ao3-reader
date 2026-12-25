import SwiftUI

// Following's loading states: one skeleton per kind, and the rule that a list already
// on screen stays there while it is asked for again.

enum SubscriptionsLoading {
    /// A list this account already has on screen is never replaced by a skeleton or an
    /// error: a failure then goes in the notice above it.
    static func phase(hasList: Bool, failed: Bool) -> LoadingHandoffPhase {
        if hasList { return .loaded }
        return failed ? .failed : .loading
    }

    /// Tidy up shows a part of the works, so it neither stores nor uses their count.
    /// Nor do works while Hide leaves mature ones out: a skeleton longer than the list
    /// would show that something is hidden.
    static func countKey(_ scope: FollowingListView.Scope, hidesMature: Bool) -> String? {
        switch scope {
        case .works: hidesMature ? nil : "subscriptions.works"
        case .series: "subscriptions.series"
        case .authors: "subscriptions.authors"
        case .tidyUp: nil
        }
    }
}

/// The skeleton of one Following list, in that list's own insets.
struct FollowingSkeletonList: View {
    let scope: FollowingListView.Scope

    private static let titleWidths: [CGFloat] = [180, 140, 210, 160, 195, 150, 175, 130]

    var body: some View {
        List {
            switch scope {
            case .works, .tidyUp:
                Section {
                    FollowedWorksHeaderSkeleton()
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                    SkeletonRows(rowHeight: 80) { index in
                        FollowedWorkRowSkeleton(titleWidth: titleWidth(index))
                    }
                    .cardRow(chrome: .plain)
                }
            case .series, .authors:
                Section {
                    SkeletonRows(rowHeight: scope == .authors ? 60 : 64) { index in
                        FollowedEntityRowSkeleton(
                            isCircle: scope == .authors,
                            showsSubtitle: scope == .series,
                            titleWidth: titleWidth(index)
                        )
                    }
                    .listRowBackground(Color.clear)
                }
            }
        }
        .cardList()
    }

    private func titleWidth(_ index: Int) -> CGFloat {
        Self.titleWidths[index % Self.titleWidths.count]
    }
}

/// `SubscriptionSectionHeader`: a title3 line, 10 pt above and 2 below.
private struct FollowedWorksHeaderSkeleton: View {
    @ScaledMetric(relativeTo: .title3) private var titleHeight: CGFloat = 17

    var body: some View {
        SkeletonLineBox(font: .title3.bold(), height: titleHeight, width: 104)
            .padding(.top, 10)
            .padding(.bottom, 2)
            .skeletonShimmer()
    }
}

/// `FollowedWorkRow` for a work this device has not saved: chapters, the rail, title,
/// byline and where it stands.
struct FollowedWorkRowSkeleton: View {
    var titleWidth: CGFloat = 180

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var titleHeight: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var lineHeight: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var chaptersHeight: CGFloat = 10

    var body: some View {
        let isAccessibilitySize = dynamicTypeSize.isAccessibilitySize
        HStack(alignment: .top, spacing: 10) {
            if !isAccessibilitySize {
                SkeletonLineBox(font: .caption, height: chaptersHeight, width: 24, alignment: .trailing)
                    .frame(width: 40)
                    .padding(.top, 13)
                    .skeletonShimmer()
            }
            VStack(alignment: .leading, spacing: 3) {
                SkeletonWaitingSlot {
                    SkeletonLineBox(font: .headline, height: titleHeight, width: titleWidth)
                }
                Group {
                    SkeletonLineBox(font: .footnote, height: lineHeight, width: 130)
                    // The chapters move under the byline when the column beside is gone.
                    // Both lines wrap there, so they are measured with the row's own words.
                    if isAccessibilitySize {
                        SkeletonTextBox(
                            SubscriptionLibraryFacts.spokenChapters(library: nil, posted: nil),
                            style: .footnote, lineHeight: 18
                        )
                        SkeletonTextBox("Not checked yet", style: .footnote, lineHeight: 18)
                    } else {
                        SkeletonLineBox(font: .footnote, height: lineHeight, width: 100)
                    }
                }
                .skeletonShimmer()
            }
            .padding(.top, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.leading, 24)
            .background(alignment: .leading) {
                GeometryReader { geometry in
                    SkeletonBlock(
                        height: max(geometry.size.height - 2 * SubscriptionProgressRail.inset, 0),
                        width: 3, cornerRadius: 1.5
                    )
                    .frame(width: 14, height: geometry.size.height)
                }
                .frame(width: 14)
                .skeletonShimmer()
            }
        }
        .padding(.horizontal, 16)
    }
}
