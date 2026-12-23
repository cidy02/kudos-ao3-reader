package io.github.cidy02.kudos.library

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import io.github.cidy02.kudos.app.PrivacyGate
import io.github.cidy02.kudos.app.PrivacyRevealState
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.SavedWork
import io.github.cidy02.kudos.data.preferences.SettingsRepository
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.flow.map

/**
 * [works] as a screen may read them when it marks, counts or suggests things from the Library
 * (Browse's stars and download counts, Jump Back In, the badge on an AO3 result you already
 * have, a filter's tag suggestions): only works whose details may be exposed right now. Hide
 * Mature's Blur covers a work as much as Hide does here: a covered work names no fandom, marks
 * nothing and counts for nothing until it is revealed (iOS `PrivacyGate.worksExposingMetadata`,
 * T-630; audit A38 dropped Hide only). With a settings store, the stricter setting is assumed
 * until the real one has been read.
 */
@Composable
fun rememberShownWorks(
    works: List<SavedWork>,
    settingsRepository: SettingsRepository?,
    privacyGate: PrivacyGate?
): List<SavedWork> = rememberLibraryMetadata(works, settingsRepository, privacyGate).works

/**
 * [rememberShownWorks] with the setting and the reveals it was taken under, for a screen that
 * derives from it off the main thread and must not draw what it derived before a relock.
 */
data class LibraryMetadataWorks(
    val works: List<SavedWork>,
    val privacy: PrivacySettings,
    val reveal: PrivacyRevealState
) {
    /** The ids of [works], for checking a derivation made from an older list. */
    val exposedIds: Set<String> by lazy(LazyThreadSafetyMode.PUBLICATION) { works.mapTo(HashSet()) { it.id } }
}

@Composable
fun rememberLibraryMetadata(
    works: List<SavedWork>,
    settingsRepository: SettingsRepository?,
    privacyGate: PrivacyGate?
): LibraryMetadataWorks {
    val privacy by remember(settingsRepository) {
        settingsRepository?.settings?.map { it.privacy } ?: flowOf(PrivacySettings())
    }.collectAsState(initial = if (settingsRepository == null) PrivacySettings() else LibraryPrivacy.UNREAD_SETTING)
    val reveal by remember(privacyGate) {
        privacyGate?.state ?: MutableStateFlow(PrivacyRevealState())
    }.collectAsState()
    return remember(works, privacy, reveal) {
        LibraryMetadataWorks(LibraryPrivacy.worksExposingMetadata(works, privacy, reveal), privacy, reveal)
    }
}
