# Adversarial review: WRITE-8 (Documents section, row A-043)

Branch `claude/android-parity-write-8` at 2a5fc88c, diff `eab4b0a9..HEAD` (28 files, +7101/-102), reviewed in a
detached review worktree. I followed docs/ADVERSARIAL_REVIEW_TEMPLATE.md: I read the tree
rather than the report, tried to refute each claim, and grepped every call site of shared code that changed. Nothing
was built or run, because this machine has no Android SDK.

## Verdict: FIX

There is no blocker. Two P2 defects are cheap to fix and should be fixed before the package joins the wave: the
import's cancellation, and Work Files losing what it just made. The privacy-boundary gap (P2-3) was disclosed by the
builder and can be tracked as a follow-up, as long as it is written down as a known regression from iOS.

## Findings

### P2-1: Leaving Files mid-import can leave a partial manuscript and silently drops the import
- `android/app/src/main/java/io/github/cidy02/kudos/writing/studio/documents/StudioDocumentsSection.kt:755,759-774`
  (with `writing/studio/files/StudioDocumentImporter.kt:96-98`).
- The import runs in `rememberCoroutineScope()` of `StudioDocumentsFiles`. That composable only exists inside the
  LazyColumn's `"files"` item while `model.mode == Files` (lines 150-152).
- Failure scenario:
  1. The user picks a large .docx. The card shows "Importing…".
  2. The user then taps Pages, switches bottom tab, or rotates the device. The scope is cancelled.
  3. `importData` runs `createWork`, then `addChapter`, then `saveChapter`, each as a separate
     `withContext(dispatcher)`. `withContext` throws CancellationException when it returns into a cancelled job, even
     after its block has finished. So the work can be created and the next steps skipped.
  4. The result is a manuscript with the document's title and no chapters (or one empty chapter) in Documents.
  5. The catch rethrows CancellationException, so no error is shown and the editor never opens.
- iOS starts the import in an unstructured `Task`, which a disappearing view does not cancel.
- Fix: run the import in the holder's ViewModel scope (or keep the three store writes under `NonCancellable`), and
  delete the new work if a later step fails.
- No test covers this. Every test drives `importFile` with `runBlocking`.

### P2-2: Work Files forgets a manuscript it just made after any round trip to another screen
- `android/app/src/main/java/io/github/cidy02/kudos/app/AppNavHost.kt:474-497` (with
  `writing/studio/files/StudioWorkFilesController.kt:109-110`).
- The controller is a plain `remember(item.id)` inside the nav destination. Navigation Compose drops plain `remember`
  when the destination leaves composition, and only `rememberSaveable` and ViewModels survive.
- On return, `produceState` rebuilds the controller from `StudioWorkItemRegistry.item(itemID)`. Documents published
  that registry before Work Files opened, and it is not republished while Documents is off screen.
- For an AO3-only item (`ao3:<id>`), `localWork` is back to null and `reloadLocal()` returns at once. Failure scenarios:
  - **Story note on a posted AO3 work.** The user adds a story note, which creates a companion manuscript. They then
    tap a posted chapter row (work form) and back. The Story Notes section is now empty, although the note is on disk.
  - **Add Chapter on an AO3 draft (signed in).** `CreateLocal` makes a linked manuscript and opens the editor. The
    user writes, then goes back. Work Files shows only the "Draft" row and the chapter just written is missing.
  - In both cases the data stays in the store and the next action reuses the linked manuscript through
    `existingLocalWorkID`, so nothing is duplicated. To the user, though, the work looks lost until they leave and
    reopen the folder from Documents.
- iOS keeps `@State localWork` across pushes, so this does not happen there.
- Fix: in `reloadLocal`, when `localWork == null` and `ao3WorkID != null`, adopt `existingLocalWorkID(...)`. Or hold
  the controller in a ViewModel keyed by the back-stack entry.
- `StudioWorkFilesControllerTests` cannot catch this, because it never recreates the controller.

### P2-3: No privacy boundary on Work Files for a mature work whose rating is known (disclosed, but a regression)
- `android/app/src/main/java/io/github/cidy02/kudos/writing/studio/files/StudioWorkFilesScreen.kt:90-310`.
- iOS `StudioWorkFilesView.swift:15-19,187,259,402-552` wraps the screen and every action in `workPrivacyBoundary`
  with `.ownManuscript(ao3ID:rating:)`. Per `MatureContent.swift:163-173`, that conceals the screen when the rating is
  known (from the listing or a library copy) and Hide Mature is on.
- Android already has what a port needs: `app/PrivacyGate.kt`, `library/LibraryPrivacy.kt` and
  `StudioWorkItem.ao3Rating` (`StudioDocumentsModels.kt:105`).
- Failure scenario: Hide Mature is on and the user opens Documents › Files and taps the folder of their Explicit
  posted work. Android shows its chapter titles and story notes. iOS shows the covered placeholder.
- The lists themselves are not covered on iOS either ("the Studio list already names it"), so Documents' rows are at
  parity. Only Work Files regresses.
- The builder lists this under "not ported". It should be filed as a known regression together with WRITE-5's editor.

### P3-1: Formats are decided by the display name only, so picker files without an extension are refused
- `writing/studio/files/StudioDocumentImporter.kt:75-76,102-114`; `StudioDocumentsSection.kt:812-825`.
- `fileName` is `DISPLAY_NAME`, or `uri.lastPathSegment` when the provider gives none. The MIME type that
  `OpenDocument` filtered on is never consulted.
- Failure scenarios:
  - A provider that reports a display name without ".docx" has its document refused as "zip": "Kudos can import Word
    (.docx)…".
  - A virtual Google Doc that the picker offers as exportable fails in `openInputStream`, which needs
    `openTypedAssetFileDescriptor`, with a raw system message.
- iOS gets a real file URL with its extension, so this is Android-only. It is device-only and I could not confirm it
  on a device.

### P3-2: The Recently Deleted screen's Delete Now and restore-a-chapter paths have no test
- `writing/studio/files/StudioRecentlyDeletedScreen.kt:123-128,171-183`.
- `StudioDocumentsFilesTests.recentlyDeletedSupportsRestoreDeleteNowAnd30DayPurge` tests WRITE-1's store, not this
  screen. `StudioDocumentsScreenTest` only covers Restore on a work.
- So Delete Now could be wired to the wrong call, or could skip its confirmation, and every test would still pass. The
  same goes for a chapter row calling `restoreWork`.
- Add a Robolectric case: Delete Now, confirm, bin empty and work gone. Add one more: a chapter row restores into its
  work.

### P3-3: A late `onChanged` is lost when the user leaves right after an action
- `StudioRecentlyDeletedScreen.kt:109-120`; `StudioWorkFilesController.kt:264-272`.
- The write finishes, then `reloadLocal`/`reload` throws CancellationException, so `onChanged()` (and with it
  `WritingTabEvents.notifyLocalDocumentsChanged`) never runs.
- Documents re-reads on re-entry, so the list self-heals. Only listeners outside the Writing destination (the tab
  rule) miss the event.
- Low impact. Calling `onChanged()` before the reload would fix it.

### P3-4: `StudioWorkChaptersCache` is never cleared
- `writing/studio/files/StudioWorkFilesController.kt:30-42`. There are no callers of `clear()` anywhere.
- iOS clears its equivalent on sign-out and on account switch (`AO3AuthService.swift:1241-1247`) and after Studio
  writes.
- Keys carry the session generation, so a new session never reads old entries. But owner-only chapter titles (drafted
  chapters) of a signed-out account stay in process memory, and the map grows without bound.
- Decision 5 (stale index after a work-form edit) is the same gap seen from the UI. Because the controller is rebuilt
  on return (P2-2), the cached index is always what shows inside 15 minutes.

### P3-5: Peak memory on hostile 20 MB inputs can run out of memory, and an `Error` is not caught
- `writing/docx/DocxReader.kt:153-159` builds a String of the whole entry (up to 25 MB) as ISO-8859-1, and up to two
  more UTF-16 copies when a NUL appears early.
- That sits on top of the 20 MB input, its `ByteArrayOutputStream` growth copies, and the 25 MB entry. HTML import
  parses up to 20 MB into a jsoup DOM.
- On a low-heap device an `OutOfMemoryError` passes the `catch (error: Exception)` at `StudioDocumentsSection.kt:768`
  and crashes the app.
- The limits are the same as iOS, so this is not a parity bug. A streaming scan for `<!ENTITY` would remove the
  biggest copy. Not verified on a device.

## Things I tried to break and could not

- **`BackupZipArchive.open(…, limits)`.** All non-test call sites pass the default `ZipArchiveLimits.BACKUP`, which
  has the same four numbers as before: `BackupImporter.kt:31,42` and `SyncRepository.kt:718` (DATA-6's sync path).
  `readBytes` still defaults to `BackupLimits.MAX_ENTRY_BYTES`, and `DocxArchive.entryData` passes the 25 MB docx cap.
  Backups and DATA-6 recovery copies are unchanged.
- **Docx zip limits against iOS `BetaShareHelpers.docxLimits`.** All four match (500 entries, 25 MB per entry, 50 MB
  total, 200:1).
  - The ratio test (2 MB of zeros, about 1000:1) would fail under the backup profile's 1100:1, so it does tell the two
    profiles apart.
  - Traversal, absolute paths, drive letters, backslashes and NUL are refused at the central directory, as iOS
    `validatedRelativePath` does. Android also refuses `.` segments and checks the CRC, which is stricter and harmless.
- **XML.** `<!ENTITY` is pre-scanned in UTF-8 and UTF-16. The entity resolver throws, so no DTD or external entity
  is fetched on either Xerces (JVM) or, by its design, Expat (device). There is no network path from a document.
  - Link hrefs pass `safeURL`, which allows only http, https and mailto with no whitespace or control characters, and
    are escaped again in `markup`.
  - Markdown escapes before it adds markup. HTML goes through jsoup `Safelist.relaxed` without `img`.
- **Nothing is created on a refused file.** Conversion runs before `createWork`, and the tests assert that the store
  stays empty.
- **Recently Deleted.** It uses only WRITE-1's `restoreWork`, `restoreChapter` and `deleteNow`. It sweeps on open and
  pull, as iOS does, and Delete Now is behind a confirmation. No new on-disk format is added and no other files are
  written.
- **AO3 networking policy.**
  - Documents reads the signed-in user's own works page under the 15-minute rule (the "user's own account lists"
    allowance).
  - Work Files makes one chapter-index GET, signed in and session-fenced, cached for 15 minutes.
  - Nothing reads AO3 signed out or in the background.
  - There is no AO3 read just because a list was rendered beyond iOS's own `loadAO3`.
- **Privacy in lists.** iOS does not cover Studio list rows either (`MatureContent.swift:163-166`), so Android is at
  parity there.

## The builder's possible iOS bugs

1. **LocalDraftsView shows "Untitled" only for an empty title.** CONFIRMED: `Editor/LocalDraftsView.swift:82,107` uses
   `work.title.isEmpty`, while Studio trims. It is cosmetic, and Android matches iOS on this screen.
2. **The chapter index stays stale after an AO3 write made outside Work Files.** PLAUSIBLE, close to confirmed.
   - `StudioAO3LoadCache.shared.clear()` is called only from Studio's Post Chapter, Post New Work and Work Details
     paths, `StudioDocumentsView:239`, and auth changes.
   - A write from any other screen, such as the generic work form reached outside Studio, leaves the chapter entry
     fresh for up to 15 minutes.
   - Not checked at runtime.

## What I could not check

- I could not compile or run anything (no Android SDK). The CI results in the note are the builder's claims.
- How Android's Expat-based SAX reader on a device handles an external DTD subset. I checked this by code reading only.
- How Drive and Files providers behave (virtual files, names without extensions, missing sizes). Real Word and Google
  Docs files.
- Peak memory on a real device.
- Visual parity with iOS, TalkBack and large fonts.

---

# Round 2: fix round 2a5fc88c..b0da3601

Reviewed `git diff 2a5fc88c HEAD` (commits c501827f, d8261567, b0da3601; 17 files, +935/-47) in the same detached
worktree, against the builder's "Review round 1" note in docs/android/parity-reviews/WRITE-8.md. I read the tree, not
the note. iOS sources compared: `Features/Privacy/MatureContent.swift`, `Features/Writing/Studio/StudioWorkFilesView.swift`,
`StudioDocumentsView.swift`, `StudioFilesView.swift`, `StudioFilesImporter.swift`, `WritingStudioView.swift`. Nothing was
built or run (no Android SDK here), and I did not contact GitHub, AO3 or any other site.

## Verdict: LAND

All three P2s are fixed, and each fix has a test that would fail on the old behaviour. The fix round adds no AO3
read and no new way to lose user data. I found four new P3s. None blocks landing. Two of them (N1, N2) are small gaps
in the new privacy boundary and should be filed together as one follow-up.

## Round 1 findings

| Finding | Status | Evidence |
|---|---|---|
| P2-1 import cancelled by leaving Files | **Fixed** | `StudioDocumentsModel.kt` `startImport` launches in `workScope`, which `WritingStudioHolder.init` sets to `viewModelScope` (`WritingScreen.kt:233-238`). `StudioDocumentImporter.kt:123-136` runs create, add-chapter and save under `withContext(NonCancellable)`, and rolls back on any `Throwable`. `StudioDocumentsSection.kt:141-144` opens the result, and `:166-173` shows the error. Tests `cancellingTheCallerMidImportStillFinishesTheManuscript` (on old code, `gate.await()` throws when the caller is cancelled, so the body is never saved) and `aSaveThatFailsAfterTheWorkExistsLeavesNothingBehind` (on old code the empty work stays). |
| P2-2 Work Files forgets its manuscript after a round trip | **Fixed** | `StudioWorkFilesController.kt:121-151`: `reloadLocal` falls back to `adoptLinkedLocalWork()` → `StudioAddChapterPlanner.existingLocalWorkID`. Test `anAO3OnlyFolderRebuiltAfterARoundTripKeepsTheManuscriptItMade` rebuilds the controller from the same `ao3:42` item. On old code `localWork` stays null. See the adoption analysis below. |
| P2-3 no privacy boundary on Work Files | **Fixed, with two small gaps (N1, N2)** | `StudioWorkFilesPrivacy.kt` (new); `AppNavHost.kt:486-540`; `StudioWorkFilesScreen.kt:117-133,333-349`; every mutating controller action is guarded (`StudioWorkFilesController.kt:211,240,252,266,276,296`). Rule-by-rule comparison below. |
| P3-1 extensionless picker names | **Fixed** (virtual Google Docs left as a follow-up, disclosed) | `StudioDocumentImporter.nameForImport`; `StudioDocumentsSection.kt:817-818`; test `thePickedTypeNamesAFileWhoseNameHasNoExtension`. |
| P3-2 Recently Deleted Delete Now / chapter restore untested | **Fixed** | `StudioDocumentsScreenTest.recentlyDeletedDeleteNowAsksThenRemovesTheWorkForGood` (Cancel keeps the item; confirm empties both the bin and the store) and `recentlyDeletedRestoresAChapterIntoItsWork` (the chapter comes back at index 1). |
| P3-3 late `onChanged` lost | **Mostly fixed** | `onChanged()` now runs before `reloadLocal()` in every `attempt` (`StudioWorkFilesController.kt:215-216,260-261,270-271,280-281,301-302`) and in the bin (`StudioRecentlyDeletedScreen.kt:113-115`). Two writes still return through a cancellable `withContext` before `onChanged`: `renameWork` (`:245`) and Add Chapter's `openWork` after `CreateLocal` (`:214`). Documents re-reads on entry, so this is cosmetic. |
| P3-4 chapter cache never cleared | **Fixed** (iOS's clear after Studio writes is left as a follow-up, disclosed) | `AO3AuthRepository.kt:418-422` clears the cache on every session-generation advance, next to `AO3PageCache`. Test `logoutDropsWorkFilesChapterIndexes`. On old code `get` returns the entry, because the cache has no TTL eviction. |
| P3-5 OutOfMemoryError crashes | **Partly fixed**, as disclosed | `outOfMemoryAsTooLarge` wraps the read and the convert-and-save steps. The model also catches `OutOfMemoryError`. Test `runningOutOfMemoryFailsAsTooLargeAndRollsBack`. The streaming `<!ENTITY` scan is still a follow-up. |

## Things I examined closely

### The import rollback (`StudioDocumentImporter.kt:123-136`)
- **Can the rollback delete anything else?** No. It targets only `work.id`, a fresh random UUID. `deleteNow`
  (`WritingDocumentStore.kt:149-161`) looks only in the bin, by that id, and refuses a live id.
- **Can a failure leave the bin holding it?** Yes, if `deleteWork` succeeds and `deleteNow` then fails (I/O). The
  half-made work then sits in Recently Deleted for 30 days and can be restored. Nothing is lost.
- **What if the user deletes it meanwhile?** The user's `deleteWork` moves it to the bin. The import's own
  `saveChapter` then fails, because `liveWorkDirectory` no longer finds it. The rollback's `deleteWork` also fails, so
  `deleteNow` is skipped and the user's binned copy stays. That respects the user's own delete.
- See N4 for the one narrow case where a user edit and the rollback can meet.
- iOS has no rollback at all (`StudioFilesImporter.swift:86-90`). This is stricter than iOS, as round 1 asked.
- **Cancellation.** `withContext(NonCancellable)` returns normally. The `withContext(Dispatchers.IO)` around it in
  `importPickedDocument` can still throw `CancellationException`, but only if the ViewModel itself is cleared. Even
  then the manuscript is complete.

### Adopting "the newest linked manuscript" (`reloadLocal`)
- `StudioDocumentsCatalog.build` (lines 73-91) consumes every AO3 id that a local manuscript links to. So an `ao3:<id>`
  folder exists only when no linked manuscript existed when Documents built its listing.
- Any manuscript that `adoptLinkedLocalWork` finds was therefore created after that listing. In practice that is the
  one this folder's story note or Add Chapter made.
- Two manuscripts would need a second one created for the same work from somewhere else in that window, such as a
  restore or sync. Even then adoption picks the same one Add Chapter and story notes already pick (the newest
  `updatedAt`, `StudioAddChapterPlanner.kt:35-40`). It is sticky for the controller's lifetime, and Documents shows
  both as separate folders on its next listing.
- `listWorks` excludes the bin, so a deleted manuscript is never adopted.
- I found no way to adopt an unrelated manuscript. There is no write path that could duplicate one.

### `StudioWorkFilesPrivacy` against iOS `ownManuscript` + `isConcealed(CanonicalWork)`
- **No AO3 id → not covered.** Matches iOS `ao3Work(id: nil)` → `.works([])`.
- **Listing and copy ratings both blank → not covered.** Matches the iOS guard `isBlankRating(rating) &&
  isBlankRating(local?.rating)`, including the no-copy case (`copy?.rating.isNullOrBlank()` is true for a null copy).
- **Blank on one side defers to a known rating on the other.** `localDefers`/`remoteDefers` match iOS
  `localDefersToRemote`/`remoteDefersToLocal`.
- **Local side: adult or blank, not revealed by copy id or AO3 id.** Matches iOS `isConcealed(SavedWork)`.
  `needsReveal` = adult or undetermined, where "undetermined" means a blank rating with an AO3 id, which every matched
  copy has. iOS `isRevealed(SavedWork)` also accepts the remote id.
- **Remote side.** Matches iOS `isConcealed(AO3WorkSummary)` plus `isPrivacyUndetermined`.
- **Mode is ignored.** Matches iOS: the boundary covers in Hide and Blur alike.
- `LibraryPrivacy.isAdultRating` uses the same normalisation as iOS `MatureContentRating.isAdult`: blank, General and
  Teen are not adult; everything else is.
- **Reveal scope.** `revealIDs` = {copy id, AO3 id}, which matches iOS `reveal(local, alsoRemoteID:)`. With no copy it
  is just the AO3 id.
- **Setting before it is read.** `UNREAD_SETTING` has Hide Mature on, so the screen fails closed. That matches iOS's
  `@AppStorage` default of true.
- **Relock.** `StudioWorkFilesScreen.kt:118-127` clears every prompt, the menu, the note sheet and the error. That is
  more than iOS's `onConceal`, which leaves the error alert and the menu alone. The documented difference for the
  note sheet is accurate: on iOS, SwiftUI recreates the sheet's state after the placeholder, so the typed note is lost
  there too.
- **No store or AO3 read while covered.** The early return at `:128-133` comes before
  `LaunchedEffect(controller, isSignedIn)`, so neither `reloadLocal` nor `loadAO3Chapters` runs. Every mutating action
  checks `isConcealed()` at its start, as iOS's `guard privacy.allows` does.
- **Revealing again.** The effect re-enters and reloads. The 15-minute cache means a relock and reveal cycle does not
  read AO3 again.

### Clearing `StudioWorkChaptersCache`
- The cache is cleared inside `advanceSessionGenerationLocked`, which every sign-in, sign-out and account switch goes
  through.
- The map is a `ConcurrentHashMap`, so clearing it from the auth lock is safe.
- A load that is in flight across a session change puts its result under the old generation's key, which is never
  read again. That is a tiny leak and harmless.

### MIME and OutOfMemoryError handling
- `nameForImport` keeps any importable extension and `.doc`, and otherwise appends one derived from the MIME type.
  `defaultTitle` strips the appended extension, so the title is unchanged. A dotted non-extension name such as
  "Chapter 1.5" becomes "Chapter 1.5.txt".
- `outOfMemoryAsTooLarge` is `inline` around suspend calls, which is legal inside a suspend function. A
  `StackOverflowError` from a pathological document would still crash, as it did before the fix round.

### AO3 networking and data invariants
- The fix round adds no AO3 request.
- Covering the screen suppresses the chapter-index GET. Revealing it runs the same single GET as opening the folder,
  behind the same 15-minute cache.
- No network outcome deletes anything.
- The only new delete is the import rollback of its own half-made work, discussed above and in N4.
- No on-disk format changed.

## New findings

### N1 (P3): The privacy target misses library copies that iOS sees (history-only and queue-only works)
- `android/app/src/main/java/io/github/cidy02/kudos/app/AppNavHost.kt:491-493` (with `works/WorkRepository.kt:74-77`).
- The route reads `libraryRepository.observeSavedWorks()`, which keeps only `isProtected && !isQueueOnlyWork`.
  `isProtected` means saved, favourite, kept offline, local-only or unavailable.
- iOS `ownManuscript` uses `existingWork(forSource:)` (`Services/WorkImporter.swift:985-992`), which fetches every
  `SavedWork` and drops only one pending deletion.
- **Failure scenario:**
  1. Hide Mature is on, and the writer is signed out or the listing has no rating, so `item.ao3Rating` is blank.
  2. The writer opens the folder of their own manuscript linked to AO3 work 42.
  3. Their only library copy of work 42 is Explicit, but it is history-only (read in the app, never saved) or
     queue-only.
  4. iOS covers the folder. Android finds no copy, `target` returns null, and the chapter titles and story notes show.
- **Fix:** use the unfiltered active-works flow (`observeLibraryWorks()` / `WorkDao.observeAll`, which already
  excludes soft-deleted rows).

### N2 (P3, flagged by the builder): The folder can show before the Library loads
- `AppNavHost.kt:491-493` `collectAsState(initial = emptyList())`.
- **Failure scenario:**
  1. The listing rating is blank and the library copy is adult, as in N1.
  2. On the first composition the library is empty, so `target` is null and the screen is not covered.
  3. `LaunchedEffect(controller, isSignedIn)` starts `reloadLocal`. The chapter titles and story notes, which are
     already in `initialWork`, draw for the frames before Room's first emission. Then the cover drops.
- iOS's `@Query`/`ModelContext` fetch is synchronous, so iOS has no such frame.
- **Fix:** start from `initial = null`. While the library is unread, treat a folder that has an AO3 id and a blank
  listing rating as covered, or as blank. Do this together with N1.

### N3 (P3): A finished import opens its editor whenever Documents next shows, possibly much later; the note says iOS does the same, but it does not
- `StudioDocumentsModel.kt` (`importedToOpen` lives in the ViewModel) and `StudioDocumentsSection.kt:141-144`.
- On iOS, `importedRoute` is `@State` of `StudioDocumentsView` (`StudioDocumentsView.swift:34,103-109,118`).
  `WritingStudioView.sectionBody` builds that view only while the section is Documents (`WritingStudioView.swift:258-269`).
  If the writer switches to Overview mid-import, iOS throws the route away. Its import error also lives in
  `StudioFilesView`'s `@State` and goes with it.
- **Failure scenario on Android:**
  1. The writer picks a large .docx, then switches to the Overview section.
  2. The import finishes.
  3. Some time later in the same process, perhaps hours, they tap Documents. The editor for the imported document
     opens unprompted. A failed import's alert shows up just as late.
- The same happens on returning from a screen pushed above Writing.
- This is not data loss. It is a behaviour difference, and the builder's statement "iOS behaves the same way through
  its state-driven route" is inaccurate.
- **Fix:** drop `importedToOpen` (and perhaps the error) when the import finishes while Documents isn't composed, or
  when it is older than a few seconds. Otherwise, write the difference down correctly in the note.

### N4 (P3, narrow): The rollback can permanently delete a manuscript the user has already opened
- `StudioDocumentImporter.kt:126-135`.
- Documents re-reads the store whenever the section re-enters composition, and `StudioForegroundEffect` re-reads it on
  every `ON_RESUME` (`WritingScreen.kt:390,515-531`). So the half-made work (its title and one empty chapter) can
  appear in the list while a large body is still being saved.
- **Failure scenario:**
  1. The writer leaves for another tab and comes back mid-import.
  2. They tap the new folder and start typing in the empty chapter.
  3. The import's `saveChapter` then fails (disk full).
  4. The rollback does `deleteWork` + `deleteNow`, which removes what they typed with no stop in Recently Deleted.
- Even on success, the import's body write and the editor's autosave race on one chapter. iOS has the same race,
  without the rollback.
- The window is the duration of one chapter save, and it needs a save failure, so this is very unlikely.
- **Cheapest hardening:** skip the `deleteNow` and leave the work in the bin, where it can be restored, or roll back
  only when the work's `updatedAt` is still the import's own.

## Tests: does each new test fail on the old code?

Read semantically, since the new APIs would not compile on the old code:

- `aSaveThatFailsAfterTheWorkExistsLeavesNothingBehind`: yes, no rollback.
- `cancellingTheCallerMidImportStillFinishesTheManuscript`: yes, `await` is cancellable without `NonCancellable`.
- `runningOutOfMemoryFailsAsTooLargeAndRollsBack`: yes, the OOM escapes.
- `anImportOutlivesTheFilesScopeThatStartedIt`: yes in substance, because the old import lived in the cancelled
  Files scope.
- `aFailedImportShowsItsMessageAndOpensNothing`: a model behaviour test, not a regression test.
- `thePickedTypeNamesAFileWhoseNameHasNoExtension`: yes, an extensionless name was refused.
- `anAO3OnlyFolderRebuiltAfterARoundTripKeepsTheManuscriptItMade`: yes.
- `aConcealedFolderRefusesEveryChange`: yes, there was no guard.
- `StudioWorkFilesPrivacyTests`: new logic, with no old counterpart.
- `aCoveredFolderNamesNothingAndARelockClosesTheOpenPrompt`: yes, there was no boundary. It drives `concealed`
  directly, though, so the `AppNavHost` wiring (settings, library and reveal state feeding `target`/`isConcealed`)
  has no test. That is how N1 and N2 slipped through. I checked the wiring by reading it.
- `logoutDropsWorkFilesChapterIndexes`: yes, the cache has no TTL, so the entry survived.
- The two Recently Deleted screen tests: yes, they would catch miswired Delete Now and chapter restore.

## What I could not check

- I could not compile or run anything, Robolectric included. The CI run cited in the note (50720969359, with
  `CoverArtBackupTest` failing as a known flake) is the builder's claim. I did not contact GitHub to confirm it.
- On a device, I could not check:
  - an import surviving rotation or a tab switch;
  - whether the picker's URI grant outlives an Activity recreate while the read is in flight;
  - the biometric Reveal;
  - the relock on backgrounding (`PrivacyGate.handleScenePhase`);
  - how long Room takes to emit its first value, which sets the size of N2's window.
- Whether Android actually keeps unprotected (history-only) AO3 `SavedWork` rows often enough to make N1 likely. I
  checked only the filter.
