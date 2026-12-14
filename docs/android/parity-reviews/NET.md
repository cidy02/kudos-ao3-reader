# NET: AO3 request budget, feature tags and batched update checks

Branch `claude/android-parity-net` (merges audit items DATA-10 and WORK-15).
Policy followed: `docs/AO3_NETWORKING_POLICY.md`.

## What changed and why

| Area | Android before | Android now | iOS source followed |
| --- | --- | --- | --- |
| Rolling budget | none | at most 40 request starts in any 60 s, on top of the 0.6 s spacing and 3 slots | `Services/AO3Client+Budget.swift` (`budgetedStart`), `AO3Client.swift` `pace()` |
| Budget notice | none | logged once per window (or "backlog" when a wait passes 5 s); `budgetNoticeCount` seam | `AO3Client.swift` `pace()` |
| Automated-read tags | one plain User-Agent | `AO3UserAgent.value(feature)` = plain value with `; feature=…; <phrase>)` before the closing bracket; all eight iOS tokens and phrases | `AO3AuthService.swift` `AO3AutomatedFeature`, `AO3RequestDefaults.userAgent(feature:)` |
| Update-check gap | none | 3 s between update-check starts (`update-checks` and `update-search`), claimed before the global pacer on every attempt | `AO3Client.swift` `paceUpdateCheck()` / `performFetch` |
| Works per pass | every due work | 15, most recently read first, never-read last; the rest stay unstamped | `WorkUpdateChecker.swift` `maxPerPass`, `dueWorks` |
| Batched search | one `/works/{id}` read per work | one `/works/search` read per up to 25 works (`(id:A OR id:B) AND revised_at:>=YYYY-MM-DD`, 1 UTC day margin; no date when any work was never checked or never seen by search), page 2 only when needed, per-work fallback for works search cannot see or batches whose search failed | `AO3WorkUpdateSearch.swift`, `WorkUpdateChecker.swift`, `AO3Client.swift` `updateSearchPage` / `parseUpdateSearchPage` |
| Seen store | none | `WorkUpdateSearchSeenStore`, seen and invisible id lists, 500 each, least recently used dropped | `AO3WorkUpdateSearch.swift` `WorkUpdateSearchSeenStore` |
| Maintenance / 403 in a pass | stamped and went on | end the pass with nothing stamped, so the works are checked again once AO3 is back | `WorkUpdateChecker.swift` `checkPerWork`, `runSearchBatch` |

Unchanged: 0.6 s spacing, 3 concurrent slots, no retry on writes, 429 and
maintenance handling, the 6-hour per-work throttle, and the version check in
`android/Scripts/check-invariants.sh` (passes).

Files: `network/ao3/AO3UserAgent.kt` (feature enum, coroutine-context tag),
`AO3NetworkConfig.kt` (budget and gap settings), `AO3RequestCoordinator.kt`
(budget, notice, update-check gap), `AO3Client.kt` (tag read in the caller's
coroutine, applied per attempt), `search/AO3WorkUpdateSearch.kt` (new),
`search/AO3SearchParser.kt` (`parseUpdateSearchPage`),
`work/AO3WorkMetadataRepository.kt` (`updateSearchPage`),
`works/WorkUpdateChecker.kt`, `home/HomeViewModel.kt`, `home/HomeScreen.kt`.

## Tests added

- `AO3RequestBudgetTest` mirrors `KudosTests/AO3ClientBudgetTests.swift`
  (under limit, exactly at limit, start exactly a window old, unsorted input,
  kept list drops old starts, budget off, 100 back to back, 41st request waits,
  45 concurrent callers, cancelled and maintenance-held waits give their slot
  back, one notice per window).
- `AO3FeatureUserAgentTest` mirrors the token, phrase and exact-string checks of
  `AO3RequestDefaults` and the User-Agent / pacing part of
  `WorkUpdateCheckerTests.productionFetchSendsUpdateChecksUserAgentAndPacesThreeSecondsApart`;
  also checks a caller's header cannot replace the User-Agent and a maintenance
  hold stops an update check before its 3 s wait.
- `AO3WorkUpdateSearchTest` mirrors `KudosTests/AO3WorkUpdateSearchTests.swift`
  (query and address for 1, 25 and 26 ids, date margin, never-checked and
  unprobed batches, fixture resolution, page validation, seen-store order and cap).
  Fixture `ao3_update_search_results.html` is copied from `KudosTests/Fixtures`
  (invented content).
- `WorkUpdateCheckerBatchTest` mirrors `WorkUpdateCheckerTests`
  (`capsPassAtFifteenMostRecentlyReadFirstAndLeavesSixteenthUnstamped`,
  `productionFetchSendsUpdateChecksUserAgentAndPacesThreeSecondsApart`,
  `cancelledPassDuringThreeSecondPaceStopsWithoutStamping`) and the Home cases of
  `AO3WorkUpdateSearchTests` (one search for a batch, upgraded batch runs
  unfiltered once then filtered, never-seen work falls back per work, evicted id
  falls back, failed search falls back for the whole batch), plus maintenance and
  403 stopping the pass.

All tests use fake clocks and an OkHttp interceptor that answers locally; none
reaches the network.

## Decisions (and how to reverse them)

1. **Budget lives in `AO3RequestCoordinator`**, Android's single pacer, rather
   than a separate type. Settings are in `AO3NetworkConfig`
   (`requestBudgetLimit`, `requestBudgetWindowMillis`, `updateCheckSpacingMillis`);
   0 turns either off.
2. **Feature tag travels as a coroutine-context element** (`withAO3Feature`),
   read before the coalescer so it survives the coalescer's own scope. A read
   that joins one already in flight shares that read's User-Agent, as on iOS.
   POSTs are never tagged. The wrapper keeps cancellation as a direct call has
   it: a finished read is returned even if the caller was cancelled meanwhile,
   and a block that cancels its own job cancels the caller. To drop the
   wrapper, pass the feature as an argument to `AO3Client.get` instead.
3. **Per-work maintenance/403 now stop the pass without stamping** (iOS parity).
   Before, Android stamped every failure. Other failures still stamp.
4. **A successful read with blank chapters still stamps** (Android's earlier
   behaviour, kept to avoid re-reading the same page every visit). iOS does not
   stamp there; to match it, drop the blank-chapters stamp in
   `WorkUpdateChecker.checkPerWork`.
5. **Seen store is in SharedPreferences `work-update-search`**, device-local.
   App backups already exclude app data, so it is not restored onto a new phone;
   the first pass there runs unfiltered, which is the safe direction.
6. **`searchBatch` defaults to null** in `WorkUpdateChecker` (per-work only, as iOS
   when only `fetchTags` is injected); Home passes
   `AO3WorkMetadataRepository.updateSearchPage`. Demo mode answers `/works/search`
   with a tag page, so it falls back per work.
7. **`dueWorks` also requires an AO3 id**, so a work without one does not use up
   one of the 15 places.
8. Not ported because Android has no counterpart: iOS's skip for works covered by
   mail alerts, `shouldResumeStacking`, and the insights events.

## Tags on other automated reads

Android's only automated AO3 reads today are the update checks, now tagged
`update-search` (batched) and `update-checks` (per work). Rank Top 100, queue
source counts, followed-tag feeds, saved-series checks, hit counts and
favourite-author search either make no automated request on Android or do not
exist yet; the enum carries their iOS names so they can be tagged when ported.

## Found, not changed

- Android's search blurb parser does not read the restricted lock image
  (`h4.heading img[title=Restricted]`, iOS `hasRestrictedIcon`), so
  `AO3WorkSummary.isRestricted` stays false for locked works in search results.
  The fixture assertion for it was left out of the Android test.

## Outside NET, in its own commit

- `ManifestStagingTest` (backup) did not compile on the base branch
  (`readingSessions` and `annotations` became nullable in 9771d622), so no
  Android unit test ran on CI there. Commit 85218198 adds `.orEmpty()` to its two
  lines; drop it if the base fixes this another way.

## Not checked here / phone checks

- No Android SDK locally: built and tested only on CI.
- On a phone: a Home visit with 30 or more in-progress works should check only
  15 of them, with one `/works/search` read and any per-work fallback reads at
  least 3 s apart; leaving Home mid-pass should leave the unread works unstamped.

## CI

Android workflow, final code commit fb456899: run 49210065372, attempt 2,
`failure`, for reasons outside NET, all also present or explained on the base:

- `lintDebug`: 19 errors, first `support/ShakeDetector.kt` (base: 19 errors).
  Warnings 125 against the base's 123; the full report could not be read here.
- `packageRelease` fails as on the base.
- Unit tests: 3681 run, 91 failed. 88 are Robolectric classes that could not
  download their Android jar on the runner (`MavenArtifactFetcher`), the rest
  are `ManifestRound2Test`, `ManifestRound5Test` (backup) and
  `LibraryHistoryScreenTest.bulkDeleteStillAsksWhenSingleWorkDeleteConfirmationIsOff`.
  No NET or networking test failed.
- Earlier run 49206462369 (commit 85218198) ran all 4210 tests with 4
  failures: the two backup tests, `SettingsA66ParityTest` (a storage
  `IOException`) and `WorkUpdateCheckerTest.cancellationStopsTheSweepAndOnlyACompletedFetchIsStamped`,
  which fb456899 fixed and which passed in the final run.

The iOS/general `CI` workflow passed on every commit.
