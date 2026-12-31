import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The app's top-level sections.
enum AppTab: String, Hashable, CaseIterable, Identifiable {
    case home, library, writing, browse, account, search

    var id: String {
        rawValue
    }

    /// The core tabs in the main tab bar / sidebar. `search` is a global action
    /// presented separately (the iOS search-role slot / a macOS sidebar button).
    /// `account` remains as the Account sheet's navigation scope and to migrate
    /// old restored selections; it is not a tab-bar item.
    /// `writing` appears only when the Writing-tab rule says the account writes.
    static func mainTabs(showsWriting: Bool) -> [AppTab] {
        showsWriting ? [.home, .library, .writing, .browse] : [.home, .library, .browse]
    }

    var title: String {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .writing: "Writing"
        case .browse: "Browse"
        case .account: "Account"
        case .search: "Search"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .library: "books.vertical"
        case .writing: "square.and.pencil"
        case .browse: "safari"
        case .account: "person.crop.circle"
        case .search: "magnifyingglass"
        }
    }

    var selectedSymbol: String {
        switch self {
        case .home: "house.fill"
        case .library: "books.vertical.fill"
        case .writing: "square.and.pencil"
        case .browse: "safari.fill"
        case .account: "person.crop.circle.fill"
        case .search: "magnifyingglass"
        }
    }
}

/// The four AO3-managed reading lists now grouped under Library > On AO3.
enum LibraryAO3Route: String, Hashable, CaseIterable {
    case markedForLater
    case bookmarks
    case subscriptions
    case history
}

/// Destinations owned by the Writing tab.
enum WritingRoute: String, Hashable, CaseIterable {
    case works
    case drafts
    case series
    case collectionsAndChallenges
}

/// Destinations owned by the Home profile/account sheet.
enum AccountSheetRoute: String, Hashable, CaseIterable {
    case dashboard
    case profile
    case inbox
    case preferences
    case moreOnAO3
    case openAO3
    case settings
    case backup
    case about
}

/// Account routes accepted by older deep links and restored navigation state.
/// Keeping this translation pure makes the one-time migration testable without UI.
enum LegacyAccountRoute: String, Hashable, CaseIterable {
    case dashboard
    case works
    case drafts
    case series
    case collections
    case inbox
    case preferences
    case moreOnAO3
    case markedForLater
    case bookmarks
    case subscriptions
    case history
    case settings

    enum Destination: Equatable {
        case account(AccountSheetRoute)
        case writing(WritingRoute)
        case library(LibraryAO3Route)
    }

    var destination: Destination {
        switch self {
        case .dashboard: .account(.dashboard)
        case .works: .writing(.works)
        case .drafts: .writing(.drafts)
        case .series: .writing(.series)
        case .collections: .writing(.collectionsAndChallenges)
        case .inbox: .account(.inbox)
        case .preferences: .account(.preferences)
        case .moreOnAO3: .account(.moreOnAO3)
        case .markedForLater: .library(.markedForLater)
        case .bookmarks: .library(.bookmarks)
        case .subscriptions: .library(.subscriptions)
        case .history: .library(.history)
        case .settings: .account(.settings)
        }
    }
}

/// A request to filter the Library by a single tag, handed across tabs (e.g. from
/// a work's detail page). Mirrors `pendingURL` for the Browse tab.
struct LibraryTagFilter: Equatable {
    enum Field { case userTag, fandom, character, relationship, additional }
    let field: Field
    let value: String
}

/// A request to run an AO3 search for a single tag, handed to the Search tab (e.g.
/// from a tapped fandom/character/relationship/freeform chip).
struct AO3TagSearch: Equatable {
    enum Field {
        case warning, fandom, character, relationship, freeform

        /// The glyph for this tag category. AO3 groups tags by category in its own
        /// markup (`h5.fandoms`, `ul.tags li.characters`, …) and `parseBlurb` already
        /// reads that, so every chip knows which of these it is without asking.
        ///
        /// Chosen to avoid the stat row's vocabulary, which shares the same screen:
        /// `heart` is kudos and `person.2.fill` is the AO3 category (Gen, M/M …),
        /// so relationships take `figure.2` rather than either.
        var symbol: String {
            switch self {
            case .warning: "exclamationmark.triangle"
            case .fandom: "books.vertical"
            case .character: "person"
            case .relationship: "figure.2"
            case .freeform: "tag"
            }
        }

        /// Spoken before the tag, so VoiceOver says "Character, Uzumaki Naruto"
        /// rather than reading a glyph name or nothing at all.
        var accessibilityName: String {
            switch self {
            case .warning: "Warning"
            case .fandom: "Fandom"
            case .character: "Character"
            case .relationship: "Relationship"
            case .freeform: "Tag"
            }
        }
    }
    let field: Field
    let value: String
    /// True when this request switched the user into the Search tab (they were on a
    /// different tab when the chip was tapped). A same-tab tap — a chip on a result
    /// already inside Search's own stack — is a deliberate drill-down (tag A → tag B)
    /// and must not be treated as the start of a brand new, unrelated search.
    let isFreshTabJump: Bool
}

/// A request to show a tag's works page natively (from a tapped AO3 link, e.g. in a
/// work's preface). `url` is AO3's own (already-munged) link; `title` is the readable
/// tag name for the screen title.
struct AO3TagWorksRequest: Hashable {
    let url: URL
    let title: String

    init(url: URL, title: String) {
        self.url = Self.worksListing(for: url)
        self.title = title
    }

    /// A tag link in AO3's own markup points at `/tags/<name>`, the tag's *info*
    /// page — an EPUB preface's "Fandom: Frozen (Disney Movies)" is one, and so is
    /// every tag link on a work page. That page carries no work blurbs at all
    /// (measured: 0 vs 20 on `/works`), so this screen loaded it, parsed nothing,
    /// and said "No works found" for tags with hundreds of thousands of works.
    ///
    /// The listing is one path component further on, so add it when it's missing.
    /// Links that already point at `/works` (or at a sub-listing like
    /// `/bookmarks`) are left alone.
    private static func worksListing(for url: URL) -> URL {
        guard case .tag = AO3Link(url).kind,
              url.path(percentEncoded: true).split(separator: "/").count == 2 else { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        // Rebuilt from the *original* path, not from the decoded components: AO3
        // writes `&` in a tag path as `*a*` and percent-encodes the rest, and
        // re-encoding a decoded component would mangle both.
        components.percentEncodedPath = url.path(percentEncoded: true)
            .hasSuffix("/") ? "\(url.path(percentEncoded: true))works"
            : "\(url.path(percentEncoded: true))/works"
        return components.url ?? url
    }
}

/// Pure rule for whether the Writing tab appears in the tab bar / sidebar (T-513, T-574).
///
/// The Writing tab is shown whenever Kudos holds a local manuscript/draft on this
/// device (even when signed out), or when a signed-in AO3 account has at least one
/// work, series or draft. Offline or before the account answers, the stored
/// last-known answer is used (never guessing `true` for an account never seen to
/// write). Once shown during an app run, the tab stays while signed in; logging
/// out removes it unless a local document exists on this device.
nonisolated struct WritingTabRule: Equatable, Sendable {
    var isSignedIn: Bool
    var workCount: Int?
    var seriesCount: Int?
    var draftCount: Int?
    var hasLocalDrafts: Bool = false
    var lastKnownWrites: Bool = false
    var alreadyShownThisRun: Bool = false

    var showsWritingTab: Bool {
        if hasLocalDrafts { return true }
        guard isSignedIn else { return false }
        if alreadyShownThisRun { return true }
        if (workCount ?? 0) > 0 || (seriesCount ?? 0) > 0 || (draftCount ?? 0) > 0 {
            return true
        }
        if workCount == 0, seriesCount == 0, draftCount == 0 {
            return false
        }
        return lastKnownWrites
    }
}

/// Persists the last-known "writes" answer per AO3 username so offline launches
/// and pre-response states match the account's last observed writing state
/// without guessing `true` for an unseen account.
nonisolated struct WritingTabStateStore {
    private static let key = "ao3LastKnownWritesByUsername"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func lastKnownWrites(for username: String?) -> Bool {
        guard let username = normalized(username) else { return false }
        return values[username] ?? false
    }

    func setLastKnownWrites(_ writes: Bool, for username: String?) {
        guard let username = normalized(username) else { return }
        var next = values
        next[username] = writes
        defaults.set(next, forKey: Self.key)
    }

    private var values: [String: Bool] {
        defaults.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
    }

    private func normalized(_ username: String?) -> String? {
        guard let trimmed = username?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }
}

nonisolated enum WritingTabEvents {
    enum Payload: Sendable {
        case authChanged(isSignedIn: Bool, username: String?, authenticationScope: String?)
        case countsChanged(authenticationScope: String)
        case draftSaved(username: String?)
        case localDocumentsChanged(root: URL)
    }

    static let notificationName = Notification.Name("KudosWritingTabInputsDidChange")

    static func notifyAuthChanged(isSignedIn: Bool, username: String?, authenticationScope: String?) {
        post(.authChanged(
            isSignedIn: isSignedIn,
            username: username,
            authenticationScope: authenticationScope
        ))
    }

    static func notifyCountsChanged(authenticationScope: String) {
        post(.countsChanged(authenticationScope: authenticationScope))
    }

    static func notifyDraftSaved(username: String? = nil) {
        post(.draftSaved(username: username))
    }

    static func notifyLocalDocumentsChanged(root: URL) {
        post(.localDocumentsChanged(root: root))
    }

    private static func post(_ payload: Payload) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: notificationName, object: payload)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: notificationName, object: payload)
            }
        }
    }
}

/// Shared navigation state so other tabs can hand a URL to the browser and
/// switch to it (e.g. opening a saved bookmark).
struct QueueSearchRoute {
    let id = UUID()
    let searchID: UUID
    let queueID: UUID
    let page: AO3SearchPage?
}

@Observable
final class AppRouter {
    struct RestoredSelection: Equatable {
        let tab: AppTab
        let presentsAccount: Bool
    }

    var selection: AppTab = .home {
        didSet {
            // Remember where we came from so the focused Search mode's Back button
            // can return there (iOS). Never record Search itself as the target.
            if oldValue != .search { lastNonSearchTab = oldValue }
            if selection != .home, selection != .writing {
                restoredWritingSelection = false
            }
            // Library never got to it, and the reader has gone elsewhere since.
            if selection != .library, pendingLibraryShelf != nil { pendingLibraryShelf = nil }
        }
    }

    /// Whether the Writing tab is currently in `mainTabs`.
    private(set) var showsWritingTab = false
    /// Whether this device currently holds any local document or recovery draft (T-574).
    private(set) var hasLocalDrafts = false
    /// Active core tabs derived from `showsWritingTab`.
    var mainTabs: [AppTab] {
        AppTab.mainTabs(showsWriting: showsWritingTab)
    }

    @ObservationIgnored private var writingStateStore: WritingTabStateStore
    @ObservationIgnored private var recoveryStore: WritingTextRecovery
    @ObservationIgnored private var localDocumentsRoot: URL
    @ObservationIgnored private var isSignedInSession = false
    @ObservationIgnored private var activeUsername: String?
    @ObservationIgnored private var evaluatedAccount: String?
    @ObservationIgnored private var activeAuthenticationScope: String?
    @ObservationIgnored private var restoredWritingSelection = false
    @ObservationIgnored private var writingTabObserver: NSObjectProtocol?

    init(
        writingStateStore: WritingTabStateStore = WritingTabStateStore(),
        recoveryStore: WritingTextRecovery = WritingTextRecovery(),
        localDocumentsRoot: URL = WritingDocumentStore.defaultRoot
    ) {
        self.writingStateStore = writingStateStore
        self.recoveryStore = recoveryStore
        self.localDocumentsRoot = localDocumentsRoot
        writingTabObserver = NotificationCenter.default.addObserver(
            forName: WritingTabEvents.notificationName,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            guard let payload = notification.object as? WritingTabEvents.Payload else { return }
            self?.handleWritingTabPayload(payload)
        }
    }

    deinit {
        if let writingTabObserver {
            NotificationCenter.default.removeObserver(writingTabObserver)
        }
    }

    /// The tab the focused Search mode returns to when its Back button is tapped.
    var lastNonSearchTab: AppTab = .library
    /// Home presents Account as a sheet (or trailing inspector on Open/Book Duo);
    /// it is no longer a root tab.
    var isPresentingAccount = false
    /// Shared Account navigation stack so rotating or folding between the Duo
    /// inspector and sheet hosts preserves the active destination (including deep links).
    var accountNavigationPath = NavigationPath()
    /// True while Home is at its root and out of Select mode, so its rail toolbar can
    /// host Account's Close button (`Duo-Open-Account`). When false, Account falls back
    /// to a modal sheet with its own Done button instead of showing without Close.
    var isHomeReadyForAccountInspector = true
    private var opensWebsiteAfterAccountDismiss = false
    private var websiteURLAfterAccountDismiss: URL?
    private var tagSearchAfterAccountDismiss: AO3TagSearch?
    var pendingAccountRoute: AccountSheetRoute?
    var pendingWritingRoute: WritingRoute?
    var pendingLibraryAO3Route: LibraryAO3Route?
    /// A URL the AO3 website sheet should load (set by `open`).
    var pendingURL: URL?
    /// Root-presented AO3 website sheet. Hosted on `ContentView` so `open`
    /// does not switch the user into the Browse tab — Done returns them to
    /// whatever tab/subpage they came from.
    var isPresentingWebBrowser = false
    var pendingWorkLink: (id: Int, chapterID: Int?)?
    var pendingLoginWorkLink: (id: Int, chapterID: Int?)?
    var pendingLoginSessionGeneration: Int?
    var isPresentingLinkedWorkLogin = false
    private var opensWebsiteAfterLinkedWorkLoginDismiss = false
    private var websiteURLAfterLinkedWorkLoginDismiss: URL?
    private var isDismissingLinkedWorkForLogin = false
    private var reopenLinkedWorkAfterDismiss = false
    private(set) var workLinkEpoch = 0
    var isPresentingLinkedWork = false
    private var pendingAO3LinkAfterPanelDismiss: URL?
    /// A tag the Library should filter by on its next appearance (e.g. tapped on a
    /// work's detail page). Consumed + cleared by `LibraryView`.
    var pendingLibraryTag: LibraryTagFilter?
    /// A Library section to push on its next appearance (e.g. Home Resume "See all"
    /// → Reading Now). Consumed + cleared by `LibraryView`.
    var pendingLibrarySection: LibrarySectionKind?
    /// A shelf chosen in Home's sidebar, to open on top of Library's own stack. Consumed + cleared by
    /// `LibraryView`.
    private(set) var pendingLibraryShelf: LibraryShelfID?
    /// How many pages Library's path had once the last shortcut's page lay on top of it.
    @ObservationIgnored private var shortcutDepth: Int?
    /// The focused Comments screen owns its tab's system accessory while its
    /// composer is available; Read Aloud remains visible on other tabs.
    var commentAccessoryTab: AppTab?
    /// The tab that asked for it, drawn as the pushed list's kicker.
    var pendingLibrarySectionOrigin: String?
    /// A tag the Search tab should search AO3 for (e.g. a tapped fandom/character/
    /// relationship chip). Consumed + cleared by `SearchView`.
    var pendingTagSearch: AO3TagSearch?
    var pendingLandingTagSearch: AO3TagSearch?
    var pendingLandingTagWorks: AO3TagWorksRequest?
    var pendingQueueSearch: QueueSearchRoute?
    var currentQueueID: UUID?
    func consumeQueueSearchRoute() -> QueueSearchRoute? {
        guard let route = pendingQueueSearch else { return nil }
        currentQueueID = route.queueID
        pendingQueueSearch = nil
        return route
    }
    /// A tag's works page to show natively in Browse (e.g. an AO3 link tapped in a
    /// work's preface). Consumed + cleared by `BrowseView`.
    var pendingTagWorks: AO3TagWorksRequest?
    /// A verified account/pseud destination to push in the currently-selected tab's
    /// navigation stack. Every root stack consumes this through the shared author
    /// navigation modifier, so reader/comment/byline links use one route.
    var pendingAuthorProfile: AO3AuthorRoute?
    /// Bumps on every `openAuthorProfile` so tab stacks always observe a change —
    /// including re-tapping the same author (Optional equality would skip `onChange`).
    private(set) var authorProfileNavigationEpoch: UInt = 0
    /// Disables work-card `cardNavigation` links while a nested author or series link settles.
    /// Any work/reader push from the same touch should dismiss itself.
    private(set) var cardNavigationSuppressed = false
    @ObservationIgnored private var cardNavigationSuppressionTask: Task<Void, Never>?

    /// The one stack allowed to consume the pending author route. Account owns a
    /// separate sheet stack even though Home remains the selected root tab.
    var authorNavigationTarget: AppTab {
        isPresentingAccount ? .account : selection
    }

    /// The one right-hand inspector panel open anywhere in the app. Routing every
    /// panel (Search filters, Reader chapters/display) through a single
    /// shared value guarantees only one inspector is ever presented at a time —
    /// two presented simultaneously crash AppKit's layout.
    var panel: Panel = .none

    enum Panel: Equatable {
        case none, searchFilters, libraryFilters, readerChapters, readerDisplay, readerFind
    }

    var canPresentLinkedWorkOverPanel: Bool {
        panel != .searchFilters && panel != .libraryFilters
    }

    var webBrowserPresentation: Binding<Bool> {
        Binding(
            get: {
                self.isPresentingWebBrowser && !self.isPresentingLinkedWork
                    && !self.isPresentingLinkedWorkLogin
            },
            set: { self.isPresentingWebBrowser = $0 }
        )
    }

    /// Opens a URL in the in-app AO3 website sheet without changing tabs.
    ///
    /// Scheme + host gates live at this sink, not at the call sites.
    /// `javascript:` / `data:` / `file:` are refused (not handed to the
    /// system opener). Non-AO3 `http(s)` is routed to the system browser so
    /// it never shares the AO3 cookie store. Only `https` AO3 hosts present
    /// the in-app sheet (`AO3AuthorRoute.isAO3URL` is https-only).
    func open(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        if isPresentingAccount || opensWebsiteAfterAccountDismiss {
            openWebsiteAfterDismissingAccount(url)
            return
        }
        if isPresentingLinkedWorkLogin || opensWebsiteAfterLinkedWorkLoginDismiss {
            openWebsiteAfterDismissingLinkedWorkLogin(url)
            return
        }
        let destination = Self.canonicalAO3URL(url)
        if !AO3AuthorRoute.isAO3URL(destination) {
            #if os(macOS)
            NSWorkspace.shared.open(destination)
            #else
            UIApplication.shared.open(destination)
            #endif
            return
        }
        pendingURL = destination
        isPresentingWebBrowser = true
    }

    /// Presents the AO3 website sheet at its home page (Browse toolbar entry).
    /// Does not change the selected tab.
    func openWebsite() {
        // Leave pendingURL alone if something just queued a deep link; otherwise
        // the sheet opens on AO3 home (BrowserModel's default load).
        isPresentingWebBrowser = true
    }

    /// Routes an AO3 link (e.g. tapped in a work's preface) to the matching native
    /// action where one exists — a tag's `/tags/<name>/works` page opens a native
    /// works list — falling back to the in-app web view for everything else.
    func openAO3Link(_ url: URL) {
        let link = AO3Link(url)
        guard link.kind != .notAO3 else {
            open(url)
            return
        }
        // A second link while the filter sheet is still dismissing must wait too.
        // The newer URL replaces the one already queued.
        if pendingAO3LinkAfterPanelDismiss != nil
            || (panel == .searchFilters && selection == .search)
            || (panel == .libraryFilters && selection == .library) {
            pendingAO3LinkAfterPanelDismiss = url
            panel = .none
            return
        }
        if case let .work(id, chapterID) = link.kind {
            openWorkLink(id: id, chapterID: chapterID)
            return
        }
        let destination = Self.canonicalAO3URL(url)
        if let author = Self.authorRoute(for: destination) {
            openAuthorProfile(author)
            return
        }
        if case let .tag(tag) = link.kind, AO3AuthorRoute.isAO3URL(destination) {
            let request = AO3TagWorksRequest(url: destination, title: tag)
            if isPresentingLinkedWork {
                isPresentingWebBrowser = false
                pendingLandingTagWorks = request
            } else {
                pendingTagWorks = request
                selection = .browse
            }
            return
        }
        open(destination)
    }

    private func openWorkLink(id: Int, chapterID: Int?) {
        pendingWorkLink = (id, chapterID)
        workLinkEpoch &+= 1
        if isPresentingAccount {
            isPresentingAccount = false
        } else if isPresentingLinkedWorkLogin || opensWebsiteAfterLinkedWorkLoginDismiss {
            pendingLoginWorkLink = nil
            pendingLoginSessionGeneration = nil
            opensWebsiteAfterLinkedWorkLoginDismiss = false
            websiteURLAfterLinkedWorkLoginDismiss = nil
            isPresentingLinkedWorkLogin = false
        } else if isDismissingLinkedWorkForLogin || reopenLinkedWorkAfterDismiss {
            isDismissingLinkedWorkForLogin = false
            pendingLoginWorkLink = nil
            pendingLoginSessionGeneration = nil
            reopenLinkedWorkAfterDismiss = true
        } else if isPresentingWebBrowser && !isPresentingLinkedWork {
            // A newer work supersedes a login kept open across password reset.
            pendingLoginWorkLink = nil
            pendingLoginSessionGeneration = nil
            isPresentingWebBrowser = false
        } else {
            pendingLoginWorkLink = nil
            pendingLoginSessionGeneration = nil
            isPresentingWebBrowser = false
            isPresentingLinkedWork = true
        }
    }

    private static func canonicalAO3URL(_ url: URL) -> URL {
        guard AO3Link(url).kind != .notAO3,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.scheme = "https"
        if parts.host?.lowercased() == "ao3.org" { parts.host = "archiveofourown.org" }
        return parts.url ?? url
    }

    func requestLinkedWorkLogin(sessionGeneration: Int) {
        guard let pendingWorkLink else { return }
        pendingLoginWorkLink = pendingWorkLink
        pendingLoginSessionGeneration = sessionGeneration
        isDismissingLinkedWorkForLogin = true
        reopenLinkedWorkAfterDismiss = false
        isPresentingLinkedWork = false
    }

    func linkedWorkDidDismiss() {
        if isDismissingLinkedWorkForLogin {
            isDismissingLinkedWorkForLogin = false
            pendingWorkLink = nil
            if pendingLoginWorkLink != nil { isPresentingLinkedWorkLogin = true }
        } else if reopenLinkedWorkAfterDismiss {
            reopenLinkedWorkAfterDismiss = false
            if pendingWorkLink != nil { isPresentingLinkedWork = true }
        } else {
            pendingWorkLink = nil
        }
    }

    func panelDidDismiss() {
        guard let url = pendingAO3LinkAfterPanelDismiss else { return }
        pendingAO3LinkAfterPanelDismiss = nil
        openAO3Link(url)
    }

    /// Pushes a verified author route without changing tabs. Keeping the current
    /// stack means a byline tap returns to the exact work, comment, or reader entry
    /// point on Back.
    func openAuthorProfile(_ route: AO3AuthorRoute) {
        // Suppress first so the same-touch row NavigationLink can still be disabled /
        // auto-dismissed before we hand the route to the active tab stack.
        suppressCardNavigationForNestedLink()
        pendingAuthorProfile = route
        authorProfileNavigationEpoch &+= 1
    }

    /// An author route requested mid-modal (a Comments sheet's byline or reply-quote
    /// tap) that must wait for the *current* sheet/full-screen-cover chain to actually
    /// finish tearing down before it pushes — see `requestAuthorProfileAfterDismiss`.
    ///
    /// At most one is ever queued: it doubles as the app-wide "an author push is
    /// already in flight" flag, so a second byline tap mid-dismiss is dropped rather
    /// than landing the same profile on the stack twice — including when the two taps
    /// come from *different* views (a comment byline and the composer's reply-quote
    /// byline are separate `View` structs and cannot see each other's local state).
    private(set) var pendingAuthorProfileAfterDismiss: AO3AuthorRoute?

    /// Queues an author route to open once the caller's modal presentation reports
    /// its dismiss animation complete. Callers still call `dismiss()` themselves right
    /// after; the presenter's own `.sheet`/`.fullScreenCover` `onDismiss` closure must
    /// call `openPendingAuthorProfileAfterDismiss()` to actually push it — that closure
    /// only fires once SwiftUI's dismiss transition genuinely finishes, replacing a
    /// guessed-duration sleep with the real completion signal. See `CommentsSheetModifier`.
    ///
    /// **Presenter contract:** every modal presenter that can host a view calling this
    /// must drain it from its own `onDismiss` (draining is a no-op when nothing is
    /// queued, so over-hooking is safe — *under*-hooking is the hazard: a route queued
    /// under a presenter that never drains would strand here and then fire on some
    /// later, unrelated dismissal). `CommentsSheetModifier` additionally cancels any
    /// stale route when it opens, so a strand cannot outlive one Comments presentation.
    ///
    /// - Returns: `false` when a route is already queued, in which case nothing is
    ///   overwritten and the caller should leave its own presentation alone — first
    ///   tap wins, matching the re-entrancy guard this replaced.
    @discardableResult
    func requestAuthorProfileAfterDismiss(_ route: AO3AuthorRoute) -> Bool {
        guard pendingAuthorProfileAfterDismiss == nil else { return false }
        pendingAuthorProfileAfterDismiss = route
        return true
    }

    /// Call from a modal presenter's `onDismiss` closure. No-ops if nothing is queued
    /// (e.g. the presentation the closure belongs to wasn't the one a route was queued
    /// against) — safe to call from more than one presenter in a nested-sheet chain.
    func openPendingAuthorProfileAfterDismiss() {
        guard let route = pendingAuthorProfileAfterDismiss else { return }
        pendingAuthorProfileAfterDismiss = nil
        openAuthorProfile(route)
    }

    /// Drops a queued route without opening it. Called when a Comments presentation
    /// *begins* so a route left over from an earlier presentation can never push a
    /// profile the user didn't ask for. Safe by construction: queuing only ever
    /// happens on the way out of a presentation, never as one opens.
    func cancelPendingAuthorProfileAfterDismiss() {
        pendingAuthorProfileAfterDismiss = nil
    }

    /// Active tab stack takes the pending route (if any) and clears it.
    func consumePendingAuthorProfile() -> AO3AuthorRoute? {
        let route = pendingAuthorProfile
        pendingAuthorProfile = nil
        return route
    }

    /// Gives List and any same-touch work push time to settle after a nested link tap.
    func suppressCardNavigationForNestedLink() {
        cardNavigationSuppressed = true
        cardNavigationSuppressionTask?.cancel()
        cardNavigationSuppressionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            self?.cardNavigationSuppressed = false
        }
    }

    /// Migrates a persisted Account-tab selection to Home + the Account sheet,
    /// and falls back to Home when a persisted Writing-tab selection is restored
    /// while the Writing tab is hidden.
    static func restoredSelection(from rawValue: String?, showsWriting: Bool = false) -> RestoredSelection {
        guard let rawValue, let tab = AppTab(rawValue: rawValue) else {
            return RestoredSelection(tab: .home, presentsAccount: false)
        }
        if tab == .account {
            return RestoredSelection(tab: .home, presentsAccount: true)
        }
        if tab == .writing, !showsWriting {
            return RestoredSelection(tab: .home, presentsAccount: false)
        }
        return RestoredSelection(tab: tab, presentsAccount: false)
    }

    func restoreSelection(from rawValue: String?) {
        let wantsWriting = (rawValue == AppTab.writing.rawValue)
        let restored = Self.restoredSelection(from: rawValue, showsWriting: showsWritingTab)
        selection = restored.tab
        isPresentingAccount = restored.presentsAccount
        restoredWritingSelection = wantsWriting && !showsWritingTab
    }

    @discardableResult
    func evaluateWritingTab(
        isSignedIn: Bool,
        username: String? = nil,
        workCount: Int? = nil,
        seriesCount: Int? = nil,
        draftCount: Int? = nil,
        hasLocalDrafts: Bool? = nil
    ) -> Bool {
        isSignedInSession = isSignedIn
        let effectiveUsername = username ?? activeUsername
        let normalizedUser = Self.normalizedAccount(effectiveUsername)
        let accountSwitched = isSignedIn
            && evaluatedAccount != nil
            && normalizedUser != evaluatedAccount
        if isSignedIn {
            evaluatedAccount = normalizedUser
        } else {
            evaluatedAccount = nil
        }
        if accountSwitched {
            restoredWritingSelection = false
            pendingWritingRoute = nil
        }
        let resolvedHasLocalDrafts: Bool
        if let hasLocalDrafts {
            resolvedHasLocalDrafts = hasLocalDrafts
        } else {
            resolvedHasLocalDrafts = Self.hasLiveLocalDocuments(in: localDocumentsRoot)
                || (isSignedIn && recoveryStore.hasLocalDrafts(for: effectiveUsername))
        }
        if isSignedIn {
            if resolvedHasLocalDrafts || (workCount ?? 0) > 0 || (seriesCount ?? 0) > 0 || (draftCount ?? 0) > 0 {
                writingStateStore.setLastKnownWrites(true, for: effectiveUsername)
            } else if workCount == 0, seriesCount == 0, draftCount == 0 {
                writingStateStore.setLastKnownWrites(false, for: effectiveUsername)
            }
        }
        let rule = WritingTabRule(
            isSignedIn: isSignedIn,
            workCount: workCount,
            seriesCount: seriesCount,
            draftCount: draftCount,
            hasLocalDrafts: resolvedHasLocalDrafts,
            lastKnownWrites: writingStateStore.lastKnownWrites(for: effectiveUsername),
            alreadyShownThisRun: accountSwitched ? false : showsWritingTab
        )
        return applyWritingTabRule(rule)
    }

    @discardableResult
    func evaluateWritingTab(_ rule: WritingTabRule) -> Bool {
        applyWritingTabRule(rule)
    }

    @discardableResult
    func evaluateWritingTab(
        from header: AO3AuthorHeader,
        route: AO3AuthorRoute,
        username: String?,
        isSignedIn: Bool
    ) -> Bool {
        let effectiveUsername = username ?? route.username
        // A header with no count but a recent work or series is still proof of writing;
        // an empty list without a count proves nothing (unknown, never zero).
        let workCount = header.listCount(for: .works, route: route)
            ?? header.recentWorks.flatMap { $0.isEmpty ? nil : $0.count }
        let seriesCount = header.listCount(for: .series, route: route)
            ?? header.recentSeries.flatMap { $0.isEmpty ? nil : $0.count }
        let draftCount = header.draftsListCount()
        let hasLocal = Self.hasLiveLocalDocuments(in: localDocumentsRoot)
            || (isSignedIn && recoveryStore.hasLocalDrafts(for: effectiveUsername))
        return evaluateWritingTab(
            isSignedIn: isSignedIn,
            username: effectiveUsername,
            workCount: workCount,
            seriesCount: seriesCount,
            draftCount: draftCount,
            hasLocalDrafts: hasLocal
        )
    }

    func noteDraftSaved(username: String? = nil) {
        let effectiveUsername = username ?? activeUsername
        writingStateStore.setLastKnownWrites(true, for: effectiveUsername)
        _ = evaluateWritingTab(
            isSignedIn: true,
            username: effectiveUsername,
            draftCount: 1,
            hasLocalDrafts: true
        )
    }

    /// Marks that a local document now exists on this device (`Studio-Start-Writing`),
    /// flipping `hasLocalDrafts` and showing the Writing tab immediately, signed in or not.
    func noteLocalDocumentCreated() {
        hasLocalDrafts = true
        _ = evaluateWritingTab(
            isSignedIn: isSignedInSession,
            username: activeUsername,
            hasLocalDrafts: true
        )
    }

    /// Synchronous check for live manuscripts under `WritingDocumentStore`'s folder.
    static func hasLiveLocalDocuments(in root: URL) -> Bool {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return false }
        for directory in entries {
            guard UUID(uuidString: directory.lastPathComponent) != nil else { continue }
            let workFile = WritingDocumentPaths.workFile(directory)
            let deletionMarker = WritingDocumentPaths.deletionMarker(directory)
            if FileManager.default.fileExists(atPath: workFile.path),
               !FileManager.default.fileExists(atPath: deletionMarker.path) {
                return true
            }
        }
        return false
    }

    /// Shows the Writing tab for the current session without writing to
    /// persistent account defaults (used by DEBUG screenshot routes).
    func revealWritingTabForSession() {
        showsWritingTab = true
    }

    private func applyWritingTabRule(_ rule: WritingTabRule) -> Bool {
        hasLocalDrafts = rule.hasLocalDrafts
        let next = rule.showsWritingTab
        if next {
            showsWritingTab = true
            if (restoredWritingSelection || pendingWritingRoute != nil),
               selection == .home,
               !isPresentingAccount {
                selection = .writing
            }
            restoredWritingSelection = false
        } else {
            if selection == .writing {
                selection = .home
            }
            showsWritingTab = false
            if !rule.isSignedIn {
                restoredWritingSelection = false
            }
        }
        return next
    }

    private static func normalizedAccount(_ username: String?) -> String? {
        guard let trimmed = username?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    private func handleWritingTabPayload(_ payload: WritingTabEvents.Payload) {
        switch payload {
        case let .authChanged(isSignedIn, username, authenticationScope):
            activeUsername = isSignedIn ? username : nil
            activeAuthenticationScope = isSignedIn ? authenticationScope : nil
            guard isSignedIn else {
                _ = evaluateWritingTab(
                    isSignedIn: false,
                    hasLocalDrafts: Self.hasLiveLocalDocuments(in: localDocumentsRoot)
                )
                return
            }
            let workCount = authenticationScope.flatMap {
                AO3AccountListCountsCache.shared.count(for: .myWorks, authenticationScope: $0)?.knownCount
            }
            let seriesCount = authenticationScope.flatMap {
                AO3AccountListCountsCache.shared.count(for: .series, authenticationScope: $0)?.knownCount
            }
            let draftCount = authenticationScope.flatMap {
                AO3AccountListCountsCache.shared.count(for: .drafts, authenticationScope: $0)?.knownCount
            }
            _ = evaluateWritingTab(
                isSignedIn: true,
                username: username,
                workCount: workCount,
                seriesCount: seriesCount,
                draftCount: draftCount,
                hasLocalDrafts: Self.hasLiveLocalDocuments(in: localDocumentsRoot)
                    || recoveryStore.hasLocalDrafts(for: username)
            )
        case let .countsChanged(authenticationScope):
            guard let username = activeUsername else { return }
            let scope = activeAuthenticationScope ?? authenticationScope
            guard scope == authenticationScope else { return }
            let cache = AO3AccountListCountsCache.shared
            let workCount = cache.count(for: .myWorks, authenticationScope: scope)?.knownCount
            let seriesCount = cache.count(for: .series, authenticationScope: scope)?.knownCount
            let draftCount = cache.count(for: .drafts, authenticationScope: scope)?.knownCount
            _ = evaluateWritingTab(
                isSignedIn: true,
                username: username,
                workCount: workCount,
                seriesCount: seriesCount,
                draftCount: draftCount,
                hasLocalDrafts: Self.hasLiveLocalDocuments(in: localDocumentsRoot)
                    || recoveryStore.hasLocalDrafts(for: username)
            )
        case let .draftSaved(username):
            if let username, let activeUsername,
               Self.normalizedAccount(username) != Self.normalizedAccount(activeUsername) {
                return
            }
            guard activeUsername != nil || username != nil else { return }
            noteDraftSaved(username: username ?? activeUsername)
        case let .localDocumentsChanged(root):
            guard root.standardizedFileURL == localDocumentsRoot.standardizedFileURL else { return }
            let hasLocal = Self.hasLiveLocalDocuments(in: localDocumentsRoot)
                || (isSignedInSession && recoveryStore.hasLocalDrafts(for: activeUsername))
            _ = evaluateWritingTab(
                isSignedIn: isSignedInSession,
                username: activeUsername,
                hasLocalDrafts: hasLocal
            )
        }
    }

    func showAccount(_ route: AccountSheetRoute? = nil) {
        if !isPresentingAccount {
            accountNavigationPath = NavigationPath()
        }
        selection = .home
        pendingAccountRoute = route
        isPresentingAccount = true
    }

    func openWebsiteAfterDismissingAccount(_ url: URL? = nil) {
        opensWebsiteAfterAccountDismiss = true
        websiteURLAfterAccountDismiss = url
        isPresentingAccount = false
    }

    func accountDidDismiss() {
        accountNavigationPath = NavigationPath()
        guard opensWebsiteAfterAccountDismiss else { return }
        let url = websiteURLAfterAccountDismiss
        opensWebsiteAfterAccountDismiss = false
        websiteURLAfterAccountDismiss = nil
        if let url {
            open(url)
        } else {
            openWebsite()
        }
    }

    /// Runs the full post-dismissal cleanup once Account has finished leaving screen:
    /// resets Account's stack and delivers queued AO3 website, work, or search routes.
    func finalizeAccountDismissal() {
        accountDidDismiss()
        if let search = tagSearchAfterAccountDismiss {
            tagSearchAfterAccountDismiss = nil
            beginTagSearch(search.field, search.value)
        }
        if pendingWorkLink != nil {
            isPresentingLinkedWork = true
        }
    }

    func openWebsiteAfterDismissingLinkedWorkLogin(_ url: URL) {
        opensWebsiteAfterLinkedWorkLoginDismiss = true
        websiteURLAfterLinkedWorkLoginDismiss = url
        isPresentingLinkedWorkLogin = false
    }

    /// Login sheet finished dismissing. A password-reset / invitation browser keeps
    /// `pendingLoginWorkLink` so closing that browser can present this login again.
    func linkedWorkLoginSheetDidDismiss(isLoggedIn: Bool, sessionGeneration: Int) {
        if let link = pendingLoginWorkLink, isLoggedIn,
           sessionGeneration != pendingLoginSessionGeneration {
            pendingLoginWorkLink = nil
            pendingLoginSessionGeneration = nil
            let url = link.chapterID.map {
                AO3Client.chapterURL(workID: link.id, chapterID: $0)
            } ?? AO3Client.workURL(workID: link.id)
            openAO3Link(url)
        } else if !opensWebsiteAfterLinkedWorkLoginDismiss {
            pendingLoginWorkLink = nil
            pendingLoginSessionGeneration = nil
            if pendingWorkLink != nil { isPresentingLinkedWork = true }
        }
        linkedWorkLoginDidDismiss()
    }

    func linkedWorkLoginDidDismiss() {
        guard opensWebsiteAfterLinkedWorkLoginDismiss else { return }
        let url = websiteURLAfterLinkedWorkLoginDismiss
        opensWebsiteAfterLinkedWorkLoginDismiss = false
        websiteURLAfterLinkedWorkLoginDismiss = nil
        if let url, pendingWorkLink == nil {
            open(url)
        }
    }

    /// Root AO3 browser sheet finished dismissing.
    func webBrowserDidDismiss() {
        if pendingWorkLink != nil {
            isPresentingLinkedWork = true
        } else if pendingLoginWorkLink != nil {
            isPresentingLinkedWorkLogin = true
        }
    }

    func openLegacyAccountRoute(_ route: LegacyAccountRoute) {
        switch route.destination {
        case let .account(destination):
            showAccount(destination)
        case let .writing(destination):
            pendingWritingRoute = destination
            selection = showsWritingTab ? .writing : .home
        case let .library(destination):
            pendingLibraryAO3Route = destination
            selection = .library
        }
    }

    func consumePendingAccountRoute() -> AccountSheetRoute? {
        defer { pendingAccountRoute = nil }
        return pendingAccountRoute
    }

    func consumePendingWritingRoute() -> WritingRoute? {
        defer { pendingWritingRoute = nil }
        return pendingWritingRoute
    }

    func consumePendingLibraryAO3Route() -> LibraryAO3Route? {
        defer { pendingLibraryAO3Route = nil }
        return pendingLibraryAO3Route
    }

    /// True while a nested link is settling — work/reader destinations
    /// opened by the same List row touch should `dismiss()` (async, not in the
    /// same navigation transaction as the push).
    var shouldSuppressCardNavigation: Bool {
        cardNavigationSuppressed
    }

    static func authorRoute(for url: URL) -> AO3AuthorRoute? {
        AO3AuthorRoute(url: url)
    }

    /// Turns a once-decoded AO3 tag slug into a readable name.
    static func unmungeTag(_ slug: String) -> String {
        AO3Link.unmungeTag(slug)
    }

    /// Switches to the Library and filters it to works containing `value` in `field`.
    func filterLibrary(_ field: LibraryTagFilter.Field, _ value: String) {
        pendingLibraryTag = LibraryTagFilter(field: field, value: value)
        selection = .library
    }

    /// Switches to the Library and pushes the full list for `kind` (e.g. Home Resume
    /// "See all" → `.readingNow`).
    func showLibrarySection(_ kind: LibrarySectionKind, from origin: String? = nil) {
        pendingLibrarySection = kind
        pendingLibrarySectionOrigin = origin
        selection = .library
    }

    /// Switches to the Library and opens a shelf's page there, on top of the pages in Library's own path.
    func openLibraryShelf(_ shelf: LibraryShelfID) {
        pendingLibraryShelf = shelf
        selection = .library
    }

    /// Puts the waiting shelf on top of Library's path. A deep link clears that path first. A shortcut
    /// keeps it, so Back returns to the last page there. (A page pushed beside the path, such as Queue
    /// Details, is not in it: SwiftUI lets go of that one.) Nothing is added when the same page is on top
    /// already, also when it came from Home's "See All". An earlier shortcut's page, with nothing opened
    /// from it, makes room: Back must not lead through every shortcut of the week. Says whether a page
    /// was opened.
    @discardableResult
    func consumeLibraryShelf(into path: inout NavigationPath) -> Bool {
        guard selection == .library, let shelf = pendingLibraryShelf else { return false }
        pendingLibraryShelf = nil
        let destination = LibraryShelfDestination.destination(for: shelf)
        var samePages: [any Hashable] = [destination]
        if let section = destination as? LibrarySectionRoute {
            samePages.append(LibrarySectionRoute(kind: section.kind, originKicker: "Home"))
        }
        guard !samePages.contains(where: { Self.isOnTop($0, of: path) }) else { return false }
        if path.count == shortcutDepth, HomeDrawerShortcut.allCases.contains(where: {
            Self.isOnTop(LibraryShelfDestination.destination(for: $0.shelf), of: path)
        }) {
            path.removeLast()
        }
        path.append(destination)
        shortcutDepth = path.count
        return true
    }

    /// The reader went back past the last shortcut's page. What lies there from now on they opened themselves.
    func libraryPathChanged(to count: Int) {
        if let depth = shortcutDepth, count < depth { shortcutDepth = nil }
    }

    /// A path does not name its elements, but two paths can be compared.
    private static func isOnTop(_ page: any Hashable, of path: NavigationPath) -> Bool {
        guard !path.isEmpty else { return false }
        var candidate = path
        candidate.removeLast()
        candidate.append(page)
        return candidate == path
    }

    /// Home shows its own first page, with nothing over it that the app's root presents.
    var isHomeAtRest: Bool {
        selection == .home && isHomeReadyForAccountInspector && panel == .none
            && !isPresentingAccount && !isPresentingWebBrowser
            && !isPresentingLinkedWork && !isPresentingLinkedWorkLogin
    }

    /// Switches to Search and runs an AO3 search for `value` in the given tag `field`
    /// (a tapped fandom/character/relationship/freeform chip → "more works with this").
    func searchAO3(_ field: AO3TagSearch.Field, _ value: String) {
        if isPresentingLinkedWork {
            pendingLandingTagSearch = AO3TagSearch(field: field, value: value, isFreshTabJump: false)
            return
        }
        if isPresentingAccount || tagSearchAfterAccountDismiss != nil {
            tagSearchAfterAccountDismiss = AO3TagSearch(field: field, value: value, isFreshTabJump: false)
            isPresentingAccount = false
            return
        }
        beginTagSearch(field, value)
    }

    private func beginTagSearch(_ field: AO3TagSearch.Field, _ value: String) {
        let isFreshTabJump = selection != .search
        pendingTagSearch = AO3TagSearch(field: field, value: value, isFreshTabJump: isFreshTabJump)
        selection = .search
    }

    /// Leaves the focused Search mode, returning to the last non-Search tab.
    func exitSearch() {
        selection = lastNonSearchTab
    }

    /// Toggles a panel open/closed (opening it closes any other).
    func toggle(_ targetPanel: Panel) {
        panel = (panel == targetPanel) ? .none : targetPanel
    }

    /// A Bool binding for `.inspector(isPresented:)` that's true while `targetPanel` is open.
    func isShowing(_ targetPanel: Panel) -> Binding<Bool> {
        Binding(
            get: { self.panel == targetPanel },
            set: { self.panel = $0 ? targetPanel : .none }
        )
    }

    /// The landing sheet and the reader it covers share `panel`. Only the reader
    /// inside the sheet may present or clear it.
    static func readerOwnsSharedPanel(landingCoversReader: Bool) -> Bool {
        !landingCoversReader
    }

    static func readerClearsSharedPanel(_ panel: Panel, ownsPanel: Bool) -> Bool {
        ownsPanel && (
            panel == .readerChapters || panel == .readerDisplay || panel == .readerFind
        )
    }

    func readerPanelBinding(includesFind: Bool, suppressed: Bool) -> Binding<Bool> {
        let ownsPanel = Self.readerOwnsSharedPanel(landingCoversReader: suppressed)
        return Binding(
            get: {
                ownsPanel && (
                    self.panel == .readerChapters || self.panel == .readerDisplay
                        || (includesFind && self.panel == .readerFind)
                )
            },
            set: { if !$0, ownsPanel { self.panel = .none } }
        )
    }
}

private struct ReaderPanelSuppressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True on readers underneath the link-landing sheet. They must not present
    /// or clear `AppRouter.panel`; the reader inside the sheet owns it.
    var readerPanelSuppressed: Bool {
        get { self[ReaderPanelSuppressedKey.self] }
        set { self[ReaderPanelSuppressedKey.self] = newValue }
    }
}
