import Foundation
import SwiftUI
import Testing

#if os(iOS)
@testable import Kudos
#endif

#if os(iOS)
/// T-627: the iPhone reader's chrome to `iPhone-Reader` / `States-Loading` (owner's call 2026-12-03 on the top bar).
/// The reader builds its bottom pill, the position bar's buttons and More from `ReaderPhoneChrome`, so these
/// check what it builds; the last test hosts the reader itself.
@MainActor
struct ReaderPhoneChromeTests {
    private static func item(_ id: String) -> ReaderDuoGroupItem {
        ReaderDuoGroupItem(id: id, accessibilityLabel: id, action: {})
    }

    /// The reader's group items, in `duoGroupItems`' order.
    private static var groupItems: [ReaderDuoGroupItem] {
        ["settings", "contents", "bookmark", "readAloud"].map { item($0) }
    }

    /// The reader's menu rows and quick actions, by the ids `fanPills` and `fanRoundActions` give them.
    private static let pills = ["contents", "bookmarks", "find", "comments", "settings"].map {
        ReaderFanMenuPill(id: $0, title: $0, systemImage: "circle", action: {})
    }
    private static let roundActions = ["kudos", "readAloud", "rotationLock", "bookmark"].map {
        ReaderFanRoundAction(id: $0, systemImage: "circle", accessibilityLabel: $0, action: {})
    }

    /// What More shows in `state`, built the way the reader's top bar builds it.
    private static func more(
        _ state: ReaderPhoneChrome, openWorkDetails: @escaping () -> Void = {}
    ) -> ReaderFanMenu.ResolvedItems {
        state.more(
            pills: pills, shareURL: nil, roundActions: roundActions, accentColor: .red,
            openWorkDetails: openWorkDetails
        ).resolved
    }

    private static func ids(_ menu: ReaderFanMenu.ResolvedItems) -> Set<String> {
        let top = [menu.find?.id, menu.comments?.id, menu.readAloud?.id].compactMap { $0 }
        return Set(top + menu.pillRows.map(\.id) + menu.roundActionRows.map(\.id))
    }

    /// A reload at the end keeps the old end flag until Readium reports a viewport, so the opening
    /// pill (with Close) must win until the first page shows (T-627 review 3).
    @Test func theOpeningPillWinsUntilTheFirstPageShowsEvenOverAStaleEndFlag() {
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: false, isAtPublicationEnd: false) == .opening)
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: false, isAtPublicationEnd: true) == .opening)
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: true, isAtPublicationEnd: false) == .reading)
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: true, isAtPublicationEnd: true) == .end)
    }

    /// Reading: Aa on top, Contents and Bookmark before the slider, Read Aloud after it; More leaves them out.
    @Test func whileReadingTheBarsHoldTheGroupAndMoreHoldsTheRest() throws {
        let card = try #require(ReaderPhoneChrome.reading.cardActions(Self.groupItems))
        #expect(card.leading.map(\.id) == ["contents", "bookmark"])
        #expect(card.trailing.map(\.id) == ["readAloud"])
        let onBars = [ReaderChromeTopBar.settingsID] + (card.leading + card.trailing).map(\.id)
        #expect(Set(onBars) == ReaderPhoneChrome.reading.barItemIDs)
        #expect(Self.ids(Self.more(.reading)).isDisjoint(with: ReaderFanMenu.groupItemIDs))
    }

    /// The end card replaces the position bar, so Contents, Bookmark and Read Aloud come back to More;
    /// Aa stays in the capsule (T-627 review 1).
    @Test func atTheEndMoreTakesBackWhatThePositionBarHeld() {
        #expect(ReaderPhoneChrome.end.cardActions(Self.groupItems) == nil)
        #expect(ReaderPhoneChrome.end.barItemIDs == [ReaderChromeTopBar.settingsID])
        let more = Self.more(.end)
        #expect(more.pillRows.map(\.id) == ["contents", "bookmarks", "details"])
        #expect(more.roundActionRows.map(\.id) == ["kudos", "rotationLock", "bookmark"])
        #expect(more.readAloud?.id == "readAloud")
        #expect(!Self.ids(more).contains(ReaderChromeTopBar.settingsID))
    }

    /// In every state with bars, each of the reader's actions is on the bars or in More, never both.
    @Test func noStateLosesOrRepeatsAnAction() {
        for state in [ReaderPhoneChrome.reading, .end] {
            let inMore = Self.ids(Self.more(state))
            #expect(state.barItemIDs.isDisjoint(with: inMore), "\(state)")
            let everything = Set(Self.pills.map(\.id) + Self.roundActions.map(\.id) + ["details"])
            #expect(state.barItemIDs.union(inMore) == everything, "\(state)")
        }
    }

    /// The title pill was the reader's only way to Work Detail; More has it in both states, and it opens.
    @Test func moreReachesWorkDetails() throws {
        for state in [ReaderPhoneChrome.reading, .end] {
            var opened = false
            let details = try #require(Self.more(state) { opened = true }.pillRows.first { $0.id == "details" })
            #expect(details.title == "Work Details")
            details.action()
            #expect(opened, "\(state)")
        }
    }

    @Test func closeStaysUpWhileTheBookOpensSoASlowOpenCanBeLeft() {
        // Opening: chrome is not visible yet, Close is.
        #expect(ReaderChromeTopBar.showsClose(chromeVisible: false, isFailed: false, isOpening: true))
        // A failed open draws its own Close; the bar must not add a second.
        #expect(!ReaderChromeTopBar.showsClose(chromeVisible: false, isFailed: true, isOpening: true))
        // Open, chrome hidden by a tap or a turn: Close goes with it.
        #expect(!ReaderChromeTopBar.showsClose(chromeVisible: false, isFailed: false, isOpening: false))
        #expect(ReaderChromeTopBar.showsClose(chromeVisible: true, isFailed: false, isOpening: false))
    }

    /// The real reader, hosted: until its first page shows it offers Close and the work's title over an
    /// empty track (`States-Loading`), not the Duo bars' skeleton (T-627 review 4).
    @Test func theHostedReaderOpensWithCloseAndItsTitlePill() async throws {
        let defaults = UserDefaults.standard
        let biometricKey = "requireBiometricToReveal"
        let previousBiometric = defaults.object(forKey: biometricKey)
        defaults.set(false, forKey: biometricKey)
        defer { defaults.set(previousBiometric, forKey: biometricKey) }

        let fixture = try ConcealedWorkSweepFixture(screen: .reader)
        defer { fixture.cleanUp() }
        // Shown, not covered: this checks the chrome, the privacy sweep checks the cover.
        fixture.reveal()
        let host = try SweepWindow(root: fixture.root(for: .reader))
        defer { host.close() }

        let title = ConcealedWorkSweepFixture.title
        let opening = try await host.read(until: "Close reader", alsoContaining: title, attempts: 12)
        #expect(opening.accessibility.contains("Close reader"))
        // The pill is one element: the title, valued "Opening".
        #expect(opening.accessibility.contains(title))
        #expect(opening.accessibility.contains("Opening"))
    }
}
#endif
