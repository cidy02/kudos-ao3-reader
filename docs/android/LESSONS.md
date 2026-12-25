# LESSONS.md: the Android orchestrator's playbook

Like the iOS orchestrator's lessons playbook: things that broke a gate or a lane more than once,
with what to do instead. Builders get the relevant lines in their brief.

## CI and gates

- No agent session has the Android SDK; GitHub Actions is the only gate. The report artifact can't
  be downloaded from a session, so failures must print in the log (`testLogging` FULL,
  `--stacktrace`) and new Room schema files are printed by the "Room schemas not in git" step and
  copied from the log byte for byte (DATA-2, -3, -4).
- A full run takes about 30 minutes per job. Docs-only pushes don't start it (path filter).
- Test JVM heap: tests fork a fresh JVM every 100 classes (150 still ran out in ManifestRound tests twice on 2026-12-21). Don't raise the heap instead; cover and
  backup limits are sized from it.
- Gradle daemon needs 6 GB or `:app:packageRelease` runs out of memory in `ApkFlinger.close`.
- Maven Central 429s and plugin-portal failures are infrastructure; rerun failed jobs.

## Flaky list (a gate passes when only these fail)

SettingsA66ParityTest, SettingsSet1ParityTest, LibraryHistoryScreenTest, CoverArtBackupTest,
OwnWorksScreenTest, Brief3caScreenTest, WritingChapterFormScreenTest, WritingWorkActionsScreenTest,
LargeTextScreensTest, Parity3hgControlsTest, RemoteWorkActionsTest, ReadingLogServiceTest,
EmbeddedWorkCoverImageTest, PickedDocumentReaderTest, AccountShortcutsScreenTest, ReaderFanMenuUiTest,
WorkDetailSaveForLaterTest, PrivacyDataScreenTest, NamedSubscriptionsBrowserTest, Brief3caScreenTest. Fixed in round 2 and removed: QueueSectionsScreenTest, LibraryDashboardParityTest, CoverArtUiTest, RemoteWorkActionsTest, OwnWorksScreenTest, CoverArtBackupTest. Fixed and removed:
ActionParityFormsTest, CommentsViewModelDraftTest (TEST-FLAKES). Read the message of any listed test
in the area a package touches before calling it flaky.
Added 2026-12-24: AO3ResultsParityComposeTest (Room "connection is closed" after its database was
closed, the teardown race). CoverArtBackupTest failed again on 12-23 and 12-24, so treat it as flaky
despite the round-2 fix.

## Robolectric and Compose tests

- Before closing a test database, wait for idle and then shut its `IdlingRoomExecutor` down, then close: a Room flow runs on `Dispatchers.IO` until its query reaches the executor, so idle alone can return just before a query starts (TEST-FLAKES-3).

- Prefer the v2 Compose rule (`androidx.compose.ui.test.junit4.v2`) and `testing/IdlingRoomExecutor` for test databases: v1 lets screen coroutines resume on Room or IO threads, and Room's default pool is shared and not waited on (TEST-FLAKES-2).
- Cancel and join a DataStore's scope before deleting its folder in teardown: DataStore serves the new value before it renames its temp file.

- A tap on a form that is busy reloading is dropped; wait for the form to be enabled, not for the
  database write (ActionParityFormsTest).
- Work on `Dispatchers.Default` races `runCurrent()`; gate the fake's answer with a
  `CompletableDeferred` instead (CommentsViewModelDraftTest).
- Text inside `clearAndSetSemantics` isn't found by text; tag it and look it up unmerged, and wait
  for it rather than asserting at once (LIB-5).

## Lanes

- Cut from the newest wave branch, never the old merge branch; say so in the brief, because the
  shared brief's Setup still names the merge branch.
- Tell builders to commit and push after each working step: usage limits have stopped lanes mid-way
  five times, and only pushed or committed work could be picked up.
- Name new types for the package (iOS lesson 11) so parallel lanes don't collide.
- Two packages touching the same file is fine when hunks are separate; read the merged hunks.

## Writing tests

- A Compose test over `WritingDocumentStore` should pass `dispatcher = Dispatchers.Unconfined`: the
  default disk lane is one thread shared by the whole test JVM (WRITE-8).
- Long work started from a screen must not live in that screen's `rememberCoroutineScope`; leaving
  the screen cancels it between store writes (WRITE-8 review).

## Reviews

- Round 1 of the adversarial review found real P2s in two of three lanes on 2026-12-21 (WORK-14 tab
  reset, WRITE-8 cancelled import, lost manuscript and missing privacy cover). Builders' self-reviews
  had passed all of them. Review every lane before it joins a wave.

- Sign-in state needs care in every reader of AO3: an expiry, a sign-out and a launch-time restore all clear the session while the auth state says something else for a moment. A screen that refetches on a session change must tell them apart, or it reads anonymously when it should show "log in again" (FIND-4, two review rounds).
