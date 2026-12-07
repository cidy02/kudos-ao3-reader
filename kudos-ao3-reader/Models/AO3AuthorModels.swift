import Foundation

/// One native author destination. AO3 work bylines point at pseuds, while the
/// account dashboard uses the username alone; retaining both prevents a tapped
/// pseud from silently collapsing to the account's default name.
nonisolated struct AO3AuthorRoute: Hashable, Sendable, Codable, Identifiable {
    enum Content: String, Hashable, Sendable, Codable {
        case works
        case series
        case bookmarks
        /// 1u's second segment. otwarchive routes this as a `collected` action
        /// on the nested works resource — `/users/:id/works/collected` — which
        /// is why it is two path segments rather than one.
        case collectedWorks = "works/collected"
        /// 1u's third segment: `resources :gifts, only: [:index]`. AO3 mounts
        /// this only at `/users/:id/gifts`, never beneath a pseud. These are
        /// works given TO this user, not works they wrote.
        case gifts

        var pathSegments: [String] {
            rawValue.split(separator: "/").map(String.init)
        }

        /// Whether AO3 drives this index with `WorkSearchForm`, and so accepts
        /// 1v's `work_search[...]` parameters. `collected` runs them through
        /// `clean_work_search_params` exactly as `works` does. Series and
        /// bookmarks have search forms of their own, and gifts is not verified
        /// — sending a works sort to any of them would build a URL AO3 ignores
        /// while the control claimed it had sorted.
        var acceptsWorkSearch: Bool {
            self == .works || self == .collectedWorks
        }
    }

    let username: String
    let pseud: String?

    var id: String {
        [username, pseud ?? "*"].joined(separator: "|")
    }

    init?(username: String, pseud: String? = nil) {
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let pseud = pseud?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, pseud?.isEmpty != true else { return nil }
        self.username = username
        self.pseud = pseud
    }

    init?(url: URL) {
        guard Self.isAO3URL(url) else { return nil }
        let parts = url.pathComponents
            .filter { $0 != "/" }
            .map { $0.removingPercentEncoding ?? $0 }
        guard parts.count >= 2, parts[0] == "users" else { return nil }

        let username = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved = ["login", "logout", "new", "password"]
        guard !username.isEmpty, !reserved.contains(username.lowercased()) else { return nil }

        if parts.count == 2 {
            self.init(username: username)
            return
        }

        if parts[2] == "pseuds" {
            if parts.count == 3 {
                self.init(username: username)
            } else if parts.count == 4
                        || (parts.count == 5
                            && ["works", "series", "bookmarks"].contains(parts[4])) {
                self.init(username: username, pseud: parts[3])
            } else {
                return nil
            }
            return
        }

        // Only routes that are genuinely author/profile destinations should be
        // captured centrally. Account-private pages such as readings/preferences
        // keep their existing web handling.
        guard parts.count == 3,
              ["profile", "works", "series", "bookmarks"].contains(parts[2]) else {
            return nil
        }
        self.init(username: username)
    }

    init?(path: String) {
        guard let url = URL(string: path, relativeTo: Self.siteURL)?.absoluteURL else {
            return nil
        }
        self.init(url: url)
    }

    var displayName: String {
        pseud ?? username
    }

    var isOrphanAccount: Bool {
        username.caseInsensitiveCompare("orphan_account") == .orderedSame
    }

    var userURL: URL {
        Self.makeURL(segments: ["users", username])
    }

    var pseudURL: URL? {
        pseud.map { Self.makeURL(segments: ["users", username, "pseuds", $0]) }
    }

    var dashboardURL: URL {
        pseudURL ?? userURL
    }

    var profileURL: URL {
        Self.makeURL(segments: ["users", username, "profile"])
    }

    /// AO3's mute confirmation page (`/users/<mutingUsername>/muted/users/confirm_mute?muted_id=<target>`).
    /// Matches `otwarchive` `452391b` `config/routes.rb:370-379` (`confirm_mute_user_muted_users_path`)
    /// and `app/helpers/mute_helper.rb:13` (`mute_link`), where `:user_id` is the signed-in muter.
    func confirmMuteURL(by mutingUsername: String) -> URL {
        Self.makeURL(
            segments: ["users", mutingUsername, "muted", "users", "confirm_mute"],
            queryItems: [URLQueryItem(name: "muted_id", value: username)]
        )
    }

    /// 1v's sort rides here rather than only on the sheet, because AO3 sorts
    /// this index server-side: the control cannot mean anything until the URL
    /// it builds carries `work_search[...]`. Applies only where AO3 actually
    /// drives the index with `WorkSearchForm` — see `Content.acceptsWorkSearch`.
    ///
    /// `filters` is the refine half of the same sheet. `indexQueryItems` is
    /// what decides which of the two halves become parameters.
    func contentURL(
        _ content: Content,
        page: Int = 1,
        sort: AO3WorksSort? = nil,
        filters: AO3SearchFilters = AO3SearchFilters()
    ) -> URL {
        var segments = ["users", username]
        // Gifts is a user resource, not one of AO3's pseud-scoped indexes.
        if let pseud, content != .gifts {
            segments += ["pseuds", pseud]
        }
        segments += content.pathSegments
        var queryItems: [URLQueryItem] = []
        if page > 1 {
            queryItems.append(URLQueryItem(name: "page", value: String(page)))
        }
        if content.acceptsWorkSearch, let sort {
            queryItems += AO3WorksSort.indexQueryItems(sort: sort, filters: filters)
        }
        return Self.makeURL(segments: segments, queryItems: queryItems)
    }

    static func isAO3URL(_ url: URL) -> Bool {
        // Match Android `AO3BrowseUrls.isAo3Url`: https only, apex or subdomain.
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased()
        else { return false }
        return host == "archiveofourown.org" || host.hasSuffix(".archiveofourown.org")
    }

    private static let siteURL = URL(string: "https://archiveofourown.org")!

    private static func makeURL(
        segments: [String],
        queryItems: [URLQueryItem] = []
    ) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "archiveofourown.org"
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/%?#")
        components.percentEncodedPath = "/" + segments.map {
            $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0
        }.joined(separator: "/")
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url ?? siteURL
    }
}

/// Verified creator identity parsed from an AO3 author link. Plain display strings
/// are deliberately not accepted as enough information to construct a profile URL.
nonisolated struct AO3AuthorIdentity: Hashable, Sendable, Codable, Identifiable {
    enum Kind: String, Hashable, Sendable, Codable {
        case registered
        case orphaned
        case anonymous
        case deleted
    }

    let username: String?
    let pseud: String?
    let displayName: String
    let userURL: URL?
    let pseudURL: URL?
    var avatarURL: URL?
    var userID: Int?
    let kind: Kind

    var id: String {
        route?.id ?? "\(kind.rawValue)|\(displayName)"
    }

    var route: AO3AuthorRoute? {
        guard kind == .registered || kind == .orphaned, let username else { return nil }
        return AO3AuthorRoute(username: username, pseud: pseud)
    }

    var isNavigable: Bool {
        route != nil
    }

    init(
        route: AO3AuthorRoute,
        displayName: String? = nil,
        avatarURL: URL? = nil,
        userID: Int? = nil
    ) {
        username = route.username
        pseud = route.pseud
        self.displayName = displayName ?? route.displayName
        userURL = route.userURL
        pseudURL = route.pseudURL
        self.avatarURL = avatarURL
        self.userID = userID
        kind = route.isOrphanAccount ? .orphaned : .registered
    }

    init?(displayName: String, href: String) {
        guard let route = AO3AuthorRoute(path: href) else { return nil }
        self.init(route: route, displayName: displayName)
    }

    static func nonNavigable(_ displayName: String, kind: Kind) -> Self {
        Self(
            username: nil,
            pseud: nil,
            displayName: displayName,
            userURL: nil,
            pseudURL: nil,
            avatarURL: nil,
            userID: nil,
            kind: kind
        )
    }

    private init(
        username: String?, pseud: String?, displayName: String,
        userURL: URL?, pseudURL: URL?, avatarURL: URL?, userID: Int?, kind: Kind
    ) {
        self.username = username
        self.pseud = pseud
        self.displayName = displayName
        self.userURL = userURL
        self.pseudURL = pseudURL
        self.avatarURL = avatarURL
        self.userID = userID
        self.kind = kind
    }
}

nonisolated enum AO3AuthorIdentityCodec {
    static func encode(_ identities: [AO3AuthorIdentity]) -> String {
        guard !identities.isEmpty,
              let data = try? JSONEncoder().encode(identities)
        else { return "" }
        return String(bytes: data, encoding: .utf8) ?? ""
    }

    static func decode(_ value: String) -> [AO3AuthorIdentity] {
        guard let data = value.data(using: .utf8), !data.isEmpty else { return [] }
        return (try? JSONDecoder().decode([AO3AuthorIdentity].self, from: data)) ?? []
    }
}

nonisolated enum AO3AuthorProfileTab: String, CaseIterable, Hashable, Identifiable {
    case works = "Works"
    case series = "Series"
    case bookmarks = "Bookmarks"
    case gifts = "Gifts"
    case about = "About"

    var id: String { rawValue }
}

/// Whether a section's "See All" should appear: only when the preview is
/// hiding something, either because AO3 has more pages or because the nav
/// count is larger than the rows on screen.
nonisolated enum AuthorProfileSeeAll {
    static let worksPreviewLimit = 3
    static let seriesPreviewLimit = 2
    static let bookmarksPreviewLimit = 2
    static let seriesPartsLimit = 4

    static func isShown(visibleCount: Int, totalCount: Int?, hasMore: Bool) -> Bool {
        if hasMore { return true }
        if let totalCount { return totalCount > visibleCount }
        return false
    }
}

nonisolated enum AuthorProfileOverviewSection: String, Hashable, Sendable {
    case about
    case popular
    case series
    case bookmarks
}

nonisolated struct AO3AuthorPseud: Identifiable, Hashable, Sendable {
    let name: String
    let route: AO3AuthorRoute
    var avatarURL: URL?

    var id: String { route.id }
}

nonisolated struct AO3AuthorFandom: Identifiable, Hashable, Sendable {
    let name: String
    let workCount: Int?
    let url: URL?

    var id: String { name }
}

nonisolated struct AO3AuthorWebAction: Identifiable, Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case block
        case mute
        case profile
        case pseuds
        case works
        case gifts
        case preferences
        case dashboard
        case other
    }

    let label: String
    let url: URL
    let kind: Kind

    var id: String { "\(kind.rawValue)|\(url.absoluteString)" }

    /// AO3 prints each list's size inside the dashboard nav link's own text —
    /// "Works (535)", "Bookmarks (22)", "All Pseuds (3)". Verified against a live
    /// user page, not the synthetic fixture, whose nav carries no counts.
    var listCount: Int? {
        guard label.hasSuffix(")"), let open = label.lastIndex(of: "(") else { return nil }
        let inner = label[label.index(after: open) ..< label.index(before: label.endIndex)]
        let digits = inner.filter(\.isNumber)
        // Reject "Works (some)" and the like: only a purely numeric group, once
        // separators are dropped, is a count.
        guard !digits.isEmpty, inner.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." || $0 == " " })
        else { return nil }
        return Int(digits)
    }
}

nonisolated struct AO3FormField: Hashable, Sendable {
    let name: String
    let value: String
}

nonisolated struct AO3AuthorSubscriptionForm: Hashable, Sendable {
    let label: String
    let actionURL: URL
    let fields: [AO3FormField]
    let csrfToken: String
    let referer: URL

    var isSubscribed: Bool {
        label.localizedCaseInsensitiveContains("unsubscribe")
            || fields.contains { $0.name == "_method" && $0.value.lowercased() == "delete" }
    }
}

/// Block / mute kind inferred from the confirm form (same role as
/// `AO3AuthorSubscriptionForm.isSubscribed` for subscribe/unsubscribe).
nonisolated enum AO3AuthorModerationKind: String, Hashable, Sendable {
    case block
    case unblock
    case mute
    case unmute

    init?(webAction: AO3AuthorWebAction.Kind, isUndo: Bool) {
        switch (webAction, isUndo) {
        case (.block, false): self = .block
        case (.block, true): self = .unblock
        case (.mute, false): self = .mute
        case (.mute, true): self = .unmute
        default: return nil
        }
    }

    var isUndo: Bool {
        switch self {
        case .unblock, .unmute: true
        case .block, .mute: false
        }
    }

    var successMessage: String {
        switch self {
        case .block: "Blocked."
        case .unblock: "Unblocked."
        case .mute: "Muted."
        case .unmute: "Unmuted."
        }
    }

    var systemImage: String {
        switch self {
        case .block: "hand.raised"
        case .unblock: "hand.raised.slash"
        case .mute: "speaker.slash"
        case .unmute: "speaker.wave.2"
        }
    }
}

/// Scraped block/mute confirm form — same shape as `AO3AuthorSubscriptionForm`
/// (action URL, hidden fields, CSRF, referer) plus alert title/message text.
nonisolated struct AO3AuthorModerationForm: Hashable, Identifiable, Sendable {
    let kind: AO3AuthorModerationKind
    let targetUsername: String
    let title: String
    /// AO3 caution notice as plain alert text (paragraphs + "• " bullets).
    let message: String
    let submitLabel: String
    let cancelLabel: String
    let actionURL: URL
    let fields: [AO3FormField]
    let csrfToken: String
    let referer: URL

    var id: String {
        "\(kind.rawValue)|\(targetUsername)|\(actionURL.absoluteString)"
    }
}

nonisolated struct AO3AuthorHeader: Hashable, Sendable {
    var identity: AO3AuthorIdentity
    var pseuds: [AO3AuthorPseud]
    var fandoms: [AO3AuthorFandom]
    var subscriptionForm: AO3AuthorSubscriptionForm?
    var actions: [AO3AuthorWebAction]
    /// The three independent groups already present on AO3's dashboard.
    /// nil means a group contained markup the parser could not read.
    var recentWorks: [AO3WorkSummary]? = []
    var recentSeries: [AO3SeriesSummary]? = []
    var recentBookmarks: [AO3AuthorBookmark]? = []

    /// Sidebar nav counts ("Works (42)") matched on the exact list path so
    /// `/works` is not confused with `/works/collected`. An uncounted header
    /// link at the same path never hides the dashboard's counted link.
    func listCount(for content: AO3AuthorRoute.Content, route: AO3AuthorRoute) -> Int? {
        let expected = route.contentURL(content).path.lowercased()
        return actions.lazy
            .filter { $0.url.path.lowercased() == expected }
            .compactMap(\.listCount)
            .first
    }

    /// Matches the dashboard nav's "Drafts (2)" link by path or label.
    func draftsListCount() -> Int? {
        actions.lazy
            .filter {
                let path = $0.url.path.lowercased()
                return path.hasSuffix("/drafts") || path.contains("drafts") ||
                    $0.label.localizedCaseInsensitiveContains("draft")
            }
            .compactMap(\.listCount)
            .first
    }
}

nonisolated struct AO3RichText: Hashable, Sendable {
    struct Block: Hashable, Identifiable, Sendable {
        enum Kind: Hashable, Sendable { case paragraph, listItem }

        let kind: Kind
        let runs: [Run]
        var id: Int
    }

    struct Run: Hashable, Sendable {
        let text: String
        let isBold: Bool
        let isItalic: Bool
        let link: URL?
    }

    var blocks: [Block] = []

    var isEmpty: Bool {
        blocks.allSatisfy { block in
            block.runs.allSatisfy {
                $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    var plainText: String {
        blocks.map { block in
            block.runs.map(\.text).joined()
        }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

nonisolated struct AO3AuthorAbout: Hashable, Sendable {
    var profileTitle: String = ""
    var bio = AO3RichText()
    var pseuds: [AO3AuthorPseud] = []
    var joinedDate: String = ""
    var userID: Int?
    var actions: [AO3AuthorWebAction] = []

    /// AO3's `I joined on:` calendar date formatted through `WorkStat.displayDate`
    /// in GMT (POSIX `yyyy-MM-dd`, no time-zone day shift), or empty when absent.
    /// Unparseable values are returned verbatim.
    func displayJoinedDate(locale: Locale = .autoupdatingCurrent) -> String {
        let trimmed = joinedDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return WorkStat.displayDate(trimmed, locale: locale)
    }
}

nonisolated struct AO3SeriesSummary: Identifiable, Hashable, Sendable {
    let id: Int
    var title: String
    var creatorNames: [String]
    var creatorIdentities: [AO3AuthorIdentity]
    var fandoms: [String]
    var summary: String
    var words: Int?
    var workCount: Int?
    /// Public bookmarks on the series, from `dd.bookmarks`. Absent when AO3
    /// printed none — a series with zero bookmarks omits the row entirely.
    var bookmarkCount: Int?
    /// `p.datetime` is the series' revised date. AO3 prints it as a date or a
    /// relative phrase; this keeps that text rather than reinterpreting it.
    var dateUpdated: String
    var isComplete: Bool?
    /// The blue lock beside the title (`series/_series_module.html.erb` when
    /// `series.restricted`). The red lock is hidden-by-admin and is not this.
    var isRestricted: Bool
    var url: URL
}

extension AO3SeriesSummary {
    var hasCreatorByline: Bool { !creatorNames.isEmpty || !creatorIdentities.isEmpty }

    func withPageHeader(_ header: AO3ParsedSeries) -> Self {
        var shown = self
        if shown.title == "Series \(id)", !header.title.isEmpty { shown.title = header.title }
        if shown.workCount == nil { shown.workCount = header.partCount }
        if shown.words == nil { shown.words = header.wordCount }
        if shown.isComplete == nil { shown.isComplete = header.isComplete }
        if !header.creatorIdentities.isEmpty {
            shown.creatorIdentities = header.creatorIdentities
            shown.creatorNames = header.creatorIdentities.map(\.displayName)
        }
        return shown
    }

    /// Whether `username` is one of this series' creators — the gate on 1br's
    /// Edit series.
    ///
    /// Matched on the registered identity's **username**, never on the displayed
    /// byline. A byline is a pseud: comparing it to the account name would miss a
    /// creator posting under a pseud, and would match a stranger whose pseud
    /// happens to equal your account name. Orphaned, anonymous and deleted
    /// identities carry no username and can never match.
    func isCreator(username: String?) -> Bool {
        guard let username = username?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !username.isEmpty
        else { return false }
        return creatorIdentities.contains {
            $0.kind == .registered && $0.username?.lowercased() == username
        }
    }

    /// Builds a navigable stub for `AO3SeriesDetailView` from a work's series
    /// title and URL (plus an optional cached series ID and snapshot figures).
    /// `AO3SeriesDetailView` fills in the creators, counts and works when opened.
    nonisolated static func navigationStub(
        title: String,
        urlString: String,
        seriesID: Int? = nil,
        words: Int? = nil,
        workCount: Int? = nil,
        isComplete: Bool? = nil
    ) -> AO3SeriesSummary? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return nil }
        let resolvedID: Int?
        if let seriesID, seriesID > 0 {
            resolvedID = seriesID
        } else {
            let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedURL.isEmpty,
               let url = URL(string: trimmedURL, relativeTo: URL(string: "https://archiveofourown.org"))?.absoluteURL,
               trimmedURL.hasPrefix("/") || url.scheme != nil,
               case let .series(id) = AO3Link(url).kind {
                resolvedID = id
            } else {
                resolvedID = nil
            }
        }
        guard let id = resolvedID,
              let canonicalURL = URL(string: "https://archiveofourown.org/series/\(id)")
        else { return nil }
        return AO3SeriesSummary(
            id: id,
            title: trimmedTitle,
            creatorNames: [],
            creatorIdentities: [],
            fandoms: [],
            summary: "",
            words: words,
            workCount: workCount,
            bookmarkCount: nil,
            dateUpdated: "",
            isComplete: isComplete,
            isRestricted: false,
            url: canonicalURL
        )
    }
}

nonisolated struct AO3SeriesPage: Sendable {
    var series: [AO3SeriesSummary]
    var currentPage: Int
    var totalPages: Int
}

nonisolated struct AO3AuthorBookmark: Identifiable, Hashable, Sendable {
    let id: Int
    var work: AO3WorkSummary
    var notes: AO3RichText
    var tags: [String]
    var collections: [String]
    var isRecommendation: Bool
    var isPrivate: Bool
    var date: String
}

nonisolated struct AO3AuthorBookmarksPage: Sendable {
    var bookmarks: [AO3AuthorBookmark]
    var currentPage: Int
    var totalPages: Int
}
