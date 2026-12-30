import SwiftUI
import Testing
@testable import Kudos

/// Home's sidebar without its views: what each finger, tap and finished spring does.
@MainActor
struct HomeDrawerModelTests {
    /// Applies every change at once and keeps the ends, so a test decides when a spring is over.
    private final class HeldAnimations {
        private(set) var animations: [Animation] = []
        private(set) var ends: [() -> Void] = []

        func run(_ animation: Animation, _ changes: () -> Void, _ end: @escaping () -> Void) {
            animations.append(animation)
            changes()
            ends.append(end)
        }
    }

    private final class Outcome {
        var shortcuts: [HomeDrawerShortcut] = []
        var cancels = 0
    }

    private func made() -> (model: HomeDrawerModel, held: HeldAnimations, outcome: Outcome) {
        let held = HeldAnimations()
        let outcome = Outcome()
        let model = HomeDrawerModel(animate: held.run)
        model.onShortcut = { outcome.shortcuts.append($0) }
        model.onCancel = { outcome.cancels += 1 }
        model.setOffered(true)
        return (model, held, outcome)
    }

    // MARK: Buttons

    @Test func itIsInTheTreeUntilItHasClosed() {
        let (model, held, outcome) = made()
        #expect(!model.isPresented)
        model.open()
        #expect(model.isPresented && model.isOpen && model.progress == 1)
        held.ends[0]()
        #expect(model.isPresented)

        model.close()
        #expect(model.isPresented, "It must stay until the page is back over it")
        #expect(!model.isOpen && model.progress == 0)
        held.ends[1]()
        #expect(!model.isPresented)
        #expect(outcome.cancels == 1 && outcome.shortcuts.isEmpty)
    }

    @Test(arguments: HomeDrawerShortcut.allCases)
    func aShortcutOpensOnceAndOnlyAfterTheSidebarHasClosed(shortcut: HomeDrawerShortcut) {
        let (model, held, outcome) = made()
        model.open()
        held.ends[0]()
        model.choose(shortcut)
        // A second tap on this row or another one, and one on the page, while it closes.
        model.choose(shortcut)
        model.choose(.collections)
        model.close()
        #expect(held.ends.count == 2)
        #expect(outcome.shortcuts.isEmpty)
        held.ends[1]()
        #expect(outcome.shortcuts == [shortcut])
        #expect(outcome.cancels == 0)
        held.ends[1]()
        #expect(outcome.shortcuts == [shortcut])
    }

    @Test func openingAgainBeforeItHasClosedDropsTheShortcut() {
        let (model, held, outcome) = made()
        model.open()
        model.choose(.wantToRead)
        model.open()
        held.ends.forEach { $0() }
        #expect(model.isPresented && model.isOpen)
        #expect(outcome.shortcuts.isEmpty)
    }

    // MARK: The finger

    @Test func aGrabTakesThePageWhereItIsAndNotWhereItWasGoing() {
        let (model, _, _) = made()
        model.open()
        model.live.record(0.4)
        model.beginDrag()
        #expect(model.progress == 0.4)
        model.drag(by: 0.25)
        #expect(abs(model.progress - 0.65) < 0.0001)
        model.drag(by: 5)
        #expect(model.progress == 1)
        model.drag(by: -5)
        #expect(model.progress == 0)
    }

    @Test func aGrabWhileItClosesCancelsTheShortcutAndTheOldEnd() {
        let (model, held, outcome) = made()
        model.open()
        held.ends[0]()
        model.choose(.readingNow)
        model.live.record(0.5)
        model.beginDrag()
        held.ends[1]()
        #expect(model.isPresented, "A spring that was taken over is not an end")
        #expect(outcome.shortcuts.isEmpty && outcome.cancels == 0)

        model.drag(by: 0.3)
        model.endDrag(velocity: 0)
        held.ends[2]()
        #expect(model.isPresented && model.isOpen && model.progress == 1)
        #expect(outcome.shortcuts.isEmpty)
    }

    @Test func aCancelledDragGoesBackToWhereItCameFrom() {
        let (model, held, outcome) = made()
        model.beginDrag()
        model.drag(by: 0.9)
        model.cancelDrag()
        #expect(!model.isOpen && model.progress == 0)
        held.ends[0]()
        #expect(!model.isPresented && outcome.cancels == 1)

        model.open()
        model.live.record(1)
        model.beginDrag()
        model.drag(by: -0.9)
        model.cancelDrag()
        #expect(model.isOpen && model.progress == 1)
    }

    /// The place counts at rest, and a flick counts more than the place.
    @Test(arguments: [
        (0.4, 0.0, false), (0.6, 0.0, true), (0.1, 3.0, true), (0.9, -3.0, false), (0.4, 1.0, true), (0.55, -1.0, false)
    ])
    func aReleaseLooksAhead(position: Double, velocity: Double, opens: Bool) {
        #expect(HomeDrawerMotion.settlesOpen(at: position, velocity: velocity) == opens)
    }

    @Test func aSpringCarriesTheReleaseSpeedButNeverPastItsEnd() {
        #expect(HomeDrawerMotion.settle(from: 0.3, to: 1, velocity: 0) == AppMotion.grow.full)
        // Towards the end, as a share of what is left.
        #expect(abs(HomeDrawerMotion.relativeVelocity(from: 0.5, to: 1, velocity: 2) - 4) < 0.0001)
        #expect(abs(HomeDrawerMotion.relativeVelocity(from: 0.5, to: 0, velocity: -2) - 4) < 0.0001)
        // Let go while moving the other way.
        #expect(HomeDrawerMotion.relativeVelocity(from: 0.5, to: 1, velocity: -2) < 0)
        // A hard flick just short of the end.
        let most = HomeDrawerMotion.relativeVelocity(from: 0.98, to: 1, velocity: 12)
        #expect(most < 13)
        let peak = stride(from: 0.0, through: 1.0, by: 0.005)
            .map { AppMotion.growSpring.value(target: 1.0, initialVelocity: most, time: $0) }.max() ?? 0
        #expect(peak < 1.06, "Overshoots to \(peak) of the way that was left")
        #expect(HomeDrawerMotion.relativeVelocity(from: 1, to: 1, velocity: 12) == 0)
    }

    /// The page may be drawn once for the release and the spring together. Then a last step without an
    /// animation would take the whole way with it, and the page would jump.
    @Test func aReleaseLeavesTheLastStepToTheSpring() {
        var drawn: [CGFloat] = []
        var model: HomeDrawerModel!
        model = HomeDrawerModel { _, changes, _ in
            drawn.append(model.progress)
            changes()
        }
        model.setOffered(true)
        model.beginDrag()
        model.drag(by: 0.4)
        model.endDrag(at: 0.6, velocity: 0)
        #expect(drawn == [0.4])
        #expect(model.isOpen && model.progress == 1, "Where the finger let go still decides")
    }

    @Test func aSecondFingerNeitherMovesThePageNorLetsGoOfIt() {
        let (model, held, _) = made()
        model.beginDrag(.fromEdge)
        model.drag(.fromEdge, by: 0.3)
        model.beginDrag(.anywhere)
        model.drag(.anywhere, by: 0.9)
        model.endDrag(.anywhere, velocity: 9)
        model.cancelDrag(.anywhere)
        #expect(model.progress == 0.3)
        #expect(held.ends.isEmpty)
        model.endDrag(.fromEdge, velocity: 9)
        #expect(model.isOpen)
        // And the next pull is anyone's.
        model.live.record(1)
        model.beginDrag(.anywhere)
        model.endDrag(.anywhere, at: -0.8, velocity: 0)
        #expect(!model.isOpen)
    }

    @Test func voiceOverHearsOfItOnceItRestsOpen() {
        let (model, held, _) = made()
        var opened = 0
        model.onOpen = { opened += 1 }
        model.open()
        #expect(opened == 0)
        held.ends[0]()
        #expect(opened == 1)
        model.close()
        held.ends[1]()
        #expect(opened == 1)
    }

    // MARK: Leaving

    @Test func leavingHomeClosesItAtOnceAndForgetsTheShortcut() {
        let (model, held, outcome) = made()
        model.open()
        held.ends[0]()
        model.choose(.collections)
        model.closeAtOnce()
        #expect(!model.isPresented && !model.isOpen && model.progress <= 0)
        #expect(model.progress != 0, "Nothing new for the page: the spring it was in goes on")
        held.ends[1]()
        #expect(outcome.shortcuts.isEmpty && outcome.cancels == 0)

        // The finger was still down.
        model.beginDrag()
        model.drag(by: 0.7)
        model.closeAtOnce()
        model.drag(by: 0.8)
        model.endDrag(velocity: 5)
        #expect(!model.isPresented && model.progress <= 0)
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
        let (model, held, _) = made()
        model.reduceMotion = true
        model.beginDrag()
        model.drag(by: 0.8)
        #expect(model.progress == 0)
        model.endDrag(velocity: 4)
        #expect(model.isOpen && model.progress == 1)
        #expect(held.animations == [AppMotion.reducedFade])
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
