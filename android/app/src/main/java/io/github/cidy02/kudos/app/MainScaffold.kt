package io.github.cidy02.kudos.app

import androidx.compose.material3.ShortNavigationBar
import androidx.compose.material3.ShortNavigationBarItem
import androidx.compose.material3.ShortNavigationBarItemDefaults
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.layout.onSizeChanged
import io.github.cidy02.kudos.ui.subject.AccentContainerOpacity
import io.github.cidy02.kudos.ui.subject.LocalShellWashes
import io.github.cidy02.kudos.ui.subject.subjectWash
import androidx.compose.runtime.collectAsState
import io.github.cidy02.kudos.ui.subject.subjectScreenWash
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.EaseInOut
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBars
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.outlined.Palette
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.SideEffect
import kotlinx.coroutines.flow.first
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.navigation.NavGraph.Companion.findStartDestination
import androidx.navigation.NavHostController
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import io.github.cidy02.kudos.home.HomeShellChrome
import io.github.cidy02.kudos.home.HomeToolbarActions
import io.github.cidy02.kudos.library.LibraryShellChrome
import io.github.cidy02.kudos.library.LibraryToolbarActions
import io.github.cidy02.kudos.writing.WritingShellChrome
import io.github.cidy02.kudos.writing.WritingToolbarActions
import io.github.cidy02.kudos.ui.subject.LocalKudosTokens
import io.github.cidy02.kudos.ui.subject.ToolbarCircleButton
import io.github.cidy02.kudos.search.LocalTagSearch
import io.github.cidy02.kudos.search.SearchTagRequests
import io.github.cidy02.kudos.ui.subject.withOpacity
import io.github.cidy02.kudos.ui.theme.KudosThemeMode
import io.github.cidy02.kudos.works.DownloadQueueBanner

/** Material's short navigation bar, until it has been measured. */
private val ShellBarHeight = 64.dp
/** The top chrome row: 6dp, a 48dp icon button, 6dp. */
private val TopChromeHeight = 60.dp
private val TopChromeFadeEdge = 16.dp
private val ShellTitleReserve = 56.dp
private val ShellGearReserve = 54.dp
private val ChromeMotion = tween<Float>(durationMillis = 220, easing = EaseInOut)
private val ChromeDpMotion = tween<Dp>(durationMillis = 220, easing = EaseInOut)

class ShellOverlayState {
    var hidesTabBar by mutableStateOf(false)
}

val LocalShellOverlayState = staticCompositionLocalOf { ShellOverlayState() }

/**
 * Search's Back, once filter history and the results screen are exhausted.
 * The shell returns to the last non-Search tab.
 */
val LocalSearchExit = staticCompositionLocalOf<(() -> Unit)?> { null }

// Chrome policy: Search is its own shell root, the fifth destination in the navigation bar.
// Theme cycling stays on Account and Settings. Pushed screens hide the navigation bar.

@Composable
fun MainScaffold(
    container: KudosAppContainer,
    themeMode: KudosThemeMode,
    onCycleTheme: () -> Unit,
    startRoute: String? = null,
    debugShotName: String? = null,
    debugRouteRequest: Int = 0,
    /** SHELL-13: Read Now on the import result sheet; reported back once handled. */
    importedReaderRequest: ImportedReaderRequest? = null,
    onImportedReaderRequestHandled: (ImportedReaderRequest) -> Unit = {}
) {
    val navController = rememberNavController()
    // SHELL-3: app-scoped Undo toasts (iOS `ActionToastCenter` at the app root). A privacy relock
    // drops a toast whose work is hidden again, as iOS's observed `current` does.
    val actionToasts = io.github.cidy02.kudos.ui.components.rememberActionToastCenter()
    androidx.compose.runtime.LaunchedEffect(actionToasts) {
        container.privacyGate.state.collect { actionToasts.dismissIfUnavailable() }
    }
    androidx.compose.runtime.LaunchedEffect(importedReaderRequest) {
        val request = importedReaderRequest ?: return@LaunchedEffect
        // iOS opens the reader over the tab the person was on; a reader already open on this work stays.
        val entry = navController.currentBackStackEntry
        val readingIt = entry?.destination?.route == Routes.Reader && Routes.routeArg(entry, "workId") == request.workId
        if (!readingIt) navController.navigate(Routes.reader(request.workId))
        onImportedReaderRequestHandled(request)
    }
    val debugContext = androidx.compose.ui.platform.LocalContext.current
    // Once per launch: an Activity recreation (rotation, the theme's recreate()) keeps the intent and
    // would wipe the back stack again (A83).
    var handledShot by androidx.compose.runtime.saveable.rememberSaveable {
        androidx.compose.runtime.mutableStateOf<String?>(null)
    }
    LaunchedEffect(debugShotName, debugRouteRequest) {
        val shotKey = "$debugShotName#$debugRouteRequest"
        if (io.github.cidy02.kudos.BuildConfig.DEBUG && debugShotName != null && handledShot != shotKey &&
            io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive) {
            handledShot = shotKey
            DebugShotRequests.clear()
            container.authRepository.awaitSavedSession()
            container.authRepository.useDebugDemoSession()
            DemoLibrary.seed(container, debugContext.applicationContext)
            if (debugShotName == "revokedevice" || debugShotName == "pairing") {
                DemoLibrary.seedShotDevice(container.settingsRepository)
            }
            val works = container.database.workDao().getAll()
            // A demo that has lost one of these (deleted by hand) skips the shot rather than crash (A83).
            val queue = container.readingQueueRepository.listQueues().firstOrNull { it.name == "Neon reread" }
                ?: return@LaunchedEffect
            val collection = container.workRepository.allCollections().firstOrNull { it.name == "Comfort reads" }
                ?: return@LaunchedEffect
            val work = works.firstOrNull { it.title == "Sodium Lights" } ?: return@LaunchedEffect
            val reader = works.firstOrNull { it.title == "The Long Way Down" } ?: return@LaunchedEffect
            val shot = debugShot(debugShotName, queue.id, collection.id, work.id, reader.id)
                ?: return@LaunchedEffect
            DebugShotRequests.open(debugShotName, shot)
            navController.navigate(shot.route) {
                // Keep the shell's root under the shot. With the whole graph popped, a screen that goes
                // back (a failed load, a close) left an empty stack and the app closed (A82b).
                popUpTo(navController.graph.findStartDestination().id)
            }
        }
    }
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = backStackEntry?.destination?.route
    val showsWritingTab by container.writingTabController.showsWritingTabFlow.collectAsState()
    val authState by container.authRepository.state.collectAsState()
    val shell = Routes.isShellRoot(currentRoute, showsWriting = showsWritingTab)
    val reader = currentRoute == Routes.Reader
    val shellTitle = Routes.shellTitle(currentRoute)
    val chrome = remember { ShellChromeState() }
    val homeChrome = remember { HomeShellChrome() }
    val libraryChrome = remember { LibraryShellChrome() }
    val writingChrome = remember { WritingShellChrome() }
    val pushedChrome = remember { PushedShellChrome() }
    val accountSheetState = androidx.compose.runtime.saveable.rememberSaveable(saver = AccountSheetState.Saver) {
        AccountSheetState()
    }
    var searchReturnTab by remember { mutableStateOf(Routes.Home) }
    // The destination a pushed page was opened from stays marked in the navigation bar.
    var lastRoot by remember { mutableStateOf(Routes.Home) }
    MainScaffoldNavigationEffects(
        navController = navController,
        writingTabController = container.writingTabController,
        accountSheetState = accountSheetState,
        authState = authState,
        username = container.authRepository::username,
        currentRoute = currentRoute,
        showsWritingTab = showsWritingTab,
        startRoute = startRoute,
        debugShotName = debugShotName,
        isDemoActive = io.github.cidy02.kudos.BuildConfig.DEBUG &&
            io.github.cidy02.kudos.network.ao3.DemoNetwork.isActive,
        onUpdateSearchReturnTab = { searchReturnTab = it },
        onUpdateLastRoot = { lastRoot = it }
    )
    val onHome = currentRoute == Routes.Home
    val onLibrary = currentRoute == Routes.Library
    val onWriting = currentRoute == Routes.Writing
    val homeSelecting = onHome && homeChrome.hideTabBar
    val librarySelecting = onLibrary && libraryChrome.hideTabBar
    val overlay = remember { ShellOverlayState() }
    val pushedSelecting = pushedChrome.mounted && pushedChrome.hideTabBar
    val selectionHidesBar = homeSelecting || librarySelecting || overlay.hidesTabBar || pushedSelecting
    val showTabBar = !Routes.hidesTabBar(currentRoute) && !selectionHidesBar

    val hasSubjectHeader = pushedChrome.hasSubjectHeader ?: Routes.hasSubjectHeader(currentRoute)
    val isPushedSubject = !shell && !reader && hasSubjectHeader

    // The key the top row's scroll state is kept under: the route, and the route's own page where
    // it has several.
    val activeRoute = if (reader) null else currentRoute?.let { route -> pushedChrome.scrollKey?.let { "$route#$it" } ?: route }
    // A screen that takes over inside one route (an editor opened from a scrolled form) must start
    // with its buttons showing: the row its predecessor scrolled away otherwise stayed away.
    val pushedHolder = pushedChrome.holder
    LaunchedEffect(pushedHolder) { if (pushedHolder != null) activeRoute?.let(chrome::reveal) }
    val chromeHidden = chrome.isHidden(activeRoute)
    val bridge = remember { ShellScrollBridge() }
    bridge.route = activeRoute
    bridge.density = LocalDensity.current.density
    val connection = remember(chrome) {
        object : NestedScrollConnection {
            override fun onPostScroll(
                consumed: Offset,
                available: Offset,
                source: NestedScrollSource
            ): Offset {
                // SideEffect scrolls are inset and layout changes, not a finger.
                if (source == NestedScrollSource.SideEffect) return Offset.Zero
                val route = bridge.route ?: return Offset.Zero
                chrome.onNestedScroll(route, consumed.y, available.y, bridge.density)
                return Offset.Zero
            }
        }
    }

    val tokens = LocalKudosTokens.current
    val insets = WindowInsets.systemBars.asPaddingValues()
    val reserveTarget = when {
        shell && shellTitle != null && !chromeHidden -> ShellTitleReserve
        shell && currentRoute == Routes.Account && !chromeHidden -> ShellGearReserve
        else -> 0.dp
    }
    val reserve by animateDpAsState(reserveTarget, ChromeDpMotion, label = "chromeReserve")
    // The reader is not padded: it owns the whole window and keeps clear of the bars itself, so
    // its page colour, not the app's, is what shows behind them (iOS's reader is full bleed).
    val topPad = when {
        shell -> insets.calculateTopPadding() + reserve
        else -> 0.dp
    }
    // The bar is measured (its labels grow with the text size); it includes the system inset.
    val density = LocalDensity.current
    var barHeight by remember { mutableStateOf(0.dp) }
    val bottomPad = when {
        reader -> 0.dp
        !showTabBar -> insets.calculateBottomPadding()
        barHeight > 0.dp -> barHeight
        else -> insets.calculateBottomPadding() + ShellBarHeight
    }
    val page = if (shell) tokens.background else MaterialTheme.colorScheme.background

    val backDispatcher = LocalOnBackPressedDispatcherOwner.current?.onBackPressedDispatcher
    val performBack: () -> Unit = {
        if (pushedChrome.onBack != null) {
            pushedChrome.onBack?.invoke()
        } else {
            backDispatcher?.onBackPressed() ?: navController.popBackStack()
        }
    }

    // Home and Library wash in their hero's colour (owner, 2026-10-03; iOS does the same).
    // Account washes in the app accent while signed in (iOS AccountView, artboard 1m vs 1n).
    val washHue = when {
        onHome -> homeChrome.washHue
        onLibrary -> libraryChrome.washHue
        else -> null
    }
    val scopePalette = io.github.cidy02.kudos.ui.subject.LocalSubjectPalette.current
    val heroPalette = washHue?.let { io.github.cidy02.kudos.ui.subject.SubjectPalette.fromHue(it, tokens.theme) }
    val washModifier = when {
        heroPalette != null ->
            Modifier.subjectScreenWash(heroPalette)
        currentRoute == Routes.Account && authState is io.github.cidy02.kudos.auth.AO3AuthState.SignedIn ->
            Modifier.subjectScreenWash(scopePalette)
        else -> Modifier
    }
    // Owner, 2026-10-11: the tab bar and the chrome buttons take the colour of the screen on
    // top (iOS T-399, `ScreenWashRegistry`). `LocalShellWashes` already knows the page's wash:
    // the shell repaints its top bar with it. The page's own content keeps what it had; the
    // provider further in sets both again for it.
    val pagePalette = io.github.cidy02.kudos.ui.subject.LocalShellWashes.current.page?.palette
    val appScheme = MaterialTheme.colorScheme
    CompositionLocalProvider(
        LocalKudosTokens provides tokens,
        io.github.cidy02.kudos.ui.subject.LocalSubjectPalette provides (pagePalette ?: scopePalette),
        io.github.cidy02.kudos.ui.components.LocalActionToastCenter provides actionToasts
    ) {
    MaterialTheme(colorScheme = appScheme) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(page)
            .then(washModifier)
            .nestedScroll(connection)
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            if (!shell && !reader && !hasSubjectHeader) {
                PushedTopBar(
                    title = pushedChrome.customTitle ?: Routes.titleFor(currentRoute),
                    showTheme = currentRoute == Routes.Settings,
                    themeMode = themeMode,
                    onBack = performBack,
                    onCycleTheme = onCycleTheme,
                    trailingActions = pushedChrome.trailingContent
                )
            }
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .padding(top = topPad, bottom = bottomPad)
            ) {
                // Under a hero wash the page's controls take the hero's colour too, as iOS's
                // `heroWash` does through `screenTint` (owner, 2026-10-03). The shell's own
                // chrome and tab bar take the page's wash from the provider around the shell.
                val scheme = appScheme
                CompositionLocalProvider(
                    LocalShellOverlayState provides overlay,
                    LocalPushedShellChrome provides pushedChrome,
                    LocalSearchExit provides {
                        navController.navigateShellRoot(resolveSearchExitTab(searchReturnTab, showsWritingTab))
                    },
                    io.github.cidy02.kudos.works.detail.LocalOpenAuthor provides { byline ->
                        navController.navigate(Routes.authorProfile(byline))
                    },
                    LocalTagSearch provides { field, value ->
                        SearchTagRequests.request(
                            field = field,
                            value = value,
                            isFreshTabJump = currentRoute != Routes.Search
                        )
                        navController.navigateShellRoot(Routes.Search)
                    },
                    LocalKudosTokens provides tokens,
                    io.github.cidy02.kudos.ui.subject.LocalSubjectPalette provides (heroPalette ?: scopePalette)
                ) {
                    MaterialTheme(colorScheme = scheme) {
                        AppNavHost(
                            container = container,
                            navController = navController,
                            modifier = Modifier.fillMaxSize(),
                            shellChrome = homeChrome,
                            libraryChrome = libraryChrome,
                            writingChrome = writingChrome,
                            onOpenAccount = { accountSheetState.showAccount(AccountSheetRoute.Profile) },
                            showsWritingTab = showsWritingTab
                        )
                    }
                }
            }
        }

        if (shell && shellTitle != null) {
            val titleText = when {
                onHome -> homeChrome.selectionTitle ?: shellTitle
                onLibrary -> libraryChrome.selectionTitle ?: shellTitle
                else -> shellTitle
            }
            val titleEnd = when {
                onHome && homeSelecting -> 200.dp
                onHome -> 108.dp
                onLibrary && librarySelecting -> 160.dp
                onLibrary -> 160.dp
                onWriting -> 108.dp
                else -> 0.dp
            }
            AnimatedVisibility(
                visible = !chromeHidden,
                modifier = Modifier
                    .align(Alignment.TopStart)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(start = 20.dp, top = 4.dp, end = 20.dp),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                Text(
                    text = titleText,
                    modifier = Modifier.padding(end = titleEnd),
                    color = tokens.primaryInk,
                    fontSize = 34.sp,
                    fontWeight = FontWeight.Bold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis
                )
            }
        }

        if (onHome && homeChrome.mounted) {
            AnimatedVisibility(
                visible = !chromeHidden,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(top = 6.dp, end = 8.dp),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                HomeToolbarActions(homeChrome)
            }
        }

        if (onLibrary && libraryChrome.mounted) {
            AnimatedVisibility(
                visible = !chromeHidden,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(top = 6.dp, end = 8.dp),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                LibraryToolbarActions(libraryChrome)
            }
        }

        if (onWriting && writingChrome.mounted) {
            AnimatedVisibility(
                visible = !chromeHidden,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(top = 6.dp, end = 8.dp),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                WritingToolbarActions(writingChrome)
            }
        }

        if (shell && currentRoute == Routes.Account) {
            AnimatedVisibility(
                visible = !chromeHidden,
                modifier = Modifier
                    .align(Alignment.TopEnd)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(top = 6.dp, end = 8.dp),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                ToolbarCircleButton(
                    onClick = {
                        navController.navigate(Routes.Settings) { launchSingleTop = true }
                    },
                    accessibilityName = "Settings",
                    isAccented = true
                ) {
                    Icon(Icons.Outlined.Settings, contentDescription = null)
                }
            }
        }

        if (isPushedSubject) {
            // Plain icon buttons cannot be read with a list running under them. While one does,
            // the top of the screen is painted again in the page's own wash. With the buttons
            // scrolled away the same ground stays under the status bar alone, so the clock is
            // never drawn over a line of text.
            val fadeHeight by animateDpAsState(
                insets.calculateTopPadding() + if (chromeHidden) 0.dp else TopChromeHeight,
                ChromeDpMotion,
                label = "topChromeFade"
            )
            AnimatedVisibility(
                visible = chrome.isScrolled(activeRoute),
                modifier = Modifier.align(Alignment.TopCenter),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                TopChromeFade(fadeHeight, pageBackground = pushedChrome.pageBackground)
            }
            AnimatedVisibility(
                visible = !chromeHidden,
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.TopCenter)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(start = 4.dp, end = 4.dp, top = 6.dp),
                enter = fadeIn(ChromeMotion),
                exit = fadeOut(ChromeMotion)
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    ToolbarCircleButton(
                        onClick = performBack,
                        accessibilityName = "Back"
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null)
                    }
                    if (pushedChrome.customTitle != null) {
                        PushedBarTitle(
                            title = pushedChrome.customTitle.orEmpty(),
                            wholeOnly = pushedChrome.wholeTitleOnly,
                            modifier = Modifier.weight(1f).padding(start = 12.dp)
                        )
                    } else {
                        Spacer(modifier = Modifier.weight(1f))
                    }
                    if (pushedChrome.trailingContent != null) {
                        Row(
                            horizontalArrangement = Arrangement.spacedBy(4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            pushedChrome.trailingContent?.invoke(this)
                        }
                    }
                }
            }
        }

        // The Undo toast sits above the download banner, both above the tab bar (iOS stacks the
        // toast over a bottom accessory in one inset so neither draws over the other).
        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .padding(bottom = bottomPad)
        ) {
            io.github.cidy02.kudos.ui.components.ActionToastHost(actionToasts, bottomInset = bottomPad)
            DownloadQueueBanner(queue = container.downloadQueue)
        }

        if (showTabBar) {
            val selectedRoot = if (shell) {
                currentRoute
            } else if (lastRoot == Routes.Writing && !showsWritingTab) {
                Routes.Home
            } else {
                lastRoot
            }
            ShellNavigationBar(
                currentRoute = selectedRoot,
                showsWriting = showsWritingTab,
                onNavigate = { route -> navController.navigateShellRoot(route) },
                modifier = Modifier
                    .align(Alignment.BottomCenter)
                    .onSizeChanged { barHeight = with(density) { it.height.toDp() } }
            )
        }

        if (accountSheetState.isPresentingAccount) {
            Dialog(
                onDismissRequest = accountSheetState::dismissAccount,
                properties = DialogProperties(
                    dismissOnBackPress = false,
                    usePlatformDefaultWidth = false,
                    decorFitsSystemWindows = false
                )
            ) {
                AccountSheetModal(
                    container = container,
                    themeMode = themeMode,
                    onCycleTheme = onCycleTheme,
                    state = accountSheetState,
                    mainNavController = navController,
                    showsWritingTab = showsWritingTab
                )
            }
        }
    }
    }
    }
}

@Composable
private fun AccountSheetModal(
    container: KudosAppContainer,
    themeMode: KudosThemeMode,
    onCycleTheme: () -> Unit,
    state: AccountSheetState,
    mainNavController: NavHostController,
    showsWritingTab: Boolean
) {
    val sheetNavController = rememberNavController()
    val sheetBackStackEntry by sheetNavController.currentBackStackEntryAsState()
    val sheetCurrentRoute = sheetBackStackEntry?.destination?.route
    val sheetPushedChrome = remember { PushedShellChrome() }
    val sheetOverlay = remember { ShellOverlayState() }
    val tokens = LocalKudosTokens.current
    val scopePalette = io.github.cidy02.kudos.ui.subject.LocalSubjectPalette.current
    val authState by container.authRepository.state.collectAsState()

    LaunchedEffect(state.requestEpoch, state.pendingAccountRoute) {
        val target = state.consumePendingAccountRoute()
        if (target != null) {
            sheetNavController.popBackStack(Routes.Account, inclusive = false)
            if (target != AccountSheetRoute.Profile) {
                sheetNavController.navigate(target.route) { launchSingleTop = true }
            }
        }
    }

    val isAtSheetRoot = sheetCurrentRoute == null || sheetCurrentRoute == Routes.Account
    val canPopSheetStack = !isAtSheetRoot && sheetNavController.previousBackStackEntry != null
    val performSheetBack: () -> Unit = {
        handleAccountSheetBack(
            customOnBack = sheetPushedChrome.onBack.takeIf { sheetPushedChrome.mounted },
            canPopSheetStack = canPopSheetStack,
            popSheetStack = { sheetNavController.popBackStack() },
            dismissSheet = { state.dismissAccount() }
        )
    }

    androidx.activity.compose.BackHandler(enabled = true, onBack = performSheetBack)

    val hasSubjectHeader = sheetPushedChrome.hasSubjectHeader ?: Routes.hasSubjectHeader(sheetCurrentRoute)
    val isPushedSubject = !isAtSheetRoot && hasSubjectHeader
    val washModifier = if (isAtSheetRoot && authState is io.github.cidy02.kudos.auth.AO3AuthState.SignedIn) {
        Modifier.subjectScreenWash(scopePalette)
    } else {
        Modifier
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(tokens.background)
            .then(washModifier)
    ) {
        Column(modifier = Modifier.fillMaxSize()) {
            if (isAtSheetRoot) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    Text(
                        text = "Done",
                        color = tokens.accentInk,
                        fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier
                            .clickable(onClick = { state.dismissAccount() })
                            .padding(horizontal = 12.dp, vertical = 8.dp)
                    )
                    Spacer(modifier = Modifier.weight(1f))
                    ToolbarCircleButton(
                        onClick = {
                            sheetNavController.navigate(Routes.Settings) { launchSingleTop = true }
                        },
                        accessibilityName = "Settings",
                        isAccented = true
                    ) {
                        Icon(Icons.Outlined.Settings, contentDescription = null)
                    }
                }
            } else if (!hasSubjectHeader) {
                PushedTopBar(
                    title = sheetPushedChrome.customTitle ?: Routes.titleFor(sheetCurrentRoute),
                    showTheme = sheetCurrentRoute == Routes.Settings,
                    themeMode = themeMode,
                    onBack = performSheetBack,
                    onCycleTheme = onCycleTheme,
                    trailingActions = sheetPushedChrome.trailingContent
                )
            }
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
            ) {
                CompositionLocalProvider(
                    LocalShellOverlayState provides sheetOverlay,
                    LocalPushedShellChrome provides sheetPushedChrome,
                    io.github.cidy02.kudos.works.detail.LocalOpenAuthor provides { byline ->
                        state.dismissAccount()
                        mainNavController.navigate(Routes.authorProfile(byline))
                    },
                    LocalTagSearch provides { field, value ->
                        SearchTagRequests.request(field, value, isFreshTabJump = true)
                        state.dismissAccount()
                        mainNavController.navigateShellRoot(Routes.Search)
                    }
                ) {
                    AppNavHost(
                        container = container,
                        navController = sheetNavController,
                        startDestination = Routes.Account,
                        modifier = Modifier.fillMaxSize(),
                        accountRoutesOnly = true,
                        onLeaveAccount = { rootRoute, destinationRoute ->
                            state.dismissAccount()
                            mainNavController.navigateShellRoot(rootRoute)
                            destinationRoute?.let(mainNavController::navigate)
                        },
                        showsWritingTab = showsWritingTab
                    )
                    androidx.activity.compose.BackHandler(
                        enabled = sheetPushedChrome.mounted && sheetPushedChrome.onBack != null
                    ) {
                        sheetPushedChrome.onBack?.invoke()
                    }
                }
            }
        }

        if (isPushedSubject) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .align(Alignment.TopCenter)
                    .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
                    .padding(start = 4.dp, end = 4.dp, top = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                ToolbarCircleButton(
                    onClick = performSheetBack,
                    accessibilityName = "Back"
                ) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null)
                }
                if (sheetPushedChrome.customTitle != null) {
                    PushedBarTitle(
                        title = sheetPushedChrome.customTitle.orEmpty(),
                        wholeOnly = sheetPushedChrome.wholeTitleOnly,
                        modifier = Modifier.weight(1f).padding(start = 12.dp)
                    )
                } else {
                    Spacer(modifier = Modifier.weight(1f))
                }
                if (sheetPushedChrome.trailingContent != null) {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(4.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        sheetPushedChrome.trailingContent?.invoke(this)
                    }
                }
            }
        }
        // iOS puts `UndoToastOverlay` on the Account sheet too; the dialog covers the shell's host.
        io.github.cidy02.kudos.ui.components.LocalActionToastCenter.current?.let { center ->
            io.github.cidy02.kudos.ui.components.ActionToastHost(center, Modifier.align(Alignment.BottomCenter))
        }
    }
}

@Composable
private fun PushedTopBar(
    title: String,
    showTheme: Boolean,
    themeMode: KudosThemeMode,
    onBack: () -> Unit,
    onCycleTheme: () -> Unit,
    trailingActions: (@Composable RowScope.() -> Unit)? = null
) {
    val tokens = LocalKudosTokens.current
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .windowInsetsPadding(WindowInsets.systemBars.only(WindowInsetsSides.Top))
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 4.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            ToolbarCircleButton(onClick = onBack, accessibilityName = "Back") {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = null)
            }
            Text(
                text = title,
                modifier = Modifier
                    .weight(1f)
                    .padding(horizontal = 12.dp),
                color = tokens.primaryInk,
                fontSize = 20.sp,
                fontWeight = FontWeight.SemiBold,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis
            )
            if (showTheme) {
                ToolbarCircleButton(
                    onClick = onCycleTheme,
                    accessibilityName = "Theme: ${themeMode.label}"
                ) {
                    Icon(Icons.Outlined.Palette, contentDescription = null)
                }
            }
            if (trailingActions != null) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(4.dp),
                    verticalAlignment = Alignment.CenterVertically
                ) {
                    trailingActions()
                }
            }
        }
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(0.5.dp)
                .background(tokens.separator)
        )
    }
}

/**
 * The tab bar, drawn the Android way: Material 3's navigation bar across the bottom edge, where
 * iOS floats a glass capsule with a Search circle beside it (owner, 2026-10-04: one product on
 * both platforms, but Android is not to look like a copy of iOS). Search is the fifth
 * destination; it is a shell root on both. The bar stays put when a list scrolls.
 */
@Composable
internal fun ShellNavigationBar(
    currentRoute: String?,
    showsWriting: Boolean,
    onNavigate: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val tokens = LocalKudosTokens.current
    // The selected tab is an accent-tinted pill under a glyph that reads on it in every theme
    // (the bare accent, AO3 red by default, does not on Dark: owner question 2).
    val onAccent = tokens.accentInk
    val colors = ShortNavigationBarItemDefaults.colors(
        selectedIconColor = onAccent,
        selectedTextColor = onAccent,
        selectedIndicatorColor = tokens.accent.withOpacity(AccentContainerOpacity),
        unselectedIconColor = tokens.secondaryInk,
        unselectedTextColor = tokens.secondaryInk
    )
    // Five labels do not fit across a phone at the largest text sizes: they stop growing at 1.3x.
    val density = LocalDensity.current
    CompositionLocalProvider(
        LocalDensity provides Density(density.density, minOf(density.fontScale, 1.3f))
    ) {
    ShortNavigationBar(
        modifier = modifier,
        // Material's "surface container": the page colour, one step raised.
        containerColor = tokens.glassFill(0.08).compositeOver(tokens.background),
        contentColor = tokens.primaryInk
    ) {
        Routes.topLevelDestinations(showsWriting = showsWriting).forEach { destination ->
            val selected = currentRoute == destination.route
            ShortNavigationBarItem(
                selected = selected,
                onClick = { onNavigate(destination.route) },
                icon = {
                    Icon(
                        imageVector = if (selected) destination.selectedIcon else destination.unselectedIcon,
                        contentDescription = null
                    )
                },
                label = { Text(destination.label, maxLines = 1) },
                colors = colors
            )
        }
        ShortNavigationBarItem(
            selected = currentRoute == Routes.Search,
            onClick = { onNavigate(Routes.Search) },
            icon = { Icon(Icons.Filled.Search, contentDescription = null) },
            label = { Text("Search", maxLines = 1) },
            colors = colors
        )
    }
    }
}

/**
 * The top [height] of the screen painted again in the page's own wash, fading out over a last
 * 16dp: Material's top bar that turns solid when a list runs under it, in the page's colour.
 */
@Composable
private fun TopChromeFade(height: Dp, pageBackground: Color? = null) {
    val tokens = LocalKudosTokens.current
    val wash = LocalShellWashes.current.page
    Box(
        Modifier
            .fillMaxWidth()
            .height(height + TopChromeFadeEdge)
            .graphicsLayer { compositingStrategy = CompositingStrategy.Offscreen }
            .drawWithContent {
                drawContent()
                val solid = 1f - TopChromeFadeEdge.toPx() / size.height
                drawRect(
                    Brush.verticalGradient(0f to Color.Black, solid to Color.Black, 1f to Color.Transparent),
                    blendMode = BlendMode.DstIn
                )
            }
            .clipToBounds()
            .then(wash?.let { Modifier.subjectWash(it.palette, it.height) } ?: Modifier.background(pageBackground ?: tokens.background))
    )
}

private class ShellScrollBridge {
    var route: String? = null
    var density: Float = 1f
}

@Composable
internal fun MainScaffoldNavigationEffects(
    navController: NavHostController,
    writingTabController: WritingTabController,
    accountSheetState: AccountSheetState,
    authState: io.github.cidy02.kudos.auth.AO3AuthState,
    username: () -> String?,
    currentRoute: String?,
    showsWritingTab: Boolean,
    startRoute: String?,
    debugShotName: String?,
    isDemoActive: Boolean,
    onUpdateSearchReturnTab: (String) -> Unit = {},
    onUpdateLastRoot: (String) -> Unit = {}
) {
    var handledStartRoute by androidx.compose.runtime.saveable.rememberSaveable {
        mutableStateOf<String?>(null)
    }
    // Not saveable: process death must plan again from the restored back stack.
    // The sheet itself is what [AccountSheetState.Saver] keeps.
    var handledRestoredRoute by remember { mutableStateOf(false) }

    // Debug launch extra `kudosDebugRoute nav:<route>` opens through the same legacy migration as restore.
    LaunchedEffect(startRoute) {
        if (startRoute != null && handledStartRoute != startRoute) {
            handledStartRoute = startRoute
            applyStartRouteNavigation(
                navController = navController,
                accountSheetState = accountSheetState,
                writingTabController = writingTabController,
                startRoute = startRoute,
                isDemoActive = isDemoActive
            )
        }
    }
    // Not keyed on the current route: each pop would cancel this effect before the
    // rest of the account run left the main stack.
    LaunchedEffect(debugShotName, startRoute) {
        if (debugShotName != null || startRoute != null) {
            handledRestoredRoute = true
            return@LaunchedEffect
        }
        // The whole restored stack is only on NavController.currentBackStack, which Navigation
        // restricts to its own library group; no public API gives the full stack. It works at
        // runtime; the suppression keeps lint's RestrictedApi from failing the build (HAPTICS).
        @android.annotation.SuppressLint("RestrictedApi")
        val entries = navController.currentBackStack.first { it.isNotEmpty() }
        if (handledRestoredRoute) return@LaunchedEffect
        applyRestoredBackStack(
            navController = navController,
            entries = entries,
            accountSheetState = accountSheetState,
            writingTabController = writingTabController
        )
        handledRestoredRoute = true
    }
    LaunchedEffect(handledRestoredRoute, currentRoute, showsWritingTab) {
        evictHiddenWritingIfNeeded(
            navController = navController,
            writingTabController = writingTabController,
            handledRestoredRoute = handledRestoredRoute,
            currentRoute = currentRoute,
            showsWritingTab = showsWritingTab,
            authState = authState
        )
    }
    val returnToWritingRequest by writingTabController.returnToWritingRequestFlow.collectAsState()
    LaunchedEffect(returnToWritingRequest, showsWritingTab, currentRoute, accountSheetState.isPresentingAccount) {
        applyReturnToWritingIfPending(
            navController = navController,
            writingTabController = writingTabController,
            username = username
        )
    }
    val liveRoute = navController.currentDestination?.route ?: currentRoute
    SideEffect {
        if (Routes.isTopLevel(liveRoute, showsWriting = showsWritingTab)) {
            onUpdateSearchReturnTab(liveRoute ?: Routes.Home)
        }
        if (Routes.isShellRoot(liveRoute, showsWriting = showsWritingTab)) {
            onUpdateLastRoot(liveRoute ?: Routes.Home)
        }
        writingTabController.onShellStateChanged(
            currentRoute = liveRoute,
            isPresentingAccount = accountSheetState.isPresentingAccount
        )
    }
}

internal fun concreteBackStackRoute(entry: androidx.navigation.NavBackStackEntry?): String? {
    val pattern = entry?.destination?.route ?: return null
    return when (pattern) {
        Routes.AccountList -> Routes.routeArg(entry, "listType")?.let(Routes::accountList) ?: pattern
        Routes.AuthorSeries -> Routes.routeArg(entry, "authorUsername")?.let(Routes::authorSeries) ?: pattern
        else -> pattern
    }
}

internal fun applyRestoredNavigation(
    navController: NavHostController,
    accountSheetState: AccountSheetState,
    writingTabController: WritingTabController,
    plan: RestoredNavigation
) {
    when (plan) {
        is RestoredNavigation.AccountSheet -> {
            var left = plan.popCount
            while (left > 0 && navController.popBackStack()) left -= 1
            if (navController.currentDestination?.route != plan.tabRoute) {
                navController.navigateShellRoot(plan.tabRoute)
            }
            accountSheetState.showAccount(plan.route)
        }
        is RestoredNavigation.SwitchTab -> {
            if (navController.currentDestination?.route != plan.tabRoute) {
                navController.navigateShellRoot(plan.tabRoute)
            }
        }
        is RestoredNavigation.TabPush -> {
            navController.navigateShellRoot(plan.tabRoute, saveCurrentState = false, restoreTargetState = false)
            if (concreteBackStackRoute(navController.currentBackStackEntry) != plan.pushRoute) {
                navController.navigate(plan.pushRoute)
            }
        }
        is RestoredNavigation.Push -> navController.navigate(plan.route)
        is RestoredNavigation.PendingWriting -> {
            if (navController.currentDestination?.route != plan.tabRoute) {
                // Drop the hidden Writing stack rather than saving it so returning pushes once.
                navController.navigateShellRoot(plan.tabRoute, saveCurrentState = false)
            }
            if (plan.writingRoute != null) {
                writingTabController.openPendingWritingRoute(plan.writingRoute)
            } else {
                writingTabController.noteRestoredWritingSelection()
            }
        }
    }
}

internal fun applyStartRouteNavigation(
    navController: NavHostController,
    accountSheetState: AccountSheetState,
    writingTabController: WritingTabController,
    startRoute: String,
    isDemoActive: Boolean
) {
    if (isDemoActive &&
        (startRoute == Routes.Writing ||
            Routes.resolveFormerAccountRoute(startRoute) is LegacyAccountDestination.Writing)
    ) {
        writingTabController.revealWritingTabForSession()
    }
    Routes.legacyLaunchNavigation(
        startRoute,
        showsWriting = writingTabController.showsWritingTab
    )?.let { plan ->
        applyRestoredNavigation(navController, accountSheetState, writingTabController, plan)
    }
}

internal fun applyRestoredBackStack(
    navController: NavHostController,
    entries: List<androidx.navigation.NavBackStackEntry>,
    accountSheetState: AccountSheetState,
    writingTabController: WritingTabController
) {
    if (entries.isEmpty()) return
    val top = entries.last()
    val concreteTop = concreteBackStackRoute(top)
    val stack = entries.dropLast(1).map { it.destination.route } + concreteTop
    Routes.restoredNavigation(
        stack,
        concreteTop,
        showsWriting = writingTabController.showsWritingTab
    )?.let { plan ->
        applyRestoredNavigation(navController, accountSheetState, writingTabController, plan)
    }
}

internal fun evictHiddenWritingIfNeeded(
    navController: NavHostController,
    writingTabController: WritingTabController,
    handledRestoredRoute: Boolean,
    currentRoute: String?,
    showsWritingTab: Boolean,
    authState: io.github.cidy02.kudos.auth.AO3AuthState
) {
    if (!handledRestoredRoute) return
    val liveRoute = navController.currentDestination?.route ?: currentRoute
    if (liveRoute == Routes.Writing && !showsWritingTab && !writingTabController.showsWritingTab) {
        if (authState is io.github.cidy02.kudos.auth.AO3AuthState.Restoring) {
            writingTabController.noteRestoredWritingSelection()
        }
        navController.navigateShellRoot(Routes.Home, saveCurrentState = false)
    }
}

/** Reads live route and controller state, never the composition's captured values. */
internal fun applyReturnToWritingIfPending(
    navController: NavHostController,
    writingTabController: WritingTabController,
    username: () -> String?
) {
    if (navController.currentDestination?.route == Routes.Home &&
        writingTabController.consumeReturnToWritingRequest()
    ) {
        val pending = writingTabController.consumePendingWritingRoute()
        navController.navigateShellRoot(Routes.Writing, restoreTargetState = pending == null)
        val target = when (pending) {
            WritingRoute.Works -> Routes.accountList(
                NavArgCodecs.encodeAccountListType(io.github.cidy02.kudos.account.AccountListType.MyWorks)
            )
            WritingRoute.Drafts -> Routes.WritingDrafts
            WritingRoute.Series -> username()?.let { Routes.authorSeries(it) }
            WritingRoute.CollectionsAndChallenges -> Routes.AO3Collections
            null -> null
        }
        if (target != null && concreteBackStackRoute(navController.currentBackStackEntry) != target) {
            navController.navigate(target)
        }
    }
}

internal fun resolveSearchExitTab(searchReturnTab: String, showsWritingTab: Boolean): String =
    if (searchReturnTab == Routes.Writing && !showsWritingTab) Routes.Home else searchReturnTab

internal fun NavHostController.navigateShellRoot(
    route: String,
    saveCurrentState: Boolean = true,
    restoreTargetState: Boolean = true
) {
    navigate(route) {
        popUpTo(graph.findStartDestination().id) {
            saveState = saveCurrentState
        }
        launchSingleTop = true
        restoreState = restoreTargetState
    }
}
