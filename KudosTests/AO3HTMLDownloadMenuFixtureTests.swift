import Foundation
import Testing
@testable import Kudos

/// The work-page fixtures T-674's `acquire` will hand to `parseWorkMetadata`.
/// The parser is what `AO3Client.workMetadata` calls after the GET
/// (`AO3Client.swift:1998`). A menu fixture that omits the title, tags, words
/// and chapters throws `AO3Error.parse` at the guard (`:2174-2178`) before any
/// format can be chosen.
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
        let metadata = try AO3Client.parseWorkMetadata(
            from: try html("ao3_download_chapter_page"),
            workID: 900000002
        )
        #expect(metadata.title == "Two Nights")
        #expect(metadata.rating == "Teen And Up Audiences")
        #expect(metadata.fandoms == ["Original Work"])
        #expect(metadata.words == 41)
        #expect(metadata.chapters == "2/2")
        #expect(metadata.isComplete == true)
    }

    @Test func adultInterstitialIsNotWorkMetadata() throws {
        #expect(throws: AO3Error.parse) {
            try AO3Client.parseWorkMetadata(
                from: try html("ao3_download_adult_interstitial"),
                workID: 900000001
            )
        }
    }
}
