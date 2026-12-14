# DATA-9: shared fixtures run on both platforms (Android side)

Package: DATA-9 in `docs/android/PARITY_AUDIT.md` (branch `claude/android-parity-audit`).
Branch: `claude/android-parity-data-9`, cut from `claude/android-parity-merge` at `5382dde4`.

Scope of this branch: the Android half only. No production code changed. The iOS half (a
runner for `docs/sync-fixtures` and a wider golden in `KudosTests/`) is written up below for the
owner; nothing under `KudosTests/`, `kudos-ao3-reader/`, `KudosShared/`, `KudosWidgets/` or the
Xcode project was edited, and `docs/sync-fixtures/` was not edited either.

## What changed

All under `android/app/src/test/java/io/github/cidy02/kudos/backup/`:

- `SyncFixtureHarnessTest.kt` (new). Loads every `docs/sync-fixtures/*.json` in place, found by
  walking up from the working directory, as `CrossPlatformRestoreTest` finds `KudosTests/`.
  - `everyFixtureHasTheSchemaEnvelopeAndIsRunOrListed`: every fixture has the `_schema.json`
    `$id`, the required envelope keys, a known kind; every v8-compat case has a route and both
    `expected.ios` and `expected.android`; every v9-concurrency fixture is listed in `V9_NOT_RUN`
    and nothing else is.
  - `v8CompatCasesMatchIosOrARecordedAndroidGap`: builds each v8-compat case (local library and
    incoming manifest) with `_v8-builder.json`, runs Android's shipped merge
    (`BackupMergeService.merge`, the code the fixtures' `BMS:` references name) at
    `harness.opClock` with `harness.trust`, and compares the outcome with both columns. A case
    passes only as one of: parity (matches both columns); parity with a stale Android column
    (listed in `STALE_ANDROID_COLUMNS`); or a known gap (listed in `KNOWN_GAPS` with the package
    that closes it, asserted exactly as Android behaves today). A gap that closes, or a case that
    starts to differ, fails the test until the table is updated. A case the fixture marks as a
    disagreement must be in one of the two tables. The test prints a per-case report.
- `SyncFixtureBuilder.kt` (new). `_v8-builder.json` in Kotlin: record defaults, UUIDv5 ids
  (namespace `6b0b8f0e-…`), signed tombstones (Ed25519 seed `SHA-256("kudos-fixture-signer/<name>")`,
  `TombstoneSigning.payload`), and the stored-ZIP EPUB of `assetBytesRule`.
- `GoldenKeyDiff.kt` (new). Walks every key of an iOS manifest as JSON and reports how the same
  key reads in Android's manifest: `dropped`, `changed`, `number spelling`, `uuid case`.
- `CrossPlatformRestoreTest.kt`: new test `everyKeyTheIosGoldenCarriesComesBackOutOfAndroidUnchanged`.
  Restores the iOS golden (`ios-export.kudosbackup`) on a fresh Android device, exports, restores
  that export on a second device, exports again, and diffs both exports against the iOS manifest
  key by key (not through Android's typed model, which would hide an untyped key).
  `GOLDEN_KEY_DIFFS` lists every path that is not byte-identical.

## Results

### Golden keys (part 2)

Android drops no key the current iOS golden carries, after one export or after a second device.
Ten paths are not byte-identical; all are spelling, not data:

| Path | How it differs |
|---|---|
| `annotations[].id`, `bookmarks[].id`, `collections[].id`, `readingQueues[].id`, `tombstones[].id`, `tombstones[].recordID` | UUID case: iOS writes uppercase, Android lowercase. `_v8-builder.json` records that both platforms read either. |
| `annotations[].progression`, `readingSessions[].durationSeconds`, `settings.readerMargin`, `works[].lastScrollFraction` | Number spelling of a whole-number `Double`: iOS writes `33`, kotlinx.serialization writes `33.0`. Both decoders read either. |

Not compared, because the receiving device sets them by rule on both platforms: `exportedAt`, and
every `permanentDeletionScheduledAt` (a restored deletion starts its countdown on the receiving
device, iOS `archivedDeletionState`). Android-only keys (`exportedBy`, `collectionIDs`,
`readiumLocator*`) are outside the walk.

No package is assigned to the spelling differences: nothing reads them differently. If the owner
wants byte identity, Android would need an iOS-style number encoder and uppercase UUIDs on export
(owner decision; it would change every Android-written manifest).

The current golden covers far less than iOS writes (see "iOS additions" below), so "no key
dropped" holds only for this golden. Once iOS regenerates a wider one, this test lists each key
Android drops; the expected ones are the DATA-1..DATA-6 gaps in the audit.

### Sync fixtures (part 1)

8 v8-compat fixtures, 19 cases, all run. 11 v9-concurrency fixtures are checked for their
envelope and listed, not run: no shipped build has a v9 reducer.

| Case | Result |
|---|---|
| a1 both cases | parity |
| a2 control: no tombstone; control: permanent-reason tombstone | parity |
| a2 trusted non-permanent tombstone within the window | known gap, X-6 |
| a3 both cases | parity |
| b1, b1r | known gap, X-4 (memberships by id: two rows, iOS one); annotations match iOS |
| b3 empty-string locator, whitespace-only locator | known gap, X-10, iOS side (Android is DEC-21) |
| b3 Replace, annotations key present and `[]` | known gap, X-5 present-empty (iOS hides, Android removes) |
| b3 Replace, annotations key absent | parity; `expected.android` stale (A-563) |
| c1 cases 1–3 | parity (both platforms share the N-4/N-5 defects the fixture records) |
| c1 same, receiver's copy is preserved | known gap, X-2f: bytes stay d2 but Android's record digest becomes d1 |
| e1 key omitted | parity; `expected.android` stale (A-563) |
| e1 key present as `[]` | parity |

### Known gaps, with the package that fixes each

| Case | Rule | Package |
|---|---|---|
| a2 trusted non-permanent tombstone within the window | X-6: iOS restores the Recently Deleted copy while its window is open; Android lets the trusted tombstone suppress it | **unassigned**: X-6 is in no package's scope; tagged "DATA-7 (X-6; not yet in DATA-7's scope list)". Owner: add X-6 (MC-5) to DATA-7 or a new package. |
| b1, b1r | X-4: memberships keyed by id, iOS by (queue, work) | DATA-4 |
| b3 empty-string / whitespace-only locator | X-10: iOS dedupes blank anchors | iOS change (audit "Possible iOS bugs", DEC-21); Android stays |
| b3 Replace, annotations `[]` | X-5 present-empty: iOS hides the omitted annotation without a tombstone; Android removes it | **unassigned**: tagged "DATA-7 (X-5 present-empty Replace; not yet in DATA-7's scope list)". Owner: add to DATA-7. |
| c1 same, receiver's copy is preserved | X-2f: the mapped `epubDigest` is copied from the archive although the preserved bytes stay | DATA-7 (X-2f is in its scope). Its `expected.android` (`recordDigest d2`) is wrong about Android today; the gap records the current `d1` and closes when Android writes `d2`. |

DATA-1 (unapplied tombstone kinds) is not exercised by any fixture or by the current golden: the
golden's tombstones are both `savedSearch`. It becomes visible here once iOS adds tombstones of
the five unapplied kinds to its golden (see below).

### Fixture columns that are out of date (not edited here)

- `b3` "Replace, annotations key absent": `expected.android` says `annotations: []`; Android now
  keeps `x1` live, as iOS (A-563).
- `e1` "key omitted": `expected.android` says no sessions and 2 minted tombstones; Android now
  keeps `s1`, `s2` and mints none, as iOS (A-563).
- `c1` "same, receiver's copy is preserved": `expected.android` has `recordDigest: d2`; Android
  writes `d1` (X-2f). Either the column or Android is wrong; DATA-7 decides.
- `_v8-builder.json` `assetBytes` `d1` asks for 1000 bytes, but the rule's fixed entries alone
  take 1189 bytes. The builder here writes no padding when the size is below the minimum.

Whoever next edits `docs/sync-fixtures` should update those columns; the test then moves them out
of `STALE_ANDROID_COLUMNS` / `KNOWN_GAPS` (it fails until they are moved).

## Decisions (and how to reverse them)

- **Merge level, not repository level.** Cases run `BackupMergeService.merge` on snapshots, as
  `BackupMergeParityTest` does, not the Room apply. The fixtures cite `BMS:` lines and compare
  merge outcomes; the apply step (`BackupRepository.applyMergeResultLocked`) is covered by the
  existing repository tests. To reverse: seed Room with the local side and call
  `BackupRepository.importPackage`.
- **Deadline clock.** Android has no clock seam for a restored deletion's countdown
  (`BackupMappers.restoredDeletionState` reads `Instant.now()`; the fixtures' own
  `clockSubstitution` note says so). An expected deadline of `opClock + 90 d` is accepted as wall
  clock + 90 d at the time of the merge; any other deadline must match exactly. Adding a `now`
  parameter there is production code, out of scope here.
- **Id case.** The incoming manifest is iOS-shaped (uppercase ids), the local library
  Android-shaped (lowercase), per the builder.
- **Preserved.** `harness.preserved` applies to the receiving device's copy only (the case names
  say "receiver's copy is preserved").
- **Tombstone AO3 id.** A tombstone takes the AO3 id of its work on the same side, else 111
  (the builder names none; every fixture uses 111).
- **Column readings.** `epub` and `installedDigest` are the digest of the bytes that end up on disk
  (the planned write, else the local file); `recordDigest` is the work's `epubDigest`; `hidden`
  is always false on Android (no hidden state); `tombstonesMinted` counts tombstones that are in
  neither the local library nor the incoming manifest. An unknown column key fails the case.
- **Byte identity of the golden.** UUID case and number spelling are reported, not hidden, and
  asserted exactly in `GOLDEN_KEY_DIFFS`.

## iOS additions for the owner (not done here)

1. **A runner for `docs/sync-fixtures`.** The same shape as `SyncFixtureHarnessTest`: build each
   v8-compat case with `_v8-builder.json`, run `KudosBackupService.restore` at
   `harness.opClock` (`archivedDeletionState(now:)` and `clampedArchiveDate(now:)` are already
   injectable), compare with `expected.ios`. The b3 X-10 cases should then fail on iOS until DEC-21
   is applied there.
2. **Widen the cross-platform golden** (`KudosTests/CrossPlatformBackupTests.swift`,
   `CrossPlatformFixtureFields.swift`, regenerate with `KUDOS_WRITE_GOLDEN=1`, then copy
   `ios-export.kudosbackup` and `expected-values.json` to
   `android/app/src/test/resources/cross-platform/`). Keys iOS writes that the current golden
   lacks, from the `CodingKeys` in `kudos-ao3-reader/Services/KudosBackup.swift`:
   - Top level: `followedTags`, `tagAliases`, `chapterUpdateEvents`, `ownAO3ActionEvents`,
     `insightsEventTombstones`, `writingRecovery`, `documents`.
   - `works[]`: `readingStatusRaw`, `statusChangedAt`, `stoppedAt`, `stopReasonRaw`, `stopTag`,
     `stopNote`, `stackThreshold`, `stackBaselineChapterCount`, `statusWasRecorded`,
     `authorIdentitiesJSON`, `coverRecipeJSON`, `coverArtPreference`,
     `coverArtPreferenceChangedAt`, `chapterWordCountsJSON`, `wordUnitRaw`, `importSourceRaw`,
     `importSourceSince`, `kudosAtSave`, `hitsAtSave`, `bookmarksAtSave`, `statsSavedAt`,
     `ageDaysAtSave`, `fandomWorksAtSave`.
   - `readingSessions[]`: `tzOffsetSeconds`, `startProgress`, `startSpineIndex`, `modeRaw`,
     `playbackRate`, `activeSeconds`, `deviceID`, `rulesVersion`, `fandoms`, `relationships`,
     `characters`, `freeformTags`, `rating`, `warnings`, `categories`, `authorAccounts`,
     `language`, `isCompleteAtVisit`, `metadataSnapshotRecorded`, `ao3SeriesID`,
     `seriesPosition`, `publishedYear`, `chapterSecondsJSON`, `chapterWordsJSON`,
     `skimmedChaptersJSON`, `skimmedStoryChaptersJSON`, `reachedStoryChaptersJSON`,
     `endedAtChapterEnd`, `peekedAtEnding`.
   - `readingQueues[]`: `smartRulesJSON`, `searchSources`, `searchSourcesModifiedAt`, `sources`,
     `sourcesModifiedAt`.
   - `readingQueueMemberships[]`: `stateRaw`, `stateWasRecorded`, `originKindRaw`,
     `originSearchID`, `originLabel`.
   - `collections[]`: `lastMembershipChangedAt`. `savedSearches[]`: `lastOpenedAt`.
   - `settings`: `modifiedAt`, `extras`, `libraryPageArrangement`, `workSymbolPlacement`,
     `useEmbeddedCoverArt`, `checksSavedSeriesWeekly`, `readerPageTurn`, `readerSpeechVoiceID`,
     `readerSpeechVoiceName`, `lastAddedReadingQueueID`, `discreetMode`, `hideReadingTime`,
     `countRereads`, `countReadAloud`, `askAboutUntouched`, `untouchedDays`, `excludedFandoms`,
     `excludedTags`, `excludedWorkIDs`.
   - `pronunciations`: `stamps`.
   - `tombstones[]`: one of each kind Android does not apply (`followedTag`, `tagAlias`,
     `queueSource`, `chapterUpdateEvent`, `ownAO3ActionEvent`), signed, so DATA-1 is covered.
   - Non-default values throughout (no key may default away), as `CrossPlatformFixtureFields`
     already requires.
3. **Stop stripping those keys in the iOS comparison** (`canonicalManifest` in
   `CrossPlatformBackupTests.swift` removes `writingRecovery`, `documents`, settings
   `readerFontID`, `libraryPageArrangement`, `workSymbolPlacement`, `modifiedAt`, `extras`, works
   `authorIdentitiesJSON`, collections `lastMembershipChangedAt`) once Android carries them, and
   assert iOS's own re-export of the Android archive keeps each key byte for byte.

When the wider golden lands, `CrossPlatformRestoreTest.everyKeyTheIosGoldenCarriesComesBackOutOfAndroidUnchanged`
will fail and list each path Android drops or changes; put them in `GOLDEN_KEY_DIFFS` tagged with
the audit package (DATA-1 tombstones, DATA-2 work keys, DATA-3 entities, DATA-4 record keys,
DATA-5 settings, DATA-6 writing recovery and documents), and the list shrinks as each package
lands. Note that `CrossPlatformRestoreTest.assertDeviceLocalFieldsAreAbsent` asserts that
`authorIdentitiesJSON` is absent; iOS dropped that rule at T-541, so it must go when the golden
carries the key (DATA-2 owns exporting it).

## What could not be checked here

- No local Android SDK: the tests ran only on GitHub Actions.
- Nothing ran on iOS; the iOS columns are taken from the fixtures as written.
- The sync-folder goldens (`ios-sync-folder/`, `android-after-ios-sync-folder/`) are not diffed
  key by key here; `SyncRepositoryTest` reads them through the typed model. The same
  `GoldenKeyDiff` can be pointed at them.
- Nothing needs a person on a phone: the package is tests only.

## CI

- Diagnostic runs: 49367652688, 49372566204 (both failed on the new tests by design, to read
  Android's actual outcomes; the second used a temporary full-exception setting in
  `app/build.gradle.kts`, removed again).
- Final run: see the report for the run id; expected failures only from the base (`lintDebug`
  19 errors from `ShakeDetector.kt`, and the flaky storage test).
