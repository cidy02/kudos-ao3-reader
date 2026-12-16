# DATA-5: Settings sync parity (stamps, extras, named fields, pronunciation stamps)

Branch `claude/android-parity-data-5`, cut from `claude/android-parity-wave0`.

## What changed and why

iOS (T-541) dates every synced setting: `settings.modifiedAt` says when each one last changed on
the writing device, `settings.extras` carries every setting beyond the named fields, and a folder
sync takes a value only when it is newer than this device's. Android wrote neither key, replaced
every named field on each restore, and so put back a setting the reader had just changed on the
other device (the audit's "Keep screen awake / text size" case). Pronunciation corrections had
the same gap: iOS merges them entry by entry by `pronunciations.stamps`.

Followed: `kudos-ao3-reader/Services/SyncedSettingsClock.swift`, `KudosBackupSettings` and
`KudosBackupPronunciations` in `kudos-ao3-reader/Services/KudosBackup.swift`,
`kudos-ao3-reader/Features/ReaderReadium/KokoroPronunciationStore.swift`, and
`FolderSyncService.swift` (only a folder sync passes `fromSync: true`).

- **Clock** (new `data/preferences/SyncedSettingsClock.kt`): a port of `SyncedSettingsClock`. Its
  state lives in the settings DataStore under iOS's names (`sync.settings.baseline`,
  `sync.settings.stamps`, `sync.settings.inferred`) as JSON strings (epoch milliseconds,
  fingerprints). The first look stamps nothing; after that a changed, added or removed value is an
  edit stamped "now". `incomingWins` and `adopt` are iOS's: an explicit restore always takes the
  file's value, a sync takes it only when its stamp is newer, a real stamp beats one inferred from
  an export date, and a copy with no stamps at all is dated by its `exportedAt` (inferred).
  `SwiftJsonStringArray` writes map-entry ids (`["key","entry"]`) exactly as Swift's
  `JSONEncoder` does (compact, `\/` escaped).
- **Which keys** (new `data/preferences/SyncedSettings.kt`): the named T-541 fields, iOS's privacy
  gates, the optional named fields (`accentColorHex`, `libraryPageArrangement`,
  `workSymbolPlacement`, `useEmbeddedCoverArt`) and the iOS `extras` keys Android stores, each
  with iOS's kind: `keepScreenAwake`, `showsZeroStats`, `downloadOnSubscribe`,
  `keepsWorksYouRead`, `browse.fandoms.groupsVariants`, `readerSpeechRate`/`Pitch` (number),
  `readerSpeechReadAuthorNotes`, `readerSpeechEngine`, `readerCustomPaperHex`,
  `library.favorites.order`/`scope`/`authorQuickFilter`/`tagsUnreadOnly`, `account.shortcuts`,
  and `writing.recentTags.v1` (iOS `Data`, written as `{"data": base64}`). `capture` exports only
  stored values and real stamps; `apply` is iOS's `apply(to:fromSync:archiveDate:)`: notes local
  changes first, writes a value only when it wins and then adopts its stamp, tightens the privacy
  gates only, takes `matureContentMode` only towards `hide`, never takes the legacy accent
  `#990000`, takes an extra only when its kind matches, and applies a stamped reset (an absent
  optional field or extra whose stamp wins is removed). One unreadable extra marks extras
  incomplete, so no extra is reset from that copy, as on iOS.
- **Repository** (`data/preferences/SettingsRepository.kt`): every write goes through one private
  `edit` that notes changes before and after, so each setter stamps what it changed. New
  `captureBackupSettings()` and `applyBackupSettings()`. `resetToDefaults()` keeps the clock's
  state, so a reset is itself stamped and travels. An injectable `clock` for tests.
- **Manifest** (`backup/BackupManifest.kt`, `backup/BackupMappers.kt`, `core/model/BackupSettings.kt`):
  `settings.modifiedAt` and `settings.extras` are written when non-empty (omitted otherwise, as
  iOS's `capture`), raw JSON on read so one bad entry drops only itself.
- **Restore and sync** (`backup/BackupRepository.kt`, `backup/SyncRepository.kt`, new
  `backup/SyncedSettingsPayload.kt`): settings are applied through the clock instead of
  `replaceAll` (still not in Replace mode); a folder sync and the legacy `.kudosbackup` in the
  folder pass `fromSync = true`; pronunciations go through the clock in every mode, as on iOS.
  `SyncedSettingsPayload` turns the raw and normalized payload into what `apply` takes: the reader
  font is written only when it survived normalization unchanged (iOS `skipsReaderFont`); a
  malformed optional field is neither written nor reset.
- **Folder pass-through** (`backup/SyncManifestPassthrough.kt`, new `backup/SyncedSettingsOverlay.kt`):
  the old per-key map merge for `settings.extras/modifiedAt` and `pronunciations.stamps` is
  replaced. Extras and stamps this build owns now come from this device; the folder's copy of an
  owned extra is kept only when this device has neither a value nor a stamp for it (so a value it
  could not read still passes on), and the folder's stamp only when the setting is unchanged.
  Keys this build does not own pass through untouched. The conflict-copy fold
  (`mergeStampedSettings` etc.) is unchanged.
- **Pronunciations** (`reader/speech/KokoroPronunciationStore.kt`, `settings/PronunciationSettings.kt`):
  the document gains iOS's `stamps`/`inferred`; `setOverride`, `removeOverride` and the new
  `updateGlobal` (paste) stamp each word; `apply` merges entry by entry by stamp and applies
  stamped removals; `corrections()` exports real stamps as `pronunciations.stamps`. Entry ids are
  iOS's `["g",w]`, `["f",key,w]`, `["w",key,w]`; the legacy `\u001F` form is still read.

## Tests

New, mirroring iOS:

- `data/preferences/SyncedSettingsTest.kt` (25): iOS `SyncedSettingsTests` (edits stamped after the
  first look, newer stamp wins, older conflict copy leaves the value, privacy gates only tighten,
  resets travel and are applied, a reset of a named optional field, a first choice on a device that
  never had the value, export date never beats a real stamp, one unreadable extra blocks resets,
  only stored extras travel, iOS kinds and value encodings, future stamps clamped, entry ids
  written as Swift writes them). `OmittedFieldKeepsPreferenceTests` is about works and is cited in
  comments only.
- `reader/speech/KokoroPronunciationSyncTest.kt` (10): the correction cases of
  `SyncedSettingsTests` and `KokoroPronunciationBackupTests` (stamped edits, per-entry newer wins,
  stamped removals, legacy ids, stamps through the manifest).
- `backup/SyncedSettingsOverlayTest.kt` (5): what the folder pass-through keeps and drops.
- `data/preferences/SettingsRepositorySyncedSettingsTest.kt` (4): iOS `CompleteSnapshotSyncTests
  .aSettingChangedHereSurvivesTheNextSyncAndReachesTheOtherDevice` on two DataStore repositories,
  the audit's two-device check (Keep screen awake on one, text size on the other; both keep both),
  a reset travelling end to end, and a device with no edits writing neither key.

Changed: `SyncManifestPassthroughTest` (owned extras are now this device's: exact stamp equality
replaced by per-key checks; the older-stamp merge test uses a pass-through key and asserts an
explicit Merge takes the file's `keepScreenAwake`, as iOS `fromSync: false`; the new-folder test
asserts only the old folder's unowned extras stay out) and `CrossPlatformFixtureFields`
(restored corrections compared without the local `inferred` dates a folder sync records).

Matrix rows: "Backup round-trip" and "Folder sync" (`docs/SYNC_OPERATION_MATRIX.md`).

## Decisions

- **Unset privacy gate.** iOS writes `local || incoming` for a gate never set here and stamps it at
  the next check. Android writes the same value but adopts it unstamped, so a fresh device does
  not start publishing gate stamps it never chose. Reverse: in `SyncedSettings.apply`, replace
  `adopt(key, null, store)` after the gate write with nothing (the next check then stamps it).
- **Android's gate defaults** count as the local value (`confirmBeforeDelete` and
  `hideMatureContent` default true here), so tightening compares against what the reader sees.
- **Named fields are written normalized** (clamped to Android's ranges); iOS writes the raw value.
  A value out of range on Android was never storable.
- **Not owned, so passed through untouched:** voice id/name, `readerPageTurn`,
  `checksSavedSeriesWeekly`, insights keys, `lastAddedReadingQueueID`, layout choices kept in
  SharedPreferences, iOS map extras, `library.history.grouping`. Adding one is a line in
  `SyncedSettings.extraKeys` with its iOS kind.
- **`readerCustomPaperHex`** now travels (iOS backs it up as an extra), so the clock path no longer
  clears it on restore; `replaceAll` (still used by older tests and callers) still does.
- **"Byte for byte"** is value-level: same keys, kinds, values and date format
  (`yyyy-MM-dd'T'HH:mm:ss.SSS'Z'`); JSON key order follows each platform's encoder.
- **Swift `\u00XX` case.** Entry ids with control characters are written with lowercase hex,
  which I believe matches `JSONEncoder`; not verifiable here (no iOS run). Only ids for words with
  control characters are affected; the reader still matches the other form.
- **`hasPendingChanges`** upload gating is unchanged; the clock decides only what a copy holds.

## Backup files touched (for the DATA-2 merge)

`backup/BackupManifest.kt` (two fields on `BackupSettingsPayload`), `backup/BackupMappers.kt`
(two lines in `toBackupSettingsPayload`), `backup/BackupRepository.kt` (settings apply,
pronunciation apply, `fromSync` plumbing, capture), `backup/SyncRepository.kt` (two call sites),
`backup/SyncManifestPassthrough.kt` (settings/pronunciation overlay call, old map merge removed),
new `backup/SyncedSettingsPayload.kt` and `backup/SyncedSettingsOverlay.kt`. No Room entity,
DAO or migration changed.

## Not checked here

- Device-only: change Keep screen awake on Android, then text size on an iPhone, sync both; each
  should keep both edits. Covered in unit tests on two Android repositories only.
- An iOS run reading Android's `modifiedAt`/`extras`/`pronunciations.stamps` (no iOS build here).

## CI

- 09310736 (run 49645710345): three real failures, all tests that pinned pre-DATA-5 behaviour.
  `ManifestRound5Test` (the streamed root shapes now also leave out the raw `modifiedAt`, `extras`
  and `stamps` payloads), `SyncRepositoryTest` (an explicit zip restore now takes the archive's
  custom font once its file lands, as iOS `incomingWins` is true outside sync; renamed
  `zipRestoreInstallsValidFontAndTakesItsSelector`), and `SyncManifestPassthroughTest` below.
- 778c7f6f (run 49694185580): those two fixed. `backupExportAfterImportedBackupPreservesUnmodeledFields…`
  now printed its message: after a library replace the export had every folder stamp but
  `readerMode`. That is right: a replace leaves settings alone (iOS applies settings only when
  mode != .replaceLibrary), and readerMode is a named field this device writes with its own value,
  so the archive's stamp for "paged" must not travel with it. The test now expects exactly that.
  Other failures were known timing flakes (ActionParityFormsTest, LibraryHistoryScreenTest,
  LargeTextScreensTest, ReadingLogServiceTest, fixed on its own branch) and the release packaging
  out-of-memory, fixed on DATA-2 (Gradle heap 6 GB).
