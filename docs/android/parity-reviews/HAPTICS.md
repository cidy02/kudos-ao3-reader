# HAPTICS (DATA-15 + the haptics part of SHELL-12)

Branch `claude/android-parity-haptics`, cut from `claude/android-parity-merge` at `81812d76`.

## What changed and why

### DATA-15: shake-to-report confirm haptic

`support/ShakeDetector.kt` buzzed with `Vibrator.vibrate`, but no manifest declares
`android.permission.VIBRATE`. The `SecurityException` was swallowed by `runCatching`, so the
buzz never played, and lint failed the build with `MissingPermission`.

iOS (`Features/Support/ShakeDetector.swift`, `UIWindow.motionEnded`) plays
`UINotificationFeedbackGenerator().notificationOccurred(.success)` when it accepts a shake, just
before it posts `.deviceDidShake`. Android now plays `View.performHapticFeedback(CONFIRM)` at the
same point (before `onShake`), from the composition's `LocalView`.

**Choice: a view haptic, not the VIBRATE permission.** Why:
- It needs no permission, so the manifest is unchanged and no new permission shows on the store page.
- It honours the system touch-feedback setting, as iOS's haptic honours System Haptics. A raw
  `Vibrator` call would ignore it.
- iOS plays a system haptic, not a custom pattern, so no custom waveform is needed.
- How to reverse: declare `<uses-permission android:name="android.permission.VIBRATE" />` and call
  `Vibrator.vibrate(VibrationEffect.createPredefined(EFFECT_DOUBLE_CLICK))` in place of
  `KudosHaptics.perform(view, KudosHaptic.Success)`.

The sensor listener is registered without a `Handler`, so it runs on the main thread, where
`performHapticFeedback` must be called.

### SHELL-12 (haptics part): a shared helper and the T-582 sites

New `ui/components/Haptics.kt`:
- `KudosHaptic` = `Selection`, `Success`, `Error`, the three kinds iOS plays outside the reader
  (`UIComponents/TactileFeedback.swift` `Haptics.selection()`, and `.sensoryFeedback(.selection /
  .success / .error)`).
- `KudosHaptics.feedbackConstant` maps them: Selection to `CLOCK_TICK`; Success to `CONFIRM` and
  Error to `REJECT` on Android 11+ (API 30), `LONG_PRESS` before that.
- `rememberKudosHaptics()` gives a player bound to the composition's view.

Call sites (iOS file followed):

| Android | iOS | Haptic |
|---|---|---|
| `works/WorkDetailScreen.kt` favourite star (`onToggleFavorite`) | `WorkDetail/WorkDetailView.swift` `favoriteToggles` | selection, after the toggle is stored |
| `WorkDetailScreen.kt` `handleWriteResult` (kudos, subscribe bell, Mark for Later, bookmark saved) | `WorkDetail/AO3WorkActionsModel.swift` `writeSuccesses` / `writeFailures` | success / error |
| `WorkDetailScreen.kt` bookmark form refusal | `AO3WorkActionsModel.submitBookmark` `writeFailures += 1` | error |
| `author/AuthorProfileScreen.kt` `submitSubscription` (bell) | `Authors/AuthorProfileView.swift` `toggleSubscription` | success when the reloaded header shows the flipped state, error when not or when the write fails |
| `ui/components/RemoteWorkSelection.kt` `RemoteWorkSelectionActions` (Search, Browse, author works) | `UIComponents/RemoteWorkSelection.swift` `.sensoryFeedback(.selection, trigger: selection.count) { isSelecting }` | selection per change in the selected count while selecting; none for the clear when selection ends |

The haptics fire only from the user's own action (a tap and its write result), never from a sync
or a reload, as T-590 asks for iOS.

### Outside the package, to make the base build green

- `ManifestStagingTest.kt` lines 66–67 did not compile after `9771d622` made the manifest's
  `readingSessions` and `annotations` nullable, so no unit test ran on the base. They now read
  `.orEmpty().size`. Same assertion for a present list.
- Lint: the base had 19 lint errors. DATA-15 removed the `MissingPermission` one; the other 18
  were fixed here so `lintDebug` passes (no behaviour change intended):
  - `ContextCastToActivity` (10): `LocalContext.current as? FragmentActivity` (or `Activity`) became
    `LocalActivity.current as? ...` in `AO3CollectionDetailScreen`, `HomeScreen`,
    `CollectionDetailScreen`, `QueueOrganizerScreen`, `SearchScreen`, `AvailabilitySweepScreen`,
    `SettingsScreen`, `WorkRowActions`, `WorkDetailScreen` and the test `ReaderOrientationLockTest`.
    `LocalActivity` is the activity itself, also inside dialogs whose context is a wrapper.
  - `NonObservableLocale` (7): `Locale.getDefault()` in composables became `observableLocale()`
    (new `ui/components/ObservableLocale.kt`, the first locale of `LocalConfiguration`) in
    `HomeResumeHero` (2), `WritingDraftsScreen` (2), `LibraryScreen`, `SensitiveWorkRow`,
    `WritingWorkFormScreen`. The text now follows a language change without a restart.
  - `RestrictedApi` (1): `MainScaffold`'s restore reads `NavController.currentBackStack`, which
    Navigation restricts to its own group and which has no public equivalent for the whole stack.
    Suppressed on that one declaration, with a comment. Reverse: remove the annotation once
    Navigation offers a public full-stack read, or restore from saved route strings instead.
  - `app/build.gradle.kts` now prints every lint finding to the log (`textOutput = File("stdout")`),
    because the CI report artifact could not be downloaded here and the summary names only the
    first error. Reverse: delete the `lint { }` block.

- `LibraryHistoryScreenTest.bulkDeleteStillAsksWhenSingleWorkDeleteConfirmationIsOff` scrolled to
  "Dusty" before the rows had loaded (it waited only for the title) and failed twice on CI after
  the lint commit. It now waits for "3 works · most recently read first" first, as its sibling
  tests do. Test-only.

## Tests added

`android/app/src/test/.../ui/components/HapticsTest.kt` (Robolectric, SDK 35). iOS has no unit test
for its haptics (`KudosTests/ShakeDetectorTests.swift` covers only the reversal maths, which
`ShakeDetectorTest.kt` already mirrors).
- Success and Error map to CONFIRM and REJECT from API 30, LONG_PRESS before; Selection is CLOCK_TICK.
- A view haptic runs without the VIBRATE permission and does not throw (the DATA-15 guarantee).
- The player routes `selection()`, `success()`, `error()` to their kinds.
- The remote selection tick rule, mirroring the iOS `sensoryFeedback` trigger and condition.

## Decisions

1. **View haptic over VIBRATE** (above).
2. **Reduce Motion does not silence haptics.** iOS T-582 gates the symbol bounce and replace
   animations on Reduce Motion, not the haptics (`ReaderEndCard.swift` bounces only when
   `!reduceMotion`; the `.sensoryFeedback` sites have no such check). Android follows. The system
   touch-feedback setting is the switch, as System Haptics is on iOS. Reverse: wrap
   `KudosHapticsPlayer.play` in a check of `Settings.Global.ANIMATOR_DURATION_SCALE == 0`.
3. **Inbox selection gets no haptic.** iOS `AccountInboxViews.swift` animates the selection
   checkmark (`.contentTransition(.symbolEffect(.replace))`) but plays no haptic there. The remote
   work list is the selection that ticks on iOS, so that is what Android ticks.
4. **Android has no series subscribe button** (`app/SeriesWorksScreen.kt`), so iOS
   `AO3SeriesDetailView.swift`'s subscribe haptics have no Android site yet. Add
   `haptics.success()/error()` when that button is ported.
5. **Author subscribe when the reload fails:** iOS buzzes error (the header is gone). Android's
   `loadHeader` calls its `afterLoad` only on success, so a failed reload plays nothing.
6. **Work-page writes after a session change:** iOS drops the haptic when the session generation
   changed mid-write; Android's work page has no session generation guard, so it buzzes on the
   result it shows. Same as the message it already shows.
7. **Selection constant:** `CLOCK_TICK` on every version, Android's closest match to
   `UISelectionFeedbackGenerator`. `SEGMENT_TICK` (API 34) would be the alternative.
8. **Not ported:** the delete and swipe haptics (`Haptics.deleted()`, `permanentlyDeleted()`,
   `Haptics.selection()` in Library swipe and card menus, Recently Deleted). They are SHELL-12's
   wider scope, not T-582; the helper is ready for them (add a `Deleted` kind mapped to
   `CONTEXT_CLICK`/`LONG_PRESS`). The masonry skeleton and fading-edge row of SHELL-12 are left to
   that package.

## What could not be checked here

No Android SDK locally; everything was checked by CI only. Only a person with a phone can check:
- Shake the phone with touch feedback on: a short confirm buzz, then the report sheet. With touch
  feedback off: no buzz, the sheet still opens.
- Feel on Android 10 or older (LONG_PRESS fallback) and 11+ (CONFIRM/REJECT), on a phone with a
  rich motor (Pixel) and a basic one.
- Favourite star tick; kudos, subscribe, Mark for Later and bookmark buzz on success and on a
  refused write (for example signed out); author subscribe bell; ticking works in Search selection.

## CI

Final Android run: **49213971340** on `83d6c638` (the last commit touching `android/`; this note's
commit changes only `docs/` and does not start the Android workflow).

- Lint (`lintDebug`): **passes**. The base had 19 errors.
- `packageRelease`: passed. It failed on the base run and on two of five runs here with
  `PackageAndroidArtifact$IncrementalSplitterRunnable` and no further detail; it looks intermittent
  (memory or disk on the runner with the large sherpa-onnx native libraries), not caused by code.
- Unit tests: 4180 run, **2 failed**, 9 skipped. Both failures are on the base and outside this
  package (backup staging, after `9771d622` made manifest collections nullable):
  `ManifestRound2Test.todaysAndroidReplaceCollapsesMissingNullAndEmptySoTheyAreNotWiredYet` and
  `ManifestRound5Test.streamedRootShapesKeepProductionSchemaAndIgnoreOnlyTheJsonElementPayload`.
  They belong to the backup lane (DATA-1 or the merge owner).
- Seen flaky across runs (each failed once or twice, passed on others): `CoverArtUiTest`,
  `ReadingLogServiceTest.readerViewModelRecordsLocatorActivityAndClampedListeningMode`,
  `CoverArtBackupTest`, two `SettingsSet1ParityTest` cases (Robolectric timeouts under load).
