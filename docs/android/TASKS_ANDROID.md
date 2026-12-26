# TASKS_ANDROID.md: Android parity task board

Run the way the iOS orchestrator runs `TASKS.md` (owner's request, 2026-12-20): one row per package,
one branch per package, a CI gate and an adversarial review before a package joins a wave, and
follow-up rows for what a review leaves open. Package scopes are in `docs/android/PARITY_AUDIT.md`
(branch `claude/android-parity-audit`); each package's own note is
`docs/android/parity-reviews/<ID>.md`. Decisions are in `docs/android-port/DECISIONS.md`.

How a package moves (A-ids are Android rows, so they never collide with iOS `T-NNN`):
1. **Claim:** the orchestrator writes the row (🔄) and starts one builder lane on
   `claude/android-parity-<id>`, cut from the current wave branch.
2. **Gate:** GitHub Actions `Android` workflow (`./gradlew build`: compile, unit tests, lint,
   release; plus the Kokoro v1.0 job). A gate passes when nothing outside
   `docs/android/LESSONS.md`'s flaky list fails.
3. **Review:** a separate agent, not the builder, reviews the branch with
   `docs/ADVERSARIAL_REVIEW_TEMPLATE.md` and writes LAND, FIX or HOLD with findings at file and
   line. FIX goes back to a builder; P2s become follow-up rows.
4. **Wave:** on LAND the orchestrator merges the branch into the wave branch, reruns the gate on the
   combined tree, and records it in `parity-reviews/WAVE<N>.md`.
5. **Land:** the owner merges wave branches into `claude/kudos-iphone-redesign-74f213` (rule of
   2026-12-13; open question to the owner on 2026-12-20 whether the orchestrator should land
   instead, as on iOS).

Review column: **self** means the builder's own self-review plus the orchestrator's read of the
note and merge hunks (before 2026-12-20); **adv** means an independent adversarial review.

**Status:** 🔄 in progress · ✋ handoff · ⛔ blocked · ✅ in a wave · ⏳ to do

## In waves

| ID | Package | Branch | Gate | Review | Wave | Status |
|----|---------|--------|------|--------|------|--------|
| A-001 | DATA-1 tombstones | `claude/android-parity-data-1` | green | self | 0 | ✅ |
| A-002 | NET request limits | `claude/android-parity-net` | green | self | 0 | ✅ |
| A-003 | SHELL-1 tokens | `claude/android-parity-shell-1` | green | self | 0 | ✅ |
| A-004 | SHELL-5 link router | `claude/android-parity-shell-5` | green | self | 0 | ✅ |
| A-005 | SHELL-6 privacy | `claude/android-parity-shell-6` | green | self | 0 | ✅ |
| A-006 | NOTICES | `claude/android-parity-notices` | green | self | 0 | ✅ |
| A-007 | HAPTICS (+ base lint fixes) | `claude/android-parity-haptics` | green | self | 0 | ✅ |
| A-008 | READ-1 MuPDF out | `claude/android-parity-read-1` | green | self | 0 | ✅ |
| A-009 | READ-15 eSpeak check | `claude/android-parity-read-15` | green | self | 0 | ✅ |
| A-010 | WRITE-2 word counter | `claude/android-parity-write-2` | green | self | 0 | ✅ |
| A-011 | WRITE-3 editor assets | `claude/android-parity-write-3` | green | self | 0 | ✅ |
| A-012 | DATA-9 shared fixtures | `claude/android-parity-data-9` | green | self | 0 | ✅ |
| A-013 | WORK-1 AO3 write hardening | `claude/android-parity-work-1` | green | self | 0 | ✅ |
| A-014 | READINGLOG-FLAKE | `claude/android-parity-readinglog-flake` | green | self | 1 | ✅ |
| A-015 | WRITE-1 manuscript store | `claude/android-parity-write-1` | green | self | 1 | ✅ |
| A-016 | SHELL-2 components | `claude/android-parity-shell-2` | green | self | 1 | ✅ |
| A-017 | DATA-2 schema 17 | `claude/android-parity-data-2` | green | self + second review (2 fixes) | 1 | ✅ |
| A-018 | DATA-5 settings sync | `claude/android-parity-data-5` | green | self | 1 | ✅ |
| A-019 | SHELL-3 toast centre | `claude/android-parity-shell-3` | green | self | 2 | ✅ |
| A-020 | DATA-8 large backups | `claude/android-parity-data-8` | green | self + second review (2 fixes) | 2 | ✅ |
| A-021 | DATA-3 tags and insights, schema 18 | `claude/android-parity-data-3` | green | self | 2 | ✅ |
| A-022 | READ-3 multi-chapter import | `claude/android-parity-read-3` | green | self | 2 | ✅ |
| A-023 | LIB-1 Home stats line | `claude/android-parity-lib-1` | green | self | 2 | ✅ |
| A-024 | LIB-2 empty Library | `claude/android-parity-lib-2` | green | self | 2 | ✅ |
| A-025 | DATA-4 queues and sessions, schema 19 | `claude/android-parity-data-4` | green | self | 2 | ✅ |
| A-026 | LIB-3 Authors filter | `claude/android-parity-lib-3` | green | self | 2 | ✅ |
| A-027 | READ-4 Read Aloud follow-along | `claude/android-parity-read-4` | green | self | 2 | ✅ |
| A-028 | WORK-4 linked chapters | `claude/android-parity-work-4` | green | self | 2 | ✅ |
| A-029 | LIB-4 select mode, export | `claude/android-parity-lib-4` | green | self | 2 | ✅ |
| A-030 | FIND-1 ranking maths | `claude/android-parity-find-1` | green | self | 2 | ✅ |
| A-031 | SHELL-7 onboarding | `claude/android-parity-shell-7` | green | self | 2 | ✅ |
| A-032 | WRITE-4 DraftSession, Rich Text host | `claude/android-parity-write-4` | green | self | 2 | ✅ |
| A-033 | READ-9 end cards | `claude/android-parity-read-9` | green | self | 2 | ✅ |
| A-034 | DATA-11 settings pages | `claude/android-parity-data-11` | green | self | 2 | ✅ |
| A-035 | DATA-6 writing recovery in backups | `claude/android-parity-data-6` | green | self | 2 | ✅ |
| A-036 | DATA-7 merge rules | `claude/android-parity-data-7` | green | self | 2 | ✅ |
| A-037 | WRITE-5 chapter editor (first part) | `claude/android-parity-write-5` | green | self | 2 | ✅ |
| A-038 | WORK-8 Inbox | `claude/android-parity-work-8` | green | self | 2 | ✅ |
| A-039 | TEST-FLAKES | `claude/android-parity-test-flakes` | green | self | 2 | ✅ |
| A-040 | WRITE-7 Writing Studio shell | `claude/android-parity-write-7` | green | self | 2 | ✅ |
| A-041 | LIB-5 queue membership states | `claude/android-parity-lib-5` | green | self | 2 | ✅ |
| A-042 | READ-10 page turning | `claude/android-parity-read-10` | green | self | 2 | ✅ |
| A-043 | WRITE-8 Documents section | `claude/android-parity-write-8` | green (50720969359) | adv r1 FIX (3 P2) → r2 LAND | 2 | ✅ |
| A-044 | READ-11 Contents and Find | `claude/android-parity-read-11` | green (50641484589) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-047 | TEST-FLAKES round 2 | `claude/android-parity-test-flakes-2` | green (50903882942, 2 full runs) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-048 | FIND-3 tag autocomplete | `claude/android-parity-find-3` | green (50879123179) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-049 | FIND-4 signed-in Browse reads | `claude/android-parity-find-4` | green (50960482021) | adv r1 FIX (P1) → r2 FIX (P2) → r3 LAND | 2 | ✅ |
| A-050 | DATA-12 Backup, Sync Folder, Devices | `claude/android-parity-data-12` | green (50953967914) | adv r1 FIX (P2) → r2 LAND | 2 | ✅ |
| A-045 | WORK-14 own-profile extras | `claude/android-parity-work-14` | green (50707802399) | adv r1 FIX (2 P2) → r2 LAND | 2 | ✅ |
| A-051 | SHELL-10 launcher icon, launch screen, in-app mark | `claude/android-parity-shell-10` | green (51149972811) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-052 | READ-12 sitting snapshot and chapter timing | `claude/android-parity-read-12` | green (51145278064) | adv r1 LAND (3 P3) | 2 | ✅ |
| A-053 | FIND-5 Privacy Blur in Search and Browse | `claude/android-parity-find-5` | green (51149897340) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-054 | READ-13 Reader failure state | `claude/android-parity-read-13` | green (51419950744) | adv r1 LAND (6 P3) | 2 | ✅ |
| A-055 | DATA-14 Account hub and More on AO3 copy | `claude/android-parity-data-14` | green (51413534506) | adv r1 LAND (3 P3) | 2 | ✅ |
| A-056 | SHELL-14 Demo library reading history | `claude/android-parity-shell-14` | green (51412697629) | adv r1 LAND (3 P3) | 2 | ✅ |
| A-057 | READ-14 Honest reader fonts | `claude/android-parity-read-14` | green (51648651805) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-058 | SHELL-13 External import result and file types | `claude/android-parity-shell-13` | green (51684127000) | adv r1 FIX (P2) → r2 FIX (P3) → r3 FIX (P3) → r4 LAND | 2 | ✅ |
| A-059 | WORK-6 Mute a commenter from Comments | `claude/android-parity-work-6` | green (51651537281) | adv r1 LAND (4 P3) | 2 | ✅ |
| A-060 | TEST-FLAKES-3 AO3ResultsParityComposeTest closed database | `claude/android-parity-test-flakes-3` | green (51697793108) | adv r1 FIX (P2) → reviewer's fix applied | 2 | ✅ |
| A-061 | PRES-1 Disabled EPUB download is not a deleted work (iOS T-684, live bug) | `claude/android-parity-pres-1` | main job green (51828565654) | adv r1 FIX (P2) → r2 LAND | 3 | ✅ |
| A-062 | DATA-16 Folder Sync keeps files it doesn't know (iOS T-685) | `claude/android-parity-data-16` | green (51821502247) | adv r1 LAND + P2 fixed → r2 LAND | 3 | ✅ |
| A-063 | READ-18 One native end card after an extra swipe (iOS T-END1, T-END3, T-687, T-688) | `claude/android-parity-read-18` | green (52008813480) | adv r1 FIX (2 P2) → r2 LAND | 3 | ✅ |
| A-064 | WORK-16 Skeleton handoff on Work Detail (iOS T-SKEL, T-689) | `claude/android-parity-work-16` | green but flaky-list (51998606128) | adv r1 LAND (5 P3) | 3 | ✅ |
| A-065 | HTML-1 HTML library guard, sanitiser and parser (iOS T-673, T-675, T-676) | `claude/android-parity-html-1` | green (51999593976) | adv r1 LAND (3 P2 as conditions, 4 P3) | 3 | ✅ |

Kokoro (KOKORO-G2P, KOKORO-ENGINE, KOKORO-JOIN) lives on `claude/android-parity-kokoro`, outside
the waves; its voice pack release is held (owner, 2026-12-20: "Not yet").

## In progress

| ID | Package | Branch | Status | Next step |
|----|---------|--------|--------|-----------|
| A-046 | Adversarial review of wave 2 | — | ⏳ | Every wave 2 row above reviewed "self" gets an independent review before the owner lands wave 2. |

## Follow-ups (from package notes; each needs its own row when started)

| ID | From | What |
|----|------|------|
| A-F01 | DATA-8 | EPUBs over a third of the heap restore without their file; manifest parsed whole; no overlap or name-length checks; export not cancellable early. |
| A-F02 | DATA-2 | A work's stored EPUB digest is not updated when Android writes the file. |
| A-F03 | DATA-7 | Two `docs/sync-fixtures` expected columns (a2 case 1, b3 present `[]`) are stale; shared docs, owner's call. |
| A-F04 | WRITE-5 | Rich Text-only chrome (Format panel, keys bar, Find), AO3 chapter entry with the flag on. |
| A-F05 | WRITE-7 | Studio Comments (WRITE-10) and Stats with history (WRITE-11). |
| A-F06 | TEST-FLAKES | `CoverArtBackupTest` DataStore timeout: cause not confirmed; a warm-up write before the checked edit is proposed. |
| A-F07 | SHELL-3 | Move each area's toasts onto the toast centre; REGRESSION_TEST_MATRIX row. |
| A-F09 | WRITE-8 r2 | Work Files privacy: read every library copy (not saved only) and keep the folder covered until the Library has loaded (N1, N2); a finished import should not open hours later (N3); rollback must not hard-delete a manuscript the user already opened (N4). |
| A-F10 | READ-11 | Fan pill can clip its count at Large and Largest text; Find and Contents choose the current chapter differently; no test for the ReaderScreen Contents wiring. |
| A-F11 | WORK-14 r2 | `leftGifts` not set by scope chips; per-pseud Gifts scope can return; Works-count difference from iOS not listed in the note's iOS-bugs section; TalkBack group label needs a phone check. |
| A-F12 | TEST-FLAKES-2 | SettingsSet1ParityTest still flaky (Downloads footprint still measuring after 5 s); 155 test files on the v1 Compose rule; teardown try/finally and DataStore join timeouts (review P3s). |
| A-F13 | FIND-3 | Author and account Works filters pass no autocomplete repository (header says Matching but asks nothing); typed-tag casing before AO3 answers; tests for sheet-close cancellation and non-ASCII. |
| A-F14 | DATA-12 | Disabled Sync Folder row doesn't look disabled; Copy Key status line stale and not a live region; no test of the Replace 1.5 s gate; Sync Details lacks the three remote-file counts. |
| A-F15 | FIND-4 | Group-of-fandoms exact total cached from a signed-in search shows after sign-out (same on iOS); Search's pull doesn't lift the maintenance hold and keeps a previous account's page after sign-out; a session clear that throws (unwritable storage) still stops half-way, leaving Restoring for good (r3 P3). |
| A-F16 | SHELL-10 | Splash cap starts in onCreate while KudosApp's 2 s session wait starts at first composition (measure from one point); launch theme leaves the navigation bar transparent with light icons on API 26–30 (phone check); no test of the onFirstPageReady wiring; one Light frame before settings load. |
| A-F17 | READ-12 | Unmatched place address logged as spine 0 (iOS logs no chapter; match by hrefKey); pace history parsed on the main thread at pause/close; test gaps (own row excluded from pace, Read Aloud switch, unmatched address). Older: no log-reset handling while a sitting is open; close() not cancellation-safe. |
| A-F18 | FIND-5 | Search keeps a covered work's id selected after a relock (iOS clears it); no screen-level wiring tests for Search and Browse privacy. |
| A-F19 | FIND-5 | App-wide audit: iOS treats an AO3 work with a blank rating as covered, Android's Library doesn't (AO3 listings already blur it, so one work can be named and blurred on the same screen); revealing an AO3 listing doesn't reveal the saved copy on Android. Owner's call on the rule. |
| A-F20 | READ-13 | Never-downloaded work (reachable from the end card's Up next) gets the generic failure copy with no download hint; Rebuild re-enables before the reload starts, so a double tap can rebuild twice; Remove offline copy stays live during a rebuild; reader close after a rebuild can list the open book as a held copy (older race); in-app PDF preview not built; tests miss the openGeneration no-frame case. |
| A-F21 | DATA-14 | Backup & Sync detail squeezes the title at 200% text (iOS stacks it); preview row's TalkBack action label probably lost; inbox time spoken in UTC; backup date pattern not locale-ordered; native Co-creator requests and Import works screens not ported; signed-out card copy differs; no test of the unread badge label. |
| A-F22 | SHELL-14 | Changed affinity test no longer covers a demo with no sittings; demo works in Recently Deleted get no sittings (iOS seeds them); edge-day test doesn't pin slot days. |
| A-F23 | READ-14 | Display sheet uses the page family as the font id for one frame (a tap then could store nyserif over palatino); no tests for Customize Theme's font tap or the view model's setter; orphaned doc comment in SettingsPages2; test cites the wrong iOS suite. Owner: bundling stand-in fonts (OFL or other) for the seven Apple fonts. |
| A-F24 | SHELL-13 | onNewIntent offers without the receiving window, so a stopped window can show the same file's confirmation twice (N7); DOCX and RTF not advertised until the importer converts them; no SEND_MULTIPLE filter; raw write errors can still show from rebuild and AO3 downloads; KudosApp wiring of the result host untested. |
| A-F25 | WORK-6 | Demo answers every confirm address with one fixture (wrong name in debug); comment parser searches the whole comment for the author link (iOS reads only the byline); no tests of the dialog buttons or the AppNavHost wiring; note wrong about rotation. Comments screen has no privacy boundary (iOS checks before Mute). |
| A-F26 | TEST-FLAKES-3 | `FandomWorksScreen.kt` and `AuthorWorksScreen.kt` call `observeSavedWorks()` without `remember`, so every recomposition re-runs the whole-library query (the production cause behind the flake). |
| A-F27 | PRES-1 | Backup and sync merge OR `ao3Unavailable` on both platforms, so a stale device re-flags a healed work (iOS too); sign-in redirect stays inconclusive (owner's call); AO3_NETWORKING_POLICY 404 row now only true for work pages (shared doc); a signed-in read queued just before a sign-out can still go out (older, A17-3 pattern). |
| A-F28 | DATA-16 | Once iOS writes a v9 manifest, this build refuses every sync: plan Android v9 reading next to iOS T-681; DATA_AND_PERSISTENCE_INVARIANTS line 62 describes iOS's two-run chain only (shared doc); iOS has the same recovery prune chain. |
| A-F29 | READ-18 r2 | Turning the hide on while an end note is on screen reopens at the chapter's start (use the text position only when the hide turns off); a revealed mature work shows its end note twice (page and card, owner call); Android's chapter-end rule differs from iOS's after unlisted files until iOS adopts the fix; selection counter can stick; saved positions from the other layout restore by progression; the tab is gone after a background under Hide Mature; links into a hidden note go nowhere; regular position bar's new layout waits on a T-627 port. |
| A-F30 | WORK-16 | Work Detail handoff test closes Room without draining its executor (flake risk); a no-waiting-line check can't fail; skeleton fill ignores Increase Contrast without a provider; stale Opening-work text; TalkBack node built every frame; an older hang when the session changes mid-read now shows as the skeleton. |
| A-F31 | HTML-1 | Conditions before the first caller: a long href or rel attribute can run the heap out of memory (walk segments without a list, or cap lengths); sanitise plus prepare needs about six times the file size (stream, or an Android cap refused as TooLarge); chapter text may differ from iOS for del, ins, s, br and carriage returns (ask iOS to pin one chapter). Also: guard comment search is quadratic (iOS too); EPUB check writes a second copy; unused code ships in release; the maintenance fixture is otwarchive's own file (GPL-2.0-or-later) with no notice line (iOS too). |
| A-F08 | Docs | `docs/KUDOSBACKUP_FORMAT.md` and `docs/SYNC_OPERATION_MATRIX.md` rows 37, 42–46 are out of date (shared docs). |

## Owner questions open

- Land reviewed work on the integration branch myself, as the iOS orchestrator does? (2026-12-20)
- D-2: tab bar on pushed screens (blocks SHELL-4).
- Library ••• always-on Reading Queues and Recently Deleted (Android-only, removed to match iOS).
- READ-9: end-of-chapter card in the bottom chrome where iOS injects it into the page.
- SHELL-7: keep the "Don't remind me again" checkbox, or iOS's one-tap button.
- READ-10: volume-key page turns (Android-only).
- huggingface.co access for the Kokoro neural G2P; Android VIEW intent filter for AO3 links.
