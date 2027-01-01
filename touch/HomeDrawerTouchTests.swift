import UIKit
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
        // A small drag on a row settles open again. The row stays under the finger, and must not open either.
        openWithButton(app)
        let last = app.buttons["Collections"].coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5))
        last.press(
            forDuration: 0.05, thenDragTo: last.withOffset(CGVector(dx: -40, dy: 0)),
            withVelocity: .slow, thenHoldForDuration: 0.3
        )
        sleep(1)
        assertOpen(app)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected || !app.tabBars.buttons["Library"].isSelected)
        XCTAssertFalse(app.buttons["BackButton"].firstMatch.exists, "A drag that fell back chose the row")
        app.buttons["Close Sidebar"].tap()
        assertClosed(app)
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected)
        // A pull at the height of the Resume card, which moves along under the finger: no book opens.
        drag(app, from: (0, 0.3), to: (0.85, 0.3))
        assertOpen(app)
        app.buttons["Close Sidebar"].tap()
        assertClosed(app)
        XCTAssertTrue(app.buttons["Open Sidebar"].isHittable, "The pull opened the book under it")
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
        let app = openedApp()
        // Home's first card, opened from its menu: a page in Home's own stack.
        let hero = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH 'Reading progress' AND label CONTAINS 'Sodium Lights'")
        ).firstMatch
        if !hero.waitForExistence(timeout: 20) { tree(app) }
        hero.press(forDuration: 1.2)
        let details = app.buttons["Work Details"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 10), "No menu on the card")
        sleep(1)
        details.tap()
        XCTAssertTrue(app.buttons["BackButton"].firstMatch.waitForExistence(timeout: 20), "No page was pushed")
        sleep(1)
        XCTAssertFalse(app.buttons["Open Sidebar"].isHittable)
        shoot("04-pushed-page", app)
        drag(app, from: (0, 0.5), to: (0.85, 0.5))
        XCTAssertTrue(app.buttons["Open Sidebar"].waitForExistence(timeout: 10), "The edge no longer goes back")
        assertClosed(app)
        sleep(1)
        drag(app, from: (0, 0.5), to: (0.85, 0.5))
        assertOpen(app)
        app.buttons["Close Sidebar"].tap()
        assertClosed(app)
        // One pushed the ordinary way: the reading time under the title.
        let stats = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'this week'")).firstMatch
        guard stats.exists else { note("no reading time to tap"); return }
        stats.tap()
        sleep(3)
        shoot("04-stats-page", app)
        note("reading time: Home tab \(app.tabBars.buttons["Home"].isSelected), back \(app.buttons["BackButton"].firstMatch.exists)")
        drag(app, from: (0, 0.5), to: (0.85, 0.5))
        sleep(2)
        note("after the pull: back \(app.buttons["BackButton"].firstMatch.exists), sidebar \(app.buttons["Close Sidebar"].exists)")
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
        // Queues, which took the place of the two shortcuts before it, the collection, the index, and then Library.
        var steps = 0
        while app.buttons["BackButton"].firstMatch.exists, steps < 10 {
            app.buttons["BackButton"].firstMatch.tap()
            steps += 1
            sleep(1)
            if steps == 1 { shoot("08-back-on-the-collection", app) }
        }
        XCTAssertEqual(steps, 3, "Library's stack was not kept, or shortcuts pile up")
    }

    /// What Fits is a page of its own: the queues stay under it, and the shortcut for the queues leads to them.
    func testWhatFitsStaysUnderTheNextShortcut() {
        let app = openedApp()
        choose("Reading Queues", app)
        let search = app.textFields["Search queues"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 20), "No queues")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'What Fits'")).firstMatch
        note("What Fits as VoiceOver finds it: \(row.exists)")
        if row.exists, row.isHittable {
            row.tap()
        } else {
            // The row under the search field.
            search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 60)).tap()
        }
        let half = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '30 min'")).firstMatch
        if !half.waitForExistence(timeout: 10) { tree(app) }
        XCTAssertTrue(half.exists, "What Fits did not open")
        shoot("21-what-fits", app)
        app.tabBars.buttons["Home"].tap()
        choose("Reading Queues", app)
        shoot("22-the-queues-again", app)
        XCTAssertTrue(search.waitForExistence(timeout: 10) && search.isHittable, "The shortcut did not lead to the queues")
        XCTAssertFalse(half.exists && half.isHittable, "The shortcut landed on What Fits")
        app.buttons["BackButton"].firstMatch.tap()
        sleep(2)
        XCTAssertTrue(half.exists && half.isHittable, "What Fits is gone from under it")
        app.buttons["BackButton"].firstMatch.tap()
        sleep(2)
        XCTAssertTrue(search.isHittable, "The first queues are gone")
    }

    /// The same row from Home's own way to the queues: another stack, and nothing of Library's under it.
    func testWhatFitsOpensFromHomesOwnQueues() {
        let app = openedApp()
        let organise = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Organise'")).firstMatch
        for _ in 0..<12 where !(organise.exists && organise.isHittable) { app.swipeUp(velocity: .slow) }
        if !organise.exists { tree(app) }
        XCTAssertTrue(organise.exists && organise.isHittable, "Home's queues can't be reached")
        note("Home's way to the queues: \(organise.label)")
        organise.tap()
        let search = app.textFields["Search queues"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 20), "No queues")
        XCTAssertTrue(app.tabBars.buttons["Home"].isSelected, "These are Library's queues")
        // On the words, where a finger goes. The button VoiceOver finds is a small one behind the row.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 72)).tap()
        let half = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '30 min'")).firstMatch
        if !half.waitForExistence(timeout: 10) { shoot("failed-what-fits-from-home", app); tree(app) }
        XCTAssertTrue(half.exists, "What Fits did not open from Home's queues")
        shoot("23-what-fits-from-home", app)
        // One of its books opens as well, and every Back leads one page down.
        let book = app.staticTexts["Winter Garden"].firstMatch
        if book.waitForExistence(timeout: 5), book.isHittable {
            book.tap()
            sleep(4)
            shoot("24-a-book-from-what-fits", app)
            note("a book from What Fits: What Fits still on screen \(half.exists && half.isHittable)")
            if !(half.exists && half.isHittable) { drag(app, from: (0, 0.5), to: (0.9, 0.5)); sleep(2) }
        } else { note("no Winter Garden to tap") }
        note("What Fits after the book: \(half.exists && half.isHittable)")
        guard half.exists, half.isHittable else { shoot("25-after-the-book", app); return }
        app.buttons["BackButton"].firstMatch.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 10), "Back did not lead to the queues")
        // And a second time.
        sleep(1)
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 72)).tap()
        XCTAssertTrue(half.waitForExistence(timeout: 10), "The second tap opened nothing")
        sleep(2)
        app.buttons["BackButton"].firstMatch.tap()
        sleep(2)
        note("back once: queues \(search.exists && search.isHittable), What Fits \(half.exists)")
        shoot("26-back-once", app)
        app.buttons["BackButton"].firstMatch.tap()
        sleep(2)
        let sidebar = app.buttons["Open Sidebar"]
        note("back twice: sidebar button \(sidebar.exists), back \(app.buttons["BackButton"].firstMatch.exists), queues \(search.exists)")
        shoot("27-back-twice", app)
        XCTAssertTrue(organise.exists && organise.isHittable, "Back did not lead to Home as it was")
        // Home is scrolled down, so its bar and the sidebar's button are away. They come with its top.
        for _ in 0..<8 where !(sidebar.exists && sidebar.isHittable) { app.swipeDown(velocity: .fast) }
        if !sidebar.exists { tree(app) }
        XCTAssertTrue(sidebar.exists && sidebar.isHittable, "Home has no sidebar button after the queues")
        openWithButton(app)
        app.buttons["Close Sidebar"].tap()
        assertClosed(app)
    }

    /// Not the sidebar's: a page that says itself what its rows open, in the same way What Fits was lost. Only a note.
    func testInsightsRowsOpen() {
        let app = openedApp()
        let stats = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'this week'")).firstMatch
        XCTAssertTrue(stats.waitForExistence(timeout: 20), "No reading time on Home")
        stats.tap()
        XCTAssertTrue(app.navigationBars["Reading Insights"].waitForExistence(timeout: 20), "No Insights")
        sleep(2)
        shoot("28-insights", app)
        for (index, words) in ["Downloads", "Finished", "See all"].enumerated() {
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", words)).firstMatch
            for _ in 0..<14 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
            guard row.exists, row.isHittable else {
                note("Insights, \(words): not found")
                for _ in 0..<5 { app.swipeDown(velocity: .fast) }
                continue
            }
            let label = row.label.prefix(60), enabled = row.isEnabled
            row.tap()
            sleep(3)
            let left = !app.navigationBars["Reading Insights"].exists
            note("Insights, \(words): '\(label)' enabled \(enabled), opened a page \(left)")
            shoot("29-insights-\(index)", app)
            if left { app.buttons["BackButton"].firstMatch.tap(); sleep(2) }
            for _ in 0..<5 { app.swipeDown(velocity: .fast) }
        }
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

    /// iOS 26 could leave the card a page grew out of undrawn after a swipe back: there to tap, and not to see.
    func testACollectionsCardIsStillDrawnAfterEveryWayBack() throws {
        let app = openedApp()
        app.tabBars.buttons["Library"].tap()
        let shelfCard = card(app, "Comfort reads")
        XCTAssertTrue(shelfCard.waitForExistence(timeout: 30))
        for _ in 0..<12 where !shelfCard.isHittable { app.swipeUp(velocity: .slow) }
        sleep(2)
        try goBackEveryWay(from: shelfCard, "shelf", app)

        app.tabBars.buttons["Home"].tap()
        choose("Collections", app)
        let row = card(app, "Comfort reads")
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        sleep(1)
        try goBackEveryWay(from: row, "index", app)
    }

    private func goBackEveryWay(from card: XCUIElement, _ place: String, _ app: XCUIApplication) throws {
        let before = try pixels(card.screenshot().image)
        // The switch that only a collection's own page has.
        let page = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "Show on Home")).firstMatch
        let speeds: [XCUIGestureVelocity] = [
            .fast, .default, .slow, XCUIGestureVelocity(rawValue: 3000), .fast, XCUIGestureVelocity(rawValue: 1500)
        ]
        for (index, speed) in speeds.enumerated() {
            card.tap()
            XCTAssertTrue(page.waitForExistence(timeout: 10), "No page opened")
            // The last ones come as early as the test can: right after the page is there.
            if index < 4 { sleep(1) }
            point(app, 0, 0.5).press(
                forDuration: 0.01, thenDragTo: point(app, 0.9, 0.5), withVelocity: speed, thenHoldForDuration: 0
            )
            XCTAssertTrue(card.waitForExistence(timeout: 10), "\(place) \(index): the swipe did not go back")
            sleep(2)
            let difference = try zip(before, pixels(card.screenshot().image)).map { abs(Double($0) - Double($1)) }
                .reduce(0, +) / Double(before.count) / 255
            note("\(place), swipe \(index): the card differs by \(difference)")
            if difference > 0.03 { shoot("card-gone-\(place)-\(index)", app) }
            XCTAssertLessThan(difference, 0.03, "\(place) \(index): the card is not drawn as before")
        }
        // Pulled down from the top: iOS may close the page, or the page refreshes.
        card.tap()
        sleep(2)
        drag(app, from: (0.5, 0.25), to: (0.5, 0.9))
        sleep(2)
        let closed = !page.exists
        note("\(place), pulled down: \(closed ? "closed" : "stays open")")
        if !closed { app.buttons["BackButton"].firstMatch.tap(); sleep(2) }
        let last = try zip(before, pixels(card.screenshot().image)).map { abs(Double($0) - Double($1)) }
            .reduce(0, +) / Double(before.count) / 255
        note("\(place), after pulling down: the card differs by \(last)")
        XCTAssertLessThan(last, 0.03, "\(place): the card is not drawn after a pull down")
    }

    /// Small enough that a point's shift counts for little, and an empty card for much.
    private func pixels(_ image: UIImage) throws -> [UInt8] {
        let picture = try XCTUnwrap(image.cgImage)
        let width = 48, height = 32
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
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
        sleep(2)
        // Home is scrolled down, so its bar and the sidebar's button are away.
        XCTAssertTrue(cover.isHittable, "The edge no longer closes it")
        XCTAssertFalse(app.buttons["Close Sidebar"].exists)
        shoot("19-back-on-the-cover", app)
        cover.tap()
        sleep(4)
        shoot("20-reader", app)
        XCTAssertFalse(cover.exists && cover.isHittable, "No book opened")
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
