# DATA-4: Session snapshot and timing, queue membership state, queue sources, X-4

Branch `claude/android-parity-data-4`, cut from `claude/android-parity-wave2` (82f70f9a).

## What changed and why

Android dropped or flattened several iOS fields when it restored and re-exported an archive, and
matched queue memberships by id only (disagreement X-4). They are now stored and applied as iOS does.

- **Room schema 18 → 19** (`data/local/KudosDatabaseMigrations.kt` `MIGRATION_18_19`, registered in
  `app/KudosAppContainer.kt` and the migration tests; `19.json` copied byte for byte from the CI log):
  - `reading_sessions`: the T-536 metadata snapshot (`fandoms`, `relationships`, `characters`,
    `freeformTags`, `rating`, `warnings`, `categories`, `authorAccounts`, `language`,
    `isCompleteAtVisit`, `metadataSnapshotRecorded`, `ao3SeriesID`, `seriesPosition`,
    `publishedYear`) and the D7 chapter timing (`chapterSecondsJSON`, `chapterWordsJSON`,
    `skimmedChaptersJSON`, `skimmedStoryChaptersJSON`, `reachedStoryChaptersJSON`,
    `endedAtChapterEnd`, `peekedAtEnding`). Defaults match iOS (`'[]'`, `''`, `0`, NULL).
  - `reading_queue_memberships`: `stateRaw` (default `'inLine'`), `stateWasRecorded`,
    `originKindRaw`, `originSearchID`, `originLabel`.
  - `reading_queues`: `smartRulesJSON`, `searchSourcesModifiedAt`, `sourcesModifiedAt`.
  - `saved_searches`: `lastOpenedAt`. (`collections.lastMembershipChangedAt` already existed.)
  - New table `queue_sources` (saved-search links and author/series/tag sources, with unknown
    kinds kept): FK to `reading_queues` and `saved_searches`, both `ON DELETE CASCADE`.
- **Manifest** (`backup/BackupManifest.kt`, `backup/QueueAndSessionRecords.kt`): the new keys on
  sessions, memberships, collections, saved searches and queues (`smartRulesJSON`, `searchSources`,
  `searchSourcesModifiedAt`, `sources`, `sourcesModifiedAt`). A source entry has its own serializer
  that keeps unknown keys (written back sorted) and fails the archive on a wrong-typed known key, as
  iOS `decodeIfPresent` does. `ao3SeriesID`/`publishedYear` keep iOS's `Int??` (absent keeps the
  local value, JSON null clears it). Unrecorded values write no keys.
- **Validation** (`BackupValidator.kt` → `QueueAndSessionRecords.validate`): new dates use iOS's
  archive rule (unreadable fails, clamp at now + 24 h); ids must be UUIDs.
- **Merge** (`BackupMergeService.kt`, `QueueAndSessionRecords.kt`):
  - Sessions: chapter timing is filled where the row lacks it in every mode and whatever the clocks
    (iOS `applyChapterTiming(fillOnly: true)`); reached chapters are a union; malformed or
    out-of-range timing never lands (`ChapterTiming`). A winning sitting applies the snapshot as
    `archived ?? local` and the timing in full.
  - Memberships: **X-4** — an archived membership matches the local one for the same
    `(queue, work)` first and keeps the local id; the winner (Merge: local, Replace: archive,
    Reconcile: last-writer-wins) gives order, note, state and origin. State moves only when the
    archive recorded one (or Replace); origin only when the archive has one (Replace takes absence).
    The local `queuedAt` stays, as on iOS.
  - Collections: `lastMembershipChangedAt` is the newer of the two in every mode; an absent key
    keeps the local one. Saved searches: `lastOpenedAt` moves forward, Replace takes the archive's.
  - Queues: `smartRulesJSON` is never cleared by a missing key and never stored on a custom queue
    or Saved for Later; an archive's `custom` never downgrades a smart queue; a smart queue keeps no
    works offline and refuses memberships and sources (stray ones are swept).
  - Queue sources: port of iOS `restore`'s source pass. Saved-search links follow
    `searchSourcesModifiedAt` (newer list replaces, older list only updates check clocks); sources
    union in Merge/Reconcile and never delete local ones; Replace takes the archive's list and
    stamps (even nil) and drops unlisted sources with a signed `queueSource` tombstone
    (`queueSourceDeleted`). Removals travel as `queueSource` tombstones whose record id is the
    first 16 bytes of SHA-256 of `queueSource|<scope>|<dedupKey>` (scope `savedForLater` for the
    system queue, so a Want to Read removal reaches the other device's Want to Read). A newer
    re-add survives. A visit newer than the last check zeroes the badge.
  - `queueSource` moved from pass-through to `SyncTombstoneRecordType.KNOWN` and is indexed.
- **Apply** (`BackupRepository.kt`): queue sources are captured with the other rows, deleted only
  if unchanged since capture, and upserted only when their queue and saved search still exist;
  `refreshForApply` retains a source changed since capture. `DatabaseChangeTracker` observes
  `queue_sources`. `SavedSearchDao` moved to `@Upsert` so a saved-search write no longer deletes
  and re-inserts the row (which would cascade its queue links away).
- `SyncFixtureHarnessTest`: fixtures `b1`/`b1r` leave `KNOWN_GAPS`; they now match iOS (one
  membership, local id, rank from the winner).

iOS files followed: `Services/KudosBackup.swift` (session, membership, collection, saved search,
queue and source records and `restore`), `Models/QueueSource.swift` (identity, dedup keys,
`tombstoneID`), `Models/Models.swift` (membership state/origin, smart-queue rules),
`Services/ChapterTiming.swift` (validity limits and list encoding), `Services/PersistenceSync.swift`
(`recordDeletion` for sources).

## Tests added

- `backup/QueueAndSessionBackupTest.kt`, each naming the iOS test it mirrors:
  ReadingLogBackupTests (`sessionsFavoritesAndWatermarksRoundTrip`,
  `defaultInsightsFieldsAreAbsentFromManifest`, `recordedDefaultsReplaceOlderValuesOnExistingRows`),
  chapter timing fill-only and validity; QueueSortNewSyncTests (state `new` and origin label round
  trip; absent keys keep local state); X-4 in all three modes; collection membership clock in every
  mode; saved search `lastOpenedAt`; SmartQueuePersistenceTests
  (`backupRoundTripKeepsKindAndRulesAndAnOlderArchiveDoesNotClearThem`,
  `olderIOSCustomDowngradeDoesNotConvertLocalSmartQueue`, `customHybridWithRulesNeverDowngradesOrCarriesRules`,
  `restoreRefusesSmartQueueMembershipsKeepOfflineAndSearchSources`,
  `exportOmitsSmartQueueMembershipsAndKeepOffline`); QueueSourceBackupTests
  (`allFourKindsAndUnknownKindsRoundTripWithoutBumpingVersion`,
  `absentSourcesKeyPreservesLocalAndUnrecordedOmitsKeysAndClearingTravels`,
  `mergeAndReconcileUnionSourcesAndNeverDeleteLocalOnes`,
  `aRemovalTravelsAsItsOwnTombstoneAndANewerReAddSurvives`, `anIncomingReAddNewerThanTheRemovalIsAdmitted`,
  `aWantToReadRemovalReachesAnotherDevicesWantToRead` (with the iOS tombstone id value),
  `replaceLibraryTakesTheSnapshotStampsEvenWhenTheyAreNilAndDropsUnlisted`,
  `aRestoredRowWithoutATargetKeyGetsItsDerivedKey`, `aVisitNewerThanTheCheckZeroesTheRestoredCount`,
  `openingSearchClearsBadgeAcrossRestoreAndOlderCountCannotReviveIt`); source serializer (unknown
  keys kept, wrong type fails).
- `data/local/KudosDatabaseMigrationTest.kt`: 18 → 19 from the committed `18.json` (new columns,
  iOS defaults, rows kept, `queue_sources` FKs), and the full chain opens at 19.
- Updated: `BackupReplacePresenceTest` (Replace now keeps the local membership id, X-4),
  `SyncManifestPassthroughTest` (the malformed-value test used `lastMembershipChangedAt` as an
  unknown key; it is typed now, so a later build's key stands in), `PassThroughTombstoneTest` and
  `SyncManifestPassthroughTest` (pass-through kind is now an invented later kind, not `queueSource`).

## Decisions (and how to reverse)

1. **X-4 fallback**: when no local row has the pair but one has the archive's id for another pair,
   the old full replace by id still applies (one row per id). Reverse: drop the "same id, another
   pair" branch in `mergeQueues`.
2. **Existing duplicate memberships are not folded**: a device that already holds two rows for one
   pair keeps both; the archive lands on the first. Reverse/extend: fold in `mergeQueues` before the loop.
3. **Membership win keeps the local `queuedAt`** (iOS). Before, the archive's row replaced the whole
   local row. Reverse: copy `restored.queuedAt` in the `membershipWins` branch.
4. **`SyncManifestPassthrough` still matches memberships by id** for carrying unknown fields, so a
   pair-matched peer row's unknown fields are not carried. Reverse: add a pair matcher there.
5. **`queueSource` is not in `refreshForApply`'s omission kinds**: its record id is derived, not a
   row id. Reverse: add it with a derived-id lookup.
6. **A new source whose archive id is already used by another local row gets a new UUID** (the
   table's primary key). Reverse: in `mergeQueueSources`, fail or skip instead.
7. **`SavedSearchDao` uses `@Upsert`** so saved-search writes do not cascade away queue links.
   Reverse: back to `@Insert(REPLACE)` (would lose links on every saved-search edit).
8. **Android records neither the session snapshot nor chapter timing itself yet**: it stores,
   merges and re-exports what iOS wrote. Recording belongs to the reader/insights packages.
9. **Smart-queue rules are carried, not evaluated**: Android has no smart-queue UI or rule engine;
   it keeps the kind and rules so they survive a round trip.

## Possible iOS bugs (not fixed)

None confirmed. One thing worth a look: iOS writes `ao3SeriesID`/`publishedYear` as explicit JSON
null whenever a snapshot was recorded, so an archive from a build that recorded a snapshot without
a year clears a year another device knew. That is consistent with `Int??` but may not be intended.

Also: `restore` sets a queue's `sourcesModifiedAt` only in Replace Library, so a device that gets a
queue's sources by Reconcile or Merge keeps a nil stamp and later exports its `sources` without
one (a peer then falls back to the queue's `dateUpdated`). Android does the same.

## Not checked here (device-only)

- Add the same work to the same queue offline on two phones, then sync: one membership remains,
  with the first phone's id.
- Remove an author source from Want to Read on one phone and sync: it disappears on the other
  phone's Want to Read and does not come back from an older archive.
- Open a saved search on one device after its queue badge was counted on another, sync: the badge clears.
- Upgrade an installed Android build from schema 18 with queues and sessions: nothing lost.

## CI

Final Android run on `f6a39f36`: run 49971831527, **success** on attempt 6 (both jobs green;
4896 unit tests, 10 skipped). Earlier attempts of the same commit failed only on tests on the
known-flaky list (LibraryHistoryScreenTest, ActionParityFormsTest, Brief3caScreenTest,
CommentsViewModelDraftTest, EmbeddedWorkCoverImageTest, PickedDocumentReaderTest) or on plugin-portal
download errors; every DATA-4 test passed in each attempt that ran the tests. This note was
committed after that run (docs only).
