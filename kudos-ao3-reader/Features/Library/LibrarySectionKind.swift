import Foundation

/// The local (library-backed) sections of the Library dashboard, mirroring the Home
/// dashboard's `HomeSectionKind`. Order matches the layout spec: Reading Now, Saved
/// for Later, Finished, Collections, Downloaded, History, Favorites.
/// `works(from:visible:)` is the single source of each section's filter + ordering,
/// so the carousel and the full "See all" list never drift. Saved for Later is
/// local; AO3 Marked for Later is a separate Account destination. Collections
/// use their own destination rather than this work-list enum.
enum LibrarySectionKind: String, Identifiable, Hashable, CaseIterable {
    case readingNow
    case savedForLater
    case finished
    case collections
    case downloaded
    case history
    case favorites

    var id: String {
        rawValue
    }

    /// Collections has no backing model yet — it always shows its placeholder state.
    var isPlaceholder: Bool {
        self == .collections
    }

    var title: String {
        switch self {
        case .readingNow: "Reading Now"
        case .savedForLater: "Want to Read"
        case .finished: "Finished"
        case .collections: "Collections"
        case .downloaded: "Downloaded"
        case .history: "Reading History"
        case .favorites: "Favorites"
        }
    }

    /// The label over the rows themselves, which names the state they are in
    /// rather than the shelf — 1ad heads Reading Now's list "IN PROGRESS", as
    /// `HomeSectionKind.groupTitle` already does. The other sections have no
    /// board of their own for this and keep their title.
    var groupTitle: String {
        switch self {
        case .readingNow: "In progress"
        default: title
        }
    }

    /// How the section is ordered, in the reader's own words — the tally under the
    /// hero ends with it (spec 1ad: "4 works · most recently read first"). Each
    /// phrase describes the `sorted` call for the same case in
    /// `works(from:visible:)`; change one and the other goes with it. Empty for
    /// Collections, which lists no works here.
    var orderDescription: String {
        switch self {
        // Finished sorts by `lastReadDate`, the same key as a reread, so the
        // phrase stays "read" — the Finished board's "finished first" is not this sort.
        case .readingNow, .history, .finished: "most recently read first"
        case .savedForLater: "most recently read or added first"
        case .downloaded, .favorites: "newest first"
        case .collections: ""
        }
    }

    /// Per-section empty-state copy.
    var emptyMessage: String {
        switch self {
        case .readingNow:
            "You aren't reading anything yet. Open a work from your Library or find one in Browse."
        case .savedForLater:
            "You haven't added any works to Want to Read. Add a work to Want to Read to see it here."
        case .finished:
            "Works you mark as finished will appear here."
        case .collections:
            "You have no collections yet. Create one from your Library to group works together."
        case .downloaded:
            "Download a work to read it without an internet connection."
        case .history:
            "Works you open appear here with your reading time, reread count, and any new chapters."
        case .favorites:
            "To add a favorite, swipe a work in your Library or tap the star on its page."
        }
    }

    /// The empty shelf page's heading, which says the state, and the line under it.
    var emptyTitle: String {
        switch self {
        case .readingNow: "Nothing in progress"
        case .savedForLater: "Nothing in Want to Read"
        case .finished: "Nothing finished yet"
        case .collections: "No collections yet"
        case .downloaded: "Nothing downloaded"
        case .history: "Nothing read yet"
        case .favorites: "No favorites yet"
        }
    }

    var emptyLine: String {
        switch self {
        case .readingNow: "Works you're partway through appear here."
        case .savedForLater: "Add a work to Want to Read to see it here."
        case .finished: "Works you mark as finished appear here."
        case .collections: "Group works together in a collection."
        case .downloaded: "Download a work to read it without an internet connection."
        case .history: "Works you open appear here with your reading time and any new chapters."
        case .favorites: "Swipe a work in your Library, or tap the star on its page."
        }
    }

    /// Whether finding a work on AO3 is the way to fill the shelf.
    var offersBrowse: Bool {
        switch self {
        case .readingNow, .savedForLater, .downloaded, .history: true
        case .finished, .collections, .favorites: false
        }
    }

    var emptyIcon: String {
        switch self {
        case .readingNow: "book"
        case .savedForLater: WorkActionLabels.savedForLaterEmptySymbol
        case .finished: "checkmark.circle"
        case .collections: "square.stack"
        case .downloaded: "arrow.down.circle"
        case .history: "clock.arrow.circlepath"
        case .favorites: "star"
        }
    }

    /// What T-466 draws for this section. History keeps its own timeline.
    /// Collections is not a work list. The other shelves are ledger lists.
    var surface: WorkSurface {
        switch self {
        case .history: .readingHistory
        case .collections: .library
        case .readingNow, .savedForLater, .finished, .downloaded, .favorites: .shelf
        }
    }

    /// The local works for this kind — filtered + ordered, uncapped. `visible` is the
    /// privacy predicate (callers pass `passesPrivacy`); callers also apply
    /// `LibraryFilters` and cap the result for the carousel.
    func works(from works: [SavedWork], visible: (SavedWork) -> Bool) -> [SavedWork] {
        switch self {
        case .readingNow:
            // In-progress (started, not finished, file present) — most recently read first.
            works
                .filter { $0.readingState == .inProgress && !$0.isQueueOnlyWork && visible($0) }
                .sorted { recency($0) > recency($1) }
        case .savedForLater:
            // Native Saved for Later queue members plus legacy "saved" works that
            // predate queues. Queue-only works intentionally live here, not in the
            // normal downloaded/finished shelves.
            works
                .filter { $0.isOnSavedForLaterShelf && visible($0) }
                .sorted { recency($0) > recency($1) }
        case .finished:
            works
                .filter { $0.readingState == .finished && !$0.isQueueOnlyWork && visible($0) }
                .sorted { ($0.lastReadDate ?? .distantPast) > ($1.lastReadDate ?? .distantPast) }
        case .collections:
            []
        case .downloaded:
            // What the reader chose to keep — a copy fetched only to read is not a
            // download (owner, 2026-10-01). Newest first.
            works
                .filter { $0.isDownloaded && !$0.isQueueOnlyWork && visible($0) }
                .sorted { $0.dateAdded > $1.dateAdded }
        case .history:
            // Works you have actually read — artboard 1ah's "the local one, not
            // AO3's". This was `!hasEPUB` (downloads freed after finishing), which
            // was the only reading record the app had before the local reading log
            // landed. That partition cannot hold 1ah's own content: hours spent,
            // reread count and changed-since are all zero for a work freed without
            // ever being opened, and 1ai's Abandoned section — mid-way and untouched
            // — could never populate at all, because being mid-way needs the EPUB
            // that `!hasEPUB` excludes.
            //
            // Reading evidence rather than file state, so a freed work you did read
            // stays and a queue-only work you never opened never arrives; the
            // `!isQueuedForLater` guard that kept those out is no longer what does
            // the work. Ordered most-recently-read, which is the order
            // `LibraryHistoryGrouping` buckets assume. A work the reader removed
            // from History (1ah, `hiddenFromHistoryAt`) stays out until they read
            // it again.
            works
                .filter {
                    ($0.hasStartedReading || $0.isFinished) && $0.hiddenFromHistoryAt == nil && visible($0)
                }
                .sorted { recency($0) > recency($1) }
        case .favorites:
            works
                .filter { $0.isFavorite && visible($0) }
                .sorted { $0.dateAdded > $1.dateAdded }
        }
    }

    private func recency(_ work: SavedWork) -> Date {
        work.lastReadDate ?? work.dateAdded
    }
}

/// A Library section opened from somewhere that is not Library.
///
/// The plain `LibrarySectionKind` destination stays for Library's own chevrons,
/// which are already in the right tab and need no anchor of their own; this
/// carries the origin for deep-links, per 1c's shared-destination rule.
nonisolated struct LibrarySectionRoute: Hashable, Sendable {
    let kind: LibrarySectionKind
    let originKicker: String
    /// Home's weekly line opens Reading History on Week, whatever scope is saved.
    var opensOnWeek = false
}

/// Board copy for Favourites cover card footers (`Library` board):
/// single finish prints "Read Aug 2"; rereads print "Read ×2 · Oct 24".
enum LibraryFavouriteCardCopy {
    static func footer(
        finishCount: Int,
        lastFinishedAt: Date?,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String? {
        guard finishCount > 0, let lastFinishedAt else { return nil }
        let date = Date.FormatStyle(locale: locale, timeZone: timeZone)
            .month(.abbreviated)
            .day()
            .format(lastFinishedAt)
        if finishCount == 1 {
            return "Read \(date)"
        }
        return "Read ×\(finishCount) · \(date)"
    }
}

/// Board copy for Library shelf page subtitles (`Shelf-List`, `Shelf-Grid`, `Library-Select`).
enum LibraryShelfHeaderCopy {
    static func tallyLine(
        visibleCount: Int,
        totalCount: Int,
        orderDescription: String,
        arrangement: WorkListArrangement,
        hasActiveFilters: Bool,
        isSelecting: Bool,
        selectedCount: Int
    ) -> String {
        if isSelecting {
            let tally = "\(selectedCount) of \(visibleCount) selected"
            guard !hasActiveFilters, !orderDescription.isEmpty else { return tally }
            return "\(tally) · \(orderDescription)"
        }
        if hasActiveFilters, visibleCount == 0, totalCount > 0 {
            let noun = totalCount == 1 ? "work" : "works"
            return "\(totalCount) \(noun) · none match the current filters"
        }
        let noun = visibleCount == 1 ? "work" : "works"
        let tally = "\(visibleCount) \(noun)"
        if arrangement == .grid {
            return "\(tally) · Grid"
        }
        guard !hasActiveFilters, !orderDescription.isEmpty else { return tally }
        return "\(tally) · \(orderDescription)"
    }
}
