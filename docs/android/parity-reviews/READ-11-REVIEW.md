# READ-11 adversarial review (A-044) — branch claude/android-parity-read-11 @ 763ea636, base eab4b0a9

Verdict: LAND (no P1/P2; four P3s, none blocking)

## Verified against iOS (CONFIRMED by reading both)
- ReaderContentsLabels.segmentTitle / progress / chapterRow: line-for-line with iOS ReaderContentsSheet.swift
  (number only for .chapter with storyIndex; "N% · reading" clamped 0..100, nil -> 0%; "read" only on earlier .chapter;
  later .chapter -> max(1, round(words/200)) via durationLabel; empty state when no current index; a11y label joined ", ").
  Android additionally maps NaN progression to 0% (iOS would trap on Int(NaN)).
- Rounding: Kotlin roundToInt (half up) == Swift .rounded() (half away from zero) for the non-negative values used.
- ReaderTimeEstimate: 55 s/position, 200 wpm, minutes(forPositions), durationLabel, workRemainingLabel match iOS.
  Header remaining = total positions - live global position, same as iOS ReaderPageMetrics.workRemainingPositions and
  the same math as the Android bottom bar (ReaderScreen.kt:593), so header and bar agree.
- ReaderMenuCopy / ReaderSearchCopy strings and shouldContinuePaging match iOS ReaderBoardPresentation.swift.
- Search: visibleGroups, isCurrentChapterPending, empty-state condition, Show Whole Work, scope opens on Whole Work,
  picker only when currentSpineIndex != null, headers "title · count", count from all loaded hits with "+" while
  hasMore — all match ReaderSearchView.swift. continueThisChapterSearchIfNeeded port: LaunchedEffect keyed on
  scope/pending/isLoadingMore/hits.size, guarded by !isLoadingMore, and ReaderSearchModel.loadMoreIfNeeded also guards
  hasMore/isLoadingMore and sets isLoadingMore synchronously, so no overlapping iterator calls. While the model is
  inside its 40 auto pages it publishes isLoadingMore=true, so the effect stays quiet; after the cap the effect drives.
- Fan pill bookmark count = bookmarks + highlights, as iOS bookmarksPillTitle.
- Privacy: the Contents title is state.work.title, which the reader top bar (ReaderScreen.kt:794) already shows; no new
  exposure of a concealed work.
- Call sites of every changed API grepped (ReaderContentsSheet, readerFanPills, ReaderSearchContent, SearchEmptyState);
  only ReaderScreen and tests; all updated.
- READ-4 (tocEntries still feeds Read Aloud, ReaderScreen.kt:1092), READ-10 (row tap still navigatorController.go(link)),
  READ-9, WORK-4 paths unchanged apart from the Contents current-chapter fallback noted below.

## Findings
P3-1 ReaderFanMenu.kt:386-387 — pill text is maxLines=1 with step auto-size but default overflow (Clip, softWrap on).
  Scenario: font scale 1.15 or 1.3 (below the 1.3 "large" threshold), 12+ marks: "Bookmarks & Highlights · 12" needs about
  180/203 dp at the 12.4 sp floor vs about 174 dp of text room in the 235 dp pill, so the count wraps onto a hidden
  second line and the pill reads "Bookmarks & Highlights ·" with no ellipsis. Before READ-11 it wrapped and showed all.
  iOS truncates with an ellipsis. Measured with Liberation Sans metrics as a Roboto stand-in: plausible, needs a phone.
P3-2 ReaderScreen.kt:1240-1243 — before the first live locator after a WORK-4 linked-chapter open, the current row is the
  linked chapter (initialLocator) but its "N% · reading" is the saved chapter's lastScrollFraction, and earlier
  chapters say "read". iOS uses work.lastSpineIndex there, so it stays self-consistent. Short window; builder flagged it.
P3-3 ReaderScreen.kt:1156 — Find's currentSpineIndex is only the href match, while Contents (l.1240) falls back to
  liveProgress.spineIndex and work.lastSpineIndex and iOS passes `currentSpineIndex ?? work.lastSpineIndex` to Find
  as well. Scenario: a locator href that matches no section -> Android hides the scope picker; iOS shows it. Rare and
  pre-existing, but the two sheets now disagree on "current chapter".
P3-4 Tests — the ReaderScreen wiring (current-index fallback chain, progression fallback, contentsWorkRemaining,
  progressLabel gating, row -> readingOrder[spineIndex] navigation, readerSectionSpineIndex) has no test. An off-by-one
  in remaining positions or a wrong spine link would still pass CI. The pure helpers and composables are well tested and
  the new tests do fail if the feature is removed (checked: the paging test fails without the effect or without the
  isLoadingMore guard; the row test fails if the start percent is drawn or .other is listed).

Not a defect (documented decision, iOS behaviour): an EPUB whose TOC is fragments inside one spine file now shows one
Contents row instead of the outline.

## Builder's possible iOS bugs
1. "N matches in other chapters." understating while the picker says "N+": REFUTED for the normal path. The empty view
   needs !isCurrentChapterGroupPending with no current group, i.e. isSearchingCurrentChapter false and not covered, which
   means reachedEnd -> hasMore false, so the count is final and no "+" shows. Only edge: currentSpineIndex names no
   section (iOS `?? work.lastSpineIndex` out of range after a re-download) -> currentChapterHrefKey nil -> empty view
   while more pages remain. Unreachable on Android (Find's index always comes from a section).
2. iOS chapterStartLocator indexing positionsByReadingOrder by spineIndex: PLAUSIBLE harmless. Readium's
   positionsByReadingOrder is built per reading-order item, so it should stay index-aligned; could not read the Readium
   Swift source here to prove it.

## Could not check
- No Android SDK: did not build or run tests; relied on reading. Did not query GitHub for CI run 50641484589.
- Device-only items: pill clipping (P3-1), "the" in a long work in This Chapter, Contents on a real AO3 download,
  large-text stacking, TalkBack reading of rows.
- Whether ChapterLengthCache's own TOC parse classifies chapters identically to Readium's TOC for every EPUB (if not,
  per-chapter minutes shift by one chapter); shared with Home and Work detail bars, not changed here.
