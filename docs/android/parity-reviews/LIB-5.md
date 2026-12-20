# LIB-5: Queue membership state (New / In line / Waiting / Finished), Sort into line, Sort New

Branch `claude/android-parity-lib-5`, cut from `claude/android-parity-wave2` (78e647b8).

## What changed and why

DATA-4 (Room 19) already stores, merges and round-trips the membership `stateRaw` (default
`inLine`), `stateWasRecorded` and the three origin columns. Android never wrote or read them: every
work entered In line, the queue page was one list, and Home's up next ignored state. This package
builds the behaviour on those columns. **No schema change** (still 19).

iOS files followed: `Models/Models.swift` (`ReadingQueueMembership`, `ReadingQueueMembershipState`,
`ReadingQueueMembershipOrigin`), `Features/Library/ReadingQueueSections.swift`,
`ReadingQueueBrowser.swift` (sections, New banner, Waiting/Finished headers, `queueMenu`, swipes,
`moveWork`, `sortAllIntoLine`, `bulkRemove`), `ReadingQueuePageParts.swift` (banner copy,
`finishedSectionCount`, `minutesLeft`, `readingTimeEstimate`), `QueueSortNewView.swift`,
`Services/QueueSortNew.swift`, `Services/ReadingQueueService.swift` (`add`, `sortIntoLine`,
`reorderInLine`, `moveOffsets`, `backfillKnownChapterCount`, `refusedSmartMembership`),
`Services/ReadingQueueMembershipBatch.swift` (`append`, `move`, `prepareBulkMove`),
`Features/Library/ReadingQueues.swift` (`AddToQueueView.entryState`),
`Services/WorkActionUndo.swift` (`removeFromQueue`, `undoQueueRemoval`, `queueRemovalMessage`),
`WorkCardActions.swift` (`QueueItemMenuActions`), `Features/Home/HomeView.swift`
(`HomeQueueRow.resolveState`).

- **Sections (new `library/ReadingQueueSections.kt`).** `ReadingQueueSectionKind` (New, In line,
  Waiting with the board caption, Finished), `partition` with the lead unfinished In line work as
  Up next, `section(stateRaw, work)` with iOS's precedence (Finished = finished and complete;
  Waiting = `isCaughtUpOnWIP`, ported as `SavedWork.isCaughtUpOnWip`; In line = sorted, or a New WIP
  that came back from Waiting; otherwise New), `hasNewChapter`, section-aware `upNext`, banner copy
  ("New, not sorted yet", "Added today", "Added from Find More", "N works waiting to sort"),
  `finishedSectionCount`, `moveTarget` (iOS `moveOffsets`), `moveStepAvailability`,
  `reorderTargets`, `minutesLeft`, `readingTimeEstimate`, and Home's empty label.
- **State writes (`ReadingQueueRepository`).**
  - `addWork(..., state, origin)`: a single add is In line, a bulk add or the picker New
    (`stateWasRecorded` true for anything but In line, as iOS's initializer). A repeat add never
    demotes; a smart queue stores no row (`refusedSmartMembership`); the work's
    `knownChapterCount` starts at its posted count (`backfillKnownChapterCount`).
  - `sortIntoLine(queueId, membershipIds)`: New → In line at the end of the order, recorded
    (`stateWasRecorded = true`) and stamped (`lastModifiedAt`, queue `lastMembershipChangedAt`) so
    sync and backup carry the sort.
  - `reorderInLine`: a permutation of the In line works takes In line's own slots; New, Waiting and
    Finished keep theirs.
  - `moveWorks`: state and origin travel unless the caller names them (the bulk "Move to" enters
    works as New, by hand, as iOS `prepareBulkMove`).
  - `createQueue`: works copied from Saved for Later keep their state and origin, in its order;
    works picked in the sheet enter as New, by hand.
  - `addToSavedForLater(..., state, origin)`: one work from a menu is In line, by hand; bulk saves
    pass New. `preserveSeries` enters works as New, by hand.
  - `removeWorksWithUndo` / `undoQueueRemoval`: iOS `WorkActionUndo.removeFromQueue` snapshots, so
    the queue page's Undo toast (SHELL-3's `ActionToastCenter`) puts each membership back under its
    own id with its state, order, note and origin, and retracts its tombstone.
- **Callers.** Bulk paths now pass New + manual origin: Library bulk Save for Later and Add to
  Queue, queue/collection selection bar (Save for Later, Move to, Add to Queue), Home bulk bar,
  Search/Browse remote bulk save and bulk Add to Queue, the queue page's Add Works sheet.
  `QueueMembershipDialog` takes `entryState` (iOS `AddToQueueView.entryState`): In line from a
  work's own menu, New from the bulk pickers. Single paths record a manual origin.
- **Queue page (`QueuePageScreen.kt`, new `QueueSectionHeaders.kt`).** New (iOS triage banner:
  count badge, title, subtitle, filled Sort pill that opens Sort New, "Sort into line" under it,
  long-press and TalkBack action "Sort all into line"), Up next, "In line", "Waiting" with its
  caption, "Finished" as a collapsed disclosure (Select All opens it). Rows carry the "New chapter"
  marker and "From <label>" line. Reorder and the Move actions act on In line only, through
  `reorderInLine`. The row menu gains Sort into line (New) and Move Up / Move Down (In line); the
  leading swipe is Sort into line (New) or Read Next (In line); a New row has the TalkBack action
  "Sort into line"; an In line row says "Position N". Remove (one or a selection) shows the Undo toast.
- **Sort New (new `QueueSortNew.kt`, `QueueSortNewScreen.kt`).** Port of `QueueSortSession`,
  `QueueSortSwipe` (110 threshold, 1.5× horizontal intent), `QueueSortRecord` and the apply / undo
  engine: Keep sorts into line, Later leaves New, Drop removes (a queue-only work goes to Recently
  Deleted). Undo walks back to the start of the session, passes over steps on hidden works, refuses
  when the membership was changed (Keep: state/recorded/order; Drop: the work rejoined the queue,
  a tombstone not written by this Drop, a later delete), and restores exactly what the step
  changed. The screen is full screen over the page: Close, "Sort New" over "3 of 7 · Queue", Undo;
  the segmented progress bar (one bar past 30); the card with the work, its footer ("About 35 min to
  read · found by …") and the peeking next card; "Swipe left to drop, right to keep"; Drop / Later /
  Keep round buttons (full-width rows at large text); "All sorted" with "N kept · N left for later
  · N dropped"; TalkBack actions Keep in queue / Decide later / Drop from queue / Undo and iOS's
  spoken announcements.
- **Home (`HomeQueueCard.kt`, `HomeScreen.kt`).** `HomeQueuePreview` carries each row's memberships;
  up next is the lead of In line (never New or Waiting), the cover stack is up next then In line,
  and a row with no up next says "N new to sort", "Waiting for new chapters" or "All finished".

## Tests added

- `library/ReadingQueueSectionsTest.kt` (JVM): ReadingQueueSectionsTests
  (`existingMembershipDefaultsToInLineAndNoOrigin`,
  `derivedTransitionsBetweenInLineWaitingNewChapterAndFinished`,
  `newWIPReturningFromWaitingEvenWhenFinalChapterCompletesItEntersInLine`, the up-next half of
  `homeAndQueueCardUpNextIgnoresNewAndWaitingAndReorderKeepsTrailingSections`); QueueBoardCopyTests
  (`newSectionBannerAndFinishedDisclosureMatchSectionsBoard`,
  `newBannerDoesNotClaimFindMoreUnlessEveryWorkCameFromIt`); ReadingQueueTests `moveOffsets*`;
  Home's `resolveState` labels; QueueSortNewTests (`sessionCountsProgressSegmentsAndSubtitle`,
  `footerLineFollowsBoardCopy`, `swipeRequiresClearHorizontalIntent`,
  `voiceOverAnnouncementsDescribeActionAndHideConcealedTitles`).
- `library/QueueMembershipStateTest.kt` (Robolectric + Room): ReadingQueueSectionsTests
  (`singleAddStartsInLineWhileBulkAppendAndPickerStartNew`, the seed/toggle parts of
  `bulkRemoteSaveSeriesPreserveCreateQueueSeedAndToggleRecordExpectedStates`,
  `sortIntoLineMovesNewToEndOfInLineAndStampsSyncClock`, the reorder half of
  `homeAndQueueCard…ReorderKeepsTrailingSections`), `move` keeping state, smart-queue refusal,
  chapter baseline; QueueSortNewTests (`keepMovesToEndOfInLineAndUndoRestoresStateOrderAndOrigin`,
  `undoKeepRefusesWhenMembershipWasReorderedSinceKeep`, `laterLeavesWorkInNewAndUndoStepsBack`,
  `dropOfALibraryWorkKeepsItInTheLibraryAndUndoRestoresTheMembership`,
  `dropOfAQueueOnlyWorkSendsItToRecentlyDeletedAndUndoRestoresWorkAndPreservedAt`, the re-add half
  of `undoAfterExternalRemovalOrReAdd…`, `aWorkThatLeftTheQueueMidSessionIsSkipped` /
  `membershipMovedOutOfNewIsSkipped…`, `hideMatureVisibilitySkipsHiddenWorksAndAllowsUndoOnceRevealed`,
  `applyRejectsMismatchedExpectedWorkOrMembershipID`,
  `undoEveryDecisionBackToTheStartRestoresTheQueueExactly`).
- `library/QueueSectionsScreenTest.kt` (Robolectric Compose): the four sections with the Waiting
  caption and collapsed Finished; "Sort into line" under the banner; Sort opens Sort New, Keep, All
  sorted, Undo.
- Two older tests changed with the iOS rules (not the code): `HomeLowerSectionsComposeTest`'s
  "All finished" queue now holds a finished *and complete* work, because iOS
  `ReadingQueueFacts.section` keeps a finished WIP In line and `partition` makes it up next; the
  Sort New screen test checks the swipe hint by test tag and checks that TalkBack can't read it,
  because iOS's `swipeHint` is `.accessibilityHidden(true)`.
- Backup round-trip of state and origin was DATA-4's (`QueueAndSessionBackupTest`); sorting now
  writes `stateWasRecorded`, which that test already proves travels.
- Matrix rows: "Queues", "Backup round-trip".

## Decisions (and how to reverse)

1. **Queue-only leading swipes follow iOS** (Sort into line / Read Next) instead of Android's
   Download / Favorite on queue rows. Reverse: pass `leading = null` to `QueueWorkItem` in
   `QueuePageScreen` (falls back to `leadingSwipeActions`).
2. **Up next keeps Android's "Up Next" rule header and ledger row**, not iOS's Resume card; In line,
   Waiting and Finished use iOS's title3 headers. Reverse: swap `SectionRuleHeader("Up Next")` for
   `QueueSectionTitle`.
3. **Reorder stays off while Hide Mature hides a member** ("Show Mature to Reorder", as before),
   where iOS reorders around covered works with their slots kept. Reverse: drop `!hidesMature` from
   `canReorder` and port `reorder(preservingUnmovedSlots:)` into `reorderInLine`.
4. **No visual position number** on In line rows; the place is spoken ("Position N"). Reverse: draw
   `positions[work.id]` in `QueueLedgerCard`.
5. **Undo toast only for removals.** iOS shows a toast for a queue removal, not for Sort into line
   or the Move actions; Sort New has its own toolbar Undo, as iOS. Reverse: call
   `toasts?.showUndo` in `sortAllIntoLine`.
6. **Single adds record a manual origin** (iOS `toggleSavedForLater`, `AddToQueueView`), so
   `addToSavedForLater` now defaults to `QueueMembershipOrigin.manual`; `addWork` keeps no origin by
   default (iOS `add`). Reverse: default `origin = null` in `addToSavedForLater`.
7. **Chapter baseline on add** (`backfillKnownChapterCount`) is new on Android, as iOS's `add`
   does; it is what lets a WIP read to the end be Waiting rather than In line. Reverse: remove the
   call in `addWork`.
8. **Sort New's card opens nothing** (iOS opens Work Details inside the cover with tag/author taps
   off). Reverse: pass an `onOpenWork` into `QueueSortNewScreen` and push Work Details.
9. **Sort New Undo without iOS's `SyncDeletionWitness`**: Android has no such mark, so a peer
   delete that arrives by sync and is then folded into this device's own tombstone is caught only by
   the tombstone identity checks. Reverse/extend: add a witness counter to the merge.
10. **Undo toast restores from snapshots taken by the repository**, not by the page, so a removal
    from the selection bar and from a row menu share one path. Reverse: inline `removeWork`.
11. **Sort New's swipe hint carries a test tag** inside its cleared semantics (as
    `SettingsAccountRestoringTag` does), so tests can find it while TalkBack still skips it.
    Reverse: drop `testTag` from `SwipeHint` and the tag assertion in `QueueSectionsScreenTest`.

## Possible iOS bugs (not fixed)

None confirmed. Two things worth a look:

- `ReadingQueueFacts.section` sends a work to Finished only when it is finished *and* complete,
  and `isCaughtUpOnWIP` needs it unfinished, so a WIP the reader marked finished stays In line
  for good. `partition` then falls back to the first In line work when none is unfinished, so
  Home's queue row and the queue page show that finished WIP as up next (Start/Resume) instead
  of "All finished". Ported as is.
- `AddToQueueView(works:)` enters even a one-work selection as New (the bulk initializer),
  while the same work from its own menu enters In line. Ported as is.

## Not checked here (device-only)

- Sort New swipe gestures, the fly-out and the tilt, with and without "Remove animations"; with
  TalkBack the card's actions rotor (iOS `SortIntoLineAccessibilityModifier`, Keep/Later/Drop/Undo).
- The sectioned queue page in the four themes and at 200 % font (banner stacking, Finished row).
- Round-trip a backup with iOS after sorting on Android: the work stays In line on iOS (state recorded).
- Home's queue rows naming "N new to sort" and "Waiting for new chapters".

## CI

- Run 50585299543 (7740cd32, first builder): three LIB-5 failures, each a test that did not
  match iOS, not the code: the New banner's title and "Added today" are cleared into one
  button ("Sort 1 new work", subtitle as its value) as iOS `newSectionHeader` does; Sort New's
  swipe hint is hidden from TalkBack as iOS's is `.accessibilityHidden(true)`; Home's
  "All finished" queue held a finished WIP, which iOS keeps In line as up next. Fixed in
  b6d47c76 and 6bb31a08 (tests only, plus a test tag on the hint).
- Final run **50612150267** on 6bb31a08: the Kokoro variant job passed (5222 tests). The main
  "Build and unit tests" job failed on three attempts, each time on one different test from the
  known-flaky list and nothing else: CoverArtBackupTest (attempt 1), CommentsViewModelDraftTest
  (attempt 2), ActionParityFormsTest `queuePickerTogglesAllMembersAndCreatesWithoutClosing`
  (attempt 3; a 15 s wait on the remove-from-all toggle, a path LIB-5 did not change, and it
  passed in attempts 1 and 2 and in the Kokoro job). Every LIB-5 test passed in every attempt.
  Rerunning stopped after three flaky-only attempts.

## After the combine

The combined wave 2 run 50619591712 failed `QueueSectionsScreenTest.sortOpensSortNewAndKeepSortsTheWork`
once: the swipe hint's tag was not found straight after the subtitle appeared. The test now waits
up to 5 s for the hint before checking it; what it checks is unchanged.
