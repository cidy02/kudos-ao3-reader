import Foundation
import SwiftSoup

/// Comment reading: URL builders, fetchers, and SwiftSoup parsers for AO3's
/// comment threads. Markup ground truth (verified live 2026-07-09) is documented
/// in `docs/ai/COMMENTS_HANDOFF.md`; every selector below traces to it.
///
/// Networking respect: fetches ride the client's existing paced/coalesced/
/// retried GET pipeline (`getHTML`) or the authenticated equivalent — one page
/// per explicit user action, no background refresh, no per-chapter fan-out.
extension AO3Client {

    // MARK: URLs

    /// The comments page for a whole work (AO3's "Entire Work + comments" view;
    /// multichapter works 302 to chapter 1 without `view_full_work=true`) or, when
    /// `chapterID` is given, for that single chapter. `view_adult` mirrors the
    /// existing works loaders so adult works resolve without the interstitial.
    static func commentsPageURL(workID: Int, chapterID: Int? = nil, page: Int = 1) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "archiveofourown.org"
        if let chapterID {
            components.path = "/works/\(workID)/chapters/\(chapterID)"
        } else {
            components.path = "/works/\(workID)"
        }
        var items = [
            URLQueryItem(name: "show_comments", value: "true"),
            URLQueryItem(name: "view_adult", value: "true")
        ]
        if chapterID == nil {
            items.append(URLQueryItem(name: "view_full_work", value: "true"))
        }
        if page > 1 { items.append(URLQueryItem(name: "page", value: String(page))) }
        components.queryItems = items
        return components.url!
    }

    static func chapterIndexURL(workID: Int) -> URL {
        URL(string: "https://archiveofourown.org/works/\(workID)/navigate")!
    }

    /// AO3's standalone view for one comment and its descendants. Replies expose
    /// AO3's own Parent Thread link here, which lets Inbox resolve the correct
    /// root without scanning work/chapter pagination.
    static func commentThreadURL(commentID: Int) -> URL {
        URL(string: "https://archiveofourown.org/comments/\(commentID)")!
    }

    // MARK: Fetchers

    /// One page of comments. Pass an authenticated `request` (built by
    /// `AO3AuthService.authenticatedRequest`) when signed in so AO3 renders the
    /// session's own Edit/Delete actions and restricted works resolve; the plain
    /// URL path serves signed-out browsing of public works.
    func commentsPage(
        workID: Int, chapterID: Int? = nil, page: Int = 1, request: URLRequest? = nil
    ) async throws -> AO3CommentsPage {
        let url = Self.commentsPageURL(workID: workID, chapterID: chapterID, page: page)
        let html: String
        if var request {
            request.url = url
            html = try await authenticatedPageHTML(for: request)
        } else {
            html = try await getHTML(url)
        }
        return try Self.parseCommentsPage(html, page: page)
    }

    /// The work's chapter index (one small `/navigate` page; cache at the caller).
    func chapterIndex(workID: Int, request: URLRequest? = nil) async throws -> [AO3ChapterRef] {
        let url = Self.chapterIndexURL(workID: workID)
        let html: String
        if var request {
            request.url = url
            html = try await authenticatedPageHTML(for: request)
        } else {
            html = try await getHTML(url)
        }
        return try Self.parseChapterIndex(html)
    }

    /// One explicit, paced standalone-thread GET. Inbox may follow this with one
    /// Parent Thread GET when AO3 says the notification is a reply; it never
    /// walks comment pagination or fans out across a work.
    func commentThreadPage(
        commentID: Int, request: URLRequest? = nil
    ) async throws -> AO3CommentsPage {
        let url = Self.commentThreadURL(commentID: commentID)
        let html: String
        if var request {
            request.url = url
            html = try await authenticatedPageHTML(for: request)
        } else {
            html = try await getHTML(url)
        }
        return try Self.parseStandaloneCommentThread(html)
    }

    // MARK: Parsers

    /// Parses a `show_comments=true` page: the thread list inside
    /// `#comments_placeholder`, its pagination, and (opportunistically) the work's
    /// total comment count from the stats block.
    static func parseCommentsPage(_ html: String, page: Int) throws -> AO3CommentsPage {
        let doc = try SwiftSoup.parse(html)
        try throwIfCommentsLoginPage(doc)
        var result = AO3CommentsPage(currentPage: page, totalPages: page)
        result.workAuthorIdentities = try parseCommentsWorkAuthors(doc)
        result.workAuthors = result.workAuthorIdentities.map(\.displayName)
        result.workContext = parseCommentsWorkContext(doc)

        guard let placeholder = try doc.select("#comments_placeholder").first() else {
            throw AO3Error.parse
        }

        // otwarchive always emits this direct top-level list, including when it
        // is empty. A descendant-only thread is a fragment/drift, not proof that
        // the page has zero comments.
        guard let topThread = placeholder.children().array().first(where: {
            $0.tagName() == "ol" && $0.hasClass("thread")
        }) else { throw AO3Error.parse }
        result.comments = try parseThread(topThread)
        if result.comments.isEmpty, !topThread.children().array().isEmpty {
            throw AO3Error.parse
        }

        // Pagination footer inside the comments region (same markup as search).
        result.totalPages = try paginationTotal(in: placeholder, currentPage: result.totalPages)

        result.totalComments = try? parseTotalComments(doc)
        return result
    }

    /// One fetch, all of it: a work or chapter page fetched for its comments also
    /// carries the work meta block, so its rating, fandoms and chapter count come
    /// from the same response instead of a second request for the work page. Only
    /// read when the block is present; a page without it (a standalone thread, a
    /// changed layout) returns nil and the caller's existing fallback applies.
    /// Reuses the page already parsed for the comments: only the work header (the
    /// meta block and the preface) is handed to the work-page parser, so a long
    /// `view_full_work` page is not parsed a second time in full.
    static func parseCommentsWorkContext(_ doc: Document) -> AO3CommentsWorkContext? {
        guard let meta = try? doc.select("dl.work.meta").first(),
              let metaHTML = try? meta.outerHtml()
        else { return nil }
        let prefaceHTML = (try? doc.select("#workskin .preface, .preface.group").first()?.outerHtml()) ?? ""
        let header = "<html><body><div id=\"main\">\(metaHTML)<div id=\"workskin\">"
            + "\(prefaceHTML)</div></div></body></html>"
        guard let metadata = try? parseWorkMetadata(from: header) else { return nil }
        let context = AO3CommentsWorkContext(metadata: metadata)
        let hasSummary = !context.fandoms.isEmpty || !context.rating.isEmpty || !context.chapters.isEmpty
        return hasSummary ? context : nil
    }

    /// Work and chapter comment pages retain the canonical work preface above
    /// `#comments_placeholder`. Read only that h3 byline so comment-author links
    /// (h4) and unrelated blurbs cannot be mistaken for work creators.
    private static func parseCommentsWorkAuthors(
        _ doc: Document
    ) throws -> [AO3AuthorIdentity] {
        let selectors = [
            "#workskin > .preface h3.byline",
            "#workskin .preface h3.byline",
            "#main > .preface h3.byline",
            "h3.byline.heading"
        ]
        for selector in selectors {
            guard let byline = try doc.select(selector).first() else { continue }
            let identities = try byline.select("a[rel=author]").array().compactMap { link in
                try AO3AuthorIdentity(displayName: link.text(), href: link.attr("href"))
            }
            if !identities.isEmpty { return identities }
        }
        return []
    }

    /// Parses `/comments/<id>`, whose top-level `ol.thread` is not wrapped in
    /// `#comments_placeholder` like a work/chapter comments page. Fail closed if
    /// AO3 no longer renders a real thread so Inbox cannot claim it focused one.
    static func parseStandaloneCommentThread(_ html: String) throws -> AO3CommentsPage {
        let doc = try SwiftSoup.parse(html)
        guard let topThread = try doc.select("#main > ol.thread, main > ol.thread, ol.thread").first()
        else { throw AO3Error.parse }
        let comments = try parseThread(topThread)
        guard !comments.isEmpty else { throw AO3Error.parse }
        return AO3CommentsPage(comments: comments, currentPage: 1, totalPages: 1)
    }

    /// AO3 renders a notice inside the actual comment form when a successful
    /// post may not appear in the visible thread (moderation or anonymous
    /// creator posting). Structural rather than English-text matching keeps the
    /// signal valid across localization and wording changes. Both top-level and
    /// focused-reply placeholders use `form#comment_for_<commentable>`.
    static func commentFormMayHidePostedComment(_ html: String, commentableID: Int) -> Bool {
        guard let doc = try? SwiftSoup.parse(html) else { return false }
        return (try? doc.select(
            "#add_comment_placeholder form#comment_for_\(commentableID) p.notice, "
                + "#add_comment_reply_placeholder_\(commentableID) "
                + "form#comment_for_\(commentableID) p.notice"
        ).first()) != nil
    }

    /// The work-level comment total from the page's stats (`dl.stats dd.comments`).
    private static func parseTotalComments(_ doc: Document) throws -> Int? {
        guard let dd = try doc.select("dl.stats dd.comments").first() else { return nil }
        let digits = try dd.text().filter(\.isNumber)
        return Int(digits)
    }

    /// Walks one `ol.thread`. AO3's structure: a comment `li` (`li.comment` with
    /// `id=comment_<id>`), then — when it has replies — a *sibling* wrapper `li`
    /// (no id) containing a nested `ol.thread`. So a wrapper's parsed comments
    /// attach as replies of the immediately preceding comment.
    ///
    /// `parentID` is the enclosing comment this list is nested under (nil at
    /// the top level) — carried through purely so a deep-thread cutoff node
    /// (below) can derive a stable identity from it; ordinary comment parsing
    /// ignores it.
    private static func parseThread(_ thread: Element, parentID: Int? = nil) throws -> [AO3Comment] {
        var comments: [AO3Comment] = []
        for li in thread.children().array() where li.tagName() == "li" {
            // Prefer the immediately preceding sibling within this same list
            // when one exists (matches the wrapper-attachment rule below);
            // otherwise fall back to the list's own enclosing parent — a
            // cutoff node is typically the sole entry of the nested list it
            // replaces.
            let effectiveParentID = comments.last?.id ?? parentID
            if let cutoff = try parseThreadCutoff(li, parentID: effectiveParentID) {
                comments.append(cutoff)
            } else if li.hasClass("comment"), let comment = try parseComment(li) {
                comments.append(comment)
            } else if let nested = try li.select("ol.thread").first(), !comments.isEmpty {
                let lastID = comments[comments.count - 1].id
                comments[comments.count - 1].replies += try parseThread(nested, parentID: lastID)
            }
        }
        return comments
    }

    /// AO3's own deep-thread cutoff (CAA-7, `docs/COMMENTS_AO3_API_AUDIT.md`):
    /// once a thread nests 5+ levels deep with more than one child, otwarchive
    /// stops rendering the subtree and substitutes
    /// `<li class="comment"><p>(<a href="/comments/<id>">N more comments in
    /// this thread</a>)</p></li>` — no `id`, no `role` attribute. Detected
    /// BEFORE `parseComment`'s generic id-less fallback so it never collapses
    /// into the shared "(This comment couldn't be read.)" tombstone (whose
    /// fallback id hashes the empty id attribute, colliding every such node on
    /// a page onto the same identity). Structurally distinct from a deleted-
    /// comment tombstone, which keeps its own real `comment_<id>`.
    private static func parseThreadCutoff(_ li: Element, parentID: Int?) throws -> AO3Comment? {
        guard li.hasClass("comment"), li.id().isEmpty, !li.hasAttr("role") else { return nil }
        let children = li.children().array()
        guard children.count == 1, let paragraph = children.first, paragraph.tagName() == "p" else {
            return nil
        }
        let anchors = try paragraph.select("a").array()
        guard anchors.count == 1, let link = anchors.first else { return nil }
        let href = try link.attr("href")
        guard href.hasPrefix("/comments/"),
              let last = href.split(separator: "/").last, Int(last) != nil
        else { return nil }

        var cutoff = AO3Comment(
            id: cutoffCommentID(parentID: parentID, href: href), author: "", isGuest: false
        )
        cutoff.isThreadCutoff = true
        cutoff.cutoffThreadPath = href
        let digits = try link.text().prefix { $0.isNumber }
        cutoff.cutoffCount = Int(digits)
        return cutoff
    }

    /// A stable negative id for a deep-thread cutoff node, salted with both its
    /// enclosing parent's id and its own continuation link — never a hash of
    /// the (always-empty, for this shape) id attribute alone — so two
    /// independent cutoffs on the same page never collide as SwiftUI row
    /// identity the way the generic id-less fallback did.
    private static func cutoffCommentID(parentID: Int?, href: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "cutoff:\(parentID.map(String.init) ?? "root"):\(href)".utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let magnitude = Int(truncatingIfNeeded: hash & UInt64(Int.max))
        return -max(1, magnitude)
    }

    /// One `li.comment`. Degrades to a tombstone (never drops the node) when the
    /// `li` carries no parseable id, so future markup drift can't crash — and,
    /// same as the deleted-comment case below, can't silently graft this
    /// comment's replies onto an unrelated preceding sibling either.
    ///
    /// A deleted comment whose replies survive keeps its id but renders ONLY
    /// `<p>(Previous comment deleted.)</p>` — no byline, body, or actions
    /// (verified live 2026-07-10). That parses as a tombstone (`isDeleted`),
    /// not nil: dropping the node would graft its replies onto the preceding
    /// sibling, since `parseThread` attaches a reply wrapper to the last
    /// comment it appended.
    private static func parseComment(_ li: Element) throws -> AO3Comment? {
        let idAttr = li.id() // "comment_1252794206"
        guard idAttr.hasPrefix("comment_"), let id = Int(idAttr.dropFirst("comment_".count)) else {
            // Same "keep the node" reasoning as the missing-byline tombstone
            // below, just for a different trigger: an id AO3 markup drift made
            // unparseable. A stable, clearly-non-AO3 sentinel id (negative —
            // real AO3 ids are always positive) keeps this comment addressable
            // without colliding with a real one.
            var placeholder = AO3Comment(id: unparseableCommentID(idAttr), author: "", isGuest: false)
            placeholder.isDeleted = true
            placeholder.bodyText = "(This comment couldn't be read.)"
            return placeholder
        }
        var comment = AO3Comment(id: id, author: "", isGuest: false)

        guard let byline = try li.select("h4.heading.byline").first() else {
            comment.isDeleted = true
            // AO3's own placeholder wording ("(Previous comment deleted.)"),
            // kept verbatim so the tombstone reads exactly like the site.
            comment.bodyText = try li.text().trimmingCharacters(in: .whitespacesAndNewlines)
            return comment
        }

        if let userLink = try byline.select("a[href^=/users/]").first() {
            comment.author = try userLink.text()
            comment.userPath = try userLink.attr("href")
        } else {
            let role = (try? byline.select("span.role").first()?.text()) ?? ""
            comment.isGuest = role.localizedCaseInsensitiveContains("guest")
            let fullByline = try byline.text()
            if !comment.isGuest,
               fullByline.localizedCaseInsensitiveContains("anonymous creator") {
                comment.author = "Anonymous Creator"
                comment.isAnonymousCreator = true
            } else {
                // Guest byline: `<span>Name</span><span class="role"> (Guest)</span>`.
                comment.isGuest = true
                comment.author = try byline.children().array()
                    .first(where: { $0.tagName() == "span" && !$0.hasClass("role")
                        && !$0.hasClass("parent") && !$0.hasClass("posted") })
                    .map { try $0.text() } ?? "Guest"
            }
        }
        if let chapterLink = try byline.select("span.parent a[href*=/chapters/]").first() {
            comment.chapterLabel = try chapterLink.text()
            let href = try chapterLink.attr("href")
            if let last = href.split(separator: "/").last { comment.chapterID = Int(last) }
        }
        if let posted = try byline.select("span.posted.datetime").first() {
            comment.postedText = try posted.text()
            comment.postedAt = AO3CommentTimestamp.parse(comment.postedText)
        }
        // AO3 includes the user icon in the comment itself. Use only that URL —
        // never follow the profile link or issue a separate discovery request.
        // Accounts with no uploaded icon get AO3's own logo, which `avatarURL`
        // rejects so the app's generic placeholder shows instead.
        if !comment.isGuest, let icon = try li.select("div.icon img.icon[src]").first() {
            comment.avatarURL = AO3Comment.avatarURL(forIconSource: try icon.attr("src"))
        }

        // Body: this comment's own blockquote. Replies are structurally siblings
        // (not descendants), so the direct child is unambiguous.
        if let body = li.children().array().first(where: { $0.tagName() == "blockquote" }) {
            let paragraphs = try body.select("p").array()
            if paragraphs.isEmpty {
                comment.bodyText = try body.text()
            } else {
                comment.bodyText = try paragraphs.map { try $0.text() }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n\n")
            }
        }

        // Actions: expose exactly what AO3 rendered for this session, nothing
        // more. Prefer the comment's own navigation list; fall back to any
        // `ul.actions` that is a direct structural action bar for this li.
        let actionLists = try li.select("ul[id^=navigation_for_comment_], ul.actions")
        if let actions = actionLists.first() {
            for link in try actions.select("a").array() {
                let label = try link.text()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                let href = try link.attr("href")
                applyAction(label: label, href: href, to: &comment)
            }
        }

        return comment
    }

    /// A stable negative id for a comment `li` whose id attribute didn't match
    /// AO3's `comment_<digits>` shape. Negative so it can never collide with a
    /// real (always-positive) AO3 comment id.
    private static func unparseableCommentID(_ idAttr: String) -> Int {
        // Swift's `hashValue` has a random seed per process, so it cannot back a
        // stable SwiftUI identity across a reload. FNV-1a is deterministic and
        // the positive range conversion avoids both `Int.min` negation and real
        // (positive) AO3 ids.
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in idAttr.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let magnitude = Int(truncatingIfNeeded: hash & UInt64(Int.max))
        return -max(1, magnitude)
    }

    private static func applyAction(label: String, href: String, to comment: inout AO3Comment) {
        // Prefer href for Reply: full-work comment pages sometimes differ in
        // label whitespace / remote markup, but always use add_comment_reply.
        if label == "reply" || href.contains("add_comment_reply") {
            comment.canReply = true
            return
        }
        switch label {
        case "edit": comment.editPath = href
        case "delete": comment.deletePath = href
        case "thread": comment.threadPath = href
        case "parent thread": comment.parentThreadPath = href
        default: break
        }
    }

    /// Parses `/works/<id>/navigate`: `ol.chapter.index.group > li > a` with the
    /// text "N. Title", the chapter id in the href, and `span.datetime`
    /// (`(YYYY-MM-DD)`, from `chapter.published_at.to_date`).
    static func parseChapterIndex(_ html: String) throws -> [AO3ChapterRef] {
        let doc = try SwiftSoup.parse(html)
        try throwIfCommentsLoginPage(doc)
        guard let index = try doc.select("ol.chapter.index").first() else {
            throw AO3Error.parse
        }
        var chapters: [AO3ChapterRef] = []
        let rows = try index.select("li").array()
        for li in rows {
            guard let link = try li.select("a[href*=/chapters/]").first() else { continue }
            let href = try link.attr("href")
            guard let last = href.split(separator: "/").last, let id = Int(last) else { continue }

            let text = try link.text()
            var position = chapters.count + 1
            var title = text
            if let dot = text.firstIndex(of: "."), let number = Int(text[text.startIndex..<dot]) {
                position = number
                title = text[text.index(dot, offsetBy: 1)...]
                    .trimmingCharacters(in: .whitespaces)
            }
            var chapter = AO3ChapterRef(id: id, position: position, title: title)
            if let date = try li.select("span.datetime").first() {
                chapter.dateText = try date.text()
                    .trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            }
            chapters.append(chapter)
        }
        if !rows.isEmpty, chapters.isEmpty { throw AO3Error.parse }
        return chapters
    }

    /// Anonymous restricted-work redirects arrive as the full AO3 login page,
    /// because the anonymous GET pipeline intentionally discards the final URL.
    /// Match the real main login form, not the global signed-out header controls.
    private static func throwIfCommentsLoginPage(_ doc: Document) throws {
        guard let form = try doc.select("#main form#new_user").first() else { return }
        if try form.select("#user_login, input[name='user[login]']").first() != nil {
            throw AO3Error.authenticationRequired
        }
    }
}
