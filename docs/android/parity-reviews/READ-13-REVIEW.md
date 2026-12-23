# READ-13 adversarial review: reader failure state (A-054)

Branch `claude/android-parity-read-13`, head `1729c513` (code head `58c408d6`), base `73d5cd02`.
Reviewed: `git diff 73d5cd02 HEAD` (9 files). Method: `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`; the
builder's note `docs/android/parity-reviews/READ-13.md` was treated as a claim and checked
against the tree. iOS truth: `kudos-ao3-reader/Features/ReaderReadium/ReadiumReaderView.swift`
(`failedToOpenView` l.800-873, `failedPrimaryActionButton`, `startRebuildFromError` l.896-915),
`ReaderBoardPresentation.swift` (`ReaderOpenFailureCopy` l.223-228),
`Services/WorkReconversion.swift` (`candidate(for:)` l.33-45). No Android SDK here: code reading only.

## Verdict: LAND

No P1 or P2. The rebuild cannot corrupt or lose the EPUB, the archived original, highlights or the
saved position: the EPUB write is temp-file plus atomic move, the original is only read, the work
record is re-read after the write, and annotations are not touched. `openGeneration` cannot cause a
reopen loop. Six P3s below; P3-1 is a cheap copy fix worth doing before or right after landing, the
rest are follow-ups or test gaps.

## Findings

### P3-1: a work that was never downloaded is told "This file couldn't be opened"

- `android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderBoardPresentation.kt:66`
  (`ReaderOpenFailureCopy.message`), reached from `reader/ReaderScreen.kt:211`.
- Mechanism: `ReaderRepository.open` returns `ReaderError.NotDownloaded` for `hasEpub == false`.
  `message()` special-cases only `WorkNotFound`, so `NotDownloaded` gets the iOS line, and the old
  view's `error.message` ("This work has not been downloaded yet.") is gone. There is no Download
  action, and Rebuild appears only for imports with an original.
- Scenario: the end card's Up next (`ReaderScreen.kt:1003`, `ReaderEndOfWorkFacts.findUpNext`)
  checks only deleted, finished and privacy, not `hasEpub`. So a queue-only work (T-89) with no EPUB
  is offered. Start opens the reader, and the user reads "This book won't open. This file couldn't
  be opened. Your place in the story is safe." about a book that was simply never downloaded. They
  get no hint to go and download it. The builder's own reason for decision 4 (don't say what isn't
  true) applies here as well.
- Fix: give `NotDownloaded` its own line in `message()` (e.g. its `ReaderError` message), and pin
  it in `ReaderBoardCopyTests.openFailureCopyMatchesStatesErrorBoard`, which currently asserts the
  opposite.

### P3-2: Rebuild re-enables a frame before the reload starts; a second tap reopens the book again

- `reader/ReaderViewModel.kt:659-660`.
- Mechanism: on success, `isRebuilding` goes false first. Only then is `reloadAfterRebuild()`
  queued behind `enqueueSessionLifecycle`, and it flushes progress (DB) before `load()` sets
  Loading. For at least one recomposition the failure view shows an enabled "Rebuild from Original".
- Scenario: the user double-taps as the spinner ends. A second rebuild runs. It is safe on disk
  (atomic write, same bytes), but its success calls `reloadAfterRebuild()` again. If the first
  reopen succeeded, the open book is closed and opened again: the page flickers, and with a Loading
  frame `ReaderReading` disposes and remounts, so the reading log ends one sitting and starts another.
- Fix: keep `isRebuilding` true on success until `load()` has set Loading (set it false in the
  failure branches only, or after `reloadAfterRebuild` runs).

### P3-3: "Remove offline copy" stays live during a rebuild of a missing EPUB

- `reader/ReaderOpenFailureView.kt:146-147`, `reader/ReaderScreen.kt:215-216`.
- Mechanism: the footnote button isn't disabled while `recovery.isRebuilding`.
  `markEpubMissing()` is a separate full-row upsert (`WorkRepository.setHasEpub`), and the rebuild
  is a read-then-upsert (`WorkImporter.rebuildFromOriginal`), with no transaction between them.
- Scenario: FileMissing, original present. The user taps Rebuild, then Remove offline copy. If
  `setHasEpub(false)` lands after the rebuild's upsert, the record says no EPUB while the rebuilt
  file sits on disk. The NonCancellable comment is there to prevent exactly that kind of
  disagreement. It heals itself: the next open shows NotDownloaded, with Rebuild offered again. It
  is also possible that the `markEpubMissing` launch is cancelled by the immediate close, which is
  older behaviour.
- Fix: hide or disable Remove offline copy while `isRebuilding`.

### P3-4 (older code, newly reachable): a rebuild-and-reopen of a finished work leaves the open book held in Recently Deleted

- `reader/ReaderScreen.kt:367-370` with `reader/ReaderViewModel.kt:555-562, 602-607`;
  `works/WorkRepository.kt:459-463`.
- Mechanism: `reloadAfterRebuild` → `load()` → Loading. In production the Loading state almost
  certainly gets a frame, because `open` makes several Room round trips. `ReaderReading` then
  disposes and queues `close()`, while the new `load()` coroutine is already running.
  `repository.open` runs `releaseHeldCopy`, which does nothing (nothing is held yet). After that
  `close()` runs `holdFinishedCopy`, and `qualifiesForHold` is true for any finished,
  non-protected work. Then `ReaderReading` mounts again on the reopened book.
- Scenario: a finished work fails to open. Rebuild succeeds and the book reopens. The user is now
  reading a work that Recently Deleted lists as a held copy (60-day window). Tapping Remove Copy
  there frees the EPUB of the book that is open in the reader. The fan-menu rebuild has had the
  same race since before READ-13. READ-13 adds a second, more likely way to reach it, because it
  offers Rebuild exactly when a book is broken.
- Fix (follow-up): `reloadAfterRebuild` should not run the dispose/close path. Alternatively,
  `load()` should release a held copy after the queued close has run (e.g. put the open behind
  `enqueueSessionLifecycle`).

### P3-5 (older code, made longer): time spent on the failure view and during the rebuild is logged as reading

- `reader/ReaderScreen.kt:367` (`startReadingSession` runs whatever the open result) and
  `ReadingLogService.endSession` (`MINIMUM_PERSISTABLE_SECONDS = 15`).
- Scenario: a Readium-level failure leaves state `Reading`, so a sitting is open while the failure
  view shows. A PDF rebuild that takes 30 seconds or more, followed by the remount in P3-4, saves a
  sitting of that length for a book that was never on screen. It also counts a reading day in the
  end card's log. Before READ-13 only staring at the error did this; the rebuild now adds real
  seconds. Follow-up for the reading-log owner: start the session only once a publication opens.

### P3-6: tests that pass with the feature broken

- `test/.../reader/ReaderOpenFailureViewTest.kt:177-189` does not test `openGeneration`. The
  Loading state between loads gets a frame in Robolectric, so `ReaderReading` remounts and
  `produceState` runs again anyway. Dropping `state.openGeneration` from the keys at
  `ReaderScreen.kt:374` would very likely still give `opens == 2`. The no-frame case that the
  field exists for has no test. Suggest a view-model test that `load()` twice gives distinct
  `openGeneration`, and a screen test that drives a state change with no Loading frame.
- `ReaderOpenFailureViewTest.kt:157-158`: "no Rebuild without an original" is asserted after
  `waitForIdle()`. But `refreshOpenFailureRecovery` finishes on `Dispatchers.IO`
  (`originalExists`), which the idling resource doesn't track. If the refresh hasn't landed, the
  default `canRebuild = false` passes the assertion whatever the logic says. Wait for the refresh
  (e.g. on a flag) or assert on the view model's state.
- No test covers the NonCancellable claim (close the reader mid-rebuild: the EPUB and the record
  both end up updated, and there is no reload on a cleared view model). No test seeds a reading
  position and highlights and checks that they survive rebuild plus reopen.

## Checked and holds

- **EPUB and original safety.** `WorkFileStore.writeWorkEpub` writes a temp file and moves it
  atomically (with a non-atomic replace as fallback), inside `withPersistenceGate`. A failed write
  leaves the old EPUB as it was. `readOriginal` only reads, and the rebuild never deletes the
  original. An EPUB original is written back byte for byte.
- **Position and highlights.** `rebuildFromOriginal` re-reads the work after the write. It changes
  only `hasEpub`, `remoteEpubPending`, `lastModifiedAt`, fill-only metadata and the counts cleared
  when the bytes change. Position fields come from the fresh row. Annotations are not touched.
  `reloadAfterRebuild` flushes deferred and scrub progress before `load()`, and the reopen restores
  from the stored row.
- **NonCancellable.** If the view model is cleared mid-rebuild, the block runs to the end. The
  return to the cancelled `viewModelScope` throws, so there is no state write and no
  `reloadAfterRebuild` on a dead view model. The production DB is an app singleton and is never
  closed. A write to a closed DB (only possible in tests) is caught by `catch (Exception)`. The
  test teardown waits up to 5 seconds for the view-model jobs before closing the DB.
- **Double tap while running.** `isRebuilding` is set on the main thread before the launch, it is
  checked first, and the button's `clickable(enabled = !isRebuilding)` blocks taps. Concurrent
  rebuilds from two view models (close, then reopen at once) write identical bytes atomically and
  the same record values.
- **openGeneration.** Only `load()` sets it (`init` and `reloadAfterRebuild` are its only callers
  in `main`). Every other state change goes through `updateReading { copy() }`, which keeps it. So
  recomposition, preference changes, annotations and position updates never reopen the book, and
  a reopen that fails again only reruns `refreshOpenFailureRecovery`, which never calls `load()`.
  There is no loop. On a config change, `produceState` restarts with the composition, as it did
  before. The only other constructor call is `ReaderViewModelPreferencesTest.kt:48`, which takes
  the default 0. `StateFlow` equality now includes the field, which is harmless because a Loading
  state sits between any two loads.
- **Removed Retry.** No transient failure leaves the user stuck. Close (both paths are wired to
  `closeReader`, which cancels the pending launch) and opening the work again builds a new view
  model and a new open. iOS has no Retry either.
- **Close and system back.** The Readium path's `onBack` is `closeReader`. System back pops the
  nav entry, and `onCleared` cancels the pending launch, as before. The bug report `Dialog`
  dismisses on back. `showingBugReport` is `rememberSaveable`. The insets agree with
  `ReaderChromeTopBar`: the outer `windowInsetsPadding` consumes the system bars, so
  `statusBarsPadding` adds nothing twice.
- **Hide Mature, no gate on the rebuild (decision 6).** The failure view shows no title, author or
  engine text, so a concealed work's details don't leak there. The "Opening “title”…" skeleton was
  already there and is not part of this package. Android's reader has no privacy cover for the
  iOS `privacy.allows` guard to protect. Rebuild reads and writes only local files and never
  touches the network (the test client fails any network use).
- **Bug report data.** `BugReportScreen` is called with no screenshot. Its body is only the app
  version, the git SHA, and the OS and device model. It sends nothing about the work, and nothing
  goes out unless the user chooses to open GitHub.
- **Copy and layout parity.** The four strings and "Rebuilding…" match iOS. The book mark, heading
  semantics, the error line in the error colour, the accent capsule with its spinner, the footnote
  link and the 420dp column all match `failedToOpenView`. `canRebuild` is
  `originalExists && !isDeleted`, as iOS `candidate(for:)` has it (iOS has no `isDeleted`; its
  `modelContext` guard plays that role).
- **WorkNotFound copy (decision 4)** is correct: nothing remains to rebuild (`work == null` →
  `canRebuild` false).

## Caveats

- Nothing ran here (no SDK). The order in P3-4 between the queued `close()` and the new `load()`
  is reasoned from the code, not observed. It is PLAUSIBLE, and likely given the number of Room
  round trips on each side. A Robolectric test with a finished work, rebuild and then a check of
  `freedAt` would prove it either way.
- `observeAnnotations()` starts a new collector on every successful `load()` and never cancels the
  old one (`ReaderViewModel.kt:168, 184`). This was already the case for the fan-menu rebuild. Each
  reopen after a rebuild adds one duplicate collector; they are harmless but redundant.
- `catch (failure: Exception)` doesn't catch `OutOfMemoryError` from converting a very large PDF
  original in memory. The fan-menu `RebuildOriginalDialog` has the same gap, and iOS's memory
  behaviour wasn't compared. The failure view now invites this rebuild, so a phone check on a
  large PDF (already in the note's "Not verified") matters.
- Rebuilding an EPUB original that Readium can't open writes the same bytes and fails again in the
  same way. That matches iOS, so it's no finding, but the user can loop on it.
- CI result (run 51419950744 green) is from the builder's note and was not re-checked here.
