# DATA-12: Backup, Sync Folder and Devices pages

Board row A-050. Branch `claude/android-parity-data-12`, cut from `claude/android-parity-wave2` at
`5d550d20`. Only `android/` and this file changed. No iOS file was edited, no dependency was added,
and the backup format, the merge rules and `SyncRepository` are unchanged: this package changes
pages and their wiring only.

## iOS files followed

- `Settings/SettingsBackupPage.swift` (`SettingsBackupPage`, `BackupSyncSummary`,
  `SettingsRowSummary`, `BackupSettingsSection` and its footer, the `SettingsNotice` titles)
- `Settings/BackupImportSheet.swift` (`BackupImportSheet`, `SystemBackupBoardCopy`)
- `Settings/SettingsView.swift` (`ReplaceLibraryConfirmationView`, `PreReplaceBackupNaming`, read)
- `Settings/SettingsSyncFolderPage.swift` (`SyncFolderDisplayCopy`, `FolderSyncSettingsSection`,
  `FolderSyncMetadataSection`, `FolderSyncDetailsView`)
- `Settings/PairingSheet.swift` (`TrustedDeviceCopy`, `TombstoneTrustSettingsSection`,
  `TrustedDeviceRow`, `RevokeDeviceSheet`, `PairingSheet`)
- `Settings/SettingsRoute.swift` (`SettingsHubValue.syncFolder`)

## What changed

### Restore sheet (`backup/BackupScreen.kt`, `ImportBackupChoices`)

The choose step is iOS's `BackupImportSheet.chooseStep`:
- Title "Restore Backup" with Cancel.
- Contents card: download icon, "Kudos backup, Oct 20" (the manifest's `exportedAt`, month and
  day), "N works · N queues · N collections · size" (the picked file's size, measured once when it
  is staged), then Saved links and Custom fonts counts.
- One card of two selectable rows, "Merge with This Library" and "Replace This Library" (the second
  only when the library holds something Replace would remove, iOS `hasAnythingReplaceWouldRemove`,
  unchanged), each with iOS's detail line and a radio mark. Merge is selected when the sheet opens.
  TalkBack reads them as radio buttons with a selected state.
- One "Restore" button (SHELL-2 `KudosButton`, primary, confirm size). With Merge selected it
  merges; with Replace selected it opens the Replace step in the same sheet.
- iOS's note under it when Replace is offered: "Works removed by Replace go to Recently Deleted.
  Review what will change before confirming."

The Replace step is iOS's `ReplaceLibraryConfirmationView` in the same sheet: Cancel (back to the
choice, the choice kept), title "Replace Library", and the red "Replace Library" confirm at the top
right, disabled until the removal is ticked and 1.5 s have passed (unchanged gate). The five counts,
the far-fewer warning, the removal toggle, the pause-sync toggle and its line, and iOS's footer are
as before. Android's old separate "Merge" and "Replace Library…" action cards, their own footers,
the "Back" button and the extra "Pause sync (recommended). The sync folder is not wiped." line are
gone.

### Backup page (`backup/BackupScreen.kt`)

iOS `SettingsBackupPage`:
- "Sync folder" section: one summary row, "Sync Folder", with the hub's value (Off, Error, On,
  Paused) and iOS's detail line ("No folder connected", "Kudos · Not synced yet", "Kudos · Synced
  Oct 18, 2025 at 12:00 PM"). It opens the Sync Folder page through a new shell route
  `Routes.SyncFolder` ("sync-folder"), registered like `Routes.Backup` (account sheet, subject
  header, tab bar hidden), because the Backup page lives outside the Settings screen's own pages.
- "Backup file" section: Export Backup…, Import Backup…, the indeterminate bar while either works,
  and iOS's footer. Android's two lines of version and trust notes stay below it; the line that
  repeated what Merge and Replace do was dropped, since the Restore sheet now says it.
- Results are alerts with iOS's titles (`SettingsNotice`): "Backup Exported", "Couldn't Export
  Backup", "Couldn't Read Backup", "Backup Imported", "Library Replaced", "Couldn't Import Backup",
  and "Could Not Save an Undo Copy". The messages are Android's existing ones. They used to be an
  inline line under the buttons. The incoming-file path (`importOnly`) uses the same alert.
- The Devices section is no longer on this page (iOS shows it only on Sync Folder).

### Sync Folder page (new `settings/SettingsSyncFolderPage.kt`; removed from `SettingsPages2.kt`)

Moved to its own file, named after iOS's, so DATA-13's edits to `SettingsPages2.kt` don't collide.
Sections in iOS's order:
- **Sync folder.** Connected: a header row (blue cloud tile, the folder heading, the status line in
  red for an error, green when up to date, else secondary), Auto Sync toggle, Sync Now, Sync Details
  (value "Pending" or "0 pending", opens a sheet), Change Folder, and "Remove This Device from
  Sync" in red. Not connected: Choose Sync Folder. A progress row while syncing or preparing. Footer:
  iOS's footer, then "Your library stays on this device; it just stops syncing." while connected.
  The old "Folder" and "Last Synced" rows, the stored-error footnote, the result footnotes and the
  long cloud-storage footnote are gone: the heading, the status line and Sync Details now carry
  them, as on iOS.
- **Devices** (`backup/PairingSheet.kt`, `PairingCard`): "This Device" with "Signs deletions with
  its own key · synced 2 min ago" (a long press, or the TalkBack action, copies the key, as iOS's
  context menu), the skipped-deletions row with a warning icon, the paired devices (device icon,
  name, "Trusted since Oct 20", Rename and Undo Trust or Revoke beside them, stacked below at
  accessibility text sizes), "No other devices paired yet.", "Add a Device…" and the status line.
  The 64-character key no longer sits on the page; the sheet still shows it. Android keeps its own
  footer (no Apple-account auto trust).
- **Library metadata.** Metadata, Last Checked, Check Metadata / Retry Metadata Prep (as before,
  now its own section with iOS's header); the check's error is its footer.
- **Sync Details sheet** (iOS `FolderSyncDetailsView`): Status (Connected, Auto Sync, Pending
  Changes, Last Synced with seconds, Last Error) and this session's Last Sync Result, or "No sync has
  run yet this session."
- **Alerts** as iOS: "Couldn't Connect Sync Folder" when the folder cannot be connected (this used to
  be an uncaught exception from `takePersistableUriPermission` in the page's scope) and "Folder Sync
  Couldn't Finish" when Sync Now ends in an error (the error also stays as the status line).
- The folder's own name is read once from its provider (`DocumentFile.name`) off the main thread;
  the tree address's last segment stands in until then. Google Drive folders read "Google Drive ›
  Name", as iOS reads "iCloud Drive › Name".

### Pairing sheet (`backup/PairingSheet.kt`)

iOS copy: title "Add a Device", the "Sync with another device" header card with iOS's non-scanning
explanation (the macOS text: "Show your code so another device can trust deletions from this
device."), "Show a Code on This Device" / "Hide My QR Code", "Copy My Key", "Type a Key Instead",
"I got this key from my own device". The revoke dialog's title is "Revoke <name>" ("Revoke This
Device" without a name).

### Copy helpers (new `backup/BackupSyncPageCopy.kt`)

Kotlin ports of `SyncFolderDisplayCopy`, `BackupSyncSummary`, `SystemBackupBoardCopy`,
`TrustedDeviceCopy`, `BackupSettingsSection.footerText`, iOS's Replace footer, and
`FolderSyncSnapshot` read from Android's `SyncSettings` (`isDirty` is `hasPendingChanges`).

## Tests added

- `backup/BackupSyncPageCopyTest.kt` (Robolectric for `Uri`), mirroring iOS
  `SettingsBoardCopyTests.syncFolderDisplayCopyCoversHeadingStatusPendingAndFooter`,
  `SettingsBoardCopyTests.devicesBackupAndImportCopyMatchBoard`,
  `SystemBoardCopyTests.syncActionsUseTheCurrentDeviceName`,
  `SystemBoardCopyTests.restoreFormatsManifestDateCountsAndOptionalArchiveSize`,
  `SettingsFid3Tests.syncDetailReadsTheSnapshot`; plus the hub value and the snapshot read from
  `SyncSettings` (local and Drive tree addresses).
- `backup/ReplaceUndoCopyRecoveryTest.kt`, mirroring iOS `ReplaceUndoCopyRecoveryTests`: importing
  the undo copy with Replace brings back the saved link and saved search Replace removed; with Merge
  it does not. This is what the Replace step's footer promises.
- `settings/SettingsSyncFolderPageTest.kt` (Compose): the connected section's rows and their
  callbacks in iOS order, the rows disabled while syncing, the unconnected section, the Sync Details
  content with and without a last result, and the Backup page's summary row opening the page.
- `backup/ImportBackupChoicesTest.kt` rewritten for the new sheet: contents card, both rows with
  Merge selected, one Restore button; Merge restores at once; Replace opens the Replace step and
  Cancel returns with the choice kept; the confirm runs only when enabled and passes pause-sync;
  the footer, far-fewer and smaller-file cases kept.
- Updated for the new copy: `PickedBackupImportTest`, `PairingSheetA88Test`,
  `Brief3hbContentTest.backupSummaryAndActionsUseElevatedGroundInLightAndSepia`,
  `SettingsStringsTest` (Disconnect, Select sync folder and Change sync folder became Remove This,
  Choose Sync Folder, Change Folder and Sync Details; the copy file is scanned too).
- iOS `PreReplaceBackupNamingTests` and `PairingKeyCodecTests` are already mirrored by
  `PreReplaceSafetyCopyTest` and `PairingKeyCodecTest`; naming and the codec did not change.

## Decisions (and how to reverse them)

- **"Reset settings to defaults" stays on the Backup page**, below the Backup file section, with its
  confirmation. iOS has no such row; the package asks to decide this with the owner, and no owner
  answer was available to this lane. It loses no library data. To remove it, delete the last
  `item {}` of `BackupScreen` and the `DestructiveConfirmation` under it, and drop the label from
  `SettingsStringsTest`.
- **Device word.** iOS names the model ("This iPhone", "Remove This iPad from Sync"). Android says
  "Device" in titles and "device" in sentences, as Settings and Writing already do
  (`SettingsThisDeviceName`). Change `SyncThisDeviceTitleName` / `SyncThisDeviceSentenceName` in
  `BackupSyncPageCopy.kt` (for example to "Phone"/"Tablet" by screen width).
- **The undo copy is still taken when Replace is confirmed, not when the Replace step opens**, and
  Android still never replaces without one (DECISIONS 2026-10-16), so iOS's "A copy of your current
  library was saved as …" line and the "I understand the risks" override are not shown; Android's
  sentence saying a copy is made first stays in the Replace step. The file name appears in the
  "Library Replaced" alert.
- **Pause Library Sync is offered only while Auto Sync is on** (as before). iOS offers it whenever a
  folder is connected; pausing a paused sync does nothing.
- **Sync Details lists the five counts Android records** (Conflicts Folded, Works Restored, Queues
  Suppressed, Queues Revived, Ambiguous Queue Conflicts). iOS also lists Read Remote File, Wrote
  Remote File and Missing Remote File; Android's `SyncResult.Success` does not record them, and
  adding them means changing `SyncRepository.runSyncLocked`, which this package leaves alone. A
  follow-up can add the three flags there and three rows here.
- **No undo toast.** iOS shows no toast on these pages (alerts and the Devices status line only), and
  none of their actions has an undo iOS offers, so SHELL-3's toast centre is not used here.
  "Remove This Device from Sync" has no confirmation, as on iOS: it keeps the library and the folder.
- **Google Drive in the heading.** Only Google Drive's provider is named, as iOS names only iCloud
  Drive. Extend `syncFolderProviderName` for other providers.
- **New route `Routes.SyncFolder`.** The Backup page is a shell route, outside the Settings screen's
  own navigation, so its summary row cannot reach Settings' `folder_sync` page. The Settings hub
  still opens `folder_sync`; both draw the same `SettingsFolderSyncPage`. To reverse, drop the
  route and pass `onOpenSyncFolder = null` (the row then shows without a link).
- **The device key stays visible in the pairing sheet** (Android only), since Android has no
  context menu to discover Copy Key on the This Device row.

## Possible iOS bugs (not fixed; iOS is not edited here)

- `ReplaceLibraryConfirmationView` takes the undo copy in `onAppear`, so every visit to the Replace
  step writes a full library copy to Documents, even one the reader cancels. The unique names stop
  one copy overwriting another (as its comment says), but opening and cancelling Replace a few times
  on a large library leaves that many full copies behind, which the reader never asked for.

## Not verified here

- No local build: the Android SDK is not installed in this session, so compile, lint and tests ran
  only in CI (below).
- The folder's display name from a real provider (`DocumentFile.name` for Google Drive, a local
  folder, and a USB or SD card tree), and what the heading reads for providers other than Drive.
- Whether the Sync Folder route inside the Account sheet keeps its back button and tab-bar state as
  the Backup route does (registered the same way, not run).
- TalkBack reading of the Restore rows, the This Device row's custom action, and the long press.
- The Replace path end to end (copy, pause, import) was not changed and was not rerun beyond the
  existing tests.

## Device-only checks

- SAF folder picker on Google Drive and on a local folder: connect, heading name, Sync Now, status
  colours, Sync Details, Change Folder, Remove This Device from Sync, and the connect-failure alert.
- Replace on a real library with Pause Library Sync on: the Restore sheet's Replace row, the Replace
  step's gate, the undo copy in Documents, sync paused afterwards.
- Restore sheet on a narrow phone and at the largest text size (header buttons and the two rows).
- The Backup page's Sync Folder row from Settings and from the Account sheet.

## CI

Android workflow run 50876718608 on `6571c16d` (the last commit that touches `android/`):
- Attempt 1: Kokoro v1.0 job passed; "Build and unit tests" ran 5,409 tests with 1 failure,
  `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`
  (a DataStore `first()` timing out after 5 s; on the LESSONS.md flaky list, not in code this
  package changed, and it passed in the Kokoro job). Lint: 0 errors.
- Attempt 2 (failed job rerun once): both jobs passed, BUILD SUCCESSFUL.

Gate: green. This note is the only later change (docs only, which does not start the workflow).

## Review round 1

The independent adversarial review of `eec510a5` gave FIX (one P2, five P3). What was done for
each finding:

- **P2-1. Opening Sync Folder while a backup runs cancelled the run.** Fixed. The Backup page's
  Sync Folder row is now disabled while an export, prepare or import runs (`enabled = !busy`, the
  same flag that disables Export Backup… and Import Backup…), so the page cannot be left by that
  row mid-run. New test `backup/BackupSyncFolderRowBusyTest`: a test provider holds the picked
  file's read open, so the page is busy; the row is then disabled and a tap opens nothing; once the
  read fails the "Couldn't Read Backup" alert shows and the row opens the page again. The deeper
  cause, the work living in the page's `rememberCoroutineScope` (LESSONS.md, WRITE-8), is older
  than this package and is left as it was; Back still cancels a run, as before this package.
- **P3-1. The Android-only notes were removed although owner question 9 keeps them.** Fixed. Both
  blocks are back below iOS's footer exactly as they were before this package, including the
  "Merge adds works that are not already here. Replace Library makes this device match the file."
  line and the second block ("AO3 passwords are never stored.", the CSRF line and the ZIP-path
  line). The earlier "What changed" text above ("Android's two lines of version and trust notes
  stay"; the Merge/Replace line "was dropped") no longer holds: nothing of the two blocks is
  dropped. The pairing section stays off the Backup page (it is on Sync Folder, as on iOS, which
  is this package's audit scope); that half of owner question 9 is now answered by the board row,
  not by the owner, and the owner documents were not edited by this lane (only `android/` and this
  note may change). The owner should know the pairing section moved.
- **P3-2. No test of the new route or of the 1.5 s gate.** Route: fixed, `NavigationRoutesTest`
  now asserts `Routes.SyncFolder`'s subject header, hidden tab bar, Account sheet route
  (`AccountSheetRoute.SyncFolder`, `belongsOnAccountSheet`) and title. The 1.5 s gate test is
  left: the gate lives in the private `ImportBackupDialog` inside a `ModalBottomSheet`, and a
  clock-driven sheet test is the kind that has been flaky in this suite. The gate's code is
  unchanged by this package. A follow-up can move the arming into a small state holder and test it
  with a virtual clock.
- **P3-3. The date check in `ImportBackupChoicesTest` depended on the JVM's zone and locale.**
  Fixed. The test pins UTC and `Locale.US` before each test and restores both after; the wrong
  comment is replaced.
- **P3-4. The heading could show the old folder's name just after Change Folder.** Fixed. The
  folder-name read clears the old name as soon as the folder changes, so the address's last
  segment stands in until the provider answers, as on first connect.
- **P3-5. Parity and accessibility gaps.**
  - Restore sheet header: fixed. Cancel is the leading item in both steps, and the title is
    centred in both, as iOS's inline title. In the choose step an invisible, disabled copy of the
    Cancel button on the right keeps the title centred; it is hidden from TalkBack.
  - Merge and Replace rows: fixed. Their card is a `selectableGroup()`, so TalkBack reads them as
    one radio group.
  - Copy Key: fixed. Below Android 13 (which shows no clipboard confirmation) the Devices status
    line says "Copied this device's key."; when the key is unavailable it says "This device's key
    is unavailable." on every version. The pairing sheet's own "Copy My Key" button is unchanged
    (it was not part of the finding).

Not verified here: TalkBack's reading of the group and the hidden placeholder, and the header's
look at the largest text size, need a phone. No local build (no Android SDK); CI below is the gate.

### CI for round 1

Android workflow run 50953967914 on `57f91614` (the last commit that touches `android/`; the run on
`148e9743` was superseded and cancelled by the workflow's concurrency group): both jobs, "Build and
unit tests" and "Kokoro v1.0 variant (build and unit tests)", passed on the first attempt, BUILD
SUCCESSFUL, no test failures (Gradle prints no count on a green run). Gate: green. This note is the
only later change (docs only, which does not start the workflow).
