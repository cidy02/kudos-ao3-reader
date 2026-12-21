# READ-11: Contents and Find in Work detail parity

Branch `claude/android-parity-read-11`, cut from `claude/android-parity-wave2` at eab4b0a9.

## What changed and why

Android's Contents sheet listed the EPUB's table of contents (title and start percent, nested
entries indented) and Find in Work had no scope picker. iOS builds the Contents list from the
reader's `ReaderSection`s and shows where the reader is in it; Find in Work narrows to the current
chapter. READ-11 ports both.

iOS files followed: `Features/ReaderReadium/ReaderContentsSheet.swift` (`ReaderContentsSegment`,
`ReaderContentsLabels`, `chapterList`, `chapterRowContent`), `Features/ReaderReadium/ReaderSearchView.swift`
(`scopePicker`, `visibleGroups`, `isCurrentChapterGroupPending`, `resultList`,
`continueThisChapterSearchIfNeeded`), `Features/ReaderReadium/ReaderBoardPresentation.swift`
(`ReaderMenuCopy`, `ReaderSearchCopy`), `Features/ReaderReadium/ReaderTimeEstimate.swift`,
`Features/ReaderReadium/ReadiumReaderView.swift` (`readerSheet`, `contentsProgressLabel`,
`contentsPillTitle`, `bookmarksPillTitle`, `currentSpineIndex`), `Features/ReaderReadium/ReaderFanMenu.swift`
(pill text: one line, scale 0.8).

All under `android/app/src/main/java/io/github/cidy02/kudos/reader/`:

- `ReaderContentsSheet.kt`: new `ReaderContentsSegment` and `ReaderContentsLabels` (`segmentTitle`,
  `progress`, `chapterRow`), ported line for line. The sheet now takes `sections: List<ReaderSection>`
  (was `entries: List<ReaderTocEntry>`) and drops `.other` sections, as iOS. Each row has a number
  column (story chapters only, 26 dp minimum, tabular digits), the title (semibold in the accent ink
  on the current chapter, two lines, five at an accessibility size), and the state on the trailing
  edge: "N% · reading" on the current chapter, "read" on earlier story chapters, a time estimate from
  the chapter's word count on later ones (at least 1 min, 200 words a minute). The current row is
  tinted with the accent at 8%. At an accessibility text size the state moves under the title, as
  iOS. TalkBack hears iOS's combined label ("7, The Salt Road, 22% · reading") and keeps the Go /
  Bookmark / Add Note actions. Under the segments sits "x% of the work · about N min left" (the
  estimate is left out under half a minute, as iOS). The segments read "Bookmarks · 3" /
  "Highlights · 2" when there are marks. The sheet title is the work's title, as iOS's navigation
  title. The start percent is no longer drawn: iOS uses `chapterStartPercent` only as the readiness
  signal for Bookmark and Add Note, and Android now does the same.
- `ReaderScreen.kt`: feeds the sheet the sections, the current spine index (the live locator matched
  to a section by href, as Find already did, falling back to the live progress and then the saved
  `lastSpineIndex`, iOS `currentSpineIndex ?? work.lastSpineIndex`), the chapter progression (live
  locator, else the saved `lastScrollFraction`, else 0), story-chapter word counts from
  `rememberChapterLengths` (the existing `works/ChapterLengthCache.kt`, which caches per EPUB), and
  the progress line (total positions minus the current position, as iOS
  `ReaderPageMetrics.workRemainingPositions`). Choosing a row goes to the spine item's own link (iOS
  `go(toSpineIndex:)`); bookmarking a chapter anchors to its first position as before. The href match
  is now one helper, `readerSectionSpineIndex`, used by both sheets. The fan menu gets the mark count.
- `ReaderFanMenu.kt`: the Contents and Bookmarks pills use `ReaderMenuCopy`; the Bookmarks pill reads
  "Bookmarks & Highlights · N" (bookmarks plus highlights, as iOS). Pill text is one line and sets
  down to 0.8 of its size before it would wrap (iOS `lineLimit(1)`, `minimumScaleFactor(0.8)`); at an
  accessibility text size it still wraps, as before.
- `ReaderSearchSheet.kt`: the This Chapter / Whole Work picker (opens on Whole Work, shown only when
  the reader has a live chapter), "Whole Work · 9" / "Whole Work · 9+" while more pages remain,
  chapter headers with their counts ("Chapter 1 · 3", "This Chapter (Ch. 7) · 4"), This Chapter
  keeping only the current chapter's group, and "No Matches in This Chapter" with "N matches in other
  chapters." and a Show Whole Work button. While This Chapter waits for its hits the sheet asks for
  the next page itself, since no row near the end of the loaded results is drawn to ask
  (`continueThisChapterSearchIfNeeded`; it never asks while a page is in flight, and the model still
  runs one iterator call at a time). The field's name and placeholder are iOS's "Find in this work".
- `ReaderSearchGrouping.kt`: `isCurrentChapterPending`, `visibleGroups` and `showsEmptyThisChapter`,
  the pure parts of iOS `ReaderSearchView`, so they can be unit-tested.
- `ReaderBoardPresentation.kt` (new): `ReaderMenuCopy` and `ReaderSearchCopy`.
- `ReaderTimeEstimate.kt`: iOS `secondsPerPosition`, `readingWordsPerMinute`, `minutes(forPositions:)`,
  `durationLabel` and `workRemainingLabel`.

Nothing stored changes: no setting, schema, backup or sync field is touched. READ-4 (speech
follow), READ-9 (end cards), READ-10 (page turning; Contents navigation still goes through
`navigatorController.go`, which READ-10 treats as a jump that never hides the chrome) and WORK-4
(linked chapter landing) are untouched.

## Tests added

- `reader/ReaderContentsSheetTests.kt` (new, plain JVM): mirrors iOS `ReaderContentsSheetTests`
  (`annotationCountsAppearOnlyWhenNonzero`, `progressIncludesExistingWorkEstimateWhenAvailable`,
  `progressKeepsThePercentWhenNoEstimateIsAvailable`, `chapterRowPresentationMatchesBoard28`), plus
  `chapterRowEdgesFollowIos` (no known place, clamped progression, minimum minute, hours, back matter).
- `reader/ReaderBoardCopyTests.kt` (new, plain JVM): mirrors iOS `ReaderBoardCopyTests`
  `menuRowTitlesShowPercentAndBookmarkCountOnlyWhenPresent` and `findScopeAndSectionHeadersMatchReaderFindBoard`
  (the More button's label is left out: Android has no More menu, see below).
- `reader/ReaderSearchGroupingTests.kt`: `thisChapterScopeKeepsOnlyTheCurrentChapterAndSaysWhenItHasNone`.
- `reader/ReaderSearchScopeTest.kt` (new, Robolectric): the picker's counts and headers, filtering,
  the empty state and Show Whole Work, no picker without a live chapter, and This Chapter paging
  toward its hits once and not while loading.
- `reader/ReaderContentsSheetTest.kt` (Robolectric): the existing swipe and TalkBack tests moved to
  sections; the start-percent test became `theSheetHasATitleADoneAndEachChaptersPlace` (title, progress
  line, numbers, read / reading / time states, `.other` not listed, no start percent drawn); new
  `segmentTitlesCountTheMarks`.
- `reader/ReaderFanMenuTest.kt`: `theBookmarksPillCountsTheWorksMarks`.
- Existing tests updated for the new API and copy: `app/Brief3gxParityTest.kt` (field name "Find in
  this work", the Bookmarks segment now "Bookmarks · 1"), `app/Brief3hbContentTest.kt` (rows found by
  their spoken label).

## Decisions (and how to reverse each)

1. **Rows come from sections, not the TOC.** Nested TOC entries and their indentation are gone, and
   a spine item the TOC does not name is not listed (iOS behaviour). To reverse, pass `tocEntries`
   again; `ReaderTocEntry`, `ReadiumTocAdapter.entries` and `resolveLink` are kept (the TOC titles
   still feed Read Aloud's fallback text).
2. **The start percent is no longer drawn on each row** (iOS stopped drawing it; the row's trailing
   slot holds the state). It still gates Bookmark and Add Note. To reverse, draw
   `startPercent(section)` in `ChapterRow`.
3. **Contents' current chapter uses the live locator matched by href (or, before the first live
   locator, the reader's opening locator), then `liveProgress.spineIndex`, then
   `work.lastSpineIndex`.** iOS goes from the live locator straight to the saved index. The opening
   locator usually is the saved place; it differs only when WORK-4 opened a linked chapter, where it
   names the chapter on screen. The `liveProgress.spineIndex` step only matters if a locator's href
   matches no section. To match iOS exactly, pass `readerSectionSpineIndex(contentsLocator, sections)
   ?: state.work.lastSpineIndex` in `ReaderScreen`.
4. **Search keeps Android's existing row layout** (chapter title line above the snippet, no
   ellipsis More menu; Go / Bookmark / Copy stay as swipe and TalkBack actions) and its headers'
   letter case. Only the scope, counts and empty state were in this package. Adding iOS's More menu
   would be a `DropdownMenu` beside each row labelled "More: Go, Copy, Bookmark".
5. **The Show Whole Work button is a filled Material button in the scope tint**, standing in for
   iOS `.accentProminent`. Swap the colours in `SearchEmptyState` to restyle.
6. **Fan pill text scales to 0.8 rather than wrapping** (iOS). To reverse, drop `maxLines` and
   `autoSize` from `FanMenuPillItem`'s text.

## Possible iOS bugs (not fixed)

- "No Matches in This Chapter" says "N matches in other chapters." from the results loaded so far,
  with no "+" while more pages remain, though the picker beside it says "Whole Work · N+". The two
  numbers then disagree in spirit (the message understates). Android copies iOS.
- iOS `chapterStartLocator(for:)` takes `positionsByReadingOrder[section.spineIndex]`, an index that
  the comment in the same file warns can drift from the section list when a spine item has no
  positions. Android keeps its href match (`ReadiumTocAdapter.chapterStartLocator`). If Readium
  Swift always returns one (possibly empty) array per reading-order item this is harmless.

## Could not check / device-only

- No local Android SDK: everything was compiled and tested by CI only.
- Search "the" in a long work: This Chapter fills promptly, the count reads "Whole Work · N+" while
  paging and drops the "+" when done, and This Chapter on a chapter deep in the book keeps paging
  until its hits arrive (or shows the empty state with Show Whole Work).
- Contents on a real AO3 download: numbers start at 1 after Preface/Summary, the current row is
  tinted, later chapters show minutes once word counts are measured (first open of a work measures
  them in the background), and the header's estimate matches the bottom bar's.
- Large text: Contents rows stack the state under the title; the fan's "Bookmarks & Highlights · 12"
  pill fits at default size and wraps at accessibility sizes.
- TalkBack reads each Contents row as one label and still offers Go / Bookmark / Add Note.
- Before the first live locator arrives, the current row's "N% · reading" comes from the saved
  `lastScrollFraction` (as iOS). After a WORK-4 linked-chapter open that fraction belongs to the
  saved chapter, not the linked one, for that first moment; not checked on a phone.

## CI

GitHub Actions "Android" run 50641484589 on fe1e54c2 (the last commit touching `android/`; the
later commits change only this note, which the Android workflow does not build).

- Attempt 1: Kokoro v1.0 variant passed; Build and unit tests failed with 5286 tests, 1 failed,
  10 skipped. The one failure was `RemoteWorkActionsTest.remoteQueueMenuSurvivesCreatingTheLocalRecordAndUsesTheSharedPicker`
  ("Cannot perform this operation because the connection pool has been closed", from
  `WorkRepository.decorate`), which is on the LESSONS.md flaky list and outside the reader. Every
  READ-11 test and every reader test passed. Lint: 0 errors.
- Attempt 2 (failed job rerun): Build and unit tests passed (BUILD SUCCESSFUL).

Result: pass.
