# DATA-8: Archive size and streaming parity

Branch `claude/android-parity-data-8`, cut from `claude/android-parity-wave1` (which already holds
DATA-2 and DATA-5).

## What changed and why

Android built every `.kudosbackup` in memory, read the picked file into one byte array, and
walked it with `ZipInputStream`, behind a 1 GiB archive cap, a 128 MiB entry cap and an 8 MiB
manifest cap. iOS streams its export to a temporary file, reads an archive in place through
`MiniZip` with `Limits.backup`, and has no manifest cap. A large library could not be exported on
a small phone, and an iPhone backup past 1 GiB (or one whose manifest had grown past 8 MiB with
reading sessions) could not be restored on Android at all.

Followed: `kudos-ao3-reader/Reading/MiniZip.swift` (`Limits.backup`, central-directory
validation), `kudos-ao3-reader/Services/KudosBackupExport.swift` (`makeExportPlan`,
`writeArchive`, `skippedEntries`), `KudosBackupContents.read(from:)` / `epubData(for:)`, and the
tests named below.

- **Limits** (`BackupVersion.kt`, `BackupLimits`): iOS `MiniZip.Limits.backup` exactly:
  250,000 entries, 1,000,000,000 bytes per entry, 64,000,000,000 bytes in all, compression ratio
  1100. The font limits (4 MiB each, 32 MiB in all) are unchanged. The old archive cap is gone.
- **Reader** (new `BackupZipArchive.kt`, replaces `ZipCentralDirectory.kt`): a port of `MiniZip`
  over a file (positional reads, nothing mapped) or over bytes. It reads the end record and the
  ZIP64 locator and record, then checks every central-directory record before any data is read:
  stored or deflate only, no encryption flag, stored sizes equal, no "deflate of nothing that
  claims bytes", the ratio, the per-entry and running totals, ZIP64 extras, strict UTF-8 names,
  `BackupPaths` safety (now also refusing a `:` in the first three characters, iOS's drive/scheme
  rule) and duplicates. Reading an entry checks its local header, inflates within the entry's
  bounds and verifies size and CRC32. Error messages are MiniZip's.
- **Import** (`BackupImporter.kt`, `BackupRepository.kt`, `BackupScreen.kt`): the picked file is
  copied once into `cache/backup-staging` (bounded by the format's limit and the free space,
  `BackupStagingFiles.kt`) and opened in place. The review reads only the manifest. On import only
  the manifest and fonts are read up front; each EPUB and original is a loader (`LazyByteMap`)
  read when the merge checks it and again when it is written, one at a time. As on iOS, an EPUB
  whose bytes fail their CRC (or are over this device's in-memory budget) is treated as absent and
  counted in "restored without its EPUB". The cached copy is deleted when the import ends or the
  review is dismissed; stale copies are swept after 24 hours.
- **Export** (`BackupExporter.writeV2`, `BackupRepository.exportV2ZipToFile`): iOS's plan and
  stat-only preflight (count, manifest size, each asset against the per-entry limit, total), then
  each file is streamed from disk in 64 KB chunks. A file that cannot be opened is skipped and
  named in the result (iOS `skippedEntries`), as is a conversion record whose original was
  skipped. A file whose size changes mid-copy aborts the export and the partial file is removed.
  The screen exports to a cache file and copies it to the chosen document; the Replace undo copy
  streams straight into its folder and is published under a free name (`SafetyCopies.publish`).
- **Manifest budget**: iOS has no manifest cap. Android decodes the manifest in memory, so its
  limit is this device's heap / 8, clamped between the old 8 MiB and the per-entry 1 GB
  (`BackupLimits.manifestReadLimit`). A 512 MB-heap phone reads a 64 MiB manifest. The same budget
  replaces the fixed caps in folder sync (`SyncRepository`) and the picked-document sniff.
- **Sync folder legacy file** (`SyncRepository`): the old `Kudos.kudosbackup` is staged to the
  cache and imported in place instead of read into memory.
- **Picked documents** (`PickedDocumentReader.kt`): a file named `.kudosbackup` or `.zip` may now
  be as large as the format allows; other documents keep their 32 MB limit, checked before any
  byte is read.

## Tests added (with their iOS mirrors)

`BackupZipArchiveTest` (plain JVM):
- stored and deflated round trips from bytes and a file; CRC mismatch refused
  (iOS `MiniZipCRCTests`).
- ratio bomb, encryption flag, unknown method, empty deflate claiming bytes, stored size mismatch,
  entry over 1 GB, traversal, absolute path, drive prefix, duplicate name, understated size
  (iOS `MiniZipHostileTests` with `HostileZipFixture`).
- total over 64 GB and more than 250,000 entries refused from the records alone.
- a 4.5 GB archive with ZIP64 offsets past 2^32 (iOS `MiniZipZip64Tests`): a synthetic source
  serves its data as zeros on demand, so nothing is written and one entry past 2^31 streams
  through its CRC with a 64 KB buffer.
- `LazyByteMap` reads a value only when it is asked for.

`BackupStreamingParityTest` (Robolectric):
- a manifest over 8 MiB imports and keeps its unknown key (audit); one over the device budget is
  refused from its record; the budgets and limits match iOS.
- a backup file is read in place and a work is read only when asked for (iOS
  `BackupLazyReadTests.zipReadDoesNotExtractWorksUntilAccessed`: B is damaged on disk after the
  open and only B goes missing).
- a promised EPUB that fails its CRC is counted as missing (iOS
  `IncompleteBackupReportingTests.aWorkWhosePromisedEPUBNeverArrivesIsCounted`).
- the streaming exporter names what it could not include, a conversion record included (iOS
  `IncompleteBackupReportingTests.theStreamingExporterNamesWhatItCouldNotInclude`).
- a file that changes size mid-copy aborts; an entry over 1 GB is refused before anything opens
  (iOS `writeArchive`).
- a 2.4 GB backup (three 800 MB books from a generator) is written to a file of about 16 MB and
  read back, one book streamed through its CRC, inside the test JVM's 512 MB heap (audit). The
  books are a repeated random 16 KB block, so the file stays small; a true 2 GiB of incompressible
  data was not written, to keep CI disk use low.
- the picked-copy bounds and the undo-copy publish.

## Decisions (and how to reverse them)

- **Own reader instead of `java.util.zip.ZipFile`.** Same behaviour on a phone and under
  Robolectric, MiniZip's checks and messages, and no extra copy for the bytes API. Reverse by
  opening the staged file with `ZipFile` in `BackupImporter.openV2Zip`; the limit checks would
  then need their own central-directory pass.
- **Per-device budgets for what is still decoded in memory** (manifest heap/8, an EPUB or
  original heap/3, between the old caps and 1 GB). An EPUB over the budget is reported missing
  rather than crashing; on iOS it would be read. Change the divisors in `BackupLimits`.
- **The manifest is still decoded whole.** The streamed `ManifestStager` (A-567) is not wired into
  production and rebuilds whole trees, so it would not lower the peak here; the budget above is
  the guard. Wiring it is A-567's follow-up.
- **Export keeps DEFLATE** for every entry, as before. iOS also deflates.
- **An original over 1 GB is left out of the export and named**, as Android already did; iOS
  refuses the whole export. Reverse in `BackupRepository.originalSourcesOf`.
- **Android keeps its own error types** (`BackupError`) with MiniZip's messages.
- **Folder sync still reads each synced file with the in-memory budget**; only the legacy single
  archive streams. A follow-up could stream sync EPUBs too.
- **A shared (not picked) backup is copied twice** (`PickedDocumentReader` sniffs, then the backup
  screen stages its own copy). Only one copy exists at a time.

## Not checked here / needs a real phone

- Export of a library with several large PDFs on a low-RAM phone, and the free space needed for
  the cache copy plus the destination.
- Import of an iPhone backup over 1 GB, through the system picker and from a cloud provider.
- The undo copy's atomic move on the device's external files directory.

## Suggested shared doc change (not made: outside `android/`)

`docs/KUDOSBACKUP_FORMAT.md` still says ZIP64 is a non-goal and gives the iOS limit as about
3.5 GiB. Both readers now take ZIP64 and `Limits.backup` (250,000 entries, 1 GB per entry, 64 GB
in all, ratio 1100); the doc should say so.

## CI

Run 49704603372 on `8a5b4957` (the last commit that touches `android/`; this note's commit does
not start a run). Build and unit tests: compiled, 4748 tests, 10 skipped, 1 failure,
`ActionParityFormsTest.queuePickerTogglesAllMembersAndCreatesWithoutClosing`, which is on the
known list of failures on the base and untouched here; no out-of-memory. The Kokoro v1.0 job
failed before compiling (the Compose Gradle plugin could not be downloaded) and was re-run.

## Second review

Read against `MiniZip.swift`, `KudosBackupExport.swift` (`writeArchive`, `readableArchiveAssetSize`),
`KudosBackup.swift` (`makeContents`) and `SettingsBackupPage.makePreReplaceBackup`. No local SDK; CI below.

### Checked
- **Hostile input** (`BackupZipArchive`): end-record scan window, ZIP64 locator and record (disk
  numbers, counts and offsets as non-negative 64-bit, start inside the file), saturated classic fields
  without ZIP64 refused, ZIP64 extras walked in spec order with truncation and missing-field errors,
  encryption bit and methods, stored sizes, empty deflate claiming bytes, per-entry and running totals
  (overflow-checked `Long`s), ratio, entry count checked before `toInt`, strict UTF-8 names, traversal,
  absolute, drive/scheme and backslash names, duplicates. All match MiniZip; Android is stricter in
  three places: an entry's data must end before the central directory (MiniZip only bounds it by the
  file), every entry's size and CRC are verified as it streams (output is capped at the declared size
  plus one byte, so a lying ZIP64 size cannot inflate past it), and `.`/blank path segments are refused.
  A `LazyByteMap` value is returned only after the CRC check. Data descriptors are harmless (sizes come
  from the central directory, as on iOS).
- **Resources**: the archive channel, `Inflater` and cached copies are closed or deleted on success,
  error and cancellation (`use`, `finally` with `NonCancellable`); a closed archive makes later lazy
  reads fail as "missing", not crash. The picked file is copied once, bounded by size and free space, so
  a change to it during import cannot reach the reader; the cached copy is immutable.
- **Export**: manifest first, entries in iOS order, DEFLATE, Java's `ZipOutputStream` writes ZIP64 only
  past 65,535 entries or 4 GiB offsets, with ZIP64 extras in the order MiniZip reads. A file that changes
  size fails the export and the partial file is deleted, as `writeArchive` does; a file that vanishes is
  skipped and named, as on iOS.
- **Manifest budget**: `heap / 8` coerced into 8 MiB … 1 GB, so never below 8 MiB, and
  `Runtime.maxMemory()` returning `Long.MAX_VALUE` clamps to 1 GB with no overflow. A manifest over the
  budget is refused from its central record before any byte is read (`EntryTooLarge`).

### Fixed
- `548e7b02`: the copy from the cache to the picked document opened with mode `"w"`, which some
  providers do not truncate (Android's own docs say to use `"wt"`), so overwriting a larger backup could
  leave its old end record behind a shorter archive; and a copy that failed half way (no space, a cloud
  upload failing on close, cancellation) left a truncated `.kudosbackup` under the user's name. It now
  opens `"wt"` (falling back to `"w"` for a provider that refuses it) and deletes the document if the
  copy or its close fails (`BackupStagingFiles.copyOut`). The Replace undo copy is now `fsync`ed before
  it is published and before anything is deleted, so a crash or power loss just after Replace cannot
  leave the only undo empty; the file export also no longer flushes and closes on the main thread.
  Tests: `BackupCopyOutTest`, `CrossPlatformRestoreTest.aDurableFileExportReadsBackAndAFailedOneLeavesNothing`.
- `8594084c`: a manifest under the heap budget can still run out of memory as a JSON tree (the budget
  assumes about 8x). `parseJsonObjectOrNull` swallowed the `OutOfMemoryError` and the decode fell back
  to a typed decode without the raw tree, so the import could succeed while dropping the unknown keys
  the next export carries forward, or crash on the second attempt. The backup decode now rethrows it and
  reports `EntryTooLarge(manifest.json)`, the same message as a manifest over the budget. Other callers
  of `parseJsonObjectOrNull` are unchanged. No test: an out-of-memory cannot be forced reliably in a JVM test.

### Still weaker than iOS, or shared risks
- EPUBs and originals are still decoded whole, up to `heap / 3`; a larger one is restored without its
  file and reported, where iOS would read it. Streaming the EPUB write would remove this.
- The manifest is still one in-memory tree; very large manifests now fail cleanly but do not import.
- Shared with iOS: overlapping entries are not refused, so a hostile archive can make many entries
  share one compressed stream (bounded by the ratio, 1 GB per entry and 64 GB in all: CPU time, not
  memory, and only for entries the manifest names). Long names are not capped below the format's
  65,535 bytes, so a hostile central directory of many long names can exhaust the heap during the
  review (a crash, no data touched). A file that exists but cannot be opened is skipped from the undo
  copy and reported, as iOS's `makeContents` does; Replace still proceeds.
- The streamed export does not check cancellation between entries; a cancelled export runs to the end
  and is then deleted.
- `PickedDocumentReader`'s sniff copy of a shared backup has a size bound but no free-space check.
- `SafetyCopies.place` relies on an existence check before `ATOMIC_MOVE`, which can replace on Linux
  (pre-existing; names carry a timestamp and attempt number).

### CI
Run 49877872224 on `8594084c`. First attempt: build and unit tests compiled, 4754 tests, 10 skipped,
1 failure (`SettingsA66ParityTest.appearanceShowsSixNamedAccentsAndWarnsBeforeCustomPicker`, on the
known flaky list); the Kokoro job failed before compiling (Compose Gradle plugin download). After
re-running the failed jobs both jobs passed, with the six new tests.
