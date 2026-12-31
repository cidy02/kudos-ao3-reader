import Foundation
import SwiftSoup

/// Format choice for an AO3 download (`docs/html-library/DESIGN.md`, "Format choice";
/// T-674). PHONE TEST BUILD: the part a Library or Work Detail open needs. One paced
/// work-page GET reads the download menu; EPUB wins when the menu lists it and goes
/// through the existing EPUB download; otherwise the menu's HTML link is the one
/// download GET. Both GETs go through `AO3Client`, so the pacer, the 40-per-minute
/// budget, the maintenance hold and the retry rules all apply.
nonisolated enum AO3DownloadPlan {
    /// What the trusted download menu offers.
    enum Menu: Equatable, Sendable {
        case epub(URL)
        case html(URL)
        /// A trusted menu with no usable download (AO3 turned downloads off for it).
        case noDownloads
        /// No trusted menu at all: not a work page this can read.
        case notAMenu
    }

    enum Acquired {
        /// A downloaded EPUB in the temp folder, ready for `replaceEPUB`.
        case epub(URL)
        /// The raw HTML download, already accepted by `AO3DownloadGuard`.
        case html(Data, updatedAt: Int64)
    }

    enum PlanError: LocalizedError, Equatable {
        case downloadsOff
        case notAWorkPage
        /// AO3 sent its sign-in page: the work is for registered users.
        case loginRequired
        case refused(AO3DownloadGuard.Failure)
        /// Update asked for the EPUB only, and the menu offers HTML alone.
        case epubNotOffered
        /// Update asked for the EPUB of a work for registered users.
        case epubNeedsSignIn

        var errorDescription: String? {
            switch self {
            case .downloadsOff:
                "AO3 isn't offering a download for this work right now."
            case .notAWorkPage:
                "AO3 didn't send this work's page. If the work is for registered users, sign in and try again."
            case .loginRequired:
                "This work is for registered AO3 users. Sign in and try again."
            case .refused:
                "AO3's download didn't look like this work, so nothing was saved."
            case .epubNotOffered:
                "AO3 offers only an HTML download of this work right now, so your EPUB wasn't updated."
            case .epubNeedsSignIn:
                "AO3 sends this work's EPUB only to signed-in readers, and the app can't fetch EPUBs "
                    + "signed in yet, so your EPUB wasn't updated."
            }
        }
    }

    static let archiveHost = "archiveofourown.org"

    /// When AO3 last refused an EPUB its menu listed (EPUB off answers /404). For a
    /// while after, a menu that also lists HTML goes straight to it: the EPUB GET would
    /// only cost AO3 two more requests to fail again.
    @MainActor static var epubRefusedAt: Date?
    /// The first work whose listed EPUB AO3 refused: a refusal for one work may be that
    /// work's alone, so the memory starts only when a second work is refused too.
    @MainActor static var epubRefusedWorkID: Int?
    /// Short, so an EPUB is tried again soon after AO3 starts serving them again.
    static let epubRefusalMemory: TimeInterval = 15 * 60

    @MainActor static var epubLikelyRefused: Bool {
        epubRefusedAt.map { Date().timeIntervalSince($0) < epubRefusalMemory } ?? false
    }

    /// Reads the download menu from a work or chapter page. Only the
    /// `ul.work.navigation.actions` under `div.work` and outside `#workskin` and
    /// `#chapters` counts: chapter text may carry a copy of the same classes and links
    /// (`AO3_HTML_DOWNLOAD_FACTS.md`). The download list is `li.download > ul`; the
    /// chapter index (`ul#chapter_index`) is not read. A link is used only when it is
    /// this work's `/downloads/<id>/<name>.<ext>?updated_at=<digits>` on the archive.
    static func readMenu(html: String, workID: Int) -> Menu {
        readMenuLinks(html: html, workID: workID).menu
    }

    /// `readMenu`, plus the HTML link when the menu also lists one, so a failed
    /// EPUB download can fall back to it.
    static func readMenuLinks(html: String, workID: Int) -> (menu: Menu, htmlLink: URL?) {
        guard let document = try? SwiftSoup.parse(html, "https://\(archiveHost)/"),
              let candidates = try? document.select("div.work ul.work.navigation.actions").array()
        else { return (.notAMenu, nil) }
        guard let menu = candidates.first(where: { !isInsideWorkText($0) }) else { return (.notAMenu, nil) }

        var epubLink: URL?
        var htmlLink: URL?
        let downloadItems = menu.children().array().filter { $0.tagName() == "li" && $0.hasClass("download") }
        for item in downloadItems {
            for list in item.children().array() where list.tagName() == "ul" {
                for anchor in (try? list.select("a[href]").array()) ?? [] {
                    guard let href = try? anchor.absUrl("href"), let url = URL(string: href) else { continue }
                    switch downloadFormat(of: url, workID: workID) {
                    case "epub": epubLink = epubLink ?? url
                    case "html": htmlLink = htmlLink ?? url
                    default: continue
                    }
                }
            }
        }
        if let epubLink { return (.epub(epubLink), htmlLink) }
        if let htmlLink { return (.html(htmlLink), htmlLink) }
        return (.noDownloads, nil)
    }

    /// The rating from the trusted `dl.work.meta.group` outside `#workskin` and
    /// `#chapters` (DESIGN.md: never from the file, never from the row). Blank when
    /// that block has no rating: undetermined, which hides an AO3 work.
    static func readTrustedRating(html: String) -> String {
        guard let document = try? SwiftSoup.parse(html, "https://\(archiveHost)/"),
              let groups = try? document.select("div.work dl.work.meta.group").array(),
              let group = groups.first(where: { !isInsideWorkText($0) })
        else { return "" }
        for dd in group.children().array() where dd.tagName() == "dd" && dd.hasClass("rating") {
            let tags = (try? dd.select("a.tag").array()) ?? []
            return tags.compactMap { try? $0.text().trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
        }
        return ""
    }

    private static func isInsideWorkText(_ element: Element) -> Bool {
        var node = element.parent()
        while let current = node {
            let id = current.id()
            if id == "workskin" || id == "chapters" { return true }
            node = current.parent()
        }
        return false
    }

    /// "epub" or "html" when `url` is this work's download link on the archive.
    static func downloadFormat(of url: URL, workID: Int) -> String? {
        guard url.scheme == "https", url.host?.lowercased() == archiveHost,
              url.port == nil, url.user == nil, url.password == nil else { return nil }
        let segments = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 4, segments[0].isEmpty, segments[1] == "downloads",
              segments[2] == Substring(String(workID)) else { return nil }
        guard let file = String(segments[3]).removingPercentEncoding, !file.contains("/") else { return nil }
        let parts = file.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, let ext = parts.last, ext == "epub" || ext == "html",
              !parts.dropLast().joined(separator: ".").isEmpty else { return nil }
        guard let updated = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "updated_at" })?.value,
            !updated.isEmpty, updated.allSatisfy({ $0 >= "0" && $0 <= "9" })
        else { return nil }
        return String(ext)
    }

    /// True when the final URL after redirects is still this work's page or one of
    /// its chapters. A login page, another work or the 404 page is not a menu.
    static func isThisWorksPage(_ url: URL?, workID: Int) -> Bool {
        guard let url, url.host?.lowercased() == archiveHost else { return false }
        let segments = url.path.split(separator: "/").map(String.init)
        guard segments.count >= 2, segments[0] == "works", segments[1] == String(workID) else { return false }
        return segments.count == 2 || (segments.count == 4 && segments[2] == "chapters")
    }

    /// AO3's sign-in page, where a restricted work sends an anonymous visitor.
    static func isLoginPage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.host?.lowercased() == archiveHost else { return false }
        return url.path == "/users/login" || url.path == "/users/login/"
    }

    static func workPageURL(workID: Int) -> URL? {
        URL(string: "https://\(archiveHost)/works/\(workID)?view_adult=true")
    }

    /// The chapter page a redirect landed on, with `view_adult=true`, when that page
    /// is one of this work's chapters and was reached without it. Nil otherwise.
    static func adultRepeatURL(after finalURL: URL?, workID: Int) -> URL? {
        guard let finalURL, isThisWorksPage(finalURL, workID: workID),
              finalURL.pathComponents.count == 5,
              var components = URLComponents(url: finalURL, resolvingAgainstBaseURL: false)
        else { return nil }
        let items = components.queryItems ?? []
        guard !items.contains(where: { $0.name == "view_adult" && $0.value == "true" }) else { return nil }
        components.queryItems = [URLQueryItem(name: "view_adult", value: "true")]
        components.fragment = nil
        return components.url
    }

    typealias WorkPageFetch = @Sendable (_ url: URL, _ request: URLRequest?) async throws
        -> (html: String, finalURL: URL?)
    typealias HTMLDownload = @Sendable (_ url: URL, _ workID: Int, _ request: URLRequest?) async throws
        -> (data: Data, assessment: AO3DownloadGuard.Assessment)
    typealias EPUBDownload = @Sendable (_ workID: Int) async throws -> URL

    /// The GETs a plan makes, as the callers pass them on. `live` asks AO3; a test gives its
    /// own, so the whole download path runs without reaching it.
    struct Requests {
        var workPage: WorkPageFetch?
        var html: HTMLDownload?
        var epub: EPUBDownload?

        static var live: Requests { Requests() }
    }

    /// What one work-page GET showed: its trusted menu and rating, and where it landed.
    private struct FetchedMenu {
        var menu: Menu
        var htmlLink: URL?
        var finalURL: URL?
        var rating: String
    }

    /// The work-page GET, then at most one download GET. Signed in, both carry the
    /// session, so a restricted work works; signed out, both are anonymous. A trusted
    /// menu means the work is on AO3; the caller may record that.
    @MainActor
    static func acquire(
        workID: Int,
        auth: AO3AuthService? = nil,
        fetchWorkPage: WorkPageFetch? = nil,
        downloadHTML: HTMLDownload? = nil,
        downloadEPUB: EPUBDownload? = nil,
        epubOnly: Bool = false,
        prefersHTML: Bool = false,
        onTrustedRating: ((String) -> Void)? = nil,
        stillAllowed: () -> Bool = { true }
    ) async throws -> Acquired {
        let workPageRequest = auth.flatMap { auth in
            URL(string: "https://\(archiveHost)/works/\(workID)").flatMap { try? auth.authenticatedRequest(for: $0) }
        }
        // Signing out (or in as someone else) mid-download ends it: the next GET would
        // go out without the session and report a restricted work as an expired one.
        let generation = auth?.sessionGeneration
        func requireSameSession() throws {
            if let auth, auth.sessionGeneration != generation { throw CancellationError() }
        }
        func fetchMenu(_ url: URL) async throws -> FetchedMenu {
            let page = if let fetchWorkPage {
                try await fetchWorkPage(url, workPageRequest)
            } else {
                try await AO3Client.shared.workPageForDownload(url: url, request: workPageRequest)
            }
            try Task.checkCancellation()
            try requireSameSession()
            guard isThisWorksPage(page.finalURL, workID: workID) else {
                throw isLoginPage(page.finalURL) ? PlanError.loginRequired : PlanError.notAWorkPage
            }
            // A work page with a long first chapter can run to megabytes; parse it off
            // the main actor.
            let html = page.html
            let read = await Task.detached(priority: .userInitiated) {
                (readMenuLinks(html: html, workID: workID), readTrustedRating(html: html))
            }.value
            try Task.checkCancellation()
            return FetchedMenu(
                menu: read.0.menu, htmlLink: read.0.htmlLink, finalURL: page.finalURL, rating: read.1
            )
        }
        func fetchHTML(_ link: URL) async throws -> Acquired {
            try requireSameSession()
            let downloadRequest = auth.flatMap { try? $0.authenticatedRequest(for: link) }
            let result = if let downloadHTML {
                try await downloadHTML(link, workID, downloadRequest)
            } else {
                try await AO3Client.shared.downloadHTML(from: link, workID: workID, request: downloadRequest)
            }
            try requireSameSession()
            if let failure = result.assessment.failure { throw PlanError.refused(failure) }
            return .html(result.data, updatedAt: result.assessment.downloadUpdatedAt ?? 0)
        }

        // DESIGN.md: the work page with `view_adult=true`, no `view_full_work`. A
        // chaptered work redirects to its first chapter, and the menu is read there.
        guard let workPageURL = workPageURL(workID: workID) else { throw PlanError.notAWorkPage }
        let first = try await fetchMenu(workPageURL)
        var (menu, htmlLink, rating) = (first.menu, first.htmlLink, first.rating)
        // Signed in, an adult work can land on the chapter's adult notice when the
        // redirect drops `view_adult`. One more counted GET repeats it on that
        // chapter URL only.
        if menu == .notAMenu, let hop = adultRepeatURL(after: first.finalURL, workID: workID) {
            let repeated = try await fetchMenu(hop)
            (menu, htmlLink, rating) = (repeated.menu, repeated.htmlLink, repeated.rating)
        }
        // A trusted menu means a verified work page: its rating is the one to keep.
        if menu != .notAMenu {
            AO3LearnedRatings.shared.note(rating, forWorkID: workID)
            onTrustedRating?(rating)
        }
        // A verified rating that now hides the work stops before its download GET.
        if !stillAllowed() { throw CancellationError() }
        switch menu {
        case .notAMenu:
            throw PlanError.notAWorkPage
        case .noDownloads:
            throw PlanError.downloadsOff
        case .epub:
            // Updating an HTML copy stays HTML: an EPUB beside it would start the reader
            // over at its own (empty) place.
            if prefersHTML, let htmlLink { return try await fetchHTML(htmlLink) }
            if epubLikelyRefused, downloadEPUB == nil {
                if epubOnly, htmlLink != nil { throw PlanError.epubNotOffered }
                if let htmlLink { return try await fetchHTML(htmlLink) }
            }
            do {
                let temp = if let downloadEPUB {
                    try await downloadEPUB(workID)
                } else {
                    try await AO3Client.shared.downloadEPUB(workID: workID)
                }
                if downloadEPUB == nil {
                    epubRefusedAt = nil
                    epubRefusedWorkID = nil
                }
                return .epub(temp)
            } catch {
                // EPUB off answers /404; another refusal may be this work's alone.
                if downloadEPUB == nil, (error as? AO3Error) == .notFound {
                    if let first = epubRefusedWorkID, first != workID {
                        epubRefusedAt = Date()
                    } else {
                        epubRefusedWorkID = workID
                    }
                }
                // Update replaces an EPUB with an EPUB: no HTML GET it would throw away.
                // An EPUB AO3 lists but won't send (EPUB off) means only HTML is offered.
                if epubOnly {
                    if htmlLink != nil, Self.mayFallBackToHTML(after: error) { throw PlanError.epubNotOffered }
                    // The EPUB link goes without the session, so a restricted work's
                    // EPUB can't be updated signed in; the session hasn't expired.
                    if auth != nil, (error as? AO3Error) == .authenticationRequired {
                        throw PlanError.epubNeedsSignIn
                    }
                    throw error
                }
                // AO3 may list EPUB and still refuse it (EPUB downloads off since
                // 2026-12-04 answer with a redirect to /404). One HTML GET then.
                // The EPUB GET carries no session, so a signed-in reader's restricted
                // work gets the sign-in page there; the HTML GET carries the session.
                let signedInRefusal = auth != nil && (error as? AO3Error) == .authenticationRequired
                guard let htmlLink, Self.mayFallBackToHTML(after: error) || signedInRefusal else { throw error }
                return try await fetchHTML(htmlLink)
            }
        case let .html(link):
            guard !epubOnly else { throw PlanError.epubNotOffered }
            return try await fetchHTML(link)
        }
    }

    /// Only when AO3 answered that the EPUB is not there (EPUB off answers with a
    /// redirect to /404). A 5xx, timeout, 429, 403 or cancel stops: trying another
    /// format would only send AO3 more requests while it is struggling.
    nonisolated static func mayFallBackToHTML(after error: Error) -> Bool {
        switch error as? AO3Error {
        case .notFound, .http: return true
        default: return false
        }
    }
}
