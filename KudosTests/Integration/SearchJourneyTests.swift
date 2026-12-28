import Foundation
import Testing
@testable import Kudos

extension IntegrationSuites {
    /// Searching AO3 from the search screen's own filters.
    @MainActor
    struct SearchJourneyTests {
        private typealias Work = FakeAO3.Work

        /// These filters reach AO3 in the field that means it, and only the works that fit come back.
        @Test func aFilterFindsTheWorksItNames() async throws {
            try await journey { phone in
                try await expect("title", on: phone, finds: [Work.short]) { $0.title = "Ledger" }
                try await expect("creator", on: phone, finds: [Work.unfinished, Work.adult, Work.moderated]) {
                    $0.creators = "bramblewick"
                }
                try await expect("fandom", on: phone, finds: [Work.unrated]) {
                    $0.fandom = "Tideglass Charts (Invented Series)"
                }
                try await expect("character", on: phone, finds: [Work.unrated]) { $0.characters = "Ines Marrow" }
                try await expect("relationship", on: phone, finds: [Work.threeChapters]) {
                    $0.relationships = "Wren Alder & Captain Osk"
                }
                try await expect("tag", on: phone, finds: [Work.unfinished]) { $0.additionalTags = "Tea" }
                try await expect("excluded tag", on: phone, finds: [Work.short, Work.unfinished]) {
                    $0.excludedAdditionalTags = "Lighthouses"
                }
                let explicit = [Work.adult, Work.unrated, Work.adultInChapters]
                try await expect("rating, or not rated", on: phone, finds: explicit) { $0.rating = .explicit }
                try await expect("that rating alone", on: phone, finds: [Work.unfinished]) {
                    $0.rating = .teen
                    $0.includeNotRated = false
                }
                try await expect("in progress", on: phone, finds: [Work.unfinished]) { $0.completion = .inProgress }
                try await expect("length", on: phone, finds: [Work.threeChapters]) { $0.wordsFrom = "6000" }
                try await expect("order", on: phone, finds: [Work.short, Work.threeChapters]) {
                    $0.creators = "saltmarsh"
                    $0.sort = .workTitle
                    $0.sortDirection = .ascending
                }
            }
        }

        private func expect(
            _ filter: Comment, on phone: Phone, finds expected: [Int],
            sourceLocation: SourceLocation = #_sourceLocation, _ change: (inout AO3SearchFilters) -> Void
        ) async throws {
            var filters = AO3SearchFilters()
            change(&filters)
            let page = try await phone.client.search(filters: filters)
            #expect(page.works.map(\.id) == expected, filter, sourceLocation: sourceLocation)
        }

        /// What a result says about the work is what AO3 says about it.
        @Test func aResultCarriesTheWorksOwnFacts() async throws {
            try await journey { phone in
                var filters = AO3SearchFilters()
                filters.title = "Copper Kettle"
                let work = try #require(try await phone.client.search(filters: filters).works.first)
                #expect(work.title == "Copper Kettle, Cold Morning")
                #expect(work.authors == ["bramblewick"])
                #expect(work.fandoms == ["Harbour Lights (Invented Series)"])
                #expect(work.rating == "Teen And Up Audiences")
                #expect(work.chapters == "2/?")
                #expect(work.isComplete == false)
                #expect(work.kudos == 11)
                #expect(!work.isRestricted)
            }
        }

        /// The pages of one search add up to AO3's own count, with no work twice.
        @Test func thePagesOfASearchAddUp() async throws {
            try await journey { phone in
                var filters = AO3SearchFilters()
                filters.query = "harbour"
                let first = try await phone.client.search(filters: filters)
                let second = try await phone.client.search(filters: filters, page: 2)

                #expect(first.totalPages == 2)
                #expect(first.currentPage == 1)
                #expect(second.currentPage == 2)
                let all = first.works.map(\.id) + second.works.map(\.id)
                #expect(Set(all).count == all.count)
                #expect(all.count == first.summary?.total)
                #expect(all.count == 5)

                // Going back to the first page costs AO3 nothing for ten minutes.
                _ = try await phone.client.search(filters: filters)
                #expect(try await FakeAO3.requests("GET", "/works/search").count == 2)
            }
        }

        /// Finding nothing is an answer. AO3 failing is not that answer.
        @Test func noResultsAndNoAnswerAreDifferentThings() async throws {
            try await journey { phone in
                var filters = AO3SearchFilters()
                filters.query = "submarine accountants"
                #expect(try await phone.client.search(filters: filters).works.isEmpty)

                // Also when AO3 answered this very question a while ago: longer than the page may be kept, which the
                // made-up AO3 makes a second here, and not ten minutes.
                try await FakeAO3.letPagesBeKept(seconds: 1)
                filters.query = "harbour"
                let earlier = try await phone.client.search(filters: filters)
                #expect(!earlier.works.isEmpty)
                try await Task.sleep(for: .seconds(2))
                try await FakeAO3.go(wrong: .error, at: "^/works/search", times: 10)
                await #expect(throws: AO3Error.server(status: 500)) {
                    try await phone.client.search(filters: filters)
                }
            }
        }

        /// Works for signed-in readers appear on signing in and disappear on signing
        /// out, though the same phone asked the same question each time.
        @Test func membersWorksFollowTheSession() async throws {
            try await journey { phone in
                var filters = AO3SearchFilters()
                filters.title = "Lamp Guild"
                #expect(try await phone.client.search(filters: filters).works.isEmpty)

                let auth = try await phone.signedIn()
                let found = try await phone.client.search(filters: filters, request: auth.authenticatedRequest())
                #expect(found.works.map(\.id) == [Work.membersOnly])
                #expect(found.works.first?.isRestricted == true)

                await auth.logout()
                let after = try await phone.client.search(filters: filters, request: auth.authenticatedRequest())
                #expect(after.works.isEmpty)
            }
        }
    }
}
