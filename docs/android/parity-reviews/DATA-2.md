# DATA-2: Typed work fields (reading status, author identities, cover pin, D3 counts, D8/D9 provenance)

Branch `claude/android-parity-data-2`, cut from `claude/android-parity-wave0` at 5ff19405.
Implementation 380c4620, CI fix 2c536642, review fixes ad962f81, this note after them.

## What now matches iOS

iOS files followed: `Models/Models.swift` (`SavedWork` fields, `hasRecordedStatus`,
`validatedChapterWordCountsJSON`, `validatedWordUnitRaw`), `Models/WorkProvenance.swift`,
`Services/KudosBackup.swift` (`KudosBackupWork` init, coding keys and decoder, `apply`,
`mergeProvenance`, `shouldApplyIncomingCover`, the restore loop around `replaceEPUB`, the archive
date strategy and `clampedArchiveDate`), `UIComponents/GeneratedCoverRecipe.swift` (`pinnedAt`,
`supportedPin`, `clampingFuturePinIfSupported`), `Services/ReadingQueueService.swift`
(`replaceEPUB`), `Services/PersistenceSync.swift` (`SyncMerge.shouldApplyIncoming`).

- **Room v17** (`KudosDatabaseMigrations.MIGRATION_16_17`, `WorkEntity`, `SavedWork`,
  `EntityMappers`): 20 additive `works` columns with iOS's defaults and no backfill:
  `readingStatusRaw`, `stopReasonRaw`, `stopTag`, `stopNote`, `chapterWordCountsJSON`,
  `wordUnitRaw` (TEXT NOT NULL DEFAULT ''), `stackThreshold` (DEFAULT 3),
  `stackBaselineChapterCount`, `statusWasRecorded` (DEFAULT 0), and nullable `statusChangedAt`,
  `stoppedAt`, `coverRecipeJSON`, `importSourceRaw`, `importSourceSince`, `kudosAtSave`,
  `hitsAtSave`, `bookmarksAtSave`, `statsSavedAt`, `ageDaysAtSave`, `fandomWorksAtSave`. The
  migration SQL and the entity's `@ColumnInfo(defaultValue)` agree (`''`, `3`, `0`), the same
  pattern as v16's `epubDigest`. `authorIdentitiesJSON` already had a column.
- **Export** (`BackupMappers.withRecordFields`), as iOS `KudosBackupWork(work:)`: the status group
  only when `hasRecordedStatus`, and then every key (defaults included, cleared dates as JSON
  `null`, `statusWasRecorded: true`); `authorIdentitiesJSON`, `chapterWordCountsJSON`,
  `wordUnitRaw` omitted when empty; `coverRecipeJSON` and the provenance keys omitted when nil.
  Dates are `yyyy-MM-dd'T'HH:mm:ss.SSS'Z'` (iOS's fractional ISO-8601). An untouched work writes
  none of the keys, so Android re-exports stay as before.
- **Import** (`BackupManifest.BackupWork`): every key optional. `statusChangedAt`/`stoppedAt`
  keep absent apart from a present `null` (`PresentNullJsonSerializer`, iOS `Date??`);
  `authorIdentitiesJSON` decodes a non-string as absent (iOS `try?`, `LenientOptionalStringSerializer`);
  a bad date string fails validation (`WorkRecordFieldsMerge.validateDates`), as iOS's decoder
  fails the archive; dates are clamped to now + 24 h (`clampedArchiveDate`).
- **Merge** (`backup/WorkRecordFieldsMerge.kt`), run from `BackupMergeService` on every path that
  iOS runs `apply` on (new row, Reconcile, a live record over a parked work, Replace Library):
  - status: on a winning record (`isNewRecord || shouldApplyIncoming`), each present key is
    adopted; an absent key never clears, however new the archive;
  - `authorIdentitiesJSON` (X-2c): a non-empty value fills an empty local one or follows a winning
    record; absent or empty never clears;
  - `coverRecipeJSON`: its own `pinnedAt` clock (never the work clock), Replace adopts any present
    value, two automatic pins (`pinnedAt` 0) that this build can read are ranked by fandom, closed
    ring, tier, then the strings; a readable pin more than 24 h ahead has only its `pinnedAt`
    number rewritten; a recipe this build cannot read (newer renderer, unknown key) passes through
    byte for byte;
  - D3 counts and unit: validated (non-empty array of non-negative integers re-encoded compactly;
    `words`/`characters`), adopted when local is empty, in Replace, or on a winning record;
  - D8/D9: set once; Replace adopts the archive's when present; at-save members merge one by one.
  - Merge mode's add-only overlap leaves every DATA-2 field alone, as iOS's `continue`.
- **EPUB bytes** (`afterEpubInstall`, `clearCountsIfBytesChanged`), iOS `replaceEPUB`: counts and
  unit are cleared when a known digest changes; a restore that installed the archive's EPUB then
  re-applies the record's own validated counts; Merge's gap-fill of a missing file does not. The
  same clear runs where Android writes an EPUB over an existing work: re-download and reconversion
  (380c4620), and, since ad962f81, an EPUB import or a converted import over an existing work
  whose file was missing.
- **Folder sync**: the keys are typed now, so `carryUnknownRecordKeys` no longer carries the
  folder's copy of them; Android writes what it stored. iOS's stopped status with a note survives
  sync and an Android edit (`SyncManifestPassthroughTest.iosStoppedStatusAndWorkFieldsSurviveSyncAndAnAndroidEdit`).

## Tests

- `backup/WorkRecordFieldsBackupTest.kt` (26): export shape, status merge, X-2c, cover pin, D3,
  provenance, Room and archive round trips. iOS tests mirrored (each named in its KDoc):
  `ReadingLogBackupTests.defaultInsightsFieldsAreAbsentFromManifest`,
  `.sessionsFavoritesAndWatermarksRoundTrip`, `.recordedDefaultsReplaceOlderValuesOnExistingRows`;
  `InsightsP3BackupTests.provenanceRoundTripsAndAnUntouchedWorkExportsNoKeys`,
  `.anArchiveWithoutTheKeysNeverWipesWhatTheDeviceRecorded`, `.mergeKeepsFirstFactsAndReplaceAdoptsTheArchives`,
  `.replaceNeverClearsAMemberTheArchiveRecordOmits`;
  `InsightsD3D4PersistenceTests.d3BackupFieldsOmitWhenEmptyRoundTripValidValuesAndSurviveOldPayloads`,
  `.backupReconcileWithNewerEPUBBytesPreservesArchivedD3Fields`;
  `KudosBackupTests.nilLocalPinAdoptsIncomingDespiteNewerWorkClock`,
  `.laterBackfillDoesNotOverwriteEarlierShuffleAndTwoBackfillsConverge`,
  `.replaceLibraryRestoresArchivedCoverOverNewerLocalShuffle`,
  `.futureSkewedIncomingPinIsClampedDuringBackupRestore`,
  `.futureUndecodablePinPassesThroughRestoreAndActions`. Added in review: the scalar-order
  tie-break, and a present `null` date read from manifest text through both decoders Android uses
  (streamed file and staged tree), not only built as objects.
- `data/local/KudosDatabaseMigrationTest.kt`: `schema16MigratesToCurrentAndPassesRoomValidation`
  and `migrate16To17AddsDataTwoWorkFieldsWithIosDefaults`. `RoomDaoTest` expects version 17.
- `backup/SyncManifestPassthroughTest.kt`: the device check above, simulated; four assertions
  that pinned `authorIdentitiesJSON` as opaque pass-through now expect it typed (a malformed value
  is dropped, a newer record without it keeps the bylines, it reaches a new folder, a Replace
  exports the new library's bylines). `CrossPlatformRestoreTest` no longer asserts it is absent.
- Matrix row "Backup round-trip" (`docs/REGRESSION_TEST_MATRIX.md`).

## What still differs, and why

- **No writers yet.** No Android screen sets a status, pins a cover, measures chapter counts or
  records provenance; DATA-2 only stores and carries them (audit scope: "No UI; feature areas
  consume the columns"). Library (Stopped/Abandoned), work detail (cover) and Insights packages
  write them.
- **No cover reconcile after restore.** iOS runs `reconcileCoverMetadata` after `apply` (it may
  move a pin's tier or text to match the work) and counts reconciled pins in the summary. Android
  does not draw pins, so it keeps the recipe as written. Add it with the cover package.
- **First sync after the upgrade.** Before v17, Android carried iOS's status, pin, counts and
  provenance through the folder as unknown keys. Now they are typed, so if Android's copy of a
  work is newer than the folder's on that first sync, it does not adopt them (iOS's rule) and its
  manifest record omits them until the next iPhone sync writes them again. iOS keeps its own
  values throughout (an absent key is no opinion), and the next iPhone sync converges both. Two
  iPhones behave the same way; only a third device restoring from the folder in that window
  would miss them.
- **The EPUB digest is not stamped on Android writes.** iOS `replaceEPUB` sets `epubDigest` from
  the bytes it wrote. Android's `WorkImporter` paths compute the new digest only to decide the
  clear and leave the stored digest as it was (the backfill fills only an empty one), and the
  restore takes the archive's digest on a new row or a winning record (`toSavedWork`,
  `BackupMergeService.mergeWork`), which iOS deliberately never does. So a second download of identical bytes can clear counts again.
  Pre-existing; not changed here because the digest also drives sync and cover caches. Owner
  decision: stamp the digest in the writers, as iOS does.
- **Edge decoding.** Android takes an integral number written as `12.0` or `1e3` as an Int in
  chapter counts and pins, and its `BackupJson` is lenient (`isLenient`, `coerceInputValues`), so
  a few malformed values iOS rejects are accepted. Ints are 32-bit in `BackupWork`, 64-bit on iOS.
  None occurs in archives either app writes.
- **Canonical equivalence.** Swift's `String` comparison treats canonically equivalent strings as
  equal; the Android tie-break compares scalars as written. Only two pins whose JSON differs in
  Unicode normalization alone would be ranked differently.

## Decisions (and how to reverse)

1. **Pin tie-break by Unicode scalar** (ad962f81). Kotlin's `String >` orders UTF-16 units and
   disagreed with Swift when one title has a character above U+FFFF where the other has one in
   U+E000..U+FFFF; each platform then kept a different pin. Reverse: `incomingJSON > localJSON` in
   `shouldApplyIncomingCover`.
2. **Archive dates for DATA-2 fields clamp to now + 24 h only**, not to `exportedAt` as Android's
   `BackupValidator.parseInstant` does for the record clocks: these are facts, not sync clocks, and
   iOS's decoder clamps every date the same way. Reverse: use `parseInstant` in
   `WorkRecordFieldsMerge.parseArchiveDate`.
3. **Clamped pin number spelling.** Android writes the ceiling as a plain decimal from
   milliseconds (`BigDecimal`), iOS through `JSONSerialization`. The value is per-device "now"
   anyway, so the bytes never match across devices; only `pinnedAt` 0 pins are compared as strings.
4. **Unknown status values** are kept as written (`readingStatusRaw`, `stopReasonRaw`), like iOS.
5. **`.github/workflows/android.yml`** (2c536642) gained `--stacktrace` and a "Room schemas not in
   git" step. It is outside `android/`; keep it until 17.json is committed, then drop the step if
   the owner prefers. Reverse: revert that hunk.

## For the owner

- **Commit Room schema 17.** `android/app/schemas/io.github.cidy02.kudos.data.local.KudosDatabase/17.json`
  is not in git: there is no Android SDK in the agent session. CI now prints it in the step
  "Room schemas not in git" (run 49693856650 has it); copy it from the run log into that folder
  and commit it, so the next
  migration (DATA-3) can be tested from it. Do not hand-write it.
- **Docs to update** (outside this package's folder): `docs/SYNC_OPERATION_MATRIX.md` rows "Reading
  status", "Cover pin", "Insights provenance", "Chapter word counts" and "Authors" still say
  Android is opaque, and X-2c describes the old Android overlap rule; with DATA-2 Android follows
  the iOS column for all five.
- **iOS write-ups (not copied, low priority):**
  - Merge's gap-fill (`KudosBackupService.restore`, `mode == .merge`, missing file) calls
    `replaceEPUB`, which clears counts when the digest changes, but does not re-apply the
    archive's counts for the very bytes it installed, as the full restore path does. Probably
    intended ("Metadata stays untouched"); worth a look. Android mirrors iOS.
  - `shouldApplyIncomingCover`'s last tie-break (`incomingJSON > localJSON`) treats canonically
    equivalent strings as equal, so two such pins never converge; the matrix's `RK-VALUE` says
    "canonical value bytes". Comparing `Array(json.utf8)` would match the matrix.

## Licences

None added. No new dependency.

## Device-only checks

- iPhone sets a work to Stopped with a note; after a folder sync Android keeps the status, and
  after an Android edit (favourite, title) the next sync sends it back unchanged; the iPhone
  still shows Stopped with the note.
- A work pinned to a cover on the iPhone keeps that pin after a round trip through Android.
- A restore of an iPhone `.kudosbackup` on Android, then a backup from Android restored on a
  second iPhone: provenance ("Saved from", kudos at save) and chapter counts survive.
- Upgrade an Android install from v16 with a populated library: the app opens, every work reads
  as "no status recorded".

## Files touched

Shared backup files that DATA-5 also changed (where the combine step meets):

- `backup/BackupManifest.kt`: DATA-2 adds the fields at the end of `BackupWork`, two imports, and
  `LenientOptionalStringSerializer` at the end of the file. DATA-5 adds fields at the end of
  `BackupSettingsPayload`, just above `PresentNullJsonSerializer`'s KDoc. Separate hunks after
  ad962f81 moved the new serializer below `PresentNullJsonSerializer`.
- `backup/BackupMappers.kt`: DATA-2 changes `toBackupWork` (new `withRecordFields`) and the end of
  `toSavedWork`; DATA-5 changes `toBackupSettingsPayload`. Separate functions.
- `backup/SyncManifestPassthrough.kt` and `backup/BackupRepository.kt`: **not changed by DATA-2**.
  The typed keys leave `carryUnknownRecordKeys` through `BackupWork`'s descriptor, with no code
  change there.
- `backup/SyncManifestPassthroughTest.kt` (test): both packages changed it, in different tests
  (DATA-2: the new device-check test, the malformed-key test, the newer-record and new-folder
  tests, the Replace export test; DATA-5: the settings extras and stamps tests).

Other files: `backup/WorkRecordFieldsMerge.kt` (new), `backup/BackupMergeService.kt` (merge, Replace
and EPUB-install call sites), `backup/BackupValidator.kt` (one line), `core/model/SavedWork.kt`,
`data/local/KudosDatabase.kt` (version 17), `data/local/KudosDatabaseMigrations.kt`,
`data/local/entity/WorkEntity.kt`, `data/local/entity/EntityMappers.kt`, `app/KudosAppContainer.kt`
(registers the migration), `works/WorkImporter.kt`; tests `WorkRecordFieldsBackupTest`,
`KudosDatabaseMigrationTest`, `RoomDaoTest`, `CrossPlatformRestoreTest`;
`.github/workflows/android.yml`.

## CI

- Run 49644555392 on 380c4620: failed only `RoomDaoTest` (still expected version 16; fixed in
  2c536642), plus known timing flakes not from this package (`OwnWorksScreenTest`,
  `ActionParityFormsTest`, `SettingsA66ParityTest`).
- Run 49693856650 on 2c536642: passed (`./gradlew build` successful, Kokoro variant job passed).
  Its step "Room schemas not in git" printed `17.json`.
- Run 49696959958 on 57ce32b6 (review fixes and this note): 4625 tests, 2 failed, both timing
  flakes outside this package (`Brief3caScreenTest.row47NonemptyAccountPageFilteredToZeroHasClearWhichOnlyChangesLocalFilters`,
  a `ComposeTimeoutException`; `ReadingLogServiceTest.readerViewModelRecordsLocatorActivityAndClampedListeningMode`,
  already listed as a flake in SHELL-2). `:app:packageRelease` also failed; the new `--stacktrace`
  shows why: `java.lang.OutOfMemoryError: Java heap space` in `PackageAndroidArtifact`, so the
  occasional packaging failure is the runner's Gradle heap, not code. The new DATA-2 tests passed.
  Owner decision: raise `org.gradle.jvmargs` for CI. 2c536642's run, with the same code apart from
  the review fixes, passed in full.
