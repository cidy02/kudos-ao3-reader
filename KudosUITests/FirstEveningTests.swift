import XCTest

/// Someone's first evening with Kudos, done by hand on the finished app: sign in, look for a work, open it, download
/// it, read for a while. Then iOS ends the app in the background, as it does overnight, and the second evening has
/// to begin on the very same page.
///
/// AO3 is the made-up one (`Scripts/ci/fake-ao3`), under AO3's own address, so nothing in the app is switched for the
/// test. Without it this test is skipped before anything is asked of the network: automation never contacts AO3
/// (docs/AO3_NETWORKING_POLICY.md). It has a scheme of its own, KudosUITests, for the same reason.
///
/// It finds things by the words on screen, as a reader (and VoiceOver) does.
final class FirstEveningTests: XCTestCase {
    /// The made-up reader and work, from Scripts/ci/fake-ao3/world.py.
    private let reader = (name: "quill_tester", password: "correct horse 1!")
    private let work = (id: "910001", title: "The Lamplighter", search: "lamplighter")

    func testReadingGoesOnWhereTheFirstEveningEnded() throws {
        try skipUnlessAO3IsMadeUp()
        continueAfterFailure = false
        try askMadeUpAO3("reset")

        let app = openedApp()
        signIn(in: app)
        openTheWork(in: app)
        try download(in: app)
        tap(app.buttons["Read"], "Read")
        let lastPage = try readAWhile(in: app)

        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackgroundSuspended, timeout: 10)
        app.terminate()
        app.launch()
        goHome(in: app)

        XCTAssertTrue(app.buttons["Account"].waitForExistence(timeout: 60), "Signed out after the first evening.")
        let resume = app.buttons["Resume"]
        tap(resume.waitForExistence(timeout: 20) ? resume : named(work.title, in: app.buttons), "Resume on Home")
        let firstPage = try page(in: app, timeout: 60) { $0 == lastPage }
        XCTAssertEqual(firstPage, lastPage, "The second evening begins on another page.")
        XCTAssertEqual(try downloads(), 1, "The work was fetched from AO3 again.")
    }

    /// AO3 answers a search with an error. The screen has to say so, rather than look as if nothing had been found or
    /// keep what was there before, and Try Again has to work.
    func testAFailedSearchSaysSoAndCanBeTriedAgain() throws {
        try skipUnlessAO3IsMadeUp()
        continueAfterFailure = false
        try askMadeUpAO3("reset")

        // The author of two works, and then one more word that only one of them has.
        let app = openedApp()
        search(for: "saltmarsh", in: app)
        let other = named("Low Tide Ledger", in: app.staticTexts)
        XCTAssertTrue(other.waitForExistence(timeout: 90), "The first search found nothing.")

        try askMadeUpAO3("fail", ["kind": "error", "path": "^/works/search", "times": 99])
        let filled = app.textFields["Library and AO3"]
        tap(filled.exists ? filled : app.textFields.firstMatch, "the search field, with the first word in it")
        app.typeText(" \(work.search)\n")
        let said = named("AO3 had a server problem", in: app.staticTexts).waitForExistence(timeout: 90)
        if !said { print("On screen after the failed search:\n\(app.debugDescription)") }
        XCTAssertTrue(said, "The search failed, and the screen doesn't say so.")
        for title in ["Low Tide Ledger", work.title] {
            XCTAssertFalse(named(title, in: app.staticTexts).exists, "\(title) is still there from the first search.")
        }

        try askMadeUpAO3("recover")
        tap(app.buttons["Try Again"], "Try Again")
        XCTAssertTrue(named(work.title, in: app.staticTexts).waitForExistence(timeout: 90), "Try Again found nothing.")
        XCTAssertFalse(other.exists, "Try Again asked for something else.")
    }

    // MARK: - The evening, step by step

    private func openedApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-hasCompletedOnboarding", "YES",
            "-hasPermanentlyDismissedSyncFolderOnboarding", "YES",
            "-readerMode", "paged"
        ]
        app.launch()
        return app
    }

    /// The app opens on the tab it was left on, which another test may have changed.
    private func goHome(in app: XCUIApplication) {
        tap(app.tabBars.buttons["Home"], "the Home tab", timeout: 120)
    }

    private func signIn(in app: XCUIApplication) {
        goHome(in: app)
        tap(app.buttons["Log in to AO3"], "Log in to AO3, on Home", timeout: 120)
        tap(app.buttons["Log In to AO3"], "Log In to AO3, on the account sheet")

        let name = app.textFields["Username or email"]
        tap(name, "the username")
        name.typeText(reader.name)
        let password = app.secureTextFields["Password"]
        tap(password, "the password")
        password.typeText(reader.password + "\n")

        // iOS may offer to keep the password, over the app or as part of it.
        let owners = [app, XCUIApplication(bundleIdentifier: "com.apple.springboard")]
        let account = named(reader.name, in: app.descendants(matching: .any))
        let signedIn = wait(upTo: 90) {
            if let offer = owners.map({ $0.buttons["Not Now"] }).first(where: { $0.exists }) { offer.tap() }
            return account.exists
        }
        if !signedIn { print("On screen after signing in:\n\(app.debugDescription)") }
        XCTAssertTrue(signedIn, "The account sheet never named the reader who signed in.")
        tap(app.buttons["Done"], "Done, on the account sheet")
    }

    private func openTheWork(in app: XCUIApplication) {
        search(for: work.search, in: app)
        // A cover carries its title too, in letters too small to tap. The row's own words are the largest.
        let titles = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", work.title))
        var row: XCUIElement?
        var place = CGRect.null
        let isStill = wait(upTo: 90) {
            let largest = titles.allElementsBoundByIndex.filter { isOnScreen($0, of: app) }
                .max { $0.frame.height * $0.frame.width < $1.frame.height * $1.frame.width }
            defer { place = largest?.frame ?? .null }
            row = largest
            return largest.map { $0.frame == place } ?? false
        }
        if !isStill { print("On screen instead of the results:\n\(app.debugDescription)") }
        XCTAssertTrue(isStill, "Never saw the work among the results.")
        row?.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func search(for words: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons["Search"]
        let button = app.buttons["Search"].firstMatch
        _ = wait(upTo: 120) { tab.exists || button.exists }
        tap(tab.exists ? tab : button, "the Search tab")
        let field = app.textFields["Library and AO3"]
        tap(field, "the search field")
        field.typeText(words + "\n")
    }

    /// Download, from the work's own menu, until the menu says the work is here.
    private func download(in app: XCUIApplication) throws {
        let menu = app.buttons["More Actions"].firstMatch
        tap(menu, "More Actions, on the work", timeout: 90)
        tap(app.buttons["Download"], "Download")

        let isHere = wait(upTo: 90) {
            guard menu.isHittable else { return false }
            menu.tap()
            let shown = app.buttons["Remove Download"].waitForExistence(timeout: 3)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.85)).tap()
            return shown
        }
        XCTAssertTrue(isHere, "The menu never said that the work is downloaded.")
        XCTAssertEqual(try downloads(), 1, "One tap on Download should fetch the work once.")
    }

    /// Turns pages until the eighth paragraph of the first chapter is behind, and says what is then on screen.
    private func readAWhile(in app: XCUIApplication) throws -> [String] {
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 90), "The book never opened.")
        let early = (1 ... 8).map { "Chapter 1, paragraph \($0)" }
        for _ in 0 ..< 30 {
            let shown = try page(in: app, timeout: 5) { !$0.isEmpty }
            if let first = shown.first, !early.contains(first) {
                XCTAssertTrue(first.hasPrefix("Chapter 1, "), "Turned past the first chapter, to \(first).")
                return shown
            }
            app.swipeLeft()
        }
        XCTFail("Thirty swipes never got past the first pages.")
        return []
    }

    // MARK: - What is on screen

    /// The paragraphs on the page, by the words each begins with ("Chapter 1, paragraph 9"). Waits for a page that
    /// has stopped moving and is the wanted one, and answers with the last page it saw when none comes.
    private func page(
        in app: XCUIApplication, timeout: TimeInterval, until isWanted: ([String]) -> Bool
    ) throws -> [String] {
        let deadline = Date.now + timeout
        var last = try paragraphs(in: app)
        while Date.now < deadline {
            Thread.sleep(forTimeInterval: 0.7)
            let now = try paragraphs(in: app)
            if now == last, isWanted(now) { return now }
            last = now
        }
        return last
    }

    /// The book keeps the pages beside this one ready, off screen, so a paragraph counts by where it is.
    private func paragraphs(in app: XCUIApplication) throws -> [String] {
        let screen = try app.snapshot()
        var found: [(name: String, frame: CGRect)] = []
        var waiting: [any XCUIElementSnapshot] = [screen]
        while let element = waiting.popLast() {
            waiting += element.children
            guard element.elementType == .staticText,
                  element.label.hasPrefix("Chapter "), element.label.contains(", paragraph ") else { continue }
            let onScreen = element.frame.intersection(screen.frame)
            guard onScreen.width > 8, onScreen.height > 8 else { continue }
            found.append((String(element.label.prefix { $0 != ":" }), element.frame))
        }
        let inOrder = found.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map(\.name)
        return inOrder.reduce(into: []) { names, name in
            if !names.contains(name) { names.append(name) }
        }
    }

    private func named(_ words: String, in query: XCUIElementQuery) -> XCUIElement {
        query.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
    }

    /// `isHittable` fails the test for an element that has no place on the screen, so this looks at the place first.
    private func isOnScreen(_ element: XCUIElement, of app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return !frame.isEmpty && app.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// Taps where the element is, as a finger does.
    private func tap(_ element: XCUIElement, _ what: String, timeout: TimeInterval = 30) {
        let element = element.firstMatch
        let isThere = element.waitForExistence(timeout: timeout)
        if !isThere { print("On screen instead of \(what):\n\(XCUIApplication().debugDescription)") }
        XCTAssertTrue(isThere, "Never saw \(what).")
        _ = wait(upTo: 5) { isOnScreen(element, of: XCUIApplication()) && element.isHittable }
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func wait(upTo seconds: TimeInterval, for isTrue: () -> Bool) -> Bool {
        let deadline = Date.now + seconds
        while Date.now < deadline {
            if isTrue() { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    // MARK: - The made-up AO3

    private func skipUnlessAO3IsMadeUp() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["KUDOS_MADE_UP_AO3"] == "1",
            "Needs the made-up AO3 (Scripts/ci/fake-ao3)."
        )
        let addresses = Self.addresses(of: "archiveofourown.org")
        try XCTSkipUnless(
            !addresses.isEmpty && addresses.isSubset(of: ["127.0.0.1", "::1"]),
            "AO3's name doesn't point at this machine, so this would be the real AO3."
        )
    }

    /// Looks a name up without contacting it.
    private static func addresses(of host: String) -> Set<String> {
        var wanted = addrinfo()
        wanted.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &wanted, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }

        var found: Set<String> = []
        var next = list
        while let entry = next?.pointee {
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let failed = getnameinfo(
                entry.ai_addr, entry.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST
            )
            let address = text.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
            found.insert(failed == 0 ? address ?? "?" : "?")
            next = entry.ai_next
        }
        return found
    }

    private func downloads() throws -> Int {
        let log = try JSONDecoder().decode(RequestLog.self, from: askMadeUpAO3("requests"))
        return log.requests.count(where: { $0.path.hasPrefix("/downloads/\(work.id)/") && $0.status == 200 })
    }

    /// One of the addresses the real AO3 doesn't have, for steering the made-up one.
    @discardableResult
    private func askMadeUpAO3(_ what: String, _ body: [String: Any]? = nil) throws -> Data {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://archiveofourown.org/__fake__/\(what)")))
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let answer = Answer()
        let arrived = expectation(description: "The made-up AO3 answers")
        URLSession.shared.dataTask(with: request) { data, response, _ in
            answer.data = (response as? HTTPURLResponse)?.statusCode == 200 ? data : nil
            arrived.fulfill()
        }.resume()
        wait(for: [arrived], timeout: 30)
        return try XCTUnwrap(answer.data, "The made-up AO3 isn't answering.")
    }
}

private nonisolated struct RequestLog: Decodable {
    nonisolated struct Entry: Decodable {
        let path: String
        let status: Int
    }

    let requests: [Entry]
}

/// Written once, before the expectation the test waits for is fulfilled, and read after it.
private nonisolated final class Answer: @unchecked Sendable {
    var data: Data?
}
