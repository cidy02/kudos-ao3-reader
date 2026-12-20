# WORK-8: Inbox parity — swipes, header, AO3 links and enrichment limits

Branch `claude/android-parity-work-8`, built on `ae5a679b` (the tip of
`claude/android-parity-wave2`). An earlier builder left uncommitted work on the view model
and a new `InboxWorkAuthors.kt`; that work was reviewed, kept and finished here.

## What changed and why

**Row swipes** (`account/AccountInboxPane.kt`). Each Inbox row is now a `SwipeActionRow`, as
iOS's `AccountInboxCommentListRow` uses `.swipeActions`:

- Leading: **Reply**, when AO3 offers a Reply for the row and it is not a tombstone.
- Trailing: **Read** or **Unread** beside the row, **Delete** at the outer edge.
- No full swipe on either side; releasing never runs an action (the shared row already works
  this way). Delete opens the existing confirmation with iOS's copy: "Delete this notification
  from your AO3 Inbox?" / "This removes the notification from your AO3 Inbox. The comment stays
  on AO3." / "Delete From Inbox". Nothing is sent from a swipe alone.
- No swipes while selecting. Read/Unread and Delete are left out while a write is running or
  when the page's AO3 form cannot send them for that row (`canPerformItemAction`), as on iOS.
- The rule is a pure function, `inboxSwipeActions`, so it is unit-tested.
- `SwipeActionRow` (`ui/subject/WorkLibraryComponents.kt`) gained an optional `shape` (default
  unchanged, 14 dp) so a row inside the joined Inbox panel keeps its square corners, and it now
  closes a side whose actions went away (selection began, a write started) instead of leaving
  an empty gap. Other callers are unaffected.

**Screen-reader actions.** A row now carries iOS's `accessibilityActions` as custom actions:
Open Chapter Comments, Reply, Copy Link, Mark Read / Mark Unread and Delete From Inbox, with
the same conditions, so neither the swipe nor the long press is needed.

**"…" menu.** As iOS's `AccountInboxScreen.toolbarContent`, the "…" is always shown: Select
(when the page can be selected) and **Inbox Settings on AO3**, which opens the native AO3
Preferences screen (`Routes.AO3Preferences`; iOS pushes `AO3PreferencesView`). Its button is now
named "More", as the other "…" buttons in the app.

**Header line.** The "N comments · N unread · N awaiting your reply [on this page] · showing X"
line already matched iOS; it is now `InboxTally` (a port of iOS `AO3InboxTally.headerLine` /
`summaryLine` / `awaitingReplyCount`) so the iOS tests can be mirrored.

**See All Comments.** Ported as `AccountInboxSeeAllRow` ("See All Comments", "N unread", chevron)
behind a new optional `onSeeAll` on `AccountInboxPane`, null in the full feed exactly as on iOS
(see "Possible iOS bugs").

**Showing cached AO3 data.** Already present on this base (`CachedAO3DataRow`); unchanged.

**AO3 links.** A comment without a work opens its AO3 page through `openExternalWeb`, which on
this base is the app's link router (`AO3LinkRouter.open`, SHELL-5 / WORK-4), as iOS's
`router.open(AO3Client.commentThreadURL(...))`. No VIEW intent filter was added.

**Work-author enrichment** (`account/AccountInboxViewModel.kt`, new
`account/InboxWorkAuthors.kt`), following AO3_NETWORKING_POLICY "Inbox metadata" and iOS
`AO3InboxModel.enrichVisibleWorkContexts` / `AccountView.knownWorkContext`:

- Local and profile data first: every library work (Recently Deleted too, as iOS's unfiltered
  query), then the signed-in account's works from its dashboard **only if that page is already
  cached**. Neither makes a request. A seed never replaces what a work page already said.
- The rest: one signed-in read of the work's own page per work (`AO3WorkMetadataRepository.
  fetchSignedIn`, the same work-metadata read iOS makes), strictly one after another, each in
  the shared client's one coordinator slot. The outer `coordinator.coordinate` (two slots and
  two spacing turns per read) is gone, and so is the read of each work's comments page.
- Signed in or not at all: no anonymous retry (policy "Comments").
- The cache (`InboxWorkAuthorsCache`) holds at most 128 works, the oldest written forgotten
  first, and only one account's and one session generation's; a same-username login starts
  empty. Each work is asked for once per page load (iOS `metadataRevision`); a cancelled read is
  forgotten so the next pass may ask again.
- A 404 skips that work and goes on; any other failure stops the page until the next page load;
  an authentication failure stops and leaves the reset to the session change. A session change
  cancels the reads and makes any late answer inert (scope checked after every await).
- Production wiring in `app/AppNavHost.kt` (`AO3InboxWorkAuthors` with the container's metadata
  repository, signed-in client, library and author repository). The library read and the cached
  dashboard's parse run on `Dispatchers.IO`.

Tests updated for the new constructor and pane parameter: `InboxFailedPageTest`,
`InboxStagedFiltersTest`, `CachedAO3PagesScreenTest` (they no longer pass an
`AO3CommentRepository`).

## iOS files followed

- `kudos-ao3-reader/Features/Account/AccountInboxScreen.swift` (toolbar, tally, stale row, See All)
- `kudos-ao3-reader/Features/Account/AccountInboxViews.swift` (`AccountInboxCommentListRow`
  swipes, `AccountInboxItemRow` accessibility actions, `AccountInboxSeeAllRow`,
  `inboxDeleteConfirmation`)
- `kudos-ao3-reader/Features/Account/AO3InboxModel.swift` (`enrichVisibleWorkContexts`,
  `storeWorkContext`, `seedWorkContexts`, `loadWorkContext`, `reset`)
- `kudos-ao3-reader/Features/Account/AccountView.swift` (`knownWorkContext`,
  `enrichVisibleInboxWorkContexts`, `openInboxItem`)
- `kudos-ao3-reader/Models/AO3InboxModels.swift` (`AO3InboxTally`, `AO3InboxTimeLabel`)
- `kudos-ao3-reader/Models/AO3CommentModels.swift` (`AO3CommentsWorkContext` initialisers)
- `docs/AO3_NETWORKING_POLICY.md` ("Inbox metadata", "Comments")

## Tests added

- `account/InboxWorkAuthorsTest.kt` (JVM): screen-order dedupe (iOS
  `AO3InboxParseTests.visibleWorkMetadataDeduplicatesInScreenOrder`); 128-entry cap and
  eviction order; attempts per page load; account and session isolation (iOS
  `sameUsernameNewGenerationForcesAFreshFetch`); seed never overrides the network; library
  authors from identities else the byline; library first then profile, no request; signed-in
  read only.
- `account/InboxEnrichmentTest.kt` (JVM, view model): local wins and each other work read once in
  order; 404 continues; a systemic failure stops and a pull to refresh retries; a kept (stale)
  page shows local authors and reads nothing; an old session's answer never reaches the new
  session (iOS `AO3InboxAccountTransitionTests.oldScopeMetadataEnrichmentCannotReachANewSession`).
- `account/InboxTallyAndSwipesTest.kt` (JVM): iOS `AO3InboxTallyTests.
  countsOnlyCommentsTheReaderCanStillAnswer`, `headerLineMarksThePageOnlyCount`,
  `AO3InboxTimeLabelTests.summaryLineNamesTheFilterExceptAll`; the swipe rule and
  `readSwipeTitle`.
- `account/InboxSwipesScreenTest.kt` (Robolectric): the "…" opens Inbox Settings on AO3; a
  trailing swipe shows Read and Delete, Delete asks with iOS's copy and nothing is posted; a
  row's screen-reader actions; Mail-style times (iOS `AO3InboxTimeLabelTests` todayShowsTheTime,
  yesterdayWeekdayAndOlderDates, relativeTextIsBucketedAndSpokenAsAO3WroteIt,
  unparseableTextPassesThrough).

The parser, pagination-failure and other account-transition tests named in the package already
have Android counterparts (`AO3InboxParserTest`, `InboxFailedPageTest`, `AO3InboxScopeFenceTest`)
and were not changed.

## Decisions (and how to reverse each)

1. **No work reads on a kept (stale) page.** iOS bumps `metadataRevision` on a cached page too and
   so tries a read while AO3 is unreachable (one, then it stops). Android shows the local and
   profile authors but makes no read until a fresh page loads. Reverse: pass
   `readsWorks = true` in the two `startWorkContextEnrichment` calls in
   `AccountInboxViewModel`.
2. **Profile works come from the cached dashboard's recent works.** iOS reads the Account hub's
   `profileModel.works`; Android has no such model on the Inbox route, so it reads the account's
   dashboard only if already cached (never a request). Reverse or widen: change `profileWorks` in
   `AppNavHost`'s `AO3InboxWorkAuthors`.
3. **Authors only.** iOS's context also fills summary fields for the thread destination
   (`needsSummaryEnrichment`); Android's Inbox only needs the byline for the badge, so a work with
   known authors is not read again. Reverse: make `InboxWorkAuthorsSource` return a fuller
   context and read when fields are missing.
4. **Authentication failure during enrichment** stops the loop and leaves the reset to the
   session change (`getAuthenticated` already expires the session). iOS resets the model and
   calls `sessionDidExpire` itself. Reverse: reset state in the `AuthenticationRequired` branch.
5. **"See All Comments" is not shown in the full feed**, as on iOS (where nothing passes
   `onSeeAll`). Reverse: pass `onSeeAll` from `AppNavHost`.
6. **"…" button name** changed from "Select Inbox Items" to "More" now that it holds more than
   Select. Reverse: the `accessibilityName` in `InboxMoreMenu`.
7. **The cached-data row on an empty page** stays as it was on this base (shown above "No comments
   yet"); iOS shows only the empty state then. Reverse: drop the
   `state.isShowingStaleCache && state.items.isEmpty()` item in the pane.

## Possible iOS bugs (not fixed; iOS is not changed here)

- `AccountInboxSeeAllRow` is unreachable: `AccountInboxScreen` builds `AccountInboxRows` without
  `onSeeAll`, and nothing else passes it, so "See All Comments" never appears.
- With a cached page shown because AO3 could not be reached, iOS's enrichment still starts a work
  read (and stops after it fails). Harmless but a wasted request while offline or throttled.
- On a cached page with no comments, iOS shows "No comments yet" without "Showing cached AO3
  data", so the reader is not told the empty list may be old.

## What could not be checked here; device-only checks

- No local Android SDK: compile, unit tests and lint ran only in CI.
- Swipe feel, the 56 px reveal threshold, and the risk of an accidental Delete (it still asks).
- TalkBack: the custom actions on each row, and that the swipe buttons are not needed.
- That opening Inbox Settings on AO3 from the Account sheet lands on AO3 Preferences.
- With a real account: that the Author badge appears for comments on your works, and the request
  count when opening an Inbox page with many distinct works (one paced read per unknown work).

## CI

Final Android run: **50570803601** on `34908be3` (the last commit touching `android/`): **success**
on attempt 2. Attempt 1: the Kokoro v1.0 job passed every test (including all WORK-8 tests);
"Build and unit tests" failed only on `SettingsA66ParityTest.downloadsUsesThePrivacyTotalIncludingCacheAndExcludingOtherFiles`,
a known flaky test not touched here (5127 tests, 1 failed, 10 skipped; lint 0 errors). The
failed job was rerun once and passed (`BUILD SUCCESSFUL`, lint 0 errors). The earlier run on
`26a37fde` (50569027891) was cancelled by the next push; its Kokoro job had failed only on the
known flaky `CoverArtBackupTest` and `ActionParityFormsTest`.
