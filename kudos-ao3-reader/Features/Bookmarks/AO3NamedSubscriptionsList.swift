import SwiftUI

/// `AO3SubscriptionsScope` (AO3's `Works`, `Series`, `Authors`) plus the local `Tags` tab.
///
/// Keeping `Tags` outside `AO3SubscriptionsScope` guarantees `?type=` requests
/// to AO3 never receive an unsupported `tags` scope.
nonisolated enum AO3SubscriptionsTab: Hashable, CaseIterable, Identifiable, Sendable {
    case ao3(AO3SubscriptionsScope)
    case tags

    static let allCases: [AO3SubscriptionsTab] = AO3SubscriptionsScope.allCases.map(Self.ao3) + [.tags]

    var id: String {
        switch self {
        case let .ao3(scope): scope.rawValue
        case .tags: "tags"
        }
    }

    var title: String {
        switch self {
        case let .ao3(scope): scope.title
        case .tags: "Tags"
        }
    }
}

/// 1p.4's Works / Series / Authors pills, plus the local Tags tab.
/// The same pill row Marked for Later uses, without a Reset: a scope is not a filter.
struct AO3SubscriptionsScopeRail: View {
    @Binding var selection: AO3SubscriptionsTab
    let palette: SubjectPalette

    var body: some View {
        // One line cut "Authors" once the pills no longer fit the phone.
        AccessibilityChipRail(horizontalPadding: 16) {
            ForEach(AO3SubscriptionsTab.allCases) { option in
                Button {
                    selection = option
                } label: {
                    SubjectChip(
                        text: option.title,
                        style: .pill(isSelected: selection == option),
                        palette: palette
                    )
                }
                .buttonStyle(.plain)
                .minimumHitTarget(28)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
    }
}

enum AO3NamedSubscriptionsCopy {
    /// "3 series · page 1 of 2". AO3 prints no total, so this is the page.
    static func subtitle(scope: AO3SubscriptionsScope, count: Int, currentPage: Int, totalPages: Int) -> String {
        var line = switch scope {
        case .series: "\(count) series"
        case .users: count == 1 ? "1 author" : "\(count) authors"
        case .works: count == 1 ? "1 work" : "\(count) works"
        }
        if totalPages > 1 { line += " · page \(currentPage) of \(totalPages)" }
        return line
    }

    static func empty(_ scope: AO3SubscriptionsScope) -> (title: String, message: String) {
        switch scope {
        case .series: ("No series subscriptions", "Series you subscribe to on AO3 show up here.")
        case .users: ("No author subscriptions", "Authors you subscribe to on AO3 show up here.")
        case .works: ("No work subscriptions", "Works you subscribe to on AO3 show up here.")
        }
    }
}

/// Series and Authors: one `type=` page of name rows, with the same swipe
/// unsubscribe the Works rows have. A row opens the series or the author.
struct AO3NamedSubscriptionsList: View {
    @Binding var tab: AO3SubscriptionsTab
    let scope: AO3SubscriptionsScope
    let palette: SubjectPalette
    let kicker: String

    @Environment(AO3AuthService.self) private var auth
    @ScaledMetric(relativeTo: .headline) private var rowTitleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var rowSubtitleSize: CGFloat = 12.5
    @State private var page = 1
    /// Tagged with the key it was fetched for. A page or error whose key is
    /// not the current one is not drawn, so a scope or account switch never
    /// shows the old rows for the frame before the new task runs.
    @State private var result: (key: LoadKey, outcome: Result<AO3NamedSubscriptionsPage, LoadFailure>)?
    /// Paths this screen unsubscribed. A fetch that was already in flight
    /// when the POST landed can still hand back the row.
    @State private var unsubscribed: Set<String> = []
    @State private var pendingUnsubscribe: AO3NamedSubscription?
    @State private var writeError: String?
    @State private var writeInFlight = false

    struct LoadFailure: Error {
        let message: String
    }

    /// A new scope, page or session is a new fetch. The generation here is the
    /// real one: a stored page whose key is not current is not drawn.
    private struct LoadKey: Hashable {
        let scope: AO3SubscriptionsScope
        let page: Int
        let generation: Int
    }

    /// What restarts the fetch. Signed out is one value, whatever the
    /// generation: `login()` and `accept()` each bump it before the flag
    /// flips, and a key that moves on each bump can lose the flip.
    private struct LoadTaskID: Equatable {
        var scope: AO3SubscriptionsScope
        var page: Int
        var session: AO3AccountWorksLoadID
    }

    private var loaded: AO3NamedSubscriptionsPage? {
        guard let result, result.key == currentKey, case let .success(page) = result.outcome else { return nil }
        var visible = page
        visible.rows.removeAll { unsubscribed.contains($0.path) }
        return visible
    }

    private var loadError: String? {
        guard let result, result.key == currentKey, case let .failure(failure) = result.outcome else { return nil }
        return failure.message
    }

    var body: some View {
        List {
            Section {
                if let loaded {
                    SubjectPageFact(
                        AO3NamedSubscriptionsCopy.subtitle(
                            scope: scope, count: loaded.rows.count,
                            currentPage: loaded.currentPage, totalPages: loaded.totalPages
                        ),
                        gutter: SubjectMetrics.accountGutter
                    )
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                AO3SubscriptionsScopeRail(selection: $tab, palette: palette)
                    .listRowInsets(EdgeInsets(top: loaded == nil ? 12 : 4, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            content
        }
        .cardList()
        .subjectScreenWash(palette: palette, role: .content)
        .onChange(of: scope) { page = 1 }
        // Another account can subscribe to the same series path.
        .onChange(of: auth.sessionGeneration) { unsubscribed = [] }
        .task(id: LoadTaskID(
            scope: scope,
            page: page,
            session: AO3AccountWorksLoadID.forTask(
                sessionGeneration: auth.sessionGeneration,
                isLoggedIn: auth.isLoggedIn
            )
        )) {
            guard auth.isLoggedIn else { return }
            await load()
        }
        .destructiveConfirmation(
            for: $pendingUnsubscribe,
            title: "Unsubscribe?",
            confirmLabel: "Unsubscribe",
            message: { row in
                "“\(row.name)” will be removed from your AO3 subscriptions. "
                    + "You will stop getting update emails for it."
            },
            perform: { row in Task { await unsubscribe(row) } }
        )
        .alert(
            "Couldn't unsubscribe",
            isPresented: Binding(get: { writeError != nil }, set: { if !$0 { writeError = nil } })
        ) {
            Button("OK", role: .cancel) { writeError = nil }
        } message: {
            Text(writeError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !auth.isLoggedIn {
            // The pass that sees the sign-out. `loaded` can still be the
            // previous account until the task runs; it is not drawn.
            Section {
                ContentUnavailableView {
                    Label("Couldn't load your list", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Log in to AO3 to see your subscriptions.")
                }
                .bareListRow()
            }
        } else if let loaded {
            if loaded.totalPages > 1 { Section { paginationBar(loaded) } }
            if loaded.rows.isEmpty {
                let copy = AO3NamedSubscriptionsCopy.empty(scope)
                Section {
                    ContentUnavailableView(copy.title, systemImage: "bell", description: Text(copy.message))
                        .bareListRow()
                }
            } else {
                Section {
                    ForEach(loaded.rows) { row in
                        rowLink(row)
                    }
                }
            }
            if loaded.totalPages > 1 { Section { paginationBar(loaded) } }
        } else if let loadError {
            Section {
                ContentUnavailableView {
                    Label("Couldn't load your list", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
                .bareListRow()
            }
        } else {
            Section { ProgressView().frame(maxWidth: .infinity).bareListRow().accentFill() }
        }
    }

    private func paginationBar(_ loaded: AO3NamedSubscriptionsPage) -> some View {
        SearchPaginationBar(
            currentPage: loaded.currentPage,
            totalPages: loaded.totalPages,
            isLoading: false
        ) { page = $0 }
        .bareListRow()
    }

    @ViewBuilder
    private func rowLink(_ row: AO3NamedSubscription) -> some View {
        Group {
            if let series = row.seriesSummary {
                NavigationLink(value: series) { rowLabel(row) }
            } else if let route = row.authorRoute {
                NavigationLink(value: route) { rowLabel(row) }
            } else {
                rowLabel(row)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if row.unsubscribePath != nil {
                Button(role: .destructive) {
                    pendingUnsubscribe = row
                } label: {
                    Label("Unsubscribe", systemImage: "bell.slash")
                }
            }
        }
        .cardRow()
    }

    private func rowLabel(_ row: AO3NamedSubscription) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.name)
                .font(.system(size: rowTitleSize, weight: .semibold))
                .foregroundStyle(.primary)
            if !row.creators.isEmpty {
                Text("by " + row.creators.map(\.displayName).joined(separator: ", "))
                    .font(.system(size: rowSubtitleSize))
                    .foregroundStyle(.secondaryInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        let requested = currentKey
        do {
            let page = try await auth.accountNamedSubscriptions(scope: requested.scope, page: requested.page)
            guard !Task.isCancelled, requested == currentKey else { return }
            if let page {
                result = (requested, .success(page))
            } else {
                result = (requested, .failure(LoadFailure(message: "Log in to AO3 to see your subscriptions.")))
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requested == currentKey else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
            result = (requested, .failure(LoadFailure(message: message)))
        }
    }

    private var currentKey: LoadKey {
        LoadKey(scope: scope, page: page, generation: auth.sessionGeneration)
    }

    private func unsubscribe(_ row: AO3NamedSubscription) async {
        guard !writeInFlight, let path = row.unsubscribePath else { return }
        let generation = auth.sessionGeneration
        writeInFlight = true
        defer { writeInFlight = false }
        do {
            // `unsubscribe` re-checks the session before its POST.
            _ = try await auth.unsubscribe(path: path, page: page)
            guard auth.sessionGeneration == generation else { return }
            unsubscribed.insert(row.path)
            // The last row of a later page: that page no longer exists.
            if loaded?.rows.isEmpty == true, page > 1 { page -= 1 }
        } catch is CancellationError {
            // The session changed between the form GET and the POST. Nothing landed.
        } catch {
            guard auth.sessionGeneration == generation else { return }
            writeError = (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
        }
    }
}
