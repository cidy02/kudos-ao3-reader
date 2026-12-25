import Foundation
import Testing
@testable import Kudos

/// `AO3DownloadGuard.assess` on the raw body and the final response.
/// Each rejection below changes one field of a valid download, so deleting
/// that one check accepts that case and leaves the others rejected.
@Suite(.serialized)
struct AO3DownloadGuardTests {
    private final class BundleAnchor {}

    private static let archiveHost = "archiveofourown.org"
    private static let workID = 900000001
    private static let updatedAt: Int64 = 1_712_016_000
    private static let htmlURL =
        "https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
    private static let epubURL =
        "https://archiveofourown.org/downloads/900000001/Sodium_Lamp.epub?updated_at=1712016000"
    /// 64 MiB. Literals, not `AO3DownloadGuard.htmlByteCap`, so a moved cap fails.
    private static let htmlCap = 67_108_864

    private func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html"))
        return try Data(contentsOf: url)
    }

    private func response(url: String, status: Int, mime: String) throws -> HTTPURLResponse {
        let url = try #require(URL(string: url))
        return try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])
        )
    }

    private func assess(
        body: Data,
        url: String = htmlURL,
        status: Int = 200,
        mime: String = "text/html; charset=utf-8",
        format: AO3DownloadGuard.Format = .html,
        workID: Int = workID,
        tempFile: URL? = nil
    ) throws -> AO3DownloadGuard.Assessment {
        try AO3DownloadGuard.assess(
            body: body,
            response: response(url: url, status: status, mime: mime),
            format: format,
            workID: workID,
            archiveHost: Self.archiveHost,
            tempFile: tempFile
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ao3-download-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Insert `count - body.count` spaces immediately before `</html>`.
    private func padded(_ body: Data, to count: Int) throws -> Data {
        let closing = Data("</html>".utf8)
        let range = try #require(body.range(of: closing))
        let pad = count - body.count
        try #require(pad >= 0)
        var out = Data()
        out.reserveCapacity(count)
        out.append(body[..<range.lowerBound])
        out.append(Data(repeating: 0x20, count: pad))
        out.append(body[range.lowerBound...])
        return out
    }

    /// Replaces the only occurrence. A second copy means the edit hit the wrong one.
    private func replacing(_ body: Data, _ target: String, with replacement: String) throws -> Data {
        let needle = Data(target.utf8)
        let range = try #require(body.range(of: needle))
        try #require(body.range(of: needle, in: range.upperBound..<body.endIndex) == nil)
        return try splice(body, range, replacement)
    }

    private func replacingFirst(_ body: Data, _ target: String, with replacement: String) throws -> Data {
        let needle = Data(target.utf8)
        let range = try #require(body.range(of: needle))
        return try splice(body, range, replacement)
    }

    private func splice(_ body: Data, _ range: Range<Data.Index>, _ replacement: String) throws -> Data {
        var out = Data()
        out.reserveCapacity(body.count + replacement.utf8.count)
        out.append(body[..<range.lowerBound])
        out.append(Data(replacement.utf8))
        out.append(body[range.upperBound...])
        return out
    }

    private func withSummaryLink(_ body: Data, href: String) throws -> Data {
        try replacing(
            body,
            "<blockquote class=\"userstuff\"><p>A lamp stays lit after the town goes dark.</p></blockquote>",
            with: "<blockquote class=\"userstuff\"><p>See <a href=\"\(href)\">another work</a>.</p></blockquote>"
        )
    }

    /// Drops the first `<p class="message">…</p>`, the posted-on paragraph.
    private func withoutPostedOnParagraph(_ body: Data) throws -> Data {
        let open = Data("<p class=\"message\">".utf8)
        let close = Data("</p>".utf8)
        let start = try #require(body.range(of: open))
        let end = try #require(body.range(of: close, in: start.upperBound..<body.endIndex))
        var out = Data()
        out.reserveCapacity(body.count)
        out.append(body[..<start.lowerBound])
        out.append(body[end.upperBound...])
        return out
    }

    /// Drops the posted-on paragraph's `</p>` and leaves the next one, in the summary.
    private func deletingPostedOnClose(_ body: Data) throws -> Data {
        let open = Data("<p class=\"message\">".utf8)
        let close = Data("</p>".utf8)
        let start = try #require(body.range(of: open))
        let end = try #require(body.range(of: close, in: start.upperBound..<body.endIndex))
        var out = Data()
        out.reserveCapacity(body.count)
        out.append(body[..<end.lowerBound])
        out.append(body[end.upperBound...])
        return out
    }

    /// This work's id, so a search that ignores the preface header accepts the file.
    private static let plantedWorkMessage =
        "<p class=\"message\"><a href=\"https://archiveofourown.org/works/900000001\">other</a></p>"

    private func expectKept(
        _ result: AO3DownloadGuard.Assessment,
        _ failure: AO3DownloadGuard.Failure,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(result.failure == failure, sourceLocation: sourceLocation)
        #expect(result.accepted == false, sourceLocation: sourceLocation)
        #expect(result.replacesStoredFile == false, sourceLocation: sourceLocation)
        #expect(result.updatesDownloadTimestamp == false, sourceLocation: sourceLocation)
        #expect(result.downloadUpdatedAt == nil, sourceLocation: sourceLocation)
    }

    // MARK: - Valid HTML

    /// `statusFailure`'s 2xx return, `hostFailure`, `pathFailure`, `mediaType`,
    /// `htmlDownloadMarkersHold`, `htmlIsClosed`, `prefaceWorkID`.
    @Test func oneChapterDownloadPasses() throws {
        let body = try fixture("ao3_download_one_chapter")
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.html")
        try body.write(to: temp)

        let result = try assess(body: body, tempFile: temp)

        #expect(result.failure == nil)
        #expect(result.accepted)
        #expect(result.replacesStoredFile)
        #expect(result.updatesDownloadTimestamp)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
        #expect(FileManager.default.fileExists(atPath: temp.path))
    }

    // MARK: - One field each

    /// `statusFailure`'s `return .status(status)`.
    @Test func nonSuccessStatusIsRejected() throws {
        let result = try assess(body: fixture("ao3_download_one_chapter"), status: 404)
        expectKept(result, .status(404))
    }

    /// `statusFailure`'s `status == 418` line. The body is a real download.
    @Test func status418IsMaintenanceRegardlessOfBody() throws {
        let result = try assess(body: fixture("ao3_download_one_chapter"), status: 418)
        expectKept(result, .maintenance)
    }

    /// `hostFailure`: `URL.host` equality, not a search of the path.
    /// `archiveofourown.org.evil.test` contains the archive name.
    @Test func foreignHostIsRejected() throws {
        let url = "https://archiveofourown.org.evil.test/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        let result = try assess(body: fixture("ao3_download_one_chapter"), url: url)
        expectKept(result, .host)
    }

    /// `hostFailure`'s `https` check. Every other URL in this suite is https.
    @Test func plainHTTPIsRejected() throws {
        let url = "http://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        expectKept(try assess(body: fixture("ao3_download_one_chapter"), url: url), .host)
    }

    /// `url.port == nil || url.port == 443`.
    @Test func nonDefaultPortIsRejected() throws {
        let url = "https://archiveofourown.org:8443/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        expectKept(try assess(body: fixture("ao3_download_one_chapter"), url: url), .host)
    }

    /// The same port check allows 443. Rejecting every port fails this.
    @Test func explicitHTTPSPortStillPasses() throws {
        let url = "https://archiveofourown.org:443/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        let result = try assess(body: fixture("ao3_download_one_chapter"), url: url)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// `url.user == nil`. Userinfo is not the session host.
    @Test func userinfoOnTheArchiveHostIsRejected() throws {
        let url = "https://user@archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        expectKept(try assess(body: fixture("ao3_download_one_chapter"), url: url), .host)
    }

    /// `pathFailure` / `downloadUpdatedAt`. Final URL is the work page, which is
    /// where a refused download redirects (`downloads_controller.rb`).
    @Test func workPagePathIsRejected() throws {
        let result = try assess(
            body: fixture("ao3_download_one_chapter"),
            url: "https://archiveofourown.org/works/900000001"
        )
        expectKept(result, .path)
    }

    /// `downloadUpdatedAt`'s `id == String(workID)`. The body is work 900000001.
    /// Deleting the id compare accepts this URL.
    @Test func wrongWorkIDInTheDownloadPathIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000003/Sodium_Lamp.html?updated_at=1712016000")
    }

    /// `downloadFileName`'s extension compare. Format is html. Deleting it accepts.
    @Test func wrongExtensionInTheDownloadPathIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.epub?updated_at=1712016000")
    }

    /// The `updated_at` query. Deleting that guard accepts the same path.
    @Test func downloadPathWithoutUpdatedAtIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html")
    }

    /// `Int64("")` is nil. `Int64(value) ?? 0` would accept an empty `updated_at`.
    @Test func emptyUpdatedAtIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=")
    }

    /// `Int64(value)`. A non-numeric query is not the route's integer.
    @Test func nonNumericUpdatedAtIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=abc")
    }

    /// The digit check. `Int64("-1")` succeeds.
    @Test func negativeUpdatedAtIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=-1")
    }

    /// The same digit check. `Int64` accepts a leading `+`.
    @Test func signedUpdatedAtIsRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html?updated_at=+1712016000")
    }

    /// `encoded.count == 4`. `url.path` drops this slash and the old split accepts it.
    @Test func trailingSlashIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.html/?updated_at=1712016000")
    }

    /// Empty segments stay. `split`'s default drops them and the route appears to match.
    @Test func doubledSlashIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads//900000001/Sodium_Lamp.html?updated_at=1712016000")
        try expectPath("https://archiveofourown.org/downloads/900000001//Sodium_Lamp.html?updated_at=1712016000")
    }

    /// `encoded[1] == "downloads"`. Four segments, so the count check would pass.
    @Test func pathOutsideDownloadsIsRejected() throws {
        try expectPath("https://archiveofourown.org/not-a-download/900000001/Sodium_Lamp.html?updated_at=1712016000")
    }

    /// The extension is the lowercase format, not `hasSuffix` after case folding.
    @Test func upperCaseExtensionIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp.HTML?updated_at=1712016000")
    }

    /// `downloadFileName` rejects a decoded `/`. The encoded segment still ends in `.html`.
    @Test func encodedSlashIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/foo%2f..%2fSodium_Lamp.html?updated_at=1712016000")
    }

    /// A null in the title still leaves the extension `html`.
    @Test func nullInTheFileNameIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodi%00um_Lamp.html?updated_at=1712016000")
    }

    /// `!title.isEmpty`. The route's download title is missing.
    @Test func emptyDownloadTitleIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/.html?updated_at=1712016000")
    }

    /// `encoded[2] == String(workID)` on the raw segment. `%39` decodes to `9`.
    @Test func percentEncodedWorkIDIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/%3900000001/Sodium_Lamp.html?updated_at=1712016000")
    }

    /// `downloadFileName` requires the raw segment to end in `.html`.
    /// The decoded name would be `Sodium_Lamp.html`.
    @Test func percentEncodedDotIsNotTheExtension() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/Sodium_Lamp%2ehtml?updated_at=1712016000")
    }

    /// The same raw suffix. `%68%74%6d%6c` decodes to `html`.
    @Test func percentEncodedExtensionIsNotTheDownloadRoute() throws {
        try expectPath(
            "https://archiveofourown.org/downloads/900000001/Sodium_Lamp.%68%74%6d%6c?updated_at=1712016000"
        )
    }

    /// Decoded titles `.` and `..`. Both raw segments still end in `.html`.
    @Test func dotDownloadTitlesAreRejected() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/..html?updated_at=1712016000")
        try expectPath("https://archiveofourown.org/downloads/900000001/...html?updated_at=1712016000")
    }

    /// `body.isEmpty`, before either format arm. Without it, HTML is `.shape`
    /// and EPUB is `.notEPUB`.
    @Test func emptyBodyIsRejected() throws {
        expectKept(try assess(body: Data()), .empty)
        expectKept(
            try assess(body: Data(), url: Self.epubURL, mime: "application/epub", format: .epub),
            .empty
        )
    }

    /// `mediaType` on the HTML arm.
    @Test func plainTextMIMEIsRejected() throws {
        let result = try assess(body: fixture("ao3_download_one_chapter"), mime: "text/plain")
        expectKept(result, .contentType)
    }

    /// `htmlIsClosed`. Markers and the preface id are still the one-chapter file's.
    @Test func bodyCutOffBeforeClosingHTMLIsRejected() throws {
        var body = try fixture("ao3_download_one_chapter")
        let closing = try #require(body.range(of: Data("</html>".utf8)))
        body.removeSubrange(closing)
        let result = try assess(body: body)
        expectKept(result, .truncated)
    }

    /// `htmlStartsWithStrictDoctype`. A short doctype is not the XHTML 1.0 Strict one.
    /// Deleting that guard accepts the file: the ids, the close, and the preface link remain.
    @Test func xhtmlStrictDoctypeIsRequired() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            #"<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN""#,
            with: "<!DOCTYPE html>"
        )
        expectKept(try assess(body: body), .shape)
    }

    /// `xhtmlStrictDoctype` is the whole declaration from `barebones.html.erb:1`.
    /// The public identifier alone used to satisfy `starts(with:)`. Deleting the
    /// system identifier or the closing `>` from that constant accepts one of these.
    @Test func incompleteXHTMLDeclarationIsRejected() throws {
        let original = try fixture("ao3_download_one_chapter")
        let systemAndAngle = " "
            + "\"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\">"
        let systemOnly = " "
            + "\"http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd\""
        let missingSystem = try replacing(original, systemAndAngle, with: "")
        let angleWithoutSystem = try replacing(original, systemAndAngle, with: ">")
        let missingAngle = try replacing(original, systemAndAngle, with: systemOnly)
        expectKept(try assess(body: missingSystem), .shape)
        expectKept(try assess(body: angleWithoutSystem), .shape)
        expectKept(try assess(body: missingAngle), .shape)
    }

    /// The doctype has to be the start of the document. These four bytes keep it
    /// inside the first 512, which a substring search accepts.
    @Test func doctypeMustBeTheStartOfTheDocument() throws {
        var body = Data([0x50, 0x4B, 0x03, 0x04])
        body.append(try fixture("ao3_download_one_chapter"))
        expectKept(try assess(body: body), .shape)
    }

    /// `htmlDownloadMarkersHold`'s `<div id="preface">` guard.
    @Test func prefaceIdIsRequired() throws {
        let body = try replacing(fixture("ao3_download_one_chapter"), #"id="preface""#, with: #"id="intro""#)
        expectKept(try assess(body: body), .shape)
    }

    /// The marker is the div tag. `<section id="preface">` still has the id.
    @Test func prefaceMarkerIsTheDivTag() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "<div id=\"preface\">",
            with: "<section id=\"preface\">"
        )
        expectKept(try assess(body: body), .shape)
    }

    /// `htmlDownloadMarkersHold`'s `<div id="afterword">` guard.
    @Test func afterwordIdIsRequired() throws {
        let body = try replacing(fixture("ao3_download_one_chapter"), #"id="afterword""#, with: #"id="closing""#)
        expectKept(try assess(body: body), .shape)
    }

    /// The marker is the div tag. `<section id="afterword">` still has the id.
    @Test func afterwordMarkerIsTheDivTag() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "<div id=\"afterword\">",
            with: "<section id=\"afterword\">"
        )
        expectKept(try assess(body: body), .shape)
    }

    /// `preface.upperBound < afterword.lowerBound`. The header is unchanged, so
    /// dropping the order check accepts the file.
    @Test func afterwordBeforePrefaceIsRejected() throws {
        let original = try fixture("ao3_download_one_chapter")
        let open = Data("<div id=\"afterword\">".utf8)
        let close = Data("</div>".utf8)
        let start = try #require(original.range(of: open))
        let end = try #require(original.range(of: close, in: start.upperBound..<original.endIndex))
        let block = original[start.lowerBound..<end.upperBound]
        var removed = Data()
        removed.append(original[..<start.lowerBound])
        removed.append(original[end.upperBound...])
        let preface = Data("<div id=\"preface\">".utf8)
        let at = try #require(removed.range(of: preface))
        var moved = Data()
        moved.append(removed[..<at.lowerBound])
        moved.append(block)
        moved.append(Data("\n\n".utf8))
        moved.append(removed[at.lowerBound...])
        expectKept(try assess(body: moved), .shape)
    }

    /// `firstOutsideComment` in `htmlDownloadMarkersHold`. The three landmarks
    /// exist only inside comments. The posted-on link is live, so deleting that
    /// search accepts the file.
    @Test func commentedOutLandmarksAreNotTheDownloadShape() throws {
        var body = try fixture("ao3_download_one_chapter")
        body = try replacing(
            body,
            "<div id=\"preface\">",
            with: "<!-- <div id=\"preface\"> --><div id=\"intro\">"
        )
        body = try replacing(
            body,
            "<div id=\"chapters\" class=\"userstuff\">",
            with: "<!-- id=\"chapters\" --><div id=\"sections\" class=\"userstuff\">"
        )
        body = try replacing(
            body,
            "<div id=\"afterword\">",
            with: "<!-- <div id=\"afterword\"> --><div id=\"closing\">"
        )
        expectKept(try assess(body: body), .shape)
    }

    /// The same search. A commented afterword before the real preface is not
    /// the afterword, so the real one still follows the preface.
    @Test func commentedLandmarkBeforeThePrefaceStillPasses() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "<div id=\"preface\">",
            with: "<!-- <div id=\"afterword\"> --><div id=\"preface\">"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// `htmlDownloadMarkersHold`'s `id="chapters"` guard. The preface header is
    /// intact, so deleting that guard accepts the file.
    @Test func chapterMessageWithoutChaptersIDIsRejected() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "<div id=\"chapters\" class=\"userstuff\">",
            with: "<div id=\"sections\" class=\"userstuff\">\(Self.plantedWorkMessage)"
        )
        expectKept(try assess(body: body), .shape)
    }

    /// `htmlIsClosed` is the end of the document. The chapter contains `</html>`
    /// and the real close is gone. A substring search accepts this.
    @Test func closingTagInsideTheChapterDoesNotFinishACutOffFile() throws {
        var body = try fixture("ao3_download_one_chapter")
        let spot = try #require(body.range(of: Data("twelve boats".utf8)))
        body.insert(contentsOf: Data("</html>".utf8), at: spot.lowerBound)
        let closing = try #require(body.range(of: Data("</html>".utf8), options: .backwards))
        body.removeSubrange(closing)
        expectKept(try assess(body: body), .truncated)
    }

    /// The same end check. A chapter may quote `</html>` when the document still ends with it.
    @Test func chapterThatQuotesClosingHTMLStillPasses() throws {
        var body = try fixture("ao3_download_one_chapter")
        let spot = try #require(body.range(of: Data("twelve boats".utf8)))
        body.insert(contentsOf: Data("</html>".utf8), at: spot.lowerBound)
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// `prefaceWorkID` compared with the requested id. The file is work
    /// 900000003; the URL is still 900000001. Rejection deletes the temp and
    /// does not replace the previous file or its timestamp.
    @Test func swappedWorkFileKeepsThePreviousCopy() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let previous = root.appendingPathComponent("library.html")
        let previousBytes = Data("kept".utf8)
        try previousBytes.write(to: previous)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: previous.path
        )
        let keptDate = try #require(
            FileManager.default.attributesOfItem(atPath: previous.path)[.modificationDate] as? Date
        )
        let swapped = try fixture("ao3_download_inline_image")
        let temp = root.appendingPathComponent("download.html")
        try swapped.write(to: temp)

        let result = try assess(body: swapped, tempFile: temp)

        expectKept(result, .prefaceMismatch)
        #expect(FileManager.default.fileExists(atPath: temp.path) == false)
        #expect(try Data(contentsOf: previous) == previousBytes)
        let after = try #require(
            FileManager.default.attributesOfItem(atPath: previous.path)[.modificationDate] as? Date
        )
        #expect(after == keptDate)
    }

    private func expectPath(_ url: String) throws {
        let result = try assess(body: fixture("ao3_download_one_chapter"), url: url)
        expectKept(result, .path)
    }

    /// `prefaceWorkID` reads only the posted-on `<p class="message">`
    /// (`_download_preface.html.erb:4-9`). The summary link is the requested id.
    /// An invalid href, and a missing anchor, both stay `.prefaceMismatch`.
    @Test func summaryLinkDoesNotReplaceThePrefaceWorkLink() throws {
        let original = try fixture("ao3_download_one_chapter")
        let summary = "https://archiveofourown.org/works/900000001"
        let invalidHref = try withSummaryLink(
            replacing(
                original,
                "href=\"https://archiveofourown.org/works/900000001\"",
                with: "href=\"https://archiveofourown.org/works/900000001/chapters/1\""
            ),
            href: summary
        )
        let missingAnchor = try withSummaryLink(
            replacing(
                original,
                "<a href=\"https://archiveofourown.org/works/900000001\">https://archiveofourown.org/works/900000001</a>",
                with: "https://archiveofourown.org/works/900000001"
            ),
            href: summary
        )
        expectKept(try assess(body: invalidHref), .prefaceMismatch)
        expectKept(try assess(body: missingAnchor), .prefaceMismatch)
    }

    /// The same paragraph bound. A summary may link to a different work.
    /// Taking the last `/works/<id>` in `#preface` would reject this file.
    @Test func summaryLinkToAnotherWorkStillPasses() throws {
        let body = try withSummaryLink(
            fixture("ao3_download_one_chapter"),
            href: "https://archiveofourown.org/works/900000003"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// The `#chapters` bound is gone. The preface paragraph is renamed, and the
    /// first `<p class="message">` sits after `id="chapters"`. The header's upper
    /// bound is the first `<div class="meta">`, which is before that paragraph.
    @Test func messageAfterChaptersDoesNotSupplyTheWorkID() throws {
        let renamed = try replacingFirst(
            fixture("ao3_download_one_chapter"),
            "<p class=\"message\">",
            with: "<p class=\"posted\">"
        )
        let body = try replacing(
            renamed,
            "<div id=\"chapters\" class=\"userstuff\">",
            with: "<div id=\"chapters\" class=\"userstuff\"><p class=\"message\"><a href=\"https://archiveofourown.org/works/900000001\">other</a></p>"
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The header span. The planted paragraph is this work's id, in the summary,
    /// and the posted-on paragraph is gone. A search from byte 0 accepts the file.
    @Test func summaryMessageDoesNotSupplyTheWorkID() throws {
        let stripped = try withoutPostedOnParagraph(fixture("ao3_download_one_chapter"))
        let body = try replacing(
            stripped,
            "<blockquote class=\"userstuff\"><p>A lamp stays lit after the town goes dark.</p></blockquote>",
            with: "<blockquote class=\"userstuff\">\(Self.plantedWorkMessage)</blockquote>"
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The same span. The planted paragraph sits before `<div id="preface">`.
    @Test func messageBeforePrefaceDoesNotSupplyTheWorkID() throws {
        let stripped = try withoutPostedOnParagraph(fixture("ao3_download_one_chapter"))
        let body = try replacing(
            stripped,
            "<div id=\"preface\">",
            with: "\(Self.plantedWorkMessage)\n<div id=\"preface\">"
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The posted-on `</p>` has to fall inside the header. The next `</p>` is the
    /// summary's, and the open paragraph still holds this work's link.
    @Test func postedOnParagraphMustCloseBeforeTheMetaDiv() throws {
        let body = try deletingPostedOnClose(fixture("ao3_download_one_chapter"))
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// `workID(inHref:)`'s `https` check. The host is still the archive.
    @Test func prefaceWorkLinkOnPlainHTTPIsRejected() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "href=\"https://archiveofourown.org/works/900000001\"",
            with: "href=\"http://archiveofourown.org/works/900000001\""
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// `encoded[1] == "works"`. A series link is the same id on another path.
    @Test func prefaceWorkLinkToASeriesIsRejected() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "href=\"https://archiveofourown.org/works/900000001\"",
            with: "href=\"https://archiveofourown.org/series/900000001\""
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// `workID(inHref:)` requires https on the archive host.
    @Test func prefaceWorkLinkOnAForeignHostIsRejected() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "href=\"https://archiveofourown.org/works/900000001\"",
            with: "href=\"https://evil.example/works/900000001\""
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The path is exactly `/works/<id>`. A user path only contains that suffix.
    @Test func prefaceWorkLinkUnderAUserPathIsRejected() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "href=\"https://archiveofourown.org/works/900000001\"",
            with: "href=\"https://archiveofourown.org/users/x/works/900000001\""
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// `String(value) == id`. `0900000001` is that integer with a leading zero.
    @Test func prefaceWorkLinkWithALeadingZeroIsRejected() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "href=\"https://archiveofourown.org/works/900000001\"",
            with: "href=\"https://archiveofourown.org/works/0900000001\""
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// `firstWorkID` ignores an `<a href="` inside a comment. The comment names
    /// this work and the live link is another work, so a raw search accepts it.
    @Test func commentedOutWorkLinkDoesNotSupplyThePrefaceID() throws {
        let anchor = "<a href=\"https://archiveofourown.org/works/900000001\">"
            + "https://archiveofourown.org/works/900000001</a>"
        let other = "<a href=\"https://archiveofourown.org/works/900000003\">"
            + "https://archiveofourown.org/works/900000003</a>"
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            anchor,
            with: "<!-- \(anchor) --> \(other)"
        )
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The same skip. A comment naming another work does not hide the live link.
    @Test func commentedLinkToAnotherWorkStillPasses() throws {
        let anchor = "<a href=\"https://archiveofourown.org/works/900000001\">"
            + "https://archiveofourown.org/works/900000001</a>"
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            anchor,
            with: "<!-- <a href=\"https://archiveofourown.org/works/900000003\">other</a> --> \(anchor)"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// `prefaceWorkID`'s preface bound is `firstOutsideComment`. The file is work
    /// 900000003. A commented `<div id="preface">` plus a live message for
    /// 900000001 sits in front of the real preface, so a raw search accepts it.
    @Test func commentedPrefaceDoesNotWidenOntoAnotherWorksLink() throws {
        let decoy = "<!-- <div id=\"preface\"> -->"
            + "<p class=\"message\"><a href=\"https://archiveofourown.org/works/900000001\">x</a></p>\n"
            + "<div id=\"preface\">"
        let body = try replacing(fixture("ao3_download_inline_image"), "<div id=\"preface\">", with: decoy)
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The message bound. The same file. The live decoy sits between a commented
    /// `<p class="message">` and a commented `</p>`, before the real paragraph.
    /// A raw search of the open tag accepts it.
    @Test func commentedMessageTagsDoNotFrameAnotherWorksLink() throws {
        let framed = "<!-- <p class=\"message\"> -->"
            + "<a href=\"https://archiveofourown.org/works/900000001\">x</a>"
            + "<!-- </p> -->\n<p class=\"message\">"
        let body = try replacingFirst(fixture("ao3_download_inline_image"), "<p class=\"message\">", with: framed)
        expectKept(try assess(body: body), .prefaceMismatch)
    }

    /// The meta bound. A commented `<div class="meta">` before the posted-on
    /// paragraph is not the header's end. A raw search rejects this download.
    @Test func commentedMetaBeforeThePostedOnParagraphStillPasses() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "<div id=\"preface\">",
            with: "<div id=\"preface\">\n<!-- <div class=\"meta\"> -->"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// The same message bound, on a download whose live paragraph is this work.
    /// A commented paragraph in front of it is not the posted-on message.
    @Test func commentedMessageBeforeThePostedOnParagraphStillPasses() throws {
        let body = try replacingFirst(
            fixture("ao3_download_one_chapter"),
            "<p class=\"message\">",
            with: "<!-- <p class=\"message\">old</p> -->\n<p class=\"message\">"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// The `</p>` bound. A commented close before the work link does not end the
    /// posted-on paragraph. A raw search rejects this download.
    @Test func commentedCloseBeforeTheWorkLinkStillPasses() throws {
        let body = try replacingFirst(
            fixture("ao3_download_one_chapter"),
            "<p class=\"message\">",
            with: "<p class=\"message\"><!-- </p> -->"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// `firstWorkID` reads `<a href="`, not `href="` bytes inside the title.
    @Test func hrefBytesInTheTitleDoNotSupplyTheWorkID() throws {
        let body = try replacing(
            fixture("ao3_download_one_chapter"),
            "<b>Sodium Lamp</b>",
            with: "<b>href=\"https://archiveofourown.org/works/900000003\"</b>"
        )
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    // MARK: - Size

    /// `htmlFailure`'s `body.count > htmlByteCap` does not fire at equality.
    @Test func htmlAtExactly64MiBPasses() throws {
        let body = try padded(fixture("ao3_download_one_chapter"), to: Self.htmlCap)
        #expect(body.count == Self.htmlCap)
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    /// The same check. One byte over is `.tooLarge` and keeps the previous copy.
    @Test func htmlOneByteOver64MiBIsRejected() throws {
        let body = try padded(fixture("ao3_download_one_chapter"), to: Self.htmlCap + 1)
        #expect(body.count == Self.htmlCap + 1)
        let result = try assess(body: body)
        expectKept(result, .tooLarge)
    }

    /// EPUB does not use the HTML cap. The payload is 65 MiB, under
    /// `MiniZip.Limits.epub` (200 MB per entry, 500 MB aggregate), and
    /// `epubFailure` still has to accept it: ZIP magic and `inspectPackage`.
    @Test func largeEPUBUnderPackageLimitsPasses() throws {
        var entries = HostileZipFixture.minimalValidEPUBEntries
        entries.append(HostileZipFixture.Entry(name: "OEBPS/pad.txt", payload: Data(count: 65 * 1024 * 1024)))
        let body = HostileZipFixture.build(entries)
        #expect(body.count > Self.htmlCap)
        let result = try assessEPUB(body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    // MARK: - EPUB arm

    /// `epubFailure`: content type `application/epub`, ZIP magic `PK\x03\x04`,
    /// and `EPUBDocument.inspectPackage`.
    @Test func epubMagicAndPackagePass() throws {
        let result = try assessEPUB(HostileZipFixture.build(HostileZipFixture.minimalValidEPUBEntries))
        #expect(result.accepted)
        #expect(result.failure == nil)
    }

    /// `epubFailure`'s magic and package guards. The content type is the EPUB type; the bytes are HTML.
    @Test func htmlLabelledEPUBIsRejected() throws {
        let body = try fixture("ao3_download_one_chapter")
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try body.write(to: temp)
        let result = try assess(
            body: body,
            url: Self.epubURL,
            mime: "application/epub",
            format: .epub,
            tempFile: temp
        )
        expectKept(result, .notEPUB)
    }

    /// HTML arm `htmlDownloadMarkersHold`. The bytes are an EPUB labelled `text/html`.
    @Test func epubLabelledHTMLFailsTheHTMLArm() throws {
        let body = HostileZipFixture.build(HostileZipFixture.minimalValidEPUBEntries)
        let result = try assess(body: body, mime: "text/html")
        expectKept(result, .shape)
    }

    /// `epubFailure`'s `body.starts(with: zipMagic)`. The temp file is this body.
    @Test func zipMagicIsRequiredOnTheBody() throws {
        let epub = HostileZipFixture.build(HostileZipFixture.minimalValidEPUBEntries)
        var body = epub
        body[0] = 0
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try body.write(to: temp)
        let result = try assess(
            body: body,
            url: Self.epubURL,
            mime: "application/epub",
            format: .epub,
            tempFile: temp
        )
        expectKept(result, .notEPUB)
    }

    /// `tempFileIsTheBody`. The body still starts with ZIP magic. The file
    /// `inspectPackage` would read is a different valid EPUB, so deleting the
    /// byte compare accepts this body.
    @Test func inspectedEPUBMustBeTheResponseBody() throws {
        let epub = HostileZipFixture.build(HostileZipFixture.minimalValidEPUBEntries)
        var body = epub
        let index = body.count / 2
        body[index] = body[index] ^ 0xFF
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try epub.write(to: temp)
        let result = try assess(
            body: body,
            url: Self.epubURL,
            mime: "application/epub",
            format: .epub,
            tempFile: temp
        )
        expectKept(result, .notEPUB)
    }

    /// `EPUBDocument.inspectPackage`. The body is a ZIP, so deleting the magic
    /// compare still rejects it. Deleting the package call accepts it.
    @Test func packageInspectionIsRequired() throws {
        let zip = HostileZipFixture.build([
            HostileZipFixture.Entry(name: "readme.txt", payload: Data("hi".utf8))
        ])
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try zip.write(to: temp)
        let result = try assess(
            body: zip,
            url: Self.epubURL,
            mime: "application/epub",
            format: .epub,
            tempFile: temp
        )
        expectKept(result, .notEPUB)
    }

    /// `epubFailure`'s `mediaType == "application/epub"`. `application/epub+zip` is not it.
    /// Deleting the compare accepts this package.
    @Test func epubContentTypeMustBeApplicationEpub() throws {
        let body = HostileZipFixture.build(HostileZipFixture.minimalValidEPUBEntries)
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try body.write(to: temp)
        let result = try assess(
            body: body,
            url: Self.epubURL,
            mime: "application/epub+zip",
            format: .epub,
            tempFile: temp
        )
        expectKept(result, .contentType)
    }

    // MARK: - Maintenance

    /// `htmlDownloadMarkersHold`. Status is 200, so this is a failed shape,
    /// not a 2xx body scan (`statusFailure` returns nil for 2xx before it
    /// reads the body).
    @Test func liveMaintenancePageAt200FailsShape() throws {
        let result = try assess(body: fixture("ao3_maintenance"))
        expectKept(result, .shape)
    }

    /// Same shape check. `ao3_download_maintenance.html` is `public/nomaintenance.html`.
    @Test func snapshotMaintenancePageAt200FailsShape() throws {
        let result = try assess(body: fixture("ao3_download_maintenance"))
        expectKept(result, .shape)
    }

    /// `AO3Client.isMaintenancePage` on a non-2xx body. The snapshot markers are absent.
    @Test func liveMaintenancePageAt503IsMaintenance() throws {
        let result = try assess(body: fixture("ao3_maintenance"), status: 503)
        expectKept(result, .maintenance)
    }

    /// `isSnapshotMaintenancePage`. `isMaintenancePage` misses this file
    /// (its h2 is "Error 503").
    @Test func snapshotMaintenancePageAt503IsMaintenance() throws {
        let body = try fixture("ao3_download_maintenance")
        #expect(AO3Client.isMaintenancePage(body) == false)
        let result = try assess(body: body, status: 503)
        expectKept(result, .maintenance)
    }

    /// `statusFailure` does not read a 2xx body, and a passed HTML arm is not
    /// matched as maintenance. The inserted h2 is the live page's sentence, so
    /// `AO3Client.isMaintenancePage` is true of these bytes.
    @Test func chapterThatSaysTheArchiveIsDownStillPasses() throws {
        var body = try fixture("ao3_download_one_chapter")
        let spot = try #require(body.range(of: Data("twelve boats".utf8)))
        let sentence = Data(
            "<h2>The archive is down for maintenance.</h2><p>AO3 is temporarily down for maintenance.</p>".utf8
        )
        body.insert(contentsOf: sentence, at: spot.lowerBound)
        #expect(AO3Client.isMaintenancePage(body))
        let result = try assess(body: body)
        #expect(result.accepted)
        #expect(result.downloadUpdatedAt == Self.updatedAt)
    }

    private func assessEPUB(_ body: Data) throws -> AO3DownloadGuard.Assessment {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try body.write(to: temp)
        return try assess(
            body: body,
            url: Self.epubURL,
            mime: "application/epub",
            format: .epub,
            tempFile: temp
        )
    }
}
