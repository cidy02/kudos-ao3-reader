# HTML phone build: adversarial review record

Branch `claude/html-phone-build`, cut from `claude/kudos-iphone-redesign-74f213`
at `152fe51` with four unreviewed lanes merged: `claude/rd-t673e` (`7c069108c`),
`claude/rd-t675b` (`64692be95`), `claude/rd-t676b` (`0b24a4d9f`), `claude/rd-t684`
(`37874a4be`). Goal: a working, mostly bug-free HTML download build the owner can
test on an iPhone. This is a test build. It does not land as is.

Each round uses fresh reviewers with no history. A reviewer sees only the diff, the
design docs and an adversarial brief, and never sees an earlier round's findings
before writing its own. "Clean" means a fresh round finds no P0 or P1.

Swift is not installed where these reviews run. Nothing below was compiled or run.
Every added test is unrun until a Mac runs the suite.

## What the build adds (outside the merged lanes)

- `AO3DownloadPlan` (T-674, minimal): one paced work-page GET (`view_adult=true`,
  no `view_full_work`; a chaptered work's redirect to chapter 1 is followed and the
  menu read there; signed in, an adult notice on that chapter repeats
  `view_adult=true` on that chapter URL once), signed in when an account is signed
  in, reads the trusted `ul.work.navigation.actions` outside `#workskin`/`#chapters`,
  takes EPUB when listed, otherwise one paced HTML GET judged by `AO3DownloadGuard`.
  When AO3 answers the EPUB download with a 404 or another plain HTTP error, and
  the menu also lists HTML, one HTML GET follows. Any other failure stops there.
- Shared 429 hold in `AO3Client`: any 429, on a read or a write, holds every later
  request on the client for `Retry-After` (120 s when absent, zero, negative or not
  a number, as DESIGN.md says; 3600 s at most). While the hold runs, `withRetry`
  surfaces the 429 instead of sleeping it out, and the paced background loops
  (rankings, queue sources, followed tags, update checks) check it after each sleep.
- `AO3Client.workPageForDownload` and `AO3Client.downloadHTML`: both go through
  `pace()`, `withRetry` and `checkStatus`. A redirect followed inside one GET is
  booked as a request start, so the gap and the 40-per-60 s budget see it. An
  anonymous HTML download follows at most 3 redirects, each to https on the archive
  host only (`AO3DownloadHopGuard`); a signed-in one keeps the cookie relay.
- Bulk downloads (the library's Download Missing Copies, bulk Save, Want to Read
  preservation): anonymous, 2 s between works, skip works that already have a
  copy, stop on a cancel, 429, maintenance, 403, 5xx, a non-work page or the phone
  being offline; skip a work that is missing, has downloads off, or is for
  registered users (a login redirect, `loginRequired`). Series, bulk Want to Read
  and Keep offline runs stop on the same pushback; Keep offline runs once per queue. Availability checks run
  anonymous too. Only one bulk run goes at a time; a second says so, and a run that
  stops early says how many copies it made and why. Bulk Want to Read pauses 2 s
  between live lookups and stops when a 429 hold starts.
- The download queue waits out a shared 429 hold and puts the item back in line,
  instead of failing every item left. Rank Top 100 checks the hold before it
  spends a request.
- Download on one work keeps it Finished if it was, saves it to the library only
  once the copy lands, and shows an app-wide notice when it fails (an alert inside
  a menu was lost). A failed Download from a remote card drops the unsaved stub.
- `AO3HTMLLibraryStore` (T-677, minimal): `Works/<work uuid>.html`, installed by
  `AO3HTMLDownloadCommit`; reading place and text size in `UserDefaults`. No
  SwiftData schema change, so the build installs over a normal build and back.
- `HTMLReaderView` and `HTMLReaderDocument` (T-678, minimal): a read-only
  `UITextView`. No web view, no `NSAttributedString(html:)`, no data detectors,
  links coloured only, missing images shown as `[Image: alt]`.
- Wiring: Library open, remote card open, the remote card's Read and Download,
  Work Detail Read and Download, every Download button and bulk Download go through
  the plan when no EPUB is on the device. Delete Permanently removes the HTML copy
  and its place. An HTML copy counts as a local copy for Download state and Clear
  Reading History (`SavedWork.hasLocalCopy`).
- The HTML reading place stays on this device. It never writes `lastReadDate` or
  `progressModifiedAt`, which sync uses to pick whose EPUB place wins. A work with
  an HTML place shows in Reading Now (`hasStartedReading`). The place keeps its own
  local read time, which orders the shelves on this device (`shelfLastReadDate`),
  so reading an HTML copy moves it up Continue Reading here only. The place is
  cached in memory and every change bumps an observable revision, so Home and the
  Library re-sort without a relaunch. Clear Reading Positions clears the place and
  keeps the read time. Rotating the phone keeps the reading place.
- `AO3HTMLLibraryGate.isEnabled = true` in this branch only.

## Not in this build

- Series preserve still uses the EPUB path. The download queue (a series, Keep Offline)
  reads the work's download menu like every other Download.
- Read Aloud and the EPUB chapter panel do not apply to an HTML copy.
- No backup, Folder Sync or iCloud of the HTML copy or its reading place.
- Update on an HTML copy downloads the work again over it and keeps the place.

## Round 1 (2026-12-13)

Three reviewers, each fresh.

| Reviewer focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Download guard (`AO3DownloadGuard`) | 0 | 0 | 6 |
| Sanitizer, region scanner, commit | 0 | 4 | 5 |
| Missing-work handling (T-684) | 0 | 3 | 4 |

### P1 findings and fixes

1. T-684: sync merged the availability flag with OR, so a stale "unavailable"
   came back from another device forever. Fixed: newer check stamp wins
   (`KudosBackupService.mergedAvailabilityFlag`), clamped stamps, OR only when
   neither side has a stamp.
2. T-684: two scale tests called live AO3 through the new metadata check. Fixed:
   both stub `fetchMetadata`.
3. T-684: the availability check was anonymous even when signed in, so a
   restricted work read as deleted. Fixed for signed-in users (authenticated
   check). Residual: signed out, a restricted work's 404 still records it as
   deleted. Kept as a known limit of this build.
4. Sanitizer: end tags that close nothing hid real depth from the nesting guard.
   Fixed: one shared `nestingExceeds` scanner that pops only matching or
   implied-end tags.
5. Scanner: an unclosed tag at the end of the file was quadratic; stack had no
   cap. Fixed: stop at EOF, cap the stack at 512.
6. Sanitizer: a chapter slice could parse as two elements (hoisting). Fixed:
   tokenizer aligned with SwiftSoup on comments, bogus comments and tag names;
   each slice must parse as exactly one root of the expected tag.
7. Commit: a test asserted a literal backup flag rather than matching the EPUB.
   Fixed: the installed file copies the sibling EPUB's backup and protection
   attributes.

### P2 findings fixed

- Guard: http, a port other than 443, and a user part in the URL now fail the host check.
- T-684: cancellation leaves the work queued; a future check stamp is not a recent
  check; a successful download clears the last-copy flag; a confirmed-present
  work's metadata status moves from failed to incomplete.

### P2 findings left for the real lanes

- A maintenance page at 200 is labelled `.shape`, not maintenance.
- A file cut before the afterword is labelled `.shape`, not truncated.
- EPUB content-type check rejects `application/epub+zip` only by design citation.
- The preface id is read from the first `/works/` href.
- A rejection deletes any `tempFile` passed in.
- The 64 MiB cap applies after the whole body is in memory.
- BOM handling; `<pre>` idempotence.
- Test gaps: empty body, a signed `updated_at`, and
  `swappedWorkFileKeepsThePreviousCopy`, which proves nothing about the caller.
- Keep Offline loops two requests per work with no pause; series repair miscount.

## Round 2 (2026-12-13)

Four new reviewers, each fresh, none from round 1.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| HTML reader security and robustness | 0 | 4 |
| Storage and app wiring | 0 | 5 |
| AO3 pacing and request budget | 0 | 3 |
| Compile check and tests | 1 | 1 |

### P0 and P1 findings and fixes

1. Compile: `FileAttributes.read` passed `URLFileProtection` where
   `FileProtectionType` is stored. Fixed by converting the raw value. The
   sanitizer's SwiftSoup calls (`TextNode([UInt8], [UInt8]?)`, `getWholeTextUTF8`,
   `Element(Tag, [UInt8], Attributes)`, iterating `Attributes`) were checked against
   SwiftSoup 2.13.5's source and exist.
2. Reader: `<ol start>` near `Int.max` crashed on `+= 1`. Fixed: start clamped to
   ±1,000,000 and `&+=`.
3. Reader: each text node copied the whole block (quadratic). Fixed: runs are
   mutated in place.
4. Reader: the whole file (up to 64 MiB) was one DOM. Fixed: the region scanner
   finds preface, chapter and afterword regions and each is parsed on its own; a
   file that is not laid out like a sanitised download is read whole only up to
   2 MiB.
5. Reader: a new `UIFont` per run on the main actor. Fixed: one font per size and
   style per chapter.
6. Reader: after a page colour change the view ignored scrolls for good. Fixed:
   new text with no place asked for restores the last place and clears the flag.
7. Pacing: the menu GET used `view_full_work`, which DESIGN.md forbids. Fixed as
   above, with the adult chapter repeat.
8. Pacing: no shared 429 hold, and bulk Download kept going after a 429. Fixed as
   above.
9. Wiring: the remote card's Read and Download still needed an EPUB and opened the
   EPUB reader. Fixed: they go through the plan and open the HTML reader.
10. Wiring: HTML-only works never showed in Reading Now or Continue Reading, read
    as freed history (and could be cleared as history), and the Download toggle
    stuck. Fixed with `hasLocalCopy` and a Continue Reading stamp on open and leave.
11. Wiring: an HTML install on a queued work set the EPUB preservation status,
    which normalisation then flipped to missing. Fixed: the status is left alone.
12. Test: `endTagsThatCloseNothingCannotHideDepth` left its region unbalanced, so a
    different check could trip first. Fixed: the extra `<div>`s are closed.

### P2 findings fixed

- An HTML install re-checks that the work still exists and removes the copy if not;
  both install paths record the work as present on AO3.
- Writing Tools off on the reader text view; non-breaking spaces kept.

### P2 findings left

- The EPUB branch uses the fixed `/downloads/<id>/work.epub` path, not the menu's
  link, and is anonymous.
- No per-work guard against two opens downloading at once.
- Clearing all local data does not yet remove HTML copies' reading places (Clear
  Reading Positions does, from round 3).
- A newly made metadata stub is not discarded when an open fails.

### Added tests (unrun)

`theWorkPageGETIsViewAdultWithoutFullWork`,
`anAdultNoticeOnTheChapterHopRepeatsViewAdultOnThatChapterOnly`,
`noRepeatWhenTheChapterAlreadyHadViewAdultOrIsTheWorkPage`,
`a429HoldsEveryLaterRequestOnThisClient`.

## Round 3 (2026-12-13)

Four new reviewers, each fresh, none from rounds 1 or 2.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Phone flow and UI | 0 | 5 |
| Compile check | 0 | 1 |
| Races and data safety | 1 | 1 |
| AO3 politeness and security | 1 | 2 |

### P0 and P1 findings and fixes

1. Data (P0): the HTML reader stamped `lastReadDate` and `progressModifiedAt`, so
   sync exported an empty EPUB place as newer and wiped another device's place.
   Fixed: the HTML place never touches either; opening only clears a History hide.
2. Pacing (P0): a redirect followed inside a GET (work page to chapter 1, download
   link) was an unpaced extra request. Fixed: it is booked as a request start, and
   bulk Download waits 2 s between works.
3. Pacing: bulk Download kept going after a 403, 5xx or going offline. Fixed.
4. Pacing: bulk Download and the availability sweep used the signed-in session for
   every work. Fixed: both are anonymous. (A restricted work is skipped by bulk
   Download; open it on its own.)
5. Pacing: `withRetry` slept out a 429 hold, then every caller woke at once; no
   `Retry-After` meant only 120 s; `Retry-After: nan` would trap; a write's 429
   started no hold. Fixed.
6. Reader: after an app switch SwiftUI could rebuild the text view and jump to the
   top. Fixed: a new coordinator starts at the current place.
7. Reader: TextKit 2 estimated a long chapter's height, so a restored place landed
   wrong. Fixed: TextKit 1 with `ensureLayout` before the restore.
8. Wiring: the Download buttons and Work Detail's Download still went to the
   EPUB-only queue. Fixed: they go through the plan (the ring shows it).
9. Wiring: a work whose menu lists EPUB, which AO3 then refuses, never fell back to
   HTML. Fixed as above.
10. Docs: "Delete and open again" reopened the kept file. Fixed wording above.
11. Compile: `AO3HTMLLibraryGate` is read from nonisolated code. Fixed: the enum
    is `nonisolated`.

### P2 findings left

- Opening an HTML work does not move it up Continue Reading (the price of item 1).
- A failed Download from a button shows no message; open the work to see why.
- The reader hides no tab bar and keeps the system colour scheme.
- A newly made metadata stub is not discarded when an open fails.

### Added tests (unrun)

`aRefusedEPUBFallsBackToTheListedHTMLOnce`, `aRateLimitedEPUBDoesNotTryHTML`,
`bulkDownloadStopsOnAO3PushbackAndSkipsOneBadWork`,
`aFollowedRedirectIsSeenByItsPathNotItsQuery`.

## Round 4 (2026-12-13)

Four new reviewers, each fresh, none from rounds 1 to 3.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Phone journey | 0 | 4 |
| Compile check | 0 | 1 (unsure) |
| AO3 request accounting | 1 | 8 |
| Hostile HTML files | 1 | 2 |

### P0 and P1 findings and fixes

1. Reader file (P0): the region scanner and SwiftSoup disagreed on where a tag
   starts after `<` and a non-ASCII byte, and on where a doctype with a quoted `>`
   ends, so a crafted file could make them split chapters differently. Fixed: such
   a tag start refuses the file, and a doctype ends at its first `>`.
2. Pacing (P0): Download Missing Copies, bulk Save and Want to Read preservation
   still ran one paced request after another with no pause, signed in, and kept
   going after AO3 pushed back. Fixed: one shared anonymous loop, 2 s apart, that
   stops on pushback.
3. Pacing: a redirect inside the anonymous HTML download, and the EPUB download's
   redirect, were not booked. Fixed, and anonymous hops are capped at 3 on AO3 only.
4. Pacing: a missing or bad `Retry-After` held 300 s, not DESIGN's 120 s, and zero
   or negative held nothing. Fixed.
5. Pacing: background loops kept starting requests during a 429 hold. Fixed.
6. Pacing: an EPUB failure from a timeout or a 5xx still tried HTML. Fixed: only a
   404 or plain HTTP error falls back.
7. Pacing: the availability check and the queue's confirm step used the signed-in
   session. Fixed: anonymous.
8. Phone: Download marked a finished work unfinished and marked it saved before
   any copy existed. Fixed.
9. Phone: a failed Download from Work Detail or a Download button said nothing.
   Fixed: Work Detail shows the error, the button an alert.
10. Phone: reading an HTML copy never moved it up the shelves. Fixed with a local
    read time.
11. Phone: the scroll place lived in view state that a rebuild could reset.
    Fixed: it lives in a small reference object.
12. Compile (unsure): `writingToolsBehavior` is not on visionOS. Fixed: wrapped.
13. Reader file: no cap on chapter children, so a file of bare tags could fill
    memory. Fixed: 60,000 at most.
14. Reader file: raw AO3 input kept a `kudos-missing-image` span, so an author
    could pass prose off as an image placeholder. Fixed: only a stored copy keeps it.

### P2 findings fixed

- Two downloads of the same work finishing together failed with "file exists";
  the second now replaces the first.
- The sync migration counted an HTML place as an EPUB place; it no longer does.

### P2 findings left

- A Download button's alert may not show when the button sits inside a menu.
- The work-page redirect is booked only after a GET that succeeds.
- AO3's static maintenance page (a 503) is not recognised as maintenance.
- The EPUB download uses the fixed `/downloads/<id>/work.epub` path with no hop cap.
- The reading-progress label ignores the HTML place.
- Download Missing Copies gives no summary when it stops.
- A very long chapter is laid out on the main thread when it opens.
- The whole file is buffered before the 64 MiB check.
- Works nested deeper than 64 elements are refused.

### Added and changed tests (unrun)

Added `rawInputDropsAPlaceholderSpanAStoredCopyKeepsIt` and
`aTagStartBeforeANonASCIIByteIsRefused`; `bulkDownloadContinues` tests now call
`WorkDownload` and expect a non-work page to stop the run. Changed
`scanReadsSurface429WithoutTheClientRetry` to use a fresh client per case, since a
429 now holds the client, and the sanitiser idempotence checks to pass
`storedCopy: true`.

## Round 5 (2026-12-14)

Four new reviewers, each fresh, none from rounds 1 to 4.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Regressions from round 4 | 0 | 1 |
| Compile check and tests | 0 | 1 |
| Existing features | 1 | 4 |
| First-hour tester | 0 | 6 |

### P0 and P1 findings and fixes

1. Pacing (P0): bulk Want to Read made a live lookup per work with no pause and
   kept going through a 429 hold. Fixed: 2 s between live lookups, stop on a hold.
2. A restricted work (AO3 sends a login page) stopped every bulk run. Fixed: it is
   `loginRequired` and is skipped.
3. The download queue failed every remaining item after one 429. Fixed: it waits
   out the hold.
4. Rank Top 100 could spend a request during a hold and lock itself out. Fixed.
5. Bulk Download could not be cancelled, said nothing when it stopped, and could run
   twice at once. Fixed: one run at a time, with a notice when it stops early.
6. Rotating the phone lost the reading place. Fixed.
7. Shelves did not re-sort after reading an HTML copy until a relaunch. Fixed.
8. Clear Reading Positions also wiped the local read time. Fixed.
9. A Download button's failure alert was lost inside menus. Fixed: app-wide notice.
10. Compile: `PreservationAvailabilityTests`' `Calls` class picked up main-actor
    isolation. Fixed: `nonisolated`.
11. Existing features (left, from the merged T-684 lane): a backup or Folder Sync
    merge lets the newer availability check decide the Last Copy flag. Every path
    that sets the flag stamps the check, so this needs a clock skew to go wrong;
    left for the T-684 owner.

### P2 findings left

- Read and Download can fetch the same work at the same moment.
- A very long chapter is still laid out on the main thread.
- Work imports check availability with the signed-in session.
- The series re-check revisits flagged works on every run.
- The macOS reader fallback is plain; the layout cache ignores text size category.
- VoiceOver says "Restoring EPUB" in the HTML reader.
- "Couldn't Open Reader" has no Retry button.
- A single Download does not show the queue banner.

### Added and changed tests (unrun)

`aLoginRedirectIsNotAWorkPage` now expects `loginRequired`, and checks that bulk
runs skip it. `PreservationAvailabilityTests.Calls` is `nonisolated`.

## Round 6 (2026-12-14)

Four new reviewers, each fresh, none from rounds 1 to 5.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Compile check and tests | 0 | 1 |
| Small phone, large text, VoiceOver | 0 | 4 |
| Request pacing | 0 | 6 |
| Data safety | 0 | 2 |

Two reviewers found the same P1, so 12 distinct P1s.

### P1 findings and fixes

1. Round 5 made preservation's availability check use the signed-in session for
   every run over many works (series, Keep offline, bulk Save). Fixed: anonymous
   again; only Work Detail's single-work retry passes the signed-in fetch.
2. Series, bulk Want to Read and Keep offline runs kept going through a 403, 5xx,
   maintenance or being offline, because `preserve` turned those into a failed
   outcome. Fixed: those runs ask `preserve` to rethrow pushback and stop.
3. The download queue read an item's index before waiting out a hold; a Cancel
   during the wait could crash it. Fixed.
4. The download queue put a 429'd item back in line with no limit. Fixed: once.
5. Keep offline could run twice for one queue and kept going when turned off.
   Fixed: one run per queue, and it checks the setting before each work.
6. Redirects followed by the metadata fetches (anonymous and signed in) were not
   counted against the request budget. Fixed.
7. A failed open from a card left a metadata stub that synced and backed up.
   Fixed: a record the tap made is dropped when no copy arrived.
8. Round 5's stub cleanup on a failed Download could delete for good a work just
   revived from Recently Deleted. Fixed: only a record that tap made is dropped.
9. Reading progress outside the reader ignored the HTML place (the ring showed
   chapter 1). Fixed: the place now stores its chapter number and count.
10. The tab bar stayed under the HTML reader. Fixed: hidden, as in the EPUB reader.
11. A system text size change did not apply until the reader was reopened. Fixed.
12. Delete then Download brings back the same copy (Delete only moves the work to
    Recently Deleted). Partly fixed: the unreadable-copy message now says to empty
    it from Recently Deleted first. A Re-download action is left.

### P2 findings fixed

- After Clear Reading Positions, the reader opened on the front matter; it now
  opens at chapter 1.
- Leaving the reader for a deleted work no longer saves a place for it.

### P2 findings left

- Contents and Read Aloud buttons show for HTML copies; Contents on a work with no
  copy can leave the EPUB reader's Contents sheet queued.
- Just opening the reader counts as reading (it saves a place).
- VoiceOver reading does not save the place; some labels are off.
- Text size steps 0.1 per menu trip and shows no current size; no upper cap.
- No Mark as Finished at the end of the last chapter.
- An install from a second, overlapping download resets the place.
- Going to a normal build and back can orphan HTML files; no launch sweep.
- Sync can skip an incoming place for a work read only in HTML.
- No app-wide single-run lock across all bulk features; bulk Download can't be
  cancelled; the session check skips the pacer.
- The queue shows items as queued during a long hold with no message.

### Added tests (unrun)

`anHTMLPlaceGivesStoryProgressAndAnOlderPlaceDecodes`.

## Round 7 (2026-12-14)

Four new reviewers, each fresh, none from rounds 1 to 6.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Regressions and compile, rounds 5 and 6 | 0 | 3 |
| Flaky network, subway tester | 0 | 3 |
| Hostile download content, rendering | 0 | 0 |
| Big library and sync | 0 | 3 |

Two reviewers found the same Want to Read P1, so 8 distinct P1s.

### P1 findings and fixes

1. Want to Read and Keep offline made an EPUB request (AO3 answers /404) and a
   work-page check for works that already had an HTML copy, then marked them
   failed. Fixed: a readable HTML copy needs no request; the EPUB status is left.
2. Round 6 made adding one work to Want to Read check AO3 anonymously, so a
   restricted work could read as deleted for a signed-in user. Fixed: the card
   and Work Detail pass the signed-in fetch; runs over many works stay anonymous.
3. Round 6's remote-reader stub cleanup ran on disappear, which also fires when a
   screen is pushed on top. Fixed: removed.
4. `AO3HTMLLibraryStore.progress` was main-actor but read from nonisolated
   insights code (possible compile error). Fixed: `nonisolated`.
5. A bulk download that skipped every work ended with no message. Fixed: "Saved X
   of Y"; TLS failures and bad responses now stop the run.
6. Killing the app during a Want to Read download left the work "preserving"
   for good, which disabled its Want to Read toggle (older than this build).
   Fixed: busy now means a run in this launch.
7. Queue screens, What Fits and Keep offline counts counted only EPUB files, so
   they disagreed with Library about HTML copies. Fixed (sizes still count EPUBs
   only).
8. Left: shelf sorts read the HTML read time per comparison (lock and dictionary
   lookup); estimated, not measured, cost on very large libraries.

### P2 findings left

- An author can write text that looks like an `[Image: ...]` placeholder, and
  chapter titles in Contents are not cleaned of bidi or zero-width characters.
- One huge chapter is built and laid out on the main thread.
- A stored copy is not depth-checked again on open (only the sanitiser writes it).
- An install racing a delete can leave the deleted work's text on disk.
- A cut-off download is reported as "didn't look like this work".
- A single Download and a bulk run can fetch the same work; no progress shows on
  Work Detail; a failed open has no Try Again; Low Data Mode is not checked.
- Temp files from refused EPUB attempts are not deleted.
- Card bar and chapter label can come from different readers; insights mix
  synced and local read dates; finished HTML copies are never freed; some
  wording still says "not downloaded".
- Bulk Want to Read counts the work that met pushback as skipped (off by one).

### Tests

No tests added or changed this round.

## Round 8 (2026-12-14)

Four new reviewers, each fresh, none from rounds 1 to 7.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Compile and type check | 0 | 0 |
| First-evening tester | 0 | 5 |
| Concurrency and deleted models | 0 | 3 |
| Privacy and project rules | 0 | 1 |

### P1 findings and fixes

1. A download failure notice named the work, which could show a work that had
   been hidden again. Fixed: "Couldn't download this work."
2. My copy, the strip, the download status and Home's queue row counted only the
   EPUB, so an HTML copy read as "Not on this device" and "not downloaded".
   Fixed: they use the copy on the device, with its size and kind.
3. Want to Read on a work with an HTML copy read "Preservation queued" for good.
   Fixed: "Offline (HTML copy)"; a Preserving left by a killed app reads queued.
4. Code read the work after a wait (install, restore, `downloadCopy`'s defer),
   which can crash on a deleted model. Fixed: the id is read before the wait.
5. Two taps on the same work (Home and Work Details, or a tap during a bulk run)
   sent two download-menu requests. Fixed: a second caller waits for the first.
6. Keep offline ran on works deleted while the run waited. Fixed: they are skipped.
7. Keep offline and Want to Read still asked for the EPUB link, which AO3 answers
   with /404, so they never saved a copy. Fixed: on this build they go through the
   download menu, anonymously.
8. Read Aloud from Home or Work Details opened an HTML copy and did nothing.
   Fixed: a notice says Read Aloud isn't available for HTML copies yet.
9. Replacing an HTML copy reset the reading place. Fixed: the place is kept.

### P2 findings left

- Storage sizes count EPUBs only; the bulk "couldn't download" count includes
  works skipped as duplicates or hidden.
- Overlapping preserve runs share one busy entry; Keep offline run records are
  never removed.
- DESIGN.md deviations: the EPUB-then-HTML second request, the made-up EPUB URL,
  a signed-in HTML redirect without the hop guard, and the gate has no build guard.
- The reader load doesn't check for cancel; Contents doesn't open the contents.
- Download from a search card clears Finished; Delete Permanently doesn't mention
  the HTML copy; finished HTML copies are never freed; HTML copies never pick up
  new chapters; VoiceOver says "Restoring EPUB".
- Keep offline and Want to Read fetch anonymously, so a restricted work isn't saved
  by them (Download still works signed in).

### Tests

No tests added or changed this round.

## Round 9 (2026-12-14)

Four new reviewers, each fresh, none from rounds 1 to 8.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Compile and type check of rounds 7 and 8 | 0 | 2 |
| First-week tester | 0 | 4 |
| Request pacing and downloaded content | 0 | 2 |
| Data integrity and copy lifecycle | 0 | 2 |

Some P1s overlapped, so about 8 distinct ones. No script, image, style or link
from a downloaded file can run or load (reviewed again).

### P1 findings and fixes

1. The download queue (Keep offline queues and collections, quick add, Move to
   queue, subscribe) only asked for the EPUB link, which AO3 answers with /404,
   and re-queued works that already had an HTML copy. Fixed: works in the library
   go through the download menu, an HTML copy counts as downloaded, and the run
   stops on pushback or offline (the EPUB-only path keeps its old behaviour).
2. Bulk Want to Read and Add to Queue from Library ran with no gap between works
   and never stopped on pushback. Fixed: one shared runner adds every membership,
   then fetches one work at a time with a gap, a hold check and a stop.
3. Round 8's change made Want to Read on one work download anonymously, so a
   restricted work failed for a signed-in user. Fixed: single-work callers
   download signed in; runs over many stay anonymous.
4. A Keep offline or Want to Read download that got an EPUB reset the reading
   place to chapter one, which could sync back to the other device. Fixed: only
   Read resets the place.
5. HTML copies whose work is gone (deleted for good on a build without this test,
   or an app killed mid-delete) stayed on disk with their place for good. Fixed: a
   launch pass removes them; it does nothing when the library is empty.
6. Work Details said an offline HTML copy was waiting or needed restoring, showed
   Retry Queue Preservation, and said a finished HTML copy was removed. Fixed.
7. Reading into the Afterword dropped progress to about one chapter's worth and
   hid the chapter label. Fixed.
8. Left: new chapters can't reach an HTML copy. The only way is Delete, empty
   Recently Deleted, then download again, which loses the place.

### P2 findings fixed

- A caller waiting on another download now checks for cancel, and a Read that
  waited behind a Download still clears Finished.
- Delete Permanently mentions the HTML copy; Contents no longer arms the EPUB
  chapter sheet for an HTML copy; `removeCopy` refreshes the shelves; the reader
  load checks the work still exists.

### P2 findings left

- A waiter whose first download failed tries again itself (two requests).
- A work-page 404 can fetch the same page again to confirm.
- Signed-in and anonymous work-page and EPUB fetches don't use the redirect hop
  guard (DESIGN.md rules 3 and 5).
- Separate runs (Keep offline, series, queue, bulk) can overlap and cut the gap.
- `preserveSeries` counts an HTML save as failed.
- Queue items for works not yet in the library still take the EPUB-only path.
- Finished HTML copies are never freed; Replace restore keeps device-only places;
  queue settings and the Subscriptions board count HTML copies as 0 bytes or not
  downloaded; the reader never marks a work finished at the end.
- Long one-chapter works are built and laid out on the main thread (unmeasured).
- A Keep offline or Want to Read download that gets an EPUB skips tag backfill.

### Tests

No tests added or changed this round. Tests that inject a downloader keep the old
EPUB-only paths.

## Round 10 (2026-12-14)

Four new reviewers, each fresh, none from rounds 1 to 9.

| Reviewer focus | P0 | P1 |
| --- | --- | --- |
| Compile and type check of round 9 | 1 | 0 |
| Download runs after round 9 | 0 | 0 |
| Reading experience | 0 | 1 |
| Privacy and project rules | 0 | 2 |

### P0 and P1 findings and fixes

1. P0: round 9's new log line in `AO3HTMLLibraryStore` needed `import OSLog`
   (member import visibility is on), so the app would not have built. Fixed.
2. A download kept the rating already on the row, so a work rated up on AO3
   could open uncovered. Fixed: the rating comes from the verified work page's
   own `dl.work.meta.group`, blank when it has none (undetermined, hidden).
3. The HTML reader's bars, title and status bar followed the app theme, so a dark
   page under a light app theme had black text on black. Fixed.
4. Left, matters only once AO3 offers EPUB again: the availability check after an
   import is signed in by default, and remote bulk Download still imports EPUBs
   with no gap or stop.

### P2 findings fixed

- A preface place no longer reads as 0% progress.
- Series runs count an HTML copy as saved.

### P2 findings left

- A run that stops on pushback leaves the untried works queued with no message
  and no Retry; the download queue's banner just disappears when it stops.
- A Read that waits behind a Download opens a finished work at its old place.
- The download-menu branch of the queue skips the Keep-offline re-check and the
  import's finishing steps; works not in the library or in Recently Deleted still
  take the EPUB-only path; runs can overlap; the queue waits out a 429 hold.
- `preserveMany` pauses 2 s even before works that need no request.
- Reader: a line break becomes a paragraph; centred and right-to-left text are
  ignored; a list item with a paragraph puts the bullet alone; long one-chapter
  works freeze while laid out; VoiceOver has no heading levels or chapter
  announcement; Next Chapter leads to the Afterword; an out-of-range place falls
  back to chapter one; very long lines in landscape.
- `ao3_download_maintenance.html` copies AO3's own maintenance page; it needs a
  source and license line in the facts file.

### Tests

No tests added or changed this round.

## Round 11 (2026-12-14)

Four new reviewers, each with a fresh context and a different focus.

| Focus | P0 | P1 |
| --- | --- | --- |
| Whole-branch compile | 0 | 0 |
| Hiding and rating | 0 | 1 |
| Day-one tester | 0 | 2 |
| Failure modes | 0 | 0 |

Fixed in d2aac59:

- P1: a work whose rating, read on download, hides it under the reader's settings made a
  bulk Download stop silently (it threw CancellationError). It now throws
  WorkDownloadHiddenError.ratedUp with its own message, so the other works go on.
- P1: an older EPUB place showed over the HTML reader's place in progress, the Home footer,
  the detail strip and the resume card. `Work.usesHTMLPlace` now decides.
- P1: Retry on Work Details said it failed when the HTML copy had in fact landed. It now
  says an offline copy is saved.
- P2: the trusted rating is read only from `div.work dl.work.meta.group` outside the work
  text; a blank rating never overwrites a known one; the rating is saved even when the
  download then fails.
- P2: "Offline (HTML copy)" and the series "already offline" check look for a readable EPUB
  file, not the hasEPUB flag. A cancelled Read on Work Details shows no error.
- Test added (unrun): the rating comes only from the trusted metadata block.

Left (P2): no reindex after a rating change; a single Download gives no notice; the
"delete and redownload" message has no Download Again button; long chapters lay out on the
main thread and the reader parse can't be cancelled; no size cap while downloading; stale
replacement folders; two windows can overwrite each other's place; the page is parsed
twice; DownloadQueue checks the queued item's rating; a failed Read can leave a stray
record; Contents and new chapters for HTML copies.

## Round 12 (2026-12-14)

Four new reviewers, each with a fresh context and a different focus.

| Focus | P0 | P1 |
| --- | --- | --- |
| Compile check of rounds 10 and 11 | 0 | 0 |
| The reading session | 0 | 0 |
| Network politeness, failures, sanitizer | 0 | 1 |
| Library bookkeeping | 0 | 2 |

Fixed in 4dea6b9:

- P1: "Download series" queued works not yet in the library went to the EPUB link, which
  answers /404 while EPUB is off (two counted requests, then a failure). The queue now makes
  a record and goes through the download menu.
- P1: a queue page counted only EPUBs as offline (header, Offline filter, sources card).
- P1: Home's Recently Updated "Offline" pill left out HTML-only works.
- P2: Home section lists and queue pages redraw when the HTML reader saves a place.
- P2: only a changed rating reports "rated up"; another reason to hide stops quietly.
- P2: an HTML place from an earlier build (no chapter numbers) no longer shows an old EPUB
  place.
- P2: `<br>` is a line separator, so poetry and lyrics keep single spacing; trailing breaks
  are trimmed.
- P2: an EPUB error page's temp file is removed.

The sanitizer review found no gap: script, style, svg, math, base, meta, link, iframe, form,
object and template are dropped with their contents; `on*`, `style` and `data-*` attributes
go; links are http(s), anchors or archive paths only; images become alt text; the reader is
a native text view, so nothing in a file is fetched or run.

Left (P2): finished HTML copies are never freed, and freeing a work with both files keeps
the HTML; History grouping, Abandoned and the resume card's "last read" use the synced date
only; some storage and availability messages ignore HTML copies; Contents and chapter links
don't reach the HTML reader; finishing a work in the HTML reader doesn't mark it Finished;
long one-shots lay out on the main thread; no theme control inside the HTML reader;
signed-in redirects aren't host-checked; a missing work's page is fetched twice; bulk runs
aren't serialized app-wide; a 503 is retried twice before the bulk stop.

## Round 13 (2026-12-14)

Four new reviewers, each with a fresh context and a different focus.

| Focus | P0 | P1 |
| --- | --- | --- |
| Compile check of round 12 | 0 | 2 |
| Fresh install and upgrade | 0 | 2 |
| Races and interleavings | 0 | 1 |
| What the tester sees | 0 | 2 |

Fixed in 7f9b3c7:

- P1: a series download made a second record beside a match in Recently Deleted. It now
  restores the match, as the EPUB import does.
- P1: series records made on the HTML path had no author or summary. Queue items now carry
  AO3's listing, applied to the new record.
- P1: deleting or hiding the work being fetched ended a whole bulk Download run with no
  notice. Only a real cancel ends it now; the run also re-checks each work after its pause,
  and a restore returns early when any readable copy already landed.
- P1: Want to Read from a search result, and the row/menu toggle, downloaded signed out, so
  a restricted work failed for a signed-in tester.
- P1: Update on an EPUB work asked for the EPUB link, which answers /404. It now reads the
  download menu; an HTML-only answer leaves the EPUB and says so.
- P1: queue storage sized HTML copies as zero and called them EPUBs.
- P1: at the largest text sizes nested quotes and lists left a column a few characters wide.
  The indent step and depth are capped.

Left (P2): the series record is saved before the fetch, so an app kill mid-fetch leaves a
bare row; a queue fetch that fails could drop a record a Read is waiting on (narrow);
places saved by an earlier build still fall back to EPUB-era chapter fields; a failed
card-tap Read leaves an empty record; `preservationState` uses hasEPUB; the EPUB step of the
menu path ignores the session; "EPUB" wording in a few retry and VoiceOver strings; "Saved
0 of 1" when a work was already downloading; Read Aloud and Contents dead-end for HTML
copies; no "+N new" update for HTML copies; the resume card's "Opened" date and the reader
error screen; Contents doesn't mark the current chapter for VoiceOver.

## Round 14 (2026-12-14, fixed 2026-12-16)

Four new reviewers, each with a fresh context and a different focus.

| Focus | P0 | P1 |
| --- | --- | --- |
| Compile check of round 13 | 0 | 0 |
| HTML content and parsing | 0 | 3 |
| Sessions and privacy | 0 | 1 |
| A day of queues | 0 | 3 |

Fixed in 2c41437:

- P1: the EPUB step of a signed-in download went out without the session, so a restricted
  work got the sign-in page and failed as a broken package. The EPUB step now treats the
  sign-in page as a refusal, and a signed-in download falls back to the HTML link, which
  carries the session.
- P1: a queue run stopped by pushback (or by closing the app) left works "queued" or
  "preserving" with no Retry. Work Details now offers Retry when no run is live, and the
  footer no longer says a stopped run is still going.
- P1: works moved into a keep-offline queue still downloaded after being moved out. The
  download-menu path now re-checks the queue.
- P1: scene-break spacers (`<p>&nbsp;</p>`, `<p><br></p>`) were dropped, so scenes ran
  together. They are kept as empty paragraphs.
- P1: em spaces and full-width spaces (poetry and CJK indents) were collapsed to one space
  and stripped. Only HTML's own whitespace collapses now.
- P1: a saved place in the Afterword moved into a new chapter after a re-download. The
  place is found by chapter number, or by how many chapters came before it.
- P2: a Recently Deleted work restored for a queue download goes back there if no copy
  came; a merged series item fills a missing listing; Update moves its ring.
- Test added (unrun): spacers and written indents survive.

Left: long one-shots still lay out on the main thread (a likely freeze of a few seconds on
very long works, not measured); no stop notice for queue runs; launch doesn't reset a stale
"preserving" status (Retry covers it); signed-in redirects aren't capped; `anySignedIn()`
picks the first signed-in window; `WorkAvailability.verify` defaults to signed in for import
checks; deleting a queue doesn't stop its keep-offline run; removing from Want to Read in
the queue browser keeps queue-only records; images with no alt vanish; `<li><p>` puts the
bullet on its own line; `<q>` has no quote marks; lettered and roman lists number 1, 2, 3.

## Round 15 (2026-12-25)

Four new reviewers, each with a fresh context and a different focus. From this round the
owner asked for rounds until one finds nothing left to fix, so P2s are fixed too.

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 14 | 0 | 0 | 4 |
| The reader, including accessibility | 0 | 2 | 7 |
| Very large works on an older phone | 0 | 1 | 6 |
| Failures and interruptions | 0 | 0 | 9 |

Fixed in 88b6e62:

- P1: `align`, `<center>` and `dir` were ignored, so centred scene breaks and right-aligned
  sign-offs showed left-aligned. Blocks now carry alignment and direction.
- P1: Home and Work Details named the chapter from the story fraction times AO3's latest
  chapter count, which drifts once a work in progress gains chapters. An HTML place is now
  named by its chapter number, and the last-opened label uses the HTML read time.
- P1: a long one-shot was built and laid out whole on the main thread (open, rotate, text
  size). Long sections now show in parts of about 24,000 characters; the saved place is
  still a place in the section, so shelves and older places are unchanged.
- P2 reader: `<li><p>` marker on its own line; `<q>` marks; lettered and roman lists;
  `<pre>` spacing; VoiceOver heading levels and an announcement on chapter changes;
  Contents as a sheet opened at the current chapter (Work Details' Contents opens it);
  Text Size first; the app's Reading settings (size, line height, margin, justify) apply;
  leaving the reader cancels its parse; shelves redraw only when the chapter changes.
- P2 downloads: signing out mid-download stops it; Update asks for the EPUB only (no HTML
  GET it would throw away); remote-card Download keeps Finished; a failed save after the
  copy is written no longer reports a failed download; install skips the digest read-back.
- P2 runs: bulk stops after two refused downloads in a row, counts only works it tried, and
  says when registered-only works need Work Details; a stopped queue run says why; a 429
  wait shows the minutes left; the 429 hold survives a relaunch and its message gives the
  minutes.
- P2 Work Details: Retry only where a queue keeps the work offline; "Downloaded" says when
  the copy isn't on this device (an HTML copy made on another device doesn't sync).
- Test fixed: the scene-break test counted the chapter heading as a paragraph.
- Tests added (unrun): alignment, lists, quotes and preformatted text; parts and the place
  mapping; scroll-only saves.

Left: images with no alt text stay dropped (DESIGN.md option a, the owner's call); a
Recently Deleted work restored for a queue download stays restored if the app is killed
mid-download; reading from a remote card can leave an empty record when the download fails
(removing it could pull the record out from under Work Details); a chapter link opens an
HTML copy at its saved place, not the linked chapter; the reader's own font choice is not
the app's font setting; the rule reads as three bullets to VoiceOver.

## Round 16 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 15 | 0 | 1 | 5 |
| Moving around the reader and keeping the place | 0 | 2 | 4 |
| Safety, privacy and AO3 politeness | 0 | 1 | 2 |
| A week of ordinary use | 0 | 5 | 5 |

Fixed in 791ab5a:

- P1: availability checks after an import used the signed-in session by default, so a
  multi-file import checked every work from the user's account. Anonymous by default now.
- P1: an HTML copy could never get new chapters (Update needed an EPUB). Update now
  downloads the work again over the HTML copy and keeps the place.
- P1: Update on an EPUB AO3 lists but won't send said "couldn't be found"; it now says only
  HTML is offered.
- P1: an Afterword place after a re-download with new chapters opened near the end of the
  first new chapter. It opens at that chapter's top.
- P1: Work Details' resume card didn't redraw after reading in the HTML reader.
- P1: Library's Last Read sort, queue "Last Read", update-check order and Abandoned ignored
  HTML reads.
- P1: the Storage and History sheet said "Never" opened, no progress and no download date
  for an HTML copy.
- P1: an HTML copy of a work AO3 removed showed as Unavailable, not Last Copy.
- P1: "Keep works you read" didn't apply in the HTML reader.
- P2: place kept per part; a restore reports its place; Contents on the current chapter
  goes to its top; stored chapter count follows a re-download; Home skips an old EPUB
  locator; Customize and the margin range as in the EPUB reader; macOS shows one part;
  signed-in download redirects counted, capped and kept on https AO3; the 429 hold also
  runs on the uptime clock and a bad stored hold is dropped; queue runs stop after two
  refused downloads; the 429 wait shows its end time; wording for HTML copies (not freed on
  finishing, queue removal toast, storage bar, backup message).

Left: a remote-card Read that fails can leave an empty record (removing it could pull it
from under Work Details); Free Up Space neither counts nor frees HTML reading copies; the
work-page fetch for a download counts a redirect chain as one hop; whether VoiceOver's
Headings rotor reads heading levels in a text view, and whether the Contents sheet opens
when loading ends during the push, need a check on the phone.

## Round 17 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 16 | 0 | 0 | 3 |
| HTML copies across devices and over time | 0 | 1 | 3 |
| Reading counts, Insights and finishing | 0 | 2 | 5 |
| From AO3 listings into the library | 0 | 2 | 6 |

Fixed in 338bbd1:

- P1: the HTML reader kept no reading sessions, so time read, streaks and Insights missed
  it. It now opens, pauses, resumes, notes activity and closes a session as the EPUB reader
  does, with the start and chapter taken from the HTML place.
- P1: reading to the end of a completed work never moved it to Finished. It does now,
  without stamping the synced reading date.
- P1: Update on an HTML copy could install an EPUB beside it, which started the reader over
  and left the HTML file to come back stale later. Update now stays HTML, and only counts
  new chapters as seen when a copy was written.
- P1: bulk Download from search, tag, author and series listings used the EPUB link alone
  (off at AO3). It now uses the download menu, anonymous and paced, and drops records that
  got no copy.
- P1: New to You's Save used the EPUB link alone; so did saving a work for a writing
  submission. Both use the download menu now.
- P2: bulk Want to Read keeps adding after pushback; a hiding rating stops before the
  download GET; caught up and back-from-Waiting read the HTML place; Library's Reading Now
  card, Subscriptions and two Insights figures use it; no Read Aloud for HTML-only works;
  deleting during an Update keeps the old copy; queue refusal count resets on success; the
  429 hold compared by time left; the reader reports a stopped download; series results
  mention registered-only works.

Left: an EPUB that arrives by Folder Sync or a merge restore on a work with an HTML copy
wins, and the HTML file stays until the work is deleted for good; Clear Downloads and the
held-copy sweep don't free HTML copies; the launch orphan sweep doesn't run on an empty
library; a remote-card Read that fails can leave an empty record; a chapter link opens an
HTML copy at its saved place; a series download's new records still get one tag-refresh
GET each (it fills their tags, and it is paced).

## Round 18 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 17 | 0 | 0 | 6 |
| Reading log, finishing and Keep works you read | 0 | 3 | 4 |
| Runs over many works and the queue | 0 | 0 | 11 |
| The first hour on the phone | 0 | 1 | 3 |

Fixed in c67f5f9:

- P1 (from round 17's finish): the end check sat behind the activity throttle, so it
  usually missed the scroll that reached the end, and a part that fits on screen never
  reached it. It now runs on every scroll, on leaving and on going to the background.
- P1 (from round 17's finish): a restored place at the end finished the work again on
  opening, which broke rereading. The end counts only after the reader was on the last part
  short of its end in this sitting.
- P1 (from round 17's sessions): after a privacy relock and reveal the sitting was never
  reopened, so the rest of the visit wasn't logged. It reopens now.
- P1: Work Details' strip showed a made-up progress for works never opened.
- P2: a session opened after the app left the foreground starts paused; Contents to the
  Afterword no longer finishes; a preface place shows no progress instead of another
  copy's; the Library section list redraws on an HTML place change; Update on a
  registered-users EPUB says why; one work added to a Keep-offline queue downloads signed
  in; listing bulk Download says when downloads are already running and counts only works
  left without a copy; bulk Want to Read gives the real stop reason; series and queue stop
  messages counted and worded right; a work saved for a writing submission gets its title;
  Insights' Still Reading names the HTML chapter.

Left (P2): refusals in a row stop only the library bulk run and the queue, not Keep offline,
preserveMany or series runs; bulk runs of different kinds share the pacer but not one lock;
Keep offline and preserveMany stop on pushback without a notice; library Download All has no
cancel or overall progress; listing bulk Download restores Recently Deleted works before
fetching; a deleted work's page is fetched twice in preserve runs; a series run that stops
still reads "complete"; session rows keep EPUB spine fields for HTML sittings; a copy behind
AO3 counts progress against its own chapter count.

## Round 19 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 18 | 1 | 0 | 2 |
| EPUB-only regressions | 0 | 1 | 9 |
| The HTML reader's state logic | 0 | 0 | 10 |
| Every new user-facing string | 0 | 3 | 9 |

- P0, fixed in 476e92f before the Mac build: an `if let` on a non-optional in `go(to:)`
  would not have compiled. The end-of-work arming was also tightened there (arms below 98%,
  a short last part restored at its end doesn't finish again, text size keeps a short
  chapter's place, no finish for a work being deleted).
- Merged `claude/rd-html-chapter-lengths` (db7d4f0) as d4dee62: chapter bars for HTML
  downloads.

Fixed in d6425c3:

- P1: a first HTML copy dropped the work's EPUB place (synced or from a freed EPUB). It now
  takes it over by chapter.
- P1: runs stopped by a non-work page or refused downloads gave single-work advice ("sign in
  and try again"). They now say AO3 may be checking traffic.
- P1: the registered-users hint was shown signed out, where it can't help. It now fits the
  sign-in state.
- P1: Work Details said a stopped download was "waiting". It now says it didn't finish and
  points to Retry.
- P2: wording and plurals across run results, sign-in errors, the rating hide, sanitiser
  errors, the backup note, the storage label and footers; the reader's title shortens beside
  a part; Previous and Next name non-chapter sections; a place at the top of About This
  Work is kept; an Afterword place whose end notes are gone reopens at the last chapter's
  end; `forReading` passes through the EPUB-only path; no false "already running"; the
  launch sweep skips when there's nothing to sweep.

Left (P2): Update on an EPUB work spends four counted requests before saying only HTML is
offered; a 429 is no longer retried in place; the orphan flow saves each work signed in with
no gap; `preserveMany` waits 2 s even for works it doesn't fetch; a notice can replace an
Undo toast; DownloadQueue tests read the real hold; a one-frame flash of the old offset on a
chapter turn is likely; Bold Text and the font choice aren't applied; macOS doesn't track
the scroll place.

## Round 20 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 19 and the merge | 0 | 0 | 4 |
| Whole-branch compile sweep | 1 | 0 | 0 |
| AO3 requests per action | 0 | 1 | 5 |
| The reading place as data | 0 | 1 | 5 |

- P0, also reported by the Mac build of 4acecc0: HTMLReaderView.swift used
  `work.modelContext` without `import SwiftData`, an error under member import visibility.
  Fixed in d3d9f65. No other changed file lacks an import it uses.

Fixed in 5ab72f3:

- P1: an HTML place's progress was worked out against the copy's chapter count but shown
  against AO3's, so a work in progress whose copy was behind read as further along (up to
  "100%"). It now counts against the larger of the two.
- P1: every download whose menu listed EPUB sent an EPUB GET sure to fail while AO3 has EPUB
  off. After one refusal, downloads go straight to HTML for six hours.
- P2: caught up needs the last chapter read to its end; EPUB-place seeding only keeps an
  in-chapter place from a chapter; fewer chapters clamp the place; Clear Reading Positions
  sees a place at the top of About This Work; the card label has no EPUB fallback; the
  unfinished-download footer holds during a run; the registered-users hint fits one work;
  the orphan flow keeps a gap between works.

Left (P2): a series download's new record and Want to Read re-read the work page the plan
already read; signed-in adult chaptered works send a third page GET; a requeued item after a
429 re-reads its page.

## Round 21 (2026-12-25)

The Mac built 8443cf8: the app compiled and 5,050 tests passed. Three `#require` lines in
AO3HTMLPhoneBuildTests didn't compile (a key path in the macro); fixed in 04affcd.

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 20 | 0 | 0 | 3 |
| Work Details in every state | 0 | 1 | 8 |
| Shared state and ordering | 0 | 0 | 5 |
| The branch's tests | 0 | 0 | 7 |

Fixed in 04affcd:

- P1: a chapter link opened an HTML copy at its saved place. It now opens that chapter.
- P2: only a 404 turns EPUB off for a while, and a served EPUB turns it back on; a series run
  checks the 429 hold only before a request (this also fixes two tests that read a real hold);
  Want to Read says when AO3 offers no download; Work Details shows the copy's status line
  for library works and counts an HTML copy as kept; a fresh HTML copy clears "new chapters";
  Read Aloud isn't offered when the download would be HTML; a failed Download returns a
  Recently Deleted work there; a tagged or kudosed stub isn't discarded; two tests tightened.

Left (P2): Update on an EPUB work can't succeed while AO3 refuses EPUBs; runs over many works
aren't exclusive app-wide; a waiting Read re-fetches after the first fetch failed; the queue's
hold banner can go stale and Cancel doesn't end the hold wait; a notice can replace an Undo;
the orphan gap is kept after works it didn't fetch; some tests are slow or weak.

## Round 22 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 21 | 0 | 1 (a test that would fail) | 0 |
| First hour on a phone with an old library | 0 | 2 | 5 |
| AO3 rules as code | 0 | 0 | 5 |
| Wording and accessibility | 0 | 1 | 11 |

Fixed in e192202: the failing depth-cap test; download failures no longer tell a signed-in
reader to sign in; a chapter link to a missing chapter says so; the launch session check
waits out a 429 hold; "Section" for parts of a long chapter; the chapter announcement keeps
VoiceOver's focus; Text Size has a value; text size is capped; image placeholders; footer
and notice wording.

Waiting on the owner (P1):

- An EPUB copy of a work in progress can't get new chapters while AO3 refuses EPUBs: Update
  fails and nothing fetches HTML beside the EPUB. Proposed: on that failure, get the new
  chapters as an HTML copy and open that, keeping the EPUB file.
- Which reading place wins depends on which file exists, not which place is newer (a synced
  EPUB place is ignored once an HTML copy exists; a restored EPUB hides the HTML place).

Left (P2): orphaning several works runs signed in (the owner's own works); the EPUB GET has no
hop guard (anonymous); a work page is read twice in some queue runs; the download page GET
takes no coordinator slot; seeding by percentage ignores chapter lengths; Free Up Space
skips HTML copies; an unreadable HTML copy's page has no way forward; a failed open from a
search result can leave an empty record; scene breaks read as bullets.

## Round 23 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 22 | 0 | 0 | 5 |
| The reader's text view bridge | 0 | 0 | 4 |
| Backup, restore, sync and clearing | 0 | 0 | 2 |
| Hostile and odd input | 0 | 0 | 5 |

The owner chose "Switch to HTML" for EPUB works that can't get new chapters. Built in
f05e0ea: Update installs an HTML copy beside the EPUB and the reader opens it from then on.
The EPUB file and its highlights stay, but nothing opens the EPUB after the switch.

Also fixed in f05e0ea: a one-paragraph chapter with line breaks is split at its breaks; one
reader notice at a time; the retry message fits signed-in and signed-out readers.

Left (P2, for the parity task or later): Reading settings' font, bold and spacing aren't
applied; macOS keeps no place; a short last chapter counts as finished on sight; HTML
reading copies are never freed and Free Up Space doesn't count them; Folder Sync and
reinstall don't carry HTML copies or places, and only the export says so; a `<` inside an
attribute refuses a download; the size cap is checked after the body is in memory; run
merging copies strings; Larger Text stays enabled at the size cap.

## Round 24 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of the switch to HTML | 0 | 0 | 5 |
| The switch to HTML end to end | 0 | 2 | 5 |
| Home and Library with HTML copies | 0 | 1 | 4 |
| Long runs over many works | 0 | 4 | 6 |

Fixed in 4d5a088: the switch's first place counts the EPUB's chapters and moves on to the
first new chapter; download sizes count HTML copies; chapter bars measure the copy that
opens; the availability sweep; series runs that AO3 stopped say so; queue downloads that
leave works behind say how many; a remote bulk Download stopped by leaving the screen says
so; download dates for EPUBs from the menu; the long-paragraph split.

Left: a restore or Folder Sync after a switch brings the old EPUB back with its new
chapters counted as seen (P1, HTML copies don't travel in this build); library bulk
Download has no overall progress or Cancel (P1); a switched work's EPUB can't be opened;
an Update that returns an EPUB on an HTML work; bulk Want to Read and Keep offline stop
silently; waiting works read as stopped during a live run; a 429 on Retry blames sign-in;
single-work queue paths are anonymous; the Stopped Reading sheet reads the EPUB place;
the stored chapter count can trail the copy's.

## Round 25 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 24 | 0 | 1 (notice said nothing came) | 4 |
| One work read over several days | 0 | 1 | 6 |
| Security and privacy | 0 | 0 | 2 |
| Settings and storage | 0 | 4 | 3 |

The owner asked for a menu in Work Details to choose which copy opens when a work has both;
built in d0b1c30 with the round's fixes: a chapter link keeps the saved place; held copies
leave Recently Deleted's list when read; the Contents sheet's privacy boundary; queue end
notices; a reading queue's Download shows its count; the switch's place; Settings text for
HTML downloads.

Left (P2 or parity): Free Up Space and Keep works you read don't free HTML copies (the text
now says so); the HTML reader ignores the Reading settings' font, bold and spacing, and
follows Dynamic Type; the work-page GET has no hop guard; comments can't open an HTML copy
at a chapter; Insights counts each HTML sitting as one chapter; a reader open in another tab
during Update keeps the old copy; the Stopped Reading sheet and AO3 History read the EPUB
place.

## Round 26 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 25 and the copy menu | 0 | 1 | 1 |
| The copy menu | 0 | 1 | 6 |
| Opening at a chapter and keeping the place | 0 | 1 | 2 |
| Regressions for EPUB-only libraries | 0 | 1 | 9 |

Fixed (see the commit after d0b1c30): the chapter-link hold never ended, so the place wasn't
saved; Next past an unread last chapter finished the work; the copy menu over an open reader;
the EPUB-refused memory was too broad and too long; HTML wording for EPUB-only libraries;
the HTML copy check hit the disk for every row.

Left (P2): switching copies while an Update runs; an EPUB arriving on an HTML-first work
becomes the copy that opens; the menu doesn't say which copy has newer chapters; comments
can't jump to a chapter when HTML is chosen; sizes count the chosen copy only; a restricted
EPUB Update falls back to HTML; Want to Read skips the EPUB's after-download steps; a search
card's failed Read leaves a record; bulk runs cost more requests; the rate-limit message
says a minute for a two-minute hold.

## Round 27 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 26 | 0 | 0 | 2 |
| The five most-used paths on the phone | 0 | 1 | 2 |
| macOS, iPad and visionOS | 0 | 2 (macOS reader) | 5 |
| Want to Read and Keep offline | 0 | 1 | 7 |

Fixed in 1ae8b4a: opening an HTML copy from Home marked its new chapters seen; waiting works
in a live run read as stopped with Retry; runs paused for works already offline; the place
after an Update that adds chapters; the chapter-link hold and restores; the macOS banner.

Left: the macOS HTML reader keeps no place and ignores text settings (P1, macOS only, for the
parity task); long lines on wide iPad and visionOS windows; visionOS large reader title;
macOS VoiceOver announcements; an EPUB sent for an HTML-read work gives no notice; turning
Keep offline off doesn't stop an add-to-queue run; queue runs don't stop after refusals in a
row; Keep offline runs stop silently; "Needs restore" for a work never downloaded.

## Round 28 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 27 | 0 | 0 | 4 |
| Build sweep of everything since the Mac's build of 8443cf8 | 0 | 0 | 0 |
| First day on the phone | (stopped early by a usage limit) | | |
| How new chapters are found and fetched | 0 | 1 | 6 |

The build sweep found no build error in the 29 files changed since the Mac last built.
Fixed in the commit after 270f0e8: opening an EPUB work from Home marked new chapters seen;
Update on an HTML copy counted chapters it didn't hold, or counted an EPUB that came instead;
already-offline works counted as waiting.

Left (P2): a copy's own chapter count isn't kept per copy, so with both copies the badge
follows the newer one; the HTML reader has no "new chapters on AO3" line at the end; waiting
works don't redraw when a run stops early; the switch seeds against the known count.
## Round 29 (2026-12-25)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 28 | 0 | 0 | 3 |
| Six first-day flows on the phone | 0 | 0 | 5 |

No build error and no serious issue. Three small fixes in 463a377: an Update waiting behind a
download, Update's chapter count, and a notice after cancelling a bulk Download.

Left (P2): a failed open from an Account card leaves a record; "Update the work to get it"
when the newer chapters are in the other copy; comments can't jump to a chapter in an HTML
copy; the waiting list and preserve can disagree when an EPUB flag synced without its file;
Home's EPUB check needs counted chapters. Plus the earlier P2s listed above, and the macOS
HTML reader (P1 on macOS only).

## Round 30 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 29 | 0 | 0 | 1 |
| Adversary's first hour on the phone | 1 (rule, rare flow) | 1 | 0 |
| The HTML reader read whole | 0 | 0 | 4 |

Fixed in 3092a7a: a failed open from an Account list card left an empty record (P1); saving
copies of several works before orphaning them ran signed in (P0 by the rule); a linked
short last chapter finished the work on sight.

Left (P2): a restore that overlaps a chapter change can jump back later; a held linked open
doesn't stamp when it was read; the macOS reader; a cancel notice with only failures.

## Round 31 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 30 | 0 | 0 | 5 |
| Adversary's first day on the phone (Work Details, shelves, runs, opens) | 0 | 0 | 3 |

No build error and no serious issue. One small fix in 91c14c6 (an open whose download stopped
by itself). Rounds paused here for the code audit.

Still open (P2): a past-due deletion date put back on a work returned to Recently Deleted;
series copies before orphaning fail for restricted works with a plain message; an empty
accessory bar after Cancel during a 429 wait; Retry shown for Want to Read with Keep offline
off; plus the earlier P2 lists above and the macOS HTML reader.

## Round 32 (2026-12-26)

Started from the Mac's notes on merging every branch for the code audit.

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| The audit merge's notes | 1 (wait to Int) | 1 (file path shown) | 1 (gate) |
| Compile check of the fixes | 0 | 0 | 2 |
| Crashes and traps across the branch | 1 (sweep force unwrap) | 0 | 0 |

Fixed in c0c14d7 and eead463: a huge, infinite or non-numeric Retry-After trapped converting to
Int in the rate-limit message and the queue line (test added); a failed HTML write showed
the system's text with file paths; the availability sweep crashed on a work deleted for
good mid-run. `docs/html-library/before-landing.md` says what has to be true before the
gate lands as true.

The merge dropped `install`'s `seedingFromChapters`: a first HTML copy from an Update then
opens at the end of the EPUB's last chapter instead of the top of the first new one. No
place is lost; it costs one Next tap.

## Round 33 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| The reader's journey, first launch to Recently Deleted | 0 | 1 | 8 |
| Security, request pacing, personal data, races | 0 | 0 | 6 |

Fixed in e5c7ea6: after an Update switched a work to HTML, the older EPUB chosen under
Opens ended a complete work as "The End" and moved it to Finished, without the new
chapters. It now ends as "End of this copy", and the switch's notice no longer steers to it.

New P2s kept for later: the resume card names the old last chapter after a place moves to
a new one; Update on an HTML copy that gets an EPUB back looks like it did nothing; search
results' bulk Download has no progress bar or Cancel and doesn't put a revived work back
on failure; Cancel during a 429 wait doesn't end the run until the wait ends; the cookie
purge after an anonymous HTML download isn't in a `defer`.

## Round 34 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile and logic of round 33's fix | 0 | 0 | 5 |
| The HTML reader on an iPhone (VoiceOver, sizes, themes, navigation, place) | 0 | 1 | 9 |

Fixed in b73550e: the HTML reader ignored Bold Text (the app's setting and iOS's); plain
text is now semibold when either is on. Round 33's EPUB end still lets a work in progress
learn its chapter count. The chosen Reading font stays a known gap for the parity work.

New P2s kept for later: a one-chapter work has no title in the reader; the end of a part
gives no cue; tapping the ticked chapter in Contents moves the place to its top; Larger
Text stops changing at 64 pt without saying so; an unreadable copy offers no download
again; an EPUB arriving while the HTML reader is open swaps the reader; links look
tappable but aren't; the HTML reader can still finish a complete work whose HTML copy
trails AO3's chapter count.

## Round 35 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile check of round 34's fixes | 0 | 0 | 3 |
| State that outlives a session (files, keys, sync, restore, sweep) | 0 | 1 | 5 |

Fixed in c79502c: an older EPUB arriving by Folder Sync or a restored backup took over
Read from a work's HTML copy, and the shelves showed its place. An HTML download for a
work with no EPUB now marks the HTML copy as the one that opens, and both backup install
sites keep that. Bold Text follows only the app's setting, since iOS's own already
thickens the system font.

New P2s kept for later: Privacy's Free Up Space counts HTML copies of works being read
under Downloaded Works; Library size counts only the copy that opens; Update on an HTML
copy that gets an EPUB keeps showing; rereading a finished work whose EPUB was freed opens
its new HTML copy at the end; italic plain text may draw lighter under Bold Text.

## Round 36 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile and behaviour of round 35's fixes | 0 | 0 | 3 |
| Errors and what the reader is told | 0 | 1 | 12 |

Fixed: Cancel during AO3's 429 wait couldn't reach the wait, so the run and an empty bottom
bar stayed up until the hold ended. The wait is now a task Cancel stops.

New P2s kept for later: an EPUB the reader imports for a work read as HTML shows under
Opens instead of opening; a newer EPUB from sync can sit behind an older HTML copy with no
Update shown; Keep offline and many-work Add to Queue stop quietly on a 429; the queue's
end notice names one cause for every failure; a permanent cause (too long, no readable
chapters) is shown as "try again later"; a download-guard failure always says the
download didn't look like this work.

## Round 37 (2026-12-26)

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Compile and behaviour of round 36's queue fix | 0 | 0 | 3 |
| Parser and sanitizer against hostile download bytes | 0 | 0 | 6 |

No P0 or P1. Two of the queue P2s were fixed in 06d38c6 (a Cancel while the run reads the
hold, and cancelling the run itself). P2s kept for later: a chapter with thousands of
images is slow to check; one odd attribute byte can refuse a whole download; a paragraph
or `<pre>` of hundreds of thousands of characters lays out in one go; art-only chapters
show only a heading; the region cap could be lower; a 429 on a download already running
when Cancel is tapped puts it back in line; the hold's "Until" time isn't refreshed when
the hold grows.

## Rounds 38 and 39 (2026-12-27)

Attack rounds: fresh agents told to break the feature, not confirm it.

| Round | Focus | P0 | P1 | P2 |
| --- | --- | --- | --- | --- |
| 38 | Damaged files, lost text, accounts, cut-off downloads, full disk | 0 | 1 | 8 |
| 39 | Compile check of 38's fix | 0 | 1 | 5 |
| 39 | Privacy, backups and sync, the copy menu, counts | 0 | 1 | 9 |

Fixed in fa28808 and 9002699: a damaged copy left the reader stuck and told them to delete the
work (now an empty file counts as no copy and the reader offers Download Again, keeping the
place); Download Again could outlive the reader and start a reading session nobody ended;
Reading Insights counted every HTML sitting as one chapter; an unreadable chosen HTML copy
made Read download again on every tap instead of opening the EPUB.

The first GitHub run (9ee50a9) built the branch and ran 5,150 tests: 20 failed, though the run
showed green (fixed in 381e354). A rerun compares the branch with its base.

## Rounds 40 and 41 (2026-12-27)

| Round | Focus | P0 | P1 | P2 |
| --- | --- | --- | --- | --- |
| 40 | Compile check of 39's fixes | 0 | 0 | 4 |
| 40 | Side systems reading EPUB-only state | 1 | 1 | 12 |
| 41 | Compile check of 40's fixes, and two queue tests that failed on GitHub | 1 (possible) | 1 | 2 |
| 41 | New chapters end to end, and speed at thousands of works | 0 | 2 | 14 |

Fixed in 931213a and 77dd133: subscription rows skipped an unopened HTML download's adult
rating (Hide Mature could show a work AO3 had raised to Explicit); Stopped Reading? named the
EPUB's chapter; usesHTMLPlace called a main-actor helper from code Insights runs off the main
actor; the chapter-bar cache decoded and rewrote its whole file for every row.

Not fixed yet: the HTML reader has no end-of-work card (a known gap, DESIGN.md). Two
QueueQuickAddTests failed when AO3's shared 429 hold was on in the test process; round 42
gave each queue its own hold (`DownloadQueue.RateLimitHold`), none for a test's.

## Round 42 (2026-12-27)

Five fresh reviewers on d3d0afe.

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Deletes that reach other devices | 0 | 3 | 5 |
| Failed loads, and d3d0afe's own changes | 0 | 4 | 8 |
| Places that show hidden works | 1 | 2 | 4 |
| Code that reads a field only the EPUB reader sets | 0 | 1 | 7 |
| Tests that pass when the feature is broken | - | - | 12 |

Fixed (the tests are unrun until a Mac runs them):

- Hidden works: Queue Storage listed a hidden work by name (also on the base). A
  subscription row showed a work whose adult rating only a record without a copy knew. The
  download bar kept naming a work whose page had just shown an adult rating. A failed first
  download lost that rating, so the listing went on showing the work (`AO3LearnedRatings`),
  and an Update dropped it too. A run's notices counted works hidden since it started.
- Deletes: Clear Reading History on a second device deleted a work whose HTML copy another
  device was reading. A failed Download put a work back in Recently Deleted after the reader
  had favorited or queued it meanwhile; every Download now takes back only what it did
  (`DownloadRecordUndo`). Closing Add to Queue could drop a record while its copy was coming.
- Failed loads: under AO3's 429 hold the update check, the weekly series check and the
  followed tags check marked works as checked though nothing was sent, which hid new chapters.
  The "still on AO3?" check called works fine when AO3 never answered, and went on through
  all 150. Cancel during a 429 came back after the hold. Copies kept while orphaning had no
  title.
- The end of an HTML copy that lacks AO3's newest chapters marked a complete work Finished.
- A file picked in Files didn't open when the work was read as HTML; History, Insights and
  Browse read the EPUB's chapter or date; Privacy & Data didn't count HTML files.

Tests: `HTMLDownloadPathTests` runs the real download path with AO3 stood in for
(`AO3DownloadPlan.Requests`), `HTMLCopySafetyTests` covers what must not treat an HTML copy
as no copy, and six older tests that could not fail now can. No test covers: Queue Storage's
rows, the download bar's name, the weekly series and followed tags holds, the orphan copy's
title, the reader's end of a copy that is behind, and the History, Insights, Browse and
Privacy & Data fixes.

Left for later, all P2: a failed download can undo a newer restore made on another device; a
bulk Download saves a record for every selected work before the first copy comes; an HTML
reader opening doesn't stop Read Aloud of another book; one restricted work among several
kept while orphaning says "Sign in" to a signed-in writer; an EPUB imported from the in-app
browser doesn't take over from the HTML copy.

## Round 43 (2026-12-27)

Four fresh reviewers on 520f301; the one that read for compile errors was cut off by a usage
limit. GitHub's Mac found the one build error (a nested function off the main actor).

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Places that show hidden works | 1 (narrow) | 1 (base) | 4 |
| Deletes, failed loads, new chapters | 0 | 5 | 2 |
| Fields only the EPUB reader sets, and tests | 0 | 1 | 4 |

Fixed:

- Hidden works: a subscription row that names a work from an author's, a series' or a tag's
  update never asked the library, so it could name a work the library knows as Explicit. A
  stored rating is now raised by a stricter listing or by the work's own page, never lowered,
  and a rating learned this session covers records it couldn't be written to.
- New chapters are counted from the HTML copy on this device
  (`AO3HTMLLibraryStore.CopyChapters`). `knownChapterCount` syncs and the copy doesn't, so an
  Update on one device hid the chapter on the other, and works opened from an update mail
  never showed one. The end of a copy that is behind says so for works in progress too.
- A link to a chapter the copy lacks said "Update the work" with no Update to tap, and Read
  failed every time after it. AO3's count is kept, and a second Read opens the copy.
- The update check marked works as checked when it was offline or AO3 failed.
- Clear Reading History could still take a work another device reads as HTML when its EPUB
  had been freed: a first HTML copy now moves `downloadedAt`, which syncs.
- Insights counted no words for chapters only the HTML copy has.
- A full disk ends a run over many works. One work rated up no longer stops the rest of an
  Add to Queue. A work switched from HTML to an unopened EPUB showed 10%.

Ten breaks no test noticed now have one, except the reader's privacy cover (its view isn't
opened by a test here), a run's anonymity, and a restored EPUB beside an HTML copy.

Left for later, all P2: on a Mac the HTML reader keeps no place inside a chapter
(`before-landing.md` 5); storage totals count only the copy that opens; Queue Storage and the
"Still on AO3?" page count hidden works in their totals; Download Whole Series counts hidden
parts; in Blur, AO3 History and Marked for Later show "Chapter 4 of 10" under a covered row;
another device that syncs a sitting in new HTML chapters counts no words for it.

## Round 44 (2026-12-28)

One fresh reviewer on this build's own reader and its newest changes, and two on the library
and the reading places as the reader branch has them (the code is the same there).

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| This build's HTML reader, and everything since round 42 | 0 | 1 | 5 |
| The library around the copies | 0 | 2 | 6 |
| Reading places (shared part) | 0 | (one of the two above) | 0 |

Fixed:

- An Update or download that came as HTML raised `knownChapterCount`, which syncs. Another
  device, whose EPUB still ended earlier, lost its "new chapters" and its Update for good. The
  count now moves only for a work that never had an EPUB; this device counts from its copy.
- "Still on AO3?" took AO3's sign-in page for no answer: three works for registered users in a
  row ended every run, and they came first in the next one.
- A work whose EPUB was freed came back as HTML at the end of its newest chapter, past the
  unread ones, when the EPUB had been read to its end.
- An Update that ended while the work was open could swap one reader for the other, or finish
  the work at the end of the old text.
- Read on a work that gets no copy left its new record in the library. A reading status set
  while a download ran was dropped with the record when it failed. A download's notice took
  the place of an Undo that was still on offer. A chapter link into an EPUB could read a work
  deleted meanwhile.

The first Mac run of rounds 41 to 43 also showed that the test of the "deleted from AO3" merge
used the restore mode that never merges. It now uses Folder Sync's.

Left for later, all P2: a bulk Download from search makes every record before its first
request, so an app killed in between leaves records without a copy; Clear Reading History can
still move a work to Recently Deleted that another device updated to HTML; a rating learned
from AO3 is forgotten at relaunch when no record is left to keep it; a copy that came shorter
than AO3's count shows no news when the count returns to exactly that number; a linked chapter
that fits on one screen doesn't count as read; Read's taking back of its record has no test.

## The reader branch, round 5 (2026-12-28)

`claude/html-reader-parity` with rounds 41 to 43 merged in. Three fresh reviewers (reading
places and marks; the file from AO3's answer to the page; the library around the copies, whose
findings are in round 44 above). GitHub's Mac built both apps; 5,445 of 5,469 tests passed, 16
were skipped, and 2 failed twice (a wrong test, fixed in round 44, and one of the base's own).

| Focus | P0 | P1 | P2 |
| --- | --- | --- | --- |
| Reading places and marks | 0 | 1 (round 44's first) | 5 |
| The file itself | 0 | 3 (two on the Mac) | 4 |

Fixed:

- A block inside formatting inside a paragraph (`<p><em><center>***</center></em></p>`) made
  the whole work unreadable. The paragraph is written as a `<div>`.
- The Mac's reader dropped all formatting and opened the next chapter part-way down. It draws
  the author's styles, scene breaks and alignment, opens at the saved place, and knows how far
  a chapter was read, so a work can be finished there.
- Pictures of a deleted work were still asked for on other sites. Old places that are only a
  page number were not brought from the EPUB. An EPUB that lists fewer chapters than AO3 has
  no longer finished its work beside an HTML copy. A place kept a chapter count from before an
  Update took chapters away. A bookmark that can't be placed no longer claims that its place
  isn't in the copy. Very deep markup lost its paragraphs on the Mac.
- `AO3HTMLPictureRequestTests` covers the picture requests, which no test touched.

Left for later, all P2: words read count every chapter of an HTML copy as an equal share, so a
short prologue counts as more than it is until the work is finished; a bookmark in the later
pages of a long EPUB chapter can't be placed in the HTML copy; an Update whose pictures moved
to another site keeps room for the old ones and can leave some out.

## Rounds 45 to 52 (2026-12-28)

Nine fresh reviewers: one on the newest commits, one on the whole branch, one on the newest
commits and the download itself, and in round 48 one on records that vanish while something
waits and one on this build's own reader, then one on round 48's fixes, and one on round 49's
fixes and downloads of many works, and one on round 50's fixes and backups, Folder Sync and
deletes, and a last look at round 51's fixes. GitHub's Mac built both apps on the final code
(605c45e90) and ran every iPhone test: 5,210 of 5,228 passed and 15 were skipped. Two failed
twice, both in `ConcealedWorkSweepTests`:
`ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock`, and `concealedAndRelocked`, where
the reader needed more than the test's ten seconds to open a book. Both fail on the base's own
code too.

| Round | P0 | P1 | P2 |
| --- | --- | --- | --- |
| 45, newest commits | 0 | 0 | 2 |
| 46, whole branch | 0 | 2 (one is the base's) | 3 |
| 47, newest commits and downloads | 1 (a likely crash, rare) | 1 | 2 |
| 48, vanishing records and the reader | 4 (likely crashes, rare; one is partly the base's) | 2 | 5 |
| 49, round 48's fixes | 0 | 1 (from round 48's fix) | 7 |
| 50, round 49's fixes and downloads of many works | 0 | 1 (the base's) | 5 |
| 51, round 50's fixes, backups, sync and deletes | 0 | 0 | 4 |
| 52, round 51's fixes | 0 | 0 | 4 |

Round 45's fixes also take in what the reader branch's round 6 found in shared code.

Fixed:

- Closing Add to Queue or Add to Collection without a choice dropped a work that was read as
  HTML before a restore, or on another device, and left its marks without a work. A record that
  ever had a copy (`downloadedAt`) stays.
- Update from inside an EPUB opened from Work Details or a card's menu swapped the book for the
  new HTML copy. One view (`OpenedCopyReader`) now keeps the copy that was opened.
- Refresh told someone who never signed in that their session had expired.
- During a pause that AO3 asked for, opening Library made works wait a day for their tags.
- A second notice that came while Undo was on offer replaced the first.
- Tap a card while its Download runs, and the download fails: the record it had made was dropped
  under the page that waited for it, which then read a deleted model. Pages opened from a card
  read nothing from a dropped record and say what happened.
- The same cause in more places (Work Details, Add to Queue, Add to Collection): a screen now
  holds its record (`WorkRecordHold`), and the drop waits until the screen is gone. Library's and
  Keep works offline's loops look at a record only while it exists.
- An app closed in the middle of a download left the record it had made for good. The next launch
  drops it (`DownloadRecordUndo.dropLeftovers`).
- That drop also took a work the reader had deleted meanwhile, which belongs in Recently Deleted
  for its 90 days. A work there is left alone.
- My Copy called a work whose download failed "removed to save space". It says that the work isn't
  downloaded. A second failed try sends a work back to Recently Deleted, as the first does.
- After Update from inside an EPUB the notice said that Read opens the new chapters, also when the
  reader had chosen the EPUB under Opens.
- Update from inside an EPUB carried the place over once, so what was read on in that book was
  missing when the new HTML copy opened, on the shelves and in the reading log. Until the copy
  itself is read, a later read of the EPUB counts, here or on another device.
- Insights didn't notice a read in an HTML copy after a day had passed.
- The Sync Folder and Backup pages didn't say that works part-way through in HTML leave Reading
  Now and History on another device.
- Older than this branch: a work deleted while it waited in the download queue was downloaded,
  taken out of Recently Deleted and brought back on every device. Only a work that was already
  deleted when its download was asked for comes back now. A work taken out of a Keep downloads
  collection while it waited is skipped.
- Older too: pull to refresh went on through every work after AO3 refused, was down or out of
  reach. It stops, as downloads do.
- Older too: a queue download that failed after its work was deleted for good read the record.
- An EPUB work whose Update came as HTML kept its old download date, so Clear Reading History on
  a device that had freed the EPUB could move the work to Recently Deleted here too. The date moves.
- A work deleted while its series was being added to a queue came back or ended the whole run.
- Recently Deleted said that a finished work's copy goes when only its EPUB does.
- New tests: Delete Permanently takes the HTML copy and its place; an EPUB from a backup or Folder
  Sync doesn't take over from the HTML copy; a series run goes on past a deleted work.

For the owner to decide (the base does this too): a finished work that nothing keeps still loses
its EPUB 60 days later (`WorkLifecycle.sweepHeldCopies`). AO3 sends no EPUBs any more, so it can
only come back as HTML.

Left for later, all P2: a device without a copy goes on showing "+N new" after another device took
the update as HTML; Folder Sync can upload a record that a running download made, and another
device then keeps it after the download failed here; when AO3 answers an HTML Update with an EPUB,
nothing says so; Download Whole Series counts mature works that Hide Mature covers (no titles), and
brings back a work that was deleted for good while it waited.

From round 52, about the download date that tells another device a work may be read as HTML here
(a copy from an earlier test build gets it at its next Update): a sync can put the old date back
when the other device's record is newer (keeping the later of the two would do), and the date
replaces one that the reader set by hand. In a series run two short waits (the pause after a
page check, and the load of the series page) can still bring back a work that is deleted during
them.

## The reader branch, rounds 6 and 7 (2026-12-28)

Three fresh reviewers: the newest changes, a week of ordinary use end to end, and in round 7 the
newest changes again with places, marks, privacy and the branch's tests.

| Round | P0 | P1 | P2 |
| --- | --- | --- | --- |
| 6 | 1 (narrow, in shared code: round 45's first) | 4 | 9 |
| 7 | 0 | 0 | 4 |

Fixed:

- The Mac lost the place in a chapter when the app quit with a copy open. It also saves the
  place every few seconds now, keeps it when the text size changes, and knows when all of a
  chapter is in the window, so that Next at the end of a short work finishes it.
- Privacy & Data didn't say that saving a work's pictures contacts the sites that hold them, and
  counted those pictures as downloads.
- The Sync Folder page didn't say that highlights, notes and bookmarks made in an HTML copy
  stay on this device.
- Read opened a new copy before its first pictures were there.

Nothing tests the Mac's reader: the tests run on an iPhone simulator. Try it by hand before
landing: scroll, quit, reopen; change the text size; finish a long and a very short work.

Left for later, all P2: Update from inside an open HTML book whose chapters have no names of their
own, when the author added or removed an earlier chapter, can reopen it one chapter off; Clear
Reading History can still take a work that another device updated to HTML (it stays in Recently
Deleted); the "New chapters saved" notice shows when AO3's file has fewer chapters than before.

## Backups with HTML copies, rounds 53 to 59 (2026-12-28)

One fresh agent a round, each on the whole change (`dd259c850..`), on the reader branch only.

| Round | P0 | P1 | P2 |
| --- | --- | --- | --- |
| 53 | 0 | 1 | 6 |
| 54 | 0 | 3 | 2 |
| 55 | 0 | 4 (one an old test) | 3 |
| 56 | 1 (a test that didn't compile) | 0 | 5 |
| 57 | 0 | 1 | 4 |
| 58 | 0 | 2 | 3 |
| 59 | 0 | 0 | 6 |

Fixed, the ordinary ones first:

- The place of a copy that couldn't be restored was dropped, and downloading the work again, as
  the message advised, lost it for good. Places and choices go in before the first file now.
- Undoing a Replace left Read on the HTML copy that the Replace had brought.
- A divider shown many times used up a work's allowance of pictures, and later ones were missing.
- A copy that was only opened here kept its first page instead of the backup's place, and one
  only opened there won over an EPUB that was read here.
- A place in a chapter that the EPUB here doesn't have was dropped when the EPUB was opened later.
- A place past the last chapter of the copy that is here went to the start of the work.
- A work opened while the import ran lost its place.
- An import that was cut short said nothing. The next launch does.
- A Merge onto a device with a shorter EPUB hid its new chapters and still opened the EPUB.
- A record that came with the backup was marked as changed now, and would have won over newer ones
  on the reader's other devices.
- The import's result was lost when the reader left the Backup page, Export could run beside it,
  and Folder Sync called its wait an error.
- The undo copy was written on the main thread, and Replace opened twice left two of them.

Found on the way, older than this change: Settings' own export left out unsaved writing and the mail
and subscription files, which `DATA_AND_PERSISTENCE_INVARIANTS.md` lists as part of a backup.

Round 59 is clean. Its six, all P2 and left for later:

- A Merge opens the backup's place in a chapter the EPUB here lacks, also when that EPUB is being
  read again from an early chapter. The EPUB's own place stays.
- A reader who went back to the very top of chapter 1 counts as not having read the copy.
- A Replace leaves a place that still waits for its copy alone, as the next backup does.
- An Update that finishes while a Merge fills in missing pictures can lose one of its new pictures.
- The message about a damaged copy advises to check for free space.
- Coming back to the app during an import skips that sync; the next one brings other devices' changes.

Left for later from the rounds before, all P2: after a Replace, the message about a damaged copy doesn't say that a good
one here was kept; in a Merge, two records of one work bring the copy that was read last, not the
longer one; a reader open on the work in a second window writes its old place over the
one a Replace put back (as with an EPUB on the base); a place whose copy couldn't be restored isn't
in the next backup until the work is downloaded again; the sheet doesn't say when the undo copy left
out a file that couldn't be read (nor does the base).

## The reader branch, the last run (2026-12-28)

Rounds 50 to 52 above covered this branch too and left nothing serious or ordinary. GitHub's Mac
built both apps on the final code (bbc7b79da) and ran every iPhone test: 5,487 of 5,505 passed
and 15 were skipped. Two in `ConcealedWorkSweepTests` failed and passed when they ran again:
`ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock` and `concealedAndRelocked`, which
the base's own code fails too.

## Mac needs

- `Scripts/lint.sh` (the lint baseline was merged by union).
- `KUDOS_CASEFOLD_SIMULATOR_UDID=<udid> Scripts/test.sh` for the unit tests,
  including the unrun ones listed in each round (or `Scripts/verify.sh <udid>` for
  the whole gate). Both need `Vendor/MuPDF.xcframework`.
- Install on the phone from Xcode with a local signing team (not committed).

Tests at b8e286422 (run 52366132952): both apps build; 5,517 of 5,535 passed and 15 were skipped,
and every test in `HTMLBackupTests` passed. Three failed twice. `ratingControlClearsCoveredOptionSummaryAndChipAcrossRelock`
and `concealedAndRelocked` fail on the base too. `theRealNavigatorReportsOnlyTheUserTurnsItLands`
drives the EPUB reader, which the backup work doesn't change; it passed in this branch's earlier
runs and failed twice on another branch's run on Dec 27.
