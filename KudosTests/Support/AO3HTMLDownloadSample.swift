import Foundation
@testable import Kudos

/// Invented downloads in AO3's shape, saved through the app's own sanitiser.
enum AO3HTMLDownloadSample {
    static func saved(
        chapters: [(title: String, text: String)],
        preface: String = "<p>Posted.</p>",
        afterword: String = "<p>Bye.</p>"
    ) throws -> Data {
        let body = chapters.map {
            """
            <div class="meta group"><h2 class="heading">\($0.title)</h2></div>
            <div class="userstuff">\($0.text)</div>
            """
        }.joined(separator: "\n")
        return try AO3HTMLDownloadSanitizer.sanitize(Data("""
        <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Strict//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd">
        <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="en" lang="en">
        <head><title>Any - Any - Any</title></head>
        <body>
        <div id="preface"><h2 class="toc-heading">Preface</h2>\(preface)</div>
        <div id="chapters" class="userstuff">\(body)</div>
        <div id="afterword"><h2 class="toc-heading">Afterword</h2>\(afterword)</div>
        </body>
        </html>
        """.utf8))
    }

    static func numbered(_ count: Int) throws -> Data {
        try saved(chapters: (1 ... count).map { ("Chapter \($0)", "<p>Text \($0).</p>") })
    }

    /// A fixture as AO3 would send it.
    static func rawFixture(_ name: String) throws -> Data {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        return try Data(contentsOf: url)
    }

    static func fixture(_ name: String) throws -> Data {
        try AO3HTMLDownloadSanitizer.sanitize(rawFixture(name))
    }
}
