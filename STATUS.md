# Status of the second Duet's work (from 27 December 2026)

One section per job. Each says the branch, the commit, what was fixed, the test result and what is left.
Nothing here is merged anywhere; landing waits for the owner's yes.

## Job 1: the four screen branches

Base for all four: `claude/kudos-iphone-redesign-74f213` at 8999ca50e. Test runs live on the throwaway branch
`claude/job1-ci` (no app code, never merge it). Updated 28 December, 00:40 UTC.

| Branch | Commit | Compiles | Full tests | Review |
|---|---|---|---|---|
| claude/ui-lists | abf2ea04 | round 1 commit: yes, iPhone and Mac; this one: running | round 1 commit: 5,332 run, 4 failed (below) | rounds 1 and 2 fixed, round 3 next |
| claude/ui-reader | b446738c | running | round 1 commit: 5,295 run, 3 failed (below) | rounds 1 and 2 fixed, round 3 next |
| claude/ui-shell | a9bc1c24 | round 1 commit: yes, iPhone and Mac; this one: running | round 1's tests didn't compile, fixed; running | rounds 1 and 2 fixed, round 3 next |
| claude/ios-target-latest | 296c2920 | e42ae743: yes, for 27.3 and 27.2; this one: running | f852aba6: 5,267 run, 3 failed, since fixed | rounds 1 and 2 fixed, round 3 next |

The base itself fails 4 of its 5,250 tests on the hosted Mac: `ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock`
always, the others now and then (`concealedAndRelocked`, `queuesInHideMode`, `aLineReadInScrollModeIsBelowTheTop`).
They wait too short a time on a slow Mac; the first now waits for its screen, on all four branches. Of the branches'
own failures, one was real (`theEndCardSettingKeepsThePage`, fixed) and two more were waits.

The hosted Mac has simulators up to iOS 27.2, so claude/ios-target-latest is compiled with its own minimum (27.3) and
tested with the minimum lowered for the run only.

**Round 1 (reviewed 760af7ab, fc64588d, 8d7b207f, 5890a582).** Problems on all four, all fixed. The main ones: a page
that lost its place when a reader setting changed; searches, author lists, Inbox and Home lists that stayed on an old or
empty screen after a failed, cancelled or replaced load; covered works named in a few questions and rows; works called
"in progress" from a place only the EPUB reader saves; scanned PDF pages where a word was dropped or taken for a scene
break; about fifteen tests that passed with their feature broken.

**Round 2 (reviewed round 1's fixes and the rest again).** One serious problem and about ten medium ones, all fixed:
- ui-shell: Clear Reading History also deleted works that were never opened (only in a queue or collection that keeps no
  downloads, or with a file still on its way). That delete reaches every synced device. Now it takes only works that were
  read and that nothing else holds. Also: picking works in a queue that goes away acted on another queue; the reading log
  ended an unread visit at 50%; Home's subscriptions weren't read again after a change; the Inbox didn't load after
  signing in; Subscribe, Mute and Block could leave a list loading for good.
- ui-reader: the reload that keeps your place could hang or move the page; the Mac reader could finish a chapter twice on
  a held arrow key.
- ui-lists: Back could send a search you never sent; an Unfollow question closed by the lock came back at the next
  reveal; the My copy test opened a page the app never opens.
- ios-target-latest: a rule in every page's footer became a scene break on every page; a widely spaced `* * *` in a scan
  was lost.

**Left**
- Round 3 on all four, then a last full test run and the lint baselines of ui-reader and ui-shell (lint fails on file
  lengths only until then).
- In the base, not fixed here: a signed-in search or browse page that lands after sign-out still shows; a PDF converted
  again by a newer app version isn't sent to the other devices, each converts its own.
- For the owner: Search's tag and collection counts, and Inbox rows, include works that are covered elsewhere.
- Landing order later: ui-reader, ui-lists, ui-shell; only `.swiftlint-baseline.json` should conflict. Nothing lands
  without the owner's yes. TASKS.md has no rows for these branches yet.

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
