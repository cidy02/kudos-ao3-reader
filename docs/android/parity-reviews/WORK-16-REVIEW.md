# Adversarial review: WORK-16 (A-064, port of iOS T-SKEL and T-689)

Branch `claude/android-parity-work-16`, head `9f832adf` (last change under `android/` at `0fc3917b`).
Base `89216267`. I reviewed `git diff 89216267 HEAD` (19 files, +2,813 / −509; the Work Detail hunk is
mostly re-indent, so I read it with `-w` as well). I followed `docs/ADVERSARIAL_REVIEW_TEMPLATE.md`
and treated `docs/android/parity-reviews/WORK-16.md` as a claim. I read `docs/android/LESSONS.md` and
`docs/AO3_NETWORKING_POLICY.md`. iOS truth: `git diff 49935f66^1 49935f66` (T-SKEL) and
`git diff b231f230^1 b231f230` (T-689) on `claude/kudos-iphone-redesign-74f213`. There is no Android
SDK here, so I read the code and tests but did not run them. I did not re-check the CI run the note
cites (see Caveats). Nothing contacted AO3 or any website.

## Verdict: LAND

I found no P1 and no P2. The AO3 networking change is read-only. Pacing, ordering, coalescing,
retries and headers are the same as before. The token bookkeeping is paired and cannot leak, and
nothing makes a global map grow. I found no state that keeps the skeleton up that did not already
keep the old "Opening work…" card up. The "freeze in tests" behaviour is Compose's own
infinite-animation policy, not a switch in the app, and production cannot reach it. The TalkBack
code uses only public APIs, each call wrapped. The five P3s below are test strength, a small parity
gap, stale text and a per-frame cost under TalkBack. None of them blocks the merge.

## Findings

### P3-1: the "no waiting line" UI test cannot fail on a late light

`android/app/src/test/java/io/github/cidy02/kudos/works/WorkDetailSkeletonHandoffTest.kt:158-161`.

- **Mechanism.** The handoff loop takes its frames through `withInfiniteAnimationFrameNanos` once the
  skeleton is up (`ui/subject/SkeletonHandoff.kt:261`). Compose UI tests cancel that kind of frame, so
  the loop stops and `refreshWaiting` is never called again.
- **What the test misses.** `aSlowReadThatIsNotPacedShowsTheSkeletonWithoutTheLine` advances 500 ms
  and asserts that the line is absent. By then the screen no longer reads the hub. A regression that
  lit the line after the show delay would still pass, for example an unscoped wait leaking into the
  token, or a queued-behind mark on the wrong token.
- **What does cover it.** The hub and coordinator rules are checked without Compose in
  `AO3PacingWaitTest`, which would catch both examples.
- **Also missing.** The paced UI test plays the wait straight into the hub
  (`GatedMetadata.fetchSignedIn`). It never goes through `OkHttpAO3Client.get` and the coordinator.
- **Fix if wanted.** Assert on the token (`AO3PacingWaitToken.refresh()`) in the UI test. Or say in the
  note that the screen half of "no line" is checked only up to the show delay.

### P3-2: the new Robolectric test tears down Room in the way LESSONS warns against

`WorkDetailSkeletonHandoffTest.kt:82-85` and `:118-123`.

- **Mechanism.** The test builds an in-memory `KudosDatabase` with `allowMainThreadQueries()` and
  Room's default executors. It then calls `database.close()` after `waitForIdle()`.
- **Why it is a risk.** Work Detail collects `observeLibraryWorks()`, a Room flow on `Dispatchers.IO`.
  LESSONS ("Robolectric and Compose tests") says to shut an `IdlingRoomExecutor` down before closing,
  because idle can return just before a query starts. `AO3ResultsParityComposeTest` joined the flaky
  list for this "connection is closed" race on 2026-12-24.
- **Scope.** It copies the pattern of the existing `WorkDetailLinkedLandingTest`, so it adds a second
  flake candidate, not a new kind. The temp `WorkFileStore` folder is not deleted either.
- **Fix if wanted.** Use `testing/IdlingRoomExecutor` and the shutdown-then-close order.

### P3-3: blocks outside a provider ignore Increase Contrast; iOS steps every block

`android/app/src/main/java/io/github/cidy02/kudos/ui/subject/SubjectSkeletons.kt:112-113`.

- **Mechanism.** `skeletonBlockFill()` falls back to `SkeletonFill.color(theme, increaseContrast = false)`
  when no `LocalSkeletonFill` is provided. iOS `SkeletonBlock.fill` reads `colorSchemeContrast` for
  every block.
- **Who is affected.** The only block I found outside `SubjectSkeletonLoading` or the handoff is
  Settings' restoring row (`settings/SettingsAccountPages.kt:229-232`). With Android 14+ Contrast set
  to medium or high, its bars stay at the resting tone. Comments and the filter picker sit inside
  `SubjectSkeletonLoading`, so they are stepped.
- **Fix if wanted.** Call `systemIncreasedContrast()` in the fallback, or give the settings row a
  provider.

### P3-4: stale text about the removed "Opening work…" card

- **Dead constant.** `works/LinkedChapterTarget.kt:51` `LinkedWorkLanding.LOADING_MESSAGE` is no longer
  used anywhere in `src/`.
- **Stale KDoc.** `works/WorkDetailScreen.kt:2379` still says that loading by id "reads 'Opening work…'".
  `WorkDetailUiState.opensById` no longer changes what is drawn.
- **Comment contradicts code.** `works/WorkDetailScreen.kt:2268` says "A page that arrived wins over a
  late failure flag". The function lets `loading` win and then `failed`, which is not iOS's
  `LinkedWorkLandingLoad.phase` order. That is harmless here: `landing` is only ever set together
  with `loading = false` and no `remote` (`:372-377`). But the comment describes the iOS rule, not
  this one.
- **Impact.** No behaviour. A later reader could be misled.

### P3-5: under TalkBack, an accessibility node is built every frame while the skeleton is up

`ui/subject/SkeletonHandoff.kt:264` and `:412-419`.

- **Mechanism.** While loading, with the skeleton shown and TalkBack running,
  `screenReaderIsOnLoading` runs once per frame. That is 60 to 120 times a second for as long as the
  load lasts. Each call does `accessibilityNodeProvider.findFocus(FOCUS_ACCESSIBILITY)`, which has
  Compose build a full `AccessibilityNodeInfo`.
- **Impact.** It is bounded to TalkBack users during a load, and it is wrapped in `runCatching`. If a
  load hangs (see the first caveat), it runs until the reader leaves.
- **Fix if wanted.** Sample it every 100 ms, as the Reduce Motion path already polls.

## Checked and holds

### AO3 networking is read-only (CONFIRMED)

Files: `network/ao3/AO3RequestCoordinator.kt`, `AO3Client.kt` and `AO3PacingWait.kt`.

- **Same spacing.** `awaitSpacingTurn` used to be `spacingMutex.withLock { … }`. It is now
  `tryLock()` or `lock()`, then `try { spacingTurnLocked } finally { unlock() }`.
  - kotlinx `withLock` is `lock()` plus try/finally unlock, and `lock()` itself tries `tryLock` first.
    So the order in which waiters get the turn is the same.
  - kotlinx 1.11 `Mutex.unlock` hands the permit straight to a queued waiter, so a fresh `tryLock`
    cannot jump the queue.
  - A cancelled `lock()` acquires nothing, and its `finally` only calls `endWait`.
  - The computed wait, the `delay.delay(waitMillis)` call, the budget notice, `throwIfHeldForMaintenance`
    after the wait and the `recentStarts` / `nextRequestStartMillis` bookkeeping are unchanged and
    still happen under the lock.
  - `aRequestQueuedBehindAnotherWaitLightsWhileItIsQueued` checks both waits, in order (2 s, then 4 s).
    The old code gives the same values with the same frozen clock.
- **Same fetch.**
  - `OkHttpAO3Client.get` still coalesces on the same `AO3RequestKey` and calls the same
    `executeWithRetry(GET, canonicalUrl, headers, feature)`.
  - The only addition is `withContext(AO3PacingFetchKey(key))`, which adds a context element and does
    not change dispatcher. `AO3UncoalescedRead` is still read in the caller's context, as before.
  - `getBytes`, `postForm`, writes, `awaitUpdateCheckTurn`, the semaphore, the retry policy and the
    headers are untouched.
  - The User-Agent / feature tag is still read in the caller's coroutine.
- **Same requests for the screen.** Work Detail adds no request. It wraps the existing
  `repo.fetchSignedIn` in `pacingWait.scoped`.

### The token bookkeeping cannot leak (CONFIRMED)

- **Waits.** Every `beginWait` is followed, with no suspension point in between, by a
  `try { … } finally { endWait }`. That holds both around `lock()` and around the delay.
- **Watches.** `watch` is followed by `try { coalesce } finally { unwatch }`.
- **Cancellation.**
  - Cancelling the last waiter cancels the coalesced job, and `endWait` runs in the job's `finally`.
  - A caller that leaves while others still wait only unwatches.
  - `aCancelledWaitClearsTheHold` covers the thrown wait.
- **No growth.** The maps hold entries only while a wait or a watch is live. `decrement` removes an
  entry at zero, and `unwatch` drops empty key maps. Per screen, only an `AtomicLong` id is allocated.
- **Thread safety.** Every map access is under one `synchronized` lock. `isWaiting` is read on the main
  thread, and the writes come from IO threads.
- **No stale line.** "Waiting on AO3…" cannot outlive the load. The line and the label are drawn from
  `waitingLineOpacity`, which is 0 once the handoff settles. During the fade the line is frozen
  (`waitingForVisual`, T-689).
- **Background reads light nothing.** An unscoped fetch only adds to `keyWaits` for its own key, which
  nobody watches unless a screen joined that fetch. That is iOS's joiner rule.
- **Keys keep sessions apart.** The key holds the header map, Cookie included. An anonymous read and
  a signed-in read of the same address never share a light
  (`anAnonymousFetchDoesNotLightASignedInWatcher`, `aCoalescedReadLightsEveryScreenOnItAndNotAnotherSession`).
- **The coalesced test would catch a broken watch.** `AO3RequestCoalescer(this)` runs the fetch in
  the TestScope, whose context carries no `AO3PacingWaitScope`. So both screens light only through
  `watch`, and removing it fails the test.

### The test-only freeze is the framework's, not the app's (CONFIRMED)

- **No switch in the app.** `withInfiniteAnimationFrameNanos` falls back to `withFrameNanos` when the
  coroutine context has no `InfiniteAnimationPolicy`. Only Compose's test rules install one, so no
  build type, flag or setting can freeze the pulse in production.
- **A cancelled loop is harmless.** In a test the cancellation ends the `LaunchedEffect`, which Compose
  treats as a normal cancellation. The next phase change starts a fresh effect, and the fade runs on
  plain frames.
- **No hidden idle problem in production.** While a load is pending, a frame is requested every vsync.
  That is exactly what the old card's spinner did. Once the handoff is settled or has passed through,
  the loop returns and requests nothing.

### The skeleton always leaves when the old card did

- **Every exit is covered.** Every assignment to `WorkDetailUiState` that ends a load sets
  `loading = false`.
  - `refreshLocal` does, for a saved work, a work that has gone, or a remote summary already in the
    library.
  - So do a remote summary with no copy, a work-by-id success, a failure landing, no metadata
    repository, a link that is not a work, and a `null` source.
  - `WorkDetailHandoff.phase` turns that into Loaded or Failed.
- **The page and its error still render.** States that carry an `error` but no landing go to Loaded
  and draw the page's own error, as before.
- **Initial `loading = true`.** The first frame used to be `loading = false`, and the
  `LaunchedEffect(source)` flipped it to true on its first line. Now the state is loading from the
  start. Nothing else read the first frame's `loading`:
  - the advisory prefetch effect returns early while loading, or with no id;
  - `DebugShotEffect` waits for `!loading && local != null`.
- **Same chrome as before.** The landing chrome swap is unchanged. `ProvidePushedShellChrome`
  registers by a per-call key and leaves by that key, so the page's star and menu leave and the
  landing's Close arrives on the same recomposition, now from inside the failure slot. During
  loading the page's own chrome shows, as it did over the old card (decision 5).
- **No layout change.** The content builder emits one layout child (`KudosRefreshBox`, plus
  window-level sheets). So the wrapped path (after a shown skeleton) and the pass-through path lay
  out the same.

### Linked-work landing and deep links (holds)

- **One caller.** `AppNavHost.kt:1420` is the only caller of `WorkDetailScreen`.
- **No stray references.** No code or test in `src/` still waits for "Opening work…" or
  "Loading work details". `WorkDetailLinkedLandingTest` now waits for "Loading Work".
- **Landing behaviour unchanged.**
  - Retry (`reloadLanding`) and the sign-in reload still set `loading = true, landing = null` and call
    `hydrateFromAo3WorkId`. The handoff restarts its clock on that Failed → Loading edge (`startedAt`
    reset) and suppresses the stale clock for the frame before.
  - The linked-chapter Read path does not read `loading`.

### Shared skeleton changes (holds, matches iOS scope)

- **Bar colour.** The change reaches every `SubjectSkeletonBlock`, as iOS's `SkeletonBlock.fill`
  change reaches every screen.
- **New pieces stay on Work Detail.** `SkeletonShimmer`, `SkeletonWaitingSlot` and `LoadingHandoff`
  are used only by Work Detail. That matches "not to be widened without the owner".
- **Reader skeleton.** `ReaderPageSkeleton` now uses the shared 0.5–0.9 pulse, which honours
  "Remove animations". Its bars are the page's step (`ReaderColorTheme.skeletonFill`), custom paper
  included. Its second caller (`ReaderUiState.Loading`) keeps the app background, as decision 7 says.
- **Contrast API.** `UiModeManager.getContrast` and the contrast listener are API 34, behind an
  `SDK_INT` check. Each is wrapped, and the listener is removed on dispose.

### TalkBack code uses public APIs only (holds)

- **APIs.** The code calls `View.getAccessibilityNodeProvider()`, `AccessibilityNodeProvider.findFocus`
  (API 19), `AccessibilityManager.isTouchExplorationEnabled`, `announceForAccessibility` and
  `FocusRequester.requestFocus`. All are public, and minSdk is 26.
- **No crash path.** The node-provider read and `requestFocus` are inside `runCatching`, so a provider
  that returns null or throws degrades to "not on the skeleton". The reader then hears the
  "Work loaded" announcement instead of a focus move.
- **The arrival mark is narrow.** It becomes focusable and merged only after a `MoveFocus`, and it
  drops on the next load.

### The pure clock matches iOS (holds)

- **Line for line.** `SkeletonHandoffState.kt` follows iOS `SkeletonHandoff.swift` at `b231f230`
  for `visual`, `tick`, `advancesClock`, `suppressesStaleLoadingClock`, `waitingForVisual`,
  `voiceOverArrival`, `movesVoiceOver` and `SkeletonPulse`. The boundary slack is the same.
- **Composable state.** The composable's stored state matches iOS's `@State` set, including
  `waitingAtResolution` and `skeletonDidShow` as `paintedSkeleton`.
- **T-689 parity.** The skeleton column is 720 dp minus two gutters, centred.

## Caveats (not checked, or pre-existing)

- **A pre-existing way to hang on loading, now drawn as the skeleton.**
  - `AO3AuthenticatedClient.getAuthenticated` throws `CancellationException` when the session
    generation changes during the read (`network/ao3/writes/AO3AuthenticatedClient.kt:77`).
  - Thrown inside `LaunchedEffect(source)` or `reloadLanding`'s launch, it ends the load silently with
    `loading = true`.
  - The generation effect reloads only from `NeedsLogin`. So a sign-out or cookie refresh in
    mid-read leaves "Loading Work" up until the reader leaves.
  - It is the same as the base, where "Opening work…" stayed up. It is out of scope, but worth a
    follow-up. A restore that never ends (`authState.first`) holds it the same way, as before.
- **On a phone.** These need a device, as the note says:
  - whether TalkBack follows the input-focus move;
  - whether Compose's provider implements `findFocus` (if not, focus never moves and the announcement
    is used instead);
  - alignment with the real page at default and largest text, and in two panes;
  - the bars on custom papers;
  - Android 14+ Contrast.
- **`announceForAccessibility` is deprecated** on recent Android. It still works today, and its warning
  is suppressed.
- **CI.** I did not re-check run `51998606128`. I take the note's word that it passed, with only the
  flaky `CoverArtBackupTest` failing. The commit after `0fc3917b` changes only the note.
- **Local works can show the skeleton** (decision 2), unlike iOS release builds, which always pass
  through. This is disclosed, and it replaces the spinner card the same slow reads showed before.
