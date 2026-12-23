# READ-12: Reading sitting data parity (Insights D7/P3), row A-052

Branch `claude/android-parity-read-12`, cut from `claude/android-parity-wave2` at 2cbb1c51.

## What changed and why

DATA-4 gave `reading_sessions` the iOS metadata snapshot and D7 chapter-timing columns (Room 19)
and made backup store, merge and re-export them, but Android never wrote them: every Android
sitting exported no snapshot and no timing. Android now records them during reading the way iOS
`ReadingLogService` does. **No schema change** (still Room 19); the DAO gains two queries only.

- `reader/ReadingLogService.kt`
  - `ChapterPosition(spineIndex, storyChapter)` and a per-visit `ChapterTracker`: port of iOS
    `OpenSession`'s D7 fields and `note(seconds:chapter:work:)`. Each activity gap (still capped at
    300 s) is credited to the chapter the reader was in *before* the call; the first report only
    establishes where the reader is, and seconds before it wait for it. A move to spine + 1 marks
    the chapter left as "left for next" and the one entered as "entered from previous" (read whole
    = both). A jump to the last story chapter from before the halfway mark is a peek, unless the
    work was finished when the visit opened.
  - `noteActivity(workId, chapter)` takes the chapter; `locateChapter(workId, chapter)` is new (see
    decision 1).
  - `persist` now reads the row first (`ReadingLogDao.getSession`). It still rewrites every field
    Android wrote before, from the same values, but on top of the stored row, so a later checkpoint
    keeps what an earlier one recorded. `didFinish` is never lowered (iOS
    `existing.didFinish || didFinish`). The snapshot is taken when the row is first written, or on a
    row that has none (iOS `if !existing.hasMetadataSnapshot`).
  - `withChapterTiming`: port of iOS `applyChapterTiming`. Only a sitting with a chapter signal
    writes anything. Seconds per spine item, the union of reached story chapters, `peekedAtEnding`
    (only raised), `endedAtChapterEnd` from the saved position's chapter fraction (≥ 0.95; null with
    no fraction). Then, only for a read sitting of a work counted in words: words of each chapter
    read whole from `chapterWordCountsJSON`, and the skim judgement for chapters not judged by an
    earlier checkpoint, from the median pace of other read sittings (20 chapters of history needed,
    300-word minimum, under half the needed time), stored by spine and by story chapter. A judged
    chapter is never re-judged.
- `reader/ReadingChapterTiming.kt` (new): the recording half of iOS `ChapterTiming` (median pace,
  skim, pace samples, chapter end, peek, map encode/decode with string-sorted keys). It uses the
  backup `ChapterTiming`'s limits and list codec, so anything recorded passes a restore.
- `reader/ReadingSessionSnapshot.kt` (new): iOS `snapshot(from:)` (verified author display names,
  else the byline split as Swift splits it; published year in UTC from AO3's date forms) and
  `hasMetadataSnapshot`; iOS `SavedWork.wordUnit` (recorded unit, else the language rule).
- `reader/ReaderViewModel.kt`: `setReadingLogSections(sections)`; `onProgress` maps each place's
  spine index to its section's story chapter and passes it with the activity (iOS
  `readingLogChapter(for:)` on `onLocatorChange`). The opening gate still runs first, as on iOS.
- `reader/ReaderScreen.kt`: hands the publication's sections to the view model.
- `data/local/dao/ReadingLogDao.kt`: `getSession(id)` and `getChapterPaceSessions(excludingId)`
  (iOS `chapterPace` predicate: other rows, `modeRaw = 'read'`, both JSON columns non-null).
- Comments in `ReadingLogEntities.kt` and `backup/QueueAndSessionRecords.kt` no longer say Android
  does not record these.

Kept as they were: reading positions (nothing here writes progress), the 15 s minimum, active-gap
rule, pause/resume/end, one mode per sitting, the playback-rate clamp, the end card's log read.
Activity is still marked only when the locator moves, so `activeSeconds` is unchanged.

Backup needed no change: DATA-4 already exports, validates and merges every key, keeping iOS keys.

## iOS files followed

`Models/ReadingSession.swift` (fields, `snapshot(from:)`, `hasMetadataSnapshot`),
`Services/ReadingLogService.swift` (`OpenSession.note`, `noteActivity(for:chapter:)`, `persist`,
`applyChapterTiming`, `chapterPace`, `finalChapterFraction`), `Services/ChapterTiming.swift`,
`Features/ReaderReadium/ReadiumReaderView.swift` (`readingLogChapter(for:)`, `onLocatorChange`),
`Models/Models.swift` (`wordUnit`, `wordUnit(forLanguage:)`, `chapterWordCounts`),
`UIComponents/WorkStatLabel.swift` (`WorkStat.date(from:)` formats),
`Utilities/WorkReadingPosition.swift` (`chapterProgress`). `Services/InsightsProvenance.swift` was
read for what the figures expect; Android's figures are not part of this package.

## Tests added

`android/app/src/test/java/io/github/cidy02/kudos/reader/`:

- `ReadingChapterTimingTest` (plain JVM): iOS InsightsP3DataTests
  `medianPaceNeedsTwentyChaptersOfHistory`, `skimmedNeedsThreeHundredWordsAndUnderHalfTheTimeThePaceNeeds`,
  `aSkimmedChapterDoesNotFeedThePace`, `endingAndPeekRules`, `chapterJSONRoundTripsAndRejectsDamage`;
  InsightsDataTests `snapshotUsesStoredBylineOrVerifiedDisplayNames`; plus string-sorted keys and
  plain numbers that pass the backup validators, every snapshot field, AO3 date forms, Swift's
  byline split, and the word-unit rule.
- `ReadingLogChapterTimingTest` (Robolectric, in-memory Room, the real service): iOS
  InsightsP3DataTests `aSittingRecordsSecondsInEachChapterAndOnlyInteriorOnesAreMeasuredWhole`,
  `aSittingWithNoChapterSignalStoresNothing`, `skimIsJudgedOnceFromPriorPaceAndStaysWhenPaceChanges`,
  `listenedSittingsAndCharacterWorksAreNeverJudged`, `jumpingToTheLastChapterFromTheStartIsAPeek`,
  `aSittingEndsOnAChapterWhenTheSavedPositionIsAtItsEnd`,
  `aPausedAndResumedSittingKeepsTheJudgementItAlreadyMade`; plus a reread never peeks, a locator
  without a chapter fraction records no ending, the snapshot is taken once and kept across
  checkpoints, a checkpoint keeps a recorded finish, `locateChapter` marks no activity, a recorded
  sitting exports values a restore keeps (InsightsP3BackupTests' intent), and the view model's own
  path from sections and progress to chapter seconds (same Main-thread pattern as
  `ReadingLogServiceTest`).

Not ported: `resettingTheLogMidSittingStartsAFreshChapterBaseline`, because Android has no
`resetOpenSessionsAfterLogReset` (see "Not done").

## Decisions, and how to reverse each

1. **The first settled place only locates the chapter.** Android marks activity only when the
   locator moves (the first place is quiet), so iOS's first `noteActivity(chapter:)` has no Android
   twin. `locateChapter` sets the chapter without touching active time, and is ignored once a
   chapter is known, so a move is always counted with the activity that made it (after a scrub the
   next real move credits the gap to the chapter left). Chapter seconds still add up to
   `activeSeconds`. Reverse: in `ReaderViewModel.onProgress` call `noteReadingActivity(chapter)` for
   the first place too (adds the start-to-first-place gap to `activeSeconds`, as iOS does).
2. **The peek rule's posted chapter count is taken when the visit opens and refreshed at each
   pause/end**, not read live on every locator change (the view model only passes a work id).
   Reverse: pass the current work into `noteActivity`.
3. **A sitting that turns to Read Aloud keeps earlier judgements.** Android keeps one row per sitting
   and the mode only moves to listen; iOS splits the row. Once listen, later saves judge nothing new,
   but chapters judged at an earlier read checkpoint stay on the row (iOS keeps them on the split-off
   read row). The pace query already skips listen rows. Reverse: in `withChapterTiming`, clear
   `chapterWordsJSON` and both skim lists when the mode is listen.
4. **Persist builds on the stored row** and rewrites Android's old fields from the same values as
   before (including `ao3WorkID`, `sourceURL`, `workTitle`, which iOS writes only on insert).
   Reverse: start from a fresh entity again (would wipe the snapshot and timing on every
   checkpoint, so the snapshot would need re-taking each time).
5. **A place whose href is not in the reading order maps to spine 0**, because
   `ReadiumProgressAdapter.toReaderProgress` already clamps an unmatched href to 0; iOS gives no
   chapter. Rare (Readium reports reading-order hrefs). Reverse: have the adapter keep -1 and skip
   the chapter when negative.
6. **Numbers are written as plain decimals** (`120`, `41.5`, `0.0001`), never with an exponent.
   Swift's encoder may print a tiny value as `1e-05`; both sides read either form.
7. **No new column and no Room 20**: everything needed came with DATA-4.

## Possible iOS bugs (not fixed, not confirmed)

1. `applyChapterTiming` takes words from `work.chapterWordCounts[story - 1]` without checking that
   the stored counts match the copy's story chapters (READ-9's next-chapter time does check the
   size). After a work gains a chapter on AO3 and the copy is re-downloaded before the counts are
   remeasured, a chapter can be credited with another chapter's words. Android does the same.
2. The peek rule compares the copy's story chapter with `postedChapterCount` (AO3's posted count).
   A copy behind AO3 never reaches that number, and a local import with an empty `chapters` string
   has 0, so peeks are never seen for either. Android does the same.

## Not done / not verified here

- No local build: the Android SDK is not installed; CI is the only compile and test gate.
- Android's Insights figures do not read these fields yet (skimmed words are not taken out of
  Android's words-read totals, no chapter-timing card). That belongs to the Library insights
  packages; this package only records.
- Android has no "reset reading log while a sitting is open" handling (iOS
  `resetOpenSessionsAfterLogReset`), so an open sitting after a reset can write its pre-reset
  timing, as it already could its duration.
- Swift's exact number text for unusual doubles was not compared byte for byte.

## Device-only checks

- Read three chapters in a row, then export a backup: the sitting has `chapterSecondsJSON`, the
  middle chapter in `chapterWordsJSON` (if the work has chapter word counts), a `skimmedChaptersJSON`
  of `[]`, and the snapshot keys.
- Restore that backup on iOS: the fields are intact and Insights shows the sitting.
- Open a work from an AO3 chapter link and read on: timing starts from the first move.
- A Read Aloud sitting records chapter seconds but no skim judgement.
- After 20+ chapters of history, flick through a chapter in seconds: it is stored as skimmed.

## CI

Final Android run on `0a4d7b59` (the last code commit): run 51145278064, **success** on attempt 2
(both jobs green). Attempt 1: "Build and unit tests" passed; the Kokoro variant failed only on
`CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp` ("Sync
was not marked dirty within 5 s"), a test on the LESSONS.md flaky list in an area this package does
not touch (5515 tests, 1 failed, 10 skipped); the rerun passed. The run on `9e4f70bc` before it did
not compile (a Swift-style parameter label), fixed in `0a4d7b59`. This note was committed after the
run (docs only, which starts no Android run).
