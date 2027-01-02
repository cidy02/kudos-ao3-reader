import CoreGraphics
import Testing
@testable import Kudos

struct PillRailHitTests {
    @Test func theRailGivesBackExactlyWhatA44PointTapAreaAdds() {
        // A 13pt pill is 30pt high, so 44 adds 7 above and below.
        #expect(PillRailHit.margin(textSize: 13) == 7)
        // Taller than 44 already: nothing was added.
        #expect(PillRailHit.margin(textSize: 40) == 0)
    }
}
