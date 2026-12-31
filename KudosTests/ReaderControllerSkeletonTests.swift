import Foundation
import Testing
import WebKit
@testable import Kudos

#if os(macOS)
/// The legacy reader's skeleton lifts when a chapter fails to load, but not when a newer load
/// only cancelled or interrupted the one before it.
@MainActor
struct ReaderControllerSkeletonTests {
    private let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
    private let interrupted = NSError(domain: "WebKitErrorDomain", code: 102)

    /// Two chapters on disk; the failures below are handed to the delegate directly, against the
    /// navigations the controller's own loads started.
    private func chapters() throws -> (first: URL, second: URL, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let first = root.appendingPathComponent("one.xhtml"), second = root.appendingPathComponent("two.xhtml")
        try write("<p>One</p>", to: first)
        try write("<p>Two</p>", to: second)
        return (first, second, root)
    }

    /// As in an EPUB: without the namespace or a head, the layout script has nothing to work on.
    private func write(_ body: String, to url: URL) throws {
        try """
        <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter</title></head><body>\(body)</body></html>
        """.write(to: url, atomically: true, encoding: .utf8)
    }

    @Test func aLoadReplacedByTheNextKeepsTheSkeleton() throws {
        let controller = ReaderController()
        let (first, second, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        let replaced = try #require(controller.loadNavigation)
        controller.load(second, readAccess: root, landOnLast: false)
        controller.webView(controller.webView, didFailProvisionalNavigation: replaced, withError: cancelled)
        controller.webView(controller.webView, didFail: replaced, withError: interrupted)
        #expect(!controller.hasLaidOutPage)
    }

    /// The opening load refused by its own policy check gets 102 with no load after it.
    @Test func theLatestLoadsOwnCancelLiftsTheSkeleton() throws {
        let controller = ReaderController()
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        let current = try #require(controller.loadNavigation)
        controller.webView(controller.webView, didFailProvisionalNavigation: current, withError: interrupted)
        #expect(controller.hasLaidOutPage)
    }

    /// The reader disappears, then reappears and resets the skeleton while its EPUB parses; the
    /// late cancel from teardown's stopLoading must not lift it before any chapter has laid out.
    @Test func teardownsLateCancelKeepsTheSkeletonOfAReappearingReader() throws {
        let controller = ReaderController()
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        let stopped = try #require(controller.loadNavigation)
        controller.teardown()
        #expect(controller.loadNavigation == nil)
        controller.hasLaidOutPage = false
        controller.webView(controller.webView, didFailProvisionalNavigation: stopped, withError: cancelled)
        controller.webView(controller.webView, didFail: stopped, withError: interrupted)
        #expect(!controller.hasLaidOutPage)
    }

    /// Between teardown and the reappearing reader's next load, WebKit may report the cancel with
    /// a nil navigation; with no latest load, that is still no failure.
    @Test func aNilNavigationCancelAfterTeardownKeepsTheSkeleton() throws {
        let controller = ReaderController()
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        controller.teardown()
        controller.hasLaidOutPage = false
        controller.webView(controller.webView, didFailProvisionalNavigation: nil, withError: cancelled)
        controller.webView(controller.webView, didFail: nil, withError: interrupted)
        #expect(!controller.hasLaidOutPage)
    }

    @Test func aRealFailureLiftsTheSkeleton() throws {
        let controller = ReaderController()
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        let failed = NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)
        controller.webView(controller.webView, didFailProvisionalNavigation: nil, withError: failed)
        #expect(controller.hasLaidOutPage)
    }

    /// The normal path: the chapter loads, its layout script runs, then the skeleton lifts. The
    /// timeout is pushed far out so only didFinish's own lift can raise the flag in time.
    @Test func aChapterThatLoadsLiftsTheSkeletonOnceItsLayoutRan() async throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        for _ in 0 ..< 200 where !controller.hasLaidOutPage {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.hasLaidOutPage)
        let layout = (try? await controller.webView.evaluateJavaScript("typeof window.readerStep")) as? String
        #expect(layout == "function")
    }

    /// A load that never reports back still lifts the skeleton once the timeout passes. With no
    /// navigation delegate, only the timer `load()` starts can lift it.
    @Test func theSafetyTimeoutLiftsTheSkeleton() async throws {
        let controller = ReaderController()
        controller.webView.navigationDelegate = nil
        controller.layoutTimeout = .milliseconds(50)
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        for _ in 0 ..< 100 where !controller.hasLaidOutPage {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(controller.hasLaidOutPage)
    }

    /// Torn down mid-load, then back while the EPUB parses again: neither the stopped load's
    /// timeout nor its layout answer may lift the skeleton before the next load starts.
    @Test func aStoppedLoadsTimeoutKeepsTheSkeletonOfAReappearingReader() async throws {
        let controller = ReaderController()
        controller.webView.navigationDelegate = nil
        controller.layoutTimeout = .milliseconds(50)
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        let stopped = controller.generation
        controller.teardown()
        controller.hasLaidOutPage = false
        controller.markLaidOut(generation: stopped)
        #expect(!controller.hasLaidOutPage)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!controller.hasLaidOutPage)
    }

    /// A layout answer or timeout from a load that is no longer the latest leaves the skeleton.
    @Test func aLiftFromAnOlderLoadKeepsTheSkeleton() {
        let controller = ReaderController()
        controller.markLaidOut(generation: controller.generation - 1)
        #expect(!controller.hasLaidOutPage)
        controller.markLaidOut(generation: controller.generation)
        #expect(controller.hasLaidOutPage)
    }

    /// The web content process ended mid-load with no host to reload it: no navigation callback
    /// follows, so it lifts now.
    @Test func aDeadContentProcessLiftsTheSkeleton() throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(controller.hasLaidOutPage)
    }

    /// A dead page can't turn, so the host reloads the chapter (keeping a pending last-page
    /// landing) and the skeleton stays. If that reload's process dies too, the skeleton lifts
    /// instead of reloading again.
    @Test func aDeadContentProcessAsksTheHostToReloadOnce() throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        let (first, _, root) = try chapters()
        var reloads: [Bool] = []
        controller.onWebContentProcessTerminated = { landOnLast in
            reloads.append(landOnLast)
            controller.load(first, readAccess: root, landOnLast: landOnLast)
        }
        controller.load(first, readAccess: root, landOnLast: true)
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(reloads == [true])
        #expect(!controller.hasLaidOutPage)
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(reloads == [true])
        #expect(controller.hasLaidOutPage)
    }

    /// A chapter whose layout kills the process: every reload finishes, then dies. It is tried
    /// once, not for ever; turning the page tries again, and so does another chapter.
    @Test func aChapterThatKeepsKillingItsProcessIsNotReloadedForever() throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        let (first, second, root) = try chapters()
        var reloads = 0
        controller.onWebContentProcessTerminated = { landOnLast in
            reloads += 1
            controller.load(first, readAccess: root, landOnLast: landOnLast)
        }
        controller.load(first, readAccess: root, landOnLast: false)
        for _ in 0 ..< 5 {
            controller.webView(controller.webView, didFinish: controller.loadNavigation)
            controller.webViewWebContentProcessDidTerminate(controller.webView)
        }
        #expect(reloads == 1)
        #expect(controller.isPageDead)

        controller.nextPage()
        #expect(reloads == 2)
        #expect(!controller.isPageDead)

        // Another chapter's first death is its own.
        controller.load(second, readAccess: root, landOnLast: false)
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(reloads == 3)

        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(reloads == 4)

        // So is one long after the last in the same chapter.
        controller.processDeathReloadInterval = .zero
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(reloads == 5)
    }

    /// The replaced load reports that it finished after the next one started: the place is
    /// restored, and the skeleton lifted, by the load that is on its way.
    @Test func aReplacedLoadThatFinishesLateRestoresNothing() async throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        let (first, _, root) = try chapters()
        let tall = root.appendingPathComponent("tall.xhtml")
        try write(String(repeating: "<p>The rain kept on.</p>", count: 400), to: tall)
        controller.webView.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        controller.load(first, readAccess: root, landOnLast: false)
        let replaced = try #require(controller.loadNavigation)
        controller.load(tall, readAccess: root, landOnLast: false, restoreFraction: 0.5)
        controller.webView(controller.webView, didFinish: replaced)
        #expect(!controller.hasLaidOutPage)
        for _ in 0 ..< 200 where !controller.hasLaidOutPage {
            try await Task.sleep(for: .milliseconds(50))
        }
        let offset = (try? await controller.webView.evaluateJavaScript("window.scrollY")) as? Double
        #expect((offset ?? 0) > 1_000)
    }

    /// An arrow key held at a chapter's end asks again while the next chapter is on its way. The
    /// chapter being left must not answer for it: that turned past a chapter nobody had seen.
    @Test func aChapterEndsOnceHoweverOftenItIsAsked() async throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        controller.webView.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        controller.configure(css: "", mode: .paged, columns: 1)
        let (first, second, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        for _ in 0 ..< 200 where !controller.hasLaidOutPage {
            try await Task.sleep(for: .milliseconds(50))
        }
        var ends = 0
        controller.onReachedEnd = {
            ends += 1
            guard ends == 1 else { return }
            controller.hasLaidOutPage = false
            controller.load(second, readAccess: root, landOnLast: false)
            controller.nextPage()
        }
        for _ in 0 ..< 3 { controller.nextPage() }
        for _ in 0 ..< 200 where ends == 0 || !controller.hasLaidOutPage {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ends == 1)
        // The new chapter answers for itself.
        controller.nextPage()
        for _ in 0 ..< 100 where ends == 1 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(ends == 2)
    }

    /// A chapter whose file is missing from the EPUB has no page to turn. Next and Previous leave it.
    @Test func aChapterThatCannotLoadLetsTheReaderOn() async throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        controller.configure(css: "", mode: .paged, columns: 1)
        let (first, _, root) = try chapters()
        var turns: [String] = []
        controller.onReachedEnd = { turns.append("next") }
        controller.onReachedStart = { turns.append("previous") }
        controller.load(root.appendingPathComponent("gone.xhtml"), readAccess: root, landOnLast: false)
        controller.nextPage()
        #expect(turns.isEmpty, "It may still load")
        for _ in 0 ..< 200 where !controller.isPageMissing { try await Task.sleep(for: .milliseconds(50)) }
        #expect(controller.isPageMissing)
        controller.nextPage()
        controller.prevPage()
        #expect(turns == ["next", "previous"])

        let missing = try #require(controller.loadNavigation)
        controller.load(first, readAccess: root, landOnLast: false)
        #expect(!controller.isPageMissing)
        // The missing chapter's failure, told late, isn't about this one.
        let failed = NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)
        controller.webView(controller.webView, didFailProvisionalNavigation: missing, withError: failed)
        #expect(!controller.isPageMissing)
    }

    /// In pages, the first layout already reports a place. It must be the one restored, not the
    /// chapter's start, which would be saved over it.
    @Test func aPagedChapterNeverReportsItsStartBeforeTheRestoredPlace() async throws {
        let controller = ReaderController()
        controller.layoutTimeout = .seconds(120)
        controller.webView.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        controller.configure(css: "", mode: .paged, columns: 1)
        let (_, _, root) = try chapters()
        let long = root.appendingPathComponent("long.xhtml")
        try write(String(repeating: "<p>The rain kept on.</p>", count: 400), to: long)
        var places: [Double] = []
        controller.onProgressFraction = { places.append($0) }
        controller.load(long, readAccess: root, landOnLast: false, restoreFraction: 0.5)
        for _ in 0 ..< 200 where !controller.hasLaidOutPage || places.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(!places.isEmpty)
        #expect(places.allSatisfy { abs($0 - 0.5) < 0.1 }, "\(places)")
    }

    /// After teardown there is no load to recover; the reappearing reader's own load starts fresh.
    @Test func aDeadContentProcessAfterTeardownChangesNothing() throws {
        let controller = ReaderController()
        let (first, _, root) = try chapters()
        controller.load(first, readAccess: root, landOnLast: false)
        controller.teardown()
        var reloads = 0
        controller.onWebContentProcessTerminated = { _ in reloads += 1 }
        controller.hasLaidOutPage = false
        controller.webViewWebContentProcessDidTerminate(controller.webView)
        #expect(reloads == 0)
        #expect(!controller.hasLaidOutPage)
    }

    /// The skeleton covers a parse, and an opened book until its first chapter is laid out.
    @Test func theOpeningSkeletonCoversUntilTheFirstChapterIsLaidOut() {
        #expect(ReaderView.skeletonCovers(isLoading: true, chapterCount: 0, laidOut: false))
        #expect(ReaderView.skeletonCovers(isLoading: false, chapterCount: 3, laidOut: false))
        #expect(!ReaderView.skeletonCovers(isLoading: false, chapterCount: 3, laidOut: true))
        // A book that failed to open shows its error instead.
        #expect(!ReaderView.skeletonCovers(isLoading: false, chapterCount: 0, laidOut: false))
    }
}
#endif
