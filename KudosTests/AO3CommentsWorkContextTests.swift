import Foundation
import Testing
@testable import Kudos

/// A work or chapter page fetched for its comments also carries the work header.
/// The comments screen takes the work's summary fields from that same response, so
/// it never fetches the work page a second time just for rating, fandoms or chapters.
@MainActor
struct AO3CommentsWorkContextTests {
    final class BundleAnchor {}

    private func fixture(_ name: String) throws -> String {
        let url = try #require(
            Bundle(for: BundleAnchor.self).url(forResource: name, withExtension: "html")
        )
        return try String(contentsOf: url, encoding: .utf8)
    }

    @Test func aChapterCommentsPageCarriesTheWorkSummary() throws {
        let page = try AO3Client.parseCommentsPage(fixture("ao3_chapter_comments_page"), page: 1)
        let context = try #require(page.workContext)

        #expect(context.title == "The Lantern Keeper")
        #expect(context.rating == "General Audiences")
        #expect(context.fandoms == ["Original Work"])
        #expect(context.chapters == "2/5")
        #expect(page.workAuthors == ["invented_writer"])
        #expect(!context.merging(AO3CommentsWorkContext(
            title: "", authors: page.workAuthors, authorIdentities: page.workAuthorIdentities
        )).needsSummaryEnrichment)
    }

    @Test func aPageWithoutTheWorkHeaderHasNoContext() throws {
        let page = try AO3Client.parseCommentsPage(fixture("ao3_comments_empty"), page: 1)
        #expect(page.workContext == nil)
    }
}
