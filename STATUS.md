# Status of the second Duet's work (from 27 December 2026)

One section per job. Each says the branch, the commit, what was fixed, the test result and what is left.
Nothing here is merged anywhere; landing waits for the owner's yes.

## Everything handed over

**December 31, 2026, 1:51 PM ET.** All four jobs now belong to the main Duet, on the owner's word of today. From this commit on, the
second Duet pushes nothing to the branches in this section and starts no runs there. Nothing it set up can push to them by
itself. Where an older section below says something else, this one counts.

### Last commits

| Job | Branch | Last commit | What it is |
|---|---|---|---|
| 1 | `claude/ui-reader` | fb3c4a7e | ready to land, first |
| 1 | `claude/ui-lists` | 91a945e6 | ready to land, second |
| 1 | `claude/ui-shell` | 6174c45c | ready to land, third |
| 1 | `claude/ios-target-latest` | 296c2920 | ready to land |
| 1 | `claude/job1-ci` | 9efde50a | test runs only, never merge |
| 2 | `claude/html-reader-parity` | 6578b1c7 | ready to land; contains the phone build and 8999ca50e |
| 2 | `claude/html-phone-build` | 3c8942ec | done, contained in the reader branch |
| 2 | `claude/html-reader-parity-ci` | 09cf5731 | test runs only, never merge |
| 2 | `claude/html-phone-build-ci` | 06c8533c | test runs only, never merge |
| 3 | `claude/ci-pipeline` | 3d410484 | everything is committed; no full run yet on this commit |
| 3 | `claude/ci-pipeline-lab2` | 6eb3681b | the lab, every planted mistake undone, never merge |
| 3 | `claude/ci-pipeline-lab` | c05445b0 | the first lab, not used any more, never merge |
| 3 | `claude/w2-ci-unfinished` | 4cb1df1a | 3d410484 plus `Scripts/ci/lab`: the lab's scripts and a README; never merge |
| 4 | `claude/iphone-motion` | 43b498fb | done; base b8c5a67c |
| 4 | `claude/iphone-motion-ci` | c5259e8e | test runs only, never merge; every push there starts a run |

There is no `claude/w2-motion-unfinished`: job 4 had nothing unfinished.

### Jobs 1 and 2: in the middle of nothing, no runs going

Left for job 1: landing, with the owner's yes. The three `ui-` branches contain rd-feel1, which the owner wants to try first. The
four together were never compiled as one: that is the second Duet's first job as a worker, on `claude/w2-rehearsal`.

Left for job 2: landing, with the owner's yes. Before HTML copies may be switched on outside test builds, the Mac's HTML reader
needs a try by hand, and an outside review.

### Job 3: in the middle of two tests that failed by chance

**The crash: cause proven, fixed in 3d410484.** In run 53005516851 the test process crashed in
`AO3WritingWritePathAndCopyTests/removeMeAsCoCreatorDetectsOnlyCreatorThroughReal302RedirectChain`. The Mac's crash report shows
`URLSession.data(for:)` stopping because its task finished without a response: the test's pretended redirect said "finished" too
early. `TagAliasTests` did the same; both are fixed. The old way, repeated 600 times (run 53012889547), didn't crash again, so it's rare.

**The sign-in test: likely cause, fixed in a692266e, not proven.** `SignInJourneyTests/maintenanceDoesNotSignTheReaderOut` failed in run
52990630955, and with `aSessionAO3EndedSignsTheReaderOut` in run 52803029323. When a sign-in page takes over 25 seconds, a second try in
the same web view seems to give up at once. The tests' second try has a web view of its own now. To do next: read run 53015978690.
`theSameWebViewAgain` should fail there and `aWebViewOfItsOwn` should pass. If so, the app has a small bug too: a reader who cancels a
slow sign-in and tries again at once sees AO3's page in place of the quiet sign-in. That isn't fixed.

**Runs still going at 1:51 PM ET.** Nobody follows them any more. A job that gets no Mac within 15 minutes ends, and has to be run again.

- 53012995806: the full run on 3d410484, the one that has to be green.
- 53012939184: the redirect tests 600 times, plus a planted crash, so red is expected. See whether the log shows the crash report.
- 53015978690: the late sign-in page. Red is expected, as said above.

**Left:**

1. A green full run on 3d410484. The last fully green one is 5f30dfda (run 52963491717: 5,319 tests, 10 named exceptions).
2. A review of the four commits since then (fe293c3c, 1bbbd5fd, a692266e, 3d410484). Only their writer has read them.
3. Astra 6.3's second look, at `git diff 2b9585a4 3d410484`. The owner has the brief in the second Duet's chat.
4. The owner's choice between the two repairs of the launch crash, this one or the phone build's. Only one may land. If it's the
   phone build's, revert c5ddd6b9, f209c665, cc134717, d207073c, b444c47a, fe63a570, e9b26138 and dc192ef6, in this order, point
   `UpgradeFromOlderLibraryTests` at the other repair, and take out `OlderSavedSearchesTests` and `LibraryAtLaunchTests`.
5. Astra's three smaller points: the backup test goes around Settings' export, restoring twice could hide duplicates, and a
   search that is tried again could lose part of its words.
6. The owner's yes to land.

**Seen in the app, not fixed:** an unfinished AO3 work imported as a file shows as finished; all saved links share one identity after
the update from `main`; a signed-in reader without AO3's "always show adult" gets AO3's notice in place of an adult work in chapters.
From reading only: a favorite can get lost when two libraries become one, and a cleared book can come back from the sync folder.
For the owner: uniffi, in the mail core, is under MPL-2.0 and isn't in the app's licence notices.

### Job 4: in the middle of nothing, no runs going

The last run is 52990609337, on 43b498fb: of 5,410 tests 5 failed, and 4 of those passed when run again. The one left is
`ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock` in `ConcealedWorkSweepTests`, which checks too soon on a slow Mac. It fails
on 8999ca50e too, and `claude/ui-lists` has a longer wait for it (bd6817fc).

**Left:**

1. Merge it with the phone build on the owner's Mac and run all tests there, before any install.
2. The feel and VoiceOver on a real phone, and the owner's yes. This branch contains rd-feel1 too.
3. Two rare cases at the very edge of the screen, left as they are: a finger there while the sidebar closes, or while a late book opens.
4. 120 pictures a second on Pro phones: needs a change in the project file.
5. An outside review: Astra hasn't seen it.

### Who did the work

The co-author lines of the commits on `claude/ci-pipeline` and `claude/iphone-motion` name the model that wrote the last work on jobs 3 and 4.
The same model reviewed it, with no switch to another. Astra 6.3 reviewed job 3 at 2b9585a4.

## Worker jobs, from `JOBS.md`

Test runs for these live on the throwaway branch `claude/w2-ci`; never merge it.

### 1. The four screen branches together: `claude/w2-rehearsal`

**Done January 1, 2027: the four work as one app.** Branch `claude/w2-rehearsal`, last commit 284a7771, on 8999ca50e. Started
December 31, 2:00 PM ET.

| Merge | Commit | Conflict | Kept |
|---|---|---|---|
| `claude/ui-reader` fb3c4a7e6 | 55a7bab1c | none | |
| `claude/ui-lists` 91a945e60 | 2dcb454c6 | `.swiftlint-baseline.json` | made again with SwiftLint 0.65.1 |
| `claude/ui-shell` 6174c45cf | bd11c7349 | `.swiftlint-baseline.json` | made again with SwiftLint 0.65.1 |
| `claude/ios-target-latest` 296c2920a | 284a7771b | none | |

- **Changes that merge cleanly and might not fit:** four files hold text from more than one branch, all in
  `Features/WorkDetail/` (`AO3WorkActionsMenu`, `AO3WorkActionsModel`, `WorkDetailFactsSections`, `WorkDetailView`). Read by
  hand, as were the callers of what one branch changed and another uses: everything fits. No type or file name exists twice.
- **Fixes:** none were needed, so there is no fix commit.
- **Test run** [53020953048](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53020953048): the iPhone app and the Mac app
  build. On iOS 27.3, 5,438 tests passed and none failed, in one go, with no second try. 15 were skipped, the same as on the base: nine
  need a case-sensitive disk, six run only by hand. The one known issue is T-615 (the simulator finds no names in a text). On
  the Mac, the 21 reader tests passed. The lint check is clean.
- **Failures:** none, so nothing to compare with the branches. The tests that fail now and then on the base (job 4) passed here.
- **Left:** nothing. When these land for real, the two lint lists have to be made again in the same way.
- Made and read by Claude Opus 5.6.

### 2. The privacy manifest: `claude/w2-privacy-manifest`

**Done January 1, 2027, 12:40 PM ET** (started December 31, 2:15 PM). On 8999ca50e, last commit 09445f8f: `kudos-ao3-reader/PrivacyInfo.xcprivacy`,
`KudosWidgets/PrivacyInfo.xcprivacy` and `KudosTests/PrivacyManifestTests.swift`. No change in the project file and none in the app's code.

- **Release build:** done, in run [53137719525](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53137719525) (job "release"; I stopped the
  rest of that run to start it again with a newer commit of job 3). Both files are in the built app and in its widgets, and
  `plutil -lint` passes on both.
- **All tests**, iOS 27.3, in run [53155309983](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53155309983): 5,253 run, 5,235 passed,
  15 skipped, 1 known issue, 2 failed. The three new tests passed. Both failures are the base's own, from job 4's list: the base alone fails
  them in run [52123626972](https://github.com/cidy02/kudos-ao3-reader/actions/runs/52123626972).
  - `concealedAndRelocked`, case `.linkedReader`: passed when run again.
  - `ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock`: failed again, as it always does on the base.
- **Mac:** the test target of 8999ca50e doesn't build for the Mac (`ReaderSpeechTuningTests`, `WritingLargeChapterLayoutTests` import iPhone-only
  modules; the screen branches have repaired that). So I built the Mac app only
  (run [53166471183](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53166471183)): it builds, and the same file is inside it, valid.

**Calls, reasons and places.** The reasons are from Apple's page for `NSPrivacyAccessedAPITypeReasons`.

| Kind of call | Reason | Where |
|---|---|---|
| Settings storage | CA92.1, only this app reads it | `UserDefaults.standard` and `@AppStorage` in about 150 files of the app; no suite is shared. Readium's navigator has one too |
| File dates, own files | C617.1, files in the app's containers | `GeneratedCoverArtLoader`, `ChapterLengthCache`, `WritingTextRecovery`, `BackupAppState`, `KokoroVoiceBlend`, `TTSDownloadManager`, `WorkEPUBExportSheet`, `AO3HTMLDownloadCommit`; in the linked libraries `stat` in MuPDF, sherpa-onnx and onnxruntime, and the dates that the Zip package writes |
| File dates, the reader's files | 3B52.1, files and folders the reader picked | `UserDocumentImport` (an import), `FolderSyncService` (the Sync Folder), `KudosBackup` (a backup file); ReadiumZIPFoundation says the same in its own file |
| Free disk space | E174.1, is there room, and the reader sees the answer | `KokoroFP32Installer`, `TTSDownloadManager`: a voice download is refused when it doesn't fit |
| Time since start, active keyboards | not used | no such call in the code of the app or its packages, and none among the symbols of the release build |
| The widgets | none | they read one file in the App Group, and no settings |

**What is linked in.** All of it ends up in the app's own program, so the app's file has to cover it, and it does.

| Brings a manifest | Has none |
|---|---|
| ReadiumZIPFoundation (file dates, 3B52.1), BitByteData, SWCompression, CryptoSwift (all empty) | Readium, Fuzi, Minizip, Zip, DifferenceKit, SwiftSoup, FluidAudio and its text library, sherpa-onnx, onnxruntime, MuPDF, KudosMail |

None of the packages is on Apple's list of packages that must bring a manifest and a signature. onnxruntime is commonly built with Abseil
and Protobuf inside, which are on that list. I haven't checked whether this copy is.

**For Yan to confirm:** what the file says about data, with what shows it.

| Statement in the file | What shows it |
|---|---|
| Kudos doesn't track (`NSPrivacyTracking` false, no tracking addresses) | no advertising or statistics package in `Package.resolved`; `site/index.html` says "No ads, no analytics, no tracking, no telemetry." |
| Kudos collects no data: the list is empty. Apple means data sent off the device that the developer or a partner can keep | `AO3Client.swift`: requests go to AO3 with the reader's own sign-in |
| | `KokoroGitHubPack.swift`, `KokoroModelConfiguration.swift`, `TTSDownloadManager.swift`: voices come from GitHub and Hugging Face after the reader says yes; nothing of the reader's is sent |
| | `MailSubscriptionDriver.swift`, `UpdateSourcesView.swift`: mail is read on the device, straight from Gmail, if the reader sets it up |
| | `FolderSyncService.swift`, `TombstoneSigning.swift`: sync uses the reader's own folder, and iCloud for the keys between their devices |
| One point to judge: pages that the reader opens inside Kudos | `WebBrowser.swift`, `AO3WebLoginCoordinator.swift`: AO3 and links from works open in a web view, and those sites follow their own rules |

**For the main Duet:** `PrivacyManifestTests` has three new tests (two on the Mac), which the pipeline's `tests.txt` doesn't know yet. The third
one fails when the code gains a kind of call that the file doesn't name.

### 3. The HTML reader on top of the four: `claude/w2-rehearsal-html`

**Done January 1, 2027, 11:20 AM ET** (started December 31, 2:30 PM). `claude/html-reader-parity` 6578b1c78 is merged onto 284a7771: merge 3d899fb9, two small fixes after
it, last commit 8c57cb7a.

**iPhone, iOS 27.3** ([run 53155309983](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53155309983)): 5,726 tests passed, none
failed, none needed a second try; 15 skipped (9 need a disk that tells capitals apart, 6 are run by hand), 1 known issue (T-615). Every test
of either side is there, but for two that their own branch had replaced before. The run before it (53141912223, same commit) never finished its
tests: I stopped it after 92 minutes, and its log doesn't say where it stood. Later runs say so; a second full run follows, to see if it comes
back.
**Mac** (same run): the app and its tests build, and the 21 reader tests that are written for the Mac passed.

Conflicts, in twelve files. "Screens" is the four branches, "HTML" is `claude/html-reader-parity`.

| File | Screens wanted | HTML wanted | Kept |
|---|---|---|---|
| `Models.swift` | progress and Resume only while a reader holds a place (`hasReadingPosition`, `startedReadingProgress`) | the place in the HTML copy, which stays on the device | the rule asks the copy that opens; `hasEPUBPlace` is the old EPUB half |
| `LocalDataClearing.swift` **(deletes)** | pick works by that rule | an HTML place counts and is cleared too | a place in either copy counts, and both are cleared. The fields that sync change only where an EPUB place was |
| `LocalDataClearDialogs.swift` **(deletes)** | history is only what was read and nothing else holds | spare works with an HTML copy, here or maybe on another device | every limit of both, so a clear takes the fewest works |
| `ReadingLogService.swift` **(saves)** | never save a guessed ending | HTML chapter name and place | both |
| `ReadingInsights.swift`, `ReadingInsightsSheets.swift` | a chapter only while a place is held | the HTML copy's own chapter | both |
| `HomeResumeHero.swift` | `startedReadingProgress` | HTML chapter name | both |
| `HomeView.swift` | two rows moved to files of their own | `newChapterCount` and `hasLocalCopy` in those rows | the moved files, with HTML's changes in them |
| `ReadingQueues.swift` (storage page) | covered rows; in Hide mode none | sizes of HTML copies, and a cover of its own | the screens' rows with HTML's sizes. HTML's cover would show a reveal in Hide mode, which a test of the screens forbids |
| `ReadiumReaderView.swift` | open where the reader was, one flag for the end note | open either copy | both |
| `AO3WriteActionsTests.swift` | a new test | a new test | both |
| `.swiftlint-baseline.json` | | | made again with SwiftLint 0.65.1 |

Merged by themselves and didn't fit, all repaired: `ReadiumBook` had `hidesTrailingEndNotes` twice; `trailingEndNoteHolds` didn't know HTML copies;
My copy's progress in `WorkDetailSections` ignored the new rule; Clear Reading Positions promised to reach places that never sync (8c57cb7a).
Three HTML tests asked Clear Reading History about works nobody had opened, which the screens no longer clear: they have a read date now. Two
tests are new, for the merged rules.

**Second reader:** an agent that didn't do the merge (Claude Opus 5.6) read every settled conflict and both sides' tests for it. It found nothing
that loses data and nothing that stops the build. Its two small finds are the two fixes above.

**For Yan and for landing:**
- `AO3HTMLLibraryGate.isEnabled` is true on `claude/html-reader-parity`. Its own comment and `docs/html-library/before-landing.md` say what has to
  happen before it may land like that (a trial on the Mac, an outside review, Yan's yes). The comment is out of date in one point: backups do
  carry HTML copies.
- The HTML branch uses the time since start (`ProcessInfo.systemUptime` in `AO3Client`). Once both land, job 2's privacy file needs the category
  for that, reason 35F9.1. Its test fails until it has it.
- No conflict needed a product decision.
- One fault, told to Yan. It comes from the reader branch, not from this merge.

### 4. Tests that fail now and then: `claude/w2-steady-tests`

**Paused January 1, 2027, 10:35 PM ET, on Yan's word, until Yan says to go on.** Started December 31, 2:40 PM, on 284a7771. Last commit
8dc77027, tests only. No run of mine is going, and I take no other job from `JOBS.md` meanwhile.

| Test | What it really waited for | 30 times in a row | Notices the break |
|---|---|---|---|
| `ratingControlClears…AcrossRelock` | the page with the choices, which is still leaving with an "Explicit" of its own | passed | yes |
| `queuesInHideMode` | the Library's header, which counts one pass after the rows are covered | passed, all 10 screens | yes |
| `theRealNavigatorReportsOnlyTheUserTurnsItLands` | the first web page, which took longer than the 10 s it had | passed | yes |
| `openWiresProductionDirectionalInputPath…` | the same | passed | yes |
| `aLineReadInScrollModeIsBelowTheTop` | the line staying in place: page and scroll view tell each other late where they are. New in 8dc77027, not run yet | no: 26 of 30 before that. One fault, told to Yan, can still make it fail | yes |
| `concealedAndRelocked` | share sheet: another process that has to start; reader: the first web page | not run | yes |

**All tests** on cefb3fa0, the commit before the last: 5,438 passed at the first try, none failed, 15 skipped, 1 known issue
([run 53201717633](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53201717633)).

Other runs: [53166471183](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53166471183) (the first three to pass),
[53189177719](https://github.com/cidy02/kudos-ao3-reader/actions/runs/53189177719) (`queuesInHideMode`, the scroll test, and six deliberate breaks of
the app, each caught by its test and taken back; the patches are in `mutations/steady/` on `claude/w2-ci`).

**Left:**
1. Why the case `.reader` stands still: not found. My look at it never gave a result (twice a simulator too old for the app, once far too many
   turns, so I stopped it). The test now says what each web page was doing when a chapter doesn't show.
2. `concealedAndRelocked` and the scroll test 30 times in a row, then all tests once on the last commit.
3. A second full run of job 3, to see whether the run that never finished was a chance. It was queued and never ran.
4. For landing: `claude/pipeline-ci` changes the same waits in `ConcealedWorkSweepTests` and `ReaderChromeAutoHideTests` as this branch and the
   screen branches. Taking its file whole loses ui-shell's check of `queueStorage` in Hide mode.

## Job 1: the four screen branches

**Done: all four are ready to land, with the owner's yes.** Base for all four: `claude/kudos-iphone-redesign-74f213` at
8999ca50e. Test runs live on the throwaway branch `claude/job1-ci` (no app code, never merge it). Updated 28 December,
11:50 UTC.

| Branch | Commit | Compiles | Full tests | Review |
|---|---|---|---|---|
| claude/ui-lists | 91a945e6 | yes, iPhone and Mac | 5,335 run on eabf52f9, 1 failed; it is fixed since and passes on this commit | clean |
| claude/ui-reader | fb3c4a7e | yes, iPhone and Mac | 5,298 run, 1 timing failure, passed when run again; 21 Mac reader tests pass | clean |
| claude/ui-shell | 6174c45c | yes, iPhone and Mac | 5,369 run, 3 timing failures, all passed when run again | clean |
| claude/ios-target-latest | 296c2920 | yes, iPhone (27.3 and 27.2) and Mac | 5,270 run, none failed | clean |

The base itself fails 4 of its 5,250 tests on the hosted Mac: `ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock`
always, the others now and then (`concealedAndRelocked`, `queuesInHideMode`, `aLineReadInScrollModeIsBelowTheTop`).
They wait too short a time on a slow Mac; the first now waits for its screen, on all four branches. Of the branches'
own failures, one was real (`theEndCardSettingKeepsThePage`, fixed) and two more were waits.

The hosted Mac comes with simulators up to iOS 27.2 but can download 27.3 (about three minutes with
`xcodebuild -downloadPlatform iOS -buildVersion 27.3`): claude/ios-target-latest was tested on iOS 27.3.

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

**Round 3 (reviewed abf2ea04, b446738c, a9bc1c24, 296c2920).** Nothing serious. Fixed: in a right-to-left book, changing
"Card at chapter ends" went back a page and saved that one; refreshing while an Inbox comment was still loading threw
the comment away; a new test could never finish; on the Mac, a chapter whose file is missing stopped Next and Previous.

**Round 4 (reviewed round 3's fixes).** Nothing serious. Two medium problems with refreshing an Inbox comment (a loading
screen that stayed, and a list thrown away after picking another order), both fixed with a test each.

**Round 5 (reviewed round 4's fixes and the last changes).** Nothing serious or medium.

**Before landing**
- claude/ui-reader, claude/ui-lists and claude/ui-shell all contain rd-feel1 (b33bcc1f, merged for the UI test build). The
  owner wants to try rd-feel1 before anything of it lands. claude/ios-target-latest doesn't contain it.
- Order: ui-reader, ui-lists, ui-shell. Checked two by two: only `.swiftlint-baseline.json` conflicts. The three together
  haven't been compiled as one; do that right after landing. TASKS.md has no rows for these branches yet.

**Left alone**
- Timing failures seen on a slow Mac only, in tests these branches don't change: the share sheet in
  `concealedAndRelocked`, `aLineReadInScrollModeIsBelowTheTop`, `openWiresProductionDirectionalInputPath…`.
- In the base: in a right-to-left book in pages, a jump to words (Find, Read Aloud) opens one page early. The cause is in
  the Readium fork, which is outside these branches.
- In the base: a signed-in search or browse page that lands after sign-out still shows; a PDF converted again by a newer
  app version isn't sent to the other devices, each converts its own.
- Small: VoiceOver says a tab "loaded" when leaving an empty list tab on an author page; "Write a Comment" and the
  chapter buttons open plain comments if the first load is refreshed or fails.
- For the owner: Search's tag and collection counts, and Inbox rows, include works that are covered elsewhere.

## Job 2: the HTML versions

Base of the phone build: `claude/kudos-iphone-redesign-74f213` at 152fe51 (older than the tip). The reader branch already
contains the tip, 8999ca50e. Test runs live on `claude/html-phone-build-ci` and `claude/html-reader-parity-ci` (never merge them).

| Branch | Commit | Compiles | Full tests | Review |
|---|---|---|---|---|
| claude/html-phone-build | 3c8942ec | iPhone and Mac, final code | 5,210 of 5,228 passed, 15 skipped; the 2 that failed twice fail on the base too | rounds 51 and 52 clean: nothing serious or ordinary |
| claude/html-reader-parity | dd259c85, before backups | iPhone and Mac | 5,487 of 5,505 passed, 15 skipped; 2 failed and passed on the second try | rounds 51 and 52 clean, as above |
| claude/html-reader-parity | b8e28642, with backups | iPhone and Mac | 5,517 of 5,535 passed, 15 skipped; 3 failed twice | round 59 clean: nothing serious or ordinary |

The two that failed are both in `ConcealedWorkSweepTests` (`ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock` and
`concealedAndRelocked`), and both fail on the base's own code too. The commits after the tested code change only documents and
the lint baseline. The third on b8e28642, `theRealNavigatorReportsOnlyTheUserTurnsItLands`, tests the EPUB reader, which the
backup work doesn't change. It passed in this branch's earlier runs and failed twice in a run of another branch on Dec 27.

Round 43 (b1cd02f4): one narrow serious and about seven ordinary problems, all fixed, with about 20 new tests.

Round 44 (phone build) and round 5 (reader), five fresh agents in all: nothing serious, seven ordinary problems, all fixed:

- An Update that came as HTML on one device hid the new chapters, and Update, on another that still reads the EPUB.
- "Still on AO3?" stopped after three works for registered users in a row.
- A work whose EPUB was freed came back at the end of its newest chapter, past the unread ones.
- One old-style scene break inside a paragraph made a whole work unreadable.
- On a Mac the HTML reader dropped all formatting and opened the next chapter part-way down. It also keeps the place now,
  which was a condition for landing. Nobody has tried it on a Mac yet.
- A deleted work's pictures were still fetched from other sites.

Rounds 45 to 49 (phone build) and 6 and 7 (reader), nine fresh agents: one narrow way to lose notes, five rare crashes with
one cause and about ten ordinary problems, all fixed:

- Closing Add to Queue or Add to Collection without a choice dropped a work that was read as HTML before a restore, or on
  another device, and its notes with it.
- Update from inside an EPUB opened from Work Details swapped the book on screen for the new HTML copy, and what was read on
  in that book was missing when the new copy opened.
- A failed download removed the record it had made while Work Details, the reader page, Add to Queue or Library still used it,
  which could crash the app. A record now stays as long as a screen shows it.
- The Mac lost the place in a chapter when the app quit with a copy open.
- Privacy & Data didn't say that saving a work's pictures contacts the sites that hold them, and the Sync Folder page didn't
  say that notes made in an HTML copy stay on the device.
- Refresh told someone who never signed in that their session had expired.

Round 50, one fresh agent on both: one ordinary problem that is older than these branches, fixed: a work deleted while it
waited to download came back, on every device. Pull to refresh also went on through every work after AO3 refused; it stops now.

Round 51, one fresh agent on both (backups, Sync Folder, deletes, clearing data): nothing serious or ordinary. Four small
finds fixed, with tests for Delete Permanently, for an EPUB that arrives from a backup, and for a series run.

Round 52, one fresh agent on round 51's fixes: nothing serious or ordinary.

For the owner: a finished work that nothing keeps still loses its EPUB after 60 days, as on the base. AO3 sends no EPUBs any
more, so it can only come back as HTML.

The smaller ones left for later are listed in `docs/html-library/phone-build-reviews.md`.

Yan asked for backups on 2026-12-28 ("Build backups"), on the reader branch only. A backup file now carries each work's HTML
copy, its pictures, the place in it, its chapter count and which copy opens; Merge and Replace bring them back. The format
stays version 8, and Android and older builds skip the new part. The Sync Folder still leaves HTML copies out, and Settings
says so on every device. Rounds 53 to 58, one fresh agent each: nothing that loses files; eleven ordinary problems, mostly
about which reading place wins, all fixed, with 31 new tests, which all pass. Also fixed: Settings' export left out unsaved writing.

Round 59, one fresh agent on the final backup code: nothing serious or ordinary. Six small finds are left for later.

Left for Job 2: landing, with Yan's yes.

The reader branch contains the phone build and the integration tip 8999ca50e, so it is the one to land. It is
tested and reviewed clean, backups included.

Still open in `docs/html-library/before-landing.md`, before HTML copies may be switched on outside test builds: the Mac's HTML
reader has had no try by hand; the outside review; and the owner's yes.

## Job 3: the CI/CD pipeline

`claude/ci-pipeline` is the clean version (base 8999ca50e). `claude/ci-pipeline-lab2` is the lab: the same files plus extra
log output. Test runs and deliberate breaks happen there; never merge it.

| Branch | Commit | Compiles | Full run | Review |
|---|---|---|---|---|
| claude/ci-pipeline | fe293c3c | runs now | 5f30dfda is fully green (run 52963491717, 5,319 tests, 10 named exceptions). fe293c3c only changes scripts and one message; its run is 52990630955 | round 6: nothing serious |
| claude/ci-pipeline-lab2 | the same files | yes | every planted mistake is done and reverted | |

**5f30dfda is fully green in one run** (52963491717, December 31): unit tests, end-to-end tests with the made-up AO3,
both screen tests, and the start of the app on an older library, but for the 10 named exceptions in
`Scripts/ci/skips-allowed.txt`. The release builds are green in run 52976373983, and the
installable build in 52986523281.

**Astra 6.3 reviewed 2b9585a4 on December 28:** six serious points, three smaller ones. Yan wants the six fixed. All six
hold in the code, and all six are fixed:

- 65cd2e09 and its follow-up: a test that vanished while another one came wasn't missed. `Scripts/ci/tests.txt` names every
  test now (5,324) in place of a number. The look at the finished Mac app passed when it was cut short. The widgets'
  pictures could stand in for the app's own.
- f209c665 and c5ddd6b9, in the repair of the launch crash: a full disk still stopped the app at launch, a search saved at
  the wrong moment could get lost, and a damaged file was written over.

Only one of the two repairs of the launch crash may land, this one or the one in the phone build. Yan chooses. Astra looks
at the fixes again afterwards.

**The app didn't open after an update from `main` if there was a saved search.** The filters added since then had no value in
the older library, so it couldn't be opened and the app stopped at every launch. On Yan's word it's fixed here, in commits of
its own: dc192ef6, e9b26138, fe63a570, b444c47a, d207073c, cc134717. Their part in the app also applies to the redesign
branch by itself. The app now opens the older library with both saved searches, as a debug build and as it's released, and all
16 update tests behave as they should on the Mac.

**Also found:** an unfinished AO3 work that comes in as a file shows as finished (4 of 4 chapters). A known issue now.

**Also found:** after that update all saved links have one identity. Small; it's marked as a known issue, and a test keeps
watch on it.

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

**Round 2's tests, fixed** (one fresh agent on the integration tests): they delete, restore and read on two devices the way a
reader does, and look at every fact. A signed-in reader gets AO3's notice in place of an adult work in chapters: also a
known issue now. A new compiler warning no longer keeps the tests from running.

**Round 3** (three fresh agents), fixed:

- Crash fix: nothing serious, four small points.
- Pipeline: an installable build that failed was forgotten after the next push of prose; five tests are compiled only for the
  Mac and never ran, which nothing said; eight small points.
- End-to-end tests: two libraries that become one now also bring queues, collections and notes on a work that both have; the
  reader's last page can't be saved by chance any more; a failed search now follows one that found something. The plain
  Delete on an unpaired device stays with T-242.

**Round 4** (one fresh agent, on the crash fix and on everything since round 3): nothing serious, five small points, all
fixed in 2b9585a4.

**About 45 mistakes planted in the app** (run 52389326688, reverted): the tests caught all but three. A backup's checksum was
never compared, and an imported book lost its number of chapters: both have a test now. The third was hidden by another
mistake and is planted by itself next time.

**Round 5** (one fresh agent, on these fixes): some valid Swift was misread in the new list of tests, and six small points.
All fixed.

**Round 6** (one fresh agent, on everything since round 5): nothing serious, nine small points, five of them fixed.

**The last planted mistakes** (December 31, all reverted). Red for the planted reason: all six of Astra's cases, a test process
that dies, skips and known issues that aren't on the list, tests that are gone or hidden, a release that stops at launch though
its debug build is fine, a finished Mac app without its rights, a phone package without its widgets, without the app's pictures
or from another commit, a known vulnerability before handing out, and a key in an earlier commit. The first real phone package
also showed a mistake in the check itself: it turned down a healthy one. Fixed in fe293c3c, and a healthy package passes.

**Left:** the green run on the last commit, Astra's second look, Yan's choice of repair, Yan's yes.

## Job 4: the Home sidebar and the collection cards

`claude/iphone-motion` carries on the interface work that Codex began on December 29. Base: b8c5a67c, the commit that the
phone build and `claude/ui-test-build` share, so a merge into either brings only this work. It contains rd-feel1, which the
owner wants to try first. Test runs live on `claude/iphone-motion-ci`; never merge it.

| Branch | Commit | Compiles | Full tests | Review |
|---|---|---|---|---|
| claude/iphone-motion | 43b498fb | yes, iPhone and Mac | 5,410 run, 15 skipped; 5 failed, 4 of them passed when run again; the one left fails on the base too. 9 touch tests pass | six readings; the last found nothing serious or medium |

**What it does:** on a phone held upright, a button on Home or a pull from the leading edge moves the page aside and shows
Reading Now, Want to Read, Reading Queues and Collections. A collection's card opens into its page and the page closes into
the same card, from Library's shelf, from the ledger's rows and from the collections list. Works that show twice on a page
open out of the card that was tapped.

**Readings** (all by claude-opus-5-6, none switched): the first found one serious point, Home was built again for every
picture while the sidebar moved. It is fixed, with a test. The later ones found nothing serious.
Two small, rare points are left as they are, both about a finger on the very edge while the sidebar closes.

**Left:** the feel on a real phone, VoiceOver's focus on a real phone, the owner's try and yes. Not in the code: 120
pictures a second on Pro phones needs one more Info setting, which is a project file change.
