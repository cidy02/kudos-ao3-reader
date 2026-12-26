# Adversarial review: READ-18 (A-063) one native end card after an extra swipe

Branch `claude/android-parity-read-18`, head `30435925`, base `89216267`. I reviewed `git diff 89216267 HEAD` (30 files)
against the tree, the iOS merges abf73908 (T-END1), 28f13680 (T-END3), 933fce4d (T-688) and e5391a24 (T-687) on
`claude/kudos-iphone-redesign-74f213`, and the Readium Kotlin 3.3.0 shared and navigator sources (the streamer sources
were not on hand). I treated the builder's note (`docs/android/parity-reviews/READ-18.md`) as a claim. Nothing was
compiled or run (no Android SDK).

## Verdict: FIX

There are two P2s. Both change what text the reader ends up on. Both follow iOS line for line, so the fix should be
agreed with iOS, or the owner can waive them for strict parity and file them on iOS. Everything else holds:

- The state machine, the key/edge-tap claim, the setting's key and backup, privacy gating, the single-shot AO3 writes
  and the READ-9 removal all match iOS or are sound.
- The stored EPUB, highlights' anchors and Readium's position list are untouched.

The P3s can follow.

## Findings

### P2-1: with the card on (the default), forward from a chapter's end skips any untitled spine item before the next chapter

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderChapterEndFacts.kt:33-42`,
`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderEndState.kt:109-117`,
`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderScreen.kt:744-749`

- **Mechanism.**
  - `chapterEnd` names the next spine item of kind `CHAPTER` as `nextSpineIndex` and passes over everything between.
  - `ReaderSectionBuilder` makes every spine item with no TOC entry `OTHER` ("Section N", `ReaderSection.kt:143-149`).
  - READ-9 only showed a card and let the swipe turn normally. Now, with the setting on:
    - the first forward swipe, edge tap or key at that boundary opens the card;
    - the second calls `handle(FORWARD)`, which returns `end.nextSpineIndex`;
    - `goToSpineIndex` jumps there.
  - The spine items in between are never shown. The card's "Chapter N+1" button does the same.
- **Failure scenario.** A chapter's text continues in a spine file that the TOC doesn't list. This happens with:
  - Calibre's size split of a long chapter (`…_split_007.xhtml` after `…_split_006.xhtml`);
  - an imported EPUB whose TOC lists only some files;
  - an interlude or map page.

  On the last page of the listed file:
  - the tab reads "End of Chapter 5" in the middle of chapter 5;
  - swipe, swipe goes to chapter 6's first page;
  - the rest of chapter 5 is silently skipped.

  The reader only gets back to it with Contents or by paging back from chapter 6. With the setting off, Readium's own
  turn goes to the next spine item and nothing is skipped. That is why iOS's comment on `consumesForwardTurn` says
  "off, the turn goes to the next spine item (… an `.other` item between chapters)". The builder's own test fixture
  (`ReaderEndNoteServingTest`, a `map.xhtml` between chapters one and two) has this layout.
- **Severity.** Real bug in the default reading path, shared with iOS. I have not checked whether AO3's own EPUBs ever
  split one chapter across files: it needs a chapter above Calibre's split size. Imported EPUBs reach it easily.
- **Fix (needs iOS agreement).** Any one of these:
  - Treat a boundary as a chapter end only when `sections[index + 1]` is a `CHAPTER`, so an `OTHER` continuation takes
    the ordinary turn.
  - Make the card's forward go to `index + 1` rather than to the next chapter.
  - Fold an `OTHER` item that follows a chapter into that chapter for this purpose.

  Add a test with a `CHAPTER, OTHER, CHAPTER` spine that asserts the second forward lands on the `OTHER` item.

### P2-2: changing whether the end note is hidden reopens the book by progression, so in a chapter with a hidden note the reader lands on different text

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderScreen.kt:297-300, 406-416`,
`android/app/src/main/java/io/github/cidy02/kudos/reader/readium/ReadiumNavigatorHost.kt:185`,
`android/app/src/main/java/io/github/cidy02/kudos/app/PrivacyGate.kt:123-126`,
`android/app/src/main/java/io/github/cidy02/kudos/reader/readium/ReadiumProgressAdapter.kt:67-83`

- **Mechanism.**
  - `hidesTrailingEndNotes = chapterCards && allowsEndCard` keys `produceState`, so any change opens a new publication.
    The new navigator starts at the old navigator's `currentLocator`.
  - In Readium 3.3.0 that locator has no text: `EpubNavigatorFragment.kt:1093` takes `text` from the position list,
    which has none. Its `progression` is the fraction of the *rendered* resource.
  - `R2EpubPageFragment.loadLocator` (`:437-470`) skips the text and id paths. It opens page
    `round(progression * numPages)` of the new layout.
  - The hidden note is trailing, so the text before it sits on the same page index in both layouts while `numPages`
    differs. With *n* pages hidden and *N* shown, the reader at page index *i* lands:
    - at *i·N/n* when the note comes back (forward, skipping unread pages);
    - at *i·n/N* when the note is hidden (backward).

  Saved positions take the same path: `initialLocator` restores the saved locator by progression too.
- **Failure scenarios.**
  1. **Turning the card off in Themes & Settings mid-chapter.** At page 12 of 16 in a chapter whose end note is 4
     pages, the reopen lands on page 15 of 20. Three pages of unread text are skipped. The note's phone check ("the same
     page is still on screen") only holds at a chapter's start or where there is no note.
  2. **Hide Mature users, with no settings change at all.** `PrivacyGate.handleScenePhase` clears every reveal when
     Kudos goes to the background. So a revealed Explicit work loses `allowsEndCard` when the phone is locked
     mid-chapter, and the book reopens with notes shown. For a note of half a page or more, near a chapter's end, that
     is at least one page forward. Android's reader has no privacy boundary to reveal again in place, so the note stays
     shown and the shift stays.
  3. **Saved positions across layouts.** Two cases:
     - A position saved with the note hidden, opened with it shown (setting turned off later, or a covered work)
       lands later.
     - Positions from pre-READ-18 Android builds land earlier (re-reading, not lost).

  The 44 dp strip shortens every page evenly, so it does not skew progression this way.
- **Severity.** Real bug, shared with iOS (same progression restore, same token). Nothing stored is lost, but the
  reader is moved past text they haven't read. Scenario 2 is triggered by ordinary use.
- **Fix.**
  - For the reopen: pass the old navigator's `firstVisibleElementLocator()` as the new initial locator. It carries
    `text.highlight`, so `loadLocator` takes `scrollToLocator` (text) before progression. Fall back to `currentLocator`.
  - For scenario 2: consider keying the hide on Hide Mature and the work's rating rather than on session reveals. A
    background then doesn't reflow the book. This is an owner and iOS call.
  - Saved positions can't be fully fixed without storing text. The reopen fix covers the live cases.

### P3-1: Hide Mature readers lose the tab and the card for the rest of the session after any background

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderScreen.kt:296-297`, `app/PrivacyGate.kt:123-126`.

- **Mechanism:** reveals clear on background, and nothing in the Android reader can reveal again.
- **Result:** once the user comes back, a revealed mature work shows no tab and no card, swipes go straight through,
  and the notes are back on the page.
- **iOS:** its reader sits inside a privacy boundary that conceals and reveals in place (`bottomChromeLayer` is gated
  on `privacy.allows(privacyTarget)`). This is **PLAUSIBLE**: I did not trace iOS's in-reader reveal end to end.
- **Status:** a behaviour gap, not a leak.

### P3-2: links, Find results and highlights inside a hidden note go nowhere

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderChapterEndFacts.kt:159-169` (the `display: none`
rule).

- **Mechanism:** Readium's `scrollToId` / `scrollToLocator` scroll to the element's `getBoundingClientRect()`. A
  `display: none` element's rect is all zeros. Both return true, so there is no progression fallback, and the page
  stays where it is (or at the chapter's start when arriving from elsewhere).
- **Effects:**
  - AO3's "(See the end of the chapter for more notes.)" link does nothing.
  - A Find in Work hit inside the note opens the chapter's first page with nothing marked.
  - A highlight made in the note while the setting was off is invisible and can't be reached from the page.
- **Status:** shared with iOS. The note's "Find in Work still finds text in a hidden note" is true for the result list
  only.

### P3-3: each reopen leaks the previous `Publication`

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderScreen.kt:406-416`.

- **Mechanism:** nothing closes a replaced `Publication` (its ZIP container and resources). This was already true for
  `openGeneration`.
- **What READ-18 adds:** a reopen on every toggle, relock and re-reveal. Under Hide Mature that is every
  background/foreground cycle while a revealed work is open (P2-2 scenario 2).
- **Fix:** close the old publication once the new navigator has attached, or in the `produceState` `awaitDispose`.

### P3-4: the end swipe ignores an existing selection

`android/app/src/main/java/io/github/cidy02/kudos/reader/readium/ReaderSelectionContainer.kt:113-123`.

- **Difference from iOS:** iOS declines the end pan while text is selected. Android only stands aside for a touch held
  past the long-press time.
- **Failure:** select a word on a last page, lift, then swipe forward. The card opens over the blurred page while the
  WebView's floating selection toolbar stays on top. Highlight and Note then act on a page that takes no touch.
- **Holds:** dragging a fresh selection after a long press, and the selection handles (a WebView's handles are popup
  windows, so their touches never pass this container; **PLAUSIBLE**, not run).

### P3-5: tests that stay green with the wiring broken

- `ReaderScreen` injects a test opener that drops the hide flag (`ReaderScreen.kt:285-291`), so no test opens a book
  with notes hidden.
  - A wrong key match in `hideTrailingEndNotes` (`ReadiumPublicationOpener.kt:92-109`) would pass CI and hide nothing.
    That would be `hrefKey(container url)` against `hrefKey(readingOrder url)`, for example under percent-encoding.
  - So would a `false` passed for the flag.
- These would also pass CI:
  - `ReaderSelectionContainer.dispatchTouchEvent`: untested.
  - The reopen keeping the page (`openedBook`, `controller?.currentLocator`): untested.
  - The tab's visibility rules, the BackHandler and the 44 dp padding: untested.
- The note says this ("no test here hosts Readium's navigator"). The opener's key match is pure enough to test without
  Readium's navigator: a `Publication.Builder` over a two-chapter in-memory container would do.

### P3-6: setting test teardown doesn't join the DataStore scope

`android/app/src/test/java/io/github/cidy02/kudos/reader/ReaderCardAtChapterEndsSettingTest.kt:54` runs
`scope.cancel(); tempDir.deleteRecursively()`. LESSONS.md says to cancel *and join* before deleting the folder,
because DataStore serves the new value before renaming its temp file. This is a flake candidate, not a failure.

## Checked and holds

- **State machine parity.** `ReaderEndState` (`arrive`, `settle`, `handle`, `consumesForwardTurn`, `isForward`,
  `Kind.target`), `ReaderEndPanelDrag` (T-687) and `ReaderEndCardKey.claim` (T-END3, T-688) match iOS
  `ReaderEndState.swift` and `ReaderEndCardKey.swift` at e5391a24 clause for clause. The Android claim also returns
  `Consumed` while the close drag holds the page, as iOS's `isLocatorIngestionBlocked` guard does.
- **Not stuck, no Back loop.**
  - A presented chapter card advances on a forward key, edge tap, backdrop swipe, panel drag or the button.
  - The End and caught up stay put.
  - Close works by downward swipe, handle, TalkBack's "Close end card", Back (`ReaderScreen.kt:788`) and a backward
    turn (viewport change → `settle`).
  - The BackHandler is the reader's only one and turns itself off once the card closes.
  - A relayout sets the viewport to null, which closes the card.
- **Keys and edge taps.**
  - `ReaderTurnTrackingNavigator.goForward` asks `consumeForward` first, on the main thread (`EdgeConsumingInput`
    reposts bridge-thread keys).
  - Readium's adapter maps left and right by reading progression, so RTL is covered.
  - Scroll-mode keys are still left to Readium (READ-10).
  - The closures read privacy, the setting and the open overlays at the press (`rememberUpdatedState`). Nothing is
    captured at bind.
- **Privacy.**
  - Gated on the live `allowsEndCard`: the tab, the panel (`presentedEnd`), the backdrop, the hidden note, every card
    action at the tap, and Up next (`allowsQueuedWork`).
  - A relock dismisses the card.
  - The page behind the card is `NO_HIDE_DESCENDANTS`, and the backdrop clears its semantics.
  - The tab announces only the heading.
- **AO3 writes.** Nothing is sent when the tab or the card appears.
  - Kudos: `giveKudos` sets its working flag before launching.
  - Subscribe: only when not known subscribed, guarded by `ao3Working`.
  - Bookmark: one read, and a post only on Save.
  - All three check the session generation and `liveAllowsEndCard` at the tap.
- **Setting.**
  - The key `readerCardAtChapterEnds` is iOS's own. The default is true.
  - It is an iOS `extras` Bool (`SyncedSettings.extraKeys`), not a named or recency key. An untouched device exports
    nothing.
  - This matches iOS `KudosBackupSettings.extraKeys` and `theChapterEndCardChoiceTravelsAndAnUntouchedDeviceExportsNothing`.
- **Stored data untouched.**
  - The hide is a `TransformingContainer` over the opened publication, in memory only.
  - `TransformingResource` delegates `properties()` to the archive entry. Only `read`/`length` change, and `sourceUrl`
    is null. So `ArchiveEntryLength` positions keep the entry's length. **PLAUSIBLE**: I did not read the streamer's
    `EpubPositionsService` in 3.3.0.
  - Text that isn't UTF-8 and chapters over 2 MB come back byte for byte.
  - The style goes before `</head>` (or after the last body content). The marker is one attribute on the trailing
    aside, so the `cssSelector`/text anchors of highlights before the note keep their element indices.
- **Hidden set agrees with the card.** Both use `ReaderChapterEndFacts.chapterEnd` over the same TOC/spine
  reconciliation (`ReadiumTocAdapter.sections(toc, readingOrder)`) and the same end-note selector. The last story
  chapter, the preface, the afterword and fixed-layout books are never touched.
- **Reopen.**
  - The old page stays until the new publication is ready (`openedBook`).
  - `fragmentFactory` reads the old navigator's locator during composition, before the old fragment is removed.
  - Highlights are re-applied on `onNavigatorReady`.
  - The view model, its opening gate, the reading session (`LaunchedEffect(Unit)`) and READ-12's sitting and chapter
    timing are not restarted, so the log is not split.
  - Speech detaches and reattaches and keeps playing.
- **Swipe.** It is taken only while `endSwipe` is non-null. Things the navigator still gets:
  - the swipe onto the last page;
  - a tap (links);
  - a swipe back;
  - a scroll up;
  - a second finger;
  - a long press.

  In scroll mode the boundary needs the true bottom (`CHAPTER_END_TOLERANCE`).
- **Panel drag (T-687).** It is watched in the Initial pass and never consumed, so the panel scrolls. A drag that
  scrolled the panel does nothing. A slider scrub inside the merged controls can't fire forward, because
  `handleEndInput` bails while `scrubOriginLocator` is set, and the Initial pass sees the up before the slider's
  `onValueChangeFinished`.
- **READ-9 removal.** No reference to `ReaderEndChrome`, `readerEndChrome`, `ReaderChapterEndCard` or the "keep
  swiping" copy is left in code or tests. Updated tests assert the new copy.
- **Strip and insets.** The reader's `Surface` pads the system bars, so the 44 dp strip sits above the navigation bar.
  The empty strip has no pointer input.
- **Callers.** Everything else passes defaults: `ReaderDisplaySheet` (4 test callers), `ReadiumPageTurnBinding`
  (`ReaderChromeAutoHideTest`), `ReaderPositionCard` (non-merged callers) and `ReadiumPublicationOpener.open(file)`.

## Caveats

- Nothing was run. The blur over the WebView and hardware-key focus need a phone. After a tap inside the panel, focus
  may sit on Compose rather than the WebView, so the arrow keys could move Compose focus.
- The P2-1 trigger for AO3's own downloads depends on Calibre splitting a long chapter. Not checked against a real file.
- P2-2's page arithmetic follows `loadLocator` and the 3.3.0 `currentLocator`. The exact landing page depends on
  `numPages` rounding.
- Positions being unchanged rests on `ArchiveEntryLength` reading `properties().archive.entryLength`. If a container
  gave no archive properties, the positions service would read the transformed length. That would add a few positions
  in some chapters, and it would also transform every chapter at open.
- The CI result (run 51997009480, green) is taken from the note. I did not re-check it.


---

# Adversarial re-review: READ-18 (A-063) fix round 1

Branch `claude/android-parity-read-18`, head `a9ed8271`. Round 1 was reviewed at `30435925`. I reviewed
`git diff 30435925 HEAD` (18 files) and how it interacts with `git diff 89216267 HEAD`. I checked it against the tree,
iOS `claude/kudos-iphone-redesign-74f213`, and the Readium 3.3.0 sources:

- shared: `Publication.close`, `FileZipContainer`, `StringSearchService`;
- navigator: `EpubNavigatorFragment`, `R2EpubPageFragment`, `R2BasicWebView`, `WebViewServer`;
- the shipped `assets/readium/scripts/readium-reflowable.js` from `readium-navigator-3.3.0.aar`.

I treated the "Fix round 1" section of `docs/android/parity-reviews/READ-18.md` as a claim. Nothing was compiled or
run (no Android SDK). I did not re-check the CI result.

## Verdict: LAND

Both P2s are fixed in the tree, and P3-3, P3-4, P3-5 and P3-6 are fixed as claimed. P3-1 is handled as an owner
decision that the note writes down. No new P1 or P2.

The new findings are P3s. N1 is the one worth a small follow-up: the reopen-by-text fix lands on the chapter's first page
in one direction of the toggle. It also contradicts the note's "up to one page back, never ahead".

## Round-1 findings

### P2-1, forward skips unlisted spine items: FIXED (CONFIRMED)

`android/app/src/main/java/io/github/cidy02/kudos/reader/ReaderChapterEndFacts.kt:43-57`

- **The rule.** A boundary now needs `sections[index + 1]` to be `CHAPTER`. The owner is the nearest non-`OTHER` item
  at or before `index`, and it must be `CHAPTER`. `nextSpineIndex = next.spineIndex`, which is `index + 1` because
  `ReaderSectionBuilder.build` aligns sections 1:1 with the spine.
- **Forward never skips a file.** `handle`, `Kind.target`, `ReaderEndCardKey.claim` and the card button
  (`ReaderScreen.kt:1242`) all use `nextSpineIndex`.
- **The hide set** (`ReaderEndNoteServing.hiddenNoteSpineIndices`) uses the same function, so the note hidden is in the
  chapter's last file. The card reads its note from that same file (`rememberChapterEndNote(publication, end.spineIndex)`).
  For a split chapter that is the part holding AO3's note.
- **Spine shapes I traced by hand:**

  | Shape | Result |
  |---|---|
  | AO3 `Preface, Summary, Ch1…, Afterword` | Summary's owner is SUMMARY, so no card. Last chapter's next is AFTERWORD, so no chapter card, and the publication end keeps the end-of-work card. |
  | Preface straight into Chapter 1 | Owner is PREFACE, so no card. |
  | Untitled cover/title pages before Chapter 1 | No owner, so no card. |
  | Calibre `_split_` parts | Card only after the last part. |
  | Listed Afterword between chapters | No card, and the `OTHER` after it belongs to the Afterword. |

  The tests drive the real `ReaderSectionBuilder` and agree.
- **Callers.** `ReaderEndState.Boundary.resolve`, the opener's hide set and `ReaderScreen` (`chapterContent`, Comments
  via `end.storyChapter`). All take the owner's story number.

### P2-2, reopen by progression: FIXED for the case the review named. Opposite direction regressed (N1)

`ReaderScreen.kt:416-431`, `readium/ReadiumNavigatorController.kt:29-44`, `readium/ReaderBookReopen.kt:19-30`,
`readium/ReadiumNavigatorHost.kt:186`

- **Ordering.** `textBearingLocator()` runs on the composition's main dispatcher, after `openEpub`, while the old
  navigator is still attached.
  - `firstVisibleElementLocator()` returns `cssSelector` and `text.highlight`, with the href of `resourcePager.currentItem`.
  - `merge` refuses a blank text or another resource.
  - Nothing suspends between setting `reopenLocator` and `value = result`. The factory
    (`remember(publication, initialLocator, fontDeclarations)`) takes it once.
- **Readium's handling.** In the shipped JS, `scrollToLocator` → `rangeFromLocator`:
  - takes `document.querySelector(cssSelector) || document.body` as the root;
  - anchors `text.highlight` in that root;
  - scrolls to the range's `getBoundingClientRect()`.
- **Repeated paragraphs.** These land correctly. The selector picks the exact element, and the note-hide edits are a
  `<style>` before `</head>` plus one attribute on the trailing aside. Both are string inserts, so element indices are
  unchanged and the selector resolves to the same element in both layouts.
- **Turning the hide off.** With the note becoming visible, the first visible element on a hidden-note page is always
  chapter text, so the reader lands on that paragraph. That fixes the round-1 scenario (page 12/16 → 15/20).
- **The P3-1 change.** The token no longer flips on reveal or relock (`ReaderEndState.hidesTrailingEndNotes`). Round-1
  scenario 2 is gone.
- **Saved data.** The text-bearing locator is the new navigator's initial `currentLocator`, so the host's `collect`
  saves it. Readium's `notifyCurrentLocation` replaces it with a text-less one as soon as `loadLocator` finishes
  (`onProgressionChanged`), so on disk it lasts ~100 ms. That is shorter than the note's "until the next page change",
  and harmless.
  - It uses Readium's own JSON shape (`text`, plus `cssSelector` flattened into `locations`), which iOS's Readium
    already reads.
  - Percentage and position are the old navigator's values for that moment.
  - READ-12: `onProgress` sees one extra changed `locatorJson`, so it makes one extra `noteReadingActivity` at the same
    instant. That has no effect on timing.

### P3-1: owner decision, documented

The reflow is gone. The tab and card still go after a background, which the note states. See N2 for what the decision
costs.

### P3-3, publications leaked: FIXED (CONFIRMED), with residual races listed under Caveats

- **When the old publication closes.** `ReplacedPublications.shown` runs in `DisposableEffect(publication)`. Compose
  dispatches forgotten observers before remembered ones in one apply, so the old host's `onDispose` has already removed
  the fragment with `commitNowAllowingStateLoss`. That runs `onDetach` → `WebView.destroy()` before the old publication
  is closed.
- **Speech.** It defers while `PLAYING` or `PAUSED` and closes on the next status outside those. Every route that can
  resume a held source (`resume`, MediaSession `onPlay`) requires `PAUSED`. Routes that start a fresh source
  (`startReading`, `endSeeking`, skip) build it from the current publication.
- **Leaving the reader.** `closeAll` is remembered at `ReaderScreen.kt:308`, before the speech controller's
  `DisposableEffect` (`:382`), so it is forgotten after `shutdown()`.
- **Readers of a closed publication fail soft.** Speech's `nextParagraph`, `StringSearchService.next` and
  `loadEndNote` all catch `Exception`. That matters because `FileZipContainer.read` only catches
  `ZipException`/`IOException`, and a closed `ZipFile` throws `IllegalStateException`.

### P3-4, swipe with a selection: FIXED

- **Counting.** `onCreateActionMode` (when created) adds one and `onDestroyActionMode` takes one away, floored at 0.
  The swipe is not tracked when a down arrives with a menu up.
- **Clearing a selection** destroys the floating mode, so the next swipe works.
- **A reopen with a menu up.** It should end through Chromium's detach and `finish()` (**PLAUSIBLE**, not run).
- **Stuck counter.** See N4 for the one path I found.

### P3-5, tests that stayed green with the wiring broken: FIXED as claimed

- `ReaderEndNoteKeyTest` uses real `Url`/`Link` and covers encodings, `..`, a query, a fragment, a leading slash and
  the same-name-in-another-folder case.
- `ReaderReopenLocatorTest`, `ReplacedPublicationsTest`, the `showsTab`/`presentedOnScreen` tests and
  `ReaderEndSwipeContainerTest` exist.
- Still gaps, as the note says: the flag reaching the opener, and the reopen end to end.

### P3-6, setting test teardown: FIXED

`ReaderCardAtChapterEndsSettingTest.kt:56-59` does `cancelAndJoin` before deleting the folder.

### P3-2: unchanged, as recorded

## New findings

### N1 (P3): turning the hide **on** while an end note is on screen reopens at the chapter's first page

`readium/ReaderBookReopen.kt:19-30`, `ReaderScreen.kt:427-429`

- **Mechanism.**
  1. The old layout shows the note.
  2. The page's first visible block is inside the note. That happens when the note starts the page or runs over from
     the page before, for example a last page that is all author's note.
  3. `findFirstVisibleLocator` (`et(document.body)`) returns a `<p>` inside the note. A multi-column element whose
     fragments all lie on earlier pages has `rect.right <= 0`, so the chapter text is skipped as not visible.
  4. The new layout hides that note. `querySelector` still finds the `display: none` element, and the text anchor still
     matches.
  5. The range's `getBoundingClientRect()` is all zeros, so `scrollToRect` sets `scrollLeft = snap(0 + scrollX)`, which
     is 0 on a fresh load (`scrollTop = 0` in scroll mode). It returns `true`, so `loadLocator` never reaches the
     progression fallback.
- **Failure scenario.** The reader is on the last page of a chapter whose end note fills it, card setting off, and
  turns "Card at chapter ends" on. The same happens on any other change that makes the hide true: Hide Mature turned
  off for a mature work, the work's rating changing, or the setting arriving by sync from the iPhone. The book reopens
  on that chapter's page 1 instead of its last page, perhaps twenty pages back. Round-1 code landed near the end in this
  direction.
- **Severity.** P3. Nothing unread is skipped, but it contradicts the note's "may land up to one page back, never ahead".
- **Related cases, same root.** The first visible element is the deepest block that is the first visible child at each
  level, and its `textContent` is the whole element. A paragraph spanning several pages (long fanfic paragraphs at large
  type) lands on the paragraph's first page. A chapter whose text sits in one block with only `<br>` breaks, or straight
  in `<body>`, lands on the chapter's first page every time. Imported EPUBs do this more than AO3's own, since AO3 wraps
  text in `<p>`.
- **Fix.**
  - Use the text-bearing locator only when the reopen makes the page longer (hide going true → false). That is the
    direction where progression skips unread text.
  - When the hide goes false → true, keep the live progression. It can only land earlier, by the note's share.
  - The direction is known in `ReaderScreen` (old flag vs new flag).
  - Optionally also refuse a highlight longer than a few thousand characters.

### N2 (P3, owner call): with Hide Mature on, a revealed mature work now shows each end note twice

`ReaderEndState.kt:184-185`

- **Mechanism.** The hide ignores reveals, so a work Hide Mature would cover keeps its notes on the page even while
  revealed. Meanwhile `allowsEndCard` (with reveals) shows the card, and `rememberChapterEndNote` puts the same note in
  it.
- **Failure scenario.** A Hide Mature user reveals and reads a Mature work. Every chapter end shows the note on the last
  page, then again in the card one swipe later. iOS shows it once, in the card.
- **Privacy.** This holds and matches iOS. When the work is not revealed, iOS also leaves the notes on the page
  (`hidesTrailingEndNote = chapterCards && allowsEndCard`), and the card and tab stay gated. The notes are page content
  like the rest of the chapter, so nothing new is exposed.
- **Status.** This is the documented price of avoiding the reflow. It belongs in the owner's decision list rather than
  being fixed blind.

### N3 (P3): Android and iOS now render some chapters differently, so a synced position there restores by the wrong fraction

`ReaderChapterEndFacts.kt:43-57` vs iOS `ReaderChapterEndFacts.swift:19-31`

- **Mechanism.** Take a listed chapter file followed by an unlisted file, then the next chapter.
  - Android no longer hides the listed file's note; it ends the chapter after the unlisted file.
  - iOS still hides the listed file's note.
  - `readiumLocator` travels in backups and sync (`backup/BackupMappers.kt:198, 347`) with progression only.
- **Failure scenario.** In such a file, a position saved on one platform opens on the other displaced by the note's
  share of the file: later on iOS (shorter layout read with Android's fraction), earlier on Android.
- **Scope.**
  - Only for imported EPUBs, or AO3 chapters split by size whose listed part has a note. The split case is unlikely,
    since AO3's note sits in the last part.
  - It goes away when iOS takes possible-iOS-bug 1.
  - Worth one line in the note's "Saved positions across layouts".

### N4 (P3, PLAUSIBLE): the selection counter can stick at 1 on the action-mode fallback path

`readium/ReaderSelectionContainer.kt:33-38`

- **Mechanism.** Suppose `super.startActionModeForChild(originalView, wrapped, type)` throws after the framework has
  called the wrapped `onCreateActionMode`, which counts +1. The catch then retries with the unwrapped callback. The
  wrapped mode is never destroyed through the wrapper, so `selectionMenus` stays at 1.
- **Result.** `selectionActive` is true for the life of that container, so the forward end swipe never opens the card
  again in this reader session. The tab, edge taps and keys still work.
- **Caveat.** I don't know which devices hit that catch. Counting only after `super` returns non-null, or resetting
  the count when the fallback runs, would close it.

## Checked and holds (new code)

- **New API callers.**
  - `wrapReaderSelectionActionMode` and `ReaderSelectionActionModeCallback` take a defaulted `onSelectionMenu`, so
    existing test callers are unchanged.
  - `hiddenNoteSpineIndices` keeps its signature.
  - `ReaderSectionBuilder.hrefKey` is no longer used by the opener. Reader section matching still uses it, unchanged.
  - `textBearingLocator`, `takeReopenLocator` and `ReplacedPublications` have one caller each.
- **`resourceKey`.** It keys the transform on the decoded, normalized, whole path, for both the reading-order link and
  the container's requested URL, as iOS `normalizedResourceKey` does. Dropping the old lowercase match is safe: Readium
  could not find an entry whose case differs anyway.
- **The hide flag.** It keys only on the Boolean. Kudos or bookmark updates to `state.work` don't reopen the book.
- **A reopen cancelled during `textBearingLocator`'s JS call.** It leaves `reopenLocator` unset (it is assigned after
  the call). Its publication is not closed, as the note admits.

## Caveats

- Not run. The zero-rect behaviour in N1 is read from the shipped JS (`M`, `S`, `et`, `rt`, `nt`), not observed.
- After `Publication.close()`, `FileZipContainer` closes the `ZipFile` on `GlobalScope`/IO. A Chromium IO-thread read
  of the destroyed WebView's response stream racing that close would surface `IllegalStateException` through the
  WebResourceResponse stream. I did not trace whether Readium's input stream wraps it. The window is the
  milliseconds between `WebView.destroy()` and the async close.
- If the TTS engine's status is mirrored to something other than `PLAYING`/`PAUSED` mid-session (an engine switch),
  the held publication closes. A later resume of that same source then reads nothing and stops. Its reads fail soft
  (caught), so there is no crash.
- Readium's `firstVisibleElementLocator` is `@ExperimentalReadiumApi`. A Readium bump should re-check the JS
  (`findFirstVisibleLocator`, `rangeFromLocator`).
