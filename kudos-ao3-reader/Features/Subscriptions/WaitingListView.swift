import SwiftData
import SwiftUI

/// Header facts for Waiting when the scan, not mail, is the source.
struct WaitingScanStatus: Equatable {
    /// The first look at every follow, still under way (board Subs-Cold): the
    /// header counts follows and how many are checked, not what is waiting.
    struct ColdStart: Equatable {
        var account: String?
        var follows: Int
        var checked: Int
    }

    var checkedLabel: String?
    var followsLine: String
    var checkTitle: String
    var note: String?
    var coldStart: ColdStart?
}

/// The Subscriptions "Waiting" list (boards Subs-Main, Subs-MainMail): a summary,
/// the mix of what is waiting, then the rows — under "Ready to read" when the scan is
/// the source (it has no times), by day when mail or followed tags are. Renders what
/// it is handed; the caller owns fetching.
///
/// A `.workOnly` update is a quieter row, not a lesser one: it says the work
/// updated and nothing more. Every chapter claim goes through
/// `canDeepLinkToChapter`, so a value the parser could not establish never
/// reaches the screen.
struct WaitingListView: View {
    let updates: [SubscriptionUpdate]
    /// Scanning has no event times, so its rows show the chapter the reader is in
    /// over the chapters posted instead of a clock.
    var showsPosition = false
    /// A parent with more specific source state can supply its own honest empty view.
    var showsEmptyState = true
    var mailSince: Date?
    var unverifiedCount: UInt64 = 0
    var refreshError: String?
    /// Present only when Waiting is showing the on-device scan. Mail leaves it nil.
    var scanStatus: WaitingScanStatus?
    /// First-look baselines while a scan is still partial. Not new-chapter rows.
    var baselines: [SubscriptionScanSnapshot] = []
    var alphabeticalNote: String?
    var onCheck: (() -> Void)?

    @Environment(PrivacyGate.self) private var privacyGate
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure
    @Query(filter: #Predicate<SavedWork> { !$0.isPendingDeletion }) private var libraryWorks: [SavedWork]

    private struct Day: Identifiable {
        let start: Date
        let updates: [SubscriptionUpdate]
        var id: Date { start }
    }

    /// The saved copy speaks for a row only when AO3 pinned the work: an author or
    /// series notification names a work from its body, which anyone can write.
    static func libraryID(_ update: SubscriptionUpdate) -> Int? {
        update.pinsTheWork ? Int(exactly: update.workID) : nil
    }

    /// A saved copy's rating when it is adult; nil otherwise (a General copy must not
    /// clear a row that carries no rating of its own).
    static func adultRating(_ facts: SubscriptionLibraryFacts?) -> String? {
        guard let facts else { return nil }
        if let adult = facts.adultRating { return adult }
        return !facts.rating.isEmpty && MatureContentRating.isAdult(facts.rating) ? facts.rating : nil
    }

    private static func baselinePrivacyRating(
        _ snapshot: SubscriptionScanSnapshot,
        library: SubscriptionLibraryFacts?,
        adultRatingsByWork: [UInt64: String]
    ) -> String? {
        if let workID = UInt64(exactly: snapshot.workID), workID > 0, let adult = adultRatingsByWork[workID] {
            return adult
        }
        return adultRating(library)
    }

    /// Hide omits a first-look row whose saved copy or any peer update is known to be adult.
    private func shownBaselines(
        _ library: [Int: SubscriptionLibraryFacts],
        adultRatingsByWork: [UInt64: String]
    ) -> [SubscriptionScanSnapshot] {
        baselines.filter {
            let rating = Self.baselinePrivacyRating(
                $0, library: library[$0.workID], adultRatingsByWork: adultRatingsByWork
            )
            return !privacyGate.isHidden(remoteID: $0.workID, rating: rating, enabled: hideMature, mode: matureMode)
        }
    }

    /// Filters `updates` for Hide mode using each row's rating, any non-tag sibling update's
    /// adult rating for the same work, and the saved copy's rating. Returns the sorted rows
    /// alongside the work-level adult map so `WaitingRow` applies the same rule in Blur mode.
    static func visibleUpdates(
        from updates: [SubscriptionUpdate],
        library: [Int: SubscriptionLibraryFacts],
        gate: PrivacyGate,
        enabled: Bool,
        mode: MaturePrivacyMode
    ) -> (updates: [SubscriptionUpdate], adultRatingsByWork: [UInt64: String]) {
        let adultRatings = WaitingRow.adultRatingsByWork(in: updates)
        let shown = updates.filter { update in
            let rating = WaitingRow.privacyRating(
                update,
                library: libraryID(update).flatMap { library[$0] },
                adultRatingsByWork: adultRatings
            )
            return !gate.isHidden(
                remoteID: Int(clamping: update.workID),
                rating: rating,
                enabled: enabled,
                mode: mode
            )
        }
        .sorted { $0.at > $1.at }
        return (shown, adultRatings)
    }

    private func days(_ shown: [SubscriptionUpdate]) -> [Day] {
        let calendar = Calendar.current
        return Dictionary(grouping: shown) { calendar.startOfDay(for: $0.at) }
            .map { Day(start: $0.key, updates: $0.value) }
            .sorted { $0.start > $1.start }
    }

    private static func dayTitle(_ start: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(start) { return "Today" }
        if calendar.isDateInYesterday(start) { return "Yesterday" }
        return WorkStat.displayDate(start)
    }

    var body: some View {
        let library = SubscriptionLibraryFacts.index(
            libraryWorks,
            ids: Set(updates.compactMap(Self.libraryID) + baselines.map(\.workID))
        )
        let visible = Self.visibleUpdates(
            from: updates, library: library, gate: privacyGate, enabled: hideMature, mode: matureMode
        )
        let shown = visible.updates
        let adultRatings = visible.adultRatingsByWork
        let mix = SubscriptionMix.counts(shown)
        // The scan's rows have no times; a followed tag's do, so they keep their days.
        let checked = scanStatus == nil ? [] : shown.filter { SubscriptionKind($0.source) != .tag }
        let dated = scanStatus == nil ? shown : shown.filter { SubscriptionKind($0.source) == .tag }
        List {
            // Group so the clear row ground reaches every section's rows — it doesn't
            // propagate from the List container, only from a Group/Section/ForEach.
            Group {
                if mailSince != nil || scanStatus != nil {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            summary(
                                waiting: shown.count,
                                tagCount: shown.filter { SubscriptionKind($0.source) == .tag }.count
                            )
                            if !mix.isEmpty, scanStatus?.coldStart == nil {
                                SubscriptionMixBar(counts: mix)
                            }
                        }
                        .padding(.vertical, 4)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowSeparator(.hidden)
                    }
                }
                if !checked.isEmpty {
                    Section {
                        SubscriptionSectionHeader(title: "Ready to read", count: checked.count)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                        rows(checked, library: library, adultRatingsByWork: adultRatings)
                    }
                }
                ForEach(days(dated)) { day in
                        Section {
                            SubscriptionSectionHeader(title: Self.dayTitle(day.start), count: day.updates.count)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .listRowSeparator(.hidden)
                            rows(day.updates, library: library, adultRatingsByWork: adultRatings)
                        }
                }
                if !baselines.isEmpty {
                    Section {
                        SubscriptionSectionHeader(title: "Following", count: baselines.count)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowSeparator(.hidden)
                        if let alphabeticalNote {
                            Text(alphabeticalNote)
                                .font(.footnote)
                                .foregroundStyle(.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
                                .listRowSeparator(.hidden)
                        }
                        ForEach(shownBaselines(library, adultRatingsByWork: adultRatings)) { snapshot in
                            WaitingBaselineRow(snapshot: snapshot, library: library[snapshot.workID])
                                // A scan snapshot carries no rating; a saved copy or peer update's adult one counts.
                                .concealedForPrivacy(privacyGate.isBlurred(
                                    remoteID: snapshot.workID,
                                    rating: Self.baselinePrivacyRating(
                                        snapshot, library: library[snapshot.workID], adultRatingsByWork: adultRatings
                                    ),
                                    enabled: hideMature, mode: matureMode
                                )) {
                                    privacyGate.reveal(remoteID: snapshot.workID)
                                }
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                                .listRowSeparator(.hidden)
                        }
                    }
                }
            }
            .listRowBackground(Color.clear)
        }
        .cardList()
        .overlay {
            if showsEmptyState, updates.isEmpty {
                ContentUnavailableView("Nothing waiting", systemImage: "tray")
            }
        }
    }

    @ViewBuilder
    private func summary(waiting: Int, tagCount: Int) -> some View {
        let mailCount = waiting - tagCount
        if let scanStatus, let cold = scanStatus.coldStart {
            VStack(alignment: .leading, spacing: 12) {
                SubscriptionsSummaryHeader(
                    caption: cold.account.map { "Signed in as \($0)" },
                    headline: cold.follows == 1 ? "1 follow" : "\(cold.follows.formatted()) follows",
                    detail: "\(cold.checked.formatted()) checked · \(max(cold.follows - cold.checked, 0).formatted()) to go",
                    actionTitle: scanStatus.checkTitle,
                    action: onCheck,
                    notes: [scanStatus.note].compactMap { $0 }
                )
                SubscriptionCheckBar(checked: cold.checked, total: cold.follows)
            }
        } else if let scanStatus {
            SubscriptionsSummaryHeader(
                caption: scanStatus.checkedLabel,
                headline: "\(waiting.formatted()) waiting",
                detail: scanStatus.followsLine,
                actionTitle: scanStatus.checkTitle,
                action: onCheck,
                notes: [scanStatus.note].compactMap { $0 }
            )
        } else if let mailSince {
            SubscriptionsSummaryHeader(
                caption: "\(mailCount.formatted()) from your mail since "
                    + mailSince.formatted(.dateTime.month(.abbreviated).year()) + " · no requests to AO3",
                headline: "\(waiting.formatted()) waiting",
                detail: tagCount > 0 ? "\(tagCount.formatted()) from followed tags" : nil,
                notes: [
                    unverifiedCount > 0 ? "\(unverifiedCount.formatted()) updates couldn't be verified" : nil,
                    refreshError
                ].compactMap { $0 }
            )
        }
    }

    private func rows(
        _ updates: [SubscriptionUpdate],
        library: [Int: SubscriptionLibraryFacts],
        adultRatingsByWork: [UInt64: String]
    ) -> some View {
        ForEach(Array(updates.enumerated()), id: \.element.id) { index, update in
            WaitingRow(
                update: update,
                position: index + 1,
                showsPosition: showsPosition,
                library: Self.libraryID(update).flatMap { library[$0] },
                adultRatingsByWork: adultRatingsByWork
            )
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
        }
    }
}

/// A follow the scan has looked at once (board Subs-Cold): where the reader is
/// in it, and AO3's updated date. Not a claim that anything is new.
private struct WaitingBaselineRow: View {
    let snapshot: SubscriptionScanSnapshot
    let library: SubscriptionLibraryFacts?

    @Environment(ThemeManager.self) private var theme
    @Environment(\.accentInk) private var accentInk
    @Environment(\.dynamicTypeSize) private var typeSize

    private var gutter: String {
        if let library { return library.gutter(posted: snapshot.chaptersPosted) }
        return snapshot.chaptersPosted.map { "—/\($0)" } ?? "—"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if !typeSize.isAccessibilitySize {
                SubscriptionGutterText(
                    text: gutter,
                    spoken: SubscriptionLibraryFacts.spokenChapters(library: library, posted: snapshot.chaptersPosted)
                )
            }
            VStack(alignment: .leading, spacing: 3) {
                // Wraps in full: this row has no detail to open.
                Text(snapshot.title.isEmpty ? "Work #\(snapshot.workID)" : snapshot.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if !snapshot.author.isEmpty {
                    Text(snapshot.author)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                }
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.leading, 24)
            .background(alignment: .leading) {
                SubscriptionProgressRail(
                    progress: library?.railProgress ?? 0,
                    colour: SubscriptionKind.work.ink(accentInk: accentInk, on: theme.appTheme.contentBackdrop)
                )
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if typeSize.isAccessibilitySize {
            parts.append(SubscriptionLibraryFacts.spokenChapters(library: library, posted: snapshot.chaptersPosted))
        }
        if !snapshot.updatedText.isEmpty {
            parts.append("Updated \(WorkStat.displayDate(snapshot.updatedText))")
        }
        parts.append("checked " + snapshot.checkedAt.formatted(.relative(presentation: .named)))
        return parts.joined(separator: " · ")
    }
}

/// Clock text for the 40pt gutter. `time` is the hour and minute in the
/// locale's own separator and hour cycle; `marker` is the day period only
/// when that cycle prints one. Field boundaries come from the formatter, so
/// a leading marker ("오후 3:00") and a trailing one ("3:00 PM") split the
/// same way, and the no-break space between them stays out of both tokens.
struct WaitingGutterClock: Equatable {
    var time: String
    var marker: String?

    static func parts(
        for date: Date,
        locale: Locale = .autoupdatingCurrent,
        calendar: Calendar = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> WaitingGutterClock {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
            .hour()
            .minute()
        let attributed = date.formatted(style.attributedStyle)
        var time = ""
        var marker = ""
        for run in attributed.runs {
            let piece = String(attributed[run.range].characters)
            if run.dateField == .amPM {
                marker += piece
            } else {
                time += piece
            }
        }
        let trimmedMarker = marker.trimmingCharacters(in: .whitespaces)
        return WaitingGutterClock(
            time: time.trimmingCharacters(in: .whitespaces),
            marker: trimmedMarker.isEmpty ? nil : trimmedMarker
        )
    }
}

/// One update (boards Subs-Main, Subs-MainMail): a time or the reader's chapter in
/// the gutter, a line filled as far as they have read, "Kind · source", the title,
/// the four symbols (the saved copy's, else the update's own), what changed, and the marker at the edge.
/// Also Home's Subscriptions rows (T-506), so it gates itself for privacy; the list
/// that holds it omits what Hide mode hides.
struct WaitingRow: View {
    enum Destination: Equatable {
        case work(AO3WorkSummary)
        case series(AO3SeriesSummary)
        case author(AO3AuthorRoute)
        case tag(TagDestination)
    }

    struct TagDestination: Hashable {
        let request: AO3TagWorksRequest
        let id: Int
    }

    let update: SubscriptionUpdate
    let position: Int
    let showsPosition: Bool
    /// The reader's own copy of this work, when there is one.
    var library: SubscriptionLibraryFacts?
    var opensSubscriptionsForUnroutableUpdates = false
    /// Strictest known-adult rating per work across the surrounding update list.
    var adultRatingsByWork: [UInt64: String] = [:]
    /// Home merges a work's new chapters into one row (`SubscriptionUpdateGroup`); this
    /// names them in place of `update`'s single chapter. Nil on Waiting.
    var groupSummary: SubscriptionUpdateGroup.Summary?

    @Environment(PrivacyGate.self) private var privacyGate
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accentInk) private var accentInk
    @AppStorage("hideMatureContent") private var hideMature = true
    @AppStorage("matureContentMode") private var matureMode: MaturePrivacyMode = .obscure

    private var isConfirmed: Bool { update.certainty == .confirmed }

    /// Strictest known-adult rating per work across a list of updates, so an adult rating
    /// on any non-tag update covers every row of that work. Tag rows stand for a batch and
    /// never contribute; nil/blank ratings remain undetermined and are not recorded here.
    static func adultRatingsByWork(in updates: [SubscriptionUpdate]) -> [UInt64: String] {
        var ratings: [UInt64: String] = [:]
        for update in updates {
            if case .tag = update.source { continue }
            guard update.workID > 0,
                  let rating = update.rating,
                  !PrivacyGate.isBlankRating(rating),
                  MatureContentRating.isAdult(rating)
            else { continue }
            if let existing = ratings[update.workID],
               adultSeverity(existing) >= adultSeverity(rating) {
                continue
            }
            ratings[update.workID] = rating
        }
        return ratings
    }

    private static func adultSeverity(_ rating: String) -> Int {
        switch rating.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() {
        case "explicit": 3
        case "mature": 2
        default: 1
        }
    }

    /// The rating privacy judges a row by: an adult rating from any update of the same
    /// work, this row itself, or the saved copy covers the row.
    static func privacyRating(
        _ update: SubscriptionUpdate,
        library: SubscriptionLibraryFacts?,
        adultRatingsByWork: [UInt64: String] = [:]
    ) -> String? {
        // An adult rating from this row, a sibling update of the same work, or the saved
        // copy covers the row: a rating can rise after an earlier mail was sent or after
        // the copy was saved. Only this row's own rating can clear it: a copy's or sibling's
        // General must not uncover an unrated row (rows from before T-650, contested
        // prefaces, and pages with no rating carry none), so without one the row stays
        // undetermined (blurred).
        // Typed: with `first(where: isAdult)` (which takes an optional) the compiler keeps
        // the nils, and `isAdult(nil)` is true.
        let peerAdult = update.workID > 0 ? adultRatingsByWork[update.workID] : nil
        let ratings: [String] = [
            peerAdult, update.rating, WaitingListView.adultRating(library), library?.rating
        ].compactMap { $0 }
        let adult = ratings.first { !PrivacyGate.isBlankRating($0) && MatureContentRating.isAdult($0) }
        return adult ?? update.rating
    }

    static func destination(
        for update: SubscriptionUpdate,
        library: SubscriptionLibraryFacts?,
        adultRatingsByWork: [UInt64: String] = [:],
        gate: PrivacyGate,
        enabled: Bool,
        mode: MaturePrivacyMode
    ) -> Destination? {
        let remoteID = Int(clamping: update.workID)
        let rating = privacyRating(update, library: library, adultRatingsByWork: adultRatingsByWork)
        guard !gate.isBlurred(remoteID: remoteID, rating: rating, enabled: enabled, mode: mode),
              !gate.isHidden(remoteID: remoteID, rating: rating, enabled: enabled, mode: mode)
        else { return nil }

        // Series and author mail pins the subscription source. The work id
        // claimed in the body is only safe to open for a work subscription.
        switch update.source {
        case .work:
            guard let id = Int(exactly: update.workID), id > 0 else { return nil }
            var work = AO3WorkSummary.subscription(
                id: id,
                title: update.workTitle.isEmpty ? "Work #\(id)" : update.workTitle,
                authors: update.author.isEmpty ? [] : [update.author]
            )
            work.rating = rating ?? ""
            return .work(work)
        case .series:
            guard let id = update.source.seriesID, id > 0,
                  let series = AO3SeriesSummary.navigationStub(title: "Series \(id)", urlString: "", seriesID: id)
            else { return nil }
            return .series(series)
        case let .author(username):
            return AO3AuthorRoute(username: username).map(Destination.author)
        case let .tag(source):
            return update.source.tagWorksRequest.map { .tag(TagDestination(request: $0, id: source.tagID)) }
        case .unknown:
            return nil
        }
    }

    private var kind: SubscriptionKind { SubscriptionKind(update.source) }

    private var kindInk: Color { kind.ink(accentInk: accentInk, on: theme.appTheme.contentBackdrop) }

    /// The chapter number, only where a chapter can be offered at all.
    private var chapter: Int? {
        guard update.canDeepLinkToChapter, case let .newChapter(number) = update.change else { return nil }
        return number
    }

    /// AO3's posted count, when this update carried one.
    private var postedCount: Int? {
        update.chaptersPosted.map(Int.init) ?? chapter
    }

    /// Chapters for a work the scan checked (it has no times); a clock for
    /// everything that arrived at a moment.
    private var showsChapters: Bool { showsPosition && kind == .work }

    /// The headline, which must only ever state something AO3 established.
    ///
    /// A work subscription's footer IS the work's unsubscribe URL, so its title
    /// is AO3's and leads the row. An author or series subscription pins no work
    /// — the title was read from the body, where the author's own text lives — so
    /// the headline falls back to the one thing the Rails-built URL did establish,
    /// which is whose updates these are. The body's title still appears, as
    /// `claimedTitle` below, attributed rather than asserted: blanking it outright
    /// would reduce every author-subscription row to "Work #83701926", and the
    /// reader needs something to decide on.
    private var headline: String {
        if update.pinsTheWork {
            return update.workTitle.isEmpty ? "Work #\(update.workID)" : update.workTitle
        }
        switch update.source {
        case let .author(name): return "New from \(name)"
        case let .series(name): return "New in \(name)"
        case let .tag(tag):
            if tag.isBusy {
                return "\(max(tag.count, FollowedTagFeedEvaluator.maxFeedEntries))+ new works"
            }
            if tag.count > 1 {
                return "\(tag.count) new works"
            }
            return update.workTitle.isEmpty ? "1 new work" : update.workTitle
        case .work, .unknown: return "New in a work you follow"
        }
    }

    /// The body's own title on an unpinned row — shown in quotes, as the email's
    /// claim. Nil when the work is pinned (the title is the headline already) or
    /// when the preface was contested and nothing survived it.
    private var claimedTitle: String? {
        if case .tag = update.source { return nil }
        guard !update.pinsTheWork, !update.workTitle.isEmpty else { return nil }
        return update.workTitle
    }

    /// AO3 batches several creations into one email. The crate counts the ones it
    /// did not parse so this never reads as the whole message.
    private var alsoInThisEmail: String? {
        if let groupSummary {
            return WaitingRowBoardCopy.groupAlsoInNotifications(groupSummary)
        }
        guard update.extraCreations > 0 else { return nil }
        let extras = update.extraCreations
        return extras == 1
            ? "and 1 more update in the same notification"
            : "and \(extras) more updates in the same notification"
    }

    private var whatChanged: String {
        if showsChapters, isConfirmed,
           let line = WaitingRowBoardCopy.readingLine(library: library, posted: postedCount) {
            return line
        }
        if let groupSummary {
            return WaitingRowBoardCopy.groupWhatChanged(groupSummary, words: update.words)
        }
        return WaitingRowBoardCopy.whatChanged(for: update, chapter: chapter)
    }

    private var badge: String {
        // The scan read the posted count off AO3's own work page, so it may name it.
        if showsChapters, isConfirmed, let posted = update.chaptersPosted.map(Int.init) {
            return WaitingRowBoardCopy.scanBadge(posted: posted, library: library)
        }
        if let groupSummary { return WaitingRowBoardCopy.groupBadge(groupSummary) }
        return WaitingRowBoardCopy.badge(for: update, chapter: chapter)
    }

    /// The 40pt gutter cannot scale — widening it with the text would leave the
    /// content column too narrow to read on a phone — so at accessibility sizes
    /// it goes away entirely and its value moves into the metadata strip, which
    /// wraps. 54 fixed points of indent is affordable at the default size and is
    /// most of a small screen at AX5.
    @Environment(\.dynamicTypeSize) private var typeSize
    private var isAccessibilitySize: Bool { typeSize.isAccessibilitySize }

    /// Smaller than caption, and it tracks caption as the type size grows.
    @ScaledMetric(relativeTo: .caption) private var gutterMarkerSize: CGFloat = 9

    private var chaptersText: String {
        if let library { return library.gutter(posted: postedCount) }
        return postedCount.map { "—/\($0)" } ?? "—"
    }

    private var chaptersSpoken: String {
        SubscriptionLibraryFacts.spokenChapters(library: library, posted: postedCount)
    }

    @ViewBuilder private var gutter: some View {
        if showsChapters {
            SubscriptionGutterText(text: chaptersText, spoken: chaptersSpoken)
        } else {
            gutterClock
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondaryInk)
                .frame(width: 40, alignment: .trailing)
                .padding(.top, 13)
        }
    }

    /// Digits stay full size. The day-period marker, when the locale has one,
    /// sits on a second line: "3:00 AM" does not fit this column, and the
    /// formatter joins the marker with a narrow no-break space, so a wrap
    /// lands inside the marker. Each token scales instead of breaking when
    /// the type size makes even one of them wider than 40pt.
    private var gutterClock: some View {
        let clock = WaitingGutterClock.parts(for: update.at)
        return VStack(alignment: .trailing, spacing: 0) {
            Text(clock.time)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let marker = clock.marker {
                Text(marker)
                    .font(.system(size: gutterMarkerSize))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(update.at.formatted(.dateTime.hour().minute()))
    }

    private var sourceLineText: String {
        WaitingRowBoardCopy.sourceLine(for: update)
    }

    private var showsAuthorInMetadata: Bool {
        WaitingRowBoardCopy.showsAuthorInMetadata(for: update)
    }

    /// "Work · saltwindow": the kind in its colour, the rest quiet (board).
    private var kindLine: some View {
        let source = isAccessibilitySize ? AccessibilitySoftBreak.opportunities(in: sourceLineText) : sourceLineText
        let word = Text(kind.word).fontWeight(.semibold).foregroundStyle(kindInk)
        let rest = Text(" · \(source)").foregroundStyle(.secondaryInk)
        return Text("\(word)\(rest)")
            .font(.footnote)
            .lineLimit(isAccessibilitySize ? nil : 1)
    }

    /// The text, then a dot in the row's colour (owner, canvas 2026-11-08: "a red dot
    /// rather than a badge, with the info next to it"; v165 "keeps the kind colour on
    /// Subscriptions rows"); a hedge ("Check", "Updated") is an outline.
    private var badgeLabel: some View {
        UpdateMarker(text: badge, isConfirmed: isConfirmed)
            .environment(\.accentInk, kindInk)
    }

    private var titleText: some View {
        Text(isAccessibilitySize ? AccessibilitySoftBreak.opportunities(in: headline) : headline)
            .font(.headline)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// AO3's own completion, when this update carried both counts; else the copy's.
    private var completion: WorkCompletionStatus {
        if let posted = update.chaptersPosted {
            if let total = update.chaptersTotal { return posted >= total ? .complete : .inProgress }
            return .inProgress
        }
        return library?.completion ?? .unknown
    }

    /// The saved copy's symbols, else the update's own: mail's preface gives the rating,
    /// warnings and chapters (no category: a grey tile), a scan reads all of them from the
    /// work page. Nil when neither has a rating.
    static func symbols(
        for update: SubscriptionUpdate,
        library: SubscriptionLibraryFacts?
    ) -> (rating: String, categories: [String], warnings: [String])? {
        if let library, library.hasSymbols { return (library.rating, library.categories, library.warnings) }
        // A followed tag's row stands for a batch of works; one entry's symbols would mislabel the rest.
        if case .tag = update.source { return nil }
        guard let rating = update.rating, !rating.isEmpty else { return nil }
        return (rating, update.categories, update.warnings)
    }

    @ViewBuilder private var symbols: some View {
        if let symbols = Self.symbols(for: update, library: library) {
            WorkStatusIconGrid(
                rating: symbols.rating,
                categories: symbols.categories,
                warnings: symbols.warnings,
                completion: completion,
                tileSize: 20,
                announcesToVoiceOver: true,
                arrangement: .row
            )
            .padding(.top, 1)
        }
    }

    /// At accessibility sizes the gutter's value, and a byline the source line
    /// does not carry, wrap here instead.
    @ViewBuilder private var metadata: some View {
        if showsAuthorInMetadata || isAccessibilitySize {
            FlowLayout(spacing: 12, rowSpacing: 4) {
                if showsAuthorInMetadata {
                    // Truncating: a pseud is free text, unlike the bounded stats
                    // this label usually carries.
                    WorkStatLabel(text: update.author, symbol: "person", truncates: true)
                }
                if isAccessibilitySize {
                    if showsChapters {
                        Text(chaptersSpoken)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        WorkStatLabel(text: update.at.formatted(.dateTime.hour().minute()), symbol: "clock")
                    }
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondaryInk)
        }
    }

    var body: some View {
        let remoteID = Int(clamping: update.workID)
        let rating = Self.privacyRating(update, library: library, adultRatingsByWork: adultRatingsByWork)
        Group {
            if privacyGate.isHidden(remoteID: remoteID, rating: rating, enabled: hideMature, mode: matureMode) {
                EmptyView()
            } else if privacyGate.isBlurred(remoteID: remoteID, rating: rating, enabled: hideMature, mode: matureMode) {
                rowContent.concealedForPrivacy(true) { privacyGate.reveal(remoteID: remoteID) }
            } else if let destination = Self.destination(
                for: update,
                library: library,
                adultRatingsByWork: adultRatingsByWork,
                gate: privacyGate,
                enabled: hideMature,
                mode: matureMode
            ) {
                switch destination {
                case let .work(work): rowLink(to: work)
                case let .series(series): rowLink(to: series)
                case let .author(author): rowLink(to: author)
                case let .tag(tag): rowLink(to: tag)
                }
            } else if opensSubscriptionsForUnroutableUpdates {
                // Value link (not destination-based): keeps Subscriptions on Home's NavigationPath
                // when a row opened from Subscriptions appends its own value destination.
                rowLink(to: SubscriptionsRoute(tab: .waiting))
            } else {
                rowContent
            }
        }
        .buttonStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
    }

    private func rowLink(to destination: some Hashable) -> some View {
        NavigationLink(value: destination) {
            rowContent.contentShape(Rectangle())
        }
        .accessibilityAddTraits(.isButton)
    }

    private var rowContent: some View {
        HStack(alignment: .top, spacing: 10) {
            if !isAccessibilitySize {
                gutter
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    kindLine
                    titleText
                    if let claimedTitle {
                        // Quoted and attributed: the email said this, AO3 did not.
                        Text(isAccessibilitySize
                            ? AccessibilitySoftBreak.opportunities(
                                in: "AO3's notification names \u{201C}\(claimedTitle)\u{201D}")
                            : "AO3's notification names \u{201C}\(claimedTitle)\u{201D}")
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    symbols
                    metadata
                    Text(isAccessibilitySize
                        ? AccessibilitySoftBreak.opportunities(in: whatChanged)
                        : whatChanged)
                        .font(.footnote)
                        .foregroundStyle(isConfirmed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondaryInk))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let alsoInThisEmail {
                        Text(alsoInThisEmail)
                            .font(.caption)
                            .foregroundStyle(.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if isAccessibilitySize {
                        badgeLabel
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !isAccessibilitySize {
                    badgeLabel
                }
            }
            .frame(minHeight: 44)
            .padding(.leading, 24)
            .background(alignment: .leading) {
                SubscriptionProgressRail(
                    progress: library?.railProgress ?? 0,
                    colour: kindInk,
                    isHedged: !isConfirmed
                )
            }
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    func waitingTagUpdateNavigation(onOpen: @escaping (Int) -> Void) -> some View {
        navigationDestination(for: WaitingRow.TagDestination.self) { tag in
            // The pushed value survives removal of the update from Waiting.
            TagWorksView(request: tag.request)
                .onAppear { onOpen(tag.id) }
        }
    }
}

/// Pure board-copy formatting for `WaitingRow` (`Subscriptions.dc.html`), preserving
/// `SubscriptionUpdate`'s confirmed-vs-unpinned honesty boundaries.
enum WaitingRowBoardCopy {
    static func sourceLine(for update: SubscriptionUpdate) -> String {
        switch update.source {
        case .work:
            return update.author.isEmpty ? "Following this work" : update.author
        case let .series(name):
            return update.author.isEmpty ? name : "\(name) · \(update.author)"
        case let .author(name):
            return name
        case let .tag(tag):
            return tag.category.map { "\(tag.name) · \($0.lowercased())" } ?? tag.name
        case .unknown:
            return "From a subscription"
        }
    }

    /// The boards' line for a followed work the reader has a copy of: "Not started
    /// · 11 posted", or "4 new chapters" (counted as Home's New Chapters counts them).
    /// Nil without a copy (the reader may have read it elsewhere), without AO3's
    /// count, or with nothing to say.
    static func readingLine(library: SubscriptionLibraryFacts?, posted: Int?) -> String? {
        guard let library, let posted, posted > 0 else { return nil }
        guard library.hasStarted else { return "Not started · \(posted.formatted()) posted" }
        let new = library.newChapters(posted: posted)
        guard new > 0 else { return nil }
        return new == 1 ? "1 new chapter" : "\(new.formatted()) new chapters"
    }

    /// A checked work's marker: "+2 · 9 posted" when the reader's copy shows how
    /// many are new, "9 posted" otherwise. A check reads only a count, so it never
    /// names a chapter: the new one need not be the last.
    static func scanBadge(posted: Int, library: SubscriptionLibraryFacts?) -> String {
        let new = library?.newChapters(posted: posted) ?? 0
        return new > 0 ? "+\(new) · \(posted.formatted()) posted" : "\(posted.formatted()) posted"
    }

    static func showsAuthorInMetadata(for update: SubscriptionUpdate) -> Bool {
        guard !update.author.isEmpty else { return false }
        switch update.source {
        case .work, .series:
            return false
        case let .author(name):
            return update.author.caseInsensitiveCompare(name) != .orderedSame
        case .tag, .unknown:
            return true
        }
    }

    static func whatChanged(for update: SubscriptionUpdate, chapter: Int?) -> String {
        if case let .tag(tag) = update.source {
            return tagWhatChanged(for: update, tag: tag)
        }
        guard update.certainty == .confirmed else {
            // "This work updated" asserts the work, which is the one thing an
            // author or series notification does not pin — see `pinsTheWork`.
            return update.pinsTheWork
                ? "This work updated. Open it to see what changed."
                : "Something new from this follow. Open it on AO3 to see what."
        }
        switch update.change {
        case .newChapter:
            guard let chapter else { return "A new chapter was posted" }
            // `update.words` is the whole work's count (the crate's `chapter_words` is the
            // chapter's, and isn't carried), so it must not read as the chapter's length.
            if let words = update.words, words > 0 {
                return "Chapter \(chapter) · \(words.formatted()) words total"
            }
            return "Chapter \(chapter) posted"
        case .newWork:
            return newWorkDetail(for: update, fallback: "A new work was posted")
        case .unknown:
            return "This work updated."
        }
    }

    private static func tagWhatChanged(
        for update: SubscriptionUpdate,
        tag: SubscriptionUpdate.FollowedTagUpdateSource
    ) -> String {
        if tag.isBusy {
            return update.workTitle.isEmpty
                ? "and more — open tag on AO3"
                : "\u{201C}\(update.workTitle)\u{201D} and more"
        }
        if tag.count > 1 {
            let extra = tag.count - 1
            return update.workTitle.isEmpty
                ? "\(tag.count) new works in \(tag.name)"
                : "\u{201C}\(update.workTitle)\u{201D} and \(extra) more"
        }
        return newWorkDetail(for: update, fallback: "New work in \(tag.name)")
    }

    private static func newWorkDetail(for update: SubscriptionUpdate, fallback: String) -> String {
        var parts = ["New work"]
        if let fandom = update.fandoms.first, !fandom.isEmpty {
            parts.append(fandom)
        }
        if let words = update.words, words > 0 {
            parts.append("\(words.formatted()) words")
        }
        return parts.count > 1 ? parts.joined(separator: " · ") : fallback
    }

    /// "630–632" for a run, "630, 632" for two apart; nil for a wider gapped set, which
    /// a range would overstate.
    static func chapterSpan(_ summary: SubscriptionUpdateGroup.Summary) -> String? {
        if summary.isContiguous { return "\(summary.lowest)\u{2013}\(summary.highest)" }
        if summary.count == 2 { return "\(summary.lowest), \(summary.highest)" }
        return nil
    }

    /// Home's merged row: "+3 · Ch. 630–632", or "+3 · to Ch. 632" when chapters between
    /// are missing (a notification Kudos never read).
    static func groupBadge(_ summary: SubscriptionUpdateGroup.Summary) -> String {
        if let span = chapterSpan(summary) { return "+\(summary.count) · Ch. \(span)" }
        return "+\(summary.count) · to Ch. \(summary.highest)"
    }

    /// The merged row's detail line. `words` is the newest update's whole-work count.
    static func groupWhatChanged(_ summary: SubscriptionUpdateGroup.Summary, words: UInt64?) -> String {
        let chapters = chapterSpan(summary).map { "Chapters \($0)" }
            ?? "\(summary.count) new chapters, up to Chapter \(summary.highest)"
        if let words, words > 0 {
            return "\(chapters) · \(words.formatted()) words total"
        }
        return "\(chapters) posted"
    }

    /// AO3 batch mails behind a merged row hold creations nobody parsed.
    static func groupAlsoInNotifications(_ summary: SubscriptionUpdateGroup.Summary) -> String? {
        let extras = summary.extraCreations
        guard extras > 0 else { return nil }
        return extras == 1
            ? "and 1 more update in the same notifications"
            : "and \(extras) more updates in the same notifications"
    }

    static func badge(for update: SubscriptionUpdate, chapter: Int?) -> String {
        if case let .tag(tag) = update.source {
            if tag.isBusy {
                return "\(max(tag.count, FollowedTagFeedEvaluator.maxFeedEntries))+"
            }
            return tag.count > 1 ? "\(tag.count)" : "New"
        }
        guard update.certainty == .confirmed else { return update.pinsTheWork ? "Updated" : "Check" }
        switch update.change {
        case .newChapter: return chapter.map { "+1 · Ch. \($0)" } ?? "Updated"
        case .newWork: return "New"
        case .unknown: return "Updated"
        }
    }
}

#Preview {
    let now = Date()
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now

    func update(
        _ id: UInt64, chapter: Int? = 9, isNew: Bool = false, contested: Bool = false,
        anchored: Bool = true, title: String, author: String, at: Date,
        source: SubscriptionUpdate.Source = .work
    ) -> SubscriptionUpdate {
        SubscriptionUpdate(
            uid: UInt32(id), workID: id, chapterID: id * 10,
            chapterNumber: chapter, isNewWork: isNew,
            isContested: contested, isAnchoredToWork: anchored,
            workTitle: title, author: author, at: at, source: source
        )
    }

    return NavigationStack {
        WaitingListView(updates: [
            update(1, title: "The Lantern Keeper", author: "saltwindow", at: now - 600),
            update(2, isNew: true, title: "Salt and Ember", author: "quietfern", at: now - 3_600,
                   source: .series("Winter Court")),
            update(3, chapter: 3, title: "A Quiet Harbour", author: "marrowlight", at: now - 7_200,
                   source: .author("marrowlight")),
            update(4, contested: true, title: "", author: "", at: yesterday),
            update(5, chapter: nil, anchored: false, title: "Paper Boats", author: "wrenfield",
                   at: yesterday - 3_600, source: .author("wrenfield"))
        ])
    }
    .environment(PrivacyGate())
    .environment(ThemeManager())
}
