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
