import XCTest

/// Real touches on Home's sidebar and Library's cards, over the app's own invented demo library.
final class HomeDrawerTouchTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    // MARK: The sidebar

    func testTheButtonOpensItAndEveryWayBackWorks() {
        let app = openedApp()
        shoot("01-home", app)
        openWithButton(app)
        shoot("02-open", app)
        for name in ["Reading Now", "Want to Read", "Reading Queues", "Collections"] {
            XCTAssertTrue(app.buttons[name].isHittable, "\(name) can't be tapped")
        }
        note("tab bar behind it: \(app.tabBars.buttons.allElementsBoundByIndex.map(\.label))")
        note("Open Sidebar behind it: \(app.buttons["Open Sidebar"].exists)")
        XCTAssertFalse(app.buttons["Open Sidebar"].exists, "VoiceOver still finds the page behind the sidebar")

        // The strip, in the middle and where the tab bar is.
        for height in [0.45, 0.955] {
            point(app, 0.93, height).tap()
            assertClosed(app)
            XCTAssertTrue(app.tabBars.buttons["Home"].isSelected, "A tap on the strip reached the page")
            openWithButton(app)
        }
        app.buttons["Close Sidebar"].tap()
        assertClosed(app)
        // Dragged back by the strip, then by a row: the row must not open.
        openWithButton(app)
        drag(app, from: (0.93, 0.5), to: (0.12, 0.5))
        assertClosed(app)
        openWithButton(app)
        let row = app.buttons["Want to Read"].coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        row.press(forDuration: 0.05, thenDragTo: point(app, 0.02, 0.4))
        assertClosed(app)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected, "The drag chose the row under it")
    }

    func testAPullFromTheEdgeOpensItAndNothingElseDoes() {
        let app = openedApp()
        app.swipeUp()
        let before = visibleText(app)
        // A short, slow pull falls back.
        drag(app, from: (0, 0.5), to: (0.2, 0.5), slowly: true)
        assertClosed(app)
        drag(app, from: (0, 0.5), to: (0.85, 0.5))
        assertOpen(app)
        shoot("03-pulled-open-after-scrolling", app)
        point(app, 0.93, 0.5).tap()
        assertClosed(app)
        XCTAssertEqual(visibleText(app), before, "Home lost its place")

        // From the middle: a sideways drag belongs to the page.
        drag(app, from: (0.35, 0.5), to: (0.95, 0.5))
        assertClosed(app)
        // Up and down along the very edge still scrolls.
        app.swipeDown(); app.swipeDown()
        let top = visibleText(app)
        drag(app, from: (0.01, 0.75), to: (0.01, 0.25))
        assertClosed(app)
        XCTAssertNotEqual(visibleText(app), top, "A scroll that starts at the edge was swallowed")
    }

    func testAPageOnHomeKeepsItsOwnBackGesture() {
        let app = openedApp(["-KudosDebugRoute", "homesection:recentlyUpdated"], waitForButton: false)
        let back = app.buttons["BackButton"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 90), "No page was pushed")
        sleep(1)
        XCTAssertFalse(app.buttons["Open Sidebar"].isHittable)
        shoot("04-pushed-page", app)
        drag(app, from: (0, 0.5), to: (0.85, 0.5))
        XCTAssertTrue(app.buttons["Open Sidebar"].waitForExistence(timeout: 10), "The edge no longer goes back")
        assertClosed(app)
        drag(app, from: (0, 0.5), to: (0.85, 0.5))
        assertOpen(app)
    }

    func testShortcutsOpenTheirPageOnceOverWhatLibraryHad() {
        let app = openedApp()
        choose("Collections", app)
        XCTAssertTrue(card(app, "Comfort reads").waitForExistence(timeout: 20))
        shoot("05-collections", app)
        card(app, "Comfort reads").tap()
        sleep(2)
        shoot("06-collection", app)

        app.tabBars.buttons["Home"].tap()
        for (index, name) in ["Reading Now", "Want to Read", "Reading Queues"].enumerated() {
            choose(name, app)
            shoot("07-\(index)-\(name.replacingOccurrences(of: " ", with: "-"))", app)
            app.tabBars.buttons["Home"].tap()
        }
        choose("Reading Queues", app)
        // Queues once, Want to Read, Reading Now, the collection, the index, and then Library itself.
        var steps = 0
        while app.buttons["BackButton"].firstMatch.exists, steps < 10 {
            app.buttons["BackButton"].firstMatch.tap()
            steps += 1
            sleep(1)
            if steps == 3 { shoot("08-back-on-the-collection", app) }
        }
        XCTAssertEqual(steps, 5, "Library's stack was not kept, or a page was pushed twice")
    }

    // MARK: Cards

    func testACollectionGrowsOutOfItsCardAndClosesIntoIt() {
        let app = openedApp()
        app.tabBars.buttons["Library"].tap()
        let shelfCard = card(app, "Comfort reads")
        XCTAssertTrue(shelfCard.waitForExistence(timeout: 30))
        for _ in 0..<12 where !shelfCard.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(shelfCard.isHittable, "The collection's card can't be reached")
        sleep(1)
        let place = shelfCard.frame
        shoot("09-shelf", app)
        shelfCard.tap()
        XCTAssertTrue(app.buttons["BackButton"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        shoot("10-collection-from-the-shelf", app)
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(shelfCard.waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertEqual(shelfCard.frame, place)
        shoot("11-back-on-the-shelf", app)
        // Closed by hand, from the edge.
        shelfCard.tap()
        sleep(2)
        drag(app, from: (0, 0.5), to: (0.9, 0.5))
        sleep(2)
        XCTAssertTrue(shelfCard.isHittable, "The edge no longer closes a collection")
    }

    /// The second book on Home becomes the first one once it is read: its page closes into the Resume card.
    func testABookOpensOutOfItsCoverAndFromItsMenu() {
        let app = openedApp()
        let cover = card(app, "Unanswered Is Not Unread")
        if !cover.waitForExistence(timeout: 20) { tree(app) }
        for _ in 0..<6 where !cover.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(cover.isHittable, "The second book has no cover on Home")
        shoot("17-home-covers", app)
        cover.press(forDuration: 1.2)
        let details = app.buttons["Work Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10), "No menu on the cover")
        sleep(1)
        shoot("18-cover-menu", app)
        details.tap()
        sleep(2)
        shoot("19-work-details", app)
        XCTAssertFalse(app.buttons["Open Sidebar"].exists && app.buttons["Open Sidebar"].isHittable, "No page opened")
        drag(app, from: (0, 0.5), to: (0.9, 0.5))
        XCTAssertTrue(app.buttons["Open Sidebar"].waitForExistence(timeout: 10), "The edge no longer closes it")
        assertClosed(app)
        cover.tap()
        sleep(4)
        shoot("20-reader", app)
        XCTAssertFalse(app.buttons["Open Sidebar"].exists && app.buttons["Open Sidebar"].isHittable, "No book opened")
    }

    /// Says what a pull from the edge does on Home's pushed pages, with and without the sidebar in the app.
    func testWhatTheEdgeDoesOnAPushedPage() {
        for rightToLeft in [false, true] {
            let turn = rightToLeft ? ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"] : []
            for (route, name) in [("homesection:recentlyUpdated", "chapters"), ("", "library")] {
                let app = openedApp(turn + (route.isEmpty ? [] : ["-KudosDebugRoute", route]), waitForButton: false)
                sleep(8)
                let back = app.buttons["BackButton"].firstMatch
                if route.isEmpty {
                    app.tabBars.buttons["Library"].tap()
                    let shelfCard = card(app, "Comfort reads")
                    _ = shelfCard.waitForExistence(timeout: 30)
                    shelfCard.tap()
                }
                guard back.waitForExistence(timeout: 60) else { note("\(name) rtl=\(rightToLeft): no page"); continue }
                sleep(2)
                for (edge, height) in [(0.0, 0.5), (0.0, 0.2), (0.004, 0.5), (0.012, 0.5), (0.03, 0.5)] where back.exists {
                    let from = rightToLeft ? 0.9999 - edge : edge
                    print("NOTE-TIME \(Date()) \(name) rtl=\(rightToLeft) from \(from),\(height)")
                    drag(app, from: (from, height), to: (rightToLeft ? 0.15 : 0.85, height))
                    sleep(2)
                    note("\(name) rtl=\(rightToLeft) from \(from),\(height): \(back.exists ? "still there" : "went back")"
                        + " sidebar=\(app.buttons["Close Sidebar"].exists)")
                }
                shoot("30-\(name)-\(rightToLeft ? "rtl" : "ltr")", app)
                app.terminate()
            }
        }
    }

    /// Where the right edge begins, for a finger.
    func testWhatTheRightEdgeDoesOnHome() {
        let app = openedApp(["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
        for from in [0.9999, 0.998, 0.995, 0.99, 0.98, 0.96] {
            drag(app, from: (from, 0.62), to: (0.15, 0.62))
            sleep(2)
            let isOpen = app.buttons["Close Sidebar"].exists
            note("home rtl from \(from): sidebar=\(isOpen) button=\(app.buttons["Open Sidebar"].exists)")
            shoot("31-from-\(from)", app)
            if isOpen { app.buttons["Close Sidebar"].tap(); sleep(1) }
        }
        for from in [0.0, 0.002] {
            drag(app, from: (from, 0.62), to: (0.85, 0.62))
            sleep(2)
            note("home rtl from the left \(from): sidebar=\(app.buttons["Close Sidebar"].exists)")
        }
    }

    // MARK: Other settings

    func testRightToLeft() {
        let app = openedApp(["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"])
        shoot("12-rtl-home", app)
        drag(app, from: (0.999, 0.5), to: (0.15, 0.5))
        assertOpen(app)
        shoot("13-rtl-open", app)
        point(app, 0.07, 0.5).tap()
        assertClosed(app)
    }

    func testTheLargestText() {
        let app = openedApp(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        shoot("14-largest-home", app)
        openWithButton(app)
        shoot("15-largest-open", app)
        let last = app.buttons["Collections"]
        for _ in 0..<6 where !last.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(last.isHittable, "The last shortcut can't be reached")
        last.tap()
        XCTAssertTrue(app.tabBars.buttons["Library"].waitForExistence(timeout: 10))
        sleep(1)
        XCTAssertTrue(app.tabBars.buttons["Library"].isSelected)
    }

    func testDarkAndSepia() {
        for theme in ["oled", "sepia"] {
            let app = openedApp(["-appTheme", theme])
            openWithButton(app)
            shoot("16-\(theme)-open", app)
            app.terminate()
        }
    }

    /// Slow enough to watch. Recorded by run.sh, and it proves nothing by itself.
    func testForTheRecording() {
        let app = openedApp()
        sleep(1)
        openWithButton(app)
        sleep(1)
        point(app, 0.93, 0.5).tap()
        sleep(1)
        drag(app, from: (0, 0.5), to: (0.85, 0.5), slowly: true)
        sleep(1)
        drag(app, from: (0.93, 0.5), to: (0.15, 0.5), slowly: true)
        sleep(1)
        drag(app, from: (0, 0.5), to: (0.7, 0.5))
        sleep(1)
        app.buttons["Collections"].tap()
        sleep(2)
        card(app, "Comfort reads").tap()
        sleep(2)
        app.buttons["BackButton"].firstMatch.tap()
        sleep(2)
        app.buttons["BackButton"].firstMatch.tap()
        sleep(1)
        let shelfCard = card(app, "Comfort reads")
        for _ in 0..<12 where !shelfCard.isHittable { app.swipeUp(velocity: .slow) }
        sleep(1)
        shelfCard.tap()
        sleep(2)
        app.buttons["BackButton"].firstMatch.tap()
        sleep(2)
    }

    // MARK: Steps

    private func openedApp(_ extra: [String] = [], waitForButton: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-KudosDemoLibrary", "YES", "-hasCompletedOnboarding", "YES",
            "-hasPermanentlyDismissedSyncFolderOnboarding", "YES", "-selectedAppTab", "home"
        ] + extra
        app.launch()
        if waitForButton {
            let button = app.buttons["Open Sidebar"]
            if !button.waitForExistence(timeout: 120) { tree(app); XCTFail("Home has no sidebar button") }
            sleep(3)
        }
        return app
    }

    private func openWithButton(_ app: XCUIApplication) {
        let button = app.buttons["Open Sidebar"]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "No sidebar button")
        button.tap()
        assertOpen(app)
    }

    private func choose(_ name: String, _ app: XCUIApplication) {
        openWithButton(app)
        app.buttons[name].firstMatch.tap()
        let library = app.tabBars.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertTrue(library.isSelected, "\(name) did not open Library")
        XCTAssertTrue(app.buttons["BackButton"].firstMatch.exists, "\(name) opened no page")
    }

    private func assertOpen(_ app: XCUIApplication, line: UInt = #line) {
        let close = app.buttons["Close Sidebar"]
        if !close.waitForExistence(timeout: 5) { shoot("failed-open-\(line)", app); tree(app) }
        sleep(1)
        XCTAssertTrue(close.exists && close.isHittable, "The sidebar is not open", line: line)
    }

    private func assertClosed(_ app: XCUIApplication, line: UInt = #line) {
        let gone = app.buttons["Close Sidebar"].waitForNonExistence(timeout: 5)
        if !gone { shoot("failed-closed-\(line)", app); tree(app) }
        XCTAssertTrue(gone, "The sidebar is still there", line: line)
    }

    private func card(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    private func point(_ app: XCUIApplication, _ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func drag(_ app: XCUIApplication, from: (Double, Double), to: (Double, Double), slowly: Bool = false) {
        point(app, from.0, from.1).press(
            forDuration: 0.05, thenDragTo: point(app, to.0, to.1),
            withVelocity: slowly ? .slow : .default, thenHoldForDuration: slowly ? 0.3 : 0
        )
    }

    /// Where a few of the words on screen are, to see whether the page moved.
    private func visibleText(_ app: XCUIApplication) -> [String] {
        app.staticTexts.allElementsBoundByIndex.prefix(12).map { "\($0.label.prefix(30)) \(Int($0.frame.minY))" }
    }

    private func note(_ text: String) { print("NOTE \(text)") }

    private func tree(_ app: XCUIApplication) { print("TREE-START\n\(app.debugDescription)\nTREE-END") }

    private func shoot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "shot-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
