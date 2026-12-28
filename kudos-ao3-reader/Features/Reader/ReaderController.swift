import SwiftUI
import WebKit

// Backs the legacy WKWebView reader (`ReaderView`), which is macOS-only now — iOS
// uses the Readium navigator. Excluded from iOS builds.
#if os(macOS)

/// Owns the reader's web view: injects the theme/layout stylesheet, turns pages
/// in paged mode, reports page position, and signals chapter boundaries.
@Observable
final class ReaderController: NSObject {
    let webView: WKWebView

    /// 1-based page position within the current chapter (paged mode).
    var page = 1
    var pageTotal = 1
    /// The opening chapter is styled and at its restored place (or failed to load). Until then
    /// the reader keeps its skeleton over the web view.
    var hasLaidOutPage = false

    /// Called when paging forward past the last page / back before the first.
    var onReachedEnd: (() -> Void)?
    var onReachedStart: (() -> Void)?
    /// Called when the user scrolls to the bottom of the chapter (scrolled mode).
    var onReachedScrollBottom: (() -> Void)?
    /// Called when the user taps an external (http/https) link inside the EPUB —
    /// e.g. an AO3 work/author/tag reference. The host routes it to the Browse tab
    /// instead of letting it navigate away inside the reader's web view.
    var onOpenExternalURL: ((URL) -> Void)?
    /// Called with the normalized intra-chapter position (0…1) reported by the
    /// layout script — the fraction of the chapter's content above the
    /// viewport's leading edge, in both scrolled and paged modes. Already gated
    /// against stale loads; see `ReaderBridgeMessage`.
    var onProgressFraction: ((Double) -> Void)?
    /// Asks the host whether `url` is another item in the loaded spine. **Must be
    /// a pure lookup**: it runs while a WebKit navigation decision is still
    /// outstanding, so it must not start a load or mutate reader state — that's
    /// `onCrossSpineNavigation`'s job, and it runs afterwards.
    var recognizesSpineURL: ((URL) -> Bool)?
    /// Hands a recognized cross-chapter target (e.g. a note link into another
    /// chapter) to the host, which navigates via its own `currentIndex` path so
    /// the pill/TOC/progress/comments scope all follow (A7-F5). Called only after
    /// the WebKit decision has been finalized. Same-document fragment links never
    /// reach this callback; they're allowed to navigate in place.
    var onCrossSpineNavigation: ((URL) -> Void)?
    /// The page's web process died with a chapter loaded: the host reloads that chapter at its
    /// remembered place. Passes whether the dead load was still to land on its last page.
    var onWebContentProcessTerminated: ((Bool) -> Void)?

    private let proxy = ReaderScriptProxy()
    private var loadedURL: URL?
    /// Directory the chapter was opened with (`allowingReadAccessTo`). Off-origin
    /// `file://` navigations are cancelled against this root (M8).
    private var publicationRoot: URL?
    private var landOnLast = false
    /// Normalized position (0…1) to restore once the chapter's layout is ready.
    private var pendingRestoreFraction: Double?
    /// Monotonic id for the current chapter load. The layout script echoes it
    /// in every message; `ReaderBridgeMessage.parse` drops mismatches so a late
    /// callback from an old chapter's document can't overwrite current state.
    private(set) var generation = 0
    /// How long the opening skeleton waits for a load that never reports back (a stuck load, a
    /// cancel read as replaced) before it lifts anyway, like the iPhone reader's.
    @ObservationIgnored var layoutTimeout: Duration = .seconds(3)
    /// The navigation the latest `load()` started. A cancel of any other one means a newer load
    /// replaced it; a cancel of this one (its own policy check refused it) is a failure.
    @ObservationIgnored private(set) var loadNavigation: WKNavigation?
    /// Loads a newer one (or teardown) took over from. One can still report that it finished.
    @ObservationIgnored private let replacedLoads = NSHashTable<WKNavigation>.weakObjects()
    /// False from `load()` until its page is there. Until then the web view may still hold the
    /// previous chapter, whose layout would answer for this one.
    @ObservationIgnored private var hasPage = false
    /// The chapter couldn't be loaded (its file is missing from the EPUB): there is no page to
    /// turn, so a turn leaves the chapter.
    @ObservationIgnored private(set) var isPageMissing = false
    /// The latest load's safety timeout; a new load and teardown cancel it.
    @ObservationIgnored private var layoutTimeoutTask: Task<Void, Never>?
    /// The chapter whose web process died last, and when. If it dies again this soon the chapter
    /// itself is likely what kills it (some only do once laid out), so it isn't reloaded in a loop.
    @ObservationIgnored private var lastProcessDeath: (url: URL?, at: ContinuousClock.Instant)?
    @ObservationIgnored var processDeathReloadInterval: Duration = .seconds(30)
    /// The process died and the chapter was not loaded again: the page is blank until the reader
    /// turns it, which tries once more, or picks another chapter.
    @ObservationIgnored private(set) var isPageDead = false
    private var css = ""
    private var mode: ReadingMode = .scroll
    private var columns = 1
    private var margin = 28
    private var safeTop = 0
    private var safeBottom = 0

    override init() {
        let configuration = WKWebViewConfiguration()
        ReaderWebIsolation.applyIsolatedStore(to: configuration)
        // Process pools are shared by WebKit automatically on modern iOS.
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        proxy.controller = self
        configuration.userContentController.add(proxy, name: "reader")
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
    }

    /// Updates style/layout settings, re-applying immediately if a page is loaded.
    /// `safeTop`/`safeBottom` are the device's fixed safe-area insets (passed from the
    /// host) so the full-screen reader pads past the notch / home indicator.
    func configure(css: String, mode: ReadingMode, columns: Int, margin: Int = 28,
                   safeTop: Int = 0, safeBottom: Int = 0) {
        self.css = css
        self.mode = mode
        self.columns = columns
        self.margin = margin
        self.safeTop = safeTop
        self.safeBottom = safeBottom
        // A load still on its way lays out with these settings when it finishes.
        if hasPage { inject() }
    }

    /// Loads a chapter. `landOnLast` (backward paging) wins over
    /// `restoreFraction` (a remembered/persisted position); both apply after
    /// the page's layout script has run, so the layout they target exists.
    func load(_ url: URL, readAccess: URL, landOnLast: Bool, restoreFraction: Double? = nil) {
        self.landOnLast = landOnLast
        pendingRestoreFraction = landOnLast ? nil : restoreFraction
        generation += 1
        loadedURL = url
        publicationRoot = readAccess
        page = 1
        pageTotal = 1
        isPageDead = false
        isPageMissing = false
        hasPage = false
        forgetLoad()
        loadNavigation = webView.loadFileURL(url, allowingReadAccessTo: readAccess)
        scheduleLayoutTimeout()
    }

    /// Whether `url` is the chapter loaded, or on its way.
    func isShowing(_ url: URL) -> Bool {
        loadedURL == url
    }

    private func forgetLoad() {
        if let loadNavigation { replacedLoads.add(loadNavigation) }
        loadNavigation = nil
    }

    /// Lifts the skeleton after `layoutTimeout` unless a newer load or teardown has come since.
    private func scheduleLayoutTimeout() {
        layoutTimeoutTask?.cancel()
        let loadGeneration = generation, delay = layoutTimeout
        layoutTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.markLaidOut(generation: loadGeneration)
        }
    }

    /// Lifts the skeleton for the load `loadGeneration` names, only while it is still the latest.
    func markLaidOut(generation loadGeneration: Int) {
        guard loadGeneration == generation, !hasLaidOutPage else { return }
        hasLaidOutPage = true
    }

    func nextPage() {
        step(1) { if $0 == "end" { $1.onReachedEnd?() } }
    }

    func prevPage() {
        step(-1) { if $0 == "start" { $1.onReachedStart?() } }
    }

    /// Turns a page and passes on the answer. A held arrow key asks again before the next chapter
    /// is there: the chapter being left must not answer for it, or the book turns past a chapter
    /// nobody has seen, or finishes the work.
    private func step(_ direction: Int, answer: @escaping @MainActor @Sendable (String, ReaderController) -> Void) {
        guard !reloadsDeadPage() else { return }
        guard hasPage else {
            if isPageMissing { answer(direction > 0 ? "end" : "start", self) }
            return
        }
        let asked = generation
        webView.evaluateJavaScript("window.readerStep(\(direction))") { [weak self] result, _ in
            guard let self, asked == generation, let result = result as? String else { return }
            answer(result, self)
        }
    }

    /// Loads a chapter whose page died again. False when the page is fine.
    func reloadsDeadPage() -> Bool {
        guard isPageDead, let onWebContentProcessTerminated else { return false }
        onWebContentProcessTerminated(landOnLast)
        return true
    }

    fileprivate func handleMessage(_ body: Any) {
        guard let message = ReaderBridgeMessage.parse(body, currentGeneration: generation) else { return }
        switch message {
        case let .key(key):
            if key == "ArrowLeft" { prevPage() } else { nextPage() }
        case .reachedScrollBottom:
            onReachedScrollBottom?()
        case let .pagePosition(newPage, newTotal):
            page = newPage
            pageTotal = newTotal
            // The paged fraction is derived here rather than posted separately:
            // the page's leading edge sits page-1 pages into total pages.
            onProgressFraction?(Double(newPage - 1) / Double(newTotal))
        case let .progress(fraction):
            onProgressFraction?(fraction)
        }
    }

    private func inject() {
        webView.evaluateJavaScript(
            ReaderStylesheet.layoutScript(css: css, mode: mode, columns: columns, margin: margin,
                                          safeTop: safeTop, safeBottom: safeBottom,
                                          generation: generation)
        )
    }

    /// Idempotent teardown: clears every escaping callback and stops any
    /// in-flight load. The callback closures are what capture `ReaderView`'s
    /// `@State` storage (which owns this controller) — leaving them set after
    /// dismissal is what keeps the retain cycle alive across repeated
    /// open/close (A7-F3). Deliberately leaves `navigationDelegate` and the
    /// "reader" script message handler alone: `navigationDelegate` is a `weak`
    /// WKWebView property (doesn't retain, so it isn't part of the cycle), and
    /// nothing re-installs the handler on a later `.onAppear` — clearing it
    /// here would silently and permanently break the JS↔host bridge (layout
    /// injection, external-link routing) if this controller ever became
    /// visible again without being deallocated.
    func teardown() {
        onReachedEnd = nil
        onReachedStart = nil
        onReachedScrollBottom = nil
        onOpenExternalURL = nil
        onProgressFraction = nil
        recognizesSpineURL = nil
        onCrossSpineNavigation = nil
        onWebContentProcessTerminated = nil
        // A late timeout or layout answer from the stopped load must not lift the skeleton of a
        // reappearing reader whose next load has not started yet.
        generation += 1
        layoutTimeoutTask?.cancel()
        layoutTimeoutTask = nil
        // The cancel below is no failure: forgetting the load first keeps that late cancel from
        // lifting the skeleton of a reappearing reader still parsing its EPUB.
        forgetLoad()
        webView.stopLoading()
    }
}

extension ReaderController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A replaced load can still report that it finished. It must not use up the place the
        // latest one restores, nor lift the skeleton before that one is laid out.
        guard navigation.map({ !replacedLoads.contains($0) }) ?? true else { return }
        hasPage = true
        isPageMissing = false
        // Set before the first layout: that one already reports its page, and at the chapter's
        // start it would be saved over the place the restore is about to open.
        if mode == .paged, let place = landOnLast ? 1 : pendingRestoreFraction {
            webView.evaluateJavaScript("window.__fraction = \(place);")
        }
        inject()
        if landOnLast {
            landOnLast = false
            webView.evaluateJavaScript("window.readerLast && window.readerLast();")
        } else if let fraction = pendingRestoreFraction {
            // Restore after inject() has applied the layout, so the scroll
            // height / page count the fraction maps onto actually exists.
            pendingRestoreFraction = nil
            webView.evaluateJavaScript("window.readerRestore && window.readerRestore(\(fraction));")
        }
        guard !hasLaidOutPage else { return }
        // Scripts run in order, so this one answers once the layout and the restore have run.
        let loadGeneration = generation
        // Without an answer there is no page: its process died, which is handled below.
        webView.evaluateJavaScript("true") { [weak self] answer, _ in
            if answer != nil { self?.markLaidOut(generation: loadGeneration) }
        }
    }

    /// The page's process ended (often mid-load): no navigation callback will come, and Next and
    /// Previous do nothing in a dead page. The host reloads the chapter at its place; without a
    /// host, or when the same chapter's process died moments ago too, the skeleton lifts rather
    /// than stay up. After teardown there is no load to recover: the next `load()` starts fresh.
    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        guard loadNavigation != nil else { return }
        let now = ContinuousClock.now
        let diedJustNow = lastProcessDeath.map {
            $0.url == loadedURL && $0.at.duration(to: now) < processDeathReloadInterval
        } ?? false
        lastProcessDeath = (loadedURL, now)
        guard let onWebContentProcessTerminated, !diedJustNow else {
            isPageDead = true
            markLaidOut(generation: generation)
            return
        }
        onWebContentProcessTerminated(landOnLast)
    }

    /// A chapter that cannot load must not leave the skeleton up for good. A load that a newer
    /// `load()` cancelled is no failure: that next load lifts it. The latest load's own cancel
    /// (WebKit reports a refused policy as 102 too) is, since no other load will come.
    func webView(_: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        noteFailure(of: navigation, error)
    }

    func webView(_: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        noteFailure(of: navigation, error)
    }

    private func noteFailure(of navigation: WKNavigation?, _ error: Error) {
        // A replaced load can fail for a reason of its own, and late: the chapter is another by now.
        guard !isReplacedLoad(navigation, error), navigation.map({ !replacedLoads.contains($0) }) ?? true
        else { return }
        hasLaidOutPage = true
        isPageMissing = !hasPage
    }

    /// With no latest load (teardown forgot it), any cancel, even one with a nil navigation, is
    /// a stopped load and no failure.
    private func isReplacedLoad(_ navigation: WKNavigation?, _ error: Error) -> Bool {
        Self.isInterruptedLoad(error) && (loadNavigation == nil || navigation !== loadNavigation)
    }

    /// NSURLErrorCancelled, or WebKit's 102 "frame load interrupted".
    static func isInterruptedLoad(_ error: Error) -> Bool {
        let error = error as NSError
        return (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
    }

    /// Web links in EPUB content (AO3 work/author/tag pages, external sites) should
    /// open in the in-app Browse tab, not hijack the reader's web view. The reader
    /// only ever loads local `file://` chapters, so *any* attempt to navigate to a
    /// web URL is a tapped content link — cancel it and hand it off. The app's own
    /// `loadFileURL` and in-chapter anchor jumps (`file://` fragments) keep their
    /// `file` scheme and proceed in place. A `file://` link to a *different* spine
    /// file (a cross-chapter note) is handed to `onCrossSpineNavigation` so the
    /// host can update `currentIndex` before navigating (A7-F5); same-document
    /// fragments fall through to `.allow` unchanged.
    func webView(_: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        // Handler type = WebKit's (T-659): a plain closure type stops witnessing this
        // optional requirement under strict concurrency, and it would never be called.
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let origin: ReaderPublicationOrigin = {
            if let publicationRoot { return .fileRoot(publicationRoot) }
            if let loadedURL { return .fileRoot(loadedURL.deletingLastPathComponent()) }
            return .fileRoot(url.deletingLastPathComponent())
        }()
        if !ReaderWebNavigationPolicy.allowsInReaderNavigation(to: url, origin: origin) {
            decisionHandler(.cancel)
            if navigationAction.navigationType == .linkActivated,
               ReaderWebNavigationPolicy.isWebURL(url) {
                onOpenExternalURL?(url)
            }
            return
        }
        if url.scheme?.lowercased() == "file", isCrossSpineNavigation(to: url) {
            // Finalize the decision *before* handing off. The host's handler sets
            // `currentIndex`, which re-enters `loadCurrentChapter()` →
            // `webView.loadFileURL(...)`; starting a navigation while a decision is
            // still outstanding is undefined per WebKit's contract (and can log
            // "Completion handler … was not called"). Hence the split into a pure
            // `recognizesSpineURL` query and this action.
            decisionHandler(.cancel)
            if recognizesSpineURL?(url) == true {
                onCrossSpineNavigation?(url)
            }
            return
        }
        decisionHandler(.allow)
    }

    /// True when `url` (its fragment ignored, since `URL.path` never includes one)
    /// points at a different file than the currently loaded chapter.
    private func isCrossSpineNavigation(to url: URL) -> Bool {
        guard let loadedURL else { return false }
        return Self.fileKey(url) != Self.fileKey(loadedURL)
    }

    /// Symlink-normalized identity for a local chapter file, shared with
    /// `ReaderView`'s own spine lookup so both sides compare the same way. macOS
    /// hands out both `/var/…` and `/private/var/…` for the same file; comparing
    /// raw `path` strings would let that difference read as "same file" here (or
    /// as "unresolvable" there) and silently fall back to an uncorrected
    /// in-webview navigation — straight back to A7-F5, with no signal.
    static func fileKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// Weak forwarder so the web view's content controller doesn't retain the controller.
private final class ReaderScriptProxy: NSObject, WKScriptMessageHandler {
    weak var controller: ReaderController?

    func userContentController(
        _: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        controller?.handleMessage(message.body)
    }
}

#endif
