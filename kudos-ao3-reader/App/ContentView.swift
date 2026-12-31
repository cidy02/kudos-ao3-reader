import SwiftData
import SwiftUI
import WebKit
#if canImport(UIKit)
import UIKit
#endif

/// Root of the app. On macOS it's a sidebar split with the Settings button pinned
/// at the bottom of the sidebar; on iOS it's an adaptive tab bar / sidebar.
struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Namespace private var speechPlayerZoom
    /// The work the mini player opened, shown over the current tab.
    @State private var speechReaderWork: CanonicalWork?
    /// True until the cover has finished closing: the tabs must not present a sheet it still holds.
    @State private var readerCoverOnScreen = false
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var router = AppRouter()
    @State private var externalImport: ExternalFileImport
    @State private var importConfirmationOnScreen = false
    @State private var pendingImportedReader: ExternalImportReaderRequest?
    @State private var importedReader: ExternalImportReaderRequest?
    @State private var privacyGate = PrivacyGate()
    @State private var theme = ThemeManager()
    @State private var auth: AO3AuthService
    @State private var inboxModel = AO3InboxModel()
    @State private var downloadQueue = DownloadQueue()
    @State private var actionToast = ActionToastCenter()
    #if os(iOS)
    @State private var speech = ReaderSpeechController()
    @AppStorage("hideMatureContent") private var hideMature = true
    #endif
    @State private var subscriptionScan = SubscriptionScanService.shared
    @State private var followedTagUpdates = FollowedTagUpdateStore.shared
    #if os(iOS)
    @State private var mailSubscriptionDriver = MailSubscriptionDriver()
    #endif

    /// First-launch onboarding gate, persisted locally.
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false
    /// Persisted independently of SwiftUI's tab chrome so the removed Account tab
    /// can migrate to Home + its sheet on first launch after T-460.
    @AppStorage("selectedAppTab") private var storedTab = AppTab.home.rawValue
    @State private var didRestoreStoredTab = false
    /// Library Sync Folder onboarding gates — separate from the welcome gate above so
    /// completing one never implies the other. Mirrors FolderSyncOnboardingState's keys
    /// so this view re-renders when either changes (a plain UserDefaults read wouldn't).
    @AppStorage(FolderSyncOnboardingState.configuredKey) private var hasConfiguredSyncFolder = false
    @AppStorage(FolderSyncOnboardingState.permanentlyDismissedKey)
    private var syncOnboardingDismissedPermanently = false
    /// In-memory only — dismissing without "Don't remind me again" should still let the
    /// user into the app for the rest of THIS launch, without touching either persisted
    /// flag above (so it reappears next launch, per the required behavior).
    @State private var dismissedSyncFolderOnboardingThisSession = false
    /// Shake-to-report bug reporter (also reachable from Settings → About).
    @State private var showingBugReport = false
    @State private var bugReportOpenedFromShake = false
    /// Set by the "New Idea" App Intent (Shortcuts, Spotlight, Siri, Action button).
    @State private var newIdeaRequest = NewIdeaRequest.shared
    #if DEBUG
    @State private var showingDebugLogin = false
    @State private var debugDismissedWelcome = false
    @State private var debugDismissedProtectLibrary = false
    #endif
    /// Changelog entries this device hasn't seen yet — empty means no "What's New"
    /// sheet. Populated once onboarding is done (a fresh install has nothing to
    /// show; the welcome flow covers that case instead).
    @State private var whatsNewEntries: [ChangelogEntry] = []
    #if os(iOS)
    /// The screen snapshot grabbed at shake time, offered for attaching to the report.
    @State private var bugReportScreenshot: UIImage?
    #endif

    init(externalImport: ExternalFileImport? = nil, auth: AO3AuthService? = nil) {
        _externalImport = State(initialValue: externalImport ?? ExternalFileImport())
        _auth = State(initialValue: auth ?? AO3AuthService())
    }

    var body: some View {
        @Bindable var router = router
        rootSheets(on: contentWithImportFeedback, isHost: !readerCoverIsUp)
            // Readers under the link-landing sheet must not present or clear the
            // shared panel. The sheet itself opts back in.
            .environment(\.readerPanelSuppressed, router.isPresentingLinkedWork)
            // Warms WebKit at launch instead of on first real use (the AO3 login
            // sheet, or Browse) — see WebKitPrewarmView.
            .background { WebKitPrewarmView() }
            // Overlay first so the environments below wrap it too — otherwise the
            // banner sits outside the .environment scope and can't find the queue.
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    SubscriptionScanBanner()
                    #if !os(iOS)
                    DownloadQueueProgressView()
                    #endif
                }
            }
            // Account sheet presentation lives inside `duoLayoutProbe()` (in
            // `IOSTabShell` on iOS, or directly below on macOS/visionOS) so iOS reads
            // `\.duoLayout` and yields to HomeView's trailing inspector on Open/Book Duo.
            #if !os(iOS)
            .sheet(isPresented: $router.isPresentingAccount, onDismiss: {
                router.finalizeAccountDismissal()
            }) {
                AccountView()
                    .overlay(alignment: .bottom) { UndoToastOverlay() }
            }
            #endif
            #if DEBUG
            .overlay {
                if DebugLaunchRoute.value == "comments" { CommentsDemoView() }
            }
            .sheet(isPresented: $showingDebugLogin) { DebugLoginView() }
            .task { if DebugLaunchRoute.opensLogin { showingDebugLogin = true } }
            // `-KudosDebugRoute bugreport`: the shake-to-report sheet, for side-by-side shots.
            .task {
                if DebugLaunchRoute.value == "bugreport" {
                    bugReportOpenedFromShake = true
                    showingBugReport = true
                }
            }
            // `-KudosDebugRoute newidea`: the New Idea sheet the App Intent opens (T-576e), for screenshots.
            .task { if DebugLaunchRoute.value == "newidea" { NewIdeaRequest.shared.request() } }
            #if os(iOS)
            .task { await DebugLaunchRoute.runRotations() }
            #endif
            #endif
            .environment(router)
            .environment(privacyGate)
            .environment(theme)
            .environment(auth)
            .environment(inboxModel)
            .environment(downloadQueue)
            .environment(actionToast)
            // A queue run AO3 or the network stopped says why, once.
            .onChange(of: downloadQueue.stopNotice) { _, notice in
                guard notice != nil, let message = downloadQueue.takeStopNotice() else { return }
                actionToast.showNotice(message)
            }
            .environment(subscriptionScan)
            .environment(followedTagUpdates)
            #if os(iOS)
            .environment(speech)
            .environment(mailSubscriptionDriver)
            .onAppear {
                installSpeechPositionSaver()
                mailSubscriptionDriver.insightsModelContainer = modelContext.container
            }
            .onChange(of: speechMetadataIsConcealed, initial: true) { _, concealed in
                speech.setConcealsNowPlayingMetadata(concealed)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background {
                    speech.saveDetachedPositionForBackground()
                }
                if phase == .active {
                    // Pictures of HTML copies that were still arriving when the app closed.
                    Task { await AO3HTMLPictureSaver.shared.resume() }
                }
            }
            .background {
                MatureContentSnapshotCover(gate: privacyGate, hasActiveReveals: privacyGate.hasActiveReveals)
            }
            #else
            .onChange(of: scenePhase) { _, phase in
                privacyGate.handleScenePhase(phase)
            }
            #endif
            .onAppear { auth.insightsModelContainer = modelContext.container }
            .onChange(of: auth.username, initial: true) { _, username in
                privacyGate.noteSignedInAccount(username)
                subscriptionScan.adopt(
                    authenticationScope: AO3AuthorProfileFetcher.authenticationScope(for: auth)
                )
            }
            // The app theme drives the whole app's light/dark appearance (the reader
            // overrides this for itself when its theme is unlinked).
            .preferredColorScheme(theme.appTheme.colorScheme)
            // App controls and chrome use the reader's accent (Sepia keeps its warm
            // brown); subject colours stay in identity text, artwork and washes.
            .accentTint(theme.effectiveTint, on: theme.appTheme)
            // Segmented controls (UISegmentedControl) draw a white selected segment
            // in Sepia's light scheme; warm them via the appearance proxy. Reset for
            // Light/Dark. `initial` covers launch; new controls pick it up on change.
            .onChange(of: theme.appTheme, initial: true) { _, appTheme in
                applySegmentedControlAppearance(for: appTheme)
            }
            // The *fallback* tint, for anything that renders without inheriting the
            // `.tint` above. See `applyWindowTint` for why that happens at all.
            .onChange(of: theme.accentInk, initial: true) { _, tint in
                applyWindowTint(tint)
            }
            // Folder-sync queries live in a sibling observer so library mutations
            // don't re-render the whole TabView (which was hitching Liquid Glass).
            .background { FolderSyncObserver() }
            .task {
                if !didRestoreStoredTab {
                    didRestoreStoredTab = true
                    router.restoreSelection(from: storedTab)
                }
                // Yield first so the initial tab chrome (Liquid Glass) can paint before
                // we burn the main actor on session restore / full-library normalize.
                await Task.yield()
                await auth.restoreSession()
                ReadingQueueService.ensureSavedForLaterQueue(in: modelContext)
                #if DEBUG
                DemoLibrary.clearSentinelIDs(in: modelContext)
                DemoLibrary.seedIfRequested(in: modelContext)
                DebugLaunchRoute.prepareShot()
                DebugLaunchRoute.applyTab(router)
                #endif
                // Another yield before walking every SavedWork + fileExists — that used
                // to hitch the first tab switch if it still had the main actor.
                await Task.yield()
                ReadingQueueService.normalizeAllQueuedWorks(in: modelContext)
                await PersistenceMigrationService.runIfNeeded(in: modelContext)
                // Independent of folder sync — a local Recently Deleted item past its
                // 90-day window is swept whether or not Auto Sync is even on.
                PreservedWorkService.sweepExpired(in: modelContext)
                if BackupImportActivity.shared.takeUnfinished() {
                    actionToast.showNotice(
                        "Kudos closed before a backup was fully imported. Import it again for the rest."
                    )
                }
                // Phone test build: HTML copies whose work is gone (see the function).
                AO3HTMLLibraryStore.removeOrphanedCopies(in: modelContext)
                DownloadRecordUndo.dropLeftovers(in: modelContext)
                // Backfills the derived search text for records that predate indexing,
                // arrived via an older backup, or were indexed under an older schema.
                await WorkSearchIndex.rebuildIfNeeded(in: modelContext)
            }
            .onChange(of: router.selection) { _, selection in
                guard selection != .account else { return }
                storedTab = selection.rawValue
            }
            // "Open in Kudos" from Files, Safari, Reddit, AirDrop — the way a
            // community-redistributed copy actually reaches the app. Converts
            // non-EPUB formats on the way in; see ExternalFileImport.
            .onOpenURL { url in
                if AO3Link(url).kind != .notAO3 {
                    router.openAO3Link(url)
                } else {
                    Task { await externalImport.handle(url) }
                }
            }
            .sheet(isPresented: Binding(
                get: { !readerCoverIsUp && externalImport.pendingImport != nil },
                set: { _ in }
            ), onDismiss: { importConfirmationOnScreen = false }) {
                if let pending = externalImport.pendingImport {
                    DownloadDateImportConfirmation(
                        imports: [pending],
                        onCancel: { externalImport.cancelPendingImport() }
                    ) { selections in
                        guard let selection = selections.first else { return }
                        Task { await externalImport.confirm(selection, in: modelContext) }
                    }
                    .interactiveDismissDisabled()
                    .onAppear { importConfirmationOnScreen = true }
                }
            }
            // Shake the device to report a bug, from anywhere in the app (iOS).
            .onShake {
                #if os(iOS)
                // Grab the screen now, before the report sheet covers it.
                bugReportScreenshot = ScreenshotCapture.captureKeyWindow()
                #endif
                bugReportOpenedFromShake = true
                showingBugReport = true
            }
            .newIdeaSheetPresenter(request: newIdeaRequest, theme: theme)
            .onAppear {
                #if DEBUG
                if DebugLaunchRoute.pageRoute == "welcome" || DebugLaunchRoute.pageRoute == "protectlibrary" {
                    return
                }
                #endif
                if hasCompletedOnboarding {
                    whatsNewEntries = Changelog.unseenEntries()
                }
            }
            .sheet(isPresented: Binding(
                get: { !whatsNewEntries.isEmpty },
                set: { if !$0 { whatsNewEntries = [] } }
            )) {
                WhatsNewView(entries: whatsNewEntries) {
                    Changelog.markSeen()
                    whatsNewEntries = []
                }
                .environment(theme)
                .accentTint(theme.effectiveTint, on: theme.appTheme)
            }
        // First-launch welcome, then (once that's done) sync-folder onboarding — never
        // both at once, never sync-onboarding in place of welcome. The theme is
        // re-injected because presented covers/sheets don't inherit it here.
        #if os(iOS)
            .fullScreenCover(isPresented: onboardingPresented) {
                WelcomeView(onContinue: { hasCompletedOnboarding = true })
                    .environment(theme)
                    .accentTint(theme.effectiveTint, on: theme.appTheme)
            }
        #else
            .sheet(isPresented: onboardingPresented) {
                WelcomeView(onContinue: { hasCompletedOnboarding = true })
                    .environment(theme)
                    .accentTint(theme.effectiveTint, on: theme.appTheme)
            }
        #endif
            .sheet(isPresented: syncFolderOnboardingPresented) {
                SyncFolderOnboardingView(onFinished: { dismissedSyncFolderOnboardingThisSession = true })
                    .environment(theme)
                    .accentTint(theme.effectiveTint, on: theme.appTheme)
            }
    }

    /// The sheets an AO3 link or a shake opens from anywhere, presented by whichever is on top: the
    /// tabs, or the reader the mini player opened over them. SwiftUI holds a root sheet back until
    /// that cover closes, so a work link in the book looked dead.
    @ViewBuilder
    private func rootSheets(on view: some View, isHost: Bool) -> some View {
        @Bindable var router = router
        view
            // AO3 website sheet is root-hosted so `router.open` never switches the
            // user into Browse — Done returns them to the tab they left.
            .sheet(isPresented: hosted(router.webBrowserPresentation, isHost), onDismiss: {
                router.webBrowserDidDismiss()
            }) {
                AO3WebBrowserView()
            }
            .sheet(isPresented: Binding(
                get: {
                    isHost && router.isPresentingLinkedWork && !router.isPresentingAccount
                        && router.canPresentLinkedWorkOverPanel && !showingBugReport
                        && whatsNewEntries.isEmpty && externalImport.pendingImport == nil
                        && !onboardingPresented.wrappedValue && !syncFolderOnboardingPresented.wrappedValue
                },
                set: { router.isPresentingLinkedWork = $0 }
            ), onDismiss: {
                router.linkedWorkDidDismiss()
            }) {
                if let link = router.pendingWorkLink {
                    LinkedWorkLandingView(workID: link.id, chapterID: link.chapterID)
                        .id(router.workLinkEpoch)
                }
            }
            .sheet(isPresented: hosted($router.isPresentingLinkedWorkLogin, isHost), onDismiss: {
                router.linkedWorkLoginSheetDidDismiss(
                    isLoggedIn: auth.isLoggedIn,
                    sessionGeneration: auth.sessionGeneration
                )
            }) {
                if let link = router.pendingLoginWorkLink {
                    AO3LoginView(
                        contextMessage: "Restricted work",
                        contextURL: AO3Client.workURL(workID: link.id),
                        contextDetail: BrowseBoardCopy.restrictedWorkMessage
                    )
                }
            }
            .sheet(isPresented: hosted($showingBugReport, isHost), onDismiss: {
                bugReportOpenedFromShake = false
                #if os(iOS)
                bugReportScreenshot = nil
                #endif
            }) {
                #if os(iOS)
                BugReportView(openedFromShake: bugReportOpenedFromShake, screenshot: bugReportScreenshot)
                    .environment(theme)
                    .accentTint(theme.effectiveTint, on: theme.appTheme)
                #else
                BugReportView(openedFromShake: bugReportOpenedFromShake)
                    .environment(theme)
                    .accentTint(theme.effectiveTint, on: theme.appTheme)
                #endif
            }
    }

    private func hosted(_ binding: Binding<Bool>, _ isHost: Bool) -> Binding<Bool> {
        Binding(get: { isHost && binding.wrappedValue }, set: { binding.wrappedValue = $0 })
    }

    private var readerCoverIsUp: Bool {
        #if os(iOS)
        speechReaderWork != nil || importedReader != nil || readerCoverOnScreen
        #else
        importedReader != nil
        #endif
    }

    private var contentWithImportFeedback: some View {
        content
            .sheet(item: importResult, onDismiss: {
                // Wait until the result sheet has closed before opening the reader.
                importedReader = pendingImportedReader
                pendingImportedReader = nil
            }) { notice in
                ExternalImportResultView(notice: notice, onDone: { externalImport.notice = nil }) { request in
                    pendingImportedReader = request
                    externalImport.notice = nil
                }
            }
            #if os(iOS)
            .fullScreenCover(item: $importedReader, onDismiss: { readerCoverOnScreen = false }) { request in
                importedReaderView(request)
                    .onAppear { readerCoverOnScreen = true }
            }
            #else
            .sheet(item: $importedReader) { request in importedReaderView(request) }
            #endif
    }

    private var importResult: Binding<ExternalFileImport.Notice?> {
        Binding(
            get: { readerCoverIsUp || importConfirmationOnScreen ? nil : externalImport.notice },
            set: { if !readerCoverIsUp && !importConfirmationOnScreen { externalImport.notice = $0 } }
        )
    }

    private func importedReaderView(_ request: ExternalImportReaderRequest) -> some View {
        rootSheets(on: NavigationStack {
            LocalWorkDestinationView(destination: request.destination).standaloneWorkDestinations()
        }, isHost: true)
    }

    #if os(iOS)
    /// Something is about to show on the tabs underneath the reader cover.
    private var opensUnderReaderCover: Bool {
        router.pendingTagSearch != nil || router.pendingTagWorks != nil || router.pendingLibraryTag != nil
            || router.isPresentingAccount || externalImport.pendingImport != nil || externalImport.notice != nil
    }
    #endif

    /// Presents onboarding until the user completes it (persisted via `@AppStorage`).
    private var onboardingPresented: Binding<Bool> {
        Binding(
            get: {
                #if DEBUG
                if DebugLaunchRoute.pageRoute == "welcome" { return !debugDismissedWelcome }
                if DebugLaunchRoute.pageRoute == "protectlibrary" { return false }
                #endif
                return !hasCompletedOnboarding
            },
            set: { isPresented in
                #if DEBUG
                if DebugLaunchRoute.pageRoute == "welcome" && !isPresented {
                    debugDismissedWelcome = true
                }
                #endif
                if !isPresented { hasCompletedOnboarding = true }
            }
        )
    }

    /// Presents once welcome is done and sync-folder onboarding hasn't been configured
    /// or permanently dismissed. Dismissing without "Don't remind me again" doesn't touch
    /// either persisted flag — `dismissedSyncFolderOnboardingThisSession` is what actually
    /// closes the cover for the rest of this launch, so it correctly reappears next time.
    ///
    /// A connected folder suppresses it outright, whatever the flag says. The
    /// flag is set when a folder is chosen, but it only ever *started* true
    /// after onboarding's own connect, so anyone who picked their folder in
    /// Settings kept being asked to enable sync they had already enabled.
    /// Asking the service is the truth; the flag is a record of the answer.
    /// It still counts on its own, so someone who connected and then
    /// deliberately disconnected is not asked all over again.
    private var syncFolderOnboardingPresented: Binding<Bool> {
        Binding(
            get: {
                #if DEBUG
                if DebugLaunchRoute.pageRoute == "protectlibrary" { return !debugDismissedProtectLibrary }
                if DebugLaunchRoute.pageRoute == "welcome" { return false }
                #endif
                return hasCompletedOnboarding
                    && whatsNewEntries.isEmpty
                    && !hasConfiguredSyncFolder
                    && !FolderSyncService.snapshot().isConnected
                    && !syncOnboardingDismissedPermanently
                    && !dismissedSyncFolderOnboardingThisSession
            },
            set: { isPresented in
                #if DEBUG
                if DebugLaunchRoute.pageRoute == "protectlibrary" && !isPresented {
                    debugDismissedProtectLibrary = true
                }
                #endif
                if !isPresented { dismissedSyncFolderOnboardingThisSession = true }
            }
        )
    }

    /// Warms `UISegmentedControl` for Sepia (resets to default for Light/Dark).
    /// Colors are bridged from `ReaderTheme`'s existing semantic surface/text
    /// tokens — the same ones `.appThemedRows()`/`.appThemedScroll()` use for
    /// every Sepia Form/List row — instead of restating their RGB values here, so
    /// this proxy can never silently drift out of sync with the rest of the Sepia
    /// palette.
    /// Pushes the theme tint down to UIKit, which is where SwiftUI resolves an accent
    /// colour when the `.tint` environment value does not reach a view.
    ///
    /// Symptom this fixes: an icon that turns **system blue** after you interact with
    /// it — tap a button, dismiss the confirmation, and its symbol comes back in the
    /// wrong colour while the label beside it stays themed. It is not random. The app
    /// had *no* accent colour of its own: no `AccentColor` asset, no
    /// `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME`, so its default tint was the
    /// system's blue and the 39 `.tint(...)` call sites were the only thing painting
    /// over it. Anything re-rendered outside one of those subtrees — which is what a
    /// presentation being dismissed causes — falls back to the default and shows blue.
    ///
    /// Two layers now, because one is not enough:
    /// - the `AccentColor` asset makes the *compiled-in* default AO3 red rather than
    ///   blue, covering every path, including ones not yet found;
    /// - this makes the running default the *current* theme, since Sepia's warm brown
    ///   and a user-chosen accent are not knowable at build time.
    ///
    /// `tintColor` inherits down the whole UIKit hierarchy that SwiftUI hosts render
    /// into, so setting it on the window reaches views the environment misses.
    private func applyWindowTint(_ tint: Color) {
        #if canImport(UIKit)
        let color = UIColor(tint)
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.tintColor = color
            }
        }
        #endif
    }

    private func applySegmentedControlAppearance(for readerTheme: ReaderTheme) {
        #if canImport(UIKit)
        let proxy = UISegmentedControl.appearance()
        guard readerTheme == .sepia else {
            proxy.selectedSegmentTintColor = nil
            proxy.backgroundColor = nil
            proxy.setTitleTextAttributes(nil, for: .normal)
            proxy.setTitleTextAttributes(nil, for: .selected)
            return
        }
        // Recessed warm track + raised light-cream selected segment + brown text —
        // the same appBaseBackground/appElevatedBackground/textColor pairing every
        // other Sepia surface already uses (ReaderStyle.swift).
        proxy.backgroundColor = readerTheme.appBaseBackground.map(UIColor.init)
        proxy.selectedSegmentTintColor = readerTheme.appElevatedBackground.map(UIColor.init)
        let brown = UIColor(readerTheme.textColor)
        proxy.setTitleTextAttributes([.foregroundColor: brown], for: .normal)
        proxy.setTitleTextAttributes([.foregroundColor: brown], for: .selected)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        sidebarSplit
        #elseif os(iOS)
        IOSTabShell(
            destination: destination(for:),
            readerCoverIsUp: speechReaderWork != nil,
            speechAccessory: {
                readerSpeechAccessory
                    .matchedTransitionSource(id: "speechPlayer", in: speechPlayerZoom)
            }
        )
        // The mini player opens the reader over the current tab, growing out of the
        // player and shrinking back into it, as Music does (owner audit, 2026-11-30).
        .fullScreenCover(item: $speechReaderWork, onDismiss: { readerCoverOnScreen = false }) { target in
            if let work = target.local {
                rootSheets(on: NavigationStack {
                    BookReaderView(work: work, remote: target.remote, preferredCopy: speech.sessionCopy)
                }, isHost: true)
                    // The tabs' own is under this cover.
                    .overlay(alignment: .bottom) { UndoToastOverlay() }
                    .onAppear { readerCoverOnScreen = true }
                    .navigationTransition(.zoom(sourceID: "speechPlayer", in: speechPlayerZoom))
            }
        }
        // A tag or author link inside that reader navigates the tabs underneath: close the
        // reader so the user sees where they went. The tab may already be the selected one.
        .onChange(of: router.selection) {
            speechReaderWork = nil
            importedReader = nil
        }
        .onChange(of: router.authorProfileNavigationEpoch) {
            // A linked work's own sheet pushes the author itself.
            if !router.isPresentingLinkedWork {
                speechReaderWork = nil
                importedReader = nil
            }
        }
        .onChange(of: opensUnderReaderCover) { _, opens in
            if opens {
                speechReaderWork = nil
                importedReader = nil
            }
        }
        .onChange(of: newIdeaRequest.requestID) {
            speechReaderWork = nil
            importedReader = nil
        }
        .duoLayoutProbe()
        #else
        visionTabs
        #endif
    }

    /// The global Search action, shown as a sidebar footer (macOS) / tab accessory
    /// (visionOS). Settings now lives in the Account tab.
    private var searchButton: some View {
        Button {
            router.selection = .search
        } label: {
            Label("Search", systemImage: "magnifyingglass")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The detail content for the selected section.
    ///
    /// Heavy tabs (Home / Library) paint only their title first so the tab bar's
    /// Liquid Glass morph can finish; real content mounts after a short hold and
    /// then stays warm for later switches. Lighter tabs use a blank shell only.
    @ViewBuilder
    private func destination(for tab: AppTab) -> some View {
        Group {
            switch tab {
            case .home:
                ProgressiveTabContent(shell: .titled("Home")) { HomeView() }
            case .library:
                ProgressiveTabContent(shell: .titled("Library")) { LibraryView() }
            case .writing:
                ProgressiveTabContent(shell: .blank) { WritingStudioView() }
            case .browse:
                ProgressiveTabContent(shell: .blank) { BrowseView() }
            case .account:
                // Defensive only: restored `.account` values migrate before this is
                // selected, and Account is no longer present in `mainTabs`.
                ProgressiveTabContent(shell: .blank) { HomeView() }
            case .search:
                ProgressiveTabContent(shell: .blank, shellDuration: .milliseconds(80)) {
                    SearchView()
                }
            }
        }
        .overlay(alignment: .bottom) {
            if router.selection == tab {
                UndoToastOverlay()
            }
        }
    }

    // MARK: macOS — sidebar with Settings pinned at the bottom

    private var sidebarSplit: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                ForEach(router.mainTabs) { tab in
                    Label(tab.title, systemImage: tab.symbol).tag(tab)
                }
            }
            .accentFill()
            .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
            .safeAreaInset(edge: .bottom) {
                searchButton
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
        } detail: {
            destination(for: router.selection)
        }
    }

    private var sidebarSelection: Binding<AppTab?> {
        Binding(
            get: { router.selection },
            set: { if let new = $0 { router.selection = new } }
        )
    }

    #if !os(macOS) && !os(iOS)
    // MARK: visionOS — adaptive tab bar / sidebar with Search accessory

    private var visionTabs: some View {
        @Bindable var router = router
        return TabView(selection: $router.selection) {
            ForEach(router.mainTabs) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    destination(for: tab)
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        #if os(visionOS)
        .tabViewBottomAccessory {
            searchButton
        }
        #endif
    }
    #endif

    // MARK: iOS — adaptive tab bar / sidebar (hosted in IOSTabShell inside duoLayoutProbe)

    #if os(iOS)
    private var readerSpeechAccessory: some View {
        let work = speechAccessoryWork
        let concealed = speechMetadataIsConcealed
        let title = concealed || speech.sessionTitle.isEmpty ? "Reading Aloud" : speech.sessionTitle
        let subtitle = concealed ? nil : speech.accessorySubtitle

        return HStack(spacing: 6) {
            Button(action: openSpeechReader) {
                HStack(spacing: 10) {
                    if let work, !concealed {
                        GeneratedCoverView(
                            recipe: work.generatedCoverRecipe, width: 30,
                            epubURL: work.coverArtURL, epubWorkID: work.id, height: 40,
                            showsWords: false, cornerRadius: 6, coverArtPreference: work.coverArtPreferenceRaw
                        )
                        .accessibilityHidden(true)
                    } else {
                        Image(systemName: "waveform")
                            .foregroundStyle(.accentInk)
                            .symbolEffect(.variableColor.iterative, isActive: speech.isPlaying && !reduceMotion)
                            .frame(width: 30)
                            .accessibilityHidden(true)
                    }

                    ViewThatFits(in: .vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            speechAccessoryTitle(title)
                            if let subtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                        speechAccessoryTitle(title)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SystemReadAloudBoardCopy.readerLabel(title: title, subtitle: subtitle))
            .accessibilityHint(concealed ? "Reveals the hidden work" : "Opens the reader")

            Button { speech.toggle(from: nil) } label: {
                Image(systemName: speech.isPlaying ? "pause.fill" : "play.fill")
                    .foregroundStyle(.primary)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(unlessReduced: .snappy, value: speech.isPlaying)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(speech.isPlaying ? "Pause" : "Play")

            Button { speech.stop() } label: {
                Image(systemName: "stop.fill")
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop Reading Aloud")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        // The system owns the accessory height. Keep the full title and position
        // in its VoiceOver label when the visual title condenses to fit.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func speechAccessoryTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
    }

    private func installSpeechPositionSaver() {
        let context = modelContext
        speech.onSavePosition = {
            workID, locatorString, sections, event, date, sessionProgressStamp in
            let targetID = workID
            var descriptor = FetchDescriptor<SavedWork>(
                predicate: #Predicate { $0.id == targetID }
            )
            descriptor.fetchLimit = 1
            guard let works = try? context.fetch(descriptor), let work = works.first else {
                return .endSession
            }
            // An HTML copy keeps its place, and the date of it, on this device only.
            let isHTML = ReaderCopy(locatorString: locatorString) == .html
            switch ReaderSpeechSessionPolicy.detachedSaveDecision(
                isPendingDeletion: work.isPendingDeletion,
                workProgressStamp: isHTML
                    ? AO3HTMLLibraryStore.placeStamp(forWorkID: workID) : work.progressModifiedAt,
                sessionProgressStamp: sessionProgressStamp
            ) {
            case .endSession:
                return .endSession
            case .suspendWrites:
                return .suspendWrites
            case .write:
                break
            }
            let wrote = ReadiumReaderPersistence.writePosition(
                locatorString,
                to: work,
                sections: sections,
                at: date
            )
            if isHTML { return wrote ? .wrote(progressStamp: date) : .endSession }
            if event.stampsShelf {
                work.markProgressModified(date)
            }
            // A failed save leaves this write in the context; the next boundary's save retries it.
            if context.saveBestEffort(reason: "Saving detached read-aloud position failed") {
                FolderSyncService.markDirty()
            }
            return .wrote(progressStamp: work.progressModifiedAt ?? date)
        }
        speech.onReleaseDetachedWork = { workID in
            guard let work = savedWork(id: workID, in: context) else { return }
            ReadingLogService.handleDetachedSpeech(
                .stopped,
                for: work,
                playbackRate: ReaderSpeechPreferences.rateMultiplier,
                now: Date()
            )
            WorkLifecycle.freeEPUBIfFinished(work, in: context)
        }
        speech.onStatusTransition = { workID, status, isReaderOpen in
            guard let work = savedWork(id: workID, in: context) else { return }
            let mapped: ReadingLogService.DetachedSpeechState = switch status {
            case .playing: .playing
            case .paused: .paused
            case .stopped, .unavailable: .stopped
            }
            let isBackgrounded = UIApplication.shared.applicationState == .background
            ReadingLogService.handleSpeechStatusChange(
                mapped,
                isReaderOpen: isReaderOpen,
                isBackgrounded: isBackgrounded,
                for: work,
                playbackRate: ReaderSpeechPreferences.rateMultiplier,
                now: Date()
            )
        }
        speech.onPlaybackActivity = { workID, date in
            guard let work = savedWork(id: workID, in: context) else { return }
            ReadingLogService.noteActivity(for: work, now: date)
        }
    }

    private func savedWork(id workID: UUID, in context: ModelContext) -> SavedWork? {
        let targetID = workID
        var descriptor = FetchDescriptor<SavedWork>(
            predicate: #Predicate { $0.id == targetID }
        )
        descriptor.fetchLimit = 1
        return (try? context.fetch(descriptor))?.first
    }

    private var speechAccessoryWork: SavedWork? {
        guard let workID = speech.sessionWorkID else { return nil }
        return savedWork(id: workID, in: modelContext)
    }

    /// Also hides the title from Now Playing on the Lock Screen (line `.onChange(of: speechMetadataIsConcealed)`).
    private var speechMetadataIsConcealed: Bool {
        speechAccessoryWork.map {
            privacyGate.isConcealed(CanonicalWork(local: $0, remote: speech.sessionRemoteWork), enabled: hideMature)
        } ?? false
    }

    private func openSpeechReader() {
        guard let workID = speech.sessionWorkID else { return }
        let targetID = workID
        var descriptor = FetchDescriptor<SavedWork>(
            predicate: #Predicate { $0.id == targetID && !$0.isPendingDeletion }
        )
        descriptor.fetchLimit = 1
        guard let works = try? modelContext.fetch(descriptor), let work = works.first else {
            speech.tearDown()
            return
        }
        // Re-hidden while it plays: the first tap reveals (asking for Face ID when that's on), like a blurred card.
        let target = CanonicalWork(local: work, remote: speech.sessionRemoteWork)
        guard !privacyGate.isConcealed(target, enabled: hideMature) else {
            privacyGate.reveal(target)
            return
        }
        speechReaderWork = target
    }
    #endif
}

#if os(iOS)
enum TabBottomAccessory {
    case none, speech, downloads

    static func active(
        speechActive: Bool, readerOpen: Bool,
        commentAccessoryTab: AppTab?, selectedTab: AppTab, downloadsActive: Bool
    ) -> Self {
        if commentAccessoryTab == selectedTab { return .none }
        if ReaderSpeechSessionPolicy.showsMiniPlayer(
            sessionActive: speechActive,
            readerOpen: readerOpen,
            commentAccessoryTab: commentAccessoryTab,
            selectedTab: selectedTab
        ) { return .speech }
        return downloadsActive ? .downloads : .none
    }
}

/// Reference-backed handoff state so `.sheet`'s `Binding.set`, `onDismiss`, and
/// `.onChange` always mutate the same live presenter state rather than stale copies.
private final class DuoAccountPresentationBox {
    var usesInspector = false
    var presenterState = DuoAccountPresenterState()
    private(set) var sheetOrigin: String?
    private var sheetIsUp = false

    /// Settles the origin on the turn the sheet goes up and leaves it alone after that: a
    /// fold or a consumed route while Account is open would otherwise rebuild its page.
    func noteSheet(isUp: Bool, origin: @autoclosure () -> String?) {
        if isUp, !sheetIsUp { sheetOrigin = origin() }
        sheetIsUp = isUp
    }
}

/// What Account's sheet grows out of and closes into: Home's avatar, when it is on screen
/// and was what asked.
enum AccountSheetOrigin {
    static let avatar = "account"

    /// `opensRoute`: a link or a launch route asked, for a page inside Account.
    /// `homeAtRoot`: Home shows its own toolbar, so not Select mode or a pushed page.
    /// The Duo rail's avatar is no zoom source.
    static func id(onRail: Bool, opensRoute: Bool, homeAtRoot: Bool) -> String? {
        !onRail && !opensRoute && homeAtRoot ? avatar : nil
    }
}

/// Hosts the iOS `TabView` and non-inspector Account sheet inside `duoLayoutProbe()`
/// so both the tab bar (N3/N7) and Account presentation (N5) observe `\.duoLayout`.
private struct IOSTabShell<Destination: View, SpeechAccessory: View>: View {
    private struct AccountPresenterInputs: Equatable {
        let isPresentingAccount: Bool
        let presentsAsSheet: Bool
        let usesInspector: Bool
    }

    @Environment(AppRouter.self) private var router
    @Environment(ReaderSpeechController.self) private var speech
    @Environment(DownloadQueue.self) private var downloadQueue
    @Environment(\.duoLayout) private var duoLayout
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.displayScale) private var displayScale
    /// Once Duo has been observed, stay on `role: .prominent` across fold/rotation
    /// transitions so a single transient layout tick never rebuilds the `TabView`.
    @State private var latchedSeparatesSearchTab = false
    @State private var presentationBox = DuoAccountPresentationBox()
    /// Account's sheet grows out of Home's avatar button (audit #4).
    @Namespace private var accountZoom

    let destination: (AppTab) -> Destination
    /// The mini player opened the reader over everything: keep the player in place
    /// underneath so closing the reader can zoom back into it.
    let readerCoverIsUp: Bool
    @ViewBuilder let speechAccessory: () -> SpeechAccessory

    private var accountPresentation: DuoAccountPresentation {
        duoLayout.accountPresentation(rightToLeft: layoutDirection == .rightToLeft)
    }

    /// On Open/Book landscape Duo, HomeView hosts Account as a trailing inspector
    /// while Home is at its root and out of Select mode; every other pose/state
    /// presents Account as a `.sheet` with its own Done button.
    private var usesAccountInspector: Bool {
        accountPresentation.isInspector
            && router.selection == .home
            && router.isHomeReadyForAccountInspector
    }

    private var presentsAccountAsSheet: Bool {
        duoLayout.presentsAccountAsSheet(
            isPresentingAccount: router.isPresentingAccount,
            onHome: router.selection == .home,
            homeCanHostInspector: router.isHomeReadyForAccountInspector,
            rightToLeft: layoutDirection == .rightToLeft
        )
    }

    private var accountPresenterInputs: AccountPresenterInputs {
        AccountPresenterInputs(
            isPresentingAccount: router.isPresentingAccount,
            presentsAsSheet: presentsAccountAsSheet,
            usesInspector: usesAccountInspector
        )
    }

    private var usesProminentSearchTab: Bool {
        latchedSeparatesSearchTab || duoLayout.separatesSearchTab
    }

    private func accountSheetBinding() -> Binding<Bool> {
        presentationBox.usesInspector = usesAccountInspector
        presentationBox.noteSheet(isUp: presentsAccountAsSheet, origin: AccountSheetOrigin.id(
            onRail: duoLayout.hasVerticalBar,
            opensRoute: router.pendingAccountRoute != nil,
            homeAtRoot: router.isHomeReadyForAccountInspector
        ))
        let box = presentationBox
        return Binding<Bool>(
            get: { presentsAccountAsSheet },
            set: { isPresented in
                // Only clear `isPresentingAccount` when the sheet itself dismissed while
                // in sheet mode — never when a pose/probe update hands off to the inspector.
                if !isPresented, !box.usesInspector {
                    router.isPresentingAccount = false
                }
            }
        )
    }

    private func tabSelectionBinding() -> Binding<AppTab> {
        Binding(
            get: { router.selection },
            set: { next in
                // Close Account's inspector before changing tabs so `presentsAccountAsSheet`
                // never flashes a modal sheet for one frame on the destination tab.
                if next != .home,
                   router.isPresentingAccount,
                   presentationBox.presenterState.owner == .inspector || accountPresentation.isInspector {
                    router.isPresentingAccount = false
                }
                router.selection = next
            }
        )
    }

    var body: some View {
        let accountSheetPresented = accountSheetBinding()
        let accessory = TabBottomAccessory.active(
            speechActive: speech.isSessionActive,
            readerOpen: speech.isReaderOpen && !readerCoverIsUp,
            commentAccessoryTab: router.commentAccessoryTab,
            selectedTab: router.selection,
            downloadsActive: downloadQueue.showsAccessory
        )
        TabView(selection: tabSelectionBinding()) {
            ForEach(router.mainTabs) { tab in
                Tab(value: tab) {
                    destination(tab)
                } label: {
                    if duoLayout.hasVerticalBar {
                        Label {
                            Text(tab.title)
                        } icon: {
                            Image(uiImage: DuoRailTabArtwork.image(
                                title: tab.title,
                                systemImage: router.selection == tab ? tab.selectedSymbol : tab.symbol,
                                scale: displayScale
                            ))
                            .renderingMode(.template)
                        }
                        .accessibilityShowsLargeContentViewer {
                            Label(tab.title, systemImage: tab.symbol)
                        }
                    } else {
                        Label(tab.title, systemImage: tab.symbol)
                    }
                }
            }
            if #available(iOS 27.0, *), usesProminentSearchTab {
                // Duo rail & upright tab bar (N3/N7): detach Search into its own circle
                // beside the core tab group. Using `.prominent` from the TabView's initial
                // build (see `.id(usesProminentSearchTab)`) avoids UIKit mutating a
                // `UISearchTab` into a prominent `UITab` in place.
                Tab(AppTab.search.title, systemImage: AppTab.search.symbol,
                    value: AppTab.search, role: .prominent) {
                    destination(.search)
                }
            } else {
                Tab(AppTab.search.title, systemImage: AppTab.search.symbol,
                    value: AppTab.search, role: .search) {
                    destination(.search)
                }
            }
        }
        .id(usesProminentSearchTab)
        .environment(\.accountZoomNamespace, accountZoom)
        .tabViewStyle(.sidebarAdaptable)
        // Owner, 2026-10-01: the tab bar shrinks while you scroll down. Owner, 2026-11-30:
        // only while something is playing, to make room for the player; otherwise it stays.
        .tabBarMinimizeBehavior(speech.isSessionActive ? .onScrollDown : .never)
        .tabViewBottomAccessory(isEnabled: accessory != .none) {
            switch accessory {
            case .speech: speechAccessory()
            case .downloads: DownloadQueueProgressView()
            case .none: EmptyView()
            }
        }
        .onChange(of: duoLayout.separatesSearchTab, initial: true) { _, separates in
            if separates { latchedSeparatesSearchTab = true }
        }
        .sheet(isPresented: accountSheetPresented, onDismiss: {
            if presentationBox.presenterState.sheetDidDismiss(
                isPresentingAccount: router.isPresentingAccount
            ) {
                router.finalizeAccountDismissal()
            }
        }) {
            AccountView()
                .overlay(alignment: .bottom) { UndoToastOverlay() }
                .duoAccountSheetSizing(isFormSheet: accountPresentation == .formSheet)
                .workCardZoomDestination(
                    AccountSheetOrigin.avatar, in: presentationBox.sheetOrigin == nil ? nil : accountZoom
                )
        }
        .onChange(of: router.selection) { _, selection in
            // Switching tabs from the live rail while Account's inspector is open
            // closes the inspector cleanly instead of popping a modal sheet.
            if selection != .home,
               router.isPresentingAccount,
               presentationBox.presenterState.owner == .inspector || accountPresentation.isInspector {
                router.isPresentingAccount = false
            }
        }
        .onChange(of: accountPresenterInputs, initial: true) { _, inputs in
            if presentationBox.presenterState.sync(
                isPresentingAccount: inputs.isPresentingAccount,
                presentsAsSheet: inputs.presentsAsSheet,
                usesInspector: inputs.usesInspector
            ) {
                router.finalizeAccountDismissal()
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func duoAccountSheetSizing(isFormSheet: Bool) -> some View {
        if isFormSheet {
            presentationSizing(.form)
        } else {
            self
        }
    }
}
#endif

/// Warms WebKit's shared WebContent/Networking process pool at launch instead of
/// on first real use. The very first `WKWebView` load in a process incurs a
/// one-time process spin-up that's markedly slower on Simulator and under this
/// app's ad-hoc "Sign to Run Locally" debug signing — several seconds, enough to
/// read as a freeze right after whichever screen first needs a webview (commonly
/// the AO3 login sheet, since Comments/Account don't otherwise use one). Loads a
/// local `about:blank` "page" — no network request, no AO3 traffic — in its own
/// throwaway webview that's entirely decoupled from `AO3AuthService`'s login
/// webview, so it can never race or get pulled away from it mid-login.
///
/// Needs a real window to avoid WebKit throttling/suspending an off-screen
/// content process (see the same concern noted in `AO3LoginView`), so this stays
/// mounted (tiny, invisible) for the app's lifetime rather than firing once and
/// tearing down — once warm, an idle 1×1 webview costs nothing further.
private struct WebKitPrewarmView: View {
    @State private var webView: WKWebView?

    var body: some View {
        Group {
            if let webView {
                WebView(webView: webView)
            }
        }
        .frame(width: 1, height: 1)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            guard webView == nil else { return }
            // Let the first frame settle before spending WebKit's spin-up cost,
            // so this never competes with cold-launch rendering itself.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, webView == nil else { return }
            let configuration = WKWebViewConfiguration()
            // Matches AO3WebLoginCoordinator's configuration so this also warms
            // the .default() datastore's on-disk cookie-store initialization.
            // (WKProcessPool sharing is a no-op on modern iOS — pools are shared
            // automatically — so we only pin the data store here.)
            configuration.websiteDataStore = .default()
            let created = WKWebView(frame: .zero, configuration: configuration)
            webView = created
            created.load(URLRequest(url: URL(string: "about:blank")!))
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [
            SavedWork.self, Tag.self, Bookmark.self, CustomFont.self,
            WorkCollection.self, ReadingQueue.self, ReadingQueueMembership.self,
            SavedSearch.self, QueueSavedSearchLink.self, ReadingAnnotation.self,
            ReadingSession.self, ReadingFavorite.self, FandomReadWatermark.self,
            ChapterUpdateEvent.self, OwnAO3ActionEvent.self,
            FollowedTag.self, TagAlias.self, SavedSeries.self
        ], inMemory: true)
}

enum SystemReadAloudBoardCopy {
    static func subtitle(chapter: Int?, minutes: Int?) -> String? {
        let parts: [String?] = [
            chapter.map { "Chapter \($0)" },
            minutes.map { "\(ReaderTimeEstimate.durationLabel(minutes: $0)) left" }
        ]
        let label = parts.compactMap { $0 }.joined(separator: " · ")
        return label.isEmpty ? nil : label
    }

    static func readerLabel(title: String, subtitle: String?) -> String {
        if let subtitle {
            return "Now reading aloud: \(title), \(subtitle)"
        }
        return title == "Reading Aloud" ? title : "Now reading aloud: \(title)"
    }
}
