package io.github.cidy02.kudos.backup

import android.content.Context
import androidx.core.content.edit

/**
 * DATA-16 fix round 1 (review P2-1): what a recovery publish must not let the runs after it
 * prune.
 *
 * A run that could not read a live manifest (cut short, or missing) still publishes, so the
 * folder never stalls, and that run prunes nothing. Its manifest lists only what this device
 * could recover: its own library, plus whatever a `.bak`, conflict copy or legacy backup gave
 * it. The next run reads that manifest as a current view, and without this it deleted every
 * EPUB, font and original the manifest does not list: another device's files, whose records
 * the lost manifest held.
 *
 * So the recovery publish records the names in `Works/`, `Fonts/` and `Originals/` that its
 * manifest does not list, and the digest of the manifest it wrote. While the live manifest is
 * one this device wrote under the hold (each publish under it replaces the digest), pruning
 * keeps those names and still removes any other orphan, such as the EPUB of a work deleted
 * here after the recovery: the folder never stops pruning. Once a run reads a live manifest
 * that decodes and is not one of those digests, another device has written over it from its
 * own view of the folder, and the hold ends.
 *
 * Kept in SharedPreferences, per folder, so an app restart keeps it.
 *
 * Reverse: return null from [load], and the prune after a recovery is as it was.
 */
internal class FolderSyncRecoveryHold(context: Context) {
    data class Held(
        /** Manifests this device published under the hold, by SHA-256 of their bytes. */
        val digests: Set<String>,
        /** `Works/` names kept, as [BackupPaths.fontFileNameKey] gives them. */
        val works: Set<String>,
        /** `Fonts/` names kept, as [BackupPaths.fontFileNameKey] gives them. */
        val fonts: Set<String>,
        /** `Originals/` work ids kept, as [BackupPaths.normalizeIdForComparison] gives them. */
        val originals: Set<String>
    ) {
        val protectsNothing: Boolean get() = works.isEmpty() && fonts.isEmpty() && originals.isEmpty()

        fun adding(other: Held): Held = Held(
            digests = digests + other.digests,
            works = works + other.works,
            fonts = fonts + other.fonts,
            originals = originals + other.originals
        )
    }

    private val preferences = context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    fun load(folderUri: String): Held? {
        val key = folderKey(folderUri)
        val digests = preferences.getStringSet("$key.$DIGESTS", null) ?: return null
        // A returned set must not be changed or kept: copy it.
        return Held(
            digests = digests.toSet(),
            works = preferences.getStringSet("$key.$WORKS", null).orEmpty().toSet(),
            fonts = preferences.getStringSet("$key.$FONTS", null).orEmpty().toSet(),
            originals = preferences.getStringSet("$key.$ORIGINALS", null).orEmpty().toSet()
        )
    }

    /** Written before the sync reports success, hence commit. */
    fun save(folderUri: String, held: Held) {
        val key = folderKey(folderUri)
        preferences.edit(commit = true) {
            putStringSet("$key.$DIGESTS", held.digests)
            putStringSet("$key.$WORKS", held.works)
            putStringSet("$key.$FONTS", held.fonts)
            putStringSet("$key.$ORIGINALS", held.originals)
        }
    }

    fun clear(folderUri: String) {
        val key = folderKey(folderUri)
        preferences.edit(commit = true) {
            listOf(DIGESTS, WORKS, FONTS, ORIGINALS).forEach { remove("$key.$it") }
        }
    }

    private fun folderKey(folderUri: String): String =
        BackupPaths.sha256(folderUri.toByteArray(Charsets.UTF_8)).take(32)

    internal companion object {
        const val PREFERENCES = "folder-sync-recovery-hold"
        private const val DIGESTS = "digests"
        private const val WORKS = "works"
        private const val FONTS = "fonts"
        private const val ORIGINALS = "originals"
    }
}
