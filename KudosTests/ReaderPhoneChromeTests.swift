import Foundation
import SwiftData
import SwiftUI
import Testing

#if os(iOS)
import ReadiumShared
import UIKit
@testable import Kudos
#endif

#if os(iOS)
/// T-627: the iPhone reader's chrome to `iPhone-Reader` / `States-Loading` (owner's call 2026-12-03 on the top bar).
/// The reader builds the position bar's buttons and More only through `ReaderPhoneChrome` (`cardActions` is the one
/// way to make `ReaderPositionCardActions`; More's Work Details takes the sheet's binding), so these check what it
/// builds. The hosted tests hold a real reader at the start of its open (`ReadiumBook.openHoldForTests`): nothing
/// loads, so no state changes under them and nothing waits on WebKit.
@MainActor
@Suite(.serialized)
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

    /// What More shows in `state`, built as the reader's top bar builds it.
    private static func more(
        _ state: ReaderPhoneChrome, endCardBookmarksPage: Bool = false, workDetail: Binding<Bool> = .constant(false)
    ) -> ReaderFanMenu.ResolvedItems {
        state.more(
            pills: pills, shareURL: nil, roundActions: roundActions, accentColor: .red,
            endCardBookmarksPage: endCardBookmarksPage, workDetail: workDetail
        ).resolved
    }

    private static func ids(_ menu: ReaderFanMenu.ResolvedItems) -> Set<String> {
        let top = [menu.find?.id, menu.comments?.id, menu.readAloud?.id].compactMap { $0 }
        return Set(top + menu.pillRows.map(\.id) + menu.roundActionRows.map(\.id))
    }

    private static func ids(_ actions: ReaderPositionCardActions) -> [String] {
        (actions.leading + actions.trailing).map(\.id)
    }

    /// A reload at the end keeps the old end flag until Readium reports a viewport, so the opening
    /// pill (with Close) must win until the first page shows (T-627 review 3).
    @Test func theOpeningPillWinsUntilTheFirstPageShowsEvenOverAStaleEndFlag() {
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: false, endCardPresented: false) == .opening)
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: false, endCardPresented: true) == .opening)
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: true, endCardPresented: false) == .reading)
        #expect(ReaderPhoneChrome.resolve(hasPresentedFirstPage: true, endCardPresented: true) == .end)
    }

    /// Reading on the iPhone, below the slider: Contents and Bookmark on the left, Read Aloud on the right.
    /// The top-right menu is the standalone one, so it also holds Themes & Settings and those
    /// three. Deleting `ReaderPhoneChrome.more`'s menu (or putting Themes back on a separate
    /// `Aa` by hiding `settings`) fails this.
    @Test func whileReadingTheBarsHoldTheGroupAndTheMenuHoldsThemes() {
        let card = ReaderPhoneChrome.reading.cardActions(layout: .standard, items: Self.groupItems)
        #expect(card.leading.map(\.id) == ["contents", "bookmark"])
        #expect(card.trailing.map(\.id) == ["readAloud"])
        let menu = Self.more(.reading)
        #expect(menu.pillRows.map(\.id).contains(ReaderChromeTopBar.settingsID))
        #expect(Self.ids(menu).isSuperset(of: ReaderFanMenu.groupItemIDs))
    }

    @Test func mergedControlsOmitOnlyThePageBookmark() {
        #expect(ReaderPhoneChrome.opening.cardActions(layout: .standard, items: Self.groupItems).isEmpty)
        let merged = ReaderPhoneChrome.end.cardActions(layout: .standard, items: Self.groupItems)
        #expect(merged.leading.map(\.id) == ["contents"])
        #expect(merged.trailing.map(\.id) == ["readAloud"])
        for layout in [ReaderChromeLayout.rail(.right), .rail(.left), .foldTopBar] {
            #expect(ReaderPhoneChrome.reading.cardActions(layout: layout, items: Self.groupItems).isEmpty, "\(layout)")
        }
    }

    /// The end card replaces the position bar. The menu still holds Contents, the page
    /// bookmark, Read Aloud and Themes & Settings. An AO3 work's end card bookmarks on
    /// AO3, so the menu keeps the page bookmark too.
    @Test func atTheEndTheMenuKeepsTheReaderActions() {
        let more = Self.more(.end)
        #expect(more.pillRows.map(\.id) == ["contents", "bookmarks", "settings", "details"])
        #expect(more.roundActionRows.map(\.id) == ["kudos", "rotationLock", "bookmark"])
        #expect(more.readAloud?.id == "readAloud")
        #expect(Self.ids(more).contains(ReaderChromeTopBar.settingsID))
    }

    /// A work with no AO3 page: its end card's Bookmark is the page bookmark, so the menu
    /// does not offer it a second time (T-627 review round 2). Deleting the `hidesIDs`
    /// argument in `ReaderPhoneChrome.more` fails this. While reading, the menu keeps it.
    @Test func anImportWithoutAnAO3PageGetsOnePageBookmarkAtTheEnd() {
        let more = Self.more(.end, endCardBookmarksPage: true)
        #expect(!Self.ids(more).contains("bookmark"))
        #expect(more.roundActionRows.map(\.id) == ["kudos", "rotationLock"])
        #expect(Self.ids(Self.more(.reading, endCardBookmarksPage: true)).contains("bookmark"))
    }

    /// Themes & Settings is only in the menu. The position bar's three stay on the bar
    /// while reading, and the menu lists them too. At the end the bar is empty, and the
    /// page bookmark leaves the menu only when the end card is its toggle.
    @Test func noStateLosesAnAction() {
        let everything = Set(Self.pills.map(\.id) + Self.roundActions.map(\.id) + ["details"])
        for endCardBookmarksPage in [false, true] {
            let readingBar = Set(Self.ids(
                ReaderPhoneChrome.reading.cardActions(layout: .standard, items: Self.groupItems)
            ))
            let readingMenu = Self.ids(Self.more(.reading, endCardBookmarksPage: endCardBookmarksPage))
            #expect(readingBar == Set(["contents", "bookmark", "readAloud"]))
            #expect(!readingBar.contains(ReaderChromeTopBar.settingsID))
            #expect(readingMenu == everything, "reading \(endCardBookmarksPage)")

            let endMenu = Self.ids(Self.more(.end, endCardBookmarksPage: endCardBookmarksPage))
            var expected = everything
            if endCardBookmarksPage { expected.remove("bookmark") }
            #expect(endMenu == expected, "end \(endCardBookmarksPage)")
        }
    }

    /// The title pill was the reader's only way to Work Detail. More has it in both states, and choosing it
    /// sets the binding it was given: the reader passes `$showingWorkDetail`, which its Work Details sheet
    /// presents from.
    @Test func moreReachesWorkDetails() throws {
        for state in [ReaderPhoneChrome.reading, .end] {
            @Bindable var sheet = WorkDetailSheet()
            let details = try #require(
                Self.more(state, workDetail: $sheet.isPresented).pillRows.first { $0.id == "details" }
            )
            #expect(details.title == "Work Details")
            details.action()
            #expect(sheet.isPresented, "\(state)")
        }
    }

    @Test(arguments: DynamicTypeSize.allCases)
    func theStandaloneMoreGlyphFitsItsGlassCircle(_ textSize: DynamicTypeSize) {
        let menu = ReaderPhoneChrome.reading.more(
            pills: [], shareURL: nil, roundActions: [], accentColor: .red,
            endCardBookmarksPage: false, workDetail: .constant(false)
        )
        let fittingSpace = CGSize(width: 200, height: 200)
        let glyph = UIHostingController(rootView: menu.triggerGlyph.dynamicTypeSize(textSize))
        let size = glyph.sizeThatFits(in: fittingSpace)
        #expect(size.width > 0 && size.height > 0)
        #expect(hypot(size.width, size.height) < 44)

        let button = UIHostingController(rootView: menu.dynamicTypeSize(textSize))
        let target = button.sizeThatFits(in: fittingSpace)
        #expect(target.width >= 44 && target.height >= 44)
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

@MainActor @Observable
private final class WorkDetailSheet {
    var isPresented = false
}

// MARK: Hosted (the hold seam and the debug end path are DEBUG-only)

#if DEBUG
extension ReaderPhoneChromeTests {
    /// The real reader, held while it opens: Close and the work's title over an empty track
    /// (`States-Loading`), not the Duo bars' skeleton (T-627 review 4).
    @Test func theHostedReaderOpensWithCloseAndItsTitlePill() async throws {
        try await Self.withHeldReader { host, book, _ in
            // A first open still omits the capsule if the desired chrome state is shown.
            book.setChromeHidden(false)
            let title = ConcealedWorkSweepFixture.title
            let opening = try await host.read(until: "Close reader", alsoContaining: title, attempts: 12)
            #expect(opening.accessibility.contains("Close reader"))
            // The pill is one element: the title, valued "Opening".
            #expect(opening.accessibility.contains(title))
            #expect(opening.accessibility.contains("Opening"))
            #expect(!opening.accessibility.contains("More"))
            #expect(!opening.accessibility.contains("Themes & Settings"))
            #expect(!book.mountsPhoneTopActions)
        }
    }

    @Test func theHostedReaderSeedsTheCutoutAndRestoresChromeFromTheTopBand() async throws {
        var visibleTop: CGFloat = 0
        try await Self.withHeldReader(beforeMount: { host in
            let window = host.window
            guard window.traitCollection.userInterfaceIdiom == .phone,
                  window.bounds.height > window.bounds.width else { return }
            try await host.waitForSheetDepth(0) { window.windowScene?.statusBarManager?.isStatusBarHidden != true }
            // Check the same policy the mounted reader uses. UIKit can complete its first
            // layout before a premature hide takes effect, so geometry alone cannot pin the hold.
            let unlaidBook = ReadiumBook()
            #expect(!unlaidBook.hidesStatusBar(isFailed: false, chromeVisible: false, chromeLayout: .standard))
            if window.safeAreaInsets.bottom > 0, window.safeAreaInsets.top > 20 {
                visibleTop = window.safeAreaInsets.top
            }
        }) { host, book, _ in
            guard visibleTop > 0 else { return }
            try await host.waitForSheetDepth(0) {
                book.pageBoxGeometry.size != .zero && book.chromeHidden
            }
            #expect(book.pageBoxCutoutTop >= visibleTop)
            #expect(book.hidesStatusBar(isFailed: false, chromeVisible: false, chromeLayout: .standard))

            book.goToFirstChapterEndForDebug()
            let activated = try await host.activate("Show reader controls")
            try #require(activated)
            #expect(!book.chromeHidden)
            let shown = try await host.read(until: "More", attempts: 12)
            #expect(shown.accessibility.contains("More"))
            // Themes & Settings is a menu row, not a top-bar button. Putting `Aa` back
            // on `ReaderChromeTopBar` makes this fail.
            #expect(!shown.accessibility.contains("Themes & Settings"))
            #expect(!shown.accessibility.contains("Show reader controls"))
        }
    }

    @Test func theHostedReaderOnlyExposesTopActionsWithChromeShown() async throws {
        try await Self.withHeldReader { host, book, _ in
            book.goToFirstChapterEndForDebug()
            try #require(book.hasPresentedFirstPage && !book.isAtPublicationEnd)
            book.setChromeHidden(false)
            let shown = try await host.read(until: "More", attempts: 12)
            #expect(shown.accessibility.contains("More"))
            #expect(!shown.accessibility.contains("Themes & Settings"))

            book.setChromeHidden(true)
            let hidden = try await host.read()
            #expect(!hidden.accessibility.contains("More"))
            #expect(!hidden.accessibility.contains("Themes & Settings"))
            #expect(!hidden.accessibility.contains("Close reader"))
        }
    }

    /// T-640: `SweepSurface.visitAccessibility` skips nodes with `alpha == 0` or `accessibilityElementsHidden`,
    /// which masked the fact that hidden reader bars stayed mounted in the UIKit/system accessibility tree
    /// (`describe-ui`). Walking the raw tree without those skips fails if `ReaderChromeFadePresence` is removed
    /// from `topBarLayer`, `phoneFanLayer`, or `bottomChromeLayer` (`positionCard`).
    @Test func hiddenReaderBarsLeaveTheUIKitAccessibilityTreeAfterFade() async throws {
        try await Self.withHeldReader { host, book, _ in
            guard host.window.traitCollection.userInterfaceIdiom == .phone else { return }
            let href = try #require(AnyURL(string: "OEBPS/chapter1.xhtml"))
            book.seedChaptersForTests([], current: Locator(
                href: href, mediaType: .xhtml,
                locations: .init(progression: 0.5, totalProgression: 0.4, position: 2)
            ))
            book.goToFirstChapterEndForDebug()
            try #require(book.hasPresentedFirstPage && !book.isAtPublicationEnd)

            book.setChromeHidden(false)
            let shown = try await host.read(until: "More", alsoContaining: "Seek within chapter", attempts: 20)
            let readingControls = [
                "Close reader", "More", "Add bookmark", "Seek within chapter", "Read aloud"
            ]
            for control in readingControls {
                #expect(
                    shown.accessibility.contains(control),
                    "Shown bars missing \(control) (chromeHidden=\(book.chromeHidden) firstPage=\(book.hasPresentedFirstPage) mounts=\(book.mountsPhoneTopActions))"
                )
            }
            #expect(shown.accessibility.contains { $0.hasPrefix("Contents") })
            let shownRaw = Self.rawAccessibilityStrings(in: host.window)
            #expect(shownRaw.contains("Close reader") && shownRaw.contains("More"))
            #expect(shownRaw.contains("Seek within chapter"))

            // Hide bars and wait past the opacity fade + unmount grace for deferred unmount to complete.
            book.setChromeHidden(true)
            var hiddenRaw: Set<String> = []
            for _ in 0 ..< 40 {
                host.window.layoutIfNeeded()
                hiddenRaw = Self.rawAccessibilityStrings(in: host.window)
                let anyControlRemains = readingControls.contains { hiddenRaw.contains($0) }
                    || hiddenRaw.contains { $0.hasPrefix("Contents") }
                    || hiddenRaw.contains(ConcealedWorkSweepFixture.title)
                if !anyControlRemains { break }
                try await Task.sleep(for: .milliseconds(40))
            }
            for control in readingControls {
                #expect(!hiddenRaw.contains(control), "Hidden reading bar leaked \(control) into raw AX tree")
            }
            #expect(!hiddenRaw.contains { $0.hasPrefix("Contents") }, "Hidden reading bar leaked Contents")
            #expect(!hiddenRaw.contains(ConcealedWorkSweepFixture.title), "Hidden reading bar leaked work title")

            // Arrival still has a regular position bar. The tab stays after the bar unmounts.
            book.goToPublicationEndForDebug()
            let endShown = try await host.read(until: "Close reader", alsoContaining: "More", attempts: 20)
            try #require(endShown.accessibility.contains("Close reader") && endShown.accessibility.contains("More"))
            book.setChromeHidden(true)
            var endHiddenRaw: Set<String> = []
            for _ in 0 ..< 40 {
                host.window.layoutIfNeeded()
                endHiddenRaw = Self.rawAccessibilityStrings(in: host.window)
                if !endHiddenRaw.contains("Close reader"), !endHiddenRaw.contains("More"),
                   !endHiddenRaw.contains(ConcealedWorkSweepFixture.title) {
                    break
                }
                try await Task.sleep(for: .milliseconds(40))
            }
            #expect(!endHiddenRaw.contains("Close reader"))
            #expect(!endHiddenRaw.contains("More"))
            #expect(!endHiddenRaw.contains(ConcealedWorkSweepFixture.title))

            // Showing bars again remounts and exposes the controls cleanly.
            book.setChromeHidden(false)
            let restored = try await host.read(until: "More", alsoContaining: "Close reader", attempts: 20)
            #expect(restored.accessibility.contains("Close reader"))
            #expect(restored.accessibility.contains("More"))
        }
    }

    /// Walks UIKit's accessibility tree WITHOUT skipping `accessibilityElementsHidden` or `alpha == 0`,
    /// matching what the system accessibility bridge (`describe-ui`) sees for still-mounted hidden views.
    private static func rawAccessibilityStrings(in root: NSObject) -> Set<String> {
        var result: Set<String> = []
        var visited: Set<ObjectIdentifier> = []
        func visit(_ object: NSObject) {
            guard visited.insert(ObjectIdentifier(object)).inserted else { return }
            let label = (object.responds(to: Selector(("accessibilityLabelBlock")))
                ? object.accessibilityLabelBlock?() : nil) ?? object.accessibilityLabel
            let attributed = (object.responds(to: Selector(("accessibilityAttributedLabelBlock")))
                ? object.accessibilityAttributedLabelBlock?() : nil) ?? object.accessibilityAttributedLabel
            if let label, !label.isEmpty { result.insert(label) }
            if let text = attributed?.string, !text.isEmpty { result.insert(text) }

            let elements: [Any] = (object.responds(to: Selector(("accessibilityElementsBlock")))
                ? object.accessibilityElementsBlock?() : nil) ?? object.accessibilityElements ?? []
            var children: [NSObject] = elements.compactMap { $0 as? NSObject }
            if children.isEmpty {
                let count = object.accessibilityElementCount()
                if count > 0, count != NSNotFound {
                    children = (0 ..< count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
                }
            }
            if let view = object as? UIView {
                // Include subviews too so platform views hosting SwiftUI controls are always traversed.
                children.append(contentsOf: view.subviews)
            }
            for child in children { visit(child) }
        }
        visit(root)
        return result
    }

    /// T-645 (owner 2026-12-05, "still not fan menu"): More opens the custom fan, its pills and round
    /// actions in the reader's own window, not a system menu. An AO3 work, so every item is built. The open
    /// fan is modal, so the position bar's own Contents / Bookmark / Read aloud cannot answer for it.
    /// Reverting to `ReaderFanMenu`'s native menu, dropping any pill or round action, leaving the rest of
    /// the reader visible to VoiceOver, or a pill that no longer runs its action fails this.
    @Test func theHostedReaderMoreOpensTheFanAndItsRowsRunTheirActions() async throws {
        try await Self.withHeldReader(screen: .linkedReader) { host, book, _ in
            guard host.window.traitCollection.userInterfaceIdiom == .phone else { return }
            book.goToFirstChapterEndForDebug()
            book.setChromeHidden(false)
            let closed = try await host.read(until: "More", attempts: 12)
            try #require(closed.accessibility.contains("More"))
            #expect(!closed.accessibility.contains("Work Details"))

            let opened = try await host.activate("More")
            try #require(opened)
            let fan = try await host.read(until: "Work Details", attempts: 12)
            let rows = [
                "Bookmarks & Highlights", "Find in Work", "Comments", "Themes & Settings", "Work Details",
                "Share", ReaderEndCopy.kudosButtonTitle(given: false), "Read aloud", "Add bookmark"
            ]
            for row in rows {
                #expect(fan.accessibility.contains(row), "The open fan has no \(row)")
            }
            #expect(fan.accessibility.contains { $0.hasPrefix("Contents") })
            #expect(fan.accessibility.contains { $0.hasSuffix("rotation") })
            // The button is replaced by the fan, as in Apple Books, and the fan is modal.
            #expect(!fan.accessibility.contains("More"))
            #expect(!fan.accessibility.contains("Close reader"))

            let settings = try await host.activate("Themes & Settings")
            try #require(settings)
            try await host.waitForSheetDepth(1)
            let layout = try await host.read(
                until: "Card at chapter ends", attempts: 12, minimumSheetDepth: 1, scrolling: true
            )
            #expect(layout.accessibility.contains("Card at chapter ends"))
        }
    }

    /// The fan lays out what `ReaderPhoneChrome.more` hands it: at the end of a work with no AO3 page the
    /// end card is the page bookmark, so the fan drops its own; while reading it keeps it.
    @Test func theFanDropsThePageBookmarkOnlyWhereTheEndCardIsIt() {
        func roundIDs(_ state: ReaderPhoneChrome) -> [String] {
            ReaderPhoneFanMenu.items(of: state.more(
                pills: Self.pills, shareURL: nil, roundActions: Self.roundActions, accentColor: .red,
                endCardBookmarksPage: true, workDetail: .constant(false)
            )).round.map(\.id)
        }
        #expect(!roundIDs(.end).contains("bookmark"))
        #expect(roundIDs(.reading).contains("bookmark"))
        #expect(ReaderPhoneFanMenu.items(of: ReaderPhoneChrome.reading.more(
            pills: Self.pills, shareURL: nil, roundActions: Self.roundActions, accentColor: .red,
            endCardBookmarksPage: true, workDetail: .constant(false)
        )).pills.map(\.id).contains("details"))
    }

    /// Six round buttons (an AO3 work converted from a file) are wider than a 320 pt screen: they narrow
    /// so the fan stays on screen; on a wide screen they keep 52 pt.
    @Test func theFanNarrowsItsRoundButtonsToFitTheScreen() {
        let narrow = ReaderPhoneFanMenu.widths(roundCount: 6, available: 320 - 32)
        #expect(narrow.pill <= 288)
        #expect(narrow.round < 52 && narrow.round >= 39)
        let wide = ReaderPhoneFanMenu.widths(roundCount: 6, available: 402 - 32)
        #expect(wide.round == 52 && wide.pill == 357)
        #expect(ReaderPhoneFanMenu.widths(roundCount: 3, available: .infinity).pill == 250)
    }

    /// T-649: an unavailable Read Aloud is a dimmed button the same size as its siblings, and
    /// VoiceOver's "Read Aloud Settings" still runs. Deleting `.disabled(!action.isEnabled)` on
    /// the `Button` in `LongPressableRoundAction.body` drops `.notEnabled`. Deleting the
    /// "Read Aloud Settings" button in `roundActionButton` leaves it unreachable. Restoring the
    /// "Unavailable" hint fails the hint check. A `ZStack` in place of that button's overlay
    /// makes this frame differ from "Lock rotation".
    @Test func anUnavailableReadAloudInTheFanIsDimmedAndItsSettingsStayReachable() async throws {
        final class Flags { var spoke = false; var openedSettings = false }
        let flags = Flags()
        let readAloud = ReaderFanRoundAction(
            id: "readAloud", systemImage: "waveform", accessibilityLabel: "Read aloud",
            isEnabled: false, action: { flags.spoke = true }
        ).withSettingsAction { flags.openedSettings = true }
        let kudos = ReaderFanRoundAction(
            id: "kudos", systemImage: "heart.fill",
            accessibilityLabel: ReaderEndCopy.kudosButtonTitle(given: true),
            isEnabled: false, isEmphasized: true, action: {}
        )
        let rotation = ReaderFanRoundAction(
            id: "rotationLock", systemImage: "lock.open.rotation", accessibilityLabel: "Lock rotation",
            action: {}
        )
        let menu = ReaderFanMenu(
            pills: [], shareURL: nil, roundActions: [kudos, readAloud, rotation], accentColor: .red
        )
        let host = try SweepWindow(
            root: AnyView(
                ReaderPhoneFanMenu(
                    isOpen: .constant(true), menu: menu, reduceMotion: true, availableWidth: 320
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(24)
            ),
            size: CGSize(width: 390, height: 844)
        )
        defer { host.close() }

        let fan = try await host.read(until: "Read Aloud Settings", attempts: 12)
        let spoken = try #require(fan.traits["Read aloud"])
        #expect(spoken.contains(.button))
        #expect(spoken.contains(.notEnabled))
        #expect(!fan.accessibility.contains("Unavailable"))
        let given = ReaderEndCopy.kudosButtonTitle(given: true)
        #expect(fan.traits[given]?.contains(.notEnabled) == true)
        #expect(fan.traits["Lock rotation"]?.contains(.notEnabled) == false)
        try Self.expectSameFanButtonSize("Read aloud", as: "Lock rotation", in: fan)

        let settings = try await host.activate("Read Aloud Settings")
        #expect(settings)
        #expect(flags.openedSettings)
        #expect(!flags.spoke)

        _ = try await host.activate("Read aloud")
        #expect(!flags.spoke)
    }

    /// T-649: an enabled Read Aloud is the SwiftUI button, so assistive tech can start it, and
    /// disabling it keeps that same element. Deleting `action.action()` in `performTap` leaves
    /// the tap uncounted. Branching `LongPressableRoundAction.body` on `isEnabled` builds a new
    /// element and fails the identity check. Unrun — build-check does not execute tests.
    @Test func anEnabledReadAloudInTheFanActivatesAndStaysTheSameButton() async throws {
        let flags = FanReadAloudFlags()
        let host = try SweepWindow(
            root: AnyView(FanReadAloudEnablementHost(flags: flags)),
            size: CGSize(width: 390, height: 844)
        )
        defer { host.close() }

        let before = try await host.read(until: "Read aloud", attempts: 12)
        let element = try #require(before.named["Read aloud"]?.first)
        let id = ObjectIdentifier(element)
        #expect(before.traits["Read aloud"]?.contains(.button) == true)
        #expect(before.traits["Read aloud"]?.contains(.notEnabled) == false)
        try Self.expectSameFanButtonSize("Read aloud", as: "Lock rotation", in: before)

        let started = try await host.activate("Read aloud")
        #expect(started)
        #expect(flags.spoke == 1)
        #expect(flags.openedSettings == 0)

        let after = try await host.read(until: "Read aloud", attempts: 12)
        let alive = after.named.values.joined().contains { ObjectIdentifier($0) == id }
        #expect(alive)
        #expect(after.traits["Read aloud"]?.contains(.notEnabled) == true)
        let stopped = try await host.activate("Read aloud")
        #expect(!stopped)
        #expect(flags.spoke == 1)
        try Self.expectSameFanButtonSize("Read aloud", as: "Lock rotation", in: after)
    }

    /// T-649: Give Kudos disables itself while the fan stays open. The button has to be the same
    /// accessibility element afterwards, or VoiceOver drops focus. Restoring `if action.isEnabled`
    /// in `LongPressableRoundAction.body` builds a new element and fails this. No long-press gesture.
    /// Unrun — build-check does not execute tests.
    @Test func disablingKudosKeepsTheSameFanButton() async throws {
        let taps = FanTapCount()
        let host = try SweepWindow(
            root: AnyView(FanKudosEnablementHost(taps: taps)),
            size: CGSize(width: 390, height: 844)
        )
        defer { host.close() }

        let give = ReaderEndCopy.kudosButtonTitle(given: false)
        let before = try await host.read(until: give, attempts: 12)
        let element = try #require(before.named[give]?.first)
        let id = ObjectIdentifier(element)
        #expect(before.traits[give]?.contains(.notEnabled) == false)

        let pressed = try await host.activate(give)
        #expect(pressed)
        #expect(taps.count == 1)

        let given = ReaderEndCopy.kudosButtonTitle(given: true)
        let after = try await host.read(until: given, attempts: 12)
        let alive = after.named.values.joined().contains { ObjectIdentifier($0) == id }
        #expect(alive)
        #expect(after.traits[given]?.contains(.notEnabled) == true)
        #expect(taps.count == 1)
    }

    @Test func aHostedReloadWithChromeShownKeepsTheCapsuleWithoutExposingItsActions() async throws {
        try await Self.withHeldReader { host, book, file in
            guard host.window.traitCollection.userInterfaceIdiom == .phone else { return }
            book.goToFirstChapterEndForDebug()
            book.setChromeHidden(false)
            let shown = try await host.read(until: "More", attempts: 12)
            try #require(shown.accessibility.contains("More"))
            #expect(!shown.accessibility.contains("Themes & Settings"))

            let reload = ReaderOpenHold(holding: file)
            defer { reload.release() }
            let open = Task { await book.open(fileURL: file, initialLocator: nil, config: .init()) }
            let reloading = try await reload.heldBook()
            try #require(reloading === book && !book.hasPresentedFirstPage && !book.chromeHidden)
            #expect(book.mountsPhoneTopActions)
            let opening = try await host.read(until: "Opening", attempts: 12)
            #expect(opening.accessibility.contains("Opening"))
            #expect(!opening.accessibility.contains("More"))
            #expect(!opening.accessibility.contains("Themes & Settings"))
            reload.release()
            await open.value
        }
    }

    @Test func releasingAHeldOpenDoesNotLoadItsDeletedFixture() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).epub")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let hold = ReaderOpenHold(holding: file)
        defer { hold.release() }
        let book = ReadiumBook()
        let open = Task { await book.open(fileURL: file, initialLocator: nil, config: .init()) }
        _ = try await hold.heldBook()
        try FileManager.default.removeItem(at: file)
        hold.release()
        await open.value
        #expect(book.phase == .loading)
        #expect(book.navigator == nil)
    }

    @Test func theHostedEndTabOpensOnePanelAndOnlyItsControlsFoldAway() async throws {
        var gate: PrivacyGate?
        try await Self.withHeldReader(screen: .linkedReader, seed: {
            $0.work.isComplete = true
            gate = $0.gate
        }) { host, book, _ in
            guard host.window.traitCollection.userInterfaceIdiom == .phone else { return }
            let href = try #require(AnyURL(string: "OEBPS/dusk.xhtml"))
            let place = Locator(
                href: href, mediaType: .xhtml, locations: .init(progression: 0.95, totalProgression: 0.95, position: 1)
            )
            book.seedChaptersForTests([[place]], current: place, visualPage: 18, visualPageCount: 18)
            book.goToPublicationEndForDebug()
            let arrival = try await host.read(until: "The End", alsoContaining: "Add bookmark", attempts: 16)
            try #require(arrival.buttons["The End"] != nil)
            #expect(arrival.buttons["Bookmark on AO3"] == nil)
            try Self.expectFullWidthSlider(in: arrival, merged: false)

            let tapped = try await host.activate("The End")
            try #require(tapped)
            let panel = try await host.read(until: "Bookmark on AO3", alsoContaining: "Last page", attempts: 16)
            try #require(panel.accessibility.contains("Bookmark on AO3"))
            #expect(panel.accessibility.contains("Last page · The End"))
            #expect(!panel.accessibility.contains("Add bookmark"))
            try Self.expectFullWidthSlider(in: panel, merged: true)

            book.toggleChrome()
            let folded = try await host.read(until: "Bookmark on AO3", attempts: 12)
            #expect(folded.accessibility.contains("Give Kudos"))
            #expect(folded.accessibility.contains("Comment"))
            #expect(!folded.accessibility.contains("Seek within chapter"))
            book.toggleChrome()
            let expanded = try await host.read(until: "Seek within chapter", attempts: 12)
            #expect(expanded.accessibility.contains("Seek within chapter"))
            #expect(expanded.accessibility.contains("Bookmark on AO3"))
            #expect(expanded.contains(ConcealedWorkSweepFixture.title))

            let privacy = try #require(gate)
            privacy.handleScenePhase(.background)
            let covered = try await host.read(until: "Hidden mature work", attempts: 16)
            try #require(covered.contains("Hidden mature work"))
            #expect(!covered.contains(ConcealedWorkSweepFixture.title))
            #expect(!covered.contains("Last page"))
            #expect(!covered.contains("Bookmark on AO3"))
            #expect(!covered.contains("Seek within chapter"))
        }
    }

    /// `frames(of:)` skips `.notEnabled`, so a dimmed Read Aloud is only in `named`.
    private static func expectSameFanButtonSize(
        _ label: String, as sibling: String, in surface: SweepSurface
    ) throws {
        let button = try #require(surface.named[label]?.first?.accessibilityFrame)
        let other = try #require(surface.named[sibling]?.first?.accessibilityFrame)
        #expect(!button.isEmpty && !other.isEmpty)
        #expect(abs(button.width - other.width) <= 1)
        #expect(abs(button.height - other.height) <= 1)
    }

    private static func expectFullWidthSlider(in surface: SweepSurface, merged: Bool) throws {
        let label = try #require(surface.named.keys.first { $0.hasPrefix("Contents") })
        let contents = try #require(surface.named[label]?.first?.accessibilityFrame)
        let seek = try #require(surface.named["Seek within chapter"]?.first?.accessibilityFrame)
        let speech = try #require(surface.named["Read aloud"]?.first?.accessibilityFrame)
        #expect(seek.midY < contents.minY && seek.midY < speech.minY)
        #expect(seek.minX < contents.midX && seek.maxX > speech.midX)
        if !merged {
            let bookmark = try #require(surface.named["Add bookmark"]?.first?.accessibilityFrame)
            #expect(contents.midX < bookmark.midX && bookmark.midX < speech.midX)
            #expect(seek.midY < bookmark.minY)
        }
    }

    /// The real reader at the end of a work read on two evenings: its end card says so, from the log the
    /// reader reads on arrival (T-627 review 5). The book is put at the end by its own debug path, with
    /// nothing loaded.
    @Test func theHostedReaderAtTheEndSaysOverTwoEvenings() async throws {
        try await Self.withHeldReader(seed: { fixture in
            fixture.work.isComplete = true
            let context = fixture.container.mainContext
            let start = try #require(DateComponents(
                calendar: Calendar(identifier: .gregorian), timeZone: .gmt, year: 2026, month: 1, day: 3, hour: 20
            ).date)
            for offset in [0.0, -2 * 86_400.0] {
                let sittingStart = start.addingTimeInterval(offset)
                context.insert(ReadingSession(
                    workID: fixture.work.id, startedAt: sittingStart, endedAt: sittingStart.addingTimeInterval(1800),
                    durationSeconds: 1800, tzOffsetSeconds: 0
                ))
            }
            try context.save()
            // The reader resumes this paused sitting on mount. Even if it qualifies after a stall,
            // it belongs to the same fixed reading day as one persisted row.
            ReadingLogService.startSession(for: fixture.work, now: start, timeZone: .gmt)
            ReadingLogService.pauseSession(for: fixture.work, now: start)
        }) { host, book, _ in
            book.goToPublicationEndForDebug()
            let opened = try await host.activate("The End")
            try #require(opened)
            let evenings = "over 2 evenings"
            let end = try await host.read(until: evenings, attempts: 12)
            #expect(end.accessibility.contains { SweepSurface.matches(evenings, in: $0) })
            #expect(end.accessibility.contains("More"))
            #expect(!end.accessibility.contains("Themes & Settings"))
        }
    }

    /// Mounts the reader for a shown (revealed) fixture work and holds it at the start of its open.
    private static func withHeldReader(
        screen: ConcealedWorkSweepScreen = .reader,
        seed: (ConcealedWorkSweepFixture) throws -> Void = { _ in },
        beforeMount: ((SweepWindow) async throws -> Void)? = nil,
        _ body: (SweepWindow, ReadiumBook, URL) async throws -> Void
    ) async throws {
        let defaults = UserDefaults.standard
        let biometricKey = "requireBiometricToReveal"
        let previousBiometric = defaults.object(forKey: biometricKey)
        defaults.set(false, forKey: biometricKey)
        defer { defaults.set(previousBiometric, forKey: biometricKey) }

        let fixture = try ConcealedWorkSweepFixture(screen: screen)
        defer { fixture.cleanUp() }
        defer { ReadingLogService.endSession(for: fixture.work) }
        try seed(fixture)
        // Shown, not covered: this checks the chrome, the privacy sweep checks the cover.
        fixture.reveal()
        let file = fixture.work.fileURL
        let hold = ReaderOpenHold(holding: file)
        defer { hold.release() }
        let reader = fixture.root(for: screen)
        let host = try SweepWindow(root: beforeMount == nil ? reader : AnyView(Color.clear.statusBarHidden(false)))
        defer { host.close() }
        if let beforeMount {
            try await beforeMount(host)
            host.window.rootViewController = UIHostingController(rootView: reader)
        }
        try await body(host, try await hold.heldBook(), file)
    }
}

/// Give Kudos flips from enabled to given without leaving the fan. The tap count is what the
/// button's own action records.
@MainActor
private final class FanTapCount {
    var count = 0
}

/// Read Aloud flips from available to unavailable without leaving the fan.
@MainActor
private final class FanReadAloudFlags {
    var spoke = 0
    var openedSettings = 0
}

@MainActor
private struct FanReadAloudEnablementHost: View {
    let flags: FanReadAloudFlags
    @State private var enabled = true

    var body: some View {
        let readAloud = ReaderFanRoundAction(
            id: "readAloud", systemImage: "waveform", accessibilityLabel: "Read aloud",
            isEnabled: enabled,
            action: {
                flags.spoke += 1
                enabled = false
            }
        ).withSettingsAction { flags.openedSettings += 1 }
        let rotation = ReaderFanRoundAction(
            id: "rotationLock", systemImage: "lock.open.rotation", accessibilityLabel: "Lock rotation",
            action: {}
        )
        ReaderPhoneFanMenu(
            isOpen: .constant(true),
            menu: ReaderFanMenu(
                pills: [], shareURL: nil, roundActions: [readAloud, rotation], accentColor: .red
            ),
            reduceMotion: true,
            availableWidth: 320
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(24)
    }
}

@MainActor
private struct FanKudosEnablementHost: View {
    let taps: FanTapCount
    @State private var enabled = true

    var body: some View {
        let title = ReaderEndCopy.kudosButtonTitle(given: !enabled)
        let kudos = ReaderFanRoundAction(
            id: "kudos",
            systemImage: enabled ? "heart" : "heart.fill",
            accessibilityLabel: title,
            isEnabled: enabled,
            isEmphasized: !enabled,
            action: {
                taps.count += 1
                enabled = false
            }
        )
        ReaderPhoneFanMenu(
            isOpen: .constant(true),
            menu: ReaderFanMenu(pills: [], shareURL: nil, roundActions: [kudos], accentColor: .red),
            reduceMotion: true,
            availableWidth: 320
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .padding(24)
    }
}

/// Holds the reader that opens `file` until released (`ReadiumBook.openHoldForTests`). Readers other
/// suites open (the privacy sweep's) go through untouched.
@MainActor
private final class ReaderOpenHold {
    private var book: ReadiumBook?
    private var continuation: CheckedContinuation<Void, Never>?

    init(holding file: URL) {
        ReadiumBook.openHoldForTests = { [self] book, url in
            guard url.standardizedFileURL == file.standardizedFileURL else { return false }
            self.book = book
            await withCheckedContinuation { self.continuation = $0 }
            return true
        }
    }

    /// The held reader's book. The reader starts opening from a SwiftUI task once it is on screen.
    func heldBook() async throws -> ReadiumBook {
        for _ in 0..<250 where book == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        return try #require(book, "The reader never started opening its book")
    }

    func release() {
        ReadiumBook.openHoldForTests = nil
        continuation?.resume()
        continuation = nil
    }
}
#endif
#endif
