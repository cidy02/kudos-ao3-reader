# WORK-1: Work actions write hardening (bookmark, subscribe, kudos)

Branch `claude/android-parity-work-1`, based on `claude/android-parity-merge`. Android only; no iOS file changed.

## What changed and why

iOS is the source of truth. Followed:
`kudos-ao3-reader/Services/AO3WriteActions.swift` (`giveKudos`, `toggleSubscribe`, `saveBookmark`, `workActionStates`, `readingsWriteResult`),
`kudos-ao3-reader/Features/WorkDetail/AO3WorkActionsModel.swift` (`giveKudos`, `subscribe`, `run`, `submitBookmark`, `prepareBookmark`),
`kudos-ao3-reader/Features/WorkDetail/AO3WorkActionsMenu.swift` (Kudos button),
`kudos-ao3-reader/Services/AO3Client.swift` (`hasSubscribeForm`, `parseSubscription`, `hasCreateBookmarkForm`, `parseExistingBookmark`),
`kudos-ao3-reader/Services/AO3AuthService.swift` (`LiveAO3SessionValidator.isLoggedIn(html:)`, `resolvePostingPseudID`),
and `docs/AO3_NETWORKING_POLICY.md` ("Writes": single-shot, never retried, fenced by the session).

1. **Bookmark save checks the bookmark it would change** (`AO3WriteRepository.saveBookmark`, replaces `createBookmark`).
   The composer now remembers the saved bookmark it showed (`AO3ExistingBookmark`: edit path, collections, notes, tags, private, rec; iOS's own fields). At Save the work page is read again (`?view_adult=true`), and:
   - a signed-out page (`AO3WriteFormParser.isSignedInPage`, iOS `isLoggedIn(html:)`: `body.logged-out` wins, then `body.logged-in`, then a logout link) sends nothing and reports sign-in needed;
   - a page with neither the user's edit form nor this work's create form (`hasCreateBookmarkForm`) sends nothing ("AO3's page format wasn't what the app expected.", iOS `AO3Error.parse`);
   - a bookmark that is not the one the composer showed sends nothing and returns `AO3BookmarkSaveResult.Changed` with AO3's current values. Work Detail fills the composer with them and shows "The bookmark changed on AO3. Review the current values before saving." (iOS's words). This covers the audit's case: a failed or stale advisory read opens a blank composer, which now expects no bookmark, so it can no longer overwrite existing notes and tags.
   - An update that fails says "Couldn't update the bookmark." (it said "Couldn't bookmark this work.").
2. **Subscribe sends the state the reader asked for** (`toggleSubscribe(workId, want, expectedGeneration)`). Work Detail passes `want = !isSubscribed` from the label the reader tapped. AO3's fresh page only decides whether a write is needed: when it already matches, nothing is sent ("You're already subscribed." / "Unsubscribed."). The page must be signed in and carry a recognised form (a Subscribe create form, or an Unsubscribe delete form whose action is a trusted AO3 address), or nothing is written. The subscribe branch now needs AO3's notice or a redirect (`needsEvidence`, iOS `readingsWriteResult`): a flashless 200 is "AO3 replied but didn't confirm…". "Already subscribed" counts only from AO3's own error flash, not from any text on the page.
3. **Kudos is disabled once given.** The Work Detail menu item reads "Kudos Given" and is disabled when the stored work has `hasGivenKudos` or kudos was given on this screen; the handler also refuses a second tap. The reader's kudos button already behaved this way.
4. **Session captured at the tap.** `AO3WriteRepository.sessionGeneration()` is read when the reader taps Kudos (Work Detail and reader), Subscribe or Save. The write checks it before its GET, after the GET, after parsing, and at the shared POST boundary (`postAuthenticatedInSession`); a moved session sends nothing (`CancellationException`, as iOS's `CancellationError`). An answer that arrives in another session is not shown. `runWorkAction` now resets "working" in a `finally`, so a cancelled write never leaves Work Detail busy.
5. **Advisory read hardened too** (`fetchWorkActionStates`, iOS `workActionStates`): a signed-out page or an unrecognised page is an error, not "not subscribed / no bookmark".
6. Parser fidelity: `parseSubscription` and `parseBookmarkState` select the first form whose action holds `/subscriptions` / `/bookmarks` (was `subscriptions` / `bookmarks`), and an edit form must point at `/bookmarks/<id>`, as iOS.

Writes stay single-shot; nothing here retries a POST.

## Tests added

`android/app/src/test/java/io/github/cidy02/kudos/network/ao3/writes/AO3WorkWriteHardeningTest.kt` (fake HTTP answers only), mirroring `KudosTests/AO3WriteActionsTests.swift`:
- `subscribeIntentDoesNotSendTheOppositeWrite` ← `workSubscribeIntentDoesNotSendTheOppositeWrite`
- `subscribePostsCreateAndDeleteAndNeedsAO3sConfirmation` ← `workSubscribePostsCreateAndDeleteWithWorkType` (incl. flashless 200 unconfirmed, 422 "already subscribed")
- `subscribeReadsTheViewAdultPageAndUsesItsUnsubscribeForm` ← `workSubscribeUsesViewAdultToBypassAdultInterstitial`
- `subscribeOnASignedOutOrFormlessPageWritesNothing` ← `workSubscribeLoggedOutAndUnrecognisedPagesWriteNothing`, `workSubscribeNilIntentFormlessPageDoesNotPost`
- `malformedDeleteFormAndUntrustedDeletePathNeverClaimOrCreate` ← same name
- `recognisesTheEditFormAndOnlyThisWorksCreateForm` ← `readsExistingBookmarkFromWorkPageEditForm`, `createOnlyBookmarkFormMeansNoExistingBookmark`
- `aBookmarkFoundAtSubmitIsReturnedForReviewAndNothingIsSent` ← `bookmarkDiscoveredAtSubmitIsShownForReviewBeforeAnyPost`
- `aBookmarkEditedElsewhereIsNotOverwritten` ← the audit's device check (edit from a second device, then save)
- `anAdultBookmarkEditPostsPutAfterTheViewAdultRead` ← `adultBookmarkEditPostsPutAfterViewAdultGet`
- `lookupAndSaveRejectSignedOutAndFormlessPages` ← `bookmarkLookupAndSaveRejectLoggedOutAndFormlessPublicPages`
- `aBookmarkFormForAnotherWorkDoesNotAuthorizeAPost` ← `bookmarkFormForAnotherWorkDoesNotAuthorizeAPost`
- `aRefusedUpdateUsesTheUpdateFallback`, `aSessionThatMovesDuringTheReadSendsNoWrite`, `aWriteForASessionThatAlreadyEndedReadsNothing`, `signedOutKudosReadsNothing` ← `saveBookmark`'s fallback words and `requireSessionGeneration`

`android/app/src/test/java/io/github/cidy02/kudos/works/WorkDetailKudosMenuTest.kt` (Robolectric, real `WorkDetailScreen`, fake AO3): Kudos posts once, then the menu shows "Kudos Given" disabled and a further tap sends nothing; a work already given kudos offers no tap (iOS `AO3WorkActionsMenu` `.disabled(actions.isWorking || isGiven)`).

Updated: `AO3WriteRepositoryTest` (subscribe now needs AO3's notice; bookmark calls use `saveBookmark` with the expected bookmark; a pseud the form never offered is not sent), `WorkDetailFormsTest` (its fake page is signed in with a POST form). Fixtures: `ios_work_bookmarked_subscribed.html` brought back in line with the iOS copy (`body class="logged-in"`), `ios_work_unbookmarked.html` copied from `KudosTests/Fixtures`.

`KudosTests/AO3PostingPseudTests.swift` and `DownloadOnSubscribeTests.swift`: no new port. Download-on-subscribe already runs from `handleWriteResult` on a Subscribe outcome, including the "already subscribed" no-op (iOS calls `onSubscribed` whenever `want` is true); the pseud parsing those tests cover is unchanged here.

## Decisions (and how to reverse them)

- **Changed is a result, not an error.** `saveBookmark` returns `AO3BookmarkSaveResult` (`Saved` / `Changed(current)` / `Failed(error)`) instead of `AO3Result`, because Work Detail needs AO3's current values to refill the composer. Reverse: fold `Changed` into `AO3Error.Validation` and drop the refill.
- **Pseud.** The composer has no pseud picker, yet it passed the advisory read's default pseud, which overrode the stored "Posting As" choice. Work Detail now passes none, so the save uses the stored choice when the fresh form offers it, else the form's default (iOS `resolvePostingPseudID`). A caller's `pseudId` is used only when the fresh form offers that id, and only such an explicit choice is stored after a create (iOS stores none). Reverse: set `bookmarkPseudId = existing?...` in `showBookmarkComposer` and drop the `offered` filter in `saveBookmark`.
- **Signed-out page check lives in the write parser.** `AO3WriteFormParser.isSignedInPage` follows iOS exactly. The older `AO3UsernameParser.isLoggedIn` (used by `AO3SessionValidator`) does not check `logged-out` first; left alone because it is outside this package. Follow-up: point both at one function.
- **No local sign-out on a signed-out page.** iOS's model calls `sessionDidExpire` when a write meets a signed-out page. Android's write repository has no hook to the auth repository for that, so it reports "AO3 requires login." (Work Detail) / "Your AO3 session expired. Log in again to continue." (bookmark composer, iOS's words) and leaves the session to the next HTTP-level 401. Reverse/extend: add `sessionDidExpire(generation)` to `AO3AuthenticatedClient`.
- **Android stricter than iOS in one place.** A bookmark edit form whose action is not an AO3 address sends nothing (iOS posts to whatever the action says). Reverse: drop the `isTrustedUrl` filter on `existing.editPath`.
- **Token source unchanged.** Android still takes the first form token, then the meta tag; iOS reads only `<meta name="csrf-token">`. Same value on AO3's pages; left to keep existing tests' expectations.
- **Copy.** Menu label "Give Kudos" kept for the not-given state (iOS says "Kudos"); "Kudos Given" matches iOS. Composer copy and states are WORK-2.

## Base failure worked around

`backup/streaming/ManifestStagingTest.kt` does not compile on the base (`readingSessions` and `annotations` are nullable there), which stops every unit test from running. This branch changes those two lines to `?.size ?: 0` so its tests can run. It is test-only and not part of WORK-1; drop it if the merge branch fixes it another way.

## Not checked / needs a real phone

- Compile, unit tests and lint ran only in CI (no local Android SDK).
- Against a real signed-in account (audit device checks): bookmark an adult work twice and confirm one bookmark; edit a bookmark from a second device, then save on the phone and confirm it refuses and shows the new values; subscribe, then unsubscribe, and check AO3; give kudos and confirm the menu greys out.
- The advisory work-page read still runs on every signed-in Work Detail open (WORK-2 moves it to on-demand).

## CI

Android workflow run 49205424242 on bfdbc724 (the last commit that touches `android/`):

- Attempt 1: compile (main and test) passed. 4191 tests, 5 failed, 9 skipped. Every test added or changed here passed.
  - `ManifestRound2Test` and `ManifestRound5Test` fail on the base too.
  - `CommentsViewModelDraftTest`, `SettingsSet1ParityTest` (Compose timeout) and `RemoteWorkActionsTest` (SQLite pool error) don't touch the changed code, and all three passed on attempt 2.
  - Lint: 19 errors, the same count as the base and sibling branches (first failure is the known `support/ShakeDetector.kt` one).
- Attempt 2: the only failures besides the two base Manifest tests were 88 `classMethod` failures. Robolectric couldn't download its runtime from Maven (IOException), so those were CI network failures.
- Attempt 3: Gradle couldn't fetch a Robolectric jar (Maven Central returned HTTP 429), so no tests ran.

Result: the run's conclusion is failure, but no failure comes from this package. A clean run needs the base fixes (lint, Manifest tests) and a CI rerun when Maven isn't rate-limiting.
