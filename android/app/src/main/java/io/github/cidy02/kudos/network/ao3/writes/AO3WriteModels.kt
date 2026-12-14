package io.github.cidy02.kudos.network.ao3.writes

import kotlinx.serialization.Serializable

@Serializable
enum class AO3WriteActionKind {
    Kudos,
    Subscribe,
    Unsubscribe,
    MarkForLater,
    Bookmark,
    Comment,
    History,
    /** A mute, a block, or the undoing of one; the outcome's message says which. */
    Moderation
}

data class AO3WriteOutcome(
    val kind: AO3WriteActionKind,
    val message: String
)

data class AO3BookmarkInput(
    val notes: String = "",
    val tags: String = "",
    val isPrivate: Boolean = false,
    val isRecommendation: Boolean = false,
    val pseudId: String? = null
)

data class AO3SubscriptionState(
    val isSubscribed: Boolean,
    val unsubscribePath: String?
)

/**
 * Bookmark form state scraped from a work page (or equivalent HTML).
 *
 * When [exists] is true, AO3 rendered the edit form (`_method=put` + action
 * pointing at `/bookmarks/{id}`) with [input] pre-filled from the existing
 * bookmark. When false, the create form (or no form) is present and [input]
 * is blank defaults.
 *
 * [collectionNames] is carried through on every update so we never strip AO3
 * collection membership the app's composer doesn't edit (iOS `saveBookmark`).
 *
 * [availablePseuds] contains all options from the form's `select[name=…pseud_id]`.
 */
data class AO3BookmarkState(
    val exists: Boolean,
    val editPath: String?,
    val input: AO3BookmarkInput = AO3BookmarkInput(),
    val collectionNames: String = "",
    val availablePseuds: List<AO3PostingPseudOption> = emptyList()
)

/**
 * iOS `AO3ExistingBookmark`: an already-saved bookmark exactly as AO3's work-page edit form
 * presents it. A save compares the one the composer showed with the one AO3 shows at submit, and
 * writes only when they are the same, so a stale or failed read never overwrites notes or tags.
 * The posting pseud is not part of it, as on iOS.
 */
data class AO3ExistingBookmark(
    val editPath: String,
    val collectionNames: String,
    val notes: String,
    val tags: String,
    val isPrivate: Boolean,
    val isRecommendation: Boolean
)

/** The saved bookmark this form state shows, or null when AO3 offered the create form. */
val AO3BookmarkState.existingBookmark: AO3ExistingBookmark?
    get() = editPath?.takeIf { exists }?.let { path ->
        AO3ExistingBookmark(path, collectionNames, input.notes, input.tags, input.isPrivate, input.isRecommendation)
    }

/** How a bookmark save ended (iOS `saveBookmark` and the `AO3BookmarkChanged` it throws). */
sealed interface AO3BookmarkSaveResult {
    data class Saved(val outcome: AO3WriteOutcome) : AO3BookmarkSaveResult

    /**
     * The submit-time read saw a different bookmark from the one the composer showed. Nothing was
     * sent. [current] is what AO3 shows now, for the composer to show for review.
     */
    data class Changed(val current: AO3BookmarkState) : AO3BookmarkSaveResult

    data class Failed(val error: io.github.cidy02.kudos.network.ao3.AO3Error) : AO3BookmarkSaveResult
}

/** One option from a write form's `select[name=…pseud_id]`. */
@Serializable
data class AO3PostingPseudOption(
    val id: String,
    val name: String,
    val selected: Boolean = false
)
