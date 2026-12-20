# DATA-7: Align remaining merge rules with iOS

Package: DATA-7 in `docs/android/PARITY_AUDIT.md` (branch `claude/android-parity-audit`), plus the two
rules the DECISIONS entry of 2026-12-15 added (X-6 and X-5 present-empty Replace for annotations).
Branch: `claude/android-parity-data-7`, cut from `claude/android-parity-wave2` at `ae5a679b`.

Rule numbers are the disagreement ids of `docs/SYNC_OPERATION_MATRIX.md` §1.

## What changed and why

iOS files followed: `kudos-ao3-reader/Services/KudosBackup.swift` (`restoreIsolatedContents`: tombstone
adoption, the works loop, the user-tag union, Replace omission; `apply`, `mergedText`,
`mergedPositive`, `newest`; `TombstoneIndex`: `indexNewest`, `suppressesResurrection`,
`collectionResolution`, `queueResolution`, `isRecentlyDeletedCopy`; `restoreAnnotations`; saved-search
restore), `Services/PersistenceSync.swift` (`SyncTombstones.isPermanent`, `replaces`, the permanent
reasons), `Services/ReadingQueueService.swift` (`replaceEPUB` stamps the digest),
`Services/FolderSyncService.swift` (`writeSyncOriginal`, `writeIfChanged`, `readRemoteOriginals`),
`Services/KudosBackupOriginalFiles.swift` (`restoreOriginal`), `Services/WorkTags.swift`
(`ao3WorkID(from:)`), `Services/PreservedWorkService.swift` (`recoveryWindow`).

All production changes are in `android/app/src/main/java/io/github/cidy02/kudos/backup/`.

- **X-2 text and counters** (`BackupMergeService.withIosScalarRules`, used by `mergeWork` for both
  outcomes of the work clock and by `applyReplaceWork`). iOS `apply` runs the same rules in every
  mode, with `incomingWins` forced true in Replace:
  - `title`, `author`, `summary`, `sourceUrl`, `rating`, `language`, `datePublished`, `dateUpdated`,
    `chapters`, `seriesTitle`, `seriesUrl` follow `mergedText`: blank incoming text (after trimming)
    never overwrites; otherwise a winning record or an empty local value takes it. Before, a winning
    archive copied blanks over all of them but the two dates, and a losing one filled only four.
  - `wordCount`, `kudos`, `comments`, `bookmarks`, `hits` follow `mergedPositive`: zero or negative
    incoming never overwrites (Android's `null` counts as iOS's `0`).
  - `seriesPosition` is iOS's guarded max (`incomingWins || local == 0`), and `knownChapterCount`
    takes the archive's value when the archive wins or the local count is unknown or zero.
  - `lastUpdateCheck` is the newer of the two whoever wins (iOS `newest`).
- **X-2b** `workTagsFetched` is ORed whoever wins (it could regress when the archive won).
- **X-2d** `ao3WorkID` and `ao3SeriesID` are local-first in every mode:
  `local ?: archive ?: the id the archive's URL names`. A new row reads the id from the URL when the
  record has none (`BackupMappers.toSavedWork`, which only the merge uses), through
  `iosAo3WorkIdFromUrl`, a port of iOS `WorkTags.ao3WorkID(from:)` (the path component after `works`,
  read as a whole integer). The work tombstone lookup does the same (iOS `suppressesResurrection`).
- **X-2f** `epubDigest` is never taken from the archive. A new row starts with none, an existing row
  keeps its own, and only an install of the archive's bytes stamps the digest of those bytes
  (`WorkRecordFieldsMerge.afterEpubInstall`, iOS `replaceEPUB`), Merge's gap-fill included. Nothing in
  Android compares the stored digest with a folder's: sync compares the bytes on disk with the
  manifest's digest (`SyncRepository.isUnchangedLocally`), and the launch backfill hashes any book
  whose digest is empty.
- **X-3** File Merge leaves an overlapping row as it is, `downloadedAt` included (iOS `continue`s before
  `apply`). Only a missing EPUB is filled, as before.
- **X-5b** User tags are a union in Replace too (iOS "never infer deletion from absence"). The apply
  step was already add-only, so on a device this only changes the merge result, not the stored tags.
- **X-6 Recently Deleted copies** (`TombstoneIndex.isRecentlyDeletedCopy`). A trusted tombstone that
  is not a permanent delete no longer suppresses the archive's own copy of a work, collection or
  queue in Recently Deleted while its window is open (the archive's schedule, else `deletedAt` +
  90 days, still ahead of the merge clock) and the tombstone is at most 120 seconds after the copy's
  own clock. The restored row lands in Recently Deleted with a countdown that starts on this device,
  as before. iOS applies this to collections and queues too (fifth T-541 review), so Android does.
- **X-7 tombstone ties, both stages.**
  - Adoption (`TombstoneAdoption`, which replaces DATA-1's `PassThroughTombstones` and now serves
    every kind): markers are held by `recordTypeRaw|recordID`, both inside the signed payload. The
    newest deletion wins and on an equal date a permanent reason beats one that is not
    (`SyncTombstones.replaces`). A later deletion is carried onto the row already on file with every
    signed field (date, reason, signer, signature, AO3 id, URL, device), so the device keeps one row
    per record and that row keeps verifying. An incoming row id that names another record's row is
    still never written over. Before, a known kind replaced a held row only when the row id, AO3 id
    and URL were all the same and the date strictly later.
  - Suppression indexes: works (by id, AO3 id and URL), collections and queues now keep the permanent
    marker on an equal date, as iOS `indexNewest` does with `replaces`. The other kinds keep the first
    on a tie, as iOS does for them.
- **X-12** A new collection or saved search keeps the archive's name even when a local one already
  uses it; the "(Restored)" suffix is gone. Rows are keyed by id, and Room has no unique index on
  either name.
- **X-16** Sync-up compares an original with the folder's copy by its bytes (iOS `writeSyncOriginal`
  reads the folder's data every time). A reported size that differs still rules a match out without a
  read. Before, equal sizes and matching records skipped the original silently; now a different
  original with the same conversion date cannot be ordered, so the folder's copy stays and the work
  is reported as not included, as on iOS. Sync-down needed no change: its size check only rejects
  (different sizes cannot be the same bytes) and the restore itself already compares bytes
  (`BackupRepository.importOriginalFiles`).
- **X-5 present-empty Replace for annotations: already iOS on a device.** Replace's apply step
  (`BackupRepository.removeRecordsAbsentFromReplaceSnapshot`) marks every annotation the snapshot
  omits pending deletion, with no tombstone, which is iOS's "hidden"; collections and queues go to
  Recently Deleted the same way. The fixture gap was the harness reading the merge result alone. The
  harness now models that apply step for the Replace route and reads `hidden` as pending deletion.
  `SyncRepositoryTest.replaceMarksOmittedAnnotationsPendingDeletionWithoutLosingTheirRows` already
  covers it end to end.

## Fixtures (DATA-9 harness)

`SyncFixtureHarnessTest` runs all 19 v8-compat cases. After this package:

| Case | Before | Now |
|---|---|---|
| a2 trusted non-permanent tombstone within the window | known gap X-6 | parity; `expected.android` stale |
| b3 Replace, annotations key present and `[]` | known gap X-5 | parity; `expected.android` stale |
| c1 same, receiver's copy is preserved | known gap X-2f | parity (both columns) |
| b3 empty-string and whitespace-only locator | known gap X-10 | unchanged: X-10 is an iOS change (DEC-21) |

Every other case stays parity. `docs/sync-fixtures/` is outside this package's paths, so the two stale
`expected.android` columns are listed in `STALE_ANDROID_COLUMNS` for whoever next edits the fixtures:
a2 case 1 should read `works: [{key: W-A, lifecycle: deleted, deadline: 2027-01-01T00:00:00Z}]`, and
b3 "present and []" should read `annotations: [{id: x1, live: false, hidden: true, tombstone: false}]`.
No fixture exists for X-2, X-2b, X-2d, X-3, X-5b, X-7, X-12 or X-16, and adding one needs an edit in
`docs/sync-fixtures/`; those rules are covered by the unit tests below.

## Tests added or changed

- `backup/MergeRulesAlignmentTest.kt` (new, 15 tests), each naming the iOS code or test it mirrors:
  X-2 blank text and zero counts in Reconcile and Replace, fills when local wins, `seriesPosition` and
  `knownChapterCount`; X-2b with `lastUpdateCheck`; X-2d local-first ids, a new row's id from its URL,
  a tombstone matching by the URL's id; X-2f digest kept, empty, or stamped from installed bytes; X-3;
  X-5b; X-6 for collections and queues (iOS
  `CompleteSnapshotSyncTests.recentlyDeletedCollectionsAndQueuesArriveAndPermanentDeletesStayGone`) and
  the window edges (120 s, closed window, live copy); X-7 (iOS
  `NewestTombstoneWinsTests.aLaterDeletionReplacesTheEarlierTombstone`, `SyncTombstones.replaces`, the
  index tie); X-12 saved searches.
- `backup/SyncRepositoryTest.kt`: new `syncUpComparesAnEqualLengthOriginalByItsBytes` (X-16). The test
  that asserted an unchanged sync never opens a large original now expects one read per sync-up,
  renamed `anUnchangedSyncOpensTheLargeOriginalOnlyToCompareItsBytesOnSyncUp`.
- `backup/BackupTrustPhase2Test.kt`: `aLaterSameRowCannotChangeTheSignedWorkIdentity` asserted the old
  Android rule; it is now `aLaterDeletionOfTheSameRecordTakesTheSignedIdentityAndStillVerifies`,
  mirroring iOS `NewestTombstoneWinsTests.theAdoptedRowStillVerifiesAndTakesTheSignedIdentity`.
- `backup/BackupCompatibilityTest.kt`: the collection name collision test expects the archive's name.
- `backup/SyncFixtureHarnessTest.kt`: gaps moved as above; Replace annotation apply modelled.
- `backup/A567StagedReplace.kt` (test-only prototype that must end in the same rows as today's
  Replace): stamps the digest of the bytes it installs, as Replace now does.

## Decisions (and how to reverse each)

1. **X-7 adopted rows take the signed identity.** This reverses an earlier Android rule (a later
   same-row deletion could not change the AO3 id or URL; `BackupTrustPhase2Test` pinned it). iOS
   carries them with the signature because they are inside the signed payload, and the match is now by
   the signed `recordID`, not the unsigned row id the earlier rule guarded against. Reverse: in
   `TombstoneAdoption.place`, for known kinds, return unless `held.ao3WorkID == incoming.ao3WorkID` and
   the URLs match.
2. **X-6 uses the merge clock** (`BackupMergeService.merge(now:)`, wall time in production), not a fresh
   `Instant.now()` as iOS's `Date()`. Same result on a device; testable. Reverse: pass `Instant.now()`.
3. **X-6 dates** are read with `BackupValidator.parseClampedOptionalInstant` (iOS
   `clampedArchiveDate`: unreadable is absent, later than now + 24 h is clamped). An unreadable
   `deletedAt` means no exception. Reverse: parse with `parseOptionalInstant`.
4. **X-16 reads the folder's original on every sync-up**, as iOS does. On a cloud provider this can mean
   downloading a large original each run. Reverse: restore `if (recordsMatch && previousSize ==
   sourceSize) return` in `SyncRepository.writeSyncOriginal`.
5. **X-5 present-empty annotations: no production change** (see above). Reverse: revert the harness's
   Replace step and put the gap back in `KNOWN_GAPS`.
6. **A new row's AO3 id from its URL is set in `toSavedWork`** (only the merge calls it), so the
   restore and the A-567 prototype agree. Reverse: drop `?: iosAo3WorkIdFromUrl(sourceURL)` there.
7. **`iosAo3WorkIdFromUrl` is stricter than `WorkTags.ao3WorkIdFromUrl`** (`/works/12abc` is no id).
   It is used only for the merge rules ported here; `WorkIdentityIndex` keeps the old reader, so
   matching is unchanged. Reverse: use `WorkTags.ao3WorkIdFromUrl` with the Int range check.
8. **`lastUpdateCheck` newest-wins** is not in the audit's list but is part of the same iOS `apply`
   block; included. Reverse: the two branch lines in `mergeWork` and the line in `withIosScalarRules`.
9. **Fixture columns not edited** (outside this package's paths); listed as stale instead.

## What still differs (not in this package)

- X-5 for collections and queues at the merge level: Replace's merge removes omitted ones and the
  apply step puts them in Recently Deleted, the iOS outcome; nothing to change.
- X-10 (iOS change, DEC-21), X-2c (DATA-2), X-4 (DATA-4), X-8 and X-9 (DATA-3, DATA-5), X-21 (clock
  injection; `BackupMappers.restoredDeletionState` still reads wall time).
- A Recently Deleted copy that another device later deleted for good is not finished here; iOS does
  not either (it waits for permanence to be signed, T-541b).

## Possible iOS bugs (not fixed, iOS not edited)

- **`knownChapterCount` is not guarded like the other counts.** `apply` takes `archived.knownChapterCount`
  whenever the archive wins, a present `0` included, so a newer record from a device that never
  checked clears a known count. `mergedPositive` would fit the rest of `apply`. Android mirrors iOS.
- **`seriesPosition` can never go down.** On a winning record it is `max(local, archived)`, so a
  corrected (lower) part number never syncs. Android mirrors iOS.
- **`ao3SeriesID` is local-first in every mode**, Replace included, so a work moved to another series
  keeps the old id on every device that had one. Android mirrors iOS.
- **Adopting a later deletion replaces the held row's AO3 id and URL.** A trusted peer's marker for the
  same `recordID` but another AO3 id removes this device's suppression by its own AO3 id and URL. It is
  signed by a trusted key, so it is not a forgery path, but a work deleted here and re-saved under a
  new UUID elsewhere is then matched only by record id. Worth a look; Android now does the same.
- **`writeSyncOriginal` reads the folder's whole original on every sync**, even when the conversion
  records are byte-identical; a size or record check first would save the read where nothing changed.

## What could not be checked here

- No local Android SDK: compile, unit tests and lint ran only on GitHub Actions.
- Nothing ran on iOS.
- Device-only checks: none required by the audit beyond the fixtures. Useful on phones: move a work, a
  collection and a queue to Recently Deleted on an iPhone and sync a fresh Android device: all three
  arrive in Recently Deleted; delete one for good first and it does not arrive. Edit an imported
  original on one device keeping its byte length, sync: the other device reports it as not included
  rather than silently keeping the old copy.

## CI

- Run 50569662280 on `50025841`: cancelled by the next push.
- Run 50570027406 on `4062768d`: compile error (a leftover `names +=` in `mergeSavedSearches`).
- Run 50570856991 on `b884e3ff`: compiled; 5121 tests, 3 real failures fixed in `a8c1d117`
  (`MergeRulesAlignmentTest` used a negative counter the validator rejects;
  `BackupMergeParityTest.absentSoftDeletedCollectionStillRespectsTombstonesExceptInReplace` and
  `BackupTrustPhase2Test.replaceCancelsOnlyItsOwnOmissionNotAnArchivedOrPreviouslyStoredDeletion`
  pinned the old X-6 and X-7 rules), plus known flakes not from this package (`CoverArtBackupTest`,
  `LibraryHistoryScreenTest`, `SettingsA66ParityTest`).
- **Final run 50572953277 on `a8c1d117`: success** (both jobs: `./gradlew build` with lint and unit
  tests, and the Kokoro v1.0 variant). No rerun was needed. This note was committed after it (docs
  only, no Android CI run).
