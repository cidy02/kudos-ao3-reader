# DATA-1: Keep iOS tombstone kinds through Android writes

Branch `claude/android-parity-data-1`, built on `claude/android-parity-merge`.

## What changed and why

Android skipped deletion markers (tombstones) of kinds it does not model: iOS's
`followedTag`, `tagAlias`, `queueSource`, `chapterUpdateEvent`, `ownAO3ActionEvent`, and any
kind a later app adds. Because Android builds every manifest it writes from its own Room
table, those markers disappeared from each backup export and folder-sync publish, and a third
device restoring from that manifest could bring back what iOS had deleted.

Android now keeps them, writes them back out unchanged, and still never applies them:

- **Import and merge** (`backup/BackupMergeService.kt`, new `PassThroughTombstones`): a marker of
  a kind Android does not apply goes through the same gate iOS uses for every kind
  (`TombstoneSigning.shouldAdopt`): it must be signed and verify, and the signer must be trusted,
  or it is dropped (a verified, untrusted one feeds the existing unknown-signer count, as iOS's
  `UnknownSignerTracker` does). Adoption follows iOS `KudosBackupService.restore` and
  `makeTombstone`: `createdAt` (signed) is kept exactly; `lastModifiedAt` (unsigned) is pinned to
  `createdAt` and clamped to the manifest's `exportedAt`; one marker per
  `recordTypeRaw|recordID`, where a later deletion is carried onto the row already held (its id
  kept, every signed field replaced so it keeps verifying) and a tie goes to a permanent reason
  (`SyncTombstones.replaces`). An incoming marker never overwrites another record's row that
  happens to share its id. Markers are read from `tombstones` and, for the insights kinds only,
  from `insightsEventTombstones`, as iOS reads them. A malformed marker of such a kind (id not a
  UUID, unreadable or far-future `createdAt`) is skipped on its own and never fails the import,
  as before. A blank kind still fails the import (owner decision 18 A). `TombstoneIndex` already
  ignored these kinds, so no local record is suppressed or removed.
- **Storage** (`backup/BackupRepository.kt`): the adopted rows are stored in the existing
  `sync_tombstones` table (`recordTypeRaw` is free text, so no schema change or migration). The
  WP-F guard that refused unrecognised kinds now accepts the kinds this build keeps.
- **Export and publish** (`backup/BackupMappers.kt`, `backup/BackupManifest.kt`): the manifest has
  a new optional `insightsEventTombstones` list. As iOS's `KudosBackupManifest.init` does,
  `chapterUpdateEvent` and `ownAO3ActionEvent` markers are written there (the key is omitted when
  empty) and every other kind goes in `tombstones`, so older Android importers never meet those
  kinds in the shared list.
- **Pass-through** (`backup/SyncManifestPassthrough.kt`): `insightsEventTombstones` joins the
  record lists whose unknown fields are carried and folded. In addition, `carryUnknownRecordKeys`
  now carries any marker of a kind Android does not apply that the replaced manifest (the
  folder's, or the last imported one for a file export) held and that the outgoing manifest has
  no marker for (same `recordTypeRaw|recordID`). It stays in the list it was in, unchanged.
  This is the A-541a rule ("what the folder held that this build does not know stays in what it
  writes"): Android never removes such a marker, so its absence from the outgoing list is not a
  deletion.
- `core/model/SyncModels.kt`: named constants for the five iOS kinds, `isInsightsEvent`, and
  `isPassThrough` (non-blank and not in `KNOWN`). `KNOWN` is unchanged; DATA-3 moves the kinds it
  models into it, and the rows already stored then start to apply.

iOS files followed: `Models/Models.swift` (`SyncTombstoneRecordType`, `isInsightsEvent`,
`SyncTombstone` init), `Services/TombstoneSigning.swift` (`shouldAdopt`, payload),
`Services/KudosBackup.swift` (`KudosBackupManifest.init` split, `insightsEventTombstones`,
`KudosBackupTombstone` coding, the adoption loop in `restore`, `makeTombstone`),
`Services/PersistenceSync.swift` (`SyncTombstones.isPermanent` / `replaces`).

## Tests added

`android/app/src/test/java/io/github/cidy02/kudos/backup/PassThroughTombstoneTest.kt` (JVM):

- every skipped kind (the five iOS kinds and an invented later kind) is adopted and re-emitted on
  export field for field, insights kinds under `insightsEventTombstones`; re-import is idempotent
  and every re-emitted marker still verifies (iOS `FollowedTagBackupTests`,
  `TagAliasBackupTests.deleteMintsTombstoneAndBlocksStaleResurrectionAcrossDevices`,
  `QueueSourceBackupTests.aRemovalTravelsAsItsOwnTombstoneAndANewerReAddSurvives`,
  `InsightsP3BackupTests`);
- a kept marker never suppresses local data (a work sharing the marker's record id is restored);
- unsigned, untrusted and forged markers are not kept; only the verified-untrusted one is counted;
- a malformed marker is skipped and the import goes on;
- `createdAt` stays as signed, `lastModifiedAt` is pinned and clamped to `exportedAt`;
- newest wins on the held row, which still verifies, and an older one changes nothing
  (iOS `NewestTombstoneWinsTests.aLaterDeletionReplacesTheEarlierTombstone`,
  `theAdoptedRowStillVerifiesAndTakesTheSignedIdentity`,
  `anOlderIncomingTombstoneLeavesTheLaterOneAlone`);
- an incoming marker cannot overwrite another record's row with the same id;
- only insights kinds are read from `insightsEventTombstones`;
- kept markers survive every import mode; the insights key is omitted when empty;
- `carryUnknownRecordKeys` carries the folder's unapplied markers (trusted or not) in their own
  list, does not carry applied kinds, does not duplicate a record this device holds, keeps the
  folder's unknown fields on a held marker, and is idempotent.

`SyncManifestPassthroughTest.unappliedTombstoneKindsSurviveImportPublishAndExportUnchanged`
(Robolectric, end to end): an iOS-style folder manifest with signed markers of every kind (and one
from an untrusted key) is synced; the trusted ones are stored and verify; the published
`manifest.json` and a backup export carry every marker, field for field, in the list it came in; a
second sync writes the same bytes; a third device that trusts the iPhone adopts all the deletions
from Android's manifest. Covers REGRESSION_TEST_MATRIX rows "Backup round-trip", "Folder sync",
"Deletion/recovery".

## Decisions

1. **Rows live in the existing tombstone table, not a new one.** No migration is needed, the
   schema lane is untouched, and DATA-3 only has to add kinds to `KNOWN`. Reverse: filter
   `isPassThrough` rows out in `applyMergeResult` and keep them elsewhere.
2. **Trust rule as iOS.** Android keeps (in Room) only markers that verify and come from a trusted
   key, as iOS does for every kind. Reverse: none needed; this is parity.
3. **Folder pass-through beyond iOS.** On publish and export, markers of unapplied kinds that the
   replaced manifest held are carried even when this device did not trust them. iOS drops an
   untrusted marker when it republishes; Android, which cannot apply these kinds, follows its own
   A-541a rule and leaves them for devices that can judge them. Carrying a marker can only cause a
   deletion on a device that trusts its signer, and a newer record still beats it there. Reverse:
   remove the `carryPassThroughTombstones` call in `carryUnknownRecordKeys` (and the two carry
   tests).
4. **Later kinds are kept too.** iOS drops a kind it does not know (`makeTombstone` returns nil);
   Android keeps any non-blank kind it does not apply, as the package asks. Reverse: restrict
   `isPassThrough` to the five named iOS kinds.
5. **Malformed unapplied markers are skipped, not fatal.** iOS fails the whole decode on a
   non-UUID id; Android kept its owner-decision-18 tolerance for kinds it does not apply. Reverse:
   let `toPassThroughSyncTombstone` throw.
6. **Re-emitted form.** Fields are re-encoded in Android's canonical form: UUIDs lower case, dates
   `yyyy-MM-dd'T'HH:mm:ss.SSS'Z'` (the same format iOS writes). A marker iOS wrote with upper-case
   UUIDs comes back lower case, as Android already does for every record; iOS decodes either. The
   signature covers the lower-case id and whole seconds, so it still verifies. A marker carried by
   pass-through (decision 3) is byte for byte what the folder held.
7. **Same-record collapse only for these kinds.** Known kinds keep Android's existing by-id rule
   (matrix X-7); changing it is out of scope.

## Not checked here

- No local Android SDK: compile, unit tests and lint ran only in CI.
- On a phone: iPhone unfollows a tag (and removes an alias and a queue source); Android syncs; a
  second iPhone restored from the folder must not get them back. Repeat with the Android device
  not paired to the first iPhone (exercises decision 3).
- `backup/streaming/` (A-567, not wired to production) now sees `insightsEventTombstones` as a
  known root key without its own section; it is bounded like other known root values. Add a
  section there when that path is wired.
- System-wide, not changed here: both apps drop a known-kind marker from an untrusted signer when
  they republish, so an unpaired device can still remove another device's deletions of works,
  queues and the like from the folder.

## CI

Final Android run: **49205826320** on `bc4eb636`, conclusion failure, with no failure from this
package. 4189 unit tests ran, 5 failed, 9 skipped; every DATA-1 test passed
(`PassThroughTombstoneTest`, the new `SyncManifestPassthroughTest` case, and the existing
tombstone suites).

- The base could not compile its unit tests (`ManifestStagingTest.kt:66-67` read `.size` on the
  now-optional `readingSessions` / `annotations`; same error in the merge branch's Android run
  49199914550). This branch fixes those two lines (`orEmpty()`), so the tests run at all.
- That exposed five failures the compile error had hidden. None touches tombstones or anything
  this package changed, so they belong to the base: `ManifestRound2Test.todaysAndroidReplaceCollapsesMissingNullAndEmptySoTheyAreNotWiredYet`
  (still expects Replace to drop a local collection when the key is absent, which T-563 changed),
  `ManifestRound5Test.streamedRootShapesKeepProductionSchemaAndIgnoreOnlyTheJsonElementPayload`
  (settings payload shape), `LibraryHistoryScreenTest` (two UI tests) and
  `ReadingLogServiceTest.readerViewModelRecordsLocatorActivityAndClampedListeningMode` (timeout).
- Lint: only the known base error, `support/ShakeDetector.kt:271` MissingPermission (DATA-15).
