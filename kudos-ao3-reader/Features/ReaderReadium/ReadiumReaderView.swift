import OSLog
import SwiftData
import SwiftUI
#if os(iOS)
import QuickLook
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
#endif

/// Platform router for the book reader. iOS/iPadOS use the new Readium navigator;
/// macOS keeps the legacy WKWebView reader, because Readium's navigator is a
/// `UIViewController` (UIKit) and has no AppKit/`NSViewController` form — see the
/// macOS note in the Phase 2 summary. Both call sites use this so the choice is
/// made in one place.
struct BookReaderView: View {
    let work: SavedWork
    /// Home's speaker button: start Read Aloud once the book is ready (iOS only).
    var startsReadAloud = false
    /// A comment deep link starts this reading-order item instead of resuming.
    /// The saved locator remains untouched until the navigator reports movement.
    var initialSpineIndex: Int? = nil
    /// A chapter link's chapter, by its number on AO3. HTML copies only: an EPUB's link
    /// is resolved to `initialSpineIndex` before the reader opens.
    var initialStoryChapter: Int?
    /// Open on the Contents sheet.
    var opensContents = false
    @Environment(ThemeManager.self) private var theme
    @Environment(\.modelContext) private var context
    var remote: AO3WorkSummary?
    /// The copy to open where the work has it: the one being read aloud, from the mini player.
    var preferredCopy: ReaderCopy?
    @State private var recordedSeriesView = false
    @State private var hasRelocked = false
    /// Settled when the reader first shows, so an EPUB that arrives meanwhile (sync, an
    /// import) can't swap the book under the reader.
    @State private var openedCopy: ReaderCopy?
    #if os(iOS)
    @Environment(ReaderSpeechController.self) private var speech
    #endif

    private var privacyRemote: AO3WorkSummary? {
        #if os(iOS)
        remote ?? (speech.sessionWorkID == work.id ? speech.sessionRemoteWork : nil)
        #else
        remote
        #endif
    }

    var body: some View {
        reader.sheetOriginScope()
            .keepScreenAwakeWhileReading()
            .accentTint(theme.effectiveTint, on: theme.readerChromeTheme)
            .onAppear {
                guard !recordedSeriesView else { return }
                recordedSeriesView = true
                SavedSeriesWeeklyCheck.recordView(
                    seriesID: work.ao3SeriesID ?? ReadingQueueService.ao3SeriesID(from: work.seriesURL), in: context
                )
            }
            .workPrivacyBoundary(.work(CanonicalWork(local: work, remote: privacyRemote)), onConceal: {
                if recordedSeriesView { hasRelocked = true }
            })
    }

    @ViewBuilder private var reader: some View {
        // When a revealed book locks again, reopen at its saved place.
        let openingChapter = hasRelocked ? nil : initialSpineIndex
        #if os(iOS)
        ReadiumReaderView(
            work: work,
            startsReadAloud: startsReadAloud && !hasRelocked,
            initialSpineIndex: openingChapter,
            copy: openedCopy ?? copyToOpen,
            initialStoryChapter: hasRelocked ? nil : initialStoryChapter,
            opensContents: opensContents && !hasRelocked,
            remote: privacyRemote
        )
        .onAppear { if openedCopy == nil { openedCopy = copyToOpen } }
        #else
        Group {
            if (openedCopy ?? copyToOpen) == .html {
                HTMLReaderView(
                    work: work, remote: remote, opensContents: opensContents && !hasRelocked,
                    startChapter: hasRelocked ? nil : initialStoryChapter
                )
            } else {
                ReaderView(work: work, initialSpineIndex: openingChapter, remote: remote)
            }
        }
        .onAppear { if openedCopy == nil { openedCopy = copyToOpen } }
        #endif
    }

    private var copyToOpen: ReaderCopy {
        if preferredCopy == .html, AO3HTMLLibraryStore.hasReadableHTML(for: work) { return .html }
        if preferredCopy == .epub, WorkReaderPreparation.hasEPUBFile(for: work) { return .epub }
        return !WorkReaderPreparation.hasReadableEPUB(for: work)
            && AO3HTMLLibraryStore.hasReadableHTML(for: work) ? .html : .epub
    }
}

/// Continue Reading stamps for the Readium reader that leave the macOS percent
/// in place. `ReadiumReaderView` uses these for the session open and for a
/// close whose locator string did not change. A locator that moved goes
/// through `SavedWork.applyDebouncedReadiumLocator`, which clears the percent.
enum ReadiumSessionStamp {
    static func noteOpened(_ work: SavedWork, at date: Date) {
        stamp(work, at: date)
    }

    static func noteUnchangedLocatorShelf(_ work: SavedWork, at date: Date) {
        stamp(work, at: date)
    }

    private static func stamp(_ work: SavedWork, at date: Date) {
        work.markProgressModified(date)
    }
}

/// Full-bleed page skeleton on a solid reader-theme fill — used by the open
/// path and as a cover over Readium until the first spread paints.
///
/// Background is `SwiftUI.Color` explicitly: this file also imports
/// `ReadiumNavigator`, which defines its own `Color` type.
private struct ReaderPageSkeletonFill: View {
    let background: SwiftUI.Color

    var body: some View {
        ReaderPageSkeleton()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(background)
    }
}

#if os(iOS)

/// The Readium-backed reader screen. Mirrors the legacy `ReaderView`'s chrome
/// (immersive page, tap-to-toggle bars, Chapters / Display sheets) but renders
/// with `EPUBNavigatorViewController` and drives Readium's `EPUBPreferences` from
/// the app's existing reader settings + `ThemeManager`.
struct ReadiumReaderView: View {
    @Bindable var work: SavedWork
    var startsReadAloud = false
    var initialSpineIndex: Int? = nil
    /// The saved copy this reader shows. Only opening the book and keeping its place
    /// depend on it; everything on screen is the same for both.
    var copy: ReaderCopy = .epub
    var initialStoryChapter: Int?
    var opensContents = false
    var remote: AO3WorkSummary?
    private var privacy = WorkPresentationPrivacy()
    private var privacyTarget: WorkPrivacyTarget { .work(CanonicalWork(local: work, remote: remote)) }


    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(AppRouter.self) private var router
    @Environment(ThemeManager.self) private var themeManager
    @Environment(AO3AuthService.self) private var auth
    @Environment(PrivacyGate.self) private var privacyGate
    @Environment(ReaderSpeechController.self) private var speech
    @Environment(ActionToastCenter.self) private var toastCenter: ActionToastCenter?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage(ReaderEndState.preferenceKey) private var chapterCards = ReaderEndState.defaultEnabled
    @ScaledMetric(relativeTo: .footnote) private var tabLineHeight: CGFloat = 18
    @State private var chapterNote: (spine: Int, text: String)?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accentFill) private var accentFill
    @Environment(\.readerPanelSuppressed) private var readerPanelSuppressed

    @Query(sort: \CustomFont.dateAdded) private var customFonts: [CustomFont]
    /// Every annotation in the store; narrowed to this work by `annotations`.
    /// A `#Predicate` can't compare an optional relationship's id, so the filter
    /// is done in Swift — the list is small (per-reader marks, not the library).
    @Query(sort: \ReadingAnnotation.progression) private var allAnnotations: [ReadingAnnotation]
    @AppStorage("readerMode") private var readingMode: ReadingMode = .scroll
    @AppStorage(ReaderPageTurnStyle.storageKey) private var pageTurn: ReaderPageTurnStyle = .slide
    @AppStorage("readerTwoPage") private var twoPageEnabled = false
    /// Book pose (vertical fold) and tabletop (horizontal fold). Measured by
    /// `AdaptiveContentRegions`; neither writes `readerTwoPage`.
    /// Section href -> chapter, rebuilt only when the section list changes (reading-log hot path).
    @State private var chapterLookup = ChapterHrefLookup()
    @State private var bookPose = false
    @State private var tabletopPose = false
    @AppStorage("readerFontID") private var fontID: String = "system"
    @AppStorage("hideMatureContent") private var hideMature = true
    // Apple Books–style typography; layout options are gated by `customizeEnabled`
    // (mirrored from the legacy reader via `ReaderTextStyle.resolved`).
    @AppStorage("readerCustomize") private var customizeEnabled = false
    @AppStorage("readerBoldText") private var boldText = false
    @AppStorage("readerFontPt") private var fontSizePt: Double = ReaderTextStyle.defaultFontSizePt
    @AppStorage("readerLineHeight") private var lineHeight: Double = ReaderTextStyle.defaultLineHeight
    @AppStorage("readerLetterSpacing") private var letterSpacing: Double = 0
    @AppStorage("readerWordSpacing") private var wordSpacing: Double = 0
    @AppStorage("readerMargin") private var pageMargin: Double = ReaderTextStyle.defaultMargin
    @AppStorage("readerJustify") private var justifyText = false
    /// Voice id only — rate/pitch are read live from UserDefaults per utterance.
    @AppStorage(ReaderSpeechPreferences.voiceIDKey) private var speechVoiceID = ""
    @AppStorage(ReaderSpeechPreferences.rateKey) private var speechRate = ReaderSpeechPreferences.defaultRate

    /// The reader-scoped rotation lock. Shared (not per-view) because iOS asks
    /// the app delegate, not this view, which orientations are supported.
    private var orientationLock: ReaderOrientationLock { .shared }
    /// This reader's claim on the lock, so a reader closing late frees nothing it no longer owns.
    @State private var orientationLockOwner = UUID()

    @State private var book = ReadiumBook()
    /// An HTML copy's pages, read once per reader. A navigator recreate keeps them, so an
    /// Update that replaces the file doesn't change the book on screen.
    @State private var htmlBook: AO3HTMLBook?
    /// Where marks that weren't made in the file on screen are in it (`ReaderMarkPlacer`).
    @State private var placedMarks: [UUID: PlacedMark] = [:]
    /// The marks that have been looked for, found or not.
    @State private var soughtMarks: [UUID: ReaderMarkPlacer.Mark] = [:]
    @State private var markCopies = MarkCopies()
    /// `opensContents` and the missing-chapter notice happen once, not on every reload.
    @State private var didHandleOpening = false
    @State private var chapterLengths: ChapterLengths?
    /// Debounces SwiftData writes for the Readium locator stream (see
    /// `ReadiumProgressPersistence`). UI locator / progress pill stay live.
    @State private var progressPersistence = ReadiumProgressPersistence()
    /// Chapter-targeted opens preserve the prior resume locator until the live
    /// navigator settles somewhere other than its opening landing.
    @State private var initialPositionPersistence =
        ReadiumInitialPositionPersistenceGate(protectsOpeningPosition: false)
    /// Resume the previous `openBook` chose, kept across `book.open` clearing
    /// the presented page. A second card toggle before the new spread paints
    /// reads it back instead of `initialSpineIndex`.
    @State private var reloadAnchorFileURL: URL?
    @State private var reloadAnchorLocator: Locator?
    /// Native comments sheet over the reader (only for AO3-backed works).
    @State private var showingComments = false
    /// The iPhone's top-right fan is open (T-645).
    @State private var fanMenuOpen = false
    /// Non-nil while the archived original is being previewed by QuickLook.
    @State private var previewingOriginal: URL?
    @State private var rebuildError: String?
    @State private var showingBugReport = false
    @State private var isRecoveringBook = false
    @State private var recoveryError: String?
    @State private var recoveryTask: Task<Void, Never>?

    /// The work's cast, for ranking the pronunciation list.
    ///
    /// `workCharacters` is only populated once the work has been refreshed
    /// from AO3 — EPUB subjects arrive uncategorised — so fall back to the
    /// flat union rather than ranking by nothing.
    /// `namesFromCharacterTags` strips the `(Fandom)` disambiguator either
    /// way, so the wider set costs only precision in a prior.
    private var speechCastTags: [String] {
        if work.workCharacters.isEmpty { return work.workTags }
        return work.workCharacters + work.workRelationships
    }

    private var pronunciationWorkContext: ReaderPronunciationCopy.WorkContext {
        ReaderPronunciationCopy.WorkContext(
            title: work.title,
            author: work.author,
            primaryFandom: work.workFandoms.first,
            wordCount: work.wordCount,
            tintHue: CoverArt.workHue(fandoms: work.workFandoms, title: work.title)
        )
    }

    /// `nil` where the Core ML frontend is not the engine, which is what
    /// hides the scan button rather than offering one that cannot work.
    private var scanChapterForPronunciation: (() async -> Result<KokoroCastPreflight.ScanResult, Error>)? {
        guard KokoroCastPreflight.isAvailable else { return nil }
        return { await speech.scanChapterForPronunciation(from: book.currentLocator) }
    }

    /// The afterword's own AO3 boilerplate — "Please drop by the Archive and
    /// comment…" — links straight at `/works/<id>/comments/new`, which this
    /// work's native comments sheet already covers. Opens that instead of the
    /// AO3 web form when the URL is for *this* work.
    ///
    /// The link itself is untouched (nothing removed from the EPUB) and every
    /// other URL — including this same link for a different work, or if this
    /// check simply doesn't match — still falls through to the normal
    /// `router.openAO3Link` path below, so the original in-app-browser fallback
    /// is never lost.
    private func openCommentsLinkIfMatching(_ url: URL) -> Bool {
        guard let ao3WorkID, (url.host ?? "").contains("archiveofourown.org") else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[0] == "works", Int(parts[1]) == ao3WorkID, parts[2] == "comments"
        else { return false }
        showingComments = true
        return true
    }

    private var ao3WorkID: Int? {
        work.ao3WorkID ?? WorkTags.ao3WorkID(from: work.sourceURL)
    }
    /// UIKit peel surface — interactive samples never touch SwiftUI state.
    @State private var dismissSurface = ReaderDismissDragSurface()
    /// Logged reading time and reading days for the end card, read once on arrival at the end
    /// (never fetched while the card renders).
    @State private var endCardLog = ReaderEndOfWorkFacts.ReadingLog()
    /// Chapter whose number the Comments sheet should open on (the chapter card's Comment button),
    /// instead of the leading resource's chapter.
    @State private var commentsChapterOverride: Int?
    /// Drives the caught-up card's Subscribe (the same handler Work Detail's menu uses).
    @State private var ao3Actions = AO3WorkActionsModel()
    /// The next queued work, opened from the end card's Start.
    @State private var nextWorkDestination: LocalWorkDestination?
    @State private var isDismissingByDrag = false

    // MARK: Chrome state

    /// One inset for every floating chrome layer. The back button, the fan
    /// button, and the position card all sit exactly this far from the screen
    /// edge — previously the top bar double-padded (layer + its own internal
    /// padding), so the back button sat twice as far in as the menu button.
    /// The card uses it on all three of its free edges, so its bottom gap
    /// matches its sides.
    private static let chromeInset: CGFloat = SubjectMetrics.gutter

    @State private var searchModel = ReaderSearchModel()
    /// The highlight whose note is being written, if the editor is open.
    @State private var editingNote: ReadingAnnotation?
    /// The word the reader picked "Fix Pronunciation" on. Wrapped because
    /// `String` is not `Identifiable` and `.sheet(item:)` needs identity.
    @State private var correctingPronunciation: PronunciationTarget?
    /// Read Aloud settings, reachable from the reader menu before playback starts.
    @State private var showingSpeechSettings = false
    /// Note editor queued from inside the Contents sheet, opened only once that
    /// sheet has finished dismissing (see the `onDismiss` on the panel sheet).
    @State private var pendingNoteAfterPanelDismiss: ReadingAnnotation?
    /// Annotation that just got a **Highlight** and still has the floating
    /// colour bar up — nil when the bar is dismissed.
    @State private var colorBarAnnotationID: UUID?
    /// Title-pill → work details, as a sheet over the live reader (see the
    /// `.sheet(isPresented: $showingWorkDetail)` below for why — not a push).
    @State private var showingWorkDetail = false
    @State private var workDetailPath = NavigationPath()
    /// Where the controls stand that the sheets and the Duo panel grow out of.
    @State private var sheetAnchors = ReaderSheetAnchors()
    /// `startsReadAloud` fires once per open, on the first settled location
    /// after `.ready` (not at `.ready`, where `currentLocator` is only the seed).
    @State private var autoStart = ReadAloudAutoStart()
    /// Which tab the Contents sheet opens on — the fan's "Contents" and
    /// "Bookmarks & Highlights" pills both route here, differing only in this.
    @State private var contentsSegment: ReaderContentsSegment = .chapters
    /// Chapter-relative seek fraction (0...1) shown by the position card's slider.
    /// Driven from `book.readingPosition` while not being dragged; only pushed to
    /// the navigator on editing-ended, so it never fights `locationDidChange`.
    @State private var sliderValue: Double = 0
    @State private var isEditingSlider = false
    /// Last page live-seeked to during the current drag, so `handleScrubSeek`
    /// fires once per page crossed rather than once per slider sample.
    @State private var lastScrubSeekPage: Int?
    /// Session was playing when hold-seek began — resume speaking on release.
    /// (Kept here with the other stored state; the hold-seek *methods* live in
    /// the speech/scrub extension below, which can't hold stored properties.)
    @State private var speechSeekWasPlaying = false
    /// True while a hold-seek is in progress (suppresses page-follow thrash).
    @State private var speechSeekHolding = false
    /// 0…1 thumb position when the chapter slider scrub began — origin `|` tick.
    @State private var sliderScrubOrigin: Double?
    /// Suppresses the card's `.numericText()` roll on a turn that will fade chrome out.
    @State private var suppressCardNumericAnimation = false

    var body: some View {
        // Dim + card peel are driven in UIKit during the gesture (see
        // `ReaderDismissDragSurface`) so pan samples don't rebuild this tree.
        ZStack {
            readerPageColors.background
                .ignoresSafeArea()
            ReaderDismissDimAnchor(surface: dismissSurface)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            dismissableReaderCard
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(readerPageColors.colorScheme)
        .navigationTitle(work.title)
        .navigationBarTitleDisplayMode(.inline)
        // The floating top bar replaces the system nav bar entirely. Hide the
        // bar *and* its background so the Library's top-leading menu can't draw
        // over the reader during the push transition.
        .toolbar(.hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
            // `onDismiss` is what makes Contents → Add Note work. These are two
            // sibling sheets on one presenter, and SwiftUI won't present the
            // second while the first is still dismissing — setting both in the
            // same update simply drops the editor. Handing it off here runs it
            // once the panel is really gone.
            .sheet(isPresented: readerPanelBinding, onDismiss: readerPanelDismissed) {
                readerSheet.workPrivacyBoundary(privacyTarget, close: { router.panel = .none })
                    .sheetOriginDestination(sheetAnchors.panel)
            }
            .commentsSheet(
                isPresented: $showingComments,
                workID: ao3WorkID ?? 0,
                context: remote.map(AO3CommentsWorkContext.init(remote:)) ?? .init(savedWork: work),
                initialChapterPosition: commentsChapterOverride ?? currentAO3Chapter,
                undimmed: true,
                readerSections: book.sections,
                onOpenReaderChapter: { book.go(toSpineIndex: $0) }
            )
            // `onDismiss` is what makes the Speed slider in this sheet reach
            // the running engine: `setRate` is only ever called from
            // `applyPreferences()`, so without this the slider wrote
            // UserDefaults and playback carried on at the old rate until the
            // Display panel happened to be opened.
            .sheet(isPresented: $showingSpeechSettings, onDismiss: {
                speech.applyPreferences()
                if speech.status == .playing {
                    ReadingLogService.setMode(
                        .listen, for: work, playbackRate: ReaderSpeechPreferences.rateMultiplier
                    )
                }
                sheetAnchors.returnFocus(to: sheetAnchors.speech)
                if !showingSpeechSettings { sheetAnchors.speech = nil }
            }) {
                ReaderSpeechSettingsSheet(
                    characterTags: speechCastTags,
                    onScanChapter: scanChapterForPronunciation,
                    workContext: pronunciationWorkContext
                )
                .workPrivacyBoundary(privacyTarget, close: { showingSpeechSettings = false })
                .sheetOriginDestination(sheetAnchors.speech)
            }
            .sheet(item: $correctingPronunciation) { target in
                ReaderPronunciationEditor(word: target.word, ipa: target.existing) { word, ipa in
                    guard privacy.allows(privacyTarget) else { return false }
                    let store = KokoroPronunciationStore()
                    let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
                    let phonemes = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !phonemes.isEmpty else { return false }
                    // A failed write keeps the editor open and says so.
                    return (try? store.setOverride(phonemes, for: trimmed)) != nil
                }
                .workPrivacyBoundary(privacyTarget, close: { correctingPronunciation = nil })
            }
            #if DEBUG
            .task { applyDebugShot() }
            #endif
            .sheet(item: $editingNote) { annotation in
                ReaderNoteEditor(annotation: annotation) {
                    guard privacy.allows(privacyTarget) else { return }
                    try? modelContext.save()
                    FolderSyncService.markDirty()
                    refreshHighlightDecorations()
                } onDelete: {
                    deleteAnnotation(annotation)
                    refreshHighlightDecorations()
                }
                .workPrivacyBoundary(privacyTarget, close: { editingNote = nil })
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationBackgroundInteraction(.enabled(upThrough: .large))
                .preferredColorScheme(readerPageColors.colorScheme)
            }
            // Title pill → work details as a *sheet*, not a navigation push.
            // Pushing via `navigationDestination(isPresented:)` while the reader
            // has `.toolbar(.hidden, for: .navigationBar)` + statusBarHidden
            // frozen the UI mid-transition (nav stack and status-bar ownership
            // fight). A sheet keeps the immersive reader underneath intact and
            // avoids Detail→Reader→Detail stack bloat.
            .sheet(isPresented: $showingWorkDetail, onDismiss: workDetailDismissed) {
                AO3SeriesNavigationStack(path: $workDetailPath, isPresented: { showingWorkDetail }) {
                    WorkDetailView(work: work, remote: remote, openedFromReader: true)
                        .standaloneWorkDestinations()
                }
                .preferredColorScheme(readerPageColors.colorScheme)
                .presentationDragIndicator(.visible)
                .sheetOriginDestination(sheetAnchors.workDetail)
            }
            .onChange(of: book.isAtPublicationEnd) { _, atEnd in
                if atEnd {
                    endCardLog = ReaderEndOfWorkFacts.readingLog(of: work.id, in: modelContext)
                }
            }
            .onChange(of: showingComments) { _, showing in
                if !showing { commentsChapterOverride = nil }
            }
            .ao3WorkActions(
                ao3Actions, workID: ao3WorkID, auth: auth,
                privacyTarget: privacyTarget, bookmarkContext: bookmarkContext
            )
            .sheet(isPresented: $showingBugReport) {
                BugReportView()
                    .environment(themeManager)
                    .accentTint(themeManager.effectiveTint, on: themeManager.appTheme)
            }
            .navigationDestination(item: $nextWorkDestination) { destination in
                LocalWorkDestinationView(destination: destination)
            }
            .onChange(of: work.isPendingDeletion) { _, isPendingDeletion in
                if isPendingDeletion {
                    showingWorkDetail = false
                    dismissReader()
                }
            }
            // Highlights made in an earlier session have to be drawn when the
            // book opens, not only when one is created.
            .onChange(of: book.phase) { _, phase in
                guard phase == .ready else { return }
                attachSpeechToReadyBook()
            }
            // Home's Resume "Read Aloud": start from the navigator-resolved
            // location, never the seeded one. Same call the fan menu makes;
            // `toggle` is a no-op when the engine is unavailable. Never moves
            // or saves the reading position.
            .onChange(of: book.settledLocationCount) { _, count in
                guard autoStart.shouldStart(
                    requested: startsReadAloud,
                    isReady: book.phase == .ready,
                    settledCount: count
                ),
                      let locator = book.currentLocator else { return }
                if !speech.isSessionActive, !speech.isStartPending {
                    speech.toggle(from: locator, pageText: book.pageText)
                }
            }
            // Voice changes from the Read Aloud sheet apply on the next utterance.
            .onChange(of: speechVoiceID) { _, _ in speech.applyPreferences() }
            .onChange(of: speechRate) { _, _ in
                if speech.status == .playing {
                    ReadingLogService.setMode(
                        .listen, for: work, playbackRate: ReaderSpeechPreferences.rateMultiplier
                    )
                }
            }
            .onChange(of: chromeVisible) { _, visible in
                if visible {
                    suppressCardNumericAnimation = false
                } else {
                    colorBarAnnotationID = nil
                    fanMenuOpen = false
                }
            }
            // Single token so we don't hang the type-checker with a forest of
            // .onChange on `body` (colour bar is contextual — drop when context ends).
            .onChange(of: colorBarDismissToken) { _, _ in
                colorBarAnnotationID = nil
            }
            .alert("Nothing to Read Aloud", isPresented: nothingToSpeakPresented) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(speech.nothingToSpeakMessage)
            }
            .alert("Couldn't Start Read Aloud", isPresented: speechErrorPresented) {
                Button("OK", role: .cancel) { speech.speechErrorMessage = nil }
            } message: {
                Text(speech.speechErrorMessage ?? "")
            }
            // Immersive reading: hide the tab bar; the status bar follows the chrome.
            .toolbar(.hidden, for: .tabBar)
            .statusBarHidden(hidesStatusBar)
            .persistentSystemOverlays(!chromeVisible && !book.waitsForPhoneWindowInsets ? .hidden : .automatic)
            // The status bar fades with the bars (T-562b), including Duo's initial
            // hide once the first page paints. Not dropped under Reduce Motion.
            .animation(ReaderChromeAutoHide.fade, value: hidesStatusBar)
            .animation(unlessReduced: .easeInOut(duration: 0.25), value: speech.isSessionActive)
            .onChange(of: speech.isSessionActive, initial: true) { _, active in
                book.setShowsSpeechBar(active) { speech.resumeLocator }
            }
            // Readium's WebView swallows the system edge-swipe; add our own.
            .edgeSwipeToGoBack {
                if book.endCard.presented != nil { book.endCard.dismiss() } else { dismissReader() }
            }
            .task(id: bookLoadToken) {
                // Typography is ready before the navigator's first inset query;
                // geometry comes from the attached peel host's actual bounds.
                book.renderedLineHeightPoints = textStyle.fontSizePt * textStyle.lineHeight
                book.renderedPageMarginPoints = max(0, textStyle.margin)
                await openBook()
            }
            .task(id: ChapterLengthCache.taskKey(for: work)) {
                chapterLengths = await ChapterLengthCache.lengths(for: work)
            }
            .task(id: marksToPlace) { await placeMarks() }
            .onChange(of: preferencesToken) { _, _ in applyReaderPreferences() }
            // The Display / Customize controls live in a sheet over the reader; a
            // behind-the-sheet onChange can be missed, so re-apply when it closes.
            .onChange(of: router.panel) { _, panel in
                if panel == .none {
                    applyReaderPreferences()
                    speech.applyPreferences()
                    // Drop results (and any in-flight search) with the sheet, so
                    // reopening Find starts clean instead of on a stale query.
                    searchModel.reset()
                }
            }
            .onChange(of: book.readingPosition) { _, newValue in
                // Dismiss freeze / exit latch: never move the scrub bar.
                guard !book.isLocatorIngestionBlocked else { return }
                syncSliderFromPosition(newValue)
            }
            .onChange(of: speech.status) { _, status in
                let mapped: ReadingLogService.DetachedSpeechState = switch status {
                case .playing: .playing
                case .paused: .paused
                case .stopped, .unavailable: .stopped
                }
                ReadingLogService.handleSpeechStatusChange(
                    mapped,
                    isReaderOpen: speech.isReaderOpen,
                    isBackgrounded: scenePhase == .background,
                    for: work,
                    playbackRate: ReaderSpeechPreferences.rateMultiplier,
                    now: Date()
                )
            }
            .onAppear {
                // Read Aloud can still be going from this work's other copy. Its places
                // aren't in this one, so it can't carry on under this reader.
                speech.endSession(workID: work.id, unlessReading: copy)
                speech.readerDidOpen(workID: work.id)
                if book.phase == .ready {
                    attachSpeechToReadyBook()
                }
                ReadingLogService.handleReaderOpen(
                    for: work,
                    isSpeechPlaying: speech.status == .playing,
                    isSpeechStopped: speech.status == .stopped || speech.status == .unavailable,
                    playbackRate: ReaderSpeechPreferences.rateMultiplier,
                    now: Date()
                )
                WorkLifecycle.keepIfKeepingWorksYouRead(work, in: modelContext)
                WorkLifecycle.releaseHeldCopy(work)
                // Rotation Lock is a saved reader setting: pin again on the way in.
                orientationLock.readerDidOpen(owner: orientationLockOwner)
            }
            .onChange(of: scenePhase) { _, phase in
                // Force-quit safety: flush when leaving the foreground so a
                // debounced window can't lose the last settle.
                // - `.background`: full shelf stamp (Continue Reading).
                // - `.inactive` (Control Center / app switcher): position only —
                //   avoid rewriting lastReadDate on every transient inactive flip.
                switch phase {
                case .background:
                    flushProgress(shelfStamp: true)
                    if speech.status != .playing {
                        ReadingLogService.pauseSession(for: work, now: Date())
                    }
                case .inactive:
                    flushProgress(shelfStamp: false)
                case .active:
                    ReadingLogService.resumeSession(for: work, now: Date())
                default:
                    break
                }
            }
            .onDisappear {
                recoveryTask?.cancel()
                recoveryTask = nil
                book.cancelPageBoxRemeasure()
                // Safety net: `isScrubbing` gates the debounced progress write,
                // so a drag that never delivers `onEditingChanged(false)` (view
                // torn down mid-gesture, slider disabled mid-drag) would leave
                // it latched and silently stop persisting progress for the rest
                // of the session. Releasing it here costs nothing when the flag
                // is already clear, which is the normal case.
                book.isScrubbing = false
                isEditingSlider = false
                speechSeekHolding = false
                speechSeekWasPlaying = false
                // Flush the exact final position so resume lands precisely, even if the
                // last scroll's debounce window hadn't elapsed before we left.
                flushProgress(shelfStamp: true)
                let canFreeEPUB = ReaderSpeechSessionPolicy.canFreeEPUB(
                    workID: work.id,
                    sessionActive: speech.isSessionActive,
                    sessionWorkID: speech.sessionWorkID
                )
                let leaveAction = speech.readerDidClose(workID: work.id)
                ReadingLogService.handleReaderClose(
                    for: work,
                    detachListening: leaveAction == .detach,
                    isSpeechPlaying: speech.status == .playing,
                    playbackRate: ReaderSpeechPreferences.rateMultiplier,
                    now: Date()
                )
                // An active detached session retains this Publication. Keep its
                // source EPUB until Stop/session end releases the publication.
                if canFreeEPUB, progressPersistence.allowsWrite(to: work) {
                    WorkLifecycle.freeEPUBIfFinished(work, in: modelContext)
                }
                try? modelContext.save()
                if progressPersistence.allowsWrite(to: work) {
                    scheduleFolderSyncOnReaderClose()
                }
                // Shelves catch up with an HTML copy's last place once the reader closes.
                if copy == .html { AO3HTMLLibraryActivity.shared.noteChange() }
                // The lock is the reader's, not the app's — never leave the rest
                // of the app pinned to whatever orientation reading ended in. The
                // setting itself stays on for the next book (BUG-13).
                orientationLock.release(owner: orientationLockOwner)
                if AppRouter.readerClearsSharedPanel(
                    router.panel,
                    ownsPanel: AppRouter.readerOwnsSharedPanel(
                        landingCoversReader: readerPanelSuppressed
                    )
                ) {
                    router.panel = .none
                }
            }
    }

    private func attachSpeechToReadyBook() {
        // Seed slider from initialLocator-backed readingPosition before the
        // first visual JS report can briefly claim last page.
        if !book.isLocatorIngestionBlocked {
            syncSliderFromPosition(book.readingPosition)
        }
        refreshHighlightDecorations()
        // Tap a highlight on the page → colour / note / delete editor.
        book.observeHighlightTaps { id in
            openHighlight(id: id)
        }
        speech.prepare(
            publication: book.publication,
            workID: work.id,
            title: work.title,
            author: work.author,
            totalPositions: book.positionsByReadingOrder.reduce(0) { $0 + $1.count },
            sections: book.sections,
            chapterStartLocators: book.positionsByReadingOrder.map(\.first),
            remote: remote
        )
        #if DEBUG
        if DebugLaunchRoute.takeSheet("readercaughtup") {
            // Demo works carry no AO3 URL; give this one an id so the AO3 actions show.
            if ao3WorkID == nil { work.sourceURL = "https://archiveofourown.org/works/9000001" }
            if work.chapters.isEmpty || work.isComplete { work.chapters = "12/?"; work.isComplete = false }
            // Outside the guard above: the demo store persists, so a second launch skips it.
            work.isFinished = false
            book.goToPublicationEndForDebug()
        }
        if DebugLaunchRoute.takeSheet("readerchapterend")
            || DebugLaunchRoute.takeSheet("readerchapterendnote") {
            book.goToFirstChapterEndForDebug()
        }
        if DebugLaunchRoute.takeSheet("readerfind") {
            router.panel = .readerFind
        }
        #endif
        // Keep the page with the voice as it moves between utterances.
        // Blocked during dismiss freeze / successful-exit latch so TTS
        // cannot seek the navigator (or corrupt the flushed locator).
        speech.attachReader(
            workID: work.id,
            onAdvance: { locator in
                // Dismiss freeze/exit latch, and hold-to-seek — never fight
                // the user (or corrupt a committed exit flush) by page-follow.
                // Locator seek, not goForward: one move, never an animated
                // turn, so a sentence already on screen does not turn again.
                guard !book.isLocatorIngestionBlocked, !speechSeekHolding else { return }
                if let string = locator.persistenceString {
                    initialPositionPersistence.observeSettledLocator(string)
                }
                ReadingLogService.noteActivity(for: work)
                book.goForSpeech(to: locator)
            },
            // The rest of an utterance is a few lines on: it can be on the next page,
            // but in scroll it is already on screen, and a seek would move it.
            onStretch: { locator in
                guard book.isPagedReadingMode, !book.isLocatorIngestionBlocked, !speechSeekHolding else { return }
                book.goForSpeech(to: locator)
            },
            onSpokenRange: { locator in book.applySpeechDecoration(at: locator) },
            onSessionEnded: { book.applySpeechDecoration(at: nil) },
            onChapterSkipCommitted: { playSpeechChapterHaptic() },
            // Lock Screen / Island previous-next track = chapter skip (mini player).
            onSkipPrevious: { handleSpeechSkipBack() },
            onSkipNext: { handleSpeechSkipForward() }
        )
    }

    /// Ends speech and collapses the mini-player strip. Shared by the fan-menu
    /// waveform control (when active) and the mini player's stop button.
    /// A detached Stop releases the publication too; an open reader keeps its
    /// prepared engine so Read Aloud can start again without reopening the EPUB.
    private func stopReadingAloud() {
        speech.stop()
    }

    /// Fan-menu waveform: start from the current page when idle; otherwise the
    /// same full stop as the mini player (not pause).
    ///
    /// Must key off `isSessionActive` (playing/paused), not `status != .stopped`.
    private func toggleReadingAloud() {
        // A start still preparing its first audio counts: the second tap cancels it.
        if speech.isSessionActive || speech.isStartPending {
            stopReadingAloud()
        } else {
            // An Update that replaced the saved copy took the voice's book away. The one on
            // screen is still whole.
            if copy == .html, !speech.isPrepared { attachSpeechToReadyBook() }
            speech.toggle(from: book.currentLocator, pageText: book.pageText)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch book.phase {
        case .loading:
            // Opaque page skeleton so the Library toolbar/menu can't show through
            // during the push transition, and so opening matches the rest of the app.
            ReaderPageSkeletonFill(background: readerPageColors.background)
        case .failed:
            failedToOpenView
        case .ready:
            if let navigator = book.navigator {
                // Navigator must be in the hierarchy to load spreads, but Readium
                // draws a centered UIActivityIndicator until the first WebView
                // paints. Keep the same page skeleton on top until
                // `hasPresentedFirstPage` so the user never sees that spinner
                // after the destination/open skeleton handoff.
                ZStack {
                    ReadiumNavigatorContainer(
                        controller: navigator,
                        readingMode: readingMode,
                        dismissSurface: dismissSurface,
                        reduceMotion: reduceMotion,
                        onDismissInteractionActiveChange: handleDismissInteractionActiveChange,
                        onDismissDragEnded: handleDismissDragEnded,
                        onHighlight: { createAnnotationFromSelection(withNote: false) },
                        onAddNote: { createAnnotationFromSelection(withNote: true) },
                        onFixPronunciation: { beginPronunciationCorrection() },
                        onEndSwipe: endSwipe
                    )
                    .ignoresSafeArea()
                    // Keep the cutout outside the navigator's visible viewport, including
                    // while a scrolling spread moves past its own content inset.
                    .padding(.top, book.pageBoxCutoutTop)
                    // Scrolling content can move past its inset. Keep the tab and player
                    // outside the viewport so its trailing edge is always readable.
                    .padding(.bottom, readingMode == .scroll ? book.pageFooterHeight : 0)
                    // The open fan is modal (T-647). On the container: nothing inside is hidden to undo.
                    .accessibilityHidden(fanMenuOpen || book.endCard.presented != nil)
                    if !book.hasPresentedFirstPage {
                        ReaderPageSkeletonFill(background: readerPageColors.background)
                            .transition(ReaderOpeningFade.cover)
                    }
                }
                .animation(ReaderOpeningFade.animation(reduceMotion: reduceMotion), value: book.hasPresentedFirstPage)
            } else {
                // Keep a full-size host even if the navigator is momentarily nil
                // so chrome overlays never re-collapse to a zero-size anchor.
                ReaderPageSkeletonFill(background: readerPageColors.background)
            }
        }
    }

    /// Failed-to-open state (`States-Error`): keeps a visible Close button, plain
    /// copy, and only the recovery actions backed by an existing code path.
    private var failedToOpenView: some View {
        let canRebuild = WorkReconversion.candidate(for: work) != nil
        return GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 10) {
                    Image(systemName: "book.closed")
                        .font(.system(size: 48, weight: .light))
                        .foregroundStyle(.secondaryInk)
                        .accessibilityHidden(true)

                    Text(ReaderOpenFailureCopy.heading)
                        .font(.title2.bold())
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)

                    Text(ReaderOpenFailureCopy.message)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryInk)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if let recoveryError {
                        Text(recoveryError)
                            .font(.footnote)
                            .foregroundStyle(readerTheme.errorColor)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 2)
                    }

                    if canRebuild {
                        failedPrimaryActionButton(
                            title: isRecoveringBook ? "Rebuilding…" : ReaderOpenFailureCopy.rebuildTitle,
                            action: startRebuildFromError
                        )
                        .padding(.top, 10)
                    }

                    Button {
                        showingBugReport = true
                    } label: {
                        Text(ReaderOpenFailureCopy.detailsAndReportTitle)
                            .font(.footnote)
                            .foregroundStyle(.secondaryInk)
                    }
                    .buttonStyle(.plain)
                    .minimumHitTarget()
                    .padding(.top, 10)
                }
                .padding(.horizontal, 32)
                .padding(.top, book.pageBoxChromeSafeTop + 60)
                .padding(.bottom, max(book.pageBoxChromeSafeBottom, 24))
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(readerPageColors.background)
        .overlay(alignment: .topLeading) {
            Group {
                if chromeLayout == .standard {
                    ReaderChromeCloseButton(action: dismissReader)
                } else {
                    ReaderDuoCloseButton(diameter: 44, action: dismissReader)
                }
            }
            .padding(.top, book.pageBoxChromeSafeTop)
            .padding(.leading, ReaderChromeTopBar.edgeInset)
        }
        .environment(\.colorScheme, readerPageColors.colorScheme)
    }

    private func failedPrimaryActionButton(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isRecoveringBook {
                    ProgressView()
                        .tint(ThemeManager.label(on: accentFill))
                }
                Text(title)
                    .font(.callout.weight(.semibold))
            }
            .foregroundStyle(ThemeManager.label(on: accentFill))
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(minHeight: 46)
            .background(accentFill, in: SubjectMetrics.controlShape(dynamicTypeSize))
        }
        .buttonStyle(.plain)
        .disabled(isRecoveringBook)
        .minimumHitTarget()
    }

    private func startRebuildFromError() {
        guard privacy.allows(privacyTarget) else { return }
        guard !isRecoveringBook else { return }
        recoveryTask?.cancel()
        isRecoveringBook = true
        recoveryError = nil
        recoveryTask = Task {
            defer { isRecoveringBook = false }
            guard work.modelContext != nil else { return }
            do {
                try await WorkReconversion.reconvert(work, in: modelContext)
                guard !Task.isCancelled, work.modelContext != nil else { return }
                await openBook()
            } catch is CancellationError {
                return
            } catch {
                recoveryError = UserFacingError.message(for: error)
            }
        }
    }

    private func handleDismissInteractionActiveChange(_ active: Bool) {
        // Successful exit keeps the gate latched until the book is deallocated.
        if !active && (isDismissingByDrag || book.isDismissExitLatched) { return }
        book.setDismissInteractionActive(active)
    }

    private func handleDismissDragEnded(_ shouldDismiss: Bool, unfreeze: @escaping () -> Void) {
        guard !isDismissingByDrag else { return }
        if shouldDismiss {
            // Lock the peel transform *before* flush/latch. Those touch
            // @State/@Observable and rebuild the peel host; without the lock the
            // card snaps to identity (bounce up), re-applies finger offset
            // (comes down), then flies off.
            dismissSurface.lockTransformForExit()
            // Flush *before* latching so live (still freeze-stable) locator is
            // recorded once; subsequent flushes skip re-record.
            flushProgress(shelfStamp: true)
            isDismissingByDrag = true
            book.latchDismissExit()
            // Leave page freeze in place until view teardown — never call
            // `unfreeze` on the success path (would re-enable ingestion mid-exit).
            if reduceMotion {
                dismissSurface.endCardSnapshot()
                dismissSurface.reset(reduceMotion: true)
                dismissReader()
                return
            }
            // Fly the card snapshot off-screen, then pop.
            dismissSurface.animate(
                to: 1400,
                reduceMotion: false,
                duration: 0.22,
                spring: false
            ) {
                self.dismissSurface.endCardSnapshot()
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { self.dismissReader() }
            }
            return
        }
        // Cancel: spring snapshot back, restore live card, unfreeze WebKit.
        if dismissSurface.offset != 0 {
            dismissSurface.animate(
                to: 0,
                reduceMotion: reduceMotion,
                duration: 0.38,
                spring: true
            ) {
                self.dismissSurface.endCardSnapshot()
                unfreeze()
            }
        } else {
            dismissSurface.endCardSnapshot()
            unfreeze()
        }
    }

    // MARK: In-book annotations

    /// One word the reader asked to correct, plus whatever override it already
    /// has so the editor opens pre-filled rather than blank.
    struct PronunciationTarget: Identifiable, Equatable {
        let word: String
        let existing: String
        var id: String { word }
    }

    /// Opens the pronunciation editor on the current selection.
    ///
    /// Takes the FIRST word of the selection: the store is keyed per word, and
    /// a reader who sweeps a whole name plus trailing punctuation should still
    /// land on something the phonemizer will look up. Spelling is preserved
    /// exactly, because FluidAudio consults a case-sensitive lexicon first.
    private func beginPronunciationCorrection() {
        guard let raw = book.currentSelection?.locator.text.highlight else { return }
        let word = raw
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map { $0.trimmingCharacters(in: CharacterSet.alphanumerics.union(
                CharacterSet(charactersIn: "'-")).inverted) } ?? ""
        guard !word.isEmpty else { return }
        correctingPronunciation = PronunciationTarget(
            word: word,
            existing: KokoroPronunciationStore().overrides()[word] ?? ""
        )
    }

    /// Creates a highlight from the reader's current text selection, optionally
    /// opening the note editor straight afterwards.
    ///
    /// Re-highlighting the same passage with **Highlight** compares the
    /// currently-picked colour against the existing mark's (ANN-2, product
    /// decision 2026-07-28): the *same* colour again toggles it off, same as
    /// tapping your own highlighter twice; a *different* colour recolours it
    /// in place instead of stacking a second mark over the same words.
    /// **Add Note** on an existing mark opens its editor either way.
    ///
    /// New marks use the last-picked colour, then surface the floating colour
    /// bar so the reader can refine without a second trip through the editor.
    ///
    /// The anchor is the selection's own `Locator` — it carries the CFI//text
    /// range Readium needs to redraw the highlight over the exact words — and
    /// `text.highlight` is stored alongside it as the passage snapshot.
    private func createAnnotationFromSelection(withNote: Bool) {
        guard privacy.allows(privacyTarget) else { return }
        guard let selection = book.currentSelection,
              let locatorString = selection.locator.persistenceString
        else { return }

        if let existing = existingHighlight(matching: selection.locator) {
            book.clearSelection()
            if withNote {
                colorBarAnnotationID = nil
                editingNote = existing
            } else if ReadingAnnotationColorStorage.normalizedRaw(existing.colorRaw)
                        == ReadingAnnotationColor.lastUsedRaw {
                colorBarAnnotationID = nil
                deleteAnnotation(existing)
            } else {
                applyHighlightColorRaw(ReadingAnnotationColor.lastUsedRaw, to: existing)
            }
            return
        }

        let colorRaw = ReadingAnnotationColor.lastUsedRaw
        let spineIndex = (book.readingPosition?.chapter ?? 1) - 1
        let annotation = ReadingAnnotation(
            work: work,
            kind: .highlight,
            locatorString: locatorString,
            selectedText: selection.locator.text.highlight ?? "",
            color: ReadingAnnotationColor(rawValue: colorRaw) ?? .yellow,
            progression: selection.locator.locations.totalProgression ?? 0,
            spineIndex: spineIndex,
            chapterTitle: chapterTitle(forSpineIndex: spineIndex)
        )
        // The initializer only stores a preset. A well colour has to be written
        // onto `colorRaw` afterwards or the new mark comes out yellow.
        annotation.colorRaw = colorRaw
        modelContext.insert(annotation)
        try? modelContext.save()
        FolderSyncService.markDirty()

        book.clearSelection()
        refreshHighlightDecorations()
        if withNote {
            colorBarAnnotationID = nil
            editingNote = annotation
        } else {
            // Immediate colour refine — the system menu can't host a picker.
            colorBarAnnotationID = annotation.id
        }
    }

    private func applyHighlightColorRaw(_ raw: String, to annotation: ReadingAnnotation) {
        guard privacy.allows(privacyTarget) else { return }
        let colorRaw = ReadingAnnotationColorStorage.normalizedRaw(raw)
        guard annotation.colorRaw != colorRaw else {
            colorBarAnnotationID = nil
            return
        }
        annotation.colorRaw = colorRaw
        annotation.markModified()
        ReadingAnnotationColor.lastUsedRaw = colorRaw
        try? modelContext.save()
        FolderSyncService.markDirty()
        refreshHighlightDecorations()
        // One tap applies and dismisses — refining again is a tap on the mark.
        colorBarAnnotationID = nil
    }

    /// The live highlight that covers this selection, if any.
    /// Match is **locator-string equality only** (see `ReadingAnnotationMatching`), or for
    /// a mark found again in this copy, the same words in the same place.
    private func existingHighlight(matching locator: Locator) -> ReadingAnnotation? {
        guard let selectionLocator = locator.persistenceString, !selectionLocator.isEmpty
        else { return nil }

        return annotations
            .filter { $0.kind == .highlight }
            .first { annotation in
                if let placed = placedMarks[annotation.id], placed.showsMark,
                   let place = placed.locator.persistenceString,
                   ReaderMarkPlacer.isSamePassage(place, selectionLocator) { return true }
                return ReadiumReaderPersistence.isSameHighlightPassage(
                    stored: annotation.locatorString,
                    selection: selectionLocator
                )
            }
    }

    /// Redraws every highlight for this work over the page. Called after any
    /// change to the set, and once the book is ready (a highlight made in a
    /// previous session has to be drawn on open, not just when created).
    private func refreshHighlightDecorations() {
        let decorations: [Decoration] = annotations
            .filter { $0.kind == .highlight }
            .compactMap { annotation in
                guard showsMark(annotation), let locator = locator(for: annotation) else { return nil }
                let tint = UIColor(annotation.displayTint)
                // Underline is a rule, not a fill — match the palette swatch.
                // A well colour is always a fill; it has no underline case.
                let style: Decoration.Style = annotation.customColorHex == nil && annotation.color == .underline
                    ? .underline(tint: tint)
                    : .highlight(tint: tint)
                return Decoration(
                    id: annotation.id.uuidString,
                    locator: locator,
                    style: style
                )
            }
        book.applyHighlightDecorations(decorations)
    }

    /// Adds a bookmark at the current page, or removes the one already there.
    /// Deletion records a `.readingAnnotation` tombstone so a restore from an
    /// older archive can't resurrect it (see the merge rules in
    /// `docs/DATA_AND_PERSISTENCE_INVARIANTS.md`).
    private func toggleBookmarkAtCurrentPosition() {
        guard privacy.allows(privacyTarget) else { return }
        if let existing = bookmarkAtCurrentPosition {
            // Signed, as every other deletion is: an unsigned tombstone is dropped by
            // the other device (`TombstoneSigning.shouldAdopt`), so this one told
            // nobody (audit A12-2).
            ReadiumReaderPersistence.deleteAnnotation(existing, in: modelContext)
            try? modelContext.save()
            FolderSyncService.markDirty()
        } else if let locator = book.currentLocator {
            addBookmark(at: locator)
        }
    }

    /// `book.sections`' spine index for a locator's resource, matched by href.
    ///
    /// All three index spaces here are the same length — `ReaderSectionBuilder`
    /// emits one `ReaderSection` per spine href, and Readium builds
    /// `positionsByReadingOrder` as `readingOrder.map { ... ?? [] }`, keeping
    /// empty entries. The reason to prefer href is not length, it's *derivation*:
    /// `readingPosition.chapter` resolves the chapter by scanning global
    /// position ranges, so it only answers for locators that carry a
    /// `locations.position`. Search results don't (Readium's search service
    /// emits progression only), and neither does a locator mid-navigation — for
    /// those it silently falls through to a different answer than href matching
    /// gives. Since `ReaderSearchGrouping` buckets results by href, deriving the
    /// reader's own index any other way let the two disagree, which is why
    /// "This Chapter" didn't reliably pin first.
    private func spineIndex(for locator: Locator) -> Int? {
        let key = ReaderSectionBuilder.hrefKey(locator.href.string)
        return book.sections.first { ReaderSectionBuilder.hrefKey($0.href) == key }?.spineIndex
    }

    /// The chapter a locator is in, for the reading log's time per chapter (D7): its spine index
    /// and AO3 story chapter, matched by href like `spineIndex(for:)`.
    private func readingLogChapter(for locator: Locator) -> ReadingLogService.ChapterPosition? {
        // Normalized hrefs are indexed once per section list (keyed by its generation, so a revised
        // copy with the same section count rebuilds), not walked on every locator update.
        if chapterLookup.generation != book.sectionsGeneration {
            chapterLookup.generation = book.sectionsGeneration
            chapterLookup.positions = Dictionary(
                book.sections.map {
                    (ReaderSectionBuilder.hrefKey($0.href),
                     ReadingLogService.ChapterPosition(spineIndex: $0.spineIndex, storyChapter: $0.storyChapterIndex))
                },
                uniquingKeysWith: { first, _ in first }
            )
        }
        return chapterLookup.positions[ReaderSectionBuilder.hrefKey(locator.href.string)]
    }

    /// The reader's live chapter, on the same `sections`-href basis as
    /// `spineIndex(for:)` — see its doc comment for why that matters.
    private var currentSpineIndex: Int? {
        book.currentLocator.flatMap(spineIndex(for:))
    }

    /// Adds a bookmark at an arbitrary locator (e.g. a Find in Work result),
    /// unlike `toggleBookmarkAtCurrentPosition` which only ever targets the
    /// reader's live position.
    /// Returns the bookmark now at this spot — the newly created one, or the
    /// existing one when there already was a bookmark there — so callers that
    /// need to act on it (Contents' **Add Note**, which opens the editor on it)
    /// don't have to re-find it and can't accidentally create a second.
    @discardableResult
    private func addBookmark(at locator: Locator) -> ReadingAnnotation? {
        let locator = resolvedPositionLocator(for: locator)
        guard let locatorString = locator.persistenceString else { return nil }
        // Don't stack a second bookmark on a spot that already has one. Matched
        // on `position` (not the whole locator string) for the same reason
        // `bookmarkAtCurrentPosition` does: a search-result locator and a
        // live-reading locator for the same page carry different progression
        // and text, so string equality would see two distinct marks where the
        // reader sees one page.
        // An HTML copy's bookmarks are numbered where they are now, so this one is too.
        let numberedHere = copy == .html ? numbered(locator, onPage: spineIndex(for: locator)) : nil
        if let position = (numberedHere ?? locator).locations.position,
           let existing = bookmarkAnnotations.first(where: {
               self.locator(for: $0)?.locations.position == position
           }) {
            return existing
        }
        let spineIndex = spineIndex(for: locator) ?? 0
        let bookmark = ReadingAnnotation(
            work: work,
            kind: .bookmark,
            locatorString: locatorString,
            progression: locator.locations.totalProgression ?? 0,
            spineIndex: spineIndex,
            chapterTitle: chapterTitle(forSpineIndex: spineIndex)
        )
        modelContext.insert(bookmark)
        try? modelContext.save()
        FolderSyncService.markDirty()
        return bookmark
    }

    /// Backfills `locations.position` when it's missing, so bookmarks created
    /// away from the live navigator still participate in `bookmarkAtCurrentPosition`'s
    /// position-based matching. Readium's search service returns locators with
    /// `progression` but not `position` (that's a separate `PositionsService`
    /// cross-reference the search index doesn't do) — storing one of those
    /// as-is meant a Find in Work bookmark could never be recognized as
    /// "already bookmarked" by the regular bookmark button, silently allowing
    /// a duplicate at the same spot. Finds the closest position-list entry in
    /// the same chapter by progression and borrows its `position`, leaving
    /// every other field (href, progression, text) untouched.
    private func resolvedPositionLocator(for locator: Locator) -> Locator {
        guard locator.locations.position == nil,
              let progression = locator.locations.progression,
              let spineIndex = spineIndex(for: locator),
              book.positionsByReadingOrder.indices.contains(spineIndex)
        else { return locator }
        let candidates = book.positionsByReadingOrder[spineIndex]
        guard let nearest = candidates.min(by: {
            abs(($0.locations.progression ?? 0) - progression) < abs(($1.locations.progression ?? 0) - progression)
        }), let resolvedPosition = nearest.locations.position else { return locator }
        return locator.copy(locations: { $0.position = resolvedPosition })
    }

    /// The section title to stamp on a new annotation, so its list row reads
    /// well even before the book's sections are loaded.
    private func chapterTitle(forSpineIndex index: Int) -> String {
        guard book.sections.indices.contains(index) else { return "" }
        return book.sections[index].title
    }

    /// Jumps to an annotation's anchor and closes the sheet. Highlights also
    /// open the note/colour/delete editor so a bare mark is editable in place.
    private func goToAnnotation(_ annotation: ReadingAnnotation) {
        router.panel = .none
        guard let locator = locator(for: annotation) else {
            // Without the editor, which would cover this.
            toastCenter?.showNotice(needsPlacing(annotation) && soughtMarks[annotation.id] == nil
                ? "Kudos is still finding your marks in this copy. Try again in a moment."
                : "Kudos couldn't find that place in this copy of the work.")
            return
        }
        book.go(to: locator)
        if annotation.kind == .highlight {
            editingNote = annotation
        }
    }

    private func deleteAnnotation(_ annotation: ReadingAnnotation) {
        guard privacy.allows(privacyTarget) else { return }
        if editingNote?.id == annotation.id {
            editingNote = nil
        }
        if colorBarAnnotationID == annotation.id {
            colorBarAnnotationID = nil
        }
        // Signed: see `toggleBookmarkAtCurrentPosition` (audit A12-2).
        ReadiumReaderPersistence.deleteAnnotation(annotation, in: modelContext)
        try? modelContext.save()
        FolderSyncService.markDirty()
        refreshHighlightDecorations()
    }

    /// Opens the editor for a highlight the reader tapped on the page.
    private func openHighlight(id decorationID: String) {
        guard let annotation = annotations.first(where: {
            $0.kind == .highlight && $0.id.uuidString == decorationID
        }) else { return }
        editingNote = annotation
    }

    /// Submits mapped preferences and keeps page-box inputs in step with Customize:
    /// - **Text size / line height** → `renderedLineHeightPoints` + forced spread
    ///   content-inset refresh so whole-line snap is not stale.
    /// - **Page margin** → Readium horizontal `pageMargins` (vertical box uses
    ///   frozen safe area only; margin is not subtracted from safe top/bottom).
    private func applyReaderPreferences() {
        book.renderedLineHeightPoints = textStyle.fontSizePt * textStyle.lineHeight
        book.renderedPageMarginPoints = max(0, textStyle.margin)
        let changed = book.submit(preferences)
        // Page turn is an EPUB preference (`pageTransition`) and also the
        // adapter's animated flag. Submit carries the style. Refresh keeps
        // edge taps in step when only the flag changes (Reduce Motion, or
        // leaving paged mode).
        book.refreshPageTurnAnimation()
        guard changed else { return }
        // Typography submit updates CSS but may not re-run spread updateContentInset.
        book.forcePageBoxContentInsetRefresh()
        // Font/columns/mode/margin change swipe pageCount — remeasure instead of sticky Y.
        book.clearVisualPageMetrics()
        book.schedulePageBarRemeasure()
    }

    private func dismissReader() {
        recoveryTask?.cancel()
        // Close button / edge swipe: kill TTS page-follow, flush the live locator
        // once, then latch so `onDisappear`'s second flush cannot re-record a
        // speech- or teardown-corrupted position. Swipe-down already flushed +
        // latched before fly-off; latch is idempotent.
        speech.onAdvance = nil
        if !book.isDismissExitLatched {
            flushProgress(shelfStamp: true)
            book.latchDismissExit()
            isDismissingByDrag = true
        } else {
            // Already committed on peel success — shelf stamp only if needed.
            flushProgress(shelfStamp: true)
        }
        dismiss()
    }

    /// Flush point (dismiss / background / disappear): persist the latest locator
    /// when it differs from disk, once a chapter-targeted open has actually moved.
    /// Prefers the confirmed speech locator when an async speech jump has not
    /// settled (and no later user navigation superseded it). Bypasses the debounce
    /// window — an eligible flush must never be dropped.
    private func flushProgress(shelfStamp: Bool) {
        guard progressPersistence.hasSession else {
            progressPersistence.cancelTrailingWrite()
            return
        }
        // After exit has committed (swipe peel or close/edge), never re-record a
        // live locator — freeze release / late TTS can still mutate `currentLocator`
        // while the view is tearing down.
        let exitCommitted = isDismissingByDrag || book.isDismissExitLatched
        let wrote = ReadiumReaderPersistence.flushProgress(
            liveLocator: book.locatorForProgressFlush,
            work: work,
            sections: book.sections,
            progressPersistence: progressPersistence,
            allowsPersistence: initialPositionPersistence.allowsPersistence,
            exitCommitted: exitCommitted,
            shelfStamp: shelfStamp,
            in: modelContext
        )
        if wrote {
            FolderSyncService.markDirty()
        }
    }

    /// Reader close is a natural batch point for reading progress, so it gets a
    /// near-immediate sync-up rather than waiting out the normal debounce window —
    /// but it must never block dismissal, so this fires a detached, best-effort Task.
    private func scheduleFolderSyncOnReaderClose() {
        FolderSyncService.markDirty()
        guard FolderSyncService.snapshot().isConnected, FolderSyncService.snapshot().autoSyncEnabled else { return }
        let context = modelContext
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            _ = try? await FolderSyncService.syncUp(in: context)
        }
    }

    // MARK: Chrome

    /// Page + floating chrome as one surface, so drag-to-dismiss moves the whole
    /// reader (not only the EPUB text) — Apple Books card behaviour.
    ///
    /// Host must always fill the screen: while `.loading` (and until the first
    /// spread paints), `content` is a themed page skeleton so Library chrome
    /// and Readium's own activity indicator never flash mid-screen.
    /// Sheets / lifecycle modifiers stay *outside* this tree so they are not
    /// scaled/offset with the card.
    private var dismissableReaderCard: some View {
        // UIKit host owns the peel transform for page + chrome as one unit.
        ReaderDismissPeelHost(
            surface: dismissSurface, reduceMotion: reduceMotion,
            onGeometryChange: { book.updatePageBoxGeometry(size: $0, safeInsets: $1, regions: $2) }
        ) {
            let endCardOnScreen = book.endCard.presented != nil && allowsEndCard
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .blur(radius: endCardOnScreen && !reduceTransparency ? 3 : 0)
                .opacity(endCardOnScreen && !reduceTransparency ? 0.78 : 1)
                .allowsHitTesting(!endCardOnScreen)
                .overlay(alignment: .top) { cutoutTapStrip }
                .overlay { endCardBackdrop }
                .onChange(of: allowsEndCard, initial: true) { _, allowed in
                    book.endCardAllowed = allowed
                    book.endCard.applyAllowsCard(allowed)
                }
                .animation(unlessReduced: .easeOut(duration: 0.2), value: book.endCard.presented)
                .onChange(of: tabLineHeight, initial: true) { _, height in
                    book.setEndTabHeight(dynamicTypeSize.isAccessibilitySize ? max(44, ceil(height * 3)) : 44)
                }
                // Each chrome layer sizes to its own content (no infinite-frame
                // hit-test area), so taps between controls still reach the page.
                // Sorted first so VoiceOver reads Close, then the fan's More, then the bottom bar.
                .overlay(alignment: .top) {
                    if chromeLayout == .standard {
                        topBarLayer.accessibilitySortPriority(2)
                    }
                }
                // Bottom stack: colour bar + position card / decoupled mini player.
                .overlay(alignment: .bottom) {
                    if chromeLayout == .standard {
                        bottomChromeLayer(left: 16, right: 16)
                    }
                }
                // Under the open fan, over the rest of the chrome: a tap outside the fan closes it.
                .overlay {
                    if fanMenuOpen, chromeVisible {
                        ReaderPhoneFanMenu.dismissBackdrop(isOpen: $fanMenuOpen, reduceMotion: reduceMotion)
                    }
                }
                .overlay(alignment: .topTrailing) { phoneFanLayer.accessibilitySortPriority(1) }
                .overlay(alignment: .topTrailing) { fanMenuLayer }
                // Inset text, loading skeleton, and every chrome layer together.
                // The fill stays full-bleed; paged Readium ignores side insets.
                .padding(book.pageBoxGeometry.horizontalInsets(in: layoutDirection))
                // The Duo bars are placed in host points, over the side insets
                // (the rail stands in the system bar's column). Bottom bar sits
                // under the settings scrim so it dims and stays inert while open.
                .overlay(alignment: .bottom) { duoBottomLayer }
                // Over the end card's full-bleed backdrop, under the settings scrim.
                .overlay(alignment: .bottom) {
                    speechBarLayer.padding(book.pageBoxGeometry.horizontalInsets(in: layoutDirection))
                        .accessibilityHidden(fanMenuOpen)
                        // Over the fan's backdrop: inert while it is open, so a tap here closes the fan (T-647).
                        .allowsHitTesting(!fanMenuOpen)
                }
                .overlay {
                    duoSettingsScrimLayer.motion(.grow, value: showsDuoSettingsPanel)
                }
                .onChange(of: showsDuoSettingsPanel) { _, shows in
                    if !shows, router.panel == .none { sheetAnchors.panelClosed() }
                }
                .overlay(alignment: .top) { duoTopLayer }
                .overlay {
                    duoSettingsPanelLayer.motion(.grow, value: showsDuoSettingsPanel)
                }
                .background(readerPageColors.background)
                .coordinateSpace(.named(ReaderSheetAnchors.space))
                .environment(\.readerSheetAnchors, sheetAnchors)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // `host.safeAreaRegions = []` (inside the peel host) only stops the
        // *inner* UIHostingController from handing safe-area insets down to its
        // own SwiftUI content — it has no effect on how the *outer* SwiftUI
        // layout treats `ReaderDismissPeelHost` itself. Without this, SwiftUI
        // still shrinks this representable into the safe sub-rectangle by
        // default, and the manual `pageBoxChromeSafeTop`/`Bottom` chrome padding
        // below then stacks a second inset on top of that — the double top/
        // bottom padding bug. This is the modifier the "peel host zeroes SwiftUI
        // safe regions" comments elsewhere assumed was already in effect.
        .ignoresSafeArea()
        .overlay { ReaderSheetAnchorLayer(anchors: sheetAnchors) }
        .background {
            ReaderFoldProbe(bookPose: $bookPose, tabletopPose: $tabletopPose)
        }
        .background {
            ReaderOcclusionProbe { frames, size in
                book.updateLiveOcclusions(frames, in: size)
            }
        }
    }

    @ViewBuilder
    private var cutoutTapStrip: some View {
        if chromeLayout == .standard, book.hasPresentedFirstPage, !isFailed,
           book.chromeHidden, book.pageBoxCutoutTop > 0 {
            Button(action: book.toggleChrome) {
                SwiftUI.Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: book.pageBoxCutoutTop)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show reader controls")
        }
    }

    private var topBarLayer: some View {
        ReaderChromeFadePresence(isVisible: showsCloseChrome) {
            // Close leaves VoiceOver while the fan is open: the fan is modal (T-645).
            ReaderChromeTopBar(closeVisible: showsCloseChrome && !fanMenuOpen, onClose: dismissReader)
                // Peel host zeroes SwiftUI safe regions — pad from the same frozen
                // window safe area the page box uses. Nothing more: a navigation bar's
                // buttons start on the safe area's edge, and these line up with them.
                .padding(.top, book.pageBoxChromeSafeTop)
                .padding(.bottom, 2)
                .background(readerPageColors.background.ignoresSafeArea(edges: .top))
                .allowsHitTesting(showsCloseChrome)
        }
    }

    /// The iPhone's top-right fan, at the top bar's trailing edge (T-645). It stays mounted across
    /// its fade and unmounts once hidden (T-640) so invisible glass neither snaps (T-562b) nor stays
    /// in the system accessibility tree. It is not mounted while the book first opens
    /// (`mountsPhoneTopActions`, T-637).
    @ViewBuilder
    private var phoneFanLayer: some View {
        if chromeLayout == .standard, book.mountsPhoneTopActions {
            ReaderChromeFadePresence(isVisible: chromeVisible) {
                ReaderPhoneFanMenu(
                    isOpen: $fanMenuOpen,
                    menu: phoneChrome.more(
                        pills: fanPills, shareURL: shareURL, roundActions: fanRoundActions,
                        accentColor: themeManager.effectiveTint,
                        // The end card's Bookmark toggles the page bookmark when there is no AO3 page (`endCard(for:)`).
                        endCardBookmarksPage: ao3WorkID == nil, workDetail: workDetailFromMore,
                        accessibilityHidden: !chromeVisible
                    ),
                    reduceMotion: reduceMotion,
                    availableWidth: phoneFanAvailableWidth
                )
                .padding(.trailing, ReaderChromeTopBar.edgeInset)
                .padding(.top, book.pageBoxChromeSafeTop)
                // A scrolling fan (landscape) stops above Read Aloud's bar, which is drawn over it.
                .padding(.bottom, max(book.pageBoxChromeSafeBottom, book.speechBarHeight) + Self.chromeInset)
                .allowsHitTesting(chromeVisible)
            }
        }
    }

    /// The page box's width inside its side insets, less the top bar's edge inset on each side.
    private var phoneFanAvailableWidth: CGFloat {
        let insets = book.pageBoxGeometry.horizontalInsets(in: layoutDirection)
        let width = book.pageBoxGeometry.size.width - insets.leading - insets.trailing
        return width > 0 ? width - 2 * ReaderChromeTopBar.edgeInset : .infinity
    }

    /// Hosts the Quick Look preview and the rebuild alert, which every layout
    /// needs. The menu button itself sits in the iPhone top bar or the Duo group.
    private var fanMenuLayer: some View {
        Color.clear.frame(width: 1, height: 1)
            // QuickLook renders the archived original in place — a PDF stays a PDF, so
            // the reader can compare the conversion against the source, including the
            // images conversion drops.
            .quickLookPreview(Binding(
                get: { privacy.allows(privacyTarget) ? previewingOriginal : nil },
                set: { previewingOriginal = $0 }
            ))
            .alert(
                "Couldn't Rebuild This Work",
                isPresented: Binding(
                    get: { rebuildError != nil },
                    set: { if !$0 { rebuildError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { rebuildError = nil }
            } message: {
                Text(rebuildError ?? "")
            }
    }

    /// Re-runs conversion from the archived original, in place. Surfaced in the reader
    /// because that is where a reader notices the conversion is wrong.
    @MainActor
    private func rebuildFromOriginal() async {
        do {
            try await WorkReconversion.reconvert(work, in: modelContext)
        } catch {
            rebuildError = error.localizedDescription
        }
    }

    private var rightToLeftBook: Bool { book.navigator?.presentation.readingProgression == .rtl }

    private var allowsEndCard: Bool {
        ReaderEndState.allowsCard(work: work, remote: remote, gate: privacyGate, hideMature: hideMature)
    }

    private func allowsQueuedWork(_ next: SavedWork) -> Bool {
        ReaderEndState.allowsQueuedWork(next, gate: privacyGate, hideMature: hideMature)
    }

    private var endSwipe: (() -> Void)? {
        guard ReaderEndState.consumesForwardTurn(
            boundary: book.endCard.boundary,
            presented: book.endCard.presented,
            chapterCards: chapterCards,
            allowsCard: allowsEndCard,
            hasPresentedFirstPage: book.hasPresentedFirstPage,
            chromeBlocks: hasChromeBlockingOverlay,
            editingSlider: isEditingSlider,
            requireUnpresented: true
        ) else { return nil }
        return { handleEndInput(.forward) }
    }

    private func handleEndInput(_ input: ReaderEndState.Input) {
        guard allowsEndCard, !book.isLocatorIngestionBlocked,
              !isEditingSlider, book.endCard.boundary ?? book.endCard.presented != nil else { return }
        if let index = book.endCard.handle(input, chapterCards: chapterCards) {
            book.go(toSpineIndex: index)
            hideControlsAfterTurn()
        }
    }

    @ViewBuilder
    private var endCardBackdrop: some View {
        if book.endCard.presented != nil, allowsEndCard {
            SwiftUI.Color.black.opacity(reduceTransparency ? 0.35 : 0.001)
                .contentShape(Rectangle())
                .onTapGesture { book.toggleChrome() }
                .gesture(DragGesture().onEnded { drag in
                    let offset = drag.translation
                    if offset.height > max(40, abs(offset.width)) {
                        book.endCard.dismiss()
                    } else if ReaderEndState.isForward(
                        offset, rightToLeft: rightToLeftBook, scrolling: readingMode == .scroll
                    ) {
                        handleEndInput(.forward)
                    }
                })
                .accessibilityHidden(true)
        }
    }

    private func endKind(_ end: ReaderEndState.Boundary) -> ReaderEndState.Kind {
        end.kind(isComplete: endsWork, copyBehind: end == .publication && !endsWork && copyBehindAO3)
    }

    /// Only one slider is visible. The transport row stays in place under any of the three bars.
    private var transportHeight: CGFloat {
        book.showsSpeechBar ? book.speechBarHeight - book.speechSeekHeight : 0
    }

    @ViewBuilder
    private func bottomChromeLayer(left: CGFloat, right: CGFloat) -> some View {
        if privacy.allows(privacyTarget) {
            let bottom = max(book.pageBoxChromeSafeBottom, transportHeight)
            Group {
                if let end = book.endCard.presented, allowsEndCard {
                    let top = book.pageBoxChromeSafeTop + (chromeVisible ? 52 : 0)
                    let gap: CGFloat = dynamicTypeSize.isAccessibilitySize ? 0 : 28
                    ReaderEndPanel(
                        card: endCard(for: end), showsControls: chromeVisible,
                        maxHeight: max(44, book.pageBoxGeometry.size.height - top - bottom - gap),
                        rightToLeft: rightToLeftBook, scrolling: readingMode == .scroll,
                        close: { book.endCard.dismiss() }, toggleControls: book.toggleChrome,
                        forward: { handleEndInput(.forward) }
                    ) {
                        if let summary = positionSummary {
                            positionCardContent(summary: summary, display: .merged(endKind(end)))
                        }
                    }
                    .task(id: end) { await loadChapterNote(for: end) }
                    .padding(.bottom, bottom + gap)
                    .accessibilityHidden(fanMenuOpen || showsDuoSettingsPanel)
                } else {
                    VStack(spacing: 0) {
                        highlightColorBar
                        ReaderChromeFadePresence(isVisible: showsCloseChrome) {
                            positionCard
                                .allowsHitTesting(chromeVisible)
                                .accessibilityHidden(!showsCloseChrome || fanMenuOpen || showsDuoSettingsPanel)
                        }
                        if let boundary = book.endCard.boundary, book.hasPresentedFirstPage, allowsEndCard {
                            ReaderEndTab(heading: endKind(boundary).heading) { handleEndInput(.tab) }
                                .accessibilityHidden(fanMenuOpen || showsDuoSettingsPanel)
                        }
                    }
                    .padding(.bottom, book.endCard.boundary == nil ? bottom + Self.chromeInset
                             : max(bottom, chromeVisible ? 0 : book.speechBarHeight))
                }
            }
            .readerPaperInk(readerPageColors)
            .accentTint(themeManager.effectiveTint, on: themeManager.readerChromeTheme)
            .padding(.leading, layoutDirection == .leftToRight ? left : right)
            .padding(.trailing, layoutDirection == .leftToRight ? right : left)
            .animation(unlessReduced: .easeOut(duration: 0.2), value: book.endCard.presented)
        }
    }

    private func loadChapterNote(for end: ReaderEndState.Boundary) async {
        chapterNote = nil
        guard case let .chapter(chapter) = end, let publication = book.publication else { return }
        let note = await ReadiumPublicationLoader.endNote(in: publication, spineIndex: chapter.spineIndex)
        guard !Task.isCancelled, book.endCard.presented == end, allowsEndCard else { return }
        chapterNote = note.map { (chapter.spineIndex, $0) }
    }

    private func chapterContent(_ boundary: ReaderEndState.Boundary) -> ReaderEndCard.Chapter? {
        guard case let .chapter(end) = boundary, book.sections.indices.contains(end.nextSpineIndex) else { return nil }
        let count = book.sections.storyChapterCount
        let total = SavedWork.totalChapterCount(from: work.chapters) ?? (work.isComplete ? count : nil)
        return ReaderEndCard.Chapter(
            end: end,
            facts: ReaderChapterEndFacts.footer(
                chapter: end.storyChapter, totalChapters: total, postedChapters: work.postedChapterCount
            ),
            nextTitle: ReaderChapterEndFacts.nextChapterTitle(
                number: end.nextStoryChapter, sectionTitle: book.sections[end.nextSpineIndex].title
            ),
            nextTime: ReaderChapterEndFacts.nextChapterTime(
                // An HTML copy's words are counted in its own file.
                chapterWordCounts: copy == .html ? chapterLengths?.words ?? [] : work.chapterWordCounts,
                storyChapterTotal: count,
                nextStoryChapter: end.nextStoryChapter
            ),
            note: chapterNote?.spine == end.spineIndex ? chapterNote?.text : nil
        )
    }

    /// Subscribed state for this work under the current sign-in, or nil when not known.
    private var knownSubscribedState: Bool? {
        guard let ao3WorkID else { return nil }
        return ao3Actions.knownSubscribed(workID: ao3WorkID, generation: auth.sessionGeneration)
    }

    /// The end of this book is the end of the work. Where Update brought an HTML copy with
    /// more chapters than the open book, even a complete work ends as "End of this copy".
    private var endsWork: Bool {
        work.isComplete && !ReaderChapterEndFacts.hasMoreInHTMLCopy(
            work: work, copy: copy, storyChapters: book.sections.filter { $0.kind == .chapter }.count
        )
    }

    /// AO3 has posted more chapters than the open book holds.
    private var copyBehindAO3: Bool {
        ReaderChapterEndFacts.isCopyBehind(
            work: work, copy: copy, storyChapters: book.sections.filter { $0.kind == .chapter }.count
        )
    }

    private var bookmarkContext: BrowseBoardWorkContext {
        BrowseBoardWorkContext(
            title: work.title,
            kicker: work.workFandoms.first,
            fandoms: work.workFandoms,
            metadata: BrowseBoardCopy.bookmarkMeta(
                author: work.author,
                words: work.wordCount > 0 ? work.wordCount : nil,
                chapters: work.chapters
            )
        )
    }

    private func endCard(for end: ReaderEndState.Boundary) -> ReaderEndCard {
        let chapter = chapterContent(end)
        let isBookmarked: Bool = if let ao3WorkID {
            ao3Actions.isBookmarked(workID: ao3WorkID, auth: auth)
        } else {
            bookmarkAtCurrentPosition != nil
        }
        let bookmarkEnabled = ao3WorkID != nil ? !ao3Actions.isWorking : currentReadingPosition != nil
        return ReaderEndCard(
            title: work.title,
            isComplete: endsWork,
            log: endCardLog,
            isFinished: work.isFinished,
            showsAO3Actions: ao3WorkID != nil,
            kudos: kudosPhase,
            kudosEnabled: ao3Actions.kudosEnabled(kudosPhase),
            isBookmarked: isBookmarked,
            bookmarkEnabled: bookmarkEnabled,
            upNext: chapter != nil ? nil : ReaderEndOfWorkFacts.findUpNext(for: work, isEligible: allowsQueuedWork),
            latestChapterLine: work.isComplete || chapter != nil ? nil : ReaderChapterEndFacts.latestChapterLine(
                postedChapters: work.postedChapterCount,
                totalChapters: SavedWork.totalChapterCount(from: work.chapters),
                updated: work.dateUpdated,
                copyBehind: copyBehindAO3
            ),
            copyBehind: chapter == nil && !endsWork && copyBehindAO3,
            offersSubscribe: !work.isComplete,
            isSubscribed: knownSubscribedState == true,
            subscribeEnabled: !ao3Actions.isWorking,
            onSubscribe: {
                guard allowsEndCard, let ao3WorkID, knownSubscribedState != true else { return }
                // Unknown state (a fresh reader, another account) subscribes: AO3 treats that as
                // idempotent, and the answer then becomes known. No fetch happens on appearance.
                ao3Actions.subscribe(workID: ao3WorkID, to: true, auth: auth)
            },
            onKudos: { if allowsEndCard, let ao3WorkID { giveKudos(workID: ao3WorkID) } },
            onComment: {
                guard allowsEndCard, ao3WorkID != nil else { return }
                commentsChapterOverride = chapter?.end.storyChapter
                showingComments = true
            },
            onBookmark: {
                guard allowsEndCard else { return }
                if let ao3WorkID {
                    ao3Actions.startBookmark(workID: ao3WorkID, auth: auth)
                } else {
                    toggleBookmarkAtCurrentPosition()
                }
            },
            onStartNextWork: { next in
                guard allowsEndCard, allowsQueuedWork(next), !next.isPendingDeletion else { return }
                nextWorkDestination = .reader(next)
            },
            chapter: chapter,
            onNextChapter: { index in
                guard chapter?.end.nextSpineIndex == index, end == book.endCard.presented else { return }
                handleEndInput(.forward)
            }
        )
    }

    @ViewBuilder
    private var highlightColorBar: some View {
        if let id = colorBarAnnotationID,
           let annotation = annotations.first(where: { $0.id == id }) {
            ReaderHighlightColorBar(
                selectedRaw: annotation.colorRaw,
                onSelectRaw: { applyHighlightColorRaw($0, to: annotation) },
                onDismiss: { colorBarAnnotationID = nil },
                onEditNote: {
                    colorBarAnnotationID = nil
                    editingNote = annotation
                },
                onDelete: {
                    colorBarAnnotationID = nil
                    deleteAnnotation(annotation)
                    refreshHighlightDecorations()
                }
            )
        }
    }

    /// Read Aloud's bar, for as long as a session runs: controls shown or hidden, it stays
    /// where it is, on the page's own colour, and the page ends above it.
    private func speechBar(left: CGFloat, right: CGFloat) -> some View {
        VStack(spacing: 0) {
            if !chromeVisible, book.endCard.presented == nil, let summary = positionSummary,
               privacy.allows(privacyTarget) {
                positionCardContent(summary: summary, display: .speech)
                    .readerPaperInk(readerPageColors)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { book.setSpeechSeekHeight($0) }
            }
            speechMiniPlayer(tint: themeManager.effectiveTint)
                .frame(height: ReadiumBook.speechBarRowHeight)
        }
            .frame(maxWidth: Self.speechBarMaxWidth)
            .frame(maxWidth: .infinity)
            .padding(.leading, layoutDirection == .leftToRight ? left : right)
            .padding(.trailing, layoutDirection == .leftToRight ? right : left)
            .padding(.bottom, max(0, transportHeight - ReadiumBook.speechBarRowHeight))
            .background(readerPageColors.background)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 0.5)
            }
            .environment(\.colorScheme, readerPageColors.colorScheme)
    }

    /// The controls stay under the thumbs on a wide screen.
    private static let speechBarMaxWidth: CGFloat = 520

    @ViewBuilder
    private var speechBarLayer: some View {
        if speech.isSessionActive {
            Group {
                if chromeLayout == .standard {
                    speechBar(left: Self.chromeInset, right: Self.chromeInset)
                } else {
                    // Where the Duo's position bar stands, clear of the fold; the layer is
                    // inside the page's own side insets.
                    speechBar(
                        left: max(0, duoPlacement.barLeft - book.pageBoxGeometry.safeInsets.left),
                        right: max(0, duoPlacement.barRight - book.pageBoxGeometry.safeInsets.right)
                    )
                }
            }
            .transition(.opacity)
        }
    }

    /// The accent's ink, unless the paper is too close to it: a custom paper can be any
    /// colour, the accent's own included. 3:1 is WCAG's floor for a control's glyph.
    private func speechBarTint(_ tint: SwiftUI.Color) -> SwiftUI.Color {
        let ink = readerTheme.accentInk(for: tint)
        return ink.contrastRatio(on: readerPageColors.background) >= 3 ? ink : readerPageColors.text
    }

    private func speechMiniPlayer(tint: SwiftUI.Color) -> some View {
        ReaderSpeechMiniPlayer(
            controller: speech,
            tint: speechBarTint(tint),
            onStop: { stopReadingAloud() },
            onSkipBack: { handleSpeechSkipBack() },
            onSkipForward: { handleSpeechSkipForward() },
            onSeekHoldStart: { forward in handleSpeechSeekHoldStart(forward: forward) },
            onSeekHoldTick: { forward in handleSpeechSeekHoldTick(forward: forward) },
            onSeekHoldEnd: { handleSpeechSeekHoldEnd() },
            // Empty areas of the bar show chrome, as tapping the page does.
            onBackgroundTap: { book.setChromeHidden(false) },
            onOpenSettings: { openSpeechSettings(from: .speech) }
        )
    }

    /// Position card. While the EPUB is still opening (or before the first locator),
    /// the iPhone shows the title over an empty track (`States-Loading`) and the Duo
    /// bars a glass skeleton, so the bottom chrome occupies its final layout immediately.
    /// The two cross on the page's own opening fade.
    private var positionCard: some View {
        let ready = positionSummary != nil && book.hasPresentedFirstPage
        let duration = ReaderOpeningFade.duration(reduceMotion: reduceMotion)
        let animation = ReaderOpeningFade.animation(reduceMotion: reduceMotion)
        return ZStack(alignment: .bottom) {
            ReaderChromeFadePresence(isVisible: !ready, fadeDuration: duration, animation: animation) {
                openingPositionCard
            }
            .allowsHitTesting(!ready)
            .accessibilityHidden(ready)
            ReaderChromeFadePresence(isVisible: ready, fadeDuration: duration, animation: animation) {
                readyPositionCard
            }
            .accessibilityHidden(!ready)
        }
    }

    @ViewBuilder
    private var openingPositionCard: some View {
        if chromeLayout == .standard {
            ReaderPositionCardOpening(title: work.title)
        } else {
            ReaderPositionCardSkeleton()
        }
    }

    @ViewBuilder
    private var readyPositionCard: some View {
        Group {
            if let summary = positionSummary {
                if dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact {
                    // Long work titles can push the last row under the home indicator.
                    let available = book.pageBoxGeometry.size.height - book.pageBoxChromeSafeTop
                        - book.pageFooterHeight - 60
                    ViewThatFits(in: .vertical) {
                        positionCardContent(summary: summary).fixedSize(horizontal: false, vertical: true)
                        ReaderContentCappedScroll(maxHeight: max(44, available)) {
                            positionCardContent(summary: summary)
                        }
                    }
                    .frame(maxHeight: max(44, available), alignment: .bottom)
                } else {
                    positionCardContent(summary: summary)
                }
            }
        }
    }

    @ViewBuilder
    private func positionCardContent(
        summary: ReaderPositionSummary, display: ReaderPositionCard.Display = .bar
    ) -> some View {
        let tint = themeManager.effectiveTint
        // Always use readingPosition for both page and pageCount so we never mix
        // visual swipe pages (e.g. 95) with Readium ~1 KB chapter positions (e.g. 10).
        // That mixed pair produced "Page 95 of 10" until the next swipe refreshed UI.
        let pos = book.readingPosition
        let pageReady = pos?.pageBarReady == true
        let pageCount = pageReady ? max(1, pos?.pageCount ?? 1) : 1
        let sliderEnabled = pageReady && pageCount > 1
        // Live page under the thumb while scrubbing; otherwise navigator page.
        let displayPage: Int = {
            guard pageReady else { return 1 }
            if isEditingSlider {
                return ReaderChapterScrub.page(sliderValue: sliderValue, pageCount: pageCount)
            }
            return min(pageCount, max(1, pos?.page ?? 1))
        }()
        // Chapter minutes left track the thumb while scrubbing.
        // Visual page units must never be fed to `minutes(forPositions:)` as if
        // they were ~1 KB Readium positions — scale via chapter position count.
        let chapterRemainingMinutes: Int? = {
            guard pageReady else { return nil }
            if isEditingSlider {
                guard let chapterPositions = book.currentChapterPositions,
                      !chapterPositions.isEmpty, pageCount > 0
                else { return nil }
                let remaining = ReaderPageMetrics.chapterRemainingPositions(
                    page: displayPage,
                    pageCount: pageCount,
                    chapterPositionCount: chapterPositions.count
                )
                return ReaderTimeEstimate.minutes(forPositions: remaining)
            }
            if let remaining = book.remainingPositions?.chapter {
                return ReaderTimeEstimate.minutes(forPositions: remaining)
            }
            return nil
        }()
        // Theme tint on page digit + "N min" when scrubbed away from origin.
        let scrubValuesEmphasized = ReaderChapterScrub.isDeviatedFromOrigin(
            sliderValue: sliderValue,
            origin: sliderScrubOrigin,
            pageCount: pageCount
        )
        // Until swipe-scale measure is ready: page=0 signals "Page …" (not 1 of 1).
        let cardPage = pageReady ? displayPage : 0
        let cardPageCount = pageReady ? pageCount : 0
        ReaderPositionCard(
            page: cardPage,
            pageCount: cardPageCount,
            chapterRemainingMinutes: chapterRemainingMinutes,
            workLine: summary.workLine,
            tint: tint,
            sliderValue: scrubBinding,
            sliderEnabled: sliderEnabled,
            scrubOrigin: sliderScrubOrigin,
            scrubValuesEmphasized: scrubValuesEmphasized,
            compact: compactPositionBar(summary),
            actions: phoneChrome.cardActions(layout: chromeLayout, items: duoGroupItems),
            display: display,
            animatesNumericChanges: !suppressCardNumericAnimation,
            onEditingChanged: handleSliderEditingChanged
        )
        // Ticks only while scrubbing (the trigger is nil when not editing).
        .sensoryFeedback(trigger: scrubStop(pageCount: pageCount)) { old, new in
            switch ReaderChapterScrub.tick(from: old, to: new) {
            case .snap: .impact(weight: .medium)
            case .page: .selection
            case nil: nil
            }
        }
    }

    /// The page and snap point under the thumb while scrubbing.
    private func scrubStop(pageCount: Int) -> ReaderChapterScrub.Stop? {
        guard isEditingSlider, pageCount > 0 else { return nil }
        return ReaderChapterScrub.Stop(
            page: ReaderChapterScrub.page(sliderValue: sliderValue, pageCount: pageCount),
            detent: ReaderChapterScrub.detent(at: sliderValue, origin: sliderScrubOrigin, pageCount: pageCount)
        )
    }

    /// Existing reader quick actions retained by the native menu.
    private var fanRoundActions: [ReaderFanRoundAction] {
        var actions: [ReaderFanRoundAction] = []
        if let ao3WorkID {
            let kudos = kudosPhase
            actions.append(ReaderFanRoundAction(
                id: "kudos",
                systemImage: kudos.isFilled ? "heart.fill" : "heart",
                accessibilityLabel: kudos.actionLabel,
                isEnabled: ao3Actions.kudosEnabled(kudos),
                isEmphasized: kudos.isFilled,
                kudos: kudos
            ) {
                giveKudos(workID: ao3WorkID)
            })
        }
        // Converted imports only — an AO3 EPUB has no "original" behind it. Sits in
        // the round row rather than the pill list because the owner wanted it here,
        // and it reads as a peer of Share: both are about the file rather than the
        // reading session.
        //
        // Worth having at all because conversion is lossy — images are dropped, layout
        // is reflowed — so checking the source is how a reader tells a conversion
        // artefact from something the author actually wrote.
        if let original = originalDocumentURL {
            actions.append(ReaderFanRoundAction(
                id: "original",
                systemImage: "doc.text.magnifyingglass",
                accessibilityLabel: "View the original file this work was converted from"
            ) {
                previewingOriginal = original
            })
        }
        // Start when idle; when the mini player is up (playing *or* paused) this
        // is the same `stopReadingAloud()` the mini player's stop button uses —
        // not pause — so the strip dismisses instead of lingering muted.
        // `isSessionActive` (not `status != .stopped`): the raw comparison also
        // matched `.unavailable`, so a publication Readium can't speak got the
        // filled/emphasized "active" look and a "Stop reading aloud" a11y label
        // on a control that was simultaneously disabled below.
        let speechActive = speech.isSessionActive || speech.isStartPending
        actions.append(ReaderFanRoundAction(
            id: "readAloud",
            // Active: a filled waveform in the app colour.
            systemImage: speechActive ? "waveform.circle.fill" : "waveform",
            accessibilityLabel: speechActive ? "Stop reading aloud" : "Read aloud",
            // Needs extractable content; a publication Readium can't tokenise
            // gets a disabled control rather than silent no-op playback.
            // An Update took the voice's book away; the one on screen is still whole
            // (`toggleReadingAloud`).
            isEnabled: speech.isAvailable
                || copy == .html && !speech.isPrepared && book.navigator != nil,
            isEmphasized: speechActive
        ) {
            playReaderToggleHaptic()
            withAnimationUnlessReduced(.snappy(duration: 0.35), reduceMotion: reduceMotion) {
                toggleReadingAloud()
            }
        }
        // Keep settings reachable before playback; the mini-player's waveform
        // only exists after a session starts.
        .withSettingsAction { openSpeechSettings(from: .more) })
        let rotationLocked = orientationLock.isLocked
        actions.append(ReaderFanRoundAction(
            id: "rotationLock",
            // Open padlock while rotation is free, closed once pinned — the SF
            // Symbol for the open variant is `lock.open.rotation`, not
            // `lock.rotation.open`, which silently renders nothing. Pair with
            // `.contentTransition(.symbolEffect(.replace))` on the Image and
            // `withAnimation` here for the Control Center lock morph.
            // Locked also fills the capsule with theme tint + a white glyph so
            // the state is obvious (outline vs closed lock alone is too subtle).
            systemImage: rotationLocked ? "lock.rotation" : "lock.open.rotation",
            accessibilityLabel: rotationLocked ? "Unlock rotation" : "Lock rotation",
            isEmphasized: rotationLocked
        ) {
            playReaderToggleHaptic()
            withAnimationUnlessReduced(.snappy(duration: 0.35), reduceMotion: reduceMotion) {
                orientationLock.toggle(in: ReaderOrientationLock.activeScene)
            }
        })
        let isBookmarked = bookmarkAtCurrentPosition != nil
        actions.append(ReaderFanRoundAction(
            id: "bookmark",
            systemImage: isBookmarked ? "bookmark.fill" : "bookmark",
            accessibilityLabel: isBookmarked ? "Remove bookmark" : "Add bookmark",
            // Needs a locator to anchor to; disabled until the navigator reports one.
            isEnabled: currentReadingPosition != nil,
            isEmphasized: isBookmarked
        ) {
            playReaderToggleHaptic()
            toggleBookmarkAtCurrentPosition()
        })
        return actions
    }

    /// Light toggle tick for fan round actions (rotation lock, TTS, bookmark).
    private func playReaderToggleHaptic() {
        Self.impactGenerator.impactOccurred()
        Self.impactGenerator.prepare()
    }

    /// Stronger tick when a chapter skip / restart commits (Music-like boundary).
    private func playSpeechChapterHaptic() {
        playReaderToggleHaptic()
    }

    /// Soft step feedback while hold-seeking within a chapter.
    private func playSpeechSeekTickHaptic() {
        Self.selectionGenerator.selectionChanged()
        Self.selectionGenerator.prepare()
    }

    /// Shared generators, so a tap reuses one instead of allocating its own.
    private static let impactGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let selectionGenerator = UISelectionFeedbackGenerator()

    // MARK: Loading + progress

    /// The file of the copy this reader shows.
    private var copyURL: URL {
        copy == .html ? AO3HTMLLibraryStore.htmlURL(for: work) : work.fileURL
    }

    /// Reads the copy's pages off the main actor, once per reader.
    private func loadHTMLBook() async -> Result<AO3HTMLBook, any Error> {
        if let htmlBook { return .success(htmlBook) }
        let url = copyURL
        let read = Task.detached(priority: .userInitiated) {
            Result { try AO3HTMLBook(contentsOf: url) }
        }
        // Leaving the reader stops the read, so reopening doesn't run two at once.
        return await withTaskCancellationHandler {
            await read.value
        } onCancel: {
            read.cancel()
        }
    }

    /// What the caller asked for besides the book itself, once it is open.
    private func handleOpening(missingChapter: Bool) {
        guard !didHandleOpening, case .ready = book.phase else { return }
        didHandleOpening = true
        // For an EPUB, Work Details asks for the sheet itself.
        if opensContents, copy == .html { router.panel = .readerChapters }
        if missingChapter {
            toastCenter?.showNotice("That chapter isn't in your downloaded copy yet. Update the work to get it.")
        }
    }

    /// Where the saved place is, for the Contents and Find sheets before the page has
    /// settled: the spine index and the fraction through it.
    private var savedPlace: (spineIndex: Int, fraction: Double) {
        guard copy == .html else { return (work.lastSpineIndex, max(work.lastScrollFraction, 0)) }
        let place = AO3HTMLLibraryStore.progress(forWorkID: work.id)
        return (place?.chapter ?? 0, place?.fraction ?? 0)
    }

    private func openBook() async {
        // Capture references (not the view struct) so the escaping callback is clean.
        let work = work
        let context = modelContext
        let router = router
        let progressPersistence = progressPersistence
        let fileURL = copyURL

        // An HTML copy says where to open from its own pages. They are read before
        // anything below looks at the page on screen, so what follows runs in one go for
        // both copies.
        let htmlLoad = copy == .html ? await loadHTMLBook() : nil
        if copy == .html, Task.isCancelled || work.modelContext == nil || work.isPendingDeletion { return }
        let html = try? htmlLoad?.get()
        htmlBook = html
        let htmlPlace = html.map {
            $0.openingLocator(for: AO3HTMLLibraryStore.placeToOpen(for: work, chapterTitles: $0.chapterTitles))
        } ?? ""
        let linkedPage = copy == .html
            ? initialStoryChapter.flatMap { html?.pageIndex(ofChapter: $0) } ?? initialSpineIndex : initialSpineIndex

        // Baseline + one session-open shelf stamp (Continue Reading). Mid-session
        // settles use the debounced path and do not rewrite lastReadDate.
        // A recreate already has a page: flush that locator before beginSession
        // reseeds from disk, and do not reopen a comment deep link.
        let book = book
        let liveLocator = book.locatorForSameFileReload(of: fileURL)
        let inFlightLocator = ReadiumReaderPersistence.inFlightResumeLocator(
            hasPresentedFirstPage: book.hasPresentedFirstPage,
            liveLocator: liveLocator,
            reloadFileURL: reloadAnchorFileURL,
            workFileURL: fileURL,
            reloadLocator: reloadAnchorLocator
        )
        let resume = ReadiumReaderPersistence.resumeForBookReload(
            hasPresentedFirstPage: book.hasPresentedFirstPage,
            liveLocator: liveLocator,
            inFlightLocator: inFlightLocator,
            savedLocatorString: copy == .html ? htmlPlace : work.readiumLocator,
            initialSpineIndex: linkedPage,
            legacySpineIndex: copy == .html ? 0 : work.lastSpineIndex,
            allowsPersistence: initialPositionPersistence.allowsPersistence,
            flushLivePosition: { flushProgress(shelfStamp: false) }
        )
        // Store before `await book.open`, which clears the presented page on
        // its first synchronous lines. The next toggle in that window reads this.
        reloadAnchorFileURL = fileURL
        reloadAnchorLocator = resume.locator
        if copy == .html {
            // A copy that can't be read has no place to keep, and its old one stays.
            if let html {
                initialPositionPersistence = ReadiumReaderPersistence.beginHTMLSession(
                    for: work,
                    progressPersistence: progressPersistence,
                    opensLinkedChapter: resume.openingSpineIndex != nil,
                    chapterCount: html.chapterCount,
                    sections: { book.sections },
                    in: context
                )
            }
        } else {
            initialPositionPersistence = ReadiumReaderPersistence.beginSession(
                for: work,
                progressPersistence: progressPersistence,
                initialSpineIndex: resume.openingSpineIndex,
                sections: { book.sections },
                in: context
            )
        }
        book.onUserPageTurn = { hideControlsAfterTurn() }
        // Same decision as the swipe. This closure keeps the view from this open,
        // so it reads `endCardAllowed`, which `onChange(of: allowsEndCard)` copies
        // from the current view when `remote` changes. That does not reload the book.
        ReaderEndCardKey.install(
            on: book,
            chapterCards: { chapterCards },
            chromeBlocks: { hasChromeBlockingOverlay },
            editingSlider: { isEditingSlider },
            onAdvance: { hideControlsAfterTurn() }
        )
        book.onLocatorSettled = { locator in
            guard let string = locator.persistenceString else { return }
            initialPositionPersistence.observeSettledLocator(string)
        }
        book.onLocatorChange = { locator in
            guard initialPositionPersistence.allowsPersistence else { return }
            ReadingLogService.noteActivity(for: work, chapter: readingLogChapter(for: locator))
            // note() may call onDebouncedWrite immediately or schedule a trailing write.
            // An old unsorted locator string is kept when this settle is the same position.
            ReadiumReaderPersistence.noteSettledLocator(
                locator,
                progressPersistence: progressPersistence
            )
        }
        // Finish a completed work only at the navigator's true end state — the
        // final resource visible with its trailing edge at 1.0 — never from a
        // progression threshold (A7-F1). WIPs stay manual, so an ongoing read
        // is never marked finished (and later freed) out from under the user.
        book.onReachedPublicationEnd = {
            // Keep locator + progressModifiedAt in sync for merge; full shelf stamp
            // only when we actually auto-finish (`handlePublicationEnd`).
            ReadiumReaderPersistence.handlePublicationEnd(
                for: work,
                persistingLocator: initialPositionPersistence.allowsPersistence ? book.currentLocator : nil,
                sections: book.sections,
                progressPersistence: progressPersistence,
                copy: copy,
                in: context
            )
        }
        book.onOpenExternalURL = { url in
            if openCommentsLinkIfMatching(url) { return }
            // AO3 links in the work (e.g. the preface's tag links) route to the matching
            // native screen where one exists; everything else opens the in-app web view.
            router.openAO3Link(url)
        }
        let hidesTrailingEndNote = chapterCards && allowsEndCard
        let fallbackSpineIndex = resume.fallbackSpineIndex
        let config = EPUBNavigatorViewController.Configuration(
            preferences: preferences,
            // Adds Highlight / Add Note to the system selection menu next to
            // Copy, Look Up and friends.
            editingActions: ReadiumBook.selectionEditingActions,
            fontFamilyDeclarations: fontFamilyDeclarations,
            readiumCSSRSProperties: ReadiumReaderStyleMapper.readingSystemProperties
        )
        // Pose can publish while `open` is suspended and `book.navigator` is
        // still nil. That submit is a no-op, and the navigator is then built
        // from the preferences captured above. Re-submit if they moved.
        let tokenAtOpen = preferencesToken
        var makePublication: (() async throws -> Publication)?
        if let htmlLoad {
            makePublication = {
                try ReadiumHTMLPublication.make(
                    htmlLoad.get(), title: work.title,
                    language: WorkLanguageCode.code(forAO3Name: work.language),
                    hideTrailingEndNotes: hidesTrailingEndNote
                )
            }
        }
        await book.open(
            fileURL: fileURL, initialLocator: resume.locator,
            fallbackSpineIndex: fallbackSpineIndex, config: config,
            hideTrailingEndNotes: hidesTrailingEndNote, makePublication: makePublication
        )
        handleOpening(missingChapter: copy == .html && initialStoryChapter != nil && linkedPage == nil)
        if preferencesToken != tokenAtOpen {
            applyReaderPreferences()
        }
        #if DEBUG
        if DebugLaunchRoute.takeSheet("readerend") {
            book.goToPublicationEndForDebug()
        }
        if DebugLaunchRoute.takeSheet("readerfind") {
            router.panel = .readerFind
        }
        #endif
    }
}

/// Reader behaviour that isn't the view hierarchy itself: Apple-Music-style
/// speech chapter skip / hold-seek, the position card's label inputs, the
/// scrub slider's live seek, and kudos. Split out purely for navigability —
/// same file, so the `private` members above stay reachable and nothing
/// about access levels or behaviour changes.
extension ReadiumReaderView {
    private var wideLayoutAvailable: Bool {
        WideLayout.isAvailable(horizontal: horizontalSizeClass, vertical: verticalSizeClass)
    }

    /// The effective typography (layout options collapse to defaults when Customize
    /// is off; font weight + size always apply) — same rule as the legacy reader.
    private var textStyle: ReaderTextStyle {
        ReaderTextStyle(
            customize: customizeEnabled, bold: boldText, fontSizePt: fontSizePt,
            lineHeight: lineHeight, letterSpacing: letterSpacing, wordSpacing: wordSpacing,
            margin: pageMargin, justify: justifyText
        ).resolved
    }

    private var isFailed: Bool {
        if case .failed = book.phase { return true }
        return false
    }

    /// Reader chrome (bars) visibility — driven by tapping the page.
    /// Hidden until the first spread has painted so open is skeleton-only
    /// (no spinner, no half-ready position card over empty WebView), and hidden
    /// in `.failed` where `failedToOpenView` owns its own Close button.
    private var chromeVisible: Bool {
        !isFailed && !book.chromeHidden && book.hasPresentedFirstPage
    }

    /// Collapses colour-bar dismiss triggers into one `onChange` dependency so
    /// `body` stays type-checkable. Chrome hiding is handled separately.
    private var colorBarDismissToken: String {
        let position = book.currentLocator?.locations.position.map(String.init) ?? "-"
        return "\(router.panel)|\(showingComments)|\(showingWorkDetail)|\(position)|\(fanMenuOpen)"
    }

    /// The reader's effective theme (app theme while linked).
    private var readerTheme: ReaderTheme {
        themeManager.readerTheme
    }

    /// Preset page, or the paper colour chosen in the theme well.
    private var readerPageColors: ReaderPageColors {
        themeManager.readerPage
    }

    private var preferences: EPUBPreferences {
        ReadiumReaderStyleMapper.preferences(
            style: textStyle,
            theme: readerTheme,
            fontFamily: readiumFontFamily,
            readingMode: readingMode,
            twoPageSpread: chromeLayout.effectiveTwoPageSpread(
                enabled: twoPageEnabled, wideLayout: wideLayoutAvailable
            ),
            backgroundHex: readerPageColors.backgroundHex,
            textHex: readerPageColors.textHex,
            pageTurn: pageTurn,
            bookPose: bookPose,
            tabletopPose: tabletopPose,
            accessibilityText: dynamicTypeSize.isAccessibilitySize
        )
    }

    /// The selected font as a Readium `FontFamily`: a quote-safe custom family
    /// declared via `fontFamilyDeclarations`, or a built-in's primary name.
    /// System is explicit because Readium's default family is serif, while the
    /// legacy System choice is Apple's sans-serif UI stack.
    private var readiumFontFamily: FontFamily? {
        let option = ReaderFontOption.current(id: fontID, customFonts: customFonts)
        return ReadiumReaderStyleMapper.fontFamily(for: option)
    }

    /// `@font-face` declarations for the user's imported fonts, so the navigator can
    /// load and apply them, plus fallback stacks for the built-in choices.
    private var fontFamilyDeclarations: [AnyHTMLFontFamilyDeclaration] {
        ReadiumReaderStyleMapper.fontFamilyDeclarations(
            options: ReaderFontOption.options(customFonts: customFonts)
        )
    }

    /// Re-submit preferences whenever any mapped setting changes (instant updates).
    private var preferencesToken: String {
        let effectiveTwoPage = chromeLayout.effectiveTwoPageSpread(
            enabled: twoPageEnabled, wideLayout: wideLayoutAvailable
        )
        return "\(readingMode.rawValue)|\(pageTurn.rawValue)|\(readerTheme.rawValue)|"
            + "\(readerPageColors.backgroundHex)|\(themeManager.accentHex)|\(fontID)|\(effectiveTwoPage)|"
            + "\(bookPose)|\(tabletopPose)|"
            + "\(dynamicTypeSize.isAccessibilitySize)|\(textStyle.token)"
    }

    /// Font declarations are fixed when Readium builds its navigator. Recreate it
    /// after an import or deletion so a newly selected font works immediately.
    private var bookLoadToken: String {
        let fontFiles = customFonts.map(\.fileName).joined(separator: "|")
        // Recreate the navigator when the card starts or stops showing, so the page
        // hides its trailing end note only while the card is on for this work.
        let hidesTrailingEndNote = chapterCards && allowsEndCard
        return "\(work.id.uuidString)|\(fontFiles)|\(hidesTrailingEndNote)"
    }

    /// Chapters / Display share the app-wide panel slot so only one opens at once.
    #if DEBUG
    private func applyDebugShot() {
        if DebugLaunchRoute.takeSheet("readercontents") { router.panel = .readerChapters }
        if book.phase == .ready, DebugLaunchRoute.takeSheet("readerfind") { router.panel = .readerFind }
        if DebugLaunchRoute.takeSheet("readerdisplay") { router.panel = .readerDisplay }
        if DebugLaunchRoute.takeSheet("readerspeech") { showingSpeechSettings = true }
        if DebugLaunchRoute.takeSheet("readerend") { book.goToPublicationEndForDebug() }
        if DebugLaunchRoute.takeSheet("readernote") {
            let note = ReadingAnnotation(
                work: work,
                kind: .highlight,
                locatorString: #"{"href":"/chapter.xhtml","type":"application/xhtml+xml"}"#,
                selectedText: "The TARDIS lands in a city that never switches its streetlamps off.",
                note: ""
            )
            // One demo highlight per work, not one per launch (A83).
            if let existing = annotations.first(where: {
                $0.locatorString == note.locatorString && $0.selectedText == note.selectedText
            }) {
                editingNote = existing
            } else {
                modelContext.insert(note)
                editingNote = note
            }
        }
    }
    #endif

    /// Contents, Find and (outside the Duo layouts) Themes & Settings. In a Duo
    /// layout Themes & Settings is the rail panel instead (`duoSettingsPanelLayer`),
    /// so the sheet neither shows it nor clears it when it hands over.
    private var readerPanelBinding: Binding<Bool> {
        let base = router.readerPanelBinding(includesFind: true, suppressed: readerPanelSuppressed)
        let panelShowsDisplay = { chromeLayout.showsSettingsAsPanel && router.panel == .readerDisplay }
        return Binding(
            get: { base.wrappedValue && !panelShowsDisplay() },
            set: { if !$0, !panelShowsDisplay() { base.wrappedValue = false } }
        )
    }

    // MARK: What the sheets grow out of

    /// Opens a reader panel out of the control that asked. A panel already up keeps its origin:
    /// changing it would rebuild the sheet.
    private func openPanel(_ panel: AppRouter.Panel, from origin: ReaderSheetOrigin) {
        if !readerPanelBinding.wrappedValue { sheetAnchors.panel = sheetAnchors.placed(origin) }
        router.panel = panel
    }

    private func openSpeechSettings(from origin: ReaderSheetOrigin) {
        if !showingSpeechSettings { sheetAnchors.speech = sheetAnchors.placed(origin) }
        showingSpeechSettings = true
    }

    /// Work Details from More: the sheet grows out of •••.
    private var workDetailFromMore: Binding<Bool> {
        Binding(
            get: { showingWorkDetail },
            set: { shows in
                if shows, !showingWorkDetail { sheetAnchors.workDetail = sheetAnchors.placed(.more) }
                showingWorkDetail = shows
            }
        )
    }

    private func readerPanelDismissed() {
        // Opened again before the last one had gone: the new sheet's origin stays.
        if !readerPanelBinding.wrappedValue, !showsDuoSettingsPanel {
            sheetAnchors.panelClosed(returnsFocus: pendingNoteAfterPanelDismiss == nil)
        }
        presentPendingNoteEditor()
    }

    private func workDetailDismissed() {
        workDetailPath = NavigationPath()
        guard !showingWorkDetail else { return }
        sheetAnchors.returnFocus(to: sheetAnchors.workDetail)
        sheetAnchors.workDetail = nil
    }

    // MARK: Contents sheet helpers

    /// Opens the note editor queued by Contents' **Add Note**, now that the
    /// panel sheet has finished dismissing. A no-op for every other way the
    /// panel closes, which is why it can hang off the shared `onDismiss`.
    private func presentPendingNoteEditor() {
        guard let pending = pendingNoteAfterPanelDismiss else { return }
        pendingNoteAfterPanelDismiss = nil
        editingNote = pending
    }

    /// First Readium locator of a chapter — the anchor for Contents' swipe
    /// actions, which act on the chapter's start rather than the live position.
    /// nil until `positionsByReadingOrder` has loaded, which is what gates those
    /// actions from appearing at all (see `ReaderContentsSheet`).
    private func chapterStartLocator(for section: ReaderSection) -> Locator? {
        guard book.positionsByReadingOrder.indices.contains(section.spineIndex) else { return nil }
        return book.positionsByReadingOrder[section.spineIndex].first
    }

    // MARK: Annotation lookups

    /// This work's live bookmarks / highlights / notes, in book order.
    private var annotations: [ReadingAnnotation] {
        allAnnotations.filter { $0.work?.id == work.id && !$0.isPendingDeletion }
    }

    /// An EPUB mark in an open EPUB is where it says. Any other is looked for: one made
    /// in the work's other copy, and any in an HTML copy, whose chapters can move.
    private func needsPlacing(_ annotation: ReadingAnnotation) -> Bool {
        copy == .html || markCopies.copy(of: annotation) == .html
    }

    /// Which copy each mark was made in, worked out once: it is asked for every mark each
    /// time the page redraws, and a mark never changes copies.
    private final class MarkCopies {
        private var known: [UUID: ReaderCopy] = [:]

        func copy(of annotation: ReadingAnnotation) -> ReaderCopy {
            if let copy = known[annotation.id] { return copy }
            let copy = ReaderCopy(locatorString: annotation.locatorString)
            known[annotation.id] = copy
            return copy
        }
    }

    private var marksToPlace: [ReaderMarkPlacer.Mark] {
        guard book.phase == .ready else { return [] }
        return annotations.filter(needsPlacing).map {
            .init(id: $0.id, locatorString: $0.locatorString, chapterTitle: $0.chapterTitle)
        }
    }

    private func placeMarks() async {
        // Only the ones not looked for yet: a place found stays while the book is open.
        let marks = marksToPlace.filter { soughtMarks[$0.id] != $0 }
        guard let publication = book.publication, !marks.isEmpty else { return }
        let sections = book.sections
        let spine = Dictionary(
            sections.map { (ReaderSectionBuilder.hrefKey($0.href), $0.spineIndex) }, uniquingKeysWith: { first, _ in first }
        )
        let pages = publication.readingOrder.enumerated().map { index, link in
            ReaderMarkPlacer.Page(
                href: link.href, mediaType: (link.mediaType ?? .xhtml).string,
                title: sections.indices.contains(index) ? sections[index].title : "",
                chapterNumber: sections.indices.contains(index) ? sections[index].storyChapterIndex : nil
            )
        }
        let placer: ReaderMarkPlacer
        if let htmlBook {
            placer = ReaderMarkPlacer(pages: pages, workTitle: work.title) {
                String(decoding: htmlBook.html(at: $0), as: UTF8.self)
            }
        } else {
            var read: [String?] = []
            for link in publication.readingOrder {
                read.append(try? await publication.get(link)?.read().asString().get())
            }
            let markup = read
            placer = ReaderMarkPlacer(pages: pages, workTitle: work.title) {
                markup.indices.contains($0) ? markup[$0] : nil
            }
        }
        let search = Task.detached(priority: .userInitiated) { placer.places(for: marks) }
        let places = await withTaskCancellationHandler {
            await search.value
        } onCancel: {
            search.cancel()
        }
        guard !Task.isCancelled else { return }
        // Each is set once: a work can have a thousand marks, and every change redraws.
        var sought = soughtMarks, placed = placedMarks
        for mark in marks {
            sought[mark.id] = mark
            placed[mark.id] = places[mark.id].flatMap { place in
                Locator(persistenceString: place.locatorString).flatMap {
                    numbered($0, onPage: spine[ReaderSectionBuilder.hrefKey($0.href.string)])
                }.map {
                    PlacedMark(locator: $0, showsMark: place.showsMark)
                }
            }
        }
        (soughtMarks, placedMarks) = (sought, placed)
        refreshHighlightDecorations()
    }

    private struct PlacedMark {
        let locator: Locator
        let showsMark: Bool
    }

    /// `locator` with the page number it has in the book on screen, counted as the
    /// navigator counts the page the reader is on. A stored number is the other copy's,
    /// or from before an earlier chapter changed length. Nil when the page isn't here.
    private func numbered(_ locator: Locator, onPage index: Int?) -> Locator? {
        guard let index else { return nil }
        guard book.positionsByReadingOrder.indices.contains(index) else { return locator }
        let positions = book.positionsByReadingOrder[index]
        guard !positions.isEmpty else { return locator }
        let progression = min(max(locator.locations.progression ?? 0, 0), 1)
        let here = positions[Int((progression * Double(positions.count - 1)).rounded(.up))].locations
        return locator.copy(locations: {
            $0.position = here.position
            $0.totalProgression = here.totalProgression
        })
    }

    /// Where a mark is in the book on screen, or nil when this copy doesn't have its place.
    private func locator(for annotation: ReadingAnnotation) -> Locator? {
        guard needsPlacing(annotation) else { return Locator(persistenceString: annotation.locatorString) }
        if let placed = placedMarks[annotation.id] { return placed.locator }
        // Made a moment ago, or not looked for yet.
        guard let stored = Locator(persistenceString: annotation.locatorString),
              spineIndex(for: stored) != nil else { return nil }
        return stored
    }

    /// False for a highlight whose words aren't in this copy, or can't be told apart.
    private func showsMark(_ annotation: ReadingAnnotation) -> Bool {
        placedMarks[annotation.id]?.showsMark ?? true
    }

    private var bookmarkAnnotations: [ReadingAnnotation] {
        annotations.filter { $0.kind == .bookmark }
    }

    /// All in-book highlights (with or without a note). Bare marks used to be
    /// invisible here, which left no sheet-based path to delete them.
    private var noteAnnotations: [ReadingAnnotation] {
        annotations.filter { $0.kind == .highlight }
    }

    private var contentsProgressLabel: String? {
        guard let position = book.readingPosition else { return nil }
        return ReaderContentsLabels.progress(
            percent: position.percent,
            remainingPositions: book.remainingPositions?.work
        )
    }

    /// The Readium position (1-based, publication-wide) the reader is on.
    /// This is the page's identity, so bookmarking can toggle exactly rather
    /// than fuzzily matching progressions.
    private var currentReadingPosition: Int? {
        book.currentLocator?.locations.position
    }

    /// The bookmark on the current page, if one exists — drives the round
    /// button's filled/outline state and makes the tap a toggle.
    private var bookmarkAtCurrentPosition: ReadingAnnotation? {
        guard let position = currentReadingPosition else { return nil }
        return bookmarkAnnotations.first { locator(for: $0)?.locations.position == position }
    }

    // MARK: Contents / Display sheet

    private var readerSheetTitle: String {
        switch router.panel {
        case .readerChapters: work.title
        case .readerFind: "Find in Work"
        default: "Themes & Settings"
        }
    }

    private var readerPanelDoneItem: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button { router.panel = .none } label: {
                Image(systemName: "checkmark")
            }
            .sheetConfirmStyle()
            .accessibilityLabel("Done")
        }
    }

    private var readerSheet: some View {
        NavigationStack {
            Group {
                if router.panel == .readerChapters {
                    ReaderContentsSheet(
                        segment: $contentsSegment,
                        sections: book.sections,
                        currentSpineIndex: currentSpineIndex ?? savedPlace.spineIndex,
                        currentChapterProgression: book.currentLocator?.locations.progression ?? savedPlace.fraction,
                        chapterLengths: chapterLengths,
                        bookmarks: bookmarkAnnotations,
                        notes: noteAnnotations,
                        progressLabel: contentsProgressLabel,
                        chapterStartPercent: { section in
                            guard let locator = chapterStartLocator(for: section),
                                  let progression = locator.locations.totalProgression
                            else { return nil }
                            return Int((progression * 100).rounded())
                        },
                        onSelectChapter: { section in
                            book.go(toSpineIndex: section.spineIndex)
                            router.panel = .none
                        },
                        onBookmarkChapter: { section in
                            guard let locator = chapterStartLocator(for: section) else { return }
                            addBookmark(at: locator)
                        },
                        onAddNoteToChapter: { section in
                            guard let locator = chapterStartLocator(for: section),
                                  let bookmark = addBookmark(at: locator)
                            else { return }
                            // Queue rather than present: the panel's `onDismiss`
                            // opens the editor once Contents is actually gone.
                            pendingNoteAfterPanelDismiss = bookmark
                            router.panel = .none
                        },
                        onSelectAnnotation: goToAnnotation,
                        onDeleteAnnotation: deleteAnnotation
                    )
                } else if router.panel == .readerFind {
                    ReaderSearchView(
                        model: searchModel,
                        publication: book.publication,
                        sections: book.sections,
                        // Matched by href against `book.sections`, the same basis
                        // `ReaderSearchGrouping` matches results against — not
                        // `readingPosition.chapter`, which is 1 + an index into
                        // `positionsByReadingOrder`. That array can have fewer
                        // entries than `book.sections` (any spine item with zero
                        // Readium positions is absent from it), so the two "chapter
                        // index" spaces can silently drift apart after such a gap.
                        // This was why "This Chapter" only pinned first sometimes.
                        currentSpineIndex: currentSpineIndex ?? savedPlace.spineIndex,
                        onSelect: { locator in
                            book.go(to: locator)
                            router.panel = .none
                        },
                        onBookmark: { locator in addBookmark(at: locator) }
                    )
                } else {
                    ReaderOptionsForm()
                }
            }
            .navigationTitle(readerSheetTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { readerPanelDoneItem }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        // No dim over the page (board 27). The fan's own backdrop is already clear.
        .presentationBackgroundInteraction(.enabled(upThrough: .large))
        .presentationBackground {
            themeManager.appTheme.cardBackdrop
                .ignoresSafeArea()
        }
        // Annotation rows and the segmented control use the reader theme's ink.
        .accentTint(themeManager.effectiveTint, on: themeManager.readerChromeTheme)
        .preferredColorScheme(readerPageColors.colorScheme)
    }

    /// ⏮ and ⏭ share one rule (`ReadiumBook.speechSkipTarget`): while Read Aloud
    /// plays or advances itself they count from the speech position; while paused,
    /// from the page on screen, so browsing to another chapter and skipping never
    /// jumps the wrong way.
    private func handleSpeechSkipBack() {
        guard let target = book.speechSkipTarget(
            forward: false,
            speechLocator: speech.resumeLocator,
            followsSpeech: speech.skipFollowsSpeechPosition
        ) else { return }
        goToSpineChapterStart(target, resumePlaying: speech.isPlaying, direction: .backward)
    }

    @discardableResult
    private func handleSpeechSkipForward() -> Bool {
        guard let target = book.speechSkipTarget(
            forward: true,
            speechLocator: speech.resumeLocator,
            followsSpeech: speech.skipFollowsSpeechPosition
        ) else { return false }
        return goToSpineChapterStart(target, resumePlaying: speech.isPlaying)
    }

    /// 1-based spine chapter → first Readium position; re-anchors TTS there. The
    /// page is not moved here: Read Aloud moves it (`onAdvance`) and fires the
    /// chapter haptic (`onChapterSkipCommitted`) once a speakable chapter commits,
    /// so skipping onto art-only chapters never jumps the reader to the end,
    /// rewrites progress or marks the work finished.
    @discardableResult
    private func goToSpineChapterStart(
        _ chapter1Based: Int,
        resumePlaying: Bool,
        direction: ReaderSpeechController.ScanDirection = .forward
    ) -> Bool {
        let index = chapter1Based - 1
        guard book.positionsByReadingOrder.indices.contains(index),
              let first = book.positionsByReadingOrder[index].first
        else { return false }
        // Keep a paused session paused at the new chapter; only autoplay if we
        // were already speaking.
        speech.reanchor(to: first, resumePlaying: resumePlaying, direction: direction, isManualSkip: true)
        return true
    }

    private func handleSpeechSeekHoldStart(forward: Bool) {
        speechSeekWasPlaying = speech.isPlaying
        speechSeekHolding = true
        if speech.isPlaying {
            speech.noteSeekLocator(nil)
            speech.pause()
        }
        // First seek step is the hold control's immediate first tick.
    }

    private func handleSpeechSeekHoldTick(forward: Bool) {
        guard let locator = book.nextSpeechSeekLocator(
            forward: forward,
            pendingSeekLocator: speech.pendingSeekLocator,
            speechLocator: speech.resumeLocator,
            followsSpeech: speechSeekWasPlaying
        ) else { return }
        speech.noteSeekLocator(locator)
        playSpeechSeekTickHaptic()
    }

    private func handleSpeechSeekHoldEnd() {
        guard speechSeekHolding else { return }
        speechSeekHolding = false
        let wasPlaying = speechSeekWasPlaying
        speechSeekWasPlaying = false
        speech.finishSeekHold(resumePlaying: wasPlaying)
    }

    /// The AO3 story chapter the reader is currently on, for the chapter-aware
    /// Comments entry and the position card's chapter line. `pos.chapter - 1` is
    /// the current spine index; the section list normalizes it past Preface/
    /// Summary/Afterword. nil (→ Comments opens on All) until a position and
    /// built sections both exist.
    private var currentAO3Chapter: Int? {
        guard let pos = book.readingPosition, !book.sections.isEmpty else { return nil }
        return book.sections.ao3StoryChapter(forSpineIndex: pos.chapter - 1)
    }

    /// The position card's label lines, built from `book.readingPosition` +
    /// `book.remainingPositions` — no new requests, no new persistence.
    private var positionSummary: ReaderPositionSummary? {
        guard let pos = book.readingPosition else { return nil }
        let remaining = book.remainingPositions
        return ReaderPositionSummary(
            page: pos.page, pageCount: pos.pageCount, percent: pos.percent,
            place: .resolve(chapter: pos.chapter, chapterCount: pos.chapterCount,
                            sections: book.sections,
                            postedChapterTotal: SavedWork.totalChapterCount(from: work.chapters)),
            remainingInChapter: remaining?.chapter, remainingInWork: remaining?.work
        )
    }

    /// Pushes the slider to the reader's live position while the user isn't
    /// dragging it, so it tracks normal reading without fighting the drag.
    /// While the page bar is not ready, leave the thumb alone — forcing 0 from
    /// the stub pageCount:1 readingPosition was a next/back snap on the slider.
    private func syncSliderFromPosition(_ pos: ReadiumBook.ReadingPosition?) {
        guard !isEditingSlider, let pos, pos.pageBarReady, pos.pageCount > 0 else { return }
        // A single-page chapter has nowhere left to go — page 1 of 1 is both the
        // start and the end, so the bar should read full, not empty.
        sliderValue = pos.pageCount > 1 ? Double(pos.page - 1) / Double(pos.pageCount - 1) : 1
    }

    /// Seeks the page under the thumb *while* dragging, so the text scrubs with
    /// the slider (Books-style) instead of only jumping on release. Rate-limited
    /// two ways — only when the rounded page actually changes, and at most once
    /// per `scrubSeekInterval` — because a fast drag across a long chapter would
    /// otherwise queue a `go(to:)` per intermediate page. `syncSliderFromPosition`
    /// stays suppressed while editing, so these seeks can't fight the thumb.
    private func handleScrubSeek() {
        guard isEditingSlider, !book.isLocatorIngestionBlocked, !isDismissingByDrag else { return }
        guard book.pageBarReady, book.visualPageCount != nil else { return }
        let pageCount = book.readingPosition?.pageCount ?? 0
        guard pageCount > 1 else { return }
        let page = ReaderChapterScrub.page(sliderValue: sliderValue, pageCount: pageCount)
        // Only when the rounded page actually changes — many slider samples map
        // to the same page. Backpressure past that is the seek's own job
        // (`scrubToProgressionInCurrentResource` coalesces to latest-wins), not
        // a fixed time gate here, which only ever added lag of its own.
        guard page != lastScrubSeekPage else { return }
        lastScrubSeekPage = page
        book.scrubToProgressionInCurrentResource(
            ReaderPageMetrics.progression(page: page, pageCount: pageCount)
        )
    }

    /// Write-through binding for the position card's slider: stores the thumb
    /// value, then live-seeks. Deliberately *not* an `.onChange(of: sliderValue)`
    /// on `body` — this view already carries enough modifiers that one more
    /// blew the SwiftUI type-checker's budget (see the `colorBarDismissToken`
    /// note for the same problem solved the same way).
    private var scrubBinding: Binding<Double> {
        Binding(
            get: { sliderValue },
            set: { newValue in
                sliderValue = newValue
                handleScrubSeek()
            }
        )
    }

    /// Live-seeks during the drag (`handleScrubSeek`) and commits the exact page
    /// on release — the release seek still runs unconditionally, since the last
    /// live one may have been rate-limited away short of where the thumb ended.
    /// On begin, freeze a scrub-origin tick so the user can return to cancel.
    private func handleSliderEditingChanged(_ editing: Bool) {
        if editing {
            isEditingSlider = true
            book.isScrubbing = true
            sliderScrubOrigin = sliderValue
            // Seed with where we already are, so the first tiny drag inside the
            // starting page doesn't fire a seek to the page we're on — which in
            // scrolled mode would snap the text to that page's top edge.
            lastScrubSeekPage = book.readingPosition?.page
            return
        }
        isEditingSlider = false
        book.isScrubbing = false
        book.endCard.settle()
        sliderScrubOrigin = nil
        lastScrubSeekPage = nil
        // Ignore scrub commit while dismiss freeze / exit latch is up — a release
        // that races with swipe-down must not seek the navigator mid-exit.
        guard !book.isLocatorIngestionBlocked, !isDismissingByDrag else { return }
        let pageCount = book.readingPosition?.pageCount ?? 0
        guard pageCount > 0 else { return }
        let page = ReaderChapterScrub.page(sliderValue: sliderValue, pageCount: pageCount)
        // Swipe-scale seek once page bar is ready.
        if book.pageBarReady, book.visualPageCount != nil {
            book.goToProgressionInCurrentResource(
                ReaderPageMetrics.progression(page: page, pageCount: pageCount)
            )
            return
        }
        // Position-list fallback when visual metrics aren't available yet.
        guard let positions = book.currentChapterPositions, !positions.isEmpty else { return }
        let index = ReaderChapterScrub.positionIndex(
            sliderValue: sliderValue,
            pageCount: positions.count
        )
        book.go(to: positions[index])
    }

    /// AO3 has no "did I leave kudos" answer to ask for, so a past kudos is the app's own
    /// record (`hasGivenKudos`), and one sent just now is the shared ledger's.
    private var kudosPhase: KudosPhase {
        guard let ao3WorkID else { return .notGiven }
        return ao3Actions.kudosPhase(workID: ao3WorkID, auth: auth, saved: work.hasGivenKudos)
    }

    private func giveKudos(workID: Int) {
        guard privacy.allows(privacyTarget), !work.hasGivenKudos else { return }
        let work = work, modelContext = modelContext, book = book
        ao3Actions.giveKudos(
            workID: workID, auth: auth, savedCount: work.kudos > 0 ? work.kudos : nil,
            // The end card says why, while it is up; the fan and the Duo's menu can't.
            failureShowsInPlace: { book.endCard.presented != nil }
        ) {
            // "Kudos left." and "already left kudos here" both land here: AO3 has it, so save it.
            guard work.modelContext != nil else { return }
            work.hasGivenKudos = true
            // AO3 can answer after the reader has closed: folder sync notices only this stamp.
            work.markModified()
            modelContext.saveBestEffort(reason: "Saving kudos state failed")
        }
    }

    private var nothingToSpeakPresented: Binding<Bool> {
        // Play on an unspeakable chapter is never a silent dead button. Only the
        // reader Read Aloud belongs to shows it (a "Next Work" reader stacks on top).
        Binding(
            get: { speech.showsNothingToSpeakAlert && speech.openReaderWorkID == work.id },
            set: { speech.showsNothingToSpeakAlert = $0 }
        )
    }

    private var speechErrorPresented: Binding<Bool> {
        Binding(
            get: { speech.speechErrorMessage != nil && speech.openReaderWorkID == work.id },
            set: { if !$0 { speech.speechErrorMessage = nil } }
        )
    }
}

// MARK: - Fan menu items

/// The fan menu's labelled pills and its share target.
///
/// An extension purely so `ReadiumReaderView`'s own body stays inside SwiftLint's
/// `type_body_length` limit — adding the two conversion pills pushed it past the
/// error threshold. Kept in this file so it can still reach the view's `private`
/// state (Swift allows that for same-file extensions), which means no visibility
/// had to widen. Pure code movement.
extension ReadiumReaderView {
    /// The reader menu rows plus Find and Comments, which move into the shared
    /// top row when available. Comments is omitted for non-AO3 works.
    private var fanPills: [ReaderFanMenuPill] {
        var pills: [ReaderFanMenuPill] = [
            ReaderFanMenuPill(id: "contents", title: contentsPillTitle, systemImage: "list.bullet") {
                contentsSegment = .chapters
                openPanel(.readerChapters, from: .more)
            },
            ReaderFanMenuPill(id: "bookmarks", title: bookmarksPillTitle, systemImage: "bookmark") {
                contentsSegment = .bookmarks
                openPanel(.readerChapters, from: .more)
            },
            ReaderFanMenuPill(
                id: "find", title: "Find in Work", systemImage: "magnifyingglass",
                // Readium synthesises a content search service for EPUBs; if this
                // publication somehow has none, dim the control rather than open a
                // box that can never return anything.
                isEnabled: ReaderSearchModel.isSearchable(book.publication)
            ) {
                openPanel(.readerFind, from: .more)
            }
        ]
        if ao3WorkID != nil {
            pills.append(ReaderFanMenuPill(
                id: "comments", title: "Comments", systemImage: "bubble.left.and.bubble.right"
            ) {
                showingComments = true
            })
        }
        if WorkReconversion.candidate(for: work)?.isStale == true {
            pills.append(ReaderFanMenuPill(
                id: "rebuild", title: "Rebuild from Original", systemImage: "arrow.triangle.2.circlepath"
            ) {
                Task { await rebuildFromOriginal() }
            })
        }
        pills.append(ReaderFanMenuPill(id: "settings", title: "Themes & Settings", systemImage: "textformat.size") {
            openPanel(.readerDisplay, from: .more)
        })
        return pills
    }

    private var contentsPillTitle: String {
        let percent = book.totalProgression.map { Int(($0 * 100).rounded()) }
        return ReaderMenuCopy.contentsRowTitle(percent: percent)
    }

    private var bookmarksPillTitle: String {
        ReaderMenuCopy.bookmarksRowTitle(count: bookmarkAnnotations.count + noteAnnotations.count)
    }

    /// What the fan's `ShareLink` slot offers, best available first.
    ///
    /// This used to be `ao3WorkID.map(AO3AuthService.workURL)`, so a work with no AO3
    /// id had no share slot at all — and a non-AO3 work's menu is already the sparse
    /// one, since Kudos and Comments cannot apply to it. There is always *something*
    /// worth sharing:
    ///
    /// 1. the AO3 page, when the work has one;
    /// 2. the original posting on whatever site it came from (a fanfiction.net story
    ///    link, say), which for a deleted work is often the only citation left;
    /// 3. failing any link, the EPUB itself — which is the whole point of a
    ///    community copy, and the only way to hand it on.
    private var shareURL: URL? {
        WorkShareLink.url(
            ao3WorkID: ao3WorkID,
            sourceURL: work.sourceURL,
            epubFileURL: work.fileURL,
            hasReadableEPUB: WorkReaderPreparation.hasReadableEPUB(for: work)
        )
    }

    /// The file this work was converted from, when it was converted and the original is
    /// still archived. Drives the "Original File" pill.
    private var originalDocumentURL: URL? {
        WorkReconversion.candidate(for: work)?.originalURL
    }
}

// MARK: - iPhone Duo bars (T-562a)

/// The Duo boards' reader bars: a rail on the system bar's edge (cover, inner
/// landscape), or a Close + actions top bar on the inner screen in portrait. Every
/// button runs the reader's existing action; the iPhone layout is `.standard` and
/// untouched.
extension ReadiumReaderView {
    private var chromeLayout: ReaderChromeLayout {
        ReaderChromeLayout.resolve(book.hostRegions)
    }

    private var duoPlacement: ReaderDuoChromePlacement {
        ReaderDuoChromePlacement.resolve(
            layout: chromeLayout, size: book.pageBoxGeometry.size,
            safe: book.pageBoxGeometry.safeInsets, regions: book.hostRegions
        )
    }

    /// The status bar follows the chrome. With the Duo bars it also shows while the
    /// first page is still loading, so the page box is measured with the status bar's
    /// inset and keeps it (`ReaderPageBoxGeometry`): the first tap then shows the bars
    /// without moving the text. Stays visible when opening failed.
    private var hidesStatusBar: Bool {
        book.hidesStatusBar(isFailed: isFailed, chromeVisible: chromeVisible, chromeLayout: chromeLayout)
    }

    private var duoTint: SwiftUI.Color {
        readerTheme.accentInk(for: themeManager.effectiveTint)
    }

    /// Aa, Contents, Bookmark, Read Aloud — the board's order, the existing actions.
    private var duoGroupItems: [ReaderDuoGroupItem] {
        var items: [ReaderDuoGroupItem] = []
        let pills = fanPills
        if let settings = pills.first(where: { $0.id == "settings" }) {
            items.append(ReaderDuoGroupItem(
                id: settings.id, accessibilityLabel: settings.title, text: "Aa",
                isOn: router.panel == .readerDisplay,
                action: {
                    if router.panel == .readerDisplay {
                        router.panel = .none
                    } else {
                        openPanel(.readerDisplay, from: .settings)
                    }
                }
            ))
        }
        if let contents = pills.first(where: { $0.id == "contents" }) {
            items.append(ReaderDuoGroupItem(
                id: contents.id, accessibilityLabel: contents.title, systemImage: contents.systemImage,
                isOn: router.panel == .readerChapters,
                action: {
                    contentsSegment = .chapters
                    openPanel(.readerChapters, from: .contents)
                }
            ))
        }
        let actions = fanRoundActions
        for id in ["bookmark", "readAloud"] {
            guard let action = actions.first(where: { $0.id == id }) else { continue }
            items.append(ReaderDuoGroupItem(
                id: action.id, accessibilityLabel: action.accessibilityLabel,
                systemImage: action.systemImage, isOn: action.isEmphasized,
                isEnabled: action.isEnabled, action: action.action
            ))
        }
        return items
    }

    private func duoMoreMenu(buttonSize: CGSize) -> ReaderFanMenu {
        ReaderFanMenu(
            pills: fanPills,
            shareURL: shareURL,
            roundActions: fanRoundActions,
            accentColor: themeManager.effectiveTint,
            groupButtonSize: buttonSize
        )
    }

    /// The compact bar's title row, on every layout since T-627 (`iPhone-Reader`).
    private func compactPositionBar(_ summary: ReaderPositionSummary) -> ReaderPositionCardCompact {
        ReaderPositionCardCompact(title: work.title, chapter: summary.chapterShortLabel)
    }

    /// The iPhone chrome's state: opening pill, position bar or end card, and what the menu holds.
    private var phoneChrome: ReaderPhoneChrome {
        .resolve(hasPresentedFirstPage: book.hasPresentedFirstPage, endCardPresented: book.endCard.presented != nil)
    }

    /// Close and the bottom pill, which on the iPhone also stay up while the book opens.
    private var showsCloseChrome: Bool {
        ReaderChromeTopBar.showsClose(
            chromeVisible: chromeVisible, isFailed: isFailed,
            isOpening: chromeLayout == .standard && !book.hasPresentedFirstPage
        )
    }

    /// Physical left/right as leading/trailing in this layout direction.
    private func physicalAlignment(right: Bool) -> Alignment {
        (layoutDirection == .leftToRight) == right ? .trailing : .leading
    }

    @ViewBuilder
    private var duoTopLayer: some View {
        switch chromeLayout {
        case .standard:
            EmptyView()
        case let .rail(bar):
            let placement = duoPlacement
            let onRight = bar != .left
            let edge: Edge.Set = (layoutDirection == .leftToRight) == onRight ? .trailing : .leading
            ReaderChromeFadePresence(isVisible: chromeVisible) {
                ReaderDuoRail(items: duoGroupItems, tint: duoTint, onClose: dismissReader) {
                    duoMoreMenu(buttonSize: ReaderDuoActionGroup<EmptyView>.railButtonSize)
                }
                .padding(edge, max(0, placement.railCenterInset - ReaderDuoChromePlacement.railWidth / 2))
                .padding(.top, placement.railTop)
                .frame(maxWidth: .infinity, alignment: physicalAlignment(right: onRight))
                .allowsHitTesting(chromeVisible)
                .accessibilityHidden(!chromeVisible)
            }
        case .foldTopBar:
            ReaderChromeFadePresence(isVisible: chromeVisible) {
                ReaderDuoTopBar(items: duoGroupItems, tint: duoTint, onClose: dismissReader) {
                    duoMoreMenu(buttonSize: ReaderDuoActionGroup<EmptyView>.barButtonSize)
                }
                .padding(.top, book.pageBoxChromeSafeTop)
                .padding(book.pageBoxGeometry.horizontalInsets(in: layoutDirection))
                .allowsHitTesting(chromeVisible)
                .accessibilityHidden(!chromeVisible)
            }
        }
    }

    private var hasChromeBlockingOverlay: Bool {
        router.panel != .none || fanMenuOpen || showingComments || showingWorkDetail
            || showingSpeechSettings || editingNote != nil || correctingPronunciation != nil
            || ao3Actions.showingBookmark || showingBugReport
    }

    /// A turn the reader made hides the controls, like Apple Books (T-562b): not
    /// while anything is open over the page, and not while VoiceOver runs.
    /// Dispatched to the next main turn so the `withAnimation` status-bar hide
    /// runs in its own clean transaction after `currentLocator`/`sliderValue`
    /// settle — otherwise synchronous un-animated writes in `locationDidChange`
    /// caused the status bar to snap off in 1 frame.
    private func hideControlsAfterTurn() {
        guard ReaderChromeAutoHide.hidesControls(
            controlsShowing: chromeVisible, overlayOpen: hasChromeBlockingOverlay,
            voiceOverRunning: UIAccessibility.isVoiceOverRunning
        ) else { return }
        // Commit page digit, chapter time and slider in lockstep without the
        // independent `.numericText()` roll before the opacity fade starts.
        suppressCardNumericAnimation = true
        syncSliderFromPosition(book.readingPosition)
        DispatchQueue.main.async {
            guard ReaderChromeAutoHide.hidesControls(
                controlsShowing: chromeVisible, overlayOpen: hasChromeBlockingOverlay,
                voiceOverRunning: UIAccessibility.isVoiceOverRunning
            ) else {
                suppressCardNumericAnimation = false
                return
            }
            book.setChromeHidden(true)
        }
    }

    /// Themes & Settings in a Duo layout (T-562b): open while the router's panel is
    /// `.readerDisplay` and this reader owns the panel, as the sheet would be.
    private var showsDuoSettingsPanel: Bool {
        chromeLayout.showsSettingsAsPanel && router.panel == .readerDisplay
            && AppRouter.readerOwnsSharedPanel(landingCoversReader: readerPanelSuppressed)
    }

    private var duoSettingsPanelPlacement: ReaderDuoSettingsPanelPlacement? {
        ReaderDuoSettingsPanelPlacement.resolve(
            layout: chromeLayout, chrome: duoPlacement, size: book.pageBoxGeometry.size,
            safe: book.pageBoxGeometry.safeInsets, regions: book.hostRegions,
            chromeTop: book.pageBoxChromeSafeTop, layoutDirection: layoutDirection
        )
    }

    @ViewBuilder
    private var duoSettingsScrimLayer: some View {
        if showsDuoSettingsPanel {
            ReaderDuoPanelScrim { router.panel = .none }
                .transition(.opacity)
        }
    }

    /// An overlay over the page, never a change to its insets: opening or closing it
    /// does not reflow the text.
    @ViewBuilder
    private var duoSettingsPanelLayer: some View {
        // The card and its contents are two layers: closing, the contents go first.
        if showsDuoSettingsPanel, let placement = duoSettingsPanelPlacement {
            ReaderDuoSettingsPanelCard(placement: placement, fill: themeManager.appTheme.cardBackdrop)
                .transition(duoPanelTransition(.card, placement: placement))
        }
        if showsDuoSettingsPanel, let placement = duoSettingsPanelPlacement {
            ReaderDuoSettingsPanel(placement: placement, onClose: { router.panel = .none }) {
                // No NavigationStack here: inside the pushed reader one takes over the
                // app's stack (it popped the reader). The form draws its own header.
                ReaderOptionsForm(
                    panelDone: { router.panel = .none },
                    twoPageSpreadApplies: chromeLayout.allowsTwoPageSpread
                )
                .accentTint(themeManager.effectiveTint, on: themeManager.readerChromeTheme)
                .environment(\.colorScheme, readerPageColors.colorScheme)
            }
            .transition(duoPanelTransition(.contents, placement: placement))
        }
    }

    private func duoPanelTransition(
        _ layer: ReaderPanelGrowTransition.Layer, placement: ReaderDuoSettingsPanelPlacement
    ) -> ReaderPanelGrowTransition {
        let size = book.pageBoxGeometry.size
        let panel = CGRect(
            x: placement.leading(in: size.width, layoutDirection: layoutDirection), y: placement.top,
            width: placement.width, height: placement.height
        )
        return ReaderPanelGrowTransition(
            layer: layer,
            points: .resolve(control: sheetAnchors.frames[.settings], panel: panel, container: size),
            reduceMotion: reduceMotion
        )
    }

    @ViewBuilder
    private var duoBottomLayer: some View {
        if chromeLayout != .standard {
            let placement = duoPlacement
            bottomChromeLayer(left: placement.barLeft, right: placement.barRight)
                .allowsHitTesting(!showsDuoSettingsPanel)
        }
    }
}

/// Live active occlusion frames in full-host coordinates for `ReadiumBook`.
/// UIKit's `viewSafeAreaInsetsDidChange` fires before iOS 27.1 activates the
/// vertical bar's status-block occlusion (~14 ms later) and never fires again;
/// SwiftUI's `GeometryProxy.reservedRegions` updates live when it activates.
private struct ReaderOcclusionProbe: View {
    struct Snapshot: Equatable {
        var size: CGSize
        var frames: [CGRect]
    }

    let onChange: ([CGRect], CGSize) -> Void

    var body: some View {
        if #available(iOS 27.1, *) {
            GeometryReader { proxy in
                let snapshot = Snapshot(
                    size: proxy.size,
                    frames: proxy.reservedRegions(kind: .occlusion, layoutDirectionBehavior: .fixed)
                        .filter(\.isActive)
                        .map(\.frame)
                )
                Color.clear
                    .onAppear { onChange(snapshot.frames, snapshot.size) }
                    .onChange(of: snapshot) { _, next in onChange(next.frames, next.size) }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Book pose and tabletop, from the same reserved regions as the dashboard.
/// A hinge-status change re-reads those regions. The angle is not a detector,
/// and this view does not write the stored two-page setting.
private struct ReaderFoldProbe: View {
    @Binding var bookPose: Bool
    @Binding var tabletopPose: Bool
    /// Bumped only when the hinge status appears, disappears, or changes.
    /// An angle update with the same status does not re-read the fold.
    @State private var hingeTick = 0
    @State private var loggedPose: String?

    var body: some View {
        GeometryReader { proxy in
            let regions = AdaptiveContentRegions(viewport: proxy)
            Color.clear
                .onAppear { publish(regions) }
                .onChange(of: regions) { _, next in publish(next) }
                .onChange(of: hingeTick) { _, _ in publish(regions) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .background { HingeStatusRefresh(tick: $hingeTick) }
    }

    /// `-ReadiumCurlDebug YES`. The navigator reads the same process arguments.
    private static let curlDebugLogging: Bool = {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-ReadiumCurlDebug"), index + 1 < args.count else {
            return false
        }
        return args[index + 1] == "YES"
    }()

    private func publish(_ regions: AdaptiveContentRegions) {
        let book = regions.isBookPose
        let table = regions.isTabletopPose
        let pose = "\(book)|\(table)|\(regions.panes.count)|\(regions.activeReservations.count)"
        if pose != loggedPose {
            loggedPose = pose
            let width = Int(regions.safeBounds.width.rounded())
            let height = Int(regions.safeBounds.height.rounded())
            // Same switch as the navigator's curl lines: `-ReadiumCurlDebug YES`.
            if Self.curlDebugLogging {
                Log.epub.info("fold-pose book=\(book, privacy: .public) tabletop=\(table, privacy: .public) panes=\(regions.panes.count, privacy: .public) reservations=\(regions.activeReservations.count, privacy: .public) size=\(width, privacy: .public)x\(height, privacy: .public)")
            }
        }
        bookPose = book
        tabletopPose = table
    }
}

/// Re-reads reserved regions when the hinge status changes and the bounds
/// do not. An angle-only update does not bump the tick. Below iOS 27.1 the
/// view is empty: `onHingeChange` is not on the deployment target.
private struct HingeStatusRefresh: View {
    @Binding var tick: Int

    var body: some View {
        if #available(iOS 27.1, *) {
            Color.clear.onHingeChange { previous, next in
                guard previous.hinge?.status != next.hinge?.status else { return }
                tick += 1
            }
        } else {
            Color.clear
        }
    }
}

#endif

/// Reference-typed cache for `ReadiumReaderView.readingLogChapter`: mutating it never re-renders.
private final class ChapterHrefLookup {
    var generation = -1
    var positions: [String: ReadingLogService.ChapterPosition] = [:]
}
