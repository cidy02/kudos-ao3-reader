import Foundation
import Testing
@testable import Kudos

@Suite("Reader chapter scrub")
struct ReaderChapterScrubTests {
    @Test func singlePageChapterIsAlwaysPageOne() {
        #expect(ReaderChapterScrub.page(sliderValue: 0, pageCount: 1) == 1)
        #expect(ReaderChapterScrub.page(sliderValue: 1, pageCount: 1) == 1)
        #expect(ReaderChapterScrub.pageLabel(sliderValue: 0.5, pageCount: 1) == "Page 1 of 1")
    }

    @Test func endpointsMapToFirstAndLastPage() {
        #expect(ReaderChapterScrub.page(sliderValue: 0, pageCount: 12) == 1)
        #expect(ReaderChapterScrub.page(sliderValue: 1, pageCount: 12) == 12)
    }

    @Test func midTrackRoundsToNearestPage() {
        // 12 pages → 11 steps; 0.5 → index 6 → page 7.
        #expect(ReaderChapterScrub.page(sliderValue: 0.5, pageCount: 12) == 7)
        #expect(ReaderChapterScrub.pageLabel(sliderValue: 0.5, pageCount: 12) == "Page 7 of 12")
    }

    @Test func positionIndexMatchesPageMinusOne() {
        #expect(ReaderChapterScrub.positionIndex(sliderValue: 0, pageCount: 12) == 0)
        #expect(ReaderChapterScrub.positionIndex(sliderValue: 1, pageCount: 12) == 11)
        #expect(ReaderChapterScrub.positionIndex(sliderValue: 0.5, pageCount: 12) == 6)
    }

    @Test func clampsOutOfRangeValues() {
        #expect(ReaderChapterScrub.page(sliderValue: -1, pageCount: 10) == 1)
        #expect(ReaderChapterScrub.page(sliderValue: 2, pageCount: 10) == 10)
    }

    @Test func snapsToOriginWhenPageMatches() {
        // 12 pages → page boundaries are wide; any value that rounds to the
        // same page as origin should pin exactly to origin.
        let origin = 0.40
        let originPage = ReaderChapterScrub.page(sliderValue: origin, pageCount: 12)
        // Nearby track value on the same page. 0.40 rounds to index 4 (page 5),
        // whose window only spans slider values in [0.318, 0.409] — 0.42 already
        // crosses into index 5 (page 6), so it isn't actually "same page" as the
        // test originally assumed. 0.405 stays inside the window.
        let samePage = 0.405
        #expect(ReaderChapterScrub.page(sliderValue: samePage, pageCount: 12) == originPage)
        #expect(
            ReaderChapterScrub.snapped(value: samePage, toOrigin: origin, pageCount: 12)
                == origin
        )
        // Farther value that still maps to a different page must not snap.
        let otherPage = 0.90
        #expect(ReaderChapterScrub.page(sliderValue: otherPage, pageCount: 12) != originPage)
        #expect(
            ReaderChapterScrub.snapped(value: otherPage, toOrigin: origin, pageCount: 12)
                == otherPage
        )
        #expect(
            ReaderChapterScrub.snapped(value: 0.50, toOrigin: nil, pageCount: 12) == 0.50
        )
    }

    @Test func theThumbSettlesOnTheChaptersEndsAndSeeksFreelyBetween() {
        func settled(_ value: Double, from origin: Double?) -> Double {
            ReaderChapterScrub.settled(value: value, origin: origin, pageCount: 101)
        }
        #expect(settled(0.004, from: 0.5) == 0)
        #expect(settled(0.996, from: 0.5) == 1)
        #expect(settled(0.03, from: 0.5) == 0.03)
        #expect(settled(0.733, from: 0.5) == 0.733)
        // The starting page still wins, and one that stands by an end keeps its neighbours reachable.
        #expect(settled(0.502, from: 0.5) == 0.5)
        #expect(settled(0.01, from: 0) == 0.01)
        #expect(settled(0.01, from: 0.02) == 0.01)
        #expect(settled(0.99, from: 1) == 0.99)
    }

    /// In a long chapter the end magnet reaches no further than the first and last pages, so a
    /// drag can still stop on page 2 and on the page before the last.
    @Test(arguments: [61, 101, 400]) func pagesBesideTheEndsStayReachable(pageCount: Int) {
        let step = 1 / Double(pageCount - 1)
        for page in [2, 3, pageCount - 2, pageCount - 1] {
            let value = Double(page - 1) * step
            let settled = ReaderChapterScrub.settled(value: value, origin: 0.5, pageCount: pageCount)
            #expect(ReaderChapterScrub.page(sliderValue: settled, pageCount: pageCount) == page)
        }
        #expect(ReaderChapterScrub.settled(value: step * 0.4, origin: 0.5, pageCount: pageCount) == 0)
        #expect(ReaderChapterScrub.settled(value: 1 - step * 0.4, origin: 0.5, pageCount: pageCount) == 1)
    }

    @Test func aSnapPointTicksOnceOnArrival() {
        func stop(_ value: Double) -> ReaderChapterScrub.Stop {
            .init(page: ReaderChapterScrub.page(sliderValue: value, pageCount: 101),
                  detent: ReaderChapterScrub.detent(at: value, origin: 0.5, pageCount: 101))
        }
        #expect(ReaderChapterScrub.tick(from: stop(0.03), to: stop(0)) == .snap)
        #expect(ReaderChapterScrub.tick(from: stop(0), to: stop(0)) == nil)
        #expect(ReaderChapterScrub.tick(from: stop(0), to: stop(0.03)) == .page)
        #expect(ReaderChapterScrub.tick(from: stop(0.6), to: stop(0.5)) == .snap)
        #expect(ReaderChapterScrub.tick(from: stop(0.6), to: stop(0.7)) == .page)
        #expect(ReaderChapterScrub.tick(from: nil, to: stop(0.5)) == nil)
        #expect(ReaderChapterScrub.tick(from: stop(0), to: nil) == nil)
    }

    /// From every page, in chapters of any length, a VoiceOver step moves until the end is reached.
    @Test(arguments: [2, 3, 7, 12, 101]) func voiceOverIsNeverHeldByASnapPoint(pageCount: Int) {
        for forward in [true, false] {
            var value = forward ? 0.0 : 1.0
            var page = ReaderChapterScrub.page(sliderValue: value, pageCount: pageCount)
            let last = forward ? pageCount : 1
            for _ in 0 ..< pageCount where page != last {
                value = ReaderChapterScrub.adjusted(value: value, forward: forward, pageCount: pageCount)
                let next = ReaderChapterScrub.page(sliderValue: value, pageCount: pageCount)
                #expect(forward ? next > page : next < page)
                page = next
            }
            #expect(page == last)
        }
    }

    @Test func deviationUsesPageNotRawTrack() {
        // Same page after rounding → not deviated even if track values differ slightly.
        #expect(
            ReaderChapterScrub.isDeviatedFromOrigin(
                sliderValue: 0.50, origin: 0.51, pageCount: 12
            ) == false
        )
        #expect(
            ReaderChapterScrub.isDeviatedFromOrigin(
                sliderValue: 0.90, origin: 0.10, pageCount: 12
            ) == true
        )
        #expect(
            ReaderChapterScrub.isDeviatedFromOrigin(
                sliderValue: 0.5, origin: nil, pageCount: 12
            ) == false
        )
    }
}
