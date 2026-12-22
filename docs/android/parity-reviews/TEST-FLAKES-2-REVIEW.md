# Adversarial review: TEST-FLAKES round 2 (row A-047)

Branch `claude/android-parity-test-flakes-2` at 8233072d, diff `5d550d20..HEAD` (9 files, +419/-25), reviewed in a
detached worktree. I followed docs/ADVERSARIAL_REVIEW_TEMPLATE.md: I read the tree rather than the "Round 2" note,
tried to refute each claimed cause against the library sources, and checked every test the change touches. The
library sources read were Compose ui-test and ui-test-junit4 1.11.3 (the version that compose-bom 2026.06.00 in
`android/gradle/libs.versions.toml` pins), Room runtime 2.8.4 and DataStore core (the version the catalog pins is
1.2.1; the source jar I read carries no version string, see "Not checked"). Nothing was built or run, and no CI run
was opened.

## Verdict: LAND

No P1 or P2 defect. The fixes are test-only, no check was dropped or loosened, none is just a longer timeout, and
the three causes hold up against the library code. The P3 notes below can be follow-ups. One test on this round's
list, `SettingsSet1ParityTest.storageLegendUsesTheSameFootprintAndOnlyOpensAvailabilityOnTap`, is still flaky. The
builder says so and added only a diagnostic, so the row should not be closed as "all flakes fixed".

## Checks

### 1. Only test code changed: CONFIRMED
`git diff --stat 5d550d20 HEAD` touches 8 files under `android/app/src/test/` and
`docs/android/parity-reviews/TEST-FLAKES.md`. Nothing under `src/main`, no Gradle or CI file.

### 2. No test checks less; no timeout-only fix; nothing ignored: CONFIRMED
- No `@Ignore`, `assume`, deleted assertion or raised timeout. Every existing `waitUntil` keeps its limit.
- `QueueSectionsScreenTest`: same checks. The hint wait gets a message that prints the tree.
- `LibraryDashboardParityTest`: adds a wait for List to show as selected (`SegmentedButton(selected = …)` in
  `LibraryEditShelves.kt:267-268` gives the node `Selected` semantics, so the matcher can come true). It then scrolls
  to the "Local Edition" row and adds a bounds check that the row sits under the Imported header. The row is text
  only in list mode, so `reach(hasText("Local Edition"))` still proves the List layout. The stored-arrangement
  assertions are unchanged. On balance the test checks more.
- `CoverArtUiTest`: adds a wait for the switch's `ToggleableState` before the same `assertIsOff`/`assertIsOn`.
- `RemoteWorkActionsTest`: adds a wait for the picker's field to be enabled plus `assertIsEnabled()` on the row.
  `WorkDetailForms.kt:228-242` disables both the field and the rows while `working`, so the wait means what it says.
  The field is the only `hasSetTextAction()` node on that screen: line 186 finds it as a single node.
- `OwnWorksScreenTest`: also waits for the totals request. `reloadAfterWorksWrite`
  (`AuthorProfileScreen.kt:523-526`) runs `tabTask?.join()` before `loadOwnStats`, and `tabTask` sets `works`
  before it ends (lines 274-290). So a stats request after the save means the list has been replaced. The existing
  test at line 219 already asserts that the totals come last.
- `CoverArtBackupTest` and `SettingsSet1ParityTest`: diagnostics only (plus the executor in CoverArtBackup).

### 3. The claimed causes: CONFIRMED against the sources
- **v1 rule is unconfined.** `ComposeUiTest.android.kt:443` passes `useStandardTestDispatcherForComposition = false`
  for v1. `createDefaultTestDispatcher` then picks `UnconfinedTestDispatcher`. The v2 entry points
  (`junit4/v2/AndroidComposeTestRule.android.kt:129,168,208`) pass `true`. The recomposer's effect context
  (lines 591-601) wraps that dispatcher in the frame clock's interceptor, and the frame clock does not dispatch when
  the inner dispatcher does not need to. So `LaunchedEffect` and `rememberCoroutineScope` coroutines that come back
  from `withContext(Dispatchers.IO)` or a Room suspend call keep running on that IO or Room thread. In Robolectric,
  v2 runs them where the scheduler is advanced, through `runOnUiThread { scheduler.runCurrent() }` in
  `AbstractMainTestClock`, which is the main thread.
- **Room's shared default executor.** `RoomDatabase.android.kt:1677-1683`: with no executor set, both executors are
  `ArchTaskExecutor.getIOThreadExecutor()`. With only a query executor, the transaction executor is the same one.
  Room's coroutine scope is `queryExecutor.asCoroutineDispatcher()` (lines 273-281), and
  `refreshInvalidationAsync` (`InvalidationTracker.kt:384-399`) launches in that scope. So suspend DAO calls,
  transactions and invalidation refreshes all go through the executor that `onExecutor` installs.
- **DataStore serves a value before the rename.** `DataStoreImpl.writeData` (lines 363-380) calls
  `inMemoryCache.tryUpdate` inside `storageConnection.writeScope { … }`. `FileStorage.writeScope` (lines 105-128)
  calls `atomicMoveTo` only after that block returns, and throws the quoted "Unable to rename" `IOException` there.
- **Round 1's guess ruled out.** `InvalidationTracker.android.kt:250-255`: `addObserver` runs
  `runBlockingUninterruptible { implementation.syncTriggers() }`. That is synchronous, as the note says.
- Per-test causes for Sort New's hint, the Imported row below the fold and the CoverArtBackup timeout are
  PLAUSIBLE, not proven. The builder says the same.

### 4. `IdlingRoomExecutor`: CONFIRMED correct
- Counting: `pending` goes up before `pool.execute` and down in a `finally` after `command.run()`. It also goes down
  when the pool rejects the task, and the rejection is rethrown, which kotlinx's `asCoroutineDispatcher` expects: it
  cancels the job and falls back to IO. A coroutine that a Room task resumes is handed to the test scheduler inside
  `command.run()`, before the count goes down. So no point exists where both the Room executor and Compose read as
  idle while that resume is still owed. The same holds for Room's serial `TransactionExecutor`, which submits its
  next task inside the previous task's `finally`.
- Registration and unregistration: the resource goes into the rule environment's `IdlingResourceRegistry`. JUnit
  creates a new rule and a new executor for each test, so nothing carries over and no unregister is needed. Both
  registrations happen in `@Before`, which the rule wraps.
- Threads: the pool is fixed-size with daemon threads, created on first use. Every user shuts it down after
  `db.close()`, and the wait for that is capped at 5 s. `CoverArtBackupTest` closes every device through `use {}`.
- Can't hang forever: `RobolectricIdlingStrategy.runUntilIdle` gives up after Espresso's master idling timeout and
  throws `AppNotIdleException`, using this resource's `getDiagnosticMessageIfBusy`. The DataStore joins are capped
  at 5 s. See P3-2 for what happens to teardown when that timeout fires.

### 5. Moving to the v2 rule didn't change what the tests exercise: CONFIRMED
- Under v2, a coroutine started by a tap still runs before the next line of the test.
  `AndroidInputDispatcher.android.kt:1121` calls `testOwner.runCurrent()` after injecting input. So a check right
  after `performClick()` (for example `RemoteWorkActionsTest:170-174`, `OwnWorksScreenTest:172`) still sees the
  click's synchronous effects, as it did under v1.
- Every finder calls `waitForIdle` (`getRoots`, line 952), and v2's `waitForIdle` runs pending scheduler tasks
  (`ComposeIdlingResource` line 87). `delay` uses the scheduler's virtual time under both rules, so timing in
  effects does not change.
- None of the three moved classes uses `mainClock`, `autoAdvance = false` or `advanceTimeBy`.
- v2 puts the screens' coroutines on the main thread, which is closer to a phone (AndroidUiDispatcher) than v1 was.

### 6. Teardown waits on DataStore: CONFIRMED sound
- All three stores use a `Dispatchers.IO` scope (`LibraryDashboardParityTest:86`, `CoverArtUiTest:109`,
  `RemoteWorkActionsTest:56`). So `runBlocking { join() }` on the main thread does not stop the writer from
  finishing.
- The write runs in the store's scope: `SimpleActor.offer` does `scope.launch`. Joining the cancelled
  `SupervisorJob` therefore waits for the actor. The actor has no suspension point between the end of the write
  block and `atomicMoveTo`. So after `cancel()` the write is either stopped at a suspension point before the rename
  (no rename, no error) or runs through the rename. Either way, the rename is done before the folder is deleted.
- The failures came from a composition coroutine that was waiting on `updateData`. That coroutine is still alive in
  `@After`, because the rule wraps `@After`, and it received the `IOException`. That fits the reported failures.
  `CoverArtBackupTest` keeps `scope.cancel(); root.deleteRecursively()` without a join. Its only caller,
  `DatabaseChangeTracker`, runs in that same scope, so it gets a cancellation rather than the `IOException`. No
  change is needed there.

## Findings (all P3)

### P3-1: "One pool for the whole JVM" is broader than it is
- `android/app/src/test/java/io/github/cidy02/kudos/testing/IdlingRoomExecutor.kt:16-17`,
  `docs/android/parity-reviews/TEST-FLAKES.md:130`.
- Robolectric loads androidx classes in its sandbox class loader and caches one sandbox per SDK/config. So
  `ArchTaskExecutor`'s pool is shared by the classes of a fork that run in the same sandbox, not by all 100 (for
  example `QueueSectionsScreenTest` is on SDK 35 and `OwnWorksScreenTest` on 34).
- Failure scenario: none at runtime. Someone reasoning from the note about cross-class interference may look in
  the wrong classes. This is PLAUSIBLE from Robolectric's design; I did not read Robolectric's source here.

### P3-2: A failing `waitForIdle()` at the top of `@After` skips the rest of the teardown
- `library/QueueSectionsScreenTest.kt:90`, `library/LibraryDashboardParityTest.kt:140` (and
  `RemoteWorkActionsTest`, where the call already existed).
- Failure scenario: a test leaves Room or Compose busy (`AppNotIdleException`), or a composition exception is
  pending (`throwPendingException`). `waitForIdle()` then throws, and `database.close()`,
  `roomExecutor.shutdown()`, the DataStore join and `deleteRecursively()` are skipped. The test was already
  failing, but up to four daemon pool threads stay parked (fixed-pool core threads never time out), and its
  temp folder and open DB stay for the rest of the fork. A `try { compose.waitForIdle() } finally { … }` would keep
  the cleanup.

### P3-3: The new timeout diagnostics can replace the original error
- `library/QueueSectionsScreenTest.kt:100`, `settings/SettingsSet1ParityTest.kt:290`.
- `onAllNodes(isRoot())` waits for idle before it prints. If the wait timed out because Room or Compose never
  settled, the printout first blocks for the idling timeout. It then throws `AppNotIdleException` from inside the
  `catch`, and the `AssertionError` with the tree never appears. The `AppNotIdleException` names the busy resource,
  so the information is not lost, only harder to read. `runCatching` around the printout would keep the intended
  message.

### P3-4: The DataStore join's timeout passes silently
- `library/LibraryDashboardParityTest.kt:142`, `works/CoverArtUiTest.kt:125`,
  `ui/components/RemoteWorkActionsTest.kt:95`.
- If the store's scope does not finish within 5 s (in CoverArtUiTest the same scope also runs a `DownloadQueue`,
  line 233), `withTimeoutOrNull` returns null and the folder is deleted anyway. The rename race this round fixed
  would then come back with no hint. A failure or log line on `null` would make that visible.

## Residual risk (not findings)
- `SettingsSet1ParityTest` storage legend: not fixed (3 of 14 jobs in the note). The new message shows the page's
  own footprint scan still running after 5 s.
- The same v1-rule race (155 test files still import the v1 `createComposeRule`) and the DataStore-teardown race
  (about 34 test files both build a `PreferenceDataStoreFactory` store and call `deleteRecursively`, by a rough
  grep) remain in untouched classes, as the note says.
- `CoverArtBackupTest`: the separate executor is not shown to be the fix. `DatabaseChangeTracker` itself launches on
  the shared `Dispatchers.IO`.

## Not checked
- Nothing compiled or run (no Android SDK platforms here). That the branch compiles and passes rests on the
  builder's CI table. I did not open any CI run, so the run numbers and per-test counts are unverified.
- The DataStore source I read is not marked with a version. The catalog pins 1.2.1, and the code matches the
  builder's description of that version.
- Robolectric's sandbox caching (P3-1) is from knowledge of its design, not from its source.
- The per-test causes (Sort New's hint, the Imported row's scroll position, CoverArtUi's switch lag) are argued from
  code and failure text and were not reproduced.
