# Adversarial review: SHELL-13 (external import result sheet and file types, row A-058)

Branch `claude/android-parity-shell-13` at 966c4a73, diff `cabeab9f..HEAD` (16 files, +1256/-83). I reviewed it in a
detached review worktree and followed docs/ADVERSARIAL_REVIEW_TEMPLATE.md. I read the tree rather than the builder's
note (docs/android/parity-reviews/SHELL-13.md), tried to refute each claim, and grepped every caller of the shared
code that changed. iOS truth came from App/ContentView.swift, App/ExternalImportResultView.swift,
Services/ExternalFileImport.swift, Services/WorkImporter.swift (`importUserEPUB`), Settings/SettingsImportPage.swift
(`EPUBImportNoticeSummary`), Features/Privacy/MatureContent.swift and the `CFBundleDocumentTypes` build phase.
Nothing was built or run, because this machine has no Android SDK.

## Verdict: FIX

There is no blocker, and the core of the package is right. The outcome rules, the copy, the privacy row, the Read Now
gating and the restore confirmation all hold. One P2 should be fixed before the package joins the wave. It is a small
change, and the package's own intake rule ("content:/file: only") is where it belongs: Kudos reads any `file:` path
another app names with Kudos's own identity. The P3s can be follow-ups.

## Findings

### P2-1: A `file:` URI from any app is read with Kudos's own identity, including Kudos's private files
- `android/app/src/main/java/io/github/cidy02/kudos/works/ExternalFileImport.kt:90-97` (`extractUris` keeps
  `SCHEME_FILE`). Also `works/DocumentImportPreparation.kt:49,74` (`contentResolver.openInputStream(uri)`) and
  `android/app/src/main/AndroidManifest.xml:74` (the new `.kudosbackup` filter names `file`).
- Mechanism:
  - `ContentResolver.openInputStream` opens a `file:` URI as a plain `FileInputStream` under Kudos's uid.
  - `MainActivity` is exported. An explicit intent ignores the filters, and a malicious app only has to switch off
    its own StrictMode check to send a `file:` URI. So the scheme filter is the only gate, and it lets every `file:`
    path through, `/data/data/<kudos>/…` included.
  - Kudos has no storage permission. On API 26+ a legitimate `file:` URI from another app's shared storage would
    fail anyway (scoped storage), so the scheme gives real users almost nothing. Its practical reach is Kudos's own
    sandbox.
- Failure scenario:
  1. An installed app sends `ACTION_VIEW` for `file:///data/data/<kudos>/shared_prefs/reading-log.xml`, type
     `text/plain`, to `MainActivity`.
  2. Kudos reads the file. `sniffPrefix` sees ".xml" and printable text, so it calls it TEXT, which is convertible.
     Kudos then shows its download-date confirmation for "reading-log.xml".
  3. The user taps Import, thinking it is a file they opened. A private preferences file becomes a Library work, and
     its "original" is kept under `originals/`.
  4. From there it travels wherever works travel: backups, Sync Folder and Export EPUBs.
  5. The same route offers Kudos's own Replace undo copies (`SafetyCopies`) to the restore sheet. That sheet still
     asks before it changes anything, so the harm needs the user's tap, but the user is being asked about a file
     that someone else chose.
- iOS only takes `url.isFileURL` from the system's document hand-off, which copies the file into `Documents/Inbox`.
  Another app cannot name a path inside Kudos's container there.
- Fix: drop `SCHEME_FILE` from `LOCAL_SCHEMES` and `<data android:scheme="file" />` from the manifest. If `file:` must
  stay, refuse any path whose canonical form lies under `context.dataDir`, `filesDir`, `cacheDir`,
  `/data/data/<pkg>` or `/data/user/*/<pkg>`. For the same reason, also refuse `content:` URIs whose authority is
  one of Kudos's own (`.fileprovider`, `.safetycopies`). Their reach is small (works, originals, a bug-report
  screenshot, recovery copies), but Kudos reads them as itself too.
- This was already the case before the package (the base filtered no scheme at all). It is a finding here because
  SHELL-13 adds the scheme filter as its intake-safety rule, names `file:` in a new filter, and its note presents
  "content:/file: only" as the safe set. No test sends a `file:` URI.

### P3-1: Opening or sharing any ZIP now reaches a converter with no total cap on decompressed size
- `works/converters/ArchiveWorkConverter.kt:19-22,82-104` (unchanged). It is newly reachable through
  `AndroidManifest.xml:54-55,64-65`, which add `application/zip` and `application/x-zip-compressed` to VIEW and SEND.
- `readMembers` keeps up to 512 members of up to 8 MB each in memory. A file of at most 32 MB (the
  `PickedDocumentReader` bound) can still inflate to about 4 GB.
- Failure scenario:
  1. A ZIP of 512 highly compressible text members is shared from a chat app, and the user taps Import.
  2. `runCatching` catches the OutOfMemoryError on the import thread, but the heap is exhausted for the whole
     process.
  3. Any other allocation in that window, on the main thread too, can crash Kudos.
- Fix: cap the summed member bytes (for example at `MAX_BYTES` × a small factor) and stop reading at the cap.
- Severity is P3 because it needs a hostile file and a confirm tap. The code predates this package (READ-3).

### P3-2: A single file's failure can read as a fragment or as raw system text, without the file's name
- `app/KudosApp.kt:86,93` with `app/ExternalImportResult.kt:91-92` (`forPass` → `failure(single.message)`).
- When one file fails, the sheet's whole message is that file's reason, and the file name is dropped. For a
  non-Validation `AO3Error`, or an exception with no message, the reason is the lowercase fragment
  "couldn't be imported".
- A lapsed grant gives a raw `SecurityException` text instead, such as "Permission Denial: opening provider … uid …".
- Failure scenario: a provider read fails during import. The sheet says "Couldn't Import This File" over
  "couldn't be imported". The old dialog at least said "name: couldn't be imported".
- iOS uses `localizedDescription`, which is always a full sentence.
- Fix: give the fallback as a sentence ("Kudos couldn't import this file."), and map `SecurityException` and
  `IOException` to copy of Kudos's own.

### P3-3: "One pass at a time" and the queue's dedupe hold for one Activity instance, not for the app
- `AndroidManifest.xml:28-32` (MainActivity has standard `launchMode`, unchanged), `app/KudosApp.kt:208-210`,
  `works/ExternalFileImport.kt:44-51`, `MainActivity.kt:154-158`.
- With standard launch mode, "Open with" from Files, Drive or a browser usually creates a new `MainActivity` in the
  sender's task. `onNewIntent` fires only in the rare single-top case, although its comment and the `ExternalFileImport`
  kdoc say it is the "already running" path.
- Each instance has its own `importBusy`, `importNotice` and confirmation, while the queue and
  `ExternalFileImport.progress` are process-wide. Consequences:
  - Two instances can run passes at once. One pass's `reportProgress(null)` (`KudosApp.kt:98,225`) clears the
    other's progress text.
  - Two concurrent imports of the same EPUB can race `findImportedEpub` (not in a transaction on the EPUB path) and
    make two works.
  - The dedupe only spans the moment before `consume()`, which runs on the first composition. So a second tap is
    almost never caught by it, and is caught only by the importer's identity check ("Already in Your Library").
  - A file waiting in the queue, or in the confirmation, is lost without a message on process death, against
    Decision 6's "nothing is dropped". This was already true of the confirmation before the package.
- Severity is P3 because the outcomes are mild and partly predate the package. The note's claims should be scoped,
  and the `onNewIntent` comment corrected.

### P3-4: The tests would pass with the privacy wiring and the queue broken
- `app/ExternalImportResultSheetTest.kt:46-57` passes `concealed` in directly. Nothing tests:
  - how `KudosApp` computes it (`KudosApp.kt:301-317`);
  - the Read Now re-check at the tap;
  - that the reveal goes through `container.privacyGate`;
  - the `importBusy` queueing;
  - `offersLaunchIntent` as `MainActivity` actually calls it.
- If `KudosApp` passed `concealed = false`, or dropped the tap re-check, every test would still pass.
- `ExternalImportRoutingTest` re-implements aapt's parsing of the manifest. That is reasonable, but it never matches
  a `file:` URI, so it cannot see P2-1.
- `LocalImportOutcomeTest` has no case for a metadata-only work that gets its file (Restored with
  `writtenDigest != null` and not deleted), and none for a converted duplicate that was in Recently Deleted.
- Fix: one Robolectric test of the composed `KudosApp` import slice, or extract the `onRead` guard and the busy rule
  into functions that can be tested.

### P3-5: The unrated AO3 rule is applied on the sheet only, ahead of the open owner decision (disclosed)
- `app/ExternalImportResult.kt:173-177`. Builder Decision 5.
- On the sheet, an AO3-backed work with a blank rating is "Hidden mature work" and needs a reveal, which can prompt
  for biometrics. The Android Library (`LibraryPrivacy.visibility`) shows the same work openly.
- This fails closed, so nothing leaks. But it is inconsistent with the rest of Android, and it settles one surface of
  the owner question about unrated works. It should stay listed as the owner's call.
- Decision 4 (the row is covered in Blur mode too, where iOS draws a blurred `SensitiveWorkRow`) is also stricter
  than iOS. It is acceptable.

### P3-6: The `localOutcome` documentation is wrong for website downloads
- `works/WorkImporter.kt:36` says `localOutcome` is null for AO3 downloads.
- `importWebEpub` (line 241) goes through `importLocalEpub`, so it does get an outcome. Nothing reads it there today.
  A future caller that trusts the doc would misreport.
- Fix: correct the comment.

## Checked and holds

- **The restore never runs without the user's confirm.** A backup goes to `BackupScreen(importOnly = true)`.
  `prepareImport` only copies it and reads the manifest. Nothing changes until the user picks Merge or Replace in
  `ImportBackupDialog`, and Replace writes an undo copy first.
- **A ZIP that only looks like a backup goes nowhere.** It needs a parseable manifest (`isBackupManifest`) and then
  `BackupImporter.openV2Zip`'s own validation. `ArchiveWorkConverter` refuses to unpack a backup as a book.
- **Web and AO3 links never reach the importer.** No filter has the BROWSABLE category or an http(s) scheme.
  Filters that give a type but no scheme match only `content:` and `file:`. `extractUris` drops everything else. The
  routing test checks this against the real manifest with the platform `IntentFilter`.
- **SEND does not claim text shares.** It leaves out `text/plain` and `text/html`. The bare octet-stream filter is
  limited to `.kudosbackup` paths, and there is no `*/*`.
- **The VIEW types match iOS's claims.** `text/plain` makes Kudos an "Open with" choice for plain-text files, as
  iOS's `public.plain-text` Alternate claim does.
- **No double handling.**
  - Rotation and UI changes do not recreate the Activity (`configChanges`).
  - A theme `recreate()` or a process restore has a `savedInstanceState`.
  - A Recents relaunch carries `FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY`.
  - None of these offers the launch intent again.
- **The queue cannot wedge.** `preparingImports` and `runningImport` are cleared in `finally`. The sheet's
  `importNotice` is set only when no confirmation or restore is pending, so `importBusy` always has something on
  screen to end it.
- **Nothing large runs on the main thread.** Preparation and import run on `Dispatchers.IO`. Converted documents are
  bounded at 32 MB, and backups stream to the cache within the backup bound.
- **The HTML converter is safe.** It cleans with `Safelist.relaxed` and makes no network request.
- **The privacy row holds.**
  - While covered, it draws "Hidden mature work" and a Reveal capsule only: no title, fandom, author or cover.
  - TalkBack hears the same text plus the "reveal" action.
  - The notice holds no title, so the saved instance state never names a work.
  - Before settings load, the default (Hide Mature on) covers.
  - After process death, the reveals are gone and the restored sheet covers again.
  - A reveal goes through `PrivacyGate`, so "Require biometric to reveal" applies, and `hasActiveReveals` turns the
    Recents-thumbnail cover on.
- **Read Now never opens a covered or deleted work.** It is offered only when the work exists, is not deleted and is
  not covered, and `KudosApp` checks all three again at the tap. A deleted work gets no row.
- **The outcomes match iOS.** They follow `importUserEPUB`: new is Imported; a file written again or a work revived
  from Recently Deleted is Restored; otherwise Duplicate. Converted duplicates say "updated its original file". The
  multi-file copy matches `EPUBImportNoticeSummary` word for word, including the conversion sentence and its sorting.
- **No caller of `WorkImportResult.Success` changed behavior.** The new parameters are defaulted, and no caller
  relies on the class's equality. `RemoteWorkSelection` rebuilds it without an outcome, which is fine for AO3 works.
  `DocumentImportPreparation.failures` is kept as a computed property for existing readers.
- **Settings and Library picks share the queue.** They now get the result sheet with Read Now instead of iOS's
  summary alert (Decision 7, disclosed).
- **The invariants hold.** Re-acquiring revives (DATA invariants) still holds on both the EPUB and the converted
  path.

## Caveats (not checked empirically)

- Whether real providers (Files by Google, AOSP Files, Drive, mail apps) report `application/octet-stream` and a path
  ending in `.kudosbackup`. Many send no type at all, and then the by-name filter never matches.
- Whether the `file` scheme with `host="*"` matches a `file:///` URI's empty host. If it does not, half of that filter
  is dead (which is harmless, and moot after P2-1's fix).
- The order and animation of the sheet, the confirmation and other root dialogs (What's New, Sync onboarding)
  appearing together. iOS also hides the result sheet while a reader cover is up; Android does not.
- Compose pausing a stopped Activity's recomposer (relied on above for which instance consumes the queue) is
  framework behavior that I reasoned about and did not run.
- CI success for fafb99af is the builder's claim. I did not see the run for the final commit, 966c4a73.


---

# Adversarial re-review: SHELL-13 fix round 1 (external import result sheet and file types, row A-058)

Branch `claude/android-parity-shell-13` at 9bf36f97. Fix diff `966c4a73..HEAD` (18 files, +782/-93), re-checked
against the whole package `cabeab9f..HEAD` where the fixes touch it. I reviewed it in a detached review worktree and
followed docs/ADVERSARIAL_REVIEW_TEMPLATE.md. I read the tree, not the builder's "Fix round 1" section in
docs/android/parity-reviews/SHELL-13.md, and grepped every caller of each changed signature. Platform behaviour
(`android.net.Uri`, `ContentResolver`, `FileProvider`, `ZipInputStream`, Compose lifecycle) is from my reading of
AOSP and AndroidX semantics. Nothing was built or run, because this machine has no Android SDK.

## Verdict: FIX

The round is mostly sound. `file:` is gone from intake and from the manifest. The archive cap is counted on the
inflated stream. Raw exception text no longer reaches the sheet from the paths the review named. The privacy host
is a faithful extraction, and it is now tested.

One small change is still needed before landing. The own-provider guard compares the percent-encoded authority,
but `ContentResolver` resolves the decoded one. So `content://io%2Egithub%2Ecidy02%2Ekudos.fileprovider/...` still
makes Kudos read its own provider, and the package's intake rule and its new tests say otherwise. The fix is one
line. The other findings are P3s and can be follow-ups.

## Round-1 findings

| Finding | Status | Note |
|---|---|---|
| P2-1 `file:` read as Kudos | **FIXED** (the `file:` route); own-provider guard **NOT FIXED** for encoded authorities | `file:` is refused at `ExternalFileImport.kt:166-168` and dropped from the backup filter (`AndroidManifest.xml:73-83`). The guard is bypassable: N1. |
| P3-1 no ZIP total cap | **FIXED** | Every inflated byte of a non-directory member is counted before it is stored or thrown away. Directory entries are not counted (N3, CPU only). |
| P3-2 fragment or raw system text | **FIXED** for the named paths | Disk-write failures still carry raw `IOException` text through `AO3Error.Validation` (N4). |
| P3-3 per-instance pass | **FIXED** as specified | It now over-blocks: see N2. The builder disclosed part of N2. |
| P3-4 tests miss privacy wiring | **FIXED** (host level) | `KudosApp`'s three lines into the host and its pass effect are still untested (disclosed). |
| P3-5 unrated AO3 rule | Unchanged; still the owner's call | Decision 5. |
| P3-6 `localOutcome` doc | **FIXED** | `WorkImporter.kt:36-40`. |

## New findings

### N1 (P3, but fix before landing): the own-provider guard compares the encoded authority, while `ContentResolver` opens the decoded one
- `android/app/src/main/java/io/github/cidy02/kudos/works/ExternalFileImport.kt:178` (`uri.encodedAuthority?…`).
  Also `:181-185`.
- Mechanism:
  - `Uri.getEncodedAuthority()` returns the raw text, for example `io%2Egithub%2Ecidy02%2Ekudos.fileprovider`. That
    does not start with the package name, and `resolveContentProvider` finds no such authority, so
    `isKudosOwnProvider` returns false and the URI is queued.
  - `ContentResolver.openInputStream` (and the `query` calls in `displayNameFor`, `sizeFor` and `lastModifiedFor`)
    resolves the provider with `uri.getAuthority()`. That is the decoded `io.github.cidy02.kudos.fileprovider`, so
    Kudos's own non-exported FileProvider answers. Kudos is calling itself, so no grant is needed.
  - `%40` works the same way: the encoded text has no `@`, so nothing is stripped. `ContentResolver` decodes it to
    `0@…` and strips the user prefix itself.
  - The same bypass reaches `.safetycopies`, whose `MANAGE_DOCUMENTS` permission does not apply to a call from the
    same uid.
- Failure scenario:
  1. An installed app sends an explicit `ACTION_VIEW` to `MainActivity` with type `text/plain` and the data
     `content://io%2Egithub%2Ecidy02%2Ekudos.fileprovider/recovery-copy/Recovered%20text.txt`. That is a fixed name,
     written by `writing/WritingTextEditorScreen.kt:600-601`.
  2. Kudos reads its own recovery copy of the user's writing and shows the download-date confirmation for
     "Recovered text.txt". One tap makes it a Library work, and from there it reaches backups, Sync Folder and
     exports.
  3. In the same way, `works/<id>.epub` and `originals/…` can be re-offered, and a guessable
     `Kudos-before-replace-<yyyy-MM-dd-HHmmss>.kudosbackup` reaches the restore sheet. That sheet still asks before
     it changes anything.
- The reach is the FileProvider roots and the undo copies, which the round-1 review called small. Nothing leaves
  Kudos without the user's tap, so this is P3. But it makes the round's stated guarantee ("never Kudos's own
  providers") false, and the new test `kudosNeverImportsFromItsOwnProvidersThroughAnIntent` cannot see it, because
  it sends no encoded authority.
- Fix: derive the authority from `uri.authority` (decoded), because that is the string `ContentResolver` uses, then
  strip after the last `@` and lowercase it. Alternatively, refuse any URI whose encoded and decoded authorities
  differ. Add `%2E` and `%40` cases to the test.
- Checked and holds:
  - Upper case, a trailing dot, a port, a user prefix, an opaque `content:x` and a missing authority all fail
    closed. A non-Kudos authority that differs only in case does not resolve to Kudos anyway, because provider
    lookup is case-sensitive.
  - An upper-case scheme (`CONTENT:`/`FILE:`) is not opened as a file, because `ContentResolver`'s scheme compare is
    case-sensitive.

### N2 (P3): a sheet or confirmation left open in a background task now blocks every import in the process
- `app/KudosApp.kt:214-237` (`importBusy` → `holdPass`, and `startPass` only while STARTED), with
  `works/ExternalFileImport.kt:51,73-93`.
- Mechanism:
  - The process-wide pass is held for the whole of `importBusy`: preparing, the confirmation, importing, the restore
    sheet and the result sheet until it is closed.
  - A stopped instance keeps holding it, and nothing ends it until that instance's sheet is closed or the instance
    is destroyed.
  - The started instance gets `null` from `startPass` and shows nothing.
  - Before the fix, each instance ran its own pass.
- Failure scenarios:
  1. The user opens an EPUB from Gmail. A `MainActivity` starts in Gmail's task and shows the result sheet, and the
     user presses Home without tapping Done. Later, in Kudos opened from the launcher, they use Settings > Import or
     the Library's Import Files. Nothing happens: no confirmation and no message. The pick waits until they find the
     Gmail task and close the sheet, or until that task is removed. Then the confirmation appears at once in the
     launcher window, unprompted.
  2. The same happens when the hidden instance shows a download-date confirmation instead of a result.
  3. If the file opened meanwhile is the same URI as the held pass's file (Files hands back a stable document URI),
     `offer` drops it outright (`inPass`, line 51). It is never imported or reported, even after the hidden pass
     ends. The comment says it "may be opened again" only once the pass has ended.
- The builder disclosed the "Open with" form of scenario 1 ("Known limit"). It did not disclose the Settings and
  Library picks in the main window, the confirmation case, or the permanent drop in scenario 3.
- No deadlock found:
  - Back on the sheet calls `onDone`, and back on the confirmation calls `onCancel`.
  - The backup dialog's dismiss calls `onIncomingHandled`.
  - A destroyed instance frees the pass in `onDispose`.
  - A recreate frees the old owner, and the new one re-holds on the `anyPassRunning` key.
  - Process death resets everything.
- Fix (any one):
  - Hold the process-wide pass only while preparing and importing (the stages where two passes really collide).
  - Or let a started instance take over a pass whose owner is not started and is showing only a result.
  - At least, give the waiting instance a visible "waiting for another Kudos window" state, and queue rather than
    drop a URI re-offered during a held pass.

### N3 (P3, minor): directory entries inflate outside the cap
- `works/converters/ArchiveWorkConverter.kt:117-118`.
- Mechanism: a member whose name ends in `/` is skipped before its data is read. The next `nextEntry()` calls
  `closeEntry()`, which inflates the rest uncounted.
- Memory stays bounded, because `closeEntry` uses a fixed buffer. CPU does not: a crafted ZIP of up to 32 MB with
  deflated "directory" members can keep the import thread inflating for tens of seconds to minutes behind
  "Importing…".
- The note's "skipped members count too" is true for files only.
- Fix: drain directory entries through the same counted loop.

### N4 (P3): a failed EPUB write still shows raw system text
- `files/WorkFileStore.kt:55` (`FileWriteResult.Failure(error.message …)`) → `works/WorkImporter.kt:386-389,431`
  (`AO3Error.Validation(write.message)`) → `app/KudosApp.kt:86-88`, which shows any `Validation` message verbatim.
- Failure scenario:
  1. The user opens an EPUB with storage full.
  2. The sheet reads "story.epub: /data/user/0/io.github.cidy02.kudos/files/works/…: open failed: ENOSPC (No space
     left on device)". That is raw text and an internal path, the class of string P3-2 meant to remove.
- The converted path is safe: `saveConvertedImport` maps failures to "Could not save the imported work.".
- This predates the package, but the round's note says a raw message "is never shown".
- Fix: map `FileWriteResult.Failure` to Kudos copy at those two lines, or have `WorkFileStore` give its own copy.

## Checked and holds

- **Intake (P2-1), apart from N1:**
  - VIEW reads only `data`, SEND only `EXTRA_STREAM`, and SEND_MULTIPLE only the `EXTRA_STREAM` list. ClipData is
    never read.
  - Every route, `.kudosbackup` to the restore sheet included, goes through the same `extractUris` filter.
  - A third-party provider that proxies a file of its own opens it with its own identity. That is acceptable: it
    cannot reach Kudos's sandbox.
  - The unfiltered `offer(uris)` has two callers, `settings/SettingsPages2.kt:227` and
    `library/LibraryScreen.kt:540`. Both are `OpenMultipleDocuments` results that the person picks in the system
    picker. No exported entry point reaches them.
  - Picking an undo copy from Kudos's own Documents root there is the intended restore route.
- **`resolveContentProvider(String, Int)`:**
  - It exists on API 26+. It is deprecated on 33+ but still works, and it is wrapped in `runCatching`.
  - Under package visibility it returns null for other apps, so they are accepted, as intended.
  - It is skipped for Kudos-prefixed authorities. It is one binder call per URI on the main thread in
    `onCreate`/`onNewIntent`.
- **Callers of changed signatures:**
  - `offer(context, intent)` is called at `MainActivity.kt:61,162`.
  - `startPass`, `endPass` and `holdPass` are called only from `KudosApp.kt:225-237`.
  - `ArchiveWorkConverter.convert` is called at `WorkImporter.kt:310,589`, and both catch `TooLargeException`. The
    test callers use the default cap.
  - `DocumentImportRefusal` extends `IllegalArgumentException`, so existing catches still hold.
  - `consume()` now has test callers only.
- **Pass state (P3-3):**
  - All mutations of `passOwner`, `inPass` and `_pending` are under one lock.
  - The effect cannot release its own fresh pass, because `startPass` and `preparingImports = true` run without a
    suspension between them.
  - There is no effect loop: `endPass` flips `passRunning` once, and the next run is a no-op.
  - Two started windows in split screen race only through `startPass`, and one wins.
  - With one pass at a time, one pass's `reportProgress(null)` can no longer clear another's progress text.
- **Archive cap (P3-1):**
  - The count is on `ZipInputStream.read` output, so a lying local header cannot under-count. It is caught as
    `ZipException` and returns null.
  - Only the manifest, `.epub` and readable members are kept. Members over 8 MB are skipped as before, and the
    backup check and nested-EPUB rule are unchanged.
  - Kept bytes are at most 64 MiB plus one transient member copy.
- **Failure text (P3-2):**
  - `forError` never surfaces `SecurityException`, `FileNotFoundException`, `ZipException` or generic messages.
  - `theFile` strips a provider path such as `primary:Download/b.txt`.
  - One failed file is named once.
  - The multi-file summary repeats the name ("a.epub: The file “a.epub” couldn’t be opened."), as iOS's summary does
    with `localizedDescription`.
- **ExternalImportResultHost:**
  - `concealed` is computed exactly as before, and Reveal still goes to `privacyGate.reveal` with the work's id.
  - Read Now re-reads the work (the `noticeWork` delegate is read at call time) and the gate's live state at the
    tap, through `readNowTarget`. That checks the same id, not deleted and not covered.
  - Privacy is no looser than before.

## Caveats (not checked empirically)

- N1 rests on `Uri.getAuthority()` decoding percent escapes and `ContentResolver` resolving the decoded authority
  (AOSP `ContentResolver.acquireUnstableProvider`). Both are long-standing behaviour, but I did not run it. A
  Robolectric test with `%2E` would show the guard's half. A device would show the open.
- Heap: 64 MiB of highly compressible text (a very small ZIP) passes the cap. The members, the decoded strings, the
  converted chapters and the EPUB built from them may still approach a default (non-`largeHeap`) heap, and an
  `OutOfMemoryError` past `readMembers` is not caught by `KudosApp`'s `catch (Exception)`. This is PLAUSIBLE, not
  shown. Converting a 64 MiB text ZIP on a 256 MB-heap device would settle it.
- A SEND_MULTIPLE of many thousands of URIs costs one binder lookup each on the main thread. That is a hostile-app
  ANR at worst, not measured.
- Compose's lifecycle and composition-disposal ordering on `recreate()`, and which window a sender's "Open with"
  creates, are reasoned from AndroidX, not run.
- CI for 9bf36f97 is the builder's claim (run 51665688375 on da33da1e). I did not see the run.


---

# Adversarial re-review: SHELL-13 fix round 2 (external import result sheet and file types, row A-058)

Branch `claude/android-parity-shell-13` at 2931fa3a. Round-2 fix diff `9bf36f97..HEAD` (12 files, +598/-127),
re-checked against the whole package `cabeab9f..HEAD` where the fixes touch it. I reviewed it in a detached review
worktree and followed docs/ADVERSARIAL_REVIEW_TEMPLATE.md. The "Fix round 2" section of
docs/android/parity-reviews/SHELL-13.md is the builder's claim. I read the tree, not that section, and grepped every
caller of each changed signature. Platform behaviour (`android.net.Uri`, `ContentResolver`, the package manager,
Compose's window recomposer, kotlinx `Mutex`) comes from my reading of AOSP and AndroidX. Nothing was built or run,
because this machine has no Android SDK.

## Verdict: FIX (one small change)

N1, N3 and N4 are fixed, and I found no new damage in them. N2 is fixed for the two scenarios that mattered most.
A pick in Settings > Import or the Library's Import Files, and another app's file, are no longer blocked by a sheet
left open in another task. That is because `take` now looks only at the taking window's own state.

One small change is needed: N5. The third N2 scenario, the same file opened again while a hidden window holds it,
is not fixed on a device. The window's `started` flag is only ever written from a `LaunchedEffect` keyed on
recomposed lifecycle state. Compose does not recompose a stopped activity, so a window that goes into the
background stays marked as started, and its files are still dropped when they are opened again. The tests drive
`setStarted(false)` by hand, so they cannot see this. The note's "Nothing is dropped for good", and its phone check
for that scenario, are therefore not true as built. The fix is a lifecycle observer of a few lines.

N6 is a P3 that can be a follow-up, or be fixed in the same change. The new process-wide `Mutex` is held across
third-party provider reads, so one stalled provider can stop every import in the process. Closing that window no
longer ends the block, as it did in round 1.

## Round-2 findings

| Finding | Status | Note |
|---|---|---|
| N1 own-provider guard read the encoded authority | **FIXED** | It reads `uri.authority`, the string `ContentResolver` resolves, refuses anything that is not clean ASCII, then normalises it. Details below. |
| N2 a hidden pass blocked every import | **FIXED** for scenarios 1 and 2; **NOT FIXED** on a device for scenario 3 | Scenario 3 is the same URI opened again while a hidden window holds it. See N5. |
| N3 directory entries inflated outside the cap | **FIXED** | `ArchiveWorkConverter.kt:122-135`: a directory entry is drained through the counted loop and never kept. |
| N4 a failed EPUB write showed raw system text | **FIXED** | `WorkImporter.kt:389,433` → `ImportFailureText.couldNotSave`. |

## New findings

### N5 (P3, fix before landing): a stopped window is never marked as not started, so a file opened again while a hidden window holds it is still dropped
- Location: `android/app/src/main/java/io/github/cidy02/kudos/app/KudosApp.kt:221-234`, with
  `works/ExternalFileImport.kt:105,111-113,154`.
- Mechanism:
  - `started` is read from `currentStateAsState()` during composition. It reaches `ExternalFileImport` only through
    `intake.setStarted(passOwner, started)` inside a `LaunchedEffect` keyed on it (line 234). So the flag changes
    only when this composition recomposes.
  - The window recomposer that `ComponentActivity.setContent` installs (AndroidX
    `createLifecycleAwareWindowRecomposer`) pauses its frame clock on `ON_STOP` and resumes it on `ON_START`.
  - The `CREATED` state is collected after `ON_STOP` has been dispatched. The recomposition it would cause waits for
    a frame, and the paused clock gives none. The relaunched effect, and with it `setStarted(false)`, therefore
    never runs while the window is stopped.
  - The window comes back at `ON_START` still reading `started = true`, so no change is recorded then either.
  - The result: every window that has been on screen stays `started = true` in `ExternalFileImport` until it leaves.
    `setStarted(false)` is dead code on a device.
  - `shownElsewhere` (line 111-113) then treats any live window that holds a URI as "on screen there". `offer`
    (line 105) does not queue that URI, and `take` (line 154) drops it.
- Failure scenario (the round-1 N2 scenario 3, which the note says is fixed):
  1. A sender opens X with `FLAG_ACTIVITY_NEW_TASK`, so a new `MainActivity` (N1) starts on top of Kudos's own task.
     N1 shows the download-date confirmation for X.
  2. The user presses Home, then opens X again from the same app. A second instance, N2, starts on top of N1.
  3. `offer(X)` in N2's `onCreate` finds N1 still marked as started and holding X, so X is not queued. N2 shows the
     Library and nothing else, with no message.
  4. If N1's confirmation is later cancelled, or N1 is destroyed, the second open has left no trace.
  5. The same happens for a re-pick in Settings > Import of a URI that another hidden window holds.
- Impact: the same as round 1's behaviour for this case, so nothing regressed. But the fix claimed for it did not
  happen. The note's guarantee ("A file held by a window that is not started is kept in the queue… Nothing is
  dropped for good"), the KDoc at `ExternalFileImport.kt:41-42,89-92`, and the phone check in the note are not true
  on a device.
- Why the tests miss it: `aFileReopenedWhileAHiddenWindowHoldsItIsKept` and
  `aPassLeftOpenInAHiddenWindowBlocksNoOtherWindow` call `setStarted(gmail, false)` directly. The composed path that
  should make that call is the one that is untested (the note says so).
- Scenarios 1 and 2 are not affected: `take` gates only on the taking window's own `started` and `claims`, and a
  stopped window cannot run its effect to take anything.
- Fix:
  - Drive `setStarted` from the lifecycle itself, not from recomposition. For example, use a
    `DisposableEffect(lifecycleOwner, passOwner)` that adds a `LifecycleEventObserver`, calls
    `setStarted(passOwner, owner.lifecycle.currentState.isAtLeast(STARTED))` on every event, and removes the
    observer in `onDispose`. `LifecycleStartEffect` would also work. The repo already uses `LifecycleEventObserver`
    this way in `account/WritingDraftsScreen.kt:212`.
  - The effect can keep reading `started` to decide whether to `take`.
  - Add a Robolectric `ActivityScenario` test that moves the activity to `CREATED` and checks that a re-offered held
    URI is queued. That test runs the real recomposer.

### N6 (P3): the process-wide `exclusive` lock is held across third-party provider reads, so one stalled provider stops every import until the process dies
- Location: `app/KudosApp.kt:246-255` (preparation inside `exclusive`) and `app/KudosApp.kt:310-312` (import inside
  `exclusive`), with `works/DocumentImportPreparation.kt:46-58,74-77` and `works/ExternalFileImport.kt:180`.
- Mechanism:
  - `prepareDocumentImports` and `importExternalFiles` call `ContentResolver.query` and `openInputStream`, and read
    the stream, inside `withContext(Dispatchers.IO)` with no timeout.
  - A provider can block in `openFile`, or hand back a pipe it never writes to. The binder call or the read then
    blocks for as long as the provider likes.
  - Cancelling the window's coroutine does not interrupt a blocking read. `withContext` waits for its block, so
    `withLock` never reaches its unlock.
  - In round 1, the window's `onDispose` → `endPass` freed the process-wide pass even while its I/O thread was
    stuck. In round 2, `leave` frees the claims but not the `Mutex`.
- Failure scenario:
  1. An installed app (or a cloud provider that stalls mid-download) sends Kudos a URI whose read never returns. The
     window in that app's task holds `exclusive` at "Checking 1 of 1…".
  2. The user swipes that task away. Then, in Kudos from the launcher, they use Settings > Import or open another
     file.
  3. Each new pass sets `preparingImports` and waits on the lock. Nothing is shown except the stuck window's
     "Checking 1 of 1…" on the Library's Import Files button, because the progress text is process-wide. No import
     works until the process is killed.
- The lock is not needed for preparation's correctness. Preparation only reads, and the lock there only keeps the
  progress text single. Duplicate safety needs the lock only around `importLocalEpub`, which is the importer's
  identity check and write.
- Fix (any one):
  - Take preparation out of `exclusive`, for example with per-window progress or "last writer wins" progress.
  - In `importExternalFiles`, call `readPickedDocument` outside the lock, and hold the lock only for
    `importLocalEpub`.
  - At least, put a time bound on the provider reads.
  - Any of these keeps a stalled provider from affecting other windows.
- Minor, same area: while a window waits on the lock, it shows nothing of its own. A pick in Settings > Import gives
  no feedback until the other window's step ends.

## Checked and holds

- **N1 (the guard):**
  - `isKudosOwnProvider` (`ExternalFileImport.kt:260-271`) now reads `Uri.getAuthority()`. That is the same method,
    on the same immutable `Uri` object, that `ContentResolver.acquireUnstableProvider` uses. So even a `Uri`
    unparcelled with mismatched encoded and decoded parts is judged by the string that is actually resolved.
  - No intake path re-parses the URI from `toString()`. The queue, `PendingDocumentImport` and `BackupScreen`'s
    `incomingUri` all keep the `Uri` object.
  - `Uri.decode` does not throw. A broken escape or bytes that are not UTF-8 become U+FFFD, which fails the
    ASCII-only character check and is refused. `%252E` leaves a `%`, which is refused.
  - IDN and Unicode lookalikes are refused.
  - The `;` that separates multi-authority declarations is refused. The package manager registers each authority
    separately, so a URI never legitimately carries `;`.
  - `[`/`]` (IPv6), a space and `/` are all refused.
  - Then come the userinfo strip (last `@`, as in `ContentProvider.getAuthorityWithoutUserId`), the port strip and
    the trailing-dot trim, then lower case.
  - Upper case: the guard lowercases and refuses Kudos's prefix. That only fails closed, because provider lookup is
    case-sensitive.
  - A port (`…fileprovider:80`) is refused by the prefix check. `ContentResolver` would not resolve it anyway.
  - Several `@`s: both sides use the last one.
  - Kudos declares `${applicationId}.fileprovider`, `.safetycopies` and `.androidx-startup`
    (`AndroidManifest.xml:86-110`). All are lower case and start with the application id, debug suffix included, so
    `context.packageName` covers them. Lowercasing before `resolveContentProvider` only matters for a Kudos-owned
    authority with upper-case letters and no package prefix, and there is none.
- **N1 (legitimate providers still accepted):**
  - Every real authority I checked is ASCII letters, digits and dots, sometimes `_`, so it passes the character
    check. That covers Downloads, external storage, Drive (`com.google.android.apps.docs.storage`), Files by Google,
    Samsung My Files and Samsung Email (mixed case is allowed), Dropbox, OneDrive, Gmail, Telegram, WhatsApp,
    MediaStore `media`, and work-profile `10@…`.
  - A mixed-case third-party authority makes the package-manager fallback return null, which means "not Kudos", as
    intended.
  - Paths and queries are not checked (`msf%3A42` and `acc%3D1%3Bdoc%3D2` pass, as tested).
- **N2 (the mechanics):**
  - **Lock and dialogs:** the confirmation, the restore sheet and the result sheet are all shown after `exclusive`
    returns. No lock is held while the user decides.
  - **Re-entry:** `exclusive` is not re-entered. Its two call sites are `KudosApp.kt:246,310` only, and
    `importExternalFiles` does not call back into it.
  - **Lock order:** it is `exclusive` → `PersistenceGate` (import writes), and nothing takes them the other way
    round, so there is no cycle with a restore in another window. The gate is held only while a restore applies,
    not while its sheet waits.
  - **Thread safety:** every read and write of `queue`, `windows`, `_pending` and `_changes` is under `lock`, and
    `shownElsewhere` is called only from synchronized callers.
  - **Effect loops:** `setStarted` and `release` signal only on a real change, so the effect cannot loop.
  - **The `take` → `preparingImports` gap:** `take` and `preparingImports = true` run with no suspension between
    them. The effect cannot run again until a recomposition, and that recomposition already sees `importBusy`.
  - **Picks:** a pick is reserved to its window, a pick of an already queued intent file moves to the picking
    window, and a pick whose window has left goes to any window.
  - **`LocalImportWindow`:** `rememberLauncherForActivityResult` keeps the latest callback, and after a recreate or
    process death the result is delivered to the new composition's launcher, so it carries the new window. Outside
    `KudosApp` (the tests), `LocalImportWindow` is null and the file goes to any window. Every production
    `LibraryScreen` (`AppNavHost.kt:281,651`) and `SettingsImportPage` (`SettingsScreen.kt:126`) sits inside the
    provider at `KudosApp.kt:429`, and dialogs and sheets pass composition locals on. No other activity hosts them.
  - **Process death:** the queue is lost, as before and as disclosed. The result sheet still comes back, and it no
    longer needs to hold anything.
  - **Duplicates:** two windows importing the same file in turn hit the importer's identity check, for EPUB at
    `WorkImporter.kt:370-421` and for converted files in `saveConvertedImport`, so the second reads Duplicate.
- **N3:** a real directory entry is stored with size 0, so it reads -1 at once and costs nothing.
  `!entry.isDirectory` keeps a name such as `x.epub/` from being kept. `MAX_MEMBERS` counts directory entries as
  before.
- **N4:**
  - `FileWriteResult.Failure.cause` already existed, and `WorkFileStore.kt:55` sets it.
  - `isOutOfSpace` is null-safe, guards against cycles and stops after 8 steps. It matches both `IOException`'s
    "write failed: ENOSPC …" and NIO's "…: No space left on device".
  - The copy matches Foundation's two sentences. `theFile` strips any path from the display name.
  - The converted path still reads "Could not save the imported work.".
  - The remaining `write.message` sites (`WorkImporter.kt:604,636`: rebuild from the original, and AO3 downloads)
    are outside the import sheet, as the note says.
- **Callers of changed signatures:**
  - `offer(uris, window = null)`: `LibraryScreen.kt:542`, `SettingsPages2.kt:229`, the tests, and
    `offer(context, intent)` from `MainActivity.kt:61,162`.
  - `join`, `leave`, `setStarted`, `release` and `take`: only `KudosApp.kt:225-239` and the tests.
  - `passRunning`, `startPass`, `endPass` and `holdPass` are gone, and nothing refers to them.
  - `consume()`: tests only.
  - `couldNotSave`: the two `WorkImporter` sites.

## Caveats (not checked empirically)

- N5 rests on AndroidX Compose UI's `createLifecycleAwareWindowRecomposer` pausing its `PausableMonotonicFrameClock`
  on `ON_STOP`. That is long-standing behaviour, but I read it from memory of the AndroidX source, not from the
  artifact this build uses. Status: PLAUSIBLE, strongly. To prove it on a device: open a file in a
  `NEW_TASK` instance and leave its confirmation up, press Home, and open the same URI again. Or run a Robolectric
  `ActivityScenario.moveToState(CREATED)` test and check `ExternalFileImport`'s window state.
- N6's indefinite block assumes a provider whose `openFile` or pipe never completes. I did not measure how long real
  cloud providers stall.
- CI for this round (run 51676899426 on 694fd3ad, green on attempt 2) is the builder's claim. I did not see the run.


---

# Adversarial re-review: SHELL-13 fix round 3 (external import result sheet and file types, row A-058)

Branch `claude/android-parity-shell-13` at ef256dbc. The round-3 fix diff is `2931fa3a..HEAD`: 7 files, +418/-71, two
code commits (28b5e46c N5, b614684a N6) and a docs commit. Where the fixes touch the whole package, I re-checked them
against `cabeab9f..HEAD`. I reviewed in a detached worktree and followed docs/ADVERSARIAL_REVIEW_TEMPLATE.md. The
"Fix round 3" section of docs/android/parity-reviews/SHELL-13.md is the builder's claim. I read the tree, not that
section, and grepped every caller of each changed signature. Platform behaviour (`LifecycleRegistry`, Compose's window
recomposer and effect dispatch, `withContext` cancellation, `ActivityThread`'s new-intent order) comes from my reading
of AndroidX, kotlinx.coroutines and AOSP. Nothing was built or run, because this machine has no Android SDK.

## Verdict: LAND

N5 and N6 are fixed, and I found no new defect that should hold the merge. There is one new P3, N7, which can be a
follow-up. Once a stopped window is correctly marked as not started, a file that `onNewIntent` delivers to the very
window already showing it gets queued. After that window's pass ends, the same window then shows the same file's
confirmation a second time. This is rare: it needs a sender that sets SINGLE_TOP or CLEAR_TOP, with Kudos stopped on
top of that task. It loses no data.

## Round-3 findings

| Finding | Status | Note |
|---|---|---|
| N5 a stopped window stayed "started" | **FIXED** | `TrackImportWindow` drives the flag from a `LifecycleEventObserver` on the hosting activity's lifecycle. Details below. |
| N6 the process-wide lock was held across provider reads | **FIXED** | The lock is held only around `importLocalEpub`. Preparation and `readPickedDocument` run outside it. Progress text is per window. |

## New findings

### N7 (P3, can follow): a file re-delivered by `onNewIntent` to the stopped window that shows it is queued, and that same window shows it again after its pass
- Location: `android/app/src/main/java/io/github/cidy02/kudos/MainActivity.kt:159-162`, together with
  `works/ExternalFileImport.kt:133-152` (`offer`, `shownElsewhere`) and `works/ExternalFileImport.kt:188-203` (`take`).
- Mechanism:
  - `onNewIntent` offers with `window = null`. `shownElsewhere(uri, null)` therefore counts every window as
    "elsewhere", the receiving window included. A held URI is skipped only if its holder is started.
  - `ActivityThread.performNewIntents` delivers `onNewIntent` to a stopped activity before `onRestart`/`onStart`. So
    the receiving window is still `CREATED`. Since round 3 that state is correctly recorded as not started.
  - The URI is queued. The window then starts, but its effect returns while `importBusy` is true. When the pass's
    result sheet is closed, `release` and then `take(window)` give the window the same URI again.
    `filterNot { shownElsewhere(it, window) }` excludes the taking window itself, and its claims were just cleared.
  - Before round 3 this path dropped the URI on a device, because the flag was stuck at true. So the second showing
    is new behaviour. The round-3 tests do not exercise `onNewIntent`.
- Failure scenario:
  1. A sender that starts Kudos with `FLAG_ACTIVITY_NEW_TASK | FLAG_ACTIVITY_SINGLE_TOP` (or CLEAR_TOP) opens X. Kudos
     window N1 shows X's download-date confirmation.
  2. The user presses Home, then opens X again from that sender. The task comes forward with N1 on top, and N1 gets
     `onNewIntent(X)` while stopped. X is queued.
  3. The user imports X in N1 and closes the result sheet.
  4. N1 at once shows the same confirmation for X again. Importing it reads "Already in Your Library", and cancelling
     it is harmless. No second work is made, because the importer's identity check runs under `exclusive`.
- Impact: a confusing repeat confirmation for a file the person tapped twice. Nothing is lost, and no duplicate work is
  made. It is rare: standard launch mode means `onNewIntent` fires only for senders that set SINGLE_TOP or CLEAR_TOP,
  as the comment at `MainActivity.kt:153-158` says.
- Fix (small):
  - Have `onNewIntent` offer with the receiving window's identity. For example, let `KudosApp` use a token that
    `MainActivity` owns as `passOwner`.
  - In `offer`, skip a URI that this offering window itself holds, whatever its started flag.
  - Do not make the offer reserved to that window. Another app's file should still go to any free window.

## Checked and holds

- **N5, the observer:**
  - `TrackImportWindow` (`works/ExternalFileImport.kt:33-54`) is called unconditionally in `KudosApp` (`app/KudosApp.kt:236`).
    It sits before every `return@KudosTheme`. The only earlier return is the debug-only `DebugDestination`.
  - `KudosApp` is the root content of `MainActivity.setContent` (`MainActivity.kt:120`). So
    `androidx.lifecycle.compose.LocalLifecycleOwner` is the activity there, not a nav entry.
  - The join effect is remembered before the observer effect. Compose dispatches `onRemembered` in order, so `join`
    runs before `addObserver`'s replay calls `setStarted`. That matters because `setStarted` now ignores an unjoined
    window.
  - Disposal runs in reverse order: `removeObserver`, then `setStarted(false)`, then `leave`. Either order is safe,
    because `setStarted` on a window that has left is a no-op.
  - Event mapping: `ON_START`, `ON_RESUME` and `ON_PAUSE` set started (their target states are at least `STARTED`).
    `ON_CREATE`, `ON_STOP` and `ON_DESTROY` clear it. `ON_ANY` is never delivered to a `LifecycleEventObserver`, so
    `targetState` cannot throw.
  - The observer runs on the main thread, on the lifecycle event itself. It does not depend on the paused frame clock.
    `changed()` bumps a `StateFlow` whose collector runs on the UI dispatcher, so other windows recompose and retry.
  - Removing the observer while `ON_DESTROY` is being dispatched (`WrappedComposition` disposes the composition from its
    own observer) is safe. `LifecycleRegistry` iterates a safe map.
  - The effect no longer keys on `started`, but nothing is lost by that. `take` refuses a window that is not started.
    Every start and stop bumps `changes`, which is a key, and a stopped window's effect cannot run anyway.
- **N5, edge cases:**
  - **Recreate:** the activity handles nearly all config changes itself (`AndroidManifest.xml:33`). On a real recreate,
    the old composition leaves and a new `passOwner` joins. Its replay marks it started. An in-flight pass is lost, as
    before, and the note discloses this.
  - **Process restore:** the window joins fresh, and the restored `importNotice` keeps it busy. The launch intent is
    not offered again.
  - **Windows that never reach `STARTED`:** composition happens when the view attaches during resume, so a composed
    window has always been started at least once. A window stopped before it takes anything leaves the queue for any
    started window. Its own picks arrive only after `ON_START`, because `ActivityResultRegistry` holds results until
    `STARTED`.
  - **Multiple windows:** each window has its own observer and key. In split screen both windows are started, which is
    the dedupe rule the note discloses.
- **N6, the lock:**
  - `exclusive` wraps only `importFile` (`app/KudosApp.kt:91`), and in production that is
    `workImporter.importLocalEpub`.
  - Inside `importLocalEpub`, the identity lookup (`WorkImporter.kt:370-378` for EPUB, and `saveConvertedImport`
    inside its import transaction for converted files) and the writes all complete before it returns. Nothing is
    launched to finish later.
  - Two windows importing the same bytes may therefore read at the same time, but they look up and write one after the
    other. The second import sees the first work.
  - Nothing inside `exclusive` touches `ExternalFileImport.lock`, and nothing holds `lock` while it suspends, so the
    two locks cannot deadlock.
  - `prepareDocumentImports` and `readPickedDocument` keep no shared state (`works/DocumentImportPreparation.kt`), so
    two windows can safely prepare at the same time.
- **N6, a read that finishes after the window left:**
  - When the window leaves, its composition scope is cancelled. `readPickedDocument` is a `withContext(Dispatchers.IO)`
    call, and `withContext` checks for cancellation when its block returns, so it throws as soon as the blocking read
    returns. The explicit `ensureActive()` (`app/KudosApp.kt:89`) also covers a `read` that is not wrapped that way.
  - `CancellationException` is rethrown before the generic `catch`.
  - `Mutex.withLock` is cancellable while waiting, so a window that left while it was queued for the lock imports
    nothing.
  - An import already inside the lock behaves as it did in earlier rounds.
- **N6, per-window progress:**
  - Every writer (`reportProgress`, `leave`, `resetForTest`) holds `lock`, so the read-modify-write of `_windowProgress`
    is atomic across the IO threads and the main thread.
  - Each pass writes its non-null text and then clears it in a `finally` on the same coroutine. A `reportProgress` that
    runs after `leave` ("Importing 2 of 2…" at the top of the loop, before the next `read` throws) is always followed
    by that clear, so no entry is left behind for a window that has gone.
  - The key is `passOwner`, the same object `LocalImportWindow` provides (`app/KudosApp.kt:440`), so text never shows
    in another window.
- **Library's Import Files button:** it reads `progressFor(importWindow, …)` (`library/LibraryScreen.kt:535-541`).
  - Every production Library sits inside the provider, so it shows only its own window's text.
  - Another window's stalled or waiting pass no longer disables it. A pick made there is reserved to this window, as
    intended.
  - While this window's own read stalls, its button stays disabled with "Importing 1 of 1…". That is the round's
    stated decision of no time bound.
  - Outside a window (the screen tests), `progressFor(null, …)` falls back to the latest writer. So
    `LibraryEmptyStateScreenTest`'s windowless `reportProgress(text)` still drives the button.
- **Callers of changed signatures:**
  - `importExternalFiles` is now `internal`, with `read` and `importFile` parameters. Its callers are
    `app/KudosApp.kt:316` and `LocalImportOutcomeTest`.
  - `reportProgress(window, text)` is called from `app/KudosApp.kt:83,115,255,258,261` and the tests.
    `reportProgress(text)` is called from `LibraryEmptyStateScreenTest`.
  - `progressFor` is called from `library/LibraryScreen.kt:541` and the tests.
  - `setStarted` is called from `TrackImportWindow` and `ExternalImportRoutingTest`, where every window joins first.
    No production code calls it any other way.
  - `ExternalFileImport.progress` has no production reader except through `progressFor`.

## Caveats (not checked empirically)

- **N7's ordering:** N7 rests on `ActivityThread.performNewIntents` delivering `onNewIntent` before `onRestart` to a
  stopped activity. That is long-standing AOSP behaviour, read from memory of the source. Status: PLAUSIBLE.
- **Effect and observer ordering:** that `onRemembered` runs in order and disposal runs in reverse is my reading of the
  Compose runtime. The Robolectric `ImportWindowLifecycleTest` runs the real runtime and passes per the builder's CI
  claim, which supports it.
- **CI:** the run 51684127000 on b614684a, green on attempt 2, is the builder's claim. I did not see the run.
- **Not reproduced:** I did not reproduce a stalled provider or a real task stack.
