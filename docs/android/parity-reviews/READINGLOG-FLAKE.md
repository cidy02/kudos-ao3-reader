# READINGLOG-FLAKE: `readerViewModelRecordsLocatorActivityAndClampedListeningMode`

Branch `claude/android-parity-readinglog-flake`, cut from `claude/android-parity-wave0`.

## Symptom

`ReadingLogServiceTest.readerViewModelRecordsLocatorActivityAndClampedListeningMode` failed in most
`Build and unit tests` and `Kokoro v1.0 variant` jobs on `claude/android-parity-wave0` (runs
49620710056 and 49626066099, all attempts), with one of two errors:

- `AssertionError` (the 400 active seconds came out lower), or
- `TimeoutCancellationException` from the test's 5-second wait for the session row.

The same test passed on `claude/android-parity-merge` and on the package branches.

## Cause

The test, not production code. It set `Dispatchers.setMain(UnconfinedTestDispatcher())` and then
drove the reader with plain calls, moving its fake clock (`now`) between them:

```
vm.startReadingSession(); vm.onProgress(p0); advance(100); vm.onProgress(p1); advance(400)
vm.setListeningMode(2.0); vm.close()
```

`ReaderViewModel` runs every reading-log step through its session queue
(`enqueueSessionLifecycle`: each step joins the one before it). The first step,
`startReadingSession`, reads the work from Room (`repository.currentWork`), a suspend DAO call
that Room runs on its own executor. With an Unconfined Main the step then resumes on that Room
thread, and `ReadingLogService.startSession` reads the clock there, whenever the thread gets to
it. The test thread meanwhile never suspends between those lines, so it usually advanced the clock
before the queued steps read it:

- start read at +100 s: the visit counts 0 s of activity at the locator move and 300 s at close,
  so `activeSeconds` is 300, not 400 (the `AssertionError`);
- start read at +500 s (both clock steps already taken): the visit lasts 0 s, is under the 15 s
  minimum, and is never written, so the test's poll for a row runs out after 5 s (the
  `TimeoutCancellationException`).

Every later step (activity mark, listening mode, close) has the same race. A second, rarer race
came from the same Unconfined Main: after the `Reading` state appears, `load()` goes on, on a Room
thread, to start the annotation flow and the settings collector, and both rewrite `_state` with a
read-modify-write while the test thread's `onProgress` writes `liveProgress`. A lost
`liveProgress` makes the second location look like the first, so no activity is marked (300 s).

Whether the test thread or Room's thread wins depends on timing only: how warm the JIT is for the
locator encoding and view-model code, garbage collection, and CPU load. All unit tests run in one
test JVM, so what runs before this class changes those odds; wave0's suite has about 420 more
tests than the merge branch's (4,596 against 4,174 in CI), which is the most likely reason it lost
the race there most of the time. That part is inference: the race itself is in the code, and the
odds of losing it are not something the logs show. Nothing on wave0 changed the code under test: `ReaderViewModel` (only the kudos
generation lines), `ReaderRepository`, `ReadingLogService` and this test are as on the merge
branch.

### Ruled out

- Leaked `Dispatchers.setMain`: every test that sets Main resets it (`resetMain` in `@After` or a
  `finally`), including the wave0 additions; and this test sets its own Main anyway.
- Robolectric looper mode: no test overrides `@LooperMode`; the session queue does not use the
  main looper here.
- Shared DataStore or static state: the test builds its own in-memory Room database and an
  in-memory `DataStore`; the only static it touches (`ReaderLaunchRequest`) plays no part in the
  reading log.
- Production race: on a phone, Main is one thread, the queue keeps the steps in order, and the
  clock is the real one. A step reads `Instant.now()` when it runs, at most a few milliseconds
  after the reader called it (iOS passes `Date()` at the call). That delay is not a bug worth a
  change here; if one wanted exact iOS timing, the view model would read the clock when it queues
  a step and pass the instant to `ReadingLogService`.

## Fix

- The test sets Main to its own `runBlocking` event loop
  (`coroutineContext[ContinuationInterceptor]`), so every view-model coroutine runs on the test
  thread, as they run on the main thread on a phone, and Room's answers come back to it. State
  writes can no longer interleave with the test's own.
- `ReaderViewModel.awaitSessionLifecycleIdle()` (new, `internal`, test-only use) suspends until the
  tail of the session queue has finished, looping if a step queued another. The test waits for it
  (`settle()`, with a 5 s timeout) after each reader call and before each clock step, and after
  `close()`, then reads the row directly instead of polling for it.
- The test asserts what it did before (listen mode, rate clamped to 1.5, 400 active seconds) and
  two more facts that pin the clock order: the visit starts at the first clock value and lasts
  500 s.

To reverse: restore the test from wave0 and drop `awaitSessionLifecycleIdle`, which nothing else
calls.

## Evidence

Run 49641479690/49641479710 on c74bd95a (both jobs, 4,596 tests each): the test passed in both
jobs. Each job still failed on one known timing flake elsewhere (`CoverArtBackupTest` in the
Kokoro job, `SettingsSet1ParityTest` storage legend in the default job) and the default job's
`:app:packageRelease` failed with no message (tracked separately; DATA-2 adds `--stacktrace` to the
workflow to see why). One run is not proof of a fixed race: the wave 1 combine reruns it.
