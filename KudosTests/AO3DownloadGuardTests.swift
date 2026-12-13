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

    /// Added in the phone-build review (unrun). Plain http, another port, or a user
    /// part is not the archive the session talks to.
    @Test func httpAnotherPortOrAUserPartIsRejected() throws {
        let path = "/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000"
        for url in [
            "http://archiveofourown.org" + path,
            "https://archiveofourown.org:8443" + path,
            "https://someone@archiveofourown.org" + path
        ] {
            let result = try assess(body: fixture("ao3_download_one_chapter"), url: url)
            expectKept(result, .host)
        }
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

    /// `dot != file.startIndex`. The route's download title is missing.
    @Test func emptyDownloadTitleIsNotTheDownloadRoute() throws {
        try expectPath("https://archiveofourown.org/downloads/900000001/.html?updated_at=1712016000")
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

    /// The doctype has to be the start of the document. These four bytes keep it
    /// inside the first 512, which a substring search accepts.
    @Test func doctypeMustBeTheStartOfTheDocument() throws {
        var body = Data([0x50, 0x4B, 0x03, 0x04])
        body.append(try fixture("ao3_download_one_chapter"))
        expectKept(try assess(body: body), .shape)
    }

    /// `htmlDownloadMarkersHold`'s `id="preface"` guard.
    @Test func prefaceIdIsRequired() throws {
        let body = try replacing(fixture("ao3_download_one_chapter"), #"id="preface""#, with: #"id="intro""#)
        expectKept(try assess(body: body), .shape)
    }

    /// `htmlDownloadMarkersHold`'s `id="afterword"` guard.
    @Test func afterwordIdIsRequired() throws {
        let body = try replacing(fixture("ao3_download_one_chapter"), #"id="afterword""#, with: #"id="closing""#)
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

    /// `prefaceWorkID`'s `#chapters` bound. The preface paragraph is renamed, and
    /// the first `<p class="message">` is after `id="chapters"` with this work's URL.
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

    /// `epubFailure`'s `body.starts(with: zipMagic)`. The file on disk is a real EPUB,
    /// so deleting the magic compare accepts the body.
    @Test func zipMagicIsRequiredOnTheBody() throws {
        let epub = HostileZipFixture.build(HostileZipFixture.minimalValidEPUBEntries)
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent("download.epub")
        try epub.write(to: temp)
        var body = epub
        body[0] = 0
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
