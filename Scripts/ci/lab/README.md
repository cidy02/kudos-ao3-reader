# Unfinished work on the CI/CD pipeline (December 31, 2026)

This branch is `claude/ci-pipeline` at 3d410484 plus this folder. Nothing in the pipeline itself is unfinished or uncommitted.
Don't merge this folder: it's the workbench that planted mistakes on `claude/ci-pipeline-lab2`.

## Where two tests stand that failed by chance

**The pretended redirect (cause proven, fixed in 3d410484).** Run 53005516851, `Tests (rest)`: the test process crashed in
`AO3WritingWritePathAndCopyTests/removeMeAsCoCreatorDetectsOnlyCreatorThroughReal302RedirectChain`. The Mac's crash report shows
`URLSession.data(for:)` stopping because its task "finished" with no response. The test's `URLProtocol` said "finished" right
after `wasRedirectedTo`, which only the protocol for the new address may do. `TagAliasTests` did the same. Both are fixed. The old
way, repeated 600 times in run 53012889547, didn't crash again, so it is rare. Run 53012939184 repeats the new way 600 times and
plants a crash, to see whether the log now shows the crash report (`results.py`, `tell_crashes`).

**The sign-in (likely cause, fix in a692266e, not proven yet).** `SignInJourneyTests/maintenanceDoesNotSignTheReaderOut` failed in
run 52990630955, and it and `aSessionAO3EndedSignsTheReaderOut` in 52803029323. By reading `AO3WebLoginCoordinator`: when the
sign-in page takes over 25 seconds, the app shows AO3's page. After Cancel, the web view still reports the page that it stopped as
failed. If a new try has begun by then, the app counts that for a failure of the new try and starts over. Starting over stops the
page that was loading, which counts as a second failure, so the app gives up at once. The tests' second try now gets a web view of
its own. 24 ordinary sign-ins passed (run 53000217547). The proof is run 53015978690 (`slowsignin` in `breaks.py`): a sign-in page
that comes 40 seconds late, three times each way. Expected: `theSameWebViewAgain` fails within a second or so, `aWebViewOfItsOwn`
passes. If so, the app has a small bug as well: a reader whose sign-in timed out, and who cancels and tries again at once, sees
AO3's page in place of the quiet sign-in. It isn't fixed.

## What is left

1. A green full run on the last commit: 53012995806. When a job ends "not acquired by Runner", GitHub had no Mac within 15 minutes:
   run the failed jobs again.
2. The second outside review, and the choice between the two repairs of the launch crash. This branch has one of them (dc192ef6,
   e9b26138, fe63a570, b444c47a, d207073c, f209c665, c5ddd6b9), the phone build has another, and only one may land.
3. The owner's yes to land. After that, "Publish a build" works once it is on `main`, and "CI passed (pull request)" can be made a
   required check.

## The scripts

They hold the paths of the machine that they ran on (`/home/claude`, `/home/user`), so change those first.

- `to-lab.sh "<words>"`: the clean branch's files plus extra log output, as one commit on the lab branch. It doesn't push.
- `break.sh <set> "<words>"`: plants a set of mistakes from `breaks.py` on the lab, pushes, and pushes the revert with [skip ci].
- `breaks.py`: the sets. `healthy` and `deliver0` break nothing. `autopsy` reads a crash out of an earlier run's records.
- `keep-break.sh <minutes>`: follows the run in the file that `RUNS` names, and runs jobs again that got no Mac.
- `jobs.sh <run>`, `log.sh <job>`: every job of a run in a line each, and one job's log.
