package io.github.cidy02.kudos.app

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.material3.MaterialTheme
import io.github.cidy02.kudos.onboarding.FirstRunState
import io.github.cidy02.kudos.onboarding.firstRunDemoScreen
import io.github.cidy02.kudos.onboarding.FirstRunDemoDestination
import io.github.cidy02.kudos.support.ChangelogEntry
import io.github.cidy02.kudos.support.WhatsNewSheet
import io.github.cidy02.kudos.network.ao3.DemoNetwork
import io.github.cidy02.kudos.BuildConfig
import io.github.cidy02.kudos.core.model.AppThemeSetting
import io.github.cidy02.kudos.ui.subject.DebugDestination
import io.github.cidy02.kudos.ui.subject.DebugRoutes
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.onboarding.WelcomeScreen
import io.github.cidy02.kudos.onboarding.SyncFolderOnboardingScreen
import io.github.cidy02.kudos.support.ShakeToReportEffect
import io.github.cidy02.kudos.support.captureScreen
import io.github.cidy02.kudos.account.BugReportScreen
import io.github.cidy02.kudos.ui.theme.KudosTheme
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch

// Settings' persisted 4-option app theme and the quick-toggle palette icon in
// MainScaffold both need to read and write the *same* value — previously the
// icon only mutated local Compose state (reset on every process start) and the
// Settings picker wrote a DataStore key nothing ever read back.
private fun AppThemeSetting.toThemeMode(): KudosThemeMode = when (this) {
    AppThemeSetting.System -> KudosThemeMode.System
    AppThemeSetting.Light -> KudosThemeMode.Light
    AppThemeSetting.Dark -> KudosThemeMode.Dark
    AppThemeSetting.Oled -> KudosThemeMode.Oled
    AppThemeSetting.Sepia -> KudosThemeMode.Sepia
}

internal fun KudosThemeMode.toAppTheme(): AppThemeSetting = when (this) {
    KudosThemeMode.System -> AppThemeSetting.System
    KudosThemeMode.Light -> AppThemeSetting.Light
    KudosThemeMode.Dark -> AppThemeSetting.Dark
    KudosThemeMode.Oled -> AppThemeSetting.Oled
    KudosThemeMode.Sepia -> AppThemeSetting.Sepia
}

/**
 * Reads each shared/opened URI and hands it to [io.github.cidy02.kudos.works.WorkImporter],
 * returning what became of each file. Failures are per-file so one bad attachment doesn't sink the
 * rest of a multi-file share.
 */
/**
 * The import step of one window's pass: each confirmed file is read and imported in turn, and the
 * window's own progress text says which.
 *
 * Fix round 3 (review N6): [read] (another app's content provider, with no time bound) runs
 * outside [io.github.cidy02.kudos.works.ExternalFileImport.exclusive], so a provider that stalls
 * stops only this window's pass. The process-wide lock is held only around [importFile], the
 * importer's identity check and write, so two windows importing the same file still make one
 * work: the second finds the first and reads "Already in Your Library".
 */
internal suspend fun importExternalFiles(
    selections: List<io.github.cidy02.kudos.works.SelectedDocumentImport>,
    window: Any,
    read: suspend (android.net.Uri) -> ByteArray,
    importFile: suspend (displayName: String?, bytes: ByteArray, downloadedAt: java.time.Instant) ->
        io.github.cidy02.kudos.works.WorkImportResult
): List<ExternalImportFileResult> {
    val results = mutableListOf<ExternalImportFileResult>()
    val progress = io.github.cidy02.kudos.works.ExternalFileImport
    try {
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            for ((index, selection) in selections.withIndex()) {
                progress.reportProgress(window, progress.importingProgress(index, selections.size))
                val item = selection.pending
                val label = item.displayName?.substringAfterLast('/')?.ifBlank { null } ?: "file"
                try {
                    val bytes = read(item.uri)
                    // A window that went away while its read was stalled imports nothing.
                    ensureActive()
                    // One import into the library at a time, so the same file is never added twice.
                    when (val result = progress.exclusive { importFile(item.displayName, bytes, selection.downloadedAt) }) {
                        is io.github.cidy02.kudos.works.WorkImportResult.Success ->
                            results += ExternalImportFileResult.Imported(
                                workId = result.work.id,
                                outcome = result.localOutcome ?: io.github.cidy02.kudos.works.LocalImportOutcome.Imported,
                                convertedFrom = result.convertedFrom
                            )
                        is io.github.cidy02.kudos.works.WorkImportResult.Failure -> {
                            val message = (result.error as? io.github.cidy02.kudos.network.ao3.AO3Error.Validation)
                                ?.message ?: io.github.cidy02.kudos.works.ImportFailureText.couldNotImport(item.displayName)
                            results += ExternalImportFileResult.Failed(label, message)
                        }
                    }
                } catch (cancelled: kotlinx.coroutines.CancellationException) {
                    throw cancelled
                } catch (error: Exception) {
                    // Never a raw system string such as "Permission Denial: …" (review P3-2).
                    results += ExternalImportFileResult.Failed(
                        label, io.github.cidy02.kudos.works.ImportFailureText.forError(error, item.displayName)
                    )
                }
            }
        }
    } finally {
        progress.reportProgress(window, null)
    }
    return results
}

/** Preparation's refusals as the notice counts them. */
private fun List<io.github.cidy02.kudos.works.DocumentImportFailure>.asFileResults(): List<ExternalImportFileResult> =
    map { ExternalImportFileResult.Failed(it.fileName, it.message) }

/** SHELL-13: Read Now on the import result sheet, handed to the shell once (iOS `ExternalImportReaderRequest`). */
data class ImportedReaderRequest(val workId: String, val token: Long)

@Composable
fun KudosApp(
    container: KudosAppContainer,
    sessionTheme: KudosThemeMode? = null,
    skipOnboarding: Boolean = false,
    debugRoute: String? = null,
    debugRouteRequest: Int = 0,
    // SHELL-10: told once the first real page is composed, so the launch screen can go (LaunchSplashHold).
    onFirstPageReady: () -> Unit = {}
) {
    // The catalog has to open before onboarding, or the adb extra never lands
    // on a screen. Release builds compile a stub that always returns false.
    if (BuildConfig.DEBUG) {
        if (DebugDestination(debugRoute)) {
            androidx.compose.runtime.SideEffect(onFirstPageReady)
            return
        }
    }
    val settings by container.settingsRepository.settings
        .collectAsState(initial = KudosSettings())
    // Keep PrivacyGate's biometric flag in lockstep with Settings (iOS UserDefaults).
    androidx.compose.runtime.SideEffect {
        container.privacyGate.requireBiometricToReveal =
            settings.privacy.requireBiometricToReveal
    }
    // null until DataStore emits — avoids flashing Welcome at returning users.
    val firstRunState by remember(container.settingsRepository) {
        container.settingsRepository.firstRunState.map<FirstRunState, FirstRunState?> { it }
    }.collectAsState(initial = null)
    val effectiveCompletedOnboarding = if (skipOnboarding) true else firstRunState?.welcomeCompleted
    val preview = firstRunDemoScreen(
        debugRoute, BuildConfig.DEBUG, DemoNetwork.isActive
    )
    var previewClosed by remember(debugRoute, debugRouteRequest) { androidx.compose.runtime.mutableStateOf(false) }

    val persistedThemeMode = settings.app.appTheme.toThemeMode()
    var sessionThemeState by remember(sessionTheme) { androidx.compose.runtime.mutableStateOf(sessionTheme) }
    val themeMode = sessionThemeState ?: persistedThemeMode
    val scope = rememberCoroutineScope()
    var showBugReport by remember { androidx.compose.runtime.mutableStateOf(false) }
    // iOS `bugReportScreenshot`: the screen at shake time, offered to attach.
    var bugReportScreenshot by remember { androidx.compose.runtime.mutableStateOf<android.graphics.Bitmap?>(null) }
    // Survives recomposition but not process death, on purpose: "Not Now" means
    // "not this launch", while the checkbox means "never again" (persisted).
    var syncOnboardingDismissedThisSession by remember { androidx.compose.runtime.mutableStateOf(false) }

    // Keep an offered setup mounted while connect() publishes the folder URI,
    // until its initial merge/write finishes (or reports an error).
    var offeredSyncThisLaunch by remember { androidx.compose.runtime.mutableStateOf<Boolean?>(null) }
    androidx.compose.runtime.LaunchedEffect(firstRunState, skipOnboarding) {
        val state = firstRunState ?: return@LaunchedEffect
        if (!skipOnboarding && state.welcomeCompleted && offeredSyncThisLaunch == null) {
            offeredSyncThisLaunch = state.showsSync(false)
        }
    }

    var checkedChangelogThisLaunch by remember { androidx.compose.runtime.mutableStateOf(false) }
    var whatsNewEntries by remember {
        androidx.compose.runtime.mutableStateOf<List<ChangelogEntry>>(emptyList())
    }
    androidx.compose.runtime.LaunchedEffect(firstRunState, skipOnboarding, preview) {
        val state = firstRunState ?: return@LaunchedEffect
        if (checkedChangelogThisLaunch || skipOnboarding || preview != null) return@LaunchedEffect
        checkedChangelogThisLaunch = true
        if (state.welcomeCompleted) {
            scope.launch {
                whatsNewEntries = container.settingsRepository.unseenChangelogEntries()
            }
        }
    }

    // "Open with Kudos" / "Share to Kudos": MainActivity queues the incoming
    // URIs, we import them and report the outcome. Held until onboarding is
    // done so a first-launch share isn't swallowed by the Welcome screen.
    val context = LocalContext.current
    val activity = androidx.activity.compose.LocalActivity.current as? androidx.fragment.app.FragmentActivity
    val offeredImports by io.github.cidy02.kudos.works.ExternalFileImport.pending.collectAsState()
    var pendingImports by remember {
        androidx.compose.runtime.mutableStateOf<List<io.github.cidy02.kudos.works.PendingDocumentImport>>(emptyList())
    }
    var pendingBackups by remember {
        androidx.compose.runtime.mutableStateOf<List<android.net.Uri>>(emptyList())
    }
    var importPreparationFailures by remember {
        androidx.compose.runtime.mutableStateOf<List<io.github.cidy02.kudos.works.DocumentImportFailure>>(emptyList())
    }
    // SHELL-13: the result sheet survives process death (the work is read again by id); a pass in
    // flight does not, and its file is not offered again (MainActivity offers a launch intent once).
    var importNotice by androidx.compose.runtime.saveable.rememberSaveable(stateSaver = ExternalImportNotice.Saver) {
        androidx.compose.runtime.mutableStateOf<ExternalImportNotice?>(null)
    }
    var preparingImports by remember { androidx.compose.runtime.mutableStateOf(false) }
    var runningImport by remember { androidx.compose.runtime.mutableStateOf(false) }
    var readerRequest by remember { androidx.compose.runtime.mutableStateOf<ImportedReaderRequest?>(null) }
    var nextReaderToken by remember { androidx.compose.runtime.mutableLongStateOf(0L) }
    // One pass at a time in this window: a file opened while this window checks, confirms,
    // imports or reports one waits in the queue until its result sheet is closed, so no result is
    // lost under the next confirmation (iOS ignores the second file instead). Several MainActivity
    // instances can be alive (standard launch mode), and each runs its own pass, so a sheet left
    // open in another task never blocks this one (fix round 2, review N2). ExternalFileImport
    // runs the imports into the library one at a time, so no file is imported twice.
    val importBusy = preparingImports || runningImport || importNotice != null ||
        pendingImports.isNotEmpty() || pendingBackups.isNotEmpty()
    val passOwner = remember { Any() }
    val intakeChanges by io.github.cidy02.kudos.works.ExternalFileImport.changes.collectAsState()
    // Joins the window, and marks it started or stopped from the activity's lifecycle (fix round
    // 3, review N5): only a started window takes the queue, so a file goes to the instance the
    // person can see rather than one stopped behind it in another task. A start or stop changes
    // intakeChanges, which runs the effect below again once this window composes.
    io.github.cidy02.kudos.works.TrackImportWindow(passOwner)
    androidx.compose.runtime.LaunchedEffect(
        offeredImports, intakeChanges, effectiveCompletedOnboarding, importBusy
    ) {
        val intake = io.github.cidy02.kudos.works.ExternalFileImport
        if (importBusy) return@LaunchedEffect
        // This screen's pass, if it had one, is over: the sheet was closed or the pass cancelled.
        intake.release(passOwner)
        if (offeredImports.isEmpty() || effectiveCompletedOnboarding != true) return@LaunchedEffect
        // Null when this window is not started (see TrackImportWindow) or has nothing to take.
        val uris = intake.take(passOwner) ?: return@LaunchedEffect
        preparingImports = true
        // take() empties the queue, which changes this effect's key and cancels it, so
        // the preparation runs in the composition's scope rather than the effect's.
        scope.launch {
            try {
                // Fix round 3, review N6: only reads, so it runs outside ExternalFileImport.exclusive;
                // a provider that never answers stops this window's pass and no other.
                val importProgress = io.github.cidy02.kudos.works.ExternalFileImport
                importProgress.reportProgress(passOwner, io.github.cidy02.kudos.works.ExternalFileImport.CHECKING_DOWNLOAD_DATES)
                val preparation = try {
                    io.github.cidy02.kudos.works.prepareDocumentImports(context, uris) { index, count ->
                        importProgress.reportProgress(passOwner, importProgress.checkingProgress(index, count))
                    }
                } finally {
                    importProgress.reportProgress(passOwner, null)
                }
                pendingImports = preparation.imports
                pendingBackups = preparation.backups
                importPreparationFailures = preparation.failedFiles
                if (pendingImports.isEmpty() && pendingBackups.isEmpty()) {
                    importNotice = ExternalImportNotices.forPass(importPreparationFailures.asFileResults())
                    importPreparationFailures = emptyList()
                }
            } finally {
                // Never left set, or the queue would wait for ever.
                preparingImports = false
            }
        }
    }

    KudosTheme(themeMode = themeMode, accentColorHex = settings.app.chosenAccentColorHex) {
        if (preview != null && !previewClosed) {
            FirstRunDemoDestination(preview) { previewClosed = true }
            androidx.compose.runtime.SideEffect(onFirstPageReady)
            return@KudosTheme
        }
        pendingBackups.firstOrNull()?.let { uri ->
            androidx.compose.runtime.key(uri) {
                io.github.cidy02.kudos.backup.BackupScreen(
                    repository = container.backupRepository,
                    settingsRepository = container.settingsRepository,
                    database = container.database,
                    workRepository = container.workRepository,
                    incomingUri = uri,
                    importOnly = true,
                    onIncomingHandled = {
                        pendingBackups = pendingBackups.drop(1)
                        if (pendingBackups.isEmpty() && pendingImports.isEmpty()) {
                            importNotice = ExternalImportNotices.forPass(importPreparationFailures.asFileResults())
                            importPreparationFailures = emptyList()
                        }
                    }
                )
            }
        }
        if (pendingBackups.isEmpty() && pendingImports.isNotEmpty()) {
            io.github.cidy02.kudos.works.DownloadDateImportConfirmation(
                imports = pendingImports,
                onCancel = {
                    pendingImports = emptyList()
                    importPreparationFailures = emptyList()
                },
                onImport = { selections ->
                    pendingImports = emptyList()
                    val failures = importPreparationFailures
                    importPreparationFailures = emptyList()
                    runningImport = true
                    scope.launch {
                        try {
                            val results = importExternalFiles(
                                selections,
                                window = passOwner,
                                read = { uri -> io.github.cidy02.kudos.works.readPickedDocument(context, uri) },
                                importFile = { name, bytes, downloadedAt ->
                                    container.workImporter.importLocalEpub(name, bytes, downloadedAt)
                                }
                            )
                            importNotice = ExternalImportNotices.forPass(results + failures.asFileResults())
                        } finally {
                            runningImport = false
                        }
                    }
                }
            )
        }

        // SHELL-13, iOS `ExternalImportResultView`: the result, the work, Done and Read Now, in place
        // of the old dialog's "Show in Library". Hidden while a confirmation or restore is up.
        importNotice?.takeIf { pendingImports.isEmpty() && pendingBackups.isEmpty() }?.let { notice ->
            val noticeWork by androidx.compose.runtime.produceState<io.github.cidy02.kudos.core.model.SavedWork?>(
                null, notice.workId
            ) {
                val id = notice.workId ?: return@produceState
                container.workRepository.observeWork(id).collect { value = it }
            }
            val reveal by container.privacyGate.state.collectAsState()
            ExternalImportResultHost(
                notice = notice,
                work = noticeWork,
                privacy = settings.privacy,
                reveal = reveal,
                currentWork = { noticeWork },
                currentReveal = { container.privacyGate.state.value },
                onReveal = { workId -> container.privacyGate.reveal(workId, activity) },
                onDone = { importNotice = null },
                onReadNow = { workId ->
                    importNotice = null
                    nextReaderToken += 1
                    readerRequest = ImportedReaderRequest(workId, nextReaderToken)
                }
            )
        }

        // App-wide shake-to-report (iOS UIWindow.motionEnded parity). Sensor
        // listener is lifecycle-bound to this composition and unregistered on leave.
        ShakeToReportEffect {
            // A shake over the open report would only read the screen under it again.
            if (!showBugReport) {
                captureScreen(context) { bugReportScreenshot = it; showBugReport = true }
            }
        }

        // Restore the AO3 session at launch, as iOS ContentView does; until now only the
        // Account tab restored it, so Work detail and Comments read signed-out before then.
        androidx.compose.runtime.LaunchedEffect(Unit) { container.authRepository.restoreSession() }

        if (showBugReport) {
            androidx.compose.ui.window.Dialog(
                onDismissRequest = { showBugReport = false; bugReportScreenshot = null },
                properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false)
            ) {
                androidx.compose.material3.Surface(
                    modifier = Modifier.fillMaxSize(),
                    color = MaterialTheme.colorScheme.background
                ) {
                    BugReportScreen(
                        onCancel = { showBugReport = false; bugReportScreenshot = null },
                        screenshot = bugReportScreenshot
                    )
                }
            }
        }

        // No page before the saved AO3 session is back. A page that returns with the app after
        // its process was killed is composed at once: the Inbox asked AO3 before the session
        // had been read from disk and told a signed-in reader "AO3 requires login". The read
        // is a file; the wait is bounded all the same.
        val savedSessionRead by androidx.compose.runtime.produceState(false) {
            kotlinx.coroutines.withTimeoutOrNull(2_000) { container.authRepository.awaitSavedSession() }
            value = true
        }
        val firstPage = if (savedSessionRead) effectiveCompletedOnboarding else null
        // Until then the empty box below would show the bare window; the launch screen stays instead.
        if (firstPage != null) androidx.compose.runtime.SideEffect(onFirstPageReady)
        when (firstPage) {
            null -> Box(Modifier.fillMaxSize())
            false -> WelcomeScreen(
                onContinue = {
                    scope.launch {
                        container.settingsRepository.setHasCompletedOnboarding(true)
                    }
                }
            )
            true -> {
                if (!skipOnboarding && !syncOnboardingDismissedThisSession &&
                    (offeredSyncThisLaunch ?: firstRunState?.showsSync(false)) == true) {
                    SyncFolderOnboardingScreen(
                        container = container,
                        onFinished = { permanentlyDismissed ->
                            // "Not Now" must let the user through *now*, whether or
                            // not they ticked "Don't remind me again". Persisting the
                            // flag alone is not enough: with the box unticked it
                            // writes back the value the gate already had, so the
                            // screen re-showed itself forever and a first-launch user
                            // could never reach the app.
                            syncOnboardingDismissedThisSession = true
                            if (permanentlyDismissed) {
                                scope.launch {
                                    container.settingsRepository
                                        .setHasPermanentlyDismissedSyncFolderOnboarding(true)
                                }
                            }
                        }
                    )
                } else {
                    // Settings > Library > Show zero counts reaches every work card (iOS @AppStorage).
                    val workEpubFileResolver: (String) -> java.io.File? = remember(container.workFileStore) {
                        { workId ->
                            runCatching { container.workFileStore.workEpubPath(workId).toFile() }.getOrNull()
                        }
                    }
                    androidx.compose.runtime.CompositionLocalProvider(
                        // Fix round 2, review N2: a file picked in this window is shown in it.
                        io.github.cidy02.kudos.works.LocalImportWindow provides passOwner,
                        io.github.cidy02.kudos.ui.components.LocalShowsZeroStats provides
                            settings.app.showsZeroStats,
                        io.github.cidy02.kudos.ui.components.LocalWorkSymbolPlacement provides
                            settings.app.workSymbolPlacement,
                        io.github.cidy02.kudos.ui.components.LocalWorkEpubFileResolver provides
                            workEpubFileResolver,
                        io.github.cidy02.kudos.ui.components.LocalUseEmbeddedCoverArt provides
                            settings.app.useEmbeddedCoverArt
                    ) {
                        if (whatsNewEntries.isNotEmpty()) {
                            WhatsNewSheet(
                                entries = whatsNewEntries,
                                onDone = {
                                    scope.launch {
                                        container.settingsRepository.markChangelogSeen()
                                        whatsNewEntries = emptyList()
                                    }
                                },
                                onDismiss = { whatsNewEntries = emptyList() }
                            )
                        }
                        MainScaffold(
                            container = container,
                            themeMode = themeMode,
                            importedReaderRequest = readerRequest,
                            onImportedReaderRequestHandled = { handled ->
                                if (readerRequest == handled) readerRequest = null
                            },
                            debugShotName = debugRoute?.takeIf { BuildConfig.DEBUG && it.startsWith("shot:") }?.removePrefix("shot:"),
                            debugRouteRequest = debugRouteRequest,
                            startRoute = debugRoute?.takeIf { BuildConfig.DEBUG && preview == null && it.startsWith(DebugRoutes.NAV_PREFIX) }
                                ?.removePrefix(DebugRoutes.NAV_PREFIX),
                            onCycleTheme = {
                                if (sessionThemeState != null) {
                                    sessionThemeState = sessionThemeState?.next()
                                } else {
                                    scope.launch {
                                        container.settingsRepository.updateAppTheme(themeMode.next().toAppTheme())
                                    }
                                }
                            }
                        )
                    }
                }
            }
        }
    }
}
