package io.github.cidy02.kudos.comments

import io.github.cidy02.kudos.network.ao3.AO3Error
import io.github.cidy02.kudos.network.ao3.AO3PageCache
import io.github.cidy02.kudos.network.ao3.AO3Result
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorModerationForm
import io.github.cidy02.kudos.network.ao3.author.AO3AuthorRoute
import io.github.cidy02.kudos.network.ao3.comments.AO3CommentMute
import io.github.cidy02.kudos.network.ao3.displayMessage
import io.github.cidy02.kudos.network.ao3.writes.AO3WriteRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * "Mute <name>" from the Comments screen (iOS `CommentsView.beginMute` driving an
 * `AO3AuthorProfileModel(reloadsHeaderAfterModeration: false)`): the author page's own mute
 * path, and nothing else.
 *
 * 1. [begin], on the menu tap: one read of AO3's confirm page for that account
 *    ([AO3WriteRepository.loadAuthorModerationForm]). Nothing is changed by reading it.
 * 2. [pending] holds AO3's form; the screen shows it as a native dialog in AO3's own words.
 * 3. [confirm], only from that dialog's button: that form sent once
 *    ([AO3WriteRepository.submitAuthorModeration]). Never retried, never sent again on its own.
 *
 * Every step is fenced as iOS's `performFencedAuthorAction` is: the reader (name and session
 * count) is captured before the request and checked after it, and an answer for a reader who
 * has since changed touches nothing on screen. The repository refuses to read or send for a
 * session other than the one captured. Logging in again is the session's business: an
 * `AuthenticationRequired` answer has already expired the captured session in the client, and
 * shows nothing here (iOS calls `sessionDidExpire` and sets no message).
 */
class CommentMuteFlow(
    private val writes: AO3WriteRepository?,
    private val scope: CoroutineScope,
    /** The reader now: the signed-in name (null signed out) and that session's count. */
    private val viewer: () -> Pair<String?, Int>,
    /**
     * iOS `invalidateAuthorDashboards`: the kept pages of the muted account show the old Mute
     * button, its pseuds' too. Called with the scope the mute was sent in.
     */
    private val forgetAuthorPages: (username: String, viewerName: String, generation: Int) -> Unit =
        { username, viewerName, generation ->
            AO3PageCache.shared.removeAuthorDashboards(username, AO3PageCache.Scope(viewerName, generation))
        }
) {
    /** The form read for one tap, with the reader it was read for. */
    private class Staged(
        val form: AO3AuthorModerationForm,
        val target: AO3AuthorRoute,
        /** The reader as [viewer] gave it when the page was read: the send is for them or no one. */
        val reader: Pair<String?, Int>
    ) {
        val generation: Int get() = reader.second
    }

    /** True when this screen can send a mute at all; without it no row offers Mute. */
    val isAvailable: Boolean get() = writes != null

    private val _pending = MutableStateFlow<AO3AuthorModerationForm?>(null)
    /** AO3's confirm form, waiting for the reader's answer in the dialog. */
    val pending: StateFlow<AO3AuthorModerationForm?> = _pending.asStateFlow()

    private val _message = MutableStateFlow<String?>(null)
    /** What AO3 said: "Muted." or why not. Shown in an "AO3" alert with OK. */
    val message: StateFlow<String?> = _message.asStateFlow()

    private val _busy = MutableStateFlow(false)
    /** A read or a send is under way; another tap does nothing until it ends (iOS `isPerformingModeration`). */
    val busy: StateFlow<Boolean> = _busy.asStateFlow()

    private var staged: Staged? = null
    /** Moves on each start and each reset: an answer from an earlier one touches nothing. */
    private var epoch = 0
    private var readJob: Job? = null

    /** iOS `beginModeration` with `CommentsView.muteAction`: read AO3's confirm page once. */
    fun begin(target: AO3AuthorRoute) {
        val writes = writes ?: return
        if (_busy.value) return
        val asked = viewer()
        val (name, generation) = asked
        val me = name?.trim()?.takeIf { it.isNotEmpty() } ?: return
        // The menu never offers these; a stale tap must not either.
        if (target.username.equals(me, ignoreCase = true) ||
            target.username.equals(AO3CommentMute.ORPHAN_ACCOUNT, ignoreCase = true)) return
        val action = AO3CommentMute.muteAction(target, me)
        val run = ++epoch
        _busy.value = true
        _message.value = null
        _pending.value = null
        staged = null
        readJob = scope.launch {
            try {
                val result = writes.loadAuthorModerationForm(action, target.username, generation)
                ensureActive()
                if (run != epoch || viewer() != asked) return@launch
                when (result) {
                    is AO3Result.Success -> {
                        staged = Staged(result.value, target, asked)
                        _pending.value = result.value
                    }
                    is AO3Result.Failure -> if (result.error != AO3Error.AuthenticationRequired) {
                        _message.value = result.error.displayMessage()
                    }
                }
            } finally {
                if (run == epoch) _busy.value = false
            }
        }
    }

    /**
     * iOS `confirmPendingModeration`: the dialog's own button, and nothing else, sends the form it
     * showed, once, in the session it was read in. A reader who has changed since sends nothing.
     */
    fun confirm() {
        val writes = writes ?: return
        val sent = staged ?: return
        if (_busy.value) return
        staged = null
        _pending.value = null
        _message.value = null
        val asked = sent.reader
        val viewerName = asked.first ?: return
        if (viewer() != asked) return
        val run = ++epoch
        _busy.value = true
        // Not [readJob]: leaving the screen does not cut a send short once it has started.
        scope.launch {
            try {
                val result = writes.submitAuthorModeration(sent.form, sent.generation)
                if (result is AO3Result.Success) forgetAuthorPages(sent.target.username, viewerName, sent.generation)
                if (run != epoch || viewer() != asked) return@launch
                when (result) {
                    is AO3Result.Success -> _message.value = result.value.message
                    is AO3Result.Failure -> if (result.error != AO3Error.AuthenticationRequired) {
                        _message.value = result.error.displayMessage()
                    }
                }
            } finally {
                if (run == epoch) _busy.value = false
            }
        }
    }

    /** iOS `cancelPendingModeration`: the dialog's Cancel, a tap outside it or Back. Nothing is sent. */
    fun cancel() {
        staged = null
        _pending.value = null
    }

    fun clearMessage() {
        _message.value = null
    }

    /**
     * The screen went away (iOS `onDisappear` cancels the moderation task): a read still under
     * way stops, and a form not yet confirmed is dropped. A send already started is left to end.
     */
    fun leave() {
        readJob?.cancel()
        readJob = null
        cancel()
    }

    /**
     * The reader changed (iOS `onChange(of: authenticationKey)`): nothing read or said for the
     * last one stays, and no answer still coming for them is shown.
     */
    fun reset() {
        epoch++
        readJob?.cancel()
        readJob = null
        staged = null
        _pending.value = null
        _message.value = null
        _busy.value = false
    }
}
