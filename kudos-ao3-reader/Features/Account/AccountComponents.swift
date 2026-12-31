import SwiftData
import SwiftUI

// Building blocks for the redesigned Account tab: the profile identity card,
// the Overview "My AO3" navigation cards, and the embeddable account-list
// sections the Activity tab renders inline. Visual language matches Author
// Profiles (square `AO3AuthorAvatar`, `.cardRow()` surfaces, native segmented
// Pickers) — the page should read as the user's own profile, not Settings.

/// The Account page's profile identity card: avatar, username, "Posting As"
/// pseud selection, session state, and the profile-level actions.
struct AccountProfileCard: View {
    var profileModel: AO3AuthorProfileModel?
    @Binding var postingPseudName: String?
    var onViewProfile: () -> Void
    var onLogin: () -> Void

    @Environment(AO3AuthService.self) private var auth
    @Environment(AppRouter.self) private var router
    @Environment(ThemeManager.self) private var theme
    @State private var confirmingLogOut = false
    /// 1m sets the account name at 27px — smaller than a subject page's 32,
    /// because here it shares the line with a 56pt avatar.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title2) private var nameSize: CGFloat = 27

    var body: some View {
        switch auth.status {
        case .restoring:
            skeleton
        case let .signedIn(username):
            signedInCard(username: username)
        case .signedOut, .signingIn, .usingFallback:
            signedOutCard
        }
    }

    private var skeleton: some View {
        HStack(spacing: 14) {
            SkeletonBlock(height: 72, width: 72, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 9) {
                SkeletonTextLine(height: 20, width: 150)
                SkeletonTextLine(width: 110)
                SkeletonTextLine(width: 180)
            }
        }
        .padding(.vertical, 4)
        .skeletonShimmer()
        .accessibilityLabel("Restoring AO3 session")
    }

    /// Artboard 1m's identity block: the avatar, the account's own kicker and
    /// name, and the session line, on one row — then the pseud pill under it.
    ///
    /// The name is stated **here and nowhere else** on this screen. It used to be
    /// drawn twice, once in a page header block at 32pt and again
    /// inside this card, which is why the tab never resolved into 1m however
    /// closely the pieces below it matched.
    private func signedInCard(username: String) -> some View {
        HStack(alignment: .center, spacing: 13) {
            Button(action: onViewProfile) {
                AO3AuthorAvatar(
                    url: profileModel?.header?.identity.avatarURL,
                    name: username,
                    size: 56,
                    isCircular: true
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("View Profile")
            .accessibilityHint("Opens your AO3 author profile")

            VStack(alignment: .leading, spacing: 6) {
                SubjectKicker(
                    text: "AO3 Account",
                    palette: theme.scopePalette,
                    ruleWidth: SubjectMetrics.pageRuleWidth,
                    ruleSpacing: 7
                )
                // The floating gear sits over this line's trailing end; at
                // accessibility sizes the kicker reached under it.
                .padding(.trailing, dynamicTypeSize.isAccessibilitySize ? 44 : 0)
                // Between the avatar and the gear it has room up to the third accessibility
                // size; above that it was cut to "AO3 ACCOU…".
                .dynamicTypeSize(...DynamicTypeSize.accessibility3)

                // 1m: name with the pseud chevron beside it, session line, then
                // the account's "…". The pseud switcher is only the chevron by
                // the name, app-wide (owner, 2026-11-09).
                postingAsMenu(username: username)

                sessionStatusLine

                accountMenu
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    /// The name and its chevron choose the pseud comments and works are posted
    /// under. The choices come from the loaded profile header; "Account Default"
    /// clears the preference so AO3's own default pseud applies.
    private func postingAsMenu(username: String) -> some View {
        Menu {
            Button {
                setPostingPseud(nil)
            } label: {
                Label(
                    "Account Default",
                    systemImage: postingPseudName == nil ? "checkmark" : "person"
                )
            }
            ForEach(availablePseuds) { pseud in
                Button {
                    setPostingPseud(pseud.name)
                } label: {
                    Label(
                        pseud.name,
                        systemImage: isSelectedPseud(pseud.name) ? "checkmark" : "person"
                    )
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                // One line: a username has no spaces, so a second line only
                // ever split it mid-word.
                Text(username)
                    .font(.system(size: nameSize, weight: .bold))
                    .tracking(-0.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .foregroundStyle(.primary)
                // Same font as the name, so the symbol centres on its cap height.
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: nameSize, weight: .medium))
                    .imageScale(.small)
                    .foregroundStyle(.secondaryInk)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(username). Posting as")
        .accessibilityValue(postingPseudName ?? "Account Default")
        .accessibilityHint("Chooses the pseud you post and comment under")
    }

    private var availablePseuds: [AO3AuthorPseud] {
        var pseuds = profileModel?.header?.pseuds ?? []
        // A stored preference should stay visible (and clearable) even before the
        // profile header loads its pseud list.
        if let chosen = postingPseudName,
           !pseuds.contains(where: { $0.name.localizedCaseInsensitiveCompare(chosen) == .orderedSame }),
           let username = auth.username,
           let route = AO3AuthorRoute(username: username, pseud: chosen) {
            pseuds.append(AO3AuthorPseud(name: chosen, route: route, avatarURL: nil))
        }
        return pseuds
    }

    private func isSelectedPseud(_ name: String) -> Bool {
        postingPseudName?.localizedCaseInsensitiveCompare(name) == .orderedSame
    }

    private func setPostingPseud(_ name: String?) {
        postingPseudName = name
        auth.setPreferredPostingPseudName(name)
    }

    /// 1m draws a green check and "Session verified 4 min ago" beneath the name.
    ///
    /// This replaced a bare icon button whose detail text sat behind a popover.
    /// The line now states that detail permanently, so the popover had nothing
    /// left to reveal — and a 17pt-tall line of text could not have carried a
    /// 44pt hit target without pushing the block out of the artboard's spacing.
    private var sessionStatusLine: some View {
        HStack(spacing: 5) {
            sessionStatusIcon
                .font(.caption)
            Text(sessionStatusLineText)
                .font(.caption)
                .foregroundStyle(.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(sessionStatusLineText)
    }

    /// 1m's wording once the session has been confirmed live against AO3, taken
    /// from `.healthy`'s own date.
    ///
    /// This used to read a separate `lastSessionVerification` stamp on the auth
    /// service, which `verifySession()` never set — so on the screen the artboard
    /// is about, the line always fell through to the health summary and 1m's
    /// sentence never appeared. The state already carried the date; the stamp was
    /// a second copy of it that was wired up in fewer places, so it is gone.
    ///
    /// Every other case defers to the summary: a session AO3 has since rejected,
    /// or one that could not be reached, must not advertise when it last passed.
    private var sessionStatusLineText: String {
        guard case let .healthy(verifiedAt) = auth.sessionHealth else { return sessionStatusDetailText }
        return "Session verified \(verifiedAt.formatted(.relative(presentation: .numeric)))"
    }

    @ViewBuilder
    private var sessionStatusIcon: some View {
        // Same SF Symbols as the former inline sessionStatusLine.
        switch auth.sessionHealth {
        case .unknown:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .verifying:
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(.secondaryInk)
        case .healthy:
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
        case .expired:
            Image(systemName: "xmark.seal.fill")
                .foregroundStyle(.red)
        case .unreachable:
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(.orange)
        }
    }

    private var sessionStatusDetailText: String {
        switch auth.sessionHealth {
        case .unknown:
            "Signed in"
        case .verifying:
            "Checking session…"
        case let .healthy(at):
            "Signed in · verified \(at.formatted(.relative(presentation: .named)))"
        case .expired:
            "Session expired"
        case .unreachable:
            "Signed in · couldn't verify"
        }
    }

    private var accountMenu: some View {
        Menu {
            Button {
                Task { await auth.verifySession() }
            } label: {
                Label(
                    auth.sessionHealth.isChecking ? "Checking…" : "Verify Session",
                    systemImage: "arrow.clockwise"
                )
            }
            .disabled(auth.sessionHealth.isChecking)

            if let username = auth.username,
               let route = AO3AuthorRoute(username: username) {
                Button {
                    router.open(route.dashboardURL)
                } label: {
                    Label("Open on AO3", systemImage: "safari")
                }
            }

            Divider()

            Button(role: .destructive) {
                confirmingLogOut = true
            } label: {
                Label("Log Out", systemImage: "rectangle.portrait.and.arrow.right")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 36, height: 30)
                .background(theme.appTheme.glassFill(0.12), in: Capsule())
                // 30pt drawn, 44pt to the finger, no taller row.
                .contentShape(Capsule().inset(by: -7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Account actions")
        .logOutConfirmation(isPresented: $confirmingLogOut) { Task { await auth.logout() } }
    }

    /// Account sheet signed-out card (`Account-Sheet.dc.html`). The invitation
    /// link stays inline text so Log In remains the only primary action.
    private var signedOutCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            signedOutHeader

            Button(action: onLogin) {
                Text(auth.status == .signingIn
                    ? AccountSheetCopy.signedOutLoggingInTitle
                    : AccountSheetCopy.signedOutLoginTitle)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.kudosPrimaryConfirm)
            .disabled(auth.status == .signingIn)

            AO3InvitationRequestLink {
                router.open(AO3InvitationRequest.url)
            }
            .padding(.top, -4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var signedOutHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // Beside a 60 pt circle at AX5, the heading and subtitle squeeze into a
            // narrow column; stack the avatar above so the copy spans the card.
            VStack(alignment: .leading, spacing: 10) {
                signedOutAvatar
                signedOutHeaderCopy
            }
        } else {
            HStack(alignment: .center, spacing: 14) {
                signedOutAvatar
                signedOutHeaderCopy
            }
        }
    }

    private var signedOutAvatar: some View {
        Image(systemName: "person.fill")
            .font(.system(size: 28, weight: .regular))
            .foregroundStyle(.secondaryInk)
            .frame(width: 60, height: 60)
            .background(Color(.tertiarySystemFill), in: Circle())
            .accessibilityHidden(true)
    }

    private var signedOutHeaderCopy: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(AccountSheetCopy.signedOutTitle)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text(AccountSheetCopy.signedOutSubtitle(deviceName: ThisDevice.name))
                .font(.subheadline)
                .foregroundStyle(.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Card chrome matching `.cardRow()` when content lives outside a `List`
/// (Account compact ScrollView shell). Same side margin, inner padding, radius,
/// and surface as detailed-mode list cards so scope/fandom controls align.
struct AccountScrollChromeCard<Content: View>: View {
    @Environment(ThemeManager.self) private var theme
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, CardListMetrics.innerHorizontal)
            .padding(.vertical, AccountControlMetrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                    .fill(theme.appTheme.cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: SubjectMetrics.cornerRadius, style: .continuous)
                            .strokeBorder(theme.appTheme.cardBorder, lineWidth: 0.5)
                    )
            )
            .padding(.horizontal, CardListMetrics.sideMargin)
    }
}

/// One Overview navigation card row: tinted leading icon, title, optional
/// cached list size, and a trailing chevron (in-app) or external-open glyph
/// (AO3 website destinations).
struct AccountNavCardLabel: View {
    let title: String
    var systemImage: String?
    var count: String?
    /// When true, shows the "open outside" glyph instead of a disclosure chevron.
    var opensExternally: Bool = false
    /// When true, renders `count` as a solid accent pill badge (board 35 Inbox row).
    var hasAccentBadge: Bool = false

    /// The spec's settings-row type (1m, Settings, More on AO3, Preferences):
    /// 15pt medium title, 13pt medium value — the same row the Settings pages
    /// draw, so the Account family reads as one list. Scales with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 15
    @ScaledMetric(relativeTo: .subheadline) private var valueSize: CGFloat = 13
    /// The symbol's column grows with the symbol (T-374). The symbol is drawn at the
    /// title's size; in a column fixed at 22pt it spilled out of both sides at the
    /// accessibility sizes, over the panel's edge and into the title.
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accentFill) private var accentFill

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize, systemImage != nil {
                // Beside its symbol a one-word title broke in the middle at the largest
                // sizes ("Preference / s"). The symbol is decoration: when the title does
                // not fit on its line beside it, the title gets the room.
                ViewThatFits(in: .horizontal) { row(symbol: true, oneLine: true); row(symbol: false, oneLine: false) }
            } else {
                row(symbol: true, oneLine: false)
            }
        }
        // A title on two lines is taller than 44pt: without this its lines touched
        // the separators. No effect on a one-line row, which the minimum still sets.
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func row(symbol: Bool, oneLine: Bool) -> some View {
        HStack(spacing: 12) {
            if symbol, let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: iconWidth, alignment: .center)
            }
            Text(title)
                .font(.system(size: titleSize, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: oneLine, vertical: false)
            Spacer(minLength: 8)
            if let count {
                if hasAccentBadge {
                    Text(count)
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(ThemeManager.label(on: accentFill))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(accentFill, in: Capsule())
                } else {
                    Text(count)
                        .font(.system(size: valueSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondaryInk)
                }
            }
            Image(systemName: opensExternally ? "arrow.up.forward.square" : "chevron.right")
                .font(opensExternally ? .body : .caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }
}

/// A 22pt accent square behind a symbol: the Shortcuts tiles' icon, also used by
/// the Reading, Writing and Activity rows (owner, 2026-10-02) so both follow the
/// exact accent.
struct AccountIconSquare: View {
    @Environment(ThemeManager.self) private var theme
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.tint)
            .frame(width: 22, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(.accentFill.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(theme.appTheme.glassStroke(0.1), lineWidth: 0.5)
                    )
            )
    }
}

/// One free-standing shortcut icon for Overview's 3×2 grid. Each tile owns its
/// own panel so the six destinations read as separate controls, not one shared
/// panel of symbols.
struct AccountShortcutGridTile: View {
    let title: String
    let systemImage: String
    var count: String?
    var opensExternally: Bool = false

    /// 1m's tile: a 22pt icon square top-left, the count top-right in monospace,
    /// and the label on the bottom line — all left-aligned. This used to centre a
    /// stack of icon over label over count, which is the shape the old Account
    /// used and the one thing about this grid that never matched the artboard.
    @ScaledMetric(relativeTo: .caption) private var titleSize: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption2) private var countSize: CGFloat = 11

    private let cornerRadius: CGFloat = SubjectMetrics.cornerRadius

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                AccountIconSquare(systemImage: systemImage)

                Spacer(minLength: 4)

                if opensExternally {
                    Image(systemName: "arrow.up.forward")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondaryInk)
                } else if let count {
                    Text(count)
                        .font(.system(size: countSize, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondaryInk)
                        .padding(.top, 1)
                }
            }

            Spacer(minLength: 0)

            Text(title)
                .font(.system(size: titleSize, weight: .medium))
                .foregroundStyle(.primary)
                // One word shrinks on one line rather than splitting
                // ("Subscriptio / ns" at accessibility sizes).
                .lineLimit(title.contains(where: \.isWhitespace) ? 2 : 1)
                .minimumScaleFactor(title.contains(where: \.isWhitespace) ? 0.8 : 0.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
        .subjectPanel(cornerRadius: cornerRadius)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(opensExternally ? "Opens on AO3 in Browse" : "Opens in Account")
    }
}

/// Apple Books-style two-up cover grid for Account work lists — same pattern as
/// Library/Home compact mode (`ScrollView` + `NavigationLink` label, not a stack
/// of background `cardNavigation` links inside one List row).
///
/// **Host in a `ScrollView` (or other non-List container).** Embedding many
/// `NavigationLink`s in a single List cell re-breaks tap targeting.
struct AccountWorksCompactGrid<Accessory: View>: View {
    let entries: [CanonicalWork]

    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    /// Drawn under each card, outside its link. Marked for Later's Unmark
    /// (1o.4); nothing on every other list.
    @ViewBuilder var accessory: (CanonicalWork) -> Accessory

    var body: some View {
        CarouselCardGrid(uniformHeights: true) {
            ForEach(entries) { entry in
                VStack(spacing: 6) {
                    compactCard(for: entry)
                    accessory(entry)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    @ViewBuilder
    private func compactCard(for entry: CanonicalWork) -> some View {
        if let work = entry.local, gate.isBlurred(entry, enabled: hideMature, mode: matureMode) {
            SensitiveWorkCoverCard(work: work, progress: work.startedReadingProgress, twin: entry.remote)
        } else if let work = entry.local, !gate.isHidden(entry, enabled: hideMature, mode: matureMode) {
            NavigationLink(value: WorkCardTap.destination(for: work)) {
                SensitiveWorkCoverCard(work: work, progress: work.startedReadingProgress, twin: entry.remote)
            }
            .buttonStyle(.cardPress)
            .localWorkContextMenu(work: work)
        } else if let remote = entry.remote {
            EnrichingAO3WorkCoverCard(work: remote)
        }
    }
}

extension AccountWorksCompactGrid where Accessory == EmptyView {
    init(entries: [CanonicalWork]) {
        self.init(entries: entries) { _ in EmptyView() }
    }
}

/// Compact two-up grid for bookmark lists — Library-style `NavigationLink` labels.
struct AccountBookmarksCompactGrid: View {
    let bookmarks: [AO3AuthorBookmark]

    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    var body: some View {
        CarouselCardGrid(uniformHeights: true) {
            ForEach(bookmarks) { bookmark in
                let work = bookmark.work
                if gate.isBlurred(work, enabled: hideMature, mode: matureMode) {
                    SensitiveWorkCoverCard(work: work)
                } else if !gate.isHidden(work, enabled: hideMature, mode: matureMode) {
                    NavigationLink(value: WorkCardTap.destination(for: work)) {
                        SensitiveWorkCoverCard(work: work)
                    }
                    .buttonStyle(.cardPress)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

/// How Account hosts this section.
enum AccountWorksLayout: Equatable {
    /// Inside Account's `List` (detailed rows only for work cards).
    case list
    /// Library-style `ScrollView` host — required for compact `NavigationLink` grids.
    case scroll
}

/// Cross-remount snapshot of one `AccountWorksInlineSection`'s pagination
/// state, keyed by list kind + session. `AccountWorksInlineSection` is plain
/// `@State`, which SwiftUI discards whenever Account swaps between its List
/// (Detailed) and ScrollView (Compact) roots, or between any two branches that
/// re-instantiate it — without this, toggling display mode (or just tapping to
/// a different subsection and back) silently snapped the list back to page 1
/// and lost its scroll position. Session-scoped, in-memory only, matching the
/// pattern of `AO3AccountListCountsCache`/`AO3AuthorPageCache` elsewhere.
/// No TTL (a restore only puts back the page the user was on; pull to refresh
/// still reloads), scoped to the username and session generation. A store never
/// evicts another session's snapshots (each Mac window has its own sign-in
/// generation); sign-out and expiry clear them all once no window is signed in.
@MainActor
final class AccountWorksInlineSectionCache {
    static let shared = AccountWorksInlineSectionCache()

    struct Key: Hashable {
        let kind: AO3AccountWorksList.Kind
        let sessionUsername: String
        /// Splits two sessions of the same username (logout/relogin) so a
        /// cross-remount restore can never hand this account a snapshot fetched
        /// under a prior, since-replaced session (T91-RF3/RF5 parity).
        let sessionGeneration: Int
    }

    struct Snapshot {
        var works: [AO3WorkSummary]
        var currentPage: Int
        var totalPages: Int
    }

    private var snapshots = ScopedTTLCache<AO3AccountWorksList.Kind, Snapshot>(
        ttl: .infinity, staleWindow: .infinity
    )

    func snapshot(for key: Key, now: Date = Date()) -> Snapshot? {
        snapshots.fresh(key.kind, scope: key.sessionUsername, generation: key.sessionGeneration, now: now)
    }

    func store(_ snapshot: Snapshot, for key: Key, now: Date = Date()) {
        snapshots.insert(
            snapshot, for: key.kind,
            scope: key.sessionUsername, generation: key.sessionGeneration, now: now
        )
    }

    func removeAll() {
        snapshots.removeAll()
    }

    /// A sign-out while other windows stay signed in: keeps only their sessions,
    /// under the scope the section stores with (`auth.username ?? ""`).
    func retainOnly(sessionsOf live: [AO3AuthService]) {
        let kept = Set(live.map { "\($0.username ?? "")#\($0.sessionGeneration)" })
        snapshots.retainOnly { scope, generation in
            generation.map { kept.contains("\(scope)#\($0)") } ?? false
        }
    }
}

/// An account works list (AO3 History / Marked for Later) embeddable as rows in
/// the Account page's own List — the Activity tab's inline counterpart of the
/// pushed `AO3AccountWorksList` screen. Fetches through the same TTL'd page
/// cache as author profiles, so flipping between Activity segments re-renders
/// from cache instead of re-requesting.
struct AccountWorksInlineSection: View {
    let kind: AO3AccountWorksList.Kind
    var expandAll: Bool
    var layout: AccountWorksLayout = .list
    /// Bumped by the host's pull-to-refresh; a change forces a cache bypass.
    var reloadToken: Int
    /// Pushes the full `AO3AccountWorksList(kind:)` screen — this inline section
    /// is a lightweight preview with no refine-filter panel or Mature-content
    /// reveal toggle of its own, so those stay reachable one tap away.
    var onRefine: () -> Void

    @Environment(AO3AuthService.self) private var auth
    @Environment(PrivacyGate.self) private var gate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var localWorks: [SavedWork]

    @State private var works: [AO3WorkSummary] = []
    @State private var currentPage = 1
    @State private var totalPages = 1
    @State private var phase: Phase = .idle
    @State private var handledReloadToken: Int?
    /// Cancelled and replaced on every load so a fast double-tap (retry, or two
    /// pagination taps in a row) can't race two `load()` calls against the same
    /// @State — mirrors the `launch()` pattern in AO3InboxModel/AO3AuthorProfileModel.
    @State private var activeTask: Task<Void, Never>?

    private enum Phase: Equatable {
        case idle, loading, loaded, failed(String)
    }

    private var entries: [CanonicalWork] {
        canonicalEntries(localLibrary: localWorks)
            .filter { !gate.isHidden($0, enabled: hideMature, mode: matureMode) }
    }

    private func canonicalEntries(localLibrary: [SavedWork]) -> [CanonicalWork] {
        CanonicalWorkMerge.remoteLed(remote: works, localLibrary: localLibrary)
    }

    private var loadTaskID: String {
        "\(auth.username ?? "")|\(reloadToken)"
    }

    var body: some View {
        Group {
            if layout == .scroll {
                scrollBody
            } else {
                listBody
            }
        }
        .task(id: loadTaskID) { await runLoadTask() }
    }

    private var listBody: some View {
        Section {
            phaseContent(useCardRow: true)
        } header: {
            sectionHeader
        }
    }

    private var scrollBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Match detailed List section header + card row alignment.
            sectionHeader
                .padding(.horizontal, CardListMetrics.sideMargin + CardListMetrics.innerHorizontal)
            phaseContent(useCardRow: false)
        }
    }

    private var sectionHeader: some View {
        HStack {
            Text(kind.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondaryInk)
            Spacer()
            Button(action: onRefine) {
                Label("Filters", systemImage: "line.3.horizontal.decrease")
                    .font(.footnote)
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.kudosSecondary)
        }
    }

    @ViewBuilder
    private func phaseContent(useCardRow: Bool) -> some View {
        switch phase {
        case .idle, .loading:
            if works.isEmpty {
                if useCardRow {
                    AO3AuthorLoadingRows()
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding()
                        .accentFill()
                }
            } else {
                rows(useCardRow: useCardRow)
            }
        case let .failed(message):
            AO3ProfileMessageRow(
                title: "Couldn't load your list",
                systemImage: "exclamationmark.triangle",
                message: message,
                actionTitle: "Try Again",
                action: { launch(page: currentPage, bypassCache: true) }
            )
            .modifier(OptionalCardRow(enabled: useCardRow))
        case .loaded where works.isEmpty:
            AO3ProfileMessageRow(
                title: kind.emptyTitle,
                systemImage: "bookmark",
                message: kind.emptyMessage
            )
            .modifier(OptionalCardRow(enabled: useCardRow))
        case .loaded:
            rows(useCardRow: useCardRow)
        }
    }

    private var cacheKey: AccountWorksInlineSectionCache.Key {
        .init(
            kind: kind,
            sessionUsername: auth.username ?? "",
            sessionGeneration: auth.sessionGeneration
        )
    }

    private func runLoadTask() async {
        let bypass = handledReloadToken != nil && handledReloadToken != reloadToken
        handledReloadToken = reloadToken
        guard auth.isLoggedIn else {
            works = []
            phase = .idle
            return
        }
        if phase == .idle, !bypass,
           let cached = AccountWorksInlineSectionCache.shared.snapshot(for: cacheKey),
           !cached.works.isEmpty {
            // This is a freshly (re)constructed instance — the user switched
            // subsections and back. Restore the page it was on instead of
            // silently snapping back to page 1.
            works = cached.works
            currentPage = cached.currentPage
            totalPages = cached.totalPages
            phase = .loaded
            return
        }
        if phase == .idle || bypass {
            await load(page: bypass ? currentPage : 1, bypassCache: bypass)
        }
    }

    /// Cancels any in-flight load before starting a new one — see `activeTask`.
    private func launch(page: Int, bypassCache: Bool = false) {
        activeTask?.cancel()
        activeTask = Task { await load(page: page, bypassCache: bypassCache) }
    }

    @ViewBuilder
    private func rows(useCardRow: Bool) -> some View {
        ForEach(entries) { entry in
            if let work = entry.local {
                // No .cardNavigation here: SensitiveWorkRow already applies it
                // internally (MatureContent.swift) for its non-blurred, non-selecting
                // branch — re-wrapping it stacks a second, unhidden, real-titled
                // NavigationLink behind the blurred branch's reveal gate.
                SensitiveWorkRow(work: work, expandAll: expandAll, twin: entry.remote)
                    .modifier(OptionalCardRow(enabled: useCardRow))
            } else if let remote = entry.remote {
                SensitiveWorkRow(work: remote, expandAll: expandAll)
                    .modifier(OptionalCardRow(enabled: useCardRow))
            }
        }
        if totalPages > 1 {
            SearchPaginationBar(currentPage: currentPage, totalPages: totalPages) { page in
                launch(page: page)
            }
            .modifier(OptionalCardRow(enabled: useCardRow))
        }
    }

    private func load(page: Int, bypassCache: Bool = false) async {
        let expectedSessionGeneration = auth.sessionGeneration
        guard let username = auth.username,
              let url = kind.url(username: username, page: page)
        else {
            works = []
            phase = .idle
            return
        }
        phase = works.isEmpty ? .loading : .loaded
        do {
            let fetched = try await AO3AuthorProfileFetcher.page(
                at: url,
                auth: auth,
                cacheScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth),
                isCurrent: { auth.sessionGeneration == expectedSessionGeneration },
                bypassCache: bypassCache
            )
            try Task.checkCancellation()
            guard auth.sessionGeneration == expectedSessionGeneration else { return }
            let result = try await Self.parse(fetched.html, kind: kind, page: page)
            try Task.checkCancellation()
            guard auth.sessionGeneration == expectedSessionGeneration else { return }
            works = result.works
            currentPage = result.currentPage
            totalPages = result.totalPages
            phase = .loaded
            AccountWorksInlineSectionCache.shared.store(
                .init(works: works, currentPage: currentPage, totalPages: totalPages),
                for: cacheKey
            )
            if let countsKind = kind.countsKind {
                AO3AccountListCountsCache.shared.record(
                    page: result,
                    kind: countsKind,
                    authenticationScope: AO3AuthorProfileFetcher.sessionScopedCacheScope(for: auth)
                )
            }
        } catch is CancellationError {
            // The header task cancels if it scrolls away mid-load; drop back to
            // .idle so its next appearance actually reloads instead of leaving
            // permanent skeletons behind the stale .loading phase.
            if auth.sessionGeneration == expectedSessionGeneration, works.isEmpty { phase = .idle }
            return
        } catch AO3Error.authenticationRequired {
            guard await auth.sessionDidExpire(expectedGeneration: expectedSessionGeneration) else { return }
            works = []
            phase = .idle
        } catch let error as AO3Error {
            guard auth.sessionGeneration == expectedSessionGeneration else { return }
            phase = .failed(error.errorDescription ?? "Something went wrong.")
        } catch {
            guard auth.sessionGeneration == expectedSessionGeneration else { return }
            phase = .failed(UserFacingError.message(for: error))
        }
    }

    nonisolated enum InlinePageFormat: Sendable {
        case bookmarks
        case subscriptions
        case search
    }

    static func parseFormat(for kind: AO3AccountWorksList.Kind) -> InlinePageFormat {
        switch kind {
        case .bookmarks: .bookmarks
        case .subscriptions: .subscriptions
        case .markedForLater, .history, .collection: .search
        }
    }

    /// Same parser per list shape as `AO3AccountWorksList.Kind.fetch`, over the
    /// cached-page HTML instead of a fresh request.
    nonisolated static func parsePage(
        _ html: String,
        format: InlinePageFormat,
        page: Int
    ) throws -> AO3SearchPage {
        switch format {
        case .bookmarks:
            try AO3Client.parseBookmarksPage(html, page: page)
        case .subscriptions:
            try AO3Client.parseSubscriptionsPage(html, page: page)
        case .search:
            try AO3Client.parseSearchPage(html, page: page)
        }
    }

    /// Parses the fetched account list HTML off the main actor.
    static func parse(
        _ html: String,
        kind: AO3AccountWorksList.Kind,
        page: Int
    ) async throws -> AO3SearchPage {
        let format = parseFormat(for: kind)
        return try await AO3Client.parseOffMainActor(label: "AccountWorksInlineSection.\(format)") {
            try parsePage(html, format: format, page: page)
        }
    }
}

/// Applies `.cardRow()` only when embedding in Account's List.
private struct OptionalCardRow: ViewModifier {
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.cardRow()
        } else {
            content
                .padding(.horizontal, CardListMetrics.sideMargin)
        }
    }
}
