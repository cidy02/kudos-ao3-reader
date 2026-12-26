import Foundation
import Testing
import WebKit
@testable import Kudos

#if os(macOS)
/// The legacy reader's skeleton lifts when a chapter fails to load, but not when a load was only
/// cancelled or interrupted by the next one.
@MainActor
struct ReaderControllerSkeletonTests {
    @Test func aCancelledLoadKeepsTheSkeletonAndARealFailureLiftsIt() {
        let controller = ReaderController()
        let cancelled = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        let interrupted = NSError(domain: "WebKitErrorDomain", code: 102)
        controller.webView(controller.webView, didFailProvisionalNavigation: nil, withError: cancelled)
        controller.webView(controller.webView, didFail: nil, withError: interrupted)
        #expect(!controller.hasLaidOutPage)

        let failed = NSError(domain: NSURLErrorDomain, code: NSURLErrorFileDoesNotExist)
        controller.webView(controller.webView, didFailProvisionalNavigation: nil, withError: failed)
        #expect(controller.hasLaidOutPage)
    }
}
#endif
