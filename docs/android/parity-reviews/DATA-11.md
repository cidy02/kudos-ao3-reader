# DATA-11: Settings pages left after A-SET-1 (privacy, account, about)

Package: DATA-11 in `docs/android/PARITY_AUDIT.md` (branch `claude/android-parity-audit`).
Branch: `claude/android-parity-data-11`, cut from `claude/android-parity-wave2` at `46b2d918`.

Only `android/` and this file changed. No iOS file was edited and no dependency was added or
removed.

## iOS files followed

- `Settings/SettingsAccountPages.swift` (`SettingsAccountPage`, `SettingsPrivacyPage`, `dataRow`,
  `SkeletonListRow` use)
- `Settings/LocalDataClearDialogs.swift` (the four clear questions, their buttons and actions)
- `Features/Account/PrivacyDataView.swift` (Title Case section titles and row labels)
- `Settings/AboutView.swift`, `Settings/LegalNoticesView.swift`, `Legal/ThirdPartyNotices.txt`
  (read only: About, What's New, Legal and Third-Party Notices were already ported in wave 0 by
  NOTICES / WRITE-3, and Android's notices file lists Android's own dependencies)
- `WorkActionUndo.softDelete` / `undoSoftDelete` and `softDeleteMessage` for the history Undo

## What changed

### Settings › Privacy (`settings/SettingsAccountPages.kt`, `settings/LocalDataClearDialogs.kt`)

- New `SettingsPrivacySettingsPage`, laid out as iOS `SettingsPrivacyPage`:
  - "Mature and Explicit works" panel: Explicit rating tile, "Hide mature content" toggle; while
    on, the Blur / Hide Completely segmented control and "Require biometric to reveal". The footer
    is iOS's two texts (on / off).
  - New "Data on this device" panel with four rows, each a title, a measured figure in tabular
    digits and an inline destructive button (the only control in the row):
    Browse cache (Clear / Cleared, size of the fandom catalogue cache file),
    Reading history (Clear…, work count), Reading positions (Clear…, count),
    Downloads of finished works (Free…, "N works · size"). Footer says the AO3 sign-in stays
    encrypted on this device and is never in a backup.
  - "Privacy and Local Data" link card opening the existing Privacy and Local Data page.
- `LocalDataClearDialogs` (new) is the one place both pages ask and act, as on iOS, so Privacy and
  Privacy and Local Data use the same words: titles, messages (history mentions the 90-day
  Recently Deleted window from `WorkRepository.RECOVERY_WINDOW`), and counted buttons
  ("Clear 3 Works", "Free 2 Files", "Clear 4 Positions", "Clear 1.2 MB"). Each goes through
  `DestructiveConfirmation`.
- Clearing reading history now moves the works to Recently Deleted and shows an Undo toast through
  SHELL-3's `ActionToastCenter` ("Moved to Recently Deleted." / "Moved N works to Recently
  Deleted."). Undo restores only the works still in Recently Deleted (iOS `undoSoftDelete`).
  New `WorkRepository.softDeleteHistoryOnlyWorks()` and `undoSoftDelete(ids)`;
  `softDeleteHistoryOnly()` keeps its signature.
- `LocalDataFootprintScanner` gained `cacheBytes()` and `copyBytes(workIds)` for the panel's
  figures.

### Privacy and Local Data (`settings/PrivacyDataScreen.kt`, `settings/LocalDataFootprint.kt`)

- Section titles, row labels and button labels in iOS Title Case ("Stored on This Device",
  "Downloaded Works", "Free Up Space", "Clear Reading History", "AO3 Session", "Remove AO3
  Session", ...). Size rows too ("Works You're Reading", "Original Files Kept", ...).
- Its confirmations now come from `LocalDataClearDialogs`.

### Settings › AO3 Account (`settings/SettingsAccountPages.kt`)

- Restoring: a skeleton row (iOS `SkeletonListRow`), hidden from TalkBack except a test tag.
- Signed in: 36 dp avatar circle with the username's first letter, coloured from the username's
  cover hue (iOS `CoverArt.hue`) through `SubjectPalette`; "Logged in as <name>"; subtitle
  "Session stored on this device only"; "AO3 Preferences" row (opens the existing AO3 Preferences
  route); "Log Out" with the existing confirmation.
- Signed out, signing in, expired or error: "Log In to AO3…" row in action ink without a chevron
  (new `showsDisclosure` parameter on `SettingsValueRow`), as iOS shows the log-in row for
  `signingIn` too.

### Settings › About (`settings/SettingsPages2.kt`, `account/AboutScreen.kt`)

- Settings › About is now iOS `AboutView` itself (the wave 0 `AboutScreen`, with What's New,
  Legal and Third-Party Notices from the checked-in notices files), instead of Android's own
  intermediate page. Android's Software Update panel is kept, drawn below the links through a new
  `extraItems` slot on `AboutScreen`.
- `SettingsScreen` lost `onOpenAbout` and gained `onOpenAO3Preferences` and
  `onMarkChangelogSeen`; `AppNavHost` passes them.

## Tests

New `settings/SettingsAccountPagesTest.kt` (Robolectric, fakes only, no network):

- Copy: `accountCopyMatchesBoard`, `privacyNamesBothModesAndUsesTheSizeOfEligibleDownloads`,
  `clearDialogsAskTheSameQuestionWithTheSameWords` (mirror iOS `SettingsBoardCopyTests` and
  `SystemBoardCopyTests`).
- Account: `accountShowsASkeletonWhileTheSessionRestores`,
  `signedOutOffersTheLogInRowAndTheFooter`,
  `signedInShowsWhoWhereAndOpensAO3PreferencesAndAsksBeforeLoggingOut` (iOS `SettingsHubTests`).
- Privacy: `privacyHasTheMaturePanelTheDataPanelAndTheLinkInIosOrder`,
  `turningHidingOffHidesItsControlsAndChangesTheFooter`,
  `clearingHistoryAsksMovesItToRecentlyDeletedAndOffersUndo`,
  `eachClearAsksFirstAndCancelKeepsEverything`,
  `clearingTheBrowseCacheSaysClearedAndFreeingRemovesOnlyTheFinishedCopy`,
  `undoRestoresOnlyWorksStillInRecentlyDeleted` (iOS `LocalDataClearingTests`).
- About: `settingsAboutIsTheAboutScreenWithAndroidRowsUnderTheLinks`.

Updated: `PrivacyDataScreenTest` and `LocalDataFootprintTest` (Title Case labels),
`SettingsStringsTest` (also scans `account/AboutScreen.kt`, where "Source on GitHub" now lives).

## Decisions, and how to reverse each

1. **Settings › About is `AboutScreen`.** Android's old page (Version row, "Privacy and local data"
   link, "About Kudos" row, footnote) is gone; iOS has no such page. Reverse: restore the old
   `SettingsAboutPage` body from `46b2d918` in `SettingsPages2.kt` and the `onOpenAbout` parameter.
2. **Software Update stays, under the links.** iOS has no in-app update check; Android sideloads.
   Reverse: pass `extraItems = null` in `SettingsAboutPage`.
3. **"device" for iOS's "iPhone".** `SettingsThisDeviceName`. Reverse: change that constant.
4. **"encrypted on this device" for iOS's "Keychain".** Android keeps the session in
   `EncryptedFileAO3SessionStore` with backups off. Reverse: edit `SettingsPrivacyCopy.DATA_FOOTER`.
5. **"Require biometric to reveal" kept** (iOS: Face ID / authentication). `SettingsStringsTest`
   requires the Android word. Reverse: edit `AUTHENTICATION_TITLE` and that test.
6. **Reading history keeps Android's rule** (`isHistoryOnly`, which spares works queued for later).
   See the possible iOS bug below. Reverse: change `WorkRepository.softDeleteHistoryOnlyWorks`.
7. **Title Case also for row and button labels** on Privacy and Local Data, not only section
   titles, because iOS uses Title Case there too. Reverse: the old strings are in the diff.
8. **Undo restore runs in the app's process scope** (`KudosApplication.launchIo`), so it still
   runs if the page closes before the toast's Undo is pressed. Falls back to the page's scope in
   tests. Reverse: use `scope.launch` only.
9. **Reuse of the existing `SettingsToggleRow`** for the biometric row (same `SubjectFormRow` look
   as Settings › Display). Reverse: give the Privacy page its own row.
10. **Restoring skeleton hidden from TalkBack** (iOS hides `SkeletonListRow` from VoiceOver).
11. **No delete haptic after clearing history.** iOS plays `Haptics.deleted()`; HAPTICS.md puts
    delete haptics in SHELL-12. Reverse: add it there.
12. **Browse cache button with no scanner** says "Clear" (no size), and its figure reads "—".

## Possible iOS bugs (not fixed)

- `LocalDataClearDialogs` "Clear Reading History" on iOS picks works with `!hasEPUB &&
  !isProtected`. `isProtected` (`Models.swift`) covers saved, favourite, kept offline, no AO3 id
  and unavailable, but not Want to Read / queued. So a queued work with no download can be moved
  to Recently Deleted although the dialog says only reading history is cleared. Android spares
  queued works.
- The audit's note that Android adds "Draft recovery" is out of date: iOS has "Draft Recovery"
  on Privacy and Local Data too.

## Device-only checks

- Biometric prompt when revealing a hidden mature work with "Require biometric to reveal" on.
- Each clear frees the space the row measured (Browse cache, Downloads of finished works), and the
  figures update after the clear.
- Undo toast placement over the Settings page and Undo after leaving the page.
- Back from About's inner pages (nested navigation inside the Settings route).
- Avatar colours in each theme and accent.

## CI

See the final report for the last run id and result.
