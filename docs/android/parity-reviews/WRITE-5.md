# WRITE-5: Whole-chapter editor screen and chrome

Package: WRITE-5 (`docs/android/PARITY_AUDIT.md`, branch `claude/android-parity-audit`).
Branch: `claude/android-parity-write-5`, cut from `claude/android-parity-wave2` (ae5a679b), which holds WRITE-1
(manuscript store), WRITE-3 (editor assets) and WRITE-4 (DraftSession, Rich Text host behind the beta flag).

This is a **first part** of an L package: the whole-chapter editor for manuscripts on this device, in HTML mode
and in Rich Text with the beta on, with its header, chapter switcher, notes blocks, status line, ••• menu, notes
sheet, Copy as AO3 HTML and the save-before-leave alert, on a new route. What is left is under "Not done".

## What changed and why

iOS files followed:

- `Editor/ChapterEditorScreen.swift`, `ChapterEditorScreen+Actions.swift`, `ChapterEditorScreenModel.swift`
  (menu capabilities and wiring, paste tracker), `ChapterEditorLocalScreen.swift`, `ChapterEditorDocumentBridge.swift`.
- `Editor/EditorHeader.swift`, `EditorStatusLine.swift`, `EditorMoreMenu.swift`, `ChapterSwitcherMenu.swift`,
  `ChapterEditorNotesSheet.swift`, `ChapterNotesBlocks.swift`, `PasteReportCard.swift` (the models and a compact card).
- `Editor/WritingTextEditor+Embedding.swift` (how the field editor is embedded: start in Rich Text with the beta on,
  the tag bar under HTML), `DraftSession+Checkpoints.swift` (`checkpointForInactiveSave`, `bodyAfterPendingCheckpoint`),
  `Studio/StudioWritingDayLog.swift` (`StudioWritingGoal` default), `Utilities/ThisDevice.swift`.

New package `android/app/src/main/java/io/github/cidy02/kudos/writing/editor/`:

| File | What it holds |
|---|---|
| `EditorChromeModels.kt` | `EditorSyncState`, `EditorStatusSummary`, `EditorChapterSummary`/`Status`, `EditorMoreMenuModel` and `EditorMoreMenuActions`, `ChapterEditorMenuCapabilities` and `…Wiring`, `ChapterEditorEntryPolicy`, `AO3ChapterFieldLimit`, `CharacterLimitStatus`, `ChapterNoteField` (header trailing and spoken label), `ChapterEditorNotesTab`, `ChapterEditorAnnotationCounts`. All copy is iOS's. |
| `PasteReport.kt` | `PasteChangeItem`, `PasteLossReport`, `ChapterEditorPasteTracker` (new sequence only, never again once dismissed; source names, kept order, style labels). |
| `ChapterEditorDocumentBridge.kt` | The bridge to WRITE-1's store: one shared open for a target, queued saves (each reserved for the chapter that owns the text, with an optional body checkpoint), switch, add and delete chapter, story notes and annotations, sync state and last error. Main-confined Compose state. |
| `ChapterEditorController.kt` | The screen's state and actions for a local manuscript: fields, debounced save (800 ms, only in the foreground), inactive flush, commit-and-save, `saveThenLeave` with the failed-save alert, Copy as AO3 HTML, Delete Chapter, the ••• menu this editor can do, status summary, switcher rows. One per chapter. |
| `ChapterEditorScreen.kt` | The composables: bar (Notes, •••, Done), work title over the chapter switcher, top meta strip, notice banner ("Editing HTML" strip with Rich Text, What Changed, short status), CHAPTER N and the title field, notes blocks, the embedded field (and Rich Text page), the tag bar, the paste card, the status line with the goal ring, the alerts and the recovery sheet. Accessibility sizes scroll the whole page with a 300 dp editor. |
| `ChapterEditorNotesSheet.kt` | `ChapterNotesBlocks` / `ChapterCollapsibleNoteBlock` (grey, amber at 90%, red over, with "AO3 won't accept more than … characters") and the Notes sheet: For AO3, In Chapter, Story Notes (grouped, pin, delete, New Story Note). |
| `LocalChapterEditorScreen.kt` | iOS `LocalChapterEditorScreen`: opens or makes the manuscript, shows "Opening document…" or "Couldn't Open Document", and makes a fresh controller and session per chapter (iOS `.id(chapterID)`). |

Shared files:

- `app/Routes.kt`: `Routes.LocalDocument` (`writing-local-document?workId=&chapterId=&title=`) and
  `Routes.localDocument(…)`; pushed subject chrome, no tab bar, title "Document".
- `app/AppNavHost.kt`: the route opens `LocalChapterEditorScreen` on `container.writingDocumentStore`.
- `writing/DraftSession.kt`: `checkpointForInactiveSave()` and `bodyAfterPendingCheckpoint()`, as iOS.
- `writing/WritingTextEditorScreen.kt`: the AO3 tag bar and the Insert link alert moved into
  `WritingMarkupTagBar` / `WritingInsertLinkDialog`, and `RichEditorLayer`, `RichTextAlerts`, `richEditorTheme`,
  `richEditorAppearance`, `EditorToolbarButton` made internal, so both editors share them. The field editor
  draws exactly what it drew before.

Behaviour carried over from iOS:

- Done and a chapter change save first (wait for the open, open again if it failed, commit the composition, save).
  A failed save stays and shows "Couldn't save this chapter" with the store's error and "If you leave now, changes
  since the last save on this device may be lost.", Leave Anyway / Keep Editing. Back does the same as Done.
- Every field change saves 800 ms after the last one while the app is in the foreground; leaving the foreground
  flushes the fields and the session's checkpoint at once, and coming back schedules a save.
- A screen saves only to its own chapter, even while the bridge moves to another (iOS `ownChapterID`).
- Copy as AO3 HTML commits, saves and copies the committed HTML, then shows "Copied AO3 HTML" for 2 s.
- Delete Chapter shows only with a second chapter: "Delete “…”?" / "This moves the chapter to Recently Deleted on
  this device for 30 days."; it saves, then moves the chapter and opens the first remaining one.
- The status line: today's words since the editor opened against the goal (ring, "640 today · 360 to your goal",
  "Goal reached"), then "1 note · 1 TK · Saved on this device"; tapping the counts opens In Chapter.
- The ••• menu draws iOS's sections (top row, AO3, Export, This document, Delete) from `EditorMoreMenuModel` and shows
  only what this editor can do; Share, Print, Version History, Writing Tools and the export formats are never shown,
  as on iOS.

## Tests added

Under `android/app/src/test/java/io/github/cidy02/kudos/writing/editor/`:

- `EditorChromeTests.kt` (JVM, 21 tests): iOS `ChapterEditorScreenTests` (the four ••• menu wiring tests, the policy
  half of `flagOffEntryPoints…`, `pasteReportAppearsForNewSequence…`, `chapterNotesCountersEnforceAO3Limits…`),
  `ChapterEditorPasteSourceTests` (both), `EditorChromeTests` (counter thresholds, status line ×2, ••• menu variants
  ×2, dispatch, chapter summary, paste report), `EditorBoardCopyTests.chapterNotesHeaderTrailing…`, plus the local
  HTML-mode menu, the local status line and the notes headers' spoken labels.
- `ChapterEditorDocumentBridgeTests.kt` (JVM, 7 tests): iOS `documentBridgeReportsAFailedSaveAndRecovers`,
  `documentBridgeSavesAfterAnOpenInFlightAndAfterARetriedOpen`, `aFailedChapterSwitchKeepsSavingIntoTheChapterOnScreen`,
  `openingAnUnsavedAO3WorkTwiceMakesOneManuscript`, `documentBridgeMirrorsAO3ChapterAndSupportsAccountFreeManuscripts`,
  plus local targets and the switcher status.
- `ChapterEditorControllerTests.kt` (JVM, 9 tests): Done saves every field and the text then closes (and only once);
  the failed-save alert, Keep Editing and Leave Anyway; switch and new chapter save first; the 800 ms debounced save and
  the foreground rule; the inactive flush; Copy as AO3 HTML; the menu and Delete by chapter count; the status line.
- `LocalChapterEditorScreenTest.kt` (Robolectric Compose, 6 tests): the screen's heading, notes, status line and bar;
  the ••• menu shows only what works and opens For AO3, with an over-limit summary flagged; Story Notes empty state and
  New Story Note; New Chapter and the Delete alert; Done saves then closes; accessibility size.
- `LocalDocumentRouteTest.kt` (JVM): the route's chrome, tab bar and encoded arguments.

44 tests in all. The 37 in the first three files were also run locally against the real store, bridge, controller,
DraftSession and recovery code (JDK 21, with Compose state and `android.util.Log` stubbed); the screen and route tests
run only on CI.

Not ported here: `EditorChromeTests` Format panel, keys bar and input accessory cases (not built, see below);
`ChapterEditorRoutePrivacyTests` (needs Studio Overview and Documents, WRITE-7/8, and the privacy target);
`WritingLargeChapterLayoutTests` (the Preview and recovery copy it times are WRITE-4's field editor, unchanged here;
the 510k typing check is a device check); `draftSessionPasteSequenceDrivesTrackerAndUndoPasteDispatchesUndo` (its
tracker half is covered; the undo half is WRITE-4's `DraftSession` test).

## Decisions, and how to reverse each

1. **Bar layout.** iOS puts Done leading, the work title over the chapter switcher in the centre, and Notes and •••
   trailing. Android's pushed chrome always has Back leading and only trailing buttons, so the bar is Back, then
   Notes, ••• and Done trailing, and the title stack is the first row under the bar (iOS's accessibility-size layout,
   at every size). Back does what Done does (save, then leave; stay on failure). To reverse, give
   `ProvidePushedShellChrome` a leading slot and a centre view, and move `EditorTitleStack` there.
2. **Rich Text only with the beta on.** iOS's local editor always gets a Rich Text transport, so even with the beta
   off it shows the "Editing HTML" strip and a working "Rich Text" button. Android shows the strip, and opens in Rich
   Text, only with the beta on (`RichEditorFeatureFlag`), as WRITE-4 gates the switch. To reverse, drop the
   `showsRichText` condition in `EditorNoticeBanner`.
3. **Actions whose screens don't exist yet are hidden**, never shown disabled (iOS's rule): Post, Save as AO3 Draft,
   Work Details (WRITE-9), Send to a Beta (beta package), Find, Add Note, Format (follow-up and WRITE-6), Start Sprint.
   On iOS a signed-in writer sees Post / Save as AO3 Draft / Send to a Beta here. To reverse, set the flags in
   `ChapterEditorController.menuCapabilities` when the sheets land.
4. **Today's words** are the words since this editor opened (iOS takes the larger of that and the day log, which is
   WRITE-7). **The goal** is iOS's default, 1,000, until Studio stores one (`EditorWritingGoal.STORAGE_KEY` is the
   iOS key). To change, pass `dailyGoal` and the day log's words into the controller.
5. **"This device".** iOS names the model ("this iPhone"); Android says "device", as the Settings privacy lines do
   (`EditorThisDeviceName`). `EditorSyncState.LocalOnly` is iOS's literal "Saved on this device".
6. **Transient status stays inline** ("Copied AO3 HTML" under the bar for 2 s), as iOS's `transientStatusMessage`;
   it is not an `ActionToastCenter` toast, which iOS keeps for undoable actions. To reverse, call
   `LocalActionToastCenter` from `ChapterEditorController.showTransientStatus`.
7. **Story note delete** is a long-press menu and a TalkBack "Delete" action (iOS: trailing swipe). The New Story Note
   form is a dialog, not a sheet over the sheet. To reverse, use a `SwipeToDismissBox` and a nested sheet.
8. **In Chapter** lists the store's notes with a Note / TK / Resolved label and iOS's empty-state and footer copy; the
   paragraph labels, resolve, edit and delete are WRITE-6's. The tab is there so the status line's count opens it.
9. **The store's error text** is the exception's message (iOS shows `localizedDescription`, which for its
   `WritingDocumentError` is a generic system sentence).
10. **The bridge's saves run in a scope of their own** (`SupervisorJob` on `Main.immediate`), not the composition's,
    so a queued save finishes after the screen leaves, as iOS's tasks do. The debounced save is cancelled with the
    screen, as iOS's `onDisappear` does.
11. **The failed-switch test** replaces the chapter's `versions` folder with a file, where iOS takes the folder's
    permissions away: the listing fails the same way, also when the tests run as root.
12. **Save as AO3 Draft's subtitle** still says 29 days (`DraftExpiry.noticeOffsetDays`, iOS bug 1). WRITE-9 owns the
    fix to 30; this package hides the item anyway.

## Possible iOS bugs (not fixed)

- The local chapter editor offers Rich Text with the beta flag off (decision 2): `WritingTextEditor.makeDraftSession`
  always passes `makeRichTransport`, and `ChapterEditorScreen.htmlModeStrip` shows an enabled "Rich Text" button
  whenever HTML owns the text, so a writer who never turned the beta on can open the beta editor from a local
  manuscript.
- `ChapterEditorDocumentBridge.lastError` shows `localizedDescription` for store errors, which for
  `WritingDocumentError` (not a `LocalizedError`) reads like "The operation couldn’t be completed. (Kudos.
  WritingDocumentError error 1.)" in the failed-save alert.

## Device-only checks (not run; no device or emulator here)

- Header and title stack at the largest font size; the notes sheet's wrapped tab buttons.
- The status line updating while typing without jank on a 510,000-character chapter.
- Back gesture and Done with a save that fails (e.g. storage full): the alert, Keep Editing, Leave Anyway.
- Killing the app mid-save (no `.tmp` promoted) and reopening the manuscript; the recovery sheet for a local chapter.
- Rich Text with the beta on: opening straight into Rich Text, the paste card and Undo Paste, switching back.
- TalkBack: the switcher's label, the notes headers' spoken counters, story note pin and Delete actions.

## Not done

- **Entry points.** Nothing navigates to `Routes.LocalDocument` yet: Start Writing, Documents, Overview and Account ›
  Drafts on This Device are WRITE-7 and WRITE-8. Use `Routes.localDocument(workId, chapterId, title)`.
- **AO3 chapters with the flag on** (iOS `AddChapterView` / `WorkEditView` → `ChapterEditorScreen` with
  `ChapterEditorAO3Actions`): the bridge's AO3 mirror and `ChapterEditorEntryPolicy` are ported and tested, but the
  chapter and work forms still open the field editor. Left: an AO3-actions variant of the controller (posted banner,
  Changes toggle and Compare with Posted, Discard Changes, Update on AO3, Preview, Edit Tags, delete on AO3).
- **Rich-only chrome:** the Format panel and its link and image forms (`FormatCommand`, `FormatState`,
  `FormatPanel*.swift`), the writing keys bar (`WritingKeysBar.swift`, `KeysBarWordSlide.swift`), Find in the page,
  and the paste report's details sheet. The tag bar still sends page commands in Rich Text (WRITE-4 decision 1).
- The writing day log, sprint pill and sprint menu items, the Lock Screen "what you're writing" note.

## CI

Final run: Android workflow run 50573046341 on 96705201 (the last commit that touches `android/`): **passed**,
both jobs, on its third attempt. 5,149 tests per job, every WRITE-5 test passing in each attempt; lint 0 errors.

- Attempt 1: the default job failed only on `OwnWorksScreenTest.aSavedBulkEditReadsTheListAgainFromAO3` and
  `CommentsViewModelDraftTest.allCommentsChosenWhileChapterCommentsLoadIsNotReplacedByTheChapter` (both on the known
  flaky list, outside this package; the Kokoro job passed).
- Attempt 2: failed only on `CommentsViewModelDraftTest` (same test) and
  `ActionParityFormsTest.queuePickerTogglesAllMembersAndCreatesWithoutClosing` (known flaky list).
- Attempt 3: `./gradlew build` successful.

The run before it (50570526581, 0d239cdf) failed on two of this package's own screen tests, fixed in 96705201: the
New Story Note dialog inside the notes sheet never let Compose idle under Robolectric (now an inline form), and the
Done test waited without idling the main looper.
