# Review: TEST-FLAKES-3 (AO3ResultsParityComposeTest closed database)

Branch `claude/android-parity-test-flakes-3`, head `abb7393b`, reviewed as `git diff 732be7a1 HEAD`.
Read-only review; nothing changed or pushed. No Android SDK: code reading only, plus the Room 2.8.4
runtime sources (the version in `android/gradle/libs.versions.toml`).

## Verdict: FIX (one small reorder in the `finally`), or LAND if the residual race is accepted

The change addresses the main cause and makes the failure much less likely, but leaves a narrow
window in which it can still happen. A two-line reorder closes it. It adds no hang and no new
failure mode.

## What actually queries the database

1. **The screen restarts its library flow on every recomposition (main driver).**
   `browse/FandomWorksScreen.kt:122` calls `workRepository.observeSavedWorks().collectAsState(...)`
   in the composable's body, without `remember`. `observeSavedWorks()` (`works/WorkRepository.kt:74-78`)
   builds a new `Flow` each call, and `collectAsState` is `produceState(initial, this)`, keyed on the
   flow instance. So every recomposition of the screen body cancels the old collection and starts a
   new one, which runs the Room query again. The body reads `state` (line 132), so every page load
   recomposes it. That includes the recomposition that shows "21–40 of 60 works on AO3". The test's
   last `waitFor` returns at the very moment a fresh query is starting, and the old `finally` closed
   the database right then. This matches the reported failure.
2. **The flow is collected on `Dispatchers.IO`, not on Room's executor.** `decorated()`
   (`works/WorkRepository.kt:1293-1298`) applies `conflate()` and `flowOn(Dispatchers.IO)`. Room's flow
   (`androidx/room/coroutines/FlowBuilder.kt:37`, and `InvalidationTracker.createFlow` in
   `commonMain/androidx/room/InvalidationTracker.kt:229-268`) therefore registers its observer and
   emits on an IO thread. Only `performSuspending`'s `withContext(getQueryContext())`
   (`androidMain/androidx/room/util/DBUtil.android.kt:111-119`) moves the actual query onto the query
   executor. The database is empty, so `decorate()` returns early and makes no further DAO calls.
3. `LaunchedEffect(workRepository) { allUserTags() }` (line 125) runs once, early, as a suspend DAO
   call on the query executor. It is not a factor at teardown.
4. **Not involved:** `WorkIdentityIndexInstance` and `WorkIdentityIndex` (a stateless object, not
   given this database), `LocalWorkRowEnvironment` (null by default), `rememberStoredBool`
   (SharedPreferences), and `AO3BrowseRepository` with the fixture client (no database). No other
   process-wide singleton holds this database.
5. **Room's own invalidation work is safe:** `syncTriggers` and `notifyInvalidation` run inside
   `closeBarrier.ifNotClosed` (`InvalidationTracker.kt:305`, `:407`), so `close()` waits for them.
   Ordinary DAO queries have no such barrier.

## Findings

### P2: a residual race at the IO-to-executor hop
`AO3ResultsParityComposeTest.kt:294-299`. `compose.waitForIdle()` returns once Compose is idle and
`IdlingRoomExecutor.pending == 0`. After the last recomposition, the new collection's producer runs
on `Dispatchers.IO`: observer added, initial emission, a conflate buffer, then the hop into
`performSuspending`. While that happens, Compose is already idle (the collector is suspended on the
channel) and `pending` is still 0, because nothing has reached the executor yet. `waitForIdle()` can
return inside that gap. Then `database.close()` (`RoomDatabase.android.kt:572-580`: cancel the scope,
stop the tracker, close the connection manager) can run at the same time as the query that has just
been dispatched. That query's next connection acquire throws "connection pool has been closed".

In practice `waitForIdle()` usually takes long enough for the hop to land and be counted, so the
window is much smaller than before. It is not zero.

If the hop comes after `close()`, it is harmless: the query context's job has been cancelled, so
`withContext` throws `CancellationException`, and the collector ends quietly.

**Fix:** drain the executor before closing, so that no query can start once the drain is done:

```kotlin
} finally {
    compose.waitForIdle()
    roomExecutor.shutdown()      // running and queued Room work finishes; later hops are rejected
    database.close()
    compose.unregisterIdlingResource(roomExecutor)
}
```

After `shutdown()`, a late hop's `execute` throws `RejectedExecutionException`. `IdlingRoomExecutor`
decrements `pending` and rethrows (`testing/IdlingRoomExecutor.kt:42-45`). kotlinx's executor
dispatcher catches the rejection and cancels that coroutine's job, so the collector ends with a
cancellation, not a failure. `close()` submits nothing to the executor, so draining it first is safe.

A belt-and-braces addition: put `FandomWorksScreen` behind a `mutableStateOf(true)` flag, and set it to
false with `runOnIdle` before the `waitForIdle()`. That cancels the collectors before anything closes.

### P3: the change note names the wrong mechanism
`docs/android/parity-reviews/TEST-FLAKES-3.md`. The note says a library read "could still be
running" on Room's shared IO pool. That is true, but it misses why a read is always starting at the
end: the flow is re-collected on every recomposition (finding 1), and its upstream runs on
`Dispatchers.IO` (finding 2). That second point is also why an idling executor alone cannot cover
every case. It is worth one line in the note and in the LESSONS.md Robolectric section: a test
database's `IdlingRoomExecutor` does not see flow work that runs under `flowOn(Dispatchers.IO)`
before it reaches Room, so drain the executor before `close()`.

### P3, production, outside this diff: the flow is re-subscribed on every recomposition
`browse/FandomWorksScreen.kt:122` and `author/AuthorWorksScreen.kt:74` re-run the whole-library query
on every recomposition: every page load, menu open and summary toggle. On a large library that is
real work, and `decorate()` adds three more queries each time. Wrapping it as
`remember(workRepository) { workRepository.observeSavedWorks() }.collectAsState(emptyList())` fixes it.
That would also remove the restart behind this flake.

### Checked and fine
- **No hang:** nothing in this test holds a Room task open indefinitely, and the collectors are
  suspended coroutines, not executor tasks. `shutdown()` waits at most 5 s.
- **No `RejectedExecutionException` failure after shutdown:** work after `close()` is refused by the
  cancelled query context before it reaches `execute`. A rejection would be caught by kotlinx, as above.
- **Shared state in the class:** the other six tests build no database (`SearchScreen`'s
  `workRepository` defaults to null). `SearchTagRequests` is a process-wide object, but it is unrelated
  to Room, and the fandom test does not read it.
- **Same pattern as the reference tests:** `library/QueueSectionsScreenTest.kt:88-92` does
  `waitForIdle()` then `close()` then `shutdown()`, so it has the same residual hop window if its
  screens collect under `flowOn(Dispatchers.IO)`. `reader/ReaderFontSectionTest.kt:90-95` does not
  even wait for idle before `close()`.

## Caveats
- Not run: there is no Android SDK. The Room behaviour above is read from the room-runtime-android
  2.8.4 sources. The kotlinx rejection handling (cancel the job, redispatch to IO) is from memory of
  `ExecutorCoroutineDispatcherImpl` and was not re-read here.
- The residual window is narrow. Only several green combined runs will show whether it matters, as
  the change note itself says.
- `waitForIdle()` in a `finally` can mask the body's original failure if it times out. That is minor,
  and the same is true of the reference tests.
