package io.github.cidy02.kudos.reader

import io.github.cidy02.kudos.ui.theme.ActiveAppAccent
import io.github.cidy02.kudos.ui.theme.SheetSystemBars
import io.github.cidy02.kudos.ui.theme.parseAccentColor
import io.github.cidy02.kudos.ui.subject.LocalSettingsFormGround
import io.github.cidy02.kudos.app.DebugShotEffect
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.outlined.Tune
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.outlined.LightMode
import androidx.compose.material.icons.outlined.ViewColumn
import androidx.compose.material.icons.outlined.SwapHoriz
import androidx.compose.material.icons.outlined.ViewAgenda
import androidx.compose.material3.LocalContentColor
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.sp
import io.github.cidy02.kudos.settings.SettingsActionRow
import io.github.cidy02.kudos.settings.SettingsGroupLabel
import io.github.cidy02.kudos.settings.SettingsPanel
import io.github.cidy02.kudos.settings.SettingsSection
import io.github.cidy02.kudos.settings.SubjectSliderRow
import io.github.cidy02.kudos.settings.TextSizeSlider
import io.github.cidy02.kudos.ui.subject.SubjectFormRow
import io.github.cidy02.kudos.ui.subject.SubjectMetrics
import io.github.cidy02.kudos.ui.subject.SubjectRowSeparator
import io.github.cidy02.kudos.ui.subject.SubjectSegmentedControl
import io.github.cidy02.kudos.ui.subject.SubjectToggle
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import kotlin.math.roundToInt
import org.readium.r2.shared.publication.services.positionsByReadingOrder
import org.readium.r2.shared.publication.Locator
import android.content.Context
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsIgnoringVisibility
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.BookmarkBorder
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.BottomSheetDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Snackbar
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.blur
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.platform.LocalView
import io.github.cidy02.kudos.ui.theme.setLightSystemBars
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import io.github.cidy02.kudos.core.model.ReaderFontCatalog
import io.github.cidy02.kudos.reader.readium.ReadiumNavigatorController
import io.github.cidy02.kudos.reader.readium.ReadiumNavigatorHost
import io.github.cidy02.kudos.reader.readium.ReadiumOpenResult
import io.github.cidy02.kudos.reader.readium.ReadiumProgressAdapter
import io.github.cidy02.kudos.reader.readium.ReadiumPublicationOpener
import io.github.cidy02.kudos.reader.readium.ReadiumSettingsAdapter
import io.github.cidy02.kudos.reader.readium.ReadiumTocAdapter
import io.github.cidy02.kudos.reader.settings.ReaderColorTheme
import io.github.cidy02.kudos.reader.settings.ReaderPreferences
import io.github.cidy02.kudos.reader.settings.ReaderSettingsMapper
import io.github.cidy02.kudos.reader.settings.backgroundColor
import io.github.cidy02.kudos.reader.settings.pageColors
import io.github.cidy02.kudos.reader.settings.skeletonFill
import io.github.cidy02.kudos.reader.settings.ReaderSpeechPreferences
import io.github.cidy02.kudos.reader.speech.ReaderSpeechController
import io.github.cidy02.kudos.reader.speech.ReaderSpeechSeekSession
import io.github.cidy02.kudos.reader.speech.SpeechStatus
import io.github.cidy02.kudos.reader.speech.TTSService
import io.github.cidy02.kudos.ui.components.ReaderPageSkeleton
import io.github.cidy02.kudos.ui.components.workCardZoomDestination
import io.github.cidy02.kudos.ui.subject.KudosTokens
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.LocalSubjectPalette
import io.github.cidy02.kudos.ui.subject.ReaderTheme
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/**
 * Real reader entry point. Resolves the work (via [ReaderViewModel]/repository),
 * opens the EPUB with Readium, restores progress, hosts the navigator, and
 * persists progress on close. Shows loading/error states; never crashes on a
 * missing/corrupt EPUB.
 *
 * Chrome redesigned to match iOS ReadiumReaderView:
 * - Floating [ReaderChromeTopBar]: 44pt close button, centered title pill, clear spacer.
 * - Floating [ReaderFanMenu]: 44pt more button fanning out into pills and round actions.
 * - Floating [ReaderPositionCard]: 24dp continuous glass card, mini player strip,
 *   page progress, time left, custom scrub slider with origin tick (`|`), and summary line.
 * - [ReaderContentsSheet]: segmented into Contents, Bookmarks, and Highlights with swatches.
 */
@OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
@Composable
fun ReaderScreen(
    viewModel: ReaderViewModel,
    onBack: () -> Unit,
    onOpenComments: (Long, Int?) -> Unit,
    /** Local library work id (not AO3 id) — opens Work Detail over the reader stack. */
    onOpenWorkDetail: (String) -> Unit,
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository? = null,
    /**
     * A web link tapped in the text, for the app's link router (iOS `router.openAO3Link`):
     * an AO3 work, tag or author opens natively, other AO3 pages in the app's web view, and
     * any other http(s) address in the phone's browser.
     */
    onOpenLink: (String) -> Unit = {},
    customFontRepository: io.github.cidy02.kudos.files.CustomFontRepository? = null,
    openPublication: (suspend (java.io.File) -> ReadiumOpenResult)? = null,
    ttsService: TTSService? = null,
    initialChromeVisible: Boolean = false,
    /** The end card's "Up next" Start: opens that local work in a reader (iOS `.reader(next)`). */
    onOpenWork: (String) -> Unit = {},
    /**
     * READ-18: this session's Hide Mature reveals, read live by the end card (iOS
     * `privacyGate`). Null reads as nothing revealed.
     */
    privacyReveals: kotlinx.coroutines.flow.StateFlow<io.github.cidy02.kudos.app.PrivacyRevealState>? = null
) {
    val closeReader: () -> Unit = {
        viewModel.cancelPendingLaunch()
        onBack()
    }
    LaunchedEffect(viewModel) {
        viewModel.trackPendingLaunch()
    }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.trackPendingLaunch()
    }

    val uiState by viewModel.state.collectAsState()
    val effectiveSettingsRepository = settingsRepository ?: viewModel.readerSettingsRepository
    val settings by effectiveSettingsRepository
        .settings.collectAsState(initial = io.github.cidy02.kudos.core.model.KudosSettings.Defaults)
    val orientationLock = rememberReaderOrientationLock(effectiveSettingsRepository)

    val backgroundColor = (uiState as? ReaderUiState.Reading)?.preferences?.let {
        it.pageBackgroundColor ?: it.theme.backgroundColor()
    }
        ?: MaterialTheme.colorScheme.background

    // The reader owns the whole window, as on iOS: its page colour runs under the status and
    // navigation bars, and everything inside keeps clear of them once. The shell used to pad
    // the reader, so the app's ground showed in both strips, and the controls, which pad
    // themselves, sat a bar's height too far in (iOS had and fixed the same double inset).
    // The bars' icons follow the page while the reader is open; the app's theme takes them
    // back when it closes.
    val view = LocalView.current
    val lightPage = backgroundColor.luminance() > 0.179f
    val lightApp by rememberUpdatedState(!LocalKudosTokens.current.theme.isDarkFamily)
    if (!view.isInEditMode) {
        SideEffect { view.setLightSystemBars(lightPage) }
        DisposableEffect(view) { onDispose { view.setLightSystemBars(lightApp) } }
    }

    Surface(
        modifier = Modifier.fillMaxSize().background(backgroundColor)
            // Keep the navigator's viewport and floating controls fixed when bars hide/reappear.
            .windowInsetsPadding(WindowInsets.systemBarsIgnoringVisibility.only(WindowInsetsSides.Vertical)),
        color = backgroundColor
    ) {
        when (val state = uiState) {
            ReaderUiState.Loading -> ReaderPageSkeleton(message = "Opening…")
            is ReaderUiState.Error -> ReaderOpenFailure(
                viewModel = viewModel,
                error = state.error,
                onClose = closeReader,
                onRemoveOfflineCopy = if (state.error is ReaderError.FileMissing) {
                    { viewModel.markEpubMissing(); closeReader() }
                } else {
                    null
                }
            )
            is ReaderUiState.Reading -> ReaderReading(
                state, viewModel, closeReader, onOpenComments, onOpenWorkDetail, settings,
                onOpenLink, settingsRepository, customFontRepository, orientationLock,
                openPublication, ttsService, initialChromeVisible, onOpenWork, privacyReveals
            )
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ReaderReading(
    state: ReaderUiState.Reading,
    viewModel: ReaderViewModel,
    onBack: () -> Unit,
    onOpenComments: (Long, Int?) -> Unit,
    onOpenWorkDetail: (String) -> Unit,
    settings: io.github.cidy02.kudos.core.model.KudosSettings,
    onOpenLink: (String) -> Unit,
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository?,
    customFontRepository: io.github.cidy02.kudos.files.CustomFontRepository?,
    orientationLock: ReaderOrientationLockState,
    openPublication: (suspend (java.io.File) -> ReadiumOpenResult)? = null,
    ttsService: TTSService? = null,
    initialChromeVisible: Boolean = false,
    onOpenWork: (String) -> Unit = {},
    privacyReveals: kotlinx.coroutines.flow.StateFlow<io.github.cidy02.kudos.app.PrivacyRevealState>? = null
) {
    val context = LocalContext.current
    val workActions = remember(context) { ReaderWorkActions(context) }
    // Keyed on what decides the answer, not on the whole work: its reading position changes
    // with every page, and both answers look at the disk.
    val canShare = remember(state.work.id, state.work.isDeleted, state.work.hasEpub, readerShareUrl(state.work)) {
        workActions.shareIntent(state.work) != null
    }
    val hasOriginal = remember(state.work.id, state.work.isDeleted) {
        workActions.originalIntent(state.work) != null
    }
    var staleConversion by remember(state.work.id) { mutableStateOf(false) }
    var rebuildingOriginal by remember { mutableStateOf(false) }
    LaunchedEffect(state.work.id, state.work.lastModifiedAt) {
        staleConversion = viewModel.readerWorkImporter?.conversionIsStale(state.work) == true
    }
    if (rebuildingOriginal) viewModel.readerWorkImporter?.let { importer ->
        io.github.cidy02.kudos.works.RebuildOriginalDialog(
            work = state.work, importer = importer,
            onRebuilt = { viewModel.reloadAfterRebuild() },
            onDismiss = { rebuildingOriginal = false }
        )
    }
    val haptics = LocalHapticFeedback.current
    // READ-18: the opener hides a chapter's trailing end note while the card shows it (iOS
    // `openEPUB(at:hideTrailingEndNotes:)`). A test's opener has no such mode.
    val openEpub: suspend (java.io.File, Boolean) -> ReadiumOpenResult = remember(context, openPublication) {
        val injected = openPublication
        val opener = if (injected == null) ReadiumPublicationOpener(context) else null
        val open: suspend (java.io.File, Boolean) -> ReadiumOpenResult = { file: java.io.File, hide: Boolean ->
            if (injected != null) injected(file) else opener!!.open(file, hide)
        }
        open
    }
    // READ-18 (iOS `allowsEndCard`, read live, T-END3): the card, its tab and the page's hidden
    // note follow Hide Mature and this session's reveals as they change.
    val fallbackReveals = remember { kotlinx.coroutines.flow.MutableStateFlow(io.github.cidy02.kudos.app.PrivacyRevealState()) }
    val reveals by (privacyReveals ?: fallbackReveals).collectAsState()
    val allowsEndCard = ReaderEndState.allowsCard(state.work, settings.privacy, reveals)
    val chapterCards = settings.reader.cardAtChapterEnds
    // iOS `bookLoadToken`'s `hidesTrailingEndNote`: the book opens again when this changes. Unlike
    // iOS it leaves this session's reveals out (fix round 1), so a reveal or the relock a trip to
    // the background brings never reflows the book.
    val hidesTrailingEndNotes = ReaderEndState.hidesTrailingEndNotes(chapterCards, state.work, settings.privacy)
    val navigatorController = remember { ReadiumNavigatorController() }
    // READ-18 fix round 1 (review P3-3): a reopen's replaced publication is closed once nothing reads
    // it, and every one left when the reader goes. Remembered before speech's own disposal below,
    // so it is forgotten after it: speech has stopped by then.
    val replacedPublications = remember { io.github.cidy02.kudos.reader.readium.ReplacedPublications<org.readium.r2.shared.publication.Publication> { it.close() } }
    DisposableEffect(replacedPublications) { onDispose { replacedPublications.closeAll() } }

    // Floating chrome visibility state
    // iOS ReadiumBook.chromeHidden starts true: the reader opens immersive; a tap shows the chrome.
    var chromeVisible by remember { mutableStateOf(initialChromeVisible) }
    var dismissOffsetY by remember { mutableFloatStateOf(0f) }
    val keepScreenAwake by viewModel.keepScreenAwake.collectAsState()
    val readerView = androidx.compose.ui.platform.LocalView.current
    androidx.compose.runtime.DisposableEffect(keepScreenAwake) {
        readerView.keepScreenOn = keepScreenAwake
        onDispose { readerView.keepScreenOn = false }
    }
    var fanMenuOpen by remember { mutableStateOf(false) }

    // Sheets
    var showTocSheet by remember { mutableStateOf(false) }
    var tocInitialTab by remember { mutableIntStateOf(0) }
    var settingsSheet by remember { mutableStateOf<ReaderSettingsSheet?>(null) }
    var showSearchSheet by remember { mutableStateOf(false) }
    var confirmVoicePack by remember { mutableStateOf(false) }
    val annotationPreferences = remember(context) { context.getSharedPreferences("reader-annotations", Context.MODE_PRIVATE) }
    var lastHighlightColor by remember { mutableStateOf(ReadingAnnotationColor.normalizedRaw(
        annotationPreferences.getString("lastHighlightColor", ReadingAnnotationColor.YELLOW.raw).orEmpty())) }
    fun rememberHighlightColor(color: String) {
        val normalized = ReadingAnnotationColor.normalizedRaw(color)
        lastHighlightColor = normalized
        annotationPreferences.edit().putString("lastHighlightColor", normalized).apply()
    }
    var showTtsControls by remember { mutableStateOf(false) }
    val pronunciationStore = remember(context) { io.github.cidy02.kudos.reader.speech.KokoroPronunciationStore(context.applicationContext.filesDir) }
    var pronunciationTarget by remember { mutableStateOf<Pair<String, String>?>(null) }

    ReaderSystemBars(
        chromeVisible = chromeVisible,
        overlayVisible = showTocSheet || settingsSheet != null || showSearchSheet ||
            state.editingAnnotationId != null || confirmVoicePack || pronunciationTarget != null || rebuildingOriginal
    )

    val scope = rememberCoroutineScope()

    val speechController = remember(context, viewModel, ttsService) {
        val noteActivity: (String) -> Unit = { viewModel.noteReadingActivity() }
        if (ttsService != null) {
            ReaderSpeechController(context, onUtteranceStart = noteActivity, tts = ttsService)
        } else {
            ReaderSpeechController(context, onUtteranceStart = noteActivity)
        }
    }
    val speechStatus by speechController.status.collectAsState()
    val spokenText by speechController.spokenText.collectAsState()
    var launchNonce by remember { mutableIntStateOf(0) }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) {
        viewModel.trackPendingLaunch()
        if (io.github.cidy02.kudos.app.ReaderLaunchRequest.peek(state.work.id) != null) {
            launchNonce++
        }
    }
    val writeMessage by viewModel.writeMessage.collectAsState()
    val kudosWorking by viewModel.kudosWorking.collectAsState()
    val endCard by viewModel.endCard.collectAsState()

    LaunchedEffect(speechStatus) {
        if (!speechHoldsPublication(speechStatus)) replacedPublications.speechReleased()
    }
    LaunchedEffect(speechStatus, state.preferences.speechRate) {
        if (speechStatus == SpeechStatus.PLAYING) {
            viewModel.setListeningMode(
                ReaderSpeechPreferences.clampRate(state.preferences.speechRate).toDouble()
            )
        }
    }

    val tokens = readerChromeTokens(state.preferences.theme, settings)

    DisposableEffect(speechController) {
        onDispose { speechController.shutdown() }
    }

    LaunchedEffect(state.preferences, state.work.title, state.work.workFandoms, state.work.sourceUrl) {
        speechController.setPronunciationScope(state.work.workFandoms.firstOrNull(),
            io.github.cidy02.kudos.works.WorkIdentityIndex.ao3WorkId(state.work)?.toString())
        speechController.configure(state.preferences, state.work.title)
    }

    LaunchedEffect(state.highlights) {
        navigatorController.applyHighlightDecorations(state.highlights)
    }

    LaunchedEffect(writeMessage) {
        if (writeMessage != null) {
            kotlinx.coroutines.delay(3500)
            viewModel.clearWriteMessage()
        }
    }

    // Persist any pending progress when leaving the reader…
    LaunchedEffect(Unit) { viewModel.startReadingSession() }
    DisposableEffect(Unit) {
        onDispose { viewModel.close() }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { viewModel.pauseReadingSession() }
    LifecycleEventEffect(Lifecycle.Event.ON_START) { viewModel.resumeReadingSession() }

    // READ-18: turning the card on or off opens the same book again with or without the hidden
    // note. The old page stays up until the new one is ready, and the navigator then opens at the
    // page on screen (iOS "toggling the setting keeps the live page"); a new book still starts
    // from the skeleton.
    val openedBook = remember { arrayOfNulls<Any>(1) }
    val opening by produceState<ReadiumOpenResult?>(
        initialValue = null, state.epubPath, state.openGeneration, openEpub, hidesTrailingEndNotes
    ) {
        val book = state.epubPath to state.openGeneration
        val reopening = openedBook[0] == book
        if (!reopening) value = null
        val result = openEpub(state.epubPath.toFile(), hidesTrailingEndNotes)
        openedBook[0] = book
        // Fix round 1 (review P2-2): read at the last moment, so it is the page on screen now. The
        // new navigator is placed by this text, not by a fraction of a chapter that the hide has
        // made longer or shorter.
        if (reopening && result is ReadiumOpenResult.Success) {
            navigatorController.reopenLocator = navigatorController.textBearingLocator()
        }
        value = result
    }


    pronunciationTarget?.let { target ->
        CompositionLocalProvider(LocalKudosTokens provides tokens) {
            io.github.cidy02.kudos.settings.PronunciationEditor(target.first, target.second, pronunciationStore,
                onDismiss = { pronunciationTarget = null })
        }
    }

    if (confirmVoicePack) CompositionLocalProvider(LocalKudosTokens provides tokens) {
        AlertDialog(
            onDismissRequest = { confirmVoicePack = false }, title = { Text("Download Kokoro Voice Pack?") },
            text = { Text("This downloads about 45 MB. Read Aloud can use your device's voice while you wait.") },
            confirmButton = { TextButton(onClick = { confirmVoicePack = false; speechController.enqueueDownload() }) { Text("Download") } },
            dismissButton = { TextButton(onClick = { confirmVoicePack = false }) { Text("Cancel") } }
        )
    }

    when (val result = opening) {
        null -> ReaderPageSkeleton(
            message = "Opening “${state.work.title}”…",
            backgroundColor = state.preferences.pageBackgroundColor
                ?: state.preferences.theme.backgroundColor(),
            barColor = state.preferences.theme.skeletonFill(
                customPaper = state.preferences.pageBackgroundColor,
                increaseContrast = io.github.cidy02.kudos.ui.subject.systemIncreasedContrast()
            )
        )
        is ReadiumOpenResult.Failure -> ReaderOpenFailure(
            viewModel = viewModel,
            error = result.error,
            onClose = onBack,
            onRemoveOfflineCopy = if (result.error is ReaderError.FileMissing) {
                { viewModel.markEpubMissing(); onBack() }
            } else {
                null
            },
            pageTokens = tokens
        )
        is ReadiumOpenResult.Success -> {
            val publication = result.publication
            // Runs after the replaced navigator's fragment was removed (Compose disposes before it
            // remembers), so the old publication is no longer drawn when it is closed.
            DisposableEffect(publication) {
                replacedPublications.shown(publication, speechHoldsAPublication = speechHoldsPublication(speechController.status.value))
                onDispose { }
            }
            val epubPreferences = remember(state.preferences) {
                ReadiumSettingsAdapter.toEpubPreferences(state.preferences)
            }
            val tocEntries = remember(publication) { ReadiumTocAdapter.entries(publication) }
            val sections = remember(publication) { ReadiumTocAdapter.sections(publication) }
            // Story chapters' word counts for Contents' time estimates (iOS `ChapterLengthCache`).
            val chapterLengths = io.github.cidy02.kudos.works.rememberChapterLengths(state.work)
            val initialLocator = remember(publication, state.restoreTarget, state.openingStoryChapter) {
                // An AO3 chapter link opens at the start of that chapter (iOS `initialSpineIndex`
                // wins over the saved locator); a chapter this copy lacks opens as usual.
                state.openingStoryChapter
                    ?.let { sections.spineIndexForStoryChapter(it) }
                    ?.let { spine ->
                        ReadiumProgressAdapter.initialLocator(ReaderRestoreTarget.Fallback(spine, 0.0), publication)
                    }
                    ?: ReadiumProgressAdapter.initialLocator(state.restoreTarget, publication)
            }
            LaunchedEffect(publication, launchNonce) {
                val pending = io.github.cidy02.kudos.app.ReaderLaunchRequest.peek(state.work.id)
                    ?: return@LaunchedEffect
                val resolvedStatus = if (pending.startReadAloud) {
                    speechController.status.first { it != SpeechStatus.RESOLVING }
                } else {
                    speechController.status.value
                }
                val launch = io.github.cidy02.kudos.app.ReaderLaunchRequest.consumeWhenReady(
                    state.work.id, resolvedStatus != SpeechStatus.RESOLVING
                ) ?: return@LaunchedEffect
                if (launch.openContents) {
                    tocInitialTab = 0
                    showTocSheet = true
                }
                if (launch.startReadAloud && ReaderContentText.isAvailable(publication)) {
                    val active = resolvedStatus == SpeechStatus.PLAYING || resolvedStatus == SpeechStatus.PAUSED
                    if (resolvedStatus == SpeechStatus.MODEL_NOT_DOWNLOADED) {
                        showTtsControls = true
                    } else if (resolvedStatus != SpeechStatus.UNAVAILABLE && !active) {
                        val from = state.liveProgress?.locatorJson
                            ?.let { ReadiumNavigatorController.locatorFromJson(it) }
                        speechController.startReading(
                            ReaderContentText.source(publication, from, viewModel.readsAuthorNotes())
                        )
                    }
                }
            }
            DebugShotEffect("reader", ready = state.liveProgress != null) { name ->
                when (name) {
                    "readercontents" -> showTocSheet = true
                    "readerfind" -> showSearchSheet = true
                    "readerdisplay" -> settingsSheet = ReaderSettingsSheet.Display
                    "readerspeech" -> settingsSheet = ReaderSettingsSheet.Speech
                    "readernote" -> {
                        val progress = state.liveProgress ?: return@DebugShotEffect
                        val locator = ReadiumNavigatorController.locatorFromJson(progress.locatorJson.orEmpty())
                            ?: return@DebugShotEffect
                        val quote = when (sections.getOrNull(progress.spineIndex)?.kind) {
                            ReaderSectionKind.PREFACE -> "A lantern marks the start of this original practice journey."
                            ReaderSectionKind.AFTERWORD -> "The lantern is put away."
                            else -> "The keeper checks the clock and records the weather."
                        }
                        viewModel.annotateSelection(locator.copy(text = Locator.Text(highlight = quote)).toJSON().toString(),
                            quote, lastHighlightColor, progress.totalProgression ?: progress.scrollFraction,
                            progress.spineIndex, withNote = true)
                    }
                    else -> Unit
                }
            }

            val progressLabel = ReaderProgressDisplay.label(state.liveProgress, sections, state.work.chapters)
            var positions by remember(publication) { mutableStateOf<List<List<Locator>>>(emptyList()) }
            val speechSeek = remember(publication, speechController, navigatorController) {
                ReaderSpeechSeekSession(
                    onStart = speechController::beginSeeking,
                    navigate = { navigatorController.go(it, animated = false) },
                    reanchor = { locator ->
                        scope.launch {
                            speechController.endSeeking(ReaderContentText.source(
                                publication, locator, viewModel.readsAuthorNotes()
                            ))
                        }
                    }
                )
            }
            fun bookmarkChapter(section: ReaderSection, editNote: Boolean = false) {
                val locator = ReadiumTocAdapter.chapterStartLocator(positions, section.href) ?: return
                val progress = ReadiumProgressAdapter.toReaderProgress(publication, locator)
                viewModel.addBookmarkAtProgress(progress, progress.locatorJson.orEmpty(), section.title, editNote)
            }
            var scrubOriginLocator by remember(publication) { mutableStateOf<Locator?>(null) }
            // READ-10 (iOS `ReadiumBook` turn attribution): an edge tap or key Readium accepts is
            // the reader's own turn; the slider, the close drag and every programmatic move are not.
            val turnAutoHide = remember(publication, navigatorController) {
                ReaderTurnAutoHide(
                    ingestionBlocked = { dismissOffsetY > 0f },
                    scrubbing = { scrubOriginLocator != null }
                ).also { navigatorController.turnAutoHide = it }
            }
            var scrubViewport by remember(publication) { mutableStateOf<ReaderViewport?>(null) }
            var scrubValue by remember(publication) { mutableStateOf<Float?>(null) }
            var lastScrubPage by remember(publication) { mutableStateOf<Int?>(null) }
            val viewport = scrubViewport ?: state.viewport
            val pageCount = viewport?.pageCount ?: 0
            val page = scrubValue?.let { ReaderProgressDisplay.scrubPage(it, pageCount) } ?: viewport?.page ?: 0
            val currentProgress = scrubValue ?: if (pageCount > 0) ReaderProgressDisplay.sliderValue(page, pageCount) else 0f
            // iOS `handleSpeechSkipForward/Back` → `goToSpineChapterStart`: count from the voice
            // while it plays, re-anchor speech, and leave the page alone. The voice moves it
            // (`onAdvance`) and the chapter haptic plays once the new chapter is heard, so a
            // skip onto a chapter with nothing to read never jumps the page there.
            val skipChapter by androidx.compose.runtime.rememberUpdatedState<(Boolean) -> Unit> { forward ->
                val origin = io.github.cidy02.kudos.reader.speech.ReaderSpeechSkip.origin(
                    followsSpeech = speechController.status.value == SpeechStatus.PLAYING,
                    speechSpineIndex = speechController.resumeLocator
                        ?.let { ReadiumProgressAdapter.spineIndex(publication, it) }?.takeIf { it >= 0 },
                    visibleSpineIndex = state.viewport?.spineIndex ?: state.liveProgress?.spineIndex,
                    visiblePage = state.viewport?.page ?: 1
                )
                val target = origin?.let {
                    io.github.cidy02.kudos.reader.speech.ReaderSpeechSkip.target(positions, it, forward)
                }
                if (target != null) {
                    speechController.beginSeeking()
                    scope.launch {
                        speechController.endSeeking(ReaderContentText.source(
                            publication, target, viewModel.readsAuthorNotes()
                        ), chapterSkip = true)
                    }
                }
            }
            // Page-follow stands aside while the reader's hand is on the page: the slider, a
            // hold-to-seek, or the drag that closes the reader (iOS `isLocatorIngestionBlocked`,
            // `speechSeekHolding`).
            val pagedReading by androidx.compose.runtime.rememberUpdatedState(!state.preferences.scroll)
            fun speechFollowBlocked() = scrubOriginLocator != null || speechSeek.isHolding || dismissOffsetY > 0f
            DisposableEffect(speechController, publication) {
                speechController.onSkipNext = { skipChapter(true) }
                speechController.onSkipPrevious = { skipChapter(false) }
                // iOS `attachReader`: the page follows the voice, the heard stretch is marked,
                // and the voice's place is saved, each only once the engine's audio is heard.
                speechController.attachReader(
                    onAdvance = { locator ->
                        if (!speechFollowBlocked()) navigatorController.goForSpeech(locator)
                    },
                    // The rest of a paragraph may be on the next page; scrolled, it is already
                    // on screen, and a seek would move it.
                    onStretch = { locator ->
                        if (pagedReading && !speechFollowBlocked()) navigatorController.goForSpeech(locator)
                    },
                    onSpokenRange = { locator -> scope.launch { navigatorController.applySpeechDecoration(locator) } },
                    onSessionEnded = { scope.launch { navigatorController.applySpeechDecoration(null) } },
                    onSavePosition = { locator ->
                        if (scrubOriginLocator == null) {
                            val placed = ReadiumProgressAdapter.resolvedPositionLocator(locator, positions.flatten())
                            viewModel.onProgress(ReadiumProgressAdapter.toReaderProgress(publication, placed))
                        }
                    },
                    onChapterSkipCommitted = { haptics.performHapticFeedback(HapticFeedbackType.LongPress) }
                )
                onDispose {
                    speechController.onSkipNext = {}
                    speechController.onSkipPrevious = {}
                    speechController.detachReader()
                }
            }
            val chapterPositions = positions.getOrNull(viewport?.spineIndex ?: -1)
            val chapterRemainingMinutes = chapterPositions?.takeIf { it.isNotEmpty() && pageCount > 0 }?.let {
                ReaderProgressDisplay.minutesForPositions(
                    ReaderProgressDisplay.chapterRemainingPositions(page, pageCount, it.size)
                )
            }
            val liveLocator = state.liveProgress?.locatorJson?.let(ReadiumNavigatorController::locatorFromJson)
            val totalPositions = positions.sumOf { it.size }
            LaunchedEffect(totalPositions, liveLocator?.locations?.position) {
                speechController.updateReadingPosition(totalPositions, liveLocator?.locations?.position)
            }
            val workRemainingMinutes = liveLocator?.locations?.position?.takeIf { positions.isNotEmpty() }?.let {
                ReaderProgressDisplay.minutesForPositions((positions.sumOf { chapter -> chapter.size } - it).coerceAtLeast(0))
            }
            val bottomLabel = if (workRemainingMinutes != null) {
                "$progressLabel · ${ReaderProgressDisplay.durationLabel(workRemainingMinutes)} left"
            } else progressLabel

            // Keep the released preview until the navigator settles, as iOS
            // does; clearing it on release snapped the thumb to an older page.
            LaunchedEffect(state.viewport) {
                if (scrubOriginLocator == null) {
                    scrubValue = null
                    lastScrubPage = null
                }
            }

            fun seekInChapter(value: Float, commit: Boolean = false) {
                if (pageCount <= 1) return
                val origin = scrubOriginLocator ?: liveLocator ?: return
                if (scrubOriginLocator == null) {
                    scrubOriginLocator = origin
                    scrubViewport = state.viewport
                    lastScrubPage = viewport?.page
                    viewModel.setScrubbing(true)
                }
                scrubValue = value
                val targetPage = ReaderProgressDisplay.scrubPage(value, pageCount)
                if (commit || targetPage != lastScrubPage) {
                    lastScrubPage = targetPage
                    haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                    val target = ReadiumProgressAdapter.chapterSeekTarget(
                        origin, ReaderProgressDisplay.sliderValue(targetPage, pageCount).toDouble()
                    )
                    scope.launch { navigatorController.scrubTo(target) }
                }
            }

            LaunchedEffect(publication) {
                viewModel.setSpineCount(publication.readingOrder.size)
                viewModel.setReadingLogSections(sections)
                positions = publication.positionsByReadingOrder()
            }

            fun annotateSelection(asNote: Boolean, onComplete: () -> Unit = {}) {
                scope.launch {
                    try {
                        val selection = navigatorController.currentSelection() ?: return@launch
                        val locator = selection.locator
                        viewModel.annotateSelection(
                            locatorString = locator.toJSON().toString(),
                            selectedText = locator.text.highlight.orEmpty(),
                            color = lastHighlightColor,
                            progression = locator.locations.totalProgression
                                ?: locator.locations.progression ?: 0.0,
                            spineIndex = state.liveProgress?.spineIndex ?: 0,
                            withNote = asNote
                        )
                        navigatorController.clearSelection()
                    } finally {
                        // Finishing the native mode earlier can erase the selected range
                        // before Readium's JavaScript selection read returns.
                        onComplete()
                    }
                }
            }

            // READ-10 (iOS `hideControlsAfterTurn`): a committed turn hides the controls, never
            // while something is open over the page or TalkBack runs, rechecked on the next frame.
            val chromeOverlayOpen = fanMenuOpen || showTocSheet || settingsSheet != null || showSearchSheet ||
                state.editingAnnotationId != null || confirmVoicePack || pronunciationTarget != null ||
                rebuildingOriginal || endCard.bookmarkComposer != null
            val currentChromeOverlayOpen by androidx.compose.runtime.rememberUpdatedState(chromeOverlayOpen)
            val accessibilityManager = remember(context) {
                context.getSystemService(android.view.accessibility.AccessibilityManager::class.java)
            }
            fun turnHidesControls() = ReaderChromeAutoHide.hidesControls(
                controlsShowing = chromeVisible,
                overlayOpen = currentChromeOverlayOpen,
                screenReaderRunning = accessibilityManager
                    ?.let { it.isEnabled && it.isTouchExplorationEnabled } == true
            )
            androidx.compose.runtime.SideEffect {
                turnAutoHide.onUserPageTurn = {
                    if (turnHidesControls()) {
                        scope.launch {
                            androidx.compose.runtime.withFrameNanos { }
                            if (turnHidesControls()) chromeVisible = false
                        }
                    }
                }
            }
            val currentViewport by androidx.compose.runtime.rememberUpdatedState(state.viewport)
            val spineCount = publication.readingOrder.size

            // READ-18 (iOS `ReaderEndState` on `ReadiumBook.endCard`): the navigator's own viewport
            // offers the end tab; only the tab, or one more forward swipe, edge tap or key, opens the
            // card. A new publication (a reopen) starts with no card, as iOS's `open` does.
            val endCardState = remember(publication) { ReaderEndState() }
            LaunchedEffect(endCardState, state.viewport, sections, spineCount) {
                val boundary = ReaderEndState.Boundary.of(state.viewport, spineCount, sections)
                if (boundary != endCardState.boundary) {
                    endCardState.arrive(boundary, scrubbing = scrubOriginLocator != null)
                }
            }
            LaunchedEffect(endCardState, allowsEndCard) { endCardState.applyAllowsCard(allowsEndCard) }
            val hasPresentedFirstPage = state.liveProgress != null
            fun hideControlsAfterEndTurn() {
                if (turnHidesControls()) {
                    scope.launch {
                        androidx.compose.runtime.withFrameNanos { }
                        if (turnHidesControls()) chromeVisible = false
                    }
                }
            }
            fun goToSpineIndex(index: Int) {
                publication.readingOrder.getOrNull(index)?.let { link -> navigatorController.go(link, animated = true) }
            }
            // iOS `handleEndInput`.
            fun handleEndInput(input: ReaderEndState.Input) {
                if (!allowsEndCard || dismissOffsetY > 0f || scrubOriginLocator != null || endCardState.boundary == null) return
                val index = endCardState.handle(input, chapterCards) ?: return
                goToSpineIndex(index)
                hideControlsAfterEndTurn()
            }
            // Read at each press (T-END3): privacy, the setting and what is open over the page are
            // the values of that moment, never of the navigator's creation.
            val liveAllowsEndCard by androidx.compose.runtime.rememberUpdatedState(allowsEndCard)
            val liveChapterCards by androidx.compose.runtime.rememberUpdatedState(chapterCards)
            val livePresented by androidx.compose.runtime.rememberUpdatedState(hasPresentedFirstPage)
            val consumeForwardTurn: () -> Boolean = {
                when (val result = ReaderEndCardKey.claim(
                    endCard = endCardState,
                    allowsCard = liveAllowsEndCard,
                    hasPresentedFirstPage = livePresented,
                    chapterCards = liveChapterCards,
                    chromeBlocks = currentChromeOverlayOpen,
                    editingSlider = scrubOriginLocator != null,
                    ingestionBlocked = dismissOffsetY > 0f
                )) {
                    ReaderEndCardKey.Result.Passed -> false
                    ReaderEndCardKey.Result.Consumed -> true
                    is ReaderEndCardKey.Result.Advanced -> {
                        goToSpineIndex(result.spineIndex)
                        hideControlsAfterEndTurn()
                        true
                    }
                }
            }
            // iOS `endSwipe`: only the swipe that opens the card is taken.
            val endSwipe: (() -> Unit)? = if (ReaderEndState.consumesForwardTurn(
                    boundary = endCardState.boundary,
                    presented = endCardState.presented,
                    chapterCards = chapterCards,
                    allowsCard = allowsEndCard,
                    hasPresentedFirstPage = hasPresentedFirstPage,
                    chromeBlocks = chromeOverlayOpen,
                    editingSlider = scrubOriginLocator != null,
                    requireUnpresented = true
                )
            ) ({ handleEndInput(ReaderEndState.Input.FORWARD) }) else null
            val presentedEnd = ReaderEndState.presentedOnScreen(endCardState.presented, allowsEndCard)
            // iOS `edgeSwipeToGoBack`: with the card up, the system Back closes it first.
            androidx.activity.compose.BackHandler(enabled = presentedEnd != null) { endCardState.dismiss() }
            val endTabHeight = with(androidx.compose.ui.platform.LocalDensity.current) {
                if (io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale()) {
                    maxOf(44.dp, (18.sp * 3).toDp())
                } else 44.dp
            }

            CompositionLocalProvider(LocalKudosTokens provides tokens) {
                androidx.compose.foundation.layout.BoxWithConstraints(
                    modifier = Modifier
                        .fillMaxSize()
                        .let { base ->
                            val ao3Id = state.endOfWork.workId
                            if (ao3Id != null) base.workCardZoomDestination(ao3Id) else base
                        }
                        .offset { IntOffset(0, dismissOffsetY.roundToInt()) }
                ) {
                    val readerHeight = maxHeight
                    // EPUB Navigator
                    ReadiumNavigatorHost(
                        // READ-18 (iOS `pageFooterHeight`): the page always ends above the end tab's
                        // strip, so arriving at a last page never moves the line that offered it.
                        // While the card is open the page is blurred behind it (iOS `.blur(3)`,
                        // 0.78 opacity) and takes no touch.
                        modifier = Modifier
                            .fillMaxSize()
                            .padding(bottom = endTabHeight)
                            .then(
                                if (presentedEnd != null) {
                                    Modifier.blur(3.dp).alpha(0.78f)
                                } else Modifier
                            ),
                        consumeForwardTurn = consumeForwardTurn,
                        endSwipe = endSwipe,
                        accessibilityHidden = presentedEnd != null,
                        publication = publication,
                        initialLocator = initialLocator,
                        preferences = epubPreferences,
                        controller = navigatorController,
                        onHighlightSelection = { complete -> annotateSelection(false, complete) },
                        onAddNoteSelection = { complete -> annotateSelection(true, complete) },
                        onFixPronunciationSelection = { complete ->
                            scope.launch {
                                try {
                                    val selection = navigatorController.currentSelection() ?: return@launch
                                    val word = io.github.cidy02.kudos.reader.speech.pronunciationSelectionWord(
                                        selection.locator.text.highlight.orEmpty())
                                    if (word.isEmpty()) return@launch
                                    val existing = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                                        runCatching { pronunciationStore.load().global[word].orEmpty() }.getOrDefault("")
                                    }
                                    pronunciationTarget = word to existing
                                    navigatorController.clearSelection()
                                } finally { complete() }
                            }
                        },
                        onHighlightTap = viewModel::openHighlight,
                        onViewportChanged = viewModel::onViewport,
                        onContentTap = {
                            if (fanMenuOpen) {
                                fanMenuOpen = false
                            } else {
                                viewModel.dismissHighlightColorBar()
                                chromeVisible = !chromeVisible
                            }
                        },
                        onLocatorChanged = { locator ->
                            viewModel.onProgress(
                                ReadiumProgressAdapter.toReaderProgress(publication, locator)
                            )
                        },
                        // A work, tag or author on AO3 opens in the app (iOS's `openAO3Link`). The
                        // router refuses anything that isn't http(s), and in the demo never
                        // launches the phone's browser, which would reach AO3.
                        onExternalLink = { url -> onOpenLink(url) },
                        fontDeclarations = state.preferences.fontDeclarations,
                        pageTurnStyle = state.preferences.pageTurn,
                        turnAutoHide = turnAutoHide,
                        canTurn = { forward ->
                            io.github.cidy02.kudos.reader.readium.readerCanTurn(currentViewport, spineCount, forward)
                        },
                        onNavigatorReady = {
                            scope.launch {
                                navigatorController.applyHighlightDecorations(state.highlights)
                            }
                        }
                    )

                    // Swipe down from the top edge to dismiss, as iOS's reader peel
                    // (ReadiumReaderView dismissableReaderCard). Only the top edge, so
                    // scroll-mode reading isn't stolen by a full-screen drag detector.
                    if (chromeVisible && !fanMenuOpen) {
                        Box(
                            modifier = Modifier
                                .align(Alignment.TopCenter)
                                .fillMaxWidth()
                                .height(72.dp)
                                .pointerInput(Unit) {
                                    detectVerticalDragGestures(
                                        onDragEnd = {
                                            if (dismissOffsetY > 180f) onBack() else dismissOffsetY = 0f
                                        },
                                        onDragCancel = { dismissOffsetY = 0f },
                                        onVerticalDrag = { change, dragAmount ->
                                            if (dragAmount > 0 || dismissOffsetY > 0) {
                                                change.consume()
                                                dismissOffsetY = (dismissOffsetY + dragAmount).coerceAtLeast(0f)
                                            }
                                        }
                                    )
                                }
                        )
                    }

                    // READ-18 (iOS `endCardBackdrop`): over the blurred page while the card is up. A tap
                    // shows or hides the controls; a downward swipe closes the card; a forward swipe
                    // goes on (the next chapter, or nothing at The End).
                    if (presentedEnd != null) {
                        val backdropDensity = androidx.compose.ui.platform.LocalDensity.current
                        val scrollingBook = state.preferences.scroll
                        Box(
                            Modifier
                                .fillMaxSize()
                                .clearAndSetSemantics { }
                                .pointerInput(endCardState) {
                                    detectTapGestures(onTap = {
                                        if (fanMenuOpen) fanMenuOpen = false else chromeVisible = !chromeVisible
                                    })
                                }
                                .pointerInput(endCardState, scrollingBook) {
                                    var dx = 0f
                                    var dy = 0f
                                    detectDragGestures(
                                        onDragStart = { dx = 0f; dy = 0f },
                                        onDragEnd = {
                                            val action = with(backdropDensity) {
                                                readerEndBackdropAction(
                                                    dx.toDp().value, dy.toDp().value,
                                                    navigatorController.isRightToLeft, scrollingBook
                                                )
                                            }
                                            when (action) {
                                                ReaderEndPanelDrag.Action.CLOSE -> endCardState.dismiss()
                                                ReaderEndPanelDrag.Action.FORWARD -> handleEndInput(ReaderEndState.Input.FORWARD)
                                                null -> Unit
                                            }
                                        },
                                        onDrag = { change, amount ->
                                            change.consume()
                                            dx += amount.x
                                            dy += amount.y
                                        }
                                    )
                                }
                        )
                    }

                    // Invisible backdrop that closes fan menu without hiding chrome
                    ReaderFanMenuDismissBackdrop(
                        isOpen = fanMenuOpen && chromeVisible,
                        onDismiss = { fanMenuOpen = false }
                    )

                    // Floating Top Bar
                    AnimatedVisibility(
                        visible = chromeVisible,
                        enter = chromeFadeIn,
                        exit = chromeFadeOut,
                        modifier = Modifier
                            .align(Alignment.TopCenter)
                            .fillMaxWidth()
                    ) {
                        ReaderChromeTopBar(
                            title = state.work.title,
                            author = state.work.author,
                            titleHidden = fanMenuOpen,
                            onClose = onBack,
                            onOpenDetails = { onOpenWorkDetail(state.work.id) }
                        )
                    }

                    // Floating Fan Menu (More button -> pills & round actions)
                    AnimatedVisibility(
                        visible = chromeVisible,
                        enter = chromeFadeIn,
                        exit = chromeFadeOut,
                        modifier = Modifier.align(Alignment.TopEnd)
                    ) {
                        val ao3Id = state.endOfWork.workId
                        val isBookmarked = readerIsBookmarked(state.bookmarks, state.liveProgress)

                        val pills = readerFanPills(
                            percent = state.liveProgress?.totalProgression?.let { (it * 100).roundToInt() },
                            searchable = ReaderSearch.isAvailable(publication),
                            ao3WorkId = ao3Id,
                            commentsChapter = sections.commentsChapter(state.liveProgress?.spineIndex),
                            onContents = { tab ->
                                tocInitialTab = tab
                                showTocSheet = true
                            },
                            onFind = { showSearchSheet = true },
                            onComments = onOpenComments,
                            onSettings = { settingsSheet = ReaderSettingsSheet.Display },
                            onRebuild = if (staleConversion) ({ rebuildingOriginal = true }) else null,
                            bookmarkCount = state.bookmarks.size + state.highlights.size
                        )

                        // Round Actions
                        val roundActions = buildList {
                            if (canShare) {
                                add(ReaderFanRoundAction(
                                    id = "share",
                                    icon = Icons.Filled.Share,
                                    accessibilityLabel = "Share",
                                    action = { viewModel.shareWork(context) }
                                ))
                            }
                            readerKudosAction(
                                ao3WorkId = ao3Id,
                                given = state.work.hasGivenKudos,
                                working = kudosWorking,
                                onKudos = viewModel::giveKudos
                            )?.let { add(it) }

                            readerOriginalAction(hasOriginal) { viewModel.openOriginal(context) }
                                ?.let { add(it) }

                            // Read Aloud
                            add(
                                readerReadAloudAction(
                                    status = speechStatus,
                                    contentAvailable = ReaderContentText.isAvailable(publication),
                                    onSettings = { settingsSheet = it },
                                    onToggle = {
                                        if (speechStatus == SpeechStatus.PLAYING || speechStatus == SpeechStatus.PAUSED) {
                                            speechController.stop()
                                            showTtsControls = false
                                        } else if (speechStatus == SpeechStatus.MODEL_NOT_DOWNLOADED) {
                                            showTtsControls = true
                                        } else {
                                            scope.launch {
                                                val from = state.liveProgress?.locatorJson
                                                    ?.let { ReadiumNavigatorController.locatorFromJson(it) }
                                                speechController.startReading(ReaderContentText.source(
                                                    publication, from, viewModel.readsAuthorNotes()
                                                ))
                                            }
                                        }
                                    }
                                )
                            )

                            // Lock Rotation
                            add(readerRotationLockAction(orientationLock))

                            // Bookmark
                            add(
                                ReaderFanRoundAction(
                                    id = "bookmark",
                                    icon = if (isBookmarked) Icons.Filled.Bookmark else Icons.Filled.BookmarkBorder,
                                    accessibilityLabel = if (isBookmarked) "Remove bookmark" else "Add bookmark",
                                    isEnabled = readerHasBookmarkPosition(state.liveProgress),
                                    isEmphasized = isBookmarked,
                                    action = {
                                        val progress = state.liveProgress ?: return@ReaderFanRoundAction
                                        haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                        viewModel.toggleBookmarkAtProgress(
                                            progress = progress,
                                            locatorString = progress.locatorJson.orEmpty(),
                                            chapterTitle = progressLabel
                                        )
                                    }
                                )
                            )
                        }

                        ReaderFanMenu(
                            isOpen = fanMenuOpen,
                            onOpenChange = { fanMenuOpen = it },
                            pills = pills,
                            roundActions = roundActions
                        )
                    }

                    // The colour bar clears the position card without a fixed-height offset (iOS).
                    Column(
                        Modifier.align(Alignment.BottomCenter).fillMaxWidth(),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        state.highlights.firstOrNull { it.id == state.colorBarAnnotationId }?.let { annotation ->
                            ReaderHighlightColorBar(
                                selectedRaw = annotation.colorRaw,
                                onSelect = { color ->
                                    rememberHighlightColor(color)
                                    viewModel.recolorHighlight(annotation.id, color)
                                    viewModel.dismissHighlightColorBar()
                                },
                                onDismiss = viewModel::dismissHighlightColorBar,
                                modifier = Modifier.padding(bottom = if (chromeVisible) 0.dp else 8.dp)
                            )
                        }

                        val downloadProgress by speechController.downloadProgress.collectAsState()
                        val showsMiniPlayer = speechStatus == SpeechStatus.PLAYING ||
                            speechStatus == SpeechStatus.PAUSED ||
                            (showTtsControls && speechStatus == SpeechStatus.MODEL_NOT_DOWNLOADED)
                        // READ-18 (iOS `bottomChromeLayer`): with the card open, one panel holds the
                        // card and, while the controls show, the merged position controls; otherwise
                        // the position bar, and under it the end tab at a boundary.
                        val ao3Id = state.endOfWork.workId
                        val copyBehind = !state.work.isComplete && ReaderChapterEndFacts.isCopyBehind(
                            state.work.postedChapterCount, sections.storyChapterCount
                        )
                        val endKindOf: (ReaderEndState.Boundary) -> ReaderEndState.Kind = { end ->
                            end.kind(state.work.isComplete, copyBehind = end == ReaderEndState.Boundary.Publication && copyBehind)
                        }
                        fun onSeekReleased() {
                            scrubValue?.let { seekInChapter(it, commit = true) }
                            scrubOriginLocator = null
                            scrubViewport = null
                            viewModel.setScrubbing(false)
                            // iOS `book.endCard.settle()` on release: a card the scrub left behind closes.
                            endCardState.settle()
                        }
                        if (presentedEnd != null) {
                            val chapterEnd = (presentedEnd as? ReaderEndState.Boundary.Chapter)?.end
                                ?.takeIf { it.nextSpineIndex in sections.indices }
                            val chapterNote = chapterEnd?.let { rememberChapterEndNote(publication, it.spineIndex) }
                            val chapterContent = chapterEnd?.let { end ->
                                val storyCount = sections.storyChapterCount
                                ReaderEndCardChapter(
                                    end = end,
                                    facts = ReaderChapterEndFacts.footer(
                                        chapter = end.storyChapter,
                                        totalChapters = io.github.cidy02.kudos.ui.components.ChapterBarModel
                                            .totalChapterCount(state.work.chapters)
                                            ?: storyCount.takeIf { state.work.isComplete },
                                        postedChapters = state.work.postedChapterCount
                                    ),
                                    nextTitle = ReaderChapterEndFacts.nextChapterTitle(
                                        end.nextStoryChapter, sections[end.nextSpineIndex].title
                                    ),
                                    nextTime = ReaderChapterEndFacts.nextChapterTime(
                                        chapterWordCounts = ReaderChapterEndFacts.chapterWordCounts(state.work.chapterWordCountsJSON),
                                        storyChapterTotal = storyCount,
                                        nextStoryChapter = end.nextStoryChapter
                                    ),
                                    note = chapterNote
                                )
                            }
                            val pageBookmarked = readerIsBookmarked(state.bookmarks, state.liveProgress)
                            val kind = endKindOf(presentedEnd)
                            val gap = if (io.github.cidy02.kudos.ui.subject.isAccessibilityFontScale()) 0.dp else 28.dp
                            val top = if (chromeVisible) 96.dp else 16.dp
                            // Under the panel: the free strip (and its spacing), and Read Aloud's bar.
                            val belowPanel = endTabHeight + 10.dp + if (showsMiniPlayer) 82.dp else 0.dp
                            ReaderEndPanel(
                                heading = kind.heading,
                                showsControls = chromeVisible,
                                maxHeight = readerHeight - top - belowPanel - gap,
                                rightToLeft = navigatorController.isRightToLeft,
                                scrolling = state.preferences.scroll,
                                onClose = { endCardState.dismiss() },
                                onToggleControls = { chromeVisible = !chromeVisible },
                                onForward = { handleEndInput(ReaderEndState.Input.FORWARD) },
                                modifier = Modifier.padding(start = 16.dp, end = 16.dp, top = 8.dp),
                                card = {
                                    ReaderEndCard(
                                        title = state.work.title,
                                        isComplete = state.work.isComplete,
                                        log = endCard.log,
                                        isFinished = state.finished,
                                        showsAO3Actions = ao3Id != null,
                                        kudosGiven = state.work.hasGivenKudos,
                                        kudosEnabled = !kudosWorking && !state.work.hasGivenKudos,
                                        isBookmarked = if (ao3Id != null) viewModel.isBookmarkedOnAO3(endCard) else pageBookmarked,
                                        bookmarkEnabled = if (ao3Id != null) !endCard.ao3Working
                                            else readerHasBookmarkPosition(state.liveProgress),
                                        // iOS: Up next only at the publication's end, and only a work
                                        // the same privacy gate would name.
                                        upNext = endCard.upNext?.takeIf {
                                            chapterContent == null &&
                                                ReaderEndState.allowsQueuedWork(it.nextWork, settings.privacy, reveals)
                                        },
                                        latestChapterLine = if (state.work.isComplete || chapterContent != null) null
                                            else ReaderChapterEndFacts.latestChapterLine(
                                                postedChapters = state.work.postedChapterCount,
                                                totalChapters = io.github.cidy02.kudos.ui.components.ChapterBarModel
                                                    .totalChapterCount(state.work.chapters),
                                                updated = state.work.dateUpdated,
                                                copyBehind = copyBehind
                                            ),
                                        copyBehind = chapterContent == null && copyBehind,
                                        offersSubscribe = !state.work.isComplete,
                                        isSubscribed = viewModel.knownSubscribed(endCard) == true,
                                        subscribeEnabled = !endCard.ao3Working,
                                        // Each write is one tap, through the reader's existing single-shot
                                        // paths, and only while privacy still allows the card.
                                        onSubscribe = {
                                            if (liveAllowsEndCard && ao3Id != null && viewModel.knownSubscribed() != true) {
                                                viewModel.toggleSubscribeFromEndCard()
                                            }
                                        },
                                        onKudos = { if (liveAllowsEndCard && ao3Id != null) viewModel.giveKudos() },
                                        onComment = {
                                            if (liveAllowsEndCard && ao3Id != null) {
                                                onOpenComments(ao3Id, chapterContent?.end?.storyChapter
                                                    ?: sections.commentsChapter(state.liveProgress?.spineIndex))
                                            }
                                        },
                                        onBookmark = {
                                            if (!liveAllowsEndCard) return@ReaderEndCard
                                            if (ao3Id != null) {
                                                viewModel.startBookmarkFromEndCard()
                                            } else {
                                                val progress = state.liveProgress ?: return@ReaderEndCard
                                                haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                                viewModel.toggleBookmarkAtProgress(
                                                    progress = progress,
                                                    locatorString = progress.locatorJson.orEmpty(),
                                                    chapterTitle = progressLabel
                                                )
                                            }
                                        },
                                        onStartNextWork = { next ->
                                            if (liveAllowsEndCard && !next.isDeleted &&
                                                ReaderEndState.allowsQueuedWork(next, settings.privacy, reveals)
                                            ) onOpenWork(next.id)
                                        },
                                        chapter = chapterContent,
                                        onNextChapter = { index ->
                                            if (chapterEnd?.nextSpineIndex == index && endCardState.presented == presentedEnd) {
                                                handleEndInput(ReaderEndState.Input.FORWARD)
                                            }
                                        }
                                    )
                                },
                                controls = {
                                    ReaderPositionCard(
                                        page = page,
                                        pageCount = pageCount,
                                        chapterRemainingMinutes = chapterRemainingMinutes,
                                        workLine = "",
                                        sliderValue = currentProgress,
                                        sliderEnabled = pageCount > 1 && liveLocator != null,
                                        onSeek = { seekInChapter(it) },
                                        onSeekEnd = { onSeekReleased() },
                                        merged = kind,
                                        // iOS merged strip: Contents leading, Read Aloud trailing; the
                                        // page bookmark is left out (the card has Bookmark).
                                        mergedLeading = {
                                            androidx.compose.material3.IconButton(onClick = {
                                                tocInitialTab = 0
                                                showTocSheet = true
                                            }) {
                                                Icon(Icons.AutoMirrored.Outlined.MenuBook, contentDescription = "Contents", tint = tokens.accentInk)
                                            }
                                        },
                                        mergedTrailing = {
                                            if (ReaderContentText.isAvailable(publication)) {
                                                androidx.compose.material3.IconButton(onClick = {
                                                    if (speechStatus == SpeechStatus.PLAYING || speechStatus == SpeechStatus.PAUSED) {
                                                        speechController.stop()
                                                        showTtsControls = false
                                                    } else if (speechStatus == SpeechStatus.MODEL_NOT_DOWNLOADED) {
                                                        showTtsControls = true
                                                    } else if (speechStatus != SpeechStatus.UNAVAILABLE) {
                                                        scope.launch {
                                                            val from = state.liveProgress?.locatorJson
                                                                ?.let { ReadiumNavigatorController.locatorFromJson(it) }
                                                            speechController.startReading(ReaderContentText.source(
                                                                publication, from, viewModel.readsAuthorNotes()
                                                            ))
                                                        }
                                                    }
                                                }) {
                                                    Icon(
                                                        Icons.AutoMirrored.Filled.VolumeUp,
                                                        contentDescription = "Read aloud",
                                                        tint = tokens.accentInk
                                                    )
                                                }
                                            }
                                        }
                                    )
                                }
                            )
                        }
                        // Chrome down + speech: the same transport in its own surface, without progress.
                        // With the end card up, speech keeps its transport below the card (iOS keeps
                        // Read Aloud's bar under the end card's stack).
                        AnimatedVisibility(
                            visible = (chromeVisible && presentedEnd == null) || showsMiniPlayer,
                            enter = chromeFadeIn,
                            exit = chromeFadeOut,
                            modifier = Modifier.fillMaxWidth()
                        ) {
                            ReaderPositionCard(
                                page = page,
                                pageCount = pageCount,
                                chapterRemainingMinutes = chapterRemainingMinutes,
                                workLine = bottomLabel,
                                sliderValue = currentProgress,
                                sliderEnabled = pageCount > 1 && liveLocator != null,
                                onSeek = { seekInChapter(it) },
                                onSeekEnd = { onSeekReleased() },
                                showsMiniPlayer = showsMiniPlayer,
                                showsPosition = chromeVisible && presentedEnd == null,
                                onPlayerBackgroundTap = if (chromeVisible) null else ({ chromeVisible = true }),
                                speechStatus = speechStatus,
                                speechDownloadProgress = downloadProgress,
                                spokenText = spokenText,
                                onPlay = {
                                    if (speechStatus == SpeechStatus.PAUSED) {
                                        speechController.resume()
                                    } else {
                                        scope.launch {
                                            val from = state.liveProgress?.locatorJson
                                                ?.let { ReadiumNavigatorController.locatorFromJson(it) }
                                            speechController.startReading(ReaderContentText.source(
                                                publication, from, viewModel.readsAuthorNotes()
                                            ).withFallback(buildList {
                                                if (state.work.title.isNotBlank()) add(state.work.title)
                                                tocEntries.forEach { if (it.title.isNotBlank()) add(it.title) }
                                            }.ifEmpty { listOf(state.work.title.ifBlank { "No text available." }) }))
                                        }
                                    }
                                },
                                onPause = { speechController.pause() },
                                onStopSpeech = {
                                    speechController.stop()
                                    showTtsControls = false
                                },
                                onSkipNext = { speechController.skipForward() },
                                onSkipPrevious = { speechController.skipBackward() },
                                onSeekSpeech = { delta ->
                                    if (speechSeek.step(positions, page, pageCount, delta)) {
                                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                                    }
                                },
                                onSpeechSeekStart = {
                                    speechSeek.begin(navigatorController.currentLocator ?: liveLocator ?: initialLocator)
                                },
                                onSpeechSeekEnd = speechSeek::end,
                                onDownloadVoiceModel = { confirmVoicePack = true }
                            )
                        }
                        // READ-18 (iOS `ReaderEndTab`): in the strip the page leaves free, whether the
                        // controls show or not, never while the card is open or privacy covers it.
                        val tabBoundary = endCardState.boundary
                        Box(Modifier.fillMaxWidth().height(endTabHeight), contentAlignment = Alignment.Center) {
                            if (tabBoundary != null && ReaderEndState.showsTab(tabBoundary, presentedEnd, hasPresentedFirstPage, allowsEndCard)) {
                                ReaderEndTab(
                                    heading = endKindOf(tabBoundary).heading,
                                    onOpen = { handleEndInput(ReaderEndState.Input.TAB) }
                                )
                            }
                        }
                    }

                    // Toast message
                    writeMessage?.let { message ->
                        Snackbar(
                            modifier = Modifier
                                .align(Alignment.BottomCenter)
                                .padding(16.dp)
                                .navigationBarsPadding(),
                            action = {
                                TextButton(onClick = viewModel::clearWriteMessage) {
                                    Text("OK")
                                }
                            }
                        ) { Text(message) }
                    }
                }
            }

            // Sheets & Dialogs
            // READ-9: the end card's Bookmark opens AO3's bookmark form over the reader (iOS
            // `ReaderEndCard` -> `AO3BookmarkForm`). It saves to AO3 only on Save.
            endCard.bookmarkComposer?.takeIf { it.ready }?.let { composer ->
                io.github.cidy02.kudos.works.detail.WorkDetailBookmarkForm(
                    input = composer.input,
                    isEdit = composer.isEdit,
                    working = composer.saving,
                    error = composer.error,
                    onChange = viewModel::updateBookmarkInput,
                    onSave = viewModel::saveBookmarkFromEndCard,
                    onClose = viewModel::closeBookmarkComposer,
                    registerShellChrome = false
                )
            }
            if (showSearchSheet) {
                val currentLocator = state.liveProgress?.locatorJson
                    ?.let(ReadiumNavigatorController::locatorFromJson) ?: initialLocator
                // Match the live href against sections, exactly as grouping does.
                // A position-list index can drift when a spine item has no positions.
                val currentSpineIndex = readerSectionSpineIndex(currentLocator, sections)
                ReaderSearchSheet(
                    publication = publication,
                    sections = sections,
                    currentSpineIndex = currentSpineIndex,
                    tokens = tokens,
                    onDismiss = { showSearchSheet = false },
                    onSelectHit = { hit -> navigatorController.go(hit.locator, animated = true) },
                    onBookmarkHit = { hit ->
                        val locator = ReadiumProgressAdapter.resolvedPositionLocator(hit.locator, positions.flatten())
                        val key = ReaderSectionBuilder.hrefKey(locator.href.toString())
                        val section = sections.firstOrNull { ReaderSectionBuilder.hrefKey(it.href) == key }
                        val progress = ReadiumProgressAdapter.toReaderProgress(publication, locator)
                            .copy(spineIndex = section?.spineIndex ?: 0)
                        viewModel.addBookmarkAtProgress(
                            progress = progress,
                            locatorString = progress.locatorJson.orEmpty(),
                            chapterTitle = section?.title ?: hit.chapterTitle
                        )
                    }
                )
            }

            (state.highlights + state.bookmarks).firstOrNull { it.id == state.editingAnnotationId }?.let { annotation ->
                // A swatch writes straight to the highlight so the page shows it at once.
                // Cancel takes that back (audit A12-6). Dismissing the sheet keeps the colour
                // and a typed note, as iOS's swipe does (3dz): only Cancel throws work away.
                val colourOnOpen = remember(annotation.id) { annotation.colorRaw }
                val cancelNote = {
                    if (annotation.colorRaw != colourOnOpen) viewModel.restoreHighlightColor(annotation.id, colourOnOpen)
                    viewModel.closeNoteEditor()
                }
                ModalBottomSheet(
                    onDismissRequest = { viewModel.closeNoteEditor() },
                    sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
                    containerColor = tokens.background,
                    contentColor = tokens.primaryInk,
                    dragHandle = { BottomSheetDefaults.DragHandle(color = tokens.secondaryInk) }
                ) {
                    SheetSystemBars(tokens)
                    CompositionLocalProvider(LocalKudosTokens provides tokens) {
                        ReaderNoteEditor(
                            annotation = annotation,
                            onCancel = cancelNote,
                            onDone = { note ->
                                viewModel.updateNote(annotation.id, note)
                                viewModel.closeNoteEditor()
                            },
                            onColorChange = { color -> rememberHighlightColor(color); viewModel.recolorHighlight(annotation.id, color) },
                            onKeep = { note -> viewModel.updateNote(annotation.id, note) },
                            onDelete = {
                                viewModel.closeNoteEditor()
                                viewModel.deleteAnnotation(annotation.id)
                            }
                        )
                    }
                }
            }

            if (showTocSheet) {
                val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = false)
                // The reader's theme, as its other sheets. Left to itself the sheet took
                // Material's own lavender and its rows the app's colours.
                ModalBottomSheet(
                    onDismissRequest = { showTocSheet = false },
                    sheetState = sheetState,
                    containerColor = tokens.background,
                    contentColor = tokens.primaryInk,
                    dragHandle = { BottomSheetDefaults.DragHandle(color = tokens.secondaryInk) }
                ) {
                    SheetSystemBars(tokens)
                    CompositionLocalProvider(LocalKudosTokens provides tokens) {
                        val contentsLocator = state.liveProgress?.locatorJson
                            ?.let(ReadiumNavigatorController::locatorFromJson)
                        val contentsWorkRemaining = contentsLocator?.locations?.position
                            ?.takeIf { positions.isNotEmpty() }
                            ?.let { (positions.sumOf { chapter -> chapter.size } - it).coerceAtLeast(0) }
                        ReaderContentsSheet(
                            sections = sections,
                            bookmarks = state.bookmarks,
                            highlights = state.highlights,
                            initialTab = tocInitialTab,
                            title = state.work.title,
                            // iOS `currentSpineIndex ?? work.lastSpineIndex`, matched by href as Find does.
                            currentSpineIndex = readerSectionSpineIndex(contentsLocator ?: initialLocator, sections)
                                ?: state.liveProgress?.spineIndex ?: state.work.lastSpineIndex,
                            currentChapterProgression = contentsLocator?.locations?.progression
                                ?: state.work.lastScrollFraction.takeIf { it > 0 } ?: 0.0,
                            storyChapterWords = chapterLengths?.words,
                            progressLabel = ReaderProgressDisplay.percent(state.liveProgress)
                                ?.let { ReaderContentsLabels.progress(it, contentsWorkRemaining) },
                            onSelectSection = { section ->
                                // iOS `go(toSpineIndex:)`: the spine item's own link.
                                publication.readingOrder.getOrNull(section.spineIndex)?.let { link ->
                                    navigatorController.go(link, animated = true)
                                }
                                scope.launch {
                                    sheetState.hide()
                                    showTocSheet = false
                                }
                            },
                            onSelectAnnotation = { annotation ->
                                val locator = ReadiumNavigatorController.locatorFromJson(
                                    annotation.locatorString
                                )
                                if (locator != null) {
                                    navigatorController.go(locator, animated = true)
                                }
                                scope.launch {
                                    sheetState.hide()
                                    showTocSheet = false
                                    viewModel.openHighlight(annotation.id)
                                }
                            },
                            onDeleteAnnotation = { annotation ->
                                viewModel.deleteAnnotation(annotation.id)
                            },
                            onBookmarkSection = { bookmarkChapter(it) },
                            onAddNoteToSection = { section ->
                                scope.launch {
                                    sheetState.hide()
                                    showTocSheet = false
                                    bookmarkChapter(section, editNote = true)
                                }
                            },
                            onDone = {
                                scope.launch {
                                    sheetState.hide()
                                    showTocSheet = false
                                }
                            },
                            startPercent = { section ->
                                ReadiumTocAdapter.chapterStartLocator(positions, section.href)
                                    ?.locations?.totalProgression?.let { (it * 100).roundToInt() }
                            }
                        )
                    }
                }
            }

            if (settingsSheet == ReaderSettingsSheet.Speech) {
                CompositionLocalProvider(LocalKudosTokens provides tokens) {
                    ReaderSpeechSettingsSheet(
                        repository = settingsRepository ?: viewModel.readerSettingsRepository,
                        onDismiss = { speech ->
                            speechController.configure(speech.applyTo(state.preferences), state.work.title)
                            if (speechStatus == SpeechStatus.PLAYING) {
                                viewModel.setListeningMode(
                                    ReaderSpeechPreferences.clampRate(speech.rate).toDouble()
                                )
                            }
                            settingsSheet = null
                        }
                    )
                }
            }

            if (settingsSheet == ReaderSettingsSheet.Display) {
                val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
                // The sheet takes the reader's theme, as iOS's does, not the app's.
                ModalBottomSheet(
                    onDismissRequest = { settingsSheet = null },
                    sheetState = sheetState,
                    containerColor = tokens.background
                ) {
                    SheetSystemBars(tokens)
                    CompositionLocalProvider(
                        LocalKudosTokens provides tokens,
                        LocalSubjectPalette provides tokens.scopePalette,
                        LocalContentColor provides tokens.primaryInk
                    ) {
                        ReaderDisplaySheet(
                            preferences = state.preferences,
                            settingsRepository = settingsRepository ?: viewModel.readerSettingsRepository,
                            customFontRepository = customFontRepository,
                            keepScreenAwake = keepScreenAwake,
                            cardAtChapterEnds = settings.reader.cardAtChapterEnds,
                            onCardAtChapterEndsChange = viewModel::setCardAtChapterEnds,
                            onDone = { settingsSheet = null },
                            onFontSizeChange = viewModel::setFontSizePercent,
                            onThemeChange = viewModel::setColorTheme,
                            onScrollModeChange = viewModel::setScrollMode,
                            onTwoPageChange = viewModel::setTwoPage,
                            onKeepScreenAwakeChange = viewModel::setKeepScreenAwake,
                            onFontFamilyChange = viewModel::setFontFamily,
                            onPageTurnChange = viewModel::setPageTurn
                        )
                    }
                }
            }
        }
    }
}

/**
 * iOS `ReaderOptionsForm`, titled "Display & Themes": Appearance, Text Size, Reading, Read Aloud,
 * Font, in that order. Every control writes through the reader's view model to the same settings
 * the Settings pages write, and the open book follows at once.
 */
@Composable
internal fun ReaderDisplaySheet(
    preferences: ReaderPreferences,
    settingsRepository: io.github.cidy02.kudos.data.preferences.SettingsRepository,
    customFontRepository: io.github.cidy02.kudos.files.CustomFontRepository? = null,
    keepScreenAwake: Boolean,
    cardAtChapterEnds: Boolean = ReaderEndState.DEFAULT_ENABLED,
    onCardAtChapterEndsChange: (Boolean) -> Unit = {},
    onDone: () -> Unit = {},
    onFontSizeChange: (Int) -> Unit,
    onThemeChange: (ReaderColorTheme) -> Unit,
    onScrollModeChange: (Boolean) -> Unit = {},
    onTwoPageChange: (Boolean) -> Unit = {},
    onKeepScreenAwakeChange: (Boolean) -> Unit = {},
    onFontFamilyChange: (String?) -> Unit = {},
    onPageTurnChange: (io.github.cidy02.kudos.core.model.ReaderPageTurnStyle) -> Unit = {},
    listeningContent: @Composable (@Composable (@Composable () -> Unit) -> Unit) -> Unit = { frame ->
        io.github.cidy02.kudos.settings.SettingsListeningContent(settingsRepository, frame)
    }
) {
    var showCustomizeTheme by remember { mutableStateOf(false) }
    if (showCustomizeTheme) {
        CustomizeThemeSheet(settingsRepository, customFontRepository, onDismiss = { showCustomizeTheme = false })
    }
    val tokens = LocalKudosTokens.current
    val controlInk = tokens.accentInk
    val twoPage = !preferences.scroll && preferences.columnCount >= 2
    // iOS offers the two-page spread on iPad and Mac, never on a phone. It also shows here while
    // it is on, so a phone that has it on can turn it off.
    val wide = LocalConfiguration.current.screenWidthDp >= 600
    // The stored id, as iOS writes it: the page's family ("serif") no longer names the row once
    // the settings flow has mapped it (READ-14).
    val storedSettings by settingsRepository.settings.collectAsState(initial = null)
    val currentFontId = storedSettings?.reader?.readerFontId ?: preferences.fontFamily ?: "system"
    CompositionLocalProvider(LocalSettingsFormGround provides (tokens.theme != ReaderTheme.Light)) {
    listeningContent { speechContent ->
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .navigationBarsPadding()
                .padding(bottom = 24.dp)
        ) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = SubjectMetrics.accountGutter),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Text(
                    text = "Display & Themes",
                    color = tokens.primaryInk,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f)
                )
                ToolbarCircleButton(onClick = onDone, accessibilityName = "Done") {
                    // Use the actual reader tint, including Sepia's fixed warm brown.
                    Icon(Icons.Filled.Check, contentDescription = null, tint = controlInk)
                }
            }

            SettingsGroupLabel("Appearance", Modifier.padding(top = 14.dp))
            SettingsPanel {
                CompositionLocalProvider(LocalSettingsFormGround provides true) {
                    SubjectSegmentedControl(
                        options = ReaderColorTheme.entries,
                        selected = preferences.theme,
                        onSelect = onThemeChange,
                        title = { if (it == ReaderColorTheme.Oled) "OLED" else it.name },
                        contentDescription = "Theme",
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp)
                    )
                }
                SubjectRowSeparator()
                SettingsActionRow(
                    label = "Customize Theme…",
                    tint = controlInk,
                    icon = Icons.Outlined.Tune,
                    onClick = { showCustomizeTheme = true }
                )
            }

            SettingsGroupLabel("Text Size", Modifier.padding(top = 22.dp))
            SettingsPanel {
                TextSizeSlider(
                    value = preferences.fontSizePercent.toFloat(),
                    valueRange = ReaderSettingsMapper.MIN_FONT_PERCENT.toFloat()..
                        ReaderSettingsMapper.MAX_FONT_PERCENT.toFloat(),
                    steps = 19,
                    unit = "%",
                    onValueChange = { onFontSizeChange(it.toInt()) },
                    onValueChangeFinished = { onFontSizeChange(it.toInt()) }
                )
            }

            SettingsSection(
                label = "Reading",
                // iOS `readingSectionFooter`: the spread line, then "Page Turn applies in Paged mode."
                footnote = (if (wide) {
                    "On a wide screen, Paged mode can show two pages side by side."
                } else {
                    "Choose whether you turn pages or scroll while reading."
                }) + " " + io.github.cidy02.kudos.settings.PAGE_TURN_FOOTNOTE
            ) {
                SubjectFormRow(
                    "Layout",
                    leadingIcon = Icons.AutoMirrored.Outlined.MenuBook,
                    modifier = Modifier.clearAndSetSemantics {}
                )
                CompositionLocalProvider(LocalSettingsFormGround provides true) {
                    SubjectSegmentedControl(
                        options = listOf(true, false),
                        selected = preferences.scroll,
                        onSelect = onScrollModeChange,
                        title = { scroll -> if (scroll) "Scrolled" else "Paged" },
                        contentDescription = "Layout",
                        modifier = Modifier.padding(horizontal = 10.dp, vertical = 10.dp)
                    )
                }
                // READ-10: iOS `ReaderLayoutSection`'s Page Turn, under Layout.
                SubjectRowSeparator()
                io.github.cidy02.kudos.settings.ReaderPageTurnRow(
                    selected = preferences.pageTurn,
                    paged = !preferences.scroll,
                    onSelect = onPageTurnChange,
                    leadingIcon = Icons.Outlined.SwapHoriz
                )
                // READ-18: iOS `ReaderLayoutSection`'s "Card at chapter ends", under Page Turn.
                SubjectRowSeparator()
                io.github.cidy02.kudos.settings.ReaderChapterCardsRow(
                    checked = cardAtChapterEnds,
                    onCheckedChange = onCardAtChapterEndsChange,
                    leadingIcon = Icons.Outlined.ViewAgenda
                )
                if (wide || twoPage) {
                    SubjectRowSeparator()
                    SubjectFormRow(
                        "Two-page spread",
                        leadingIcon = Icons.Outlined.ViewColumn,
                        trailing = {
                            SubjectToggle(
                                checked = twoPage,
                                onCheckedChange = onTwoPageChange,
                                enabled = !preferences.scroll, contentDescription = "Two-page spread"
                            )
                        }
                    )
                }
                SubjectRowSeparator()
                SubjectFormRow(
                    "Keep screen awake",
                    leadingIcon = Icons.Outlined.LightMode,
                    trailing = { SubjectToggle(checked = keepScreenAwake, onCheckedChange = onKeepScreenAwakeChange, contentDescription = "Keep screen awake") }
                )
            }

            speechContent()

            if (customFontRepository != null) {
                io.github.cidy02.kudos.settings.ReaderFontSection(currentFontId, customFontRepository) { id ->
                    onFontFamilyChange(if (id == "system") null else id)
                }
            } else {
                SettingsGroupLabel("Font", Modifier.padding(top = 22.dp))
                SettingsPanel {
                    ReaderFontCatalog.builtIns.forEachIndexed { index, option ->
                        if (index > 0) SubjectRowSeparator()
                        SubjectFormRow(
                            label = option.name,
                            onClick = {
                                val id = option.idToStore(currentFontId)
                                onFontFamilyChange(if (id == "system") null else id)
                            },
                            trailing = {
                                if (option.isChosen(currentFontId)) {
                                    Icon(Icons.Filled.Check, contentDescription = "Selected", tint = tokens.accentInk)
                                }
                            }
                        )
                    }
                }
                io.github.cidy02.kudos.settings.ReaderFontsFootnote()
            }
        }
    }
    }
}

/** iOS `ReaderChromeAutoHide.fade`: every show and hide of the controls, `easeInOut` over 0.25 s. */
private val chromeFadeEasing = CubicBezierEasing(0.42f, 0f, 0.58f, 1f)
private val chromeFadeIn = fadeIn(tween(ReaderChromeAutoHide.FADE_MILLIS, easing = chromeFadeEasing))
private val chromeFadeOut = fadeOut(tween(ReaderChromeAutoHide.FADE_MILLIS, easing = chromeFadeEasing))

/**
 * The failed-to-open view with its recovery (iOS `ReadiumReaderView.failedToOpenView`). Whether an
 * original exists is read each time the view shows, as iOS reads `WorkReconversion.candidate`.
 */
@Composable
private fun ReaderOpenFailure(
    viewModel: ReaderViewModel,
    error: ReaderError,
    onClose: () -> Unit,
    onRemoveOfflineCopy: (() -> Unit)?,
    pageTokens: KudosTokens? = null
) {
    val recovery by viewModel.openFailureRecovery.collectAsState()
    LaunchedEffect(viewModel, error) { viewModel.refreshOpenFailureRecovery() }
    ReaderOpenFailureView(
        error = error,
        recovery = recovery,
        onClose = onClose,
        onRebuild = viewModel::rebuildFromOriginalAfterOpenFailure,
        onRemoveOfflineCopy = onRemoveOfflineCopy,
        pageTokens = pageTokens
    )
}

internal fun readerChromeTokens(
    theme: ReaderColorTheme,
    settings: io.github.cidy02.kudos.core.model.KudosSettings,
    fallbackAccent: androidx.compose.ui.graphics.Color = ActiveAppAccent.value
): KudosTokens {
    val page = theme.pageColors(settings.reader.readerCustomPaperHex)
    val readerTheme = if (page.isCustom) {
        if (page.background.luminance() > 0.179f) ReaderTheme.Light else ReaderTheme.Dark
    } else when (theme) {
        ReaderColorTheme.Light -> ReaderTheme.Light
        ReaderColorTheme.Sepia -> ReaderTheme.Sepia
        ReaderColorTheme.Dark -> ReaderTheme.Dark
        ReaderColorTheme.Oled -> ReaderTheme.Oled
    }
    val userAccent = settings.app.chosenAccentColorHex?.let(::parseAccentColor) ?: fallbackAccent
    return KudosTokens.of(readerTheme, userAccent)
}

/**
 * The [ReaderSection] spine index of [locator], matched by href as Find in Work's grouping
 * does: a position-list index can drift when a spine item has no positions (iOS
 * `ReadiumReaderView.currentSpineIndex`).
 */
internal fun readerSectionSpineIndex(locator: Locator?, sections: List<ReaderSection>): Int? {
    val key = ReaderSectionBuilder.hrefKey(locator?.href?.toString() ?: return null)
    return sections.firstOrNull { ReaderSectionBuilder.hrefKey(it.href) == key }?.spineIndex
}

/** READ-18 fix round 1: Read Aloud is reading from (or paused in) the publication it started on. */
internal fun speechHoldsPublication(status: SpeechStatus): Boolean =
    status == SpeechStatus.PLAYING || status == SpeechStatus.PAUSED
