package io.github.cidy02.kudos.data.preferences

import androidx.datastore.core.DataStore
import io.github.cidy02.kudos.library.FavoritePreferences
import io.github.cidy02.kudos.library.FavoriteScope
import io.github.cidy02.kudos.library.ReadingAffinities
import androidx.datastore.preferences.core.MutablePreferences
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.doublePreferencesKey
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import io.github.cidy02.kudos.library.LibraryHistoryGrouping
import io.github.cidy02.kudos.onboarding.FirstRunState
import io.github.cidy02.kudos.support.ChangelogEntry
import io.github.cidy02.kudos.support.Changelog
import io.github.cidy02.kudos.core.model.AppSettings
import io.github.cidy02.kudos.core.model.AppThemeSetting
import io.github.cidy02.kudos.core.model.KudosSettings
import io.github.cidy02.kudos.core.model.MatureContentMode
import io.github.cidy02.kudos.core.model.PrivacySettings
import io.github.cidy02.kudos.core.model.ReaderMode
import io.github.cidy02.kudos.core.model.ReaderSettings
import io.github.cidy02.kudos.core.model.ReaderThemeSetting
import io.github.cidy02.kudos.core.model.SyncSettings
import io.github.cidy02.kudos.core.model.WorkSymbolPlacement
import io.github.cidy02.kudos.reader.ReaderLockedOrientation
import io.github.cidy02.kudos.reader.settings.ReaderSpeechPreferences
import io.github.cidy02.kudos.reader.speech.kokoro.KokoroV1Voices
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import io.github.cidy02.kudos.network.ao3.writing.trimWritingTag
import kotlinx.serialization.json.Json
import java.time.Instant

/**
 * Keysync v1 pairing metadata for one trusted Ed25519 public key. [label] is
 * always set locally by the user after trusting a key — never populated from
 * a QR payload, pasted text, or a backup file (see [TombstoneTrustStore]).
 */
@Serializable
data class TrustedDeviceRecord(
    val publicKeyHex: String,
    val label: String = "",
    val trustedAtEpochMs: Long
)

private fun decodeTrustedDeviceRecords(json: String?): List<TrustedDeviceRecord> {
    if (json.isNullOrBlank()) return emptyList()
    return try {
        Json.decodeFromString(ListSerializer(TrustedDeviceRecord.serializer()), json)
    } catch (_: Exception) {
        emptyList()
    }
}

private fun encodeTrustedDeviceRecords(records: List<TrustedDeviceRecord>): String {
    return Json.encodeToString(ListSerializer(TrustedDeviceRecord.serializer()), records)
}

private fun decodeRecentWritingTags(raw: String?): Map<String, List<String>> {
    if (raw == null) return emptyMap()
    return runCatching {
        val serializer = MapSerializer(String.serializer(), ListSerializer(String.serializer()))
        val root = Json.parseToJsonElement(raw) as kotlinx.serialization.json.JsonObject
        Json.decodeFromJsonElement(serializer, root.getValue("byKind"))
    }.getOrDefault(emptyMap())
}

class SettingsRepository(
    private val dataStore: DataStore<Preferences>,
    /** When a settings edit happened, for the synced-settings clock (T-541). */
    private val clock: () -> Instant = Instant::now
) {
    /**
     * Every write goes through here so the synced-settings clock (iOS `SyncedSettingsClock`,
     * T-541) stamps each synced setting the moment it changes, as iOS's `FolderSyncObserver`
     * does. The check before the edit catches anything that changed without one.
     */
    private suspend fun edit(transform: suspend (MutablePreferences) -> Unit): Preferences =
        dataStore.edit { prefs ->
            val store = PreferencesSyncedSettingsStore(prefs)
            SyncedSettingsClock.noteLocalChanges(SyncedSettings.observedKeys, store, clock())
            transform(prefs)
            SyncedSettingsClock.noteLocalChanges(SyncedSettings.observedKeys, store, clock())
        }

    val groupsFandomVariants: Flow<Boolean> = dataStore.data.map { it[booleanPreferencesKey("browse.fandoms.groupsVariants")] ?: true }
    suspend fun setGroupsFandomVariants(value: Boolean) {
        edit { it[booleanPreferencesKey("browse.fandoms.groupsVariants")] = value }
    }

    val settings: Flow<KudosSettings> = dataStore.data.map(::settingsFromPreferences)

    /** iOS account.shortcuts: ordered layout, outside KudosSettings; synced as an iOS `extras` key. */
    val accountShortcuts: Flow<List<io.github.cidy02.kudos.account.AccountShortcut>> = dataStore.data.map {
        io.github.cidy02.kudos.account.AccountShortcutStore.decode(it[Keys.AccountShortcuts])
    }

    suspend fun updateAccountShortcuts(shortcuts: List<io.github.cidy02.kudos.account.AccountShortcut>) {
        edit { it[Keys.AccountShortcuts] = io.github.cidy02.kudos.account.AccountShortcutStore.encode(shortcuts) }
    }

    /** iOS library.history.grouping: per-device layout, outside KudosSettings/backup/sync. */
    val historyGrouping: Flow<LibraryHistoryGrouping> = dataStore.data.map { prefs ->
        LibraryHistoryGrouping.fromId(prefs[Keys.HistoryGrouping]) ?: LibraryHistoryGrouping.Default
    }

    suspend fun updateHistoryGrouping(grouping: LibraryHistoryGrouping) {
        edit { it[Keys.HistoryGrouping] = grouping.id }
    }

    /** Favorites layout only: outside KudosSettings; scope, order, author filter and unread-only travel as iOS `extras` keys. */
    val favoritePreferences: Flow<FavoritePreferences> = dataStore.data.map { prefs ->
        FavoritePreferences(FavoriteScope.fromId(prefs[Keys.FavoriteScope]),
            ReadingAffinities.Order.fromId(prefs[Keys.FavoriteOrder]), prefs[Keys.TagsUnreadOnly] ?: false,
            io.github.cidy02.kudos.library.FavoriteAuthorQuickFilter.fromId(prefs[Keys.FavoriteAuthorFilter]))
    }

    suspend fun updateFavoriteScope(scope: FavoriteScope) {
        edit { it[Keys.FavoriteScope] = scope.id }
    }

    suspend fun updateFavoriteOrder(order: ReadingAffinities.Order) {
        edit { it[Keys.FavoriteOrder] = order.id }
    }

    suspend fun updateTagsUnreadOnly(unread: Boolean) {
        edit { it[Keys.TagsUnreadOnly] = unread }
    }

    suspend fun updateFavoriteAuthorFilter(filter: io.github.cidy02.kudos.library.FavoriteAuthorQuickFilter) {
        edit { it[Keys.FavoriteAuthorFilter] = filter.id }
    }

    /** iOS writing.recentTags.v1: JSON outside KudosSettings; travels as an iOS `extras` data value. */
    val recentWritingTags: Flow<Map<String, List<String>>> = dataStore.data.map { prefs ->
        decodeRecentWritingTags(prefs[Keys.RecentWritingTags])
    }

    suspend fun recordWritingTag(kind: String, name: String) {
        val trimmed = trimWritingTag(name)
        if (kind !in setOf("fandom", "relationship", "character", "freeform") || trimmed.isEmpty()) return
        edit { prefs ->
            // Read inside the atomic edit: another editor's additions survive.
            val byKind = decodeRecentWritingTags(prefs[Keys.RecentWritingTags]).toMutableMap()
            byKind[kind] = (listOf(trimmed) + byKind[kind].orEmpty().filterNot {
                it.equals(trimmed, ignoreCase = true)
            }).take(20)
            val serializer = MapSerializer(String.serializer(), ListSerializer(String.serializer()))
            prefs[Keys.RecentWritingTags] = "{\"byKind\":" + Json.encodeToString(serializer, byKind) + "}"
        }
    }

    /**
     * Speech is outside KudosSettings. Rate, pitch, engine and Read Author Notes travel as iOS
     * `extras` keys ([SyncedSettings]); the voice stays on this device.
     */
    val speechPreferences: Flow<ReaderSpeechPreferences> = dataStore.data.map { prefs ->
        ReaderSpeechPreferences(
            rate = ReaderSpeechPreferences.clampRate(
                prefs[Keys.SpeechRate] ?: ReaderSpeechPreferences.DEFAULT_RATE
            ),
            voiceIdentifier = prefs[Keys.SpeechVoiceIdentifier]?.takeIf { it.isNotBlank() },
            readAuthorNotes = prefs[Keys.SpeechReadAuthorNotes] ?: true,
            pitch = ReaderSpeechPreferences.clampPitch(
                prefs[Keys.SpeechPitch] ?: ReaderSpeechPreferences.DEFAULT_PITCH
            ),
            engine = ReaderSpeechPreferences.normalizeEngine(prefs[Keys.SpeechEngine])
        )
    }

    /** iOS `pitchMultiplier`'s setter: stored clamped to 0.75–1.25. */
    suspend fun updateSpeechPitch(pitch: Float) {
        edit { it[Keys.SpeechPitch] = ReaderSpeechPreferences.clampPitch(pitch) }
    }

    /** "" (Automatic) or an engine this build does not know leaves no stored choice. */
    suspend fun updateSpeechEngine(engine: String) {
        val normalized = ReaderSpeechPreferences.normalizeEngine(engine)
        edit { prefs ->
            if (normalized == ReaderSpeechPreferences.AUTOMATIC_ENGINE) prefs.remove(Keys.SpeechEngine)
            else prefs[Keys.SpeechEngine] = normalized
        }
    }

    suspend fun updateSpeechReadAuthorNotes(on: Boolean) {
        edit { it[Keys.SpeechReadAuthorNotes] = on }
    }

    suspend fun updateSpeechRate(rate: Float) {
        edit { it[Keys.SpeechRate] = ReaderSpeechPreferences.clampRate(rate) }
    }

    suspend fun updateSpeechVoiceIdentifier(id: String?) {
        edit { prefs ->
            if (id.isNullOrBlank()) prefs.remove(Keys.SpeechVoiceIdentifier)
            else prefs[Keys.SpeechVoiceIdentifier] = id
        }
    }

    /**
     * KOKORO-ENGINE, once, in a build that reads with Kokoro v1.0: the sherpa engine stored the
     * chosen voice as its speaker index ("0"–"10"), v1.0 names its voices. An index becomes its
     * v1.0 voice ([KokoroV1Voices.migrate]: the blended "0" becomes af_heart); an index v1.0 cannot
     * place is cleared, so the default voice reads. A name is left alone. Device-local only: the
     * key is outside KudosSettings and the backup (docs/DATA_AND_PERSISTENCE_INVARIANTS.md).
     */
    suspend fun migrateSpeechVoiceToKokoroV1() {
        edit { prefs ->
            if (prefs[Keys.SpeechVoiceKokoroV1] == true) return@edit
            val stored = prefs[Keys.SpeechVoiceIdentifier]
            if (stored != null && stored.isNotEmpty() && stored.all { it in '0'..'9' }) {
                val migrated = KokoroV1Voices.migrate(stored)
                if (migrated == null) prefs.remove(Keys.SpeechVoiceIdentifier)
                else prefs[Keys.SpeechVoiceIdentifier] = migrated
            }
            prefs[Keys.SpeechVoiceKokoroV1] = true
        }
    }

    suspend fun resetSpeechPreferences() {
        edit {
            it.remove(Keys.SpeechRate)
            it.remove(Keys.SpeechVoiceIdentifier)
            // iOS's Reset Read Aloud also returns Engine to Automatic and Pitch to Default.
            it.remove(Keys.SpeechEngine)
            it.remove(Keys.SpeechPitch)
        }
    }

    /**
     * Reader Rotation Lock (iOS BUG-13 parity): device-local, outside [KudosSettings] and the
     * backup/sync settings contract so a tablet pinned to landscape never pins a phone.
     * Null means unlocked; non-null is the concrete orientation pinned when the reader opens.
     */
    val readerOrientationLock: Flow<ReaderLockedOrientation?> = dataStore.data.map { prefs ->
        ReaderLockedOrientation.fromStorage(prefs[Keys.ReaderOrientationLock])
    }

    suspend fun updateReaderOrientationLock(orientation: ReaderLockedOrientation?) {
        edit { prefs ->
            if (orientation == null) prefs.remove(Keys.ReaderOrientationLock)
            else prefs[Keys.ReaderOrientationLock] = orientation.storageValue
        }
    }

    /**
     * First-launch onboarding gate (iOS `@AppStorage("hasCompletedOnboarding")`).
     * Device-local only — not part of [KudosSettings] / backup restore, so a
     * restored backup never re-triggers the welcome screen on an already-used device.
     */
    val hasCompletedOnboarding: Flow<Boolean> = dataStore.data.map { prefs ->
        prefs[Keys.HasCompletedOnboarding] ?: false
    }

    val hasConfiguredSyncFolder: Flow<Boolean> = dataStore.data.map { prefs ->
        prefs[Keys.HasConfiguredSyncFolder] ?: false
    }

    val hasPermanentlyDismissedSyncFolderOnboarding: Flow<Boolean> = dataStore.data.map { prefs ->
        prefs[Keys.HasPermanentlyDismissedSyncFolderOnboarding] ?: false
    }

    val firstRunState: Flow<FirstRunState> = dataStore.data.map { prefs ->
        FirstRunState(
            welcomeCompleted = prefs[Keys.HasCompletedOnboarding] ?: false,
            syncConfigured = prefs[Keys.HasConfiguredSyncFolder] ?: false,
            syncPermanentlyDismissed = prefs[Keys.HasPermanentlyDismissedSyncFolderOnboarding] ?: false,
            syncConnected = (prefs[Keys.SyncIsEnabled] ?: false) && prefs[Keys.SyncFolderUri] != null
        )
    }

    /** Device-local, excluded from KudosSettings and backups, like the welcome flags. */
    val lastSeenChangelogVersion: Flow<String?> = dataStore.data.map { it[Keys.LastSeenChangelogVersion] }

    suspend fun unseenChangelogEntries(
        currentVersion: String = Changelog.currentVersion,
        entries: List<ChangelogEntry> = Changelog.entries
    ): List<ChangelogEntry> {
        var unseen = emptyList<ChangelogEntry>()
        edit { prefs ->
            val lastSeen = prefs[Keys.LastSeenChangelogVersion]
            unseen = Changelog.unseenEntries(lastSeen, currentVersion, entries)
            if (lastSeen == null) prefs[Keys.LastSeenChangelogVersion] = currentVersion
        }
        return unseen
    }

    suspend fun markChangelogSeen(currentVersion: String = Changelog.currentVersion) {
        edit { it[Keys.LastSeenChangelogVersion] = currentVersion }
    }

    /**
     * iOS `RichEditorFeatureFlag` ("Rich Text editor (beta)", `experimentalRichTextEditorEnabled`): device-local, off
     * by default, outside [KudosSettings], backups and sync, as iOS keeps it in `UserDefaults.standard` alone.
     */
    val experimentalRichTextEditorEnabled: Flow<Boolean> =
        dataStore.data.map { it[Keys.ExperimentalRichTextEditorEnabled] ?: false }

    suspend fun setExperimentalRichTextEditorEnabled(enabled: Boolean) {
        edit { it[Keys.ExperimentalRichTextEditorEnabled] = enabled }
    }

    /**
     * iOS `StudioWritingGoal` (`writingStudioDailyWordGoal`): the stored daily word goal, 1,000 when nothing is stored
     * and 0 when off. Device-local, outside [KudosSettings], backups and sync, as iOS keeps it in `UserDefaults`.
     */
    val writingStudioDailyWordGoal: Flow<Int> = dataStore.data.map {
        io.github.cidy02.kudos.writing.studio.StudioWritingGoal.storedValue(it[Keys.WritingStudioDailyWordGoal])
    }

    /** iOS `StudioWritingGoal.setGoal`: a positive goal, or null (or 0) for off. */
    suspend fun setWritingStudioDailyWordGoal(words: Int?) {
        edit {
            it[Keys.WritingStudioDailyWordGoal] =
                io.github.cidy02.kudos.writing.studio.StudioWritingGoal.valueToStore(words)
        }
    }

    /** iOS `StudioSectionStore` (`writingStudioSelectedSection`): device-local, outside backups and sync. */
    val writingStudioSelectedSection: Flow<io.github.cidy02.kudos.writing.studio.StudioSection> = dataStore.data.map {
        io.github.cidy02.kudos.writing.studio.StudioSectionStore.load(it[Keys.WritingStudioSelectedSection])
    }

    suspend fun setWritingStudioSelectedSection(section: io.github.cidy02.kudos.writing.studio.StudioSection) {
        edit {
            it[Keys.WritingStudioSelectedSection] = io.github.cidy02.kudos.writing.studio.StudioSectionStore.save(section)
        }
    }

    suspend fun snapshot(): KudosSettings {
        return settings.first()
    }

    suspend fun setHasCompletedOnboarding(completed: Boolean) {
        edit { it[Keys.HasCompletedOnboarding] = completed }
    }

    suspend fun setHasConfiguredSyncFolder(configured: Boolean) {
        edit { it[Keys.HasConfiguredSyncFolder] = configured }
    }

    suspend fun setHasPermanentlyDismissedSyncFolderOnboarding(dismissed: Boolean) {
        edit { it[Keys.HasPermanentlyDismissedSyncFolderOnboarding] = dismissed }
    }

    /**
     * Ids of carousel/shelf sections the user has collapsed, on Home and Library
     * (iOS backs the same state with `@AppStorage`). Device-local layout state,
     * deliberately outside [KudosSettings] and the backup surface.
     */
    val collapsedSections: Flow<Set<String>> = dataStore.data.map { prefs ->
        prefs[Keys.CollapsedSections] ?: emptySet()
    }

    suspend fun setSectionCollapsed(sectionId: String, collapsed: Boolean) {
        edit { prefs ->
            val current = prefs[Keys.CollapsedSections] ?: emptySet()
            prefs[Keys.CollapsedSections] =
                if (collapsed) current + sectionId else current - sectionId
        }
    }

    suspend fun updateReaderMode(mode: ReaderMode) {
        edit { it[Keys.ReaderMode] = mode.storageValue }
    }

    suspend fun updateAppTheme(theme: AppThemeSetting) {
        edit {
            it[Keys.AppTheme] = theme.storageValue
            if (it[Keys.MatchAppReaderTheme] ?: KudosSettings.Defaults.reader.matchAppReaderTheme) {
                it.remove(Keys.ReaderCustomPaperHex)
            }
        }
    }

    suspend fun updateReaderTheme(theme: ReaderThemeSetting) {
        edit {
            it[Keys.ReaderTheme] = theme.storageValue
            it.remove(Keys.ReaderCustomPaperHex)
        }
    }

    /** iOS ThemeManager.readerTheme: swatches write to the app too while linked. */
    suspend fun updateEffectiveReaderTheme(theme: ReaderThemeSetting) {
        edit { prefs ->
            prefs.remove(Keys.ReaderCustomPaperHex)
            if (prefs[Keys.MatchAppReaderTheme] ?: KudosSettings.Defaults.reader.matchAppReaderTheme) {
                prefs[Keys.AppTheme] = theme.storageValue
            } else {
                prefs[Keys.ReaderTheme] = theme.storageValue
            }
        }
    }

    /** iOS CustomizeThemeView.reset: text size, selected theme and reading mode stay put. */
    suspend fun resetReaderTheme() {
        edit { prefs ->
            prefs.remove(Keys.ReaderCustomPaperHex)
            prefs[Keys.ReaderCustomize] = false
            prefs[Keys.ReaderBoldText] = false
            prefs[Keys.ReaderFontId] = "system"
            prefs[Keys.ReaderLineHeight] = 1.65
            prefs[Keys.ReaderLetterSpacing] = 0.0
            prefs[Keys.ReaderWordSpacing] = 0.0
            prefs[Keys.ReaderMargin] = 28.0
            prefs[Keys.ReaderJustify] = false
        }
    }

    suspend fun updateReaderCustomPaperHex(hex: String?) {
        edit { prefs ->
            val normalized = io.github.cidy02.kudos.reader.ReadingAnnotationColor.customHex(hex)
            // Only an explicit null clears; a malformed value keeps the stored paper.
            if (hex == null) prefs.remove(Keys.ReaderCustomPaperHex)
            else if (normalized != null) prefs[Keys.ReaderCustomPaperHex] = normalized
        }
    }

    /** Persist reader font size in points (settings-contract field). */
    suspend fun updateReaderFontPt(fontPt: Double) {
        edit { it[Keys.ReaderFontPt] = fontPt }
    }

    /**
     * When true, [ReaderSettingsMapper] prefers app theme over [updateReaderTheme].
     * Theme picks use updateEffectiveReaderTheme so linked app/reader themes stay linked.
     */
    suspend fun updateMatchAppReaderTheme(match: Boolean) {
        edit { it[Keys.MatchAppReaderTheme] = match }
    }

    /**
     * Gates spacing, margins and justification. Font, bold and text size always apply.
     */
    suspend fun updateReaderCustomize(customize: Boolean) {
        edit { it[Keys.ReaderCustomize] = customize }
    }

    suspend fun updateMatureContentMode(mode: MatureContentMode) {
        edit { it[Keys.MatureContentMode] = mode.storageValue }
    }

    suspend fun updateHideMatureContent(hide: Boolean) {
        edit { it[Keys.HideMatureContent] = hide }
    }

    suspend fun updateRequireBiometricToReveal(require: Boolean) {
        edit { it[Keys.RequireBiometricToReveal] = require }
    }

    suspend fun updateConfirmBeforeDelete(confirm: Boolean) {
        edit { it[Keys.ConfirmBeforeDelete] = confirm }
    }

    suspend fun updateShowsZeroStats(shows: Boolean) {
        edit { it[Keys.ShowsZeroStats] = shows }
    }

    suspend fun updateWorkSymbolPlacement(placement: WorkSymbolPlacement) {
        edit { it[Keys.WorkSymbolPlacement] = placement.storageValue }
    }

    /** Persist global embedded-cover preference and mark folder sync dirty (iOS `useEmbeddedCoverArt`). */
    suspend fun updateUseEmbeddedCoverArt(enabled: Boolean) {
        edit {
            it[Keys.UseEmbeddedCoverArt] = enabled
            it[Keys.SyncHasPendingChanges] = true
        }
    }

    suspend fun updateKeepsWorksYouRead(keep: Boolean) {
        edit { it[Keys.KeepsWorksYouRead] = keep }
    }

    suspend fun updateAutoPreserveSmallSeries(enabled: Boolean) {
        edit { it[Keys.AutoPreserveSmallSeries] = enabled }
    }

    suspend fun updateAutoPreserveSeriesThreshold(threshold: Int) {
        edit { it[Keys.AutoPreserveSeriesThreshold] = threshold.coerceIn(2, 25) }
    }

    suspend fun updateReaderJustify(justify: Boolean) {
        edit { it[Keys.ReaderJustify] = justify }
    }

    suspend fun updateDownloadOnSubscribe(enabled: Boolean) {
        edit { it[Keys.DownloadOnSubscribe] = enabled }
    }

    suspend fun updateKeepScreenAwake(keep: Boolean) {
        edit { it[Keys.KeepScreenAwake] = keep }
    }

    /** READ-18: iOS `@AppStorage(ReaderEndState.preferenceKey)` ("Card at chapter ends"). */
    suspend fun updateCardAtChapterEnds(enabled: Boolean) {
        edit { it[Keys.ReaderCardAtChapterEnds] = enabled }
    }

    suspend fun updateReaderMargin(margin: Double) {
        edit { it[Keys.ReaderMargin] = margin }
    }

    suspend fun updateReaderLineHeight(lineHeight: Double) {
        edit { it[Keys.ReaderLineHeight] = lineHeight }
    }

    suspend fun updateReaderFontId(fontId: String) {
        edit { it[Keys.ReaderFontId] = fontId }
    }

    suspend fun updateReaderBoldText(bold: Boolean) {
        edit { it[Keys.ReaderBoldText] = bold }
    }

    suspend fun updateReaderTwoPage(twoPage: Boolean) {
        edit { it[Keys.ReaderTwoPage] = twoPage }
    }

    /** iOS `@AppStorage(ReaderPageTurnStyle.storageKey)`: synced and backed up as `readerPageTurn`. */
    suspend fun updateReaderPageTurn(style: io.github.cidy02.kudos.core.model.ReaderPageTurnStyle) {
        edit { it[Keys.ReaderPageTurn] = style.storageValue }
    }

    suspend fun updateReaderLetterSpacing(em: Double) {
        edit { it[Keys.ReaderLetterSpacing] = em }
    }

    suspend fun updateReaderWordSpacing(em: Double) {
        edit { it[Keys.ReaderWordSpacing] = em }
    }

    suspend fun updateSyncIsEnabled(enabled: Boolean) {
        edit { it[Keys.SyncIsEnabled] = enabled }
    }

    suspend fun updateSyncFolderUri(uri: String?) {
        edit {
            if (uri == null) it.remove(Keys.SyncFolderUri)
            else it[Keys.SyncFolderUri] = uri
        }
    }

    suspend fun updateSyncLastSyncAt(instant: Instant?) {
        edit {
            if (instant == null) it.remove(Keys.SyncLastSyncAt)
            else it[Keys.SyncLastSyncAt] = instant.toEpochMilli()
        }
    }

    suspend fun updateSyncLastError(message: String?) {
        edit {
            if (message.isNullOrBlank()) it.remove(Keys.SyncLastError)
            else it[Keys.SyncLastError] = message
        }
    }

    suspend fun updateSyncLastManifestDigest(digest: String?) {
        edit {
            if (digest == null) it.remove(Keys.SyncLastManifestDigest) else it[Keys.SyncLastManifestDigest] = digest
        }
    }

    suspend fun updateSyncHasPendingChanges(hasPending: Boolean) {
        edit { it[Keys.SyncHasPendingChanges] = hasPending }
    }

    /**
     * Device-local Phase 2 flag. Not part of [KudosSettings] / backup restore —
     * a file import must never rewrite tombstone trust or this migration bit.
     */
    suspend fun isTombstoneMigrationComplete(): Boolean {
        return dataStore.data.map { it[Keys.TombstoneMigrationComplete] ?: false }.first()
    }

    suspend fun setTombstoneMigrationComplete(complete: Boolean) {
        edit { it[Keys.TombstoneMigrationComplete] = complete }
    }

    val trustedTombstonePublicKeys: Flow<Set<String>> = dataStore.data.map { prefs ->
        prefs[Keys.TrustedTombstonePublicKeys] ?: emptySet()
    }

    suspend fun trustedTombstonePublicKeysSnapshot(): Set<String> {
        return trustedTombstonePublicKeys.first()
    }

    suspend fun trustTombstonePublicKey(hex: String) {
        edit { prefs ->
            val current = prefs[Keys.TrustedTombstonePublicKeys] ?: emptySet()
            prefs[Keys.TrustedTombstonePublicKeys] = current + hex
        }
    }

    suspend fun untrustTombstonePublicKey(hex: String) {
        edit { prefs ->
            val current = prefs[Keys.TrustedTombstonePublicKeys] ?: emptySet()
            prefs[Keys.TrustedTombstonePublicKeys] = current - hex
        }
    }

    /**
     * Keysync v1 pairing UI metadata (label the user assigns locally + the
     * local trust timestamp for the 24h Undo Trust window). Never populated
     * from a file/wire source — [io.github.cidy02.kudos.backup.TombstoneTrustStore.trust]
     * is the only writer, and it only runs from the paste-and-confirm pairing
     * flow or the QR-pairing acceptance, both local user actions.
     */
    val trustedTombstoneDeviceRecords: Flow<List<TrustedDeviceRecord>> = dataStore.data.map { prefs ->
        decodeTrustedDeviceRecords(prefs[Keys.TrustedTombstoneDeviceRecords])
    }

    suspend fun trustedTombstoneDeviceRecordsSnapshot(): List<TrustedDeviceRecord> {
        return trustedTombstoneDeviceRecords.first()
    }

    suspend fun upsertTrustedTombstoneDeviceRecord(record: TrustedDeviceRecord) {
        edit { prefs ->
            val current = decodeTrustedDeviceRecords(prefs[Keys.TrustedTombstoneDeviceRecords])
            val updated = current.filterNot { it.publicKeyHex == record.publicKeyHex } + record
            prefs[Keys.TrustedTombstoneDeviceRecords] = encodeTrustedDeviceRecords(updated)
        }
    }

    suspend fun removeTrustedTombstoneDeviceRecord(hex: String) {
        edit { prefs ->
            val current = decodeTrustedDeviceRecords(prefs[Keys.TrustedTombstoneDeviceRecords])
            prefs[Keys.TrustedTombstoneDeviceRecords] = encodeTrustedDeviceRecords(
                current.filterNot { it.publicKeyHex == hex }
            )
        }
    }

    suspend fun renameTrustedTombstoneDevice(hex: String, label: String) {
        edit { prefs ->
            val current = decodeTrustedDeviceRecords(prefs[Keys.TrustedTombstoneDeviceRecords])
            prefs[Keys.TrustedTombstoneDeviceRecords] = encodeTrustedDeviceRecords(
                current.map { if (it.publicKeyHex == hex) it.copy(label = label) else it }
            )
        }
    }

    /**
     * Keys revoked as "Stolen or compromised" land here so a re-paste of the
     * same key can never silently re-trust it (D9(a)-equivalent denylist —
     * see [io.github.cidy02.kudos.backup.TombstoneTrustStore.trust]).
     * "Retired or sold" revokes do not add to this set.
     */
    val revokedTombstonePublicKeys: Flow<Set<String>> = dataStore.data.map { prefs ->
        prefs[Keys.RevokedTombstonePublicKeys] ?: emptySet()
    }

    suspend fun revokedTombstonePublicKeysSnapshot(): Set<String> {
        return revokedTombstonePublicKeys.first()
    }

    suspend fun addRevokedTombstonePublicKey(hex: String) {
        edit { prefs ->
            val current = prefs[Keys.RevokedTombstonePublicKeys] ?: emptySet()
            prefs[Keys.RevokedTombstonePublicKeys] = current + hex
        }
    }

    /**
     * Ids of tombstones a merge/reconcile pass saw with a signature that
     * verified but whose signer is not (yet) trusted — feeds the count-only
     * unknown-signer badge. Self-heals: [recordUnknownSignerTombstoneIds]
     * removes an id once a later pass adopts it (signer became trusted).
     */
    val unknownSignerTombstoneIds: Flow<Set<String>> = dataStore.data.map { prefs ->
        prefs[Keys.UnknownSignerTombstoneIds] ?: emptySet()
    }

    suspend fun unknownSignerTombstoneIdsSnapshot(): Set<String> {
        return unknownSignerTombstoneIds.first()
    }

    suspend fun recordUnknownSignerTombstoneIds(newIds: Set<String>, adoptedIds: Set<String>) {
        if (newIds.isEmpty() && adoptedIds.isEmpty()) return
        edit { prefs ->
            val current = prefs[Keys.UnknownSignerTombstoneIds] ?: emptySet()
            prefs[Keys.UnknownSignerTombstoneIds] = (current + newIds) - adoptedIds
        }
    }

    /** iOS `UnknownSignerTracker.reset`: tapping the prompt marks it acted on. */
    suspend fun clearUnknownSignerTombstoneIds() {
        edit { prefs -> prefs.remove(Keys.UnknownSignerTombstoneIds) }
    }

    /**
     * Clears every preference but the synced-settings clock, so the reset is stamped as this
     * device's edit and travels to the reader's other devices like any other change (T-541).
     */
    suspend fun resetToDefaults() {
        edit { prefs ->
            val clockState = prefs.asMap().filterKeys { it.name in SyncedSettingsClock.stateKeys }
            prefs.clear()
            clockState.forEach { (key, value) -> (value as? String)?.let { prefs[stringPreferencesKey(key.name)] = it } }
        }
    }

    /**
     * The settings a backup or a sync-up carries (iOS `KudosBackupSettings.capture`): the named
     * fields, this device's real edit stamps (`modifiedAt`) and its stored extras.
     */
    suspend fun captureBackupSettings(): io.github.cidy02.kudos.core.model.BackupSettings {
        var captured: SyncedSettings.Captured? = null
        val prefs = dataStore.edit { captured = SyncedSettings.capture(PreferencesSyncedSettingsStore(it), clock()) }
        val stamps = captured!!
        return io.github.cidy02.kudos.core.model.BackupSettings
            .fromSettings(settingsFromPreferences(prefs))
            .copy(modifiedAt = stamps.modifiedAt, extras = stamps.extras)
    }

    /**
     * iOS `KudosBackupSettings.apply(to:fromSync:archiveDate:)`: a sync takes each setting only
     * when it is newer than this device's; an explicit restore takes the file's values.
     */
    suspend fun applyBackupSettings(incoming: SyncedSettings.Incoming, fromSync: Boolean, archiveDate: Instant?) {
        dataStore.edit { prefs ->
            SyncedSettings.apply(PreferencesSyncedSettingsStore(prefs), incoming, fromSync, archiveDate, clock())
        }
    }

    /**
     * Replace all preference keys from a full settings snapshot, without the synced-settings
     * clock's verdicts. Backup and sync restores use [applyBackupSettings].
     */
    suspend fun replaceAll(settings: KudosSettings) {
        val current = snapshot()
        edit { prefs ->
            prefs[Keys.ReaderMode] = settings.reader.readerMode.storageValue
            prefs[Keys.ReaderTwoPage] = settings.reader.readerTwoPage
            prefs[Keys.ReaderCustomize] = settings.reader.readerCustomize
            prefs[Keys.ReaderBoldText] = settings.reader.readerBoldText
            prefs[Keys.ReaderFontPt] = settings.reader.readerFontPt
            prefs[Keys.ReaderLineHeight] = settings.reader.readerLineHeight
            prefs[Keys.ReaderLetterSpacing] = settings.reader.readerLetterSpacing
            prefs[Keys.ReaderWordSpacing] = settings.reader.readerWordSpacing
            prefs[Keys.ReaderMargin] = settings.reader.readerMargin
            prefs[Keys.ReaderJustify] = settings.reader.readerJustify
            // Tighten only, like the privacy gates below: a restore must not switch off the
            // reader's delete confirmation (A57, iOS `aRestoreCannotRelaxPrivacyGates`).
            prefs[Keys.ConfirmBeforeDelete] = current.app.confirmBeforeDelete || settings.app.confirmBeforeDelete
            prefs[Keys.HideMatureContent] = current.privacy.hideMatureContent || settings.privacy.hideMatureContent
            
            val newMatureMode = if (current.privacy.matureContentMode == MatureContentMode.Hide) {
                MatureContentMode.Hide
            } else {
                settings.privacy.matureContentMode
            }
            prefs[Keys.MatureContentMode] = newMatureMode.storageValue
            
            val newBiometric = current.privacy.requireBiometricToReveal || settings.privacy.requireBiometricToReveal
            prefs[Keys.RequireBiometricToReveal] = newBiometric
            
            prefs[Keys.AppTheme] = settings.app.appTheme.storageValue
            prefs[Keys.ReaderTheme] = settings.reader.readerTheme.storageValue
            prefs[Keys.MatchAppReaderTheme] = settings.reader.matchAppReaderTheme
            // iOS does not back up readerCustomPaperHex; a restore returns to the preset.
            prefs.remove(Keys.ReaderCustomPaperHex)
            // Absent (or JSON null) leaves the local accent. #990000 in any case is the
            // pre-2026-10-29 default, not a choice. Any other present value applies as stored.
            val incomingAccent = settings.app.chosenAccentColorHex
            if (incomingAccent != null && !io.github.cidy02.kudos.core.model.isLegacyUnchosenAccentColorHex(incomingAccent)) {
                prefs[Keys.AccentColorHex] = incomingAccent
            }
            settings.app.restorableWorkSymbolPlacement?.let { prefs[Keys.WorkSymbolPlacement] = it }
            prefs[Keys.AutoPreserveSmallSeries] = settings.app.autoPreserveSmallSeriesOnSaveForLater
            prefs[Keys.AutoPreserveSeriesThreshold] = settings.app.autoPreserveSeriesWorkThreshold
            // Absent or malformed leaves the local layout (iOS 557b0d18).
            settings.app.libraryPageArrangement?.let {
                prefs[Keys.LibraryPageArrangement] = it.toJson().toString()
            }
            // Absent key in older backups leaves the local cover preference untouched.
            settings.app.backupUseEmbeddedCoverArt?.let { prefs[Keys.UseEmbeddedCoverArt] = it }
            // iOS: absent leaves the local page turn; an unknown string is not written.
            io.github.cidy02.kudos.core.model.ReaderPageTurnStyle.knownStyle(settings.reader.readerPageTurn)
                ?.let { prefs[Keys.ReaderPageTurn] = it.storageValue }
        }
    }

    /** Apply [transform] to the latest stored layout, so two quick edits both land. */
    suspend fun editLibraryPageArrangement(
        transform: (io.github.cidy02.kudos.core.model.LibraryPageArrangement) -> io.github.cidy02.kudos.core.model.LibraryPageArrangement
    ) {
        edit {
            val current = io.github.cidy02.kudos.core.model.LibraryPageArrangement
                .fromJsonString(it[Keys.LibraryPageArrangement])
                ?: io.github.cidy02.kudos.core.model.LibraryPageArrangement.Default
            it[Keys.LibraryPageArrangement] = transform(current).toJson().toString()
            it[Keys.SyncHasPendingChanges] = true
        }
    }

    /** Persist the layout and mark folder sync dirty: iOS 2407882d, the layout is a synced setting. */
    suspend fun updateLibraryPageArrangement(arrangement: io.github.cidy02.kudos.core.model.LibraryPageArrangement) {
        edit {
            it[Keys.LibraryPageArrangement] = arrangement.toJson().toString()
            it[Keys.SyncHasPendingChanges] = true
        }
    }

    suspend fun updateAccentColor(hex: String) {
        edit { it[Keys.AccentColorHex] = hex }
    }

    private fun settingsFromPreferences(preferences: Preferences): KudosSettings {
        val defaults = KudosSettings.Defaults
        val rawAccent = preferences[Keys.AccentColorHex]
        return KudosSettings(
            reader = ReaderSettings(
                readerFontId = preferences[Keys.ReaderFontId]
                    ?: defaults.reader.readerFontId,
                readerMode = ReaderMode.fromStorage(preferences[Keys.ReaderMode]),
                readerTwoPage = preferences[Keys.ReaderTwoPage]
                    ?: defaults.reader.readerTwoPage,
                readerCustomize = preferences[Keys.ReaderCustomize]
                    ?: defaults.reader.readerCustomize,
                readerBoldText = preferences[Keys.ReaderBoldText]
                    ?: defaults.reader.readerBoldText,
                readerFontPt = preferences[Keys.ReaderFontPt]
                    ?: defaults.reader.readerFontPt,
                readerLineHeight = preferences[Keys.ReaderLineHeight]
                    ?: defaults.reader.readerLineHeight,
                readerLetterSpacing = preferences[Keys.ReaderLetterSpacing]
                    ?: defaults.reader.readerLetterSpacing,
                readerWordSpacing = preferences[Keys.ReaderWordSpacing]
                    ?: defaults.reader.readerWordSpacing,
                readerMargin = preferences[Keys.ReaderMargin]
                    ?: defaults.reader.readerMargin,
                readerJustify = preferences[Keys.ReaderJustify]
                    ?: defaults.reader.readerJustify,
                readerTheme = ReaderThemeSetting.fromStorage(preferences[Keys.ReaderTheme]),
                matchAppReaderTheme = preferences[Keys.MatchAppReaderTheme]
                    ?: defaults.reader.matchAppReaderTheme,
                readerCustomPaperHex = io.github.cidy02.kudos.reader.ReadingAnnotationColor.customHex(
                    preferences[Keys.ReaderCustomPaperHex]
                ),
                keepScreenAwake = preferences[Keys.KeepScreenAwake]
                    ?: defaults.reader.keepScreenAwake,
                cardAtChapterEnds = preferences[Keys.ReaderCardAtChapterEnds]
                    ?: defaults.reader.cardAtChapterEnds,
                // iOS `capture`: an empty string is no choice.
                readerPageTurn = preferences[Keys.ReaderPageTurn]?.takeIf { it.isNotEmpty() }
            ),
            app = AppSettings(
                confirmBeforeDelete = preferences[Keys.ConfirmBeforeDelete]
                    ?: defaults.app.confirmBeforeDelete,
                showsZeroStats = preferences[Keys.ShowsZeroStats]
                    ?: defaults.app.showsZeroStats,
                keepsWorksYouRead = preferences[Keys.KeepsWorksYouRead]
                    ?: defaults.app.keepsWorksYouRead,
                downloadOnSubscribe = preferences[Keys.DownloadOnSubscribe]
                    ?: defaults.app.downloadOnSubscribe,
                appTheme = AppThemeSetting.fromStorage(preferences[Keys.AppTheme]),
                // Map a stored legacy #990000 to AO3 Red #821019 on read without rewriting storage.
                accentColorHex = io.github.cidy02.kudos.core.model.readingAccentColorHex(rawAccent),
                storedAccentColorHex = rawAccent,
                workSymbolPlacement = WorkSymbolPlacement.fromStorage(preferences[Keys.WorkSymbolPlacement]),
                storedWorkSymbolPlacement = preferences[Keys.WorkSymbolPlacement],
                autoPreserveSmallSeriesOnSaveForLater = preferences[Keys.AutoPreserveSmallSeries]
                    ?: defaults.app.autoPreserveSmallSeriesOnSaveForLater,
                autoPreserveSeriesWorkThreshold = preferences[Keys.AutoPreserveSeriesThreshold]
                    ?: defaults.app.autoPreserveSeriesWorkThreshold,
                libraryPageArrangement = io.github.cidy02.kudos.core.model.LibraryPageArrangement
                    .fromJsonString(preferences[Keys.LibraryPageArrangement]),
                useEmbeddedCoverArt = preferences[Keys.UseEmbeddedCoverArt]
                    ?: defaults.app.useEmbeddedCoverArt,
                storedUseEmbeddedCoverArt = preferences[Keys.UseEmbeddedCoverArt]
            ),
            privacy = PrivacySettings(
                hideMatureContent = preferences[Keys.HideMatureContent]
                    ?: defaults.privacy.hideMatureContent,
                matureContentMode = MatureContentMode.fromStorage(
                    preferences[Keys.MatureContentMode]
                ),
                requireBiometricToReveal = preferences[Keys.RequireBiometricToReveal]
                    ?: defaults.privacy.requireBiometricToReveal
            ),
            sync = SyncSettings(
                folderUri = preferences[Keys.SyncFolderUri],
                isEnabled = preferences[Keys.SyncIsEnabled] ?: false,
                lastSyncAt = preferences[Keys.SyncLastSyncAt]?.let { Instant.ofEpochMilli(it) },
                lastError = preferences[Keys.SyncLastError],
                lastManifestDigest = preferences[Keys.SyncLastManifestDigest],
                hasPendingChanges = preferences[Keys.SyncHasPendingChanges] ?: false
            )
        )
    }

    private object Keys {
        val AccountShortcuts = stringPreferencesKey(io.github.cidy02.kudos.account.AccountShortcutStore.key)
        val FavoriteScope = stringPreferencesKey("library.favorites.scope")
        val FavoriteOrder = stringPreferencesKey("library.favorites.order")
        val TagsUnreadOnly = booleanPreferencesKey("library.favorites.tagsUnreadOnly")
        val FavoriteAuthorFilter = stringPreferencesKey("library.favorites.authorQuickFilter")
        val HistoryGrouping = stringPreferencesKey("library.history.grouping")
        val RecentWritingTags = stringPreferencesKey("writing.recentTags.v1")
        val SpeechRate = floatPreferencesKey("readerSpeechRate")
        val SpeechVoiceIdentifier = stringPreferencesKey("readerSpeechVoiceID")
        /** KOKORO-ENGINE: the stored voice is a Kokoro v1.0 name, not a sherpa index. */
        val SpeechVoiceKokoroV1 = booleanPreferencesKey("readerSpeechVoiceID.kokoroV1")
        val SpeechReadAuthorNotes = booleanPreferencesKey("readerSpeechReadAuthorNotes")
        val SpeechPitch = floatPreferencesKey("readerSpeechPitch")
        val SpeechEngine = stringPreferencesKey("readerSpeechEngine")
        val ReaderOrientationLock = stringPreferencesKey("readerOrientationLock")
        val ReaderFontId = stringPreferencesKey("readerFontID")
        val ReaderMode = stringPreferencesKey("readerMode")
        val ReaderTwoPage = booleanPreferencesKey("readerTwoPage")
        val ReaderPageTurn = stringPreferencesKey(io.github.cidy02.kudos.core.model.ReaderPageTurnStyle.STORAGE_KEY)
        val ReaderCustomize = booleanPreferencesKey("readerCustomize")
        val ReaderBoldText = booleanPreferencesKey("readerBoldText")
        val ReaderFontPt = doublePreferencesKey("readerFontPt")
        val ReaderLineHeight = doublePreferencesKey("readerLineHeight")
        val ReaderLetterSpacing = doublePreferencesKey("readerLetterSpacing")
        val ReaderWordSpacing = doublePreferencesKey("readerWordSpacing")
        val ReaderMargin = doublePreferencesKey("readerMargin")
        val ReaderJustify = booleanPreferencesKey("readerJustify")
        val KeepScreenAwake = booleanPreferencesKey("keepScreenAwake")
        val ReaderCardAtChapterEnds = booleanPreferencesKey(io.github.cidy02.kudos.reader.ReaderEndState.PREFERENCE_KEY)
        val DownloadOnSubscribe = booleanPreferencesKey("downloadOnSubscribe")
        val ConfirmBeforeDelete = booleanPreferencesKey("confirmBeforeDelete")
        val ShowsZeroStats = booleanPreferencesKey("showsZeroStats")
        val KeepsWorksYouRead = booleanPreferencesKey("keepsWorksYouRead")
        val HideMatureContent = booleanPreferencesKey("hideMatureContent")
        val MatureContentMode = stringPreferencesKey("matureContentMode")
        val RequireBiometricToReveal = booleanPreferencesKey("requireBiometricToReveal")
        val AppTheme = stringPreferencesKey("appTheme")
        val ReaderTheme = stringPreferencesKey("readerTheme")
        val MatchAppReaderTheme = booleanPreferencesKey("matchAppReaderTheme")
        val ReaderCustomPaperHex = stringPreferencesKey("readerCustomPaperHex")
        val AccentColorHex = stringPreferencesKey("accentColorHex")
        val WorkSymbolPlacement = stringPreferencesKey("workSymbolPlacement")
        val UseEmbeddedCoverArt = booleanPreferencesKey("useEmbeddedCoverArt")
        val LibraryPageArrangement = stringPreferencesKey("library.page.arrangement")
        val AutoPreserveSmallSeries = booleanPreferencesKey("autoPreserveSmallSeriesOnSaveForLater")
        val AutoPreserveSeriesThreshold = androidx.datastore.preferences.core.intPreferencesKey(
            "autoPreserveSeriesWorkThreshold"
        )
        /** Device-local first-launch flag; not included in backup-compatible settings. */
        val LastSeenChangelogVersion = stringPreferencesKey("lastSeenChangelogVersion")
        /** Device-local Rich Text beta flag (iOS `RichEditorFeatureFlag.storageKey`); not in backup or sync. */
        val ExperimentalRichTextEditorEnabled = booleanPreferencesKey("experimentalRichTextEditorEnabled")
        /** Device-local Writing Studio goal and section (iOS `UserDefaults.standard`); not in backup or sync. */
        val WritingStudioDailyWordGoal = intPreferencesKey("writingStudioDailyWordGoal")
        val WritingStudioSelectedSection = stringPreferencesKey("writingStudioSelectedSection")
        val HasCompletedOnboarding = booleanPreferencesKey("hasCompletedOnboarding")
        val HasConfiguredSyncFolder = booleanPreferencesKey("hasConfiguredSyncFolder")
        val HasPermanentlyDismissedSyncFolderOnboarding = booleanPreferencesKey("hasPermanentlyDismissedSyncFolderOnboarding")
        val CollapsedSections = stringSetPreferencesKey("collapsedSections")
        val SyncIsEnabled = booleanPreferencesKey("syncIsEnabled")
        val SyncFolderUri = stringPreferencesKey("syncFolderUri")
        val SyncLastSyncAt = androidx.datastore.preferences.core.longPreferencesKey("syncLastSyncAt")
        val SyncLastError = stringPreferencesKey("syncLastError")
        val SyncLastManifestDigest = stringPreferencesKey("syncLastManifestDigest")
        val SyncHasPendingChanges = booleanPreferencesKey("syncHasPendingChanges")
        val TombstoneMigrationComplete = booleanPreferencesKey("tombstoneMigrationComplete")
        val TrustedTombstonePublicKeys = stringSetPreferencesKey("trustedTombstonePublicKeys")
        val TrustedTombstoneDeviceRecords = stringPreferencesKey("trustedTombstoneDeviceRecords")
        val RevokedTombstonePublicKeys = stringSetPreferencesKey("revokedTombstonePublicKeys")
        val UnknownSignerTombstoneIds = stringSetPreferencesKey("unknownSignerTombstoneIds")
    }

    companion object {
        const val DataStoreName = "kudos_settings"
    }
}

/** DataStore's preferences as the clock's key-value view; keys are matched by name. */
internal class PreferencesSyncedSettingsStore(private val prefs: MutablePreferences) : SyncedSettingsStore {
    override fun get(key: String): Any? = prefs.asMap()[stringPreferencesKey(key)]

    override fun put(key: String, value: Any) {
        when (value) {
            is Boolean -> prefs[booleanPreferencesKey(key)] = value
            is Int -> prefs[intPreferencesKey(key)] = value
            is Long -> prefs[longPreferencesKey(key)] = value
            is Float -> prefs[floatPreferencesKey(key)] = value
            is Double -> prefs[doublePreferencesKey(key)] = value
            is String -> prefs[stringPreferencesKey(key)] = value
            else -> throw IllegalArgumentException("Unsupported setting type for $key")
        }
    }

    override fun remove(key: String) {
        prefs.remove(stringPreferencesKey(key))
    }
}
