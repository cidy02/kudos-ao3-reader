# TEST-FLAKES: three Android unit tests that failed in CI only

Base: `claude/android-parity-wave2` at 78e647b8. Branch: `claude/android-parity-test-flakes`.
Only test code changed; no production code. In CI the unit tests run under Robolectric, about
5,200 of them, with a fresh test JVM every 150 classes, so timing differs a lot from a run of one
class.

## 1. `ActionParityFormsTest.queuePickerTogglesAllMembersAndCreatesWithoutClosing`

**Seen:** `ComposeTimeoutException: Condition still not satisfied after 15000 ms` at
`ActionParityFormsTest.kt:84`, the `await { queues.listWorks(queue.id).isEmpty() }` after the
**second** tap on "To read" (base runs 50579918602 attempt 1, both jobs). The first tap's wait
passed.

**Cause (test synchronisation, not production):** `QueueMembershipDialog` is busy from a tap
until the change *and the reload after it* finish: `change()` sets `working = true`, runs the
action, then `reload()` (Room reads for every queue), and only then `working = false`. While
`working` is true, `WorkDetailQueueForm` disables the field and the rows, and a row tap does
nothing (`if (!working && !preserving) onAdd(queue)`). The test waited only for the stored change
(`listWorks(...).size == 2`) and then `waitForIdle()`. The write lands before the reload, and the
reload's Room calls run on Room's executor, not on the main looper, so the Compose test rule's
idling does not wait for them. Under load the second tap reached the row while the reload was still
running, was dropped, and the wait after it timed out. The first tap had the same race: the rows
are drawn when `queues` is assigned, before the first reload has read the memberships and cleared
`working`.

Not a production bug: ignoring taps while the picker is busy is intended (the form shows itself
disabled), and on a phone the reload takes milliseconds.

**Fix:** a helper `awaitQueueFormIdle()` waits until the form's field is enabled
(`hasSetTextAction() and isEnabled()`), which happens only after `working` is cleared. The test
calls it before the first tap and after each stored change, asserts the row is enabled before each
tap, and now also checks the visible state: no "In this queue" check at first (only one of the two
works is in the queue), a check after the first tap, none after the second. Nothing the test
checked before was removed; the timeouts are unchanged.

## 2. `CommentsViewModelDraftTest.allCommentsChosenWhileChapterCommentsLoadIsNotReplacedByTheChapter`

**Seen:** `expected:<1> but was:<2>` at `CommentsViewModelDraftTest.kt:365`, the
`assertEquals(1, urls.size)` straight after `testDispatcher.scheduler.runCurrent()` (base run
50536671978 attempt 2).

**Cause (race in the test):** the view model runs on the `StandardTestDispatcher`, but
`AO3CommentRepository.parseThread` parses on `Dispatchers.Default`, a real thread. `runCurrent()`
keeps draining tasks scheduled at the current virtual time, including ones added while it runs.
The fake answered the thread read at once; when the parse finished on `Default` while
`runCurrent()` was still draining (for example the DataStore's own tasks on the same dispatcher),
the continuation was dispatched back and run in the same call, and asked for the chapter page:
two reads before the test had made its choice. Whether that happened depended only on thread
timing.

**Fix:** the test's fake client can hold its first answer until a `CompletableDeferred` completes
(`holdFirstGet`). The test now chooses "All comments" while the thread read is really still in
flight, then releases the answer, and checks as before that no chapter page is read. It also
checks the screen is still loading at the point of the choice. The same race was in the sibling
test `aPageChosenWhileChapterCommentsLoadIsNotOverwrittenByThem` (same setup, same
`runCurrent()` then `assertEquals(1, urls.size)`), which now uses the same gate. If the
production code stopped cancelling the Chapter Comments read on a choice, the released answer
would go on to read `/chapters/77` and both tests would fail, so they check no less than before.

## 3. `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`

**Seen:** `TimeoutCancellationException: Timed out waiting for 5000 ms` at
`CoverArtBackupTest.kt:720`, waiting for `settings.first { it.sync.hasPendingChanges }` after the
first cover edit (base runs 50536671978 attempt 1 and 50579918602 attempt 1, Kokoro job).

**Not changed.** The chain is: `DatabaseChangeTracker.start()` adds a Room
`InvalidationTracker.Observer`; the cover edit's transaction ends; Room refreshes invalidations
asynchronously on its query executor and calls `onInvalidated`; the tracker launches
`updateSyncHasPendingChanges(true)` on `Dispatchers.IO`; DataStore writes it. Every step is off
the test's thread, so a timeout means one of them did not happen within 5 s. I could not find a
clear deterministic cause from the code in this repo. The likely candidates, none confirmed:

- Room 2.8's `addObserver` installs the observed tables' triggers asynchronously, so a write made
  straight after `start()` can commit before the trigger exists and is never recorded as an
  invalidation. I could not read Room 2.8.4's source here to confirm or rule this out.
- Room's invalidation refresh or `Dispatchers.IO` work starved by work left running by earlier
  test classes in the same JVM (the failure needs a long run; the class passes alone).

A fix that would hold under either: start the tracker, make a write the test is not checking,
wait until that write marks sync dirty (which proves the tracker is live), reset the flag, then
make the cover edit and wait as now. That changes the test's structure on a guess, so it is left
for a decision. Raising the 5 s timeout alone would not be a fix and was not done.

## Other failures seen on the base (not in scope)

- `RemoteWorkActionsTest.remoteQueueMenuSurvivesCreatingTheLocalRecordAndUsesTheSharedPicker`:
  `IllegalStateException: Cannot perform this operation because the connection pool has been
  closed` (base run 50536671978 attempt 2, Kokoro job), a database read after the test's teardown
  closed the database. The same test also taps "My queue" right after a stored change (line 173),
  the same busy-picker race as test 1.
- `ReaderFanMenuUiTest.readerShareTargetCallsTheWorkPageShareEntryPointWithoutOpeningTheWeb`
  (same run).

## CI evidence

Run 50583162111 on 0c55a762, two full attempts (four jobs):
- Attempt 1: both jobs passed.
- Attempt 2: "Build and unit tests" passed; the Kokoro job failed only on `CoverArtBackupTest`
  (test 3, not changed) and `OwnWorksScreenTest` (on the known flaky list).

`ActionParityFormsTest` and both `CommentsViewModelDraftTest` tests passed in all four jobs. For
comparison, branches cut from 78e647b8 without this fix failed `ActionParityFormsTest` in about
half of their runs that day (for example 50585062875 and 50612150267 attempt 3).

The first builder was stopped by a usage limit before recording this; the session that started it
filled in this section from the run's job results.

# Round 2 (A-047)

Base: `claude/android-parity-wave2` at 5d550d20. Branch: `claude/android-parity-test-flakes-2`.
Only test code changed (`android/app/src/test/`); no production code. Failure messages were read
from wave 2 runs 50725573789 and 50622764079 and from lane runs since 2026-12-19 (work-14,
write-8, lib-5).

## Two causes shared by several tests

Read from the library sources (Compose ui-test 1.11.3, Room 2.8.4), not guessed:

- **The v1 Compose rule runs a screen's coroutines on whatever thread resumes them.**
  `androidx.compose.ui.test.junit4.createComposeRule()` (v1) gives the composition an
  `UnconfinedTestDispatcher`. A `LaunchedEffect` or `rememberCoroutineScope` coroutine that awaits
  Room or does `withContext(Dispatchers.IO)` then goes on, and writes Compose state, on the Room
  or IO thread, not on Main; and the rule's `waitForIdle()` does not wait for that thread. On a
  phone the same coroutines run on Main. The v2 rule
  (`androidx.compose.ui.test.junit4.v2.createComposeRule`, a `StandardTestDispatcher`) brings them
  back to the main thread. 155 test files still use v1.
- **Room's default executor is shared by the whole test JVM.** A test database built without an
  executor runs its queries, transactions and invalidation refreshes on
  `ArchTaskExecutor.getIOThreadExecutor()`, one four-thread pool for the JVM, so for all 100
  classes of a fork, and the Compose rule does not wait for it. The new
  `testing/IdlingRoomExecutor` gives a test database its own threads and, registered with
  `compose.registerIdlingResource`, makes `waitForIdle()` (so every finder, action and
  `waitUntil` check) wait until no Room task is queued or running. Room still runs off the main
  thread, as on a phone.

A third, found while proving the fixes: **DataStore 1.2.1 serves a new value before it is on
disk.** `DataStoreImpl.writeData` updates its in-memory value inside
`FileStorageConnection.writeScope`, and the temp file is renamed into place only after that block
returns. A test that waits for the stored (or shown) value can therefore end, and its `@After`
delete the settings folder, while the rename is still to come; the write then fails with
`IOException: Unable to rename …/settings.preferences_pb.tmp` and the test fails
(`LibraryDashboardParityTest` in 50883237616 attempt 3, `CoverArtUiTest` in 50897331846). Every
test that deletes a DataStore's folder in `@After` has this race; the three touched here now
cancel and join the store's scope first.

Round 1's first guess for `CoverArtBackupTest` is ruled out: in Room 2.8.4
`InvalidationTracker.addObserver` installs the triggers synchronously
(`runBlockingUninterruptible { syncTriggers() }`).

## 1. `QueueSectionsScreenTest.sortOpensSortNewAndKeepSortsTheWork`

**Seen:** `ComposeTimeoutException: Condition still not satisfied after 5000 ms` at line 140, the
wait for the swipe hint, after "Sort New" and "1 of 1 · Summer" were found (wave 2 runs
50725573789 both attempts, 50619591712; work-14 50707802399 attempts 1 and 2, 50673063058). Always
that wait.

**Cause:** the hint is drawn once Sort New's `refresh()` has read the first card from Room. Under
the v1 rule that coroutine went on on a Room pool thread after its first query, setting `current`
and `loaded` and stepping the (not thread-safe) `QueueSortSession` there while the main thread
composed the dialog, and the 5 s wall-clock wait depended on the JVM-wide Room pool. I did not
pin down which of the two made the hint miss the 5 s.

**Fix:** the class uses the v2 rule and an `IdlingRoomExecutor` for its database (`@After` waits
for idle before closing it). The hint wait now prints the screen if it runs out. Checks and
timeouts unchanged.

## 2. `LibraryDashboardParityTest.editShelvesShowsButtonAndAllWorksCountsAndPersistsReorderAndLayout`

**Seen:** `The component with Text … 'Local Edition' is not displayed!` at line 348 (wave 2
50725573789 attempt 1 Kokoro job, 50579918602 attempt 2; write-8 50674198523). Exactly one node
matched and it was not on screen. The title shows as text only in a list row (in the grid and
carousel cards it is in the card's content description, as the grid tests here find them), so
the Imported shelf had already switched to List; its row was below the fold.

**Cause (test):** `performScrollToNode` on the "See All Imported" header scrolls the least it can,
so when the page was scrolled down before (the test scrolls to Edit Shelves at the bottom first)
the header ended at the bottom edge with its rows below it. Where the page stood after the dialog
depended on how the shelf edits behind it, each stored by its own coroutine, reached it.

**Fix:** after tapping List the test waits until the editor shows List selected (the editor draws
the stored arrangement), then after Done scrolls to the "Local Edition" row itself and asserts it
is displayed and lies under the Imported header. The stored arrangement checks are unchanged.
`@After` waits for the settings store before deleting its folder (the DataStore race above).

## 3. `CoverArtUiTest.appearancePageCoversSectionScalesTo200PercentInDarkAndAllThemes`

**Seen:** `Failed to assert … (ToggleableState = 'Off')`, node `ToggleableState = 'On'`, at line 166
(wave 2 50725573789 attempt 1).

**Cause (test), not state from an earlier test:** line 166 is the `assertIsOff()` straight after
the first tap; the `assertIsOn()` before the tap had passed, and each test gets its own settings
file. The test waited for the store to hold `false`, then asserted the switch at once; the switch
is drawn from the settings flow, which reaches the page a moment after the store has the value.
The sibling test `appearancePageShowsAndPersistsUseEmbeddedCoverArtSwitch` had the same race.

**Fix:** `awaitStoredAndShown(on)` waits for the stored value and then for the switch to show it,
before the same assertions, at all three places. `@After` waits for the settings store before
deleting its folder.

## 4. `RemoteWorkActionsTest.remoteQueueMenuSurvivesCreatingTheLocalRecordAndUsesTheSharedPicker`

**Seen:** `IllegalStateException: Cannot perform this operation because the connection pool has
been closed`, from `ReadingQueueRepository.isInSavedForLater` called by
`RemoteWorkActionFrame`'s `LaunchedEffect` (`WorkRowActions.kt:212`) (wave 2 50622764079 attempt
1; write-8 50704309153, 50642785125; work-14 50673063058).

**Cause (test):** once the queue add creates the local record, the row's effect reads Saved for
Later on Room's pool; `@After`'s `waitForIdle()` did not wait for it and closed the database under
it. The test also tapped "My queue" right after the stored change, the busy-picker race from round
1.

**Fix:** v2 rule and an `IdlingRoomExecutor`, so `@After`'s `waitForIdle()` covers the read; the
second tap first waits for the picker's field to be enabled and asserts the row is (as round 1's
`ActionParityFormsTest`). `@After` also waits for the settings store.

## 5. `OwnWorksScreenTest.aSavedBulkEditReadsTheListAgainFromAO3`

**Seen:** two ways: `IndexOutOfBoundsException: Index 2, size 2` in `LazyList` measure during the
`waitForIdle()` at line 180 (work-14 50707802399 attempt 1), and no "Edit 1" at line 181 (wave 2
50622764079 attempt 2; lib-5 50622733694).

**Cause (test environment):** after a save the page reloads: header, then (after
`withContext(Dispatchers.IO)` for the counts cache) the list, which `loadTab` first clears
(`works = null`), then the totals. Under the v1 rule everything after that `withContext` ran on
an IO thread: the list was cleared and refilled from it while the main thread measured the lazy
list (the measure read a new item provider mid-pass: the IndexOutOfBounds), and after
`waitForIdle()` had returned (no "Edit 1" yet, because the selected work was not in the list
yet). Not a production bug: on a phone `rememberCoroutineScope` resumes on Main.

**Fix:** v2 rule for the class; after a save the test also waits for the totals' request, the
reload's last step (it starts only after the list task has finished), in this test and in
`aWorkSavedFromItsRowReadsTheListAgainFromAO3`.

## 6. Others

- `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`: the
  devices' databases get their own Room executor (Room's invalidation refresh, which tells
  `DatabaseChangeTracker` about the edit, ran on the JVM-wide pool). Not confirmed as the cause:
  `DatabaseChangeTracker` itself launches on `Dispatchers.IO`, also JVM-wide, and changing that
  would need production code. A timeout now says whether Room's refresh had not run (rows still in
  `room_table_modification_log`) or the settings write had not happened.
- `SettingsSet1ParityTest.storageLegendUsesTheSameFootprintAndOnlyOpensAvailabilityOnTap`: **not
  fixed.** Its own Room executor did not help (it failed at the same wait in run 50877595945, Kokoro
  job), so that change was taken back. The wait now prints the screen when it runs out, and the
  next failures (50883237616 attempt 3 and 50903882942 attempt 1, main job) show the page still
  measuring after 5 s: "Kudos on this device" with its indeterminate progress bar and no total,
  although the test's own `scanner.measure()` of the same folder had just returned. So the page's
  `LocalDataFootprintScanner.measure()` (on `Dispatchers.IO`: two Room flows' `first()`, two DAO
  reads, four directory walks) took over 5 s or did not finish. Not found which step; a next round
  could time each step in a test double of the scanner. `SettingsA66ParityTest` (same page,
  15 s) is unchanged.

## CI evidence

Final test code: 4c440d61 (later commits are this note). Android workflow run 50903882942, two
full attempts on it (four jobs). Earlier runs on the branch, with all fixes but the DataStore wait
or with the Settings experiment, count for the tests they did not change.

| Run, attempt (commit) | Build and unit tests | Kokoro job |
| --- | --- | --- |
| 50877595945 a1 (4634fce0) | passed | failed: SettingsSet1 |
| 50883237616 a1 (e9a438a0) | passed | passed |
| 50883237616 a2 (e9a438a0) | passed | passed |
| 50883237616 a3 (e9a438a0) | failed: SettingsSet1 | failed: LibraryDashboard (DataStore rename) |
| 50897331846 a1 (46da7623) | failed: CoverArtUi (DataStore rename) | passed |
| **50903882942 a1 (4c440d61)** | failed: SettingsSet1 | passed |
| **50903882942 a2 (4c440d61)** | failed: Brief3caScreenTest | passed |

Per test (a job's test task runs every test even when one fails):

- `QueueSectionsScreenTest`: passed in all 14 jobs (4 of 4 on the final commit).
- `LibraryDashboardParityTest`: passed in 13 of 14; the failure (a3 of 50883237616) was the
  DataStore rename, fixed in 9f09a2d4; 4 of 4 on the final commit.
- `CoverArtUiTest`: passed in 13 of 14; the failure (50897331846) was the DataStore rename,
  fixed in 4c440d61; 4 of 4 on the final commit.
- `RemoteWorkActionsTest`: passed in all 14.
- `OwnWorksScreenTest`: passed in all 14.
- `CoverArtBackupTest`: passed in all 14 (cause not confirmed, see above).
- `SettingsSet1ParityTest`: failed in 3 of 14 (not fixed; the diagnostic shows the page still
  measuring). `SettingsA66ParityTest` (unchanged): passed in all 14.
- `Brief3caScreenTest.row47NonemptyAccountPageFilteredToZeroHasClearWhichOnlyChangesLocalFilters`
  (not touched, on the flaky list) failed once, a 30 s wait at line 467, as on the base in
  50725573789.

For comparison, without these fixes at least one of the five main tests of this round failed in
18 of the 32 jobs with a test failure that I read (wave 2 and lane runs, 2026-12-19 to 21).

## Not checked

- No local Android SDK: nothing was compiled or run outside CI.
- Why Sort New's hint missed the 5 s under the v1 rule (thread or pool): both are removed, but I
  did not show which one did it.
- `CoverArtBackupTest`: whether the own executor is what keeps it passing; its new message says
  which step failed if it fails again.
- The v1-rule and DataStore-teardown races remain in the many other tests that use them (155
  files on v1); only the classes above were changed.
