import Foundation
import SwiftUI

/// Screen state + fetch logic for the native AO3 comments UI.
///
/// Networking respect (see `docs/ai/COMMENTS_HANDOFF.md`): every request maps to
/// an explicit user action — opening the screen, switching chapter/page/order,
/// or pull-to-refresh. Pages are cached for this Comments session, under a short
/// TTL, so re-visits don't re-fetch, and nothing loads eagerly, in the background,
/// or per-chapter in bulk.
@MainActor
@Observable
final class CommentsModel {
    private struct AuthContext: Equatable {
        let identity: String
        let cacheScope: String
        let generation: Int

        static func current(_ auth: AO3AuthService) -> AuthContext {
            let username = auth.username?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let knownUsername = username.flatMap {
                !$0.isEmpty && $0.caseInsensitiveCompare("AO3 Account") != .orderedSame
                    ? $0 : nil
            }
            // Offline restore can know that a session exists without knowing
            // which account owns it. Keep those drafts session-local instead
            // of collapsing every unknown account into the empty identity.
            let identity = knownUsername
                ?? (auth.isLoggedIn ? CommentDraftIdentity.unnamedSession(auth.sessionGeneration) : "")
            return AuthContext(
                identity: identity,
                cacheScope: AO3AuthorProfileFetcher.authenticationScope(for: auth),
                generation: auth.sessionGeneration
            )
        }
    }

    typealias PageLoader = @MainActor (
        _ workID: Int, _ chapterID: Int?, _ page: Int, _ request: URLRequest?
    ) async throws -> AO3CommentsPage
    typealias ChapterLoader = @MainActor (
        _ workID: Int, _ request: URLRequest?
    ) async throws -> [AO3ChapterRef]
    typealias ThreadLoader = @MainActor (
        _ commentID: Int, _ request: URLRequest?
    ) async throws -> AO3CommentsPage
    typealias CommentSubmitter = @MainActor (
        _ context: AO3CommentContext, _ editTarget: AO3Comment?, _ body: String,
        _ expectedGeneration: Int, _ auth: AO3AuthService,
        _ onFormPrepared: @escaping @MainActor (Bool) -> Void
    ) async throws -> Void
    typealias CommentVerifier = @MainActor (
        _ context: AO3CommentContext, _ body: String, _ submittedAt: Date?,
        _ commentMayBeHidden: Bool, _ expectedGeneration: Int,
        _ auth: AO3AuthService
    ) async throws -> AO3AuthService.CommentVerification
    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    enum Scope: String, CaseIterable, Identifiable {
        case all = "All"
        case byChapter = "By Chapter"
        var id: String { rawValue }
    }

    let workID: Int
    /// Inbox destinations contain private account-scoped context and must not
    /// survive the session that created them. Other entry points leave this nil.
    private let requiredSessionGeneration: Int?
    private let initialWorkContext: AO3CommentsWorkContext
    /// Mutable because Inbox starts with a sparse notification summary and then
    /// enriches it from the canonical work page. Keeping one value prevents the
    /// Author badges and the work-summary card from observing different caches.
    private(set) var workContext: AO3CommentsWorkContext

    var workAuthors: [String] { workContext.authors }
    var workAuthorIdentities: [AO3AuthorIdentity] { workContext.authorIdentities }

    private(set) var phase: Phase = .idle
    /// Lit while one of this screen's own reads waits its turn at AO3.
    let pacingWait = AO3PacingWaitToken()
    private(set) var page: AO3CommentsPage?
    private(set) var currentPageNumber = 1
    /// The last load failed because the device appears offline; posting is
    /// disabled and cached content is labeled stale.
    private(set) var isOffline = false
    /// Serving a cached page (shown with its fetch time when offline/stale).
    private(set) var isFromCache = false
    /// The page on screen is the kept copy, shown because its read just failed,
    /// offline or not (A74: after a timeout it showed with no notice).
    private(set) var isKeptAfterFailure = false
    /// A page the reader turned to that did not load, and why. The one they turned from stays.
    private(set) var failedPage: (number: Int, message: String)?
    /// Told apart by number: only the latest load may change the screen. A slow refresh that
    /// answers after a page turn would put its own page back.
    private var latestLoad = 0

    /// The line above a kept copy, or nil when the page is AO3's own answer.
    var keptCopyNotice: String? {
        guard isKeptAfterFailure || (isFromCache && isOffline) else { return nil }
        let fetched = page?.fetchedAt.formatted(.relative(presentation: .named)) ?? "earlier"
        return isOffline
            ? "You're offline. These comments are from \(fetched) and may be out of date."
            : "AO3 couldn't be reached. These comments are from \(fetched) and may be out of date."
    }
    /// Root comment nodes in the current display order. Each node keeps its full
    /// direct-reply tree so the view can render replies recursively inside the
    /// specific comment they answer.
    private(set) var displayThreads: [AO3Comment] = []
    /// Depth-first replies per root, computed once per page rebuild. Read by the
    /// row builder so rendering never walks a reply tree — see
    /// `rebuildDisplayThreads`.
    private(set) var flattenedRepliesByRoot: [Int: [FlattenedReply]] = [:]
    /// The page flattened to one entry per rendered row, rebuilt only when the
    /// threads or the expansion state actually change. The view renders this
    /// directly so its `body` allocates nothing per pass — see
    /// `CommentConversationRowItem` for why that matters to swipe smoothness.
    private(set) var conversationRows: [CommentConversationRowItem] = []
    /// Threads the reader expanded, plus how much of each is revealed. Owned
    /// here rather than by the view so `conversationRows` can be rebuilt at the
    /// moment they change instead of being recomputed while rendering.
    private var expandedRootIDs: Set<Int> = []
    private var visibleReplyCounts: [Int: Int] = [:]
    /// Conversations the reader has folded shut. Separate from `expandedRootIDs`,
    /// which tracks how much of an *open* thread is revealed: a thread short enough
    /// to auto-expand was never in that set, so it had no state to turn off and no
    /// way to be closed again.
    private var collapsedRootIDs: Set<Int> = []

    var scope: Scope = .all
    private(set) var chapters: [AO3ChapterRef] = []
    private(set) var chaptersLoaded = false
    private(set) var chaptersFailureMessage: String?
    var chaptersFailed: Bool { chaptersFailureMessage != nil }
    var selectedChapter: AO3ChapterRef?
    /// A 1-based AO3 story-chapter to open on (from the reader's chapter-aware
    /// Comments button), applied once by `loadInitial`. nil = open on All.
    private var pendingInitialChapterPosition: Int?
    /// A notification comment whose standalone AO3 thread should be loaded on
    /// first open. This bounded lookup avoids scanning paginated work comments.
    private var pendingInitialCommentID: Int?
    private var pendingInitialFocusesChapter = false
    /// Work Details' "Write a Comment" entry: open the composer once the first
    /// page has loaded (signed-in sessions only; consumed either way).
    private var pendingInitialComposes = false
    /// Inbox's Reply control uses the same focused-thread load, then opens the
    /// existing composer against this exact notification comment.
    private var pendingInitialReplyCommentID: Int?
    /// Consumed by `CommentsView` after the focused thread has materialized.
    private(set) var initialFocusCommentID: Int?
    /// The scope and chapter `loadInitial` works for, while it runs. Numbered: an opening that a
    /// refresh replaced must not end the one that took its place.
    @ObservationIgnored private var openingContext: (id: Int, scope: Scope, chapter: AO3ChapterRef?)?
    @ObservationIgnored private var latestOpening = 0
    /// True while `loadInitial` runs and the scope and chapter are its own, so the view's
    /// scope/selectedChapter `onChange` handlers skip the redundant loads they'd otherwise
    /// stack on the single load `loadInitial` already performs. Anything else picked
    /// meanwhile is the reader's, and `takeOverOpeningLoad` lets it win.
    var isApplyingInitialContext: Bool {
        guard let openingContext else { return false }
        return openingContext.scope == scope && openingContext.chapter == selectedChapter
    }
    /// Local rendering order — AO3 itself has no comment sort; newest-first
    /// starts from the last page and reverses within each page. Changing this
    /// always re-fetches the correct target page (the view's `onChange` resets
    /// and reloads) rather than reversing whatever page happens to be cached —
    /// on a multi-page thread, the current page usually isn't the target page.
    ///
    /// **Defaults to newest-first, per spec 1f**: "the default sort is Newest".
    /// AO3's own pages open oldest-first, which is right for reading a fic's
    /// comments as a conversation and wrong for the thing this sheet is usually
    /// opened to do — see what was said recently.
    var newestFirst = true

    // Composer
    var composerContext: AO3CommentContext?
    /// The comment being replied to (quoted in the composer), nil for top-level.
    var composerParent: AO3Comment?
    /// When set, the composer is editing this existing comment (PUT, not POST).
    var composerEditTarget: AO3Comment?
    var composerText = ""
    // Shares the process-lifetime unresolved-submission store across every
    // CommentsModel instance (a fresh one is created whenever the Comments
    // screen or its Reply target changes), so an ambiguous submission stays
    // blocked across that recreation instead of resetting with it.
    let submissionGuard: CommentSubmissionGuard
    private let drafts: CommentDraftStore

    /// Scoped to this one Comments-viewing session — owned per instance (not a
    /// shared singleton) so it lives and dies with the screen, per `CommentsView`
    /// constructing a fresh `CommentsModel` via `@State` on every open. Injectable
    /// so tests can hand in their own instance.
    private let cache: CommentsPageCache
    private var authContext = AuthContext(identity: "", cacheScope: "", generation: -1)
    private let pageLoader: PageLoader
    private let chapterLoader: ChapterLoader
    private let threadLoader: ThreadLoader
    private let commentSubmitter: CommentSubmitter
    private let commentVerifier: CommentVerifier

    init(
        workID: Int,
        workContext: AO3CommentsWorkContext,
        requiredSessionGeneration: Int? = nil,
        initialChapterPosition: Int? = nil,
        initialCommentID: Int? = nil,
        initialFocusesChapter: Bool = false,
        initialComposes: Bool = false,
        initialReplyCommentID: Int? = nil,
        pageLoader: @escaping PageLoader = { workID, chapterID, page, request in
            try await AO3Client.shared.commentsPage(
                workID: workID, chapterID: chapterID, page: page, request: request
            )
        },
        chapterLoader: @escaping ChapterLoader = { workID, request in
            try await AO3Client.shared.chapterIndex(workID: workID, request: request)
        },
        threadLoader: @escaping ThreadLoader = { commentID, request in
            try await AO3Client.shared.commentThreadPage(commentID: commentID, request: request)
        },
        commentSubmitter: @escaping CommentSubmitter = CommentsModel.submitComment,
        commentVerifier: @escaping CommentVerifier = { context, body, submittedAt, hidden, expectedGeneration, auth in
            try await auth.verifyCommentPosted(
                context: context,
                body: body,
                submittedAt: submittedAt,
                commentMayBeHidden: hidden,
                expectedGeneration: expectedGeneration
            )
        },
        submissionGuard: CommentSubmissionGuard? = nil,
        draftStore: CommentDraftStore? = nil,
        pageCache: CommentsPageCache? = nil
    ) {
        self.workID = workID
        self.requiredSessionGeneration = requiredSessionGeneration
        self.initialWorkContext = workContext
        self.workContext = workContext
        self.pendingInitialChapterPosition = initialChapterPosition
        self.pendingInitialCommentID = initialCommentID
        self.pendingInitialFocusesChapter = initialFocusesChapter
        self.pendingInitialComposes = initialComposes
        self.pendingInitialReplyCommentID = initialReplyCommentID
        self.pageLoader = pageLoader
        self.chapterLoader = chapterLoader
        self.threadLoader = threadLoader
        self.commentSubmitter = commentSubmitter
        self.commentVerifier = commentVerifier
        self.submissionGuard = submissionGuard ?? CommentSubmissionGuard(store: .shared)
        self.drafts = draftStore ?? CommentDraftStore()
        self.cache = pageCache ?? CommentsPageCache()
    }

    var chapterForRequests: Int? {
        scope == .byChapter ? selectedChapter?.id : nil
    }

    func belongsToCurrentSession(auth: AO3AuthService) -> Bool {
        requiredSessionGeneration == nil || requiredSessionGeneration == auth.sessionGeneration
    }

    @discardableResult
    func syncAuthenticationContext(auth: AO3AuthService) -> Bool {
        guard belongsToCurrentSession(auth: auth) else { return false }
        let current = AuthContext.current(auth)
        guard current != authContext else { return false }
        let hadContext = authContext.generation >= 0
        if hadContext, let composerContext, composerEditTarget == nil {
            drafts.save(composerText, for: composerContext, identity: authContext.identity)
        }
        // A session restored offline has no name yet, and its drafts are filed under the
        // session. While this screen is open the session can move on a step and then get its
        // name (Verify Session publishes the two apart): the drafts follow it each time, or
        // nothing would read them again (audits A19-7, A20-1). `AO3AuthService.verifySession`
        // does the same for drafts left by a screen that has since closed.
        if authContext.identity.hasPrefix(CommentDraftIdentity.unnamedSessionPrefix),
           !current.identity.isEmpty,
           (0...1).contains(current.generation - authContext.generation) {
            drafts.move(from: authContext.identity, to: current.identity)
        }
        authContext = current
        guard hadContext else { return true }
        page = nil
        clearRenderedThreads()
        chapters = []
        chaptersLoaded = false
        chaptersFailureMessage = nil
        scope = .all
        selectedChapter = nil
        currentPageNumber = 1
        initialFocusCommentID = nil
        pendingInitialChapterPosition = nil
        pendingInitialCommentID = nil
        pendingInitialFocusesChapter = false
        pendingInitialComposes = false
        pendingInitialReplyCommentID = nil
        openingContext = nil
        composerContext = nil
        composerParent = nil
        composerEditTarget = nil
        composerText = ""
        submissionGuard.resetForAuthenticationChange()
        workContext = initialWorkContext
        isOffline = false
        isFromCache = false
        isKeptAfterFailure = false
        failedPage = nil
        phase = .idle
        return true
    }

    private func beginLoad() -> Int {
        latestLoad += 1
        return latestLoad
    }

    private func isCurrent(_ expected: AuthContext, _ auth: AO3AuthService) -> Bool {
        expected == authContext && expected == AuthContext.current(auth)
    }

    private func authenticatedRequest(for url: URL, auth: AO3AuthService) throws -> URLRequest? {
        guard auth.isLoggedIn else { return nil }
        do {
            return try auth.authenticatedRequest(for: url)
        } catch {
            throw AO3Error.authenticationRequired
        }
    }

    // MARK: Loading

    /// The reader picked a scope or chapter before the first load ended: that one stops
    /// where it is, and neither it nor Try Again goes back to what the screen opened on.
    func takeOverOpeningLoad() {
        openingContext = nil
        endFocusedOpening()
        pendingInitialComposes = false
    }

    /// The Inbox comment is on screen, or something the reader chose over it is: refreshing
    /// reads what is there.
    private func endFocusedOpening() {
        pendingInitialCommentID = nil
        pendingInitialReplyCommentID = nil
        pendingInitialFocusesChapter = false
        pendingInitialChapterPosition = nil
    }

    private func beginOpening() -> Int {
        latestOpening += 1
        openingContext = (latestOpening, scope, selectedChapter)
        return latestOpening
    }

    private func endOpening(_ id: Int) {
        if openingContext?.id == id { openingContext = nil }
    }

    private func openOn(_ newScope: Scope, chapter: AO3ChapterRef?) {
        openingContext = (latestOpening, newScope, chapter)
        scope = newScope
        selectedChapter = chapter
    }

    /// Clears the shown page when the scope/chapter changes, so the list shows
    /// the skeleton for the new context instead of the previous scope's comments.
    func resetForContextChange() {
        page = nil
        clearRenderedThreads()
        phase = .idle
        currentPageNumber = 1
        failedPage = nil
        latestLoad += 1
    }

    /// Drops the rendered page and everything derived from it. `conversationRows`
    /// is what the list actually renders, so clearing `displayThreads` alone
    /// would leave the previous scope's — or the previous *account's* — comments
    /// on screen. Expansion state goes too: it's keyed by root id, which means
    /// nothing once the threads are gone.
    private func clearRenderedThreads() {
        displayThreads = []
        flattenedRepliesByRoot = [:]
        conversationRows = []
        expandedRootIDs = []
        visibleReplyCounts = [:]
        collapsedRootIDs = []
    }

    /// The screen's first load. With no preselected chapter it's a plain All load;
    /// with one (the reader's chapter-aware Comments button) it resolves that AO3
    /// story-chapter against the live `/navigate` index and opens By Chapter on it,
    /// falling back to All if the index is unavailable or empty. Runs one page fetch
    /// (plus the small chapter index) — the `isApplyingInitialContext` flag keeps the
    /// view's onChange handlers from firing extra loads while scope/chapter are set.
    func loadInitial(auth: AO3AuthService) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        let expected = authContext
        if let commentID = pendingInitialCommentID {
            await loadFocusedThread(commentID: commentID, auth: auth)
            guard isCurrent(expected, auth) else { return }
            if phase == .loaded { endFocusedOpening() }
            return
        }
        guard let target = pendingInitialChapterPosition else {
            if pendingInitialFocusesChapter {
                await loadInitialChapterScope(auth: auth, expected: expected)
            } else {
                await load(auth: auth, expected: expected)
            }
            consumeInitialComposeIfNeeded(auth: auth, expected: expected)
            return
        }
        pendingInitialChapterPosition = nil
        let opening = beginOpening()
        defer { endOpening(opening) }

        await loadChaptersIfNeeded(auth: auth, expected: expected)
        guard isCurrent(expected, auth), isApplyingInitialContext else { return }
        guard let ref = chapterRef(forStoryPosition: target) else {
            // Index failed or the work has no chapter list (e.g. single-chapter):
            // work-level All comments show the same thread anyway.
            await load(auth: auth, expected: expected)
            consumeInitialComposeIfNeeded(auth: auth, expected: expected)
            return
        }
        openOn(.byChapter, chapter: ref)
        await load(auth: auth, expected: expected)
        consumeInitialComposeIfNeeded(auth: auth, expected: expected)
    }

    /// Work Details' "Chapter Comments" entry: open directly in By Chapter scope
    /// on the first chapter instead of All. Falls back to an All load when the
    /// chapter index is unavailable or empty (e.g. a single-chapter work).
    private func loadInitialChapterScope(auth: AO3AuthService, expected: AuthContext) async {
        pendingInitialFocusesChapter = false
        let opening = beginOpening()
        defer { endOpening(opening) }
        await loadChaptersIfNeeded(auth: auth, expected: expected)
        guard isCurrent(expected, auth), isApplyingInitialContext else { return }
        if let first = chapters.first { openOn(.byChapter, chapter: first) }
        await load(auth: auth, expected: expected)
    }

    /// Consumes the initial-compose intent after the first load. Only a current,
    /// signed-in session with a loaded page opens the composer — signed-out
    /// sessions keep the plain page (the write bar offers Log In) — and the
    /// intent is cleared either way so it can never fire on a later reload.
    private func consumeInitialComposeIfNeeded(auth: AO3AuthService, expected: AuthContext) {
        guard pendingInitialComposes else { return }
        pendingInitialComposes = false
        guard isCurrent(expected, auth), phase == .loaded, auth.isLoggedIn else { return }
        startComposer(auth: auth)
    }

    /// Loads the exact Inbox notification thread. AO3's standalone comment page
    /// tells us whether this is a reply via its rendered Parent Thread action; a
    /// reply then costs one additional explicit GET for that root. This remains
    /// bounded at two comment requests and never crawls work/chapter pages.
    private func loadFocusedThread(commentID: Int, auth: AO3AuthService) async {
        let expected = AuthContext.current(auth)
        guard isCurrent(expected, auth) else { return }
        let load = beginLoad()
        let opening = beginOpening()
        defer { endOpening(opening) }

        phase = .loading
        do {
            let targetPage = try await fetchStandaloneThread(
                commentID: commentID, auth: auth, expected: expected
            )
            guard isCurrent(expected, auth) else { return }
            guard let rootID = Self.focusedRootID(
                notificationCommentID: commentID, in: targetPage
            ) else { throw AO3Error.parse }
            let focusedPage: AO3CommentsPage
            if rootID == commentID {
                focusedPage = targetPage
            } else {
                focusedPage = try await fetchStandaloneThread(
                    commentID: rootID, auth: auth, expected: expected
                )
                guard isCurrent(expected, auth) else { return }
            }
            guard focusedPage.comments.contains(where: { $0.contains(commentID: rootID) }) else {
                throw AO3Error.parse
            }

            var presentedPage = focusedPage
            var chapterPageWasKept = false
            if pendingInitialFocusesChapter {
                var chapter = Self.chapterRef(in: focusedPage)
                if chapter == nil, let position = pendingInitialChapterPosition {
                    await loadChaptersIfNeeded(auth: auth, expected: expected)
                    guard isCurrent(expected, auth) else { return }
                    chapter = chapterRef(forStoryPosition: position)
                }
                guard load == latestLoad, isApplyingInitialContext else { return }
                guard let chapter else { throw AO3Error.parse }
                openOn(.byChapter, chapter: chapter)

                // The Chapter control promises the chapter's comments, not a
                // mislabeled isolated-thread screen. Fetch its real first page,
                // then include the explicitly requested root if it lives on a
                // later AO3 page so focus remains deterministic without crawling.
                guard let chapterPage = await fetchPage(
                    1, auth: auth, forceRefresh: false, expected: expected, load: load
                ) else { return }
                guard isCurrent(expected, auth) else { return }
                chapterPageWasKept = isKeptAfterFailure
                // A kept or cached page marks the screen loaded, but nothing is shown until the
                // work's details below: keep the spinner rather than "No Comments Yet" (A87).
                if page == nil { phase = .loading }
                presentedPage = Self.chapterPage(
                    chapterPage,
                    including: focusedPage,
                    focusedRootID: rootID
                )
            }

            absorbWorkAuthors(from: presentedPage)
            // Standalone and chapter comment pages can supply creator identities,
            // but not rating/fandom/chapter totals. This explicit Inbox navigation
            // resolves any missing summary fields with at most one work request.
            if workContext.needsSummaryEnrichment {
                await enrichWorkContextIfNeeded(auth: auth, expected: expected)
                guard isCurrent(expected, auth) else { return }
            }
            if let replyID = pendingInitialReplyCommentID,
               !presentedPage.comments.contains(where: { $0.contains(commentID: replyID) }) {
                throw AO3Error.parse
            }

            // Another scope or order was picked meanwhile: that load draws the list.
            guard load == latestLoad else { return }
            page = presentedPage
            rebuildDisplayThreads()
            currentPageNumber = 1
            initialFocusCommentID = rootID
            // The chapter's first page may be the copy kept after a failed read: its notice stays (A83).
            if !chapterPageWasKept {
                isOffline = false
                isFromCache = false
                isKeptAfterFailure = false
            }
            failedPage = nil
            phase = .loaded
            if let replyID = pendingInitialReplyCommentID,
               let target = presentedPage.comments
                   .flatMap(\.flattened)
                   .first(where: { $0.id == replyID }) {
                pendingInitialReplyCommentID = nil
                startComposer(replyingTo: target, auth: auth)
            }
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            guard isCurrent(expected, auth), load == latestLoad else { return }
            isOffline = Self.isOfflineError(error)
            phase = .failed(Self.message(for: error))
        }
    }

    /// Reads the page again. Until the Inbox comment the screen opens on is there, that is its
    /// thread and not the work's own comments.
    func retryInitialLoad(auth: AO3AuthService) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        if pendingInitialCommentID != nil {
            await loadInitial(auth: auth)
        } else {
            await load(auth: auth, forceRefresh: true)
        }
    }

    private func fetchStandaloneThread(
        commentID: Int, auth: AO3AuthService, expected: AuthContext
    ) async throws -> AO3CommentsPage {
        guard isCurrent(expected, auth) else { throw CancellationError() }
        let url = AO3Client.commentThreadURL(commentID: commentID)
        let request = try authenticatedRequest(for: url, auth: auth)
        let page = try await pacingWait.scoped {
            try await threadLoader(commentID, request)
        }
        guard isCurrent(expected, auth) else { throw CancellationError() }
        return page
    }

    private func enrichWorkContextIfNeeded(
        auth: AO3AuthService, expected: AuthContext
    ) async {
        guard isCurrent(expected, auth),
              workContext.needsSummaryEnrichment,
              let url = URL(string: "https://archiveofourown.org/works/\(workID)?view_adult=true")
        else { return }
        do {
            let request = try authenticatedRequest(for: url, auth: auth)
            let metadata = try await pacingWait.scoped {
                try await AO3Client.shared.workMetadata(workID: workID, request: request)
            }
            guard isCurrent(expected, auth) else { return }
            workContext = workContext.merging(AO3CommentsWorkContext(metadata: metadata))
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            // The comment thread itself is already loaded. Keep registered
            // commenters as User instead of turning optional badge enrichment
            // into a navigation failure.
        }
    }

    private func absorbWorkAuthors(from page: AO3CommentsPage) {
        guard !page.workAuthors.isEmpty else { return }
        workContext = workContext.merging(AO3CommentsWorkContext(
            title: "",
            authors: page.workAuthors,
            authorIdentities: page.workAuthorIdentities
        ))
    }

    /// A standalone root comment on a multichapter work carries the exact AO3
    /// chapter id in its byline, so the Chapter tap can enter By Chapter without
    /// a separate `/navigate` lookup in the normal case.
    nonisolated static func chapterRef(in page: AO3CommentsPage) -> AO3ChapterRef? {
        guard let comment = page.comments
            .flatMap(\.flattened)
            .first(where: { $0.chapterID != nil }),
              let chapterID = comment.chapterID
        else { return nil }
        let position = comment.storyChapterPosition ?? 1
        return AO3ChapterRef(id: chapterID, position: position, title: "")
    }

    /// AO3's standalone reply renders a Parent Thread action pointing at the
    /// owning root; top-level comments omit it and focus themselves.
    nonisolated static func focusedRootID(
        notificationCommentID: Int, in page: AO3CommentsPage
    ) -> Int? {
        guard let comment = page.comments
            .flatMap(\.flattened)
            .first(where: { $0.id == notificationCommentID })
        else { return nil }
        return comment.parentCommentID ?? comment.id
    }

    /// Preserves AO3's real chapter-page pagination while making the explicitly
    /// requested thread visible. No insertion occurs when that root is already
    /// present, so page-one content never duplicates it.
    nonisolated static func chapterPage(
        _ chapterPage: AO3CommentsPage,
        including focusedPage: AO3CommentsPage,
        focusedRootID: Int
    ) -> AO3CommentsPage {
        guard !chapterPage.comments.contains(where: { $0.contains(commentID: focusedRootID) }),
              let root = focusedPage.comments.first(where: {
                  $0.contains(commentID: focusedRootID)
              })
        else { return chapterPage }
        var result = chapterPage
        result.comments.insert(root, at: 0)
        return result
    }

    /// Maps a 1-based AO3 story-chapter number (already normalized by the reader
    /// against Preface/Summary/Afterword) to an actual chapter ref from `/navigate`,
    /// clamped into range so an over-count (e.g. Afterword past the last real chapter)
    /// lands on the last chapter. nil when the index is empty/unavailable.
    func chapterRef(forStoryPosition position: Int) -> AO3ChapterRef? {
        guard let clamped = Self.clampedChapterPosition(position, chapterCount: chapters.count) else {
            return nil
        }
        return chapters.first { $0.position == clamped } ?? chapters.last
    }

    /// Clamps a target story-chapter number into `1...chapterCount`; nil when there
    /// are no chapters. Pure (nonisolated) so it's unit-testable off the main actor.
    nonisolated static func clampedChapterPosition(_ position: Int, chapterCount: Int) -> Int? {
        guard chapterCount > 0 else { return nil }
        return min(max(position, 1), chapterCount)
    }

    /// Initial load (or scope/chapter/order change). Serves fresh cache instantly;
    /// otherwise fetches exactly one page.
    func load(
        auth: AO3AuthService,
        forceRefresh: Bool = false,
        expectedGeneration: Int? = nil
    ) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        guard expectedGeneration == nil || auth.sessionGeneration == expectedGeneration else {
            return
        }
        syncAuthenticationContext(auth: auth)
        let expected = authContext
        await load(auth: auth, forceRefresh: forceRefresh, expected: expected)
    }

    private func load(
        auth: AO3AuthService, forceRefresh: Bool = false,
        expected: AuthContext
    ) async {
        guard isCurrent(expected, auth) else { return }
        let load = beginLoad()
        // Newest-first starts at the last page; we may need one fetch of page 1
        // first to learn the page count (cached afterwards).
        var target = 1
        if newestFirst {
            if let known = knownTotalPages() {
                target = known
            } else if let first = await fetchPage(
                1, auth: auth, forceRefresh: forceRefresh, expected: expected, load: load
            ) {
                guard isCurrent(expected, auth), load == latestLoad else { return }
                target = first.totalPages
            } else {
                // fetchPage set the failure phase. With comments on screen this was a refresh,
                // not a turn to page 1.
                if load == latestLoad, failedPage != nil {
                    failedPage = nil
                    isKeptAfterFailure = true
                }
                return
            }
        }
        guard isCurrent(expected, auth) else { return }
        await loadPage(
            target, auth: auth, forceRefresh: forceRefresh, expected: expected, load: load
        )
    }

    func loadPage(_ number: Int, auth: AO3AuthService, forceRefresh: Bool = false) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        let expected = authContext
        await loadPage(
            number, auth: auth, forceRefresh: forceRefresh, expected: expected, load: beginLoad()
        )
    }

    private func loadPage(
        _ number: Int, auth: AO3AuthService, forceRefresh: Bool,
        expected: AuthContext, load: Int
    ) async {
        guard isCurrent(expected, auth) else { return }
        guard let fetched = await fetchPage(
            number, auth: auth, forceRefresh: forceRefresh, expected: expected, load: load
        ), isCurrent(expected, auth), load == latestLoad else {
            return
        }
        failedPage = nil
        absorbWorkAuthors(from: fetched)
        page = fetched
        // An order picked over an Inbox comment that didn't load brings these: they stay.
        endFocusedOpening()
        rebuildDisplayThreads()
        currentPageNumber = fetched.currentPage
        phase = .loaded
    }

    private func rebuildDisplayThreads() {
        guard let page else {
            clearRenderedThreads()
            return
        }
        displayThreads = Self.orderedDisplayThreads(
            from: page.comments, newestFirst: newestFirst
        )
        // Walk each reply tree once, here, rather than in the view. The rows
        // only ever slice this for chunking, but computing it in `body` meant
        // every layout pass — including every frame of a swipe — re-walked and
        // re-allocated the whole tree for every visible thread.
        flattenedRepliesByRoot = Dictionary(
            uniqueKeysWithValues: displayThreads.map {
                ($0.id, CommentThreadGeometry.flattenedReplies(from: $0))
            }
        )
        rebuildConversationRows()
    }

    private func rebuildConversationRows() {
        conversationRows = CommentConversationBuilder.rows(
            roots: displayThreads,
            repliesByRoot: flattenedRepliesByRoot,
            expandedRootIDs: expandedRootIDs,
            visibleReplyCounts: visibleReplyCounts,
            collapsedRootIDs: collapsedRootIDs,
            // Inline down to AO3's own nesting limit; anything deeper goes behind
            // "Continue thread". The thread screen is the only caller that renders
            // a subtree in full.
            maxDepth: CommentThreadGeometry.maxInlineDepth
        )
    }

    /// Folds a whole conversation shut, or opens it again.
    ///
    /// Collapsing also drops any "show more" progress for that root: reopening a
    /// thread the reader had walked deep into and dumping them back at reply 40
    /// is worse than starting it fresh.
    func toggleCollapsed(rootID: Int) {
        if collapsedRootIDs.contains(rootID) {
            collapsedRootIDs.remove(rootID)
            // Reopening means "show me the replies": expand at the first chunk.
            // Collapsing dropped `expandedRootIDs`, so without this a long thread
            // came back as only its "Show N replies" row.
            expandedRootIDs.insert(rootID)
        } else {
            collapsedRootIDs.insert(rootID)
            expandedRootIDs.remove(rootID)
            visibleReplyCounts[rootID] = nil
        }
        rebuildConversationRows()
    }

    /// "Show N replies" on a collapsed thread opens it; a later tap on "Show N
    /// more" reveals the next chunk. One entry point for both, since the
    /// expander row can't tell which case it is.
    func expandReplies(rootID: Int) {
        if expandedRootIDs.contains(rootID) {
            visibleReplyCounts[rootID] =
                (visibleReplyCounts[rootID] ?? CommentThreadGeometry.repliesChunkSize)
                    + CommentThreadGeometry.repliesChunkSize
        } else {
            expandedRootIDs.insert(rootID)
        }
        rebuildConversationRows()
    }

    /// Forces a thread fully open so a "Thread"/"Parent Thread" jump can't land
    /// on a reply that collapsing — or chunking — has left out of the row list.
    /// `scrollTo` silently no-ops on an id that was never materialized, so this
    /// lifts the chunk cap as well as expanding, which is what the old
    /// `startsExpanded` flag did.
    func forceExpand(rootID: Int) {
        let total = flattenedRepliesByRoot[rootID]?.count ?? 0
        let alreadyFullyShown = expandedRootIDs.contains(rootID)
            && !collapsedRootIDs.contains(rootID)
            && (visibleReplyCounts[rootID] ?? CommentThreadGeometry.repliesChunkSize) >= total
        guard !alreadyFullyShown else { return }
        // A jump into a folded conversation has to open it, or `scrollTo` lands on
        // an id that was never materialized and silently does nothing.
        collapsedRootIDs.remove(rootID)
        expandedRootIDs.insert(rootID)
        visibleReplyCounts[rootID] = max(total, CommentThreadGeometry.repliesChunkSize)
        rebuildConversationRows()
    }

    /// Root-thread display order for a fetched page. Newest-first reverses only
    /// the top-level roots; each root keeps its full reply tree intact so the
    /// view can nest cards under the immediate parent (T-86). Pure so tests can
    /// pin the contract without standing up a live model load.
    nonisolated static func orderedDisplayThreads(
        from comments: [AO3Comment], newestFirst: Bool
    ) -> [AO3Comment] {
        newestFirst ? Array(comments.reversed()) : comments
    }

    /// The top-level root that owns `commentID` (itself or a descendant), used
    /// to materialize the List row before scrolling to a nested `.id`.
    func rootID(containing commentID: Int) -> Int? {
        Self.rootID(containing: commentID, in: displayThreads)
    }

    /// Pure lookup over a display-thread list (testable without a live load).
    nonisolated static func rootID(containing commentID: Int, in threads: [AO3Comment]) -> Int? {
        threads.first { $0.contains(commentID: commentID) }?.id
    }

    /// The comment itself, wherever it sits in the loaded page — the subtree that
    /// "Thread" pushes. AO3's own Thread / Parent Thread pages are rooted at the
    /// chosen comment, not at its top-level ancestor, so this returns the node
    /// rather than the root that owns it.
    ///
    /// No request: the target is always already on the fetched page, which is why
    /// the pushed screen can render straight from the model.
    func comment(withID commentID: Int) -> AO3Comment? {
        Self.comment(withID: commentID, in: displayThreads)
    }

    /// Pure lookup over a display-thread list (testable without a live load).
    nonisolated static func comment(withID commentID: Int, in threads: [AO3Comment]) -> AO3Comment? {
        for thread in threads {
            if thread.id == commentID { return thread }
            if let found = comment(withID: commentID, in: thread.replies) { return found }
        }
        return nil
    }

    /// One page, via cache unless stale/bypassed. Returns nil after setting a
    /// user-readable failure phase (keeping any cached page visible).
    private func fetchPage(
        _ number: Int, auth: AO3AuthService, forceRefresh: Bool,
        expected: AuthContext, load: Int
    ) async -> AO3CommentsPage? {
        guard isCurrent(expected, auth), load == latestLoad else { return nil }
        // Key includes session identity so a signed-out fetch (no Reply/Edit
        // actions) is never reused after login — that was hiding Reply in All
        // when By Chapter was loaded fresh under the same work id.
        let key = CommentsPageCache.Key(
            workID: workID,
            chapterID: chapterForRequests,
            page: number,
            authenticationScope: expected.cacheScope,
            sessionGeneration: expected.generation
        )
        if !forceRefresh, let cached = cache.freshPage(for: key) {
            isFromCache = true
            isKeptAfterFailure = false
            if phase != .loaded { phase = .loaded }
            return cached
        }
        if forceRefresh {
            // Skipping `cache` above is not enough. Signed out,
            // `authenticatedRequest` returns nil and the fetch goes through the
            // anonymous session, whose `URLCache` honours the
            // `max-age=600, public` AO3 serves on the comments page. Unconditional
            // rather than gated on `auth.isLoggedIn`: on the authenticated path it
            // is a no-op the request policy already covers, and one line beats a
            // branch that has to stay in step with `authenticatedRequest`.
            await AO3Client.shared.invalidateCachedResponses()
        }

        phase = page == nil ? .loading : phase
        do {
            let request = try authenticatedRequest(
                for: AO3Client.commentsPageURL(workID: workID, chapterID: chapterForRequests, page: number), auth: auth
            )
            let fetched = try await pacingWait.scoped {
                try await pageLoader(workID, chapterForRequests, number, request)
            }
            guard isCurrent(expected, auth) else { return nil }
            cache.store(fetched, for: key)
            guard load == latestLoad else { return nil }
            isOffline = false
            isFromCache = false
            isKeptAfterFailure = false
            return fetched
        } catch is CancellationError {
            return nil
        } catch let error as URLError where error.code == .cancelled {
            return nil
        } catch AO3Error.authenticationRequired {
            guard isCurrent(expected, auth), load == latestLoad else { return nil }
            phase = .failed(Self.message(for: AO3Error.authenticationRequired))
            return nil
        } catch {
            guard isCurrent(expected, auth), load == latestLoad else { return nil }
            isOffline = Self.isOfflineError(error)
            // Keep showing a cached page if one exists (marked stale) — only a
            // cold miss surfaces the full-screen failure state.
            if let cached = cache.page(for: key) {
                isFromCache = true
                isKeptAfterFailure = true
                phase = .loaded
                return cached
            }
            // The comments on screen stay under a page turn, or a refresh, that failed.
            if page != nil, phase == .loaded {
                if number == currentPageNumber {
                    isKeptAfterFailure = true
                } else {
                    failedPage = (number, Self.message(for: error))
                }
                return nil
            }
            phase = .failed(Self.message(for: error))
            return nil
        }
    }

    /// The chapter index, fetched once per work per session (small /navigate page).
    func loadChaptersIfNeeded(auth: AO3AuthService) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        let expected = authContext
        await loadChaptersIfNeeded(auth: auth, expected: expected)
    }

    private func loadChaptersIfNeeded(
        auth: AO3AuthService, expected: AuthContext
    ) async {
        guard isCurrent(expected, auth) else { return }
        guard !chaptersLoaded else { return }
        let context = authContext
        if let cached = cache.chapters(
            forWork: workID,
            authenticationScope: context.cacheScope,
            sessionGeneration: context.generation
        ) {
            chapters = cached
            chaptersLoaded = true
            chaptersFailureMessage = nil
            return
        }
        do {
            let request = try authenticatedRequest(
                for: AO3Client.chapterIndexURL(workID: workID), auth: auth
            )
            let fetched = try await pacingWait.scoped {
                try await chapterLoader(workID, request)
            }
            guard isCurrent(expected, auth) else { return }
            cache.storeChapters(
                fetched, forWork: workID,
                authenticationScope: context.cacheScope,
                sessionGeneration: context.generation
            )
            chapters = fetched
            chaptersLoaded = true
            chaptersFailureMessage = nil
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            guard isCurrent(expected, auth) else { return }
            chaptersFailureMessage = Self.message(for: error)
        }
    }

    private static func submitComment(
        context: AO3CommentContext,
        editTarget: AO3Comment?,
        body: String,
        expectedGeneration: Int,
        auth: AO3AuthService,
        onFormPrepared: @escaping @MainActor (Bool) -> Void
    ) async throws {
        if let editTarget {
            _ = try await auth.editComment(
                commentID: editTarget.id,
                content: body,
                expectedGeneration: expectedGeneration
            )
        } else if let parentID = context.parentCommentID {
            _ = try await auth.postCommentReply(
                parentCommentID: parentID,
                content: body,
                expectedGeneration: expectedGeneration,
                workID: context.workID,
                onFormPrepared: onFormPrepared
            )
        } else {
            _ = try await auth.postComment(
                workID: context.workID,
                content: body,
                expectedGeneration: expectedGeneration,
                onFormPrepared: onFormPrepared
            )
        }
    }

    // MARK: Composer

    func startComposer(replyingTo parent: AO3Comment? = nil, auth: AO3AuthService) {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        let resolvedParent: AO3Comment?
        if let requested = parent {
            guard let current = displayedComment(id: requested.id), current.canReply else { return }
            resolvedParent = current
        } else {
            resolvedParent = nil
        }
        let context = AO3CommentContext(
            workID: workID,
            chapterID: chapterForRequests,
            parentCommentID: resolvedParent?.id
        )
        composerParent = resolvedParent
        composerEditTarget = nil
        composerContext = context
        composerText = drafts.draft(for: context, identity: authContext.identity)
        // Unconditional: rehydrates an unresolved earlier attempt for this
        // exact draft (context + text + identity) as blocked again — even
        // from a brand-new guard — instead of resetting to idle.
        adoptSubmissionGuardToComposerState()
    }

    private func adoptSubmissionGuardToComposerState() {
        guard let composerContext, composerEditTarget == nil else { return }
        submissionGuard.adopt(CommentSubmissionKey(
            context: composerContext,
            body: composerText,
            identity: authContext.identity
        ))
    }

    /// Re-syncs the guard ONLY while it's currently showing `.ambiguous`, so
    /// editing away from a blocked submission's exact text immediately exits
    /// that display (Check Again disappears, Post becomes available for this
    /// now-distinct text) instead of staying stuck on a stale banner. Scoped
    /// to `.ambiguous` specifically — unlike `startComposer`'s unconditional
    /// adopt, this must never also reset an unrelated `.failed`/`.succeeded`
    /// display just because the user kept typing. The durable entry for the
    /// ORIGINAL text is untouched either way — reopening or retyping it still
    /// shows it blocked. Call on every composer text change.
    func syncSubmissionGuardToComposerText() {
        guard case .ambiguous = submissionGuard.phase else { return }
        adoptSubmissionGuardToComposerState()
    }

    /// Opens the composer to edit an existing own comment. Prefills the rendered
    /// text — AO3 comments are usually plain text; heavy formatting is better
    /// edited on AO3 itself (documented limitation). Edits never enter the
    /// `.ambiguous` phase (they're safe to retry explicitly, see `submit()`), so
    /// an unconditional reset here can't unblock a duplicate the way a reply's
    /// could — unlike `startComposer`, this doesn't need the same guard.
    func startEditing(_ comment: AO3Comment, auth: AO3AuthService) {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        guard let comment = displayedComment(id: comment.id), comment.editPath != nil else { return }
        composerParent = nil
        composerEditTarget = comment
        composerContext = AO3CommentContext(workID: workID, chapterID: comment.chapterID)
        composerText = comment.bodyText
        submissionGuard.reset()
    }

    func deletableComment(_ comment: AO3Comment, auth: AO3AuthService) -> AO3Comment? {
        guard belongsToCurrentSession(auth: auth) else { return nil }
        syncAuthenticationContext(auth: auth)
        guard let current = displayedComment(id: comment.id), current.deletePath != nil else {
            return nil
        }
        return current
    }

    private func displayedComment(id: Int) -> AO3Comment? {
        displayThreads.flatMap(\.flattened).first { $0.id == id }
    }

    func closeComposer() {
        composerContext = nil
        composerParent = nil
        composerEditTarget = nil
    }

    func saveDraft() {
        // Edits don't use the draft store — a stale edit draft could silently
        // overwrite a newer comment revision.
        guard let composerContext, composerEditTarget == nil else { return }
        // A's draft must never appear when B opens the same work/comment target.
        drafts.save(composerText, for: composerContext, identity: authContext.identity)
    }

    /// The full defensive submit flow (see COMMENTS_HANDOFF.md):
    /// one POST at most per attempt; ambiguous outcomes verify before any retry
    /// becomes possible; the draft survives until verified success.
    func submit(auth: AO3AuthService) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        let expected = authContext
        guard let context = composerContext else { return }
        let body = composerText
        let editTarget = composerEditTarget
        let key = CommentSubmissionKey(
            context: context, body: body,
            identity: editTarget.map { "\(expected.identity)#edit\($0.id)" } ?? expected.identity
        )
        guard submissionGuard.begin(key) else { return }
        var commentMayBeHidden = false

        do {
            guard isCurrent(expected, auth) else { return }
            try await commentSubmitter(
                context, editTarget, body, expected.generation, auth,
                { commentMayBeHidden = $0 }
            )
            guard isCurrent(expected, auth), submissionGuard.pendingKey == key else { return }
            submissionGuard.succeed()
            if editTarget == nil {
                drafts.clearVariants(for: context, identity: expected.identity)
            }
        } catch {
            guard isCurrent(expected, auth), submissionGuard.pendingKey == key else { return }
            if editTarget == nil, Self.isAmbiguousSubmitError(error) {
                submissionGuard.markAmbiguous(
                    Self.ambiguousSubmitMessage(for: error),
                    commentMayBeHidden: commentMayBeHidden
                )
                await runVerification(auth: auth, context: context, expected: expected)
            } else {
                // An ambiguous edit surfaces as an explicit couldn't-confirm
                // failure (`AO3WriteError.unconfirmed` message) rather than
                // entering the ambiguous store — re-PUTs are NOT idempotent
                // upstream (every update re-stamps `edited_at`, re-notifies, and
                // consumes rate limit), so the message tells the user to check
                // AO3 first; an unresolved-edit state is CAA-13 (Part E).
                submissionGuard.fail(Self.message(for: error))
            }
        }

        guard isCurrent(expected, auth) else { return }
        await finishIfSucceeded(auth: auth, expected: expected)
    }

    /// Re-runs verification for an ambiguous submission ("Check Again").
    func reverify(auth: AO3AuthService) async {
        guard belongsToCurrentSession(auth: auth) else { return }
        syncAuthenticationContext(auth: auth)
        let expected = authContext
        guard let context = composerContext, case .ambiguous = submissionGuard.phase else { return }
        await runVerification(auth: auth, context: context, expected: expected)
        guard isCurrent(expected, auth) else { return }
        await finishIfSucceeded(auth: auth, expected: expected)
    }

    /// What verification must check: `pendingKey`'s own body, never the
    /// composer's *current* text. "Check Again" can run after the user has
    /// typed something different from what was originally posted;
    /// authoritatively checking THAT edited text against AO3 would verify the
    /// wrong thing and, on `.absent`, release the block on the real
    /// unresolved submission — re-enabling a genuine duplicate POST for it.
    /// This function doesn't even take the composer's live text as an input,
    /// so that can't leak in by accident. `context` still comes from the live
    /// composer (not `pendingKey.context`, which is chapter-stripped for
    /// dedup) so draft clearing hits the exact key the draft was saved under.
    /// Pure and `nonisolated` so the "verify the pending key, not whatever's
    /// on screen" invariant is directly unit-testable.
    nonisolated static func verificationTarget(
        pendingKey: CommentSubmissionKey?, composerContext: AO3CommentContext
    ) -> (context: AO3CommentContext, body: String)? {
        guard let pendingKey else { return nil }
        return (composerContext, pendingKey.normalizedBody)
    }

    private func runVerification(
        auth: AO3AuthService, context: AO3CommentContext, expected: AuthContext
    ) async {
        guard isCurrent(expected, auth) else { return }
        guard let target = Self.verificationTarget(
            pendingKey: submissionGuard.pendingKey, composerContext: context
        ) else { return }
        guard let pendingKey = submissionGuard.pendingKey else { return }
        let submittedAt = submissionGuard.pendingSubmittedAt
        let commentMayBeHidden = submissionGuard.pendingCommentMayBeHidden
        submissionGuard.beginVerifying()
        // A reply verifies against its own parent thread (the exact
        // authoritative endpoint), not a page number, so no "which page was
        // showing" state is needed here — see `AO3AuthService.verifyCommentPosted`.
        let verification: AO3AuthService.CommentVerification
        do {
            verification = try await commentVerifier(
                target.context,
                target.body,
                submittedAt,
                commentMayBeHidden,
                expected.generation,
                auth
            )
        } catch {
            guard isCurrent(expected, auth), submissionGuard.pendingKey == pendingKey else { return }
            submissionGuard.markAmbiguous(Self.message(for: error))
            return
        }
        guard isCurrent(expected, auth), submissionGuard.pendingKey == pendingKey else { return }
        if case .found = verification {
            drafts.clearVariants(for: target.context, identity: pendingKey.identity)
        }
        submissionGuard.resolveAmbiguity(verification)
    }

    private func finishIfSucceeded(
        auth: AO3AuthService, expected: AuthContext
    ) async {
        guard isCurrent(expected, auth),
              submissionGuard.phase == .succeeded,
              composerContext != nil
        else { return }
        // A reply or an edit belongs to the page the reader is on. The default reload goes to
        // the newest or the first page, where an open thread's comment is not: the thread
        // then said the comment was gone, just after AO3 accepted the reply (audit A20-5).
        let staysOnPage = composerContext?.parentCommentID != nil || composerEditTarget != nil
        let pageOnScreen = currentPageNumber
        closeComposer()
        composerText = ""
        // One refresh so the new/updated comment is visible (bypasses cache).
        if staysOnPage {
            await loadPage(pageOnScreen, auth: auth, forceRefresh: true, expected: expected, load: beginLoad())
        } else {
            await load(auth: auth, forceRefresh: true, expected: expected)
        }
    }

    // MARK: Error classification

    // The rest of this section — `isAmbiguousSubmitError`, `ambiguousSubmitMessage`
    // and `message(for:)` — lives in `CommentsErrorMessages.swift`, moved there so
    // this class body fits SwiftLint's `type_body_length` limit. `isOfflineError`
    // stays here because it is `private` and called from this file.
    private static func isOfflineError(_ error: Error) -> Bool {
        (error as? URLError).map { UserFacingError.isOffline($0.code) } ?? false
    }
}

extension CommentsModel {
    private func knownTotalPages() -> Int? {
        // Keyed by the current auth scope/generation only — another authentication
        // context's cached page count can legitimately differ (AO3 hides some
        // comments from some viewers), so sizing "newest first" off it would jump
        // to the wrong last page. A miss just costs the one page-1 fetch `load`
        // already falls back to.
        let key = CommentsPageCache.Key(
            workID: workID, chapterID: chapterForRequests, page: 1,
            authenticationScope: authContext.cacheScope,
            sessionGeneration: authContext.generation
        )
        return cache.page(for: key)?.totalPages
    }
}

/// Comment-page + chapter-index cache for one Comments-viewing session. Each
/// `CommentsModel` owns its own instance (never a shared singleton), so entries
/// live exactly as long as the screen does — cleared for free on dismiss when
/// SwiftUI deallocates the `@State` that owns it.
///
/// Owning the cache per screen bounds how *much* is retained, but not how *stale*
/// any one entry gets: a Comments screen left open would otherwise serve its first
/// fetch for the rest of its life, and the stale banner only appears when offline.
/// Hence the TTL on `freshPage`. Reads that would rather have something old than
/// nothing at all use `page` instead.
///
/// Intentionally in-memory only — comments are live site state, not library
/// content, and nothing here is meant to outlive the session that fetched it.
@MainActor
final class CommentsPageCache {
    struct Key: Hashable {
        let workID: Int
        let chapterID: Int?
        let page: Int
        let authenticationScope: String
        let sessionGeneration: Int

        fileprivate var pageKey: PageKey { PageKey(workID: workID, chapterID: chapterID, page: page) }
    }

    fileprivate struct PageKey: Hashable {
        let workID: Int
        let chapterID: Int?
        let page: Int
    }

    private var pages: ScopedTTLCache<PageKey, AO3CommentsPage>
    private var chapterIndexes = ScopedTTLCache<Int, [AO3ChapterRef]>(ttl: .infinity, staleWindow: .infinity)

    init(ttl: TimeInterval = 300) {
        pages = ScopedTTLCache(ttl: ttl, staleWindow: .infinity)
    }

    /// Any cached entry, however old — for reads where a stale page beats no page.
    func page(for key: Key) -> AO3CommentsPage? {
        pages.stale(key.pageKey, scope: key.authenticationScope, generation: key.sessionGeneration, now: Date())
    }

    /// A cached entry still inside the TTL, for the happy-path read: past it, the
    /// page re-fetches on the next visit rather than being served indefinitely.
    func freshPage(for key: Key) -> AO3CommentsPage? {
        pages.fresh(key.pageKey, scope: key.authenticationScope, generation: key.sessionGeneration, now: Date())
    }

    func store(_ page: AO3CommentsPage, for key: Key) {
        pages.insert(
            page, for: key.pageKey,
            scope: key.authenticationScope, generation: key.sessionGeneration, now: page.fetchedAt
        )
    }

    /// Chapter titles can include owner-only drafts, so they are scoped exactly
    /// like comment pages (including same-account re-login generations).
    func chapters(forWork workID: Int, authenticationScope: String, sessionGeneration: Int) -> [AO3ChapterRef]? {
        chapterIndexes.fresh(workID, scope: authenticationScope, generation: sessionGeneration, now: Date())
    }

    func storeChapters(
        _ refs: [AO3ChapterRef], forWork workID: Int,
        authenticationScope: String, sessionGeneration: Int
    ) {
        chapterIndexes.insert(refs, for: workID, scope: authenticationScope, generation: sessionGeneration, now: Date())
    }
}
