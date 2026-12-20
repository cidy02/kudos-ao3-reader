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
