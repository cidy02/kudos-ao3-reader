# SHELL-13: External import result and file types (A-058)

Branch `claude/android-parity-shell-13`, cut from `claude/android-parity-wave2` at cabeab9f.

## What changed

- **Result sheet in place of the Import dialog.** `app/ExternalImportResultSheet.kt` is iOS
  `ExternalImportResultView` (App/ExternalImportResultView.swift): a check mark when a work came
  in, the title, the message, the imported work's row, and Done (secondary) and Read Now (primary)
  side by side, stacked at accessibility text sizes. The old dialog's "Show in Library" is gone.
  Read Now and a tap on the row open the reader on that work, over the tab the person was on
  (`MainScaffold` takes an `ImportedReaderRequest` in place of `showLibraryRequest`; a reader
  already open on the same work is left as it is). Done or a swipe closes the sheet.
- **Copy.** `app/ExternalImportResult.kt`: `ExternalImportNotices.success` is iOS
  `ExternalFileImport.successNotice(for:)` word for word ("Added to Your Library", "Restored to Your
  Library", "Already in Your Library", "Converted from HTML. Kudos kept the original file.", ...);
  one failed file is iOS's "Couldn't Import This File" with the reason as the message. A pass of
  several files (Android can share several, and Settings' and the Library's multi-pick feed the
  same queue) uses iOS's Settings summary, `EPUBImportNoticeSummary` (SettingsImportPage.swift),
  word for word, with no work row and Done only.
- **What an import did.** `WorkImportResult.Success` gains `localOutcome` (Imported, Restored,
  Duplicate, iOS `UserEPUBImportOutcome`) and `convertedFrom`, both defaulted so every other
  caller is unchanged. The rule is iOS `importUserEPUB`'s: new is Imported; an existing work whose
  file was written again or that came back from Recently Deleted is Restored; otherwise Duplicate.
  `ImportedFileFormat.displayName` is iOS's. Preparation now keeps a refused file's name and reason
  apart (`DocumentImportFailure`; `failures` still gives the old "name: reason" lines).
- **Privacy.** The sheet reads the work by id (`WorkRepository.observeWork`, new) and never holds a
  title in its notice. While `ExternalImportNotices.conceals` is true the row is "Hidden mature
  work" with a Reveal capsule (iOS `ConcealedMatureWorkView(isRow: true)`), no title, fandom, author
  or cover is drawn, and Read Now is not offered; the reveal goes through `PrivacyGate.reveal`, so
  "Require biometric to reveal" applies. Read Now checks the rule again at the tap. The rule is
  `LibraryPrivacy.isConcealed` plus iOS's `isPrivacyUndetermined`: an AO3-backed copy with no
  rating is covered too (see Decisions). Before settings load, the defaults (Hide Mature on) apply.
- **File types.** The manifest's one VIEW+SEND filter (EPUB, PDF) becomes three:
  - VIEW: EPUB, PDF, `text/html`, `application/xhtml+xml`, `text/plain`, `text/markdown`,
    `text/x-markdown`, `application/zip`, `application/x-zip-compressed`. No scheme is named, so only
    `content:` and `file:` match; a web link never reaches Kudos through these filters.
  - SEND: EPUB, PDF and ZIP only.
  - VIEW of `application/octet-stream` only when the path ends in `.kudosbackup` (content and file
    schemes, any host), for file managers that do not know the extension.
  Every advertised type goes through `PickedDocumentReader`/`WorkImporter` today: EPUB as is, PDF,
  HTML and text/Markdown converted, ZIP converted or, when it holds a backup manifest, sent to the
  existing restore sheet (`BackupScreen(importOnly = true)`), which asks before it changes
  anything. Kudos's own backups are written as `application/zip`, so the ZIP entry covers them.
- **Queue correctness.** `ExternalFileImport.offer` queues a URI once while it waits (two quick
  "Open with" taps, a share that lists it twice); `extractUris` takes only `content:`/`file:` URIs;
  `MainActivity` offers its launch intent only on a first creation and never on a relaunch from
  Recents (`FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY`, which hands back the intent that first opened the
  task). `KudosApp` runs one pass at a time: a file that arrives while another is being checked,
  confirmed, restored, imported or reported waits in the queue until the result sheet is closed,
  then gets its own confirmation. The result notice is `rememberSaveable`, so it comes back after
  process death and reads the work again (reveals are gone by then, so a covered work is covered).

iOS files followed: App/ContentView.swift (`.onOpenURL`, the confirmation and result sheets),
App/ExternalImportResultView.swift, Services/ExternalFileImport.swift, Services/WorkImporter.swift
(`importUserEPUB`, `UserEPUBImportOutcome`), Services/ImportedFileFormat.swift,
Settings/SettingsImportPage.swift (`EPUBImportNoticeSummary`, the picker's types),
Features/Privacy/MatureContent.swift (`isConcealed`, `isPrivacyUndetermined`,
`ConcealedMatureWorkView`), and the `CFBundleDocumentTypes` build phase in
AO3_App_OpenSource.xcodeproj/project.pbxproj. UIComponents/DownloadDateImportConfirmation.swift's
Android counterpart was already in place and is unchanged.

## Tests added

- `app/ExternalImportNoticesTest` (JVM): every `successNotice` case; one failure; the multi-file
  summary (conversion sentence, restored, skipped, updated originals, three failures and "…and N
  more", "Nothing was imported.", "No files were selected."); the concealment rule in Hide and
  Blur, after a reveal and with the setting off, mirroring iOS `ConcealedWorkSweepTests`
  `feedbackInHideMode(.importResult)` and `unratedFeedbackStaysCovered(.importResult)`, and the
  unrated local file of `readNowOpensAnUnratedLocalFileFromContentViewsImportSheet`; the notice's
  saver round trip.
- `app/ExternalImportResultSheetTest` (Robolectric, v2 Compose rule): a covered work shows "Hidden
  mature work", no title or fandom, no row and no Read Now; Reveal shows it and Read Now reads it;
  a visible work's row reads it; Done does not read; a failure has no Read Now; a work deleted since
  is not offered. Mirrors the `.importResult` cases of iOS `ConcealedWorkSweepTests`.
- `works/ExternalImportRoutingTest` (Robolectric): the manifest's own filters, parsed and matched
  with the platform `IntentFilter`: every advertised type opens; Word, RTF, MOBI, PNG and bare
  octet-stream do not; AO3 and other web links do not; SEND takes files but not text or HTML
  snippets; a `.kudosbackup` opens by name (encoded document id and extra dots too) and an unknown
  octet-stream file does not. Also `extractUris` drops web URIs, `offer` queues a URI once, and
  `offersLaunchIntent` refuses a restore and a Recents relaunch. iOS has no routing test to mirror.
- `works/LocalImportOutcomeTest` (Robolectric, in-memory Room): EPUB Imported, then Duplicate, then
  Restored after Recently Deleted; text converted reports TEXT and a re-import is a Duplicate; HTML
  reports HTML. Mirrors the outcomes iOS `UserDocumentImportTests` relies on.

## Decisions (and how to reverse them)

1. **Word and RTF are not advertised.** iOS claims them (as "Document", with a "coming later"
   message), and the brief lists them, but Android's `WorkImporter` refuses DOCX and RTF
   (`isConvertible` is false; `unsupportedMessage` says "coming in a later update"). The rule for
   this package was to advertise only what imports end to end. Follow-up: when the Import area
   converts them, add `application/vnd.openxmlformats-officedocument.wordprocessingml.document`,
   `application/rtf` and `text/rtf` to the VIEW and SEND filters and move the two
   `formatsTheImporterRefusesAreNotAdvertised` entries to the other test. (Writing's Documents
   import reads DOCX, but that is a different pipeline and not the Library import.)
2. **SEND leaves out text and HTML.** A shared link or text snippet is `text/plain` with no file;
   advertising it would put Kudos in every text share sheet and open it to nothing. "Open with" a
   `.txt`, `.md` or `.html` file still works. Reverse: add the text types to the SEND filter.
3. **No `SEND_MULTIPLE` filter.** `extractUris` already handles it and the summary copy is in place,
   but it widens the share action and was not asked for. Reverse: add the action to the SEND filter.
4. **Both privacy modes draw the "Hidden mature work" row.** iOS draws a blurred row in Blur mode.
   Compose's `blur` does nothing below Android 12 (minSdk is 26), so a blurred row would show the
   title there. Reverse: draw `SensitiveWorkRow(obscured = true)` in Blur mode on API 31 and up.
5. **An unrated AO3-backed copy is covered on the sheet** (iOS `isPrivacyUndetermined`), although the
   Android Library does not cover it yet; that is the open owner question from the 2026-12-22
   report. The sheet fails closed. Reverse: make `ExternalImportNotices.conceals` return
   `LibraryPrivacy.isConcealed` alone.
6. **One pass at a time, the next waits.** iOS ignores a file opened while another is pending or
   importing. Android queues it and shows its confirmation after the result sheet closes, so
   nothing is dropped and no result is hidden under the next confirmation. Reverse: drop the queued
   URIs while `importBusy` instead of waiting.
7. **One file picked in Settings or the Library also gets the result sheet** (with Read Now); iOS's
   Settings import shows its summary alert. Android has one queue for both paths. Reverse: carry the
   source with the URIs and use `Summary` for picks.
8. **Read Now opens the reader route**, not a full-screen cover as on iOS; Back returns to the tab.

## Not checked here; needs a phone

- No Android SDK in this session: compile, lint and tests ran only in CI.
- Whether Kudos appears in "Open with" and the share sheet for each type in Files, a browser
  download, Google Drive, Discord and a mail attachment, and that each provider's MIME type is the
  one assumed (a provider that reports `application/octet-stream` for an `.epub` or `.html` would
  not offer Kudos; only `.kudosbackup` is matched by name).
- That a `.kudosbackup` opened from Files lands on the restore sheet, and that a file from Recents
  is not offered again.
- The sheet's look in each theme, at large text, and with the keyboard/TalkBack; the reveal prompt
  with "Require biometric to reveal" on.
- Process death with the sheet up (Developer options, "Don't keep activities" is not enough; kill
  the process from Android Studio): the sheet should come back with the work covered again.
- Device-only checks from the audit: open an EPUB from Files and from a browser download; share a
  PDF into Kudos.

## CI

- Run 51650354107 (`Android`, head fafb99af, code and tests of this package): **success**, both
  jobs (`./gradlew build`: compile, unit tests, lint, release; and the Kokoro v1.0 variant). No
  test failed, none from the flaky list either. The log prints failures only, so per-test counts
  are not visible. The first run (51648771643, 90957ad8) failed to compile: a public
  `MainScaffold` parameter used an internal type; fixed in fafb99af.
- The final commit only drops one needless `!!` (a compiler warning) and adds this note; its run
  is reported in the package's hand-off.
