# READ-13: Reader failure state (board row A-054)

Branch `claude/android-parity-read-13`, cut from `claude/android-parity-wave2` at 73d5cd02.

## What changed and why

iOS followed: `Features/ReaderReadium/ReadiumReaderView.swift` (`failedToOpenView`,
`failedPrimaryActionButton`, `startRebuildFromError`, the `showingBugReport` sheet),
`Features/ReaderReadium/ReaderBoardPresentation.swift` (`ReaderOpenFailureCopy`),
`Services/WorkReconversion.swift` (`candidate(for:)`).

- `reader/ReaderBoardPresentation.kt`: `ReaderOpenFailureCopy` with iOS's four strings, straight
  apostrophes as iOS has them, plus "Rebuilding…" for the running button.
- `reader/ReaderOpenFailureView.kt` (new): the failed-to-open view as iOS lays it out. A closed-book
  mark, "This book won't open" (a heading), "This file couldn't be opened. Your place in the story
  is safe.", the rebuild error in the error colour when a rebuild failed, an accent "Rebuild from
  Original" capsule with a spinner while it runs (only while an archived original exists), and
  "Details · Report a Bug" in footnote ink, which opens `BugReportScreen` over the reader with its
  Cancel, as iOS's sheet does. The reader's round Close button sits top-left. On a page that failed
  inside an open reader the view takes the page's tokens (iOS `readerPageColors.colorScheme`); the
  bug report keeps the app's tokens.
- `reader/ReaderViewModel.kt`: `openFailureRecovery` state, `refreshOpenFailureRecovery()` (iOS
  `WorkReconversion.candidate(for:) != nil`: the original is on disk and the work is not deleted)
  and `rebuildFromOriginalAfterOpenFailure()` (iOS `startRebuildFromError`): one rebuild at a time,
  the error cleared when it starts, a deleted work left alone, the `WorkImporter.rebuildFromOriginal`
  failure shown under the message, and on success the book opened again through
  `reloadAfterRebuild()`. The rebuild runs in the view model under `NonCancellable`, so closing the
  reader part-way does not cut it between the new EPUB and its record (LESSONS, WRITE-8 review).
- `reader/ReaderUiState.kt`: `ReaderOpenFailureRecovery`, and `Reading.openGeneration`.
- `reader/ReaderScreen.kt`: both failure paths (the repository's `ReaderUiState.Error` and
  Readium's `ReadiumOpenResult.Failure`) show the new view; the old `ReaderErrorView` with Back and
  Retry is gone. The publication open is now keyed on `openGeneration` as well as the EPUB path: a
  rebuild keeps the path, and if the Loading state between passed without a frame the old failure
  would have stayed. Only `init` and `reloadAfterRebuild` call `load()`, so nothing else reopens.

## Tests

- `ReaderBoardCopyTests.openFailureCopyMatchesStatesErrorBoard`: mirrors the `ReaderOpenFailureCopy`
  lines of iOS `ReaderBoardCopyTests.endCardCopyAndChapterEndStylesheetMatchBoards`, plus the
  Android-only `WorkNotFound` message.
- `ReaderOpenFailureViewTest` (Robolectric, v2 Compose rule, `IdlingRoomExecutor`): the iOS copy
  shows with no engine reason, no Retry and no Rebuild without an original, and Close leaves;
  "Details · Report a Bug" opens the bug report and Cancel returns; Rebuild from Original rewrites
  the EPUB from a stored `.txt` original and opens the book again; a rebuild that fails (an
  unsupported `.rar` original) shows its reason and stays; a missing EPUB with an original rebuilds
  and opens, and keeps Remove offline copy.
- `ReaderScreenLaunchTest.backingOutFromReaderErrorClearsLaunchRequestViaOnBack` now waits for the
  iOS heading and leaves by Close (there is no Back button any more).
- iOS `T604StatesAndReaderSettingsTests` has no reader failure-copy test (its States-Error tests
  are Writing's post-refusal copy), so nothing there to mirror for this package.

## Decisions (each reversible)

1. **Retry removed.** iOS offers only actions backed by a recovery path; a retry of the same
   corrupt file opens the same failure. Reverse: put a Retry back in `ReaderOpenFailureView` and
   key the open on a counter again.
2. **The engine's reason is not shown.** iOS shows none ("Details" opens the bug report, which
   carries no failure details on iOS either). Reverse: show `error.message` under the message.
3. **Remove offline copy kept for a missing EPUB** (Android-only), as a footnote button under the
   bug report link. iOS clears `hasEPUB` for a missing file at launch (`PersistenceSync`), so it
   never needs the action; Android has no such pass. Reverse: pass `onRemoveOfflineCopy = null`.
4. **"This work is no longer in your library." for `WorkNotFound`** in place of "Your place in the
   story is safe." iOS closes the reader when the work goes (`isPendingDeletion`) and never shows
   this view for it. Reverse: `ReaderOpenFailureCopy.message` returns `MESSAGE` always.
5. **Rebuild is direct, with no confirmation**, as iOS's failure view calls `reconvert` straight
   away (the card menu's "Rebuild this work?" dialog is not used here).
6. **No Hide Mature gate on the rebuild.** iOS checks `privacy.allows(privacyTarget)` first; the
   Android reader has no in-reader privacy boundary yet (its fan-menu rebuild does not check one
   either). Follow-up for whichever package brings the reader's `workPrivacyBoundary`.
7. **PDF original preview in-app (`PdfRenderer`) not done; follow-up.** iOS previews every original
   type with QuickLook; `PdfRenderer` would cover PDF only, and a safe viewer (page memory limits,
   zoom, Hide Mature cover, a file descriptor on a private file) is more than this S package. View
   Original keeps its external intent.

## Not verified

- No Android SDK locally: everything rests on CI's compile, lint and Robolectric run.
- Layout and colour on a phone: dark and sepia pages, large font scales (the capsule follows
  `subjectControlShape()`), TalkBack reading the heading.
- On a phone only: open a corrupted EPUB; rebuild a converted import from the failure view and see
  it open; a rebuild of a large PDF original (time and memory); the bug report over the reader and
  back.

## CI

- Android run **51419950744** on 58c408d6: success on attempt 2 (Build and unit tests, and the
  Kokoro v1.0 variant). Attempt 1's main job failed only on a Maven download of Robolectric's
  `nativeruntime-dist-compat` (infrastructure); the Kokoro job of that attempt passed every test.
- Run 51413503291 (146dfed0) failed two of the new tests: they waited on a counter without letting
  Robolectric run the main looper. Fixed in 58c408d6. Its other failure, `Brief3caScreenTest`, is
  on the flaky list.
- The repository's "CI / Lint & format" job (Swift side) was cancelled at its time limit on
  2b9fc8fd and 58c408d6; this branch changes no Swift. It passed on 87f8938b and 146dfed0.
