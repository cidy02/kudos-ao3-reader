import SwiftData
import SwiftUI

/// Subscriptions › Following and Tidy up (board Subs-Works): the works you follow on
/// AO3 under "Still going" and "Finished", or the series or authors you follow. One
/// kind at a time; the parent's pills choose it. Renders what it is handed; the
/// caller owns fetching.
struct FollowingListView: View {
    enum Scope: Equatable {
        case works
        case series
        case authors
        /// Finished and deleted works only: the follows that can never notify again.
        case tidyUp
    }

    let works: [AO3WorkSummary]
    /// Works AO3 no longer serves; the subscriptions page cannot say, so the caller does.
    var deletedIDs: Set<Int> = []
    /// What the scan last read for each followed work: chapters posted, AO3's updated date.
    var snapshots: [Int: SubscriptionScanSnapshot] = [:]
    var scope: Scope = .works
    var sourceNote: String?
    /// The parent owns this. A tab switch rebuilds this view, and a local set would bring the row back.
    @Binding var unfollowed: Set<Int>
    var series: [AO3FollowedSeries] = []
    var authors: [AO3FollowedAuthor] = []
    var worksHasMore = false
    var seriesHasMore = false
    var authorsHasMore = false
    var isLoadingMoreWorks = false
    var isLoadingMoreSeries = false
    var isLoadingMoreAuthors = false
    var onLoadMoreWorks: (() -> Void)?
    var onLoadMoreSeries: (() -> Void)?
    var onLoadMoreAuthors: (() -> Void)?
    /// A reload failed and these rows are the ones from before it.
    var refreshError: String?
    var onRetryRefresh: (() -> Void)?

    @Environment(AO3AuthService.self) private var auth
    @State private var sort = Sort.title
    @State private var pendingUnfollow: AO3WorkSummary?
    @Environment(PrivacyGate.self) private var privacyGate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var libraryWorks: [SavedWork]
    @State private var confirmingUnfollow = false
    @State private var unfollowingID: Int?
    @State private var resultMessage = ""
    @State private var showingResult = false

    private enum Sort: String, CaseIterable, Identifiable {
        case title = "Title"
        case author = "Author"

        var id: String { rawValue }

        func areInOrder(_ lhs: AO3WorkSummary, _ rhs: AO3WorkSummary) -> Bool {
            switch self {
            case .title:
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .author:
                let order = lhs.authorText.localizedStandardCompare(rhs.authorText)
                return order == .orderedSame
                    ? lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
                    : order == .orderedAscending
            }
        }
    }

    /// Hide omits a work whose saved copy is known to be adult, as well as one whose own
    /// rating is (the subscriptions index prints none).
    private func visible(adult: [Int: String]) -> [AO3WorkSummary] {
        works
            .filter { !unfollowed.contains($0.id) }
            .filter { !privacyGate.isHidden($0, enabled: hideMature, mode: matureMode) }
            .filter { work in
                adult[work.id].map {
                    !privacyGate.isHidden(remoteID: work.id, rating: $0, enabled: hideMature, mode: matureMode)
                } ?? true
            }
            .sorted(by: sort.areInOrder)
    }

    private func isDeleted(_ work: AO3WorkSummary) -> Bool { deletedIDs.contains(work.id) }

    private func isFinished(_ work: AO3WorkSummary) -> Bool { work.isComplete == true && !isDeleted(work) }

    private var isWorksScope: Bool { scope == .works || scope == .tidyUp }

    var body: some View {
        // Built once per render: the library walk is the expensive part (review 6).
        let library = isWorksScope ? SubscriptionLibraryFacts.index(libraryWorks, ids: Set(works.map(\.id))) : [:]
        let visible = visible(adult: library.compactMapValues { WaitingListView.adultRating($0) })
        // nil is deliberately optimistic: the subscriptions page supplies no completion bit, so unknown stays in Still going until a source provides a real one.
        let stillGoing = visible.filter { $0.isComplete != true && !isDeleted($0) }
        let cannotNotify = visible.filter { isFinished($0) || isDeleted($0) }
        // The question names the work: when the app locks again under it, it closes.
        let asking = pendingUnfollow.flatMap { isConcealed($0, library: library[$0.id]) ? nil : $0 }
        let hasVisibleRows = scope == .works ? !visible.isEmpty : (scope == .tidyUp ? !cannotNotify.isEmpty : false)
        List {
            Group {
                if let refreshError, let onRetryRefresh {
                    Section {
                        RefreshFailedNotice(message: refreshError, retry: onRetryRefresh)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowSeparator(.hidden)
                    }
                }

                if isWorksScope, let sourceNote {
                    Section {
                        Text(sourceNote)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }

                if scope == .works, !stillGoing.isEmpty {
                    Section {
                        SubscriptionSectionHeader(title: "Still going", count: stillGoing.count)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                        ForEach(stillGoing) { work in
                            stillGoingRow(work, library: library[work.id])
                        }
                    }
                }

                if isWorksScope, !cannotNotify.isEmpty {
                    Section {
                        Text(FollowingBoardCopy.cannotNotifySentence(
                            finished: cannotNotify.filter(isFinished).count,
                            deleted: cannotNotify.filter(isDeleted).count
                        ))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 6, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                        ForEach(cannotNotify) { work in
                            finishedRow(work, library: library[work.id])
                        }
                        Text("Unfollowing here unsubscribes you on AO3 too.")
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                }

                if scope == .works, worksHasMore {
                    Section {
                        loadMoreButton("Load more works", isLoading: isLoadingMoreWorks, action: onLoadMoreWorks)
                    }
                }

                if scope == .series {
                    Section {
                        ForEach(series) { item in seriesRow(item) }
                        if seriesHasMore {
                            loadMoreButton("Load more series", isLoading: isLoadingMoreSeries, action: onLoadMoreSeries)
                        }
                    }
                }

                if scope == .authors {
                    Section {
                        ForEach(authors) { item in authorRow(item) }
                        if authorsHasMore {
                            loadMoreButton("Load more authors", isLoading: isLoadingMoreAuthors, action: onLoadMoreAuthors)
                        }
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
        .cardList()
        .overlay { emptyState(visible: visible, cannotNotify: cannotNotify) }
        .toolbar {
            if hasVisibleRows {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                }
            }
        }
        // Closed for good: a later reveal must not ask by itself.
        .onChange(of: asking == nil) { _, closed in if closed { confirmingUnfollow = false } }
        .confirmationDialog(
            "Unfollow \(asking?.title ?? "this work")?",
            isPresented: Binding(
                get: { confirmingUnfollow && asking != nil },
                set: { confirmingUnfollow = $0 }
            ),
            titleVisibility: .visible
        ) {
            Button("Unfollow", role: .destructive) {
                if let asking { Task { await unfollow(asking) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This unsubscribes you from the work on AO3.")
        }
        .alert("AO3", isPresented: $showingResult) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(resultMessage)
        }
    }

    @ViewBuilder
    private func emptyState(visible: [AO3WorkSummary], cannotNotify: [AO3WorkSummary]) -> some View {
        switch scope {
        case .tidyUp where cannotNotify.isEmpty:
            ContentUnavailableView(
                visible.isEmpty ? "Nothing to tidy up" : "Status unavailable",
                systemImage: visible.isEmpty ? "checkmark.circle" : "questionmark.circle",
                description: Text(
                    visible.isEmpty
                        ? "There are no followed works on this AO3 page."
                        : "AO3's subscriptions page doesn't include completion or deletion status, "
                            + "so no works can be identified for cleanup yet."
                )
            )
        case .works where visible.isEmpty && !worksHasMore:
            ContentUnavailableView(
                "No works followed",
                systemImage: "bell",
                description: Text("Works you subscribe to on AO3 show up here.")
            )
        case .series where series.isEmpty && !seriesHasMore:
            ContentUnavailableView(
                "No series followed",
                systemImage: "bell",
                description: Text("Series you subscribe to on AO3 show up here.")
            )
        case .authors where authors.isEmpty && !authorsHasMore:
            ContentUnavailableView(
                "No authors followed",
                systemImage: "bell",
                description: Text("Authors you subscribe to on AO3 show up here.")
            )
        default:
            EmptyView()
        }
    }

    private static func isConcealed(
        _ work: AO3WorkSummary,
        library: SubscriptionLibraryFacts?,
        gate: PrivacyGate,
        enabled: Bool,
        mode: MaturePrivacyMode
    ) -> Bool {
        let rating = WaitingListView.adultRating(library) ?? work.rating
        return gate.isBlurred(remoteID: work.id, rating: rating, enabled: enabled, mode: mode)
            || gate.isHidden(remoteID: work.id, rating: rating, enabled: enabled, mode: mode)
    }

    static func workDestination(
        for work: AO3WorkSummary,
        library: SubscriptionLibraryFacts?,
        isDeleted: Bool,
        gate: PrivacyGate,
        enabled: Bool,
        mode: MaturePrivacyMode
    ) -> AO3WorkSummary? {
        guard work.id > 0, !isDeleted,
              !isConcealed(work, library: library, gate: gate, enabled: enabled, mode: mode)
        else { return nil }
        return work
    }

    private func isConcealed(_ work: AO3WorkSummary, library: SubscriptionLibraryFacts?) -> Bool {
        Self.isConcealed(work, library: library, gate: privacyGate, enabled: hideMature, mode: matureMode)
    }

    @ViewBuilder
    private func workNavigation(
        _ row: FollowedWorkRow, work: AO3WorkSummary, library: SubscriptionLibraryFacts?
    ) -> some View {
        if scope == .works, let destination = Self.workDestination(
            for: work, library: library, isDeleted: isDeleted(work),
            gate: privacyGate, enabled: hideMature, mode: matureMode
        ) {
            row.cardNavigation(to: destination, accessibilityLabel: work.title)
        } else {
            row
        }
    }

    /// The confirmation names the work, so a row still under the privacy cover
    /// cannot ask for it.
    private func askToUnfollow(_ work: AO3WorkSummary, library: SubscriptionLibraryFacts?) {
        // One Unfollow at a time, from any entry point (VoiceOver's action included).
        guard !isConcealed(work, library: library), unfollowingID == nil else { return }
        pendingUnfollow = work
        confirmingUnfollow = true
    }

    /// No Unfollow button here (the board keeps it to Finished): a swipe, as Mail
    /// and Messages do, or the context menu.
    private func stillGoingRow(_ work: AO3WorkSummary, library: SubscriptionLibraryFacts?) -> some View {
        let row = FollowedWorkRow(
            work: work,
            snapshot: snapshots[work.id],
            library: library?.forRows,
            state: .stillGoing,
            isUnfollowing: unfollowingID == work.id
        )
        let concealed = isConcealed(work, library: library)
        return workNavigation(row, work: work, library: library)
        .concealedForPrivacy(concealed) {
            privacyGate.reveal(work)
        }
        // Only on a revealed row: the cover is the only thing a concealed row offers.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !concealed {
                Button(role: .destructive) {
                    askToUnfollow(work, library: library)
                } label: {
                    Label("Unfollow", systemImage: "bell.slash")
                }
                .disabled(unfollowingID != nil)
            }
        }
        .contextMenu {
            if !concealed {
                Button(role: .destructive) {
                    askToUnfollow(work, library: library)
                } label: {
                    Label("Unfollow", systemImage: "bell.slash")
                }
                .disabled(unfollowingID != nil)
            }
        }
        .accessibilityActions {
            if !concealed, unfollowingID == nil {
                Button("Unfollow") { askToUnfollow(work, library: library) }
            }
        }
        .cardRow(chrome: .plain)
    }

    private func finishedRow(_ work: AO3WorkSummary, library: SubscriptionLibraryFacts?) -> some View {
        let row = FollowedWorkRow(
            work: work,
            snapshot: snapshots[work.id],
            library: library?.forRows,
            state: isDeleted(work) ? .gone : .finished,
            isUnfollowing: unfollowingID == work.id,
            // shortcut: a deleted work cannot be unfollowed here, because the unsubscribe
            // path is read from the work's own page and AO3 no longer serves it; add an
            // unsubscribe driven by the subscriptions page itself once one exists
            onUnfollow: isDeleted(work) || unfollowingID != nil ? nil : { askToUnfollow(work, library: library) }
        )
        return workNavigation(row, work: work, library: library)
        .concealedForPrivacy(isConcealed(work, library: library)) {
            privacyGate.reveal(work)
        }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    /// Series and authors have no Unfollow. `unsubscribe(workID:)` loads `/works/<id>`
    /// and posts that page's delete form. Series and user pages share the form
    /// partial, but this function has no type argument, so calling it would hit
    /// the wrong page. The index has its own delete form; using it would be a new write.
    @ViewBuilder
    private func seriesRow(_ item: AO3FollowedSeries) -> some View {
        let row = FollowedNameRow(
            title: item.title,
            subtitle: item.creatorNames.isEmpty ? nil : item.creatorNames.joined(separator: ", "),
            leadingStyle: .seriesTile
        )
        Group {
            if let summary = item.navigationSummary {
                row.cardNavigation(to: summary, accessibilityLabel: item.title)
                    .accessibilityHint("Opens this series")
            } else {
                row
            }
        }
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private func authorRow(_ item: AO3FollowedAuthor) -> some View {
        let row = FollowedNameRow(
            title: item.name,
            subtitle: nil,
            leadingStyle: .authorAvatar(name: item.name)
        )
        Group {
            if let route = item.route {
                row.cardNavigation(to: route, accessibilityLabel: item.name)
                    .accessibilityHint("Opens this author's profile")
            } else {
                row
            }
        }
        .listRowBackground(Color.clear)
    }

    private func loadMoreButton(
        _ title: String,
        isLoading: Bool,
        action: (() -> Void)?
    ) -> some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 6) {
                if isLoading { ProgressView().controlSize(.small) }
                Text(isLoading ? "Loading…" : title)
            }
            .frame(minHeight: 44)
        }
        .disabled(isLoading || action == nil)
        .listRowBackground(Color.clear)
    }

    private func unfollow(_ work: AO3WorkSummary) async {
        guard unfollowingID == nil else { return }
        unfollowingID = work.id
        defer { unfollowingID = nil }
        do {
            // `unsubscribe`, not `toggleSubscribe`: the toggle subscribes when the
            // work page shows no subscription, so a stale row would re-follow on a
            // tap labelled Unfollow. This one can only ever remove.
            let message = try await auth.unsubscribe(workID: work.id)
            // Either outcome leaves the user not following, so the row goes in both
            // cases; only the already-gone case is worth a word.
            unfollowed.insert(work.id)
            if message != "Unsubscribed." {
                resultMessage = message
                showingResult = true
            }
        } catch {
            resultMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            showingResult = true
        }
    }
}

/// A followed series or author. `FollowedEntityRowSkeleton` stands in for it.
struct FollowedNameRow: View {
    enum LeadingStyle {
        case seriesTile
        case authorAvatar(name: String)
    }

    let title: String
    let subtitle: String?
    var leadingStyle: LeadingStyle?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let seriesBlue = Color(red: 0x1E / 255, green: 0x63 / 255, blue: 0xC8 / 255)

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return layout {
            if let leadingStyle {
                leadingView(for: leadingStyle)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func leadingView(for style: LeadingStyle) -> some View {
        switch style {
        case .seriesTile:
            Image(systemName: "text.alignleft")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Self.seriesBlue, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case let .authorAvatar(name):
            let fill = Color(hue: CoverArt.hue(for: name), saturation: 0.45, brightness: 0.42)
            let initial = name.trimmingCharacters(in: .whitespacesAndNewlines).first.map {
                String($0).uppercased()
            } ?? "?"
            Text(initial)
                .font(.headline)
                .foregroundStyle(ThemeManager.label(on: fill))
                .frame(width: 40, height: 40)
                .background(fill, in: Circle())
        }
    }
}

/// One followed work (board Subs-Works): the chapter the reader is in over the
/// chapters posted, a line filled as far as they have read, the title, "author ·
/// fandom", the four symbols when the work is saved, and where it stands. A finished
/// or deleted one ends in an Unfollow button.
struct FollowedWorkRow: View {
    enum Standing { case stillGoing, finished, gone }

    let work: AO3WorkSummary
    let snapshot: SubscriptionScanSnapshot?
    let library: SubscriptionLibraryFacts?
    let state: Standing
    var isUnfollowing = false
    var onUnfollow: (() -> Void)?

    @Environment(ThemeManager.self) private var theme
    @Environment(\.accentInk) private var accentInk
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isAccessibilitySize: Bool { typeSize.isAccessibilitySize }
    private var page: Color { theme.appTheme.contentBackdrop }

    /// AO3's posted count, from the scan only: a saved copy's chapter string can be
    /// pieced together from the book.
    private var posted: Int? { snapshot?.chaptersPosted }

    private var gutter: String {
        if state == .gone { return "—" }
        if let library { return library.gutter(posted: posted) }
        return posted.map { "—/\($0)" } ?? "—"
    }

    private var spokenChapters: String {
        SubscriptionLibraryFacts.spokenChapters(library: library, posted: posted)
    }

    private var railColour: Color {
        switch state {
        case .stillGoing: SubscriptionKind.work.ink(accentInk: accentInk, on: page)
        case .finished: library?.isFinished == true ? AO3TagPalette.general.legible(on: page) : Color.secondary
        case .gone: Color.secondary
        }
    }

    private var byline: String {
        switch state {
        case .stillGoing:
            return [work.authorText, library?.fandom].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        case .finished:
            return FollowingBoardCopy.finishedLine(author: work.authorText, library: library)
        case .gone:
            return "Gone from AO3 · this follow can never do anything again"
        }
    }

    private enum Tone { case plain, quiet, warning }

    /// Where a work that is still going stands.
    private var standing: (text: String, tone: Tone)? {
        guard state == .stillGoing else { return nil }
        if let line = WaitingRowBoardCopy.readingLine(library: library, posted: posted) {
            return (line, .plain)
        }
        if let dormant = FollowingBoardCopy.dormantLine(updatedAt: snapshot?.updatedAt) {
            return (dormant, .warning)
        }
        if let snapshot, !snapshot.updatedText.isEmpty {
            return ("Updated \(WorkStat.displayDate(snapshot.updatedText))", .quiet)
        }
        return snapshot == nil ? ("Not checked yet", .quiet) : nil
    }

    /// "+2 · 9 posted": chapters beyond the count the app last showed the reader.
    private var newMarker: String? {
        guard state == .stillGoing, let library, let latest = snapshot?.chaptersPosted,
              library.newChapters(posted: latest) > 0 else { return nil }
        return WaitingRowBoardCopy.scanBadge(posted: latest, library: library)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if !isAccessibilitySize {
                SubscriptionGutterText(text: gutter, spoken: state == .gone ? "Gone from AO3" : spokenChapters)
            }
            let layout = isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(work.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    if !byline.isEmpty {
                        Text(byline)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .lineLimit(isAccessibilitySize ? nil : 1)
                    }
                    if state != .gone, let library, library.hasSymbols {
                        WorkStatusIconGrid(
                            rating: library.rating,
                            categories: library.categories,
                            warnings: library.warnings,
                            completion: state == .finished ? .complete : library.completion,
                            tileSize: 20,
                            announcesToVoiceOver: true,
                            arrangement: .row
                        )
                        .padding(.top, 1)
                    }
                    if isAccessibilitySize, state != .gone {
                        Text(spokenChapters)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let standing {
                        Text(standing.text)
                            .font(.footnote)
                            .foregroundStyle(standingStyle(standing.tone))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            .frame(minHeight: 44)
            .padding(.leading, 24)
            .background(alignment: .leading) {
                SubscriptionProgressRail(
                    progress: state == .gone ? 0 : (library?.railProgress ?? 0),
                    colour: railColour,
                    isHedged: state == .gone
                )
            }
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
    }

    private func standingStyle(_ tone: Tone) -> AnyShapeStyle {
        switch tone {
        case .plain: AnyShapeStyle(.primary)
        case .quiet: AnyShapeStyle(.secondaryInk)
        case .warning: AnyShapeStyle(FollowingBoardCopy.dormantInk.legible(on: page))
        }
    }

    @ViewBuilder private var trailing: some View {
        if isUnfollowing, state == .stillGoing {
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel("Unfollowing")
        } else if let newMarker {
            UpdateMarker(text: newMarker)
                .environment(\.accentInk, railColour)
        } else if state != .stillGoing {
            Button {
                onUnfollow?()
            } label: {
                HStack(spacing: 6) {
                    if isUnfollowing { ProgressView().controlSize(.small) }
                    Text("Unfollow")
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 0.5))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(onUnfollow == nil)
            .accessibilityLabel("Unfollow \(work.title)")
        }
    }
}

/// The Following board's wording, kept apart so it is testable without a view.
enum FollowingBoardCopy {
    /// The board's amber for a follow that has gone quiet (#C25E00).
    static let dormantInk = Color(red: 0xC2 / 255, green: 0x5E / 255, blue: 0)

    /// Keeps the spec's sentence shape; a clause with a zero count is left out entirely.
    static func cannotNotifySentence(finished: Int, deleted: Int) -> String {
        var clauses: [String] = []
        if finished > 0 { clauses.append("\(finished) \(finished == 1 ? "work" : "works") reached 100% complete") }
        if deleted > 0 { clauses.append("\(deleted) \(deleted == 1 ? "was" : "were") deleted from AO3") }
        // "None of them" reads wrong for a lone work.
        let tail = finished + deleted == 1 ? "It can't notify you again." : "None of them can notify you again."
        return clauses.joined(separator: " and ") + ". " + tail
    }

    /// "AO3's last update: 2 years ago" (the board's "No new chapter in 2 years", said as
    /// AO3's date: an author can backdate a chapter), once that date is a year old.
    static func dormantLine(updatedAt: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let updatedAt,
              let years = calendar.dateComponents([.year], from: updatedAt, to: now).year,
              years >= 1 else { return nil }
        return years == 1 ? "AO3's last update: a year ago" : "AO3's last update: \(years) years ago"
    }

    /// "saltwindow · you finished it", "Avery Writes · complete, never opened". No
    /// month: nothing records when a work was marked finished.
    static func finishedLine(author: String, library: SubscriptionLibraryFacts?) -> String {
        let state: String
        if let library, library.isFinished {
            state = "you finished it"
        } else if let library, !library.hasStarted {
            state = "complete, never opened"
        } else if let library, let fraction = library.readFraction, fraction > 0 {
            state = "complete · \(Int((fraction * 100).rounded()))% read"
        } else if library != nil {
            state = "complete · started"
        } else {
            state = "complete"
        }
        return author.isEmpty ? state.prefix(1).uppercased() + state.dropFirst() : "\(author) · \(state)"
    }
}

#Preview {
    func work(
        _ id: Int, _ title: String, _ author: String, complete: Bool? = nil, chapters: String = ""
    ) -> AO3WorkSummary {
        var summary = AO3WorkSummary.subscription(id: id, title: title, authors: [author])
        summary.isComplete = complete
        summary.chapters = chapters
        return summary
    }

    let going = [
        work(1, "The Lantern Keeper", "saltwindow", complete: false, chapters: "9/?"),
        work(2, "A Quiet Harbour", "marrowlight")
    ]
    let finished = [
        work(3, "Salt and Ember", "quietfern", complete: true, chapters: "24/24"),
        work(4, "Paper Boats", "a pseud long enough to need truncating at the ideal width", complete: true),
        work(5, "Winter Court", "wrenfield", complete: true),
        work(6, "Low Tide", "marrowlight", complete: true)
    ]
    let deleted = work(7, "Gone Dark", "someone")
    let series = [
        AO3FollowedSeries(
            subscriptionID: 11,
            title: "The Lantern Cycle",
            creatorNames: ["saltwindow"],
            creatorIdentities: [],
            seriesID: 50,
            url: URL(string: "https://archiveofourown.org/series/50")
        )
    ]
    let authors = [
        AO3FollowedAuthor(
            subscriptionID: 12,
            name: "marrowlight",
            route: AO3AuthorRoute(username: "marrowlight")
        )
    ]

    return TabView {
        NavigationStack {
            FollowingListView(
                works: going + finished + [deleted],
                deletedIDs: [7],
                unfollowed: .constant([]),
                series: series,
                authors: authors
            )
        }
        .tabItem { Text("Both groups") }
        NavigationStack { FollowingListView(works: going, unfollowed: .constant([])) }
            .tabItem { Text("Still going") }
        NavigationStack { FollowingListView(works: [], unfollowed: .constant([])) }
            .tabItem { Text("Empty") }
    }
    .environment(ThemeManager())
    .environment(AppRouter())
    .environment(PrivacyGate())
}
