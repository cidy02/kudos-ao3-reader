package io.github.cidy02.kudos.reader

import kotlinx.coroutines.withContext
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.CoroutineStart
import android.content.Context
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.distinctUntilChanged
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import io.github.cidy02.kudos.core.model.ReaderMode
import io.github.cidy02.kudos.data.local.entity.ReadingSessionMode
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import io.github.cidy02.kudos.network.ao3.writes.existingBookmark
import io.github.cidy02.kudos.reader.settings.ReaderColorTheme
import io.github.cidy02.kudos.reader.settings.ReaderPreferences
import io.github.cidy02.kudos.reader.settings.ReaderSettingsMapper
import io.github.cidy02.kudos.reader.settings.ReaderSpeechPreferences
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** iOS reader AO3 alert words; the existing repository still owns dispatch and rejection. */
internal fun readerKudosErrorMessage(error: AO3Error): String = when (error) {
    AO3Error.AuthenticationRequired -> "Log in to AO3 first."
    AO3Error.Forbidden -> "AO3 refused the request (HTTP 403). Wait a while before trying again."
    AO3Error.NotFound -> "That work or page couldn't be found (it may be restricted)."
    is AO3Error.RateLimited -> "AO3 is rate-limiting requests. Wait a moment and try again."
    is AO3Error.Server -> "AO3 had a server problem (HTTP ${error.statusCode}). Try again shortly."
    is AO3Error.Http -> "AO3 returned an unexpected response (HTTP ${error.statusCode})."
    else -> error.displayMessage()
}

/**
 * Drives the reader screen: resolves the work, exposes [ReaderUiState], and
 * debounces/persists progress reported by the Readium navigator host.
 */
class ReaderViewModel(
    private val repository: ReaderRepository,
    private val readingLogService: ReadingLogService,
    private val settingsRepository: SettingsRepository,
    private val annotationRepository: AnnotationRepository,
    private val workId: String,
    private val writeRepository: AO3WriteRepository? = null,
    internal val readerWorkImporter: io.github.cidy02.kudos.works.WorkImporter? = null,
    /** The end card's "Up next in <queue>" (iOS `ReaderEndOfWorkFacts.findUpNext`). */
    private val readingQueueRepository: io.github.cidy02.kudos.library.ReadingQueueRepository? = null,
    /** Session reveals, for Hide Mature on "Up next" (iOS `privacyGate.isConcealed`). */
    private val privacyReveal: () -> io.github.cidy02.kudos.app.PrivacyRevealState =
        { io.github.cidy02.kudos.app.PrivacyRevealState() },
    /** The stored "Posting As" choice, for a bookmark saved from the end card. */
    private val postingPseudStore: io.github.cidy02.kudos.auth.AO3PostingPseudStore? = null
) : ViewModel() {

    private val _state = MutableStateFlow<ReaderUiState>(ReaderUiState.Loading)
    val state: StateFlow<ReaderUiState> = _state.asStateFlow()

    private val _writeMessage = MutableStateFlow<String?>(null)
    val writeMessage: StateFlow<String?> = _writeMessage.asStateFlow()

    private val _kudosWorking = MutableStateFlow(false)
    val kudosWorking: StateFlow<Boolean> = _kudosWorking.asStateFlow()

    private val _endCard = MutableStateFlow(ReaderEndCardState())
    /** The end-of-work card's reading log, Up next, and AO3 Subscribe/Bookmark states (READ-9). */
    val endCard: StateFlow<ReaderEndCardState> = _endCard.asStateFlow()

    // Room reads suspend: serialize editor writes so rapid Colour → Done cannot overwrite either field.
    private val annotationEditMutex = Mutex()

    private var autoFinishedThisSession = false
    /** Rising edge of the publication's end, for the end card's one read on arrival. */
    private var atPublicationEnd = false
    private var spineCountForEof = 0
    private var isScrubbing = false
    private var sessionLifecycleJob: Job? = null
    private var settingsJob: Job? = null
    private var trackedLaunchToken: Long? = null

    /**
     * The story chapter an AO3 chapter link asked for (iOS `initialSpineIndex`). Read before
     * the screen consumes the launch request, and used by the first successful open only: a
     * reload after a rebuild opens at the reader's own place (iOS drops it after a relock).
     */
    private var linkedStoryChapter: Int? =
        io.github.cidy02.kudos.app.ReaderLaunchRequest.peek(workId)?.storyChapter
    private var openingGate = ReaderOpeningPositionGate(protectsOpeningPosition = false)

    internal val readerSettingsRepository: SettingsRepository get() = settingsRepository

    /** iOS KeepScreenAwakeModifier: the screen stays lit while a book is open, if asked. */
    val keepScreenAwake: kotlinx.coroutines.flow.StateFlow<Boolean> = settingsRepository.settings
        .map { it.reader.keepScreenAwake }
        .stateIn(viewModelScope, kotlinx.coroutines.flow.SharingStarted.WhileSubscribed(5_000), false)

    private val saver = ReaderProgressSaver(viewModelScope) { progress ->
        repository.persistLocation(workId, progress)
    }

    /** Counts [load]s, so every load opens the book again (see [ReaderUiState.Reading.openGeneration]). */
    private var loadCount = 0

    init {
        trackPendingLaunch()
        repository.attachProgressWriter(
            scheduler = object : TrailingWriteScheduler {
                private var trailing: Job? = null
                override fun schedule(delayMillis: Long, block: () -> Unit) {
                    trailing?.cancel()
                    trailing = viewModelScope.launch {
                        if (delayMillis > 0) delay(delayMillis)
                        block()
                    }
                }
                override fun cancel() {
                    trailing?.cancel()
                    trailing = null
                }
            },
            write = { progress -> saver.schedule(progress, 0) }
        )
        load()
        viewModelScope.launch {
            settingsRepository.speechPreferences.collect { speech ->
                updatePreferences { speech.applyTo(it) }
            }
        }
    }

    fun load() {
        settingsJob?.cancel()
        _state.value = ReaderUiState.Loading
        val generation = ++loadCount
        viewModelScope.launch {
            _state.value = when (val result = repository.open(workId)) {
                is ReaderOpenResult.Failure -> ReaderUiState.Error(result.error, result.work)
                is ReaderOpenResult.Success -> {
                    val opening = linkedStoryChapter
                    linkedStoryChapter = null
                    openingGate = ReaderOpeningPositionGate(protectsOpeningPosition = opening != null)
                    ReaderUiState.Reading(
                        work = result.work,
                        epubPath = result.epubPath,
                        restoreTarget = result.restoreTarget,
                        preferences = settingsRepository.speechPreferences.first().applyTo(result.preferences),
                        endOfWork = EndOfWorkActions.forWork(result.work),
                        finished = result.work.isFinished,
                        openingStoryChapter = opening,
                        openGeneration = generation
                    )
                }
            }
            if (_state.value is ReaderUiState.Reading) {
                observeAnnotations()
                settingsJob?.cancel()
                settingsJob = viewModelScope.launch {
                    settingsRepository.settings.distinctUntilChanged().collect { settings ->
                        val mapped = repository.preferencesFor(settings)
                        updatePreferences { current -> mapped.copy(
                            speechRate = current.speechRate, speechPitch = current.speechPitch,
                            speechVoiceIdentifier = current.speechVoiceIdentifier,
                            speechEngine = current.speechEngine
                        ) }
                    }
                }
            }
        }
    }

    private fun observeAnnotations() {
        viewModelScope.launch {
            annotationRepository.observeForWork(workId).collect { annotations ->
                updateReading { state ->
                    state.copy(
                        bookmarks = annotations.filter {
                            it.kindRaw.equals("bookmark", ignoreCase = true)
                        },
                        highlights = annotations.filter {
                            it.kindRaw.equals("highlight", ignoreCase = true) ||
                                it.kindRaw.equals("note", ignoreCase = true)
                        }
                    )
                }
            }
        }
    }

    private var readingLogSections: List<ReaderSection> = emptyList()

    fun setSpineCount(count: Int) {
        spineCountForEof = count
    }

    /**
     * Called by the navigator host on each location. The same locator as the
     * seed stays quiet. A different one is written now, or when the two-second
     * window ends. An empty locator is not a place.
     */
    fun onProgress(progress: ReaderProgress) {
        val previousLocator = (_state.value as? ReaderUiState.Reading)?.liveProgress?.locatorJson
        updateReading { it.copy(
            liveProgress = progress,
            viewport = it.viewport?.takeIf { viewport -> viewport.spineIndex == progress.spineIndex }
        ) }
        if (isScrubbing) return
        // A linked chapter's landing is not a reading position until the reader moves (iOS
        // `onLocatorChange` guarded by `initialPositionPersistence.allowsPersistence`).
        openingGate.observeSettledLocator(progress.locatorJson)
        if (!openingGate.allowsPersistence) return
        repository.noteLocation(workId, progress)
        // D7: the chapter this place is in, for the reading log's time per chapter (iOS
        // `noteActivity(for:chapter:)` on each locator change).
        val chapter = readingLogChapter(progress.spineIndex)
        if (previousLocator != null &&
            !progress.locatorJson.isNullOrBlank() &&
            progress.locatorJson != previousLocator
        ) {
            noteReadingActivity(chapter)
        } else if (chapter != null) {
            // The first settled place marks no activity on Android; it only tells the log where
            // the reader is.
            enqueueSessionLifecycle { readingLogService.locateChapter(workId, chapter) }
        }
    }

    /**
     * The book's sections, aligned with its spine, so the reading log knows which AO3 story
     * chapter a place is in (iOS `readingLogChapter(for:)` over `book.sections`). Empty until the
     * publication opens; with none, places carry no chapter and the sitting records no timing.
     */
    fun setReadingLogSections(sections: List<ReaderSection>) {
        readingLogSections = sections
    }

    private fun readingLogChapter(spineIndex: Int): ReadingLogService.ChapterPosition? =
        readingLogSections.getOrNull(spineIndex)?.let {
            ReadingLogService.ChapterPosition(spineIndex = it.spineIndex, storyChapter = it.storyChapterIndex)
        }

    fun setScrubbing(scrubbing: Boolean) {
        isScrubbing = scrubbing
        if (!scrubbing) (_state.value as? ReaderUiState.Reading)?.liveProgress?.let(::onProgress)
    }

    fun onViewport(viewport: ReaderViewport?) {
        updateReading { it.copy(viewport = viewport) }
        val atEnd = EndOfWorkActions.isAtEndOfPublication(viewport, spineCountForEof)
        if (atEnd && !atPublicationEnd) onReachedPublicationEnd()
        atPublicationEnd = atEnd
        if (autoFinishedThisSession) return
        val reading = _state.value as? ReaderUiState.Reading ?: return
        if (reading.finished || !reading.endOfWork.canMarkFinished) return
        if (!EndOfWorkActions.isAtEndOfPublication(viewport, spineCountForEof)) return
        autoFinishedThisSession = true
        enqueueSessionLifecycle {
            flushDeferredProgress()
            // iOS `handlePublicationEnd(persistingLocator: allowsPersistence ? … : nil)`.
            if (openingGate.allowsPersistence) {
                (_state.value as? ReaderUiState.Reading)?.liveProgress?.let { repository.persistLocation(workId, it) }
            }
            repository.finishAtPublicationEnd(workId)
            updateReading { it.copy(
                finished = true,
                endOfWork = it.endOfWork.copy(canMarkFinished = false)
            ) }
        }
    }

    /**
     * iOS `.onChange(of: book.isAtPublicationEnd)`: the end card's reading log is read once on
     * arrival, and Up next is looked up then too. Queued behind the session steps, so the log
     * sees the open sitting this reader started. Reads only; never touches the saved position.
     */
    private fun onReachedPublicationEnd() {
        enqueueSessionLifecycle {
            val log = runCatching { readingLogService.endOfWorkLog(workId) }.getOrNull()
            val upNext = runCatching { findUpNext() }.getOrNull()
            _endCard.value = _endCard.value.copy(
                log = log ?: _endCard.value.log,
                upNext = upNext
            )
        }
    }

    private suspend fun findUpNext(): ReaderEndOfWorkFacts.UpNext? {
        val queues = readingQueueRepository ?: return null
        val privacy = settingsRepository.settings.first().privacy
        val reveal = privacyReveal()
        val withWorks = queues.listQueues()
            .filter { it.kindRaw != io.github.cidy02.kudos.core.model.ReadingQueueKind.SMART }
            .map { queue -> queue to queues.listWorks(queue.id).mapNotNull { it.work } }
        return ReaderEndOfWorkFacts.findUpNext(workId, withWorks) { candidate ->
            io.github.cidy02.kudos.library.LibraryPrivacy.visibility(candidate, privacy, reveal) ==
                io.github.cidy02.kudos.library.LibraryPrivacyVisibility.Visible
        }
    }

    /** iOS `knownSubscribed(workID:generation:)`: AO3's answer for this session, or null. */
    fun knownSubscribed(card: ReaderEndCardState = _endCard.value): Boolean? {
        val writes = writeRepository ?: return null
        return card.subscribed?.takeIf { card.statesGeneration == writes.sessionGeneration() }
    }

    /** iOS `isBookmarked(workID:auth:)`: saved here in this session, or shown on AO3's work page. */
    fun isBookmarkedOnAO3(card: ReaderEndCardState = _endCard.value): Boolean {
        val generation = writeRepository?.sessionGeneration() ?: return false
        val savedHere = card.hasBookmarked && card.bookmarkedGeneration == generation
        val shown = card.statesGeneration == generation && card.bookmark?.existingBookmark != null
        return savedHere || shown
    }

    /**
     * The end card's Subscribe / Subscribed (iOS `ao3Actions.subscribe(workID:to:)`). An unknown
     * state subscribes: AO3 treats that as idempotent, and the answer then becomes known. No read
     * happens when the card appears.
     */
    fun toggleSubscribeFromEndCard() {
        val reading = _state.value as? ReaderUiState.Reading ?: return
        val ao3Id = reading.endOfWork.workId ?: return
        val writes = writeRepository ?: return
        if (_endCard.value.ao3Working) return
        val want = knownSubscribed() != true
        val generation = writes.sessionGeneration()
        _endCard.value = _endCard.value.copy(ao3Working = true)
        viewModelScope.launch {
            try {
                val result = writes.toggleSubscribe(ao3Id, want, generation)
                if (writes.sessionGeneration() != generation) return@launch
                when (result) {
                    is AO3Result.Success -> {
                        val subscribed = when (result.value.kind) {
                            io.github.cidy02.kudos.network.ao3.writes.AO3WriteActionKind.Subscribe -> true
                            io.github.cidy02.kudos.network.ao3.writes.AO3WriteActionKind.Unsubscribe -> false
                            else -> knownSubscribed()
                        }
                        val card = _endCard.value
                        // A known bookmark from the same session stays; another session's goes.
                        _endCard.value = card.copy(
                            subscribed = subscribed,
                            bookmark = card.bookmark.takeIf { card.statesGeneration == generation },
                            statesGeneration = generation
                        )
                        _writeMessage.value = result.value.message
                    }
                    is AO3Result.Failure -> _writeMessage.value = readerKudosErrorMessage(result.error)
                }
            } finally {
                _endCard.value = _endCard.value.copy(ao3Working = false)
            }
        }
    }

    /**
     * The end card's Bookmark for an AO3 work (iOS `startBookmark`): opens the composer, filled
     * from AO3's work page. One read, only when this session's states are not already known.
     */
    fun startBookmarkFromEndCard() {
        val reading = _state.value as? ReaderUiState.Reading ?: return
        val ao3Id = reading.endOfWork.workId ?: return
        val writes = writeRepository ?: return
        val generation = writes.sessionGeneration()
        val card = _endCard.value
        if (card.statesGeneration == generation && card.bookmark != null) {
            _endCard.value = card.copy(bookmarkComposer = composerFor(card.bookmark))
            return
        }
        if (card.ao3Working) return
        // The lookup holds the AO3 buttons, so a second tap cannot start a second read.
        _endCard.value = card.copy(ao3Working = true, bookmarkComposer = ReaderBookmarkComposer(ready = false))
        viewModelScope.launch {
            try {
                val result = writes.fetchWorkActionStates(ao3Id)
                if (writes.sessionGeneration() != generation) return@launch
                val current = _endCard.value
                if (current.bookmarkComposer == null) {
                    // Closed while the read ran: keep what it learned, open nothing.
                    if (result is AO3Result.Success) _endCard.value = current.withStates(result.value, generation)
                    return@launch
                }
                when (result) {
                    is AO3Result.Success -> _endCard.value = current.withStates(result.value, generation)
                        .copy(bookmarkComposer = composerFor(result.value.second))
                    is AO3Result.Failure -> {
                        // No form to fill: nothing opens, and the reason shows as the reader's notice.
                        _endCard.value = current.copy(bookmarkComposer = null)
                        _writeMessage.value = bookmarkErrorMessage(result.error)
                    }
                }
            } finally {
                // A lookup that never finished leaves no half-open composer behind.
                _endCard.value = _endCard.value.let { card ->
                    card.copy(ao3Working = false, bookmarkComposer = card.bookmarkComposer?.takeIf { it.ready })
                }
            }
        }
    }

    fun updateBookmarkInput(input: io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkInput) {
        val composer = _endCard.value.bookmarkComposer ?: return
        if (composer.saving) return
        _endCard.value = _endCard.value.copy(bookmarkComposer = composer.copy(input = input))
    }

    fun closeBookmarkComposer() {
        if (_endCard.value.bookmarkComposer?.saving == true) return
        _endCard.value = _endCard.value.copy(bookmarkComposer = null)
    }

    /** iOS `submitBookmark`: a refusal keeps the draft and the composer open. */
    fun saveBookmarkFromEndCard() {
        val reading = _state.value as? ReaderUiState.Reading ?: return
        val ao3Id = reading.endOfWork.workId ?: return
        val writes = writeRepository ?: return
        val composer = _endCard.value.bookmarkComposer ?: return
        if (!composer.ready || composer.saving) return
        val generation = writes.sessionGeneration()
        _endCard.value = _endCard.value.copy(
            ao3Working = true,
            bookmarkComposer = composer.copy(saving = true, error = null)
        )
        viewModelScope.launch {
            try {
                val result = writes.saveBookmark(ao3Id, composer.input, composer.expected, postingPseudStore, generation)
                if (writes.sessionGeneration() != generation) return@launch
                when (result) {
                    is io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkSaveResult.Failed -> updateComposer {
                        it.copy(error = if (result.error == AO3Error.AuthenticationRequired) {
                            "Your AO3 session expired. Log in again to continue."
                        } else result.error.displayMessage())
                    }
                    is io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkSaveResult.Changed -> {
                        // Nothing was sent. Show what AO3 has now, for review.
                        val card = _endCard.value
                        _endCard.value = card.copy(
                            bookmark = result.current,
                            statesGeneration = generation,
                            subscribed = card.subscribed.takeIf { card.statesGeneration == generation },
                            bookmarkComposer = composerFor(result.current).copy(
                                error = "The bookmark changed on AO3. Review the current values before saving."
                            )
                        )
                    }
                    is io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkSaveResult.Saved -> {
                        _endCard.value = _endCard.value.copy(
                            bookmarkComposer = null,
                            hasBookmarked = true,
                            bookmarkedGeneration = generation
                        )
                        _writeMessage.value = result.outcome.message
                        val refreshed = writes.fetchWorkActionStates(ao3Id)
                        if (refreshed is AO3Result.Success && writes.sessionGeneration() == generation) {
                            _endCard.value = _endCard.value.withStates(refreshed.value, generation)
                        }
                    }
                }
            } finally {
                _endCard.value = _endCard.value.let { card ->
                    card.copy(ao3Working = false, bookmarkComposer = card.bookmarkComposer?.copy(saving = false))
                }
            }
        }
    }

    private fun updateComposer(transform: (ReaderBookmarkComposer) -> ReaderBookmarkComposer) {
        val composer = _endCard.value.bookmarkComposer ?: return
        _endCard.value = _endCard.value.copy(bookmarkComposer = transform(composer))
    }

    private fun ReaderEndCardState.withStates(
        states: Pair<io.github.cidy02.kudos.network.ao3.writes.AO3SubscriptionState,
            io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkState>,
        generation: Int?
    ): ReaderEndCardState = copy(
        subscribed = states.first.isSubscribed,
        bookmark = states.second,
        statesGeneration = generation
    )

    /** iOS `prepareBookmark`: AO3's values for the reader's bookmark, or blank ones. */
    private fun composerFor(state: io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkState): ReaderBookmarkComposer {
        val existing = state.existingBookmark
        return ReaderBookmarkComposer(
            input = existing?.let {
                io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkInput(
                    notes = it.notes, tags = it.tags, isPrivate = it.isPrivate, isRecommendation = it.isRecommendation
                )
            } ?: io.github.cidy02.kudos.network.ao3.writes.AO3BookmarkInput(),
            expected = existing,
            isEdit = existing != null,
            ready = true
        )
    }

    private fun bookmarkErrorMessage(error: AO3Error): String =
        if (error == AO3Error.AuthenticationRequired) "Your AO3 session expired. Log in again to continue."
        else readerKudosErrorMessage(error)

    fun startReadingSession() {
        enqueueSessionLifecycle {
            repository.currentWork(workId)?.let { readingLogService.startSession(it) }
        }
    }

    fun pauseReadingSession() {
        enqueueSessionLifecycle {
            flushDeferredProgress()
            flushScrubPosition()
            repository.finishReading(workId)?.let { readingLogService.pauseSession(it) }
        }
    }

    fun resumeReadingSession() {
        enqueueSessionLifecycle { readingLogService.resumeSession(workId) }
    }

    internal fun trackPendingLaunch() {
        io.github.cidy02.kudos.app.ReaderLaunchRequest.tokenFor(workId)?.let { trackedLaunchToken = it }
    }

    internal fun cancelPendingLaunch() {
        val token = trackedLaunchToken ?: return
        io.github.cidy02.kudos.app.ReaderLaunchRequest.clearIfMatches(workId, token)
        trackedLaunchToken = null
    }

    override fun onCleared() {
        cancelPendingLaunch()
        super.onCleared()
    }

    fun noteReadingActivity(chapter: ReadingLogService.ChapterPosition? = null) {
        enqueueSessionLifecycle { readingLogService.noteActivity(workId, chapter) }
    }

    fun setListeningMode(rate: Double) {
        enqueueSessionLifecycle {
            readingLogService.setMode(ReadingSessionMode.LISTEN, workId, playbackRate = rate)
        }
    }

    fun close() {
        enqueueSessionLifecycle {
            flushDeferredProgress()
            flushScrubPosition()
            isScrubbing = false
            repository.finishReading(workId)?.let { readingLogService.endSession(it) }
            repository.close(workId)
        }
    }

    /** Writes a place the two-second window was still holding, then anything the saver has. */
    private suspend fun flushDeferredProgress() {
        val held = repository.takeUnpersistedLocation(workId)
        saver.flush()
        if (held != null) repository.persistLocation(workId, held)
    }

    private suspend fun flushScrubPosition() {
        if (isScrubbing) {
            (_state.value as? ReaderUiState.Reading)?.liveProgress?.let {
                repository.persistLocation(workId, it)
            }
        }
    }

    private fun enqueueSessionLifecycle(block: suspend () -> Unit) {
        val previous = sessionLifecycleJob
        sessionLifecycleJob = viewModelScope.launch {
            previous?.join()
            block()
        }
    }

    /**
     * Tests: returns once every session step queued so far has run. Each step reads the reading
     * log's clock when it runs, after the steps before it, so a test that moves its clock must
     * wait here first (docs/android/parity-reviews/READINGLOG-FLAKE.md). Call it on the main
     * thread, the only thread that queues steps.
     */
    internal suspend fun awaitSessionLifecycleIdle() {
        while (true) {
            val tail = sessionLifecycleJob ?: return
            tail.join()
            if (sessionLifecycleJob === tail) return
        }
    }

    fun reloadAfterRebuild() {
        enqueueSessionLifecycle {
            flushDeferredProgress()
            flushScrubPosition()
            load()
        }
    }

    private val _openFailureRecovery = MutableStateFlow(ReaderOpenFailureRecovery())

    /** The failed-to-open view's recovery state (iOS `isRecoveringBook`, `recoveryError`). */
    val openFailureRecovery: StateFlow<ReaderOpenFailureRecovery> = _openFailureRecovery.asStateFlow()

    /**
     * iOS `WorkReconversion.candidate(for:) != nil`, read when the failure view shows: Rebuild
     * from Original is offered only while the archived original is on disk.
     */
    fun refreshOpenFailureRecovery() {
        val importer = readerWorkImporter
        viewModelScope.launch {
            val work = repository.currentWork(workId)
            val canRebuild = importer != null && work != null && !work.isDeleted &&
                withContext(kotlinx.coroutines.Dispatchers.IO) { importer.canRebuildFromOriginal(work) }
            _openFailureRecovery.value = _openFailureRecovery.value.copy(canRebuild = canRebuild)
        }
    }

    /**
     * iOS `ReadiumReaderView.startRebuildFromError`: rebuilds the EPUB from its original and opens
     * the book again; a failure stays on the failure view as a line under the message. The store
     * writes run to the end even if the reader closes part-way (LESSONS, WRITE-8 review): a
     * rebuild cut between the new EPUB and its record would leave the two disagreeing.
     */
    fun rebuildFromOriginalAfterOpenFailure() {
        val importer = readerWorkImporter ?: return
        val current = _openFailureRecovery.value
        if (current.isRebuilding || !current.canRebuild) return
        _openFailureRecovery.value = current.copy(isRebuilding = true, error = null)
        viewModelScope.launch {
            val outcome: Result<io.github.cidy02.kudos.works.WorkImportResult>? =
                withContext(NonCancellable + kotlinx.coroutines.Dispatchers.IO) {
                    // iOS `guard work.modelContext != nil`: a work deleted meanwhile is left alone.
                    val work = repository.currentWork(workId)?.takeUnless { it.isDeleted }
                        ?: return@withContext null
                    try {
                        Result.success(importer.rebuildFromOriginal(work))
                    } catch (failure: Exception) {
                        Result.failure(failure)
                    }
                }
            val result = outcome?.getOrNull()
            val error = when {
                outcome == null -> null
                result == null -> outcome.exceptionOrNull()?.message ?: "The original file couldn't be rebuilt."
                result is io.github.cidy02.kudos.works.WorkImportResult.Failure -> result.error.displayMessage()
                else -> null
            }
            _openFailureRecovery.value = _openFailureRecovery.value.copy(isRebuilding = false, error = error)
            if (result is io.github.cidy02.kudos.works.WorkImportResult.Success) reloadAfterRebuild()
        }
    }

    fun markFinished() {
        enqueueSessionLifecycle {
            // The position first: both writes replace the whole row, and a debounced save
            // landing after this one put "not finished" back (audit A5-1).
            flushDeferredProgress()
            repository.setFinished(workId, true)
            updateReading { reading ->
                reading.copy(
                    finished = true,
                    endOfWork = reading.endOfWork.copy(canMarkFinished = false)
                )
            }
        }
    }

    fun markEpubMissing() {
        viewModelScope.launch { repository.markEpubMissing(workId) }
    }

    fun addBookmarkAtProgress(
        progress: ReaderProgress, locatorString: String, chapterTitle: String = "", editNote: Boolean = false
    ) {
        viewModelScope.launch {
            val annotation = annotationRepository.addBookmark(
                workId = workId,
                locatorString = locatorString.ifBlank { progress.locatorJson.orEmpty() },
                progression = progress.totalProgression ?: progress.scrollFraction,
                spineIndex = progress.spineIndex,
                chapterTitle = chapterTitle
            )
            // Room's list emission may follow this write; retain the bookmark while opening its editor.
            if (editNote) updateReading { reading ->
                reading.copy(
                    bookmarks = reading.bookmarks.filterNot { it.id == annotation.id } + annotation,
                    editingAnnotationId = annotation.id
                )
            }
        }
    }

    fun toggleBookmarkAtProgress(progress: ReaderProgress, locatorString: String, chapterTitle: String = "") {
        viewModelScope.launch {
            val removed = annotationRepository.removeBookmarkAt(workId, readerLocatorPosition(progress.locatorJson))
            if (!removed) {
                addBookmarkAtProgress(progress, locatorString, chapterTitle)
            }
        }
    }

    fun annotateSelection(
        locatorString: String, selectedText: String, color: String,
        progression: Double, spineIndex: Int, withNote: Boolean
    ) {
        val stored = ReaderLocatorCodec.forStorage(locatorString) ?: return
        viewModelScope.launch {
            annotationEditMutex.withLock {
                val result = annotationRepository.annotateSelection(
                    workId, stored, selectedText, color, progression, spineIndex, withNote
                )
                updateReading { reading ->
                    val annotation = result.annotation
                    reading.copy(
                        // Publish the saved row now; don't wait for Room before opening its editor.
                        highlights = if (annotation == null) reading.highlights else
                            reading.highlights.filterNot { it.id == annotation.id } + annotation,
                        editingAnnotationId = annotation?.id?.takeIf { withNote },
                        colorBarAnnotationId = annotation?.id?.takeIf { !withNote && result.created }
                    )
                }
            }
        }
    }

    fun dismissHighlightColorBar() {
        updateReading { it.copy(colorBarAnnotationId = null) }
    }

    /** Page decorations and Contents share the same editor; bookmark taps only navigate. */
    fun openHighlight(id: String) {
        updateReading { reading ->
            if (reading.highlights.any { it.id == id }) reading.copy(editingAnnotationId = id, colorBarAnnotationId = null)
            else reading
        }
    }

    fun closeNoteEditor() {
        updateReading { it.copy(editingAnnotationId = null) }
    }

    fun recolorHighlight(id: String, color: String) {
        viewModelScope.launch {
            annotationEditMutex.withLock {
                annotationRepository.addOrRecolorHighlight(id = id, color = color)
            }
        }
    }

    fun restoreHighlightColor(id: String, storedRaw: String) {
        viewModelScope.launch {
            annotationEditMutex.withLock {
                annotationRepository.restoreHighlightColor(id = id, storedRaw = storedRaw)
            }
        }
    }

    fun deleteAnnotation(id: String) {
        updateReading { it.copy(
            editingAnnotationId = it.editingAnnotationId?.takeUnless { editor -> editor == id },
            colorBarAnnotationId = it.colorBarAnnotationId?.takeUnless { bar -> bar == id }
        ) }
        viewModelScope.launch {
            annotationEditMutex.withLock { annotationRepository.deleteAnnotation(id) }
        }
    }

    fun updateNote(id: String, note: String) {
        // Started at once and not cancellable: a note kept as the reader closes is written
        // even when this view model is cleared while it waits for the lock (A49 F8).
        viewModelScope.launch(start = CoroutineStart.UNDISPATCHED) {
            withContext(NonCancellable) {
                annotationEditMutex.withLock { annotationRepository.updateNote(id, note) }
            }
        }
    }

    fun giveKudos() {
        val reading = _state.value as? ReaderUiState.Reading ?: return
        if (_kudosWorking.value || reading.work.hasGivenKudos) return
        val ao3Id = reading.endOfWork.workId ?: return
        val writes = writeRepository ?: return
        // Set before launching so two taps before recomposition cannot start two writes.
        _kudosWorking.value = true
        // iOS `AO3WorkActionsModel.giveKudos`: the session at the tap. A write prepared in it is
        // never sent in another, and an answer that arrives after a switch changes nothing here.
        val generation = writes.sessionGeneration()
        viewModelScope.launch {
            try {
                val result = writes.giveKudos(ao3Id, generation)
                if (writes.sessionGeneration() != generation) return@launch
                when (result) {
                    is AO3Result.Success -> {
                        _writeMessage.value = result.value.message
                        val updated = repository.markKudosGiven(workId)
                        updateReading { current ->
                            current.copy(work = updated ?: current.work.copy(hasGivenKudos = true))
                        }
                    }
                    is AO3Result.Failure -> _writeMessage.value = readerKudosErrorMessage(result.error)
                }
            } finally {
                _kudosWorking.value = false
            }
        }
    }

    fun clearWriteMessage() {
        _writeMessage.value = null
    }

    fun shareWork(context: Context) {
        viewModelScope.launch {
            val work = repository.currentWork(workId) ?: return@launch
            if (!work.isDeleted) _writeMessage.value = ReaderWorkActions(context).share(work)
        }
    }

    fun openOriginal(context: Context) {
        viewModelScope.launch {
            val work = repository.currentWork(workId) ?: return@launch
            if (!work.isDeleted) _writeMessage.value = ReaderWorkActions(context).openOriginal(work)
        }
    }

    fun setFontSizePercent(percent: Int) {
        val clamped = percent.coerceIn(
            ReaderSettingsMapper.MIN_FONT_PERCENT,
            ReaderSettingsMapper.MAX_FONT_PERCENT
        )
        updatePreferences { prefs ->
            prefs.copy(fontSizePercent = clamped, publisherStyles = false)
        }
        viewModelScope.launch {
            settingsRepository.updateReaderFontPt(
                ReaderSettingsMapper.fontPtFromPercent(clamped)
            )
        }
    }

    fun setColorTheme(theme: ReaderColorTheme) {
        updatePreferences { prefs ->
            prefs.copy(theme = theme, publisherStyles = false)
        }
        viewModelScope.launch {
            settingsRepository.updateEffectiveReaderTheme(ReaderSettingsMapper.toReaderThemeSetting(theme))
        }
    }

    fun setKeepScreenAwake(on: Boolean) {
        viewModelScope.launch { settingsRepository.updateKeepScreenAwake(on) }
    }

    /** READ-18: Themes & Settings' "Card at chapter ends" (iOS `@AppStorage(ReaderEndState.preferenceKey)`). */
    fun setCardAtChapterEnds(on: Boolean) {
        viewModelScope.launch { settingsRepository.updateCardAtChapterEnds(on) }
    }

    fun setScrollMode(scroll: Boolean) {
        updatePreferences { it.copy(scroll = scroll, publisherStyles = false) }
        viewModelScope.launch {
            settingsRepository.updateReaderMode(if (scroll) ReaderMode.Scroll else ReaderMode.Paged)
        }
    }

    fun setTwoPage(twoPage: Boolean) {
        updatePreferences {
            it.copy(columnCount = if (twoPage) 2 else 1, scroll = false, publisherStyles = false)
        }
        viewModelScope.launch {
            settingsRepository.updateReaderMode(ReaderMode.Paged)
            settingsRepository.updateReaderTwoPage(twoPage)
        }
    }

    /** READ-10: Themes & Settings' Page Turn (iOS `@AppStorage(ReaderPageTurnStyle.storageKey)`). */
    fun setPageTurn(style: io.github.cidy02.kudos.core.model.ReaderPageTurnStyle) {
        updatePreferences { it.copy(pageTurn = style) }
        viewModelScope.launch { settingsRepository.updateReaderPageTurn(style) }
    }

    fun setBold(bold: Boolean) {
        updatePreferences { it.copy(bold = bold, publisherStyles = false) }
        viewModelScope.launch {
            settingsRepository.updateReaderBoldText(bold)
        }
    }

    fun setLetterSpacing(em: Double) {
        val clamped = em.coerceIn(0.0, 0.5)
        updatePreferences { it.copy(letterSpacingEm = clamped, publisherStyles = false) }
        viewModelScope.launch {
            settingsRepository.updateReaderLetterSpacing(clamped)
            settingsRepository.updateReaderCustomize(true)
        }
    }

    fun setWordSpacing(em: Double) {
        val clamped = em.coerceIn(0.0, 1.0)
        updatePreferences { it.copy(wordSpacingEm = clamped, publisherStyles = false) }
        viewModelScope.launch {
            settingsRepository.updateReaderWordSpacing(clamped)
            settingsRepository.updateReaderCustomize(true)
        }
    }

    /** Settings › Listening's "Read author's notes", read when Read Aloud starts. */
    suspend fun readsAuthorNotes(): Boolean = settingsRepository.speechPreferences.first().readAuthorNotes

    fun setSpeechRate(rate: Float) {
        viewModelScope.launch { settingsRepository.updateSpeechRate(rate) }
    }

    fun setSpeechVoiceIdentifier(id: String?) {
        viewModelScope.launch { settingsRepository.updateSpeechVoiceIdentifier(id) }
    }

    /**
     * Settings › Listening's Pitch, stored as iOS stores it (0.75–1.25), so the reader's slider
     * and Listening's are one setting. It was this reading's only, 0.5–2.0, and the next change
     * to any speech setting put it back to 1.0.
     */
    fun setSpeechPitch(pitch: Float) {
        val clamped = ReaderSpeechPreferences.clampPitch(pitch)
        updatePreferences { it.copy(speechPitch = clamped) }
        viewModelScope.launch { settingsRepository.updateSpeechPitch(clamped) }
    }

    /** [family] is the font id to store (null for System); the page shows Android's family for it. */
    fun setFontFamily(family: String?) {
        val id = family ?: "system"
        // Until the settings flow maps it: an imported font by its id, a built-in as Android's
        // family for it (READ-14), the same as [ReaderSettingsMapper] gives.
        val shown = if (id.startsWith("custom:")) id
            else io.github.cidy02.kudos.reader.settings.ReaderSettingsMapper.builtInFamily(id)
        updatePreferences { it.copy(fontFamily = shown, publisherStyles = false) }
        viewModelScope.launch {
            settingsRepository.updateReaderFontId(id)
        }
    }

    private fun updatePreferences(transform: (ReaderPreferences) -> ReaderPreferences) {
        updateReading { reading ->
            reading.copy(preferences = transform(reading.preferences))
        }
    }

    private fun updateReading(transform: (ReaderUiState.Reading) -> ReaderUiState.Reading) {
        val current = _state.value as? ReaderUiState.Reading ?: return
        _state.value = transform(current)
    }

    companion object {
        fun factory(
            repository: ReaderRepository,
            readingLogService: ReadingLogService,
            settingsRepository: SettingsRepository,
            annotationRepository: AnnotationRepository,
            workId: String,
            writeRepository: AO3WriteRepository? = null,
            readerWorkImporter: io.github.cidy02.kudos.works.WorkImporter? = null,
            readingQueueRepository: io.github.cidy02.kudos.library.ReadingQueueRepository? = null,
            privacyReveal: () -> io.github.cidy02.kudos.app.PrivacyRevealState =
                { io.github.cidy02.kudos.app.PrivacyRevealState() },
            postingPseudStore: io.github.cidy02.kudos.auth.AO3PostingPseudStore? = null
        ): ViewModelProvider.Factory =
            viewModelFactory {
                initializer {
                    ReaderViewModel(
                        repository,
                        readingLogService,
                        settingsRepository,
                        annotationRepository,
                        workId,
                        writeRepository,
                        readerWorkImporter,
                        readingQueueRepository,
                        privacyReveal,
                        postingPseudStore
                    )
                }
            }
    }
}
