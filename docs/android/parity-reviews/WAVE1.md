# WAVE1: combining the wave 1 packages

Branch `claude/android-parity-wave1`, cut from `claude/android-parity-wave0` (5ff19405).

## Merged, in order

1. READINGLOG-FLAKE (8bf0f025): deterministic reader reading-log test.
2. WRITE-1 (1c70d15c): local manuscript store.
3. SHELL-2 (9d0155c5): T-484 shape and space, Kudos button, type roles, page heading.
4. DATA-2 (aef55df9): typed work fields, Room v17, schema 17.json, CI logging, Gradle heap.
5. DATA-5 (237e0c54): settings sync clock (T-541), pronunciation stamps.

No textual conflicts. DATA-2 and DATA-5 both changed `backup/BackupManifest.kt`,
`BackupMappers.kt` and `SyncManifestPassthroughTest.kt`, in different places; I read the merged
hunks and found nothing that crosses (DATA-2 types work fields, DATA-5 types settings and
pronunciation fields).

## Self-review notes

- Each package's own note lists its decisions and open questions; cross-package calls are in
  `docs/android-port/DECISIONS.md` (2026-12-16).
- The agents for all five packages were stopped by a usage limit before they reported. I finished
  them from their worktrees: fixed the tests the first CI runs caught (see the CI sections of
  SHELL-2, DATA-2 and DATA-5), committed DATA-5's uncommitted test and note, and had DATA-2
  reviewed separately (two fixes, ad962f81).
- Still open from the packages, for the owner or later packages: `docs/SYNC_OPERATION_MATRIX.md`
  rows 37 and 42–46 still describe Android treating DATA-2's fields as opaque (a shared doc
  change); Android does not update a work's stored EPUB digest when it writes the file
  (pre-existing, DATA-2 note); the New Collection sheet's layout still differs from iOS
  (library screens package).

## CI

Run 49701378904 on 9e8cb4e0: **Build and unit tests passed** (compile, 4,720 unit tests, lint,
release packaging). The Kokoro v1.0 job failed on a Robolectric jar download
(`AO3ChallengeAssignmentsScreenTest > classMethod`) and the known `SettingsSet1ParityTest` storage
legend timing test.
