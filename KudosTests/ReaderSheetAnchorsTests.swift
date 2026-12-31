#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import Kudos

@MainActor
struct ReaderSheetAnchorsTests {
    @Test func aSheetGrowsOnlyOutOfAControlThatIsOnScreen() {
        let anchors = ReaderSheetAnchors()
        #expect(anchors.placed(.more) == nil)
        anchors.report(.more, frame: .zero)
        #expect(anchors.placed(.more) == nil)
        anchors.report(.more, frame: CGRect(x: 342, y: 60, width: 44, height: 44))
        #expect(anchors.placed(.more) == .more)
        #expect(anchors.placed(.speech) == nil)
    }

    /// The same control twice in a row still asks VoiceOver to come back.
    @Test func everyCloseReturnsFocus() {
        let anchors = ReaderSheetAnchors()
        anchors.returnFocus(to: nil)
        #expect(anchors.focusReturn == nil)
        anchors.returnFocus(to: .more)
        let first = anchors.focusReturn
        anchors.returnFocus(to: .more)
        #expect(anchors.focusReturn?.origin == .more)
        #expect(anchors.focusReturn != first)
    }

    @Test(arguments: [ReaderSheetOrigin.settings, .more])
    func aClosedPanelReturnsFocusToTheControlThatAsked(origin: ReaderSheetOrigin) {
        let anchors = ReaderSheetAnchors()
        anchors.panel = origin
        anchors.panelClosed()
        #expect(anchors.focusReturn?.origin == origin)
        #expect(anchors.panel == nil)
        // Nothing on screen asked for the next one, so focus is not sent anywhere.
        let last = anchors.focusReturn
        anchors.panelClosed()
        #expect(anchors.focusReturn == last)
    }

    /// The fan, hosted as the reader hosts it: ••• reports the same place open and folded.
    @Test func theFanReportsWhereItsButtonStands() async throws {
        let anchors = ReaderSheetAnchors()
        func host(open: Bool) -> some View {
            let menu = ReaderFanMenu(
                pills: [ReaderFanMenuPill(id: "contents", title: "Contents", systemImage: "list.bullet") {}],
                shareURL: nil, roundActions: [], accentColor: .red
            )
            return ReaderPhoneFanMenu(isOpen: .constant(open), menu: menu, reduceMotion: true)
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .ignoresSafeArea()
                .coordinateSpace(.named(ReaderSheetAnchors.space))
                .environment(\.readerSheetAnchors, anchors)
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let controller = UIHostingController(rootView: host(open: false))
        controller.safeAreaRegions = []
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0 ..< 50 where anchors.frames[.more] == nil {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let expected = CGRect(x: 402 - 16 - 44, y: 16, width: 44, height: 44)
        #expect(anchors.frames[.more] == expected)
        controller.rootView = host(open: true)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        #expect(anchors.frames[.more] == expected)
    }

    @Test func thePanelGrowsFromAaHeldToItsEdgeAndFoldsIntoAa() {
        let container = CGSize(width: 1000, height: 500)
        let panel = CGRect(x: 540, y: 100, width: 360, height: 380)
        let aa = CGRect(x: 926, y: 128, width: 48, height: 44)
        let points = ReaderPanelGrowTransition.Points.resolve(control: aa, panel: panel, container: container)
        #expect(points.open == UnitPoint(x: 0.9, y: 0.3))
        #expect(points.fold == UnitPoint(x: 0.95, y: 0.3))
        // A bar on the other edge grows from the other side.
        let left = ReaderPanelGrowTransition.Points.resolve(
            control: CGRect(x: 26, y: 128, width: 48, height: 44),
            panel: CGRect(x: 100, y: 100, width: 360, height: 380), container: container
        )
        #expect(left.open == UnitPoint(x: 0.1, y: 0.3))
        #expect(left.fold == UnitPoint(x: 0.05, y: 0.3))
    }

    @Test func nothingScalesUnderReduceMotion() {
        for phase in [TransitionPhase.willAppear, .identity, .didDisappear] {
            #expect(ReaderPanelGrowTransition.scale(for: phase, reduceMotion: true) == 1)
        }
        #expect(ReaderPanelGrowTransition.scale(for: .willAppear, reduceMotion: false) == 0.6)
        #expect(ReaderPanelGrowTransition.scale(for: .identity, reduceMotion: false) == 1)
        #expect(ReaderPanelGrowTransition.scale(for: .didDisappear, reduceMotion: false) < 0.2)
    }
}
#endif
