import Foundation
import Testing

#if os(iOS)
@testable import Kudos
#endif

#if os(iOS)
/// T-627: the iPhone reader's chrome to `iPhone-Reader` / `States-Loading` (owner's call 2026-12-03 on the top bar).
@MainActor
struct ReaderPhoneChromeTests {
    private static func item(_ id: String) -> ReaderDuoGroupItem {
        ReaderDuoGroupItem(id: id, accessibilityLabel: id, action: {})
    }

    /// The reader's group items, in `duoGroupItems`' order.
    private static var groupItems: [ReaderDuoGroupItem] {
        ["settings", "contents", "bookmark", "readAloud"].map { item($0) }
    }

    @Test func contentsAndBookmarkSitBeforeTheSliderAndReadAloudAfterIt() {
        let actions = ReaderPositionCardActions(Self.groupItems)
        #expect(actions.leading.map(\.id) == ["contents", "bookmark"])
        #expect(actions.trailing.map(\.id) == ["readAloud"])
    }

    @Test func aMissingItemLeavesAGapNotACrash() {
        let actions = ReaderPositionCardActions(["contents", "bookmark"].map { Self.item($0) })
        #expect(actions.leading.map(\.id) == ["contents", "bookmark"])
        #expect(actions.trailing.isEmpty)
    }

    /// More leaves out the group's items (`inGroup`), so the two bars must show every one of them,
    /// or that action is gone from the iPhone reader.
    @Test func theBarsShowEverythingMoreLeavesOut() {
        let onBars = [ReaderChromeTopBar.settingsID]
            + ReaderPositionCardActions.leadingIDs + ReaderPositionCardActions.trailingIDs
        #expect(onBars.count == Set(onBars).count)
        #expect(Set(onBars) == ReaderFanMenu.groupItemIDs)
    }

    /// The title pill was the reader's only way to Work Detail; it is now a row in More.
    @Test func moreStillReachesWorkDetails() throws {
        var opened = false
        let pills: [ReaderFanMenuPill] = [
            .init(id: "contents", title: "Contents", systemImage: "list.bullet", action: {}),
            .init(id: "bookmarks", title: "Bookmarks & Highlights", systemImage: "bookmark", action: {}),
            .init(id: "find", title: "Find in Work", systemImage: "magnifyingglass", action: {}),
            ReaderChromeTopBar.workDetailsPill { opened = true },
            .init(id: "settings", title: "Themes & Settings", systemImage: "textformat.size", action: {})
        ]
        let menu = ReaderFanMenu.resolvedItems(pills: pills, roundActions: [], inGroup: true)
        #expect(menu.pillRows.map(\.id) == ["bookmarks", "details"])
        let details = try #require(menu.pillRows.first { $0.id == "details" })
        #expect(details.title == "Work Details")
        details.action()
        #expect(opened)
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
}
#endif
