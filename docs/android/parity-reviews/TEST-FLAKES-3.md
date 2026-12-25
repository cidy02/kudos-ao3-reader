# TEST-FLAKES-3: AO3ResultsParityComposeTest's closed-database failure

Test-only. `AO3ResultsParityComposeTest.fandomUsesTheSharedHeaderRowsAndPagerWithTheExistingBrowseRequest`
failed in the Kokoro job with "Cannot perform this operation because the connection pool has been
closed": on FIND-5's branch (12-22), SHELL-13's branch (12-24) and attempts 1 and 3 of wave 2's
combined run 51691235715 (12-24). Its database ran its queries on Room's JVM-wide IO pool, which the
Compose rule does not wait for, so a library read the fandom screen had started could still be running
when the test's `finally` closed the database.

Change: the test's database now uses `IdlingRoomExecutor` (as TEST-FLAKES-2 did for other screens),
registered with the Compose rule, and the `finally` waits for idle before it closes the database,
then unregisters and shuts the executor down. No production code changes.

Not verified: that this removes every cause. The failure was intermittent, so one green run proves
little; it stays on the LESSONS flaky list until several combined runs pass without it.

Self-review: same pattern as `ReaderFontSectionTest` and `QueueSectionsScreenTest`; the other tests in
this class use no database.

## Fix round 1 (after an adversarial review, FIX)

The review (`TEST-FLAKES-3-REVIEW.md`) found the remaining window: `FandomWorksScreen` calls
`observeSavedWorks()` without `remember`, so each recomposition restarts the library flow, and that
flow runs on `Dispatchers.IO` (`WorkRepository.decorated`) until its query reaches Room's executor.
`waitForIdle()` can therefore return just before a fresh query is handed to the executor. The
`finally` now shuts the executor down before closing the database, so running work finishes and any
later query is rejected and cancelled instead of starting under `close()`. The production cause
(the whole-library query re-run on every recomposition in `FandomWorksScreen.kt` and
`AuthorWorksScreen.kt`) is follow-up A-F26.
