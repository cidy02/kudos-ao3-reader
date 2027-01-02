import Foundation
import Testing
@testable import Kudos

struct SearchJumpBackInTests {
    @Test func picksComeFromTheCachedListsInAO3sCategoryOrder() {
        let lists = [
            "Uncategorized Fandoms": [AO3Fandom(name: "Harbor Tales", workCount: 1)],
            "TV Shows": [AO3Fandom(name: "Harbor Tales", workCount: 40)]
        ]
        let picks = SearchJumpBackIn.picks(
            works: [],
            visits: [MediaBrowserView.FandomVisit(fandom: "Harbor Tales", at: Date(timeIntervalSince1970: 10))],
            lists: lists
        )
        #expect(picks.map(\.categoryID) == ["TV Shows"])
        #expect(picks.first?.workCount == 40)
    }

    @Test func aFandomNoCachedListHoldsIsLeftOut() {
        let picks = SearchJumpBackIn.picks(
            works: [],
            visits: [MediaBrowserView.FandomVisit(fandom: "Harbor Tales", at: Date(timeIntervalSince1970: 10))],
            lists: [:]
        )
        #expect(picks.isEmpty)
    }
}
