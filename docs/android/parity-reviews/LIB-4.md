# LIB-4: Select-mode presentation, Share in menus, EPUB export sheet

Package: LIB-4 in `docs/android/PARITY_AUDIT.md` (branch `claude/android-parity-audit`).
Branch: `claude/android-parity-lib-4`, cut from `claude/android-parity-wave2` at `7ae664ee`.
Only `android/` and this file were changed. No iOS code was edited.

## What changed

### Library select mode keeps the dashboard

- `LibraryViewModel` holds `selectionShowsList` (iOS `showingSelectionList`). It is false whenever
  Select starts or ends (iOS `enterSelectMode` / `exitSelectMode`); `toggleSelectionList()` flips
  it and leaves the selection alone. `LibraryUiState.selectionShowsList` carries it.
- `LibraryScreen` (`LibraryContent`): in Select the dashboard stays (shelves, collections, queues,
  fandom chips, On AO3, Recently Deleted). The All Works link is replaced by
  `LibrarySelectionCountLine` ("**N** of M selected", iOS `libraryHeaderLink`). Carousel cards and
  list-style shelf rows draw their selection state and toggle on tap. Only with the toggle on does
  the screen show the flat detailed list it used to show for every Select.
- `LibraryShellChrome` / `LibraryToolbarActions`: the select-mode toolbar gains the iOS toggle after
  the mature toggle. Its spoken name is "Show Detailed List" or "Show Carousels"; icons are
  `ViewList` / `ViewAgenda` for iOS `list.bullet.rectangle` / `rectangle.grid.1x2`.
- `LibrarySelection.selectableIds`: Select now acts only on works Hide Mature does not cover (iOS
  `LibraryWorkSwipePrivacy.actionableWorks` and `allowsSelection`). Select All, the counts and the
  selection trim use it; a covered card ignores selection taps.

### Share in the general work menu

- `LibraryWorkMenu` (Library cards and rows) and `HomeLocalWorkFrame` (Home cards) offer Share right
  after Read, as iOS `WorkCardActions` puts it at the end of the top row. It appears when
  `WorkShareLink.url(for:)` would be non-nil: the AO3 page, an http(s) source, or a readable EPUB
  (checked off the main thread when the menu opens). It uses the existing
  `ReaderWorkActions.share`, so the order and the "Share Work" chooser match the reader. A queue
  row keeps its own Share. A failure shows a short Android toast.

### One EPUB export sheet

- New `library/WorkEpubExportSheet.kt`, the port of iOS `WorkEPUBExportSheet`:
  - "Export Works" with Cancel / Cancel Export and Export; the "Include Cover" toggle (default on,
    remembered as `workExportIncludesCover`) with iOS's footer; "Export N EPUB(s) to Files or
    another app."; "N unavailable or hidden work(s) will be skipped."; "Preparing N of M" with a
    progress bar; "N work(s) could not be exported:" with one "Work N: reason" line each; the
    "Export failed" alert with iOS's messages.
  - `WorkEpubExport.prepareFiles` checks each work at every boundary (still in the Library, not
    covered), does one work at a time, reports progress after each, and at the end drops any file
    whose work became unavailable or covered. Cancel leaves no partial file.
  - Copies go to `cacheDir/work-export/KudosWorkExport-<UUID>/`, shared through the app's
    FileProvider (`file_paths.xml` gains a `work-export` cache path). Folders over a day old are
    swept when the next export starts (iOS `removeStaleExports`).
  - If Hide Mature covers a work while the sheet is open, the export stops and the sheet closes.
- The Library bulk bar's "Export EPUBs…" (dashboard and section lists) opens the sheet with the
  selected works instead of handing the stored files straight to a share intent.
  `shareLibraryEpubs` is removed.
- Work Detail's menu gains "Export EPUB…" after Download for a saved work with an EPUB, disabled
  while the page is busy (iOS `WorkDetailView`'s Library section). It opens the same sheet.
- New `works/EpubCoverExport.kt`, the port of iOS `EPUBCoverExport`: an EPUB that declares no cover
  (no non-blank `<meta name="cover">`, no guide `type="cover"`, no `cover-image` property) gets a
  JPEG, a cover XHTML page at the front of the spine, a cover meta and, on EPUB 3,
  `properties="cover-image"`. Tags are found with comments masked and edited at their original
  offsets; prefixed package elements keep their prefix; ids and file names are made unique
  (file names compared case-insensitively); a UTF-16 package is rewritten as UTF-8, and a package
  that is neither valid UTF-8 nor marked UTF-16 is refused. `mimetype` is written first and stored.
  A file that already declares a cover, or an export with Include Cover off, is copied byte for byte.
  The XML reader never resolves external entities or DTDs.
- New `ui/components/GeneratedCoverBitmap.kt`: the generated cover as a 1600 × 2400 JPEG at
  quality 86 (iOS `generatedJPEG`). The art is the same drawing code as `GeneratedCoverView`
  (its Canvas body moved into `drawCoverArt`, no change on screen); the words are laid out by hand
  with a `TextMeasurer` using `CoverWords`' sizes, fonts, opacities and placements. The work's own
  art is used first when its Cover choice wants it, downsampled to 2400 px.

## iOS files followed

- `kudos-ao3-reader/Features/Library/LibraryView.swift` (select mode, `selectList`, toolbar toggle,
  `libraryHeaderLink`, `allowsSelection`, `enterSelectMode` / `exitSelectMode`)
- `kudos-ao3-reader/Features/Library/WorkCardActions.swift` (Share in the work menu's top row)
- `kudos-ao3-reader/Features/Library/WorkShareLink.swift`
- `kudos-ao3-reader/Features/Library/WorkEPUBExportSheet.swift`
- `kudos-ao3-reader/Reading/EPUBCoverExport.swift`
- `kudos-ao3-reader/UIComponents/WorkBulkActionBar.swift` (export targets: works with an EPUB)
- `kudos-ao3-reader/Features/WorkDetail/WorkDetailView.swift` ("Export EPUB…")
- `KudosTests/EPUBCoverExportTests.swift`, `KudosTests/T609ConcealedBulkTests.swift`,
  `KudosTests/LibrarySelectModeChromeTests.swift`

## Tests added

- `works/EpubCoverExportTest.kt` (JVM): ports of iOS `addsCoverDeclarationAndReadableFirstPage`,
  `existingDeclaredCoverIsKeptByteForByte`, `disabledCoverPreservesOriginalBytes`,
  `cancelledCopyLeavesNoExport`, `inlineImageOrCommentNeverLeavesCoverPageOutOfSpine`,
  `existingManifestIDsAreUniqued`, `prefixedPackageCommentsAndEmptySpineRemainParseable`,
  `emptyCoverMetaGetsRealCoverAndMimetypeIsFirst`, `guideOnlyCoverPreservesOriginalBytes`,
  `epub3CoverImagePropertyPreservesOriginalBytes`, `caseFoldedResourceNameGetsNewBasename`,
  `utf16PackageGetsUtf8Declaration`,
  `nonUtf8PackageWithoutUtf16MarkerFailsAndBomlessUtf16WithDeclarationSucceeds`; plus an EPUB 3
  property case, a missing-art case and a not-an-archive case.
- `library/WorkEpubExportTest.kt` (JVM): ports of `concealedWorkNeverReachesExportInputs`,
  `filenameStripsControlCharacters`, `staleExportCleanupLeavesFreshAndUnrelatedFolders`,
  `workConcealedMidExportIsSkippedAndTempFileRemoved`; plus the 70-character / byte limit on file
  names, Include Cover off, embedded art before generated art, a per-work failure line, Cancel
  Export, and the sheet's copy.
- `ui/components/GeneratedCoverBitmapTest.kt` (Robolectric, native graphics): port of
  `generatedCoverHasNoWhiteCornerWedge` (1600 × 2400, no white corner, words drawn).
- `library/LibrarySelectionTest.kt`: `selectionKeepsOnlyUncoveredWorks` (T609) and the select-mode
  copy ("1 of 2 selected", the toggle titles).
- `library/LibraryDashboardParityTest.kt`:
  `selectModeKeepsTheDashboardAndTheListToggleKeepsTheSelection` (dashboard stays in Select, the
  count line, the selection survives both toggles, Select reopens on the carousels).
- `library/WorkCardActionParityTest.kt`: Share after Read for a linked work (opens the chooser),
  no Share without a link or file.

## Decisions (and how to reverse each)

1. **Exported copies are not deleted when the share sheet returns.** Android's chooser returns once
   the receiving app has started, not when it has finished reading, so deleting then could break
   the export. Copies are removed on cancel, failure or dismissal before sharing, and otherwise by
   the next export's sweep of folders over a day old (iOS's own rule). To reverse: call
   `cleanUp()` in the `shareLauncher` result callback in `WorkEpubExportSheet`.
2. **A work covered mid-sheet closes the sheet.** iOS swaps the sheet for its privacy placeholder;
   Android stops the export and dismisses. To reverse: replace the `LaunchedEffect(concealed)` body
   with a covered-state view.
3. **"Include Cover" is stored on the device only** (`rememberStoredBool`, like other layout
   choices), not in backups; iOS lists the key in its backup extras. To reverse: move it to
   `SettingsRepository` and the synced settings payload.
4. **Entries other than `mimetype` are re-deflated** in a copy that gains a cover; iOS's MiniZip
   writes them stored. Both are valid EPUB containers. To reverse: write each entry with
   `ZipEntry.STORED` and its CRC in `EpubCoverExport.copy`.
5. **File names are also capped at 180 UTF-8 bytes of title** (Android-only safeguard, see the
   possible iOS bug below). To reverse: drop the byte check in `WorkEpubExport.safeFilename`.
6. **Section lists (All Works, Favorites, ...) keep their own selection rules.** Only the dashboard
   now refuses covered works; a section list's Select is unchanged. To align: pass
   `LibrarySelection.selectableIds` into `LibrarySectionContent`.
7. **Android keeps its bottom selection action bar** under the dashboard; iOS puts these actions in
   the top bar. Out of scope here.
8. **Share in Work Detail is unchanged** (it still needs a source address); iOS also falls back to
   the EPUB there. Out of scope here.

## Possibly iOS bugs (not fixed)

- `WorkEPUBExportSheet.safeFilename` keeps the first 70 *characters* of a title. With multi-byte
  characters (CJK, emoji) 70 characters plus `-<UUID>.epub` can pass the 255-byte file-name limit,
  so the copy fails with a generic error for that work.
- iOS deletes the prepared copies as soon as the activity sheet reports completion; a receiving
  extension that reads lazily could find them gone. Worth checking on a device.

## Android-only behaviour found

- Android's work menus had no general Share before this package; only queue rows did.
- Android's old "Export EPUBs…" sent the stored files directly (no cover option, no progress,
  no per-work failures).

## Device-only checks

- An exported EPUB opens in another reader app, with and without an added cover; the added cover
  shows as the book's cover and as its first page.
- The selection survives switching between the carousels and the detailed list, also after
  scrolling.
- Export with many works: progress, Cancel Export, and the share sheet with several files.
- Hide Mature turned back on (reveal ends) while the sheet is open closes it and leaves no copies.

## CI

- First run 50219124776 on `d19a8dbe`: compiled; one failure of mine,
  `EpubCoverExportTest.prefixedPackageCommentsAndEmptySpineRemainParseable` (the test's own extra
  check expected the comment unrenamed, but the variant renames it as iOS's test does). The Kokoro
  job also failed `CoverArtBackupTest`, `ActionParityFormsTest` and `WritingWorkActionsScreenTest`,
  all on the known flaky list.
- Final run 50222398278 on `11711f27` (the last commit that touches `android/`; this note's commit
  does not start a run): success. Build and unit tests: BUILD SUCCESSFUL, lint 0 errors. Kokoro
  v1.0 variant: BUILD SUCCESSFUL. No reruns needed.
