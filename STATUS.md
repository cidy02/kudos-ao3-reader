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
| claude/html-phone-build | 520f3016 | running | running | round 42 done, round 43 next |
| claude/html-reader-parity | a978c8f1 | its test copy 7506660c did | 5,399 of 5,417 passed there | round 5 waits for the phone build |

Run 52076022488 never got a Mac for the branch itself, so it tested nothing new. The 18 tests that failed in it are the
older base's own.

Round 42 (five fresh agents) found one serious and about nine ordinary problems, all fixed in 520f3016 with about 30 new tests:

- Hidden works: Queue Storage listed them by name; subscription rows and the download bar could name a work AO3 had rated up.
- Deletes that sync: clearing history on one device could delete a work another device reads as HTML; a failed download could
  delete a work the reader had just kept.
- Failed loads: while AO3 had paused requests, three background checks marked works as checked, which hid new chapters.
- A copy that lacks AO3's newest chapters marked the work Finished.

Left: a clean test run, the lint baseline, round 43 and on until nothing serious turns up, then the reader branch.

## Job 3: the CI/CD pipeline

`claude/ci-pipeline` is the clean version (base 8999ca50e). `claude/ci-pipeline-lab2` is the lab: the same files plus extra
log output. Test runs happen there; never merge it.

| Branch | Commit | Compiles | Full run | Review |
|---|---|---|---|---|
| claude/ci-pipeline | see its tip, [skip ci] | not yet proven | not yet | round 1 done and fixed |
| claude/ci-pipeline-lab2 | 722e43a5 | queued for the Mac | queued | |

Run 52074701726, read: the iPhone build stopped at three integration tests that didn't compile (a closure whose only `try`
is inside `#expect` counts as one that can't throw). The other red jobs were already fixed on the clean branch.

Round 1 (three fresh agents), all fixed unless listed as left:

- A branch that passed could be merged into the redesign branch without the Mac app ever being built.
- "Installable build" was skipped on nearly every push, because Android was.
- With nothing to compare, Android wasn't looked at, and that counted as passed from then on.
- The mail core's licence check left out the part that is linked into the app.
- MuPDF was fetched by a tag that can move. It's checked by commit now.
- A test that fails as a "known issue" counted as passed. It needs a reason in the list now.
- Tests that couldn't fail: sync deletes between devices with one shared key, a book lost in sync, a place or a download the
  app forgot to save, a made-up AO3 that took a session real AO3 ends, an update that switches Hide Mature off.

Left: a compiled and green full run, the allowed skips and the test floor, every check proven by a deliberate break, then
review until a round is clean.
