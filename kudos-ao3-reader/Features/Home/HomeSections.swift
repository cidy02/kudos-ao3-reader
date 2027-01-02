import Foundation

/// The local (library-backed) sections of the Home dashboard. `title` drives both
/// the Home header and the pushed "See all" page; `works(from:visible:)` is the
/// single source of each section's filter + ordering, so the preview and full
/// list never drift. The network-backed Subscriptions section lives in `HomeView`.
enum HomeSectionKind: String, Identifiable, Hashable, CaseIterable {
    case readingNow
    case recentlyUpdated

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .readingNow: "Reading Now"
        case .recentlyUpdated: "New Chapters"
        }
    }

    /// How the section is ordered, in the reader's own words — printed under the
    /// hero on the pushed page (spec 1ad: "4 works · most recently read first").
    /// It sits beside `works(from:visible:)` deliberately: the sentence and the
    /// `sorted` call it describes are two halves of one fact, and separating them
    /// is how a page ends up claiming an order it does not have.
    var orderDescription: String {
        switch self {
        case .readingNow: "most recently read first"
        case .recentlyUpdated: "newest check first"
        }
    }

    /// Per-section empty-state copy (from the layout spec).
    var emptyMessage: String {
        switch self {
        case .readingNow:
            "You aren't reading anything yet. Open a work from your Library or find one in Browse."
        case .recentlyUpdated:
            // Built from works saved in the library (`WorkUpdateChecker`), not from
            // AO3 subscriptions, so the copy must not name them. Android's wording,
            // per docs/iOS_Issues_Found_While_Porting.md §1.
            "None of the works in your Library has a new chapter yet."
        }
    }

    /// The label over the rows themselves, which is the *state* they are in
    /// rather than the section's name — 1ad heads its list "IN PROGRESS" and 1ae
    /// heads its grid "NEW CHAPTERS", where the page title above already says
    /// Reading Now / New Chapters. Repeating the title inside the page said
    /// the same thing twice and named the shelf instead of the condition.
    var groupTitle: String {
        switch self {
        case .readingNow: "In progress"
        case .recentlyUpdated: "New Chapters"
        }
    }

    var emptyIcon: String {
        switch self {
        case .readingNow: "book"
        case .recentlyUpdated: "sparkles"
        }
    }

    /// The works for this section — filtered + ordered, uncapped. `visible` is the
    /// privacy predicate (callers pass `passesPrivacy`); Home caps the preview.
    func works(from works: [SavedWork], visible: (SavedWork) -> Bool) -> [SavedWork] {
        switch self {
        case .readingNow:
            // In-progress (started, not finished, file present) — most recently read first.
            works
                .filter { $0.isInProgress && !$0.isQueueOnlyWork && visible($0) }
                .sorted { recency($0) > recency($1) }
        case .recentlyUpdated:
            // Works AO3 has added chapters to since the user last saw them.
            works
                .filter { $0.hasUpdate && !$0.isQueueOnlyWork && visible($0) }
                .sorted { ($0.lastUpdateCheck ?? .distantPast) > ($1.lastUpdateCheck ?? .distantPast) }
        }
    }

    private func recency(_ work: SavedWork) -> Date {
        work.lastReadDate ?? work.dateAdded
    }
}

/// Counts for Home's "Reading Now" shelf below the Resume hero card (`T-551`).
/// `readingNow[0]` is rendered above the header as the Resume hero, so only the
/// remaining works (`max(0, total - 1)`) belong under "Reading Now", with at
/// most `carouselLimit` (3) cards shown before "+N more".
enum HomeReadingNowCount {
    static let carouselLimit = 3

    static func shelfCounts(total: Int) -> (sectionCount: Int, visibleCount: Int) {
        let underHeader = max(0, total - 1)
        return (sectionCount: underHeader, visibleCount: min(underHeader, carouselLimit))
    }

    /// The split dashboard names the whole Reading Now section, including Resume.
    /// Blurred cards remain on the shelf, so only Hide-mode works are left out.
    static func duoHeaderCount(
        _ works: [SavedWork],
        gate: PrivacyGate,
        hideMature: Bool,
        mode: MaturePrivacyMode
    ) -> Int {
        works.count { !gate.isHidden($0, enabled: hideMature, mode: mode) }
    }
}

/// The count beside Home's Subscriptions header. Home loads only page 1, and AO3
/// pages subscriptions `ITEMS_PER_PAGE` (25) at a time, so the number of cards is
/// the reader's total only when that page was the whole list. The page's own
/// pagination, recorded in `AO3AccountListCountsCache`, is what says so: an exact
/// count means one page. Otherwise the header shows no number, as
/// `WorkCarouselSection` asks, rather than printing 25 for a reader with 45.
enum HomeSubscriptionsCount {
    static func itemCount(shown: Int, recorded: AO3AccountListCount?) -> Int? {
        recorded?.exact == nil ? nil : shown
    }
}

/// The Subscriptions section's empty-state copy. A failed first load is not an
/// empty list: saying "not subscribed" there tells a reader with fifty
/// subscriptions that they have none.
enum HomeSubscriptionsCopy {
    static func emptyMessage(isLoggedIn: Bool, loadFailed: Bool, failure: String? = nil) -> String {
        guard isLoggedIn else {
            return "Log in to AO3 to see updates from works and series you subscribe to."
        }
        return loadFailed
            ? failure ?? "Couldn't load your subscriptions."
            : "You have no work or series subscriptions yet. When you subscribe on AO3, updates appear here."
    }

    /// The app's sentence for the cause, in Subscriptions' own words when offline.
    static func failureMessage(for error: Error) -> String {
        let nsError = error as NSError
        let code = (error as? URLError)?.code
            ?? (nsError.domain == NSURLErrorDomain ? URLError.Code(rawValue: nsError.code) : nil)
        if let code, UserFacingError.isOffline(code) {
            return "You're offline. Subscriptions update when you're back."
        }
        return UserFacingError.message(for: error)
    }
}

/// Where Home's Subscriptions heading and its link lead: the tab that holds what the
/// rows show, and Waiting when there is nothing to show yet.
enum HomeSubscriptionsDestination {
    static func route(hasUpdates: Bool, hasEntries: Bool, hasFollowedTags: Bool) -> SubscriptionsRoute {
        if hasUpdates {
            return SubscriptionsRoute(tab: .waiting)
        }
        if hasEntries {
            return SubscriptionsRoute(tab: .following)
        }
        if hasFollowedTags {
            return SubscriptionsRoute(tab: .following, kind: .tags)
        }
        return SubscriptionsRoute(tab: .waiting)
    }
}

/// Board copy and visible limits for Home (`Home-Launchpad` / `HomeSections`).
enum HomeBoardCopy {
    static let alsoReadingTitle = "Also Reading"
    static let queuesTitle = "Queues"
    static let queuesActionTitle = "Organise"
    static let duoQueuesActionTitle = "All Queues"
    static let pinnedCollectionCardLimit = 4
    static let subscriptionVisibleRowLimit = 4

    static func subscriptionsNewCountText(_ count: Int) -> String {
        "\(count) new"
    }

    static func moreUpdatesLabel(_ count: Int) -> String {
        count == 1 ? "1 more update" : "\(count) more updates"
    }

    static func moreQueuesLabel(_ count: Int) -> String {
        count == 1 ? "1 more queue" : "\(count) more queues"
    }
}
