# DATA-16: Folder Sync keeps what it does not know, refuses newer manifests (iOS T-685)

Branch `claude/android-parity-data-16`, cut from `claude/android-parity-wave2` (60fdbb3a).
Board row A-062. Spec: iOS `TASKS.md` T-685 (written by the iOS orchestrator for Android) and
`docs/android/IOS_DELTA_2026-12-25.md`. Owner option (a), 2026-12-12: iOS writes no HTML copy,
no `HTMLOriginals/` entry and no v9 manifest into a shared Folder Sync tree until Android ships
this, so it unblocks iOS T-681's shared-sync HTML path.

## What was already right on wave 2

- A live `manifest.json` that is whole JSON and does not decode (a newer `version`, which
  `BackupValidator.validateManifest` refuses as `UnsupportedVersion`, a missing required key, or
  one over a limit) stops the run before import, export or pruning:
  `SyncRepository.runSyncLocked`, "This version of Kudos cannot read the sync folder's manifest.
  Its files were kept." T-685's "turns an unsupported manifest into null, then writes v8 over it"
  describes the code before DATA-8; it no longer holds. The `.bak` is never consulted in place of
  a live file that is whole JSON.
- A manifest that decodes but carries keys Android does not model (top-level lists such as a
  future `htmlOriginals`, or `hasHTML` / `htmlDigest` on a work record) keeps them in the
  manifest Android writes (`carryUnknownRecordKeys`, DATA-1/DATA-6). Now tested with v9-style keys.
- `Originals/` pruning already deleted only names iOS would write (`<UUID>.<ext>`,
  `<UUID>.conversion.json`) for works no longer listed, as iOS `removeOrphanedOriginals` does.
  iOS's design puts native HTML originals in a separate `HTMLOriginals/`, which Android never
  lists, writes or deletes.

## What changed

1. **Pruning deletes only files shaped like this app's own** (`SyncRepository.removeOrphans`,
   `BackupPaths.isSyncEpubFileName`, `isSyncFontFileName`). It used to delete every file in
   `Works/` and `Fonts/` the run did not list, so iOS's planned `Works/<uuid>.html` copies
   (`docs/html-library/DESIGN.md`, "Storage" and "Backups and Folder Sync") and any other format
   would have gone the first time Android pruned. Now:
   - `Works/`: only `<uuid>.epub`, the UUID all in capitals (iOS, current Android) or all in
     lowercase (older Android builds), for a work the run no longer lists.
   - `Fonts/`: only a safe font file name ending `.ttf` or `.otf` (any case), the only fonts
     either app backs up (iOS `KudosBackupContents.fontRejectionReason`, Android
     `CustomFontRepository`).
   - Anything else (HTML, PDF, `name (1).epub`, a mixed-case UUID, `notes.txt`, a sub-folder,
     hidden files) is left alone. Pruning still runs only after the commit point and only when
     the run's view of the folder is current, as before.
2. **A newer `.bak` stops the run too** (`decodeBackupManifestOrRefuse`). When the live manifest
   is missing or cut short, the `.bak` stands in for it. A `.bak` that was whole JSON and did not
   decode used to be read as "no manifest": the run then published a v8 manifest built from this
   library, dropping what the newer version listed. It now stops with the same message, and
   nothing in the folder is written, renamed or deleted. A `.bak` that is absent, unreadable or
   cut short itself is still "no manifest", as before (the run writes a whole manifest and prunes
   nothing; iOS `coordinatedReadManifestOrBackup` does the same).

iOS files followed: `kudos-ao3-reader/Services/FolderSyncService.swift` (integration branch:
`removeOrphans`, `removeOrphanedOriginals`, `coordinatedReadManifestOrBackup`,
`writeSyncDirectoryContents`), `docs/html-library/DESIGN.md` (v9 names), iOS `KudosBackup.swift`
(font extensions), `docs/DATA_AND_PERSISTENCE_INVARIANTS.md` and `docs/SYNC_OPERATION_MATRIX.md`
(Folder Sync rules: prune only on a current view; whole JSON that does not decode is never
written over).

## Tests

New `android/app/src/test/.../backup/FolderSyncKeepsUnknownFilesTest.kt`. iOS has no test for
T-685 yet (it is Android's row), so the folders are invented from the planned v9 names; iOS
`CrossPlatformFolderSyncTests` and `FolderSyncTests` cover the surrounding behaviour.

- Name rules for `Works/` and `Fonts/`, including the near-misses above.
- A readable v8 manifest with v9-style keys, beside `Works/<ID>.html`, `HTMLOriginals/`, a PDF,
  a provider copy, `notes.txt`, `fonts.json` and a `.woff2`: exactly the two orphaned EPUBs (one
  per id case) and two orphaned `.ttf`/`.otf` are deleted, all else stays byte for byte, and the
  written manifest keeps `htmlOriginals`, `hasHTML` and `htmlDigest`.
- A v9 live manifest with no `.bak`, with a readable v8 `.bak`, and with a v9 `.bak`; a cut-short
  live manifest with a v9 `.bak`; no live manifest and a v9 `.bak`: each run returns the message,
  every file and folder under `KudosLibrary/` is unchanged, the fake provider records no delete
  and no rename, nothing is imported, and no manifest digest is remembered.
- A cut-short manifest with a readable `.bak` recovers, writes a whole manifest and prunes
  nothing, HTML copies included.
- A newer `manifest (1).json` beside a readable live manifest is kept, and nothing is pruned.

Changed in `SyncRepositoryTest`: four tests used orphan names that are not work UUIDs
(`orphan-not-in-manifest.epub`, `zzzzzzzz-…`). Two asserted the orphan was pruned and would now
fail; two asserted it was kept and would pass for the wrong reason. All now use a real UUID name.

## Decisions

- **A cut-short v8 manifest with no usable `.bak` still publishes** (and prunes nothing). The
  design note says T-685 "stops that export and that prune, including for a corrupted v8", but
  wave 2 already stops the prune, and iOS itself writes in that case
  (`FolderSyncService` "stopping here instead would leave the folder unable to sync for good").
  Refusing would leave such a folder stuck on every device. Reverse: throw
  `NEWER_MANIFEST_MESSAGE`-style when `manifestBytesAtRead != null && !liveReadable` with no
  decoded `.bak`.
- **A newer conflict copy does not stop the run.** iOS does not fold SAF-style
  `manifest (1).json` files (it folds `NSFileVersion` conflicts), so refusing on one could stick
  the folder for good. It is left in place and nothing is pruned while it is there, as wave 2
  already did for an unreadable copy. Reverse: in the `conflicts.forEach` loop, throw when
  `decodedConflict == null` and the file's bytes are whole JSON.
- **Fonts are recognised by extension (`.ttf`/`.otf`), not by any name.** iOS still prunes every
  unlisted name in `Fonts/`. Leaving an unrecognised file is never data loss; deleting a newer
  version's file could be. Reverse: pass `{ true }` as `isOurs` for `fontsDir`.
- **Mixed-case UUID and `name (1).epub` copies are kept.** Neither app writes them; leftover bytes
  are not a data loss. A provider duplicate that Android made of its own EPUB therefore stays
  until a person removes it. Reverse: widen `isSyncEpubFileName`.
- The message is unchanged ("This version of Kudos cannot read the sync folder's manifest. Its
  files were kept."), now a shared constant.

## Not done, and not verified

- The Settings restore path (not Folder Sync): a v9 `.kudosbackup` ZIP holding `Works/<uuid>.html`
  fails in `BackupImporter.validateWorkEntry` as "unsafe path" before the version is read
  (DESIGN.md "Backups and Folder Sync" says T-685 *may* map it to the newer-version message). Not
  changed here; a follow-up row would read the manifest version first. Nothing is written in
  either case.
- A legacy root `Kudos.kudosbackup` in the sync folder takes that same importer path: a v9 one
  stops the run before export (nothing written), with that importer's message.
- iOS's real v9 manifest does not exist yet. The v9 records here are invented (`version: 9`,
  `hasHTML`, `htmlDigest`, a top-level `htmlOriginals`); when iOS T-681 lands, rerun these
  against iOS's own v9 fixture.
- On a phone: a Google Drive or other cloud provider folder that already holds iOS HTML copies
  (once iOS writes them), checked after an Android Sync Now to still hold every `.html` file;
  a provider that reports a file's name differently from how it was written (for example
  appending an extension) would make that file unrecognised and kept, never deleted.

## CI

Run 51811988803 ("Android") on 78cda3f8, the last commit with code; the commit after it adds
only this note. Both jobs: 5665 tests, 2 failed, 10 skipped; lint 0 errors; release APK built.
The failures are all on the flaky list in `docs/android/LESSONS.md` and outside Folder Sync:
"Build and unit tests" `AO3ResultsParityComposeTest` (Room connection pool closed, the teardown
race) and `LargeTextScreensTest`; "Kokoro v1.0 variant" `LibraryHistoryScreenTest` and
`AO3ResultsParityComposeTest`. Run 51811988758 ("CI") passed. The test report can't be
downloaded from a session, so the new tests are known to compile and not to fail, not seen
passing by name.
