# CI: what every push has to get past

`.github/workflows/ci.yml` runs on every push and pull request. Look at one result: **CI passed**. It fails when any job
failed, when one was skipped without the plan saying so, and when a single test is unaccounted for.

## What was not checked before (December 2026)

Before this, a push to GitHub got SwiftLint and one look at the Mac app's signing settings. Everything else ran on one
Mac, by hand (`Scripts/verify.sh`), or not at all:

| Nothing on GitHub checked | Now |
|---|---|
| that the app and its tests build, or add no compiler warning | Build for iPhone |
| the unit tests, and that all of them ran | Tests, CI passed |
| that fonts whose names differ only in case are kept apart (skipped unless a special disk is mounted; six had gone out of date) | Tests |
| sign in, search, download, reading, kudos, comments, sync and backup from end to end | Integration tests |
| that a library from an older version opens | Integration tests, Tests |
| the Rust mail core and the editor | Mail core, Editor core |
| that the editor inside the app is the one in `editor-core/` | Editor core |
| the Mac app and the iPhone app as they are released, rather than as debug builds | Release builds |
| licences and known vulnerabilities of what the app is built from | Checks, Dependencies |
| secrets in a commit | Checks |
| that an installable build comes from a commit that passed | Installable build |

Still only by hand: how it looks and feels on an iPhone, Face ID, the real Keychain, Read Aloud's sound, and AO3 itself.
Tests run only in an iPhone simulator, so the five that are compiled only for the Mac don't run here:
`ReaderControllerM8Tests` (the Mac reader opens no other files) and `EntitlementReleasePinTests` (the Mac app's
permissions, which `Scripts/check-macos-release-entitlements.sh` checks here too). They're marked in `Scripts/ci/tests.txt`.
CI never contacts AO3, so it can't notice that AO3 changed a page (`Scripts/check-otwarchive-drift.sh` watches AO3's
public code for that).

## Where a check runs

The scripts that judge a run (`Scripts/ci/results.py`, `Scripts/ci/tests.txt`, `Scripts/ci/skips-allowed.txt`,
`Scripts/ci/asks_less.py`) need no Mac, so the check before a landing can ask the same questions as GitHub.
`Scripts/verify.sh` doesn't do that yet.

| Where | When | What |
|---|---|---|
| The owner's Mac | before every landing, on the merged result | the build, every test but those with the made-up AO3 and, without `Scripts/test-casefold-fonts.sh`, the case-sensitive ones, and the Mac app. About 8 minutes. |
| GitHub, Linux | every push to every branch | the checks that need no Mac. About a minute. |
| GitHub's Macs | the trunk after each landing, `landing/` branches, a branch whose name ends in `-ci`, pull requests, and once a night | everything again on a clean machine; on the trunk, on `landing/` branches and at night also the release builds |

GitHub's Macs are not asked for on every push: in December 2026 a third of the attempts got none, and a full run took
66 minutes. A worker without a Mac of its own ends its branch's name in `-ci`. On any other branch the
last job is called **"CI passed (Linux only)"**, and it says nothing about the app's tests. The nightly run is for the branch that
GitHub shows first (Settings, General, Default branch), and starts only once this workflow is there. Today that is `main`.

**Three lists merge as sets.** `.swiftlint-baseline.json`, `Scripts/ci/tests.txt` and `Scripts/ci/compiler-warnings.json`
get a line from every branch. Run `python3 Scripts/ci/merge_lists.py install` once per clone, and again when that script changes,
and git there merges them by itself. GitHub's own merge of a pull request still reports conflicts in them. `Scripts/ci/asks_less.py <earlier commit>` says what a change lets CI ask less: a test that went,
one more allowed skip, one more excused mistake, one more `swiftlint:disable`. It names a changed setting or script of the checks, for somebody to read.

## The jobs

| Job | Where | What |
|---|---|---|
| What this change needs | Linux | `Scripts/ci/plan.py`. GitHub's Macs are asked for only where the table above says. There, a push that changes only prose since an earlier commit that passed skips the Macs. Android runs only when `android/` changed. It's on hold: as long as the folder is as it was on December 27, 2026, when one test and lint failed there, the job is left out and the plan says so (`ANDROID_ON_HOLD`). On `main` and the redesign branch an earlier commit counts only if its run made the release builds too, so merging a branch that passed still makes them. With nothing to compare, everything else runs. |
| Checks | Linux | the CI's own scripts, small checks, invariants, SwiftLint, scripts and workflows, secrets |
| Dependencies | Linux | licences and known vulnerabilities. A new vulnerability warns on a branch and stops a build from being handed out. The lists don't know the libraries that MuPDF brings along, only MuPDF. |
| Mail core, Editor core | Linux | their own tests |
| Build for iPhone | Mac | one build, used by every test job |
| Compiler warnings | Linux | fails when that build gave a warning that isn't in `Scripts/ci/compiler-warnings.json`. The tests run all the same. |
| Tests | Mac | shares from `Scripts/ci/shares.txt`; a suite nobody named runs in `rest` |
| Integration tests | Mac | the unchanged app against a made-up AO3 (`Scripts/ci/fake-ao3`), one evening tapped through on screen, and a start on an older library |
| Release builds | Mac | the Mac app with what it may do, and the iPhone app without debugging, started on an older library. Only on `main`, on the redesign branch, on `landing/` branches, for pull requests into the first two, and at night: there are only a few hosted Macs |
| Android | Linux | build, unit tests and lint |
| CI passed | Linux | `Scripts/ci/results.py` and `Scripts/ci/gate.py` |
| Installable build | Mac | only on `main` and the redesign branch, only after CI passed, from pinned source without a cache |

**The made-up AO3.** On the runner AO3's names lead to the runner itself (`Scripts/ci/block-ao3.sh`), where a small server
answers with invented works. The app keeps its real addresses. A test that asks for a page the server doesn't know fails.

**How a red run can't look green.** The tests that exist are listed first, and each must have a result for this commit.
They must be the ones that `Scripts/ci/tests.txt` names, so a test that is deleted, or stands behind an `#if` that doesn't
hold, is missed even if another one came meanwhile. A test that is skipped, or
fails as a "known issue", must be in `Scripts/ci/skips-allowed.txt` with its reason, and has to go from there once it
passes. A crashed test process fails the run even if Xcode's last line is
cheerful. Failed tests aren't tried again.

## When something is red

- **A test:** the job's log names it with its reason. The whole record is under the run, "failed-…", for 7 days.
- **A test that "timed out waiting", and only here:** GitHub's Macs can be many times slower than yours. A wait should end as soon
  as it has what it waits for and give up after 30 seconds, not 2 or 3. Never fix it by trying the test again.
- **A Mac job "cancelled" with no log:** GitHub had no Mac to give within 15 minutes ("not acquired by Runner"), or the job ran out of time.
  Use "Re-run failed jobs", within a week: until then the build is kept.
- **Green, and the summary says "Failed in an earlier attempt":** a job failed or was stopped, and passed when it was run again.
  If that was a test, it isn't repaired. Look at it as if it were red.
- **SwiftLint, right after a merge:** both sides made the same long file longer, so neither side's entry fits any more. Shorten it, or
  make the baseline again on the merged code: `swiftlint lint kudos-ao3-reader --write-baseline .swiftlint-baseline.json`.
- **A run "cancelled" on the trunk, after several landings in a row:** GitHub keeps one run going and one waiting, and a newer push
  takes the waiting one's place. Its code is tested in the newer run. A `landing/` branch with a name of its own gets a run of its own.
- **"GitHub's Mac no longer has Xcode …":** the version is named in `.github/actions/mac-setup/action.yml`. Name the new one in a
  commit of its own, with what its new warnings need.
- **Nothing ran at all:** the message of the last commit says `[skip ci]`. GitHub then starts no run, for a pull request
  either, and "CI passed" never comes. Keep those words out of a squash merge's message.
- **New compiler warning:** the job Build for iPhone lists it. Fix it. If it has to stay, download `build-log` from the run, run `Scripts/ci/compiler_warnings.py write build.log /Users/runner/work/kudos-ao3-reader/kudos-ao3-reader`, and say why.
- **The list of tests** (after adding, renaming or removing one): run `python3 Scripts/ci/test_list.py write`, look at what
  changed in `Scripts/ci/tests.txt`, and commit it with the tests. It needs no Mac. If a test went on purpose, say why.
  A test that CI can't build stays in the list with its reason.
- **A dependency's licence:** `Scripts/checks/dependency-licences/licences.txt` says what to do. For a Rust crate it's
  `kudos-mail-core/deny.toml`.
- **A known vulnerability:** the log only counts them. Run `Scripts/ci/advisories.sh` for the list, update the package,
  or write into `osv-scanner.toml` why it doesn't matter here. If the lists didn't answer, run the job Dependencies again.
- **A made-up secret in a test:** add its exact words to `.gitleaks.toml`, never a folder.

## Adding a check

A mistake that was made twice becomes a small check with a sample of the mistake: `Scripts/checks/README.md`.

## Handing out a build

"Installable build" leaves `Kudos-<version>-<build>-<commit>.ipa`, `build.json` and `SHA256SUMS` under the run for 90
days, and beside them "Symbols", without which nobody can tell where in the code that build crashed: keep that file for as long as
someone uses the build. The number is the count of commits on the redesign branch; a build from anywhere else has a dot and the
commits since (`Scripts/ci/build_number.py`). The workflow "Publish a build", started by hand with the number of that run, puts it on the releases page. It
refuses a run that didn't pass. GitHub shows the button for it only once the workflow is on `main`.

## Security

- Every job may only read the repository. The one exception, "Publish a build", is started by hand and runs no code of
  the repository.
- There are no secrets in this repository's Actions, so a pull request from a fork has nothing to take.
- Every action is pinned to a commit and every tool to a checksum (`Scripts/ci/tools.sh`).

## For the owner to decide

1. **Protect the branches.** Settings, Branches: require "CI passed (pull request)" on `main` and the redesign branch.
   Without it, CI only informs. With it, every change to them has to come by pull request: GitHub then refuses a push,
   also of a merge made on your own Mac. (The name differs from a push's "CI passed" because a push to a feature branch
   makes no release builds.) After pointing a pull request at another branch, close and reopen it, or the old result stays.
2. **Whether to approve runs of outside contributors** each time (Settings, Actions, General): suggested, "Require
   approval for all outside collaborators".
3. **TestFlight.** It needs a paid Apple Developer account, the app registered in App Store Connect, and an App Store
   Connect API key. The key would go into a GitHub environment named `testflight` that only `main` can use and that asks
   you before every use, never into the repository. The upload would be one more job after "Installable build". Before
   that, MuPDF (AGPL) has to be replaced: its licence and the App Store's terms don't go together.
