import SwiftUI
import Testing
@testable import Kudos

/// The sidebar's clock in a test's hand.
@MainActor
final class HandClock: HomeDrawerClock {
    private var frame: ((TimeInterval) -> Void)?
    private(set) var runs = 0
    var isRunning: Bool { frame != nil }

    func run(_ frame: @escaping (TimeInterval) -> Void) {
        runs += 1
        self.frame = frame
    }

    func stop() { frame = nil }

    /// Shows the frame `seconds` after the start.
    func show(_ seconds: TimeInterval) { frame?(seconds) }

    /// Long enough for any way to be over.
    func finish() { frame?(10) }
}

/// Home's sidebar without its views: what each finger, tap and finished movement does.
@MainActor
struct HomeDrawerModelTests {
    private final class Outcome {
        var shortcuts: [HomeDrawerShortcut] = []
        var opened = 0
        var closed = 0
    }

    private func made() -> (model: HomeDrawerModel, clock: HandClock, outcome: Outcome) {
        let clock = HandClock()
        let outcome = Outcome()
        let model = HomeDrawerModel(clock: clock)
        model.onOpen = { outcome.opened += 1 }
        model.onShortcut = { outcome.shortcuts.append($0) }
        model.onClose = { outcome.closed += 1 }
        model.setOffered(true)
        return (model, clock, outcome)
    }

    // MARK: Buttons

    @Test func itIsInTheTreeUntilItHasClosed() {
        let (model, clock, outcome) = made()
        #expect(!model.isPresented)
        model.open()
        #expect(model.isPresented && model.isOpen)
        #expect(model.progress == 0, "It starts where the page is")
        clock.show(0.1)
        #expect(model.progress > 0.1 && model.progress < 0.9)
        #expect(outcome.opened == 0)
        clock.finish()
        #expect(model.isPresented && model.progress == 1 && !clock.isRunning)
        #expect(outcome.opened == 1)

        model.close()
        clock.show(0.1)
        #expect(model.isPresented, "It must stay until the page is back over it")
        #expect(!model.isOpen && model.progress > 0)
        clock.finish()
        #expect(!model.isPresented && model.progress == 0 && !clock.isRunning)
        #expect(outcome.closed == 1 && outcome.shortcuts.isEmpty && outcome.opened == 1)
    }

    @Test(arguments: HomeDrawerShortcut.allCases)
    func aShortcutOpensOnceAndRightAway(shortcut: HomeDrawerShortcut) {
        let (model, clock, outcome) = made()
        model.open()
        clock.finish()
        model.choose(shortcut)
        #expect(outcome.shortcuts == [shortcut] && model.progress == 1, "Its page is there before anything moves")
        clock.show(0.1)
        // A second tap on this row or another one, and one on the page, while it closes.
        model.choose(shortcut)
        model.choose(.collections)
        model.close()
        #expect(clock.runs == 2)
        #expect(model.isPresented && outcome.closed == 0)
        clock.finish()
        #expect(!model.isPresented && outcome.closed == 1)
        #expect(outcome.shortcuts == [shortcut])
    }

    /// The router says that Home was left. That is the shortcut's own doing and cuts no movement short.
    @Test func onItsWayToAShortcutsPageItClosesInItsOwnTime() {
        let (model, clock, outcome) = made()
        model.open()
        clock.finish()
        model.choose(.wantToRead)
        model.homeWasLeft()
        clock.show(0.1)
        let halfWay = model.progress
        #expect(halfWay > 0.1 && halfWay < 0.9 && clock.isRunning)
        // The page in front is Library's. Neither a button nor a finger brings the sidebar back over it.
        model.letGoAndClose()
        model.open()
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: 0.5)
        model.endDrag(.anywhere, velocity: 5)
        #expect(model.progress == halfWay && !model.isOpen && clock.isRunning)
        // Works that must be covered, or the app in the background, still end it at once.
        model.closeAtOnce()
        #expect(!model.isPresented && model.progress == 0 && !clock.isRunning)
        #expect(outcome.shortcuts == [.wantToRead] && outcome.closed == 0)

        // Any other way out of Home does as well, and the next time is like the first.
        model.open()
        clock.show(0.1)
        model.homeWasLeft()
        #expect(!model.isPresented && model.progress == 0)
        model.open()
        #expect(model.isOpen)
    }

    @Test func openingAgainBeforeItHasClosedTurnsItRound() {
        let (model, clock, outcome) = made()
        model.open()
        clock.finish()
        model.close()
        clock.show(0.1)
        let halfWay = model.progress
        model.open()
        #expect(model.progress == halfWay, "It turns round where it is")
        clock.finish()
        #expect(model.isPresented && model.isOpen && model.progress == 1)
        #expect(outcome.closed == 0)
    }

    @Test func turningRoundHalfWayKeepsTheSpeed() {
        let (model, clock, _) = made()
        model.open()
        for frame in 1...8 { clock.show(Double(frame) / 60) }
        let turn = model.progress
        #expect(turn > 0.3 && turn < 0.9)
        model.close()
        clock.show(1.0 / 60)
        #expect(model.progress > turn, "It stopped dead before it turned")
        clock.finish()
        #expect(!model.isPresented && model.progress == 0)

        // And a finger that had it at rest leaves no speed behind.
        model.open()
        clock.show(0.1)
        model.beginDrag()
        let held = model.progress
        model.cancelDrag()
        clock.show(1.0 / 60)
        #expect(abs(model.progress - held) < 0.03)
    }

    // MARK: The finger

    @Test func aGrabTakesThePageWhereItIsAndNotWhereItWasGoing() {
        let (model, clock, _) = made()
        model.open()
        clock.show(0.1)
        let halfWay = model.progress
        model.beginDrag()
        #expect(model.progress == halfWay && !clock.isRunning)
        model.drag(by: 0.1)
        #expect(abs(model.progress - halfWay - 0.1) < 0.0001)
        model.drag(by: 5)
        #expect(model.progress > 1 && model.progress < 1 + HomeDrawerMotion.give)
        model.drag(by: -5)
        #expect(model.progress == 0)
    }

    @Test func aGrabWhileItClosesKeepsItFromClosing() {
        let (model, clock, outcome) = made()
        model.open()
        clock.finish()
        model.close()
        clock.show(0.05)
        model.beginDrag()
        clock.finish()
        #expect(model.isPresented, "A movement that was taken over has no end")
        #expect(outcome.closed == 0)

        model.drag(by: 0.3)
        model.endDrag(velocity: 0)
        clock.finish()
        #expect(model.isPresented && model.isOpen && model.progress == 1)
        #expect(outcome.closed == 0)
    }

    @Test func pastItsEndItGivesALittleAndComesBack() {
        // Without a step at the end, less and less, and never so far that the strip is gone.
        let places = (0...40).map { HomeDrawerMotion.place(ofPull: 0.9 + CGFloat($0) * 0.01) }
        let steps = zip(places, places.dropFirst()).map { $1 - $0 }
        #expect(steps.allSatisfy { $0 > 0 && $0 < 0.0101 })
        #expect(steps.last! < steps[12] && steps[12] < steps[5])
        #expect(HomeDrawerMotion.place(ofPull: 50) < 1 + HomeDrawerMotion.give)
        for width in [320.0, 375, 393, 440] {
            let drawer = HomeDrawerMetrics.drawerWidth(in: width)
            #expect(drawer * (1 + HomeDrawerMotion.give) < width - 20)
        }

        let (model, clock, _) = made()
        model.open()
        clock.finish()
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: 0.15)
        let pulled = model.progress
        #expect(pulled > 1.02)
        model.endDrag(.anywhere, velocity: 0)
        clock.show(0.016)
        let caught = model.progress
        #expect(model.isOpen && caught > 1 && caught < pulled)
        // Caught on its way back, past the end, it stays under the finger.
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: 0)
        #expect(abs(model.progress - caught) < 0.0001)
        model.endDrag(.anywhere, velocity: 0)
        clock.finish()
        #expect(model.isOpen && model.progress == 1)
    }

    @Test func aReleaseGoesOnFromTheFinger() {
        let (model, clock, _) = made()
        model.beginDrag()
        model.drag(by: 0.4)
        model.endDrag(velocity: 2)
        #expect(model.isOpen && model.progress == 0.4)
        clock.show(0.016)
        #expect(model.progress > 0.4 && model.progress < 0.5, "One frame on, and not at its end")
    }

    @Test func aCancelledDragGoesBackToWhereItCameFrom() {
        let (model, clock, outcome) = made()
        model.beginDrag()
        model.drag(by: 0.9)
        model.cancelDrag()
        #expect(!model.isOpen && model.progress == 0.9)
        clock.finish()
        #expect(!model.isPresented && outcome.closed == 1)

        model.open()
        clock.finish()
        model.beginDrag()
        model.drag(by: -0.9)
        model.cancelDrag()
        clock.finish()
        #expect(model.isOpen && model.progress == 1)
    }

    @Test func aSecondFingerNeitherMovesThePageNorLetsGoOfIt() {
        let (model, clock, _) = made()
        model.beginDrag(.fromEdge)
        model.drag(.fromEdge, by: 0.3)
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: 0.9)
        model.endDrag(.anywhere, velocity: 9)
        model.cancelDrag(.anywhere)
        #expect(model.progress == 0.3)
        #expect(clock.runs == 0)
        model.endDrag(.fromEdge, velocity: 9)
        clock.finish()
        #expect(model.isOpen)
        // And the next pull is anyone's.
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: -0.8)
        model.endDrag(.anywhere, velocity: 0)
        #expect(!model.isOpen)
    }

    /// The place counts at rest, and a flick counts more than the place.
    @Test(arguments: [
        (0.4, 0.0, false), (0.6, 0.0, true), (0.1, 3.0, true), (0.9, -3.0, false),
        (0.4, 1.0, true), (0.55, -1.0, false),
        // A light flick over a quarter of the way, and the same way at a crawl.
        (0.25, 1.2, true), (0.75, -1.2, false), (0.25, 0.3, false), (0.75, -0.3, true)
    ])
    func aReleaseLooksAhead(position: Double, velocity: Double, opens: Bool) {
        #expect(HomeDrawerMotion.settlesOpen(at: position, velocity: velocity) == opens)
    }

    // MARK: The way there

    /// Sixty frames a second until it has arrived.
    private func way(from start: CGFloat, to target: CGFloat, velocity: CGFloat = 0) -> [CGFloat] {
        var places: [CGFloat] = []
        for frame in 1...200 {
            let time = Double(frame) / 60
            guard let place = HomeDrawerMotion.position(from: start, to: target, velocity: velocity, after: time)
            else { return places }
            places.append(place)
        }
        return places
    }

    @Test func itArrivesSoonAndWithoutAJump() {
        for (start, target, velocity) in [(0.0, 1.0, 0.0), (1, 0, 0), (0.4, 1, 2), (0.6, 0, -4), (0.98, 1, 12)] {
            let places = way(from: start, to: target, velocity: velocity)
            #expect(places.count > 3 && places.count < 60, "\(places.count) frames from \(start) to \(target)")
            #expect(abs((places.last ?? 9) - target) < 0.02, "It jumps the last bit from \(places.last ?? 9)")
            let steps = zip([start] + places, places).map { abs($1 - $0) }
            #expect((steps.max() ?? 1) < 0.2, "A step of \(steps.max() ?? 1)")
        }
    }

    /// Nobody waits for it: nearly there after a fifth of a second, and closed after a quarter.
    @Test func aButtonMovesItQuicklyAndWithoutABounce() {
        let opening = way(from: 0, to: 1)
        #expect(opening[11] > 0.95)
        #expect((opening.max() ?? 9) < 1.005)
        #expect(way(from: 1, to: 0).count <= 16)
        // Only a throw runs past its end, and by a few points.
        let thrown = way(from: 0.4, to: 1, velocity: 2).max() ?? 9
        #expect(thrown > 1.005 && thrown < 1.02)
    }

    @Test func itCarriesTheReleaseSpeedButNeverFarPastItsEnd() {
        // The first frame moves as fast as the finger did.
        let first = way(from: 0.4, to: 1, velocity: 2)[0]
        #expect(abs(first - 0.4 - 2.0 / 60) < 0.03)
        // Let go while moving the other way: it follows for a moment and turns round.
        #expect(way(from: 0.5, to: 1, velocity: -4)[0] < 0.5)
        // A hard flick just short of the end.
        #expect((way(from: 0.98, to: 1, velocity: 40).max() ?? 9) < 1.002)
        #expect((way(from: 0.1, to: 1, velocity: 40).max() ?? 9) < 1.06)
        // It never goes past its own place on the way home.
        #expect((way(from: 0.9, to: 0, velocity: -40).min() ?? -1) >= 0)
    }

    // MARK: Leaving

    @Test func leavingHomeClosesItAtOnce() {
        let (model, clock, outcome) = made()
        model.open()
        clock.finish()
        model.close()
        clock.show(0.1)
        #expect(model.progress > 0.1)
        model.closeAtOnce()
        #expect(!model.isPresented && !model.isOpen && model.progress == 0)
        clock.finish()
        #expect(outcome.closed == 0)

        // The finger was still down.
        model.beginDrag()
        model.drag(by: 0.7)
        model.closeAtOnce()
        model.drag(by: 0.8)
        model.endDrag(velocity: 5)
        #expect(!model.isPresented && model.progress == 0 && !clock.isRunning)
    }

    @Test func anotherPageOverHomeClosesItAlsoOutOfAHand() {
        let (model, clock, outcome) = made()
        model.letGoAndClose()
        #expect(!model.isPresented && !clock.isRunning)

        model.beginDrag()
        model.drag(by: 0.7)
        model.letGoAndClose()
        #expect(model.progress == 0.7 && !model.isOpen, "It goes home from where it is")
        model.drag(by: 0.9)
        model.endDrag(velocity: 5)
        #expect(model.progress == 0.7 && !model.isOpen)

        // Nor can it be caught on its way.
        clock.show(0.05)
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: 0.5)
        model.endDrag(.anywhere, velocity: 5)
        model.open()
        #expect(!model.isOpen && clock.isRunning)
        clock.finish()
        #expect(!model.isPresented && model.progress == 0)

        // Closed, it opens again as ever.
        #expect(outcome.closed == 1)
        model.open()
        clock.finish()
        #expect(model.isOpen && model.progress == 1)
    }

    @Test func aWindowWithoutOneNeverOpensIt() {
        let (model, _, _) = made()
        model.open()
        model.setOffered(false)
        #expect(!model.isPresented)
        model.open()
        model.beginDrag()
        #expect(!model.isPresented)
    }

    // MARK: Reduce Motion

    @Test func underReduceMotionNothingFollowsTheFingerAndTheReleaseFades() {
        let (model, clock, _) = made()
        model.reduceMotion = true
        model.beginDrag()
        model.drag(by: 0.8)
        #expect(model.progress == 0)
        model.endDrag(velocity: 4)
        clock.show(SkeletonHandoffTiming.reduceMotionCrossFade / 2)
        #expect(abs(model.progress - 0.5) < 0.0001)
        clock.show(SkeletonHandoffTiming.reduceMotionCrossFade)
        #expect(model.isOpen && model.progress == 1 && !clock.isRunning)
    }

    // MARK: Which windows, and how wide

    @Test(arguments: [320.0, 375, 393, 402, 440, 500])
    func aStripWideEnoughToTapStaysVisible(width: Double) {
        let drawer = HomeDrawerMetrics.drawerWidth(in: width)
        #expect(width - drawer >= 44)
        #expect(drawer >= width * 0.8)
    }

    @Test func aNarrowWindowGivesTheStripItsFortyFourPointsFirst() {
        #expect(HomeDrawerMetrics.drawerWidth(in: 200) == 156)
        #expect(HomeDrawerMetrics.drawerWidth(in: 30) == 0)
    }

    @Test func onlyAnUprightPhoneHasOne() {
        func offered(_ width: CGFloat, phone: Bool = true, duo: Bool = false) -> Bool {
            HomeDrawerMetrics.isOffered(width: width, isPhone: phone, isDuo: duo)
        }
        #expect(offered(320) && offered(393) && offered(440))
        #expect(!offered(0), "Not measured yet")
        #expect(!offered(852), "A phone on its side keeps its ordinary layout")
        #expect(!offered(393, duo: true))
        #expect(!offered(393, phone: false), "An iPad's narrow window")
    }
}
