import Foundation

/// One entry in the signed-in user's AO3 Inbox — a comment notification (a new
/// comment on the user's work, or a reply to a comment they posted). Flatter than
/// `AO3Comment` by design: the inbox lists notification summaries, not threads.
nonisolated struct AO3InboxItem: Identifiable, Hashable, Sendable {
    /// AO3's feedback-comment id (the `feedback_comment_<id>` DOM id) — also the
    /// id of the comment itself, so it can anchor a thread jump.
    let id: Int
    var commenterName: String
    /// True for guest comments (a plain name, no account).
    var isGuest: Bool
    /// AO3 explicitly rendered `Anonymous Creator`, distinct from a guest who
    /// happens to type those words as their display name.
    var isAnonymousCreator = false
    /// Navigable identity when the commenter is a registered pseud.
    var commenterIdentity: AO3AuthorIdentity?
    var avatarURL: URL?
    /// What was commented on, as AO3 titled it (e.g. "Work Title" or
    /// "Chapter 3 of Work Title" — or a tag/admin-post name).
    var subjectTitle: String
    /// AO3's own link for the entry (`/works/<id>/comments/<id>`, or the tag /
    /// admin-post equivalent) — the web fallback when there's no work to open.
    var subjectURL: URL?
    /// Parsed from `subjectURL` when the comment is on a work; nil for tag and
    /// admin-post comments (those fall back to the website).
    var workID: Int?
    /// Plain-text excerpt of the comment body.
    var excerpt: String
    /// AO3's relative timestamp text, as rendered ("3 days ago").
    var postedAgo: String
    var isUnread: Bool
    /// True when AO3 marks the comment as already replied to.
    var isReplied: Bool
    /// True only when AO3 rendered a Reply action for this notification.
    var canReply: Bool
    /// The exact checkbox AO3 renders inside this inbox row. Its value is the
    /// InboxComment record id, which is distinct from the feedback-comment id
    /// above on real AO3 pages; bulk writes must submit this field verbatim.
    var bulkSelectionField: AO3FormField?
    /// True when AO3 rendered this row as an admin-hidden/unavailable
    /// tombstone — a real `<li id="feedback_comment_…">` with no byline,
    /// subject, or excerpt to show. Kept as a minimal row instead of being
    /// dropped (T91-RF6): it still counts and is still selectable when AO3
    /// still renders its checkbox, just with nothing to open.
    var isUnavailable = false

    /// Strictly parsed from AO3's own "Chapter N of Work" label. This is only
    /// presentation/routing intent; the exact chapter id is resolved from the
    /// user-triggered standalone thread response rather than guessed here.
    var chapterPosition: Int? {
        guard subjectTitle.hasPrefix("Chapter "),
              let separator = subjectTitle.range(of: " of ")
        else { return nil }
        let numberStart = subjectTitle.index(subjectTitle.startIndex, offsetBy: "Chapter ".count)
        return Int(subjectTitle[numberStart..<separator.lowerBound])
    }

    var chapterIndicatorTitle: String? {
        chapterPosition.map { "Chapter \($0)" }
    }

    var workTitle: String {
        guard chapterPosition != nil, let separator = subjectTitle.range(of: " of ") else {
            return subjectTitle
        }
        return String(subjectTitle[separator.upperBound...])
    }

    func participantRole(
        workAuthors: [String],
        workAuthorIdentities: [AO3AuthorIdentity] = [],
        currentUsername: String? = nil
    ) -> AO3CommentParticipantRole {
        AO3CommentParticipantRole.resolve(
            name: commenterName,
            isGuest: isGuest,
            isAnonymousCreator: isAnonymousCreator,
            commenterUsername: commenterIdentity?.username,
            currentUsername: currentUsername,
            workAuthors: workAuthors,
            workAuthorUsernames: workAuthorIdentities.compactMap(\.username)
        )
    }
}

/// One of AO3's own inbox mass-edit submit buttons. The field name and value are
/// parsed from the loaded form; this enum only gives the native UI stable intent.
nonisolated enum AO3InboxBulkAction: String, CaseIterable, Hashable, Sendable {
    case markRead
    case markUnread
    case delete

    var label: String {
        switch self {
        case .markRead: "Mark Read"
        case .markUnread: "Mark Unread"
        case .delete: "Delete From Inbox"
        }
    }

    var successMessage: String {
        switch self {
        case .markRead: "Marked as read."
        case .markUnread: "Marked as unread."
        case .delete: "Removed from your AO3 inbox."
        }
    }
}

/// AO3's `form#inbox-form`, parsed rather than reconstructed. Hidden inputs
/// include Rails' method override and any server-side values the form requires.
nonisolated struct AO3InboxBulkForm: Hashable, Sendable {
    let actionURL: URL
    let htmlMethod: String
    let httpMethodOverride: String?
    let csrfToken: String
    let hiddenFields: [AO3FormField]
    let checkboxFieldName: String
    let actionFields: [AO3InboxBulkAction: AO3FormField]

    /// Produces the exact form body for a current-page selection. nil means the
    /// loaded page did not provide every required field, so the caller must not
    /// guess or submit a partial action.
    func parameters(
        for items: [AO3InboxItem],
        action: AO3InboxBulkAction
    ) -> [(String, String)]? {
        guard let actionField = actionFields[action], !items.isEmpty else { return nil }
        let selections = items.compactMap(\.bulkSelectionField)
        guard selections.count == items.count,
              selections.allSatisfy({ $0.name == checkboxFieldName })
        else { return nil }

        var fields = hiddenFields.map { ($0.name, $0.value) }
        if !fields.contains(where: { $0.0 == "authenticity_token" }) {
            fields.insert(("authenticity_token", csrfToken), at: 0)
        }
        fields.append(contentsOf: selections.map { ($0.name, $0.value) })
        fields.append((actionField.name, actionField.value))
        return fields
    }
}

/// One option rendered by AO3's Inbox filter form. Both label and value come
/// directly from the loaded radio input and its associated label.
nonisolated struct AO3InboxFilterOption: Identifiable, Hashable, Sendable {
    let value: String
    let label: String
    let isSelected: Bool

    var id: String { value }
}

/// A radio-input group from AO3's Inbox filter form (read, replied-to, or date).
nonisolated struct AO3InboxFilterField: Identifiable, Hashable, Sendable {
    let name: String
    let title: String
    let options: [AO3InboxFilterOption]

    var id: String { name }

    var selectedValue: String? {
        options.first(where: \.isSelected)?.value ?? options.first?.value
    }
}

/// AO3's GET filter form. Query names and allowed values are scraped from the
/// form, so a markup change fails closed instead of creating guessed queries.
nonisolated struct AO3InboxFilterForm: Hashable, Sendable {
    let actionURL: URL
    let hiddenFields: [AO3FormField]
    let fields: [AO3InboxFilterField]

    var selectedValues: [String: String] {
        Dictionary(uniqueKeysWithValues: fields.compactMap { field in
            field.selectedValue.map { (field.name, $0) }
        })
    }

    /// Builds AO3's own GET URL for the selected filters and requested page.
    /// Page 1 omits `page`, matching the archive's paginator URLs.
    func url(values: [String: String], page: Int) -> URL? {
        guard var components = URLComponents(url: actionURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let fieldNames = Set(fields.map(\.name))
        let removedNames = fieldNames.union(["page"])
        var queryItems = (components.queryItems ?? []).filter { !removedNames.contains($0.name) }
        queryItems.append(contentsOf: hiddenFields
            .filter { $0.name != "page" }
            .map { URLQueryItem(name: $0.name, value: $0.value) })
        for field in fields {
            if let value = values[field.name] ?? field.selectedValue {
                queryItems.append(URLQueryItem(name: field.name, value: value))
            }
        }
        if page > 1 {
            queryItems.append(URLQueryItem(name: "page", value: String(page)))
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.url
    }
}

/// 1l's pill rail: All / Unread / Awaiting reply / Replied, each a preset over
/// AO3's own server-side filters (Q21: `filters[read]`, `filters[replied_to]`),
/// so every pill is one filtered GET and exact across pages — nothing is
/// inferred from the loaded page. The date order is left as it is.
nonisolated enum AO3InboxPill: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case awaitingReply
    case replied

    static let readField = "filters[read]"
    static let repliedField = "filters[replied_to]"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .awaitingReply: "Awaiting reply"
        case .replied: "Replied"
        }
    }

    var values: [String: String] {
        switch self {
        case .all: [Self.readField: "all", Self.repliedField: "all"]
        case .unread: [Self.readField: "false", Self.repliedField: "all"]
        case .awaitingReply: [Self.readField: "all", Self.repliedField: "false"]
        case .replied: [Self.readField: "all", Self.repliedField: "true"]
        }
    }

    /// The pills the loaded form can express. A field or value AO3 no longer
    /// renders drops that pill rather than sending a guessed query.
    static func available(in form: AO3InboxFilterForm?) -> [Self] {
        guard let form else { return [] }
        return allCases.filter { pill in
            pill.values.allSatisfy { name, value in
                form.fields.first { $0.name == name }?.options.contains { $0.value == value } == true
            }
        }
    }

    /// The pill the current values are, or nil when the filter sheet has set a
    /// mix no pill names (say read and replied to): then none is lit.
    static func selected(in current: [String: String]) -> Self? {
        allCases.first { pill in pill.values.allSatisfy { current[$0.key] == $0.value } }
    }
}

/// How many loaded inbox comments the reader can still reply to.
///
/// `totalComments` and `unreadCount` are the two integers in the page heading
/// ("My Inbox (12 comments, 3 unread)"). That heading is the filtered inbox,
/// not a count of the rows on this page: the parser fixture lists 3 comments
/// under a heading of 12, and only 1 of those 3 is unread while the heading
/// says 3. Nothing on the page is an awaiting-reply total. This counts the
/// array it is given — the header passes the loaded page's `items` — and does
/// not fetch the other pages to invent a figure the heading does not print.
nonisolated enum AO3InboxTally {
    /// A comment AO3 rendered a Reply action for, and has not marked replied.
    /// Both flags come from `parseInboxItem`. A row with a Reply link and a
    /// replied marker is already answered. A row with neither is not an offer
    /// to reply.
    static func awaitingReplyCount(_ items: [AO3InboxItem]) -> Int {
        items.count(where: { $0.canReply && !$0.isReplied })
    }

    /// The Inbox screen's header line (1l): "1,204 comments · 12 unread · 3
    /// awaiting your reply". The first two are AO3's heading totals, which cover
    /// the whole inbox; the third is `awaitingReplyCount` of the loaded page,
    /// because the heading carries no such total. On a paged inbox the clause
    /// says "on this page", so it does not pass for a third site total.
    static func headerLine(total: Int, unread: Int?, awaitingOnPage: Int, totalPages: Int) -> String {
        var line = total == 1 ? "1 comment" : "\(total.formatted()) comments"
        if let unread, unread > 0 {
            line += " · \(unread.formatted()) unread"
        }
        if awaitingOnPage > 0 {
            line += " · \(awaitingOnPage.formatted()) awaiting your reply"
            if totalPages > 1 { line += " on this page" }
        }
        return line
    }
}

extension AO3InboxTally {
    /// Board 40's summary: the 1l header line, plus which filter is showing
    /// ("… · showing Unread"). All is the unfiltered default, so it adds nothing.
    static func summaryLine(
        total: Int,
        unread: Int?,
        awaitingOnPage: Int,
        totalPages: Int,
        showing: AO3InboxPill?
    ) -> String {
        var line = headerLine(
            total: total, unread: unread, awaitingOnPage: awaitingOnPage, totalPages: totalPages
        )
        if let showing, showing != .all { line += " · showing \(showing.title)" }
        return line
    }
}

/// Board 40's Mail-style time ("9:12", "Yesterday", "Mon", "Oct 20"). AO3 prints
/// either an absolute stamp ("Mon 20 Oct 2026 9:12AM UTC") or, in older fixtures,
/// a relative one ("3 days ago"); anything else is shown as AO3 wrote it.
nonisolated enum AO3InboxTimeLabel {
    struct Label: Equatable {
        /// The short trailing text.
        var display: String
        /// For VoiceOver: the full date when known, else AO3's own words.
        var spoken: String
    }

    static func label(
        for raw: String,
        now: Date = .now,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> Label? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let (date, isExact) = parse(text, now: now, calendar: calendar) else {
            return Label(display: text, spoken: text)
        }
        let spoken = isExact
            ? date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.wide).day().month(.wide).year().hour().minute())
            : text
        return Label(display: short(date, now: now, calendar: calendar, locale: locale), spoken: spoken)
    }

    static func short(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        var calendar = calendar
        calendar.locale = locale
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch days {
        case ..<1: return date.formatted(style.hour().minute())
        case 1: return String(localized: "Yesterday", locale: locale)
        case 2...6: return date.formatted(style.weekday(.abbreviated))
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            return sameYear
                ? date.formatted(style.month(.abbreviated).day())
                : date.formatted(style.month(.abbreviated).day().year())
        }
    }

    private static func parse(_ text: String, now: Date, calendar: Calendar) -> (Date, Bool)? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in ["EEE d MMM yyyy h:mma z", "d MMM yyyy h:mma z", "EEE d MMM yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return (date, true) }
        }
        // "3 days ago", "an hour ago", "1 week ago": approximate, so VoiceOver keeps AO3's words.
        let words = text.lowercased().split(separator: " ")
        guard words.count == 3, words[2] == "ago" else { return nil }
        let amount = Int(words[0]) ?? (["a", "an"].contains(words[0]) ? 1 : nil)
        let unit = words[1].hasSuffix("s") ? String(words[1].dropLast()) : String(words[1])
        let component: Calendar.Component? = [
            "minute": .minute, "hour": .hour, "day": .day, "week": .weekOfYear,
            "month": .month, "year": .year
        ][unit]
        guard let amount, let component,
              let date = calendar.date(byAdding: component, value: -amount, to: now)
        else { return nil }
        return (date, false)
    }
}

/// One page of the AO3 Inbox, plus the exact totals AO3 prints in the page
/// heading ("My Inbox (12 comments, 3 unread)") when they could be read.
nonisolated struct AO3InboxPage: Sendable {
    var items: [AO3InboxItem]
    var currentPage: Int
    var totalPages: Int
    var totalComments: Int?
    var unreadCount: Int?
    /// nil when the page still renders notifications but AO3's bulk form is
    /// incomplete or unrecognized; native writes then remain unavailable.
    var bulkForm: AO3InboxBulkForm?
    /// nil when AO3's filter form cannot be parsed without guessing its fields.
    var filterForm: AO3InboxFilterForm?
}
