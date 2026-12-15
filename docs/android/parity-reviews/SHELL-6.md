# SHELL-6: clear reveals on background and cover the recents snapshot

## What changed and why

iOS files followed: `kudos-ao3-reader/App/MatureContentSnapshotCover.swift`,
`kudos-ao3-reader/Features/Privacy/MatureContent.swift` (`PrivacyGate.hasActiveReveals`,
`handleScenePhase`, `clearReveals`, `revealGeneration`, `authenticate`), and the
`ContentView.swift` wiring.

- `app/PrivacyGate.kt`
  - `PrivacyRevealState.hasActiveReveals` / `PrivacyGate.hasActiveReveals` (iOS `hasActiveReveals`).
  - `AppScenePhase` (Active, Inactive, Background) and `handleScenePhase`: Background clears every
    reveal; Active and Inactive do nothing, so the biometric prompt and system dialogs do not re-hide.
  - `revealGeneration`: `clearReveals` (Hide again, another account) bumps it, and a prompt answered
    after that cannot reveal (iOS `authenticate` generation guard). `toggleRevealAll`'s re-hide now
    goes through `clearReveals`, as on iOS.
  - The biometric prompt moved behind a small `RevealAuthenticator` interface
    (`BiometricRevealAuthenticator` is the shipped one, unchanged in behaviour) so the gate's
    prompt handling can be unit-tested. It now reports cancel/error as `false`, so the result is
    delivered at most once either way.
- `KudosApplication.kt`: when the last started Activity stops, and that stop is not a
  configuration-change recreate, the shell calls `privacyGate.handleScenePhase(Background)`
  (the existing started-Activity counter; iOS `didEnterBackground` / scene phase `.background`).
- New `app/MatureContentSnapshotCover.kt` and `MainActivity.kt`: while any reveal is active the
  recents thumbnail is turned off, with `setRecentsScreenshotEnabled(false)` on API 33+ and
  `FLAG_SECURE` below. Like iOS, which removes its cover only on `didActivate`, the cover stays on
  through the background (where the reveals get cleared) and comes off when the Activity starts
  again with nothing revealed. Re-hiding while Kudos is on screen removes it at once.

## Tests added

- `app/PrivacyGateBackgroundTest.kt`
  - `backgroundScenePhaseClearsRevealsWhileInactiveDoesNot` mirrors iOS
    `MatureContentTests.backgroundScenePhaseClearsRevealsWhileInactiveDoesNot`.
  - `aRevealedBookAndItsRemoteTwinAreConcealedAfterBackgrounding` mirrors the iOS test of that name.
  - `hasActiveRevealsFollowsEachKindOfReveal` (iOS `hasActiveReveals`, cf.
    `serialOnlyRevealArmsTheSnapshotCover`; Android has no separate serial-work id set).
  - Generation guard: a prompt answered after `clearReveals`, after re-hide-all, or for a
    reveal-all is discarded; a cancelled prompt reveals nothing; the setting off never prompts.
  - The Android-only background-while-prompting case below.
- `app/MatureContentSnapshotCoverTest.kt`: cover on reveal, off on on-screen re-hide, held through
  a background that clears reveals until the next start, covered from creation after a recreate,
  and no window calls at all when nothing is revealed.

`PrivacyGateTest` and `PrivacyGateClearRevealsTest` are unchanged and still pass; the new cases
went into a new file to keep the background behaviour together.

## Decisions where Android had to differ

1. **A background does not discard a prompt that is still showing.** iOS `handleScenePhase` calls
   `clearReveals`, which also bumps the generation. On Android 8.0/8.1 the device-credential (PIN)
   fallback is a separate system Activity, which stops Kudos's Activity and so counts as a
   background; discarding its answer would make a PIN reveal impossible there. Every reveal made
   before the prompt is still cleared. A prompt the system cancels when the person leaves reports
   an error, which reveals nothing. To reverse: make `handleScenePhase` call `clearReveals()` and drop
   `aBackgroundWhileThePromptIsShowingClearsEarlierRevealsButKeepsThePrompt`.
2. **The thumbnail is turned off for as long as a reveal is active**, not only at the moment of
   leaving, because Android gives no hook to draw over the snapshot as it is taken. Below API 33
   this uses `FLAG_SECURE`, which also blocks screenshots and screen recording of Kudos while a
   reveal is active. To reverse (thumbnail only on 33+): drop the `FLAG_SECURE` branch in
   `MainActivity.setRecentsThumbnailCovered`.
3. **"Background" is the last started Activity stopping**, through the existing counter in
   `KudosApplication`, rather than `ProcessLifecycleOwner` (no new dependency, and it already drives
   folder sync). A configuration-change recreate is not a background.

## Noticed, not changed (outside this package)

- `BiometricRevealAuthenticator` asks for `BIOMETRIC_STRONG or DEVICE_CREDENTIAL`. androidx.biometric
  does not support that pair on API 28 and 29; `canAuthenticate` then returns an error and the
  existing code reveals without a prompt (the "no lock enrolled" path). Worth a follow-up in the
  privacy area (for example `DEVICE_CREDENTIAL or BIOMETRIC_WEAK` there).

## Not checked here (device only)

- Recents thumbnail after revealing a mature work, on API 33+ and on an older phone (`FLAG_SECURE`).
- Split screen and freeform windows: Kudos stays started, so reveals stay (as on iPad split view);
  check the thumbnail and that `FLAG_SECURE` does not blank the other app.
- Revealing with a PIN on Android 8.x (decision 1), and returning to Kudos after the PIN screen.
- No automated test drives `KudosApplication`'s lifecycle callback or `MainActivity`'s window calls;
  both are thin wiring around the tested classes.

## CI

Android run 49365894183 at b07151eb (the code commit; this note's commit touches only docs and
starts no Android run). Result: failure, from base issues only.

- lintDebug: the base's 19 errors (first `support/ShakeDetector.kt`), fixed on another branch.
- Unit tests: 4189 run (base 4174 plus the 15 added here). Every new test passed. Attempt 1 had 4
  timeouts (Brief3caScreenTest, CoverArtBackupTest, CommentsViewModelDraftTest,
  ActionParityFormsTest) on a slow runner; attempt 2 passed all four and failed 2 others
  (LibraryHistoryScreenTest, SettingsA66ParityTest with a FileStorage IOException). None of these
  touch the privacy code. Attempt 3 failed before compiling, unable to fetch the Kotlin Compose
  Gradle plugin.
