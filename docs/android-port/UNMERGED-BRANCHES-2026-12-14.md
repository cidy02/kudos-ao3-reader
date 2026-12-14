# Unmerged Android branches: what made it into `claude/android-parity-merge`

Audited 2026-12-14 against branch `claude/android-parity-merge` at `b33841a3`. Paths below are
relative to `android/app/src/main/java/io/github/cidy02/kudos/` unless they start with `android/`,
`docs/`, `kudos-ao3-reader/` or `TASKS.md`. Each verdict is about behaviour: rewritten code counts as present.

Verdicts: **Present**, **Partly present**, **Missing**, **Superseded** (newer work replaced it),
**N/A** (merge commit or record-keeping only).

## Summary

| Branch | Commits | Present | Partly | Missing | Superseded | N/A |
|---|---|---|---|---|---|---|
| `origin/android/rd-a541` | 27 | 20 | 1 | 3 | 2 | 1 |
| `origin/android/tasklist-15-reports` | 3 | 0 | 3 | 0 | 0 | 0 |
| `origin/android/ios-parity-port-2` | 18 | 8 | 1 | 1 | 5 | 3 |

### Missing items worth porting

1. **Android `versionCode` is behind a published release** (ios-parity-port-2 `ac35ccb5`). The merged tree
   still has `versionCode = 9` and `versionName = "0.2.1"` in `android/app/build.gradle.kts`. TASKS.md T-245
   says `android-v0.2.2-alpha` shipped as versionCode 10. Don't bump to 10 as `ac35ccb5` did: the next
   release needs versionCode 11 or higher and a version name above 0.2.2, or devices on 0.2.2 won't take
   the update. Note: the `android-v0.2.2-alpha` tag points at `cbbb8044`, whose build file says
   versionCode 8 / 0.2.0, but T-245 and `ac35ccb5` both say 0.2.2 was built from `ac35ccb5`. Check which
   one is right before releasing.
2. **The reader's real WebView scrollbar is never turned back on** (tasklist `fe799218` + `a2fc89d5`).
   Readium's `R2EpubPageFragment` switches off the vertical scrollbar on every page. iOS still turns it back
   on (`kudos-ao3-reader/Features/ReaderReadium/ReadiumNavigatorContainer.swift`,
   `restoreNativeScrollIndicators(in:)` with KVO). `reader/readium/ReadiumNavigatorHost.kt` has no
   equivalent. Port it: walk the navigator's view tree on each locator change and use the
   hierarchy-change listener from `a2fc89d5`.
3. **`disablePageTurnsWhileScrolling = true`** (tasklist `3c0c1cc7`, item A1). This is one line in
   `ReadiumNavigatorHost.kt` (`EpubNavigatorFragment.Configuration().apply { ... }`, around line 149). It
   stops a vertical scroll in scroll mode from being read as a sideways drag that changes chapter. The
   line is not in the merged tree. Check that Readium 3.3.0 still has this option (I couldn't check it
   offline).
4. **No MuPDF credit on Android's About screen** (ios-parity-port-2 `4741d3d6`). Android ships MuPDF,
   which is AGPL-3.0 (`works/converters/KudosMuPDF.kt`, `android/app/src/main/cpp/kudos_mupdf.c`), and iOS
   credits it (`AboutView.swift:287`). `account/AboutScreen.kt` lists only Jsoup, Readium and ao3_api. Add
   the `DependencyCredit(name = "MuPDF", license = "AGPL-3.0", ...)` entry. This is small and needed for
   the licence.
5. **Release notes are not shown in Software Update** (tasklist `3c0c1cc7`, item F). This is low
   priority. `update/ReleaseNotesPresentation.kt` exists and has tests, but nothing on screen uses it.
   `settings/SettingsPages2.kt` (around lines 488–491) shows only "Version X is available". iOS has no
   equivalent, since App Store updates don't need one. This one is Android-only and optional.
6. **A-541s: carrying sitting facts** (rd-a541 `5c8f1988`/`01029070`). Worth doing, but as its own
   reviewed lane: see the A-541 section.
7. **A-541r: crash-safe Replace journal** (rd-a541 `523097cf`/`5c8f1988`/`01029070`). Don't port it as
   written. Fold it into A-567 P4 (see the A-541 section).

### Commits that touch iOS, LICENSE or README (out of scope for porting)

- `4741d3d6` (ios-parity-port-2): `LICENSE` (changed to AGPL-3.0), `README.md`,
  `kudos-ao3-reader/Settings/AboutView.swift`, `AGENTS.md`, `docs/AGENT_ONBOARDING.md`,
  `docs/Feature_Ideas.md`, `docs/assets/*.png`. All of it is already in the merged tree: `LICENSE` is AGPL,
  and AboutView shows AGPL-3.0 and MuPDF. The one gap is Android's MuPDF credit (item 4 above).
- `b95337f5`, `cbbb8044` (ios-parity-port-2): `README.md` and screenshots. These are present: all four
  `docs/assets/screenshot-*.png` files match `cbbb8044` byte for byte.
- `3feb5ea5`, `95bff5c7`, `03d9fc22` (ios-parity-port-2) and `3c0c1cc7` (tasklist) change `TASKS.md` only,
  which is shared documentation, not iOS code. No commit in any of the three branches touches
  `KudosTests`, `KudosShared` or `KudosWidgets`.

---

## 1. `origin/android/rd-a541` (27 commits, Nov 16–22)

### Why A-541a left out the Replace journal and sitting-key carry

- `docs/REDESIGN_DECISIONS.md:128` ("Insights T-536 and Android A-541 split mid-review", Claude,
  2026-11-22) says: *"A-541 → pass-through + folder provenance (A-541a), Replace crash journal (A-541r),
  sitting-key carry (A-541s). Each had gone 5–12 review rounds with new P1s in the riskiest part; landing
  the reviewed-safe part and isolating the rest keeps progress without lowering the bar."*
- The A-541a commit `d697c907` ("…without the Replace journal or sitting-key carry") says: *"Replace keeps
  the behavior it has on android/redesign-parity (the journal is A-541r; modeled sitting keys are
  A-541s)."* It folds rd-a541's first ~20 commits into one commit, starting again from newer
  redesign-parity. Follow-up commits are `15efbf7a`, `ddab693f`, `d2596c25`, `1d478bd1`, `81292c37` and
  `f75b122d`, landed as `38951110`. A-541a instead sets overlays aside by rename, writes them after the
  commit, and drops the asides on a crash or a cancel.
- `docs/REDESIGN_DECISIONS.md:137` (owner, 2026-11-24, "Yes, land it"): A-541a landed with a documented
  8 MiB manifest limit, which the streaming manifest work (T-567/A-567) is meant to remove.
- A-541r and A-541s have no row of their own in TASKS.md and no lane. They are named only in
  REDESIGN_DECISIONS.md:128.
- `docs/MANIFEST_STREAMING_PLAN.md` §Apply (around lines 63–70) says: *"Any crash-atomic Replace design
  requires a durable commit discriminator and a kill/restart test before and after commit."* That
  describes A-541r, so the journal now belongs in A-567 P4. P3 also rebuilds the A-541a overlays as a
  staging schema.

### Commit by commit

| Commit | Subject | Verdict | Evidence in merged tree |
|---|---|---|---|
| 794435a9 | (part 1) preserve unmodeled T-541 manifest fields across sync | Present | `backup/SyncManifestPassthrough.kt` `carryUnknownRecordKeys` (settings `modifiedAt`/`extras`, pronunciations `stamps`, every record list, top-level keys); `SyncLastManifestStore` |
| 17b0cab4 | (part 1) carry unmodeled fields through backup export; fallback identity matching | Present | `BackupExporter.exportV2(baseManifestJson=…)`; `BackupRepository.kt:131`; `IdentityHashMap` in `mergeFallbackManifestJson` (SyncManifestPassthrough.kt:345) |
| 20d59cfc | (part 1) Robolectric pass-through tests | Present | `android/app/src/test/.../backup/SyncManifestPassthroughTest.kt` (52 tests vs 53 at the rd-a541 tip) |
| 134707fb | one pass-through store for sync and backup, folder's manifest first, folder changes serialised | Present | `SyncRepository.kt` ~418–423 (`effectiveReadManifestJson` from the folder first); `connect`/`disconnect` under `runSyncMutex` (94, 122) |
| 4180cfd8 | second-review fixes: stamped removals, newer manifest wins, store survives Change Folder, one lock | Present | `mergeImportedManifestJson`, `foldManifestCopies` (ranked by exportedAt → mtime → live name), `SyncLastManifestStore.lock` shared companion lock; the store is only replaced in `SyncRepository.kt:580` |
| 5b3ab5d8 | parse ISO-8601 offset timestamps in `instantOf` | Present | `instantOf` falls back to `OffsetDateTime.parse` (SyncManifestPassthrough.kt:391); test `offsetIso8601TimestampsRankAndCompareLikeUtcInstants` |
| 966752e0 | stamp readingQueues; fallbacks when `lastModifiedAt` is missing | Present | `recordStamp` / `stampKeysForRecord` (`lastMembershipChangedAt`, `dateAdded`, `queuedAt`, `createdAt`) |
| d8b0f451 | rank `recordImportedManifest` by exportedAt, import wins ties | Present | `BackupRepository.recordImportedManifest` uses `mergeImportedManifestJson` |
| 6f67f2a4 | save `lastManifestStore` inside `persistenceGate` after the pause check | Present | `SyncRepository.kt:412–417` (`persistenceGate.withLock { if (!folderImportStillAllowed()) … }`), save at 580 inside that block |
| 6f763313 | keep the earlier store away from unreadable manifests and Kudos.kudosbackup | Present | folder tag (`belongsToFolder`), `storeBase` only when the tag matches (SyncRepository.kt:548); `importV2ZipBytesReplacingStore` |
| c4158674 | connected backup imports kept as a pending overlay for the next sync | Present | `pendingImportManifestStore` in `BackupRepository` and `SyncRepository` (418, 552, 581) |
| 304720c5 | blank exportedAt; test `mergeImportedManifestJson` with the key missing | Present | tests in `SyncManifestPassthroughTest.kt` |
| b7b7c25e | fourth-review fixes: newer import wins, pending survives reconnect, bounded stamps, folder tag kept | Present | `StampBounds` / `boundedInstant` (ignores > now+24h, capped at exportedAt); `save(folderUri = null)` keeps the tag |
| aca92664 | clear a stale folder tag before replacing the store body | Superseded | The two-file `.folder` sidecar was replaced by one envelope file (`kudosStoreFolder`/`kudosStoreManifest`) published in one atomic move (`SyncLastManifestStore.publish`), per 30f245e9 |
| c61a436b | clear the earlier folder tag on the pending overlay before a disconnected import | Present | `pendingImportManifestStore.save/update(clearStaleFolderTag = true)` (BackupRepository.kt:264, 272) |
| 5f5823f1 | keep the pending import overlay for the Phase 2 fold on a Kudos.kudosbackup sync | Present | `recordImportedManifest` returns early when `replacePassthroughStore`; pending is cleared only after publish (SyncRepository.kt:581) |
| 2d0f5fd1 | write bounded stamps when folding fallback manifests | Present | `cappedStamp`, `withBoundedRecordStamps` |
| ea7fe6e6 | inject a WorkManager schedule hook for Robolectric | Present | `SyncRepository(scheduleBackgroundSync=…)`, `updateBackgroundSyncSchedule`; tests pass `scheduleBackgroundSync = {}` |
| 6c625efd | Merge android/redesign-parity into android/rd-a541 | N/A | merge commit; its second parent `17c38716` is already in HEAD |
| f441d166 | a disconnected import merges with the pending overlay it loads; stale tag dropped in the same save | Present | `SyncLastManifestStore.update(...)` (load+transform+save under one lock); tests `disconnectedMergeKeepsAuthorIdentitiesAndDocumentsTheNewerFileLacks`, `disconnectedImportSaveDoesNotEmptyPendingBeforePublish` |
| 30f245e9 | manual backup imports are device-scoped; tag and body share one file | Present | envelope in `SyncLastManifestStore`; untagged pending overlay; `docs/REDESIGN_DECISIONS.md:126` |
| 7b6f5df9 | Replace publishes its overlay inside the library transaction; backfill session facts; folder-scoped store fallback | Partly present | Present: every fallback to the cached manifest needs a matching tag (SyncRepository.kt:548); `taggedFolderUri` ignores a leftover sidecar once the file is an envelope (`read()`). Superseded: publishing inside the transaction became A-541a's aside-by-rename (`BackupRepository.withOverlaysAside`), with the new overlays written after commit (`recordAfterCommit`). Missing: the session-fact backfill, which this branch itself dropped in 5c8f1988 (see A-541s) |
| c63292bf | Replace unit test checks the old library is kept | Present | `aReplaceThatFailsBeforeRoomPutsBothOverlaysBack` asserts `getById(workId)!!.isDeleted == false` |
| 523097cf | Replace recovers as one unit after a process death; backfill once per install | Missing (A-541r) | No generation row, journal or overlay generation stamp. Merged `BackupRepository.recoverReplaceFiles` restores `.kudos-replace-undo` files only where the destination is missing (`BackupFileUndo.recover`) and drops overlay asides. The once-per-install backfill was dropped by this branch in 5c8f1988. Normalising legacy body+sidecar before set-aside now happens another way: `setAside()` moves both all-or-nothing |
| 50954463 | make the genuine-v0 backfill test reach its overlay | Superseded | test for the backfill that 5c8f1988 removed |
| 5c8f1988 | drop the session backfill for a pass-through rule; one generation decides every Replace file | Missing (A-541r + A-541s) | `carryUnknownRecordKeys` carries only keys the typed descriptor doesn't model, with no `sessionFactKeys` rule. `BackupFileUndo` is in-memory ("Never serialized") and journals no file |
| 01029070 | recovery inside the gate, atomic JSON journal, revision- and type-checked sitting facts | Missing (A-541r + A-541s) | `backup/PersistenceGate.kt` has no recovery hook; no `carriedSessionFacts`/`isValidSessionFact`; no `factFallback` argument; the sync doesn't read the folder cache for facts |

### Is A-541r (Replace journal) still worth porting?

The gap is real. Merged `BackupFileUndo.recover` decides each file on its own. It restores the undo copy
only when the destination is missing, and otherwise deletes the undo copy. Suppose the process dies after
a new EPUB, font or original has replaced the old one but before the Room transaction commits. The old
rows then come back with the new file, and that file is not rolled back. Overlays never pair with the
wrong works, because asides are dropped (`recoverReplaceFiles`), but their opaque fields are lost. iOS
isn't crash-atomic either: it restores displaced EPUBs on a throw, per MANIFEST_STREAMING_PLAN §Apply.

Recommendation: don't cherry-pick rd-a541's journal. It changed `BackupRepository`, `BackupFileUndo` and
`PersistenceGate`, all of which have moved on, and it kept drawing new P1s in review. A-567 P4 already
requires a durable commit discriminator and kill/restart tests for Replace. Use `523097cf` → `5c8f1988` →
`01029070` as the design reference for that work. A generation row committed in the Room transaction, one
atomically moved JSON journal, and recovery at the outermost gate acquisition are all good ideas to carry
over.

### Is A-541s (sitting-fact carry) still worth porting?

Yes, it's worth porting, as a small, separately reviewed lane. The modelled facts (`tzOffsetSeconds`,
`startProgress`, `startSpineIndex`, `modeRaw`, `playbackRate`, `activeSeconds`, `deviceID`,
`rulesVersion`) are now typed fields of `BackupReadingSession` (`backup/BackupManifest.kt:200–207`), so
`carryUnknownRecordKeys` drops them from the overlay because they are "known". There is one way they get
lost. A session Room got before those columns existed has nulls. `BackupMergeService.kt` ~2063–2075 fills
them only when the incoming record is newer (`SyncMerge.shouldApplyIncoming`). The next Android export
then writes nulls over values iOS put in the folder. Two ways to fix it:

- (a) the 01029070 rule: carry a raw fact only when the typed value is null, the raw copy is not older,
  and the value type-checks;
- (b) a fill-only merge in `BackupMergeService`, like iOS `applyChapterTiming(…, fillOnly: true)`
  (`kudos-ao3-reader/Services/KudosBackup.swift:5267, 5368–5391`): fill null facts from any matched
  archived session whatever its stamp.

(b) fits iOS better and doesn't depend on the overlay stores, which A-567 P3 will replace.

---

## 2. `origin/android/tasklist-15-reports` (3 commits, Aug 5)

| Commit | Subject | Verdict | Evidence in merged tree |
|---|---|---|---|
| 3c0c1cc7 | close 10 items from the 15-issue cross-platform report | Partly present (8 present, 1 partly present, 1 missing) | **G** hard delete cleans dependents and writes tombstones: `works/WorkRepository.kt` `deleteDependents` (membership + annotation tombstones). **D1** the update check covers the whole library: `works/WorkUpdateChecker.checkForUpdates` (`workRepository.listSavedWorks()`). **B2** `collectLocalTagSuggestions` is wired into `search/SearchScreen.kt:269`. **C1** `SavedWork.datePublished/dateUpdated` + migration (`data/local/entity/WorkEntity.kt:84–85`, `KudosDatabaseMigrations.kt:260`), dates on remote rows (`ui/components/AO3ResultWorkRow.kt:321`, `SensitiveWorkRow.kt`). **E1** shake needs direction reversals: `support/ShakeDetector.kt` `REQUIRED_REVERSALS`/`countReversals`. **D2** availability sweep hardened, with its own screen: `works/WorkAvailabilitySweep.kt` (7-day recheck, 1500 ms spacing, 150 cap, cancellation), `settings/AvailabilitySweepScreen.kt`, `Routes.AvailabilitySweep`. **A5** scrub-origin tick: `reader/ReaderPositionCard.kt` `scrubOrigin`. **H1** batch select + scoped removal: `library/ScopedSelectionBar.kt`, used in `QueuePageScreen.kt:525` and `CollectionDetailScreen.kt`. **A1 Missing:** no `disablePageTurnsWhileScrolling` in `reader/readium/ReadiumNavigatorHost.kt`; worth porting, one line. **F partly present:** `update/ReleaseNotesPresentation.kt` exists but nothing calls it; `settings/SettingsPages2.kt` shows no notes; low priority, Android-only. Also touches `TASKS.md` (one row) |
| fe799218 | restore the real WebView scrollbar; refine detailed/search card stats | Partly present | Card stats superseded by the redesigned `ui/components/WorkStats.kt` (`listRowStats`, `ratingDisplayName`) and `AO3ResultWorkRow` (one Updated date via `WorkDetailDates`). **Scrollbar restore Missing:** no `restoreNativeScrollIndicators` or `isVerticalScrollBarEnabled = true` anywhere in `reader/`. iOS still has it (`ReadiumNavigatorContainer.swift` `restoreNativeScrollIndicators(in:)`), so porting it keeps parity |
| a2fc89d5 | bring the work card's stat row to parity with iOS | Partly present | The stat row (rating/category/warnings tri-state/completion, zeros shown, comments/bookmarks/hits) is superseded by `WorkStats.kt` `statusChips` / `WorkStatusChipRow` ("No Warnings", "Not Disclosed") and `listRowStats`. `AO3WorkCard.kt` no longer exists. **Missing:** its `ReadiumNavigatorHost` half, the `OnHierarchyChangeListener` that catches a new page's WebView for the scrollbar fix. Port it with fe799218 |

TASKS.md T-245 also lists this branch's "scroll/page-turn prefs" as still to decide. Those are the two
reader items above.

---

## 3. `origin/android/ios-parity-port-2` (18 commits, Aug 11–20)

TASKS.md T-245 already covers this branch. The merged tree ported most of it on purpose:
`data/local/KudosDatabaseMigrations.kt:238` notes that `hasGivenKudos` came from this branch and was
renumbered to v9→v10.

| Commit | Subject | Verdict | Evidence in merged tree |
|---|---|---|---|
| 4741d3d6 | Relicense to AGPL-3.0; sync README | Partly present (touches iOS, LICENSE, README) | `LICENSE` is AGPL-3.0; `README.md` gallery present; iOS `AboutView.swift:141, 271, 287` shows AGPL and credits MuPDF; Android `account/AboutScreen.kt:89` shows the AGPL text. **Missing:** Android's MuPDF `DependencyCredit` (the screen lists Jsoup, Readium, ao3_api only). Worth porting |
| b95337f5 | Restore full README screenshot gallery | Present (README/docs only) | `README.md:7–9`; `docs/assets/screenshot-*.png` |
| cbbb8044 | Use unmodified Gemini README screenshots | Present (docs only) | the four PNG blobs match `cbbb8044` exactly |
| 677df874 | finish MuPDF PDF-import engine port | Present | `works/converters/KudosMuPDF.kt`, `PDFWorkConverter(cacheDir)`, `android/app/src/main/cpp/kudos_mupdf.c`, `android/Scripts/build-mupdf.sh` (same blob), `.gitignore` jniLibs, `WorkImporter` cacheDir wired from `KudosAppContainer`, `AccountScreenCrashTest.kt`, `ImportedFileFormatTest` with `assumeTrue`. Its WorkDetailScreen `onAddToQueue` fix is superseded by the rewritten screen |
| 3feb5ea5 | Docs: backlog T-187 Kokoro TTS | N/A | TASKS.md only; later rewritten by 03d9fc22; T-187 means something else on the merged board (T-245 notes the clash) |
| fd54eefe | fix MuPDF JNI bugs found by Grok review | Present | `kudos_mupdf.c` (newer blob) has `NewString` with UTF-16, `PushLocalFrame` per page, `fz_var(doc/pages/stext/count)`; `PDFWorkConverter.convert/metadataLines` are `suspend` on `Dispatchers.IO` |
| ac35ccb5 | bump to 0.2.2 (versionCode 10) | **Missing** | `android/app/build.gradle.kts:57–58` is still `versionCode = 9`, `versionName = "0.2.1"`. The next release must be ≥ 11 / > 0.2.2 (see summary item 1) |
| 95bff5c7 | Docs: record T-188 MuPDF port | N/A | TASKS.md only; T-188 is a different task on the merged board |
| 03d9fc22 | Docs: record T-187 Kokoro TTS as done | N/A | TASKS.md only; Kokoro work is tracked under other IDs on the merged board (T-535c–j, T-593…) |
| a832848e | search/browse/tag results include restricted works for signed-in users | Present (stricter) | `network/ao3/search/AO3SearchRepository.kt` (authenticated client first; an authenticated refusal is never retried anonymously), `AO3BrowseRepository(authenticatedClient=…)`, `KudosAppContainer.kt:255, 359`, `AppNavHost.kt:1177` passes `container.searchRepository` |
| 9bb9a1c1 | Port hasGivenKudos | Present | `SavedWork.hasGivenKudos`, `WorkEntity.kt:27`, `MIGRATION` v9→v10 (`KudosDatabaseMigrations.kt:238–244`), `BackupManifest.kt:62`, OR merge in `BackupMergeService.kt:846/895/1329`, `WorkMetadataMerger.kt:87` |
| f32015f3 | clean up the hasGivenKudos landing | Present | no stray reasoning comments in `works/WorkDetailScreen.kt`; DB version is 16 now |
| 50fd3a93 | fix 3 gaps in hasGivenKudos | Present | `AO3WorkMetadataRepository(ao3Client, authRepository = authRepository)` (KudosAppContainer.kt:263); `WorkTagsRepository` passes `username` to the parser; `WorkRepository.kt:854` ORs `kudosGivenByCurrentUser`; `ReaderRepository.markKudosGiven` |
| 300a5565 | neutral toolbar icons unless active | Superseded | redesign `ui/subject/SubjectComponents.kt` `FilterButton` (primary ink when inactive, accent container + accent ink when active); `WorkListToolbarControls.kt` not needed |
| 6265aadf | Browse uses a two-column masonry grid | Superseded | Browse redesigned to follow iOS (`browse/BrowseCategoryPanels.kt`, `BrowseScreen.kt`); iOS Browse has no masonry grid |
| f8b8c81f | loading skeletons matching masonry and cover cards | Superseded | `ui/subject/SubjectSkeletons.kt` (`SubjectSkeletonList`, `SubjectSkeletonShape.Category` in `BrowseScreen.kt:152`) |
| bcdb6ed3 | reader chrome neutral unless TTS is active | Superseded | reader chrome rebuilt after iOS `ReaderChromeTopBar` (`reader/ReaderChromeTopBar.kt`, fan menu included); the old toolbar this tinted is gone |
| ee9dc880 | Work Detail hero overlay for the 2x2 status grid | Superseded | Work Detail rebuilt as version E (A-511, `77784cde`); neither the iOS nor the Android Work Detail uses the 2x2 grid now. The status marks live in `WorkSymbolTile.kt` / `WorkStatusChipRow` |
