package io.github.cidy02.kudos.app

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.automirrored.outlined.MenuBook
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Explore
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.outlined.Explore
import androidx.compose.material.icons.outlined.Home
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.saveable.Saver
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavType
import androidx.navigation.navArgument
import io.github.cidy02.kudos.account.AccountListType
import io.github.cidy02.kudos.network.ao3.account.AO3ChallengeKind
import java.net.URLEncoder
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

data class TopLevelDestination(
    val route: String,
    val label: String,
    val selectedIcon: ImageVector,
    val unselectedIcon: ImageVector
)

enum class AccountSheetRoute(val route: String) {
    Profile(Routes.Account),
    Inbox(Routes.AccountInbox),
    Preferences(Routes.AO3Preferences),
    Dashboard(Routes.AO3Dashboard),
    MoreOnAO3(Routes.AccountMoreOnAO3),
    Settings(Routes.Settings),
    BackupAndSync(Routes.Backup),
    SyncFolder(Routes.SyncFolder),
    About(Routes.About),
    Shortcuts(Routes.AccountShortcuts),
    Login(Routes.AccountLogin),
    NativeLogin(Routes.NativeLogin),
    BugReport(Routes.BugReport),
    QueueStorage(Routes.QueueStorage),
    AvailabilitySweep(Routes.AvailabilitySweep),
    LocalDrafts(Routes.LocalDrafts)
}

enum class WritingRoute {
    Works,
    Drafts,
    Series,
    CollectionsAndChallenges
}

enum class LibraryAO3Route {
    MarkedForLater,
    Bookmarks,
    Subscriptions,
    History
}

sealed interface LegacyAccountDestination {
    data class Account(val route: AccountSheetRoute) : LegacyAccountDestination
    data class Writing(val route: WritingRoute) : LegacyAccountDestination
    data class Library(val route: LibraryAO3Route) : LegacyAccountDestination
}

enum class LegacyAccountRoute(val destination: LegacyAccountDestination) {
    Dashboard(LegacyAccountDestination.Account(AccountSheetRoute.Dashboard)),
    Inbox(LegacyAccountDestination.Account(AccountSheetRoute.Inbox)),
    Preferences(LegacyAccountDestination.Account(AccountSheetRoute.Preferences)),
    MoreOnAO3(LegacyAccountDestination.Account(AccountSheetRoute.MoreOnAO3)),
    Settings(LegacyAccountDestination.Account(AccountSheetRoute.Settings)),
    Works(LegacyAccountDestination.Writing(WritingRoute.Works)),
    Drafts(LegacyAccountDestination.Writing(WritingRoute.Drafts)),
    Series(LegacyAccountDestination.Writing(WritingRoute.Series)),
    Collections(LegacyAccountDestination.Writing(WritingRoute.CollectionsAndChallenges)),
    MarkedForLater(LegacyAccountDestination.Library(LibraryAO3Route.MarkedForLater)),
    Bookmarks(LegacyAccountDestination.Library(LibraryAO3Route.Bookmarks)),
    Subscriptions(LegacyAccountDestination.Library(LibraryAO3Route.Subscriptions)),
    History(LegacyAccountDestination.Library(LibraryAO3Route.History))
}

data class RestoredTabSelection(
    val tabRoute: String,
    val presentsAccount: Boolean,
    val accountRoute: AccountSheetRoute? = if (presentsAccount) AccountSheetRoute.Profile else null
)

class AccountSheetState(
    initialIsPresenting: Boolean = false,
    initialPendingRoute: AccountSheetRoute? = null,
    initialRequestEpoch: Int = 0
) {
    var isPresentingAccount by mutableStateOf(initialIsPresenting)
        internal set
    var pendingAccountRoute by mutableStateOf(initialPendingRoute)
        internal set
    var requestEpoch by mutableStateOf(initialRequestEpoch)
        private set
    fun showAccount(route: AccountSheetRoute = AccountSheetRoute.Profile) {
        pendingAccountRoute = route
        requestEpoch += 1
        isPresentingAccount = true
    }

    fun consumePendingAccountRoute(): AccountSheetRoute? {
        val route = pendingAccountRoute
        pendingAccountRoute = null
        return route
    }

    fun dismissAccount() {
        isPresentingAccount = false
        pendingAccountRoute = null
    }

    companion object {
        /** One string so process death can put the sheet back. A mixed list is not a Bundle value. */
        val Saver = Saver<AccountSheetState, String>(
            save = { state ->
                val presenting = if (state.isPresentingAccount) "1" else "0"
                val pending = state.pendingAccountRoute?.name.orEmpty()
                "$presenting|$pending|${state.requestEpoch}"
            },
            restore = { raw ->
                val parts = raw.split('|', limit = 3)
                if (parts.size < 3) return@Saver null
                AccountSheetState(
                    initialIsPresenting = parts[0] == "1",
                    initialPendingRoute = parts[1].takeIf { it.isNotEmpty() }?.let { name ->
                        AccountSheetRoute.entries.firstOrNull { it.name == name }
                    },
                    initialRequestEpoch = parts[2].toIntOrNull() ?: return@Saver null
                )
            }
        )
    }
}

/**
 * What a restored back stack or a legacy launch should do.
 * [AccountSheet.popCount] is every consecutive account destination, popped together.
 */
sealed interface RestoredNavigation {
    data class AccountSheet(val route: AccountSheetRoute, val popCount: Int, val tabRoute: String) : RestoredNavigation
    data class SwitchTab(val tabRoute: String) : RestoredNavigation
    data class TabPush(val tabRoute: String, val pushRoute: String) : RestoredNavigation
    data class Push(val route: String) : RestoredNavigation
    data class PendingWriting(val tabRoute: String = Routes.Home, val writingRoute: WritingRoute? = null) : RestoredNavigation
}

/**
 * Back/predictive-back handler for the Account sheet: pops custom subpage back callbacks first,
 * then any pushed screen on the sheet's NavController stack, before dismissing the sheet itself.
 */
fun handleAccountSheetBack(
    customOnBack: (() -> Unit)?,
    canPopSheetStack: Boolean,
    popSheetStack: () -> Unit,
    dismissSheet: () -> Unit
) {
    when {
        customOnBack != null -> customOnBack()
        canPopSheetStack -> popSheetStack()
        else -> dismissSheet()
    }
}

object Routes {
    const val Home = "home"
    const val Library = "library"
    const val Writing = "writing"
    const val Browse = "browse"
    const val Account = "account"
    const val Search = "search"
    const val AccountLogin = "account-login"
    const val AO3Collections = "ao3-collections"
    const val AccountShortcuts = "account-shortcuts"
    const val WritingDrafts = "writing-drafts"
    /** iOS `WritingStatsView`: AO3's stats page for the signed-in account (WORK-14: your own Works' Stats). */
    const val WritingStats = "writing-stats"
    const val WritingWork = "writing-work?workId={workId}"
    fun writingWork(workId: Long? = null): String = workId?.let { "writing-work?workId=$it" } ?: "writing-work"
    const val WritingWorkNewDemo = "writing-work-new-demo"
    const val WritingWorkDraftDemo = "writing-work-draft-demo"
    const val WritingWorkPostedDemo = "writing-work-posted-demo"
    const val WritingChapterNewDraftDemo = "writing-chapter-new-draft-demo"
    const val WritingChapterDraftDemo = "writing-chapter-draft-demo"
    const val WritingEditorDemo = "writing-editor-demo"
    const val WritingEditorFixture = "writing-editor-fixture"
    /**
     * The whole-chapter editor for a manuscript on this device (iOS `LocalChapterEditorScreen`). No work id makes a new
     * manuscript; no chapter id opens the first chapter. The title is the work title shown until the work is read.
     */
    const val LocalDocument = "writing-local-document?workId={workId}&chapterId={chapterId}&title={title}"
    fun localDocument(workId: String? = null, chapterId: String? = null, title: String = ""): String = buildString {
        append("writing-local-document?workId=").append(encode(workId.orEmpty()))
        append("&chapterId=").append(encode(chapterId.orEmpty()))
        append("&title=").append(encode(title))
    }
    /** Documents' work folder (iOS `StudioWorkFilesView`), by its catalog id (`local:<UUID>` or `ao3:<id>`). */
    const val StudioWorkFiles = "writing-work-files?item={item}"
    fun studioWorkFiles(itemID: String): String = "writing-work-files?item=" + encode(itemID)
    /** The manuscript store's 30-day bin (iOS `StudioFilesRecentlyDeletedView`), apart from Library's [RecentlyDeleted]. */
    const val StudioRecentlyDeleted = "writing-recently-deleted"
    /** Account › Drafts on This Device (iOS `LocalDraftsView`), shown while the Rich Text beta is on. */
    const val LocalDrafts = "writing-local-drafts"
    const val Settings = "settings"
    const val Backup = "backup"
    /** iOS Settings › Library & Sync › Sync Folder, opened from the Backup page's summary row (DATA-12). */
    const val SyncFolder = "sync-folder"
    const val QueueStorage = "queue_storage"
    const val AvailabilitySweep = "availability_sweep"
    const val RecentlyDeleted = "recently-deleted"
    /**
     * Reading-queue browser (Safari-style switcher). Optional [queueId] pre-selects a
     * queue when opened from a Library shelf tile; omit for last-selected / Saved for Later.
     */
    private const val ARG_BROWSER_QUEUE_ID = "queueId"
    const val ReadingQueues = "reading-queues?queueId={$ARG_BROWSER_QUEUE_ID}"
    fun readingQueues(initialQueueId: String? = null): String =
        if (initialQueueId.isNullOrBlank()) {
            "reading-queues"
        } else {
            "reading-queues?queueId=${encode(initialQueueId)}"
        }
    const val ReadingStatistics = "reading-statistics"
    const val Collections = "collections"
    const val AO3Dashboard = "ao3-dashboard"
    const val About = "about"
    const val NativeLogin = "native-login"
    const val AO3Preferences = "ao3-preferences"
    const val AccountMoreOnAO3 = "account-more-on-ao3"
    const val AccountInbox = "account-inbox"
    const val BugReport = "bug-report"

    // --- Routes carrying a per-back-stack-entry argument (T-90) ---
    //
    // Each of these used to be a shared mutable Compose var in AppNavHost that every
    // instance of the route read from - so navigating to the same route twice with
    // different content, then pressing Back through both entries, showed the wrong
    // (most recently set) content on the older entry. The var is gone; the value now
    // travels as a real navigation argument, tied to that specific back-stack entry.
    // AndroidX Navigation's own string-route matching already percent-decodes a path
    // segment once when it populates NavBackStackEntry.arguments (confirmed empirically
    // in RoutesNavigationTest, not just assumed) - so encode() must only run on the way
    // IN, and routeArg() must NOT decode again on the way out, or a literal '+'/':' gets
    // silently corrupted by a second decode pass. URLEncoder's own '+'-for-space form
    // encoding is also wrong here for the same reason (Navigation's decode is
    // percent-only, not form-encoding-aware) - normalize '+' to '%20' after encoding so
    // the single decode pass Navigation performs is standard percent-decoding, not form
    // decoding.
    private fun encode(value: String) = URLEncoder.encode(value, "UTF-8").replace("+", "%20")

    private const val ARG_WORK_SOURCE = "workSource"
    /** Navigation's name for the AO3 chapter id a chapter link carries; the address says `chapter=`. */
    const val ARG_WORK_LINKED_CHAPTER = "linkedChapter"
    const val WorkDetail = "work-detail/{$ARG_WORK_SOURCE}?chapter={$ARG_WORK_LINKED_CHAPTER}"

    /**
     * [linkedChapterId] is the AO3 chapter id of a `/works/<id>/chapters/<chapterId>` link (iOS
     * `WorkDetailView.linkedChapterID`): Read then opens the reader at that chapter.
     */
    fun workDetail(encodedSource: String, linkedChapterId: Long? = null) =
        "work-detail/${encode(encodedSource)}" +
            (linkedChapterId?.takeIf { it > 0 }?.let { "?chapter=$it" } ?: "")

    /** The positive AO3 chapter id a Work Detail entry was opened with, or null. */
    fun workDetailLinkedChapter(entry: NavBackStackEntry): Long? =
        routeArg(entry, ARG_WORK_LINKED_CHAPTER)?.toLongOrNull()?.takeIf { it > 0 }

    private const val ARG_READER_WORK_ID = "workId"
    const val Reader = "reader/{$ARG_READER_WORK_ID}"
    fun reader(workId: String) = "reader/${encode(workId)}"

    private const val ARG_COMMENT_WORK_ID = "commentWorkId"
    /**
     * The name inside the braces, which is the name Navigation stores the value under; the
     * address says `focused=`. The destination registered and read "focused", so an Inbox
     * row's comment id never arrived and the first page was shown (audit A18-3).
     */
    const val ARG_COMMENT_FOCUSED_ID = "focusedCommentId"
    private const val ARG_COMMENT_CHAPTER_POSITION = "chapterPosition"
    const val Comments =
        "comments/{$ARG_COMMENT_WORK_ID}?focused={$ARG_COMMENT_FOCUSED_ID}" +
            "&chapter={$ARG_COMMENT_CHAPTER_POSITION}&compose={compose}&session={session}"

    /**
     * [chapterPosition] is a 1-based AO3 story-chapter (iOS
     * `CommentsModel.initialChapterPosition`), sent by the reader's Comments
     * button so the thread opens on the chapter being read.
     */
    fun comments(workId: Long, focusedCommentId: Long? = null, chapterPosition: Int? = null, composes: Boolean = false,
        session: Int? = null): String {
        val query = buildList {
            focusedCommentId?.let { add("focused=$it") }
            chapterPosition?.let { add("chapter=$it") }
            if (composes) add("compose=true")
            session?.let { add("session=$it") }
        }
        return "comments/$workId" + if (query.isEmpty()) "" else "?" + query.joinToString("&")
    }

    private const val ARG_HOME_SECTION = "homeSection"
    const val HomeSection = "home-section/{$ARG_HOME_SECTION}?selecting={selecting}&selection={selection}"
    fun homeSection(sectionId: String, isSelecting: Boolean = false, selection: Set<String> = emptySet()): String {
        var base = "home-section/${encode(sectionId)}"
        val params = mutableListOf<String>()
        if (isSelecting) params.add("selecting=true")
        if (selection.isNotEmpty()) params.add("selection=${encode(selection.joinToString(","))}")
        if (params.isNotEmpty()) {
            base += "?" + params.joinToString("&")
        }
        return base
    }

    private const val ARG_LIBRARY_SECTION = "librarySection"
    const val LibrarySection = "library-section/{$ARG_LIBRARY_SECTION}"
    fun librarySection(sectionId: String) = "library-section/${encode(sectionId)}"

    private const val ARG_ACCOUNT_LIST_TYPE = "listType"
    const val AccountList = "account-list/{$ARG_ACCOUNT_LIST_TYPE}"
    fun accountList(encodedType: String) = "account-list/${encode(encodedType)}"

    private const val ARG_CATEGORY_NAME = "categoryName"
    private const val ARG_CATEGORY_FANDOMS_PATH = "categoryFandomsPath"
    const val BrowseFandoms = "browse-fandoms/{$ARG_CATEGORY_NAME}/{$ARG_CATEGORY_FANDOMS_PATH}"
    fun browseFandoms(name: String, fandomsPath: String) =
        "browse-fandoms/${encode(name)}/${encode(fandomsPath)}"

    private const val ARG_FANDOM_NAME = "fandomName"
    const val BrowseWorks = "browse-works/{$ARG_FANDOM_NAME}?fandoms={fandoms}"
    fun browseWorks(fandomName: String, includedFandoms: List<String> = emptyList()): String {
        val route = "browse-works/${encode(fandomName)}"
        return if (includedFandoms.isEmpty()) route else "$route?fandoms=${encode(Json.encodeToString(includedFandoms))}"
    }

    private const val ARG_WEB_URL = "url"
    const val WebFallback = "web-fallback/{$ARG_WEB_URL}"
    fun webFallback(url: String) = "web-fallback/${encode(url)}"

    private const val ARG_QUEUE_ID = "queueId"
    const val QueueDetail = "queue-detail/{$ARG_QUEUE_ID}"
    fun queueDetail(queueId: String) = "queue-detail/${encode(queueId)}"

    private const val ARG_COLLECTION_ID = "collectionId"
    const val CollectionDetail = "collection-detail/{$ARG_COLLECTION_ID}"
    fun collectionDetail(collectionId: String) = "collection-detail/${encode(collectionId)}"

    private const val ARG_AO3_COLLECTION_SLUG = "collectionSlug"
    private const val ARG_AO3_COLLECTION_TITLE = "collectionTitle"
    const val AO3CollectionDetail = "ao3-collection-detail/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}"
    const val AO3CollectionItems = "ao3-collection-items/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&tab={tab}"
    const val AO3ChallengeSettings = "ao3-challenge-settings/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&owner={owner}&kind={kind}"
    const val AO3ChallengeAssignments = "ao3-challenge-assignments/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&owner={owner}&maintainer={maintainer}&closed={closed}&kind={kind}"
    const val AO3ChallengeSignUps = "ao3-challenge-sign-ups/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&owner={owner}&maintainer={maintainer}&kind={kind}"
    const val AO3ChallengeSignUp = "ao3-challenge-sign-up/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&id={signUpId}"
    const val AO3PromptMeme = "ao3-prompt-meme/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&owner={owner}&kind={kind}"
    const val AO3TagSet = "ao3-tag-set/{tagSetId}?title={tagSetTitle}&moderator={moderator}"
    const val AO3CollectionMaintainers = "ao3-collection-maintainers/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}"
    const val AO3UserCollectionItems = "ao3-user-collection-items"
    const val AO3CollectionModeration = "ao3-collection-moderation/{$ARG_AO3_COLLECTION_SLUG}?title={$ARG_AO3_COLLECTION_TITLE}&owner={owner}"
    const val AO3CollectionForm = "ao3-collection-form?slug={$ARG_AO3_COLLECTION_SLUG}"
    fun ao3CollectionForm(slug: String? = null) = if (slug == null) "ao3-collection-form"
        else "ao3-collection-form?slug=${encode(slug)}"
    fun ao3CollectionItems(slug: String, title: String, tab: String? = null) =
        "ao3-collection-items/${encode(slug)}?title=${encode(title)}" + if (tab == null) "" else "&tab=${encode(tab)}"
    fun ao3CollectionModeration(slug: String, title: String, viewerIsOwner: Boolean) =
        "ao3-collection-moderation/${encode(slug)}?title=${encode(title)}&owner=$viewerIsOwner"
    fun ao3ChallengeSettings(slug: String, title: String, viewerIsOwner: Boolean, kind: AO3ChallengeKind? = null) =
        "ao3-challenge-settings/${encode(slug)}?title=${encode(title)}&owner=$viewerIsOwner${kindQuery(kind)}"
    fun ao3ChallengeAssignments(slug: String, title: String = "", viewerIsOwner: Boolean = false,
        viewerIsMaintainer: Boolean = false, knownClosed: Boolean? = null, kind: AO3ChallengeKind? = null) =
        "ao3-challenge-assignments/${encode(slug)}?title=${encode(title)}&owner=$viewerIsOwner&maintainer=$viewerIsMaintainer&closed=${knownClosed?.toString() ?: "unknown"}${kindQuery(kind)}"
    fun ao3ChallengeSignUps(slug: String, title: String = "", viewerIsOwner: Boolean = false,
        viewerIsMaintainer: Boolean = false, kind: AO3ChallengeKind? = null) =
        "ao3-challenge-sign-ups/${encode(slug)}?title=${encode(title)}&owner=$viewerIsOwner&maintainer=$viewerIsMaintainer${kindQuery(kind)}"
    fun ao3ChallengeSignUp(slug: String, title: String = "", id: Int? = null) =
        "ao3-challenge-sign-up/${encode(slug)}?title=${encode(title)}" + if (id == null) "" else "&id=$id"
    fun ao3PromptMeme(slug: String, title: String = "", viewerIsOwner: Boolean = false, kind: AO3ChallengeKind? = null) =
        "ao3-prompt-meme/${encode(slug)}?title=${encode(title)}&owner=$viewerIsOwner${kindQuery(kind)}"
    /** Absent from the address when the collection page did not name a challenge kind. */
    private fun kindQuery(kind: AO3ChallengeKind?) = kind?.let { "&kind=${it.fieldPrefix}" }.orEmpty()
    fun challengeKindFromRoute(raw: String?): AO3ChallengeKind? =
        AO3ChallengeKind.entries.firstOrNull { it.fieldPrefix == raw }
    fun ao3TagSet(id: Int, title: String = "", isModerator: Boolean = false) =
        "ao3-tag-set/$id?title=${encode(title)}&moderator=$isModerator"
    fun ao3CollectionMaintainers(slug: String, title: String) =
        "ao3-collection-maintainers/${encode(slug)}?title=${encode(title)}"
    fun ao3CollectionDetail(slug: String, title: String? = null) =
        if (title.isNullOrBlank()) "ao3-collection-detail/${encode(slug)}"
        else "ao3-collection-detail/${encode(slug)}?title=${encode(title)}"

    private const val ARG_AUTHOR_NAME = "authorName"
    const val AuthorWorks = "author-works/{$ARG_AUTHOR_NAME}"
    fun authorWorks(authorName: String) = "author-works/${encode(authorName)}"

    private const val ARG_AUTHOR_USERNAME = "authorUsername"
    const val AuthorSeries = "author-series/{$ARG_AUTHOR_USERNAME}"
    fun authorSeries(username: String) = "author-series/${encode(username)}"
    const val AuthorAbout = "author-about/{$ARG_AUTHOR_USERNAME}"
    fun authorAbout(route: io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute): String =
        "author-about/${encode(route.pseud?.let { "${it} (${route.username})" } ?: route.username)}"
    const val AuthorProfile = "author-profile/{$ARG_AUTHOR_USERNAME}?tab={tab}&view={view}"
    /** [view] is [io.github.cidy02.kudos.author.AuthorSeeAll.view]: Works as Gifts or as Most Kudos. */
    fun authorProfile(
        username: String,
        initialTab: io.github.cidy02.kudos.author.AuthorTab? = null,
        view: String? = null
    ): String {
        val query = listOfNotNull(initialTab?.let { "tab=${it.name}" }, view?.let { "view=$it" })
        return "author-profile/${encode(username)}" + if (query.isEmpty()) "" else query.joinToString("&", "?")
    }

    fun authorProfileInitialTab(value: String?): io.github.cidy02.kudos.author.AuthorTab? =
        io.github.cidy02.kudos.author.AuthorTab.entries.firstOrNull { it.name == value }

    /** Existing author destinations carry AO3's pseud (account) byline through navigation. */
    fun authorProfile(
        route: io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute,
        initialTab: io.github.cidy02.kudos.author.AuthorTab? = null,
        view: String? = null
    ): String = authorProfile(route.pseud?.let { "$it (${route.username})" } ?: route.username, initialTab, view)

    private const val ARG_SERIES_URL = "seriesUrl"
    const val SeriesWorks = "series-works/{$ARG_SERIES_URL}?facts={facts}"
    fun seriesWorks(seriesUrl: String) = "series-works/${encode(seriesUrl)}"
    fun seriesWorks(series: io.github.cidy02.kudos.network.ao3.author.AO3AuthorSeriesSummary): String =
        seriesWorks(series.url) + "?facts=" + encode(seriesCardFacts(series))

    private const val ARG_TAG_NAME = "tagName"
    const val TagWorks = "tag-works/{$ARG_TAG_NAME}"
    fun tagWorks(tagName: String) = "tag-works/${encode(tagName)}"

    fun routeArg(entry: NavBackStackEntry, name: String): String? =
        entry.arguments?.getString(name)

    fun navArgOf(name: String) = navArgument(name) { type = NavType.StringType }

    /**
     * Core tabs in the navigation bar. `Writing` appears only when the Writing-tab rule
     * says the signed-in account writes (A-513 / iOS T-513).
     */
    fun topLevelDestinations(showsWriting: Boolean): List<TopLevelDestination> = buildList {
        add(
            TopLevelDestination(
                route = Home,
                label = "Home",
                selectedIcon = Icons.Filled.Home,
                unselectedIcon = Icons.Outlined.Home
            )
        )
        add(
            TopLevelDestination(
                route = Library,
                label = "Library",
                selectedIcon = Icons.AutoMirrored.Filled.MenuBook,
                unselectedIcon = Icons.AutoMirrored.Outlined.MenuBook
            )
        )
        if (showsWriting) {
            add(
                TopLevelDestination(
                    route = Writing,
                    label = "Writing",
                    selectedIcon = Icons.Filled.Edit,
                    unselectedIcon = Icons.Outlined.Edit
                )
            )
        }
        add(
            TopLevelDestination(
                route = Browse,
                label = "Browse",
                selectedIcon = Icons.Filled.Explore,
                unselectedIcon = Icons.Outlined.Explore
            )
        )
    }

    fun titleFor(route: String?): String {
        return when (route) {
            Home -> "Kudos"
            Library -> "Library"
            Writing -> "Writing"
            Browse -> "Browse"
            Account -> "Account"
            Search -> "Search"
            WorkDetail -> "Work"
            Reader -> "Reader"
            Comments -> "Comments"
            AccountLogin -> "Log In to AO3"
            AccountList -> "Account List"
            AO3Collections -> "My Collections"
            AccountShortcuts -> "Shortcuts"
            WritingDrafts -> "Drafts"
            WritingStats -> "Stats"
            WritingWork -> "Edit work"
            WritingWorkNewDemo -> "New work"
            WritingWorkDraftDemo -> "Draft"
            WritingWorkPostedDemo -> "Edit work"
            WritingChapterNewDraftDemo -> "Add chapter"
            WritingChapterDraftDemo -> "Edit chapter"
            WritingEditorDemo, WritingEditorFixture -> "Chapter text"
            LocalDocument -> "Document"
            StudioWorkFiles -> "Work Files"
            StudioRecentlyDeleted -> "Recently Deleted"
            LocalDrafts -> "Drafts on This Device"
            AO3CollectionItems -> "Collection items"
            AO3ChallengeSettings -> "Challenge"
            AO3ChallengeAssignments -> "Assignments"
            AO3ChallengeSignUps -> "Sign-ups"
            AO3ChallengeSignUp -> "Your sign-up"
            AO3PromptMeme -> "Prompts"
            AO3TagSet -> "Tag set"
            AO3CollectionMaintainers -> "Maintainers"
            AO3UserCollectionItems -> "Collection items"
            AO3CollectionModeration -> "Moderation"
            AO3CollectionForm -> "Collection settings"
            Settings -> "Settings"
            Backup -> "Backup"
            SyncFolder -> "Sync Folder"
            AvailabilitySweep -> "Check Availability"
            BrowseFandoms -> "Fandoms"
            BrowseWorks -> "Works"
            WebFallback -> "AO3"
            RecentlyDeleted -> "Recently Deleted"
            ReadingQueues -> "Reading Queues"
            QueueDetail -> "Queue"
            ReadingStatistics -> "Reading Insights"
            Collections -> "Collections"
            CollectionDetail -> "Collection"
            AuthorWorks -> "Author"
            AuthorAbout -> "About"
            AuthorProfile -> "Author"
            AuthorSeries -> "Series"
            SeriesWorks -> "Series"
            TagWorks -> "Works"
            AO3Dashboard -> "My Dashboard"
            About -> "About"
            NativeLogin -> "Log In to AO3"
            AO3Preferences -> "AO3 Preferences"
            AccountMoreOnAO3 -> "More on AO3"
            AccountInbox -> "Inbox"
            HomeSection -> "Section"
            LibrarySection -> "Library"
            BugReport -> "Report a Bug"
            else -> "Kudos"
        }
    }

    fun isTopLevel(route: String?, showsWriting: Boolean = true): Boolean =
        topLevelDestinations(showsWriting).any { it.route == route }

    /** The core tabs plus Search. Pushed screens are not roots, so the navigation bar hides. */
    fun isShellRoot(route: String?, showsWriting: Boolean = true): Boolean =
        route == Search || isTopLevel(route, showsWriting)

    /**
     * Large inline title for a shell root. Account has none (its gear floats).
     * Home matches iOS `navigationTitle("Home")`. Search replaces the large title
     * with the field in its own chrome.
     */
    fun shellTitle(route: String?): String? = when (route) {
        Home -> "Home"
        Library -> "Library"
        Writing -> "Writing"
        Browse -> "Browse"
        else -> null
    }

    fun accountSheetRoute(route: String?): AccountSheetRoute? {
        if (route == null) return null
        val base = route.substringBefore("?").substringBefore("/")
        return AccountSheetRoute.entries.firstOrNull {
            it.route == route || it.route.substringBefore("?").substringBefore("/") == base
        }
    }

    /**
     * Only the restored Account hub is stolen into the sheet. Inbox and Log In stay
     * where Writing pushed them.
     */
    fun shouldInterceptAccountRoute(route: String?, isInitialRestore: Boolean): Boolean =
        isInitialRestore && route?.substringBefore("?")?.substringBefore("/") == Account

    /**
     * Top of a restored Home → Account → Inbox|Settings run, or null when the run
     * does not include the Account hub (Writing → Inbox, Writing → Log In).
     */
    fun restoredAccountSheet(stackFromRoot: List<String?>): AccountSheetRoute? {
        val run = ArrayList<AccountSheetRoute>()
        for (route in stackFromRoot.asReversed()) {
            val sheet = accountSheetRoute(route) ?: break
            run.add(sheet)
        }
        if (run.none { shouldInterceptAccountRoute(it.route, isInitialRestore = true) }) return null
        return run.firstOrNull()
    }

    /** How many consecutive account destinations to pop so one pop cannot reopen the sheet. */
    fun restoredAccountPopCount(stackFromRoot: List<String?>): Int {
        if (restoredAccountSheet(stackFromRoot) == null) return 0
        var count = 0
        for (route in stackFromRoot.asReversed()) {
            if (accountSheetRoute(route) == null) break
            count++
        }
        return count
    }

    /** Process-death / upgrade back stack. Does not move Writing's Inbox or Log In. */
    fun restoredNavigation(
        stackFromRoot: List<String?>,
        concreteTop: String?,
        showsWriting: Boolean = false
    ): RestoredNavigation? {
        val sheet = restoredAccountSheet(stackFromRoot)
        if (sheet != null) {
            return RestoredNavigation.AccountSheet(sheet, restoredAccountPopCount(stackFromRoot), Home)
        }
        if (concreteTop == Writing && !showsWriting) {
            return RestoredNavigation.PendingWriting(tabRoute = Home, writingRoute = null)
        }
        val hasLegacyAccountRoot = stackFromRoot.any {
            it?.substringBefore("?")?.substringBefore("/") == Account
        }
        val hasWritingRoot = stackFromRoot.any {
            it?.substringBefore("?")?.substringBefore("/") == Writing
        }
        return when (val legacy = resolveFormerAccountRoute(concreteTop)) {
            is LegacyAccountDestination.Writing -> when {
                hasLegacyAccountRoot ->
                    if (showsWriting) {
                        concreteTop?.let { RestoredNavigation.TabPush(Writing, it) }
                    } else {
                        RestoredNavigation.PendingWriting(tabRoute = Home, writingRoute = legacy.route)
                    }
                hasWritingRoot && !showsWriting ->
                    RestoredNavigation.PendingWriting(tabRoute = Home, writingRoute = legacy.route)
                else -> null
            }
            is LegacyAccountDestination.Library ->
                if (hasLegacyAccountRoot) concreteTop?.let { RestoredNavigation.TabPush(Library, it) } else null
            is LegacyAccountDestination.Account, null -> null
        }
    }

    /** Debug `nav:` launch and other explicit legacy routes, including Inbox → the sheet. */
    fun legacyLaunchNavigation(route: String, showsWriting: Boolean = false): RestoredNavigation? {
        if (route == Writing && !showsWriting) {
            return RestoredNavigation.PendingWriting(tabRoute = Home, writingRoute = null)
        }
        val restored = restoredSelection(route, showsWriting = showsWriting)
        return when (val legacy = resolveFormerAccountRoute(route)) {
            is LegacyAccountDestination.Account ->
                RestoredNavigation.AccountSheet(legacy.route, popCount = 0, tabRoute = restored.tabRoute)
            is LegacyAccountDestination.Writing ->
                if (showsWriting) {
                    RestoredNavigation.TabPush(Writing, route)
                } else {
                    RestoredNavigation.PendingWriting(tabRoute = Home, writingRoute = legacy.route)
                }
            is LegacyAccountDestination.Library -> RestoredNavigation.TabPush(Library, route)
            null -> when {
                route != restored.tabRoute -> RestoredNavigation.Push(route)
                restored.tabRoute != Home -> RestoredNavigation.SwitchTab(restored.tabRoute)
                else -> null
            }
        }
    }

    /** Routes the Account sheet may host. Everything else is a tab jump on the main graph. */
    fun belongsOnAccountSheet(route: String): Boolean = accountSheetRoute(route) != null

    /** Marked for Later, Bookmarks, History and Subscriptions live on Library. Works live on Writing (or Home while hidden). */
    fun shellRootForAccountList(type: AccountListType, showsWriting: Boolean = true): String = when (type) {
        AccountListType.MarkedForLater,
        AccountListType.Bookmarks,
        AccountListType.History,
        AccountListType.Subscriptions -> Library
        AccountListType.MyWorks,
        is AccountListType.Collection -> if (showsWriting) Writing else Home
    }

    fun libraryFilterRoot(): String = Library

    /** Login "Open AO3" and other in-sheet web links leave for Browse on the main graph. */
    fun externalWebJump(url: String): Pair<String, String> = Browse to webFallback(url)

    fun resolveFormerAccountRoute(route: String?): LegacyAccountDestination? {
        if (route == null) return null
        accountSheetRoute(route)?.let { return LegacyAccountDestination.Account(it) }
        val base = route.substringBefore("?").substringBefore("/")
        return when (base) {
            WritingDrafts -> LegacyAccountDestination.Writing(WritingRoute.Drafts)
            AO3Collections -> LegacyAccountDestination.Writing(WritingRoute.CollectionsAndChallenges)
            AuthorSeries.substringBefore("/") -> LegacyAccountDestination.Writing(WritingRoute.Series)
            "account-list" -> {
                val arg = route.substringAfter("account-list/", missingDelimiterValue = "")
                when (arg) {
                    "MyWorks" -> LegacyAccountDestination.Writing(WritingRoute.Works)
                    "MarkedForLater" -> LegacyAccountDestination.Library(LibraryAO3Route.MarkedForLater)
                    "Bookmarks" -> LegacyAccountDestination.Library(LibraryAO3Route.Bookmarks)
                    "Subscriptions" -> LegacyAccountDestination.Library(LibraryAO3Route.Subscriptions)
                    "History" -> LegacyAccountDestination.Library(LibraryAO3Route.History)
                    else -> null
                }
            }
            else -> null
        }
    }

    fun restoredSelection(rawRoute: String?, showsWriting: Boolean = false): RestoredTabSelection {
        val sheetRoute = accountSheetRoute(rawRoute)
        if (sheetRoute != null) {
            return RestoredTabSelection(
                tabRoute = Home,
                presentsAccount = true,
                accountRoute = sheetRoute
            )
        }
        if (rawRoute == Writing && !showsWriting) {
            return RestoredTabSelection(
                tabRoute = Home,
                presentsAccount = false,
                accountRoute = null
            )
        }
        if (rawRoute != null && isShellRoot(rawRoute, showsWriting = showsWriting)) {
            return RestoredTabSelection(
                tabRoute = rawRoute,
                presentsAccount = false,
                accountRoute = null
            )
        }
        return RestoredTabSelection(
            tabRoute = Home,
            presentsAccount = false,
            accountRoute = null
        )
    }

    /**
     * Pushed screens that draw their own SubjectHeaderBlock (kicker, rule, large title).
     * These screens drop the top title bar and float the back button and toolbar circles
     * over the wash on a single row.
     */
    fun hasSubjectHeader(route: String?): Boolean {
        if (route == null) return false
        val base = route.substringBefore("?").substringBefore("/")
        return base == ReadingQueues.substringBefore("?").substringBefore("/") ||
            base == Backup || base == SyncFolder || base == AccountShortcuts || base == WritingDrafts || base == WritingWork.substringBefore("?") || base == WritingWorkNewDemo || base == WritingWorkDraftDemo ||
            base == WritingWorkPostedDemo || base == WritingChapterNewDraftDemo || base == WritingChapterDraftDemo || base == WritingEditorDemo || base == WritingEditorFixture ||
            base == LocalDocument.substringBefore("?") ||
            base == QueueDetail.substringBefore("?").substringBefore("/") ||
            base == Collections.substringBefore("?").substringBefore("/") ||
            base == CollectionDetail.substringBefore("?").substringBefore("/") ||
            base == AO3CollectionItems.substringBefore("?").substringBefore("/") ||
            base == AO3ChallengeSettings.substringBefore("?").substringBefore("/") ||
            base == AO3ChallengeAssignments.substringBefore("?").substringBefore("/") ||
            base == AO3ChallengeSignUps.substringBefore("?").substringBefore("/") ||
            base == AO3ChallengeSignUp.substringBefore("?").substringBefore("/") ||
            base == AO3PromptMeme.substringBefore("?").substringBefore("/") ||
            base == AO3TagSet.substringBefore("?").substringBefore("/") ||
            base == AO3CollectionMaintainers.substringBefore("?").substringBefore("/") ||
            base == AO3UserCollectionItems ||
            base == AO3CollectionModeration.substringBefore("?").substringBefore("/") ||
            base == AO3CollectionForm.substringBefore("?") ||
            base == AO3CollectionDetail.substringBefore("?").substringBefore("/") ||
            base == BrowseWorks.substringBefore("?").substringBefore("/") ||
            base == SeriesWorks.substringBefore("?").substringBefore("/") ||
            base == RecentlyDeleted.substringBefore("?").substringBefore("/") ||
            base == LibrarySection.substringBefore("?").substringBefore("/")
    }

    /**
     * Screens that hide the floating tab bar, as iOS does. On iOS `subjectScreenWash`,
     * `SubjectScreenChrome` and `SettingsPageForm` all apply `hidesFloatingTabBar()`;
     * only the selectable lists opt back in with `.toolbar(isSelecting ? .hidden :
     * .automatic, for: .tabBar)` (queue page and organizer, Recently Deleted, a
     * collection, Home and Library section lists), so those keep it.
     */
    private val tabBarHiddenBases: Set<String> = listOf(
        AccountShortcuts, AO3Collections, WritingDrafts, WritingStats, WritingWork, WritingWorkNewDemo, WritingWorkDraftDemo, WritingWorkPostedDemo,
        WritingChapterNewDraftDemo, WritingChapterDraftDemo,
        WritingEditorDemo, WritingEditorFixture, LocalDocument, SeriesWorks, AuthorProfile, AuthorAbout, AuthorSeries, AuthorWorks, Comments, Reader,
        WorkDetail, // WorkDetailView
        Search, // SearchView explicitly hides its tab bar
        BrowseFandoms, BrowseWorks, TagWorks, // FandomListView, NativeBrowseView
        Settings, Backup, SyncFolder, QueueStorage, AvailabilitySweep, About, BugReport, // SettingsPageForm
        AO3Preferences, AO3Dashboard, AccountList, AccountMoreOnAO3, AccountInbox, AO3CollectionDetail, AO3CollectionItems, AO3ChallengeSettings, AO3ChallengeAssignments, AO3ChallengeSignUps, AO3ChallengeSignUp, AO3PromptMeme, AO3TagSet, AO3CollectionMaintainers, AO3UserCollectionItems, AO3CollectionModeration, AO3CollectionForm, // Account screens and AO3 lists
        Collections, // LibraryEntityGridView
        QueueDetail, // ReadingQueueSettingsView
        ReadingStatistics // ReadingInsightsView
    ).map { it.substringBefore("?").substringBefore("/") }.toSet()

    fun hidesTabBar(route: String?): Boolean =
        route != null && route.substringBefore("?").substringBefore("/") in tabBarHiddenBases
}

/** Work Detail presented over this work's reader returns to that live reader. */
internal fun androidx.navigation.NavController.openReaderFromWorkDetail(workId: String): Boolean {
    val previous = previousBackStackEntry
    return if (previous?.destination?.route == Routes.Reader && Routes.routeArg(previous, "workId") == workId) {
        popBackStack()
    } else {
        navigate(Routes.reader(workId))
        true
    }
}
