import OSLog
import SwiftData
import SwiftUI
#if os(iOS)
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
#endif

/// `ReadiumBook` — owns the Readium navigator for one work — and the WKWebView
/// message bridge it feeds.
///
/// Split out of `ReadiumReaderView.swift`, which had reached 2500 non-comment
/// lines against SwiftLint's 1400-line *error* limit and so made
/// `Scripts/verify.sh` unpassable for every branch cut from this stack.
/// Pure code movement — no behavior change.
///
/// `VisualPageMessageBridge` moved here rather than staying behind because it is
/// `private` and `ReadiumBook` is its only consumer; keeping the two together
/// preserves that narrow visibility instead of widening it.
///
/// Two members did have to widen: `clearVisualPageMetrics()` and
/// `schedulePageBarRemeasure()` were `fileprivate` and are called by
/// `ReadiumReaderView`, which now lives elsewhere. `publishPageBar` and
/// `applyVisualPageFromUserScroll` stayed `fileprivate`, since their only callers
/// are in this file — which is exactly why the message bridge came along.

#if os(iOS)

/// Owns a Readium `EPUBNavigatorViewController` for one work: opens the EPUB,
/// builds the navigator, applies preferences live, and reports position + taps.
@Observable
@MainActor
final class ReadiumBook: NSObject, EPUBNavigatorDelegate {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    #if DEBUG
    /// Test seam: awaited at the start of `open` with the book's file, after the opening state
    /// is set and before anything loads, so a hosted test can hold its own reader there and
    /// drive its book without racing WebKit. Returns true for an intercepted open, which
    /// must end without touching its fixture when the hold is released. Always nil in the app.
    static var openHoldForTests: ((ReadiumBook, URL) async -> Bool)?

    /// Replaces EPUB loading inside `open`. The outline is published only after
    /// `stopOpenIfSupersededOrCancelled` says this open is still current, so a test
    /// can suspend here without building a navigator. A nil result is an aborted
    /// open: the page this open cleared is restored unless a newer open owns the book.
    struct ScriptedOpen {
        var readingOrder: [ReadiumShared.Link] = []
        var tocLinks: [ReadiumShared.Link] = []
        var positions: [[Locator]] = []
        var pageTurnNavigator: (any VisualNavigator)?
    }

    /// Per book. A static hook is visible to every open in the process, so two
    /// suites running at once steal each other's continuation.
    @ObservationIgnored var scriptedOpenForTests: ((URL) async -> ScriptedOpen?)?
    #endif

    private(set) var phase: Phase = .loading
    /// True once the first spread has delivered a location — used to keep the
    /// page skeleton over the navigator so Readium's built-in activity spinner
    /// never shows between "opening" and readable text.
    private(set) var hasPresentedFirstPage = false
    private var hasPresentedReadablePage = false
    @ObservationIgnored private var openingFileURL: URL?

    /// Keep the glass available to fade through a font reload with the bars up.
    var mountsPhoneTopActions: Bool {
        hasPresentedFirstPage || (UIDevice.current.userInterfaceIdiom == .phone && hasPresentedReadablePage && !chromeHidden)
    }

    /// Bumped on every `open` so a stale first-page safety timeout from a prior
    /// open (font reload / re-open) cannot lift the skeleton early.
    private var firstPagePresentationGeneration = 0
    /// Bumped at the start of every `open`. An open that is no longer the latest,
    /// or that was cancelled before the new spread exists, must not keep writing
    /// and must not leave the presented page cleared.
    private var openGeneration = 0
    /// The navigator whose spreads are loading, and the `openGeneration` it was
    /// attached under. A settle is applied only while that pair is still current,
    /// so the open it replaced cannot write the book.
    private var callbackNavigator: EPUBNavigatorViewController?
    private var locatorCallbackGeneration = 0
    /// Forward edge tap or key. The view sets this to the same end-card decision
    /// as the swipe. Nil turns the page.
    var consumeForwardPageTurn: (() -> Bool)?
    /// Flat table of contents (falls back to the reading order / spine).
    private(set) var toc: [ReadiumShared.Link] = []
    /// The full spine, in reading order — kept so synthesized `ReaderSection`s
    /// (e.g. AO3's un-navigable Summary page) can still be navigated to via
    /// `go(toSpineIndex:)`, not just the entries `toc` itself lists.
    private(set) var readingOrder: [ReadiumShared.Link] = []
    /// `toc`/`readingOrder` reconciled into AO3-aware sections (Preface/Summary/
    /// Chapter/Afterword), one per spine item. See `ReaderSection`.
    private(set) var sections: [ReaderSection] = [] {
        didSet { sectionsGeneration &+= 1 }
    }
    /// Advances at every assignment of `sections` (a reopen, a revised copy): caches keyed by the
    /// section list use it, since the count alone cannot tell two copies apart.
    private(set) var sectionsGeneration = 0
    private(set) var currentLocator: Locator?

    /// Bumped on every navigator-resolved `locationDidChange` that passes the
    /// ingestion gate; 0 until the first real settle after open (the seeded
    /// persisted locator does not count).
    private(set) var settledLocationCount = 0
    /// Whether the viewport's trailing edge rests at the very end of the final
    /// reading-order resource — the only state that may auto-finish a work.
    /// See `ReadiumReaderCompletion`. Kept as a boolean (not the full viewport)
    /// so scroll-driven viewport updates don't thrash `@Observable` dependents
    /// on every settle.
    private(set) var isAtPublicationEnd = false
    private(set) var navigator: EPUBNavigatorViewController?
    /// Edge taps, keyboard turns, and whether those turns animate.
    let pageTurns = ReadiumPageTurnController()
    /// Kept so Find in Work can drive Readium's own search service; the navigator
    /// does not expose the publication it was built from.
    private(set) var publication: Publication?

    /// The reader's own selection-menu entries, alongside Readium's defaults.
    /// The selectors must match `ReaderHighlightHostController`'s, which is what
    /// actually receives them off the responder chain.
    static let selectionEditingActions: [EditingAction] = EditingAction.defaultActions + [
        EditingAction(title: "Highlight",
                      action: #selector(ReaderHighlightHostController.kudosHighlightSelection(_:))),
        EditingAction(title: "Add Note",
                      action: #selector(ReaderHighlightHostController.kudosAddNoteToSelection(_:))),
        EditingAction(title: "Fix Pronunciation",
                      action: #selector(ReaderHighlightHostController.kudosFixPronunciation(_:)))
    ]

    /// The text the reader currently has selected, if any.
    var currentSelection: Selection? {
        navigator?.currentSelection
    }

    func clearSelection() {
        navigator?.clearSelection()
    }

    /// Draws the given highlights over the page. Replaces the whole group each
    /// time, which is how Readium's decoration API is meant to be driven — it
    /// diffs internally, so re-applying an unchanged list is cheap.
    func applyHighlightDecorations(_ decorations: [Decoration]) {
        Task { @MainActor in
            await navigator?.apply(decorations: decorations, in: Self.highlightDecorationGroup)
        }
    }

    /// Draws one transient sentence-range decoration for read-aloud. It lives
    /// in its own group so speech state can never replace persisted annotations.
    func applySpeechDecoration(at locator: Locator?) {
        // No voice left to catch up with.
        if locator == nil { missedSpeechTarget = nil }
        let decorations = locator.map { locator in
            [
                Decoration(
                    id: "tts-current",
                    locator: locator,
                    style: .highlight(
                        tint: UIColor.systemYellow.withAlphaComponent(0.55),
                        isActive: true
                    )
                )
            ]
        } ?? []
        navigator?.apply(decorations: decorations, in: Self.speechDecorationGroup)
    }

    /// Registers a tap handler for highlight decorations. Call once per open
    /// book; Readium appends callbacks, so we gate on `highlightTapsInstalled`.
    /// `onActivate` receives the decoration id (the annotation's UUID string).
    func observeHighlightTaps(onActivate: @escaping (String) -> Void) {
        guard !highlightTapsInstalled, let navigator else { return }
        highlightTapsInstalled = true
        navigator.observeDecorationInteractions(inGroup: Self.highlightDecorationGroup) { event in
            onActivate(event.decoration.id)
        }
    }

    static let highlightDecorationGroup = "kudos-highlights"
    static let speechDecorationGroup = "kudos-tts"
    /// Ensures `observeHighlightTaps` only registers once per navigator lifetime.
    private var highlightTapsInstalled = false
    /// Readium's static position list grouped by reading-order item (chapter).
    /// Used for time estimates and persistence — **not** for the "Page X of Y"
    /// label (that is swipe screens only; see `visualPage` / `pageBarReady`).
    private(set) var positionsByReadingOrder: [[Locator]] = []
    /// Swipe-scale page digit (1-based). Only meaningful when `pageBarReady`.
    private(set) var visualPage: Int?
    /// Swipe-scale page count for the current resource. Only when `pageBarReady`.
    private(set) var visualPageCount: Int?
    /// Bottom bar "Page X of Y" is hidden until the first accepted swipe-scale
    /// measure. Prevents the thrash: position-list (2/13) → visual (6/103).
    private(set) var pageBarReady = false
    /// Cancels in-flight open remeasures when chapter/resource changes.
    private(set) var pageBarMeasureGeneration = 0
    /// Retained WKScriptMessageHandler for live swipe updates after ready.
    private let visualPageBridge = VisualPageMessageBridge()
    /// True while swipe-down dismiss is freezing the page. Freeze mutates scroll
    /// offsets (and can hide WebKit under a snapshot); those side-effects must
    /// not rewrite `currentLocator`, visual page metrics, or durable progress.
    private(set) var isDismissInteractionActive = false
    /// Latched on a successful drag-to-dismiss until this book is deallocated.
    /// Survives unfreeze / late WebKit settles so exit flush cannot re-record a
    /// freeze- or TTS-corrupted locator after the pre-exit snapshot.
    private(set) var isDismissExitLatched = false
    /// Locator / visual / viewport ingestion is blocked for the freeze *and*
    /// the entire successful-exit teardown window.
    var isLocatorIngestionBlocked: Bool {
        isDismissInteractionActive || isDismissExitLatched
    }
    /// Toggled by tapping the page; the view hides/shows its chrome on this.
    ///
    /// Starts **hidden**: a work opens straight into the page, the way a book does,
    /// and one tap brings the bars back. Nothing resets this per open, so it also
    /// persists for as long as the book object lives.
    var chromeHidden = true {
        didSet {
            if oldValue != chromeHidden {
                Log.epub.debug("chrome hidden=\(self.chromeHidden, privacy: .public)")
                pageBoxChromeTransitionUntil = Date().addingTimeInterval(0.6)
            }
        }
    }
    @ObservationIgnored private var pageBoxChromeTransitionUntil: Date = .distantPast

    /// Called when the reader commits a turn by input (`ReaderChromeAutoHide`).
    @ObservationIgnored var onUserPageTurn: (() -> Void)?
    /// Programmatic jumps and the input paths that report a user turn.
    @ObservationIgnored private var turnAutoHide = TurnAutoHideState()
    /// Pending Read Aloud jump state so a close flush never lags behind heard speech.
    @ObservationIgnored var speechNavigation = ReadiumSpeechNavigationState()
    /// The last speech seek Readium turned away. See `goForSpeech`.
    @ObservationIgnored private var missedSpeechTarget: Locator?
    #if DEBUG
    /// Test seam replacing `navigator?.go(to:options:)` without a UIKit WebView.
    @ObservationIgnored var testGoToLocator: ((Locator) async -> Bool)?
    #endif

    /// The body's rendered line height in points — font size × the line-height
    /// multiplier, mirrored from the view's `ReaderTextStyle` whenever
    /// preferences are submitted. `navigatorContentInset` uses it to end the
    /// paged page box on a whole line; it must track the *effective* style
    /// (`.resolved`), since the Customize toggle can override the multiplier.
    var renderedLineHeightPoints: Double =
        ReaderTextStyle.defaultFontSizePt * ReaderTextStyle.defaultLineHeight

    /// Effective page margin (pt) from Customize / defaults — same value fed to
    /// Readium `pageMargins` (horizontal CSS gutters only; vertical page box
    /// uses frozen window safe area + line-height snap, not this field).
    var renderedPageMarginPoints: Double = ReaderTextStyle.defaultMargin

    /// The full hosting view, before side-safe padding. Never seeded from a screen
    /// or another scene's key window. Zero until the host is attached and laid out.
    private(set) var pageBoxGeometry = ReaderPageBoxGeometry()
    var pageBoxChromeSafeTop: CGFloat { pageBoxGeometry.safeInsets.top }
    /// Readium's scrolling inset can scroll offscreen. Reserve the cutout outside its viewport.
    var pageBoxCutoutTop: CGFloat { pageBoxGeometry.phoneCutoutTop }
    /// The attached peel host must sample the window before immersive chrome collapses its insets.
    var waitsForPhoneWindowInsets: Bool {
        UIDevice.current.userInterfaceIdiom == .phone && pageBoxGeometry.size == .zero
    }

    func hidesStatusBar(isFailed: Bool, chromeVisible: Bool, chromeLayout: ReaderChromeLayout) -> Bool {
        !isFailed && !chromeVisible && !waitsForPhoneWindowInsets
            && (chromeLayout == .standard || hasPresentedFirstPage)
    }

    /// The host's bar edge, status block and fold, for the Duo chrome (T-562a).
    private(set) var hostRegions = ReaderHostRegions()
    @ObservationIgnored private var statusBottomBySize: [String: CGFloat] = [:]
    /// Live active occlusion frames from SwiftUI's full-host `GeometryProxy`, which
    /// updates after UIKit's `viewSafeAreaInsetsDidChange` when the status block activates.
    @ObservationIgnored private var latestLiveOcclusions: (size: CGSize, frames: [CGRect]) = (.zero, [])
    /// Coalesces a transient Duo → `.standard` frame (Cover → Open unfold) so an open
    /// settings panel is not destroyed during the ~35 ms gap before traits arrive.
    @ObservationIgnored private(set) var pendingStandardLayoutTask: Task<Void, Never>?
    @ObservationIgnored private var pendingStandardGeometry: PendingStandardGeometry?
    var pageBoxChromeSafeBottom: CGFloat { pageBoxGeometry.safeInsets.bottom }

    /// Hold the tab's margin even before arrival. Changing page height in response
    /// to the last page would move the very line that triggered the tab.
    private(set) var endTabHeight: CGFloat = 44
    nonisolated static let minimumSeekHeight: CGFloat = 54
    private(set) var speechSeekHeight = ReadiumBook.minimumSeekHeight

    func setEndTabHeight(_ height: CGFloat) {
        guard height != endTabHeight else { return }
        endTabHeight = height
        if navigator != nil { relayoutPageBox() }
    }

    func setSpeechSeekHeight(_ height: CGFloat) {
        let measured = ceil(height)
        // Relayout replaces a wrapped page/time line with a short measuring label.
        // Shrinking to that label would immediately trigger another relayout.
        guard measured > speechSeekHeight else { return }
        speechSeekHeight = measured
        if showsSpeechBar { relayoutPageBox() }
    }

    var pageFooterHeight: CGFloat {
        endTabHeight + max(pageBoxChromeSafeBottom, heldSpeechBarHeight ?? speechBarHeight)
    }

    /// Read Aloud's bar is up: the page ends above it.
    private(set) var showsSpeechBar = false
    @ObservationIgnored private var speechBarTask: Task<Void, Never>?
    @ObservationIgnored private var turnAtLastSpeechSeek: Int?
    /// The bar's height in the layout on screen, while that layout is still being read.
    @ObservationIgnored private var heldSpeechBarHeight: CGFloat?
    /// A row of 44 pt buttons and a little air.
    nonisolated static let speechBarRowHeight: CGFloat = 48
    var speechBarHeight: CGFloat {
        showsSpeechBar ? Self.speechBarHeight(safeBottom: pageBoxChromeSafeBottom, seek: speechSeekHeight) : 0
    }

    @ObservationIgnored private(set) var pageBoxRemeasureTask: Task<Void, Never>?

    /// Called by the peel host for layout and safe-area changes, including a
    /// width-only resize. Readium's reflow anchor owns the position. The inset
    /// refresh runs in this turn so it shares that reflow, instead of resizing
    /// the page again 220 ms later (T-451). The page bar still waits until quiet.
    func updatePageBoxGeometry(
        size: CGSize, safeInsets: UIEdgeInsets, regions: ReaderHostRegions = ReaderHostRegions()
    ) {
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return }
        let geometryLog = "size=\(Int(size.width))x\(Int(size.height)) safe=\(Int(safeInsets.top)),"
            + "\(Int(safeInsets.left)),\(Int(safeInsets.bottom)),\(Int(safeInsets.right)) "
            + "bar=\(regions.verticalBar) status=\(Int(regions.barStatusBottom)) "
            + "fold=\(regions.fold.map { "\($0)" } ?? "-") chromeHidden=\(chromeHidden)"
        Log.epub.debug("page-box \(geometryLog, privacy: .public)")
        let sameSize = abs(size.width - pageBoxGeometry.size.width) <= 1
            && abs(size.height - pageBoxGeometry.size.height) <= 1
        let mergedRegions = mergedHostRegions(regions, size: size, sameSize: sameSize)
        if ReaderChromeLayout.resolve(hostRegions) != .standard,
           ReaderChromeLayout.resolve(mergedRegions) == .standard {
            scheduleDeferredStandardLayout(size: size, safeInsets: safeInsets, regions: regions)
            return
        }
        pendingStandardLayoutTask?.cancel()
        pendingStandardLayoutTask = nil
        pendingStandardGeometry = nil
        applyPageBoxGeometry(size: size, safeInsets: safeInsets, mergedRegions: mergedRegions)
    }

    func cancelPageBoxRemeasure() {
        pageBoxRemeasureTask?.cancel()
        pageBoxRemeasureTask = nil
        speechBarTask?.cancel()
        speechBarTask = nil
        pendingStandardLayoutTask?.cancel()
        pendingStandardLayoutTask = nil
        pendingStandardGeometry = nil
    }

    /// Fires on every position change. The view records this for the progress
    /// pill and feeds a debounced persistence path — it must not force a
    /// SwiftData save on every call (scrolled-mode hang). Completion is
    /// signaled separately by `onReachedPublicationEnd`.
    var onLocatorChange: ((Locator) -> Void)?
    /// Fires for every settled locator, including transient scrub settles that
    /// `onLocatorChange` deliberately excludes from persistence.
    var onLocatorSettled: ((Locator) -> Void)?
    /// Fires once each time the viewport newly reaches the publication's true
    /// end (`ReadiumReaderCompletion.isAtEnd`) — used to auto-finish completed
    /// works. Never fired for intermediate progressions such as 0.99/0.999.
    var onReachedPublicationEnd: (() -> Void)?
    /// Hands web links in EPUB content to the app's in-app Browse tab.
    var onOpenExternalURL: ((URL) -> Void)?
    var endCard = ReaderEndState()
    /// Copy of the view's `allowsEndCard`. `onChange` writes it, including the
    /// first value. The forward-key closure reads it at the press: the view that
    /// closure kept does not see a later `remote`, and that change does not reload.
    @ObservationIgnored var endCardAllowed = true

    /// Fraction through the whole publication (0...1), when known.
    var totalProgression: Double? {
        currentLocator?.locations.totalProgression
    }

    /// A compact reading position for the progress pill: overall percent, chapter
    /// place, and **swipe-scale** page within the chapter (never ~1KB positions
    /// as "Page X of Y" — that was the "2 of 13 vs 6 of 103" bug).
    struct ReadingPosition: Equatable {
        let percent: Int
        let chapter: Int
        let chapterCount: Int
        let page: Int
        let pageCount: Int
        /// False until the first accepted swipe-scale measure — UI hides "Page X of Y".
        let pageBarReady: Bool
    }

    /// 1-based spine chapter index for `locator`, matching `readingPosition.chapter`.
    func spineChapter(for locator: Locator) -> Int? {
        if let globalPos = locator.locations.position,
           !positionsByReadingOrder.isEmpty,
           let idx = positionsByReadingOrder.firstIndex(where: { chapter in
               guard let first = chapter.first?.locations.position,
                     let last = chapter.last?.locations.position else { return false }
               return globalPos >= first && globalPos <= last
           }) {
            return idx + 1
        }
        let key = ReaderSectionBuilder.hrefKey(locator.href.string)
        if let idx = readingOrder.firstIndex(where: {
            ReaderSectionBuilder.hrefKey($0.href) == key
        }) {
            return idx + 1
        }
        return nil
    }

    /// 1-based spine chapter a Read Aloud ⏭ / ⏮ should go to (mini player and Lock
    /// Screen alike), under `ReaderSpeechSkip.origin`'s one rule for both directions.
    /// `speechLocator` is `ReaderSpeechController.resumeLocator`; `followsSpeech` is
    /// `ReaderSpeechController.skipFollowsSpeechPosition`.
    func speechSkipTarget(forward: Bool, speechLocator: Locator?, followsSpeech: Bool) -> Int? {
        let position = readingPosition
        guard let origin = ReaderSpeechSkip.origin(
            followsSpeech: followsSpeech,
            speechChapter: speechLocator.flatMap { spineChapter(for: $0) },
            visibleChapter: position?.chapter,
            visiblePage: position?.page ?? 1
        ) else { return nil }
        let chapterCount = max(
            1,
            positionsByReadingOrder.isEmpty ? readingOrder.count : positionsByReadingOrder.count
        )
        return ReaderSpeechSkip.targetChapter(forward: forward, from: origin, chapterCount: chapterCount)
    }

    var readingPosition: ReadingPosition? {
        guard let locator = currentLocator else { return nil }
        let percent = Int(((locator.locations.totalProgression ?? 0) * 100).rounded())
        let chapterIndex = (spineChapter(for: locator) ?? 1) - 1
        let chapterCount = max(
            1,
            positionsByReadingOrder.isEmpty ? readingOrder.count : positionsByReadingOrder.count
        )

        // Single source for the page line: swipe metrics only, atomic with ready.
        // Prefer live visual digit (1:1 with swipe) once we have it; progression
        // only when visual is missing (first layout publish). Forcing progression
        // over live JS on every locator settle caused next/back digit snap.
        if pageBarReady,
           let vCount = visualPageCount, vCount > 0 {
            let page: Int = {
                if let vPage = visualPage {
                    return min(vCount, max(1, vPage))
                }
                if let prog = locator.locations.progression, prog.isFinite, vCount > 1 {
                    return ReaderPageMetrics.page(progression: prog, pageCount: vCount)
                }
                return 1
            }()
            return ReadingPosition(
                percent: percent,
                chapter: chapterIndex + 1,
                chapterCount: chapterCount,
                page: page,
                pageCount: vCount,
                pageBarReady: true
            )
        }

        // Chapter / percent only — no fake position-list "Page 2 of 13".
        return ReadingPosition(
            percent: percent,
            chapter: chapterIndex + 1,
            chapterCount: chapterCount,
            page: 1,
            pageCount: 1,
            pageBarReady: false
        )
    }

    /// Clears swipe-scale bar metrics (open / chapter change). Bumps generation
    /// so in-flight remeasures cannot publish for a previous resource.
    func clearVisualPageMetrics() {
        pageBarMeasureGeneration += 1
        pageDigitRefreshGeneration += 1
        visualPage = nil
        visualPageCount = nil
        pageBarReady = false
        pendingLayoutPageCount = nil
        pendingLayoutAgrees = 0
        pendingVerticalShrinkCount = nil
        pendingVerticalShrinkAgrees = 0
        // Covers the front-loaded remeasure ticks plus headroom so neighbor
        // touch-armed posts can't fight the opening measure. Kept in step with
        // `schedulePageBarRemeasure`'s schedule — an over-long mute also
        // swallows live scroll updates for that whole window, which is half of
        // why the bar felt slow to come alive after a chapter turn.
        userScrollMuteUntil = Date().addingTimeInterval(1.0)
    }

    /// Suppresses touch-scroll bar updates after chapter/open clear.
    private var userScrollMuteUntil: Date = .distantPast
    /// True while the reader drags the position slider. Live seek fires a
    /// `go(to:)` per page crossed, and each one lands a locator change — the
    /// 220 ms settle-digit refresh those would each schedule is pure waste
    /// mid-drag (the card reads the slider directly while scrubbing) and its
    /// late arrival is what made the digit flicker on release.
    var isScrubbing = false
    /// Debounces same-resource digit refresh Tasks (latest quiet window wins).
    private var pageDigitRefreshGeneration = 0
    /// Layout measures must agree twice before first publish (kills next/back snap).
    private var pendingLayoutPageCount: Int?
    private var pendingLayoutAgrees = 0
    /// Vertical pageCount shrink must agree twice before it's allowed (C3).
    private var pendingVerticalShrinkCount: Int?
    private var pendingVerticalShrinkAgrees = 0

    /// Publishes swipe-scale metrics **atomically**.
    fileprivate func publishPageBar(page: Int, pageCount: Int, allowShrink: Bool = false) {
        let pageCount = max(1, pageCount)
        let page = min(pageCount, max(1, page))
        if pageBarReady, let existing = visualPageCount, pageCount < existing, !allowShrink {
            return
        }
        guard visualPage != page || visualPageCount != pageCount || !pageBarReady else { return }
        visualPage = page
        visualPageCount = pageCount
        pageBarReady = true
        pendingLayoutPageCount = nil
        pendingLayoutAgrees = 0
    }

    /// Live swipe update from the JS bridge (touch-armed scroll only).
    /// Layout dual-agree owns the **first** publish; JS never first-publishes
    /// (neighbor/partial counts were a wrong-then-right snap on next/back).
    fileprivate func applyVisualPageFromUserScroll(page: Int, pageCount: Int) {
        guard !isLocatorIngestionBlocked else { return }
        guard Date() >= userScrollMuteUntil else { return }
        if !hasJumpInFlight {
            speechNavigation.noteUserNavigation()
        }
        // First paint is layout-only. Until ready, ignore all scroll posts.
        guard pageBarReady, let known = visualPageCount, known > 0 else { return }
        let pageCount = max(1, pageCount)
        // Accept digit updates whose pageCount is within jitter tolerance of the
        // trusted layout count (continuous-scroll height noise — see the C4
        // comment in `acceptLayoutPageCount`) — a genuinely different count
        // (neighbor preload) still must not rewrite the bar. Publish under the
        // *trusted* `known` count, not the live-sampled one, so the "of N"
        // denominator stays stable while the user is mid-scroll instead of
        // flickering with the same noise.
        guard abs(pageCount - known) <= 1 else { return }
        let page = min(known, max(1, page))
        // Live swipe/scroll: trust settled JS digit 1:1 (do not snap to progression).
        publishPageBar(page: page, pageCount: known, allowShrink: false)
    }

    /// Approximate content size for rejecting early "1 page" pre-layout flashes.
    private var chapterPositionCountHint: Int {
        currentChapterPositions?.count ?? 0
    }

    /// Marks the swipe-down dismiss interaction. While active, locator + visual
    /// page updates from freeze side-effects are ignored so resume stays put.
    /// Clearing is a no-op once a successful exit is latched.
    func setDismissInteractionActive(_ active: Bool) {
        if !active && isDismissExitLatched { return }
        isDismissInteractionActive = active
    }

    /// Successful drag-dismiss: permanently block locator/visual/completion
    /// ingestion until this `ReadiumBook` is torn down with the view.
    func latchDismissExit() {
        isDismissExitLatched = true
        isDismissInteractionActive = true
    }

    /// Seeks within the current resource by progression (0…1). Used when the
    /// bottom slider is driven by visual page counts rather than position list.
    func goToProgressionInCurrentResource(_ progression: Double) {
        guard let locator = currentLocator else { return }
        let prog = min(1, max(0, progression))
        let target = locator.copy(locations: {
            $0.progression = prog
            // Clear discrete position so Readium honours progression.
            $0.position = nil
        })
        go(to: target)
    }

    /// Latest-wins seek for the live scrub. `go(to:)` spawns an unstructured
    /// `Task` per call, so firing one per page crossed let a fast drag pile up
    /// a queue of navigations that kept resolving *after* the finger moved on —
    /// the reader visibly lagged the thumb, and a late one could even land last
    /// and leave the wrong page showing. This keeps at most one navigation in
    /// flight and always redirects it to the newest thumb position, so cost
    /// stays flat no matter how fast the drag is.
    func scrubToProgressionInCurrentResource(_ progression: Double) {
        speechNavigation.noteUserNavigation()
        pendingScrubProgression = min(1, max(0, progression))
        guard !isScrubSeekInFlight else { return }
        isScrubSeekInFlight = true
        turnAutoHide.jumpsInFlight += 1
        invalidatePendingTurnAttribution()
        Task { @MainActor [weak self] in
            defer {
                self?.isScrubSeekInFlight = false
                self?.endJump()
            }
            while let self, let next = self.pendingScrubProgression {
                self.pendingScrubProgression = nil
                guard let locator = self.currentLocator else { return }
                let target = locator.copy(locations: {
                    $0.progression = next
                    $0.position = nil
                })
                await self.navigator?.go(to: target, options: NavigatorGoOptions(animated: false))
            }
        }
    }

    private var isScrubSeekInFlight = false
    private var pendingScrubProgression: Double?

    /// The current chapter's Readium positions, in reading order — the slider's
    /// seek targets (`positionsByReadingOrder[chapterIndex]`).
    var currentChapterPositions: [Locator]? {
        guard let locator = currentLocator else { return nil }
        let chapterIndex: Int = {
            if let globalPos = locator.locations.position,
               !positionsByReadingOrder.isEmpty,
               let idx = positionsByReadingOrder.firstIndex(where: { chapter in
                   guard let first = chapter.first?.locations.position,
                         let last = chapter.last?.locations.position else { return false }
                   return globalPos >= first && globalPos <= last
               }) {
                return idx
            }
            let key = ReaderSectionBuilder.hrefKey(locator.href.string)
            return readingOrder.firstIndex(where: {
                ReaderSectionBuilder.hrefKey($0.href) == key
            }) ?? 0
        }()
        guard positionsByReadingOrder.indices.contains(chapterIndex) else { return nil }
        return positionsByReadingOrder[chapterIndex]
    }

    /// Remaining content for time estimates. When visual pages are live, chapter
    /// remaining is scaled from visual pages onto the chapter's position count
    /// so "min left" still reflects content, not an inflated visual page total.
    var remainingPositions: (chapter: Int, work: Int)? {
        guard let pos = readingPosition else { return nil }
        let totalPositions = positionsByReadingOrder.reduce(0) { $0 + $1.count }
        let workRemaining = ReaderPageMetrics.workRemainingPositions(
            globalPosition: currentLocator?.locations.position,
            totalPositions: totalPositions
        )
        let chapterRemaining: Int = {
            if pageBarReady, visualPage != nil, visualPageCount != nil,
               let chapterPositions = currentChapterPositions, !chapterPositions.isEmpty {
                return ReaderPageMetrics.chapterRemainingPositions(
                    page: pos.page,
                    pageCount: pos.pageCount,
                    chapterPositionCount: chapterPositions.count
                )
            }
            // Before page bar is ready, estimate from position list if available.
            if let chapterPositions = currentChapterPositions, !chapterPositions.isEmpty,
               let globalPos = currentLocator?.locations.position,
               let first = chapterPositions.first?.locations.position {
                let page = min(chapterPositions.count, max(1, globalPos - first + 1))
                return max(0, chapterPositions.count - page)
            }
            return 0
        }()
        return (chapter: chapterRemaining, work: workRemaining)
    }

    /// Page already on screen for this file. Nil before the first spread, and nil when
    /// `fileURL` is a different EPUB, so a navigator recreate (card setting, fonts,
    /// privacy gate) cannot resume another work at this locator.
    func locatorForSameFileReload(of fileURL: URL) -> Locator? {
        guard hasPresentedFirstPage, openingFileURL == fileURL else { return nil }
        return locatorForProgressFlush
    }

    /// Opens the work's EPUB and builds the navigator at `initialLocator` with the
    /// given configuration (preferences + custom-font declarations). The file
    /// already lives in the app sandbox, so (unlike the POC) it's opened in place.
    /// `fallbackSpineIndex` migrates legacy progress: when there's no saved Readium
    /// `Locator`, resume at the start of that reading-order item (the work's last
    /// chapter from the old WKWebView reader). Intra-chapter offset isn't recovered.
    func open(fileURL: URL, initialLocator: Locator?, fallbackSpineIndex: Int? = nil,
              config: EPUBNavigatorViewController.Configuration,
              hideTrailingEndNotes: Bool = false) async {
        if Task.isCancelled { return }
        openGeneration &+= 1
        let snapshot = OpenSnapshot(
            generation: openGeneration,
            openingFileURL: openingFileURL,
            hasPresentedFirstPage: hasPresentedFirstPage,
            hasPresentedReadablePage: hasPresentedReadablePage,
            phase: phase,
            currentLocator: currentLocator,
            navigator: navigator,
            publication: publication,
            endCard: endCard
        )
        if openingFileURL != fileURL {
            openingFileURL = fileURL
            hasPresentedReadablePage = false
        }
        cancelPageBoxRemeasure()
        ReaderWebIsolation.installReadiumStoreIsolation()
        ReaderWebIsolation.onReadiumOpenExternalURL = { [weak self] url in
            _ = self?.routeWebURLToBrowse(url)
        }
        phase = .loading
        settledLocationCount = 0
        resetTurnAutoHideForOpen()
        navigator = nil
        lastSubmittedPreferences = nil
        endCard = ReaderEndState()
        hasPresentedFirstPage = false
        firstPagePresentationGeneration += 1
        let presentationGeneration = firstPagePresentationGeneration
        // Drop previous work's locator/metrics so the position card never shows
        // another book's last page while this EPUB is still opening.
        currentLocator = nil
        clearVisualPageMetrics()
        isDismissInteractionActive = false
        isDismissExitLatched = false
        #if DEBUG
        // The hold returns with the cleared state still in place. A cancelled
        // open restores only after the hold releases it back to this function.
        if let hold = Self.openHoldForTests, await hold(self, fileURL) { return }
        #endif
        if stopOpenIfSupersededOrCancelled(snapshot) { return }
        do {
            let opened: OpenedOutline?
            #if DEBUG
            if let scripted = scriptedOpenForTests {
                if let loaded = await scripted(fileURL) {
                    opened = OpenedOutline(
                        publication: nil,
                        navigator: nil,
                        initial: initialLocator,
                        readingOrder: loaded.readingOrder,
                        tocLinks: loaded.tocLinks,
                        positions: loaded.positions,
                        preferences: config.preferences,
                        pageTurnNavigator: loaded.pageTurnNavigator
                    )
                } else {
                    opened = nil
                }
            } else {
                opened = try await loadOpenedOutline(
                    OpenRequest(
                        fileURL: fileURL, initialLocator: initialLocator,
                        fallbackSpineIndex: fallbackSpineIndex, config: config,
                        hideTrailingEndNotes: hideTrailingEndNotes
                    ),
                    snapshot: snapshot
                )
            }
            #else
            opened = try await loadOpenedOutline(
                OpenRequest(
                    fileURL: fileURL, initialLocator: initialLocator,
                    fallbackSpineIndex: fallbackSpineIndex, config: config,
                    hideTrailingEndNotes: hideTrailingEndNotes
                ),
                snapshot: snapshot
            )
            #endif
            // The fetch is local until here. Publishing before this check let a
            // superseded open replace the newer outline, and a cancelled open
            // leave page turns bound to a navigator this book no longer owns.
            // Nil is an abort. The loader already stopped; a scripted nil has not.
            // Restoring here puts the cleared page back when this open is still
            // current, and the generation check leaves a newer open alone.
            guard let opened else {
                _ = stopOpenIfSupersededOrCancelled(snapshot, forceCancel: true)
                return
            }
            if stopOpenIfSupersededOrCancelled(snapshot) {
                // The spreads may already be loading. Drop the delegate so a
                // late settle cannot write the book this open no longer owns.
                detachUnusedNavigator(opened.navigator)
                return
            }
            publishOpenedOutline(opened, presentationGeneration: presentationGeneration)
        } catch {
            // A cancelled recreate is not a broken book. Setting the page presented
            // here, with no locator, is what lets the next toggle treat the deep
            // link as a first open.
            if stopOpenIfSupersededOrCancelled(snapshot, forceCancel: error is CancellationError) {
                return
            }
            // Nothing to wait for — drop the skeleton so the failure UI can show.
            hasPresentedFirstPage = true
            phase = .failed(error.localizedDescription)
            Log.epub.error("Couldn't open EPUB (Readium): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Arguments for one `open`. Bundled so the loader stays under the parameter limit.
    private struct OpenRequest {
        var fileURL: URL
        var initialLocator: Locator?
        var fallbackSpineIndex: Int?
        var config: EPUBNavigatorViewController.Configuration
        var hideTrailingEndNotes: Bool
    }

    /// Loaded, not yet published. `open` drops it when this open was superseded or cancelled.
    private struct OpenedOutline {
        var publication: Publication?
        var navigator: EPUBNavigatorViewController?
        var initial: Locator?
        var readingOrder: [ReadiumShared.Link]
        var tocLinks: [ReadiumShared.Link]
        var positions: [[Locator]]
        var preferences: EPUBPreferences
        var pageTurnNavigator: (any VisualNavigator)?
    }

    /// Fetches the publication, navigator and position list without writing them
    /// onto the book. The view starts loading before the position fetch so a jump
    /// in the moment `open` returns is not racing a navigator that has not built
    /// its spreads yet. The delegate is set first, or that load misses
    /// `setupUserScripts` and the first location. Book fields stay unpublished
    /// until `open` has checked this open is still current.
    private func loadOpenedOutline(
        _ request: OpenRequest, snapshot: OpenSnapshot
    ) async throws -> OpenedOutline? {
        let publication = try await ReadiumPublicationLoader.openEPUB(
            at: request.fileURL, hideTrailingEndNotes: request.hideTrailingEndNotes
        )
        if stopOpenIfSupersededOrCancelled(snapshot) { return nil }
        // A saved locator is already in this chapter's coordinates. Do not scale it:
        // the native card is not part of the resource, and positions written while the
        // old in-book card was showing were normalised before they were stored.
        var initial = request.initialLocator
        if initial == nil, let index = request.fallbackSpineIndex,
           publication.readingOrder.indices.contains(index) {
            initial = await publication.locate(publication.readingOrder[index])
            if stopOpenIfSupersededOrCancelled(snapshot) { return nil }
        }
        let navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: initial,
            config: request.config
        )
        // The spoken-word mark is on the page being read for a moment: it must not
        // empty the page-turn cache on every utterance (BUG-14).
        navigator.transientDecorationGroups = [Self.speechDecorationGroup]
        // Overlaps Readium's own position load and the first spread with the
        // fetches below. Starting the view only at publish left a jump made as
        // soon as `open` returned racing that first spread, so the opening
        // place was the one that settled.
        callbackNavigator = navigator
        locatorCallbackGeneration = snapshot.generation
        navigator.delegate = self
        _ = navigator.view
        let tocLinks = await (try? publication.tableOfContents().get()) ?? []
        if stopOpenIfSupersededOrCancelled(snapshot) {
            detachUnusedNavigator(navigator)
            return nil
        }
        let positions = await (try? publication.positionsByReadingOrder().get()) ?? []
        return OpenedOutline(
            publication: publication,
            navigator: navigator,
            initial: initial,
            readingOrder: publication.readingOrder,
            tocLinks: tocLinks,
            positions: positions,
            preferences: request.config.preferences,
            pageTurnNavigator: nil
        )
    }

    /// Commits a loaded outline. The view is already loading; `sections` is set
    /// here, before the viewport is applied, so a chapter end reached during
    /// the fetch is not resolved against an empty outline. Nothing in this
    /// function runs for a superseded or cancelled open.
    private func publishOpenedOutline(_ opened: OpenedOutline, presentationGeneration: Int) {
        if let publication = opened.publication {
            self.publication = publication
        }
        // Seed with the navigator's opening preferences so closing an unchanged
        // panel does not look like a preference change and arm the 1.2 s turn echo.
        self.lastSubmittedPreferences = opened.preferences
        readingOrder = opened.readingOrder
        toc = opened.tocLinks.isEmpty ? readingOrder : opened.tocLinks
        sections = Self.buildSections(toc: toc, readingOrder: readingOrder)
        positionsByReadingOrder = opened.positions
        highlightTapsInstalled = false
        if let navigator = opened.navigator {
            // Already set before the view loaded. Kept here so a publish that
            // follows a path which did not attach it still receives locations.
            navigator.delegate = self
            self.navigator = navigator
            // After the navigator exists. The legacy tap callback is already
            // installed (and must stay a no-op — see `didTapAt`). This registers
            // the edge/key adapter, then the centre-tap chrome toggle.
            bindPageTurns(to: navigator)
            // Belt-and-braces. Spreads are wrapped when they assign
            // `navigationDelegate` (ReaderWebIsolation setter hook);
            // this only refreshes the Browse callback on views already
            // in the tree. A preloaded spread is guarded before load.
            if let view = navigator.view {
                ReaderWebIsolation.installNavigationGuards(
                    in: view,
                    origin: .readiumScheme,
                    onOpenExternalURL: ReaderWebIsolation.onReadiumOpenExternalURL
                )
            }
        } else if let turns = opened.pageTurnNavigator {
            bindPageTurns(to: turns)
        }
        visualPageBridge.book = self
        clearVisualPageMetrics()
        // Seed locator for chapter/percent; page line waits for swipe-scale measure.
        // Do **not** set `hasPresentedFirstPage` here — seeding is not a rendered
        // spread. Readium still shows its centered activity indicator until the
        // first WebView spread loads; the view keeps the skeleton over the
        // navigator until `locationDidChange` (or the safety timeout below).
        if let initial = opened.initial {
            currentLocator = initial
        }
        phase = .ready
        // Single owner of open pageCount: delayed WKWebView measures.
        schedulePageBarRemeasure()
        scheduleFirstPagePresentationTimeout(generation: presentationGeneration)
        #if DEBUG
        if pendingDebugGoToEnd {
            goToPublicationEndForDebug()
        }
        #endif
        Log.epub.info("Opened EPUB (Readium): \(self.toc.count) TOC entries")
        if let navigator = opened.navigator {
            applyOpenedViewport(navigator.viewport)
        }
    }

    /// Stops a navigator this open did not publish from delivering settles.
    /// A newer open may already have attached its own navigator; that one stays.
    private func detachUnusedNavigator(_ navigator: EPUBNavigatorViewController?) {
        navigator?.delegate = nil
        if navigator === callbackNavigator {
            callbackNavigator = nil
        }
    }

    /// True when `nav` is the navigator attached for the open that still owns the book.
    private func acceptsCallback(from nav: AnyObject) -> Bool {
        guard let callbackNavigator, nav === callbackNavigator else { return false }
        return locatorCallbackGeneration == openGeneration
    }

    /// Page that was on screen when `open` started. Restored if that open is
    /// cancelled before a newer one owns the book.
    private struct OpenSnapshot {
        var generation: Int
        var openingFileURL: URL?
        var hasPresentedFirstPage: Bool
        var hasPresentedReadablePage: Bool
        var phase: Phase
        var currentLocator: Locator?
        var navigator: EPUBNavigatorViewController?
        var publication: Publication?
        var endCard: ReaderEndState
    }

    /// True when this open must stop. A newer open owns the book and is left
    /// untouched. A cancelled open that is still the latest one puts the page
    /// it cleared back, so the reader is not left half-reset.
    private func stopOpenIfSupersededOrCancelled(
        _ snapshot: OpenSnapshot, forceCancel: Bool = false
    ) -> Bool {
        guard snapshot.generation == openGeneration else { return true }
        guard Task.isCancelled || forceCancel else { return false }
        openingFileURL = snapshot.openingFileURL
        hasPresentedFirstPage = snapshot.hasPresentedFirstPage
        hasPresentedReadablePage = snapshot.hasPresentedReadablePage
        phase = snapshot.phase
        currentLocator = snapshot.currentLocator
        navigator = snapshot.navigator
        publication = snapshot.publication
        endCard = snapshot.endCard
        return true
    }

    /// If Readium never delivers `locationDidChange` (corrupt resource, stuck
    /// load), still lift the skeleton so the user isn't trapped on a wireframe.
    private func scheduleFirstPagePresentationTimeout(generation: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self else { return }
            guard self.firstPagePresentationGeneration == generation else { return }
            self.markFirstPagePresentedIfNeeded()
        }
    }

    private func markFirstPagePresentedIfNeeded() {
        guard !hasPresentedFirstPage else { return }
        hasPresentedFirstPage = true
        hasPresentedReadablePage = true
    }

    @discardableResult
    func submit(_ preferences: EPUBPreferences) -> Bool {
        // Only a real change relays the page out. The view re-submits unchanged
        // preferences whenever a panel closes; returning early avoids both the
        // 1.2 s turn echo and discarding Readium's prepared curl frames.
        guard preferences != lastSubmittedPreferences else { return false }
        invalidatePendingTurnAttribution()
        lastSubmittedPreferences = preferences
        navigator?.submitPreferences(preferences)
        return true
    }

    @ObservationIgnored private var lastSubmittedPreferences: EPUBPreferences?

    /// Re-reads the page-turn style, layout and Reduce Motion into the adapter's
    /// animated flag. The preference itself goes out with the other EPUB
    /// preferences; this only updates whether the next edge tap animates.
    func refreshPageTurnAnimation() {
        pageTurns.refresh()
    }

    func goForward() {
        let token = beginExplicitUserTurn()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let moved = await self.navigator?.goForward(options: self.pageTurns.goOptions) ?? false
            self.endExplicitUserTurn(token, moved: moved)
        }
    }

    func goBackward() {
        let token = beginExplicitUserTurn()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let moved = await self.navigator?.goBackward(options: self.pageTurns.goOptions) ?? false
            self.endExplicitUserTurn(token, moved: moved)
        }
    }

    func go(to link: ReadiumShared.Link) {
        speechNavigation.noteUserNavigation()
        jump { [weak self] in _ = await self?.navigator?.go(to: link) }
    }

    /// Navigates directly to a `Locator` — the position card, search, and
    /// annotations. Always unanimated; Read Aloud uses `goForSpeech(to:)` so an
    /// unsettled jump still preserves the confirmed speech position on close.
    func go(to locator: Locator) {
        speechNavigation.noteUserNavigation()
        jump { [weak self] in
            _ = await self?.navigate(to: locator)
        }
    }

    /// Navigates to a spine position directly — needed for `ReaderSection`s (like
    /// AO3's synthesized Summary) that have no TOC `Link` of their own to pass to
    /// `go(to:)`.
    func go(toSpineIndex index: Int) {
        guard readingOrder.indices.contains(index) else { return }
        go(to: readingOrder[index])
    }

    #if DEBUG
    /// Test seam: a spine of position lists and the page on screen, without a
    /// publication or navigator.
    func seedChaptersForTests(
        _ positions: [[Locator]],
        current: Locator?,
        visualPage: Int? = nil,
        visualPageCount: Int? = nil,
        presentedFileURL: URL? = nil
    ) {
        positionsByReadingOrder = positions
        currentLocator = current
        self.visualPage = visualPage
        self.visualPageCount = visualPageCount
        pageBarReady = visualPage != nil && visualPageCount != nil
        if let presentedFileURL {
            openingFileURL = presentedFileURL
            hasPresentedFirstPage = true
            hasPresentedReadablePage = true
        }
    }

    private var pendingDebugGoToEnd = false

    /// `shot:readerchapterend`: the last page of the first story chapter with chrome hidden.
    func goToFirstChapterEndForDebug() {
        chromeHidden = true
        markFirstPagePresentedIfNeeded()
        let chapterSpine = sections.first { $0.kind == .chapter }?.spineIndex ?? 0
        guard readingOrder.indices.contains(chapterSpine) else { return }
        let firstChapter = readingOrder[chapterSpine]
        Task { @MainActor in
            if let base = await publication?.locate(firstChapter) {
                let target = base.copy(locations: {
                    $0.progression = 1.0
                    $0.position = nil
                })
                await navigator?.go(to: target, options: NavigatorGoOptions())
                chromeHidden = true
            }
        }
    }

    func goToPublicationEndForDebug() {
        chromeHidden = false
        markFirstPagePresentedIfNeeded()
        isAtPublicationEnd = true
        endCard.arrive(at: .publication)
        guard let last = readingOrder.last, navigator != nil else {
            pendingDebugGoToEnd = true
            return
        }
        pendingDebugGoToEnd = false
        Task { @MainActor in
            if let base = await publication?.locate(last) {
                let target = base.copy(locations: {
                    $0.progression = 1.0
                    $0.totalProgression = 1.0
                    $0.position = nil
                })
                await navigator?.go(to: target, options: NavigatorGoOptions())
                chromeHidden = false
                markFirstPagePresentedIfNeeded()
                isAtPublicationEnd = true
                endCard.arrive(at: .publication)
            }
        }
    }
    #endif

    /// Resolves `toc`'s `Link`s to spine indices (by href, fragment/path-insensitive)
    /// and reconciles them against the full `readingOrder` into normalized sections.
    /// Internal (not `private`) so `ReadiumReaderTests` can exercise the nested-TOC
    /// flattening (A7-F8) directly with synthetic fixtures.
    static func buildSections(
        toc: [ReadiumShared.Link],
        readingOrder: [ReadiumShared.Link]
    ) -> [ReaderSection] {
        let spineHrefs = readingOrder.map(\.href)
        let spineKeys = spineHrefs.map(ReaderSectionBuilder.hrefKey)
        // Outermost-entry-wins on a duplicate spine target. A grouping node with no
        // page of its own (a "Part One" heading whose href is just its first
        // chapter's file) is an ordinary EPUB2 NCX shape, and flattening now emits
        // both it and that child. `ReaderSectionBuilder.build` resolves duplicates
        // last-write-wins, so without this the child would overwrite its parent and
        // silently rename that spine item — a behavior change beyond A7-F8's scope,
        // and one that can shift story-chapter numbering when the two titles
        // classify differently (e.g. an "Afterword" parent losing to a chapter
        // child). Dropping the deeper duplicate keeps exactly the title that won
        // before flattening, so this wave only *adds* the previously-missing
        // children. `build`'s own last-wins contract is shared with the macOS
        // pipeline and is deliberately left alone.
        var claimedSpineIndices: Set<Int> = []
        let rawTOC: [ReaderSectionBuilder.RawTOCEntry] = flattenTOC(toc).compactMap { link in
            let key = ReaderSectionBuilder.hrefKey(link.href)
            guard let spineIndex = spineKeys.firstIndex(of: key),
                  claimedSpineIndices.insert(spineIndex).inserted
            else { return nil }
            return ReaderSectionBuilder.RawTOCEntry(
                title: link.title ?? "Section \(spineIndex + 1)",
                spineIndex: spineIndex
            )
        }
        return ReaderSectionBuilder.build(tocEntries: rawTOC, spineHrefs: spineHrefs)
    }

    /// Readium models a hierarchical TOC (EPUB2 NCX / EPUB3 nav Part→Chapter
    /// nesting) via `Link.children`; flatten depth-first in document order so a
    /// chapter nested under a Part heading still gets its own navigable
    /// `RawTOCEntry` instead of silently disappearing (A7-F8 — the chapter sheet
    /// only ever iterated the top-level array, so a nested chapter's spine item
    /// fell back to `.other` and was hidden from the index). Duplicate spine
    /// targets this introduces are resolved by the caller — see the
    /// outermost-wins note in `buildSections`.
    private static func flattenTOC(_ links: [ReadiumShared.Link]) -> [ReadiumShared.Link] {
        links.flatMap { [$0] + flattenTOC($0.children) }
    }

    // MARK: EPUBNavigatorDelegate

    func navigator(_ nav: Navigator, locationDidChange locator: Locator) {
        // The spreads start loading before this open publishes. A newer open
        // bumps `openGeneration`; a settle from the one it replaced must not
        // write the book.
        guard acceptsCallback(from: nav) else { return }
        // Belt-and-braces sweep after a page settles. Creation-time wrap
        // is the setter hook in ReaderWebIsolation.
        if let view = navigator?.view {
            ReaderWebIsolation.installNavigationGuards(
                in: view,
                origin: .readiumScheme,
                onOpenExternalURL: ReaderWebIsolation.onReadiumOpenExternalURL
            )
        }
        // Freeze `setContentOffset` / hide-under-snapshot can emit spurious
        // location settles. Ignoring them keeps `currentLocator` (and flush)
        // at the pre-gesture reading position. Exit latch keeps the gate up
        // through successful dismiss teardown so a late settle cannot corrupt
        // the flushed resume point.
        guard !isLocatorIngestionBlocked else { return }
        // A pre-jump echo must not become the resume point or clear the page bar.
        // Checked before any settle side effect. The heard chapter stays in
        // `speechNavigation` until this locator is the target, or the user navigates.
        if speechNavigation.noteLocationDidChange(locator) { return }
        // Hiding on a turn is reported by the input paths (edge tap / key / page-turner,
        // committed drag, trackpad Slide), never inferred from a settle (T-562f).
        let isPaged = isPagedReadingMode
        let scrollInteracting = navigator?.view.map(Self.hasActiveScrollGesture(in:)) ?? false
        // First post-open settle: the spread has painted enough for Readium to
        // report a location — lift the skeleton that was covering its spinner.
        markFirstPagePresentedIfNeeded()
        let previousHref = currentLocator.map { ReaderSectionBuilder.hrefKey($0.href.string) }
        let newHref = ReaderSectionBuilder.hrefKey(locator.href.string)
        if previousHref != newHref {
            // Chapter / resource turn: hide page line until the new resource is
            // measured twice. Do not rewrite digits from intermediate locators.
            clearVisualPageMetrics()
            schedulePageBarRemeasure()
        } else if pageBarReady, !isScrubbing {
            // Update the page digit right away from leading-edge progression on
            // settled paged turns (e.g. edge tap / key where Readium's transitioning
            // flag silenced JS scroll posts) so the card is consistent before fading
            // out. Scroll mode keeps the live/quiet DOM measurements authoritative
            // because `scrollHeight / viewportHeight` is not an integer.
            if isPaged, !scrollInteracting,
               let vCount = visualPageCount, vCount > 0,
               let prog = locator.locations.progression, prog.isFinite,
               prog != currentLocator?.locations.progression {
                let derivedPage = ReaderPageMetrics.pageFromLeadingProgression(prog, pageCount: vCount)
                publishPageBar(page: derivedPage, pageCount: vCount, allowShrink: false)
            }
            scheduleSettledPageDigitRefresh()
        } else if !pageBarReady, !isScrubbing, pageBoxRemeasureTask == nil {
            // A late first layout can outlive the bounded opening samples. A
            // real same-chapter settle must recover the bar, not leave it dead.
            schedulePageBarRemeasure()
        }
        currentLocator = locator
        settledLocationCount += 1
        onLocatorSettled?(locator)
        // Mid-scrub locator settles are transient — the reader is flying past
        // these pages, not reading them. `currentLocator` still advances (so a
        // dismiss mid-drag flushes the right spot), but the debounced progress
        // write is skipped until release, which commits the final position.
        // A stale pre-jump settle returned before this point, so it cannot
        // overwrite a chapter speech has already reached.
        if !isScrubbing {
            onLocatorChange?(locator)
        }
    }

    /// One-shot digit refresh after same-resource navigation settles. Debounced
    /// so rapid locator settles only apply the last quiet sample; only updates
    /// page when pageCount still matches the trusted layout count.
    private func scheduleSettledPageDigitRefresh() {
        // Chapter-turn mute: layout schedule owns the bar; skip digit races.
        guard Date() >= userScrollMuteUntil else { return }
        pageDigitRefreshGeneration += 1
        let refreshGen = pageDigitRefreshGeneration
        let barGen = pageBarMeasureGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self else { return }
            guard self.pageDigitRefreshGeneration == refreshGen else { return }
            guard self.pageBarMeasureGeneration == barGen else { return }
            guard self.pageBarReady, !self.isLocatorIngestionBlocked else { return }
            guard Date() >= self.userScrollMuteUntil else { return }
            await self.remeasureAndPublishBest(
                generation: barGen, isFinalAttempt: false, digitOnly: true
            )
        }
    }

    /// Delayed swipe-scale measures at **absolute** times from schedule start
    /// (0.5 / 1.0 / 1.6s), not sequential sleeps that stacked to ~3.1s and outran
    /// the user-scroll mute. Each tick is independent so a cancelled gen aborts
    /// only that tick's publish. If the fixed schedule still hasn't reached
    /// dual-agree by the last tick, keep retrying on a slower cadence (bounded),
    /// retaining the final-attempt escape hatch for a measured count that drifts.
    func schedulePageBarRemeasure() {
        // A recovery replaces older ticks without discarding an agreeing sample.
        pageBarMeasureGeneration += 1
        let gen = pageBarMeasureGeneration
        // Front-loaded: dual-agree needs two ticks, so the *second* delay is
        // when the bar can first appear — at the old 0.5/1.0/1.6 spacing that
        // was a full second of "Page …" even on a fast device, which read as
        // sluggish. 250/450 gets the same two samples in well under half that
        // while the later, wider-spaced ticks still catch a slow first layout.
        scheduleRemeasureTicks(
            generation: gen, delaysMs: [250, 450, 750, 1200, 1700], continuationsRemaining: 3
        )
    }

    /// `isFinalAttempt` (passed to `acceptLayoutPageCount`) means "last tick of
    /// the whole bounded sequence" — the last try can override the single-page
    /// hint and first-publish agreement gate. Vertical shrink still needs two
    /// agreeing samples. Keep the measured-count fallback so seek stays usable.
    private func scheduleRemeasureTicks(generation: Int, delaysMs: [UInt64], continuationsRemaining: Int) {
        for (index, delayMs) in delaysMs.enumerated() {
            let isLastInBatch = index == delaysMs.count - 1
            let isFinal = isLastInBatch && continuationsRemaining == 0
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                guard let self else { return }
                guard self.pageBarMeasureGeneration == generation else { return }
                guard !self.isLocatorIngestionBlocked else { return }
                await self.remeasureAndPublishBest(generation: generation, isFinalAttempt: isFinal)
                guard isLastInBatch, !self.pageBarReady, continuationsRemaining > 0 else { return }
                self.scheduleRemeasureTicks(
                    generation: generation, delaysMs: [1000], continuationsRemaining: continuationsRemaining - 1
                )
            }
        }
    }

    /// pageCount + scroll-derived page from the same sample so first unmask
    /// is not progression-mapped (progression ≠ CSS page boxes → snap).
    ///
    /// **No sample from a page that is not there yet.** Before a chapter loads the
    /// web view holds a blank document, 980 wide by default, and for a moment its
    /// window has no size at all. The first ticks landed on it: two blank samples
    /// agreed on one page ("Page 1 of 1", the slider off), or the 980-wide document
    /// was divided by a stand-in width of 1 ("Page 1 of 980" for a chapter of four
    /// screens). Either was accepted and stuck until the next chapter. Seen on the
    /// demo work, 2026-10-12.
    static let pageSampleJS = """
    (function() {
        var se = document.scrollingElement || document.documentElement;
        if (!se) return null;
        if (!document.body || !document.body.firstChild) return null;
        if ((window.innerWidth || 0) < 32 || (window.innerHeight || 0) < 32) return null;
        var vw = Math.max(1, window.innerWidth || 1);
        var vh = Math.max(1, window.innerHeight || 1);
        var scrollW = se.scrollWidth || vw;
        var scrollH = se.scrollHeight || vh;
        var x = Math.abs(window.scrollX || se.scrollLeft || 0);
        var y = window.scrollY || se.scrollTop || 0;
        var horizontal = scrollW > vw * 1.15;
        var page, pageCount;
        if (horizontal) {
            pageCount = Math.max(1, Math.round(scrollW / vw));
            page = Math.min(pageCount, Math.max(1, Math.round(x / vw) + 1));
        } else {
            pageCount = Math.max(1, Math.round(scrollH / vh));
            page = Math.min(pageCount, Math.max(1, Math.round(y / vh) + 1));
        }
        return { pageCount: pageCount, page: page, horizontal: horizontal };
    })();
    """

    struct WebViewPageSample {
        let pageCount: Int
        let page: Int
        let horizontal: Bool
        let area: CGFloat
    }

    private func remeasureAndPublishBest(
        generation: Int,
        isFinalAttempt: Bool,
        digitOnly: Bool = false
    ) async {
        guard pageBoxRemeasureTask == nil else { return }
        guard pageBarMeasureGeneration == generation else { return }
        guard let root = navigator?.view else { return }
        // Readium preloads neighboring spreads as full-size, non-hidden WKWebViews.
        // Taking max pageCount across them published the *longest loaded chapter*
        // (e.g. 103) while reading a short one. Measure only the web view that
        // actually intersects the navigator viewport the most — and only if it
        // covers a real majority of the root (mid-turn co-visible preload must
        // not dual-agree as primary then get corrected later).
        let rootBounds = root.bounds
        let rootArea = max(1, rootBounds.width * rootBounds.height)
        let candidates = Self.allWKWebViews(in: root).compactMap { web -> (WKWebView, CGFloat)? in
            guard web.bounds.width > 32, web.bounds.height > 32,
                  !web.isHidden, web.alpha > 0.01
            else { return nil }
            let frameInRoot = web.convert(web.bounds, to: root)
            let intersection = frameInRoot.intersection(rootBounds)
            guard !intersection.isNull, intersection.width > 32, intersection.height > 32
            else { return nil }
            let visibleArea = intersection.width * intersection.height
            // Require majority coverage so a half-slid neighbor never wins primary.
            guard visibleArea >= rootArea * 0.55 else { return nil }
            return (web, visibleArea)
        }
        // Only the single most-visible majority web view.
        let ranked = candidates.sorted { $0.1 > $1.1 }
        guard let primary = ranked.first else { return }
        let webViewsToSample = [primary.0]

        let js = Self.pageSampleJS

        var samples: [WebViewPageSample] = []
        for webView in webViewsToSample {
            let area = webView.bounds.width * webView.bounds.height
            if let sample = await Self.evaluatePageSample(webView: webView, js: js, area: area) {
                samples.append(sample)
            }
        }
        guard pageBarMeasureGeneration == generation else { return }
        guard !samples.isEmpty else { return }

        // Among *visible* webviews only: prefer horizontal, then larger count.
        let bestHorizontal = samples.filter(\.horizontal).max(by: { $0.pageCount < $1.pageCount })
        let bestAny = samples.max(by: {
            if $0.pageCount != $1.pageCount { return $0.pageCount < $1.pageCount }
            return $0.area < $1.area
        })
        guard let best = bestHorizontal ?? bestAny else { return }

        if digitOnly {
            // Settled same-resource refresh: digit only, trusted count must match.
            guard pageBarReady, let known = visualPageCount, known == best.pageCount else { return }
            publishPageBar(page: best.page, pageCount: known, allowShrink: false)
            return
        }

        acceptLayoutPageCount(
            best.pageCount,
            measuredPage: best.page,
            preferHorizontal: best.horizontal,
            isFinalAttempt: isFinalAttempt
        )
    }

    static func evaluatePageSample(
        webView: WKWebView,
        js: String,
        area: CGFloat
    ) async -> WebViewPageSample? {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { result, _ in
                guard let dict = result as? [String: Any] else {
                    cont.resume(returning: nil)
                    return
                }
                let pageCount = (dict["pageCount"] as? Int)
                    ?? (dict["pageCount"] as? NSNumber)?.intValue
                let page = (dict["page"] as? Int)
                    ?? (dict["page"] as? NSNumber)?.intValue
                let horizontal = (dict["horizontal"] as? Bool)
                    ?? (dict["horizontal"] as? NSNumber)?.boolValue
                    ?? false
                guard let pageCount else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: WebViewPageSample(
                    pageCount: pageCount,
                    page: max(1, page ?? 1),
                    horizontal: horizontal,
                    area: area
                ))
            }
        }
    }

    /// Accept a layout-measured swipe pageCount. First-publish digit prefers the
    /// same-webview scroll `measuredPage` (not progression). Later ticks may
    /// refine count but must not reseed the digit from progression.
    func acceptLayoutPageCount(
        _ pageCount: Int,
        measuredPage: Int?,
        preferHorizontal: Bool,
        isFinalAttempt: Bool
    ) {
        guard !isLocatorIngestionBlocked else { return }
        let pageCount = max(1, pageCount)
        // Reject single-page pre-layout on multi-position chapters until last try.
        if pageCount == 1, chapterPositionCountHint > 3, !isFinalAttempt {
            return
        }
        // Before ready: require two agreeing measures. Continuous-scroll layout
        // height can jitter by a pixel or two between reads (web-font swap,
        // async image load, WebKit sub-pixel rounding) in a way paginated/
        // CSS-column layout never does — two *bit-exact* matches could take
        // several ticks (feels sluggish) or, if the height keeps drifting by
        // ±1 forever, never arrive at all (page bar, and the seek slider that
        // stays disabled until `pageBarReady`, permanently dead). Treat counts
        // within 1 of each other as agreeing so real jitter converges on the
        // very first close pair instead of restarting the count every tick;
        // `isFinalAttempt` — true only once the whole bounded retry sequence in
        // `scheduleRemeasureTicks` (up to ~6s) is spent — remains as a last
        // resort for the rare case that doesn't even manage that.
        if !pageBarReady {
            if let pending = pendingLayoutPageCount, abs(pending - pageCount) <= 1 {
                pendingLayoutAgrees += 1
            } else {
                pendingLayoutAgrees = 1
            }
            pendingLayoutPageCount = pageCount
            if pendingLayoutAgrees < 2, !isFinalAttempt {
                return
            }
        }
        // Vertical shrink must never be one-shot (C3): an inflated Y count from
        // an early layout pass should not stick forever, but a single smaller
        // sample shouldn't overwrite it either — require the same dual-agree
        // shape used before first publish.
        let isVerticalShrinkCandidate = pageBarReady && !preferHorizontal
            && (visualPageCount.map { pageCount < $0 } ?? false)
        let allowShrink: Bool
        if pageBarReady, preferHorizontal, let existing = visualPageCount, pageCount != existing {
            allowShrink = abs(pageCount - existing) > max(2, existing / 10)
        } else if isVerticalShrinkCandidate {
            if pendingVerticalShrinkCount == pageCount {
                pendingVerticalShrinkAgrees += 1
            } else {
                pendingVerticalShrinkCount = pageCount
                pendingVerticalShrinkAgrees = 1
            }
            guard pendingVerticalShrinkAgrees >= 2 else { return }
            allowShrink = true
        } else {
            allowShrink = false
        }
        if !isVerticalShrinkCandidate {
            pendingVerticalShrinkCount = nil
            pendingVerticalShrinkAgrees = 0
        }
        // After ready: never reseed digit from progression and never proportionally
        // rescale when count grows (that was a wrong-page-then-correct snap).
        // Prefer a fresh scroll-measured page when count is unchanged; otherwise
        // clamp the live digit into the new count only.
        let page: Int = {
            if pageBarReady, let existingCount = visualPageCount, existingCount == pageCount,
               let measured = measuredPage {
                return min(pageCount, max(1, measured))
            }
            if pageBarReady, let vPage = visualPage {
                return min(pageCount, max(1, vPage))
            }
            // First publish: scroll-measured page from the same sample as count.
            if let measured = measuredPage {
                return min(pageCount, max(1, measured))
            }
            // Fallback only if evaluate omitted page (should be rare).
            if let prog = currentLocator?.locations.progression, prog.isFinite, pageCount > 1 {
                return ReaderPageMetrics.page(progression: prog, pageCount: pageCount)
            }
            return 1
        }()
        publishPageBar(page: page, pageCount: pageCount, allowShrink: allowShrink)
    }

    static func allWKWebViews(in view: UIView) -> [WKWebView] {
        var result: [WKWebView] = []
        if let web = view as? WKWebView { result.append(web) }
        for sub in view.subviews {
            result.append(contentsOf: allWKWebViews(in: sub))
        }
        return result
    }

    /// Arrival offers the tab. Only the exact publication end may finish a work.
    func navigator(_ nav: any ViewportObservingNavigator, viewportDidChange viewport: NavigatorViewport?) {
        guard acceptsCallback(from: nav) else { return }
        // Same freeze/exit gate as locator — dismiss must not flip completion.
        guard !isLocatorIngestionBlocked else { return }
        applyOpenedViewport(viewport)
    }

    /// The first viewport can arrive while `open` is still fetching positions,
    /// before `sections` exists. That one is applied again from `publishOpenedOutline`.
    private func applyOpenedViewport(_ viewport: NavigatorViewport?) {
        guard !sections.isEmpty || !readingOrder.isEmpty else { return }
        let atEnd = ReadiumReaderCompletion.isAtEnd(viewport: viewport, readingOrder: readingOrder)
        let boundary = ReaderEndState.Boundary.resolve(
            atPublicationEnd: atEnd,
            endingSpineIndex: ReadiumReaderCompletion.endingSpineIndex(viewport: viewport, readingOrder: readingOrder),
            sections: sections
        )
        if boundary != endCard.boundary {
            endCard.arrive(at: boundary, scrubbing: isScrubbing)
        }
        let wasAtEnd = isAtPublicationEnd
        if atEnd != wasAtEnd {
            isAtPublicationEnd = atEnd
        }
        if atEnd, !wasAtEnd {
            onReachedPublicationEnd?()
        }
    }

    /// An internal EPUB link is about to move the reader: its settles are not turns.
    func navigator(_: VisualNavigator, shouldNavigateToLink _: ReadiumShared.Link) -> Bool {
        speechNavigation.noteUserNavigation()
        invalidatePendingTurnAttribution()
        return true
    }

    /// Readium finished an explicit jump (internal link, `go`).
    func navigator(_: Navigator, didJumpTo _: Locator) {
        invalidatePendingTurnAttribution()
    }

    /// The only delegate method without a default implementation.
    func navigator(_ nav: Navigator, presentError error: NavigatorError) {
        guard acceptsCallback(from: nav) else { return }
        phase = .failed(error.localizedDescription)
    }

    /// Keep HTTP(S) in Kudos and preserve system behavior for schemes like mailto.
    func navigator(_: Navigator, presentExternalURL url: URL) {
        if !routeWebURLToBrowse(url) {
            UIApplication.shared.open(url)
        }
    }

    func navigator(_: VisualNavigator, didTapAt _: CGPoint) {
        // Do not toggle chrome here. Readium installs this legacy callback
        // first, at navigator init, and the callback returns false, so it runs
        // for edge taps as well as centre taps. Toggling here would hide the
        // bars on every page turn. Chrome is the `.activate` observer
        // registered after `DirectionalNavigationAdapter` in
        // `ReadiumPageTurnController`.
    }

    /// Injects the one CSS safeguard Readium CSS has no preference for, matching
    /// what the legacy reader's own stylesheet already does (see
    /// `ReaderStylesheet.css`): let a "word" break only when it cannot fit on a
    /// line by itself.
    ///
    /// Without it a long unbreakable token — AO3 prose is full of them, e.g.
    /// `'Control...you...can't...ritual.'`, where ellipses join words with no
    /// break opportunity, plus bare URLs — overflows its page box horizontally,
    /// spills into the adjacent column, and leaves a fragment of itself visible
    /// on the following page.
    ///
    /// `overflow-wrap: break-word` leaves ordinary words intact; `word-break`
    /// would split them mid-character as a side effect, which is why the legacy
    /// stylesheet rejected it too. Applied at document level as a user script
    /// because `EPUBPreferences`/`CSSRSProperties` expose no equivalent knob.
    func navigator(_: EPUBNavigatorViewController, setupUserScripts controller: WKUserContentController) {
        let css = """
        html, body, p, div, span, li, blockquote, td, th, h1, h2, h3, h4, h5, h6, a {
            overflow-wrap: break-word;
        }
        """
        let overflowSource = """
        (function() {
            var id = 'kudos-overflow-guard';
            function inject() {
                if (!document.head || document.getElementById(id)) return;
                var style = document.createElement('style');
                style.id = id;
                style.textContent = \(Self.javaScriptStringLiteral(css));
                document.head.appendChild(style);
            }
            inject();
            // Readium swaps resources into the same web view, so a document that
            // had no <head> yet at injection time still gets the rule.
            document.addEventListener('DOMContentLoaded', inject);
        })();
        """
        controller.addUserScript(WKUserScript(
            source: overflowSource, injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))

        // Live swipe updates only (touch-armed). Layout counts, including resize,
        // come from Swift's host observer + scheduled measures, never JS guesses.
        controller.removeScriptMessageHandler(forName: VisualPageMessageBridge.handlerName)
        controller.add(visualPageBridge, name: VisualPageMessageBridge.handlerName)
        // Debounce to scroll settle (not first mid-animation sample). Throttle-on-
        // first was posting an intermediate page then the true page → bar snap.
        let visualPageSource = """
        (function() {
            if (window.__kudosVisualPageInstalled) return;
            window.__kudosVisualPageInstalled = true;
            var pending = null;
            var allowUntil = 0;
            var lastLiveSent = 0;
            var liveInterval = 100;
            function armUserGesture() {
                allowUntil = Date.now() + 900;
            }
            window.addEventListener('touchstart', armUserGesture, { passive: true, capture: true });
            window.addEventListener('pointerdown', armUserGesture, { passive: true, capture: true });
            function measure() {
                var se = document.scrollingElement || document.documentElement;
                if (!se) return null;
                var vw = Math.max(1, window.innerWidth || 1);
                var vh = Math.max(1, window.innerHeight || 1);
                var scrollW = se.scrollWidth || vw;
                var scrollH = se.scrollHeight || vh;
                var x = Math.abs(window.scrollX || se.scrollLeft || 0);
                var y = window.scrollY || se.scrollTop || 0;
                var horizontal = scrollW > vw * 1.15;
                var page, pageCount;
                if (horizontal) {
                    pageCount = Math.max(1, Math.round(scrollW / vw));
                    page = Math.min(pageCount, Math.max(1, Math.round(x / vw) + 1));
                } else {
                    pageCount = Math.max(1, Math.round(scrollH / vh));
                    page = Math.min(pageCount, Math.max(1, Math.round(y / vh) + 1));
                }
                return { page: page, pageCount: pageCount, fromUserScroll: true };
            }
            function post(m) {
                webkit.messageHandlers.\(VisualPageMessageBridge.handlerName).postMessage(m);
            }
            function reportFromScroll() {
                try {
                    // A finger curl scrolls the column under an opaque cover to
                    // snapshot the next page. That scroll is not a page the
                    // reader has turned to; reporting it flickers the page digit
                    // and, on a cancelled peek at the last page, can mark the
                    // work finished. Readium sets the flag for the whole gesture.
                    if (document.documentElement.dataset.readiumTransitioning === '1') {
                        if (pending) { clearTimeout(pending); pending = null; }
                        return;
                    }
                    if (Date.now() > allowUntil) return;
                    // Keep arm alive while the page-turn animation is scrolling so
                    // the settle sample after finger-up still posts.
                    allowUntil = Math.max(allowUntil, Date.now() + 280);
                    // Continuous-scroll mode needs *live* updates: a pure debounce
                    // (clearTimeout on every scroll event) never fires mid-gesture,
                    // so the bar sat frozen until the scroll stopped. Throttle a
                    // sample out at most every `liveInterval` ms while the finger
                    // moves. Paged mode deliberately stays debounce-only — there,
                    // an intermediate sample lands mid-page-turn-animation and was
                    // the original wrong-then-right digit snap.
                    var now = Date.now();
                    if (now - lastLiveSent >= liveInterval) {
                        var live = measure();
                        if (live && !live.horizontal) {
                            lastLiveSent = now;
                            post(live);
                        }
                    }
                    // Trailing settle sample (both modes) — the authoritative one.
                    if (pending) clearTimeout(pending);
                    pending = setTimeout(function() {
                        pending = null;
                        if (document.documentElement.dataset.readiumTransitioning === '1') return;
                        if (Date.now() > allowUntil) return;
                        var m = measure();
                        if (!m) return;
                        post(m);
                    }, 140);
                } catch (e) {}
            }
            window.addEventListener('scroll', reportFromScroll, { passive: true });
        })();
        """
        controller.addUserScript(WKUserScript(
            source: visualPageSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false
        ))
    }

    /// Encodes a string as a JavaScript literal via JSON, so quotes, newlines and
    /// backslashes in the CSS can't break out of it.
    private static func javaScriptStringLiteral(_ value: String) -> String {
        (try? String(data: JSONEncoder().encode(value), encoding: .utf8)) ?? "\"\""
    }

    /// Trims Readium's default reflowable content insets (the navigator treats
    /// iPhone portrait as the `.regular` vertical size class and reserves 62 pt
    /// top and bottom) and sizes the **paged** page box so the text band ends on
    /// a whole line for the current text size.
    ///
    /// Geometry rules (C2 — corrected for Readium CSS):
    /// 1. **One system source** — hosting view safe area, frozen across chrome
    ///    show/hide so status-bar hide cannot grow the box mid-read.
    /// 2. **Vertical clearance = full frozen safe area** — a standard iPhone's
    ///    physical cutout is outside the navigator's viewport. `contentInset`
    ///    supplies the remaining clearance. Readium `pageMargins` are **horizontal**
    ///    only (`padding: 0 calc(gutter × margins)` with our 1px gutter).
    /// 3. **Customize padding** still matters: horizontal gutters via
    ///    `pageMargins` / `renderedPageMarginPoints`; changing margin re-submits
    ///    CSS and remeasures the swipe page bar.
    /// 4. **Text size** — whole-line snap uses `renderedLineHeightPoints` on the
    ///    real page-box height (`view − top − bottom`), then we force a spread
    ///    inset refresh after preference submit so snap is not stale.
    ///
    /// In paged mode this inset sets page box height (`bottomConstraint` in
    /// Readium's `EPUBReflowableSpreadView`); the navigator is full-screen under
    /// `.ignoresSafeArea()`.
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        let liveHeight = (navigator as? UIViewController)?.view.bounds.height ?? 0
        let height = pageBoxGeometry.size.height > 1
            ? pageBoxGeometry.size.height : max(liveHeight, 0)
        let insets = Self.pageBoxContentInsets(
            viewHeight: height,
            safeTop: pageBoxGeometry.safeInsets.top + Self.topBarReserve(for: hostRegions),
            safeBottom: pageBoxGeometry.safeInsets.bottom,
            reserve: isPagedReadingMode ? pageFooterHeight : 0,
            lineHeight: CGFloat(renderedLineHeightPoints),
            // The live horizontal gutter, so bottom breathing room tracks the
            // margin the reader is actually rendering with (Customize → Margins).
            sideMargin: CGFloat(renderedPageMarginPoints),
            // Read from the same defaults key the reader's `@AppStorage("readerMode")`
            // uses rather than mirrored onto this object, so the two cannot drift.
            snapsToLineGrid: UserDefaults.standard.string(forKey: "readerMode")
                == ReadingMode.paged.rawValue
        )
        // Paged Readium ignores horizontal contentInset. The full reader surface
        // is padded to the host's side safe areas before the navigator is laid out.
        return UIEdgeInsets(top: insets.top - pageBoxCutoutTop, left: 0, bottom: insets.bottom, right: 0)
    }

    /// After typography / preference submit, Readium updates CSS but does not
    /// always re-call spread `applySettings` → `updateContentInset`. Nudge
    /// reflowable spreads via `safeAreaInsetsDidChange()` so they re-query
    /// `navigatorContentInset` with the new line height.
    func forcePageBoxContentInsetRefresh() {
        guard let root = navigator?.view else { return }
        Self.forceReflowableContentInsetRefresh(in: root)
    }

    private static func forceReflowableContentInsetRefresh(in view: UIView) {
        let typeName = String(describing: type(of: view))
        if typeName.contains("Reflowable") {
            view.safeAreaInsetsDidChange()
        }
        for sub in view.subviews {
            forceReflowableContentInsetRefresh(in: sub)
        }
    }

    /// Clearance kept at the box edge (never flush to the web-view pixel edge).
    nonisolated static let minimumBottomInset: CGFloat = 8

    /// Pure page-box top/bottom content insets for **vertical** geometry.
    ///
    /// - `top` = full `safeTop` (island / status) — first ink at content inset.
    /// - `bottom` ≥ `max(minimumEdge, safeBottom)` plus line remainder so the
    ///   band `viewHeight − top − bottom` is a whole number of `lineHeight`s.
    /// - `reserve` is what stands at the foot of the page (Read Aloud's bar).
    /// - Customize **pageMargins are horizontal** in Readium CSS and are
    ///   intentionally **not** part of this vertical formula.
    nonisolated static func pageBoxContentInsets(
        viewHeight: CGFloat,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        reserve: CGFloat = 0,
        lineHeight: CGFloat,
        sideMargin: CGFloat = CGFloat(ReaderTextStyle.defaultMargin),
        minimumEdge: CGFloat = minimumBottomInset,
        snapsToLineGrid: Bool = true
    ) -> (top: CGFloat, bottom: CGFloat) {
        // The bottom is capped at the *side* margin, so the page has the same
        // breathing room under the last line as it does beside every line.
        //
        // It used to be `max(minimumEdge, safeBottom)` plus the line remainder —
        // on a home-indicator phone that is 34pt of safe area plus up to a full
        // line, so the text stopped 60pt+ above the edge while the sides sat at
        // ~20pt. It read as a large empty band (owner-reported). Text under the
        // home indicator is fine — it is a thin translucent bar, not a bezel, and
        // this is what Books does — so the safe area is a *ceiling* here, not a
        // floor.
        let bottom = max(minimumEdge, min(safeBottom, sideMargin), reserve > 0 ? reserve + minimumEdge : 0)
        let top = max(0, safeTop)
        let availableForText = viewHeight - top - bottom
        // Scrolled mode has no page box to fit lines into — text runs continuously,
        // so there is no fold for a half line to peek at and nothing to snap to.
        // Snapping there was pure waste: it padded the bottom by up to a full line
        // for a constraint that does not exist, which is the dead space the owner
        // reported (Books, scrolling, has exactly its margins and nothing more).
        guard snapsToLineGrid, lineHeight > 0, availableForText > lineHeight else {
            return (top, bottom)
        }
        // Whole-line snapping still matters in paged mode (no half line peeking at
        // the fold), and the leftover has to live at one end or the other: the band
        // is a whole number of lines, so `top + bottom` is fixed for a given view
        // height and line height. Moving it to the top was tried and rejected — it
        // just relocated the dead space to between the island and the first line,
        // where it is *more* obvious. So it stays at the bottom, and the win comes
        // from the floor underneath it dropping from `max(8, safeBottom)` (34pt on a
        // home-indicator phone) to the side margin (~20pt).
        //
        // Removing the leftover altogether means making the band divide evenly by
        // nudging the *line height* a fraction of a percent instead of padding the
        // box — invisible to a reader, but it moves page counts and time estimates,
        // so it is its own change rather than a tweak here.
        let remainder = availableForText.truncatingRemainder(dividingBy: lineHeight)
        return (top, bottom + remainder)
    }

    /// Read Aloud's bar: the row, and the home indicator's strip less the air above the row.
    nonisolated static func speechBarHeight(
        safeBottom: CGFloat, seek: CGFloat = minimumSeekHeight
    ) -> CGFloat {
        speechBarRowHeight + seek + max(minimumBottomInset, safeBottom - 10)
    }

    /// Legacy name kept for existing page-box tests. Bottom snap with
    /// `safeBottom` folded into `minimum` (old API shape).
    nonisolated static func snappedBottomInset(
        viewHeight: CGFloat, safeTop: CGFloat, lineHeight: CGFloat,
        minimum: CGFloat = minimumBottomInset
    ) -> CGFloat {
        pageBoxContentInsets(
            viewHeight: viewHeight,
            safeTop: safeTop,
            safeBottom: minimum,
            lineHeight: lineHeight,
            sideMargin: minimum,
            minimumEdge: minimum
        ).bottom
    }

    @discardableResult
    func routeWebURLToBrowse(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let onOpenExternalURL
        else { return false }
        onOpenExternalURL(url)
        return true
    }
}

// MARK: - Duo host regions (T-562a)

private struct PendingStandardGeometry {
    var size: CGSize
    var safeInsets: UIEdgeInsets
    var regions: ReaderHostRegions
}

extension ReadiumBook {
    /// Delay before dropping from a Duo layout to `.standard`, covering the ~35 ms
    /// Cover → Open intermediate frame that reports `bar=none, fold=nil`.
    static let standardLayoutDropDelay: TimeInterval = 0.12

    /// The Duo portrait top bar stands under the status bar; the page starts below
    /// it, shown or not, so the bar never covers or moves the first line (T-562a).
    nonisolated static func topBarReserve(for regions: ReaderHostRegions) -> CGFloat {
        ReaderChromeLayout.resolve(regions) == .foldTopBar ? ReaderDuoChromePlacement.topBarReserve : 0
    }

    /// Receives live active occlusion frames from SwiftUI's full-host `GeometryProxy`
    /// so the vertical-bar status block is picked up as soon as iOS 27.1 activates it
    /// (typically ~14 ms after UIKit's `viewSafeAreaInsetsDidChange`).
    func updateLiveOcclusions(_ frames: [CGRect], in size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        latestLiveOcclusions = (size, frames)
        guard hostRegions.verticalBar != .none,
              abs(size.width - pageBoxGeometry.size.width) <= 1,
              abs(size.height - pageBoxGeometry.size.height) <= 1
        else { return }
        let bottom = ReaderHostRegions.statusBottom(
            from: frames, in: CGRect(origin: .zero, size: size), verticalBar: hostRegions.verticalBar
        )
        guard bottom > 0 else { return }
        let statusKey = Self.statusKey(for: size, verticalBar: hostRegions.verticalBar)
        let tallest = max(bottom, statusBottomBySize[statusKey] ?? 0)
        statusBottomBySize[statusKey] = tallest
        if hostRegions.barStatusBottom != tallest {
            var updated = hostRegions
            updated.barStatusBottom = tallest
            hostRegions = updated
        }
    }

    fileprivate func scheduleDeferredStandardLayout(
        size: CGSize, safeInsets: UIEdgeInsets, regions: ReaderHostRegions
    ) {
        // Keep the newest standard geometry, but never restart a running deadline:
        // repeated resize reports must commit `standardLayoutDropDelay` after the first.
        pendingStandardGeometry = PendingStandardGeometry(
            size: size, safeInsets: safeInsets, regions: regions
        )
        guard pendingStandardLayoutTask == nil else { return }
        let delayNs = UInt64(Self.standardLayoutDropDelay * 1_000_000_000)
        pendingStandardLayoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
            guard let self, let pending = self.pendingStandardGeometry else { return }
            self.pendingStandardLayoutTask = nil
            self.pendingStandardGeometry = nil
            let sameSize = abs(pending.size.width - self.pageBoxGeometry.size.width) <= 1
                && abs(pending.size.height - self.pageBoxGeometry.size.height) <= 1
            let merged = self.mergedHostRegions(pending.regions, size: pending.size, sameSize: sameSize)
            self.applyPageBoxGeometry(
                size: pending.size, safeInsets: pending.safeInsets, mergedRegions: merged
            )
        }
    }

    fileprivate func applyPageBoxGeometry(
        size: CGSize, safeInsets: UIEdgeInsets, mergedRegions: ReaderHostRegions
    ) {
        let reserveChanged = Self.topBarReserve(for: mergedRegions) != Self.topBarReserve(for: hostRegions)
        if mergedRegions != hostRegions { hostRegions = mergedRegions }
        var safe = safeInsets
        // The temporary status bar sample is only for hardware clearance. A flat iPhone
        // still opens at its usual edge and must not retain the sampled bar's height.
        if mergedRegions.phoneCutoutTop == 0, !hasPresentedFirstPage { safe.top = 0 }
        let next = pageBoxGeometry.updating(
            size: size, safeInsets: safe, verticalBar: mergedRegions.verticalBar,
            isFoldTopBar: ReaderChromeLayout.resolve(mergedRegions) == .foldTopBar,
            // Showing chrome can lay out once before UIKit restores the status bar.
            preserveStatusBarTop: chromeHidden || Date() < pageBoxChromeTransitionUntil,
            phoneCutoutTop: mergedRegions.phoneCutoutTop ?? 0
        )
        let layoutChanged = next.hasLayoutChange(comparedTo: pageBoxGeometry) || reserveChanged
        if next != pageBoxGeometry {
            pageBoxGeometry = next
        }
        guard layoutChanged else { return }
        relayoutPageBox()
    }

    /// The page box changed: the spreads take the new insets now, the page bar measures
    /// once they are quiet.
    fileprivate func relayoutPageBox() {
        // The page lays out again: a turn attempt begun before it no longer counts.
        invalidatePendingTurnAttribution()
        pageBoxRemeasureTask?.cancel()
        // Invalidate old-layout samples immediately; measure only after quiet.
        clearVisualPageMetrics()
        forcePageBoxContentInsetRefresh()
        pageBoxRemeasureTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 220_000_000) } catch { return }
            guard let self else { return }
            guard !self.isLocatorIngestionBlocked else {
                self.cancelPageBoxRemeasure()
                return
            }
            self.pageBoxRemeasureTask = nil
            self.schedulePageBarRemeasure()
        }
    }

    private static func statusKey(for size: CGSize, verticalBar: ReaderVerticalBar) -> String {
        "\(Int(size.width))x\(Int(size.height))|\(verticalBar)"
    }

    /// `regions` with the status block carried over where the system did not report one.
    fileprivate func mergedHostRegions(
        _ regions: ReaderHostRegions, size: CGSize, sameSize: Bool
    ) -> ReaderHostRegions {
        var mergedRegions = regions
        // If SwiftUI's live occlusion probe already reported an active status block
        // for this exact size before UIKit's geometry callback arrived, use it now.
        let liveBottom: CGFloat = if regions.verticalBar != .none,
            abs(latestLiveOcclusions.size.width - size.width) <= 1,
            abs(latestLiveOcclusions.size.height - size.height) <= 1 {
            ReaderHostRegions.statusBottom(
                from: latestLiveOcclusions.frames,
                in: CGRect(origin: .zero, size: size),
                verticalBar: regions.verticalBar
            )
        } else {
            0
        }
        // Only positive live measurements (UIKit or the matching SwiftUI occlusion
        // snapshot) may be cached for this exact size + edge. Borrowed fallbacks
        // must stay out of `statusBottomBySize` so live geometry always wins later.
        let measuredBottom = max(regions.barStatusBottom, liveBottom)
        let statusKey = Self.statusKey(for: size, verticalBar: regions.verticalBar)
        if regions.verticalBar != .none, measuredBottom > 0 {
            let tallest = max(measuredBottom, statusBottomBySize[statusKey] ?? 0)
            statusBottomBySize[statusKey] = tallest
            mergedRegions.barStatusBottom = tallest
        } else if regions.verticalBar != .none {
            // Prefer an exact measured size+edge match, then same-size opposite edge
            // (180° rotation), then the same edge's tallest observed block.
            let sizePrefix = "\(Int(size.width))x\(Int(size.height))|"
            let sameSizeAnyEdge = statusBottomBySize.filter { $0.key.hasPrefix(sizePrefix) }.values.max()
            let sameEdge = statusBottomBySize.filter { $0.key.hasSuffix("|\(regions.verticalBar)") }.values.max()
            mergedRegions.barStatusBottom = statusBottomBySize[statusKey]
                ?? sameSizeAnyEdge
                ?? sameEdge
                ?? regions.merging(previous: hostRegions, sameSize: sameSize).barStatusBottom
        }
        return mergedRegions
    }
}

// MARK: - Visual page bridge (swipe-accurate bottom bar)

/// Receives `kudosVisualPage` messages from injected reflowable scripts and
/// updates `ReadiumBook` on the main actor for low-latency page labels/slider.
private final class VisualPageMessageBridge: NSObject, WKScriptMessageHandler {
    static let handlerName = "kudosVisualPage"
    weak var book: ReadiumBook?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any]
        else { return }
        let page = (body["page"] as? Int)
            ?? (body["page"] as? NSNumber)?.intValue
        let pageCount = (body["pageCount"] as? Int)
            ?? (body["pageCount"] as? NSNumber)?.intValue
        let fromUserScroll = (body["fromUserScroll"] as? Bool)
            ?? (body["fromUserScroll"] as? NSNumber)?.boolValue
            ?? false
        guard let page, let pageCount, fromUserScroll else { return }
        Task { @MainActor [weak book] in
            book?.applyVisualPageFromUserScroll(page: page, pageCount: pageCount)
        }
    }
}

// MARK: - Controls fade and hide on a turn (T-562b / T-562f)

private struct TurnAutoHideState {
    var jumpsInFlight = 0
    /// Bumped on open, jump, scrub, link and relayout so no earlier attempt or
    /// gesture can report across one.
    var generation: UInt64 = 0
    var nextAttemptToken: UInt64 = 0
    /// Directional attempts (edge tap, key, `goForward`/`goBackward`) awaiting Readium's result.
    var inFlightAttempts: [UInt64: UInt64] = [:]
}

/// Same file, so the stored state above stays `private`; outside the class body,
/// which SwiftLint already holds over its length limit.
extension ReadiumBook {
    /// Read Aloud page-follow jump. Unanimated, and remembers `locator` for close
    /// flushes until the navigator settles onto its chapter or the user navigates.
    func goForSpeech(to locator: Locator) {
        let generation = speechNavigation.beginJump(to: locator, currentLocator: currentLocator)
        turnAtLastSpeechSeek = speechNavigation.userTurns
        jump { [weak self] in
            guard let self else { return }
            let moved = await navigate(to: locator)
            if moved, generation == speechNavigation.generation { await clearTopOfScroll(of: locator) }
            speechNavigation.endJump(generation: generation)
            guard moved else {
                missedSpeechTarget = locator
                return
            }
            // Readium turns a seek away while another runs. Catch up with the one it
            // turned away meanwhile, unless the reader has gone elsewhere since.
            let missed = missedSpeechTarget
            missedSpeechTarget = nil
            if let missed, missed == speechNavigation.pendingLocator, !isLocatorIngestionBlocked {
                goForSpeech(to: missed)
            }
        }
    }

    /// A scroll seek puts its target on the viewport's top edge. Move the spoken line
    /// below any remaining top inset. Only when it is there: the quote may
    /// not be found, the chapter may end before it gets there, and a newer seek or the
    /// reader's finger may have moved the page.
    private func clearTopOfScroll(of locator: Locator) async {
        guard !isPagedReadingMode, let navigator, !Self.hasActiveScrollGesture(in: navigator.view),
              let quote = locator.text.highlight?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
              !quote.isEmpty
        else { return }
        let top = pageBoxChromeSafeTop - pageBoxCutoutTop + Self.topBarReserve(for: hostRegions)
            + Self.minimumBottomInset
        let selector = locator.locations.cssSelector ?? "body"
        _ = await navigator.evaluateJavaScript(#"""
        (function () {
          const words = \#(Self.javaScriptStringLiteral(quote)).split(' ');
          const quote = new RegExp(words.map((word) => word.replace(/[^\p{L}\p{N}]/gu, '\\$&')).join('\\s+'), 'g');
          const root = document.querySelector(\#(Self.javaScriptStringLiteral(selector))) || document.body;
          const nodes = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
          const range = document.createRange();
          const texts = [];
          while (nodes.nextNode()) { texts.push(nodes.currentNode); }
          for (const match of texts.map((node) => node.data).join('').matchAll(quote)) {
            let i = 0, offset = match.index;
            while (offset >= texts[i].length) { offset -= texts[i].length; i++; }
            range.setStart(texts[i], offset);
            range.setEnd(texts[i], offset + 1);
            const rect = range.getBoundingClientRect();
            if (rect.top > -rect.height && rect.top < \#(top)) {
              window.scrollBy({ top: rect.top - \#(top), behavior: 'instant' });
              return;
            }
          }
        })();
        """#)
    }

    /// Read Aloud's bar comes or goes. A paged book lays its pages out again, and columns
    /// keep their offset, not their text: the page goes back to the voice, or, if the
    /// reader has turned away from it, to the text the page began with. Scroll keeps its place.
    func setShowsSpeechBar(_ shows: Bool, voice: @escaping @MainActor () -> Locator?) {
        guard shows != showsSpeechBar else { return }
        speechBarTask?.cancel()
        let height = speechBarHeight
        if shows { speechSeekHeight = Self.minimumSeekHeight }
        showsSpeechBar = shows
        guard let navigator, isPagedReadingMode else {
            relayoutPageBox()
            speechBarTask = Task { @MainActor [weak navigator] in
                // Readium works out what is on screen when it scrolls, not when its view
                // gets shorter: the end of the chapter may have gone below the bar.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                _ = await navigator?.evaluateJavaScript("window.dispatchEvent(new Event('scroll'));")
            }
            return
        }
        let turn = speechNavigation.userTurns
        let followsVoice = shows || turn == turnAtLastSpeechSeek
        // SwiftUI has the spread ask for its insets again before the task below runs.
        heldSpeechBarHeight = followsVoice ? nil : height
        speechBarTask = Task { @MainActor [weak self] in
            // Read before the page changes: a turn just made has not been reported yet.
            let page: String? = if followsVoice {
                nil
            } else if case let .success(href) = await navigator.evaluateJavaScript(Self.notePageStartScript) {
                href as? String
            } else {
                nil
            }
            guard let self else { return }
            heldSpeechBarHeight = nil
            guard !Task.isCancelled else { return }
            relayoutPageBox()
            // As long as Readium's own anchor waits for a quiet layout, and then for a seek
            // under way, as Readium turns a second one away. Ten seconds at most: the web
            // view may have died under it.
            var waits = 0
            repeat {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, turn == speechNavigation.userTurns, !isLocatorIngestionBlocked
                else { return }
                waits += 1
            } while !shows && hasSpeechJumpInFlight && waits < 66
            speechBarTask = nil
            if let page {
                jump { [weak self] in await self?.showPageStart(in: page) }
            } else if followsVoice, let spoken = voice() {
                if shows {
                    goForSpeech(to: spoken)
                } else {
                    jump { [weak self] in _ = await self?.navigate(to: spoken) }
                }
            }
        }
    }

    /// Keeps the first character (or picture) on the page as a live range, which the new
    /// layout moves, and returns the chapter's href. A share of the chapter would not do:
    /// its last page may be only partly full.
    private static let notePageStartScript = """
    (function () {
      const range = document.createRange();
      const isOnPage = () => [...range.getClientRects()].some((rect) => {
        const middle = rect.left + rect.width / 2;
        return rect.width > 0 && middle >= 0 && middle < window.innerWidth;
      });
      const nodes = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
      delete window.kudosPageStart;
      for (let node = nodes.nextNode(); node; node = nodes.nextNode()) {
        const isText = node.nodeType === Node.TEXT_NODE;
        if (!isText && !/^(img|svg)$/i.test(node.localName)) { continue; }
        range.selectNode(node);
        if (!isOnPage()) { continue; }
        let i = 0;
        for (; isText && i < node.length; i++) {
          range.setStart(node, i);
          range.setEnd(node, i + 1);
          if (/\\S/.test(node.data[i]) && isOnPage()) { break; }
        }
        if (isText && i === node.length) { continue; }
        window.kudosPageStart = () => {
          const rect = range.getBoundingClientRect();
          return Math.floor((window.scrollX + rect.left + rect.width / 2) / window.innerWidth);
        };
        return readium.link.href;
      }
      return null;
    })();
    """

    /// The text on the page for Read Aloud.
    func pageText() async -> ReaderPageText? {
        let top = isPagedReadingMode ? 0
            : pageBoxChromeSafeTop - pageBoxCutoutTop + Self.topBarReserve(for: hostRegions)
        guard let navigator, case let .success(value) = await navigator.evaluateJavaScript("""
        (function () {
          const range = document.createRange();
          const isOnPage = () => [...range.getClientRects()].some((rect) => {
            const x = rect.left + rect.width / 2, y = rect.top + rect.height / 2;
            return rect.width > 0 && x >= 0 && x < window.innerWidth && y >= \(top) && y < window.innerHeight;
          });
          const shows = (node, from, to) => {
            range.setStart(node, from);
            range.setEnd(node, to);
            return isOnPage();
          };
          // The least count a page needs: what shows is one stretch of the node.
          const least = (length, isEnough) => {
            let low = 1, high = length;
            while (low < high) {
              const middle = (low + high) >> 1;
              if (isEnough(middle)) { high = middle; } else { low = middle + 1; }
            }
            return low;
          };
          const nodes = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const page = document.createRange();
          let last = null;
          while (nodes.nextNode()) {
            const node = nodes.currentNode;
            range.selectNodeContents(node);
            if (!node.data.trim() || !range.getClientRects().length) { continue; }
            if (!isOnPage()) { if (last) { break; } else { continue; } }
            if (!last) { page.setStart(node, least(node.length, (count) => shows(node, 0, count)) - 1); }
            last = node;
          }
          if (!last) { return null; }
          const length = last.length;
          page.setEnd(last, length - least(length, (count) => shows(last, length - count, length)) + 1);
          range.setStart(document.body, 0);
          range.setEnd(page.startContainer, page.startOffset);
          const before = range.toString();
          return [readium.link.href, before.slice(-500), page.toString(), 
            before.replace(/[\\s\\p{Default_Ignorable_Code_Point}]/gu, '').length];
        })();
        """), let found = value as? [Any], found.count == 4,
            let href = found[0] as? String, let before = found[1] as? String, let text = found[2] as? String,
            let offset = found[3] as? Int
        else { return nil }
        return ReaderPageText(href: href, before: before, text: text, offset: offset)
    }

    /// Back to the text `notePageStartScript` kept, unless the chapter has changed.
    private func showPageStart(in href: String) async {
        guard let navigator, let mediaType = currentLocator?.mediaType, let url = AnyURL(string: href),
              case let .success(value) = await navigator.evaluateJavaScript("""
              [readium.link.href, Math.abs(kudosPageStart()) * window.innerWidth
                / document.scrollingElement.scrollWidth];
              """),
              let found = value as? [Any], found.first as? String == href,
              let progression = (found.last as? NSNumber)?.doubleValue, progression.isFinite,
              isPagedReadingMode
        else { return }
        let place = Locator(
            href: url, mediaType: mediaType,
            locations: Locator.Locations(progression: min(1, max(0, progression)))
        )
        // Restore the exact column of the live range after the reflow.
        guard await navigate(to: place) else { return }
        _ = await navigator.evaluateJavaScript("""
        document.scrollingElement.scrollTo({ left: kudosPageStart() * window.innerWidth, behavior: 'instant' });
        delete window.kudosPageStart;
        // Nothing to scroll is nothing Readium reports, and the page may still hold more.
        window.dispatchEvent(new Event('scroll'));
        """)
    }

    fileprivate func navigate(to locator: Locator) async -> Bool {
        #if DEBUG
        if let testGoToLocator {
            return await testGoToLocator(locator)
        }
        #endif
        return await navigator?.go(to: locator, options: NavigatorGoOptions(animated: false)) ?? false
    }

    /// Shows or hides the controls with the shared fade (T-562b). Every path goes
    /// through here — centre tap, a page turn, the mini player — so none snaps.
    func setChromeHidden(_ hidden: Bool) {
        guard hidden != chromeHidden else { return }
        withAnimation(ReaderChromeAutoHide.fade) { chromeHidden = hidden }
    }

    func toggleChrome() {
        setChromeHidden(!chromeHidden)
    }

    /// Binds Readium's directional adapter (edge taps, keyboard) and centre-tap chrome
    /// toggle to `navigator`. Shared by `open(...)` and wiring regression tests.
    func bindPageTurns(to navigator: any VisualNavigator) {
        pageTurns.bind(
            to: navigator,
            toggleChrome: { [weak self] in self?.toggleChrome() },
            onBeginUserTurn: { [weak self] in
                self?.beginExplicitUserTurn() ?? 0
            },
            onEndUserTurn: { [weak self] token, moved in
                self?.endExplicitUserTurn(token, moved: moved)
            },
            consumeForward: { [weak self] in
                self?.consumeForwardPageTurn?() ?? false
            }
        )
    }

    var hasJumpInFlight: Bool { turnAutoHide.jumpsInFlight > 0 }

    fileprivate func resetTurnAutoHideForOpen() {
        speechNavigation.reset()
        invalidatePendingTurnAttribution()
    }

    fileprivate func invalidatePendingTurnAttribution() {
        turnAutoHide.generation &+= 1
        turnAutoHide.inFlightAttempts.removeAll()
    }

    /// Runs a programmatic navigation so nothing it causes is taken for a turn.
    fileprivate func jump(_ navigate: @escaping @MainActor () async -> Void) {
        turnAutoHide.jumpsInFlight += 1
        invalidatePendingTurnAttribution()
        Task { @MainActor [weak self] in
            await navigate()
            self?.endJump()
        }
    }

    fileprivate func endJump() {
        turnAutoHide.jumpsInFlight = max(0, turnAutoHide.jumpsInFlight - 1)
    }

    /// Starts a scoped directional turn attempt (edge tap, hardware key, `goForward`/
    /// `goBackward`).
    func beginExplicitUserTurn() -> UInt64 {
        speechNavigation.noteUserNavigation()
        turnAutoHide.nextAttemptToken &+= 1
        let token = turnAutoHide.nextAttemptToken
        turnAutoHide.inFlightAttempts[token] = turnAutoHide.generation
        return token
    }

    /// Completes a directional attempt. Readium accepting the move is the commit;
    /// a rejected move, or one begun before a jump / relayout, reports nothing.
    func endExplicitUserTurn(_ token: UInt64, moved: Bool) {
        guard let began = turnAutoHide.inFlightAttempts.removeValue(forKey: token) else { return }
        guard moved, began == turnAutoHide.generation else { return }
        reportUserTurn()
    }

    /// Readium reports a drag or trackpad turn once, when it has landed (T-562g). It
    /// never reports a snap-back, an aborted turn, a jump, a link or a relayout, so
    /// nothing here is inferred from a gesture, a locator or a timer.
    func navigator(
        _: EPUBNavigatorViewController,
        didCommitUserPageTurn _: UserPageTurnDirection,
        source _: UserPageTurnSource
    ) {
        speechNavigation.noteUserNavigation()
        reportUserTurn()
    }

    /// The one place a user turn is reported (once, as the navigator commits it).
    fileprivate func reportUserTurn() {
        guard !isLocatorIngestionBlocked, !isScrubbing, turnAutoHide.jumpsInFlight == 0 else { return }
        onUserPageTurn?()
    }

    /// True when the active book is in paged layout (uses submitted preferences
    /// when known, falling back to the stored reading mode).
    var isPagedReadingMode: Bool {
        if let scroll = lastSubmittedPreferences?.scroll { return !scroll }
        return UserDefaults.standard.string(forKey: "readerMode") == ReadingMode.paged.rawValue
    }

    /// True while any visible spread scroll view is mid-drag or decelerating,
    /// so the settled page digit is not derived from a mid-gesture locator.
    fileprivate static func hasActiveScrollGesture(in view: UIView) -> Bool {
        guard !view.isHidden, view.alpha > 0.01 else { return false }
        if let scrollView = view as? UIScrollView,
           scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating {
            return true
        }
        return view.subviews.contains { hasActiveScrollGesture(in: $0) }
    }

    /// Seeds initial preferences for unit tests that exercise `submit` without
    /// opening an EPUB.
    func seedInitialPreferences(_ preferences: EPUBPreferences) {
        lastSubmittedPreferences = preferences
    }
}

#endif
