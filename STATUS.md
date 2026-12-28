# Status of the second Duet's work (from 27 December 2026)

One section per job. Each says the branch, the commit, what was fixed, the test result and what is left.
Nothing here is merged anywhere; landing waits for the owner's yes.

## Job 1: the four screen branches

Base for all four: `claude/kudos-iphone-redesign-74f213` at 8999ca50e. Test runs live on the throwaway branch
`claude/job1-ci` (no app code, never merge it).

| Branch | Commit | Compiles | Full tests | Review |
|---|---|---|---|---|
| claude/ui-lists | 760af7ab | running | running | round 1 running |
| claude/ui-reader | fc64588d | running | running | round 1 running |
| claude/ui-shell | 8d7b207f | running | running | round 1 running |
| claude/ios-target-latest | 5890a582 | running | running | round 1 running |

The hosted Mac has simulators up to iOS 27.2, so the last branch is compiled with its own minimum (27.3) and tested
with the minimum lowered for the run only.

## Job 2: the HTML versions

Base of the phone build: `claude/kudos-iphone-redesign-74f213` at 152fe51 (older than the tip). The reader branch already
contains the tip, 8999ca50e. Test runs live on `claude/html-phone-build-ci` and `claude/html-reader-parity-ci` (never merge them).

| Branch | Commit | Compiles | Full tests | Review |
|---|---|---|---|---|
| claude/html-phone-build | b1cd02f4 | waiting for a Mac | waiting for a Mac | round 43 fixed, round 44 under way |
| claude/html-reader-parity | 28d16e89 | waiting for a Mac | waiting for a Mac | phone build merged in, round 5 under way |

Run 52076022488 never got a Mac for the branch itself, so it tested nothing new. The 18 tests that failed in it are the
older base's own.

Round 42 (520f3016): one serious and about nine ordinary problems, all fixed. Its test run (52122420182) stopped at one compile
error, fixed in 77378c18, so its tests haven't run yet.

Round 43 (b1cd02f4): one narrow serious and about seven ordinary problems, all fixed, with about 20 new tests:

- "New chapters" now counts from the copy on this device. The old count syncs, so an Update on one device hid the badge on others.
- Hidden works: a rating AO3 raised only now counts at once in lists, subscription rows and the Following count.
- Failed loads: the background check no longer marks works as checked after a network or AO3 error.
- A chapter link to a chapter the copy doesn't have no longer blocks Read.
- A full disk stops a bulk download instead of asking AO3 for every work.

The merge into the reader branch had seven conflicts. Its own end-of-copy card now goes by the copy's count too, and the project
check for network sessions passes again.

Left: clean test runs on both, the lint baseline, and review rounds until nothing serious turns up.

## Job 3: the CI/CD pipeline

`claude/ci-pipeline` is the clean version (base 8999ca50e). `claude/ci-pipeline-lab2` is the lab: the same files plus extra
log output. Test runs and deliberate breaks happen there; never merge it.

| Branch | Commit | Compiles | Full run | Review |
|---|---|---|---|---|
| claude/ci-pipeline | 6ccbc9fe, [skip ci] | iPhone app, tests and Mac app: yes | not yet | round 2: pipeline done, tests to come |
| claude/ci-pipeline-lab2 | 513660c8 | run 52193289305 waits for a Mac | | |

**Round 1** (three fresh agents), fixed:

- A branch that passed could be merged into the redesign branch without the Mac app ever being built.
- "Installable build" was skipped on nearly every push, because Android was.
- The mail core's licence check left out the part that is linked into the app.
- MuPDF was fetched by a tag that can move. It's checked by commit now.
- A test that fails as a "known issue" counted as passed. It needs a reason in the list now.
- Tests that couldn't fail: sync deletes between devices with one shared key, a book lost in sync, a place or a download the
  app forgot to save, a made-up AO3 that took a session real AO3 ends, an update that switches Hide Mature off.

**Round 2** (one fresh agent on the pipeline; nothing serious found), fixed:

- Every test runs in a debug build. On the release branches the iPhone app is now also built as it's released, and started.
- A note pushed right after a change stopped that change's installable build, and then passed in its place.
- A push's green result could have answered for a pull request into main. The two have different names now.
- A hung test left no record. MuPDF and FluidAudio could move without a new look at their licence. A build that lost its
  widgets or its editor would have been handed out.

**Android:** its folder at this base fails one test and lint, so no branch could have passed. It's left out while the
folder is unchanged; any change to it brings the check back.

**Proven by a deliberate break on the lab (red for the planted reason, then reverted):** the CI's own scripts, the made-up
AO3's tests, the three small checks (file names, negated expectations, licences), invariants, Mac entitlements, SwiftLint,
shellcheck, actionlint, zizmor, crate licences, mail core tests and clippy, editor tests and the editor's copy in the app,
a job skipped without the plan saying so, and "CI passed" itself. New compiler warnings: seen red in run 52157903075.

**Left:** a green full run, the allowed skips and the test floor, the breaks that need a Mac (unit, integration and screen
tests, update from an older version, release builds, installable build), then review until a round is clean.
