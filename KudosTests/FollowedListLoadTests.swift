import Testing
@testable import Kudos

@MainActor
struct FollowedListLoadTests {
    @Test func worksAdvanceOnlyOnLoadMoreAndStopAtTheLastPage() async throws {
        let pages = FollowedListPages()
        pages.replaceWorks(with: worksPage([1, 2, 2], current: 1, total: 2))
        #expect(pages.works.map(\.id) == [1, 2])
        #expect(pages.worksHasMore)
        #expect(!pages.loadingMoreWorks)

        try await pages.loadMore(.works, scope: { "same session" }) { next in
            #expect(next == 2)
            #expect(pages.loadingMoreWorks)
            try await pages.loadMore(.works, scope: { "same session" }) { _ in
                Issue.record("A second tap started a duplicate request.")
                return worksPage([], current: 2, total: 2)
            }
            return worksPage([2, 3, 3], current: 2, total: 2)
        }

        #expect(pages.works.map(\.id) == [1, 2, 3])
        #expect(pages.worksPage == 2)
        #expect(!pages.worksHasMore)
        #expect(!pages.loadingMoreWorks)
        try await pages.loadMore(.works, scope: { "same session" }) { _ in
            Issue.record("Started a page beyond the last page.")
            return worksPage([], current: 3, total: 3)
        }
    }

    @Test func worksKeepTheirPageWhenAFetchFailsOrTheScopeChanges() async throws {
        let pages = FollowedListPages()
        pages.replaceWorks(with: worksPage([1], current: 1, total: 3))
        var scope = "original session"

        await #expect(throws: AO3Error.notFound) {
            try await pages.loadMore(.works, scope: { scope }) { next in
                #expect(next == 2)
                throw AO3Error.notFound
            }
        }
        #expect(!pages.loadingMoreWorks)
        #expect(pages.worksHasMore)

        try await pages.loadMore(.works, scope: { scope }) { next in
            #expect(next == 2)
            scope = "new session"
            pages.replaceWorks(with: worksPage([9], current: 1, total: 1))
            return worksPage([2], current: 2, total: 3)
        }
        #expect(pages.works.map(\.id) == [9])
        #expect(pages.worksPage == 1)
        #expect(!pages.worksHasMore)
        #expect(!pages.loadingMoreWorks)
    }

    @Test func loadMoreKeepsThePageWhenTheAccountIsUnchanged() async throws {
        let pages = FollowedListPages()
        pages.series = [series(1, "Already shown")]
        pages.seriesTotal = 2

        try await pages.loadMore(.series, scope: { "signed-in:alice" }) { _ in
            AO3SubscriptionIndexPage(
                series: [series(2, "Next page")],
                authors: [],
                currentPage: 2,
                totalPages: 2
            )
        }

        #expect(pages.series.map(\.subscriptionID) == [1, 2])
        #expect(pages.seriesPage == 2)
        #expect(!pages.loadingMoreSeries)
    }

    @Test func loadMoreDropsThePageWhenTheAccountChanges() async throws {
        let pages = FollowedListPages()
        pages.series = [series(1, "Alice keeps")]
        pages.seriesPage = 1
        pages.seriesTotal = 3
        pages.authors = [author(8, "alice-author")]
        pages.authorsTotal = 2
        var scope = "signed-in:alice"

        try await pages.loadMore(.series, scope: { scope }) { _ in
            scope = "signed-in:bob"
            return AO3SubscriptionIndexPage(
                series: [series(99, "Bob's series")],
                authors: [],
                currentPage: 2,
                totalPages: 3
            )
        }
        try await pages.loadMore(.users, scope: { scope }) { _ in
            scope = "signed-in:cara"
            return AO3SubscriptionIndexPage(
                series: [],
                authors: [author(100, "Cara")],
                currentPage: 2,
                totalPages: 2
            )
        }

        #expect(pages.series.map(\.subscriptionID) == [1])
        #expect(pages.seriesPage == 1)
        #expect(pages.seriesTotal == 3)
        #expect(pages.authors.map(\.subscriptionID) == [8])
        #expect(pages.authorsPage == 1)
        #expect(!pages.loadingMoreSeries)
        #expect(!pages.loadingMoreAuthors)
    }

    private func series(_ id: Int, _ title: String) -> AO3FollowedSeries {
        AO3FollowedSeries(
            subscriptionID: id,
            title: title,
            creatorNames: [],
            creatorIdentities: [],
            seriesID: id,
            url: nil
        )
    }

    private func author(_ id: Int, _ name: String) -> AO3FollowedAuthor {
        AO3FollowedAuthor(subscriptionID: id, name: name, route: nil)
    }

    private func worksPage(_ ids: [Int], current: Int, total: Int) -> AO3SubscriptionIndexPage {
        AO3SubscriptionIndexPage(
            series: [], authors: [], currentPage: current, totalPages: total,
            works: ids.map { .subscription(id: $0, title: "Work \($0)", authors: []) }
        )
    }
}
