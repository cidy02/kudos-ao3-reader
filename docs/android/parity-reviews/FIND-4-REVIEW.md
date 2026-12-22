# Adversarial review: FIND-4 (row A-049), authenticated Browse reads and refresh semantics

Branch `claude/android-parity-find-4` at dcb840a8, base 5d550d20 (`git diff 5d550d20 HEAD`).
Reviewer: independent; did not build the package. Method: docs/ADVERSARIAL_REVIEW_TEMPLATE.md.
Read the tree, not the note. Nothing changed, nothing pushed, no website contacted.

## Verdict: FIX

One P1: when the reader's AO3 session expires on a fandom or tag works page, the screen reads
the listing again anonymously by itself and hides the refusal. The builder's note says the
opposite ("a signed-in refusal (expired session) is shown, never read again anonymously"). The
repository layer is right. The new screen logic on top of it undoes that. The fix is small.
Everything else holds up or is P3.

## Findings

### P1-1. An expired session on a works page triggers an anonymous re-read, and the refusal is never shown

- **Where:** `browse/FandomWorksSessionChange.kt:51` (and `:58`), wired at
  `browse/FandomWorksScreen.kt:243-266`. The trigger is `network/ao3/writes/AO3AuthenticatedClient.kt:79`
  → `auth/AO3AuthRepository.kt:343` (`sessionDidExpire` → `clearSessionLocked`, lines 406-414).
- **Mechanism (CONFIRMED by reading the code):** `getAuthenticated` gets `AuthenticationRequired`
  and calls `sessionDidExpire(generation)`. That moves the generation, sets `currentSession = null`
  (so `readingAccount()` is now null) and sets the state to `AO3AuthState.Expired`. Then it returns
  the failure. The screen keeps the page with `account = "A"` and the error
  (`FandomWorksScreen.kt:196` / `:229`, `previous.copy(...)`). The session effect re-runs because
  `session` and `authNow` changed. `decide` sees `pageAccount = "A"` and `accountNow = null` and
  returns `ClearAndReload`. The screen then blanks the page and reads page 1 **anonymously**.
  `decide` has no input that tells an expiry apart from a deliberate sign-out.
- **Failure scenario (deterministic):** Signed in as A, the reader is on page 3 of a tag and taps
  Next (or pulls, or applies a filter). AO3 refuses the expired cookie. The reader then sees a
  skeleton and then page 1 of the anonymous listing, with restricted works missing. The
  "session expired" error for this page never appears on this screen. AO3 gets one extra anonymous
  request that nobody asked for.
- **First-load variant (a race, likely in practice):** `clearSessionLocked` suspends on
  `sessionStore.delete()` (`withContext(Dispatchers.IO)`) and on `cookieStore.clear()`, which
  waits for the WebView `removeAllCookies` callback. This happens after the generation has already
  moved and before `getAuthenticated` returns. If a frame lands in that window, the effect runs
  while the state is still `Loading`, with `requestedPage` and `requestedAccount = "A"`. `decide`
  then returns `AskAgain` (line 58), and `load()` reads the same page anonymously. The original
  error is then dropped by the `loadGeneration` check. PLAUSIBLE as to timing, which I did not run.
  The deterministic case above stands either way.
- **Why it matters:** The networking policy forbids silently downgrading a signed-in read to
  anonymous "which would hide restricted works" (AO3_NETWORKING_POLICY.md, Favorites Authors row;
  expired auth stops "without fallback traffic"). Android DECISIONS (2026-10-15, A59 #1) says a
  signed-in read "is never retried publicly: a failed read shows the failure". iOS
  `FandomWorksView` shows the error (it does not react to the session change at all). The package's
  headline claim is false at the screen level. `AO3BrowseRepositoryTest.aSignedInRefusalIsNotReadAgainAnonymously`
  cannot see this, because its fake never calls `sessionDidExpire` and no test drives the screen.
- **Suggested fix:** Pass the auth state kind (or `authNow is AO3AuthState.Expired`) into
  `decide`. On `Expired`, clear a page that was read as an account, show the expiry error
  (`AuthenticationRequired`, "sign in again") with Try Again, and do not read. Reading anonymously
  then needs the reader's tap, or a later sign-in, which still reloads. Keep `ClearAndReload` with
  a read for a deliberate `SignedOut` and for an account switch. Also make the in-flight branch
  (line 58) return `None` while the state is `Expired`. Add `decide` cases for expiry with a page,
  without a page, and with a read in flight.

### P3-1. The "at most two category pages at once" limit is per pass, not per loader

- **Where:** `browse/BrowseCatalogLoader.kt:98` (`val gate = Semaphore(permits = width)` is created
  inside `fetch`).
- **Scenario:** A first open with a cold or stale catalog starts `loadMissing` over every category,
  two at a time. The visible cards at the top finish first and their names are released. If the
  reader pulls now, `refresh` claims those released names and runs its own two-permit gate. Up to
  four category pages are then asked for at once. The shared `AO3RequestCoordinator` (3 slots)
  still caps what is actually sent, so the networking policy holds. The note's claim and
  `atMostTwoCategoryPagesAreReadAtOnce` (which covers one pass only) overstate it.
- **Fix:** Make the semaphore a field of `BrowseCatalogLoader`, and add a two-pass test.

### P3-2. Note's device check on maintenance: no message when cards are on screen

- **Where:** `browse/BrowseCatalogLoader.kt:71`; note "Device-only checks", last line.
- A pull during maintenance with categories on screen returns null, so nothing is shown. This
  matches iOS, which only logs. The maintenance message appears only on the error screen. Reword
  the device check so the tester does not report a false failure.

### P3-3. Group-of-fandoms exact total (pre-existing, flagged by the builder; accepted)

- **Where:** `network/ao3/browse/AO3BrowseRepository.kt:163-168`; `browse/FandomFamily.kt:382`.
- The union search was already authenticated before this package. The in-memory total from a
  signed-in union can show on the fandom list after sign-out. It is a figure, not a page. Restricted
  works are visible to every signed-in member, so this is "member count shown to a guest", not one
  account's data under another (muted-user differences aside). Same on iOS. Follow-up, not a
  blocker: key the total by auth scope, or clear it on a generation change.

## Claims verified (CONFIRMED unless marked)

- **Authenticated reads:** `searchTagWorks` now goes through `fetch` (`AO3SearchRepository.kt:59`).
  Signed in, it uses `getAuthenticated` with no anonymous fallback in the repository. Signed out,
  it uses the public client. The family union resolves ids anonymously and reads the union in the
  session, as iOS `fandomFilterID(for:)` does. `worksForFandom` / `worksForTag` are the only
  callers (`FandomWorksScreen.kt:160`). Both `FandomWorksScreen` call sites in `AppNavHost` pass
  `authState`.
- **Coalescing isolation:** `AO3RequestKey.get` includes the headers (Cookie), so an anonymous read
  never joins an authenticated one for the same URL. The OkHttp client has no cookie jar.
- **7-day category cache and page cache:** media index and category reads use `client.get`
  (anonymous), so the shared `fandom-catalog.json` holds nothing account-scoped. `AO3PageCache` is
  not used by Browse; it is scoped by viewer and generation and cleared on every generation advance.
- **Account switch and sign-out (not expiry):** a page read as A is cleared and page 1 is read
  in the new state. A signed-out page is kept while it is read again after a sign-in. A fenced
  signed-in read is asked again. A double emission (generation, then state) leads to one read,
  not two. `rankTop` is keyed by session. The page state lives in a per-back-stack-entry
  ViewModel (`navigationEntryState`, in memory), so it does not carry over to new entries.
- **Rule 10:** showing the Browse root again reads nothing (`LaunchedEffect(Unit)` only from
  `Loading`). Showing a works page again reads nothing unless the account changed or a load was
  left mid-way (pre-existing behaviour). A same-account verify-refresh reads nothing.
- **Hold lift only on a pull:** every `invalidateCachedResponses()` call site is inside a
  `KudosRefreshBox` `onRefresh`: `BrowseScreen.refreshNow` → `refreshRoot`, `FandomListScreen`,
  and `FandomWorksScreen.refresh()` (called only from `onRefresh`, and only after
  `state as? Loaded`). The authenticated client shares `ao3Client`, and so its coordinator, so one
  lift covers both. `thePullProbesAO3DuringAMaintenanceHold` fails without the lift.
- **Browse root pull vs iOS `MediaBrowserView.refresh()`:** lift, media index, then the visible
  categories (LazyColumn keys are category names) or the first four; bypasses the catalog's
  freshness; a failure keeps the cards; the error is shown only with nothing on screen. The extra
  `loadMissing` afterwards is decision 1, documented and reversible.
- **Serialised catalog write:** `cacheWrites.withLock { save(load() + entry) }` on the single
  container repository (the screens' default repositories have no cache).
  `twoCategoriesSavedAtOnceBothStayInTheCatalog` fails on the old snapshot-then-save code.
  `clear()` is not under the lock, but the window is tiny and the data is public, so this is not a
  finding.
- **In-flight dedup and clean-up:** names are claimed and freed under `synchronized`. A cancelled
  pass frees everything it held, and a later pass's claim is not freed by an earlier pass. Both
  have tests.
- **iOS possible bug 1:** confirmed. `NativeBrowseView.swift:427` `.onChange(of: auth.sessionGeneration)`
  only resets Rank Top 100.

## Test quality

- `FandomWorksSessionChangeTest` tests a pure function well, but it has no expiry input. That is
  exactly the gap P1-1 falls through. No test drives the screen's effect ordering (the note says so).
- `AO3BrowseRepositoryTest` FIND-4 cases are mutation-sensitive (a public-client fake that errors
  if called). The refusal test stops at the repository.
- `BrowseCatalogLoaderTest` is solid: order of lift then read, fresh catalog bypass, failure keeps
  lists, dedup, cancellation clean-up, and an end-to-end hold probe through the real client with a
  local interceptor (no network). Concurrency is covered for one pass only (P3-1).

## What I could not check

- I compiled and ran nothing: there is no Android SDK here. CI runs 50878040497 / 50875750320 are
  taken from the note; I did not query GitHub.
- The frame timing of the first-load race in P1-1 was read from code, not observed. The paging,
  pull and filter case does not depend on timing.
- Device-only items: restricted works appearing signed in, and pull and session-change behaviour
  on a phone.
- AO3's own behaviour, for example whether a muted user's works change per-account listings.

---

# Round 2: fix round at db558336 (`git diff dcb840a8 HEAD`)

Reviewer: independent, as in round 1. Read the tree, not the note. Nothing changed, nothing
pushed, no website contacted.

## Verdict: FIX

The P1 is fixed for every path where the auth state reads `SignedIn` while the session is being
cleared. It is not fixed for the same race while the state reads `Restoring`, which is the launch
path: a saved cookie that AO3 no longer accepts, checked while a works page is already on screen.
That still reads the page anonymously by itself and hides the expiry (P2-1 below). The fix is one
condition and one test. The three P3s are done or accepted.

## Round 1 findings

- **P1-1, expired session re-read anonymously: PARTLY fixed.**
  - Fixed: `browse/FandomWorksSessionChange.kt:81` returns `ShowSignInError` for `Expired` with a
    page, or a read in flight, made as the account. `browse/FandomWorksScreen.kt:265-279` moves
    `loadGeneration`, clears `requestedPage`, and shows the sign-in error with Try Again. It reads
    nothing. `FandomWorksScreen.kt:197` gives a refused first load the same sentence.
  - Fixed: the in-flight branch no longer asks again under `Expired`, because line 81 runs first.
  - Fixed for `SignedIn`: the wait rule at `FandomWorksSessionChange.kt:76` holds while
    `clearSessionLocked` is between moving the generation and setting the new state.
  - Not fixed for `Restoring`: see P2-1.
  - Traced and correct: sign-in after expiry (SigningIn reads nothing, then SignedIn(B) asks
    again once, as B, through line 96; no loop if B is refused too, because `Error.of` records
    `account = null` only after `sessionDidExpire` and line 81 then has nothing read as the
    account). Account switch still `ClearAndReload`. Real sign-out still clears and reads signed
    out. A fenced pull or Next during expiry is dropped by `loadGeneration`. Either order of "the
    refused read's answer lands" vs "the effect sees Expired" ends on the sign-in error. An entry
    that expired while off screen and is shown again under `Expired` shows the error
    (`firstRun` with `Loaded(account = A)`). Shown again after a sign-in as B, it clears and
    reads as B. No path found that shows one account's page under another.
- **P3-1, two-category gate per pass: FIXED.** `browse/BrowseCatalogLoader.kt:37` makes the
  semaphore a loader field. `twoPassesAtOnceStillReadAtMostTwoCategoryPages` would see four on the
  old code.
- **P3-2, maintenance device check wording: FIXED** (note's device checks).
- **P3-3, group-of-fandoms total after sign-out: ACCEPTED** as a recorded follow-up. Same on iOS.

## New findings

### P2-1. The wait rule covers only `SignedIn`, so the launch-time expiry still reads anonymously

- **Where:** `browse/FandomWorksSessionChange.kt:76` (`authNow is AO3AuthState.SignedIn && ...`).
  Trigger: `auth/AO3AuthRepository.kt:106-107` (state `Restoring`, generation moved), `:146`
  (`currentSession = restored`, the app then draws pages; `app/KudosApp.kt:322-327`: "A page that
  returns with the app after its process was killed is composed at once"), then the validator's
  `Expired` branch at `:172-176`, or the page's own refused read through `sessionDidExpire`. Both
  run `clearSessionLocked` while the state still reads `Restoring`.
- **Mechanism (CONFIRMED by reading; timing PLAUSIBLE, as round 1's first-load race):** during
  `Restoring` the works page reads as A (`readingAccount()` is A). `clearSessionLocked` moves the
  generation, drops the session, then suspends in `sessionStore.delete()` (IO hop) and
  `cookieStore.clear()` (waits for the WebView `removeAllCookies` callback on the main looper). A
  frame in that window runs the effect with `authNow = Restoring`, `accountNow = null`. Line 76
  does not apply (not `SignedIn`), line 81 does not apply (not `Expired`). With a page read as A it
  returns `ClearAndReload` (line 85). With the first load in flight as A it returns `AskAgain`
  (line 91). Either way page 1 or the same page is read anonymously, and the refused or fenced
  answer is dropped by `loadGeneration`. When the state then turns `Expired`, the page is
  `Loading` with `requestedAccount = null`, so `decide` returns `None`. The anonymous page shows,
  restricted works missing, and the expiry is never shown on this screen.
- **Failure scenario:** the reader was on a tag's works page, signed in. Android kills the process
  while the app is in the background for a few days, and AO3 expires the cookie. The reader
  reopens the app. The back stack comes back with the works page on top, which starts reading as
  A while the saved session is checked. AO3 refuses. If a frame lands while the cookies are being
  cleared, the reader gets the anonymous listing with no word about the session. This is the most
  common way a session expires in practice (a long absence), so this window is more likely to be
  hit than the `SignedIn` one the fix closed.
- **Why it matters:** the same policy as round 1 P1-1 (AO3_NETWORKING_POLICY: never silently
  downgrade a signed-in read; DECISIONS 2026-10-15, A59 #1). The note says "The first-load race is
  closed by a wait rule", which is true only for `SignedIn`.
- **Fix:** make line 76 wait for `Restoring` too, for example
  `(authNow is SignedIn && authNow.username != accountNow || authNow is Restoring && accountNow == null) && readAsAccount`.
  `Restoring` with no session and something read as the account only happens inside this window
  (the removal-pending and no-saved-session branches never had a session to read as), so it cannot
  hold for good. Add a `decide` case and a screen case in `FandomWorksSessionExpiryTest` that start
  the fake's `auth` at `Restoring`. On the current code they make one anonymous read.

### P3-1 (new). If `clearSessionLocked` is cancelled mid-way, the wait rule holds for good

- **Where:** `auth/AO3AuthRepository.kt:408` (`sessionStore.delete()` is
  `withContext(Dispatchers.IO)`, cancellable, unlike `cookieStore.clear()`, which is
  `NonCancellable`), with `FandomWorksSessionChange.kt:76`.
- **Mechanism (PLAUSIBLE, narrow):** `sessionDidExpire` runs in the caller's scope. If that scope
  is cancelled at the IO boundary, the generation has moved and the session is null, but the state
  stays `SignedIn(A)` with A's cookies still in the WebView. This is a pre-existing auth bug. On the
  old code the works page then read anonymously. Now the wait rule returns `None` for as long as
  the state is wrong. A works page on screen with a fenced read keeps its loading indicator, and a
  first load stays on the skeleton (no pull from `Loading`) until the reader leaves the entry.
- **Fix (outside this package, not a blocker):** run the whole clear in `sessionDidExpire` and
  `logout` under `NonCancellable`, as `cookieStore.clear()` already is. Worth a DECISIONS line.

### Observation (pre-existing, not a finding for this package)

`FandomWorksScreen.kt:375`: the error screen's Try Again calls `load(current.page)`, whose default
filters are the sheet's `filters`, not `loadedFilters`. With a sheet edit that was closed without
Apply (audit A20-3), Try Again sends filters nobody applied. iOS `load(page:)` uses
`loadedFilters`. Now also reachable from the sign-in error. One-word fix:
`load(current.page, loadedFilters)`.

## Questions asked in the brief

- **Try Again reads publicly on the reader's tap: acceptable.** The policy forbids a silent
  downgrade. Here the reader has been told "Your AO3 session expired. Please log in again." and
  chooses to read. iOS does the same: `FandomWorksView` Try Again calls `load(page:)`, which takes
  `auth.authenticatedRequest()` (`AO3AuthService.swift:879`, nil when not logged in) and reads
  anonymously.
- **Builder's decision (an abandoned first load shown again under `Expired` is read publicly):
  acceptable.** It is reachable (tab switches keep the entry: `MainScaffold.kt` `saveState`), but
  nothing on screen was read as the account. A brand-new works page opened under `Expired` reads
  publicly with no tap too, and the expiry notice is the app's (`mutableNoticeMessage`). An
  abandoned load that had a page read as A still shows the sign-in error, because `hasPage` with
  `pageAccount = A` makes `readAsAccount` true. The decision is recorded and reversible.
- **Do the new tests fail on the old code? Yes, by reading.** Old `decide` had no auth input.
  The settled-page expiry test gets `ClearAndReload` and one anonymous read. The before-first-page
  and in-flight tests get `AskAgain` in the held window and one anonymous read. The sign-in-again
  test never shows the error. The sign-out test is a regression guard and passes on both, as it
  should. The new `decide` cases return `ClearAndReload` or `AskAgain` on the old function.
- **Does the fake follow the real `sessionDidExpire` order? Yes.** `getAuthenticated` → AO3
  refuses → generation moves and session goes (`dropSession`) → suspension (`window`) → state
  `Expired` → refusal returned. One gap: the fake never starts at `Restoring`, so P2-1 is not
  covered, and it does not model the fence (`CancellationException` when the generation moved
  under a read). The fenced case is covered by `decide` cases, not by the screen test.

## What I could not check

- I compiled and ran nothing: no Android SDK here. CI run 50954424000 is taken from the note; I
  did not query GitHub.
- The frame timing of the `Restoring` window (P2-1) and the cancellation window (new P3-1) was read
  from code, not observed.
- Whether the process-death back stack restore always brings a works page back with an empty
  `navigationEntryState` (in memory) and so a fresh first load. I read that it does from the
  KudosApp comment and round 1, but did not trace the restore.
- Device-only items, as in round 1.

# Round 3: fix round at e3a73682 (`git diff db558336 HEAD`)

Reviewer: independent, as before. Read the tree, not the note. Nothing changed, nothing pushed,
no website contacted. Code commits: 72efc5d9 (wait rule for `Restoring`, Try Again filters) and
4fddc9f9 (session clear under `NonCancellable`); the other two commits are the note.

## Verdict: LAND

Both round 2 findings and the observation are fixed. The shared auth change keeps every caller's
state, notice and health, adds no lock re-entry and no new way to hang. One new P3, pre-existing
in auth and narrow: a clear that *throws* (not one that is cancelled) still stops half-way, and at
launch that now leaves the works page waiting for good instead of reading anonymously. It is a
follow-up, not a reason to hold this package.

## Round 2 findings

- **P2-1, wait rule missed `Restoring`: FIXED.** `browse/FandomWorksSessionChange.kt:82-84`
  waits when the state is `Restoring`, nobody is signed in and something was read as the account.
  Traced: during the clear the effect (keyed on `session` and `authNow`, `FandomWorksScreen.kt:243`)
  reruns on the generation bump, gets `None`, then reruns on `Expired` and gets `ShowSignInError`
  (line 87). `Restoring` with the saved session back (`accountNow = A`) still falls through to the
  old rules, and `Restoring` with nothing read as an account still loads. I checked the claim that
  the combination exists only inside the clear: the removal-pending (`AO3AuthRepository.kt:112-120`)
  and no-saved-session (`:134-141`) branches set `SignedOut` before `savedSessionRead` completes, and
  the app draws no page before then (`app/KudosApp.kt:325-328`); if that 2-second wait times out,
  pages read signed out, so `readAsAccount` is false and the rule does not apply. The demo path sets
  `SignedIn` directly. A launch coroutine cancelled during the network check leaves `Restoring` with
  the session still there (`accountNow = A`), so the rule does not apply either. The only state that
  holds it for good is the exception path in new P3-1 below.
- **P3-1, a cancelled clear left `SignedIn(A)` with no session: FIXED for cancellation.**
  `auth/AO3AuthRepository.kt:408-424` runs comment-store clear, generation, memory, durable delete,
  removal marker, WebView cookies and `settle` under `NonCancellable`. Realistic trigger this closes:
  `KudosApp.kt:302` runs the launch check in a composition `LaunchedEffect`, which a configuration
  change cancels. Not fixed for a thrown exception: see new P3-1.
- **Observation, Try Again sent unapplied filters: FIXED.** `FandomWorksScreen.kt:376` reads with
  `loadedFilters`, as iOS. The other `load()` calls that keep the default (`:394` paging, `:451`
  inline retry) are fine because the sheet's `onDismiss` resets `filters = loadedFilters` (`:487`).

## Shared auth change, every caller

`clearSessionLocked` has two callers now: `expireSessionLocked` (`:390-396`) and `logout`
(`:344-357`). `expireSessionLocked` is reached from the launch check's `Expired` branch (`:172-177`),
Verify Session's `Expired` branch (`:237-242`) and `sessionDidExpire` (`:337-342`, called from
`AccountListRepository`, `WritingDraftsRepository`, `AO3CollectionDetailRepository`,
`AO3AuthenticatedClient`, `AO3WorkFormRepository`, `AO3SeriesFormRepository`, `AccountViewModel`).
`logout` is reached from `AccountViewModel:378`, `SettingsAccountPages:141`, `PrivacyDataScreen:180`.

- **Same state, notice, health: CONFIRMED.** Expiry: `Expired()`, "Your AO3 session expired. Please
  log in again.", `Expired`, set after the cookie clear as before. Logout: `SignedOut`, `Unknown`,
  and the same two notices keyed on `deleted`. Same order of steps as db558336.
- **No deadlock: CONFIRMED.** Every call is already inside `sessionMutex.withLock`; nothing inside
  takes it again (`settle` only writes `StateFlow`s; `CommentSubmissionStore.clear`,
  `AO3PageCache.clear` are short `@Synchronized` methods that do not call auth). No `runBlocking`
  in app code, so the main looper is never blocked waiting for the WebView callback.
- **No new hang: CONFIRMED.** `AndroidAO3CookieStore.clear` (`auth/AO3CookieStore.kt:46`) was
  already `Main.immediate + NonCancellable` before this round, so a `removeAllCookies` callback that
  never came already held the mutex for good; the round adds only the file delete, marker write and
  `settle` to the uncancellable part, all local and short. A caller cancelled while *waiting* for the
  lock still leaves at once (the lock is acquired cancellably), so nothing is half-done there.
- **Caller still sees its cancellation:** `withContext(NonCancellable)` finishes the block, `settle`
  included, then the caller's next suspension throws. Right.

## Tests

- `AO3SessionClearCancelTest`: on db558336, `GatedDeleteStore.delete` suspends in a cancellable
  `await`, so `job.cancel()` stops the clear there; state stays `SignedIn`, `cookies.cleared` false.
  Both tests fail on the old code, by reading.
- `FandomWorksSessionChangeTest.anExpiryWhileTheSavedSessionIsCheckedWaitsForTheAuthState`: the
  first three cases return `ClearAndReload` / `AskAgain` on the old `decide`. The last three are
  guards that pass on both.
- `FandomWorksSessionExpiryTest`, the two `Restoring` cases: on the old code the generation bump
  gives `ClearAndReload` (settled page) or `AskAgain` (first load) with `accountNow = null`, so one
  anonymous read, and `assertEquals(0, anonymousReads)` fails. Fake order matches the real clear.
- No test for a clear that throws (new P3-1).

## New findings

### P3-1. A clear that throws still stops half-way; at launch the works page then waits for good

- **Where:** `auth/AO3AuthRepository.kt:415-421` (no `try`/`finally` around delete, marker and
  cookie clear), `auth/AO3SessionStore.kt:111-116` (`markRemovalPending` uses `writeText`, which
  throws `IOException` when the directory cannot be written), `AO3AuthRepository.kt:179-188` (the
  launch check's generic `catch` returns on the moved generation), with
  `browse/FandomWorksSessionChange.kt:82-84`.
- **Mechanism (CONFIRMED by reading; trigger PLAUSIBLE, rare):** `delete()` returns false when
  `File.delete` fails, which is the case the code expects. If the same directory problem makes
  `markRemovalPending` throw, the exception leaves `clearSessionLocked` after the generation moved
  and the session went, but before the cookie clear and `settle`. `NonCancellable` does not help:
  it stops cancellation, not exceptions. At launch the exception is caught at `:181`, which returns
  because the generation moved, so the state stays `Restoring` for good with no session and A's
  cookies still in the WebView. The new `Restoring` rule then returns `None` on every rerun: a
  page read as A stays on screen with nobody signed in, or a fenced first load stays on its
  skeleton. On db558336 the same state read the page anonymously instead. From `logout` the same
  exception escapes a Compose `scope.launch` (pre-existing crash path). The round 2 note's "since
  P3 the clear always finishes, so the wait cannot hold for good" is true only for cancellation.
- **Failure scenario:** a device whose app storage refuses writes (failing flash, a broken restore
  of app data) with a saved session AO3 has expired. The reader opens the app on a works page;
  the page stays as it was read, Account shows nothing settled, and nothing says the session
  expired.
- **Fix (follow-up, shared auth):** in `clearSessionLocked`, treat an exception from
  `delete`/`markRemovalPending` as `deleted = false` and always run `cookieStore.clear()` and
  `settle` (`try`/`finally`, or `runCatching` around the store calls). One test with a store whose
  `markRemovalPending` throws. Worth one DECISIONS line together with the builder's "a session clear
  is not cancellable once begun", which the note says was not written to DECISIONS.

## What I could not check

- Compiled and ran nothing (no Android SDK). CI run 50960482021 is taken from the note; I did not
  query GitHub.
- Whether a real `removeAllCookies` callback can fail to arrive; unchanged by this round either way.
- The `Restoring` window's frame timing, and the exception path's trigger on a real device.
- Device-only items, as in rounds 1 and 2, including the note's process-death device check.
