import SwiftUI

/// Home's and Library's skeleton while their sections are still being prepared
/// (`DashboardTabHandoff`). Intentionally avoids `@Query`, filters, and real cover
/// art, so drawing it costs little.
struct TabDashboardShell: View {
    var sectionTitles: [String]
    var showFilterChips: Bool = false
    var showsResumeHero: Bool = false

    var body: some View {
        DashboardRegionHost {
            ScrollView {
                VStack(alignment: .leading, spacing: SubjectMetrics.sectionSpacing) {
                    if showFilterChips {
                        filterChipRow
                    }
                    ForEach(sectionTitles, id: \.self) { sectionTitle in
                        skeletonSection(title: sectionTitle)
                    }
                }
                .padding(.vertical, 12)
            }
        }
        // `LoadingHandoff` is the one "Loading Home" element.
        .accessibilityHidden(true)
    }

    /// Real fandom filter chips ("Supergirl (TV 2015)", "Naruto (Anime & Manga)")
    /// run well past 88pt — a uniform narrow pill undersold the row. "All" stays
    /// short and first (it's a real, fixed label, not a fandom name), the rest
    /// vary to preview a fandom-name-length row rather than four identical pills.
    private static let filterChipWidths: [CGFloat] = [56, 148, 172, 120]

    private var filterChipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.filterChipWidths.indices, id: \.self) { index in
                    SkeletonBlock(
                        height: 28, width: Self.filterChipWidths[index], cornerRadius: SubjectMetrics.capsuleRadius
                    )
                }
            }
            .padding(.horizontal, 16)
        }
        .horizontalScrollViewport()
        .dashboardLeadingRegion()
        .accessibilityHidden(true)
    }

    private func skeletonSection(title: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .dashboardLeadingRegion()
            if showsResumeHero, title == sectionTitles.first {
                DashboardResumeSkeleton()
            } else {
                DashboardCardShelf(compactSpacing: 14) {
                    ForEach(0 ..< 4, id: \.self) { _ in WorkCoverCardSkeleton() }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Mounts heavy tab roots only after a cheap frame has painted, so the system
/// tab bar's Liquid Glass selection morph isn't competing with Home/Library's
/// first `@Query` + carousel layout.
///
/// That frame is the tab's title on its own background, not a skeleton: a library on
/// this device is ready as soon as it mounts. A tab that is not ready within the
/// shared show delay after that brings its own skeleton (`DashboardTabHandoff`).
///
/// Once real content is built it stays mounted — later tab switches are free.
struct ProgressiveTabContent<Content: View>: View {
    enum ShellStyle {
        /// Home / Library: the large title stays put while the tab mounts.
        case titled(String)
        /// Lightweight fill — Browse / Account / Search.
        case blank
    }

    let shell: ShellStyle
    /// How long to keep the shell up so the tab glass morph can complete first.
    /// ~160ms covers a typical iOS tab selection animation without feeling laggy.
    var shellDuration: Duration = .milliseconds(160)
    @ViewBuilder var content: () -> Content

    @Environment(ThemeManager.self) private var themeManager: ThemeManager?
    @State private var showContent = false

    var body: some View {
        Group {
            if showContent {
                content()
            } else {
                shellView
            }
        }
        .task {
            guard !showContent else { return }
            // Let the current frame (and glass morph start) commit, then hold the
            // shell through the morph before paying for the real hierarchy.
            await Task.yield()
            try? await Task.sleep(for: shellDuration)
            guard !Task.isCancelled else { return }
            showContent = true
        }
    }

    @ViewBuilder
    private var shellView: some View {
        switch shell {
        case let .titled(title):
            NavigationStack {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background((themeManager?.appTheme.contentBackdrop ?? Color.clear).ignoresSafeArea())
                    .navigationTitle(title)
                    #if os(iOS)
                    .toolbarTitleDisplayMode(.inlineLarge)
                    #endif
            }
        case .blank:
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }
}

/// Home's or Library's dashboard, once its sections are worked out. Ready within the
/// shared 150 ms, no skeleton is drawn; later than that, `TabDashboardShell` shows and
/// cross-fades into the dashboard in place, under the same navigation bar.
struct DashboardTabHandoff<Content: View>: View {
    let isReady: Bool
    /// The tab's name, for VoiceOver.
    let title: String
    let sectionTitles: [String]
    var showFilterChips = false
    var showsResumeHero = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        LoadingHandoff(
            phase: isReady ? .loaded : .loading,
            sectionName: title,
            layout: .list,
            skeleton: {
                TabDashboardShell(
                    sectionTitles: sectionTitles,
                    showFilterChips: showFilterChips,
                    showsResumeHero: showsResumeHero
                )
            },
            content: content,
            // Local data: there is no answer to wait for, so neither can happen.
            failure: { EmptyView() },
            empty: { EmptyView() }
        )
    }
}

private struct DashboardResumeSkeleton: View {
    var body: some View {
        HomeResumeComposition(hasNext: true) {
            ResumeCardSkeleton()
        } next: {
            ForEach(0 ..< 4, id: \.self) { _ in WorkCoverCardSkeleton() }
        }
    }
}
