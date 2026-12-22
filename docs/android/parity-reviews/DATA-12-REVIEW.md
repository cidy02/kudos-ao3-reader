# DATA-12 adversarial review (Backup, Sync Folder and Devices pages, row A-050)

Branch `claude/android-parity-data-12` at `eec510a5`, base `5d550d20`. Reviewed with
`git diff 5d550d20 HEAD` and the files themselves, against iOS `BackupImportSheet.swift`,
`SettingsBackupPage.swift`, `SettingsView.swift` (`ReplaceLibraryConfirmationView`),
`SettingsSyncFolderPage.swift`, `PairingSheet.swift` and `SettingsRoute.swift`, and against
`docs/DATA_AND_PERSISTENCE_INVARIANTS.md`. Nothing was changed, built or pushed. The last commit
(`eec510a5`) touches only the review note; every code change is in `6571c16d`, and only `android/`
and the note changed.

## Verdict: FIX

One small P2: the new Sync Folder row on the Backup page stays tappable while an export or import
runs, and opening it cancels that run. The fix is a one-line `enabled = !busy`. Everything else
held up: Replace keeps its confirmation, its 1.5 s gate and its undo copy; Merge and Replace cannot
be mixed up; the device actions act on the right device and ask what iOS asks; connecting or
changing a folder runs the same sync as before. The rest of the findings are P3.

## Findings

### P2-1. Opening Sync Folder while a backup runs cancels the run (PLAUSIBLE, high confidence)

`android/app/src/main/java/io/github/cidy02/kudos/backup/BackupScreen.kt:288` (row),
`:402-427` (`BackupSyncFolderSummaryRow`).

Export, prepare and import all run in the Backup page's `rememberCoroutineScope()` (`:96`, launched
at `:126`, `:157`, `:216`). Export Backup… and Import Backup… are disabled while `busy`, but the new
Sync Folder summary row is not. It is clickable during a run, and the progress bar sits right below
it. Tapping it calls `navController.navigate(Routes.SyncFolder)`. Once the transition ends,
Navigation Compose disposes the Backup destination, which cancels its scope.

Failure scenarios:
- **Replace.** The reader confirms Replace with Pause Library Sync on. The undo copy is written,
  sync is paused, and the import starts. The reader taps Sync Folder to check it is paused. The
  import is cancelled. `applyMergeResultLocked` rolls Replace back inside its single transaction,
  so the library is not half-replaced. But Auto Sync is left off, an extra undo copy sits in the
  folder, the opaque overlays are dropped (the cancellation branch of `withOverlaysAside`), and no
  alert ever says the Replace did not happen. Coming back shows the page as idle, as if it worked.
- **Merge.** Merge commits its rows in one transaction and then installs each EPUB in its own
  transaction. A cancellation between those leaves a partial restore, with works whose book files
  are still owed, and no alert. Nothing local is lost; the restore is just incomplete without a
  word.
- **Export.** Cancelled during `exportV2ZipToFile`, the document the reader created in the picker
  stays behind as an empty `.kudosbackup` file under the name they chose (the `discard` in
  `copyOut` is reached only once copying has started).

Before this package the page had no in-page forward navigation; only Back could cancel a run,
which is unchanged. iOS's `NavigationLink` does not cancel its `Task`, so iOS has no such hazard.
Fix: pass `enabled = !busy` to the row, or skip `onOpen` while busy. The deeper cause, the work
being tied to the page's scope, is pre-existing and out of scope here. Not run on a device:
"disposed on navigate" is standard Navigation Compose behaviour, but I did not run it.

### P3-1. An open owner question was settled without saying so
`BackupScreen.kt:329-334`; `docs/android-port/OWNER-DECISIONS-ANDROID.md` section 9,
`docs/android-port/OWNER-SUMMARY.md:255`.
Owner question 9 lists two Android-only items on the Backup page, "Two blocks of technical notes"
and "the pairing section", with "Until answered: kept". The package removes the pairing section,
which is within its audit scope ("Devices section only on Sync Folder"). It also removes the whole
second notes block ("AO3 passwords are never stored. / AO3 cookies, CSRF tokens, and session files
are excluded from backups. / Backup import treats ZIP paths and filenames as untrusted input.") and
one line of the first block. The builder's note says "Android's two lines of version and trust
notes stay" and mentions only the Merge/Replace line as dropped, so the removal of the
security-notes block is unrecorded. Neither owner document was updated: both still say these items
are kept on the Backup page.
Scenario: the owner later answers B ("keep them") believing the notes are still there, and they
are already gone. Fix: restore the block, or record its removal in the note and the owner
documents.

### P3-2. No test covers the Replace gate's 1.5 s delay or the new route
- `ImportBackupDialog` (`BackupScreen.kt`, private) holds the 1.5 s `LaunchedEffect`. The
  `ImportBackupChoicesTest` cases pass `replaceEnabled` in, so the gate itself is never exercised:
  a regression that enabled the confirm at once would stay green. This gap existed before, but this
  package moved the confirm into the header, which makes it more exposed.
- `Routes.SyncFolder` is added to `AccountSheetRoute`, `hidesTabBar` and the subject-header list,
  but `NavigationRoutesTest` was not extended (it asserts each of these for `Routes.Backup`).

### P3-3. A test's time-zone claim is wrong
`android/app/src/test/java/io/github/cidy02/kudos/backup/ImportBackupChoicesTest.kt:189`.
"Noon UTC, so the day is the 20th in any zone the test JVM runs in" does not hold: at UTC+12 or
later (for example New Zealand daylight time, UTC+13), 12:00Z on Oct 20 is Oct 21, so
`"Kudos backup, Oct 20"` fails. The card also formats with the default locale, so a non-English JVM
fails too. CI runs in UTC and English, so CI is green. Fix: inject the zone and locale, or pin them
in the test (`BackupSyncPageCopyTest` already passes `utc`).

### P3-4. The heading can show the old folder's name just after Change Folder
`BackupScreen.kt:437` (`rememberFolderSyncSnapshot`).
`produceState(initialValue = null, sync.folderUri)` does not reset its value when the key changes.
After Change Folder, the heading and the Backup row keep the previous folder's provider name until
the new `DocumentFile.name` read returns, while the status line already describes the new folder.
Cosmetic, and short on a local provider. On a slow cloud provider it could read as "still syncing
to the old folder" for a moment.

### P3-5. Minor parity and accessibility gaps (no data risk)
- Restore sheet header (`BackupScreen.kt:538` onward): iOS puts Cancel on the leading side in both
  steps. Android puts it on the right in the choose step and on the left in the Replace step, so in
  the Replace step the destructive "Replace Library" sits where Cancel just was. A reflex tap there
  cannot fire it, because it is disabled until the removal is ticked and the 1.5 s pass. Still,
  matching iOS (Cancel leading in both steps) avoids teaching that position.
- The two mode rows use `Modifier.selectable(role = RadioButton)`, but their parent has no
  `selectableGroup()`, so TalkBack does not announce them as one group ("1 of 2").
- Copy Key on the This Device row (long press, or the TalkBack action) gives no feedback below
  Android 13, which shows no clipboard confirmation. When the key is unavailable it silently copies
  nothing. Before, the key was shown on the page ("Unavailable" when missing).

## Claims checked and held (CONFIRMED in code unless noted)

- **Replace still asks the same confirmation.** The counts, the far-fewer warning, the
  "Remove N works…" toggle (asked even at zero), Pause Library Sync with its line, iOS's footer
  (identical to `ReplaceLibraryConfirmationView.replaceFooterText`) and Android's "copy first" line
  are all in `ReplaceLibraryReview`. The confirm is `enabled = replaceEnabled`, which is
  `replaceArmed && acknowledgeRemoval`. The `LaunchedEffect(reviewingReplace, acknowledgeRemoval,
  willRemove)` 1.5 s arming is unchanged. Cancel in the Replace step clears the tick, so re-entering
  starts a fresh 1.5 s. The undo copy is still made in `runImport` before any import, flushed
  durably, and a failure blocks Replace ("Could Not Save an Undo Copy", library untouched),
  per DECISIONS 2026-10-16. iOS's "I understand the risks" override is still not offered.
- **Merge and Replace cannot be mis-sent.** `replaceChosen = hasReplaceableRecords &&
  replaceSelected`. Restore merges only when that is false, and with it true it opens the Replace
  step, which does not import. Merge is selected on open. A second tap after Restore or Confirm is a
  no-op: `runImport` nulls `pendingImport` first and returns when it is null. The Replace step
  passes `syncEnabled && pauseSync`, as before.
- **"Replace only when there is something to remove".** `hasReplaceableRecords` comes from
  `BackupMergeService.preview` and is unchanged: active works, bookmarks, saved searches,
  non-deleted collections, and queues other than Saved for Later, which mirrors iOS
  `hasAnythingReplaceWouldRemove`. The row, the note and the button all read that one value. A
  library with no works but with saved links still gets Replace (test
  `replaceIsOfferedWhenABookmarkWouldBeRemoved…`).
- **Restore card.** The title comes from the manifest's `exportedAt` (month and day, the iOS
  format). The summary counts `works.size`, `readingQueues.size` and `collections.size` with iOS's
  plural rules. The size is the staged copy's `length()`, through the ByteCountFormatter port
  `LocalStorageFootprint.formatted`. Saved links and fonts are counted from the manifest, as on iOS.
- **Device actions.** Each row's closures capture that row's `device`. Undo Trust calls
  `trustStore.undoTrust(device.publicKeyHex)` with no confirmation (iOS has none). Revoke opens
  `RevokeDeviceDialog` for `revokeTarget = device`, and the confirm uses that target. The title is
  now iOS's "Revoke <name>" / "Revoke This Device"; the reason picker and logic are unchanged.
  Rename resets the draft to the current label, as iOS does. The undo window now reads
  `trustStore.undoWindow` (24 h) instead of a duplicate constant. Copy Key copies
  `PairingKeyCodec.encode(hex)`, iOS's payload.
- **Sync folder.** "Remove This Device from Sync" runs `SyncRepository.disconnect()` without a
  confirmation, as iOS does. That keeps the library and the folder, clears this device's wiring,
  and is disabled while syncing (iOS `.disabled(isSyncing)`). Sync Now, Change Folder and Choose
  are disabled while syncing or preparing, as on iOS. Connect, then sync, is the same path as
  before. A failed `connect` (SecurityException from `takePersistableUriPermission`) now shows
  "Couldn't Connect Sync Folder" and starts no sync; before, it was uncaught in the page scope. A
  sync error shows "Folder Sync Couldn't Finish" and keeps the earlier session result, as iOS
  `lastFolderSyncResult` does. `SyncRepository` is untouched.
- **Routes.SyncFolder from every entry point.** It is registered with `sharedComposable`. Because
  it is in `AccountSheetRoute`, `belongsOnAccountSheet` is true, so the Account sheet's
  `accountRoutesOnly` host registers it too. It is in `hidesTabBar` and the subject-header list
  beside `Backup`, and has the title "Sync Folder". Both Backup entry points (Account, Settings
  hub) navigate on their own host's controller, so the row reaches it from both. The Settings
  screen's own `folder_sync` page draws the same composable. The importOnly overlay in `KudosApp`
  draws no page, so it shows no row. Not run on a device.
- **Hub word and detail line.** `hubValue` and `BackupSyncSummary.detail` match iOS line for line.
  `folderHeading`, `statusLine`, `relativeSyncAge` and `pendingLabel` match
  `SyncFolderDisplayCopy`.
- **Alerts.** Every result now reaches the reader as an alert with iOS's title. The importOnly path
  still calls `onIncomingHandled` on OK or dismiss, as before.

## Test quality

- Good. `ReplaceUndoCopyRecoveryTest` is a real end-to-end check of the footer's promise against
  `BackupRepository` (Replace with the undo copy restores the link and the saved search; Merge does
  not). The rewritten `ImportBackupChoicesTest` asserts the selected state, that Restore merges or
  opens Replace, and that Cancel keeps the choice. The copy tests pass explicit zones.
  `SettingsSyncFolderPageTest` checks row order, the disabled states and the unconnected case.
- Gaps: P3-2 and P3-3 above. Also, no test checks the Backup page's alert titles, or that the
  incoming-file (importOnly) path still closes after an error alert.

## Could not check

- No build or test run here (no Android SDK in this session). I did not check the CI run the note
  cites (run 50876718608, green on attempt 2), because this review contacts no website.
- Runtime: that navigating away disposes the Backup page and cancels its job (P2-1 is reasoned from
  Navigation Compose's lifecycle, not observed), TalkBack reading, back-stack and tab-bar behaviour
  of the new route inside the Account sheet, and real SAF providers (Drive and local folder names,
  the connect-failure alert).
- iOS was read, not run. The builder's possible iOS bug (an undo copy written on every visit to
  the Replace step) matches the code: `onAppear` calls `makePreReplaceBackup()`.

---

# Round 2 (fix round `eec510a5..f3012bc2`)

Reviewed `git diff eec510a5 HEAD` (commits `148e9743`, `57f91614`, `f3012bc2`) and the files
themselves. Only `android/` and `docs/android/parity-reviews/DATA-12.md` changed. Nothing was
changed, built or pushed; no website was contacted.

## Verdict: LAND

The P2 is fixed and has a real regression test. The notes are back word for word. The header
change and the radio group leave Replace's gate intact. What is left is P3: one cosmetic gap on the
disabled row, one stale status line on Copy Key, and an owner-document update that this lane is not
allowed to make and the coordinator has to carry.

## Round 1 findings

- **P2-1 (Sync Folder row cancels a run): fixed.** `BackupScreen.kt:293` passes `enabled = !busy`,
  and `:426` hands it to `clickable`. `busy` is the same flag that disables Export and Import. It is
  set by export (`:127`), prepare (`:158`) and import (`:217`), and cleared only in their `finally`.
  Every way off the page while busy:
  - Sync Folder row: covered.
  - Any other new link: none. The page's only other rows are Export and Import, both disabled while
    busy, and "Reset settings to defaults", which opens a dialog on the same page and does not
    navigate.
  - Back, and dismissing the Account sheet: still cancel the run, as before this package. This is
    pre-existing and recorded as out of scope.
  - The importOnly overlay draws no row.

  A sheet-to-run gap of about one frame exists: `pendingImport = null` closes the sheet before the
  launched coroutine sets `busy`. No real tap can land in it, so it is not a finding.
- **P3-1 (notes removed): fixed for the notes, residual for the owner documents.** Both blocks at
  `BackupScreen.kt:336-346` match `git show 5d550d20:…/BackupScreen.kt:305-315` character for
  character, including the Merge/Replace line. Only the comment above them differs. The pairing
  section's move off the Backup page is recorded in the DATA-12 note only. See N3.
- **P3-2 (no route test, no 1.5 s test): partly fixed.**
  - The route is fixed: `NavigationRoutesTest` asserts the subject header, the hidden tab bar,
    `AccountSheetRoute.SyncFolder`, `belongsOnAccountSheet` and the title.
  - The 1.5 s gate is still untested, and the note says so with its reason. The gate code
    (`BackupScreen.kt:495-501`) is unchanged.
- **P3-3 (time-zone claim): fixed.** `ImportBackupChoicesTest` pins UTC and `Locale.US` in
  `@Before` and restores both in `@After`. `SyncDisplayDates.monthDay` reads
  `ZoneId.systemDefault()` and `Locale.getDefault()` on every call, with no cached formatter, so the
  pin takes effect.
- **P3-4 (old folder name after Change Folder): fixed.** `BackupScreen.kt:456` resets the value to
  `null` when the producer restarts for a new `folderUri`. Only the one frame before the effect
  starts can still show the old name.
- **P3-5 (parity and accessibility): fixed, with one residual (N2).**
  - Cancel is now leading in both steps (`:562-572`), and the choose step's Cancel calls
    `onDismiss`.
  - The placeholder (`:593-599`) is disabled, has alpha 0 and has cleared semantics, so it is
    neither tappable nor read by TalkBack. Its text is "Cancel", so its width matches the leading
    button.
  - The mode rows' panel has `selectableGroup()` (`:614`). `SettingsPanel` applies the modifier to
    its outer Column, and the separator carries no semantics, so both rows are the group's
    children.
  - Copy Key: see N2.

## Requested checks

- **BackupSyncFolderRowBusyTest is a real test.** It drives the real `BackupScreen` through
  `incomingUri` with a provider that blocks `openFile`. It waits for "Preparing backup", asserts the
  row is not enabled, and checks that a tap does not call `onOpenSyncFolder`. It then lets the read
  fail, dismisses "Couldn't Read Backup", and asserts the row is enabled and opens once. It calls
  `BackupScreen`, not the row, so it compiles against the old code. There, `assertIsNotEnabled` (and
  the `opened == 0` check) fail. It covers the prepare run only; export and import use the same
  flag.
- **The Replace gate survives the header change.**
  - The confirm is still `enabled = replaceEnabled` (`:586`), which is
    `replaceArmed && acknowledgeRemoval`. `replaceArmed` is set only after
    `delay(1_500)` with `reviewingReplace && acknowledgeRemoval`.
  - Cancel in the Replace step still clears the tick, so the next visit starts disabled.
  - In the choose step the trailing slot is now an inert placeholder; before, it held Cancel. So no
    trailing header control turns into Replace Library under the finger: the reader never had a
    live button there in the step before.
  - Restore is a body button, not in the header. A double tap on it cannot reach the header
    confirm, and the confirm is disabled at that moment anyway.
- **Copy Key never claims a copy that did not happen.** "Copied this device's key." is set only
  after `clipboard.setText` returns, and only below Android 13. The blank-key branch says the key
  is unavailable and copies nothing. It can, however, keep a stale line that contradicts a
  successful copy (N2).

## New findings

### N1. P3. The disabled Sync Folder row looks enabled
`BackupScreen.kt:426`, `:433`, `:438-441`.

`clickable(enabled = false)` changes no colours. The title stays in primary ink and the chevron
stays visible, while Export and Import beside it dim to 45 % (`SettingsChrome.kt:301`).

Scenario: during an import the reader taps Sync Folder to check that sync is paused. Nothing
happens, and nothing shows why. The run is safe; the page just seems broken for that moment.

Fix: dim the title and chevron when `!enabled`, as `SettingsActionRow` does.

### N2. P3. Copy Key's status line can contradict the copy, and TalkBack hears nothing
`backup/PairingSheet.kt:143-154`, `:243`.

Problem 1, the stale line:
- A successful copy on Android 13 or later does not touch `status`.
- So once "This device's key is unavailable." has been shown (for example after a keystore hiccup),
  a later successful long press keeps that line.
- The system shows its "Copied" chip while the page still says the key is unavailable.

Problem 2, TalkBack:
- The status `Text` is not a live region.
- Below Android 13, a TalkBack user who runs the "Copy Key" custom action hears no confirmation.

Fix:
- Clear `status` (or set the copied line) on every successful copy.
- Make the line a polite live region, or announce the result.

### N3. P3 (docs, for the coordinator). Owner question 9 is now partly false
`docs/android-port/OWNER-DECISIONS-ANDROID.md:141-155`, `docs/android-port/OWNER-SUMMARY.md:255`.

Both documents say the pairing section is kept on the Backup page ("Android shows the same section
on both pages", "Until answered: kept"). After this package it is only on Sync Folder. The builder
recorded this in DATA-12.md and correctly did not edit the owner documents, since its lane allows
only `android/` and the note.

Scenario: the owner answers B ("keep them"), expecting the pairing section to stay on Backup, and
it is already gone.

Action: whoever merges this updates question 9, or tells the owner that half of it was settled by
the A-050 row.

### Test gap (minor)
No test covers the choose step's Cancel, which now branches to `onDismiss`. No test asserts that
the placeholder is absent from the semantics tree. `ImportBackupChoicesTest:113` exercises only
the Replace-step Cancel.

## Could not check (round 2)

- **No build or test run here** (no Android SDK). I did not open CI run 50953967914 that the note
  cites.
- **On a device:**
  - TalkBack's "1 of 2" for the mode rows, and that the placeholder is skipped.
  - The header at the largest text size: "Replace Library" as both title and trailing button may
    wrap.
  - That the disabled row ignores a real tap.
  - Whether Robolectric's `ShadowContentResolver` routes `openInputStream` to the registered
    provider's `openFile` as the busy test assumes. The test is only meaningful if it does; the
    note's green run suggests it does.
