import Testing
@testable import Kudos

/// T-349: the top chrome scrolls away going down and returns going up or at the top.
struct ScrollAwayTopChromeTests {
    /// Scrolls through `offsets` in turn, well below the top.
    private func hidden(_ offsets: [Double], startingHidden: Bool = false) -> Bool {
        var travel = ScrollAwayTopChrome.Travel(isHidden: startingHidden)
        for (old, new) in zip(offsets, offsets.dropFirst()) {
            travel = ScrollAwayTopChrome.scrolled(travel, from: old, to: new, fromTop: new)
        }
        return travel.isHidden
    }

    @Test func hidesAfterThirtyTwoPointsDownSlowOrFast() {
        #expect(!hidden([200, 231]))
        #expect(hidden([200, 232]))
        #expect(hidden(stride(from: 200.0, through: 232, by: 1).map(\.self)))
    }

    @Test func showsAfterTwentyFourPointsUpSlowOrFast() {
        #expect(hidden([400, 377], startingHidden: true))
        #expect(!hidden([400, 376], startingHidden: true))
        #expect(!hidden(stride(from: 400.0, through: 376, by: -1).map(\.self), startingHidden: true))
        // However far it scrolled down first.
        #expect(!hidden([200, 900, 876]))
    }

    @Test func turningRoundStartsTheCountAgainButAWobbleDoesNot() {
        #expect(!hidden([200, 220, 210, 230]))
        #expect(hidden([200, 220, 219.5, 233]))
    }

    @Test func nearTheTopItShowsAndAStillListChangesNothing() {
        #expect(!ScrollAwayTopChrome.scrolled(.init(isHidden: true), from: 0, to: 40, fromTop: 40).isHidden)
        #expect(hidden([500, 500], startingHidden: true))
        #expect(!hidden([500, 500]))
    }
}
