# SHELL-7: onboarding copy and layout parity

Branch `claude/android-parity-shell-7`, based on `claude/android-parity-wave2` at 7ae664ee
(SHELL-2's `KudosButton` and `KudosType` roles are on this base).

## What changed and why

iOS files followed: `kudos-ao3-reader/Features/Onboarding/WelcomeView.swift` (`WelcomeView`,
`WelcomeBoardCopy`), `Features/Onboarding/SyncFolderOnboardingView.swift`
(`SyncOnboardingBoardCopy`, `SyncFolderOnboardingView`), `Features/Onboarding/OnboardingComponents.swift`
(`OnboardingScaffold`, `OnboardingPointRow`), and `KudosTests/SystemBoardCopyTests.swift`.

- **`onboarding/OnboardingComponents.kt`**
  - `OnboardingScaffold` takes each screen's iOS `introSpacing`, `topInset`, `bottomInset` and the
    footer's spacing. Side margin 32 (was 28), intro bottom 24, footer top 14, max width 540
    (`OnboardingMetrics`). The system bar insets come on top, as iOS's safe area does.
  - The page is one ground, the theme's `contentBackdrop` (iOS `appBaseBackground`, the system
    background, white, on Light). The footer no longer sits on a raised `cardSurface` band and the
    intro no longer uses `cardBackdrop` (#F2F2F7 on Light): current iOS has neither.
  - Large type (font scale above 1.3) still scrolls the intro and the actions together (iOS AX sizes).
  - `OnboardingPoint` is iOS `OnboardingPointRow`: the icon in a fixed-width column (36, or 30 on the
    sync setup) so titles line up, gap 16 (14), title in Headline, message in Subheadline (Footnote on
    the sync setup) in the secondary ink, 2 apart; optional icon colour (accent ink by default).
- **`onboarding/WelcomeScreen.kt`**
  - New pure `WelcomeBoardCopy` holding every string, the three rows and the title builder.
  - Title "Welcome to" / "Kudos" on two lines, "Kudos" in the accent ink, Large Title heavy
    (`KudosType.largeTitle` at ExtraBold), marked as a heading. Was one line, bold, all primary ink.
  - "Free to use · Ad-free · Built by fans" left the header. It now opens the footer line with iOS's
    "Kudos is open source and not affiliated with the OTW or AO3." (Footnote, secondary ink,
    centred), with iOS's middle dots.
  - Footer order is iOS's: that line, Continue (`KudosButton` Primary, Confirm size, full width),
    then View on GitHub (Subheadline, accent ink, no leading icon, as iOS). Before it was GitHub
    above Continue, and GitHub had a code icon.
  - Rows use iOS's words: "themes, fonts and Read Aloud" (no serial comma), "queues and history",
    and the third row's second sentence (see adaptations). Row spacing 28, intro spacing 48, top 18.
  - Mark 96 dp (was 108), corner 24, header spacing 20.
- **`onboarding/SyncFolderOnboardingScreen.kt`**
  - New pure `SyncOnboardingBoardCopy` with the title, subtitle, button labels, the four rows and
    iOS's blue (`iconBlue`, `heroTileFill`).
  - The four rows are iOS's, in sentence case: "Choose a folder", "Works fully offline",
    "Changes take a moment", "More than one device?", with iOS's messages (first one adapted).
    Icons follow iOS's symbols: folder, wifi off, clock, devices.
  - Subtitle "Optional. You can set this up any time in Settings." ("any time", full stop).
  - Header: a 64 dp tile with the card corner (16) in #E5F1FF (the blue at 18 % on Dark and OLED),
    a 36 dp cloud-download icon in iOS's system blue (#007AFF, #0A84FF on Dark and OLED), title in
    Title 1 heavy, marked as a heading, subtitle Subheadline. Was a 108 dp glass tile with an accent
    folder and a Large Title.
  - Rows in the blue, icon column 30, gap 14, Footnote messages; row spacing 22, intro spacing 30.
    "Couldn't Connect" keeps the default row style, as iOS.
  - Choose Sync Folder is a `KudosButton` (Primary, Confirm). While connecting the whole button fades
    (KudosButton's disabled look) and shows a spinner in the label colour announced as "Connecting
    sync folder" (iOS `accessibilityLabel`). Not Now is Body in the accent ink. The checkbox is also
    disabled while connecting (iOS disables its third button).
  - The connect flow (`SyncFolderOnboardingScreen`) is unchanged.

## Android adaptations of iOS wording

1. Welcome, third row: iOS `localLibrary(deviceName: "iPhone")` says "stay on your iPhone. Mature works
   can hide behind Face ID." Android says "stay on your device. Mature works can hide behind device
   unlock." (the privacy gate uses `BiometricPrompt` with device credential). The old Android line's
   "No tracking," is gone, as it is on iOS.
2. Welcome, first row: iOS's iOS line ("themes, fonts and Read Aloud"), because Android has Read Aloud.
3. Sync setup, first row: iOS says "Kudos keeps a second copy of your library there. In iCloud Drive,
   Apple keeps it on your other devices too." Android says "Pick one in the system folder picker;
   Kudos keeps a second copy of your library there. In a cloud storage app's folder, that app keeps it
   on your other devices too." (SAF tree picker; "a cloud storage app" per DECISIONS 2026-10-05).
4. Sync setup hero: iOS's `icloud.and.arrow.down` is Material's cloud-download (no iCloud mark).

## Decisions, and how to reverse each

1. **The "Don't remind me again" checkbox stays.** iOS now has a third button, "Don't Remind Me
   Again" (footnote, secondary ink), that dismisses permanently in one tap (`SystemBoardCopyTests.
   syncOnboardingOneTapDismissWritesExistingPreference`). Android's checkbox was kept as Android's
   own when iOS had a switch (DECISIONS 2026-10-21, "Kept as Android's: … the sync setup's
   checkbox"), and the package scope did not include it. Owner question: move to iOS's button now
   that iOS has no toggle? To reverse: drop the checkbox row and `dontRemindAgain` state, add a
   `TextButton("Don't Remind Me Again")` under Not Now calling `onFinished(true)` (Not Now and Back
   call `onFinished(false)`), and update `FirstRunDemoDestination` and the two onboarding tests.
   The checkbox label moved to Subheadline with a 44 dp row; reverse with `bodyMedium`.
2. **The Welcome mark is still `ic_kudos_mark`.** SHELL-10 (adaptive launcher art) is not on this
   base, and DECISIONS 2026-10-21 kept the Welcome icon as Android's. A `TODO(SHELL-10)` marks the
   spot in `WelcomeHeader`. Reverse: nothing to undo; when SHELL-10 lands, point the `Image` at the
   new foreground art.
3. **Headings use `KudosType` roles, not `SubjectPageHeading`.** iOS's onboarding titles are centred
   heavy text, not a subject page heading (which is leading-aligned, bold and collapses into a bar).
   So Welcome uses `largeTitle` and the sync setup `title1`, both at ExtraBold (iOS `.heavy`, W800).
   Reverse: put `FontWeight.Bold` back in the two `weight(...)` calls.
4. **One ground, no raised footer.** See above. Reverse: give the footer column
   `.background(tokens.theme.cardSurface)` and the outer column `cardBackdrop`.
5. **iOS's literal system blue on the sync setup, not the accent.** iOS hard-codes #007AFF/#0A84FF
   there. Sepia counts as a light scheme (as iOS's `colorScheme`). Reverse: pass `tokens.accentInk`
   as `iconColor` and use `glassFill` for the tile.
6. **Device word "device".** iOS names the iPhone/iPad/Mac; Android cannot tell a phone from a
   tablet reliably for copy, so it says "device". Reverse: change `WelcomeBoardCopy.LOCAL_LIBRARY`.
7. **Button label case unchanged.** "Choose Sync Folder" and "Not Now" stay title case, as iOS.

## Tests added

- `onboarding/FirstRunStateTest.kt` (JVM)
  - `welcomeCopyIsIOSWordingWithAndroidDeviceAndLock`: mirrors iOS
    `SystemBoardCopyTests.welcomeDescribesTheRunningPlatform`, plus the footer line, no Face ID or
    iPhone, and "Kudos" in the accent span of the two-line title.
  - `syncOnboardingRowsAreIOSSentenceCaseWithTheAndroidPicker`: mirrors the copy half of
    `SystemBoardCopyTests.syncOnboardingOneTapDismissWritesExistingPreference`; sentence case,
    picker named, no iCloud/Apple, subtitle "any time" with a full stop.
  - `syncOnboardingBlueFollowsTheThemesScheme`: iOS `iconBlue` / `heroTileFill` per theme.
- `onboarding/FirstRunDemoScreensTest.kt` (Robolectric)
  - `welcomeFooterHoldsStraplineAndDisclaimerAboveContinueAndGitHub`: old strapline gone, footer line
    under the rows, Continue under it, GitHub under Continue, title is a heading.
  - `syncSetupShowsSentenceCaseRowsAndAnnouncesConnecting`: old title-case rows gone, new rows shown,
    heading, error row, Choose Sync Folder calls back; while connecting the spinner is announced,
    Not Now and the checkbox are disabled and Not Now does nothing.
  - Existing tests updated for the new copy; the four-theme large-text test now checks the footer
    line, the subtitle and every sync row title and message for clipping at font scale 2.

## Possible iOS bugs (not fixed; iOS untouched)

- `WelcomeBoardCopy.localLibrary` adds "Mature works can hide behind Face ID." only when the device
  name is "iPhone". iPhones with Touch ID (iPhone SE) are told "Face ID", and iPads, which can lock
  mature works too, are not told at all. Worth checking whether the gate's own wording
  (biometry type) should drive this line.
- The sync setup's subtitle and title use different case conventions from its rows (title case
  "Protect Your Library" over sentence-case rows). Intentional on iOS as far as the code shows;
  noted only.

## Device-only checks

- Smallest phone at the largest font scale, both screens: every row reachable by scrolling, title
  wraps without clipping, Continue / Choose Sync Folder wrap inside the card-corner shape.
- Landscape on a phone: intro scrolls above the footer; footer does not cover the rows.
- Dark and OLED: the blue tile and row icons read; "View on GitHub" and "Not Now" in the accent ink.
- TalkBack: titles announced as headings; each row read as one item; "Connecting sync folder"
  while connecting; GitHub's hint read.
- 3-button navigation: footer bottom spacing above the nav bar looks right (iOS's 6/8 pt plus the
  inset).

## CI

Final run: Android workflow run 50216955600 on a90ac964, **success** (attempt 2); CI workflow
run 50216955617 success.

- Attempt 1: "Build and unit tests" (`./gradlew build`: compile, unit tests, lint) passed. The
  Kokoro v1.0 variant job failed on three tests outside this package: `SettingsA66ParityTest` and
  `CoverArtBackupTest` (on the known-flaky list) and `AccountShortcutsScreenTest.
  seeAllPushesRealEditorAddRemoveReorderResetAndDoneUpdateCollectedGrid` (a 15 s
  `waitUntil` timeout in the Account shortcuts editor; not on the list, untouched by this
  package, and it passed in the main job of the same run). 4939 tests ran in that job.
- Attempt 2 (rerun of the failed job only): passed.
- This note's own commit touches only `docs/`, so it starts no Android run.
