import SwiftUI

/// Account's Your Latest: the newest work, a placeholder while it loads, or the
/// failure with Try Again once something has failed.
struct AccountLatestSection: View {
    let model: AO3AuthorProfileModel?

    @Environment(AO3AuthService.self) private var auth
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @State private var isRetrying = false

    var body: some View {
        Section {
            if let work = model?.latestWork {
                if !gate.isHidden(work, enabled: hideMature, mode: matureMode) {
                    SectionRuleHeader(title: "Your Latest")
                        .pageBodyRow(top: 22, gutter: 0)
                    SensitiveRemoteWorkCard(work: work) {
                        AuthorProfileLatestCard(work: work, discSymbol: "chevron.right", style: .account)
                    }
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.accountGutter)
                }
            } else {
                SectionRuleHeader(title: "Your Latest")
                    .pageBodyRow(top: 22, gutter: 0)
                note
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .accountSheetPanel()
                    .pageBodyRow(top: 8, gutter: SubjectMetrics.accountGutter)
            }
        }
    }

    @ViewBuilder
    private var note: some View {
        let state = LatestWorkState.of(
            hasHeader: model?.header != nil,
            readRecentWorks: model?.header?.recentWorks != nil,
            headerPhase: model?.headerPhase ?? .idle,
            isRetrying: isRetrying
        )
        switch state {
        case .loading:
            VStack(alignment: .leading, spacing: 8) {
                SkeletonTextLine(height: 15, width: 220)
                SkeletonTextLine(height: 12, width: 140)
            }
            .skeletonShimmer()
            .skeletonLoadingContainer()
        case .failed:
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn't read your latest work.")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                Button("Try Again", action: retry)
                    .foregroundStyle(.accentInk)
                    .buttonStyle(.borderless)
                    .minimumHitTarget()
            }
        case .empty:
            Text("No recent works visible on AO3.")
                .font(.subheadline)
                .foregroundStyle(.secondaryInk)
        }
    }

    private func retry() {
        guard let model else { return }
        guard model.header != nil else { return model.retry(auth: auth) }
        // The header is read but its works are not: only a fresh header has them.
        isRetrying = true
        Task {
            await model.refresh(auth: auth)
            isRetrying = false
        }
    }
}
