import Foundation
import SwiftSoup
import Testing
@testable import Kudos

/// The work-page fixtures T-674's `acquire` will hand to `parseWorkMetadata`.
/// The parser is what `AO3Client.workMetadata` calls after the GET
/// (`AO3Client.swift:1998`). A menu fixture that omits the title, tags, words
/// and chapters throws `AO3Error.parse` at the guard (`:2174-2178`) before any
/// format can be chosen. The adult interstitial does not: its blurb has
/// `dl.stats` words and chapters (`AO3Client.swift:2054-2060`).
struct AO3HTMLDownloadMenuFixtureTests {
    private func html(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/\(name).html")
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func workMenusCarryMetadataTheParserAccepts() throws {
        for name in [
            "ao3_download_work_menu",
            "ao3_download_work_menu_html_only",
            "ao3_download_work_menu_unavailable"
        ] {
            let metadata = try AO3Client.parseWorkMetadata(from: try html(name), workID: 900000001)
            #expect(metadata.title == "Sodium Lamp")
            #expect(metadata.authors == ["Riley (riley)"])
            #expect(metadata.rating == "General Audiences")
            #expect(metadata.fandoms == ["Original Work"])
            #expect(metadata.words == 26)
            #expect(metadata.chapters == "1/1")
        }
    }

    @Test func chapterPageAfterTheRedirectParsesAsTheChapteredWork() throws {
        let page = try html("ao3_download_chapter_page")
        let metadata = try AO3Client.parseWorkMetadata(from: page, workID: 900000002)
        #expect(metadata.title == "Two Nights")
        #expect(metadata.rating == "Teen And Up Audiences")
        #expect(metadata.fandoms == ["Original Work"])
        #expect(metadata.words == 41)
        #expect(metadata.chapters == "2/2")
        #expect(metadata.isComplete == true)

        // The trusted menu renders the chapter index, then the download list.
        // Both are `ul.expandable.secondary` (_work_header_navigation.html.erb:29
        // and :112). A selector that takes the first list reads the index.
        let doc = try SwiftSoup.parse(page)
        let lists = try doc.select("ul.work.navigation.actions ul.expandable.secondary").array()
        #expect(lists.count == 2)
        let index = try #require(lists.first)
        #expect(try index.attr("id") == "chapter_index")
        let indexHrefs = try index.select("a").array().map { try $0.attr("href") }
        #expect(indexHrefs.contains("/works/900000002/navigate"))
        #expect(indexHrefs.allSatisfy { !$0.contains("/downloads/") })
        let download = try #require(lists.last)
        let downloadHrefs = try download.select("a").array().map { try $0.attr("href") }
        #expect(downloadHrefs.contains { $0.contains("/downloads/900000002/") && $0.contains(".epub") })
        let itemClasses = try doc.select("ul.work.navigation.actions > li").array().map { try $0.attr("class") }
        #expect(itemClasses.first == "chapter entire")
        #expect(itemClasses.contains("chapter next"))
    }

    /// The real interstitial does not throw. `h2.title` and `dd.rating.tags`
    /// are absent (`AO3Client.swift:2122`, `:2131`), and the blurb's
    /// `dl.stats` still supplies words and chapters (`:2054-2060`), so the
    /// empty-metadata guard (`:2174-2178`) lets it through. T-674 must not
    /// treat a parse error as "this is the interstitial".
    @Test func adultInterstitialIsNotWorkMetadata() throws {
        let metadata = try AO3Client.parseWorkMetadata(
            from: try html("ao3_download_adult_interstitial"),
            workID: 900000001
        )
        #expect(metadata.title.isEmpty)
        #expect(metadata.rating.isEmpty)
        #expect(metadata.words == 26)
        #expect(metadata.chapters == "1/1")
    }
}
