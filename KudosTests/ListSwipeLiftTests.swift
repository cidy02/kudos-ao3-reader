import SwiftUI
import Testing
@testable import Kudos

struct ListSwipeLiftTests {
    private let swiped = CGRect(x: 0, y: 100, width: 400, height: 80)

    private func hidden(y: CGFloat, height: CGFloat = 80, isSwiped: Bool = false) -> VerticalEdge.Set {
        ListSwipeLift.hiddenSeparators(
            of: CGRect(x: 0, y: y, width: 400, height: height), swiped: swiped, isSwiped: isSwiped
        )
    }

    @Test func onlyTheLinesASwipedRowTouchesGo() {
        #expect(hidden(y: 100, isSwiped: true) == .all)
        #expect(hidden(y: 20) == .bottom, "the row above")
        #expect(hidden(y: 180) == .top, "the row below")
        #expect(hidden(y: -60) == [])
        #expect(hidden(y: 260) == [])
    }

    @Test func nothingIsHiddenWithoutASwipeOrAFrame() {
        #expect(ListSwipeLift.hiddenSeparators(of: swiped, swiped: nil, isSwiped: false) == [])
        #expect(ListSwipeLift.hiddenSeparators(of: .null, swiped: swiped, isSwiped: false) == [])
    }

    @Test func groupedRowsRoundOnlyTheEdgeFacingTheSwipe() {
        let radius = ListSwipeLift.radius
        #expect(ListSwipeLift.cornerRadii(rounding: hidden(y: 20)) ==
            RectangleCornerRadii(bottomLeading: radius, bottomTrailing: radius))
        #expect(ListSwipeLift.cornerRadii(rounding: hidden(y: 180)) ==
            RectangleCornerRadii(topLeading: radius, topTrailing: radius))
        let allCorners = RectangleCornerRadii(
            topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius
        )
        #expect(ListSwipeLift.cornerRadii(rounding: hidden(y: 100, isSwiped: true)) == allCorners)
        #expect(ListSwipeLift.cornerRadii(rounding: hidden(y: 260)) == RectangleCornerRadii())
        let atRest = ListSwipeLift.hiddenSeparators(of: swiped, swiped: nil, isSwiped: false)
        #expect(ListSwipeLift.cornerRadii(rounding: atRest) == RectangleCornerRadii())
    }
}
