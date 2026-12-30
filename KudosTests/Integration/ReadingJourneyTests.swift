import Foundation
import SwiftData
import SwiftUI
import Testing

#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import UIKit
@testable import Kudos

extension IntegrationSuites {
    /// The app's own reader, in a window, on a book that came from the made-up AO3.
    @MainActor
    struct ReadingJourneyTests {
        /// Read to the middle of the second chapter, close the app, open it again:
        /// the same paragraph is there, and just looking at it does not move it.
        @Test(arguments: [true, false])
        func theBookOpensWhereTheReaderLeftIt(scroll: Bool) async throws {
            try await journey { phone in
                let before = UserDefaults.standard.string(forKey: ReaderScreen.modeKey)
                defer { UserDefaults.standard.set(before, forKey: ReaderScreen.modeKey) }
                for defaults in [UserDefaults.standard, phone.defaults] {
                    defaults.set((scroll ? ReadingMode.scroll : .paged).rawValue, forKey: ReaderScreen.modeKey)
                }
                #expect(try await phone.download(FakeAO3.Work.threeChapters) == [.done])

                var screen = try await ReaderScreen(try phone.work(FakeAO3.Work.threeChapters), on: phone)
                let opening = try await screen.settledParagraphs()
                #expect(!opening.contains { $0.hasPrefix("Chapter 2") }, "a new book opened at \(opening)")
                try await screen.go(toChapter: 2, progression: 0.5)
                if !scroll { #expect(await screen.navigator.goForward(options: NavigatorGoOptions())) }
                let left = try #require(try await screen.settledParagraphs().first)
                #expect(left.hasPrefix("Chapter 2, paragraph"))
                try await screen.close()

                for visit in ["first", "second"] {
                    try phone.relaunch()
                    let work = try phone.work(FakeAO3.Work.threeChapters)
                    #expect(work.lastReadDate != nil)
                    let progress = try #require(work.readiumProgress)
                    #expect((0.3 ... 0.7).contains(progress), "\(visit) visit: the library says \(progress)")
                    // The Mac goes by these two. The preface is 0.
                    #expect(work.lastSpineIndex == 2)
                    #expect((0.3 ... 0.9).contains(work.lastScrollFraction), "\(work.lastScrollFraction)")

                    screen = try await ReaderScreen(work, on: phone)
                    let found = try await screen.settledParagraphs()
                    #expect(found.contains(left), "\(visit) visit: left at \(left), found \(found)")
                    try await screen.close()
                }
            }
        }

        /// The app saves a place now and then while somebody reads. A page turned just before closing has to be saved
        /// by the closing.
        @Test(arguments: [true, false])
        func thePageTurnedLastIsSavedToo(scroll: Bool) async throws {
            try await journey { phone in
                let before = UserDefaults.standard.string(forKey: ReaderScreen.modeKey)
                defer { UserDefaults.standard.set(before, forKey: ReaderScreen.modeKey) }
                for defaults in [UserDefaults.standard, phone.defaults] {
                    defaults.set((scroll ? ReadingMode.scroll : .paged).rawValue, forKey: ReaderScreen.modeKey)
                }
                #expect(try await phone.download(FakeAO3.Work.threeChapters) == [.done])
                let work = try phone.work(FakeAO3.Work.threeChapters)
                var left = ""
                // The first turn is saved at once, and the next one not before two seconds later. A place that is
                // there earlier can only come from closing. A Mac too slow to tell the two apart gets another try.
                var savedByClosing = false
                var tries: [String] = []
                for _ in 1 ... 5 where !savedByClosing {
                    guard let screen = try? await ReaderScreen(work, on: phone, mayFail: true) else {
                        tries.append("the book never came")
                        continue
                    }
                    try await screen.go(toChapter: 2, progression: 0.2)
                    let opening = try await screen.settledParagraphs()
                    let start = work.readiumLocator
                    try await screen.turnPage()
                    // The last look that still found the old place: the save came after it, however slow the Mac is.
                    var firstSave = ContinuousClock.now
                    try await eventually("the first turn was never saved") {
                        let look = ContinuousClock.now
                        if work.readiumLocator != start { return true }
                        firstSave = look
                        return false
                    }
                    let before = work.readiumLocator
                    try await screen.turnPage()
                    left = try #require(await screen.paragraphs().last)
                    #expect(!opening.contains(left), "the pages never turned: \(opening), \(left)")
                    let closed = ContinuousClock.now - firstSave
                    screen.leave()
                    while work.readiumLocator == before, ContinuousClock.now - firstSave < .seconds(4) {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    let saved = ContinuousClock.now - firstSave
                    savedByClosing = work.readiumLocator != before && saved < .seconds(1.9)
                    tries.append("closed after \(closed), saved after \(saved)")
                    try await screen.close()
                }
                #expect(savedByClosing, "closing never saved the page turned last: \(tries)")

                try phone.relaunch()
                let screen = try await ReaderScreen(try phone.work(FakeAO3.Work.threeChapters), on: phone)
                let found = try await screen.settledParagraphs()
                #expect(found.contains(left), "left at \(left), found \(found)")
                try await screen.close()
            }
        }
    }
}

/// The reader as the library opens it.
@MainActor
private final class ReaderScreen {
    static let modeKey = "readerMode"

    struct NeverShown: Error {}

    let navigator: EPUBNavigatorViewController
    private let window: UIWindow
    private let work: SavedWork
    private let context: ModelContext

    /// `mayFail`: whoever opens it tries again when a slow Mac never gets to show the book.
    init(_ work: SavedWork, on phone: Phone, mayFail: Bool = false) async throws {
        self.work = work
        context = phone.context
        let auth = phone.authService()
        await auth.restoreSession()
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = UIWindow(windowScene: try #require(scenes.first))
        window.rootViewController = UIHostingController(rootView: Self.view(of: work, on: phone, auth: auth))
        window.makeKeyAndVisible()
        self.window = window

        // Not with `eventually`: a wait that fails there has failed the test, whoever catches the error.
        var found: EPUBNavigatorViewController?
        let end = ContinuousClock.now + .seconds(90)
        while found?.viewport == nil, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
            found = Self.findNavigator(in: window.rootViewController)
        }
        if found?.viewport == nil {
            let shown = Self.outline(of: window.rootViewController)
            let says = "\(work.title), rated \(work.rating), book here: \(work.hasEPUB), navigator here: \(found != nil). "
                + "On screen: \(shown)"
            if mayFail { print(says) } else { Issue.record("the reader never showed the book: \(says)") }
            window.isHidden = true
            window.rootViewController = nil
            throw NeverShown()
        }
        navigator = try #require(found)
    }

    private static func view(of work: SavedWork, on phone: Phone, auth: AO3AuthService) -> some View {
        let name = phone.folder.lastPathComponent
        return NavigationStack { LocalWorkDestinationView(destination: .reader(work)) }
            .environment(AppRouter())
            .environment(PrivacyGate())
            .environment(ThemeManager())
            .environment(auth)
            .environment(AO3InboxModel())
            .environment(DownloadQueue())
            .environment(ActionToastCenter())
            .environment(ReaderSpeechController())
            .environment(SubscriptionScanService(
                store: SubscriptionScanStore(directoryURL: phone.folder, authenticationScope: name)
            ))
            .environment(FollowedTagUpdateStore(directory: nil))
            .environment(MailSubscriptionDriver(
                credentialsVault: KeychainMailCredentialsVault(service: name),
                store: FileSubscriptionUpdateStore(directoryURL: phone.folder)
            ))
            .modelContainer(phone.library)
            .defaultAppStorage(phone.defaults)
    }

    private static func outline(of controller: UIViewController?) -> String {
        guard let controller else { return "nothing" }
        let children = controller.children.map(outline).joined(separator: ", ")
        // Without the types inside: a hosted view's name runs to pages.
        return String("\(type(of: controller))".prefix { $0 != "<" }) + (children.isEmpty ? "" : " [\(children)]")
    }

    private static func findNavigator(in controller: UIViewController?) -> EPUBNavigatorViewController? {
        if let navigator = controller as? EPUBNavigatorViewController { return navigator }
        for child in controller?.children ?? [] {
            if let navigator = findNavigator(in: child) { return navigator }
        }
        return nil
    }

    func go(toChapter chapter: Int, progression: Double) async throws {
        let book = try await ReadiumPublicationLoader.openEPUB(at: work.fileURL)
        // The preface comes before the first chapter.
        let place = Locator(
            href: book.readingOrder[chapter].url(), mediaType: .xhtml,
            locations: Locator.Locations(progression: progression)
        )
        let went = await navigator.go(to: place, options: NavigatorGoOptions(animated: false))
        #expect(went)
    }

    /// The beginnings of the paragraphs on the screen, "Chapter 2, paragraph 14". None while the page loads.
    func paragraphs() async -> [String] {
        let shown = try? await navigator.evaluateJavaScript("""
        [...document.querySelectorAll('p')].filter((p) => [...p.getClientRects()].some((r) =>
          r.right > 1 && r.left < innerWidth - 1 && r.bottom > 1 && r.top < innerHeight - 1
        )).map((p) => p.textContent.split(':')[0]);
        """).get()
        return shown as? [String] ?? []
    }

    /// The same once nothing has moved for two seconds.
    func settledParagraphs() async throws -> [String] {
        var last: [String] = []
        var since = ContinuousClock.now
        try await eventually("the page never came to rest") {
            let now = await paragraphs()
            if now != last || now.isEmpty {
                last = now
                since = .now
            }
            return ContinuousClock.now - since > .seconds(2)
        }
        return last
    }

    /// Turns one page, and waits until the navigator has told the app about the new place.
    func turnPage() async throws {
        let before = navigator.currentLocation
        let turned = await navigator.goForward(options: NavigatorGoOptions(animated: false))
        #expect(turned)
        try await eventually("the page never turned") { navigator.currentLocation != before }
    }

    func leave() {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Leaves the reader the way going back does, and lets it write its last word.
    func close() async throws {
        leave()
        try await Task.sleep(for: .seconds(1))
        try await eventually("the reader never saved the place it was closed at") {
            !context.hasChanges && !work.readiumLocator.isEmpty
        }
    }
}
#endif
