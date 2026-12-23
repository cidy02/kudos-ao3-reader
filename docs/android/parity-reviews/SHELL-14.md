# SHELL-14: Demo library reading history (debug)

Board row A-056. Branch `claude/android-parity-shell-14`, cut from `claude/android-parity-wave2` at 73d5cd02.

## What changed and why

iOS `DemoLibrary.seedReadingHistory` (kudos-ao3-reader/App/DemoLibrary.swift) seeds 37 reading sittings across the
three months before this one and the current month, so Reading Insights and the history timeline have data in the
demo. Android's demo seeded works, queues and collections but no sittings, so Reading Statistics and the weekly
stats were empty there.

`android/app/src/main/java/io/github/cidy02/kudos/app/DemoLibrary.kt`:

- `HISTORY_SPECS`: iOS `historySpecs`, same order and values (title, month offset, day, hour, minute, minutes,
  ending progress, spine index, chapter title, finished). Checked against the Swift table mechanically: 37 rows, all
  equal. All 14 titles it names are Android demo samples.
- `sessionDate(spec, now, zone)`: iOS `sessionDate(for:now:calendar:)`, with `zone` standing for
  `Calendar.current`'s time zone. Past months: that day (clamped to the month's length) at the spec's local time.
  This month: iOS's four slot days for the current day of month, and a slot that falls on today ends
  `(4 − day) × 1.5 + 0.5` hours before now.
- `seedReadingHistory`: iOS's guard (any sitting in the store means no seeding), then one `ReadingSessionEntity` per
  spec with iOS's fields: work id, AO3 id, source URL, title, start/end, duration, spine, chapter title, ending
  progress, word count, posted chapter count, finished, `lastModifiedAt = endedAt`. Everything else keeps its
  default, as iOS's initialiser does.
- `seed(...)` calls it last inside the seeding transaction, on a fresh and on an installed demo alike, as iOS calls
  it from both branches of `seedIfRequested`. `seed` gained a `zone` parameter (default the system zone) for tests.

### READ-12 fields

iOS seeds no metadata snapshot and no D7 chapter timing: `ReadingSession.init` leaves `chapterSecondsJSON` and the
others nil, `metadataSnapshotRecorded` false, `rulesVersion` 0, `deviceID` empty, `modeRaw` "read". Android seeds the
same, so Android's own READ-12 recording (`ReadingLogService`, `ReadingChapterTiming`, `ReadingSessionSnapshot`) is
not imitated. One side effect, the same on iOS: seeded sittings have no chapter timing, so they never feed the skim
judgement's pace history (`getChapterPaceSessions` needs both timing columns).

### Backup shape

With `rulesVersion` 0, no device id and no snapshot, Android's `toBackupReadingSession` writes exactly the keys iOS's
`KudosBackupReadingSession.init(session:)` writes for such a row: no `modeRaw`, `rulesVersion`, `deviceID`, snapshot
or timing keys. The test encodes every seeded sitting with `BackupJson`, checks the keys, decodes and restores it, and
gets the same row back. To make that exact, the seed clock is truncated to whole milliseconds (a backup writes
milliseconds). iOS keeps sub-second dates. The difference is under a millisecond and only on the four
current-month sittings.

## How the demo is entered and cleared on Android, and why this can't run twice or leak

- Entered only from debug code: `MainActivity.onCreate` and `onNewIntent` behind `BuildConfig.DEBUG` and the
  `kudosDemoLibrary` extra, and `MainScaffold`'s screenshot routes behind `BuildConfig.DEBUG && DemoNetwork.isActive`.
  All of them call `DemoLibrary.seed`, which holds `seedMutex` and seeds inside one Room transaction, so two launches
  can't interleave.
- Runs once: after the first seeding the store has sittings, so every later `seed` returns before writing. A store
  that already has any real sitting never gets demo history.
- Only demo works: a sitting attaches to a work only when both its title and its author are a demo sample's
  (see decisions). A user's own work never gets a sitting, and no work row is changed.
- Not cleared: Android has no counterpart of iOS `clearSentinelIDs` (the demo sentinel AO3 ids are only served by
  `DemoNetwork` while the demo is active), and neither platform removes seeded sittings when the demo is turned off.
  Seeded sittings stay with the demo works they belong to, as on iOS. They are in a backup or Sync Folder export
  made from that install, also as on iOS.

## Tests added

- `app/DemoReadingHistoryTest.kt`: port of iOS `DemoReadingHistoryTests.seedsReadingHistoryAcrossMultipleMonthsWhenDemoIsOn`
  (sittings exist, span more than one month, each maps to a seeded work, lasts at least the 15-second minimum, has a
  title).
- `app/DemoLibraryTest.kt`:
  - `demoReadingHistorySeedsEveryIosSittingOnceWithIosValues`: 37 sittings, iOS's values (spot dates for a fixed
    clock in UTC, today's slot, posted chapter count, AO3 id), none of the recorded-sitting fields, no sitting ends
    after now, and a second seeding adds nothing.
  - `demoSittingDatesFollowIosRulesOnEdgeDaysAndNeverEndInTheFuture`: days 1 to 5, month ends, February and a DST
    day in three zones; past months land on the clamped day at the spec's local time; day 1 gives iOS's 5, 3.5, 2 and
    0.5-hour offsets.
  - `demoReadingHistoryNeverAddsToRealReadingOrToAUsersOwnWork`: a real sitting blocks the seed; with none, the
    installed demo gets the history and a user's own "Ashfall" by another author gets none.
  - `demoReadingHistorySurvivesABackupRoundTripInTheIosShape`: as described above.
  - `demoAffinityScopesHaveThreeRowsAndNoUnreadWithoutAddingWorksOrSessions` used to assert that the demo seeds no
    sittings. It now asserts the seeded count and that reseeding adds none. Its affinity-row checks still pass with
    sittings, since sittings only make works count as read.

## Decisions

1. **Title and author, not title alone.** iOS looks works up by title only. Android also requires the sample's
   author, so a user's own work that shares a demo title gets no fabricated sittings. On a demo-only store the result
   is the same. To reverse it, drop `&& it.author == sample.author` in `seedReadingHistory`.
2. **Milliseconds.** The seed clock is truncated to whole milliseconds so a backup round trip is exact. To reverse it,
   drop the `truncatedTo` call.
3. **`zone` parameter.** Tests pass a zone, and the app uses the system zone, as `Calendar.current` does on iOS.

## Not verified / device-only

- No local Android SDK: compile and tests ran only on CI (run below).
- Not looked at on a phone: Reading Statistics, the weekly stats line and the history timeline as drawn from the
  seeded data. Launch a debug build with `--ez kudosDemoLibrary true` and open Library › Reading Statistics.
  Expect sittings in four months and some finished works.
- DST: on a transition day, a past-month sitting at a local time in the gap would be moved forward by java.time and
  maybe differently by Foundation. The specs' times (16:30 to 22:30) aren't near the usual 01:00 to 03:00 gaps.
- iOS's sub-second clock was not checked against Android's millisecond truncation in a real iOS backup.

## CI

Run 51412697629 on 15fafe5b (the code commit; later commits change only this note, so they start no run):
- Build and unit tests (`./gradlew build`, compile, unit tests, lint): passed on the first attempt, BUILD SUCCESSFUL,
  with no test failures, flaky ones included. The log doesn't print per-test lines or test counts.
- Kokoro v1.0 variant: the first attempt failed before compiling, because the Gradle plugin portal didn't resolve
  `org.jetbrains.kotlin.plugin.compose` (infrastructure, LESSONS.md). The rerun passed.
