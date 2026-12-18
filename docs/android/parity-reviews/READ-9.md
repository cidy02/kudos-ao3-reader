# READ-9: End-of-chapter and end-of-work cards

Branch `claude/android-parity-read-9`, cut from `claude/android-parity-wave2` at 46b2d918.

## What changed

Both cards live in the reader's bottom chrome, in the position card's place, and show
only while the chrome is up. They are drawn over the page, so the page never reflows and
no saved position or progression moves. The audit allows this in place of iOS's HTML
injection.

New files (all under `android/app/src/main/java/io/github/cidy02/kudos/reader/`):

- `ReaderChapterEndFacts.kt`: port of iOS `ReaderChapterEndFacts`. It covers which chapter
  end gets a card (a story chapter with another chapter after it), the heading, the next
  chapter's title and time estimate, the footer, the latest-chapter line, `isCopyBehind`,
  the stored per-chapter word counts, and end-note extraction (the AO3 end-notes block, or a
  converted work's trailing `aside.author-note`, with a 2 MB parse cap).
- `ReaderEndOfWorkFacts.kt`: port of iOS `ReaderEndOfWorkFacts` (heading, duration and
  subtitle with "over N evenings", 4:00-to-4:00 reading days in each sitting's own offset,
  the read-time estimate, the next-work meta line, `nextWorkInQueue` and `findUpNext`) and of
  `ReaderEndCopy`.
- `ReaderEndCard.kt`: the end-of-work card ("The End", "You're caught up" or "End of this
  copy"; title; latest-chapter line for a work in progress; "Read in … over N evenings ·
  moved to Finished"). Actions: Subscribe as the main button for a work in progress
  (otherwise Give Kudos), a row of Kudos or Subscribed, Comment and Bookmark, the subscribe
  note, and "Up next in <queue>" with Start. It is built on SHELL-2 parts (`KudosButton`,
  `subjectControlShape`, `SubjectMetrics.cardShape`, `KudosType`, `LocalKudosTokens`,
  `HomeStatusTray`).
- `ReaderChapterEndCard.kt`: the chapter-end card. It has the heading rule, the author's
  end note cut to four lines with More/Less, the filled next-chapter button with its time
  estimate, "Comment on Ch N", Kudos, and the footer.
- `ReaderEndChrome.kt`: decides which card the current viewport gets. The end of the work
  wins over the end of its last chapter.
- `ReaderChapterEndNote.kt`: reads the chapter's own spine item off the main thread, finds
  its end note, and caches the result per spine item.

Changed:

- `EndOfWorkActions.kt`: `endingSpineIndex(viewport)` is the chapter trigger. It uses iOS's
  `chapterEndTolerance` (0.0005) in scrolled mode. `isAtEndOfPublication`, which drives
  auto-finish, keeps its exact rule unchanged.
- `ReadingLogService.kt`: `endOfWorkLog(workId)` totals the work's stored sittings plus the
  open one. The open sitting's day counts only once it reaches the 15 s minimum the log
  would keep (iOS `readingLog` / `readingDayCount` / `openSittingReadingDay`). It only reads.
- `ReaderViewModel.kt`: on the rising edge of the publication's end it reads the log and Up
  next once, queued behind the session steps. It also gains the end card's Subscribe, the AO3
  bookmark composer and save, and the per-session caches. New constructor parameters all
  have defaults: `readingQueueRepository`, `privacyReveal`, `postingPseudStore`.
- `ReaderUiState.kt`: `ReaderEndCardState`, `ReaderBookmarkComposer` (transient, never
  stored or backed up).
- `ReaderScreen.kt`: the bottom-chrome swap, the end card's page-colour backdrop, the
  bookmark form over the reader, and the `onOpenWork` parameter.
- `WorkDetailForms.kt`: `WorkDetailBookmarkForm` takes `registerShellChrome`. It defaults
  to true, so Work Detail is unchanged. The reader passes false because it has no shell row.
- `AppNavHost.kt`: passes the queue repository, privacy reveals and posting pseud store to
  the reader. Start pushes a reader for the next work.

READ-4 is kept as it was. The Read Aloud mini player still shows while speech plays or is
paused, and it sits under the end card when both show (iOS keeps Read Aloud's bar under the
end card's stack). The position card's progress row is hidden only while an end card
replaces it.

Nothing contacts AO3 when a card appears. Subscribe sends one write on a tap. Bookmark reads
the work page once, only when this session's states are unknown, and posts only on Save.

## iOS files followed

`ReaderChapterEndFacts.swift`, `ReaderChapterEndCard.swift`, `ReaderChapterEndHTML.swift`
(which values the injected card shows), `ReaderEndCard.swift`, `ReaderEndOfWorkFacts.swift`,
`ReaderBoardPresentation.swift` (`ReaderEndCopy`), `ReadiumReaderCompletion.swift`
(`endingSpineIndex`, `chapterEndTolerance`), `ReadingLogService.swift`
(`currentTotalDuration`, `openSittingReadingDay`), `ReadiumReaderView.swift` (end card
placement, log read on arrival, Up next, Subscribe and bookmark wiring) and
`AO3WorkActionsModel` (per-session known states). Not ported, because the HTML approach was
not used: `ReaderChapterEndProgress.swift` and `ReaderChapterEndStylesheet.swift`.

## Tests added (`android/app/src/test/java/io/github/cidy02/kudos/reader/`)

- `ReaderChapterEndFactsTest`: mirrors iOS `ReaderChapterEndFactsTests` case by case, plus
  `ReaderBoardCopyTests.endCardCopyAndChapterEndStylesheetMatchBoards` (the copy half),
  `ReaderChapterEndViewportTests` (trigger and tolerance, against the Android viewport) and
  the card choice.
- `ReaderEndOfWorkFactsTest`: mirrors the pure cases of iOS `ReaderEndOfWorkTests` (heading,
  auto-finish rule, duration, subtitle and evenings, reading days, estimates, meta,
  `nextWorkInQueue` in all six cases) and adds `findUpNext` ordering.
- `ReaderEndOfWorkLogTest`: mirrors `theEndCardSaysOverTwoEveningsFromTheReadingLog`,
  `eveningsAreHabitsReadingDays` and `theOpenSittingCountsOnceTheReadingLogWouldKeepIt`
  through `ReadingLogService` with a fake clock.
- `ReaderEndCardActionsTest`: runs the real view model and write repository against
  `FakeAuthenticatedClient` and the invented work-page fixtures. It covers Subscribe (one
  POST, then known; another session generation forgets it, as in iOS
  `switchingAccountsNeverInheritsASubscribedAnswer`), the bookmark composer (filled from the
  page, no POST until Save, one read per session), a signed-out bookmark (nothing opens and no
  request is made), and Up next on reaching the end.
- `ReaderEndCardsTest`: Compose tests of both cards' copy and actions.

`ReaderChapterEndHTMLTests` were not ported because Android injects no HTML.

## Decisions, and how to reverse each

1. **Both cards use the bottom chrome, not HTML injection.** This keeps saved positions
   exact. To reverse, inject the card into the chapter resource and port
   `ReaderChapterEndProgress` so saved progression excludes the added height.
2. **Cards show only while the chrome is up**, like iOS's end card, which also never raises
   the chrome by itself. To reverse, set `showsEndCard` in `ReaderScreen` without
   `chromeVisible`.
3. **Hidden while scrubbing or while the fan menu is open**, so the slider thumb never
   vanishes under a finger. To reverse, drop the `scrubOriginLocator` and `fanMenuOpen`
   checks.
4. **The next chapter's time comes only from the stored `chapterWordCountsJSON`.** Android
   rarely fills it, so the time is often missing. It is never estimated from file sizes.
   READ-12 or a word-count backfill would fill it.
5. **Up next is computed once on arrival at the end**, not live, using Android's queue order
   (`listWorks`, ties by `queuedAt` ascending). To make it live, recompute it in
   `onReachedPublicationEnd` from a flow.
6. **Subscribe and bookmark states are cached per reader view model and per AO3 session
   generation**, like iOS's per-reader `AO3WorkActionsModel`. Nothing is read when the card
   appears. An unknown Subscribe state subscribes on a tap (AO3 answers "already subscribed"
   when it is). To reverse, read `fetchWorkActionStates` when the card appears.
7. **The bookmark lookup holds the AO3 buttons** while it runs, so a second tap cannot start
   a second read. A failed lookup opens nothing and shows the reason in the reader's notice
   bar. There is no retry, as on iOS.
8. **The end card's Comment opens the fan menu's comments chapter** for the current
   position. The chapter card's Comment opens its own story chapter.
9. **Start pushes a new reader over the current one**, as iOS pushes `.reader(next)`. To
   replace it instead, pop before navigating in `AppNavHost`.
10. **The card surface is a traversal group with a pane title**, the closest Android match
    to iOS `.accessibilityElement(children: .contain)` with a label. A container content
    description would repeat the heading as an extra stop.
11. **For a work with no AO3 page, Bookmark toggles the page bookmark at the current
    position** ("Bookmark Page" / "Remove page bookmark"), as iOS does.

## Not done

- iOS `applyPublicationEnd` learns a work in progress's `knownChapterCount` at the end.
  Android's `finishAtPublicationEnd` only finishes complete works. Learning the count changes
  stored data, so it is left for a data-owning package.
- iOS's `privacy.allows(privacyTarget)` gate on the AO3 actions is not ported. Android has
  no matching per-target privacy setting in this area.
- The chapter-end card is never auto-shown with the chrome down. On iOS the injected HTML
  card is always on the page, so on Android a reader who keeps the chrome down sees no
  chapter card until they tap.

## Possible iOS issues (not fixed)

- `ReaderChapterEndCard.swift` is never instantiated. The live chapter card is the injected
  HTML (`ReaderChapterEndHTML`). Its doc comment still says it "sits in the reader's bottom
  chrome … it never moves the page or the saved position", which no longer describes iOS.
  The same comment says the button reads "Kudos given", while `ReaderEndCopy` and the
  boards say "Kudos Given".

## Device-only checks

- The end card appears on the last page in paged mode and at the bottom in scrolled mode.
  The chapter card appears on each chapter's last page, including a scrolled bottom that
  stops a fraction short.
- The saved position is unchanged after a card shows and hides. Reopening lands on the same
  page.
- At the largest font sizes and in landscape (screen height under 480 dp), the cards scroll
  inside their 260 dp cap. At ordinary heights the caps are 520 dp for the end card and
  420 dp for the chapter card.
- With Read Aloud playing at the end, the mini player stays below the card and its controls
  work.
- TalkBack announces the card's heading when it appears and reaches each button once.
- Start opens the next work, and Back returns to this one.
- Subscribe and Bookmark against a real AO3 session (tests use fakes only).

## CI

- Code commit 70157239, Android run 50228008845: "Build and unit tests" passed (build,
  lint and all unit tests, including the five new test classes). The "Kokoro v1.0 variant"
  job failed only in `Brief3ggParityTest` and `CollectionsChoice3heTest`, both while
  downloading the Robolectric jar from Maven Central (HTTP 429). That is an infrastructure
  failure on the known list, not a test result. The CI workflow run on the same commit
  passed.
- This note was committed afterwards with no code change. Its run is reported in the
  package hand-off.
- Local: `sh android/Scripts/check-invariants.sh` is OK. The pure facts tests
  (`ReaderChapterEndFactsTest`, `ReaderEndOfWorkFactsTest`, 31 tests) also passed in a
  JVM-only build.
