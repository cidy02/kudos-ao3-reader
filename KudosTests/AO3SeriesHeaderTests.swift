import Foundation
import Testing
@testable import Kudos

/// The AO3 series header's strings (board 24): every fact the old card showed
/// stays in the facts line, and the preserve button carries the series' count.
@MainActor
struct AO3SeriesHeaderTests {
    private func series(
        id: Int = 1, fandoms: [String] = [], words: Int? = nil, workCount: Int? = nil, bookmarks: Int? = nil,
        complete: Bool? = nil, restricted: Bool = false, date: String = ""
    ) -> AO3SeriesSummary {
        AO3SeriesSummary(
            id: id, title: "The Coast Road", creatorNames: ["inkwell_moth"], creatorIdentities: [],
            fandoms: fandoms, summary: "", words: words, workCount: workCount, bookmarkCount: bookmarks,
            dateUpdated: date, isComplete: complete, isRestricted: restricted,
            url: URL(string: "https://archiveofourown.org/series/1")!
        )
    }

    @Test func factsKeepEveryFigureInOrder() {
        let text = AO3SeriesDetailView.facts(for: series(
            words: 141_000, workCount: 3, bookmarks: 1, complete: false, restricted: true, date: "2026-10-23"
        ))
        // T-552 (owner 11-16): dates read through the system's abbreviated format, e.g. "Oct 23, 2026".
        let date = WorkStat.displayDate("2026-10-23")
        #expect(text == "3 works · 141,000 words · 1 bookmark · restricted · in progress · \(date)")
    }

    @Test func factsSkipWhatAO3DidNotPrint() {
        #expect(AO3SeriesDetailView.facts(for: series(workCount: 1, complete: true)) == "1 work · complete")
    }

    @Test func eyebrowFallsBackToSeries() {
        #expect(AO3SeriesDetailView.eyebrow(for: series()) == "SERIES")
    }

    @Test func preserveTitleCarriesTheCount() {
        #expect(AO3SeriesDetailView.preserveTitle(count: 3) == "Preserve all 3")
        #expect(AO3SeriesDetailView.preserveTitle(count: nil) == "Preserve all")
    }

    @Test func navigationStubParsesSeriesURLsAndRejectsInvalidOnes() throws {
        let absolute = try #require(AO3SeriesSummary.navigationStub(
            title: "The Hoth Run",
            urlString: "https://archiveofourown.org/series/4242"
        ))
        #expect(absolute.id == 4242)
        #expect(absolute.title == "The Hoth Run")
        #expect(absolute.url.absoluteString == "https://archiveofourown.org/series/4242")

        let relative = try #require(AO3SeriesSummary.navigationStub(
            title: "The Coast Road",
            urlString: "/series/9001"
        ))
        #expect(relative.id == 9001)
        #expect(relative.url.absoluteString == "https://archiveofourown.org/series/9001")

        let cached = try #require(AO3SeriesSummary.navigationStub(
            title: "The Coast Road",
            urlString: "",
            seriesID: 77,
            words: 141_000,
            workCount: 3,
            isComplete: false
        ))
        #expect(cached.id == 77)
        #expect(cached.words == 141_000)
        #expect(cached.workCount == 3)
        #expect(cached.isComplete == false)

        #expect(AO3SeriesSummary.navigationStub(title: "   ", urlString: "/series/9") == nil)
        #expect(AO3SeriesSummary.navigationStub(title: "Not AO3", urlString: "https://example.com/series/9") == nil)
        #expect(AO3SeriesSummary.navigationStub(title: "Not Series", urlString: "https://archiveofourown.org/works/9") == nil)
    }

    @Test func seriesHandoffPushesOnceOnItsOriginEvenAfterSwitchingTabs() async throws {
        let router = AppRouter()
        let origin = AO3SeriesPushHandoff()
        let destination = AO3SeriesPushHandoff()
        let first = series()
        let second = series(id: 2)
        var browsePushes: [Int] = []
        var searchPushes: [Int] = []
        router.selection = .browse
        let push = try #require(origin.start(first, prepare: router.suppressCardNavigationForNestedLink) {
            browsePushes.append($0.id)
        })
        #expect(browsePushes.isEmpty)
        #expect(router.shouldSuppressCardNavigation)

        router.selection = .search
        let duplicate = origin.start(second, prepare: {}) { browsePushes.append($0.id) }
        let otherStackPush = try #require(destination.start(second, prepare: {}) { searchPushes.append($0.id) })
        #expect(duplicate == nil)
        await push.value
        await otherStackPush.value
        #expect(browsePushes == [first.id])
        #expect(searchPushes == [second.id])
        #expect(router.selection == .search)

        let nextPush = try #require(origin.start(second, prepare: {}) { browsePushes.append($0.id) })
        await nextPush.value
        #expect(browsePushes == [first.id, second.id])
    }

    @Test func dismissingTheOriginSheetCancelsItsPendingSeriesPush() async throws {
        let handoff = AO3SeriesPushHandoff()
        var pushed: [Int] = []
        let target = series()
        let pending = try #require(handoff.start(target, prepare: {}) { pushed.append($0.id) })

        handoff.cancel()
        await pending.value
        #expect(pushed.isEmpty)

        let next = try #require(handoff.start(target, prepare: {}) { pushed.append($0.id) })
        await next.value
        #expect(pushed == [target.id])
    }
}
