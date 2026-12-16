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
