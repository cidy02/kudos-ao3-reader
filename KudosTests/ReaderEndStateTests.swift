import Foundation
import Testing
@testable import Kudos

@MainActor
struct ReaderEndStateTests {
    private var sections: [ReaderSection] {
        [
            ReaderSection(href: "intro.xhtml", title: "Preface", kind: .preface, spineIndex: 0, storyChapterIndex: nil),
            ReaderSection(href: "one.xhtml", title: "Dawn", kind: .chapter, spineIndex: 1, storyChapterIndex: 1),
            ReaderSection(href: "map.xhtml", title: "Map", kind: .other, spineIndex: 2, storyChapterIndex: nil),
            ReaderSection(href: "two.xhtml", title: "Dusk", kind: .chapter, spineIndex: 3, storyChapterIndex: 2)
        ]
    }

    private func firstChapter() throws -> ReaderEndState.Boundary {
        try #require(ReaderEndState.Boundary.resolve(
            atPublicationEnd: false, endingSpineIndex: 1, sections: sections
        ))
    }

    @Test func onlyAnExtraForwardSwipeOpensTheChapterThenAnotherContinues() throws {
        var state = ReaderEndState()
        let arrived = try firstChapter()
        #expect(ReaderEndState.defaultEnabled)
        #expect(ReaderEndState.Boundary.resolve(
            atPublicationEnd: false, endingSpineIndex: 0, sections: sections
        ) == nil)
        let ordinary = state.handle(.forward, chapterCards: true)
        #expect(ordinary == nil && state.presented == nil)
        state.arrive(at: arrived)
        #expect(state.boundary == arrived && state.presented == nil)
        let first = state.handle(.forward, chapterCards: ReaderEndState.defaultEnabled)
        #expect(first == nil && state.presented == arrived)
        let kind = arrived.kind(isComplete: true, copyBehind: false)
        #expect(kind.heading == "End of Chapter 1")
        #expect(kind.target(hasQueue: true, canSubscribe: true, subscribed: false) == .nextChapter(3))
        let second = state.handle(.forward, chapterCards: true)
        #expect(second == 3 && state.presented == nil)
    }

    @Test func settingOffSkipsTheChapterCardButItsTabStillWorks() throws {
        var state = ReaderEndState()
        let chapter = try firstChapter()
        state.arrive(at: chapter)
        let index = state.handle(.forward, chapterCards: false)
        #expect(index == 3 && state.presented == nil)
        let tapped = state.handle(.tab, chapterCards: false)
        #expect(tapped == nil && state.presented == chapter)
        state.dismiss()
        #expect(state.presented == nil && state.boundary == chapter)
    }

    @Test(arguments: [true, false])
    func publicationEndAlwaysOpensAndNeverAdvancesOnASwipe(isComplete: Bool) throws {
        var state = ReaderEndState()
        let last = try #require(ReaderEndState.Boundary.resolve(
            atPublicationEnd: true, endingSpineIndex: 3, sections: sections
        ))
        state.arrive(at: last)
        #expect(state.presented == nil)
        let first = state.handle(.forward, chapterCards: false)
        let second = state.handle(.forward, chapterCards: false)
        #expect(first == nil && second == nil && state.presented == .publication)
        let kind = last.kind(isComplete: isComplete, copyBehind: false)
        #expect(kind.heading == (isComplete ? "The End" : "You're caught up"))
        let target: ReaderEndState.Kind.Target = isComplete ? .queue : .subscribe
        #expect(kind.target(hasQueue: true, canSubscribe: true, subscribed: false) == target)
        #expect(kind.target(hasQueue: true, canSubscribe: true, subscribed: true) == .queue)
        #expect(kind.target(hasQueue: false, canSubscribe: true, subscribed: true) == nil)
        #expect(kind.target(hasQueue: false, canSubscribe: false, subscribed: false) == nil)
        state.arrive(at: nil)
        #expect(state.presented == nil && state.boundary == nil)
    }

    @Test func scrubKeepsThePanelAliveUntilRelease() throws {
        var state = ReaderEndState()
        let chapter = try firstChapter()
        state.arrive(at: chapter)
        _ = state.handle(.tab, chapterCards: true)
        state.arrive(at: nil, scrubbing: true)
        #expect(state.presented == chapter)
        state.settle()
        #expect(state.presented == nil)
    }

    @Test func forwardFollowsBookDirectionAndUpOnlyCountsInScrollMode() {
        let left = CGSize(width: -100, height: 5)
        let up = CGSize(width: 5, height: -100)
        #expect(ReaderEndState.isForward(left, rightToLeft: false, scrolling: false))
        #expect(!ReaderEndState.isForward(left, rightToLeft: true, scrolling: false))
        #expect(!ReaderEndState.isForward(up, rightToLeft: false, scrolling: false))
        #expect(ReaderEndState.isForward(up, rightToLeft: false, scrolling: true))
        #expect(!ReaderEndState.isForward(.zero, rightToLeft: true, scrolling: true))
    }
}
