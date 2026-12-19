# DATA-6: Complete snapshot, writing recovery drafts and documents

Branch `claude/android-parity-data-6`, cut from `claude/android-parity-wave2` (d9785f7e), which
already holds WRITE-1 (local manuscript store), WRITE-4 (DraftSession, recovery checkpoints) and
DATA-8 (streaming backups). The audit's WRITE-17 ("Writing data in backups") is the same work and is
built here; its other half, `writing.recentTags.v1` in settings extras, was already done by DATA-5.

## What changed and why

iOS (T-541) carries the editor's crash-recovery copies in every backup and through the sync
folder as `manifest.writingRecovery`, and two app data files (the mail updates list and each
account's subscription scan) as `manifest.documents`. Android wrote neither. It only kept both
keys from the last imported or synced manifest (the A-541a raw overlay), never restored a copy, and
let a newer manifest replace the whole `documents` list.

iOS files followed: `kudos-ao3-reader/Services/BackupAppState.swift` (`KudosBackupRecoveryCopy`,
`KudosBackupDocument`), `Services/WritingTextRecovery.swift`, `Services/WritingRecoveryWriter.swift`,
`Services/KudosBackup.swift` (manifest keys and `LossyArray` decode at 667–818, capture at 3482,
apply in every mode at 5199, `clampedArchiveDate`), `Services/FolderSyncService.swift`.

- **Recovery copies are typed** (new `backup/WritingRecoveryBackup.kt`):
  - `KudosBackupManifest.writingRecovery` is decoded the way iOS decodes it: a value that is not
    an array reads as absent, and one malformed entry drops only itself. A manifest never fails to
    restore because of this key. `fileName` and the entry's `text`, `originalDigest` and `savedAt`
    are required; `accountDigest` is optional.
  - Copies are written with iOS's encoder shape: `{"entry":{"accountDigest"?,"originalDigest",
    "savedAt":ISO-8601 with milliseconds,"text"},"fileName"}`. The key is left out when there is
    no copy.
  - **Capture** (iOS `capture`): every readable `.json` in `filesDir/WritingTextRecovery` whose
    name has the recovery shape, sorted by name. An unreadable copy is left out on its own. It runs
    for every snapshot that becomes a manifest: file export, the Replace undo copy and folder sync.
    It does not run for merges, previews or the metadata check.
  - **Apply** (iOS `apply`): in every mode, Replace included, after the library has committed.
    It also runs when a folder sync reads a manifest an older Android wrote (see decision 4). A
    copy is written only when this device has none of that name, or holds an older save of it.
    An unreadable local copy counts as none. The incoming save is clamped to a day ahead. Nothing
    is ever removed. Each copy is written atomically (fsync, then rename) and the file is dated
    by its save, because the editor lists copies newest first by modification date. Restored
    copies are not pruned and fire no draft-saved event.
  - **Name check** (iOS `isValidName`): `<64 lower-case hex>.json` or
    `<64 hex>.<1–80 ASCII letters, digits, - or _>.json`. Anything else is refused, so an archive
    cannot write outside the recovery folder.
  - The manifest date and the on-disk number (Foundation seconds since 2001) convert through
    `WritingTextRecovery.savedAtInstant` / `savedAtValue`, rounded to the microsecond. A copy that
    travels and comes back is therefore never newer than the one it came from.
- **Documents stay pass-through, folded per file** (`backup/SyncManifestPassthrough.kt`,
  `foldNamedFiles`):
  - Whenever two raw manifests fold (conflict copies in the sync folder, the `.bak`, an import
    over the stored overlay, a pending import over the folder's manifest), `documents` merge by
    `name`. The newer `modifiedAt` wins, a tie keeps the primary's, and a name only one side has
    is kept. Before, the newer manifest's whole list replaced the older one, so a conflict copy
    or a stale import could take a newer scan away.
  - An undated or nameless entry is never taken from the fallback, because iOS refuses such an
    entry.
  - The same fold applies to `writingRecovery` in the raw stored manifests, by `fileName` and
    `entry.savedAt`.
- **Wiring:** `BackupRepository` gets the recovery store (default `filesDir/WritingTextRecovery`,
  derived from the works folder like the pronunciation store). `BackupLibrarySnapshot` carries the
  captured copies, `toV2Manifest` writes them, and `applyMergeResultLocked` applies the incoming
  ones next to the pronunciations. `WritingTextRecovery.writeRestoredCopy` does the file write.

## Tests added

- `backup/WritingRecoveryBackupTest.kt` (plain JVM, 16):
  - iOS `SyncedSettingsTests.writingDraftsArriveAndANewerOneHereIsKept`: a copy arrives, a newer
    save here is kept, and `../../outside.json` writes nothing.
  - The name shape, against iOS `isValidName`.
  - Capture skips unreadable copies and sorts by name. An unreadable local copy is replaced.
  - A restored copy is written as the editor writes it and dated by its save, and the recovery
    sheet lists it newest first.
  - A future save is clamped to a day ahead (iOS `clampedArchiveDate`).
  - The iOS manifest shape reads and writes back equal.
  - iOS `oneMalformedEntryLosesOnlyItself` (`LossyArray`), for drafts, and a value that is not an
    array reads as absent.
  - The key is omitted when there are no copies.
  - Data files fold by name: the newer wins, ties keep the primary, undated entries lose,
    duplicates keep the newest, a value that is not an array stands. This follows iOS
    `dataFilesTravelOnlyUnderKnownNames` ("an older copy does not replace it").
  - The whole-manifest fold keeps a newer data file. Milliseconds survive the trip.
- `backup/WritingRecoveryBackupRoundTripTest.kt` (Robolectric, 7; the restore half of iOS
  `CompleteSnapshotSyncTests`):
  - An iOS-made archive with recovery copies restores and goes back out. A malicious name
    writes nothing.
  - Every restore mode adds copies and none removes one. A newer save here is kept, and a newer
    incoming save replaces an older one.
  - A copy saved here exports in iOS's shape, with the account as a digest. No copies means no key.
  - Replace keeps the recovery copies and takes only the incoming data files. Merge keeps the
    newer of two data files.
- `backup/SyncManifestPassthroughTest.kt`:
  - The T-541 fixture's recovery copy now has its required `originalDigest`; without it iOS would
    drop it too. Its assertions now hold because the copy is restored and written back, not
    because it is carried.
  - The tests that used `writingRecovery` as a stand-in opaque key now use an unknown key
    (`futureDrafts`), so they still test the overlay.
  - Changed on purpose: a newer manifest without the key no longer removes the copy (never
    removed by absence); a malformed value is not written back; a conflict copy's recovery copy
    joins the live one's; a copy Folder A brought follows the device to Folder B.
  - New: an own manifest from an older build still restores its copies, and an own manifest this
    build wrote does not bring back a copy the reader cleared.

## Decisions, and how to reverse each

1. **Export writes only this device's copies.** This is iOS `capture`. The overlay's copies are no
   longer carried, because every incoming copy is restored first in the same sync or import. To
   reverse: add `writingRecovery` to the outgoing JSON from `replaced` in `carryUnknownRecordKeys`,
   folded with `foldNamedFiles`.
2. **The mail list folds by newer file, not by merge.** iOS merges `mail/updates.json` through
   `SubscriptionUpdateState.merged` because it holds the reader's Save / Not for me choices.
   Android has no mail driver and does not read the file, so it keeps the newer copy. Every iOS
   device still merges whatever it receives into its own list, so no choice is lost while an iOS
   device holds it. To reverse: port `SubscriptionUpdateState.merged` over the raw JSON and call it
   from `foldNamedFiles` for that name.
3. **Replace still sets the old overlay's data files aside** (the A-541 rule, pinned by
   `replaceKilledBetweenCommitAndOverlayWriteExportsNoOldLibraryOpaqueData` and
   `disconnectedImportSaveDoesNotEmptyPendingBeforePublish`). On iOS, a Replace never removes
   these files from disk. Android has no file of its own, and the next sync from an iOS device
   brings them back. To reverse: before `withOverlaysAside`, load both overlays, and in
   `recordImportedManifest`'s Replace branch save `rawJson` with its `documents` folded over theirs
   (`foldNamedFiles(raw, old)`).
4. **The own-manifest shortcut restores copies once.** Sync skips the import of a manifest this
   device last wrote. An older Android carried `writingRecovery` without restoring it, so the
   shortcut now applies the copies unless this build published that manifest. A new pref,
   `writingRecoveryManifestDigest`, sits beside `nativeManifestDigest`, so a copy cleared here
   stays cleared, as on iOS. To reverse: call `applyWritingRecovery` unconditionally, or not at all,
   in that branch of `SyncRepository.runSync`.
5. **Name check is ASCII-only.** iOS uses `Character.isHexDigit`, which also takes full-width hex
   digits (see below). Android takes `0-9a-f` only, the only form `WritingTextRecovery` writes. To
   reverse: also accept U+FF10–U+FF19 and U+FF41–U+FF46 in the digest.
6. **The restore summary does not count copies**, as on iOS. A copy that cannot be written is
   skipped silently. iOS logs a notice.
7. **Not part of a merge snapshot.** `captureLibrarySnapshot(includeWritingRecovery = false)` for
   merges, preview and the metadata check, so an import does not read every draft twice. To
   reverse: drop the flag.

## Possible iOS bugs (not fixed)

- `KudosBackupRecoveryCopy.isValidName` uses `Character.isHexDigit` and counts `Character`s, so a
  digest of full-width hex digits (for example `ａ` U+FF41) passes. It is harmless because the name
  still has no separator, but it is not the shape the store writes. `$0.isASCII &&` as in the
  session check would close it.
- Clearing writing drafts on one device does not stick while another device still has them. That
  device exports them and they are restored again, because a copy is never removed by absence.
  This is the documented rule, but the Privacy screen's clear reads as final. iOS behaves the same
  way; Android matches it.

## Not checked here; device-only

- No local Android SDK. The pure-JVM tests ran on a local JDK 21 build of the two files, with
  stubs for the validator and logging. Everything else ran in CI.
- Not checked against a Mac: whether iOS's `fractionalSecondsISO8601Formatter` truncates or rounds
  sub-millisecond saves. If it rounds up, an unchanged copy can be rewritten once, with the same
  text.
- On phones: force-quit Android mid-edit, sync, and open the iPhone editor's recovery sheet. The
  Android copy should be listed. The other way round, the iPhone's copy should show in Android's
  sheet for the same account, work and field.
- A Replace on Android, then a sync, keeps the drafts on both phones.
- Side effect to look at: Android still shows the Writing tab when recovery copies exist for
  the signed-in account (`WritingTabVisibility`, `hasLocalDrafts`; the audit lists that
  difference from iOS). A copy restored from an iPhone, with that account's digest, can therefore
  make the tab appear. A restored copy fires no draft-saved event (iOS `apply` posts none), so
  the tab may show only after the next check.

## CI

Run 50530402983 on `a7c79348`, the last commit that touches `android/`; the later commits change
only this note.

- Attempt 1: "Build and unit tests" (`./gradlew build`: compile, unit tests, lint) passed. The
  Kokoro v1.0 job ran 5105 tests, 10 skipped, with 1 failure, `OwnWorksScreenTest`.
- Attempt 2: the Kokoro job failed on `CoverArtBackupTest`, `ActionParityFormsTest` and
  `RemoteWorkActionsTest`.
- Attempt 3: both jobs passed.

Every failed test is on the known flaky list and outside this package.

An earlier run on `94ef1eb8` (50527763507) failed three `SyncManifestPassthroughTest` cases. Two
came from carrying data files across a Replace, now reverted (decision 3). The third came from
taking an undated fallback file, which is now never taken. `CoverArtBackupTest` also failed there,
and it is on the flaky list.
