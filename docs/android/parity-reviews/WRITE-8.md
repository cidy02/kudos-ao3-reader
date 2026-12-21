# WRITE-8: Documents section (Pages, Files, Work Files, import, Recently Deleted, local drafts list)

Package: WRITE-8, row A-043 (`docs/android/PARITY_AUDIT.md`, branch `claude/android-parity-audit`).
Branch: `claude/android-parity-write-8`, cut from `claude/android-parity-wave2` (eab4b0a9), which holds WRITE-1
(manuscript store), WRITE-5 (editor at `Routes.localDocument`), WRITE-7 (Studio shell) and DATA-6.

Three builders: the first ported the logic and the import (7ee043b0) and wrote the screens before a usage limit stopped
it; the second kept those screens, added the story note sheet, wired everything into the shell and the app's routes,
added Account › Drafts on This Device, and wrote the model, controller and screen tests; the third made the screen test
deterministic, reviewed the whole diff and ran the gate. What is left is under "Not done".

## What changed and why

iOS files followed (under `kudos-ao3-reader/Features/Writing/`):

- `Studio/StudioDocumentsView.swift` (mode bar, sort menu, loading rules, posted works and drafts), `StudioDocumentsModel.swift`
  and `StudioDocumentsCatalog.swift` (merge, chips, search, sort, Recent, lines), `StudioDocumentsPagesView.swift` and
  `StudioDocumentsManuscriptCards.swift` (search, chips, Recent cards, featured manuscript, list rows, Loose Drafts).
- `Studio/StudioFilesView.swift` (import card, folders and badges, Recently Deleted row, storage footer),
  `StudioFilesImporter.swift` (.txt/.md/.html/.docx into a new manuscript), `StudioFilesDocxImport.swift`,
  `StudioFilesRecentlyDeletedView.swift`.
- `Studio/StudioWorkFilesView.swift`, `StudioWorkFilesModel.swift`, `StudioWorkFilesSections.swift` (header, chapters
  and their menu, Story Notes and the note sheet, For AO3, the 15-minute chapter cache).
- `Beta/BetaShareHelpers.swift` (`maxFileBytes` 20 MB, `docxLimits`), `Beta/BetaDOCXReader.swift` (entity refusal).
- `Editor/LocalDraftsView.swift`, `Features/Account/AccountView.swift` (`accountKudosSection`, `Route.localDrafts`).

New files under `android/app/src/main/java/io/github/cidy02/kudos/`:

| File | What it holds |
|---|---|
| `writing/docx/DocxReader.kt` | The `.docx` file and zip half shared with WRITE-12: the 20 MB cap (checked on the reported size and while reading), iOS's `docxLimits` profile, entry lookup, a SAX run that refuses any entity declaration and never fetches a DTD, iOS's error copy. |
| `writing/studio/documents/StudioDocumentsModels.kt`, `StudioDocumentsCatalog.kt` | Modes, chips, sort, badges, `StudioWorkItem` and its lines, the merged catalog, filter, sort, excerpt. |
| `writing/studio/documents/StudioAddChapterPlanner.kt` | Add Chapter: a manuscript gets a chapter; an AO3-only work gets (or reuses) a linked manuscript signed out, else opens on AO3. |
| `writing/studio/documents/StudioDocumentsModel.kt` | The section's state: mode, chip, query, sort, the store's snapshot (bin swept first), posted works under `StudioAO3Load`'s 15-minute rule, `AppStudioPostedWorksSource`, and `StudioWorkItemRegistry` (the merged item Work Files opens with, with a store fallback after process death). |
| `writing/studio/documents/StudioDocumentsSection.kt` | Pages and Files as iOS lays them out, the picker for import. |
| `writing/studio/documents/StudioStatusPill.kt` | `StudioDeviceName`, the draft amber and folder teal, the pills. |
| `writing/studio/documents/StudioLocalDraftsScreen.kt` | iOS `LocalDraftsView` without its Ideas section. |
| `writing/studio/files/StudioDocumentImporter.kt`, `StudioDocxImport.kt`, `StudioFilesSupport.kt` | Format detection, text decoding, in-house Markdown, jsoup sanitising for HTML, Word → AO3 HTML, the storage summary and the bin's countdown copy. |
| `writing/studio/files/StudioWorkFilesLogic.kt`, `StudioWorkFilesController.kt`, `StudioWorkFilesScreen.kt` | Merged chapter rows, rename, duplicate, move, delete, story notes (an AO3-only work gets one companion manuscript), `StudioWorkChaptersCache`, the screen. |
| `writing/studio/files/StudioStoryNoteEditorSheet.kt` | The note sheet (kind, name, details, pinned; Save needs a name; trimmed). |
| `writing/studio/files/StudioRecentlyDeletedScreen.kt` | The bin: Restore and Delete Now per row (menu and TalkBack actions), swept on open and pull. |

Changed files:

- `backup/BackupZipArchive.kt`: `open` takes a `ZipArchiveLimits` profile, defaulting to the backup limits, so backups
  behave exactly as before and a Word document gets iOS's tighter profile.
- `writing/WritingScreen.kt`: Documents replaces WRITE-7's interim list. The shell's drafts page and its error feed the
  section (one read of the drafts page for both), pull to refresh reloads everything, Try Again retries the drafts and
  the posted works. `WritingStudioHolder` now also keeps the `StudioDocumentsModel`. A `LocalDocumentsChanged` event for
  this store (from Work Files, the bin, import, Add Chapter) re-reads Overview and Documents.
- `app/Routes.kt`: `StudioWorkFiles` (`writing-work-files?item=`), `StudioRecentlyDeleted` (`writing-recently-deleted`,
  apart from Library's bin), `LocalDrafts` (also an `AccountSheetRoute`), their titles.
- `app/AppNavHost.kt`: the three routes. Work Files opens with the item Documents listed (or the manuscript read back
  from the store), reads chapter indexes through `AO3WorkFormRepository.loadChapters` (signed in, one GET), and opens a
  manuscript chapter in WRITE-5's editor or an AO3 work in the work form. Every local change raises
  `LocalDocumentsChanged`, so the tab rule hears of a deleted or restored manuscript.
- `account/AccountScreen.kt`: "Drafts on This Device" first in the Kudos group while the Rich Text beta is on.

## Tests added

Under `android/app/src/test/java/io/github/cidy02/kudos/writing/studio/`:

- `documents/StudioDocumentsCatalogTests.kt` (first builder): iOS `StudioDocumentsCatalogTests`.
- `files/StudioDocumentsDocxImportTests.kt` (first builder): iOS `StudioDocumentsDocxImportTests`, hostile zips and
  entity declarations included; `theBetaWritersOwnDocxImportsBack` waits for WRITE-12's writer.
- `files/StudioDocumentsFilesTests.kt` (first builder): the Files half of iOS `StudioDocumentsFilesAndSelectTests`
  (`StudioDocumentsImportTests`, `StudioRecentlyDeletedAndWorkFilesTests`, `StudioAddChapterPlannerTests`).
- `documents/StudioDocumentsModelTests.kt` (JVM): the section's loading rules from iOS `StudioDocumentsView.loadAO3`
  and `reloadLocalStore` (once, then on force, a write or the window; a failure keeps the list; an account switch or
  sign-out clears it; signed out nothing is read; the snapshot drops AO3 rows signed out; chapters, notes, newest
  excerpt, bin count and storage; a failed local read keeps what is shown; the registry's store fallback), and iOS
  `LocalDraftsViewTests` (both cases).
- `files/StudioWorkFilesControllerTests.kt` (JVM): iOS `StudioWorkFilesView`'s actions (chapter edits reload and
  report, blank folder names ignored, the chapter cache per account inside 15 minutes, failure messages only with
  nothing listed, routes, the companion manuscript for notes on an AO3-only work, pin and delete) and the note sheet.
- `documents/StudioDocumentsScreenTest.kt` (Robolectric Compose): Pages signed out (featured manuscript, Loose Drafts,
  Add Chapter makes a chapter and opens it), Files (import card, folders, the bin row opens the bin, a folder opens Work
  Files with its id), Recently Deleted (lists, restores through the row menu, then shows the empty state).
  Its store runs on `Dispatchers.Unconfined`: the store's default lane is one IO thread shared by every store in the
  test JVM, so the bin's first read finished on another thread and once missed the 5-second wall-clock wait (run
  50674198523, attempt 2, `recentlyDeletedListsTheBinAndRestoresAWork`; it passed in attempt 1 and on the Kokoro job).
  Inline, each store call runs on the main looper in the coroutine that asked, so idling settles the screen; the Add
  Chapter check idles between looks (as `LocalChapterEditorScreenTest` does) instead of polling a plain condition. The
  waits and what they check are unchanged. The screen code was not the cause and is unchanged.

Not ported: `UserDocumentImportTests` has no writing cases (it covers the Library's EPUB/HTML import, which
`ConvertedDocumentImportTest` already covers). The Select half of `StudioDocumentsFilesAndSelectTests` belongs with
the Select screen.

## Decisions, and how to reverse each

1. **One drafts read for Studio.** iOS's Documents view reads the drafts page itself (through `StudioAO3LoadCache`);
   Android's Documents takes the shell's drafts page, error and loading state, so the page is read once for Overview
   and Documents under the same 15-minute rule. To read it separately, give `StudioDocumentsModel` a drafts source and
   load it beside `loadPostedWorks`.
2. **Posted works come from the works page.** iOS waits for `AO3AuthorProfileModel` (header, then works); Android reads
   `AO3AuthorRepository.loadWorks` page 1 through the page cache. Same list for an account with one page of works.
   Swap `AppStudioPostedWorksSource` to change it.
3. **Work Files is a pushed route keyed by the catalog id** and takes the merged item from `StudioWorkItemRegistry`
   (iOS passes the struct). After process death an AO3-only folder cannot be rebuilt, so the route pops back; a
   manuscript is read from the store. To carry more, put the AO3 ids in the route and read them back.
4. **AO3 destinations.** "Work details", Add Chapter on a posted work and an AO3 chapter row open the work form
   (`WritingWorkDestination.route(id)`); Android has no posted-chapter edit screen or Work Details screen yet (WRITE-9).
   Change the `StudioWorkFilesRoute.AO3Work` and `onOpenAO3Work` handlers in `AppNavHost.kt` when they land.
5. **The chapter cache stays fresh after an AO3 edit.** iOS reloads Work Files' chapters after a write in its pushed
   AO3 screens; Android's work form is another route and does not report back, so returning inside 15 minutes shows
   the cached index until a pull to refresh. To change it, have the work form's `onSaved` call
   `StudioWorkChaptersCache.clear()`.
6. **Hidden: "Select" and "Import a work to AO3 from a URL"**, as WRITE-7 hides screens Android lacks. Select is its
   own package (`StudioSelectView`); show the link in `ModeControlBar` when it exists.
7. **No swipe actions** on bin, chapter and note rows; the same actions are in each row's menu and in TalkBack's
   actions. Add `SwipeToDismissBox` rows to match iOS's leading Restore and trailing Delete Now.
8. **Drafts on This Device without Ideas.** Android has no Ideas inbox yet (the Sprints and New Idea package), so
   the section above the works is left out. New Draft makes a manuscript through WRITE-7's `startWritingLocally`; from
   the Account sheet a work or new draft opens in the editor on the Writing tab (WRITE-7 decision 7).
9. **"edited …" uses the app's English named-relative phrasing** (`HomeFacts.relativeNamed`: "just now", "3 hours ago",
   "yesterday", "N days ago"), where iOS uses `Date.RelativeFormatStyle(.named)`, which also says "last week" and
   localises. Swap `StudioLocalDraftsCopy.detail` for `android.icu.text.RelativeDateTimeFormatter` to localise.
10. **The story note sheet** is a bottom sheet with a row of kind choices where iOS has a Form with a Picker.
11. **The screen test's store runs inline** (`dispatcher = Dispatchers.Unconfined` in `StudioDocumentsScreenTest`), so
    the test no longer exercises the store's shared disk lane; `WritingDocumentStoreTests` and the JVM tests here still
    do. To reverse, drop the `dispatcher` argument (and expect the timing flake back).

## Possible iOS bugs (not fixed)

- `LocalDraftsView` shows "Untitled" only for an empty title, not a whitespace one, where Studio trims (`StudioWorkItem.title`).
  Android matches iOS on this screen.
- `StudioWorkFilesView` keeps the chapter index cached after a write made in another screen that does not call its
  `onAO3Write` (for example the AO3 work list), so it can show a stale index for up to 15 minutes. Android has the same
  window (decision 5).

## Self-review notes (whole diff against eab4b0a9)

- Nothing outside `android/` and this note changed. The only shared code touched is `BackupZipArchive.open`, whose new
  `limits` parameter defaults to the backup profile with the same numbers as before, so backups are unchanged.
- No Library or shelf code changed, so `LibraryDashboardParityTest` (failed once in run 50674198523, attempt 1: "Local
  Edition" not displayed right after scrolling to See All Imported) is not this package's; it asserts at once after a
  scroll with no wait, the LIB-5 pattern in LESSONS.md. It passed on this branch's other runs.
- `StudioDocumentsModel.loadPostedWorks` returns quietly when the read is cancelled instead of rethrowing; the
  LaunchedEffect that runs it ends either way, so nothing is lost, but a reviewer may prefer a rethrow.
- `WritingScreen` hears its own `LocalDocumentsChanged` after Add Chapter, so Documents re-reads the store twice for one
  new chapter. Harmless (both reads keep what is shown on failure); left as is.
- Store writes (import, Work Files' rename, duplicate, move, delete, story notes, the bin's Restore and Delete Now) all
  go through WRITE-1's `WritingDocumentStore`; this package adds no new on-disk format.

## What I did not verify

- No local Android SDK: everything here was compiled and tested only by GitHub Actions.
- iOS's `workPrivacyBoundary` on Work Files (closing the note sheet and alerts when Hide Mature relocks over a mature
  linked work) is not ported; Android's Studio has no privacy boundary yet. The editor (WRITE-5) has none either.
- The look of the section against iOS screenshots (spacing, fonts, the dashed import card, the paper cards).
- Large-font layouts beyond the code paths (2×1 mode bar, one-column Recent).

## Device-only checks

- Importing a real Word document and a Google Docs `.docx`; a hostile zip and an entity-laden file are refused.
- The picker from Drive and Files providers (a provider that reports no size, a virtual file).
- Pull to refresh in Documents, Work Files and the bin; Add Chapter from the featured card and from Work Files.
- TalkBack: chip labels with counts, the featured card's chapter rows, the bin's and chapters' custom actions.
- Signed out with the tab hidden: Drafts on This Device (beta on) → New Draft shows the tab and opens the editor.

## Not done

- Studio Select (bulk edit, orphan, delete), Import from a URL, the Ideas inbox above local drafts.
- Posted-chapter editing and Work Details from Work Files (WRITE-9); they open the work form for now.
- Swipe actions (decision 7) and the privacy boundary.

## CI

Final gate: run 50704309153 (workflow "Android") on ea21272d, attempt 1.

- Kokoro v1.0 variant (build and unit tests): passed.
- Build and unit tests: 5332 tests, 1 failed, 10 skipped. The one failure is `RemoteWorkActionsTest >
  remoteQueueMenuSurvivesCreatingTheLocalRecordAndUsesTheSharedPicker` ("the connection pool has been closed"), on
  LESSONS.md's flaky list; it fails the same way on `claude/android-parity-wave2` (run 50622764079) and on WORK-14
  (run 50673063058). `StudioDocumentsScreenTest` passed in both jobs. Lint and the release build passed.
- The "CI" workflow (run 50704309032) passed.

Earlier run 50674198523 on 0e037e95: attempt 1 failed `LibraryDashboardParityTest` (not this package's, see the
self-review notes); attempt 2 failed `StudioDocumentsScreenTest > recentlyDeletedListsTheBinAndRestoresAWork`, fixed
in ea21272d (see Tests added).
