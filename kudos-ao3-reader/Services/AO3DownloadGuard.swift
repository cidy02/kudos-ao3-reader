import Foundation

/// Decides whether a finished AO3 download may replace a library file.
///
/// Runs on the raw body and the final response, before the sanitiser. Rejection
/// deletes `tempFile` and tells the caller to leave the stored file and its
/// download timestamp alone. Acceptance does not write the library file: the
/// bytes still have to be sanitised. Nothing here logs or stores a title,
/// author, or fandom.
///
/// HTML shape is the XHTML 1.0 Strict doctype, `id="preface"`, `id="afterword"`,
/// and `</html>` (`barebones.html.erb`, download partials). `#chapters` is not
/// enough: the work page has it (`works/show.html.erb:44`). The preface work
/// link is `work_url` in `_download_preface.html.erb:4-9`. EPUB is
/// `application/epub` (`mime_types.rb:5-6`), ZIP magic, then
/// `EPUBDocument.inspectPackage` — the same call `ReadingQueueService.replaceEPUB`
/// makes. The 64 MiB cap is HTML only.
nonisolated enum AO3DownloadGuard {
    enum Format: String, Sendable {
        case html
        case epub
    }

    /// 64 MiB. HTTP HTML and a Files HTML import share this cap. EPUB does not.
    static let htmlByteCap = 67_108_864

    enum Failure: Equatable, Sendable {
        case status(Int)
        case maintenance
        case host
        case path
        case contentType
        case empty
        case tooLarge
        case truncated
        case shape
        case prefaceMismatch
        case notEPUB
    }

    struct Assessment: Equatable, Sendable {
        var failure: Failure?
        /// False on every rejection: the caller does not replace the stored file.
        var replacesStoredFile: Bool
        /// False on every rejection: the stored download timestamp stays.
        var updatesDownloadTimestamp: Bool
        /// The URL's `updated_at` when the download was accepted. Nil on rejection,
        /// so the previous timestamp stays.
        var downloadUpdatedAt: Int64?

        var accepted: Bool { failure == nil }
    }

    static func assess(
        body: Data,
        response: HTTPURLResponse,
        format: Format,
        workID: Int,
        archiveHost: String,
        tempFile: URL? = nil
    ) -> Assessment {
        if let failure = statusFailure(status: response.statusCode, body: body) {
            return reject(failure, tempFile: tempFile)
        }
        if let failure = hostFailure(url: response.url, archiveHost: archiveHost) {
            return reject(failure, tempFile: tempFile)
        }
        if let failure = pathFailure(url: response.url, workID: workID, format: format) {
            return reject(failure, tempFile: tempFile)
        }
        if body.isEmpty {
            return reject(.empty, tempFile: tempFile)
        }
        switch format {
        case .html:
            if let failure = htmlFailure(body: body, response: response, workID: workID) {
                return reject(failure, tempFile: tempFile)
            }
        case .epub:
            if let failure = epubFailure(body: body, response: response, tempFile: tempFile) {
                return reject(failure, tempFile: tempFile)
            }
        }
        let updatedAt = response.url.flatMap {
            downloadUpdatedAt(url: $0, workID: workID, format: format)
        }
        return Assessment(
            failure: nil,
            replacesStoredFile: true,
            updatesDownloadTimestamp: true,
            downloadUpdatedAt: updatedAt
        )
    }

    // MARK: - Common

    /// 418 is maintenance regardless of body. Any other 2xx is not read: a
    /// chapter may say the words (`AO3Client.check`, the comment at
    /// `AO3Client.swift:516-517`). A non-2xx body is maintenance when it is the
    /// live page (`isMaintenancePage`) or `public/nomaintenance.html`
    /// (`#main` / `error-503-maintenance` / "Error 503" / the h3). That static
    /// file's h2 is "Error 503", so `isMaintenancePage` does not see it.
    private static func statusFailure(status: Int, body: Data) -> Failure? {
        if status == 418 { return .maintenance }
        if (200 ... 299).contains(status) { return nil }
        if AO3Client.isMaintenancePage(body) || isSnapshotMaintenancePage(body) {
            return .maintenance
        }
        return .status(status)
    }

    /// The session host, compared as `URL.host`. A path that merely contains
    /// the host name is not the archive.
    private static func hostFailure(url: URL?, archiveHost: String) -> Failure? {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == archiveHost.lowercased()
        else { return .host }
        return nil
    }

    /// `/downloads/<id>/<name>.<ext>?updated_at=<integer>`
    /// (`config/routes.rb` `downloads/:id/:download_title.:format`,
    /// `works_helper.rb` `download_url_for_work`). Not `/404`, `/users/login`,
    /// or `/works/<id>`.
    private static func pathFailure(url: URL?, workID: Int, format: Format) -> Failure? {
        guard let url, downloadUpdatedAt(url: url, workID: workID, format: format) != nil else {
            return .path
        }
        return nil
    }

    private static func downloadUpdatedAt(url: URL, workID: Int, format: Format) -> Int64? {
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count == 3, parts[0] == "downloads", parts[1] == String(workID) else { return nil }
        let file = String(parts[2])
        let ext = format.rawValue
        guard file.lowercased().hasSuffix(".\(ext)"), file.count > ext.count + 1 else { return nil }
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "updated_at" })?
            .value,
            !value.isEmpty,
            value.allSatisfy({ $0 >= "0" && $0 <= "9" }),
            let updated = Int64(value)
        else { return nil }
        return updated
    }

    // MARK: - HTML

    private static func htmlFailure(body: Data, response: HTTPURLResponse, workID: Int) -> Failure? {
        if body.count > htmlByteCap { return .tooLarge }
        guard mediaType(of: response) == "text/html" else { return .contentType }
        let markers = htmlDownloadMarkersHold(body)
        // A page that is not a download fails here only. The live maintenance
        // fixture has no `</html>`; nomaintenance.html has one. Neither is a
        // chopped download, and neither has this work's preface link.
        if !markers { return .shape }
        if markers && !htmlIsClosed(body) { return .truncated }
        if markers && prefaceWorkID(in: body) != workID as Int? { return .prefaceMismatch }
        return nil
    }

    /// Charset and any other parameter are ignored. `application/xhtml+xml` is
    /// not this type (`Download#mime_type` is Marcel's type for `.html`).
    private static func mediaType(of response: HTTPURLResponse) -> String {
        guard let raw = response.value(forHTTPHeaderField: "Content-Type") else { return "" }
        let type = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(raw)
        return type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static let xhtmlStrictDoctype = Data(
        #"<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN""#.utf8
    )
    private static let prefaceMarker = Data(#"id="preface""#.utf8)
    private static let afterwordMarker = Data(#"id="afterword""#.utf8)
    private static let chaptersMarker = Data(#"id="chapters""#.utf8)
    private static let closingHTML = Data("</html>".utf8)

    private static func htmlDownloadMarkersHold(_ body: Data) -> Bool {
        guard body.prefix(512).range(of: xhtmlStrictDoctype) != nil else { return false }
        guard body.range(of: prefaceMarker) != nil else { return false }
        guard body.range(of: afterwordMarker) != nil else { return false }
        return true
    }

    private static func htmlIsClosed(_ body: Data) -> Bool {
        body.range(of: closingHTML) != nil
    }

    /// The first `href` inside `#preface` whose path is `/works/<id>` and
    /// nothing after it except a query or fragment. The posted-on link is that
    /// href (`_download_preface.html.erb:4-9`). The afterword's comments URL
    /// is `/works/<id>/comments/new` and sits outside this region.
    private static func prefaceWorkID(in body: Data) -> Int? {
        guard let prefaceAt = body.range(of: prefaceMarker)?.upperBound else { return nil }
        let end = prefaceRegionEnd(in: body, from: prefaceAt)
        let href = Data("href=\"".utf8)
        let quote = Data("\"".utf8)
        var cursor = prefaceAt
        while cursor < end, let found = body.range(of: href, in: cursor ..< end) {
            let valueStart = found.upperBound
            guard let closing = body.range(of: quote, in: valueStart ..< end) else { return nil }
            if let id = workID(inHref: body[valueStart ..< closing.lowerBound]) {
                return id
            }
            cursor = closing.upperBound
        }
        return nil
    }

    private static func prefaceRegionEnd(in body: Data, from start: Data.Index) -> Data.Index {
        let chapter = body.range(of: chaptersMarker, in: start ..< body.endIndex)?.lowerBound
        let afterword = body.range(of: afterwordMarker, in: start ..< body.endIndex)?.lowerBound
        return [chapter, afterword].compactMap { $0 }.min() ?? body.endIndex
    }

    private static func workID(inHref href: Data) -> Int? {
        let needle = Data("/works/".utf8)
        guard let found = href.range(of: needle) else { return nil }
        var index = found.upperBound
        var value = 0
        var digits = 0
        while index < href.endIndex, href[index] >= 48, href[index] <= 57, digits < 18 {
            value = value * 10 + Int(href[index] - 48)
            digits += 1
            index += 1
        }
        if index < href.endIndex, href[index] >= 48, href[index] <= 57 { return nil }
        guard digits > 0,
              index == href.endIndex
                || href[index] == UInt8(ascii: "?")
                || href[index] == UInt8(ascii: "#")
        else { return nil }
        return value
    }

    /// `public/nomaintenance.html` at 212662125 (`:101-103`). All of the markers,
    /// so a chapter that quotes one sentence is not this page.
    private static func isSnapshotMaintenancePage(_ body: Data) -> Bool {
        let window = body.prefix(64 * 1024)
        let markers = [
            Data(#"id="main""#.utf8),
            Data("error-503-maintenance".utf8),
            Data("Error 503".utf8),
            Data("AO3 is temporarily down for maintenance.".utf8)
        ]
        return markers.allSatisfy { window.range(of: $0) != nil }
    }

    // MARK: - EPUB

    private static func epubFailure(body: Data, response: HTTPURLResponse, tempFile: URL?) -> Failure? {
        guard mediaType(of: response) == "application/epub" else { return .contentType }
        guard epubArmHolds(body: body, tempFile: tempFile) else { return .notEPUB }
        return nil
    }

    /// ZIP local-header magic and a package `inspectPackage` will open.
    /// One arm: HTML bytes labelled `application/epub` fail it.
    private static func epubArmHolds(body: Data, tempFile: URL?) -> Bool {
        let zipMagic = Data([0x50, 0x4B, 0x03, 0x04])
        guard body.starts(with: zipMagic), let tempFile else { return false }
        return (try? EPUBDocument.inspectPackage(ofEPUBAt: tempFile)) != nil
    }

    // MARK: - Rejection

    private static func reject(_ failure: Failure, tempFile: URL?) -> Assessment {
        if let tempFile {
            try? FileManager.default.removeItem(at: tempFile)
        }
        return Assessment(
            failure: failure,
            replacesStoredFile: false,
            updatesDownloadTimestamp: false,
            downloadUpdatedAt: nil
        )
    }
}
