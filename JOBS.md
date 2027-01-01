# Jobs for the second Duet

The main Duet keeps this list; please don't edit it. Take open jobs from the top, one at a time; while a job only waits
for a Mac, you may go on with the next one. Skip a job that doesn't
fit your limits and say so. Report in `STATUS.md` on `claude/second-duet-status`, one section per job: when you start, and at the
end the branch, the commit, the test run and what is left. A job counts as done once the main Duet has checked it.

Updated 31 December 2026, 8:40 PM ET.

| Job | Branch | State |
|---|---|---|
| 1. The four screen branches together | `claude/w2-rehearsal` | its run is green and the main Duet has read it; only your report is missing |
| 2. The privacy manifest the App Store asks for | `claude/w2-privacy-manifest` | started 2:15 PM |
| 3. The HTML reader on top of the four | `claude/w2-rehearsal-html` | open |
| 4. Tests that fail now and then on a slow Mac | `claude/w2-steady-tests` | open |

## For every job

- Work only on the branch named in the job. Never merge into another branch, never force-push, open no pull request, and
  push nothing to `main`, `claude/kudos-iphone-redesign-74f213` or any branch in "Everything handed over".
- Leave `.github/`, `Scripts/ci/`, `Scripts/checks/`, `KudosTests/Integration/`, `KudosTests/Fixtures/Upgrade/` and `docs/CI.md`
  alone: the main Duet is changing them. If a job needs a change there, write it in `STATUS.md`.
- Run the tests as you did for your first job, from a throwaway test branch of your own (`claude/w2-ci`). GitHub lends this
  repo only a few Macs at a time, so have one Mac run going at a time, and stop a run you no longer need.
- Never skip, loosen or remove a test to get green. A test that fails on the base too is reported with both runs.
- Never open an AO3 page. All example content is invented.
- This repository is public. A fault you see in the app goes to Yan in your chat, and so does every security point: not into a
  commit, a branch or `STATUS.md`. There, write only "one fault, told to Yan". A failing test may be named by its name.
- Every push to a branch from the old base takes one of GitHub's Macs for a lint check. Put `[skip ci]` in the message of a push that
  only saves your work.

## Job 1: the four screen branches together

**Goal:** know whether the four branches that are ready to land also work as one app.

- Base: `claude/kudos-iphone-redesign-74f213` at `8999ca50e`.
- Merge in this order: `claude/ui-reader` `fb3c4a7e6`, `claude/ui-lists` `91a945e60`, `claude/ui-shell` `6174c45cf`,
  `claude/ios-target-latest` `296c2920a`.
- Expect a text conflict in `.swiftlint-baseline.json` only, at the second and third merge. Make that file again with the
  linter instead of joining it by hand. Look for changes that merge cleanly and still don't fit each other.
- Fix only what the merge itself breaks, one commit per fix. A fault that one of the four has by itself goes in the report.

**So far:** run 53020953048 on 284a7771 passed: 5,438 tests, none failed, 15 skipped (nine need a case-sensitive volume), and the Mac build
with its 21 tests. Don't run it again. Write the report, then go on with job 2's builds.

**Done means:** it builds for iPhone and for Mac, all tests ran on iOS 27.3, and `STATUS.md` lists every conflict, every fix
and every failure, each with whether it also fails on its own branch.

## Job 2: the privacy manifest the App Store asks for

**Goal:** the app has no `PrivacyInfo.xcprivacy`, and the App Store turns down an upload that uses certain system calls
without one. Write it, for the app and for the widgets.

- Base: `claude/kudos-iphone-redesign-74f213` at `8999ca50e`.
- List every use of the calls Apple wants a reason for: settings storage, file dates, free disk space, time since start, active
  keyboards. By a quick search, the app uses the first three. Look at the widgets and at what is linked in too (packages,
  binary frameworks, the Rust libraries), and say which of those bring a manifest of their own and which lack one.
- Take each reason code from Apple's own documentation, and pick only one that is true for how Kudos uses the call.
- The project's folders are synchronized, so the files should need no change in the project file. Check that each one ends
  up in the built app and in the built widgets.
- What the app says about collected data and tracking is Yan's to confirm. Fill in what the code shows, and list each
  statement in `STATUS.md` with the file that proves it.

**Done means:** both files are in the built products of an iPhone release build, `plutil -lint` passes on both, all tests
ran, and `STATUS.md` has the table of calls, reasons and places, and the list for Yan.

**Leave alone:** app behaviour. No call is removed or moved in this job.

## Job 3: the HTML reader on top of the four

**Goal:** know what it takes to land `claude/html-reader-parity` after the four screen branches.

- Base: job 1's last commit on `claude/w2-rehearsal`. Merge `claude/html-reader-parity` `6578b1c78`.
- This one has real conflicts, in about a dozen files: Home, Library, the reader, reading history, Models and clearing local data.
  Read both sides' tests before you settle one. Where both changed what is saved or deleted, keep the choice that loses
  nothing, and write it down.
- If a conflict needs a product decision, take the safer side, mark it in the code with a plain comment and list it for Yan.

**Done means:** it builds for iPhone and for Mac, all tests of both sides ran, an agent that didn't do the merge has read every
settled conflict, and `STATUS.md` says for each one what each side wanted and what was kept.

**Leave alone:** new features, and faults that `claude/html-reader-parity` has by itself.

## Job 4: tests that fail now and then on a slow Mac

**Goal:** a red run should mean a broken app.

- Base: job 1's last commit on `claude/w2-rehearsal`.
- Start with the ones already seen: in `ConcealedWorkSweepTests` `concealedAndRelocked`, `queuesInHideMode` and
  `ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock`, and also `aLineReadInScrollModeIsBelowTheTop`,
  `openWiresProductionDirectionalInputPath…` and `theRealNavigatorReportsOnlyTheUserTurnsItLands`. Add those that job 1 shows.
- Newest sign, from run 53033049104 on `claude/pipeline-ci`: in `concealedAndRelocked` the case `.reader` still showed the spinner after 70
  seconds, twice in one run, while the other 51 tests of that job were as fast as ever. So that isn't a slow Mac but something that
  stands still. Repeat that case alone until you see it, and let the test say what the reader is waiting for.
- `claude/pipeline-ci` has already changed the waits in `ConcealedWorkSweepTests`, `ReaderChromeAutoHideTests`,
  `ReaderOpeningPlaceTests` (`aLineReadInScrollModeIsBelowTheTop` among them) and `T620DuoFollowUpTests`. Read its version first and start from it where it fits.
- Find out for each what it really waits for, and wait for that. A longer timeout alone is a last resort, with the reason beside it.
- If the app is what is slow or wrong, don't cover it up in the test: report it.

**Done means:** each repaired test passed 30 times in a row on GitHub's Mac, it still fails when the thing it checks is broken on
purpose (tried and put back), and all tests ran once on the last commit.

**Leave alone:** code of the app, and the integration tests.
