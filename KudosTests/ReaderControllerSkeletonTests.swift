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
        try "<html><body>One</body></html>".write(to: first, atomically: true, encoding: .utf8)
        try "<html><body>Two</body></html>".write(to: second, atomically: true, encoding: .utf8)
        return (first, second, root)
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
}
#endif
