# Adversarial review: SHELL-14 (A-056) demo reading history

- Branch: `claude/android-parity-shell-14`
- Head: `e73cc914` (code commit `15fafe5b`; the two later commits touch only `docs/android/parity-reviews/SHELL-14.md`)
- Base: `73d5cd02`, reviewed as `git diff 73d5cd02 HEAD`
- Method: `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`. The tree was read; the builder's note was treated as a claim and checked against code. iOS truth: `kudos-ao3-reader/App/DemoLibrary.swift` (`seedIfRequested`, `seedReadingHistory`, `sessionDate`, `historySpecs`), `kudos-ao3-reader/Services/KudosBackup.swift` (`KudosBackupReadingSession.init(session:)`), `KudosTests/DemoReadingHistoryTests.swift`.

## Verdict: LAND

No P1 or P2. Three P3s, none blocking. The seeding cannot reach a release build, runs at most once per store with no sittings, is atomic against a concurrent real sitting, matches iOS's table and date rules exactly, and backs up in the shape iOS writes.

## Findings

### P3-1: the changed existing test no longer covers the zero-sittings demo

`android/app/src/test/java/io/github/cidy02/kudos/app/DemoLibraryTest.kt:136-162` (`demoAffinityScopesHaveThreeRowsAndNoUnreadWithoutAddingWorksOrSessions`).

- Mechanism: `assertScopes()` builds `ReadingAffinities.summaries(...)` from the store's sittings. In `android/app/src/main/java/io/github/cidy02/kudos/library/ReadingAffinities.kt:107-117` a work with a summary is never `unread` (`unread = !work.hasStartedReading && summary == null`). Before SHELL-14 this test checked the "a no-unread row exists" and "three rows" rules with no sittings at all, from work flags alone. Now both `assertScopes()` calls run with 37 seeded sittings, and those sittings turn works read. That makes the no-unread assertion easier to pass. The builder's note says the checks "still pass with sittings, since sittings only make works count as read", and that is the reason the test is weaker.
- Failure scenario: an installed demo whose store already held one real sitting gets no demo history (this package's guard). If a later change to a demo sample's flags, such as clearing `isFinished` or progress, leaves the Authors, Fandoms or Tags scope without a no-unread row unless sittings exist, that demo shows the gap and this test still passes.
- Fix: keep one `assertScopes()` pass on a store where history seeding is blocked. For example, insert a real sitting on a demo work before the first `seed`, then delete it and run the history case as now.

### P3-2: demo works in Recently Deleted get no sittings, unlike iOS (not in the note's Decisions)

`android/app/src/main/java/io/github/cidy02/kudos/app/DemoLibrary.kt:765` (`database.workDao().getAll()`).

- Mechanism: `WorkDao.getAll()` is `WHERE isDeleted = 0` (`data/local/dao/WorkDao.kt:32`). iOS `seedReadingHistory` fetches every `SavedWork`, including works pending deletion, and attaches sittings to them by title. The same `getAll()` also feeds the `rows.isEmpty()` guard. So a store whose only works are in Recently Deleted returns early on Android, while iOS seeds.
- Failure scenario: an installed demo from before this package, with no sittings, where the tester moved "Ashfall" to Recently Deleted. The next demo launch seeds 34 sittings, not 37. After Restore, Ashfall shows no history or Insights time, where iOS would show three sittings. This is debug-only, and arguably the safer choice, but the note says it matches iOS's guard and lists only title-plus-author as a deliberate divergence.
- Fix: record it as Decision 4, or use `getAllIncludingDeleted()` if exact parity is wanted.

### P3-3: the edge-day test checks today's sittings only against "not in the future"

`android/app/src/test/java/io/github/cidy02/kudos/app/DemoLibraryTest.kt` (`demoSittingDatesFollowIosRulesOnEdgeDaysAndNeverEndInTheFuture`).

- Mechanism: for `monthOffset == 0` the loop asserts only that a sitting does not end after now. Exact slot days are spot-checked only at day 31 (other test) and day 1 (offsets). Days 2 to 5 are checked for the future bound only.
- Failure scenario: a slot table typo, such as `currentDay == 3 -> listOf(1, 2, 2, 3)`, puts the day-3 sitting on day 2 at 14:15. That is still in the past, so the edge-day loop passes. Code today matches iOS (verified by reading both), so this is a coverage gap, not a bug.
- Fix: assert the expected slot day for each `now` in the table: `[1,1,1,1]`, `[1,1,2,2]`, `[1,2,3,3]`, `[1,2,3,4]`, `[1,2,4,5]`.

## Checked and holds

- **Release builds and real libraries.** There are three production callers of `seed()`. `MainActivity.kt:105` sits inside `if (BuildConfig.DEBUG)` and needs `isDemoRequested`. `MainActivity.kt:165` is in `onNewIntent`, also inside `if (BuildConfig.DEBUG)`. `app/MainScaffold.kt:157` needs `BuildConfig.DEBUG && debugShotName != null && DemoNetwork.isActive`. `seedIfRequested` (`DemoLibrary.kt:241`) has no DEBUG gate but also no caller (it was dead code before this package). No other main-source code calls `seedReadingHistory`. Release has no debuggable variant, and the only other `applicationIdSuffix` is the opt-in `.bench` debug build (`app/build.gradle.kts:87-97`).
- **Runs once, no race.** `seedMutex` serialises the onCreate, onNewIntent and screenshot-route calls. The guard (`getAllSessions().isEmpty()`) and all 37 inserts run inside the same `database.withTransaction` as `seedContents`. A real sitting written by `ReadingLogService` either commits first, so the guard trips, or waits for the transaction to finish, so both exist. A second `seed` returns before writing: tested by an equality check on the rows after reseeding with a clock one day later.
- **Guard compared with iOS.** Android checks "any sitting means skip" and "no works means skip", as iOS does, and does not check iOS's schema-contains test (not needed on Room). Apart from P3-2, the one difference is the deliberate title-plus-author match. `demoReadingHistoryNeverAddsToRealReadingOrToAUsersOwnWork` tells the two rules apart: the user's own "Ashfall" has a newer `dateAdded`, so title-only matching would pick it first under `getAll()`'s `dateAdded DESC` order and fail the test. If all history is deleted, the next demo launch seeds 37 new sittings with new ids. iOS does the same on every launch with the demo flag on.
- **Spec table.** I parsed the Swift `historySpecs` and Kotlin `HISTORY_SPECS` mechanically: 37 rows each, every field equal and in the same order. All 14 titles resolve, as the 37-row assertion shows.
- **Dates.** `sessionDate` follows iOS line for line. Past months use `ZonedDateTime.plusMonths`, which clamps the day like Foundation's `date(byAdding: .month)`. The day is clamped to the month's length (spec days are all 28 or less). Past-month and earlier-this-month sittings are always before today. A today sitting is now minus whole seconds, with offsets of 18000, 12600, 7200 and 1800 s, so none ends after now. Spec hours are 14 to 22, outside the usual DST gaps (01:00 to 03:00). The today path is zone-independent. On day 1 just after midnight the today sittings fall in the previous month, as on iOS.
- **Room constraints and invariants.** `reading_sessions` has no foreign key (`data/local/entity/ReadingLogEntities.kt:21`). The id is a lowercase UUID, the same form `ReadingLogService` uses and `BackupPaths.canonicalUuid` writes. Rows keep the entity defaults: `modeRaw` "read", `deviceID` "", `rulesVersion` 0, no snapshot or timing. That is iOS `ReadingSession.init`'s legacy shape, so nothing is invented for the READ-12 fields (DATA_AND_PERSISTENCE_INVARIANTS "Old rows keep nil ... default read / empty device ID / rules version 0"). Every duration is at least 600 s, above `MINIMUM_PERSISTABLE_SECONDS` (15). `endedAt = startedAt + duration` and `lastModifiedAt = endedAt`, as on iOS.
- **Consumers.** Home stats (`home/HomeReadingStats.kt`), Library summaries and the Insights entry (`library/LibraryViewModel.kt:100-165`) and `ReadingAffinities` read sittings only as data. Shelf membership (Continue Reading, Finished) comes from work flags. `demoLibraryShelfCountsMatchIos` is unchanged and still holds. Skim pace history ignores these rows because they have no timing columns, as on iOS.
- **Backup shape.** `ReadingSessionEntity.toBackupReadingSession` (`backup/BackupMappers.kt:640-669`) and `withRecordedFields` (`backup/QueueAndSessionRecords.kt:240`) leave out `modeRaw`, `rulesVersion`, `deviceID`, snapshot and timing keys for these rows. iOS `KudosBackupReadingSession.init(session:)` (`Services/KudosBackup.swift:1805-1850`) does the same for `rulesVersion` 0, an empty device id and no snapshot. The round-trip test truncates the seed clock to whole milliseconds, which makes the round trip exact with `formatInstant`'s `.SSS`.
- **Call sites of the changed signature.** `zone` is a trailing parameter with a default. The production callers go through the container overload, which does not pass it, so they get the system zone. The positional test call in `settings/LocalDataFootprintTest.kt:173` still binds the same arguments.
- **Port of the iOS test.** `DemoReadingHistoryTest.kt` asserts the same four things as `DemoReadingHistoryTests.seedsReadingHistoryAcrossMultipleMonthsWhenDemoIsOn`.

## Caveats

- No Android SDK here: nothing was compiled or run. CI run 51412697629 is quoted from the builder's note and was not checked.
- Pre-existing, not from this package: `withDemoListLinks` (`DemoLibrary.kt:538-560`) matches by title only on the installed-demo path. A user's own blank-source "Ashfall" in a debug store gets the demo's sentinel AO3 id. The new history code does not repeat this.
- Pre-existing behaviour, shared with iOS: seeded sittings travel in backups and Sync Folder exports from a demo install. A debug demo device paired to a real Sync Folder would carry 37 invented sittings to the other devices.
- Seeded sittings date back up to three months, before most demo works' `dateAdded`, which is at most 45 days back. iOS does the same. No Android code was found that breaks on a sitting older than its work, but this was not checked screen by screen.
