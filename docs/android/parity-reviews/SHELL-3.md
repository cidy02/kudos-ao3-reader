# SHELL-3: App-scoped Undo toast centre and "Added to queue" toast

Branch `claude/android-parity-shell-3`, cut from `claude/android-parity-wave1` (which carries SHELL-2).

## What changed and why

Android had no undo toast anywhere: bulk removes, download deletes and local data clears could not
be undone. iOS keeps one app-scoped `ActionToastCenter` at the app root so a toast survives the
screen that raised it, and a shared `ActionToast` pill that `UndoToastOverlay` and
`QueueAddedToast` both draw.

Followed: `kudos-ao3-reader/UIComponents/ActionToastCenter.swift`,
`UIComponents/QueueAddedToast.swift` (`ActionToast`, `QueueAddedToast`),
`UIComponents/ScopedRemovalBulkActionBar.swift` (how a caller passes `allowsUndo`),
`UIComponents/RemoteWorkSelection.swift` (`present`, `undo`, `changeQueue`: the queue toast's
5 s, its announcement and its two actions) and `App/ContentView.swift` (where the overlay sits).

- **New `ui/components/ActionToastHost.kt`.**
  - `ActionToastCenter`: one toast at a time. `showUndo(message, allowsUndo, undo)` is iOS's
    `showUndo`: refused when `allowsUndo` already fails, announced as "<message> Undo available.",
    5 s, or 12 s while TalkBack (touch exploration) is on. `performUndo` closes the toast, runs
    the undo and announces "Undone."; `dismiss` and `dismissIfUnavailable` are iOS's. `current`
    hides a toast whose guard now fails, and `performUndo` acts only on `current`, so an undo
    cannot run after a privacy relock.
  - `showQueueAdded(queue, change, allowsUndo, undo)`: "Added to <queue display name>", announced
    with that text, 5 s, a queue-coloured dot (`HomeFacts.carouselQueueTint` with
    `ReadingQueueFacts.displayHue`, as iOS's `carouselQueueTint(hue: displayHue, pickedHex:)`),
    buttons Undo then Change. `performChange` closes the toast and calls `change` (iOS
    `changeQueue`); its Undo says nothing more, as iOS's `controller.undo()`.
  - `ActionToastTiming`: the 5 s / 12 s selection, kept pure for tests.
  - `LocalActionToastCenter` (nullable, as iOS's optional environment) and
    `rememberActionToastCenter()`, which wires TalkBack, Android's accessibility timeout and
    `View.announceForAccessibility`.
  - `ActionToastHost`: iOS `UndoToastOverlay`. Slides up and fades (Compose follows the system
    animation scale), 16 dp sides, 12 dp above what is below it, and lifted above the keyboard
    and the navigation bar. The Undo toast carries a TalkBack custom action "Dismiss".
  - `ActionToastPill`: iOS `ActionToast`. White on 86% black, 1 dp border of 16% white, capsule
    corners (20 dp at accessibility text sizes), at least 52 dp tall, padding 18/8 (18/18 at
    accessibility sizes), subheadline message; buttons are 18% white capsules with a semibold
    subheadline label and a 44 dp hit target. At accessibility text sizes (`isAccessibilityFontScale`,
    font scale above 1.3, from SHELL-2) the message stacks above the buttons and the buttons
    stack too.
- **`app/MainScaffold.kt` (small, SHELL-4 also owns it).** Creates the centre once for the shell,
  provides `LocalActionToastCenter` with the shell's other locals, drops an unavailable toast when
  `PrivacyGate.state` changes, and puts the host in one bottom column with the existing
  `DownloadQueueBanner` (toast above the banner, both above the tab bar). The Account sheet
  dialog gets its own host, as iOS puts `UndoToastOverlay` on `AccountView`.

## API for feature areas

```kotlin
val toasts = LocalActionToastCenter.current
toasts?.showUndo("Moved to Recently Deleted.", allowsUndo = { stillVisible(work) }) { restore(work) }
toasts?.showQueueAdded(queue, change = { openQueuePicker() }) { removeFromQueue(work, queue) }
```

Call on the main thread. The undo lambda runs on the main thread; launch any database work from it
in the caller's scope.

## Call sites

None rewired: the areas own bulk removal (library), download deletion (downloads), local data
clears (settings) and swipe quick-add (search/browse, T-525). Existing Android toasts and
snackbars checked: the only one is the `Toast.makeText` in `AppNavHost` for a withdrawn challenge
sign-up. iOS shows that as an in-screen status notice with no Undo, not through
`ActionToastCenter`, so it was not moved here; that gap belongs to the Challenges area.
Work Detail's "Removed from Saved for Later." is an inline message, not a toast, and is left to
the Works area.

## Tests

- `ActionToastCenterTest` (virtual time): ports `WorkActionUndoTests.toastCenterAnnouncesPerformsUndoAndRespectsVoiceOverTimeout`
  and `T609ConcealedBulkTests.toastUndoCannotRunAfterRelock`; adds a toast refused when already
  unavailable, a replacing toast keeping its whole timeout and undoing only itself, dismiss,
  the queue toast's copy, announcement, fixed 5 s, Saved for Later display name, Undo/Change
  dispatch, and the timeout selection table.
- `ActionToastHostTest` (Robolectric Compose): Undo shows, runs once and closes; the Dismiss
  action is exposed; Undo sits before Change; at font scale 2 the actions stack with 44 dp
  targets (ports `QueueQuickAddTests.toastActionsStackAtAX5WithTwoFullHitTargets`).
- REGRESSION_TEST_MATRIX "Multi-select batch actions" (undo part): these tests cover the toast
  centre; the matrix row itself is outside `android/` and is left for a docs change.

## Decisions

- **Single toast slot.** iOS draws the queue toast in the search/browse bottom inset, apart from
  the undo overlay, so both could show at once. Here both go through the shell's one slot and the
  newer replaces the older (the older's Undo is no longer offered). To reverse: give
  `showQueueAdded` its own state and host.
- **Queue toast stays 5 s with TalkBack**, as iOS's `present` does (no VoiceOver extension). This
  looks like an iOS gap; to extend it, drop the `kind == Kind.Undo` test in
  `ActionToastTiming.timeoutMillis`.
- **Android's accessibility timeout** ("Time to take action", `getRecommendedTimeoutMillis`,
  API 29+) may lengthen either toast, never shorten it. iOS has no such setting. To reverse:
  pass `{ it }` as `recommendedTimeoutMillis`.
- **Announcements** use `View.announceForAccessibility` (deprecated in API 36 but still spoken),
  so "Undone." is heard after the toast is gone; a live region would only speak while shown.
- **App scope** is the shell's composition: a toast survives navigation and pops, but not an
  Activity recreation (rotation, theme change). To widen it, move the centre into
  `KudosAppContainer` with an application scope.
- No `show(outcome, in: context)` overload: Android has no `WorkUndoOutcome` yet; callers pass a
  message and a lambda.

## Not checked here (no SDK locally; needs a phone)

- Toast placement above the tab bar, the download banner, the keyboard and the gesture bar with
  edge-to-edge, in the shell, the reader and the Account sheet.
- TalkBack: the announcement, the 12 s timeout, reaching Undo and the Dismiss action.
- Look against iOS at the largest font scale (stacked layout, 20 dp corners).

## CI

Run 49705911355 on `51c88a27`: the main "Build and unit tests" job passed (`./gradlew build`:
compile, all unit tests including the two new classes, lint 0 errors). The Kokoro v1.0 variant job
failed on two known base flakes only (`ActionParityFormsTest.queuePickerTogglesAllMembersAndCreatesWithoutClosing`,
`SettingsA66ParityTest.downloadsUsesThePrivacyTotalIncludingCacheAndExcludingOtherFiles`;
4743 tests, 2 failed). The CI workflow run 49705911307 passed. This note's commit touches only
`docs/` and starts no Android run.
