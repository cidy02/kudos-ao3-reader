import SwiftSoup
import SwiftUI
import Testing
@testable import Kudos

/// What the Mac's HTML reader draws from a saved copy: the author's formatting, and every
/// paragraph on its own.
struct HTMLReaderStyledTextTests {
    private func blocks(_ html: String) throws -> [HTMLReaderDocument.Block] {
        let body = try #require(SwiftSoup.parseBodyFragment(html).body())
        return HTMLReaderDocument.render([body], skippingFirstHeading: false)
    }

    private func words(_ block: HTMLReaderDocument.Block) -> String {
        block.prefix + block.runs.map(\.text).joined()
    }

    /// The attributes of the run that starts with `word`.
    private func run(_ word: String, in text: AttributedString) throws -> AttributedString.Runs.Run {
        try #require(text.runs.first { String(text[$0.range].characters).hasPrefix(word) })
    }

    @Test func theAuthorsFormattingIsDrawn() throws {
        let block = try #require(blocks(
            "<p>plain <em>slanted</em> <strong>heavy</strong> <del>gone</del> <u>under</u> <sup>up</sup></p>"
        ).first)
        let text = HTMLReaderStyledText.text(for: block, size: 20)
        #expect(String(text.characters) == "plain slanted heavy gone under up")
        #expect(try run("plain", in: text).swiftUI.font == .system(size: 20, weight: .regular, design: .default))
        #expect(try run("slanted", in: text).swiftUI.font == .system(size: 20, weight: .regular, design: .default).italic())
        #expect(try run("heavy", in: text).swiftUI.font == .system(size: 20, weight: .bold, design: .default))
        #expect(try run("gone", in: text).swiftUI.strikethroughStyle != nil)
        #expect(try run("under", in: text).swiftUI.underlineStyle != nil)
        #expect(try (run("up", in: text).swiftUI.baselineOffset ?? 0) > 0)
        #expect(try run("plain", in: text).swiftUI.strikethroughStyle == nil)
    }

    @Test func aHeadingIsLargerAndAListKeepsItsMarks() throws {
        let made = try blocks("<h2>Interlude</h2><ol><li>One</li><li>Two</li></ol><hr><p>End</p>")
        #expect(made.map(words) == ["Interlude", "1. One", "2. Two", "", "End"])
        #expect(made[3].kind == .rule)
        let heading = HTMLReaderStyledText.text(for: made[0], size: 20)
        #expect(try run("Interlude", in: heading).swiftUI.font == .system(size: 26, weight: .bold, design: .default))
    }

    @Test func aPlayerThatIsntSavedSaysSo() throws {
        let made = try blocks("<p>Listen: <span class=\"kudos-missing-media\"></span></p>")
        #expect(made.map(words) == ["Listen: [Audio or video, on the work's page on AO3]"])
    }

    /// Scene breaks that were never closed put the rest of a chapter ever deeper. Its
    /// paragraphs stay apart all the same.
    @Test(arguments: [10, 95, 96, 97, 300])
    func aDeepChapterKeepsItsParagraphs(_ depth: Int) throws {
        let html = String(repeating: "<div>", count: depth) + "<p>One <em>and</em> a half</p><p>Two<br>lines</p><hr><p>Three</p>"
            + String(repeating: "</div>", count: depth)
        let made = try blocks(html)
        #expect(made.map(words) == ["One and a half", "Two\u{2028}lines", "", "Three"])
        #expect(made[2].kind == .rule)
    }
}
