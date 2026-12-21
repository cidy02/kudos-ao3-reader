package io.github.cidy02.kudos.writing.studio.files

import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.library.LibraryPrivacy
import io.github.cidy02.kudos.works.WorkIdentityIndex

/**
 * iOS `WorkPrivacyTarget.ownManuscript(ao3ID:rating:in:)` with `PrivacyGate.isConcealed(CanonicalWork)`
 * (`Features/Privacy/MatureContent.swift`): whether Hide Mature covers a writer's own Work Files screen.
 *
 * A manuscript with no AO3 work, or whose rating is known neither from the AO3 listing nor from a library copy, is not
 * covered (owner decision 2026-12-02: the Studio list already names it). A known rating decides as everywhere else, in
 * either mode, until the work is revealed for the session.
 */
object StudioWorkFilesPrivacy {
    /** iOS `ownManuscript`'s target: the AO3 id and the library copy, if any. */
    data class Target(val ao3WorkID: Long, val rating: String, val libraryCopy: SavedWork?)

    /**
     * The target for a folder: null when nothing can conceal it. [library] is the Library's works; a copy in Recently
     * Deleted does not speak for the work (iOS `isPendingDeletion`).
     */
    fun target(ao3WorkID: Long?, rating: String?, library: List<SavedWork>): Target? {
        ao3WorkID ?: return null
        val copy = library.firstOrNull { !it.isDeleted && WorkIdentityIndex.ao3WorkId(it) == ao3WorkID }
        if (rating.isNullOrBlank() && copy?.rating.isNullOrBlank()) return null
        return Target(ao3WorkID, rating.orEmpty(), copy)
    }

    fun isConcealed(target: Target?, privacy: PrivacySettings, reveal: PrivacyRevealState): Boolean {
        target ?: return false
        if (!privacy.hideMatureContent) return false
        val remoteID = target.ao3WorkID.toString()
        val remoteRating = target.rating
        val copy = target.libraryCopy
        // iOS `localDefersToRemote` / `remoteDefersToLocal`: a blank rating on one side yields to a known one on the other.
        val localDefers = copy != null && copy.rating.isBlank() && remoteRating.isNotBlank()
        val remoteDefers = copy != null && copy.rating.isNotBlank() && remoteRating.isBlank()
        val localConcealed = copy != null && !localDefers &&
            (LibraryPrivacy.isAdultRating(copy.rating) || copy.rating.isBlank()) &&
            !reveal.isRevealed(copy.id) && !reveal.isRevealed(remoteID)
        val remoteConcealed = !remoteDefers &&
            (LibraryPrivacy.isAdultRating(remoteRating) || remoteRating.isBlank()) &&
            !reveal.isRevealed(remoteID)
        return localConcealed || remoteConcealed
    }

    /** iOS `PrivacyGate.reveal(CanonicalWork)`: one authentication reveals the library copy and its AO3 id together. */
    fun revealIDs(target: Target): Set<String> =
        setOfNotNull(target.libraryCopy?.id, target.ao3WorkID.toString())
}
