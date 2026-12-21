# WORK-14 adversarial review (branch claude/android-parity-work-14 @ e615c72d, base eab4b0a9)

Verdict: FIX (two P2s, small; no P1)

## Findings

P2 - author/AuthorProfileScreen.kt:149 (with :933 and :523)
Changing pseud after switching segments drops the segment back to the page's opening tab.
`tab` is a navigationEntryState keyed by `route.id`, and the pseud selector sets `route = it`, so a new key starts at
`initialTab`. Before WORK-14 the own Works/Series page could not change tab in place, so this never showed; now it can.
Scenario: Account > My Works (initialTab Works), tap Series, pick a second pseud: the page shows that pseud's Works with
Works selected and reads its works list. iOS `selectScope` keeps `selectedTab` (Series). Same reset on a session-generation
change. Switching back to the first pseud then restores Series from the old key, which is inconsistent.

P2 - test/.../author/YourWorksSegmentScreenTest.kt:123-142 (class at :42 has no cache reset)
The "no second read" test cannot fail if the feature is broken, and it depends on test order.
The repository uses the default `AO3PageCache.shared` (5-minute TTL, scope = username + generation) and the class never
clears it (other author tests do, in @Before). If `selectOwnTab` re-ran `loadTab` every time, the second Works read would
be a cache hit, `client.get` would not be called, and `worksReads == requestCount("/works")` would still pass. Conversely,
if an earlier test in the same Robolectric sandbox (ownSeriesOpensOnTheSeriesSegment, statsIsLeftOutOnSeries,
OwnWorksScreenTest series tests) cached `/users/AO3_Reader/series` within 5 minutes, `assertEquals(1, requestCount("/series"))`
sees 0 and fails. Fix: clear the shared cache in @Before and give the repository its own AO3PageCache, or assert on
loadTab calls rather than HTTP gets.

P3 - author/AuthorProfileScreen.kt:724
Stats shows on the Gifts list opened from the overview's See All.
Android's Gifts is `tab == Works` in the Gifts scope; iOS's condition is `selectedTab == .works`, which is false on the
Gifts tab. Scenario: own overview > Gifts See All > More: Stats is offered; on iOS it is not. Add `!showsGiftsDestination`
(or scope != Gifts) to match.

P3 - author/AuthorProfileScreen.kt:945
The Works segment's last fallback counts whatever list `works` holds.
`works?.works?.size` is the Gifts, In-collections or fandom-filtered list when that scope is showing (iOS keeps
`model.works` for Works only). Only reached when the dashboard figure and the count cache are both missing (header
present but no "Works (N)" link, or cache empty), so low impact.

P3 - writing/WritingStatsScreen.kt:88-94
While auth is Restoring (cold start or process restore onto Stats) `signedIn` is null, so the screen shows
"AO3 requires login." with Try Again until SignedIn arrives and the key changes. The Drafts screen waits out
`AO3AuthState.Restoring`; Stats should too.

P3 - writing/WritingStatsScreen.kt:85
`reloadToken` is rememberSaveable, so after one Try Again any recreation (process restore, or a saved back stack restored)
runs `load(true)` and reads AO3 past the kept page without a tap. Config changes are handled in the manifest, so rotation
is not affected. Keep the token in `remember`, or reset the bypass after it is used.

P3 (PLAUSIBLE, device check) - author/YourWorksSegment.kt:126
"Your Works Sections" is a contentDescription on a non-merging container with focusable children. Compose only focuses a
non-merging node when it is a leaf, so TalkBack probably never speaks the group label (iOS reads it on entering the
group). Needs a TalkBack check; a traversal group with a heading, or a pane title, may be needed.

P3 - docs/android/parity-reviews/WORK-14.md:137-139
The CI section says "See the final section below, filled in after the last run", but there is no such section. The note
claims the full suite passed in CI without recording a run.

P3 (cosmetic) - writing/WritingStatsScreen.kt:106-109
"Loading stats..." is plain text; iOS uses ProgressView (spinner and label).

## Checked and found sound
- Networking: Stats reads only after the menu tap; the segments read a list only the first time; Drafts and Stats only
  navigate; superseded loads are cancelled (`tabTask?.cancel()`); Stats goes through AO3AuthorRepository.loadOwnStats
  (own account, not a pseud, through the page cache and the existing client). No prefetch.
- WRITE-7 agreement: Studio (`WritingScreen.kt:229`), the Works line and the Stats screen all call loadOwnStats with
  AO3AuthorRoute(<signed-in name>) and so share the same cache key. `onStatsByWork` is still not passed anywhere.
  "Posting as" reads the same AO3PostingPseudStore map with the same key normalisation (trim + lowercase).
- Privacy: the new UI shows counts, a pseud name and account totals only; no work titles, ratings or covered content. The
  Series list switched in place uses the same tab-driven body as the Series route.
- Routes: WritingStats is registered only on the main graph; AuthorProfile and AccountList are not account-sheet routes,
  so it cannot be called from the sheet graph. It has a PushedTopBar ("Stats"), so top padding 8dp is right.
- Copy: segment titles, "Posting as", Stats labels, empty, loading and error copy match iOS WritingStatsView.
  `YourWorksFacts.display` matches iOS `displayText` (grouping, a zero floor is not a count).

## Possible iOS bugs from the builder's list
1. Pseud page Works/Series counts fall back to account-wide cache: CONFIRMED in code (AuthorProfileView.swift:492-520 reads
   AO3AccountListCountsCache with no pseud check). It only applies when the pseud dashboard's own "Works (N)" link is not
   available (before the header loads, or if AO3 leaves it out), since `header.listCount(for:route:)` comes first.
2. Stats on own overview: CONFIRMED in code. AuthorProfileView.swift:1181 has no `!isOverview`, and AO3AuthorProfileModel
   `selectedTab` defaults to `.works` (AO3AuthorProfileService.swift:166). Whether it is a bug depends on intent.
   Android's line 724 matches it.

## Not checked
- No build or tests run (no Android SDK here); CI result not seen (not recorded in the note, and I did not query GitHub).
- Device behaviour: large-text column layout, TalkBack, slow-connection switching.
- Robolectric test order in practice (the P2 order dependence is from reading the code).

---

# WORK-14 adversarial review, round 2 (branch @ 8d7854f8; fix round = e615c72d..8d7854f8)

Verdict: LAND (round 1's two P2s are fixed; three new P3s, none blocking)

The code fix is one commit (bc6735bb); the three after it touch only docs/android/parity-reviews/WORK-14.md
(`git diff --stat bc6735bb HEAD`), so the CI run recorded for bc6735bb covers the code at HEAD.

## Round 1 findings

1. P2, tab reset on pseud/session change: FIXED. AuthorProfileScreen.kt:151 keys `tab` on
   `profile-tab:<user>:<initialPseud>` (no route.id, no generation). That matches iOS: `selectScope`
   (AO3AuthorProfileService.swift:388-409) and `resetForAuthenticationChange` (:1170-1182) never touch `selectedTab`.
   After a pseud change the new key's header is null, so loadHeader runs and the header effect (:571-578) calls
   `loadTab(tab = Series)`. So the pseud's series is read, not its works: still one read, and only on a tap. Going
   back to the first pseud no longer brings back a different tab. `leftGifts` (:154, :165-166) stands in for iOS
   `resetWorksScoping` (:447-449): Gifts is kept only while Gifts shows. Leaving Gifts for Series now sets
   `works = null` (:536), as iOS `selectTab` empties `works` (:371-378). An in-flight gifts load can't write over
   it, because loadTab and the kept-page path both bump `loadGeneration` and cancel `tabTask`, and `current()`
   checks `tab == target`. This applies to every author page, not only your own; iOS keeps the tab everywhere too.
2. P2, "no second read" test unable to fail and dependent on test order: FIXED. @Before clears `AO3PageCache.shared`
   (YourWorksSegmentScreenTest.kt:58). The repository gets `AO3PageCache(ttlMillis = 0, staleMillis = 0)`. In
   AO3PageCache.kt:49-50 and :60, freshUntil == staleUntil == insert time, so `value()` drops the entry and never
   serves it, even with a frozen clock. A `loadTab` that ran again would reach `client.get`, and
   `assertEquals(worksReads, requestCount("/works"))` would fail. The test also now asserts zero series reads before
   the tap.
3. P3, Stats on the Gifts list: FIXED. Line :735-737 adds `!showsGiftsDestination`, matching iOS
   AuthorProfileView.swift:1180-1181 (`selectedTab == .works`). `statsIsLeftOutOnTheGiftsList` fails on the old code.
4. P3, Works count fallback counted any list: FIXED (:957-959). This now differs from iOS on purpose: iOS
   `yourWorksCountText` (AuthorProfileView.swift:500-502) counts `model.works` in any scope. The difference is
   recorded only in the round-1 bullet (WORK-14.md:166-171), not where that bullet says (see new P3 c).
5. P3, Stats asked for a login while Restoring: FIXED. WritingStatsScreen.kt:84-96 has a `restoring` key and waits
   on Loading without reading. AppNavHost.kt:932 passes `account == AO3AuthState.Restoring`, a data object
   (AO3AuthState.kt:4). Restoring only shows during the restore at launch (AO3AuthRepository.kt:106), so the extra
   effect key causes no rereads. Restoring -> SignedOut restarts the effect and shows the login message, which is
   correct. Test added; the old code has no such parameter.
6. P3, saveable `reloadToken` read past the kept page after a restore: FIXED (:91, `remember`). The
   StateRestorationTester test expects `[false, true, false]`; the old code gives `true` for the third read.
7. P3, TalkBack group label: NOT FIXED, deferred on purpose, recorded in the note (needs a device check).
8. P3, CI section pointing nowhere: FIXED. Run 50707802399, attempt 4, is recorded with each attempt's failures.
   Every failure was on the flaky list, apart from LIB-5's QueueSectionsScreenTest, which the note explains.
9. P3, plain "Loading stats...": FIXED (spinner and label, :113-120).

## New findings

P3 - author/AuthorProfileScreen.kt:1185 (with :165-166 and :537)
`leftGifts` is set only by the segment taps, so leaving Gifts with the scope chip is forgotten on a pseud change.
On the Gifts destination the own-Works chip row shows (tab is Works), and the "Works" chip sets `scopeState = Works`,
which selects the Works segment and offers Stats. But `leftGifts` stays false.
Scenario: own overview > Gifts See All > tap the "Works" chip > pick a second pseud. The new key's scope starts at
`initialView.scope` (Gifts), so the page goes back to that pseud's Gifts list, the Works segment is unselected, and
it reads `/pseuds/<p>/gifts`. iOS has no such path: `selectWorksScope` is refused off the Works tab.
Fix: set `leftGifts` wherever `scopeState` leaves Gifts while `initialView == Gifts`, or derive it from
`showsGiftsDestination`.

P3 - author/AuthorProfileScreen.kt:165 (scopeState, works and the other lists kept per route key)
A pseud visited while Gifts still showed keeps its Gifts scope and its gifts list after Gifts is left on another
pseud. Scenario: Gifts See All > pick pseud B (B's key keeps Gifts and B's gifts) > back to A > Works segment
(leftGifts = true) > pick B again: B's existing ViewModel shows its Gifts list, ignoring `leftGifts`. This is the
same class of old-key inconsistency round 1 noted for `tab`, which the fix cured for tab only. It's a narrow path.

P3 (doc) - docs/android/parity-reviews/WORK-14.md:168-170
The bullet says the Works-count difference from iOS is "recorded as a possible iOS bug", but the "Possible iOS bugs
(not fixed)" section (:107-113) and "Decisions, and how to reverse each" (:78-106) don't list it. The reversal
("pass `works?.works?.size ?: 0` again") is only in the round-1 bullet. Add it to both sections.

Test coverage note (not a finding): no test covers `leftGifts` across a pseud change, or Works after Gifts -> Series
reading the plain list instead of showing the gifts. `leavingTheGiftsListForWorksOffersStatsAgain` would also pass on
the old code.

## Networking (docs/AO3_NETWORKING_POLICY.md)
Nothing in the fix round reads AO3 because a screen was shown. A pseud pick on Series reads that pseud's series in
place of its works (one read, on the tap). Leaving Gifts for Series drops the gifts, so the next Works tap reads the
plain list (on the tap). Stats reads less than before: it waits out Restoring, and a restore doesn't bypass the
cache. The test-only zero-TTL cache doesn't affect the app.

## Not checked
- No build or tests run here (no Android SDK). I did not look up the CI run; it is taken from the note.
- Device behaviour: TalkBack, large text, slow connection.
- Whether the demo dashboard rewrite in the pseud test matches a real own-account dashboard with pseuds.
