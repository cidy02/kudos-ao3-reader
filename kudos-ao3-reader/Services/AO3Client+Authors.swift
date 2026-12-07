import Foundation
import SwiftSoup

extension AO3Client {
    static func parseAuthorWorksPage(_ html: String, page: Int) throws -> AO3SearchPage {
        let doc = try SwiftSoup.parse(html)
        let blurbs = try doc.select("li.work.blurb").array()
        let result = try parseSearchPage(html, page: page)
        if blurbs.isEmpty {
            // Gifts is `ul.gift.work.index` (`gifts/index.html.erb`); the
            // `ul.work.index` half also matches that list so an empty gifts
            // page is empty, not a parse error.
            let recognizedPage = try doc.select(
                "ol.work.index, ul.work.index, h2.heading, p.message, .flash"
            ).first() != nil
            guard recognizedPage else { throw AO3Error.parse }
        } else if result.works.isEmpty {
            throw AO3Error.parse
        }
        return result
    }

    static func parseAuthorDashboard(
        _ html: String,
        route: AO3AuthorRoute
    ) throws -> AO3AuthorHeader {
        let doc = try SwiftSoup.parse(html)
        guard try doc.select("div.user.home, div.user.pseud.home").first() != nil,
              try doc.select("div.primary.header.module").first() != nil
        else { throw AO3Error.parse }

        let avatarURL = try doc.select("div.primary.header.module .icon img").first()
            .flatMap { try absoluteAO3URL($0.attr("src")) }
        var identity = AO3AuthorIdentity(
            route: route,
            displayName: route.displayName,
            avatarURL: avatarURL
        )

        var pseuds = try parsePseuds(
            from: doc.select("#dashboard a[href*='/pseuds/'], dd.pseuds a[href*='/pseuds/']"),
            username: route.username
        )
        if let selected = route.pseud,
           !pseuds.contains(where: { $0.route.pseud == selected }),
           let selectedRoute = AO3AuthorRoute(username: route.username, pseud: selected) {
            pseuds.append(AO3AuthorPseud(name: selected, route: selectedRoute, avatarURL: avatarURL))
        }
        if let selected = route.pseud,
           let index = pseuds.firstIndex(where: { $0.route.pseud == selected }) {
            pseuds[index].avatarURL = avatarURL
        }
        pseuds.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let fandoms = try doc.select("#user-fandoms li").array().compactMap { item -> AO3AuthorFandom? in
            guard let link = try item.select("a").first() else { return nil }
            let name = try clean(link.text())
            guard !name.isEmpty else { return nil }
            let itemText = try item.text()
            let count = trailingCount(in: itemText)
            guard let url = try absoluteAO3URL(link.attr("href")) else { return nil }
            return AO3AuthorFandom(
                name: name,
                workCount: count,
                url: url
            )
        }

        let subscription = try parseAuthorSubscriptionForm(doc, referer: route.dashboardURL)
        let actions = try parseAuthorActions(
            // Dashboard first so "Works (42)" wins over the header's uncounted
            // Works link at the same path.
            doc.select("#dashboard a, div.primary.header.module ul.navigation.actions a"),
            username: route.username
        )
        if let userID = parseUserID(from: doc) {
            identity.userID = userID
        }
        return AO3AuthorHeader(
            identity: identity,
            pseuds: uniquePseuds(pseuds),
            fandoms: fandoms,
            subscriptionForm: subscription,
            actions: actions,
            // Scope each parser to its group: bookmark blurbs also contain work
            // links and must never leak into the author's own recent works.
            // Missing groups are AO3's empty state; malformed blurbs are errors.
            recentWorks: try? doc.select("#user-works li.work.blurb").array().map(parseBlurb),
            recentSeries: try? doc.select("#user-series li.series.blurb").array().map(parseSeriesBlurb),
            recentBookmarks: try? doc.select("#user-bookmarks li.bookmark.blurb").array().map(parseAuthorBookmark)
        )
    }

    static func parseAuthorAbout(
        _ html: String,
        route: AO3AuthorRoute
    ) throws -> AO3AuthorAbout {
        let doc = try SwiftSoup.parse(html)
        guard try doc.select("div.user.home.profile").first() != nil else {
            throw AO3Error.parse
        }

        let title = try clean(doc.select("div.user.home.profile > h3.heading").first()?.text())
        let bioElement = try doc.select("div.bio blockquote.userstuff").first()
        let bio = try bioElement.map(parseRichText) ?? AO3RichText()
        let pseuds = try parsePseuds(
            from: doc.select("dl.meta dd.pseuds a[href*='/pseuds/']"),
            username: route.username
        )
        let actions = try parseAuthorActions(
            doc.select("div.user.home.profile ul.navigation.actions a"),
            username: route.username
        )

        return AO3AuthorAbout(
            profileTitle: title,
            bio: bio,
            pseuds: uniquePseuds(pseuds),
            joinedDate: metadataValue(in: doc, labelContaining: "joined"),
            userID: parseUserID(from: doc),
            actions: actions
        )
    }

    static func parseAuthorSeriesPage(_ html: String, page: Int) throws -> AO3SeriesPage {
        let doc = try SwiftSoup.parse(html)
        let blurbs = try doc.select("li.series").array()
        let series = blurbs.compactMap { try? parseSeriesBlurb($0) }
        if blurbs.isEmpty {
            let recognizedPage = try doc.select("ul.series.index, h2.heading, p.message, .flash").first() != nil
            guard recognizedPage else { throw AO3Error.parse }
        } else if series.isEmpty {
            throw AO3Error.parse
        }
        return AO3SeriesPage(
            series: series,
            currentPage: page,
            totalPages: try paginationTotal(in: doc, currentPage: page)
        )
    }

    static func parseAuthorBookmarksPage(
        _ html: String,
        page: Int
    ) throws -> AO3AuthorBookmarksPage {
        let doc = try SwiftSoup.parse(html)
        let blurbs = try doc.select("li.bookmark.blurb").array()
        let bookmarks = blurbs.compactMap { try? parseAuthorBookmark($0) }
        if blurbs.isEmpty {
            let recognizedPage = try doc.select("ol.bookmark.index, h2.heading, p.message, .flash").first() != nil
            guard recognizedPage else { throw AO3Error.parse }
        } else if bookmarks.isEmpty {
            throw AO3Error.parse
        }
        return AO3AuthorBookmarksPage(
            bookmarks: bookmarks,
            currentPage: page,
            totalPages: try paginationTotal(in: doc, currentPage: page)
        )
    }

    static func parseRichText(_ root: Element) throws -> AO3RichText {
        var blockElements: [(Element, AO3RichText.Block.Kind)] = []

        func collectBlocks(_ element: Element) throws {
            for child in element.children().array() {
                switch child.tagName().lowercased() {
                case "p", "div", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6":
                    blockElements.append((child, .paragraph))
                case "li":
                    blockElements.append((child, .listItem))
                default:
                    try collectBlocks(child)
                }
            }
        }
        try collectBlocks(root)
        if blockElements.isEmpty { blockElements = [(root, .paragraph)] }

        var blocks: [AO3RichText.Block] = []
        for (index, pair) in blockElements.enumerated() {
            var runs: [AO3RichText.Run] = []
            try appendRuns(from: pair.0, bold: false, italic: false, link: nil, to: &runs)
            runs = normalizedRuns(runs)
            if !runs.isEmpty {
                blocks.append(AO3RichText.Block(kind: pair.1, runs: runs, id: index))
            }
        }
        return AO3RichText(blocks: blocks)
    }

    private static func parseSeriesBlurb(_ element: Element) throws -> AO3SeriesSummary {
        guard let titleLink = try element.select("h4.heading a[href*='/series/']").first(),
              let url = try absoluteAO3URL(titleLink.attr("href")),
              let id = seriesID(from: url)
        else { throw AO3Error.parse }

        let authorLinks = try element.select("h4.heading a[rel=author], h4.heading a[href*='/pseuds/']").array()
        var creatorNames = try authorLinks.map { try clean($0.text()) }.filter { !$0.isEmpty }
        if creatorNames.isEmpty, try isAnonymousBlurb(element) {
            creatorNames = ["Anonymous"]
        }
        let identities = try authorLinks.compactMap {
            try AO3AuthorIdentity(displayName: $0.text(), href: $0.attr("href"))
        }
        let status = try element.select("ul.required-tags .iswip .text").first()?.text() ?? ""
        return AO3SeriesSummary(
            id: id,
            title: try clean(titleLink.text()),
            creatorNames: creatorNames,
            creatorIdentities: creatorNames == ["Anonymous"]
                ? [.nonNavigable("Anonymous", kind: .anonymous)]
                : identities,
            fandoms: try element.select("h5.fandoms a.tag").array().map { try clean($0.text()) },
            summary: try clean(element.select("blockquote.userstuff.summary").first()?.text()),
            words: statInt("words", in: element),
            workCount: statInt("works", in: element),
            bookmarkCount: statInt("bookmarks", in: element),
            dateUpdated: try clean(element.select("p.datetime").first()?.text()),
            isComplete: seriesCompletion(from: status),
            isRestricted: seriesIsRestricted(element),
            url: url
        )
    }

    /// The members-only lock. Scoped to the heading image AO3 actually draws:
    /// a summary that happens to say "restricted" is not a lock, and the red
    /// hidden-by-admin lock is a different image with a different title.
    private static func seriesIsRestricted(_ element: Element) -> Bool {
        let images = (try? element.select("h4.heading img").array()) ?? []
        for image in images {
            let src = (try? image.attr("src"))?.lowercased() ?? ""
            let title = (try? image.attr("title")) ?? ""
            let alt = (try? image.attr("alt")) ?? ""
            if src.contains("lockblue") { return true }
            if title.localizedCaseInsensitiveCompare("Restricted") == .orderedSame { return true }
            if alt.localizedCaseInsensitiveContains("restricted") { return true }
        }
        return false
    }

    private static func parseAuthorBookmark(_ element: Element) throws -> AO3AuthorBookmark {
        let identifier = element.id().replacingOccurrences(of: "bookmark_", with: "")
        guard let id = Int(identifier) else { throw AO3Error.parse }
        let work = try parseBlurb(element)
        let notesElement = try element.select("div.user.module blockquote.userstuff.notes").first()
        let statusMarkup = try element.select("p.status").first()?.outerHtml().lowercased() ?? ""
        return AO3AuthorBookmark(
            id: id,
            work: work,
            notes: try notesElement.map(parseRichText) ?? AO3RichText(),
            tags: try element.select("div.user.module ul.meta.tags a.tag").array().map { try clean($0.text()) },
            collections: try element.select("div.user.module a[href*='/collections/']").array()
                .map { try clean($0.text()) },
            isRecommendation: element.hasClass("rec") || statusMarkup.contains("recommend"),
            isPrivate: element.hasClass("private") || statusMarkup.contains("private"),
            date: try clean(element.select("div.user.module p.datetime").first()?.text())
        )
    }

    private static func parsePseuds(
        from elements: Elements,
        username: String
    ) throws -> [AO3AuthorPseud] {
        try elements.array().compactMap { link in
            let name = try clean(link.text())
            let href = try link.attr("href")
            guard let route = AO3AuthorRoute(path: href),
                  route.username.localizedCaseInsensitiveCompare(username) == .orderedSame,
                  route.pseud != nil, !name.isEmpty else { return nil }
            return AO3AuthorPseud(name: name, route: route, avatarURL: nil)
        }
    }

    private static func uniquePseuds(_ values: [AO3AuthorPseud]) -> [AO3AuthorPseud] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.route.id).inserted }
    }

    private static func parseAuthorSubscriptionForm(
        _ doc: Document,
        referer: URL
    ) throws -> AO3AuthorSubscriptionForm? {
        let csrf = parseCSRFToken(from: try doc.html())
        for form in try doc.select("form").array() {
            let type = try form.select("input[name='subscription[subscribable_type]']").first()?
                .attr("value") ?? ""
            guard type == "User", let csrf else { continue }
            let submit = try form.select("input[type=submit], button[type=submit]").first()
            let valueLabel = try submit?.attr("value") ?? ""
            let textLabel = try submit?.text() ?? ""
            let label = clean(valueLabel.isEmpty ? textLabel : valueLabel)
            guard let action = try absoluteAO3URL(form.attr("action")) else { continue }
            let fields = try form.select("input[name]").array().compactMap { input -> AO3FormField? in
                let name = try input.attr("name")
                guard !name.isEmpty else { return nil }
                return AO3FormField(name: name, value: try input.attr("value"))
            }
            return AO3AuthorSubscriptionForm(
                label: label,
                actionURL: action,
                fields: fields,
                csrfToken: csrf,
                referer: referer
            )
        }
        return nil
    }

    /// Parses AO3's block/mute confirm page the same way as
    /// `parseAuthorSubscriptionForm`: CSRF + form action/fields via existing
    /// helpers, plus plain-text title/message for the confirm alert.
    static func parseAuthorModerationForm(
        _ html: String,
        referer: URL,
        webKind: AO3AuthorWebAction.Kind,
        targetUsername: String
    ) throws -> AO3AuthorModerationForm {
        let doc = try SwiftSoup.parse(html)
        if let flash = writeErrorMessage(in: html), !flash.isEmpty {
            throw AO3WriteError.rejected(flash)
        }
        guard let csrf = parseCSRFToken(from: html) else {
            throw AO3WriteError.noCSRFToken
        }

        let pageTitle = clean(try doc.select("h2.heading, h2").first()?.text())
        for form in try doc.select("form").array() {
            guard let action = try absoluteAO3URL(form.attr("action")) else { continue }
            // Same field extraction as `parseAuthorSubscriptionForm`.
            let fields = try form.select("input[name]").array().compactMap { input -> AO3FormField? in
                let name = try input.attr("name")
                guard !name.isEmpty else { return nil }
                return AO3FormField(name: name, value: try input.attr("value"))
            }
            let path = action.path.lowercased()
            let isModerationForm = path.contains("/blocked/") || path.contains("/muted/")
                || fields.contains {
                    $0.name == "blocked_id" || $0.name == "muted_id"
                }
            guard isModerationForm else { continue }

            let submit = try form.select("input[type=submit], button[type=submit]").first()
            let valueLabel = try submit?.attr("value") ?? ""
            let textLabel = try submit?.text() ?? ""
            let submitLabel = clean(valueLabel.isEmpty ? textLabel : valueLabel)
            let cancelLabel = clean(try form.select("p.actions a, .actions a").first()?.text())
            let isUndo = fields.contains {
                $0.name == "_method" && $0.value.lowercased() == "delete"
            }
                || submitLabel.localizedCaseInsensitiveContains("unblock")
                || submitLabel.localizedCaseInsensitiveContains("unmute")
            guard let kind = AO3AuthorModerationKind(webAction: webKind, isUndo: isUndo) else {
                continue
            }

            let notice = try form.select(
                "div.caution.notice, div.notice.caution, div.caution, div.notice"
            ).first()
            let title = pageTitle.isEmpty
                ? "\(kind.rawValue.capitalized) \(targetUsername)"
                : pageTitle

            return AO3AuthorModerationForm(
                kind: kind,
                targetUsername: targetUsername,
                title: title,
                message: try plainAlertMessage(from: notice),
                submitLabel: submitLabel.isEmpty ? "Confirm" : submitLabel,
                cancelLabel: cancelLabel.isEmpty ? "Cancel" : cancelLabel,
                actionURL: action,
                fields: fields,
                csrfToken: csrf,
                referer: referer
            )
        }
        throw AO3Error.parse
    }

    /// Formats AO3's caution notice for a system alert using only `clean` +
    /// `Element.text()` (same as other author parsers). Walks `p`/`ul`/`li` so
    /// will/will-not lists stay readable; no separate rich-text model.
    private static func plainAlertMessage(from notice: Element?) throws -> String {
        guard let notice else { return "" }
        var parts: [String] = []
        for child in notice.children().array() {
            switch child.tagName().lowercased() {
            case "ul", "ol":
                let items = try child.select("li").array()
                    .map { clean(try $0.text()) }
                    .filter { !$0.isEmpty }
                if !items.isEmpty {
                    parts.append(items.map { "• \($0)" }.joined(separator: "\n"))
                }
            case "p", "div":
                let text = clean(try child.text())
                if !text.isEmpty { parts.append(text) }
            default:
                continue
            }
        }
        if parts.isEmpty {
            return clean(try notice.text())
        }
        return parts.joined(separator: "\n\n")
    }

    private static func parseAuthorActions(
        _ links: Elements,
        username: String
    ) throws -> [AO3AuthorWebAction] {
        // SwiftSoup returns a comma-grouped selector's matches in document order,
        // so the header's uncounted "Works" can come before the dashboard's
        // "Works (42)". A repeated URL keeps its first position but takes the
        // label that carries a count (R468).
        var actions: [AO3AuthorWebAction] = []
        var positions: [String: Int] = [:]
        for link in links.array() {
            guard let action = try authorAction(link, username: username) else { continue }
            let key = action.url.absoluteString
            if let index = positions[key] {
                if !Self.labelHasCount(actions[index].label), Self.labelHasCount(action.label) {
                    actions[index] = action
                }
            } else {
                positions[key] = actions.count
                actions.append(action)
            }
        }
        return actions
    }

    private static func labelHasCount(_ label: String) -> Bool {
        label.range(of: #"\(\s*[\d,]+\s*\)"#, options: .regularExpression) != nil
    }

    private static func authorAction(_ link: Element, username: String) throws -> AO3AuthorWebAction? {
        let label = try clean(link.text())
        guard !label.isEmpty, let url = try absoluteAO3URL(link.attr("href")) else { return nil }
        let lowerLabel = label.lowercased()
        let path = url.path.lowercased()
        let usernamePath = "/users/\(username.lowercased())"
        let kind: AO3AuthorWebAction.Kind
        if lowerLabel.contains("block") || path.contains("blocked") {
            kind = .block
        } else if lowerLabel.contains("mute") || path.contains("muted") {
            kind = .mute
        } else if path == "\(usernamePath)/profile"
                    || path == "\(usernamePath)/profile/edit" {
            kind = .profile
        } else if path == "\(usernamePath)/pseuds"
                    || path == "\(usernamePath)/profile/pseuds" {
            kind = .pseuds
        } else if path.contains("/gifts") {
            kind = .gifts
        } else if path.contains("/works") {
            kind = .works
        } else if path.contains("/preferences") {
            kind = .preferences
        } else if path == usernamePath {
            kind = .dashboard
        } else {
            kind = .other
        }
        return AO3AuthorWebAction(label: label, url: url, kind: kind)
    }

    private static func metadataValue(in doc: Document, labelContaining needle: String) -> String {
        guard let labels = try? doc.select("dl.meta dt").array() else { return "" }
        for label in labels {
            let text = ((try? label.text()) ?? "").lowercased()
            if text.contains(needle),
               let sibling = try? label.nextElementSibling(),
               sibling.tagName().lowercased() == "dd",
               let value = try? sibling.text() {
                return clean(value)
            }
        }
        return ""
    }

    /// Extracts the numeric AO3 user ID from an already-fetched author page.
    /// Ground truth (otwcode/otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740`):
    /// - `users/show.html.erb`, `pseuds/show.html.erb`, and `profile/show.html.erb`
    ///   render `subscriptions/_form.html.erb` via `users/_header_navigation.html.erb`
    ///   when signed in, carrying hidden `subscription[subscribable_type]="User"`
    ///   and `subscription[subscribable_id]="<user.id>"` (for both Subscribe and
    ///   Unsubscribe).
    /// - `profile/show.html.erb` also prints `<dt>My user ID is:</dt><dd><id></dd>`
    ///   even when signed out.
    private static func parseUserID(from doc: Document) -> Int? {
        if let forms = try? doc.select("form").array() {
            for form in forms {
                let type = (try? form.select("input[name='subscription[subscribable_type]']").first()?.attr("value"))
                    ?? ""
                guard type.trimmingCharacters(in: .whitespacesAndNewlines) == "User" else { continue }
                let rawID = (try? form.select("input[name='subscription[subscribable_id]']").first()?.attr("value"))
                    ?? ""
                let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber), let id = Int(trimmed), id > 0 {
                    return id
                }
            }
        }
        let value = metadataValue(in: doc, labelContaining: "user id")
        let digits = value.filter(\.isNumber)
        guard !digits.isEmpty, let id = Int(digits), id > 0 else { return nil }
        return id
    }

    private static func appendRuns(
        from node: Node,
        bold: Bool,
        italic: Bool,
        link: URL?,
        to runs: inout [AO3RichText.Run]
    ) throws {
        if let text = node as? TextNode {
            runs.append(AO3RichText.Run(
                text: text.getWholeText(),
                isBold: bold,
                isItalic: italic,
                link: link
            ))
            return
        }
        guard let element = node as? Element else { return }
        let tag = element.tagName().lowercased()
        if tag == "br" {
            runs.append(AO3RichText.Run(text: "\n", isBold: bold, isItalic: italic, link: link))
            return
        }
        let nextBold = bold || tag == "strong" || tag == "b"
        let nextItalic = italic || tag == "em" || tag == "i"
        var nextLink = link
        if tag == "a", let candidate = try safeRichTextURL(element.attr("href")) {
            nextLink = candidate
        }
        for child in element.getChildNodes() {
            try appendRuns(
                from: child,
                bold: nextBold,
                italic: nextItalic,
                link: nextLink,
                to: &runs
            )
        }
    }

    private static func normalizedRuns(_ runs: [AO3RichText.Run]) -> [AO3RichText.Run] {
        var result: [AO3RichText.Run] = []
        for run in runs {
            let text = run.text.replacingOccurrences(
                of: "[\\t\\r ]+",
                with: " ",
                options: .regularExpression
            )
            guard !text.isEmpty else { continue }
            if let last = result.last,
               last.isBold == run.isBold,
               last.isItalic == run.isItalic,
               last.link == run.link {
                result[result.count - 1] = AO3RichText.Run(
                    text: last.text + text,
                    isBold: last.isBold,
                    isItalic: last.isItalic,
                    link: last.link
                )
            } else {
                result.append(AO3RichText.Run(
                    text: text,
                    isBold: run.isBold,
                    isItalic: run.isItalic,
                    link: run.link
                ))
            }
        }
        return result
    }

    /// AO3's pagination lists every page number; the largest is the total. Falls
    /// back to `currentPage` when there's no pagination (or it's the only page).
    /// `in` is `Element` (not `Document`) so callers can scope the search to a
    /// sub-region of the page (e.g. comments' `#comments_placeholder`).
    static func paginationTotal(in doc: Element, currentPage: Int) throws -> Int {
        var total = currentPage
        for element in try doc.select("ol.pagination li, nav.pagination a, .pagination li").array() {
            let digits = try element.text().trimmingCharacters(in: .whitespacesAndNewlines)
            if let page = Int(digits), page > total { total = page }
        }
        return total
    }

    /// A stat's numeric value (word count, kudos, hits, …), stripped of commas
    /// and any other non-digit characters. Shared across every parser that reads
    /// `dl.stats dd.<kind>` directly (blurbs, author works/series).
    static func statInt(_ kind: String, in element: Element) -> Int? {
        let text = (try? element.select("dl.stats dd.\(kind)").first()?.text()) ?? ""
        return Int(text.filter(\.isNumber))
    }

    private static func seriesCompletion(from text: String) -> Bool? {
        let value = text.lowercased()
        if value.range(of: #"\byes\b"#, options: .regularExpression) != nil { return true }
        if value.range(of: #"\bno\b"#, options: .regularExpression) != nil { return false }
        if value.contains("in progress") || value.contains("incomplete") { return false }
        return value.contains("complete") ? true : nil
    }

    private static func seriesID(from url: URL) -> Int? {
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let index = parts.firstIndex(of: "series"), index + 1 < parts.count else { return nil }
        return Int(parts[index + 1])
    }

    private static func trailingCount(in text: String) -> Int? {
        guard let range = text.range(of: #"\(([\d,]+)\)\s*$"#, options: .regularExpression) else {
            return nil
        }
        return Int(text[range].filter(\.isNumber))
    }

    private static func absoluteAO3URL(_ value: String) throws -> URL? {
        let value = clean(value)
        guard !value.isEmpty,
              let url = URL(string: value, relativeTo: URL(string: "https://archiveofourown.org"))?.absoluteURL,
              AO3AuthorRoute.isAO3URL(url)
        else { return nil }
        return url
    }

    private static func safeRichTextURL(_ value: String) throws -> URL? {
        let value = clean(value)
        guard !value.isEmpty,
              let url = URL(
                string: value,
                relativeTo: URL(string: "https://archiveofourown.org")
              )?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return url
    }

    private static func clean(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Short-lived HTML cache for author pages. Authentication scope is part of the
/// key, so private/restricted markup fetched with one session cannot be served to
/// a signed-out view or another account after a session change.
actor AO3AuthorPageCache {
    struct Key: Hashable, Sendable {
        let url: URL
        let authenticationScope: String
    }

    static let shared = AO3AuthorPageCache()
    private var entries: ScopedTTLCache<URL, String>

    init(
        ttl: TimeInterval = 5 * 60,
        staleTTL: TimeInterval = 24 * 60 * 60,
        maxEntries: Int = 128
    ) {
        entries = ScopedTTLCache(
            ttl: ttl,
            staleWindow: staleTTL,
            maxEntries: maxEntries
        )
    }

    func value(for key: Key, now: Date = Date()) -> String? {
        entries.fresh(key.url, scope: key.authenticationScope, now: now)
    }

    func staleValue(for key: Key, now: Date = Date()) -> String? {
        entries.stale(key.url, scope: key.authenticationScope, now: now)
    }

    func insert(_ html: String, for key: Key, now: Date = Date()) {
        entries.insert(html, for: key.url, scope: key.authenticationScope, now: now)
    }

    func removeValue(for key: Key) {
        entries.removeValue(for: key.url, scope: key.authenticationScope)
    }

    /// Removes every query/page variant for one auth-scoped endpoint path. Inbox
    /// writes change totals and row state across filters, so invalidating only the
    /// currently visible URL can resurrect stale notifications on navigation.
    func removePages(path: String, authenticationScope: String) {
        entries.removeAll { url, scope in
            scope == authenticationScope && url.path == path
        }
    }

    /// A series was written to: every kept page of it, and of its creator's series list, is no
    /// longer what AO3 has, for any viewer. Kept, they answered for five minutes with the old
    /// title, order and works (T-378).
    func removeSeries(id: Int, creator: String?) {
        let seriesPath = "/series/\(id)"
        let listPrefix = creator.map { "/users/\($0.lowercased())/" }
        entries.removeAll { url, _ in
            let path = url.path.lowercased()
            if path == seriesPath { return true }
            if let listPrefix, path.hasPrefix(listPrefix), path.hasSuffix("/series") { return true }
            return false
        }
    }

    /// One of this account's own works, chapters or drafts was written to: every kept page under
    /// the account's own address (works, series, bookmarks, dashboard, drafts, any pseud, any
    /// viewer) may list what is no longer so. Kept, they answered for five minutes (T-379).
    func removeAuthorPages(username: String) {
        let prefix = "/users/\(username.lowercased())/"
        let dashboard = "/users/\(username.lowercased())"
        entries.removeAll { url, _ in
            let path = url.path.lowercased()
            return path.hasPrefix(prefix) || path == dashboard
        }
    }

    func removeAuthorDashboards(username: String, authenticationScope: String) {
        entries.removeAll { url, scope in
            guard scope == authenticationScope,
                  let route = AO3AuthorRoute(url: url),
                  route.username.localizedCaseInsensitiveCompare(username) == .orderedSame
            else { return false }
            return url.path == route.dashboardURL.path
        }
    }
}
