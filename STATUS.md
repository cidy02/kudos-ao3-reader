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
