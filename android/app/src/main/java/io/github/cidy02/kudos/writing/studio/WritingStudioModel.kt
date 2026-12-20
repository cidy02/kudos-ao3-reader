package io.github.cidy02.kudos.writing.studio

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3UserStats
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxItem
import io.github.cidy02.kudos.network.ao3.inbox.AO3InboxPage
import io.github.cidy02.kudos.network.ao3.writing.AO3DraftsPage
import io.github.cidy02.kudos.writing.store.uuidString
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive

/** The account Writing Studio is showing: a username when signed in, and the session generation. */
data class StudioAuth(val username: String?, val generation: Int) {
    val isSignedIn: Boolean get() = username != null
}

/** What Writing Studio reads. The app wires the store, day log and AO3 repositories; tests pass fakes. */
interface StudioDataSource {
    suspend fun daySnapshot(now: Instant): StudioDayLogSnapshot
    suspend fun localDocuments(): List<StudioLocalDocumentSummary>
    suspend fun loadDrafts(): AO3Result<AO3DraftsPage>
    /** The account's own stats page; null when there is no such page to read. */
    suspend fun loadStats(username: String, bypassCache: Boolean): AO3Result<AO3UserStats>?
    suspend fun loadInbox(bypassCache: Boolean): AO3Result<AO3InboxPage>
}

/** iOS `AO3InboxModel.phase` as the Overview glance reads it. */
sealed interface StudioInboxPhase {
    data object Idle : StudioInboxPhase
    data object Loading : StudioInboxPhase
    data class Loaded(val items: List<AO3InboxItem>, val unreadCount: Int?) : StudioInboxPhase
    data class Failed(val message: String) : StudioInboxPhase
}

/**
 * The state and loading rules of iOS `WritingStudioView` (T-574): local progress and manuscripts, AO3 drafts, stats and
 * the inbox's first page, each AO3 read under [StudioAO3Load]'s 15-minute rule. Showing the tab, a section or a card is
 * never a reason to read AO3 again; a sign-in, an account switch, a retry, pull to refresh or the window passing is.
 *
 * Main-confined Compose state. The screen runs [reloadLocalState], [activateAO3State] and [loadStats] from effects keyed
 * like iOS's `.task(id:)`, so a newer key cancels the older load.
 */
class WritingStudioModel(
    private val source: StudioDataSource,
    private val auth: () -> StudioAuth,
    private val clock: () -> Instant = { Instant.now() },
) {
    var now: Instant by mutableStateOf(clock())
        private set
    var daySnapshot: StudioDayLogSnapshot by mutableStateOf(StudioDayLogSnapshot.EMPTY)
        private set
    var localDocuments: List<StudioLocalDocumentSummary> by mutableStateOf(emptyList())
        private set
    var localReload: Int by mutableIntStateOf(0)
        private set

    var drafts: AO3DraftsPage? by mutableStateOf(null)
        private set
    var draftsError: String? by mutableStateOf(null)
        private set
    var isLoadingDrafts: Boolean by mutableStateOf(false)
        private set
    var draftsReload: Int by mutableIntStateOf(0)
        private set
    var draftsStamp: StudioAO3Load.Stamp = StudioAO3Load.Stamp()
        private set

    var stats: AO3UserStats? by mutableStateOf(null)
        private set
    var statsError: String? by mutableStateOf(null)
        private set
    var isLoadingStats: Boolean by mutableStateOf(false)
        private set
    var statsReload: Int by mutableIntStateOf(0)
        private set
    var statsStamp: StudioAO3Load.Stamp = StudioAO3Load.Stamp()
        private set
    private var activeStatsRequest: Any? = null

    var inboxPhase: StudioInboxPhase by mutableStateOf(StudioInboxPhase.Idle)
        private set
    private var inboxAccount: StudioAuth? = null

    // region Local

    fun noteLocalChange() { localReload += 1 }

    /** iOS `reloadLocalState`: today's progress and the newest manuscripts. A failed read keeps what is on screen. */
    suspend fun reloadLocalState() {
        val current = clock()
        now = current
        runCatchingNonCancel { source.daySnapshot(current) }?.let { daySnapshot = it }
        runCatchingNonCancel { source.localDocuments() }?.let { localDocuments = it }
    }

    /** iOS `.NSCalendarDayChanged` and becoming active: a new day redraws the strip. */
    fun touchNow() { now = clock() }

    // endregion

    // region AO3

    /** iOS `syncProfileModel`'s signed-out branch: forget the account's AO3 state. */
    fun resetIfSignedOut() {
        if (auth().isSignedIn) return
        drafts = null
        draftsError = null
        isLoadingDrafts = false
        draftsStamp = StudioAO3Load.Stamp()
        stats = null
        statsError = null
        isLoadingStats = false
        activeStatsRequest = null
        statsStamp = StudioAO3Load.Stamp()
        inboxPhase = StudioInboxPhase.Idle
        inboxAccount = null
    }

    /** iOS `activateAO3State`: the inbox (only when drafts are due), then drafts. */
    suspend fun activateAO3State() {
        val account = auth()
        if (!account.isSignedIn) {
            loadDrafts()
            return
        }
        val current = clock()
        val shouldFetch = StudioAO3Load.shouldLoad(draftsStamp, current, account.generation, account.username,
            draftsReload, force = false)
        if (shouldFetch) {
            val loadedAt = draftsStamp.loadedAt
            val sameAccount = loadedAt != null &&
                draftsStamp.sessionGeneration == account.generation && draftsStamp.username == account.username
            if (sameAccount && loadedAt != null &&
                java.time.Duration.between(loadedAt, current) >= StudioAO3Load.FRESHNESS_WINDOW
            ) {
                // Window elapsed: `refresh` keeps the rows already on screen.
                refreshInbox()
                if (!currentCoroutineContext().isActive) return
            } else {
                // First load, sign-in, or a draft reload: `activate` reads only while the inbox is idle.
                activateInbox()
            }
        }
        loadDrafts()
    }

    /** iOS `loadDrafts(force:)`. */
    suspend fun loadDrafts(force: Boolean = false) {
        val account = auth()
        if (!account.isSignedIn) {
            drafts = null
            draftsError = null
            isLoadingDrafts = false
            draftsStamp = StudioAO3Load.Stamp()
            return
        }
        val token = draftsReload
        if (!StudioAO3Load.shouldLoad(draftsStamp, clock(), account.generation, account.username, token, force)) {
            isLoadingDrafts = false
            return
        }
        if (draftsStamp.sessionGeneration != account.generation || draftsStamp.username != account.username) {
            drafts = null
            draftsError = null
        }
        isLoadingDrafts = true
        draftsError = null
        try {
            val result = try {
                source.loadDrafts()
            } catch (error: CancellationException) {
                return
            }
            if (!currentCoroutineContext().isActive || auth() != account) return
            when (result) {
                is AO3Result.Success -> drafts = result.value
                is AO3Result.Failure -> draftsError = result.error.displayMessage()
            }
            draftsStamp = finishedStamp(account, token)
        } finally {
            isLoadingDrafts = false
        }
    }

    /** iOS `loadStats(force:)`: only while Writing is the selected tab, so leaving it keeps the figures on screen. */
    suspend fun loadStats(force: Boolean = false, isWritingSelected: Boolean = true) {
        val account = auth()
        val username = account.username
        if (username == null) {
            stats = null
            statsError = null
            isLoadingStats = false
            activeStatsRequest = null
            statsStamp = StudioAO3Load.Stamp()
            return
        }
        if (!isWritingSelected) return
        val token = statsReload
        if (!StudioAO3Load.shouldLoad(statsStamp, clock(), account.generation, username, token, force)) {
            isLoadingStats = false
            return
        }
        if (statsStamp.sessionGeneration != account.generation || statsStamp.username != username) {
            stats = null
            statsError = null
        }
        val request = Any()
        activeStatsRequest = request
        isLoadingStats = true
        statsError = null
        try {
            val result = try {
                source.loadStats(username, bypassCache = force)
            } catch (error: CancellationException) {
                return
            }
            if (activeStatsRequest !== request || !currentCoroutineContext().isActive || auth() != account) return
            when (result) {
                is AO3Result.Success -> stats = result.value
                is AO3Result.Failure -> statsError = result.error.displayMessage()
                null -> stats = null
            }
            statsStamp = finishedStamp(account, token)
        } finally {
            if (activeStatsRequest === request) isLoadingStats = false
        }
    }

    /** iOS `AO3InboxModel.activate`: reads only while the inbox is idle for this account. */
    suspend fun activateInbox() {
        val account = auth()
        if (!account.isSignedIn) return
        if (inboxAccount == account && inboxPhase != StudioInboxPhase.Idle) return
        loadInbox(account, bypassCache = false)
    }

    /** iOS `AO3InboxModel.refresh`: reads again and keeps the rows already on screen meanwhile. */
    suspend fun refreshInbox() {
        val account = auth()
        if (!account.isSignedIn) return
        loadInbox(account, bypassCache = true)
    }

    private suspend fun loadInbox(account: StudioAuth, bypassCache: Boolean) {
        if (inboxAccount != account) inboxPhase = StudioInboxPhase.Idle
        inboxAccount = account
        if (inboxPhase !is StudioInboxPhase.Loaded) inboxPhase = StudioInboxPhase.Loading
        val result = try {
            source.loadInbox(bypassCache)
        } catch (error: CancellationException) {
            if (inboxPhase == StudioInboxPhase.Loading) inboxPhase = StudioInboxPhase.Idle
            return
        }
        if (auth() != account) return
        inboxPhase = when (result) {
            is AO3Result.Success -> StudioInboxPhase.Loaded(result.value.items, result.value.unreadCount)
            is AO3Result.Failure -> (inboxPhase as? StudioInboxPhase.Loaded)
                ?: StudioInboxPhase.Failed(result.error.displayMessage())
        }
    }

    /** iOS `refreshAll` (pull to refresh): every read again, now. */
    suspend fun refreshAll() {
        reloadLocalState()
        if (!auth().isSignedIn) return
        refreshInbox()
        loadDrafts(force = true)
        loadStats(force = true)
    }

    /** iOS `reloadStaleAO3IfNeeded`: becoming active past the window reloads drafts and stats; a fresh stamp does nothing. */
    fun reloadStaleAO3IfNeeded(at: Instant = clock()) {
        val account = auth()
        if (!account.isSignedIn) return
        if (draftsStamp.loadedAt != null &&
            StudioAO3Load.shouldLoad(draftsStamp, at, account.generation, account.username, draftsReload, false)
        ) {
            draftsReload += 1
        }
        if (statsStamp.loadedAt != null &&
            StudioAO3Load.shouldLoad(statsStamp, at, account.generation, account.username, statsReload, false)
        ) {
            statsReload += 1
        }
    }

    fun retryDrafts() { draftsReload += 1 }

    fun retryStats() { statsReload += 1 }

    private fun finishedStamp(account: StudioAuth, token: Int) = StudioAO3Load.Stamp(
        loadedAt = clock(),
        sessionGeneration = account.generation,
        username = account.username,
        reloadToken = token,
    )

    // endregion

    // region Overview derivations (iOS `StudioOverviewView`)

    /** iOS `continueTarget`: the newer of the newest manuscript and the newest AO3 draft (a tie keeps the manuscript). */
    fun continueTarget(isSignedIn: Boolean): StudioContinueItem? {
        val candidates = mutableListOf<StudioContinueItem>()
        localDocuments.firstOrNull()?.let { candidates += StudioContinueItem.Local(it) }
        if (isSignedIn) {
            drafts?.page?.works?.firstOrNull()?.let { latest ->
                candidates += StudioContinueItem.AO3Draft(latest, drafts?.deletionDates?.get(latest.id))
            }
        }
        return candidates.reduceOrNull { best, next -> if (next.sortDate > best.sortDate) next else best }
    }

    /** iOS `recentEntries`: manuscripts, then (signed in) AO3 drafts and posted works not already shown, newest first. */
    fun recentEntries(
        isSignedIn: Boolean,
        postedWorks: List<io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary>,
        /** How an AO3 work is named here: iOS's title, or the privacy rule's hidden title. */
        titleFor: (io.github.cidy02.kudos.network.ao3.search.AO3WorkSummary) -> String = { it.title.ifEmpty { "Untitled" } },
    ): List<StudioRecentEntry> {
        val entries = mutableListOf<StudioRecentEntry>()
        val seen = mutableSetOf<Long>()
        for (doc in localDocuments) {
            doc.ao3WorkID?.let { seen += it.toLong() }
            val title = if (doc.totalChapters > 1) "${doc.displayWorkTitle} · Ch. ${doc.chapterNumber}" else doc.displayWorkTitle
            entries += StudioRecentEntry(
                id = "local:${doc.workID.uuidString}",
                title = title,
                subtitle = if (doc.totalWordCount > 0) StudioWordCount.label(doc.totalWordCount) else "Draft",
                wordCount = doc.totalWordCount,
                editedAt = doc.updatedAt,
                editedFallback = null,
                lineWidths = StudioRecentEntry.lineWidths(doc.totalWordCount),
                action = StudioRecentEntry.Action.Local(doc.target()),
            )
        }
        if (isSignedIn) {
            for (draft in drafts?.page?.works.orEmpty().take(5)) {
                if (!seen.add(draft.id)) continue
                entries += StudioRecentEntry(
                    id = "draft:${draft.id}",
                    title = titleFor(draft),
                    subtitle = draft.wordCount?.let(StudioWordCount::label) ?: "AO3 draft",
                    wordCount = draft.wordCount,
                    editedAt = StudioDateCopy.ao3Instant(draft.updatedDate),
                    editedFallback = draft.updatedDate.takeIf { it.isNotEmpty() }?.let { StudioDateCopy.shortAO3Date(it, now) },
                    lineWidths = StudioRecentEntry.lineWidths(draft.wordCount),
                    action = StudioRecentEntry.Action.AO3Draft(draft.id),
                )
            }
            for (work in postedWorks.take(5)) {
                if (!seen.add(work.id)) continue
                entries += StudioRecentEntry(
                    id = "work:${work.id}",
                    title = titleFor(work),
                    subtitle = work.wordCount?.let(StudioWordCount::label) ?: "Posted",
                    wordCount = work.wordCount,
                    editedAt = StudioDateCopy.ao3Instant(work.updatedDate),
                    editedFallback = work.updatedDate.takeIf { it.isNotEmpty() }?.let { StudioDateCopy.shortAO3Date(it, now) },
                    lineWidths = StudioRecentEntry.lineWidths(work.wordCount),
                    action = StudioRecentEntry.Action.AO3Work(work),
                )
            }
        }
        // A stable sort, as Swift's `sorted` is in practice for these few entries.
        return entries.sortedByDescending { it.editedAt ?: Instant.MIN }.take(8)
    }

    // endregion
}

private suspend fun <T> runCatchingNonCancel(block: suspend () -> T): T? = try {
    block()
} catch (error: CancellationException) {
    throw error
} catch (error: Exception) {
    null
}
