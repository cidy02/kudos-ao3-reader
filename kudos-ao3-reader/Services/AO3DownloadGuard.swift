import Foundation

/// Decides whether a finished AO3 download may replace a library file.
///
/// Runs on the raw body and the final response, before the sanitiser. Rejection
/// deletes `tempFile` and tells the caller to leave the stored file and its
/// download timestamp alone. Acceptance does not write the library file: the
/// bytes still have to be sanitised. Nothing here logs or stores a title,
/// author, or fandom.
///
/// HTML shape is the full XHTML 1.0 Strict declaration at the start of the
/// document (`barebones.html.erb:1`), `<div id="preface">` before
/// `<div id="afterword">`, `id="chapters"`, and a final `</html>`. A copy of
/// those bytes inside an HTML comment is not the document, and a container
/// that merely contains them is not a download. `#chapters` alone is not
/// enough: the work page has it (`works/show.html.erb:44`). The work id is the
/// live work link in the posted-on `p.message` between the live
/// `<div id="preface">` and the next live `<div class="meta">`
/// (`_download_preface.html.erb:4-9`). A comment is not that bound or that
/// link, and the title and the summary are not either.
/// EPUB is `application/epub` (`mime_types.rb:5-6`), ZIP magic on the body, then
/// `EPUBDocument.inspectPackage` on a temp file whose bytes are that body —
/// the same call `ReadingQueueService.replaceEPUB` makes. The 64 MiB cap is
/// HTML only.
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
            if let failure = htmlFailure(
                body: body,
                response: response,
                workID: workID,
                archiveHost: archiveHost
            ) {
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

    /// The session host, compared as `URL.host`. https only, no user, and no
    /// port other than 443. A path that merely contains the host name is not
    /// the archive. An empty `archiveHost` fails the host compare. `:pw@` has
    /// an empty user; the password is checked too, not to depend on that.
    private static func hostFailure(url: URL?, archiveHost: String) -> Failure? {
        guard let url,
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == archiveHost.lowercased(),
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil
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

    /// The route is exactly three non-empty segments. `url.path` drops a trailing
    /// slash, and `split`'s default drops empty segments, so
    /// `/downloads/<id>/<file>.html/` and `/downloads/<id>//<file>.html` look like
    /// the route. The percent-encoded path keeps both. The id segment is compared
    /// raw: `%39` is not `9`. The file segment has to end in the lowercase format
    /// that was requested (`.HTML` is not `html`, and `%2ehtml` is not `.html`).
    private static func downloadUpdatedAt(url: URL, workID: Int, format: Format) -> Int64? {
        let encoded = url.path(percentEncoded: true)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        // Four segments, the first empty because the path starts with `/`:
        // "", "downloads", id, file. A trailing slash or a doubled slash adds
        // another segment. `url.path` would hide both.
        guard encoded.count == 4, encoded[0].isEmpty, encoded[1] == "downloads" else { return nil }
        guard encoded[2] == String(workID) else { return nil }
        guard downloadFileName(encoded[3], format: format) else { return nil }
        guard let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "updated_at" })?
            .value,
            value.allSatisfy({ $0 >= "0" && $0 <= "9" }),
            let updated = Int64(value)
        else { return nil }
        return updated
    }

    /// True when the raw segment ends in `.<format>`. Only the title is decoded,
    /// so `%2ehtml` is not the extension. An empty title, `.`, `..`, `/`, or a
    /// null is not a download name.
    private static func downloadFileName(_ encodedSegment: String, format: Format) -> Bool {
        let suffix = ".\(format.rawValue)"
        guard encodedSegment.hasSuffix(suffix) else { return false }
        let encodedTitle = encodedSegment.dropLast(suffix.count)
        guard let title = String(encodedTitle).removingPercentEncoding else { return false }
        guard !title.isEmpty, title != ".", title != ".." else { return false }
        guard !title.contains("/"), !title.contains("\0") else { return false }
        return true
    }

    // MARK: - HTML

    private static func htmlFailure(
        body: Data,
        response: HTTPURLResponse,
        workID: Int,
        archiveHost: String
    ) -> Failure? {
        if body.count > htmlByteCap { return .tooLarge }
        guard mediaType(of: response) == "text/html" else { return .contentType }
        // A page that is not a download fails here only. The live maintenance
        // fixture has no `</html>`; nomaintenance.html has one. Neither is a
        // chopped download, and neither has this work's preface link.
        if !htmlDownloadMarkersHold(body) { return .shape }
        if !htmlIsClosed(body) { return .truncated }
        if prefaceWorkID(in: body, archiveHost: archiveHost) != workID as Int? { return .prefaceMismatch }
        return nil
    }

    /// Charset and any other parameter are ignored. `application/xhtml+xml` is
    /// not this type (`Download#mime_type` is Marcel's type for `.html`).
    private static func mediaType(of response: HTTPURLResponse) -> String {
        guard let raw = response.value(forHTTPHeaderField: "Content-Type") else { return "" }
        let type = raw.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(raw)
        return type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// `barebones.html.erb:1` at 212662125. The public identifier alone is not
    /// this declaration: the system identifier and the closing `>` are part of it.
    private static let xhtmlStrictDoctype = Data(
        #"<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">"#
            .utf8
    )
    private static let commentOpen = Data("<!--".utf8)
    private static let commentClose = Data("-->".utf8)
    private static let prefaceMarker = Data(#"<div id="preface">"#.utf8)
    private static let afterwordMarker = Data(#"<div id="afterword">"#.utf8)
    private static let chaptersMarker = Data(#"id="chapters""#.utf8)
    private static let metaMarker = Data(#"<div class="meta">"#.utf8)
    private static let closingHTML = Data("</html>".utf8)

    /// The doctype is the start of the document, not a byte string in the first
    /// 512 bytes. A ZIP local header plus a download, or any other container,
    /// fails here. Each marker is its own guard, and each has to sit outside an
    /// HTML comment: a file missing only one of them is not a download. The
    /// preface div has to precede the afterword div.
    private static func htmlDownloadMarkersHold(_ body: Data) -> Bool {
        guard htmlStartsWithStrictDoctype(body) else { return false }
        guard let preface = firstOutsideComment(of: prefaceMarker, in: body) else { return false }
        guard let afterword = firstOutsideComment(of: afterwordMarker, in: body) else { return false }
        guard preface.upperBound < afterword.lowerBound else { return false }
        guard firstOutsideComment(of: chaptersMarker, in: body) != nil else { return false }
        return true
    }

    /// The first `needle` that is not inside an HTML comment. A comment runs
    /// from `<!--` through `-->`. An unclosed one runs to the end, so a landmark
    /// or a work link that exists only there is not in the document. Comment
    /// state starts at byte 0: a comment opened before `limit` still hides it.
    private static func firstOutsideComment(
        of needle: Data,
        in body: Data,
        within limit: Range<Data.Index>? = nil
    ) -> Range<Data.Index>? {
        let limit = limit ?? (body.startIndex..<body.endIndex)
        var cursor = body.startIndex
        var inComment = false
        while cursor < limit.upperBound {
            if inComment {
                guard let end = body.range(of: commentClose, in: cursor..<body.endIndex) else { return nil }
                inComment = false
                cursor = end.upperBound
                continue
            }
            if cursor < limit.lowerBound {
                let head = cursor..<limit.lowerBound
                if let open = body.range(of: commentOpen, in: head) {
                    inComment = true
                    cursor = open.upperBound
                    continue
                }
                cursor = limit.lowerBound
                continue
            }
            let window = cursor..<limit.upperBound
            guard let found = body.range(of: needle, in: window) else { return nil }
            if let open = body.range(of: commentOpen, in: cursor..<found.lowerBound) {
                inComment = true
                cursor = open.upperBound
                continue
            }
            return found
        }
        return nil
    }

    private static func htmlStartsWithStrictDoctype(_ body: Data) -> Bool {
        body.starts(with: xhtmlStrictDoctype)
    }

    /// The document's last non-whitespace bytes. A `</html>` inside the chapter
    /// does not close the file, and a file cut off after that string is truncated.
    private static func htmlIsClosed(_ body: Data) -> Bool {
        var end = body.endIndex
        while end > body.startIndex {
            let previous = body.index(before: end)
            if isASCIISpace(body[previous]) {
                end = previous
                continue
            }
            break
        }
        guard body.distance(from: body.startIndex, to: end) >= closingHTML.count else { return false }
        let start = body.index(end, offsetBy: -closingHTML.count)
        return body[start..<end] == closingHTML
    }

    private static func isASCIISpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// The work id in the preface header, the bytes between the live
    /// `<div id="preface">` and the next live `<div class="meta">`
    /// (`_download_preface.html.erb:4-9`). The posted-on `<p class="message">`
    /// and its `</p>` have to sit in that span, and each of those four tags is
    /// ignored inside a comment: a commented preface widens the header onto a
    /// link that is not this download, and a commented meta, message, or close
    /// drops the real paragraph. The summary is inside `.meta` and may link to
    /// some other work. `href="` bytes in the title are not an anchor. The
    /// afterword's comment link is another `p.message`.
    private static func prefaceWorkID(in body: Data, archiveHost: String) -> Int? {
        guard let preface = firstOutsideComment(of: prefaceMarker, in: body),
              let meta = firstOutsideComment(
                of: metaMarker, in: body, within: preface.upperBound..<body.endIndex
              )
        else { return nil }
        let header = preface.upperBound..<meta.lowerBound
        let message = Data(#"<p class="message">"#.utf8)
        guard let open = firstOutsideComment(of: message, in: body, within: header) else { return nil }
        let paragraphClose = Data("</p>".utf8)
        guard let close = firstOutsideComment(
            of: paragraphClose, in: body, within: open.upperBound..<header.upperBound
        ) else { return nil }
        return firstWorkID(in: body, range: open.upperBound..<close.lowerBound, archiveHost: archiveHost)
    }

    private static func firstWorkID(
        in body: Data,
        range: Range<Data.Index>,
        archiveHost: String
    ) -> Int? {
        let href = Data("<a href=\"".utf8)
        let quote = Data("\"".utf8)
        var cursor = range.lowerBound
        while cursor < range.upperBound,
              let found = firstOutsideComment(of: href, in: body, within: cursor..<range.upperBound) {
            let valueStart = found.upperBound
            guard let closing = body.range(of: quote, in: valueStart..<range.upperBound) else { return nil }
            if let id = workID(inHref: body[valueStart..<closing.lowerBound], archiveHost: archiveHost) {
                return id
            }
            cursor = closing.upperBound
        }
        return nil
    }

    /// `https://<archive host>/works/<id>`, nothing else in the path, no leading zero.
    private static func workID(inHref href: Data, archiveHost: String) -> Int? {
        guard let text = String(data: href, encoding: .utf8),
              let url = URL(string: text),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == archiveHost.lowercased()
        else { return nil }
        let encoded = url.path(percentEncoded: true)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard encoded.count == 3, encoded[1] == "works" else { return nil }
        let id = encoded[2]
        guard let value = Int(id), String(value) == id else { return nil }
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

    private static let zipMagic = Data([0x50, 0x4B, 0x03, 0x04])

    private static func epubFailure(body: Data, response: HTTPURLResponse, tempFile: URL?) -> Failure? {
        guard mediaType(of: response) == "application/epub" else { return .contentType }
        guard body.starts(with: zipMagic) else { return .notEPUB }
        // `inspectPackage` reads this URL. A different valid EPUB there would
        // approve a body that is not the file about to be stored.
        guard let tempFile, tempFileIsTheBody(tempFile, body: body) else { return .notEPUB }
        guard (try? EPUBDocument.inspectPackage(ofEPUBAt: tempFile)) != nil else { return .notEPUB }
        return nil
    }

    private static func tempFileIsTheBody(_ url: URL, body: Data) -> Bool {
        guard let stored = try? Data(contentsOf: url) else { return false }
        return stored == body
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
