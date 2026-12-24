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
  - VIEW of `application/octet-stream` only when the path ends in `.kudosbackup` (`content:` only
    since fix round 1, any host), for file managers that do not know the extension.
  Every advertised type goes through `PickedDocumentReader`/`WorkImporter` today: EPUB as is, PDF,
  HTML and text/Markdown converted, ZIP converted or, when it holds a backup manifest, sent to the
  existing restore sheet (`BackupScreen(importOnly = true)`), which asks before it changes
  anything. Kudos's own backups are written as `application/zip`, so the ZIP entry covers them.
- **Queue correctness.** `ExternalFileImport.offer` queues a URI once while it waits (two quick
  "Open with" taps, a share that lists it twice); `extractUris` takes only `content:` URIs, and none of Kudos's own (fix round 1);
  `MainActivity` offers its launch intent only on a first creation and never on a relaunch from
  Recents (`FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY`, which hands back the intent that first opened the
  task). `KudosApp` runs one pass at a time (process-wide since fix round 1): a file that arrives while another is being checked,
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
   importing. Android queues it and shows its confirmation after the result sheet closes, so no
   result is hidden under the next confirmation. The rule holds per window (one `MainActivity`
   instance), and the checking and importing steps run one window at a time for the whole process
   (see Fix round 2, N2, which replaced fix round 1's process-wide pass). The queue and the pass live
   in memory only: a file still queued, or waiting at its confirmation, when the process dies is
   dropped without a message (only the result sheet comes back). Reverse: drop the queued URIs
   while a pass runs instead of waiting.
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

## Fix round 1

The adversarial review (verdict FIX) found one P2 and six P3s. P3-5 (unrated AO3 works covered
on the sheet only) stays as disclosed Decision 5, the owner's call.

- **P2-1, a `file:` path or Kudos's own provider read as Kudos.** `ExternalFileImport.extractUris`
  now takes `content:` URIs only, and refuses any whose authority is Kudos's own: every authority
  that starts with the application id (the FileProvider, the undo copies' `.safetycopies` document
  provider, `androidx-startup`, and any added later) and any other that the package manager
  resolves to Kudos. A cross-user prefix (`content://0@…`) is stripped first, case is ignored, and
  a URI with no authority is refused. The `.kudosbackup` filter no longer names `file`. The check
  is on the intent path only: Settings' and the Library's own picks go through the system picker,
  which the person drives, and are not filtered.
  Tests (`ExternalImportRoutingTest`): a `file:` path inside Kudos's folder and one in shared
  storage are refused for VIEW and SEND and never queued, and the backup filter no longer matches
  `file:`; Kudos's FileProvider, safety copies (also with a user prefix and upper case), startup
  provider, bare package authority and an authority-less URI are refused, also inside a
  SEND_MULTIPLE next to a good file; ordinary Downloads, Drive and document provider URIs are
  still taken and queued.
- **P3-3, one pass per instance.** The pass now lives in `ExternalFileImport` with the queue:
  `startPass(owner)` takes the whole queue only when no other owner's pass runs, `endPass(owner)`
  ends it, `holdPass(owner)` lets a result sheet restored after a recreate hold it until closed,
  and `passRunning` tells other instances when to try again. `KudosApp` starts a pass only while
  its Activity is at least STARTED (so the visible instance takes the file), ends its pass when
  its own busy state clears, and frees it if its composition goes away mid-pass. A URI offered
  again while its pass runs (the same file opened from two instances) is not queued again; once
  that pass ends it may be opened again on purpose. Since only one pass runs, one pass's
  `reportProgress(null)` can no longer clear another's text. The launch mode stays standard:
  `singleTask` would end "Open with"'s return to the sending app and is not the smaller change.
  The `onNewIntent` comment and the `ExternalFileImport` kdoc now say that `onNewIntent` fires only
  when an instance is reused, and Decision 6 says plainly what is lost on process death.
  Tests: `onePassRunsAtATimeForTheWholeProcess`, `aRestoredResultSheetHoldsThePassOnlyWhenItIsFree`.
  Known limit: a file that arrives while another instance shows its result sheet in a task the
  person has left waits until that sheet is closed there.
- **P3-1, no total cap on ZIP unpacking.** `ArchiveWorkConverter` counts every inflated byte of
  every member (it now reads each member to its end itself, so skipped members count too) and
  stops at `MAX_TOTAL_BYTES`, 64 MiB, with iOS's `MiniZipError.archiveTooLarge` copy ("The
  archive's total uncompressed size exceeds the allowed limit."), which both `WorkImporter` paths
  (import and rebuild from original) return as the failure. Only members the converter uses (the
  backup manifest, a nested EPUB, readable text) are kept in memory. Why 64 MiB: it is twice the
  32 MiB a single HTML or text document may be when opened by itself, so any work that imports as
  one document still imports zipped, with as much again for images and other members, which
  barely compress and so inflate to about what they took inside the 32 MB file. iOS's EPUB profile
  allows 500 MB (`MiniZip.Limits.epub`), but Android holds the members in heap. Reverse or tune:
  change `MAX_TOTAL_BYTES`. Tests: `ArchiveTotalSizeCapTest` (at the cap converts, one byte past is
  refused with the copy, unread members count, the cap is at least twice `MAX_BYTES`) and
  `LocalImportOutcomeTest.aZipThatUnpacksPastTheCapIsRefusedAndAddsNothing` (the real cap, padding
  in a member Kudos does not keep, so the test never holds it).
- **P3-2, a single failure as a fragment or raw system text.** Kudos's own refusals in
  `PickedDocumentReader` are now `DocumentImportRefusal` (an `IllegalArgumentException`, so
  existing catches hold) and read as they are. Every other exception reads as Foundation's
  sentence naming the file, which is what iOS's `localizedDescription` shows for a file it could
  not read: "The file “a.epub” couldn’t be opened because you don’t have permission to view it."
  (`SecurityException`), "… because there is no such file." (`FileNotFoundException`), or "The
  file “a.epub” couldn’t be opened." (anything else; "couldn’t be imported." for a non-Validation
  import error). A raw message such as "Permission Denial: …" is never shown. One failed file's
  message also names the file when its reason does not ("notes.docx: Not yet.", the line form of
  iOS's summary); a file the provider gave no name keeps the reason alone. The title stays iOS's
  "Couldn't Import This File". Tests: `ImportFailureTextTest`,
  `ExternalImportNoticesTest.oneFailedFileIsNamedOnceAndNeverShowsRawSystemText`.
- **P3-6, `localOutcome` doc.** It now says a website download (`importWebEpub`) gets one too, and
  that AO3 work downloads and `RemoteWorkSelection`'s rebuilt results do not.
- **P3-4, tests that pass with the privacy wiring broken.** The covered computation and the Read
  Now re-check moved out of `KudosApp` into `ExternalImportResultHost`, which `KudosApp` composes
  with `settings.privacy`, the gate's state, and lambdas that read the work and the gate at the
  tap. `ExternalImportResultSheetTest` now drives the host: Hide Mature on covers an Explicit work
  and Reveal goes to the gate with its id; off shows it; a revealed work reads; a reveal gone by
  the tap, or a work deleted by the tap, opens nothing (Read Now and the row). These would fail if
  the host passed `concealed = false` or dropped the re-check. Still untested: that `KudosApp`
  hands the host the real settings and gate (one line each), the `KudosApp` effect that calls
  `startPass`/`endPass` (the rule itself is tested in `ExternalFileImport`), and `MainActivity`
  calling `offersLaunchIntent`; a test of the composed `KudosApp` needs the whole container and
  was not worth its weight here. The `LocalImportOutcomeTest` cases the review listed
  (metadata-only work getting its file, converted duplicate from Recently Deleted) were not added.

Not verified here (no Android SDK): all of it compiles and passes only in CI. On a phone: two
"Open with" taps from Files in quick succession, and "Open with" while another Kudos window shows
a result sheet; that an ordinary file from Files, Downloads and Drive still opens; a permission
lapse giving the new sentence.

CI for fix round 1: run 51665688375 (`Android`, head da33da1e, the last code commit of the round):
**success**, both jobs, on attempt 2. Attempt 1's "Build and unit tests" job passed; its Kokoro
v1.0 variant job failed one test, `AO3ResultsParityComposeTest.fandomUsesTheSharedHeaderRowsAndPagerWithTheExistingBrowseRequest`
(Room "connection is closed" from a `WorkDao.observeAll` query after the test closed its
database; 5,606 tests, 1 failed). That test is not on the flaky list, but this package does not
touch it, it passed in the other job on the same commit, and the failure is the default-Room-pool
teardown race LESSONS describes (TEST-FLAKES-2), so the job was rerun once and passed. It should
probably join the flaky list. The log prints failures only, so per-test counts for the passing
attempt are not visible. This note's own commit is docs-only and starts no run.

## Fix round 2

The re-review (verdict FIX) found N1 to fix before landing and three P3s (N2, N4, N3). All four
are fixed.

- **N1, the own-provider guard read the encoded authority.** `ContentResolver` resolves
  `Uri.getAuthority()`, the decoded string, so `content://io%2Egithub%2Ecidy02%2Ekudos.fileprovider/…`
  or a `%40` user prefix passed `isKudosOwnProvider` and still opened Kudos's own FileProvider.
  The guard now reads `uri.authority`, then normalises it as before (text after the last `@`,
  before any `:`, trailing dots dropped, lower case) and refuses Kudos's prefix or any authority
  the package manager resolves to Kudos. An authority that does not decode cleanly is refused
  too: a broken or cut-short escape and bytes that are not UTF-8 (which decode to U+FFFD), a `%`
  left after decoding (`%252E`), or any character outside ASCII letters, digits and `. _ - @ :`.
  That only fails closed; no real provider's authority uses other characters. Tests
  (`ExternalImportRoutingTest`): `anEncodedAuthorityCannotHideKudosOwnProviders` (`%2E` and
  `%2e` for every dot, `%40` user prefixes, a mixed form with one dot or one letter encoded, upper
  case with encoding, and a trailing dot plain, encoded and after an encoded authority; each
  refused for VIEW, dropped from a SEND_MULTIPLE beside a good file, and never queued) and
  `anAuthorityThatDoesNotDecodeCleanlyIsRefused`; the existing own-provider and ordinary-provider
  cases still pass.
- **N2, a pass left open in another task blocked every import.** Fix round 1's process-wide pass
  is gone. Each window (`KudosApp` composition, one `MainActivity`) runs its own pass:
  `ExternalFileImport.take(window)` gives it what it may take, `release(window)` ends its pass when
  its own busy state clears, `join`/`leave` follow the composition, and `setStarted` records whether
  it is on screen. The guarantees from round 1 now rest on two rules:
  - The checking step (`prepareDocumentImports`) and the importing step (`importExternalFiles`)
    run inside `ExternalFileImport.exclusive`, one process-wide `Mutex` [round 3, review N6: now
    only the importer's call holds it]. No two passes check or
    import at once, the progress text is always the running one's, and a second import of the
    same file runs after the first and finds it (the importer's identity check), so it reads
    "Already in Your Library" and makes no second work.
  - A file already held by a started window's pass is on screen there, so it is not queued
    again, and if it is queued it is dropped when another window takes it (one confirmation).
    A file held by a window that is not started is kept in the queue (dedupe of the queue itself
    still holds), and the window the person is in takes and shows it. ~~Nothing is dropped for
    good.~~ [Round 3: not true on a device as built here, because the started flag never cleared
    on `ON_STOP` (review N5); see Fix round 3.]
  In-app picks are tagged with their window through the new `LocalImportWindow` composition
  local, which `KudosApp` provides around `MainScaffold`; Settings > Import and Library > Import
  Files pass it to `offer`, and only that window takes them, so they show where they were picked,
  whatever another window holds. A pick whose window went away (recreated or closed) goes to any
  window. A file from another app's intent goes to whichever started window is free.
  `changes` tells other windows when one starts, stops, lets go or leaves, so a waiting file is
  retried. A restored result sheet no longer needs to hold anything (`holdPass` is gone).
  Tests: `ExternalImportRoutingTest.aWindowRunsOnePassAtATimeAndAFileOnScreenIsNotTakenTwice`
  (round 1's rule, per window), `aPassLeftOpenInAHiddenWindowBlocksNoOtherWindow` (review
  scenarios 1 and 2: a pick in the launcher window and another app's file are both taken while
  the hidden window's sheet is open), `aFileReopenedWhileAHiddenWindowHoldsItIsKept` (scenario 3:
  kept, queued once, taken by the visible window; and dropped as a duplicate if the holding window
  is back on screen first), `aPickIsShownInTheWindowItWasPickedIn`,
  `windowsThatStartStopOrLetGoSignalAChange`, `noTwoWindowsCheckOrImportAtOnce` (the `Mutex`), and
  `LocalImportOutcomeTest.twoWindowsImportingTheSameFileMakeOneWork` (two concurrent imports of one
  EPUB through `exclusive`: one Imported, one Duplicate, one work).
  Decision: two windows may now each show a confirmation for the same file when the first is not
  on screen; the second import then reads "Already in Your Library". The alternative (the second
  window waits for the first to finish) is what the review found blocked. A `.kudosbackup` is
  handled the same way, so two hidden-and-visible windows can each show its restore sheet; the
  restore itself is outside `exclusive` (it was outside the pass's work before, too) and still asks
  before it changes anything. Reverse: hold the `Mutex` for the whole pass instead, which brings
  back the blocking.
  Not covered by a test: the `KudosApp` effect itself (it calls `setStarted`, `release` and `take`
  in that order, each tested above) and the two `LocalImportWindow.current` reads.
- **N3, directory entries inflated outside the cap.** `ArchiveWorkConverter.readMembers` no longer
  skips a directory entry before its data: it drains it through the same counted loop and never
  keeps it, so a "directory" carrying deflated data counts toward `MAX_TOTAL_BYTES` like any
  member. Test: `ArchiveTotalSizeCapTest.aDirectoryEntryWithDataCountsTowardTheCap` (5,000 bytes in
  `padding/` push a 500-byte chapter past a 5,499-byte cap and fit a 5,500-byte one; an ordinary
  empty directory entry costs nothing).
- **N4, a failed EPUB write showed raw system text.** Both write sites of the local import
  (`importLocalDocument`: a new work, and a work already in the Library given its file) now read
  `ImportFailureText.couldNotSave(displayName, cause)`: Foundation's `NSFileWriteOutOfSpaceError`
  sentence "The file “story.epub” couldn’t be saved because there isn’t enough space." when the
  cause chain says ENOSPC ("No space left on device"), else `NSFileWriteUnknownError`'s "The file
  “story.epub” couldn’t be saved." The store's message and its path are never shown. Which file
  iOS's Foundation names in its copy error was not checked on a device; the picked file's name is
  what the person recognises. Test: `LocalImportOutcomeTest.aFailedWriteNamesTheFileWithoutSystemTextOrAPath`
  (a store that fails with an ENOSPC message and internal path, and with a read-only error, for a
  new work and for a metadata-only work; nothing is added). Not changed: the same raw text can
  still reach other screens from `rebuildFromOriginal` and AO3 downloads (`persistDownloadedEpub`),
  which are outside this package; a follow-up should map them the same way.

Not verified here (no Android SDK): all of it compiles and passes only in CI. On a phone: open an
EPUB from Gmail, leave its result sheet open and press Home, then use Settings > Import and the
Library's Import Files from the launcher (each should show its confirmation at once); with that
sheet still open, open the same file again from Files (it should be confirmed and reported as
already in the Library); and fill the storage before an import to see the new sentence.

CI for fix round 2: run 51676899426 (`Android`, head 694fd3ad, the last code commit of the round):
**success**, both jobs, on attempt 2. Attempt 1 failed for reasons outside this package: the
"Build and unit tests" job could not resolve the Kotlin Compose Gradle plugin from the plugin
repositories (infrastructure, 27 s, nothing compiled), and the Kokoro v1.0 variant job failed one
test, `CoverArtBackupTest.aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`
(a 5-second timeout; 5,615 tests, 1 failed, 10 skipped), which is on the flaky list and in an area
this package does not touch. Both jobs were rerun once and passed. An earlier run (51673911210, head
e3ca1077) stopped at a test compile error of this round's own (`async` called outside the test's
coroutine scope), fixed in 694fd3ad. This note's own commit is docs-only and starts no run.

## Fix round 3

The round-3 review (FIX) found one P3 to fix before landing (N5) and one P3 that could follow
(N6). Both are fixed here.

- **N5, a stopped window stayed "started", so a file opened again while it held it was dropped.**
  Round 2 set the flag from a `LaunchedEffect` keyed on `currentStateAsState()`. Compose pauses a
  window's recomposer while its activity is stopped, so that effect never ran on `ON_STOP`, and
  `setStarted(false)` was dead code on a device. The new `TrackImportWindow(window)` composable
  (in `works/ExternalFileImport.kt`, called once by `KudosApp`) joins the window, adds a
  `LifecycleEventObserver` to `LocalLifecycleOwner`'s lifecycle and sets the flag from each
  event's target state (`ON_START` started, `ON_STOP`/`ON_DESTROY` not), and on dispose removes
  the observer, clears the flag and leaves. The intake effect no longer reads lifecycle state:
  `take` already refuses a window that is not started, and a start or stop changes `changes`,
  which the effect is keyed on. `setStarted` now ignores a window that has not joined or has left,
  so a late call never brings one back. Test: `ImportWindowLifecycleTest` builds real
  `ComponentActivity` windows whose content is `TrackImportWindow`, and moves them through their
  lifecycle with Robolectric (no test calls `setStarted` by hand).
  `aFileReopenedWhileAStoppedWindowHoldsItIsTakenByTheVisibleWindow`: window A takes the file; a
  second open while A is resumed is not queued; A is paused and stopped (state `CREATED`); the
  file opened again is queued and taken by the visible window B; A resumed counts as started again.
  `aStoppedWindowTakesNothingAndADestroyedOneLetsGo`: a stopped window takes nothing, takes the
  waiting file once started, and once destroyed with its pass held the file is queued again and
  taken by a new window.
  What can still be lost, now stated in the KDoc: everything queued or awaiting confirmation at
  process death (as before); and a file opened again while it is on screen in a started window
  (split screen, or a window behind a dialog) joins the pass shown there instead of being queued,
  so if the person cancels that confirmation the second open leaves nothing. That is the dedupe
  rule (one confirmation per file on screen), not a loss.
- **N6, the process-wide lock was held across provider reads.** `ExternalFileImport.exclusive`
  is now held only around `importLocalEpub` (the importer's identity check and its write).
  Preparation (`prepareDocumentImports`: query, open, peek) no longer takes it at all, and in
  `importExternalFiles` (now `internal`, with the read and the import passed in) each file is read
  with `readPickedDocument` outside the lock and then imported inside it. A provider that never
  answers therefore stops only its own window's pass. After a read returns, a window that went
  away meanwhile imports nothing (`ensureActive`). Two imports of the same file still give one
  work: both reads may run at once, but the imports run in turn and the second reads "Already in
  Your Library". Progress text is now kept per window (`reportProgress(window, text)`,
  `windowProgress`, cleared when the window leaves), and Library's Import Files reads its own
  window's (`progressFor`), so a pass stalled or waiting in another window neither shows there nor
  disables the button; outside a window the latest writer's text is shown, as before. This also
  covers the review's minor point: a window waiting on the lock to import now shows its own
  "Importing 1 of 1…". Tests (`LocalImportOutcomeTest`): `aStalledReadBlocksNoOtherWindowsImport`
  (a read that blocks its thread on a latch; another window's HTML import completes within the
  timeout, each window shows only its own progress, and the stalled import completes once the read
  returns), `twoWindowsImportingTheSameFileMakeOneWork` (now through `importExternalFiles`: one
  Imported, one Duplicate, one work), `eachWindowHasItsOwnProgressText`.
  Decision: no time bound on provider reads. A slow cloud download is legitimate, and with the
  lock gone a stall costs only that window's pass. Reverse: wrap the reads in a timeout.

Not verified here (no Android SDK): it compiles and passes only in CI. Robolectric runs the real
activity lifecycle and Compose's window recomposer, but not a real task stack. On a phone: open an
EPUB from Gmail (new task) and leave its confirmation up, press Home, and open the same file again
from Gmail or Files: Kudos should show its confirmation in the new window, and importing it in both
should give one work ("Already in Your Library" the second time). A stalled provider was not
reproduced on a device.

CI: run 51684127000 on b614684a passed both jobs ("Build and unit tests" and the Kokoro v1.0
variant) on attempt 2. This note's own commit is docs-only and starts no run.
