import Accessibility
import SwiftUI

/// UI state + drivers for the native "On AO3" actions. Held by the host (Work
/// Detail / Reader) and shared with the actions menu, comments screen, bookmark
/// composer, and result alert via `.ao3WorkActions(…)`.
@MainActor
@Observable
final class AO3WorkActionsModel {
    typealias SubscribeHandler = @MainActor (Int, Bool, AO3AuthService) async throws -> String
    typealias WorkActionStatesHandler = @MainActor (Int, AO3AuthService) async throws -> AO3WorkActionStates
    typealias BookmarkHandler = @MainActor (
        Int, AO3AuthService.BookmarkInput, AO3ExistingBookmark?, AO3AuthService
    ) async throws -> String
    typealias KudosHandler = @MainActor (Int, AO3AuthService) async throws -> String

    enum BookmarkLookup: Equatable {
        case signInRequired
        case loading
        case failed(String)
        case ready
    }

    /// True while a write is in flight (disables re-taps; shows progress).
    var isWorking = false
    /// A short error or non-kudos/bookmark result shown as a host alert.
    var banner: String?
    /// Every kudos sent this session, shared by all screens (see `KudosLedger`).
    let kudosLedger: KudosLedger
    /// Bumped when a tap really starts a kudos: the light haptic's trigger.
    private(set) var kudosTaps = 0
    /// Set as soon as AO3 accepts a bookmark, without waiting for the advisory
    /// work-page refresh that follows the write.
    private var bookmarkedWorkID: Int?
    private var bookmarkedWorkGeneration: Int?
    /// Bumped by the write handlers when AO3 accepts / rejects a write — the haptic
    /// triggers (never a value that also changes when a page loads).
    private(set) var writeSuccesses = 0
    private(set) var writeFailures = 0

    /// Drives the bookmark composer sheet.
    var showingBookmark = false
    /// What the composer grows out of. Outlives a close, so the sheet can shrink back into it.
    private(set) var bookmarkOrigin: String?
    var bookmarkInput = AO3AuthService.BookmarkInput()
    var bookmarkError: String?
    /// An update has no icon state to change, so confirm it briefly in the sheet.
    private(set) var bookmarkSuccess: String?
    private(set) var bookmarkLookup: BookmarkLookup = .signInRequired
    var bookmarkIsUpdate: Bool { bookmarkExisting != nil }
    private var bookmarkExisting: AO3ExistingBookmark?
    private var bookmarkWorkID: Int?
    private var bookmarkGeneration: Int?
    /// Normalized lowercase username that owns the open bookmark composer, or
    /// nil when opened while signed out (bound once `auth.isLoggedIn` is true).
    private var bookmarkOwnerUsername: String?
    private var bookmarkComposerRevision = 0
    private var lastSyncedGeneration: Int?

    /// Live subscribed/bookmarked state for the menu labels, fetched lazily the
    /// first time the menu content appears for a work and after each relevant
    /// write. nil = unknown → the menu falls back to its default labels.
    private(set) var workPageStates: AO3WorkActionStates?
    private var workPageStatesWorkID: Int?
    private var workPageStatesGeneration: Int?
    private var hasSyncedWorkPageStates = false
    private var isFetchingWorkPageStates = false
    private var workPageStatesRevision = 0
    private var activeTask: Task<Void, Never>?
    private var stateFetchTask: Task<Void, Never>?
    private var dismissalTask: Task<Void, Never>?
    private let subscribeHandler: SubscribeHandler
    private let workActionStatesHandler: WorkActionStatesHandler
    private let bookmarkHandler: BookmarkHandler
    private let kudosHandler: KudosHandler
    private let bookmarkDismissalSleep: @Sendable () async -> Void

    init(
        using client: AO3Client = .shared,
        subscribeHandler: SubscribeHandler? = nil,
        workActionStatesHandler: WorkActionStatesHandler? = nil,
        bookmarkHandler: BookmarkHandler? = nil,
        kudosHandler: KudosHandler? = nil,
        kudosLedger: KudosLedger? = nil,
        bookmarkDismissalSleep: (@Sendable () async -> Void)? = nil
    ) {
        self.kudosLedger = kudosLedger ?? .shared
        self.kudosHandler = kudosHandler ?? { workID, auth in
            try await auth.giveKudos(workID: workID, using: client)
        }
        self.subscribeHandler = subscribeHandler ?? { workID, want, auth in
            try await auth.toggleSubscribe(workID: workID, to: want, using: client)
        }
        if let workActionStatesHandler {
            self.workActionStatesHandler = workActionStatesHandler
        } else if subscribeHandler != nil {
            self.workActionStatesHandler = { _, _ in throw CancellationError() }
        } else {
            self.workActionStatesHandler = { workID, auth in
                try await auth.workActionStates(workID: workID, using: client)
            }
        }
        self.bookmarkHandler = bookmarkHandler ?? { workID, input, existing, auth in
            try await auth.saveBookmark(workID: workID, input: input, expectedBookmark: existing, using: client)
        }
        self.bookmarkDismissalSleep = bookmarkDismissalSleep ?? {
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// The subscribed state this model knows for `workID` under the current sign-in, or nil when
    /// it knows nothing for that work and session (never another account's or another work's).
    func knownSubscribed(workID: Int, generation: Int) -> Bool? {
        guard workPageStatesWorkID == workID, workPageStatesGeneration == generation else { return nil }
        return workPageStates?.isSubscribed
    }

    func waitForCurrentTask() async {
        await activeTask?.value
    }

    func waitForStateFetch() async {
        await stateFetchTask?.value
    }

    func waitForBookmarkDismissal() async {
        await dismissalTask?.value
    }

    /// One work-page GET, only when signed in and only once per work/session
    /// (or when `force`d after a write). The composer joins the menu's in-flight
    /// read or uses its completed snapshot for the same work and session.
    func refreshWorkPageStates(workID: Int, auth: AO3AuthService, force: Bool = false) {
        guard auth.isLoggedIn else {
            workPageStatesRevision += 1
            workPageStates = nil
            workPageStatesWorkID = nil
            workPageStatesGeneration = nil
            hasSyncedWorkPageStates = false
            isFetchingWorkPageStates = false
            return
        }
        let expectedGeneration = auth.sessionGeneration
        if workPageStatesWorkID != workID || workPageStatesGeneration != expectedGeneration {
            workPageStatesRevision += 1
            workPageStates = nil
            workPageStatesWorkID = workID
            workPageStatesGeneration = expectedGeneration
            hasSyncedWorkPageStates = false
            isFetchingWorkPageStates = false
        } else if force {
            workPageStatesRevision += 1
            hasSyncedWorkPageStates = false
            isFetchingWorkPageStates = false
        } else if hasSyncedWorkPageStates {
            return
        }
        guard !isFetchingWorkPageStates else { return }
        isFetchingWorkPageStates = true
        let revision = workPageStatesRevision
        stateFetchTask = Task {
            defer {
                if workPageStatesWorkID == workID,
                   workPageStatesGeneration == expectedGeneration,
                   workPageStatesRevision == revision {
                    isFetchingWorkPageStates = false
                }
            }
            let result: Result<AO3WorkActionStates, Error>
            do {
                result = .success(try await workActionStatesHandler(workID, auth))
            } catch {
                result = .failure(error)
            }
            guard auth.sessionGeneration == expectedGeneration,
                  workPageStatesWorkID == workID,
                  workPageStatesGeneration == expectedGeneration,
                  workPageStatesRevision == revision
            else { return }
            if case let .success(states) = result {
                workPageStates = states
                hasSyncedWorkPageStates = true
            }
            guard showingBookmark, bookmarkLookup == .loading,
                  bookmarkWorkID == workID, bookmarkGeneration == expectedGeneration
            else { return }
            switch result {
            case let .success(states):
                prepareBookmark(states.existingBookmark)
            case .failure(AO3Error.authenticationRequired):
                await requireBookmarkSignIn(auth: auth, generation: expectedGeneration)
            case let .failure(error):
                bookmarkLookup = .failed(Self.message(for: error))
            }
        }
    }

    /// Drives the native comments screen (sheet). The work context is captured at
    /// tap time — the model itself stays work-agnostic.
    var showingCommentsScreen = false
    var commentsContext = AO3CommentsWorkContext(title: "", authors: [])
    /// The AO3 story chapter to open comments on, when launched from a reader
    /// (chapter-aware button). nil from Work Detail → opens on All comments.
    var commentsInitialChapterPosition: Int?

    func startViewingComments(context: AO3CommentsWorkContext, initialChapterPosition: Int? = nil) {
        commentsContext = context
        commentsInitialChapterPosition = initialChapterPosition
        showingCommentsScreen = true
    }

    /// What `giveKudos` returns when AO3 took a new kudos. Its other success, "already left
    /// kudos", fills the heart too but is no new kudos, so the count stays.
    private static let newKudosMessage = "Kudos left."

    /// `saved` is the library record (`SavedWork.hasGivenKudos`), which outlives the session.
    func kudosPhase(workID: Int, auth: AO3AuthService, saved: Bool) -> KudosPhase {
        saved ? .given : kudosLedger.phase(workID: workID, auth: auth)
    }

    /// Whether the heart looks tappable. A pending one is not dimmed: it is filled, and a second
    /// tap on it sends nothing.
    func kudosEnabled(_ phase: KudosPhase) -> Bool {
        phase == .pending || (phase != .given && !isWorking)
    }

    /// Fills the heart at once and sends one kudos. `onSuccess` (the save) runs only once AO3
    /// has confirmed, whether or not the screen is still there.
    ///
    /// `savedCount` is the library's count, for a kudos given before any screen showed one.
    /// `failureShowsInPlace` is asked when a kudos fails: whether something on screen then says why.
    /// A menu or fan closes on the tap or has no room for the reason, and an end card can be gone
    /// by then: the failure is said in the host's alert instead of nowhere.
    func giveKudos(
        workID: Int,
        auth: AO3AuthService,
        savedCount: Int? = nil,
        failureShowsInPlace: @escaping @MainActor () -> Bool = { true },
        onSuccess: (() -> Void)? = nil
    ) {
        guard !isWorking else { return }
        // Trying again cannot fix this one, so it says what to do instead of a heart that fails.
        guard auth.isLoggedIn else {
            banner = AO3WriteError.notSignedIn.errorDescription
            writeFailures += 1
            return
        }
        guard kudosLedger.begin(workID: workID, auth: auth, savedCount: savedCount) else { return }
        kudosTaps += 1
        let expectedGeneration = auth.sessionGeneration, session = auth.writeSessionStamp
        run(auth: auth, kudosWorkID: workID, failureShowsInPlace: failureShowsInPlace) {
            let message = try await self.kudosHandler(workID, auth)
            guard auth.sessionGeneration == expectedGeneration else { throw CancellationError() }
            self.kudosLedger.confirm(
                workID: workID, session: session, isNew: message == Self.newKudosMessage
            )
            onSuccess?()
            return message
        }
    }

    func subscribe(workID: Int, to want: Bool, auth: AO3AuthService, onSubscribed: (() -> Void)? = nil) {
        let expectedGeneration = auth.sessionGeneration
        run(auth: auth) {
            let message = try await self.subscribeHandler(workID, want, auth)
            guard auth.sessionGeneration == expectedGeneration else { throw CancellationError() }
            if self.workPageStatesWorkID == nil || self.workPageStatesWorkID == workID {
                let sameScope = self.workPageStatesWorkID == workID
                    && self.workPageStatesGeneration == expectedGeneration
                let hadStates = sameScope && self.hasSyncedWorkPageStates
                let existingBookmark = sameScope ? self.workPageStates?.existingBookmark : nil
                self.workPageStatesWorkID = workID
                self.workPageStatesGeneration = expectedGeneration
                self.workPageStatesRevision += 1
                self.isFetchingWorkPageStates = false
                self.workPageStates = AO3WorkActionStates(
                    isSubscribed: want, existingBookmark: existingBookmark
                )
                if !hadStates {
                    self.refreshWorkPageStates(workID: workID, auth: auth, force: true)
                }
            }
            if want { onSubscribed?() }
            return message
        }
    }

    func markForLater(workID: Int, auth: AO3AuthService) {
        run(auth: auth) { try await auth.markForLater(workID: workID) }
    }

    /// Runs a fire-and-forget write. Kudos (`kudosWorkID`) shows its result in its own
    /// heart; the other actions continue to show theirs in the host alert.
    private func run(
        auth: AO3AuthService,
        kudosWorkID: Int? = nil,
        failureShowsInPlace: @escaping @MainActor () -> Bool = { false },
        _ action: @escaping () async throws -> String
    ) {
        guard !isWorking else { return }
        let expectedGeneration = auth.sessionGeneration, session = auth.writeSessionStamp
        isWorking = true
        activeTask = Task {
            defer {
                isWorking = false
                activeTask = nil
                if let kudosWorkID {
                    kudosLedger.dropPending(workID: kudosWorkID, session: session)
                }
            }
            do {
                let message = try await action()
                guard auth.sessionGeneration == expectedGeneration else { return }
                if kudosWorkID == nil {
                    banner = message
                } else {
                    AccessibilityNotification.Announcement(message).post()
                }
                writeSuccesses += 1
            } catch is CancellationError {
                return
            } catch AO3Error.authenticationRequired {
                guard auth.sessionGeneration == expectedGeneration else { return }
                let expired = await auth.sessionDidExpire(expectedGeneration: expectedGeneration)
                guard !Task.isCancelled else { return }
                if expired {
                    workPageStatesRevision += 1
                    workPageStates = nil
                    workPageStatesWorkID = nil
                    workPageStatesGeneration = nil
                    hasSyncedWorkPageStates = false
                    isFetchingWorkPageStates = false
                    banner = AO3Error.authenticationRequired.errorDescription
                    writeFailures += 1
                }
            } catch {
                guard auth.sessionGeneration == expectedGeneration else { return }
                let message = Self.message(for: error)
                if let kudosWorkID {
                    kudosLedger.fail(workID: kudosWorkID, session: session, message: message)
                    if failureShowsInPlace() {
                        AccessibilityNotification.Announcement("Kudos not sent. " + message).post()
                    } else {
                        banner = "Kudos not sent. " + message
                        writeFailures += 1
                    }
                } else {
                    banner = message
                    writeFailures += 1
                }
            }
        }
    }

    func isBookmarked(workID: Int, auth: AO3AuthService) -> Bool {
        (bookmarkedWorkID == workID && bookmarkedWorkGeneration == auth.sessionGeneration)
            || (workPageStatesWorkID == workID
                && workPageStatesGeneration == auth.sessionGeneration
                && workPageStates?.existingBookmark != nil)
    }

    /// Opens the composer. Save is gated on a successful lookup for this session.
    /// `origin` is the `sheetOrigin` id of the button whose menu asked, if the screen has one.
    func startBookmark(workID: Int, auth: AO3AuthService, origin: String? = nil) {
        clearBookmarkComposer()
        bookmarkOrigin = origin
        syncSession(auth: auth)
        bookmarkWorkID = workID
        bookmarkGeneration = auth.sessionGeneration
        bookmarkOwnerUsername = Self.normalizedOwner(for: auth)
        showingBookmark = true
        if auth.isLoggedIn { loadBookmark(workID: workID, auth: auth) }
    }

    func retryBookmarkLookup(workID: Int, auth: AO3AuthService) {
        guard showingBookmark, bookmarkWorkID == workID, auth.isLoggedIn,
              bookmarkGeneration == auth.sessionGeneration, case .failed = bookmarkLookup
        else { return }
        loadBookmark(workID: workID, auth: auth)
    }

    private func loadBookmark(workID: Int, auth: AO3AuthService) {
        if hasSyncedWorkPageStates, workPageStatesWorkID == workID,
           workPageStatesGeneration == auth.sessionGeneration, let workPageStates {
            prepareBookmark(workPageStates.existingBookmark)
        } else {
            bookmarkLookup = .loading
            refreshWorkPageStates(workID: workID, auth: auth)
        }
    }

    private func prepareBookmark(_ existing: AO3ExistingBookmark?) {
        // Re-authenticating as the same user preserves an in-progress edit
        // when AO3 still has the same bookmark they were editing.
        if existing != bookmarkExisting {
            bookmarkInput = existing?.input ?? AO3AuthService.BookmarkInput()
        }
        bookmarkExisting = existing
        bookmarkLookup = .ready
    }

    private func requireBookmarkSignIn(auth: AO3AuthService, generation: Int) async {
        bookmarkLookup = .signInRequired
        bookmarkError = "Your AO3 session expired. Log in again to continue."
        await auth.sessionDidExpire(expectedGeneration: generation)
    }

    /// Synchronizes cached work-page state and any open bookmark composer with
    /// `auth`'s current generation and login status. Safe to call repeatedly on
    /// every `sessionGeneration` and `status` change (including `accept()`'s
    /// generation bump before `finishAccepting` sets `.signedIn`).
    func syncSession(auth: AO3AuthService) {
        if lastSyncedGeneration != auth.sessionGeneration {
            lastSyncedGeneration = auth.sessionGeneration
            workPageStatesRevision += 1
            workPageStates = nil
            workPageStatesWorkID = nil
            workPageStatesGeneration = nil
            hasSyncedWorkPageStates = false
            isFetchingWorkPageStates = false
            bookmarkedWorkID = nil
            bookmarkedWorkGeneration = nil
        }

        guard showingBookmark, let workID = bookmarkWorkID else { return }

        let currentOwner = Self.normalizedOwner(for: auth)
        if let owner = bookmarkOwnerUsername, currentOwner != owner,
           currentOwner != nil || bookmarkLookup != .signInRequired {
            clearBookmarkComposer()
            return
        }

        guard auth.isLoggedIn,
              bookmarkGeneration != auth.sessionGeneration || bookmarkLookup == .signInRequired
        else { return }
        bookmarkOwnerUsername = currentOwner
        bookmarkGeneration = auth.sessionGeneration
        guard bookmarkSuccess == nil else { return }
        bookmarkError = nil
        loadBookmark(workID: workID, auth: auth)
    }

    func clearBookmarkComposer() {
        dismissalTask?.cancel()
        dismissalTask = nil
        bookmarkComposerRevision += 1
        bookmarkGeneration = nil
        bookmarkOwnerUsername = nil
        bookmarkWorkID = nil
        bookmarkInput = AO3AuthService.BookmarkInput()
        bookmarkError = nil
        bookmarkSuccess = nil
        bookmarkExisting = nil
        bookmarkLookup = .signInRequired
        showingBookmark = false
    }

    func canSubmitBookmark(workID: Int, auth: AO3AuthService) -> Bool {
        showingBookmark && bookmarkWorkID == workID && !isWorking && bookmarkSuccess == nil
            && bookmarkLookup == .ready && auth.isLoggedIn && bookmarkGeneration == auth.sessionGeneration
            && bookmarkOwnerUsername == Self.normalizedOwner(for: auth)
    }

    func submitBookmark(workID: Int, auth: AO3AuthService, maySubmit: @escaping () -> Bool = { true }) {
        guard canSubmitBookmark(workID: workID, auth: auth) else { return }
        let currentOwner = Self.normalizedOwner(for: auth)
        let expectedGeneration = auth.sessionGeneration
        let expectedRevision = bookmarkComposerRevision
        let input = bookmarkInput
        let existing = bookmarkExisting
        isWorking = true
        bookmarkError = nil
        activeTask = Task {
            defer {
                isWorking = false
                activeTask = nil
            }
            do {
                guard maySubmit() else { return }
                let message = try await bookmarkHandler(workID, input, existing, auth)
                guard auth.sessionGeneration == expectedGeneration else { return }
                bookmarkedWorkID = workID
                bookmarkedWorkGeneration = expectedGeneration
                AccessibilityNotification.Announcement(message).post()
                writeSuccesses += 1
                refreshWorkPageStates(workID: workID, auth: auth, force: true)
                guard bookmarkComposerRevision == expectedRevision else { return }
                guard message == "Bookmark updated." else {
                    showingBookmark = false
                    return
                }
                bookmarkSuccess = message
                dismissalTask?.cancel()
                dismissalTask = Task {
                    await bookmarkDismissalSleep()
                    guard !Task.isCancelled,
                          bookmarkComposerRevision == expectedRevision,
                          bookmarkSuccess == message,
                          auth.sessionGeneration == bookmarkGeneration,
                          Self.normalizedOwner(for: auth) == currentOwner
                    else { return }
                    bookmarkSuccess = nil
                    showingBookmark = false
                }
            } catch is CancellationError {
                return
            } catch let change as AO3BookmarkChanged {
                guard auth.sessionGeneration == expectedGeneration,
                      bookmarkComposerRevision == expectedRevision else { return }
                if workPageStatesWorkID == workID, workPageStatesGeneration == expectedGeneration {
                    workPageStates?.existingBookmark = change.existing
                }
                prepareBookmark(change.existing)
                bookmarkError = "The bookmark changed on AO3. Review the current values before saving."
            } catch AO3Error.authenticationRequired {
                guard auth.sessionGeneration == expectedGeneration,
                      bookmarkComposerRevision == expectedRevision else { return }
                writeFailures += 1
                await requireBookmarkSignIn(auth: auth, generation: expectedGeneration)
            } catch {
                guard auth.sessionGeneration == expectedGeneration,
                      bookmarkComposerRevision == expectedRevision else { return }
                bookmarkError = Self.message(for: error)
                writeFailures += 1
            }
        }
    }

    private static func normalizedOwner(for auth: AO3AuthService) -> String? {
        guard auth.isLoggedIn, let username = auth.username else { return nil }
        return username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? UserFacingError.message(for: error)
    }
}

// MARK: - Host wiring

extension View {
    /// Presents the comments screen, bookmark composer, and result alert.
    /// Apply on the host that also shows `AO3WorkActionsMenu`.
    /// Passing a nil `workID` keeps the modifier attached unconditionally (so
    /// late-resolved IDs never flip SwiftUI view identity) while gating off
    /// sheet presentation.
    func ao3WorkActions(
        _ actions: AO3WorkActionsModel,
        workID: Int?,
        auth: AO3AuthService,
        privacyTarget: WorkPrivacyTarget,
        readerSections: [ReaderSection] = [],
        onOpenReaderChapter: ((Int) -> Void)? = nil,
        bookmarkContext: BrowseBoardWorkContext? = nil
    ) -> some View {
        modifier(AO3WorkActionsModifier(
            actions: actions,
            workID: workID,
            auth: auth,
            privacyTarget: privacyTarget,
            readerSections: readerSections,
            onOpenReaderChapter: onOpenReaderChapter,
            bookmarkContext: bookmarkContext
        ))
    }
}

private struct AO3WorkActionsModifier: ViewModifier {
    @Bindable var actions: AO3WorkActionsModel
    let workID: Int?
    let auth: AO3AuthService
    let privacyTarget: WorkPrivacyTarget
    var readerSections: [ReaderSection]
    var onOpenReaderChapter: ((Int) -> Void)?
    let bookmarkContext: BrowseBoardWorkContext?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: bookmarkPresented) { [origin = actions.bookmarkOrigin] in
                if let workID {
                    AO3BookmarkComposer(
                        actions: actions, workID: workID, auth: auth,
                        privacyTarget: privacyTarget, workContext: bookmarkContext
                    )
                    #if os(iOS)
                        .modifier(ScopeSurfaceAccent())
                    #endif
                        .sheetOriginDestination(origin)
                }
            }
            .onAppear {
                actions.syncSession(auth: auth)
            }
            .onChange(of: auth.sessionGeneration) { _, _ in
                actions.syncSession(auth: auth)
            }
            .onChange(of: auth.status) { _, _ in
                actions.syncSession(auth: auth)
            }
            .commentsSheet(
                isPresented: commentsPresented,
                workID: workID ?? 0,
                context: actions.commentsContext,
                initialChapterPosition: actions.commentsInitialChapterPosition,
                readerSections: readerSections,
                onOpenReaderChapter: onOpenReaderChapter
            )
            .sensoryFeedback(.impact(weight: .light), trigger: actions.kudosTaps)
            .sensoryFeedback(.success, trigger: actions.writeSuccesses)
            .sensoryFeedback(.error, trigger: actions.writeFailures)
            .alert("AO3", isPresented: bannerPresented) {
                Button("OK", role: .cancel) { actions.banner = nil }
            } message: {
                Text(actions.banner ?? "")
            }
    }

    private var bookmarkPresented: Binding<Bool> {
        Binding(
            get: { workID != nil && actions.showingBookmark },
            set: { if !$0 { actions.clearBookmarkComposer() } }
        )
    }

    private var commentsPresented: Binding<Bool> {
        Binding(
            get: { workID != nil && actions.showingCommentsScreen },
            set: { actions.showingCommentsScreen = $0 }
        )
    }

    private var bannerPresented: Binding<Bool> {
        Binding(get: { actions.banner != nil },
                set: { if !$0 { actions.banner = nil } })
    }
}

/// A compose sheet for a native AO3 bookmark: optional notes + tags, and the
/// private / rec toggles, posted to the user's account under their default pseud.
private struct AO3BookmarkComposer: View {
    @Bindable var actions: AO3WorkActionsModel
    let workID: Int
    let auth: AO3AuthService
    let privacyTarget: WorkPrivacyTarget
    let workContext: BrowseBoardWorkContext?
    private var privacy = WorkPresentationPrivacy()

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ThemeManager.self) private var themeManager
    @State private var showingLogin = false

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let workContext {
                        Section { workContext }
                    }
                    switch actions.bookmarkLookup {
                    case .signInRequired:
                        Section {
                            Button("Log In to AO3") { showingLogin = true }
                        }
                    case .loading:
                        Section { ProgressView("Looking up your bookmark…") }
                    case let .failed(message):
                        Section {
                            Label(message, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                            Button("Retry") {
                                guard privacy.allows(privacyTarget) else { return }
                                actions.retryBookmarkLookup(workID: workID, auth: auth)
                            }
                        }
                    case .ready:
                        bookmarkFields.disabled(actions.isWorking)
                    }
                    if let error = actions.bookmarkError {
                        Section {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .foregroundStyle(.red)
                        }
                    }
                    if let success = actions.bookmarkSuccess {
                        Section {
                            Label(success, systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.accentInk)
                        }
                    }
                }
                .appThemedRows()
            }
            .formStyle(.grouped)
            .appThemedScroll()
            .wrappingInlineTitle(actions.bookmarkIsUpdate ? "Edit Bookmark" : "Bookmark on AO3")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(actions.isWorking)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if actions.isWorking {
                        ProgressView().accentFill()
                    } else if actions.bookmarkSuccess != nil {
                        Label("Saved", systemImage: "checkmark")
                    } else {
                        Button("Save") {
                            guard privacy.allows(privacyTarget) else { return }
                            actions.submitBookmark(workID: workID, auth: auth) { privacy.allows(privacyTarget) }
                        }
                            .disabled(!actions.canSubmitBookmark(workID: workID, auth: auth))
                    }
                }
            }
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled(actions.isWorking)
            .sheet(isPresented: $showingLogin) { AO3LoginView() }
        }
        .workPrivacyBoundary(privacyTarget)
    }

    @ViewBuilder
    private var bookmarkFields: some View {
        Section("Notes") {
            TextEditor(text: $actions.bookmarkInput.notes)
                .accessibilityLabel("Notes")
                .frame(minHeight: 90)
        }
        Section {
            TextField("Comma-separated tags", text: $actions.bookmarkInput.tags)
        } header: {
            Text("Your tags").textCase(nil)
        } footer: {
            Text("Separate your bookmark tags with commas.")
        }
        Section {
            toggle("Private", symbol: "lock", color: .secondary, isOn: $actions.bookmarkInput.isPrivate)
            toggle(
                "Rec",
                symbol: "star",
                color: themeManager.appTheme.subjectPalette(hue: 0.12).accent,
                detail: "Shows as a recommendation on your AO3 bookmarks",
                isOn: $actions.bookmarkInput.isRec
            )
        }
    }

    /// At accessibility sizes the label has its own line, clear of the switch.
    @ViewBuilder
    private func toggle(
        _ title: String,
        symbol: String,
        color: Color,
        detail: String? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        let row = HStack(alignment: .top, spacing: 10) {
            SettingsIconTile(color: color, systemImage: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondaryInk)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                row.accessibilityHidden(true)
                Toggle(title, isOn: isOn).labelsHidden().accentFill()
                    .accessibilityHint(detail ?? "")
            }
        } else {
            Toggle(isOn: isOn) { row }
                .accentFill()
                .accessibilityLabel(title)
                .accessibilityHint(detail ?? "")
        }
    }
}
