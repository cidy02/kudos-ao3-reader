# WORK-14: Own-profile extras (Posting as, Works / Series / Drafts segments, Stats)

Package: WORK-14 (`docs/android/PARITY_AUDIT.md`, branch `claude/android-parity-audit`).
Branch: `claude/android-parity-work-14`, cut from `claude/android-parity-wave2` (eab4b0a9), which holds WRITE-7.

## What changed and why

iOS files followed (under `kudos-ao3-reader/`):

- `Features/Authors/YourWorksSegment.swift` (`YourWorksSegment`, `YourWorksSegmentControl`).
- `Features/Authors/AuthorProfileView.swift`: `accountHeader`, `postingPseud`, `yourWorksCountText`,
  `yourSeriesCountText`, `yourDraftsCountText`, `isOwnWorksOrSeries`, `isShowingDrafts`, `isShowingStats` and the
  menu's Stats item.
- `Services/AO3AuthorProfileService.swift` (`selectTab`).
- `Features/Writing/WritingStatsView.swift` (`WritingStatsView`'s totals, loading, error and empty states,
  `WritingStatsTotalsPanel`).
- `Services/AO3AuthService.swift` (`preferredPostingPseudName`), `Services/AO3AccountListCountsCache.swift`
  (`displayText`).

Changes under `android/app/src/main/java/io/github/cidy02/kudos/`:

- New `author/YourWorksSegment.kt`: `YourWorksSegment` (titles "Works · 6", a blank count leaves the label),
  `YourWorksFacts` (the segment figures, the posting pseud and the rule that drops the counts line when it repeats
  "Posting as"), `YourWorksSegmentControl` (a glass track in a row; a column with wrapping titles at accessibility
  sizes; spoken as "Your Works Sections", each segment a selectable tab) and `YourWorksPostingLines`.
- `author/AuthorProfileScreen.kt`, on your own Works (any scope) and Series opened as a list (iOS
  `isOwnWorksOrSeries`; not the overview, not the dashboard, not Bookmarks or About):
  - "Posting as <pseud>" above the counts line. The pseud is the page's pseud, else the "Posting As" choice
    (`AO3PostingPseudStore`, the same store Writing Studio's pseud menu writes), else the account name. When the counts
    line is only the name (before the counts load, or on Series) it is not printed a second time.
  - The Works · N / Series · N / Drafts · N control under the pseud selector. Works and Series switch the list in place
    (iOS `selectTab`): a list already read is shown again with no request, one not yet read is read once, and leaving
    the Gifts list (opened from the overview's See All) goes back to the plain works. Drafts is never selected and
    opens the drafts screen (`Routes.WritingDrafts`). Each figure is the first known of AO3's dashboard link count,
    the in-session count cache, and the rows already loaded (Series also the dashboard's recent series); Drafts is the
    dashboard's "Drafts (N)" link, then the cache. Figures are grouped ("1,204", "1,200+").
  - The More menu's Stats, on your own account's page (not a pseud's), on Works, not on the dashboard, as iOS. It sits
    after the layout items and before Open on AO3.
- New `writing/WritingStatsScreen.kt` and route `Routes.WritingStats` ("Stats", tab bar hidden): iOS
  `WritingStatsView`'s totals panel (Hits and Kudos large, then Comment Threads, Bookmarks, Subscriptions, User
  Subscriptions and Word Count; a figure AO3 leaves out is left out), "Loading stats…", the error with Try Again, and
  "No stats for this year" / "AO3 has no posted-work statistics for this selection." when AO3 gives no figures.
- `app/AppNavHost.kt`: both author-profile destinations (the author route and Account › My Works) pass Drafts,
  Stats and the posting-pseud store; the Stats destination reads `/users/<you>/stats` through
  `AO3AuthorRepository.loadOwnStats`.

### Agreement with WRITE-7

The Stats screen reads the same kept stats page (`AO3PageCache.Kind.Stats`, 5-minute TTL) as the line under your Works
("12 works · 248,400 words · 3,812 kudos") and Writing Studio's Stats glance and interim Stats section, so the three
show the same figures. "Posting as" reads the same `AO3PostingPseudStore` that Studio's pseud menu writes, so choosing a
pseud in Studio changes the line here. WRITE-7's hidden "Stats by Work" item stays hidden (decision 2).

### Networking

One new read, only on a tap: opening Stats reads the account's own stats page through `AO3AuthorRepository` (the
existing cache, pacing and User-Agent). Try Again reads past the kept page. Switching segments reads a list only the
first time it is shown, as iOS; Drafts and Stats only navigate. Nothing is prefetched.

## Tests added

- `author/YourWorksSegmentTest.kt` (JVM): iOS `YourWorksSegmentTests` (all four: with counts, without, blank count,
  formatted counts); the figure order for Works, Series and Drafts (dashboard, cache, loaded rows, recent series; a zero
  floor is no count, an exact zero is); the posting pseud order; the repeated-name rule; the totals panel's order.
- `author/YourWorksSegmentScreenTest.kt` (Robolectric, bundled demo pages, no network): the posting line from the store
  and from the account name; the three segments and their selection; Series in place and back to Works with no second
  read of either list; Drafts opens and is never selected; own Series opens on Series; Stats on own Works opens Stats,
  and is absent on Series and on another author's page, which has no posting line or segments.
- `writing/WritingStatsScreenTest.kt` (Robolectric): the totals, the empty state, failure then Try Again (which reads
  past the kept page), and the signed-out message.
- `author/OwnWorksScreenTest.kt`: own Series now shows "Posting as AO3_Reader" and the bare name no longer appears
  under it (iOS `accountHeader`).

The audit names `AO3AuthorProfileTests.swift` and `AO3AuthorProfileOverviewTests.swift`; neither tests the segments,
the posting line or Stats (they cover routes, parsing, loading and the overview), so the iOS tests mirrored are
`YourWorksSegmentTests`. The REGRESSION_TEST_MATRIX "Native author profiles" row is covered by the screen tests above.

## Decisions, and how to reverse each

1. **Stats opens an interim Stats screen with the account totals.** iOS pushes `WritingStatsView`, which also has a
   year menu, By Fandom / Flat grouping, sorts and per-work rows. Android parses only the totals from the stats page;
   the per-work parse and the full screen belong to WRITE-11 (Studio Stats). WRITE-11 should replace the body of
   `WritingStatsScreen` (same route), so this item and Studio's "Stats by Work" open the same screen. To send Stats to
   Writing Studio's Stats section instead, change `onOpenStats` in `AppNavHost` to select `StudioSection.Stats` and
   navigate to the Writing tab.
2. **WRITE-7's "Stats by Work" stays hidden.** It promises per-work figures the interim screen does not have. To show
   it, pass `onStatsByWork = { navController.navigate(Routes.WritingStats) }` in the Writing tab's actions.
3. **Drafts and Stats are left out when their callbacks are not given** (previews, tests and any future caller), rather
   than shown doing nothing. Both production call sites give them.
4. **Android's Gifts list selects no segment**, as iOS's Gifts tab: on Android Gifts is the Works list in the Gifts
   scope, so "Gifts" is the page opened from the overview's See All while it still shows gifts (`showsGiftsDestination`).
   Picking Gifts from the scope chips on your Works keeps Works selected, as iOS's `selectWorksScope`. To select Works
   there too, set `worksSelected = tab == AuthorTab.Works`.
5. **The title above the control stays the tab's name** ("Works" / "Series"), as Android's account header already
   drew it; iOS's navigation title reads "Your Works" on Works. Not changed here, to keep the header's existing tests.
6. **Figures are grouped locally** (`YourWorksFacts.display`), matching iOS's `displayText` ("1,204", "1,200+").
   Android's shared `AO3AccountListCountsCache.Count.displayText` prints no grouping; it is left alone because other
   screens and tests read it.
7. **The Stats screen follows iOS `WritingStatsView`, not the Studio Stats section**, so its copy differs from
   WRITE-7's interim Studio section where the two iOS screens differ: "Word Count" (iOS `WritingStatsTotalsPanel`) where
   Studio says "Words", and "No stats for this year" where Studio says "AO3 has no posted-work statistics yet." The
   figures are the same, from the same kept page. To make them read alike, change the labels in
   `WritingStatsTotals` (and the iOS-side screens would then differ from iOS).
8. **The control's look**: iOS's glass track with the selected segment on the card surface, 15 sp titles, 32 dp
   minimum height; a column with wrapping titles above font scale 1.3 (`isAccessibilityFontScale`).

## Possible iOS bugs (not fixed)

- `yourWorksCountText` and `yourSeriesCountText` read `AO3AccountListCountsCache`'s plain account counts even on a pseud's
  page (`isOwnProfile` compares the user name only), so a pseud's Works segment can show the whole account's count
  until the pseud's own dashboard figure is read. Android does the same.
- The Stats item also appears on your own profile's overview (`isOverview` is not in its condition, and the overview's
  `selectedTab` defaults to Works). Android matches; if it is meant only for the Works list, add `!isOverview` on both.

## Device-only checks (not run; no device or emulator here)

- The segment control at the largest text size (the column layout and wrapped titles), and with a long pseud in
  "Posting as".
- TalkBack: "Your Works Sections", each segment read with its count and selected state.
- Drafts from the segment and back; Stats from the menu and back; switching Works / Series with a slow connection.

## What was not verified

- Nothing was run on a device or emulator; only Robolectric and JVM tests in CI.
- That the overview's Stats item behaves as iOS on a real account (it appears on your own overview, as iOS; see the
  possible iOS bug above). Checked by reading only: the overview's `tab` defaults to Works on both platforms.
- "Share Profile" was left as it was, outside this package. Noticed while reading: iOS shows it only on your own Works
  and Series (`isOwnWorksOrSeries`), before Open on AO3; Android shows it on every profile page, after Open on AO3.
  A follow-up row could match it.
- Other tests that open your own Works were not read one by one; the full suite ran in CI (see "Review round 1").

## Not done

- The Stats screen's year menu, grouping, sorts and per-work rows (WRITE-11 with the per-work parse).
- The "Your Works" navigation title (decision 5).

## CI

The first round's note recorded no run (the review's P3). The run for the fixed branch is in "Review round 1".

## Review round 1

An adversarial review (verdict FIX: two P2s, no P1) found the following. Each with what was done.

- **P2: a pseud picked after switching segments put the page back on its opening tab.** `tab` was kept per
  `route.id` and session generation, so a new pseud (or a new session) started a fresh `tab` at `initialTab`:
  My Works > Series > pick a pseud showed that pseud's Works and read its works list. iOS `selectScope` and
  `resetForAuthenticationChange` keep `selectedTab`. Fixed: `tab` is now kept for the page
  (`profile-tab:<user>:<opening pseud>`), so it survives a pseud and a session change, and going back to the first
  pseud no longer brings back a tab from the old key. The same reset hit the Gifts list: a pseud change after
  leaving Gifts went back to Gifts (the scope's initial value is the See All's scope). iOS `resetWorksScoping`
  keeps Gifts only while the Gifts tab shows, so leaving Gifts is now remembered for the page (`leftGifts`) and the
  next pseud's scope starts on the plain works. Leaving Gifts for Series now also drops the gifts already read (iOS
  `selectTab` empties `works`), so Works afterwards reads the plain list instead of showing the gifts as Works.
  Test: `YourWorksSegmentScreenTest.aPseudPickedAfterSwitchingToSeriesStaysOnSeries` (Series stays selected, the
  pseud's series is read and its works are not; it fails on the old code, which selected Works and read
  `/pseuds/NightShift/works`).
- **P2: the "no second read" test could pass with the feature broken, and depended on test order.** The screen's
  repository used `AO3PageCache.shared`, which the class never cleared, so a second read was a cache hit the test
  did not count, and a series page cached by an earlier test made `assertEquals(1, /series)` see 0. Fixed: the class
  clears the shared cache in `@Before`, and its repository gets its own `AO3PageCache(ttlMillis = 0,
  staleMillis = 0)`, which keeps nothing, so every list asked for again is a request the fake counts. The test now
  also checks no series read before the tap, and both counts after the last switch.
- **P3: Stats was offered on the Gifts list.** iOS's condition is `selectedTab == .works`, false on its Gifts tab.
  Fixed: `!showsGiftsDestination` added. Tests: `statsIsLeftOutOnTheGiftsList`,
  `leavingTheGiftsListForWorksOffersStatsAgain`.
- **P3: the Works segment's last count fallback counted whatever list `works` held.** Fixed: the loaded rows count
  only while they are the plain works list (Works scope, no fandom). Note: iOS's `yourWorksCountText` falls back to
  `model.works.count` in any scope, so iOS can show the same wrong figure on its Gifts tab or In collections; this
  is a small, deliberate difference (recorded as a possible iOS bug). To match iOS exactly, pass
  `works?.works?.size ?: 0` again.
- **P3: Stats said "AO3 requires login." while the sign-in was still restoring.** Fixed: `WritingStatsScreen` takes
  `restoring` (from `AO3AuthState.Restoring` in `AppNavHost`) and stays on its loading state without reading, as
  the drafts screen does. Test: `WritingStatsScreenTest.whileTheSignInIsRestoringItWaitsAndDoesNotAskForALogin`.
- **P3: `reloadToken` was saved, so a restored screen read past the kept page without a tap.** Fixed: it is kept with
  `remember`. Test: `aRestoredScreenAfterTryAgainReadsTheKeptPage` (`StateRestorationTester`: after Try Again, a
  restore reads with `bypassCache = false`).
- **P3: the CI section pointed to a section that did not exist.** Fixed: the run is recorded below.
- **P3 (cosmetic): "Loading stats…" was plain text.** Fixed, as it was small: a spinner beside the label (iOS
  `ProgressView`), as the drafts screen draws it.
- **P3 (device check): "Your Works Sections" on a non-merging container is probably not spoken by TalkBack.** Left as
  a follow-up: it needs a TalkBack check on a phone before choosing between a traversal group with a heading and a
  pane title.

Still not verified: device behaviour (TalkBack on the segments, the largest text size, switching on a slow
connection); the pseud test uses the demo dashboard with its two pseud links rewritten to your account.

### CI (round 1)

Run 50707802399 (bc6735bb), first attempt: 5299 tests, 2 failed per job. Build and unit tests:
`OwnWorksScreenTest.aSavedBulkEditReadsTheListAgainFromAO3` (flaky list; `IndexOutOfBoundsException` in a lazy
list's measure, the same test that fails on the wave2 base run 50622764079 and the LIB-5 run 50622733694) and
`CoverArtBackupTest` (flaky list). Kokoro variant: `SettingsSet1ParityTest` (flaky list) and
`QueueSectionsScreenTest.sortOpensSortNewAndKeepSortsTheWork` (LIB-5's swipe-hint wait at line 140; not on the
flaky list, outside this package, and it failed the same way on this branch before round 1, run 50673063058).
Failed jobs rerun three times (the most the gate allows):

- Attempt 2: each job failed only `QueueSectionsScreenTest.sortOpensSortNewAndKeepSortsTheWork` (as above).
- Attempt 3: Kokoro failed only `SettingsSet1ParityTest` (flaky list); QueueSectionsScreenTest passed. Build and unit
  tests ran out of test heap (`OutOfMemoryError` in `ManifestRound4Test`, `ManifestRound5Test` and
  `CommentsViewModelDraftTest`; 5017 of 5299 tests ran), as the LIB-5 run 50622733694 did; no WORK-14 test involved.
- **Attempt 4 (final): passes the gate.** Build and unit tests: 5299 tests, 1 failed, `Parity3hgControlsTest`
  (flaky list; "performMeasureAndLayout called during measure layout"). Kokoro variant: 5299 tests, 1 failed,
  `SettingsA66ParityTest` (flaky list). Nothing outside the flaky list failed, and every WORK-14 test passed in
  every attempt.

For the orchestrator: `QueueSectionsScreenTest.sortOpensSortNewAndKeepSortsTheWork` (LIB-5) failed in three of the
eight job runs of run 50707802399 (and the Kokoro job of run 50673063058) and passed in the rest; it waits 5 seconds for the swipe hint inside the Sort New
dialog. It looks like a timing flake under load, not a WORK-14 effect (this package touches nothing in the queue
screens); a candidate for the flaky list or a longer wait in LIB-5's test.

Final CI: run 50707802399 (commit bc6735bb), attempt 4: pass by the gate (only flaky-list tests failed).
