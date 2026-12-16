# DATA-3: Followed tags, tag aliases, saved series and Insights events

Branch `claude/android-parity-data-3`, cut from `claude/android-parity-wave2`. Matrix rows:
"Followed tags (T-464)" and "Insights chapter updates and AO3 actions (T-625)".

## What changed and why

Android had no tables for five iOS models. DATA-1 kept their deletion markers as opaque
pass-through and `followedTags`, `tagAliases`, `chapterUpdateEvents` and `ownAO3ActionEvents`
rode along only as unknown root keys. They are now real records:

- **Room schema 17 → 18** (`data/local/KudosDatabaseMigrations.kt` `MIGRATION_17_18`, registered in
  `app/KudosAppContainer.kt` and the migration tests): tables `followed_tags`, `tag_aliases`,
  `saved_series`, `chapter_update_events`, `own_ao3_action_events`, with indexes on the AO3 tag id,
  `(kindRaw, name)` and the AO3 series id. Entities in `data/local/entity/TagSeriesInsightsEntities.kt`,
  DAOs in `data/local/dao/TagSeriesInsightsDao.kt`, exported schema `18.json` (copied from CI).
- **Rules and identity** (`core/model/FollowedTags.kt`, `core/model/InsightsEvents.kt`): the 20-tag
  cap, 100 retained seen work ids, alias kinds and `kind|name` key, series part-id list, and the
  Insights observations with iOS's merge rules (earliest posted date, equal clock keeps a private
  bookmark) and derived ids (first 16 bytes of SHA-256 of `chapter|work|prev|count` or
  `action|work|kind|account`, as a UUID).
- **Stores** (`data/local/TagSeriesInsightsStores.kt`, data layer only, no UI): follow/unfollow
  with the cap and a signed `followedTag` tombstone (`followedTagDeleted`, source URL = tag URL);
  alias upsert (one row per kind and name, parents merged, duplicates folded, self-alias ignored)
  and delete (`tagAliasDeleted`); saved-series upsert (never keeps a partial list as whole);
  Insights `recordChapters` / `recordAction` (a repeat is not a new edit).
- **Backup and sync** (`backup/TagAndInsightsRecords.kt`, `BackupMergeService.kt`,
  `BackupManifest.kt`, `BackupMappers.kt`, `BackupRepository.kt`, `BackupValidator.kt`,
  `KudosBackup.kt`): typed manifest lists; ports of iOS `restoreFollowedTags`, `restoreTagAliases`
  and `InsightsEventStore.restore` (match by id then natural key, File Merge leaves id matches,
  newer-or-equal clock wins, 20-tag cap counted after tombstoned rows drop, Replace removes and
  marks deleted what the archive omits, Insights Replace lifts a clock past an older marker).
  `followedTags`/`tagAliases` are omitted when empty, the event lists are always written, Insights
  markers stay under `insightsEventTombstones`. Dates use iOS's archive rule (unreadable fails the
  import, clamp at now + 24 h). Apply re-checks against fresh rows like the other kinds.
- `core/model/SyncModels.kt`: `followedTag`, `tagAlias`, `chapterUpdateEvent` and
  `ownAO3ActionEvent` move into `KNOWN`; only `queueSource` and later kinds stay pass-through. Rows
  DATA-1 already stored start to apply.
- `backup/SyncManifestPassthrough.kt`: the four lists join the per-record carry of unknown fields,
  matched by id and then the same natural keys.
- `backup/DatabaseChangeTracker.kt`: the four synced tables mark folder sync dirty
  (`saved_series` does not; it never travels).

iOS files followed: `Models/FollowedTag.swift`, `Models/TagAlias.swift`, `Models/SavedSeries.swift`,
`Models/InsightsEventRecords.swift`, `Services/InsightsEventStore.swift`, `Services/KudosBackup.swift`,
`Services/PersistenceSync.swift` (`recordDeletion`, `replaces`).

## Tests added

- `backup/TagAndInsightsBackupTest.kt`: FollowedTagBackupTests (round trip, absent key untouched in
  every mode, optional keys omitted, unfollow blocks a stale archive, 20-cap reconcile, local seen
  ids first) plus the device-check scenario (peer unfollows its last tag, the marker alone removes
  it, and it stays gone); TagAliasBackupTests (round trip, empty keys omitted, legacy untouched,
  delete blocks resurrection across devices, Replace omission mints the marker); natural-key match;
  InsightsActivityEventTests and InsightsP3BackupTests (round trip, older Replace leaves events,
  equal-clock privacy, Replace with `[]` marks events deleted under `insightsEventTombstones`);
  event identity; unreadable event date fails; unknown fields carried on all four lists.
- `data/local/TagSeriesInsightsStoresTest.kt` (Room): TagAliasTests.upsertKeepsOneRowPerNameAndKindAndUpdatesTimestamp,
  SavedSeriesTests.upsertKeepsOneRowAndNeverClaimsAPartialListIsWhole, follow cap and unfollow
  tombstone, alias duplicate folding and delete tombstone, repeat Insights observations.
- `KudosDatabaseMigrationTest`: schema 17 migrates and validates; 17 → 18 keeps rows and adds the
  tables. `RoomDaoTest` expects version 18.
- Updated: `PassThroughTombstoneTest` and `SyncManifestPassthroughTest` use `queueSource` or an
  invented kind where they test pass-through; `CrossPlatformRestoreTest` treats an empty event list
  like an absent one (the iOS golden predates the lists).

## Decisions

1. **A peer's unfollow applies without the `followedTags` key.** iOS returns early when the key is
   absent, and omits the key when empty, so an iPhone that unfollows its last tag never removes it
   elsewhere. Android drops local tags a trusted marker suppresses even then, as iOS's own
   `restoreTagAliases` does for aliases. Possible iOS issue. Reverse: in `mergeFollowedTags`,
   return `current` when `incoming == null`.
2. **Insights markers are read from the whole held set, in Replace too** (iOS `TombstoneIndex`).
   Reverse: pass the Replace-empty index instead.
3. **Saved series are device-local**: no manifest key, no tombstone, no sync dirtiness.
4. **No streaming sections** for the four lists: `backup/streaming/` is not wired to production.
5. **No alias resolver or follow-check networking**: Insights and Subscriptions screens own those.

## Not checked here

- No local Android SDK: compile and tests ran only in CI.
- On phones: follow a tag on Android, unfollow it on iPhone, sync both ways; it must stay gone on
  both. Also: an alias learned on iPhone appears on Android; an Android Replace restore of an older
  file marks the missing events deleted and iPhone drops them after sync.
- Signing keys must be paired for any marker to apply (unchanged trust rule).

## CI

Final code run: Android workflow run 49887347699 on `555cfe99`, success (both jobs: build and
unit tests, Kokoro variant). The run before it, on `2ba012df`, compiled and ran 4792 tests with
one real failure (`CrossPlatformRestoreTest`, fixed in `555cfe99`) and the known-flaky
`CoverArtBackupTest`; its first attempt failed only on a Gradle plugin download and was rerun.
This document's own commit changes no code.
