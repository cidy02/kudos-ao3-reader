# READ-18: One native end card after an extra swipe (board row A-063)

Branch `claude/android-parity-read-18`, cut from `claude/android-parity-wave2` at 89216267.
Spec: iOS T-END1 (merge abf73908), T-END3 (28f13680), T-688 (933fce4d) and T-687 (e5391a24) on
`claude/kudos-iphone-redesign-74f213`; `docs/android/IOS_DELTA_2026-12-25.md`. The brief iOS cites
(`work/briefs/t-end1.md`) is not in the repository, so the merges' code and tests are the source.

## What changed and why

READ-9 drew two cards (end of chapter, end of work) in the bottom chrome whenever the chrome was up
on a last page. iOS replaced that with one native card that only an explicit action opens. Android
now follows the new design:

- **Arrival offers a tab, not a card.** On a story chapter's last page (with another story chapter
  after it) or the publication's last page, a tab reads "End of Chapter 1 ⌃" / "The End ⌃" /
  "You're caught up ⌃" at the foot of the page. It shows with the controls up or down, never while
  privacy covers the work. The page always ends 44 dp (three footnote lines at an accessibility text
  size) above the screen's foot, so the tab never covers a line and arrival never reflows the page
  (iOS `pageFooterHeight`, "hold the tab's margin even before arrival").
- **The card opens** on a tap of the tab, an upward flick on it, or one more forward swipe, edge tap
  or key at the boundary. It is one panel (glass, 32 dp corners) over the page, which is blurred
  (3 dp, 0.78 opacity) and takes no touch. The panel holds the card and, while the controls show,
  the merged position controls under a divider; hiding the controls folds only those away.
- **The card** (`ReaderEndCard`, iOS body): the work's title (not at a chapter end), the heading,
  one facts line (the chapter footer "Chapter 7 of 20 · 12 posted", the latest-chapter line, or the
  reading log's subtitle), the chapter's author note (three lines, More/Less), Kudos / Comment /
  Bookmark tiles, and one filled button: the next chapter (its time or "Next chapter"), Subscribe
  ("New chapters appear on Home.") for a work in progress not yet subscribed, or Up next in a queue.
  Up next is only at the publication's end.
- **Going on:** at a chapter end with the card up, a forward swipe on the page or the panel, an edge
  tap, a key, or the next-chapter button goes to the next spine item. At The End and caught up the
  card stays (nothing to turn to).
- **Closing:** a downward swipe on the page, a downward drag on the panel that begins with it
  scrolled to its top (T-687), a short drag on the handle, TalkBack's "Close end card" action, or
  **system Back** (Android's counterpart of iOS's edge swipe back, see Decisions).
- **"Card at chapter ends"** (Settings › Reader and the reader's Themes & Settings, under Page
  Turn; default on). Off, a forward swipe, tap or key at a chapter end goes straight to the next
  chapter; the tab still opens the card; The End and caught up still take the turn. A key or edge
  tap continues a card the tab opened while the setting is off (T-688).
- **The page's trailing author note is hidden only while the card is on.** With the setting on and
  privacy allowing the card, the opener serves each non-final story chapter with its trailing end
  note `display: none` (AO3's end-notes block, or a converted work's marked trailing
  `aside.author-note`). The text stays in the file, so Find in Work and Read Aloud still read it,
  and positions are unchanged (the transformed resource keeps the archive entry's properties).
  Off, every byte is the file's. The last chapter, preface and afterword are never touched.
- **Toggling keeps the live page.** A change of the setting (or of privacy that changes whether the
  note is hidden) opens the same EPUB again. The old page stays on screen until the new publication
  is ready, and the new navigator opens at the locator on screen (the same path a font change
  uses). The reading session, its deep-link gate and the saved position are not reset, so a saved
  position opens unchanged and a left comment deep link is not re-armed.
- **Privacy is read live** (T-END3): the tab, the card, the hidden note and each card action use
  Hide Mature and this session's reveals as they are at the moment, and a forward edge tap or key
  reads them at the press (the navigator's turn proxy asks a closure each time; nothing is captured
  when the navigator is built). A relock closes an open card.

Writes: Kudos, Subscribe, Bookmark and Comment use the reader's existing single-shot paths
(`giveKudos`, `toggleSubscribeFromEndCard` only when the known answer is not "subscribed",
`startBookmarkFromEndCard` which reads the work page once and posts only on Save, and the Comments
screen). Nothing is sent when the tab or the card appears, and every action re-checks privacy at the
tap. `docs/AO3_NETWORKING_POLICY.md` is unchanged in substance.

iOS files followed: `ReaderEndState.swift`, `ReaderEndCardKey.swift`, `ReaderEndCard.swift`,
`ReaderChapterEndCard.swift` (`ReaderChapterEndNote`, `ReaderEndTab`, `ReaderEndPanel`,
`ReaderEndPanelDrag`), `ReaderChapterEndFacts.swift` (footer, `servedChapterXHTML` and its
helpers), `ReadiumPublicationLoader.swift`, `ReadiumPageTurn.swift`, `ReadiumNavigatorContainer.swift`
(`endPan`), `ReadiumBook.swift` (`endCard`, `endCardAllowed`, `pageFooterHeight`),
`ReadiumReaderView.swift` (`allowsEndCard`, `endSwipe`, `handleEndInput`, `endCardBackdrop`,
`bottomChromeLayer`, `chapterContent`, `endCard(for:)`, `bookLoadToken`), `ReaderPositionCard.swift`
(`Display.merged`), `ReaderChromeTopBar.swift` (`cardActions` without the page bookmark),
`SettingsView.swift` (`ReaderLayoutSection`), `KudosBackup.swift` (`extraKeys`).

Android files (under `android/app/src/main/java/io/github/cidy02/kudos/`):

- New: `reader/ReaderEndState.kt` (`ReaderEndState`, `ReaderEndPanelDrag`, `ReaderEndCardKey`),
  `reader/ReaderEndPanel.kt` (`ReaderEndTab`, `ReaderEndPanel`).
- Rewritten: `reader/ReaderEndCard.kt` (the one card; also `ReaderChapterEndNote` and the tiles).
- Removed: `reader/ReaderChapterEndCard.kt`, `reader/ReaderEndChrome.kt` (READ-9's two cards and
  their chooser; `ReaderEndState.Boundary.of` replaces the chooser).
- Changed: `reader/ReaderChapterEndFacts.kt` (footer without "or keep swiping to read on", posted
  count with an unknown total; `servedChapterXHTML`), `reader/readium/ReadiumPublicationOpener.kt`
  (`open(file, hideTrailingEndNotes)`, `ReaderEndNoteServing`), `reader/readium/ReadiumPageTurn.kt`
  (`consumeForward`), `reader/readium/ReaderSelectionContainer.kt` (the end swipe),
  `reader/readium/ReadiumNavigatorHost.kt`, `reader/readium/ReadiumNavigatorController.kt`
  (`isRightToLeft`), `reader/ReaderPositionCard.kt` (`merged`), `reader/ReaderProgressDisplay.kt`
  (`mergedLine`), `reader/ReaderScreen.kt`, `reader/ReaderViewModel.kt`
  (`setCardAtChapterEnds`), `core/model/SettingsModels.kt`, `data/preferences/SettingsRepository.kt`,
  `data/preferences/SyncedSettings.kt`, `settings/ReaderPageTurnRow.kt` (`ReaderChapterCardsRow`),
  `settings/SettingsPages.kt`, `app/AppNavHost.kt` (passes the privacy reveals).

Stored data: one new setting, `readerCardAtChapterEnds` (Boolean, default true), iOS's own key. It
travels as an iOS `extras` Bool in backups and folder sync, like `keepScreenAwake`; an untouched
device exports nothing. No schema, no saved position or progression changes.

## Tests added (`android/app/src/test/java/io/github/cidy02/kudos/`)

- `reader/ReaderEndStateTest.kt`: mirrors iOS `ReaderEndStateTests`
  (`onlyAnExtraForwardSwipeOpensTheChapterThenAnotherContinues`,
  `settingOffSkipsTheChapterCardButItsTabStillWorks`,
  `publicationEndAlwaysOpensAndNeverAdvancesOnASwipe`, `scrubKeepsThePanelAliveUntilRelease`,
  `settingOffLeavesTheChapterTurnAndTheEndStillTakesIt` with T-688's cases,
  `relockDismissesAPresentedCard`, `forwardFollowsBookDirectionAndUpOnlyCountsInScrollMode`,
  `anUnratedLocalImportKeepsTheEndCardAndUpNext` (local-copy cases),
  `aScrollThatCancelsThePanelDragClearsTheTopLatch` (T-687),
  `forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff` on the claim), plus
  `ReaderMergedPositionLineTest` (the merged line).
- `reader/readium/ReaderEndCardKeyTest.kt`: keys through Readium's own `DirectionalNavigationAdapter`
  and the reader's turn proxy over a spy navigator. Mirrors iOS
  `forwardKeyOpensTheEndCardInsteadOfTurning` (LTR and RTL),
  `forwardKeyAtTheEndFollowsPrivacyAfterTheClosureIsBuilt` (T-END3) and
  `forwardKeyContinuesAChapterCardOpenedWhileTheSettingIsOff` (T-688).
- `reader/ReaderServedChapterXhtmlTest.kt`: the string halves of iOS `ReaderChapterEndHTMLTests`
  (`trailingEndNoteIsHiddenOnTheServedChapterOnlyWhileTheCardIsOn`,
  `convertedTrailingAsideIsHiddenOnlyWhenTheCardIsOn`, `openingAsideInAnotherParentStaysOnThePage`,
  `convertedTrailingAsideSkipsCommentsAndUnquotedClassText`, `hideStyleStaysInsideTheDocument`) and
  the stylesheet-safety check of `ReaderBoardCopyTests`.
- `reader/readium/ReaderEndNoteServingTest.kt`: which spine items are served with the note hidden
  (iOS `chapterEndResourceKeys`, `lastStoryChapterKeepsItsEndNoteOnThePage`) and that a chapter
  that is not UTF-8 or has no note comes back byte for byte.
- `reader/ReaderCardAtChapterEndsSettingTest.kt`: mirrors iOS `SyncedSettingsTests`
  `theChapterEndCardChoiceTravelsAndAnUntouchedDeviceExportsNothing` and the `extraKeys` lines.
- Updated: `reader/ReaderEndCardsTest.kt` (the one card's three stops and the tab; v2 Compose rule),
  `reader/ReaderChapterEndFactsTest.kt` (iOS's new footer cases; `Boundary.of`),
  `data/preferences/SyncedSettingsTest.kt` (the extras list).

Not mirrored: iOS's hosted-reader tests (`ReaderPhoneChromeTests`
`theHostedEndTabOpensOnePanelAndOnlyItsControlsFoldAway`, `ReaderOpeningPlaceTests`
`openingOnTheLastPageOffersOnlyTheChapterTab`), the reload-resume tests
(`reloadKeepsTheUnflushedPageAndDoesNotReopenALeftDeepLink` and the four after it) and the
cancelled-open tests: Android has no counterpart of `ReadiumBook.open` / `beginSession` to drive
(see Decisions 5), and no test here hosts Readium's navigator. The EPUB-level halves of the HTML
tests (open a two-chapter EPUB, read the served resource, compare position counts) are not here
either: no Android unit test opens a publication through Readium's streamer.

## Decisions, and how to reverse each

1. **System Back closes the open card** before it closes the reader (iOS: the edge swipe back
   closes the card first). Reverse: drop the `BackHandler` in `ReaderScreen`.
2. **The swipe is read in `ReaderSelectionContainer.dispatchTouchEvent`**, only while a swipe would
   open the card, and the navigator then gets a cancel. A touch held past the long-press time is
   left alone, so dragging a text selection on a last page still works (iOS checks for a
   selection instead; Android's selection read is asynchronous). Reverse: set `endSwipe` null in
   `ReadiumNavigatorHost` and rely on the tab, keys and edge taps.
3. **The page always leaves the tab's strip free (44 dp)**, in both layouts, as iOS does. This
   shortens every page by that strip on Android too. Reverse: drop `.padding(bottom = endTabHeight)`
   on the navigator; the tab would then cover the last line.
4. **Privacy for the card uses the saved copy's own rating** (iOS `PrivacyGate.isConcealed` on a
   `SavedWork`): an adult rating (Not Rated included) or a blank rating on an AO3-backed copy covers
   it; a blank rating on a local file does not. Android's reader has no AO3 listing beside the copy
   (iOS's `remote`), so the "a safe listing uncovers a blank copy" case is not reachable here. This
   follows iOS where Android's library Privacy Blur still treats a blank AO3 rating as visible (an
   open owner question). Reverse: make `ReaderEndState.allowsCard` call
   `LibraryPrivacy.visibility(...) == Visible`.
5. **Toggling reopens the publication, not the session.** iOS re-runs `openBook` (flush, reseed,
   `resumeForBookReload`, open snapshots). Android's view model and its opening gate survive a
   reopen untouched, and the navigator host already opens a new fragment at the controller's live
   locator, so none of that machinery is needed. If no page has shown yet, the new navigator opens
   where the first open would have. Reverse: key the reopen on `viewModel.load()` instead.
6. **The regular position bar keeps Android's existing layout.** iOS's "new position bar layout"
   (full-width slider between the title and the page line, Contents and Bookmark left, Read Aloud
   right) changes T-627's compact iPhone bar, which Android has not ported (Android's card is the
   older three-line card with its actions in the fan menu). Only the merged controls inside the
   panel follow the new layout: slider, then Contents, the centred line ("Page 4 of 4 · End of
   Chapter 1" / "Last page · The End") and Read Aloud; the page bookmark is left out as on iOS.
   Porting T-627's bar is a separate package.
7. **Blur is Compose's `Modifier.blur`**, which draws only on Android 12 and later; older phones
   get the 0.78 opacity alone. Android has no Reduce Transparency, so iOS's solid backdrop branch is
   not ported.
8. **The panel's own drag is watched, never taken** (`PointerEventPass.Initial`), so the panel
   still scrolls. A drag during which the panel scrolled counts as the scroll's and does nothing
   (Android's form of T-687's cancelled drag).
9. **The panel's height cap** is the reader's height less the top bar (96 dp with the controls up,
   16 dp down), the tab strip, Read Aloud's bar when it shows and a 28 dp gap (none at an
   accessibility size). iOS measures the page box; these are fixed estimates.

## What is not done

- Hosted (Robolectric) tests of the whole reader with the tab, the panel and the backdrop.
- iOS's position-bar relayout for the regular bar (Decision 6).
- The tab's strip is 44 dp, or three footnote lines at an accessibility text size, computed from
  the font scale (iOS measures its scaled metric); not checked against iOS on a device.
- Debug shots `readerchapterendnote` (iOS's new shot route) are not added; Android has no
  `readerend` shots to extend.

## What only a person on a real phone can verify

- The swipe: one more forward swipe on a chapter's last page opens the card and does not turn; the
  swipe onto that page is never taken; a swipe back still turns back; a scroll-mode upward drag at
  the bottom opens it; text selection still works on a last page; RTL books open with a rightward
  swipe.
- Edge taps and arrow keys (paged) open the card, then go to the next chapter; at The End they stay.
- The blur over Readium's web view (Android 12+), and that the page takes no touch behind the card.
- The hidden end note: on with an AO3 work, the chapter's end notes vanish from the page and appear
  in the card; off, they are back after the reopen and the same page is still on screen; Find in
  Work still finds text in a hidden note; Read Aloud still reads it when author notes are on.
- Saved positions open unchanged with the setting on and off, and positions (the slider's pages,
  "min left") match between the two.
- TalkBack: the page is skipped while the card is open; the panel announces its heading; "Close end
  card" and "Hide/Show reader controls" actions work; Back closes the card.
- The panel at the largest text size and in landscape scrolls and keeps every action reachable.
- Kudos, Subscribe, Bookmark against a real AO3 session (tests use fakes only).

## CI

- Code commit 4f34c625, Android run 51997009480: "Build and unit tests" and "Kokoro v1.0 variant
  (build and unit tests)" both passed (build, lint and every unit test). The CI workflow run
  51997009413 on the same commit passed. Test counts are not in the job log, and the report
  artifact could not be downloaded from this machine, so the per-class counts are not checked here.
- Earlier runs on this branch failed on my own compile errors (c593a615: the reader's opener lambda
  and two gesture imports; 7cee4742: a missing `KeyEvent.characters` in a test), both fixed.
- Local: `sh android/Scripts/check-invariants.sh` is OK. No local Android SDK, so nothing ran here.
- This note was committed afterwards with no code change.

## Fix round 1

Review `review-read-18` (verdict FIX) on head 30435925. The owner's standing rule applies: where
iOS has a clear bug, Android fixes it rather than copying it, and the bug is written up for iOS
below. Both P2s are such bugs.

### P2-1: forward from a chapter's end skipped unlisted spine items. Fixed.

- `ReaderChapterEndFacts.chapterEnd` now treats a chapter as its TOC-listed spine item plus every
  unlisted (`OTHER`) item after it. A boundary is a chapter end only when the **next** spine item
  is itself a story chapter's listed item, and `nextSpineIndex` is always `spineIndex + 1`. So:
  - a chapter Calibre split into `_split_000/001/002` shows the tab only after its last part;
  - an unlisted interlude or map page reads as the chapter's text and comes before the tab;
  - an EPUB whose TOC lists only some files ends each chapter just before the next listed one;
  - the last chapter (and its unlisted parts) runs to the publication's end, which stays the
    end-of-work card's;
  - listed back matter between chapters (an Afterword) gets no chapter card and takes the
    ordinary turn.
- Forward from the card (swipe, edge tap, key, the next-chapter button) can therefore never jump
  over a spine item.
- The hide set follows the same function, so the note hidden is the one in the chapter's **last**
  file, the file whose end the card sits at (a split chapter's AO3 note is in its last part). An
  unlisted interlude after a chapter's listed file now carries that chapter's card; the note in
  the listed file then stays on the page, and the card at the interlude's end has no note.
- Tests (`ReaderChapterEndFactsTest`): `anUnlistedItemBetweenChaptersIsTheFirstChaptersTextAndIsNeverSkipped`
  (replaces the port of iOS `chapterEndSkipsNonChapterSectionsBetweenChapters`, and drives
  `ReaderEndState.handle` to show the second forward lands on the next item),
  `aSplitChapterEndsOnlyAfterItsLastPart` and `aTocListingOnlySomeFilesEndsEachChapterBeforeTheNextListedOne`
  (invented AO3- and import-shaped file lists through the real `ReaderSectionBuilder`, with an
  interlude, a map and the last chapter), `listedBackMatterBetweenChaptersTakesTheOrdinaryTurn`.
  The `ReaderEndStateTest`, `ReaderEndCardKeyTest` and `ReaderEndNoteServingTest` fixtures (which
  had a map page between chapters one and two) now end chapter one after the map page.
- **Decision, differs from iOS.** Reverse: restore the old body of `chapterEnd` (next `CHAPTER`
  anywhere after the item); the tests above then fail.

### P2-2: changing the hide reopened the book by progression. Fixed for live reopens; saved positions not.

- **Reopen at the text on screen.** On a reopen of the same book, after the new publication is
  open and just before it is shown, the reader reads the old navigator's
  `firstVisibleElementLocator()` (Readium 3.3.0) and merges its `text` and `cssSelector` into the
  live `currentLocator` (`ReaderReopenLocator.merge`). The new navigator takes that locator once
  (`ReadiumNavigatorController.reopenLocator` / `takeReopenLocator`, used by the host's fragment
  factory before `currentLocator`). Readium's `R2EpubPageFragment.loadLocator` tries
  `text.highlight` first, so the page is found by its text; the live progression and position stay
  in the locator as the fallback. If no element is read (no page shown yet, a fixed layout, the JS
  call failing, another resource), the old behaviour (live locator) is kept.
  - The first visible element can begin on the previous page, so the reader may land up to one
    page **back** (re-reading a line), never ahead.
  - Until the next page change, the saved position written from the new navigator's first report
    carries that element's text, as positions saved by Read Aloud already do. No schema change; the
    next page turn writes an ordinary text-less locator again.
- **The hide no longer depends on session reveals (P3-1 considered with it).**
  `ReaderEndState.hidesTrailingEndNotes(chapterCards, work, privacy)` keys the hide on the setting,
  Hide Mature and the work's own rating (the same rules as the card's gate, without reveals). A
  work Hide Mature would cover keeps its notes on the page even while revealed; when a reveal
  allows the card, the card shows the same note again. So a reveal, and the relock every trip to
  the background brings, never reopens or reflows the book. Only the setting, Hide Mature itself or
  a change of the work's rating reopens it, and those reopen by text as above.
  - Why this matches iOS's intent: iOS's comment on `bookLoadToken` is that the page hides the
    note "only while the card is on for this work", so the note is never lost. Leaving it on the page
    for a covered work keeps that, and costs only a repeat in the card while revealed.
  - Reverse: make `hidesTrailingEndNotes` return `chapterCards && allowsCard(work, privacy, reveal)`
    and pass `reveals` from `ReaderScreen` again.
- **Saved positions across layouts: not fixed.** A saved Readium 3.3.0 locator has no text
  (`currentLocator` takes `text` from the position list, which has none), so a position saved with
  the note hidden and opened with it shown (or the other way) is still placed by progression and
  can land later (or earlier) by the note's share of the chapter. Fixing that needs text in every
  saved position, which is a stored-data change I did not make without the owner. Positions in a
  chapter whose note is not hidden (the last chapter, a chapter with no note, a covered work) open
  exactly as before.
- Tests: `ReaderReopenLocatorTest` (the merge keeps progression and position, adds text and the
  selector, falls back without usable text or for another resource; the controller hands the
  locator out once), `ReaderEndStateTest.theHiddenNoteFollowsTheSettingAndTheRatingButNotAReveal`.

### P3-1: Hide Mature readers lose the tab after a background. Partly addressed.

The reflow is gone (above). The tab and card still disappear once a background clears the
reveal, because Android's reader has no in-place privacy boundary to reveal again (iOS's reader
sits inside one). Not done here: an in-reader reveal is its own package.

### P3-2: links, Find results and highlights inside a hidden note go nowhere. Recorded, not fixed.

Routing these to the card needs a "present the card once the chapter's last page arrives" path for
internal links (`EpubNavigatorFragment.Listener.shouldFollowInternalLink`), and a test of whether a
Find hit or highlight lies inside the note's text; neither can be checked without a phone, so I left
it. With the P3-1 change, a covered work's notes are never hidden, so this now affects only works the
card is allowed for. Workaround for a reader: turn "Card at chapter ends" off.

### P3-3: replaced publications leaked. Fixed.

`ReplacedPublications` closes the publication a reopen replaces once its navigator is gone (a
`DisposableEffect(publication)` that runs after the old fragment's removal, since Compose disposes
before it remembers). Read Aloud keeps reading across a reopen from the publication it started on,
so while speech is playing or paused the old one waits and is closed when speech stops; every
publication left is closed when the reader goes away (remembered before speech's own disposal, so
it is disposed after speech has shut down). Before, no publication was ever closed, the current one
included. A publication opened by a reopen that is cancelled before it is shown is still not closed
(rare). Test: `ReplacedPublicationsTest`. Reverse: drop the two effects in `ReaderScreen`.

### P3-4: the end swipe ignored a text selection. Fixed.

`ReaderSelectionContainer` counts the page's floating selection menus (opened in
`ReaderSelectionActionModeCallback.onCreateActionMode`, closed in `onDestroyActionMode`; counted,
since Chromium can open the next menu before it closes the last). A touch that goes down while a
menu is up is left to the page, as iOS declines `endPan` while text is selected. Tests:
`ReaderSelectionActionModeCallbackTest.theSelectionMenuReportsWhenItOpensAndCloses`,
`ReaderEndSwipeContainerTest` (forward swipe taken, back and down not, RTL, no boundary, long press,
selection up). Not verified on a phone: that Chromium's floating toolbar is always this action mode.

### P3-5: tests that stayed green with the wiring broken. Added.

- Opener key: `ReaderEndNoteKeyTest` (Robolectric, real Readium `Url`/`Link`) checks the key under
  percent-encoding, a decoded path, a fragment, a query, a leading slash and `..`, and that the
  transform hides the note only in the keyed chapter. The key is now iOS's
  (`normalizedResourceKey`: the whole normalized path, not the last path segment; two chapters with
  one file name in different folders were both matched before).
- Hide flag: the decision is the tested `ReaderEndState.hidesTrailingEndNotes`. `ReaderScreen` still
  drops the flag for an injected test opener, so no hosted test asserts the flag reaches the opener.
- Reopen locator, tab rules (`ReaderEndState.showsTab`), Back (`ReaderEndState.presentedOnScreen`, the
  `BackHandler`'s `enabled`), the swipe (`dispatchTouchEvent`): tests named above.
- Still untested: the 44 dp strip, and the reopen end to end (no test hosts Readium's navigator).

### P3-6: setting test teardown. Fixed.

`ReaderCardAtChapterEndsSettingTest` cancels and joins its DataStore scope before deleting the
folder (LESSONS.md).

### Possible iOS bugs (for the iOS owner)

1. **Forward from a chapter's end card skips unlisted spine items** (P2-1).
   `kudos-ao3-reader/Features/ReaderReadium/ReaderChapterEndFacts.swift:20-32` (`chapterEnd` takes
   the next `.chapter` anywhere after the item) with `ReaderEndState.swift:89` (`handle` returns
   `end.nextSpineIndex`). Scenario: an imported EPUB whose TOC lists `ch5.xhtml` but not
   `ch5_split_001.xhtml`, card on (default). On the last page of `ch5.xhtml` the tab reads "End of
   Chapter 5" mid-chapter; swipe, swipe goes to chapter 6, and `ch5_split_001.xhtml` is never shown.
   Android's fix: a boundary counts only when the next spine item is a listed chapter, and the card
   goes to `index + 1`.
2. **Toggling the end-note hide reopens the book by progression** (P2-2).
   `ReadiumReaderView.swift:2348-2354` (`bookLoadToken` includes `chapterCards && allowsEndCard`),
   `:2234` (`hideTrailingEndNotes:`), and the reload resume at `:2142-2158`
   (`locatorForSameFileReload`, `ReadiumBook.swift:667`), which carries no text. Scenarios: turning
   "Card at chapter ends" off at page 12 of 16 in a chapter with a 4-page end note lands about page
   15 of 20; with Hide Mature on, a revealed mature work open mid-chapter reopens with the notes
   shown after every trip to the background, because `MatureContent.swift:372-373` clears reveals
   there and that flips the token. Android's fix: reopen at a text-bearing locator, and leave reveals
   out of the hide's key.
3. **Links, Find results and highlights inside a hidden end note go nowhere** (P3-2, shared).
   `ReaderChapterEndFacts.swift:98-109` (`display: none`). Scenario: AO3's "(See the end of the
   chapter for more notes.)" link does nothing with the card on.

### CI

- 1226b1b9: Android run 52007572467 failed to compile (`Publication` closes through Readium's own
  `Closeable`, not `AutoCloseable`); fixed in ea168e25.
- **ea168e25 (final code): Android run 52008813480, both jobs passed.** The first attempt of "Build
  and unit tests" failed only `Brief3caScreenTest.row47NonemptyAccountPageFilteredToZeroHasClearWhichOnlyChangesLocalFilters`
  (a 30 s `waitUntil` timeout on the account page, on the flaky list, outside this package's area):
  5,740 tests, 1 failed, 10 skipped. The rerun of the failed job passed, and the Kokoro variant
  passed on both attempts. CI workflow run 52008813482 passed.
- Local: `sh android/Scripts/check-invariants.sh` OK. No local Android SDK, so nothing ran here.
