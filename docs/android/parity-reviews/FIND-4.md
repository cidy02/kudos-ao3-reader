# FIND-4: Authenticated Browse reads and refresh semantics (row A-049)

Branch `claude/android-parity-find-4`, cut from `origin/claude/android-parity-wave2` at 5d550d20.
Policy followed: `docs/AO3_NETWORKING_POLICY.md` (maintenance hold, pacing, coordinator, "an
authenticated refusal is never retried anonymously") and iOS `AGENTS.md` rule 10.

## What changed and why

| Area | Android before | Android now | iOS followed |
| --- | --- | --- | --- |
| Fandom and tag works reads | always anonymous (`AO3SearchRepository.searchTagWorks` used `client.get`), so restricted works never showed when signed in | read in the reader's session when signed in, through the same `fetch` Search uses; signed out stays anonymous; a signed-in refusal (expired session) is shown with Try Again, never read again anonymously (repository and screen; the screen part fixed in review round 1) | `NativeBrowseView.swift` `FandomWorksView.load` / `TagWorksView.load` pass `auth.authenticatedRequest()` to `AO3Client.fandomWorksPage` / `worksPage(at:filters:page:request:)` |
| Family union | ids resolved anonymously, union search already authenticated | unchanged (matches iOS) | `AO3Client.fandomFilterID(for:)` uses plain `getHTML`; the union `search` passes the request |
| Browse root pull | `loadNow()`: media index again, then every category through the 7-day catalog, so a pull usually showed the same cached lists; no hold lift; a failed read replaced the cards with the error | `BrowseCatalogLoader.refreshRoot`: lifts the maintenance hold (`invalidateCachedResponses`), reads the media index again, then reads the visible categories (or the first four when none is visible) past the catalog's freshness; a failed media-index read keeps the categories on screen, a failed category keeps its list | `MediaBrowserView.swift` `.refreshable { invalidateCachedResponses(); refresh() }`, `refresh()`; `FandomCatalog.swift` `refresh(_:)`, `fetch(_:onlyStale:)` |
| In-flight categories | the first-open prefetch and a pull could ask for the same category at once | one read per category at a time; at most 2 category pages at once per loader, across passes (Android's existing width; one gate per loader since review round 1) | `FandomCatalog.inFlight` |
| Fandom list (category) pull | bypassed the catalog already | also lifts the maintenance hold | `FandomListView.swift` `.refreshable` |
| Fandom/tag works pull | reloaded the page on screen | also lifts the maintenance hold | `NativeBrowseView.swift` `.refreshable` |
| Session changes on a works page | none (page kept; it was anonymous) | `FandomWorksSessionChange`: a page read as one account is cleared and page 1 read again when another account or nobody is signed in; a page read signed out stays shown while it is read again after a sign-in; a session refresh for the same account reads nothing; a read the session fenced (`getAuthenticated` throws when the generation moves) is asked again instead of leaving the page loading; an expired session (`AO3AuthState.Expired`) clears a page read as the account and shows "Your AO3 session expired. Please log in again." with Try Again, reading nothing; while the generation has moved but the auth state has not caught up, nothing read as the account is cleared or asked again | none on iOS (see possible iOS bugs) |
| Catalog file writes | each category read saved the file as it had read it before its request, so two reads at once lost one list | writes are serialised and merge with the file as it is | iOS keeps entries in memory on the main actor |

"Drop cached responses": iOS empties its `URLCache`. Android has no HTTP cache for Browse
(`AO3PageCache` serves series, inbox and author pages only, and iOS does not clear its author cache
on a pull either), so the Android entry point lifts the hold and the caller bypasses the catalog.
`AO3BrowseRepository.invalidateCachedResponses()` forwards to `AO3Client.invalidateCachedResponses()`,
which `OkHttpAO3Client` already implemented as the coordinator's hold lift; the app's authenticated
client reads through that same client, so one lift covers both. `AO3RequestCoordinator.kt` needed no
change.

Files: `network/ao3/search/AO3SearchRepository.kt`, `network/ao3/browse/AO3BrowseRepository.kt`,
`browse/BrowseScreen.kt`, `browse/FandomListScreen.kt`, `browse/FandomWorksScreen.kt`,
`app/AppNavHost.kt` (passes the auth state), new `browse/BrowseCatalogLoader.kt`,
new `browse/FandomWorksSessionChange.kt`.

## Tests added

- `AO3BrowseRepositoryTest` (FandomWorksURLTests / FandomCatalogCacheTests neighbours; the URL and
  staleness cases themselves were already ported in `AO3FandomWorksUrlTest` and the existing cache
  tests): signed-in fandom works and tag works (name and full address) go through the session and
  never the public client; signed out stays anonymous; a signed-in refusal is not read again
  anonymously; a family resolves ids anonymously and reads the union in the session;
  `readingAccount`; `invalidateCachedResponses` reaches the client; two categories saved at once
  both stay in the catalog.
- `BrowseCatalogLoaderTest` mirrors `MediaBrowserView.refresh()` + `FandomCatalog.refresh` /
  `loadMissing` (iOS has no unit test of the view's refresh; staleness is
  `FandomCatalogCacheTests.stalenessHonorsMaxAge`, the hold lift `AO3MaintenanceTests`): the pull lifts
  the hold before the media-index read; visible categories are read past a fresh catalog and others
  are not; first four when none is visible; a failed pull keeps the categories (no error), with
  nothing on screen it returns the error; a failed category keeps its list; a card with no list is
  loaded as on first open; first open reads only missing or stale categories; no category is asked
  for twice at once; leaving Browse frees every held category; at most two at once; a category with
  no index is never asked; end to end through a real `OkHttpAO3Client` with a local interceptor, a
  maintenance hold fails reads fast with no request and the pull's probe gets through.
- `FandomWorksSessionChangeTest`: showing a page again reads nothing; first open loads; a load left
  mid-way restarts; same-account refresh reads nothing; sign-out clears a signed-in page (also when
  shown again); another account clears even mid-reload; sign-in reloads a signed-out page and keeps
  it shown; a fenced signed-in read is asked again; a signed-out read in flight is asked again after
  a sign-in and left alone while signed out; no page and nothing in flight reads nothing.

All fakes answer locally; nothing contacts AO3.

## Decisions (and how to reverse them)

1. **After a pull, categories with no list in memory that were not just refreshed are loaded as on
   first open** (no request while their cached list is fresh). iOS loads Browse only when it has no
   categories, so a category whose first read failed stays without counts until Browse is rebuilt.
   To match iOS exactly, drop the final `loadMissing` call in `BrowseCatalogLoader.refreshRoot`.
2. **A page read as an account is cleared (skeleton) and page 1 read again when the account changes
   or signs out**, rather than kept on screen while reloading. Rule 10's "never blank" yields to "one
   account's page must not show under another". Signed-out pages are kept while reloading after a
   sign-in. To keep every page on screen instead, map `ClearAndReload` to the `ReloadKeepingPage`
   branch in `FandomWorksScreen`.
3. **A session refresh for the same account (generation moves, same username) reads nothing** unless
   a read was in flight, because the page is that account's. To reload on every generation change,
   return `ReloadKeepingPage` when the generation differs from the page's `sessionGeneration`.
4. **The works page's pull keeps reloading the page on screen**, not page 1 as iOS does (existing
   Android behaviour, kept). Change `refresh()` to read page 1 to match.
5. **`FandomWorksScreen` takes the auth state** (`AO3AuthRepository.state`) besides the generation:
   a sign-in moves the generation when it starts and sets the account later without moving it again,
   so the generation alone missed the end of a sign-in. Remove the `authState` parameter to go back.
6. **"Visible" is the categories laid out in the list** (`LazyListState.layoutInfo.visibleItemsInfo`),
   iOS's `onAppear`/`onDisappear` set. They can differ by a card at the edges.

## Possible iOS bugs (not fixed)

1. `NativeBrowseView.swift` `FandomWorksView` / `TagWorksView`: `.onChange(of: auth.sessionGeneration)`
   only cancels Rank Top 100. The page read with `auth.authenticatedRequest()` stays on screen after
   sign-out or an account switch (restricted works of the previous account included) until the reader
   pages, filters or pulls.
2. `MediaBrowserView.swift`: `.task { if categories.isEmpty { await load() } }` and `refresh()` only
   refreshing visible categories (first four when none is visible yet) mean a category whose first
   `loadMissing` read failed keeps no counts until Browse is rebuilt, and after a failed first load a
   successful pull fills only the first four cards.
3. `FandomFamilyExactCountCache` (both platforms) stores the exact family total from an
   authenticated union, so after signing out the fandom list can show a total that includes
   restricted works. A figure, not a page; left as is on Android for parity.

## Not changed (outside this package)

- Search's pull to refresh does not lift the maintenance hold, and a Search results page kept
  across a sign-out shows the previous account's page (pre-existing, same shape as possible iOS bug 1).
- The Android copy of the networking policy is not edited (rule: only `android/` and this note).

## What I did not verify

- No local Android SDK: compile, lint and tests ran only in GitHub Actions.
- No Compose UI test drives the pull gesture on the Browse root. Since review round 1,
  `FandomWorksSessionExpiryTest` drives a works page's session effect through expiry, sign-in and
  sign-out with a fake session; account switches are still covered only through
  `FandomWorksSessionChange`.
- The order of `LaunchedEffect` runs on the first frame and the timing of auth-state emissions
  against `username()` were read from `AO3AuthRepository`, not observed.

## Device-only checks

- Signed in, a tag page shows restricted works that are missing from the same page signed out.
- Sign out (Settings) with a tag page in the back stack, go back: skeleton, then the anonymous page.
- Sign in with a fandom page in the back stack: the page stays and refreshes.
- Pull the Browse root: counts on visible cards update even within the week; offline, the cards stay.
- During AO3 maintenance, with no categories on screen (the error screen), a pull on Browse asks
  once and shows the maintenance message again. With category cards on screen, a pull during
  maintenance asks once and changes nothing on screen, with no message: iOS only logs there too.
- Signed in on a tag page, let the AO3 session expire (or revoke it on AO3 from another device),
  then tap Next: "Your AO3 session expired. Please log in again." with Try Again, and no page.
  Sign in again: the page loads in the session.

## CI

- Run 50878040497 (Android workflow) on 645ac4f8, the last code commit:
  - "Kokoro v1.0 variant (build and unit tests)": passed (`assembleDebug testDebugUnitTest`, every
    unit test, the new ones included).
  - "Build and unit tests" (`./gradlew build --continue`): 5,422 tests, 1 failed, 10 skipped. The one
    failure is `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`
    (a 5 s flow timeout in cover-art backup, on the LESSONS.md flaky list, outside this package).
    Lint and `assembleRelease` ran and passed.
  - Gate: passes (nothing outside the flaky list failed). Not rerun.
- Run 50875750320 (the first push) failed to compile one test (`Path` is `Iterable`, so `+=` on a
  list of paths meant `plus`); fixed in 645ac4f8.
- The final commit adds only this note (`docs/`), which the Android workflow's path filter skips.

## Review round 1

Adversarial review at dcb840a8: FIX, one P1 and three P3s.

- **P1-1, an expired session read the works page again anonymously and hid the refusal.** Fixed.
  `FandomWorksSessionChange.decide` now takes the auth state. On `AO3AuthState.Expired`, a page or
  a read in flight made as the account gives the new `ShowSignInError`: the screen drops the page
  and the answer of any read in flight (`loadGeneration` moves), and shows "Your AO3 session
  expired. Please log in again." (iOS `AO3Error.authenticationRequired.errorDescription`) under
  "Couldn't load works" with Try Again, reading nothing. Try Again then reads publicly on the
  reader's tap; a later sign-in reads the page in the new session. The first-load race is closed
  by a wait rule: while the auth state still names an account other than the one reads go out as
  (`clearSessionLocked` has moved the generation and dropped the session but not yet set Expired
  or SignedOut), nothing read as the account is cleared or asked again; the state's own change
  runs the effect again. A real sign-out and an account switch still clear and reload. A failed
  read answered `AuthenticationRequired` now shows the same sentence (it showed "AO3 requires
  login."), and the works page's error button reads Try Again, as iOS (it read Retry).
  Tests: `FandomWorksSessionChangeTest` (expiry with a page on screen, before the first page,
  during the generation-moved window, real sign-out, account switch, sign-in after expiry, signed-
  out page under expiry) and the new Robolectric `FandomWorksSessionExpiryTest`, which drives the
  screen with a fake session that moves the generation, drops the session, waits, then sets
  Expired, in `sessionDidExpire`'s order: expiry with a settled page on screen, expiry before the
  first page and expiry with a read in flight (Next Page) each show the sign-in error with zero
  anonymous reads (each made one anonymous read on the old code); signing in again reads in the
  session; a real sign-out still clears and reads signed out.
  Decision: a page left mid-load and shown again while the session is Expired (the screen does not
  know the account the abandoned read was made as) is read in the current state, i.e. publicly,
  as any page opened signed out. To change it, keep `requestedAccount` in `navigationEntryState`
  and treat that read as made as the account.
- **P3-1, two-category limit per pass, not per loader.** Fixed. The semaphore is a field of
  `BrowseCatalogLoader`; `twoPassesAtOnceStillReadAtMostTwoCategoryPages` starts a first-open
  `loadMissing` and a pull's `refresh` at once and sees two reads at a time, not four.
- **P3-2, maintenance device check.** Fixed: the device check now says a pull with cards on screen
  during maintenance asks once and shows no message (iOS only logs), and the message shows only on
  the error screen. A device check for the expiry was added.
- **P3-3, group-of-fandoms exact total after sign-out.** Left as a recorded follow-up (possible iOS
  bug 3 above; same on iOS; a figure, not a page). Fix later by keying
  `FandomFamilyExactCountCache` by auth scope or clearing it on a generation change.

CI: Android run 50954424000 on 22421bfd (the last code commit): "Build and unit tests"
(`./gradlew build --continue`, unit tests, lint, release build) passed, BUILD SUCCESSFUL with no
failed test, the flaky list included; "Kokoro v1.0 variant (build and unit tests)" passed. No rerun
needed. Run 50954343303 on 4a52d0ca was cancelled by the next push. This note's commit is docs only
and starts no Android run.

## Review round 2

Verdict FIX. Each finding and what was done:

- **P2-1, the wait rule covered only `SignedIn`, so a launch-time expiry still read the page
  anonymously.** Fixed. At launch the state reads `Restoring` while the saved session is already
  back and the works page reads as it; when AO3 refuses that cookie, `clearSessionLocked` drops the
  session while the state still reads `Restoring`. `FandomWorksSessionChange.decide` now also waits
  (returns `None`) when the state is `Restoring`, nobody is signed in, and a page or read in flight
  was made as the account; the state's change to `Expired` then shows the sign-in error. That
  combination exists only inside the clear (the removal-pending and no-saved-session branches never
  had a session to read as), and since P3 below the clear always finishes, so the wait cannot hold
  for good. `Restoring` with nothing read as an account, or with the saved session back, loads as
  before. Tests: `FandomWorksSessionChangeTest.anExpiryWhileTheSavedSessionIsCheckedWaitsForTheAuthState`
  (was `ClearAndReload` / `AskAgain`), and two Robolectric cases in `FandomWorksSessionExpiryTest`
  whose fake session starts at `Restoring`: a settled page when the saved session is refused, and
  the first load refused, each showing the sign-in error with zero anonymous reads (each made one
  anonymous read on the round 1 code, by reading).
- **P3 (new), a cancel inside `clearSessionLocked` left `SignedIn(A)` with no session.** Fixed in
  shared auth code. `AO3AuthRepository.clearSessionLocked` now runs the whole clear (comment
  submissions, generation, memory, durable delete and removal marker, WebView cookies) and the
  state that says why (passed in as `settle`) under `NonCancellable`. Its four callers keep their
  behaviour: the launch check's and Verify Session's `Expired` branches and `sessionDidExpire` go
  through the new `expireSessionLocked` (same state, notice and health as before), and `logout`
  sets SignedOut with the same two notices. Every caller of `sessionDidExpire` (account lists,
  collections, drafts, work and series forms, authenticated client, account view model) and of
  `logout` (account view model, Settings account page, Privacy & Data) gets the same result; only
  a cancel during the clear now finishes the clear instead of stopping half-way. A caller that is
  cancelled still sees its cancellation once the clear is done. Tests: new
  `AO3SessionClearCancelTest` cancels `sessionDidExpire` and `logout` while the store's delete is
  suspended and checks the state ends Expired / SignedOut, with the session gone and the cookies
  cleared (on the old code the cancel stopped at the delete and the state stayed SignedIn).
  Decision for DECISIONS (not written there, out of this package's files): a session clear is not
  cancellable once begun. To reverse, drop the `withContext(NonCancellable)` in
  `clearSessionLocked`.
- **Observation, Try Again sent the sheet's unapplied filters.** Fixed: the error screen's Try
  Again calls `load(current.page, loadedFilters)`, as iOS `FandomWorksView.load(page:)` reads with
  `loadedFilters`. No test added (a one-word change; the sheet's unapplied state is covered by
  A20-3's tests).

Not verified: nothing was run locally (no Android SDK); the `Restoring` window's frame timing is
read from code, not observed on a phone. Device check: with a works page open and signed in, let
the cookie expire, have Android kill the app in the background, reopen it: the page should show
"Your AO3 session expired. Please log in again." with Try Again, never an anonymous listing.

CI (round 2): Android run 50960482021 on 4fddc9f9 (the last code commit): "Build and unit tests"
(`./gradlew build --continue`, unit tests, lint, release build) passed, BUILD SUCCESSFUL in 32m with
no failed test, the flaky list included; "Kokoro v1.0 variant (build and unit tests)" passed. No
rerun needed. Run 50960342281 on 72efc5d9 was cancelled by the next push. Note commits are docs only
and start no Android run.
