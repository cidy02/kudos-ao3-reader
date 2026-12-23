# READ-12 adversarial review: reading sitting snapshot and D7 chapter timing (row A-052)

- Branch: `claude/android-parity-read-12`
- Head: `a8b6b62b` (last code commit `0a4d7b59`)
- Base: `2cbb1c51`. Diff reviewed: `git diff 2cbb1c51 HEAD` (11 files, +1367 / -42)
- Method: `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`. I reviewed the tree, not the builder's note
  (`docs/android/parity-reviews/READ-12.md`). iOS source of truth read from the working tree:
  `Services/ReadingLogService.swift` (`OpenSession.note`, `noteActivity`, `setMode`, `pauseSession`,
  `endSession`, `persist`, `applyChapterTiming`, `chapterPace`, `finalChapterFraction`),
  `Services/ChapterTiming.swift`, `Models/ReadingSession.swift` (`snapshot(from:)`,
  `hasMetadataSnapshot`, the D7 computed properties), `Models/Models.swift` (`wordUnit`,
  `wordUnit(forLanguage:)`, `chapterWordCounts`), `UIComponents/WorkStatLabel.swift`
  (`WorkStat.date(from:)`), `Features/ReaderReadium/ReadiumReaderView.swift`
  (`readingLogChapter(for:)`, `onLocatorChange`, slider scrub) and `ReadiumBook.swift`
  (scrub ingestion), `Services/KudosBackup.swift` (session keys and restore validation).

## Verdict: LAND

No P1 or P2. The service port is a close, line-by-line match of iOS `OpenSession.note`,
`applyChapterTiming`, `chapterPace` and `ChapterTiming`; existing behaviour (positions, 15 s minimum,
active time, pause/resume/end, one mode per sitting, playback-rate clamp, end card log) is unchanged;
what Android now writes is in the shape iOS reads and passes both platforms' restore validators. The
three findings below are P3 and can follow up after merge.

## Findings

### P3-1. A place whose href is not matched exactly lands on spine 0 and is logged as that chapter

`android/app/src/main/java/io/github/cidy02/kudos/reader/readium/ReadiumProgressAdapter.kt:26-32`
(`toReaderProgress` compares `link.url().toString() == locator.href.toString()` and clamps a miss to
0), feeding `android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderViewModel.kt:222` and
`:244-247` (`readingLogChapter(progress.spineIndex)` = `sections.getOrNull(spineIndex)`).

Mechanism: iOS `readingLogChapter(for:)` matches the locator by `ReaderSectionBuilder.hrefKey`
(fragment- and path-insensitive) and gives **no chapter** on a miss, so `note` credits the gap to the
current chapter and records no move. Android turns any exact-string miss into spine 0 and reports
spine 0's section as the reader's chapter. The builder knows this (decision 5) and calls it rare.

Failure scenario: a locator whose href string differs from the reading-order link's string (a
fragment, a different relative prefix or encoding; the same file already has an `isEquivalent` +
`removeFragment` variant, `spineIndex(...)` at `:18-19`, because such hrefs exist for other
callers). Reader is in chapter 6 (spine 6) of a 12-chapter EPUB whose TOC has no AO3 Preface (a
non-AO3 or re-split EPUB, so spine 0 is story chapter 1). One unmatched place logs a move 6 -> 0;
the gap is credited to 6, then later seconds to spine 0; story chapter 1 is added to
`reachedStoryChaptersJSON`; the next good place logs 0 -> 6, so spine 6 never counts as read whole
(no `enteredFromPrevious`). If the reader then opens chapter 12 from spine 0, `isPeek(12, 1, 12, p)`
is true for any start progress under 0.5: a false "Peeked at the Ending" that iOS would not record,
and that survives a restore to iOS. For an AO3 EPUB (spine 0 = Preface, no story chapter) the effect
is limited to misplaced seconds and a broken read-whole run.

Status: PLAUSIBLE. Whether Readium's navigator or the speech path ever emits such an href at runtime
was not checked (no device). Fix is small and removes the divergence: map the reading-log chapter by
`hrefKey` against `sections` (the screen already has `readerSectionSpineIndex`, `ReaderScreen.kt:1595`),
or keep -1 in a separate field and pass no chapter when negative. Leave `ReaderProgress.spineIndex`
itself alone (positions depend on it).

### P3-2. The lifetime pace history is decoded on the main thread at every judging save

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReadingLogService.kt:414` and `:427-436`.

Mechanism: `chapterPace` loads every other read-mode row that has both D7 maps (all columns, list
converters run on Room's executor), then `flatMap`s `decodeSeconds` / `decodeWords` / `decodeList`
(three `Json.parseToJsonElement` calls per row) after Room resumes the coroutine. The service is
called from `ReaderViewModel.enqueueSessionLifecycle` in `viewModelScope`, i.e. Dispatchers.Main, so
the parsing runs on the main thread. It runs on every pause (ON_STOP) and close whose sitting read a
new chapter of 300+ words whole, and the history is never trimmed (lifetime median, as iOS).

Failure scenario: a long-time reader with a few thousand logged sittings closes the reader after
reading two chapters on a low-end phone; several thousand small JSON parses land on the main thread
during the exit transition, a visible hitch that grows with history. iOS does the same on its main
actor, so this is parity, not a regression of a rule; it is new main-thread work on Android.
Suggested fix: compute the samples inside `withContext(Dispatchers.Default)` (or have the DAO return
only the three JSON columns). No data effect.

### P3-3. Test gaps: one assertion is vacuous, three decisions are untested

`android/app/src/test/java/io/github/cidy02/kudos/reader/ReadingLogChapterTimingTest.kt:171-186`
(`skimIsJudgedOnceFromPriorPaceAndStaysWhenPaceChanges`): after changing the pace history, the
second half re-reads the row without any further save of the sitting, so it passes even if every
save re-judged all chapters. (The real guard is
`aPausedAndResumedSittingKeepsTheJudgementItAlreadyMade`, which does cover the frozen judgement.)

Not covered by any test, each of which would pass broken today:
- `chapterPace(excluding = result.id)` excluding the sitting's own row after a pause checkpoint (in
  the paused test the own row contributes no samples because its chapters were all skimmed, so an
  inclusive query would still pass). Add a case where the paused row's chapters are *not* skimmed and
  their pace would change the judgement at close.
- Decision 3: a sitting that turns to Read Aloud after a read checkpoint keeps `chapterWordsJSON` and
  the skim lists while `modeRaw` becomes `listen`; nothing pins that shape (or its reversal).
- The view-model path for an unmatched href (P3-1) and for a repeated identical locator (the new
  `else` branch only enqueues `locateChapter`, which must stay a no-op once a chapter is known).

## Checked and holds

- **Existing behaviour unchanged.** `ReaderViewModel.onProgress` still calls `repository.noteLocation`
  first and marks activity only on a locator change; the new `else` branch only enqueues
  `locateChapter`, which credits zero seconds and is ignored once a chapter is known or while paused,
  so `activeSeconds` is unchanged. `startSession`, `setMode` (one mode per sitting, rate clamp),
  `resumeSession`, `endOfWorkLog` untouched; pause/end only add `postedChapterCount`. 15 s minimum
  still returns before any read. Positions are never written by this package.
- **Persist builds on the stored row safely.** Every field Android wrote before is rewritten from the
  same values; `didFinish` is now `session.didFinish || existing.didFinish` (in-memory value was
  already sticky, matches iOS). Entity has no sync-dirty/flag column that the old full replace used
  to reset, so keeping the stored row loses nothing. List converters swallow bad JSON, so the new
  `getSession` read cannot crash a checkpoint.
- **D7 port matches iOS.** `ChapterTracker.note` = `OpenSession.note` (pending seconds to the first
  report, spine+1 marking, peek only when not finished at start, from the chapter left);
  `withChapterTiming` = `applyChapterTiming` (seconds every save, reached union, peek only raised,
  chapter end overwritten, read + words-unit guard, judged-before frozen, fresh chapters judged only
  when one has 300+ words, story-chapter skims from the in-memory map); `chapterPace` predicate =
  iOS (`id !=`, `modeRaw = 'read'`, both JSON non-null); `medianWordsPerSecond`, `skimmedChapters`,
  `paceSamples`, `isPeek`, `endedAtChapterEnd` identical, constants identical.
  `finalChapterFraction` matches, and `WorkReadingPosition.chapterProgress` unwraps Android's locator
  envelope. The work passed to pause/end is the fresh row from `finishReading`, after the deferred
  position flush.
- **Peek/skim/read-whole rules.** Reread never peeks; Read Aloud and character-counted works write
  seconds/reached/peek/ending but never words or skims (iOS same); word counts come from
  `chapterWordCountsJSON` at story index - 1 (1-based story chapter, 0-based spine keys, as iOS);
  `countsWords` = iOS `wordUnit` (recorded unit, else the same language codes and indicators).
- **Spine-to-chapter mapping.** `ReaderSectionBuilder.build` returns exactly one section per spine
  item in spine order, so `sections[spineIndex]` is aligned; front and back matter carry no story
  chapter, so they get seconds but never words, reached chapters or a peek. Works with no chapter
  count: peek needs 3+ posted chapters, words need counts, so both stay off. Sections are set in the
  publication's first effect, before the navigator can report a place. Slider scrubbing stays inside
  the current resource on both platforms (`chapterSeekTarget`, iOS `goToProgressionInCurrentResource`),
  so the scrub-release difference (iOS notes activity on release, Android at the next turn) never
  moves time between chapters.
- **Snapshot.** Same fields as iOS `snapshot(from:)`; taken on insert or on a row with no snapshot
  (`hasMetadataSnapshot` identical); verified display names else the byline split with Swift's
  empty-piece rule; published year from the same four AO3 formats, strict, UTC year.
- **JSON and cross-platform shape.** Maps `{"<spine>": n}`, empty map -> null, lists always `[]` when
  judged, booleans null until a chapter signal; whole words as integers; seconds as plain decimals
  (no exponent, never NaN: gaps are clamped finite). Both Android `ChapterTiming.isValid*` and iOS
  `ChapterTiming.isValid*` / `decode*` accept every value the recorder can produce (tests also check
  Android's side). Export (`withRecordedFields`) carries all seven D7 strings verbatim and snapshot
  keys only when recorded, with `ao3SeriesID`/`publishedYear` as explicit JSON null; iOS
  `KudosBackupReadingSession` uses the same key names and types; restore keeps only valid strings.
- **Concurrency.** Every read-modify-write runs inside the service mutex and behind the view model's
  serial lifecycle queue; the shared `ChapterTracker` is only touched under the mutex; a new tracker
  is made per `OpenSession` construction. A cancelled save writes nothing (single upsert at the end),
  never half a row.
- **Call sites.** `ReaderViewModel` constructor unchanged. `noteActivity(workId)` and
  `noteActivity(work)` gained a defaulted `chapter`; every caller (view model, screen's speech
  activity hook, tests) still binds. Android Insights figures read none of the new fields, so no
  Android figure changes.
- **Hygiene.** No machine paths, personal data or new dependencies in the diff; no AO3 contact; no
  schema change (Room 19, two read queries).

## Caveats

- No Android SDK here: nothing was built or run. CI on `0a4d7b59` is the builder's claim (run
  51145278064, green on the second attempt after a known flaky test); not re-checked.
- Swift's `JSONEncoder.sortedKeys` may order numeric-looking keys numerically ("9" before "10"),
  where Android sorts them as strings. The builder's comment says iOS sorts as strings; I could not
  run Swift to confirm. Only the byte text would differ; every reader on both sides parses the
  object, so there is no data effect.
- Documented divergence, accepted: with one mode per sitting, a sitting that turns to Read Aloud
  after a read checkpoint becomes a `listen` row that keeps its read-phase words and skims, and its
  `chapterSecondsJSON` includes listened time (iOS would split into a read row and a listen row).
  iOS `wordsRead` deducts stored skims regardless of mode, so totals come out the same; the pace
  query excludes the row.
- Pre-existing, not introduced here, but they now also carry D7 data: no handling of a log reset or
  a deleted/tombstoned row while its sitting is open (the next checkpoint recreates the row), and
  `close()` runs in `viewModelScope` without `NonCancellable`, so a view model cleared mid-close can
  drop the final save (this package adds two reads to that window). iOS Merge's fill-only D7 rule
  means a partial timing exported at a pause checkpoint can be the one another device keeps; iOS
  behaves the same with its own pause checkpoints.
- The builder's two "possible iOS bugs" (word counts not checked against the copy's chapter count;
  peek total from AO3's posted count) are real by reading and apply equally to both platforms.
