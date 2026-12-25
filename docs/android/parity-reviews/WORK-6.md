# WORK-6: Mute a commenter from Comments (board row A-059)

Branch `claude/android-parity-work-6`, cut from `claude/android-parity-wave2` at `cabeab9f`.

## What changed and why

iOS offers "Mute <author>" in each comment's "…" menu and runs the author page's mute flow from
there. Android had no such item. Followed: `Models/AO3CommentModels.swift` (`profileRoute`,
`muteTargetRoute`), `Models/AO3AuthorModels.swift` (`confirmMuteURL`),
`Features/Comments/CommentThreadRow.swift` (`CommentMenuItems.muteItem`, the secondary section),
`Features/Comments/CommentsView.swift` (`muteAction`, `beginMute`, the moderation confirm and "AO3"
message alerts, cancel on disappear and on a session change), and
`Services/AO3AuthorProfileService.swift` (`beginModeration`, `confirmPendingModeration`,
`performFencedAuthorAction`, `cancelPendingModeration`).

- `network/ao3/comments/AO3CommentModels.kt`: `AO3Comment.profileRoute` (the byline's AO3 author
  link through `AO3AuthorRoute.fromUrl`; none for a guest or a deleted placeholder) and
  `AO3Comment.muteTargetRoute(isLoggedIn, currentUsername)` with iOS's rules: signed in with a
  non-blank name; not deleted, not AO3's thread cutoff, not a guest, not the anonymous creator; no
  `editPath` (only Edit and the account name mark the reader's own comment, since a work's creator
  gets Delete on other people's comments); a resolvable profile; not `orphan_account`; not the
  reader's own account (case-insensitive). `AO3CommentMute.confirmMuteUrl` builds iOS's
  `/users/<reader>/muted/users/confirm_mute?muted_id=<target>` and `muteAction` wraps it as a Mute
  `AO3AuthorWebAction`.
- `comments/CommentThreadComponents.kt`: `CommentThreadHandlers` gains `currentUsername` and
  `onMute` (both default off, so the thread tests and any other caller offer no Mute).
  `commentMuteMenuItem` is iOS's `muteItem` ("Mute <shown name>", the account behind it). The menu
  shows it first in the section with Edit and Delete, with the divider shown when any of the three
  is, and the author page's volume-off icon (iOS `speaker.slash`).
- `comments/CommentMuteFlow.kt` (new): the flow, over the unchanged
  `AO3WriteRepository.loadAuthorModerationForm` / `submitAuthorModeration`. The tap reads AO3's
  confirm page once and stages its form; the dialog's button sends that form once; Cancel, a tap
  outside or Back drop it. The reader (name and session count) is captured before each request
  and checked after it (iOS `performFencedAuthorAction`), on top of the repository's own session
  checks before and after the read and before the send. A second tap while one is out does
  nothing (iOS `isPerformingModeration`). On a confirmed mute the muted account's kept dashboard
  pages are forgotten in the scope the mute was sent in (iOS `invalidateAuthorDashboards`), and
  nothing else is read: no profile header and no comments page (iOS
  `reloadsHeaderAfterModeration: false`).
- `comments/CommentsViewModel.kt`: owns the flow; `beginMute` / `confirmMute` resync the reader
  first like the other write actions, and `syncViewer` resets the flow (iOS's
  `onChange(of: authenticationKey)` cancels the task and drops the model).
- `comments/CommentsScreen.kt`: wires `onMute` when a write repository is given, shows AO3's form as
  a dialog (its heading, notice, submit and cancel words; submit in the error colour unless AO3
  served an undo form, as iOS's role), and shows the outcome in an "AO3" alert with OK, as iOS
  does. The dialogs sit before the pushed-thread early return, so Mute works from the Thread page
  too. Leaving the screen stops a read still out and drops an unanswered form (iOS `onDisappear`).
- `app/AppNavHost.kt`: passes `container.writeRepository` to Comments (one line).
- `network/ao3/DemoNetwork.kt`: demo mode answers the comment menu's confirm address with the
  existing `ao3_author_confirm_mute` fixture (the author page's address was already routed, and
  the demo POST handler already answers the mute form).

Copy, all from iOS: menu item "Mute <name>"; the confirm dialog's title, message and buttons are
AO3's own words from the confirm page (fixture: "Mute Avery_Archive", "Yes, Mute User",
"Cancel"); success "Muted." (`AO3AuthorModerationKind.Mute.successMessage`); failures show AO3's
refusal or the error's message under the title "AO3" with "OK".

Networking policy (docs/AO3_NETWORKING_POLICY.md "Author profiles" block/mute, "Writes"): one GET
of the confirm page on the tap, a native confirm, one single-shot POST of that page's form, never
retried, never from a background or refresh path, never opening the web form. The author
screen's behaviour is unchanged: the shared repository functions are untouched.

## Tests added

- `comments/CommentMuteTest.kt` ports `KudosTests/CommentMuteTests.swift`, all seven tests by name
  (eligibility for signed out / unwired, guests and anonymous, own and tombstones, the work owner
  with Delete, the confirm URL and query, the flow to "Muted." with only the confirm page read,
  and AO3's refusal on the page), plus own-account case and an off-site profile link.
- `comments/CommentMuteFencingTest.kt` ports `KudosTests/AO3AuthorActionFencingTests.swift`:
  staging for the requesting context; a stale session suppresses staging; a different reader of
  the same session count also gets nothing; failure messages only for the context that failed;
  success after the context changed is not shown (but the kept pages are still forgotten, as iOS
  invalidates inside the operation); success for the unchanged context. Plus: confirm sends once
  only, cancel drops the form, a form read for another reader is never sent, a second tap while
  one is out asks nothing more, leaving stops the read, own/orphan/signed-out taps read nothing.
- `comments/CommentMuteMenuScreenTest.kt` (Robolectric, v2 Compose rule): the menu shows
  "Mute Avery Writes" beside Delete on another reader's comment on the reader's own work and hands
  over the account; none on the reader's own comment, signed out, or when the screen cannot send.

All use invented content and fake sessions (the existing `ao3_author_confirm_mute` fixture); none
reach AO3.

## Decisions where iOS was unclear or Android differs

1. **No separate submit snapshot.** iOS keeps `moderationFormForSubmit` because SwiftUI clears the
   alert's binding before the button's action runs. Compose calls no dismiss before a button's
   `onClick`, so Android keeps one staged form: the button sends it, and Cancel, a tap outside or
   Back drop it. The iOS test `alertDismissKeepsTheSubmitSnapshotForConfirm` is ported as "confirm
   sends the staged form once and only once". To reverse: add a snapshot field that
   `onDismissRequest` keeps.
2. **`AuthenticationRequired` shows nothing**, as iOS (it calls `sessionDidExpire` and sets no
   message). On Android the shared client already expires exactly the generation it read in, so
   the flow only stays quiet. The Android author page shows "AO3 requires login." in that case;
   that page was left as it is. To reverse: drop the `!= AuthenticationRequired` checks in
   `CommentMuteFlow`.
3. **Leaving the screen does not cancel a POST already started** (iOS cancels its task on
   disappear). Cutting an in-flight write would leave the reader not knowing whether AO3 muted;
   the policy also leaves an in-flight write alone once it has started. The read and an
   unanswered form are dropped. A configuration change (rotation) also disposes the screen, so a
   rotation while the confirm page is being read or the dialog is up drops it; the reader taps
   Mute again. To reverse: cancel the send job in `leave()`, or key the dispose on the lifecycle.
4. **iOS's Privacy Blur guard is not ported.** iOS checks `privacy.allows(privacyTarget)` before
   the tap and the confirm. Android's Comments screen has no work privacy boundary yet (no other
   comment action is guarded either); that belongs with the screen's privacy work, not here.
5. **"Deleted" is Android's `isDeletedOrHidden`**, which is broader than iOS's `isDeleted` (it also
   covers AO3's hidden class and, through the parser's existing word checks, a body that mentions
   a deleted or hidden comment). Such a comment's author is already parsed as a guest with no link
   on Android, so it never offers Mute either way. Not changed here; noted for the comments
   parser owner.
6. **The menu's "orphan" check is double.** Android's `AO3AuthorRoute.fromUrl` already refuses
   `orphan_account`; `muteTargetRoute` and the flow also refuse it by name, as iOS does with
   `isOrphanAccount`.

## Not verified, and device-only checks

- Never run against AO3 (policy: write actions stay unverified until the release gate). Needs a
  person with a test account: mute it from a comment, check AO3's Muted Users page lists it, check
  the author page now offers Unmute, and that AO3 then hides that account's comments.
- What AO3 serves at `confirm_mute` for an account already muted (an unmute form, a refusal or a
  redirect) is from iOS's reading of otwarchive, not observed here.
- The dialog's look at large text, TalkBack reading of the menu item and dialog: not checked on a
  device.
- `docs/REGRESSION_TEST_MATRIX.md` rows "Native comments" / "Write actions" were not edited (outside
  `android/`); a maintainer may add "Mute from a comment's menu" there.

## CI

Final Android run `51651537281` on `a3f4c735` (the last code commit; only this note follows it):
success. Both jobs passed ("Build and unit tests": compile, all unit tests, lint; "Kokoro v1.0
variant"), with no test failing, flaky-listed ones included. The log does not print per-test
counts for a passing run. Run `51648542718` on `3d498a3f` failed to compile existing
`CommentsViewModel*Test` callers that pass `currentUsername` as a trailing lambda;
`a3f4c735` moved the new constructor parameter ahead of it.

New compiler warning: `Icons.Outlined.VolumeOff` is deprecated in favour of the AutoMirrored
icon. Kept to match the author page's Mute button, which uses the same icon.
