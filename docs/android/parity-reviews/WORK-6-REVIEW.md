# WORK-6 adversarial review: Mute a commenter from Comments (A-059)

Branch `claude/android-parity-work-6`, head `845f5dab` ("WORK-6: Record the final CI run in the
review note"), against base `cabeab9f`. Reviewed `git diff cabeab9f HEAD` (11 files, +1057/-5) and
the code it calls, not the builder's note. iOS truth read in `kudos-ao3-reader/Models/AO3CommentModels.swift`
(`profileRoute`, `muteTargetRoute`), `Models/AO3AuthorModels.swift` (`confirmMuteURL`),
`Features/Comments/CommentThreadRow.swift` (`CommentMenuItems.muteItem`),
`Features/Comments/CommentsView.swift` (`beginMute`, alerts, `onChange(of: authenticationKey)`,
`onDisappear`), `Services/AO3AuthorProfileService.swift` (`confirmPendingModeration`,
`performFencedAuthorAction`), `KudosTests/CommentMuteTests.swift`,
`KudosTests/AO3AuthorActionFencingTests.swift`. No Android SDK here: code read only, nothing run,
nothing sent to AO3.

## Verdict: LAND

No P1 or P2. The write path is the author page's own (`loadAuthorModerationForm` /
`submitAuthorModeration`, untouched), the POST is reachable only from the confirm dialog's button,
it is sent at most once per staged form, and it is fenced by session generation in the repository
and by reader (name + generation) in the flow. Eligibility matches iOS for every case named in the
brief. Four P3s below; none blocks the merge.

## Findings

### P3-1. Demo mode: every comment's Mute shows and sends "Avery_Archive"

`android/app/src/main/java/io/github/cidy02/kudos/network/ao3/DemoNetwork.kt:236` maps the comment
menu's address `/users/<reader>/muted/users/confirm_mute?muted_id=<target>` to the fixed fixture
`ao3_author_confirm_mute` (`android/app/src/debug/assets/fixtures/ao3_author_confirm_mute.html:10-13`:
heading "Mute Avery_Archive", hidden `muted_id=Avery_Archive`). The demo comments page's commenters
are Calytrix, CoAuthor, crowleyssunglasses and ineffablemess, none of them Avery_Archive.

Scenario: in demo mode, open Comments, tap "Mute Calytrix". The dialog reads "Mute Avery_Archive";
confirming posts `muted_id=Avery_Archive` and the demo POST handler answers "You have muted the user
Avery_Archive."; the app shows "Muted.". The `forgetAuthorPages` call clears Calytrix's kept pages
(the comment's target), so the demo's one visible mismatch is the dialog naming a different person
than the menu. Debug-only (fixtures live under `src/debug`, demo gated on `BuildConfig.DEBUG`), so no
release impact; it does make the demo misleading for screenshots or a store review walkthrough. Fix:
template the fixture's name from the `muted_id` query, or route only `muted_id=Avery_Archive` and
give the demo comments page an Avery_Archive comment.

### P3-2. The comment parser's unscoped author-link search now picks a write target

`android/app/src/main/java/io/github/cidy02/kudos/network/ao3/comments/AO3CommentParser.kt:361-368`
(pre-existing, not changed by this package) finds the commenter with `element.selectFirst(...)` over
the whole `li.comment`, using a union of selectors (`h4.heading.byline a[href^=/users/]`,
`.byline a[href*=/users/]`, `.heading a[rel=author]`, ...). iOS reads only the comment's own byline
(`byline.select("a[href^=/users/]")`, `AO3Client+Comments.swift:302`). The Android parser also
accepts the "reply `ol.thread` nested inside the comment's `li`" shape (`AO3CommentParser.kt:146-157`).

Scenario: on markup of that nested shape, a guest's or the anonymous creator's comment, whose own
byline has no `/users/` link, gets its first nested reply's author link. Before WORK-6 that was a
wrong name on the row; with WORK-6, `AO3Comment.muteTargetRoute` (`AO3CommentModels.kt:275`) turns
it into "Mute <reply author>" on the guest's comment, and the anonymous-creator guard is never
reached because `isAnonymousCreator` is never set. Exposure is low: live otwarchive renders replies
as a sibling wrapper `li` (the parser's own comment says so), and AO3's confirm dialog names the
login before anything is sent. Fix belongs to the parser owner: scope the search to the comment's
own `h4.heading.byline`, as iOS does.

### P3-3. Tests pass with the screen and view-model wiring broken

`CommentMuteFencingTest` and `CommentMuteTest` drive `CommentMuteFlow` directly;
`CommentMuteMenuScreenTest` stops at the menu item's callback. Nothing covers:
- the dialog (`android/app/src/main/java/io/github/cidy02/kudos/comments/CommentsScreen.kt:251-275`):
  swapping `confirmButton`'s and `dismissButton`'s handlers, or wiring `onDismissRequest` to
  `confirmMute()`, so that a tap outside the dialog posts, passes every test;
- `CommentsViewModel.syncViewer` calling `mute.reset()` (`CommentsViewModel.kt:305`) and
  `beginMute` / `confirmMute` resyncing first (`CommentsViewModel.kt:176-185`): deleting any of these
  passes every test (the repository's generation check would still stop a cross-session send, but a
  same-generation reader change would show the old reader's dialog);
- `AppNavHost.kt:1573` passing `writeRepository`: dropping it silently removes the feature
  (`isAvailable` false, no menu item) with every test green.

The code is correct today; these are regression nets the package claims but does not have. One
Robolectric test over `CommentsScreen` with a fake session (tap Mute, assert dialog, tap outside,
assert no POST; tap Mute, confirm, assert exactly one POST) would cover the first two.

### P3-4. Builder note's rotation claim is wrong (doc only)

`docs/android/parity-reviews/WORK-6.md`, decision 3, says a rotation disposes the screen and drops a
pending dialog. `android/app/src/main/AndroidManifest.xml:33` declares
`configChanges="orientation|screenSize|...|uiMode|fontScale"`, so the activity is not recreated and
the composition (and the dialog) survive rotation, dark-mode and font-size changes. Behaviour is
fine; the note overstates the limitation. A locale change or multi-window resize outside the listed
set would still recreate and drop the dialog, which is safe (no POST, one extra GET on re-tap).

## Checked and holds

- **No POST without the dialog tap.** `CommentMuteFlow.confirm()` (`CommentMuteFlow.kt:121`) is the
  only caller of `submitAuthorModeration`; `CommentsViewModel.confirmMute()` is its only caller,
  and that is called only from the dialog's confirm `TextButton` (`CommentsScreen.kt:259`). `begin`
  only GETs. Refresh, load, `syncViewer` and every background path reach neither. Dismiss and
  Cancel call `cancel()`, which drops the staged form.
- **No double POST.** Double tap: the first `confirm()` nulls `staged` and sets `busy` synchronously
  on the main thread before launching; the second returns at `staged ?: return`. Recomposition
  creates no send. Process death: the staged form is memory-only, so nothing is restored to send.
  Rotation: activity not recreated (P3-4). No retry anywhere; `postOnce` is single-shot and
  `NonCancellable` once dispatched (shared code, unchanged).
- **No POST for the wrong account.** The form is staged with the reader `(name, generation)` read
  before the GET; `confirm()` refuses if the reader moved; `submitAuthorModeration` throws before
  sending if `client.sessionGeneration()` moved, and `postAuthenticatedInSession` checks again at the
  dispatch boundary (`AO3AuthenticatedClient.kt:47-66`). `syncViewer` resets the flow on any reader
  change; a send already started finishes but its answer is not shown to the new reader.
- **Confirm URL.** `/users/<reader>/muted/users/confirm_mute?muted_id=<login>` built with OkHttp
  `addPathSegment` / `addQueryParameter` (`AO3CommentModels.kt:298-307`), same path and query as iOS
  `confirmMuteURL`. The target login comes decoded from a trusted-host profile link
  (`AO3AuthorRoute.fromUrl` checks `isTrustedUrl`); it goes only into the encoded query, so `&`, `#`,
  `/`, `?`, `%2F` or spaces cannot change the path or add parameters. The reader's name in the path
  comes from the auth state, not from comment data. The POST goes to AO3's own form action, checked
  with `isTrustedUrl` in the unchanged repository.
- **Right person.** The target is the account login from `/users/<login>/pseuds/<pseud>`, never the
  shown pseud; the menu title uses the shown name as iOS does; AO3's dialog names the login.
- **Eligibility vs iOS `muteTargetRoute`.** Signed out, blank name, guest, anonymous creator,
  deleted placeholder, thread cutoff, `orphan_account` (refused by `fromUrl`, by name in
  `muteTargetRoute`, and again in `begin`), own comment by `editPath`, own account under another
  pseud (login compared case-insensitively), and the work owner seeing Delete on others' comments
  (still offered): all match. Android's `isDeletedOrHidden` is broader than iOS's `isDeleted`, which
  only hides Mute in more cases (builder note decision 5 is accurate). Jsoup parses with the page's
  base URI, so relative byline links resolve and live comments do get a route.
- **Every caller of `CommentThreadHandlers`.** Built only in `CommentsScreen.kt:228`;
  `CommentThreadScreen` copies it (keeps `onMute`, `currentUsername`), so the pushed thread offers
  Mute and its dialog sits before the early return. Test callers use positional arguments that the
  two new trailing defaults do not shift. No Inbox or other screen gets `onMute`.
- **Cache clearing.** `forgetAuthorPages` removes only `Kind.Dashboard` entries of the muted login in
  `Scope(<reader who sent>, <generation sent in>)`, captured before the send, as the author screen
  does; it never touches another reader's scope.
- **Author screen unchanged.** `AuthorProfileScreen.kt`, `AO3WriteRepository.kt` and
  `AO3WriteFormParser.kt` are not in the diff. The new demo route is after, and does not shadow,
  the author page's `muted/confirm` route.
- **Demo in release.** Demo routing is gated on `BuildConfig.DEBUG`; fixtures are under `src/debug`.
- **Constructor order.** `writeRepository` sits before `currentUsername`, so existing
  `CommentsViewModel(...) { name }` callers still bind the lambda to `currentUsername`; the factory
  passes arguments in the same order.
- **Init order.** `val mute` (`CommentsViewModel.kt:173`) is initialised before `init { open() }`
  (line 259), so `syncViewer` never sees it null.

## Caveats

- Not run: no Android SDK. CI success on `a3f4c735` is the builder's claim; not re-checked.
- Never run against AO3: what `confirm_mute` serves for an already-muted account (refusal flash,
  redirect, or an unmute form shown under a "Mute" menu tap) is unobserved on both platforms.
- iOS's Privacy Blur guard on tap and confirm is not ported; Android's Comments screen has no work
  privacy boundary for any action yet (pre-existing, noted by the builder).
- `CommentMuteFlow.leave()` relies on `viewModelScope`'s `Main.immediate` starting the read's body
  synchronously so its `finally` always clears `busy`; true on the main thread, not proved for any
  other caller.
- No busy indicator while the confirm page loads; a second Mute tap in that window is silently
  ignored. Same as iOS.
