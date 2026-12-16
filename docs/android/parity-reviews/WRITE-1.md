# WRITE-1: local manuscript store

Branch `claude/android-parity-write-1`, cut from `claude/android-parity-wave0` (5ff19405).

## What changed and why

Android had no local manuscript store. iOS keeps manuscripts as files under Application Support
`Writing/`, outside SwiftData, backup and sync. This package ports that store to Kotlin with the same
paths and JSON, so a `Writing/` folder written on one platform opens on the other with no conversion.
It is plain files, not Room: no entity, DAO or migration is touched.

New package `android/app/src/main/java/io/github/cidy02/kudos/writing/store/`:

| File | iOS source followed |
|---|---|
| `WritingDocumentModels.kt` | `Models/WritingDocument.swift` |
| `WritingBetaCopyModels.kt` | the stored types in `Features/Writing/Beta/BetaReadingModels.swift` (`BetaCopyRecord`, `BetaSuggestionItem`, `BetaCommentItem`, `WritingChapterBetasFile` and their enums). Sheet copy, file names and .docx parsing are left to the beta-reading package. |
| `WritingDocumentIO.kt` | `Services/WritingDocumentIO.swift` (`WritingDocumentPaths`, `WritingDocumentIO`) |
| `WritingAnnotationReanchor.kt` | `Models/WritingAnnotationReanchor.swift` |
| `WritingDocumentStore.kt` | `Services/WritingDocumentStore.swift`, `+Chapters.swift`, `+Notes.swift`, `+Betas.swift` |

`app/KudosAppContainer.kt` gains one `writingDocumentStore` at `filesDir/Writing/`. Nothing calls it
yet: the editor, Studio and Documents packages (WRITE-5 to WRITE-9) are its users.

Behaviour carried over from iOS:

- Works, chapter order, chapters with `body.html`, `bodySavedAt`, AO3 word count (Android's
  `WritingWordCount`, which is `AO3WordCounter` as fixed by WRITE-2), status local / AO3 draft /
  posted, story notes, story-note names (trimmed, blanks and repeats dropped), annotations with
  quote/prefix/suffix anchors clamped to 32 characters.
- Recently Deleted: a delete writes `deletion.json`, then moves the folder to
  `Recently Deleted/<id>` or `Recently Deleted/chapters/<id>`. A crash between the two is finished
  on the next call. A chapter folder missing from `chapterOrder` is put back. An entry with no marker
  never expires. 30-day sweep, Delete Now, restore of a chapter into its old position (also into a
  work that is still in the bin).
- Writes go to `<file>.tmp`, are synced, then renamed over the file. A leftover `.tmp` is never read.
- Versions: the first body change after ten minutes keeps the previous body (`automatic`, 20 kept);
  destructive saves, `restoreVersion` and `snapshotChapterVersion` keep it as `destructive` for
  30 days. The HTML is written before its JSON record. A body without a record is not listed.
- `Writing/device-id`, made once and shared by every store on the folder; `betas.json` per chapter
  with `recentBetaNames`.
- Re-anchoring: exact quote, then context, then the UTF-16 hint, then a fuzzy match within two
  edits. A tie the hint cannot break is lost, not guessed.

Threading: iOS runs the store as an actor. Here each public call is a `suspend` function whose
whole body runs without suspending on one serial dispatcher (`Dispatchers.IO.limitedParallelism(1)`)
shared by every store, so calls never interleave and never run on the main thread.

## On-disk format

- Same names: `<WORK ID>/work.json`, `storyNotes.json`, `annotations.json`,
  `chapters/<CHAPTER ID>/chapter.json`, `body.html`, `betas.json`, `versions/<ID>.html|.json`,
  `deletion.json`, `Recently Deleted/`, `device-id`.
- Ids are written upper-case, like Swift's `uuidString`, in folder names and in JSON. Ids are read in
  either case, but only in the full 8-4-4-4-12 form, as `UUID(uuidString:)` requires.
- JSON is written the way Swift's `JSONEncoder` writes it with `[.prettyPrinted, .sortedKeys]`:
  two-space indent, `"key" : value`, keys in order, `/` escaped as `\/`, null optionals left out,
  and empty arrays as `[`, a blank line, then `]`. Dates are milliseconds in UTC ending in `Z`, as
  `ISO8601DateFormatter` with fractional seconds writes them.
- Reading is as forgiving as Swift's `Decodable`. Unknown keys are ignored. A missing optional
  reads as null. Whole-second dates and dates with a UTC offset read. A missing required key, a bad
  value or malformed UTF-8 is `WritingDocumentError.Corrupt(<file name>)`.

## Tests added

All are plain JVM tests (no Robolectric) under
`android/app/src/test/java/io/github/cidy02/kudos/writing/store/`.

- `WritingDocumentStoreTests`, `WritingDocumentPolicyTests`: every case of
  `KudosTests/WritingDocumentStoreTests.swift` (`recordsRoundTrip`, `worksWithNoAO3Ids`,
  `storyNotesRoundTripAndSupplyNames`, `annotationsRoundTrip`,
  `anInterruptedWriteNeverReplacesGoodData`, `aMissingOrderEntryDoesNotDropTheChapter`,
  `recentlyDeletedRetainsAndRestores`, `versionsFollowTheTenMinuteRule`,
  `destructiveSnapshotsStayOutsideTheAutomaticCap`, `restoringAVersionKeepsTheTextItReplaces`,
  `destructiveSnapshotsExpireAndAutomaticOnesDoNot`,
  `theStoreSavesAReanchoredNoteAndLeavesALostOne`, `concurrentCallsStayConsistent`,
  `theInstallDeviceIdIsReused`), with the same names and the same assertions.
  `reanchoringReportsWhatItCanPlace` is in `WritingAnnotationReanchorTests`.
- `WritingDocumentBetaStoreTests`: the store half of
  `BetaPlacementAndStoreTests.storePersistsBetaCopiesSnapshotsUnchangedBodyAndLinksCommentNotes`
  (the anchor comes from `capture` because `BetaComparisonEngine` is not ported), plus
  `recentBetaNames` tie order and deleted works.
- `WritingAnnotationReanchorTests`: `reanchoringReportsWhatItCanPlace`; the store half of
  `ChapterEditorAnnotationTests.newNoteAnchorBuildsFromHTMLAndUTF16RangeIncludingTagsAndEmoji`
  (`anchorForSelection` itself belongs to WRITE-6); and Android-only cases: 32 *characters* of
  context with emoji and flags, a range inside a grapheme cluster, canonically equivalent context,
  an unbreakable tie, and the short-prefix case that traps on iOS (see below).
- `WritingDocumentFormatTests`: invented fixtures in `src/test/resources/writing/ios-store/`, laid
  out as iOS writes them, for every record type (work, chapter, story notes, annotations with and
  without `resolvedAt`, an empty list, version, deletion marker, `betas.json` with a suggestion and
  a comment). Each one reads, and writes back byte for byte. A whole `Writing/` tree built from them
  (with a stray `work.json.tmp` and a chapter in Recently Deleted) opens, lists, re-anchors without
  rewriting anything, and restores. Lenient reading and the records iOS would refuse are covered
  too, and so is the layout Android writes.

28 tests. They pass on a local JDK 21 build of the package with jsoup, kotlinx-serialization and
coroutines. CI uses JDK 21 as well.

## Decisions

1. **Characters are grapheme clusters, from `java.text.BreakIterator`.** Swift counts and compares
   context in `Character`s. Android's `java.text.BreakIterator` is ICU-backed. On the JVM, JDK 20
   and later follow the same extended grapheme cluster rules (CI runs JDK 21), so the tests need no
   Robolectric. Clusters are compared after NFC normalisation, because Swift compares `Character`s
   by canonical equivalence. To reverse: count UTF-16 units in `Clusters` and `ClusteredText`. The
   emoji and accent tests would then fail.
2. **A UTF-16 range that splits a cluster is no passage**, as with `String.Index(_:within:)` on
   iOS. Literal searches still match at any code unit, as Foundation's `.literal` search does.
3. **Edit distance with an empty right side** returns the left length. iOS's
   `editDistance` runs `for column in 1...0` in that case, which traps. That happens when a stored
   prefix (or suffix) of one or two characters meets a fuzzy candidate at the very start (or end)
   of the chapter. This is a possible iOS crash; it is listed below for the owner. The test
   `aShortPrefixAtTheStartOfTheBodyDoesNotCrash` pins the Android behaviour. To match iOS
   exactly, the iOS fix should land first.
4. **fsync before the rename.** iOS relies on `Data.write(options: .atomic)`. Android syncs the
   `.tmp` file before renaming it, as `WritingTextRecovery` already does, so a power cut cannot
   promote an empty file. To reverse: drop `output.fd.sync()` in `WritingDocumentIO.write`.
5. **Times are kept to the millisecond.** The store truncates its clock to milliseconds, which
   is what the file holds, so a record read back equals the one returned. iOS keeps the full
   `Date` in memory and loses the remainder only on disk.
6. **`recentBetaNames` ties** use `Collator` at secondary strength for
   `localizedCaseInsensitiveCompare`. Whitespace trimming uses Foundation's
   `.whitespacesAndNewlines` set (`WritingText`), not Kotlin's `trim()`, which also strips
   U+001C–U+001F.
7. **`LocalDataFootprint` does not count `Writing/`**, as on iOS. The audit lists that as iOS bug 2
   (the Storage and Privacy figure leaves out local manuscripts). Matching iOS keeps the two
   figures equal until iOS decides. To change it, add `directorySize(filesRoot.resolve("Writing"))`
   to `draftRecoveryBytes` in `settings/LocalDataFootprint.kt`, together with iOS.
8. **Backup.** Android has `android:allowBackup="false"`, so the iOS open decision OD4 (recovery
   copies in device backups) does not arise here. `Writing/` is not in `.kudosbackup` or Folder
   Sync on either platform. The audit suggests a `docs/android-port/DECISIONS.md` entry for this.
   It is not written here because this package changes only `android/` and this note.
9. **Kotlin shape.** Models are immutable `data class`es. Swift `mutating` helpers became copies
   (`BetaCopyRecord.refreshedStatusFromItems()`). `WritingDocumentError` is a sealed exception with
   value equality, so tests compare thrown errors as the iOS tests do.

## For the owner (iOS, not changed here)

- `WritingAnnotationReanchor.editDistance` traps when `right` is empty and `left` is not (decision
  3). A guard `if rightChars.isEmpty { return leftChars.count }` after the length check fixes it.

## Not checked here

- No Mac was available, so the claim that the files are byte for byte iOS's rests on the fixtures
  matching Swift's documented `JSONEncoder` output. The fixtures were not produced by iOS. Reading
  does not depend on that layout. The things to confirm on a Mac are Swift's spelling of an empty
  array under `.prettyPrinted` and its hex case for `\u00XX` escapes.
- On a phone: kill the app in the middle of a save and confirm that no `.tmp` is promoted and the
  previous file opens. Move the device clock forward 30 days and confirm Recently Deleted empties.
  Neither has a UI until WRITE-5 and WRITE-8.
- Copying a real `Writing/` folder from an iPhone to the phone and opening it.

## CI

Run 49643674127/49643674222 on e62ceaa8 (4,624 tests per job): every WRITE-1 test passed. Each job
failed on one known timing flake outside this package (`CoverArtBackupTest` in the Kokoro job,
`CommentsViewModelDraftTest` in the default job), and the default job's `:app:packageRelease`
failed with no message (tracked separately; DATA-2 adds `--stacktrace` to the workflow).
