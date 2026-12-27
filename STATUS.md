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
