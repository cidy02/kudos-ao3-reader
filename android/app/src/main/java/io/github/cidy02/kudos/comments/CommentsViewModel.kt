package io.github.cidy02.kudos.comments

import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.Job
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterIndexRepository
import io.github.cidy02.kudos.network.ao3.chapters.AO3ChapterRef
import io.github.cidy02.kudos.network.ao3.comments.AO3Comment
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentRepository
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentTarget
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentThread
import io.github.cidy02.kudos.network.ao3.comments.CommentDraftStore
import io.github.cidy02.kudos.network.ao3.comments.CommentDraftIdentity
import io.github.cidy02.kudos.network.ao3.comments.CommentSubmissionKey
import io.github.cidy02.kudos.network.ao3.comments.CommentSubmissionStore
import io.github.cidy02.kudos.network.ao3.comments.CommentVerification
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.isOffline
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

enum class CommentOrder {
    OldestFirst,
    NewestFirst
}

enum class CommentScope {
    All,
    ByChapter
}

sealed interface CommentsUiState {
    data object Loading : CommentsUiState
    data class Loaded(val thread: AO3CommentThread) : CommentsUiState
    data class AuthRequired(val message: String) : CommentsUiState
    data class Error(val message: String) : CommentsUiState
}

/** The iOS comments destination's access/failure words, including reader-menu entry. */
internal fun commentsReadErrorMessage(error: AO3Error): String = when (error) {
    AO3Error.AuthenticationRequired -> "Log in to AO3 to do that."
    AO3Error.Forbidden -> "AO3 declined the request. The work may be restricted to logged-in users."
    AO3Error.NotFound -> "AO3 couldn't find these comments — the work may be hidden or deleted."
    is AO3Error.RateLimited -> "AO3 is asking for a pause. Please try again in a moment."
    is AO3Error.Network -> if (error.offline) {
        "You're offline. Comments will load when you're back online."
    } else error.displayMessage()
    else -> error.displayMessage()
}

class CommentsViewModel(
    private val repository: AO3CommentRepository,
    val initialTarget: AO3CommentTarget?,
    private val draftStore: CommentDraftStore? = null,
    /** The comment an Inbox row asked for: the first load is that thread, not the work's page 1. */
    private val initialFocusedCommentId: Long? = null,
    /**
     * With [initialFocusedCommentId], the Inbox's "Chapter Comments": that comment's chapter, with its
     * thread on the chapter's first page. The number is only the chapter's label until the index is read.
     */
    private val initialChapterPosition: Int? = null,
    /**
     * The session's count, read beside the name. A name is not a reader: signing out and back in under
     * the same name is another session, and what AO3 served the first is not the second's (audit A32-5).
     */
    private val sessionGeneration: () -> Int = { 0 },
    /**
     * iOS `newestFirst = true`: comments open on the newest. The work's last page is where those
     * are, so the first open reads page 1 for the count of pages and then the last (see [read]).
     */
    initialOrder: CommentOrder = CommentOrder.NewestFirst,
    private val submissions: CommentSubmissionStore = CommentSubmissionStore.shared,
    private val chapterIndexRepository: AO3ChapterIndexRepository? = null,
    /**
     * Sends "Mute <name>" (WORK-6). Null: no row offers Mute. Before [currentUsername], which
     * callers pass as a trailing lambda.
     */
    writeRepository: io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository? = null,
    /**
     * Read at each save and load, never kept: the screen's first frame did not yet know who
     * was signed in, the name was captured then, and every signed-in reader's drafts were
     * stored as the guest's, where the next account found them (audit A18-2).
     */
    private val currentUsername: () -> String? = { null }
) : ViewModel() {
    private val _state = MutableStateFlow<CommentsUiState>(CommentsUiState.Loading)
    val state: StateFlow<CommentsUiState> = _state.asStateFlow()

    private val _order = MutableStateFlow(initialOrder)
    val order: StateFlow<CommentOrder> = _order.asStateFlow()

    private val _scope = MutableStateFlow(
        if (initialTarget is AO3CommentTarget.Chapter) CommentScope.ByChapter else CommentScope.All
    )
    val scope: StateFlow<CommentScope> = _scope.asStateFlow()

    private val _chapters = MutableStateFlow<List<AO3ChapterRef>>(emptyList())
    val chapters: StateFlow<List<AO3ChapterRef>> = _chapters.asStateFlow()

    private val _selectedChapter = MutableStateFlow<AO3ChapterRef?>(null)
    val selectedChapter: StateFlow<AO3ChapterRef?> = _selectedChapter.asStateFlow()

    private val _chaptersFailed = MutableStateFlow(false)
    val chaptersFailed: StateFlow<Boolean> = _chaptersFailed.asStateFlow()
    private val _chaptersFailureMessage = MutableStateFlow<String?>(null)
    val chaptersFailureMessage = _chaptersFailureMessage.asStateFlow()
    /** True while the chapter list is being asked for: the picker shows that, not an empty sheet. */
    private val _chaptersLoading = MutableStateFlow(false)
    val chaptersLoading: StateFlow<Boolean> = _chaptersLoading.asStateFlow()

    private val _draft = MutableStateFlow("")
    val draft: StateFlow<String> = _draft.asStateFlow()

    private val _isDraftRestored = MutableStateFlow(false)
    val isDraftRestored: StateFlow<Boolean> = _isDraftRestored.asStateFlow()

    private val _submitting = MutableStateFlow(false)
    val submitting: StateFlow<Boolean> = _submitting.asStateFlow()
    private val _verifying = MutableStateFlow(false)
    val verifying: StateFlow<Boolean> = _verifying.asStateFlow()

    private val _message = MutableStateFlow<String?>(null)
    val message: StateFlow<String?> = _message.asStateFlow()
    private val _messageIsError = MutableStateFlow(false)
    val messageIsError: StateFlow<Boolean> = _messageIsError.asStateFlow()

    private fun setMessage(text: String?, isError: Boolean = false) {
        _messageIsError.value = isError
        _message.value = text
    }

    private val _currentTarget = MutableStateFlow(initialTarget)
    val currentTarget: StateFlow<AO3CommentTarget?> = _currentTarget.asStateFlow()

    private val _focusedCommentId = MutableStateFlow<Long?>(null)
    val focusedCommentId: StateFlow<Long?> = _focusedCommentId.asStateFlow()

    private val _replyTarget = MutableStateFlow<ReplyTarget?>(null)
    val replyTarget: StateFlow<ReplyTarget?> = _replyTarget.asStateFlow()

    private val _composerParent = MutableStateFlow<AO3Comment?>(null)
    val composerParent: StateFlow<AO3Comment?> = _composerParent.asStateFlow()

    private val _editTarget = MutableStateFlow<AO3Comment?>(null)
    val editTarget: StateFlow<AO3Comment?> = _editTarget.asStateFlow()

    private val _composerPresented = MutableStateFlow(false)
    val composerPresented: StateFlow<Boolean> = _composerPresented.asStateFlow()

    private val _composerTarget = MutableStateFlow<AO3CommentTarget?>(null)
    /** What the open composer posts to. The sheet's note is about this, not about the scope now shown. */
    val composerTarget: StateFlow<AO3CommentTarget?> = _composerTarget.asStateFlow()

    /** Who the model reads and writes for: the published name and that session's count. */
    private data class Viewer(val username: String?, val generation: Int) {
        val draftIdentity get() = CommentDraftIdentity.forViewer(username, generation)
    }
    private fun currentViewer() = Viewer(currentUsername(), sessionGeneration())

    /**
     * "Mute <name>" from a comment's menu (iOS `CommentsView.beginMute`): the author page's confirm
     * page read on the tap, a native dialog, and one POST from its button. See [CommentMuteFlow].
     */
    val mute = CommentMuteFlow(writeRepository, viewModelScope, { currentUsername() to sessionGeneration() })

    /** The menu's Mute, for the reader now on screen. A reader who changed gets the screen read again first. */
    fun beginMute(target: io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute) {
        if (syncViewer()) return
        mute.begin(target)
    }

    /** The confirm dialog's button. */
    fun confirmMute() {
        if (syncViewer()) return
        mute.confirm()
    }

    /**
     * The pages read for this screen, kept while it is open and for five minutes each (iOS
     * `CommentsPageCache`, docs/AO3_NETWORKING_POLICY.md "Comments"): in memory, this screen's own,
     * and one reader's. Going back a page, or changing the order, asks AO3 nothing it was just
     * asked. A write empties it: every page after the comment's may have moved.
     */
    private data class PageKey(val target: AO3CommentTarget, val page: Int, val viewer: Viewer)
    private val pages = mutableMapOf<PageKey, Pair<AO3CommentThread, Long>>()

    private suspend fun page(target: AO3CommentTarget, page: Int, fresh: Boolean): AO3Result<AO3CommentThread> {
        val key = PageKey(target, page, currentViewer())
        if (!fresh) pages[key]?.takeIf { System.currentTimeMillis() - it.second < PAGE_KEPT_MS }
            ?.let { return AO3Result.Success(it.first) }
        val result = repository.loadThread(target, page, null)
        // AO3's own answer only: a copy kept from an earlier day is shown, and asked for again.
        if (result is AO3Result.Success && !result.isStale) pages[key] = result.value to System.currentTimeMillis()
        return result
    }

    /** The reader everything now on screen was read for. [syncViewer] moves it. */
    private var viewer = currentViewer()

    /**
     * What a composer was opened for, and for whom. Captured when it opens: its draft slot and its send
     * are these, whatever the screen has moved to by then (iOS `composerContext`). The model used to ask
     * "what is on screen now" at each save and each send, so a draft read for the work could open in,
     * be saved as, and be sent as the chapter's the reader had since chosen (audits A28-1, A30-1, A32-1).
     */
    private class Composer(
        val target: AO3CommentTarget, val viewer: Viewer, val replyTo: Long? = null, val edit: AO3Comment? = null
    ) {
        /**
         * Until its own stored draft has been read the field holds what the last composer or the page
         * left there, and nothing is saved from it.
         */
        var draftRead = false
    }

    /**
     * The composer that is open, or still reading its draft before it opens. A draft lookup or a send
     * that comes back and finds another one here (or none) belongs to a composer that is gone.
     */
    private var composer: Composer? = null
        set(value) { field = value; composerGeneration++; _composerTarget.value = value?.target }

    /** Every opening and closing, for the one reader of drafts that owns no composer: [present]. */
    private var composerGeneration = 0

    private val _expandedRootIds = MutableStateFlow<Set<Long>>(emptySet())
    val expandedRootIds: StateFlow<Set<Long>> = _expandedRootIds.asStateFlow()

    private val _visibleReplyCounts = MutableStateFlow<Map<Long, Int>>(emptyMap())
    val visibleReplyCounts: StateFlow<Map<Long, Int>> = _visibleReplyCounts.asStateFlow()

    private val _collapsedRootIds = MutableStateFlow<Set<Long>>(emptySet())
    val collapsedRootIds: StateFlow<Set<Long>> = _collapsedRootIds.asStateFlow()

    private var draftHandoff: Job? = null
    private val _canReverify = MutableStateFlow(false)
    val canReverify: StateFlow<Boolean> = _canReverify.asStateFlow()
    private var pendingVerification: Pair<Composer, CommentSubmissionKey>? = null
        set(value) { field = value; _canReverify.value = value != null }
    private var draftSave: Job? = null

    /** The load that owns the screen. A newer one cancels it, and its answer is not applied. */
    private var loadJob: Job? = null

    /** The Inbox's "Chapter Comments" until it has been shown whole: Try Again repeats it, not page 1. */
    private var pendingChapterComments: Pair<Long, Int>? = null
    /** The page last asked for; null for the page the order starts on, until it is known. */
    private var lastPage: Int? = 1

    init { open() }

    /** What the route asked for: the Inbox's chapter comments, its one thread, or the first page. */
    private fun open() {
        if (initialFocusedCommentId != null && initialChapterPosition != null) {
            loadChapterComments(initialFocusedCommentId, initialChapterPosition)
        } else if (initialFocusedCommentId != null) {
            load(1, initialFocusedCommentId)
        } else if (initialTarget is AO3CommentTarget.Work && initialChapterPosition != null && chapterIndexRepository != null) {
            // iOS `loadInitial`: resolve the chapter before asking for any comments.
            loadJob?.cancel()
            loadJob = viewModelScope.launch {
                _state.value = CommentsUiState.Loading
                val workId = initialTarget?.workId ?: return@launch
                val chapter = chapterIndexRepository.chapterForPosition(workId, initialChapterPosition)
                ensureActive()
                if (chapter != null) openOnChapter(chapter) else loadStart()
            }
        } else {
            loadStart()
        }
    }

    /**
     * iOS `syncAuthenticationContext`: the reader changed (signed in, signed out, or signed in again
     * under the same name). What was typed is saved as the reader who typed it; everything read for
     * that reader goes; and the screen is read again for this one. True when there was a change.
     *
     * iOS then shows the work's first page. Android asks again for what the route named (the Inbox's
     * thread, its chapter), which a session restored a moment after the screen opened would lose.
     */
    fun syncViewer(): Boolean {
        val now = currentViewer()
        if (now == viewer) return false
        val saved = saveDraft()
        val previous = viewer
        val oldIdentity = previous.draftIdentity
        val newIdentity = now.draftIdentity
        if (oldIdentity?.startsWith(CommentDraftIdentity.UNNAMED_PREFIX) == true && newIdentity != null &&
            now.generation - previous.generation in 0..1) {
            draftHandoff = viewModelScope.launch {
                saved?.join()
                draftStore?.move(oldIdentity, newIdentity)
            }
        }
        viewer = now
        mute.reset()
        composer = null
        pendingReplyId = null
        _composerPresented.value = false
        _replyTarget.value = null
        _editTarget.value = null
        _composerParent.value = null
        _draft.value = ""
        pendingVerification = null
        _chapters.value = emptyList()
        chaptersViewer = null
        _chaptersFailureMessage.value = null
        _chaptersFailed.value = false
        _selectedChapter.value = null
        openedOnChapter = false
        _scope.value = if (initialTarget is AO3CommentTarget.Chapter) CommentScope.ByChapter else CommentScope.All
        _currentTarget.value = initialTarget
        pages.clear()
        open()
        return true
    }

    /** Try Again: the request that failed, not always the work's first page (audit A28-3). */
    fun retry() {
        val chapterComments = pendingChapterComments
        if (chapterComments != null) loadChapterComments(chapterComments.first, chapterComments.second)
        else read(lastPage, _focusedCommentId.value, false)
    }

    data class ReplyTarget(val commentId: Long, val authorName: String)

    fun load(page: Int = 1, focusedId: Long? = null, forceRefresh: Boolean = false) = read(page, focusedId, forceRefresh)

    /**
     * The page the order starts on (iOS `load`): AO3's first page for oldest first, its last for
     * newest first. AO3 has no order of its own to ask for, and its newest comments are on its last
     * page, so newest first reads page 1 once for the count of pages and then the last one. Both are
     * kept ([pages]): a work with one page of comments is one read, and going back to page 1 is none.
     */
    fun loadStart() = read(null, null, false)

    /** [page] null is the page the order starts on. */
    private fun read(page: Int?, focusedId: Long?, forceRefresh: Boolean) {
        val target = _currentTarget.value ?: return
        _focusedCommentId.value = focusedId
        lastPage = page
        pendingChapterComments = null
        // Reading a page again is not closing the composer. While the sheet is open its reply
        // or edit target stays: a reload after a post AO3 did not confirm used to clear it,
        // and the same text then went out as a new comment on the work (audit A22-1).
        if (!_composerPresented.value) {
            _replyTarget.value = null
            _editTarget.value = null
            _composerParent.value = null
        }
        // One load at a time. The Inbox's thread and the work's first page used to race, and
        // whichever answered last was shown (audit A22-3).
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            // A pull to refresh keeps the page on screen until the new one is here.
            if (!forceRefresh) _state.value = CommentsUiState.Loading
            val result = when {
                // One comment's thread is a page of its own, and is not kept as the work's.
                focusedId != null -> repository.loadThread(target, page ?: 1, focusedId)
                page != null -> page(target, page, forceRefresh)
                _order.value == CommentOrder.OldestFirst -> page(target, 1, forceRefresh)
                else -> {
                    val first = page(target, 1, forceRefresh)
                    ensureActive()
                    val last = (first as? AO3Result.Success)?.value?.totalPages ?: 1
                    if (last > 1) page(target, last, forceRefresh) else first
                }
            }
            ensureActive()
            // Try Again and pull to refresh are for the page that was asked for, which for the
            // order's start is only known now.
            if (page == null && result is AO3Result.Success) lastPage = result.value.currentPage
            present(target, result)
        }
    }

    /**
     * Pull to refresh (iOS `.refreshable`): the page on screen, read again. Android had none, so
     * new comments showed only after leaving the screen and coming back.
     */
    suspend fun refresh() {
        read(lastPage, _focusedCommentId.value, true)
        loadJob?.join()
    }

    private var openedOnChapter = false

    /**
     * The chapter this screen was opened for by the reader's comments button. Once: the screen coming
     * back into view must not undo a scope the reader chose since. The scope and its label follow, as
     * iOS's `scope = .byChapter`: the chapter's comments used to be shown under "All comments".
     */
    fun openOnChapter(chapter: AO3ChapterRef) {
        val workId = _currentTarget.value?.workId ?: return
        if (openedOnChapter) return
        openedOnChapter = true
        _selectedChapter.value = chapter
        _scope.value = CommentScope.ByChapter
        setTarget(AO3CommentTarget.Chapter(workId, chapter.chapterId))
    }

    /**
     * The Inbox's "Chapter Comments" (iOS `CommentsModel.loadFocusedThread` with a chapter focus): the
     * comment's thread, then its chapter's first page with that thread put first when AO3 has it on a
     * later page. **One operation owned by [loadJob]**, so a scope or page the reader chooses meanwhile
     * cancels all of it; the first version joined the thread read as a separate job, which could then
     * overwrite that choice, and took a failed thread read for "nothing to add" (audits A26-4, A28-2,
     * A28-3). The chapter is the one the thread's own page names, as iOS reads it first; iOS then
     * falls back to the chapter index by position, which Android does not (the index is read without
     * the session and a signed-in-only work refuses it: A28-4). Without a named chapter the thread is
     * shown by itself, as the Inbox row's own tap shows it.
     */
    private fun loadChapterComments(commentId: Long, position: Int) {
        val workId = _currentTarget.value?.workId ?: return
        pendingChapterComments = commentId to position
        loadJob?.cancel()
        loadJob = viewModelScope.launch {
            _state.value = CommentsUiState.Loading
            _focusedCommentId.value = commentId
            val work = AO3CommentTarget.Work(workId)
            val thread = repository.loadThread(work, 1, commentId)
            ensureActive()
            val root = (thread as? AO3Result.Success)?.value?.comments
                ?.firstOrNull { findCommentRecursive(listOf(it), commentId) != null }
            // iOS `chapterRef(in:)`: the first comment of the thread, root first, that names a chapter
            // gives the chapter and its number. The Inbox's own number was shown instead, and a reply's
            // chapter was taken before its root's (audits A30-6, A30-7).
            val named = root?.let(::firstNamingChapter)
            val chapterId = named?.chapterId
            if (root == null || chapterId == null) {
                // A failure is shown as one and Try Again asks again; a thread that names no chapter is the screen.
                if (thread is AO3Result.Success) pendingChapterComments = null
                _currentTarget.value = work
                present(work, thread)
                return@launch
            }
            val chapter = AO3CommentTarget.Chapter(workId, chapterId)
            val page = repository.loadThread(chapter, 1, null)
            ensureActive()
            if (page is AO3Result.Success) {
                // Only now is it the chapter's page: paging and refresh read the chapter, not the one thread.
                pendingChapterComments = null
                openedOnChapter = true
                _currentTarget.value = chapter
                _focusedCommentId.value = null
                _scope.value = CommentScope.ByChapter
                if (_selectedChapter.value?.chapterId != chapterId) {
                    _selectedChapter.value = _chapters.value.firstOrNull { it.chapterId == chapterId }
                        ?: AO3ChapterRef(chapterId,
                            named.chapterLabel?.let { Regex("\\d+").find(it)?.value?.toIntOrNull() } ?: position, "")
                }
            }
            val onPage = (page as? AO3Result.Success)?.value?.comments
            val pageIds = mutableSetOf<String>().also { collectIds(onPage.orEmpty(), it) }
            val threadIds = mutableSetOf<String>().also { collectIds(listOf(root), it) }
            present(chapter, page, first = when {
                onPage == null || findCommentRecursive(onPage, commentId) != null -> null
                // The page draws some of this thread (its root, or any comment inside it) without the
                // comment that was asked for: that comment goes first by itself, and the page keeps all
                // it has. Putting the whole thread first drew a comment twice whenever the page held a
                // part of it below the top level, and pruning the repeated part could take the comment
                // asked for with it; replacing the page's root dropped replies only the page held
                // (audits A30-10, A32-4).
                threadIds.any { it in pageIds } -> findCommentRecursive(listOf(root), commentId)
                else -> root
            })
        }
    }

    private fun firstNamingChapter(comment: AO3Comment): AO3Comment? =
        if (comment.chapterId != null) comment else comment.replies.firstNotNullOfOrNull(::firstNamingChapter)

    private fun collectIds(comments: List<AO3Comment>, into: MutableSet<String>) {
        for (comment in comments) { comment.id?.let(into::add); collectIds(comment.replies, into) }
    }
    private fun AO3Comment.without(ids: Set<String>): AO3Comment =
        copy(replies = replies.filter { it.id !in ids }.map { it.without(ids) })

    private suspend fun present(target: AO3CommentTarget, result: AO3Result<AO3CommentThread>, first: AO3Comment? = null) {
        when (result) {
            is AO3Result.Success -> {
                val sorted = result.value.withSort(_order.value)
                // The thread put first must not repeat a comment the page already shows: the list keys
                // its rows by comment id, and a second row with the same key crashes it (seen in the
                // demo, whose one comments page serves as both).
                val onPage = mutableSetOf<String>().also { collectIds(sorted.comments, it) }
                // Nothing goes first that the page draws itself, whoever chose it.
                val thread = if (first == null || first.id in onPage) sorted
                    else sorted.copy(comments = listOf(first.without(onPage)) + sorted.comments)
                _state.value = CommentsUiState.Loaded(thread)
                openPendingReply()
                // Restore a top-level draft on initial load.
                val untouched = composerGeneration
                val reader = currentViewer()
                draftHandoff?.join()
                val draftContent = draftStore?.getDraft(
                    workId = target.workId,
                    chapterId = (target as? AO3CommentTarget.Chapter)?.chapterId,
                    parentId = null,
                    username = reader.draftIdentity
                )
                // Only into a field nobody has opened. Reading the store suspends: a load that finished
                // just after Reply was tapped put the work's own draft into the reply, where it was
                // saved, and sent, as that reply (audit A28-1). Each composer reads its own draft when
                // it opens.
                if (draftContent != null && _draft.value.isEmpty() && composerGeneration == untouched &&
                    currentViewer() == reader && _editTarget.value == null &&
                    _replyTarget.value == null && !_composerPresented.value && _currentTarget.value == target) {
                    _draft.value = draftContent
                }
                _isDraftRestored.value = true
            }
            is AO3Result.Failure -> {
                _state.value = if (result.error == AO3Error.AuthenticationRequired) {
                    CommentsUiState.AuthRequired(commentsReadErrorMessage(result.error))
                } else {
                    CommentsUiState.Error(commentsReadErrorMessage(result.error))
                }
            }
        }
    }

    /**
     * Who [_chapters] was read for. AO3 serves a signed-in reader chapters a guest is not shown, and one
     * session of a name what it may not serve the next: the session, not only the name (audit A32-5).
     */
    private var chaptersViewer: Viewer? = null

    fun loadChaptersIfNeeded(chapterIndexRepository: AO3ChapterIndexRepository?) {
        syncViewer()
        val target = _currentTarget.value ?: return
        val viewer = currentViewer()
        // A list read before the session was restored is the guest's: it is read again for the reader
        // who is now signed in, where it used to be kept because it was not empty (audit A30-11).
        if (chapterIndexRepository == null || (_chapters.value.isNotEmpty() && chaptersViewer == viewer)) return
        viewModelScope.launch {
            // Asked again: the last failure is no longer what is known.
            _chaptersFailureMessage.value = null
            _chaptersFailed.value = false
            _chaptersLoading.value = true
            val res = try { chapterIndexRepository.chapters(target.workId) } finally { _chaptersLoading.value = false }
            if (currentViewer() != viewer) return@launch
            when (res) {
                is AO3Result.Success -> {
                    _chapters.value = res.value
                    chaptersViewer = viewer
                    _chaptersFailureMessage.value = null
                    _chaptersFailed.value = false
                    // The chapter Chapter Comments named from a byline gets its title and true number.
                    _selectedChapter.value?.let { chosen ->
                        res.value.firstOrNull { it.chapterId == chosen.chapterId }?.let { _selectedChapter.value = it }
                    }
                    if (_selectedChapter.value == null && res.value.isNotEmpty()) {
                        val initialChapterId = (initialTarget as? AO3CommentTarget.Chapter)?.chapterId
                        val matched = if (initialChapterId != null) {
                            res.value.firstOrNull { it.chapterId == initialChapterId }
                        } else {
                            res.value.first()
                        }
                        _selectedChapter.value = matched
                    }
                }
                is AO3Result.Failure -> {
                    _chaptersFailed.value = true
                    _chaptersFailureMessage.value = res.error.displayMessage()
                }
            }
        }
    }

    fun setScope(next: CommentScope) {
        // While Chapter Comments is still loading the scope shown is not yet theirs: choosing "All
        // comments" then did nothing, and the chapter replaced the choice a moment later (audit A30-5).
        if (_scope.value == next && pendingChapterComments == null) return
        // A choice the reader made: the chapter the reader's button asked for must not replace it when
        // its index answers late.
        openedOnChapter = true
        _scope.value = next
        val target = _currentTarget.value ?: return
        if (next == CommentScope.All) {
            setTarget(AO3CommentTarget.Work(target.workId))
        } else {
            val chapter = _selectedChapter.value
            if (chapter != null) {
                setTarget(AO3CommentTarget.Chapter(target.workId, chapter.chapterId))
            }
        }
    }

    fun selectChapter(chapter: AO3ChapterRef) {
        openedOnChapter = true
        _selectedChapter.value = chapter
        _scope.value = CommentScope.ByChapter
        val target = _currentTarget.value ?: return
        setTarget(AO3CommentTarget.Chapter(target.workId, chapter.chapterId))
    }

    fun toggleCollapsed(rootId: Long) {
        _collapsedRootIds.update { set ->
            if (set.contains(rootId)) {
                set - rootId
            } else {
                set + rootId
            }
        }
        // Collapsing drops "show more" progress for that root, matching iOS:
        _visibleReplyCounts.update { map -> map - rootId }
    }

    fun expandReplies(rootId: Long) {
        _expandedRootIds.update { it + rootId }
        val current = _visibleReplyCounts.value[rootId] ?: CommentThreadGeometry.repliesChunkSize
        _visibleReplyCounts.update { it + (rootId to current + CommentThreadGeometry.repliesChunkSize) }
    }

    fun findComment(id: Long): AO3Comment? {
        val current = _state.value as? CommentsUiState.Loaded ?: return null
        return findCommentRecursive(current.thread.comments, id)
    }

    /** iOS `pendingInitialReplyCommentID`: the Inbox's Reply, waiting for its comment's thread. */
    private var pendingReplyId: Long? = null

    /**
     * The Inbox's Reply opens the comment's thread and then its reply composer. The composer opens
     * once that comment is on the page, and only for the reader who asked: a change of reader
     * forgets it ([syncViewer]), as iOS does.
     */
    fun replyWhenLoaded(commentId: Long) {
        pendingReplyId = commentId
        openPendingReply()
    }

    private fun openPendingReply() {
        val id = pendingReplyId ?: return
        val loaded = (_state.value as? CommentsUiState.Loaded)?.thread?.comments ?: return
        // A page that loaded without the comment has nothing to answer: no composer, not a wrong one.
        pendingReplyId = null
        findCommentRecursive(loaded, id)?.let(::startReply)
    }

    private fun findCommentRecursive(comments: List<AO3Comment>, id: Long): AO3Comment? {
        for (c in comments) {
            if (c.numericId == id) return c
            val found = findCommentRecursive(c.replies, id)
            if (found != null) return found
        }
        return null
    }

    fun openComposer(replyingTo: AO3Comment? = null, editing: AO3Comment? = null) {
        when {
            editing != null -> startEdit(editing)
            replyingTo != null -> startReply(replyingTo)
            else -> {
                syncViewer()
                _replyTarget.value = null
                _editTarget.value = null
                _composerParent.value = null
                val target = _currentTarget.value ?: return
                val mine = Composer(target, currentViewer())
                composer = mine
                // The stored draft, or nothing, before the sheet can be typed in: the field
                // used to keep whatever an edit had left in it, and a draft that arrived
                // late replaced what had been typed meanwhile (audit A18-1).
                viewModelScope.launch {
                    draftHandoff?.join()
                    val stored = draftStore?.getDraft(
                        workId = target.workId,
                        chapterId = (target as? AO3CommentTarget.Chapter)?.chapterId,
                        parentId = null,
                        username = mine.viewer.draftIdentity
                    ).orEmpty()
                    // Reply or Edit was tapped, the sheet closed, the reader moved to another chapter
                    // or is no longer the same reader, while the store was read: this opening is over,
                    // and its draft must not land in what replaced it.
                    if (composer !== mine || currentViewer() != mine.viewer) return@launch
                    mine.draftRead = true
                    _draft.value = stored
                    _composerPresented.value = true
                    checkUnresolved(mine)
                }
            }
        }
    }

    fun closeComposer() {
        saveDraft()
        composer = null
        _composerPresented.value = false
        _replyTarget.value = null
        _editTarget.value = null
        _composerParent.value = null
        if (!_submitting.value) pendingVerification = null
    }

    fun saveDraft(): Job? {
        // iOS `saveDraft`: an edit never uses the draft store. It has no slot of its own, so
        // its text went into the new-comment slot and replaced the comment waiting there.
        // The slot and the reader are the composer's own, not whatever the screen shows now.
        val open = composer ?: return null
        if (open.edit != null) return null
        if (!open.draftRead) return null
        val content = _draft.value
        val handoff = draftHandoff
        val previousSave = draftSave
        return viewModelScope.launch {
            previousSave?.join()
            handoff?.join()
            draftStore?.saveDraft(
                content = content,
                workId = open.target.workId,
                chapterId = (open.target as? AO3CommentTarget.Chapter)?.chapterId,
                parentId = open.replyTo,
                username = open.viewer.draftIdentity
            )
        }.also { draftSave = it }
    }

    fun updateDraft(content: String) {
        _draft.value = content
        saveDraft()
    }

    fun startReply(comment: AO3Comment) {
        val id = comment.numericId ?: return
        // The comment was on the last reader's page: nothing opens on the page read for this one.
        if (syncViewer()) return
        val target = _currentTarget.value ?: return
        val mine = Composer(target, currentViewer(), replyTo = id)
        composer = mine
        _replyTarget.value = ReplyTarget(commentId = id, authorName = comment.author.name)
        _composerParent.value = comment
        _editTarget.value = null
        _draft.value = ""
        setMessage(null)
        _composerPresented.value = true
        viewModelScope.launch {
            draftHandoff?.join()
            val draftContent = draftStore?.getDraft(
                workId = target.workId,
                chapterId = (target as? AO3CommentTarget.Chapter)?.chapterId,
                parentId = id,
                username = mine.viewer.draftIdentity
            )
            if (composer !== mine || currentViewer() != mine.viewer) return@launch
            mine.draftRead = true
            // What the reader typed while the store was read stands, and is now saved.
            if (_draft.value.isNotEmpty()) saveDraft() else if (draftContent != null) _draft.value = draftContent
            checkUnresolved(mine)
        }
    }

    fun cancelReply() {
        composer = null
        _replyTarget.value = null
        _composerParent.value = null
        _composerPresented.value = false
    }

    fun startEdit(comment: AO3Comment) {
        if (syncViewer()) return
        val target = _currentTarget.value ?: return
        composer = Composer(target, currentViewer(), edit = comment)
        if (!_submitting.value) pendingVerification = null
        _editTarget.value = comment
        _replyTarget.value = null
        _composerParent.value = null
        _draft.value = comment.body
        setMessage(null)
        _composerPresented.value = true
    }

    fun cancelEdit() {
        composer = null
        _editTarget.value = null
        _draft.value = ""
        _composerPresented.value = false
    }

    /**
     * The page on screen, to read again after a write that belongs to it. A reply, an edit or
     * a delete used to reload page 1, wherever the comment was (audit A20-5, the same on iOS).
     */
    private fun reloadPageOnScreen() {
        val page = (_state.value as? CommentsUiState.Loaded)?.thread?.currentPage ?: 1
        pages.clear()
        load(page, _focusedCommentId.value)
    }

    /**
     * After a new comment on the work: the page the order starts on, read again. AO3 puts a new
     * comment on its last page. This reloaded page 1, where a work with more pages does not show it.
     */
    private fun reloadStart() {
        pages.clear()
        loadStart()
    }

    fun deleteComment(comment: AO3Comment) {
        if (comment.deletePath == null) return
        val id = comment.id?.toLongOrNull() ?: return
        if (syncViewer()) return
        val asked = currentViewer()
        if (!_submitting.compareAndSet(false, true)) return
        viewModelScope.launch {
            try {
                val result = repository.deleteComment(id)
                // The reader changed while AO3 answered: the screen stays the new reader's.
                if (currentViewer() == asked) when (result) {
                    is AO3Result.Success -> {
                        setMessage("Comment deleted.")
                        reloadPageOnScreen()
                    }
                    is AO3Result.Failure -> setMessage(result.error.displayMessage(), isError = true)
                }
            } finally { _submitting.value = false }
        }
    }

    private fun submissionKey(sent: Composer, content: String) = CommentSubmissionKey.of(
        sent.target, sent.replyTo, content, sent.viewer.username.orEmpty()
    )

    private fun checkUnresolved(sent: Composer) {
        if (_submitting.value) return
        pendingVerification = null
        if (sent.edit != null || _draft.value.isBlank()) return
        val key = submissionKey(sent, _draft.value)
        if (submissions.entry(key)?.phase == CommentSubmissionStore.Phase.Ambiguous) verify(sent, key)
    }

    /** Check Again always uses the original pending body, even if the composer was edited. */
    fun reverify() { pendingVerification?.let { (sent, key) -> verify(sent, key) } }

    private fun verify(sent: Composer, key: CommentSubmissionKey) {
        if (!_submitting.compareAndSet(false, true)) return
        val entry = submissions.entry(key)
        if (entry == null || entry.phase != CommentSubmissionStore.Phase.Ambiguous) {
            _submitting.value = false
            return
        }
        pendingVerification = sent to key
        _verifying.value = true
        viewModelScope.launch {
            try {
                val result = repository.verifySubmission(key, entry, sent.viewer.generation)
                if (currentViewer() != sent.viewer) return@launch
                if (result is AO3Result.Failure) {
                    setMessage(commentsReadErrorMessage(result.error), isError = true)
                    return@launch
                }
                val verdict = (result as AO3Result.Success).value
                submissions.resolve(key, verdict)
                when (verdict) {
                    CommentVerification.Found -> posted(sent, key)
                    CommentVerification.Absent -> {
                        pendingVerification = null
                        setMessage("AO3's comments show no matching post. You can try posting again.", isError = true)
                    }
                    CommentVerification.Unknown -> setMessage(
                        "Couldn't confirm whether the comment posted. Check again before posting this comment again.", isError = true)
                }
            } finally { _verifying.value = false; _submitting.value = false }
        }
    }

    private suspend fun posted(sent: Composer, key: CommentSubmissionKey?) {
        draftSave?.join()
        // A success from a session that has ended touches nothing, its drafts included, as iOS
        // (`staleSuccessfulSubmitCannotClearOrCloseTheNewAccountsComposer`; A59).
        if (currentViewer() != sent.viewer) return
        if (sent.edit == null) draftStore?.clearVariants(sent.target.workId, sent.replyTo, sent.viewer.draftIdentity)
        // Clearing waits on storage: a session that ended meanwhile gets no "Posted." and no
        // reload of the next reader's page (Codex's A59 review).
        if (currentViewer() != sent.viewer) return
        if (pendingVerification?.second == key) pendingVerification = null
        if (composer === sent) {
            composer = null
            _draft.value = ""
            _replyTarget.value = null
            _editTarget.value = null
            _composerParent.value = null
            _composerPresented.value = false
        }
        setMessage(if (sent.edit == null) "Posted." else "Comment updated.")
        if (sent.replyTo != null || sent.edit != null) reloadPageOnScreen() else reloadStart()
    }

    fun submitComment() {
        if (syncViewer()) return
        val sent = composer ?: return
        val content = _draft.value
        if (content.isBlank() || _submitting.value) return
        val key = if (sent.edit == null) submissionKey(sent, content) else null
        if (key != null && submissions.entry(key) != null) {
            when (submissions.entry(key)?.phase) {
                CommentSubmissionStore.Phase.Ambiguous -> verify(sent, key)
                CommentSubmissionStore.Phase.Succeeded -> setMessage("You just posted this. Reload to see if it appeared.")
                else -> Unit
            }
            return
        }
        // Admission happens before launch: two taps in the same frame cannot both send.
        if (!_submitting.compareAndSet(false, true)) return
        if (key != null && !submissions.begin(key)) { _submitting.value = false; return }
        viewModelScope.launch {
            var needsVerification = false
            try {
                if (currentViewer() != sent.viewer) {
                    key?.let { submissions.resolve(it, CommentVerification.Absent) }
                    return@launch
                }
                setMessage(null)
                val result = if (sent.edit?.editPath != null) {
                    repository.editComment(sent.edit.editPath, content)
                } else {
                    repository.submitComment(sent.target, content, sent.replyTo) { hidden ->
                        key?.let { submissions.prepared(it, hidden) }
                    }
                }
                when (result) {
                    is AO3Result.Success -> {
                        key?.let(submissions::succeed)
                        posted(sent, key)
                    }
                    is AO3Result.Failure -> {
                        val unconfirmed = (result.error as? AO3Error.Validation)?.message ==
                            io.github.cidy02.kudos.network.ao3.account.AO3CollectionFields.UNCONFIRMED
                        if (key != null && (unconfirmed || (result.error is AO3Error.Network && !result.error.isOffline()))) {
                            submissions.ambiguous(key)
                            if (currentViewer() == sent.viewer) {
                                pendingVerification = sent to key
                                needsVerification = true
                            }
                        } else {
                            key?.let { submissions.resolve(it, CommentVerification.Absent) }
                            if (currentViewer() == sent.viewer) setMessage(result.error.displayMessage(), isError = true)
                        }
                    }
                }
            } finally {
                // Cancellation after sending has no authoritative answer: reopening checks it.
                if (key != null && submissions.entry(key)?.phase == CommentSubmissionStore.Phase.Sending)
                    submissions.ambiguous(key)
                _submitting.value = false
            }
            if (needsVerification) verify(sent, key!!)
        }
    }

    /**
     * iOS `newestFirst`: the other order starts on another page, so it is read (or taken from
     * [pages]). This only turned over the page on screen, and "Newest First" was the newest of
     * AO3's oldest page. One comment's own thread has one page, and is only turned over.
     */
    fun setOrder(next: CommentOrder) {
        if (_order.value == next) return
        _order.value = next
        val current = _state.value
        if (_focusedCommentId.value != null || pendingChapterComments != null) {
            if (current is CommentsUiState.Loaded) _state.value = current.copy(thread = current.thread.withSort(next))
        } else loadStart()
    }

    private fun AO3CommentThread.withSort(order: CommentOrder): AO3CommentThread {
        val sortedComments = when (order) {
            CommentOrder.OldestFirst -> comments.sortedBy { it.numericId ?: 0L }
            CommentOrder.NewestFirst -> comments.sortedByDescending { it.numericId ?: 0L }
        }
        return copy(comments = sortedComments)
    }

    fun clearMessage() {
        setMessage(null)
    }

    fun setTarget(target: AO3CommentTarget) {
        if (_currentTarget.value == target && pendingChapterComments == null) return
        // A composer still reading its draft was asked for on the page the reader has now left, and
        // does not open. One already open keeps what it was opened for (iOS `composerContext`).
        if (!_composerPresented.value) composer = null
        _currentTarget.value = target
        loadStart()
    }

    companion object {
        /** iOS `CommentsPageCache.freshPage`: five minutes. */
        private const val PAGE_KEPT_MS = 5 * 60 * 1000L

        fun factory(
            repository: AO3CommentRepository,
            initialTarget: AO3CommentTarget?,
            draftStore: CommentDraftStore? = null,
            initialFocusedCommentId: Long? = null,
            initialChapterPosition: Int? = null,
            sessionGeneration: () -> Int = { 0 },
            chapterIndexRepository: AO3ChapterIndexRepository? = null,
            writeRepository: io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository? = null,
            currentUsername: () -> String? = { null }
        ): ViewModelProvider.Factory = viewModelFactory {
            initializer {
                CommentsViewModel(repository, initialTarget, draftStore, initialFocusedCommentId,
                    initialChapterPosition, sessionGeneration, chapterIndexRepository = chapterIndexRepository,
                    currentUsername = currentUsername, writeRepository = writeRepository)
            }
        }
    }
}
