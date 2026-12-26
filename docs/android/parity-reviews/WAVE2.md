# WAVE2: combining the wave 2 packages

Branch `claude/android-parity-wave2`, cut from `claude/android-parity-wave1` (2d90ed67).

## Merged, in order

1. SHELL-3 (ec0d5ae8): app-wide Undo and "Added to queue" toast centre.
2. DATA-8 (94e32814, then b594fe7d with its second review): large-backup streaming and iOS's
   archive limits.
3. DATA-3 (20d5b0d2): followed tags, tag aliases, saved series and Insights events; Room 17 → 18.
4. READ-3 (55803bcc): multi-chapter EPUB for HTML, plain-text and ZIP imports; converter version 3.
5. LIB-1 (2ede6373): Home weekly stats line.
6. LIB-2 (eb5e8153): empty Library state and toolbar gating.
7. DATA-4 (598c0366, cut from 82f70f9a, so a clean merge): queue sources, membership state and
   origin, session snapshot and chapter timing, smart-queue rules; Room 18 → 19; X-4 fix.
8. LIB-3 (0c5c7050): Library filter Authors facet and privacy pruning of every work facet.
9. READ-4 (a705b348): Read Aloud follow-along (page follows the voice, spoken-range mark,
   position saved from the voice).
10. WORK-4 (e14e824c): AO3 chapter links open the reader at that chapter; landing screen for
    id-only opens (signed-out, not found, retry).

LIB-3, READ-4 and WORK-4 were cut from a7f82a66. The only main file two of them share is
`reader/ReaderScreen.kt` (READ-4 speech follow and skip; WORK-4 the initial locator); the hunks are
separate.

DATA-3, READ-3, LIB-1 and LIB-2 were cut from 5984b3f4 (SHELL-3 plus DATA-8's first push), so each
was built and tested on SHELL-3 and the streaming export.

No textual conflicts. Places two packages touched, read after the merge:
- DATA-8 and DATA-3 both changed `BackupRepository.kt`, `BackupValidator.kt` and
  `SyncManifestPassthrough.kt`. DATA-3's four new lists are read into the export snapshot that
  DATA-8's streamed writer serialises, and its merge and tombstone steps sit in the import
  transaction, which DATA-8 did not change. Nothing crosses.
- LIB-1 and LIB-2 both pass the reading-log DAO in `AppNavHost.kt`, one to Home and one to the
  Library dashboard; the hunks are separate.

## Self-review notes

- SHELL-3: read `ActionToastHost.kt`. Undo re-asks its guard before drawing and before running,
  so a work hidden again by privacy cannot be restored from a stale toast; timing and TalkBack
  announcements match iOS `ActionToastCenter`. No screen calls it yet (each area moves its own
  toasts), and the "Undo toasts" row of `docs/REGRESSION_TEST_MATRIX.md` (a shared doc) still
  needs an Android line.
- DATA-8: a second review fixed two real bugs (export copy-out could leave a corrupt or truncated
  backup; a large manifest could fail silently). What is still weaker than iOS is listed in
  DATA-8.md: EPUBs over a third of the heap restore without their file, the manifest is parsed
  whole, overlapping entries and long names are not refused, and export cannot be cancelled
  early. The streamed stager is not yet used by folder sync.
- DATA-3: one deliberate difference from iOS (below) and saved series kept on the device.
- READ-3: rebuilt imports only fill empty metadata fields, where iOS overwrites; EPUB entries are
  stored uncompressed.
- LIB-1, LIB-2: notes list their spacing and toolbar-order differences and one owner question.

## CI

Each package passed its own run apart from tests on the known flaky list and plugin or Robolectric
downloads: SHELL-3 49705911355, DATA-8 49877872224, DATA-3 49887347699, READ-3 49879413433 and
49879413444, LIB-1 49880255775, LIB-2 49882943084.

Combined run 49960055446 on c28273d5: compile, lint (0 errors) and release packaging passed;
4,871 unit tests ran. The default job failed only on `CoverArtBackupTest` (a 5 s DataStore
timeout) and the Kokoro job only on `LibraryHistoryScreenTest` and `LargeTextScreensTest`, all
three on the known flaky list. Failed jobs were rerun.

DATA-4's own run 49971831527 on f6a39f36 passed both jobs (4,896 tests) on attempt 6; the earlier
attempts failed only on known flaky tests, mostly `LibraryHistoryScreenTest`, which also fails on
wave 2 itself.

DATA-4 self-review: read the 18 → 19 migration (CI's migration test checks it against the
committed 19.json) and the `SavedSearchDao` change from replace-insert to `@Upsert`, which matters
because a replace would delete the search and, through the new cascade, its queue links. Seven
decisions and two possible iOS issues are in DATA-4.md.

LIB-3, READ-4, WORK-4 runs: LIB-3 49995931689 (default job passed; Kokoro job only flaky tests and
a Maven Central 429), READ-4 49997110035 (both jobs passed on attempt 3), WORK-4 49993163978
(default job passed; Kokoro job only flaky tests and a Maven Central 429).

Self-review of the merge: read WORK-4's `ReaderScreen` hunk against READ-4's; a chapter link's
opening locator and the voice's page moves do not touch the same state. Each package's own
decisions are in its note. Possible iOS bugs they report: WORK-4 (a sign-in change during the
chapter-index read ends silently), LIB-3 (`hasUndeterminedRating` accepts an AO3 id from any host;
anonymous identities are offered as authors), DATA-4 (null year or series id clears another
device's value; `sourcesModifiedAt` set only by Replace).

Combined run with LIB-3, READ-4 and WORK-4: run 50209814424 on 98f66db2 ran the test JVM out of
heap after about 4,250 tests in the Kokoro job, so cdb231b4 forks a fresh test JVM every 150 test
classes (DECISIONS 2026-12-17). Run 50212523161 on cdb231b4: Kokoro job passed in full; default job
compiled, linted (0 errors), built the release and ran 4,934 tests, failing only on
`ActionParityFormsTest` and `CommentsViewModelDraftTest`, both on the known flaky list. Failed jobs
were rerun.

## Third batch: LIB-4, FIND-1, SHELL-7

Cut from 7ae664ee; no main file is shared between them, and each merged cleanly.
- LIB-4 (9b9d72fc): Library Select keeps the dashboard with iOS's list/carousel toggle; covered
  works can't be selected; Share in work menus; iOS's EPUB export sheet with Include Cover. Own run
  50222398278 passed.
- FIND-1 (587b2b2f): loaded-works ranking maths to iOS T-520 and the "Ranked N loaded works"
  caption. Own run 50216757083 passed.
- SHELL-7 (bb8d2cef): Welcome and sync-folder onboarding copy and layout. Own run 50216955600
  passed on attempt 2 (attempt 1: two flaky tests and `AccountShortcutsScreenTest`, a 15 s timeout
  in a screen SHELL-7 does not touch; added to the watch list).

Possible iOS issues they report: LIB-4 (70-character title cut can pass the 255-byte file name
limit with CJK or emoji; copies deleted as soon as the share sheet completes), FIND-1 (`isUnusual`
can overflow on `bookmarks * 100`; Momentum subtitle still describes the old absolute gain; the
seen-before count includes set-aside works), SHELL-7 (the Face ID line is chosen by the device name
"iPhone", so Touch ID iPhones are told Face ID and iPads are told nothing).

## Fourth batch: WRITE-4, READ-9, DATA-11

Cut from 46b2d918. The three agents were stopped by a usage limit after pushing their code, notes
and CI fixes but before reporting; I read their notes and last runs. Last runs: WRITE-4 50234323018
(only `ActionParityFormsTest`, `RemoteWorkActionsTest`, `WritingWorkActionsScreenTest` and
`CoverArtBackupTest`; the writing test timed out at 15 s in one job and passed in the other),
READ-9 50228008845 (only `LargeTextScreensTest`), DATA-11 50232962306 (only
`LibraryHistoryScreenTest` and `CoverArtBackupTest`). All on the known flaky list.

Shared files: WRITE-4 and DATA-11 both edit `SettingsHubScreen.kt` and `SettingsScreen.kt`
(WRITE-4 adds the Writing section's Rich Text toggle; DATA-11 changes the Account, Privacy and About
pages and a row's chevron); READ-9 and DATA-11 both edit `AppNavHost.kt`. The hunks are separate
and git merged them cleanly.

- WRITE-4 (e580c83e): Android `DraftSession`, the Rich Text WebView host and bridge v1 behind the
  beta toggle (off by default). Not done: the HTML mirror and caret, annotations (WRITE-6), the
  Format panel and keys bar (WRITE-5), native-feel items, journal persistence, paste as HTML.
- READ-9 (128fbab1): end-of-chapter and end-of-work cards. **Differs from iOS in placement:** iOS
  now injects the chapter card into the page's HTML (`ReaderChapterEndHTML`); Android draws both
  cards in the bottom chrome so saved positions stay exact. Reversal in READ-9.md.
- DATA-11 (3a13c799): Privacy "Data on this device" panel and clear rows, AO3 Account identity
  rows, About as iOS `AboutView`.

Possible iOS bugs they report: WRITE-4 (`writeSwitchCheckMismatch` pruning can delete the live
session copy when four or more copies exist), READ-9 (`ReaderChapterEndCard.swift` is dead code with
a stale comment), DATA-11 ("Clear Reading History" can move a queued, undownloaded work to Recently
Deleted, because `isProtected` leaves out Want to Read; Android spares queued works).

Combined run 50432416177 on 62dd22c2 (all fourth-batch packages): Kokoro job passed in full;
default job compiled, linted (0 errors), built the release and ran 5,080 tests, failing only on
`ActionParityFormsTest`, `CommentsViewModelDraftTest` and `OwnWorksScreenTest`, all on the known
flaky list. Failed jobs were rerun. The third batch's run 50225253176 on 46b2d918 had one job pass
in full and the other stop on a Maven Central 429 before its tests; it was rerun too.

The rerun of 50432416177 passed both jobs.

## DATA-6

DATA-6 (87f938cf, cut from d9785f7e, so a clean merge): the editor's crash-recovery copies travel in
backups and folder sync as iOS's typed `writingRecovery`; `documents` stays pass-through but merges
file by file by `modifiedAt`. Own run 50530402983 on a7c79348 passed both jobs on attempt 3 (earlier
attempts failed only on known flaky tests).

Self-review notes from reading DATA-6.md: names are checked against iOS's 64-hex shape before any
write, so an archive cannot write outside the recovery folder; apply never removes a copy (as on
iOS), which means a clear on one device comes back from another, reported as a possible iOS-side
design issue. Two Android choices differ from iOS: `mail/updates.json` keeps the newer file instead
of merging choices (Android does not read it), and Replace still drops the old overlay's data files.

The wave 2 run on ae5a679b (50536671978) failed only on flaky tests across its two attempts:
`CoverArtBackupTest`, `CommentsViewModelDraftTest`, `RemoteWorkActionsTest`, and
`ReaderFanMenuUiTest` (an uncaught exception left by an earlier test in the same JVM; added to the
watch list).

## Fifth batch: DATA-7, WRITE-5, WORK-8

Cut from ae5a679b. The first builders were stopped by a usage limit early on; WORK-8's left
uncommitted work, which its second builder reviewed and finished. Only `AppNavHost.kt` is shared
(WRITE-5's new local-document route, WORK-8's Inbox wiring), in separate hunks.

- DATA-7 (0f2c4bc7): the remaining merge rules (X-2, X-2b, X-2d, X-2f, X-3, X-5b, X-6, X-7, X-12,
  X-16) and the X-5 present-empty fixture. Own run 50572953277 passed first time. Two
  `docs/sync-fixtures` expected columns (a2 case 1, b3 present `[]`) are now stale; that folder is
  shared, so they are left for the owner.
- WRITE-5 (9036029b): first part of the whole-chapter editor (chrome, controller, notes sheet, local
  document route). Own run 50573046341 passed on attempt 3. Nothing navigates to the new route yet
  (WRITE-7/8); AO3 chapters still open the older field editor.
- WORK-8 (a02ab394): Inbox swipes, screen-reader actions, "…" menu with Inbox Settings on AO3,
  author lookups limited to one signed-in read at a time, capped at 128 works per account and
  session. Own run 50570803601 passed on attempt 2.

Self-review notes: DATA-7 reverses one earlier Android rule (adopted tombstones now take the signed
AO3 id and URL, as iOS) and X-16 reads the folder's original byte for byte on each sync-up, which on
a cloud folder can mean downloading a large original each run. WORK-8's lookups make no request for
a cached page shown because AO3 could not be reached; iOS still tries one.

Possible iOS bugs reported: DATA-7 (`knownChapterCount` accepts a present 0; `seriesPosition` can
never go down; `ao3SeriesID` stays local-first even in Replace), WRITE-5 (with the beta flag off, a
local manuscript still offers a working Rich Text button; save failures show a generic message),
WORK-8 (`AccountInboxSeeAllRow` can never appear; a cached Inbox page shown offline still starts a
read; an empty cached page doesn't say it's cached).

Combined run 50579918602 on 9e843a54: compile, lint (0 errors) and release packaging passed; 5,187
tests ran in each job. Failures were only `ActionParityFormsTest` (a 15 s wait timing out, in both
jobs) and `CoverArtBackupTest`, both on the known flaky list. `ActionParityFormsTest` now fails in
most combined runs; it needs a timing fix of its own (it is not part of any parity package). Failed
jobs were rerun.

The rerun of 50579918602 failed again only on flaky tests (fixed below for two of them).

## Sixth batch: TEST-FLAKES, WRITE-7, LIB-5, READ-10

Cut from 78e647b8. All four first builders were stopped by a usage limit; WRITE-7 and LIB-5 were
finished by second builders, and I committed READ-10's and TEST-FLAKES' notes from their worktrees
and runs. Only `SettingsRepository.kt` is shared (WRITE-7's goal and section keys, READ-10's page
turn key), in separate hunks.

- TEST-FLAKES (00c372f7): test-only fixes for `ActionParityFormsTest` (taps landed while the picker
  was still busy reloading) and two `CommentsViewModelDraftTest` tests (a real-thread parse racing
  the test scheduler). `CoverArtBackupTest` left as is, with candidate causes recorded. Run
  50583162111: the fixed tests passed in all four jobs of two full attempts.
- WRITE-7 (f732b277): Writing Studio shell, Overview, day log and daily goal, Start Writing, and the
  iOS tab rule; Start Writing opens WRITE-5's editor. Run 50610389841 attempt 3: only flaky tests.
  Attempts 1 and 2 each had one failure outside the list (`WorkDetailSaveForLaterTest`, connection
  pool closed; `PrivacyDataScreenTest`, LayoutNode not attached), neither in writing code; both are
  added to the watch list.
- LIB-5 (c5aaf8a0): queue membership states (New, In line, Waiting, Finished), Sort into line, the
  Sort New screen and Home queue row states, on DATA-4's columns with no schema change. The first
  run's three failures were tests that did not match iOS; the code was right. Run 50612150267:
  Kokoro job passed; the main job failed one flaky test per attempt.
- READ-10 (c63d02a9): edge taps, keys, Page Turn setting (None, Slide, Fast Fade) and chrome
  auto-hide. Run 50584117105: only flaky tests.

Self-review notes: LIB-5 sets `stateWasRecorded` on every state write the way iOS does (checked by
its second builder and in its note). READ-10 offers no Curl (Readium Kotlin has none); a Curl chosen
on iOS is kept and synced unchanged and turns as Slide. READ-10 leaves keys alone in scroll mode,
because Readium Kotlin's `goForward` there jumps a whole chapter.

Possible iOS bugs reported: WRITE-7 (local data size leaves out `Writing/day-log.json`; a clock set
back makes old Studio data look fresh), LIB-5 (a work in progress marked finished never leaves In
line; the bulk add enters even one work as New), READ-10 (the Page Turn hint and footer word the
same rule two ways).

Combined run 50619591712 on 7171e085: Kokoro job passed in full; the default job compiled, linted
(0 errors), built the release and ran 5,272 tests, failing only on LIB-5's
`QueueSectionsScreenTest.sortOpensSortNewAndKeepSortsTheWork` (the swipe hint checked a frame too
early). LIB-5 a5d7d209 makes that test wait for the hint, and is merged here. None of the three
tests TEST-FLAKES fixed failed.

Run 50622764079 on f65b1a95: LIB-5's `QueueSectionsScreenTest` passed in both jobs. The release
built and lint found 0 errors. Failures were `CoverArtBackupTest` and `RemoteWorkActionsTest` (known
flaky) and `NamedSubscriptionsBrowserTest`, a test unchanged since October that passed in the other
job; no package in this batch touched the subscriptions browser, so it joins the watch list.
Failed jobs were rerun.

## Seventh batch, the first under the new review process: READ-11, WORK-14, WRITE-8

Cut from eab4b0a9. Each had an independent adversarial review (`<ID>-REVIEW.md` beside its note):
READ-11 LAND on round 1 (four P3s); WORK-14 FIX (two P2s: a pseud change reset the tab, and a test
that could pass with the feature broken), fixed, then LAND; WRITE-8 FIX (three P2s: an import
cancelled by leaving Files left an empty manuscript, Work Files forgot a new manuscript after a
round trip, and Work Files had no privacy cover), fixed, then LAND. Their P3s are rows A-F09 to
A-F11 in `docs/android/TASKS_ANDROID.md`. No textual conflicts in the merge. Test forks went from
every 150 to every 100 classes in the same push.

Combined run 50725573789 on 0833333e: lint 0 errors, release built, 5,390 tests in each job. Failures:
`LibraryDashboardParityTest`, `Brief3caScreenTest` and `QueueSectionsScreenTest` (flaky list) and
`CoverArtUiTest.appearancePageCoversSectionScalesTo200PercentInDarkAndAllThemes`, which found a
switch already on in one job and passed in the other: it depends on state an earlier test in the
same JVM left behind. It is added to the flaky list and to a second TEST-FLAKES round (row A-047).
Failed jobs were rerun.

## Eighth batch: TEST-FLAKES-2, FIND-3, DATA-12, FIND-4

Cut from 5d550d20, each adversarially reviewed (`<ID>-REVIEW.md`): TEST-FLAKES-2 and FIND-3 LAND
on round 1; DATA-12 FIX then LAND; FIND-4 FIX, FIX, then LAND. No textual conflicts.

Combined run 50966284033 on c602bdde: **both jobs passed with no test failures**, lint 0 errors,
release built. This is the first combined wave 2 run with no failing test, after the second
test-fixing round.

## Ninth batch: SHELL-10, READ-12, FIND-5

Cut from 2cbb1c51, each adversarially reviewed (`<ID>-REVIEW.md`): all three LAND on round 1, with
P3s only. Their P3s are rows A-F16 to A-F19 in `docs/android/TASKS_ANDROID.md`; A-F19 is the
app-wide blank-rating audit that FIND-5's decision 1 asked for. No textual conflicts in the merge.

Combined run 51228406626 on 803bd092: **both jobs passed with no test failures**, lint 0 errors,
release built. Second fully green combined run in a row.

## Tenth batch: READ-13, DATA-14, SHELL-14

Cut from 73d5cd02, each adversarially reviewed (`<ID>-REVIEW.md`): all three LAND on round 1, with
P3s only, now rows A-F20 to A-F22. No textual conflicts in the merge.

Combined run 51430524351 on 1d6bc9ff: **both jobs passed with no test failures**, lint 0 errors,
release built. Third fully green combined run in a row.

## Eleventh batch: READ-14, SHELL-13, WORK-6

Cut from cabeab9f, each adversarially reviewed (`<ID>-REVIEW.md`; SHELL-13's file holds all four
rounds). READ-14 and WORK-6 LAND on round 1. SHELL-13 FIX (P2: another app could make Kudos read its
own private files through a `file:` path), then FIX (an encoded authority slipped past the new
own-provider check; a sheet in another window blocked imports), then FIX (a stopped window still
counted as on screen; one lock held across other apps' reads), then LAND. P3s are rows A-F23 to
A-F25. One clean auto-merge in `SettingsPages2.kt`, no conflicts.

Combined run 51691235715 on 9b3a54b0: "Build and unit tests" passed with no failures (lint 0 errors,
release built). The Kokoro job failed only flaky-list tests: attempt 1 `AO3ResultsParityComposeTest`
and `SettingsSet1ParityTest` (the Downloads footprint wait, A-F12); attempt 2 a Maven download outage
for Robolectric (infrastructure); attempt 3 `AO3ResultsParityComposeTest` again (5,655 tests, 1
failed). By the gate rule in LESSONS.md this passes, but that test failing twice in one run is why
TEST-FLAKES-3 (row A-060) now fixes it.

## Twelfth batch: PRES-1, DATA-16, TEST-FLAKES-3 (iOS work since the audit)

From `docs/android/IOS_DELTA_2026-12-25.md`. PRES-1 (iOS T-684, a live bug: Android marked a work
"no longer on AO3" whenever AO3's disabled EPUB download answered 404) FIX then LAND. DATA-16 (iOS
T-685: Folder Sync never deletes files it doesn't recognise, such as iOS's coming HTML copies) LAND
with one P2 fixed (the run after a recovery pruned another device's EPUBs), then LAND. TEST-FLAKES-3
FIX; the reviewer's two-line reorder applied. P3s are rows A-F26 to A-F28.

Combined run 51834421972 on 43b48ac8: **both jobs passed with no test failures**, lint 0 errors,
release built.

## Thirteenth batch: READ-18, WORK-16, HTML-1 (iOS work since the audit)

READ-18 (iOS's native end card) FIX: going forward from the card could skip a chapter's unlisted
files, and changing whether end notes are hidden reopened the book at the wrong page. Both are iOS
bugs too; Android fixed them and wrote them up for iOS in the note. Then LAND. WORK-16 (Work Detail
skeleton handoff) LAND. HTML-1 (HTML download guard, sanitiser and parser, wired into nothing) LAND,
with two memory limits recorded as conditions before anything calls it. P3s are rows A-F29 to A-F31.
One clean auto-merge in `ReaderScreen.kt`.

Combined run 52016975582 on 5eaf4b25: the Kokoro job passed. "Build and unit tests" attempt 1 failed
only `SettingsA66ParityTest` (flaky list: the DataStore rename race at teardown; 5,928 tests, 1
failed); attempt 2 passed. Lint 0 errors, release built.
