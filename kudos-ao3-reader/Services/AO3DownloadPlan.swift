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
        case refused(AO3DownloadGuard.Failure)

        var errorDescription: String? {
            switch self {
            case .downloadsOff:
                "AO3 isn't offering a download for this work right now."
            case .notAWorkPage:
                "AO3 didn't send this work's page. If the work is for registered users, sign in and try again."
            case .refused:
                "AO3's download didn't look like this work, so nothing was saved."
            }
        }
    }

    static let archiveHost = "archiveofourown.org"

    /// Reads the download menu from a work or chapter page. Only the
    /// `ul.work.navigation.actions` under `div.work` and outside `#workskin` and
    /// `#chapters` counts: chapter text may carry a copy of the same classes and links
    /// (`AO3_HTML_DOWNLOAD_FACTS.md`). The download list is `li.download > ul`; the
    /// chapter index (`ul#chapter_index`) is not read. A link is used only when it is
    /// this work's `/downloads/<id>/<name>.<ext>?updated_at=<digits>` on the archive.
    static func readMenu(html: String, workID: Int) -> Menu {
        guard let document = try? SwiftSoup.parse(html, "https://\(archiveHost)/"),
              let candidates = try? document.select("div.work ul.work.navigation.actions").array()
        else { return .notAMenu }
        guard let menu = candidates.first(where: { !isInsideWorkText($0) }) else { return .notAMenu }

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
        if let epubLink { return .epub(epubLink) }
        if let htmlLink { return .html(htmlLink) }
        return .noDownloads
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

    typealias WorkPageFetch = @Sendable (_ workID: Int, _ request: URLRequest?) async throws
        -> (html: String, finalURL: URL?)
    typealias HTMLDownload = @Sendable (_ url: URL, _ workID: Int, _ request: URLRequest?) async throws
        -> (data: Data, assessment: AO3DownloadGuard.Assessment)
    typealias EPUBDownload = @Sendable (_ workID: Int) async throws -> URL

    /// The work-page GET, then at most one download GET. Signed in, both carry the
    /// session, so a restricted work works; signed out, both are anonymous. A trusted
    /// menu means the work is on AO3; the caller may record that.
    @MainActor
    static func acquire(
        workID: Int,
        auth: AO3AuthService? = nil,
        fetchWorkPage: WorkPageFetch? = nil,
        downloadHTML: HTMLDownload? = nil,
        downloadEPUB: EPUBDownload? = nil
    ) async throws -> Acquired {
        let workPageRequest = auth.flatMap { auth in
            URL(string: "https://\(archiveHost)/works/\(workID)").flatMap { try? auth.authenticatedRequest(for: $0) }
        }
        let page = if let fetchWorkPage {
            try await fetchWorkPage(workID, workPageRequest)
        } else {
            try await AO3Client.shared.workPageForDownload(workID: workID, request: workPageRequest)
        }
        try Task.checkCancellation()
        guard isThisWorksPage(page.finalURL, workID: workID) else { throw PlanError.notAWorkPage }

        // A full-work page can run to megabytes; parse it off the main actor.
        let html = page.html
        let menu = await Task.detached(priority: .userInitiated) {
            readMenu(html: html, workID: workID)
        }.value
        try Task.checkCancellation()
        switch menu {
        case .notAMenu:
            throw PlanError.notAWorkPage
        case .noDownloads:
            throw PlanError.downloadsOff
        case .epub:
            let temp = if let downloadEPUB {
                try await downloadEPUB(workID)
            } else {
                try await AO3Client.shared.downloadEPUB(workID: workID)
            }
            return .epub(temp)
        case let .html(link):
            let downloadRequest = auth.flatMap { try? $0.authenticatedRequest(for: link) }
            let result = if let downloadHTML {
                try await downloadHTML(link, workID, downloadRequest)
            } else {
                try await AO3Client.shared.downloadHTML(from: link, workID: workID, request: downloadRequest)
            }
            if let failure = result.assessment.failure { throw PlanError.refused(failure) }
            return .html(result.data, updatedAt: result.assessment.downloadUpdatedAt ?? 0)
        }
    }
}
