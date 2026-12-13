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

- `AO3DownloadPlan` (T-674, minimal): one paced work-page GET
  (`view_adult=true&view_full_work=true`), signed in when an account is signed in,
  reads the trusted `ul.work.navigation.actions` outside `#workskin`/`#chapters`,
  takes EPUB when listed, otherwise one paced HTML GET judged by `AO3DownloadGuard`.
- `AO3Client.workPageForDownload` and `AO3Client.downloadHTML`: both go through
  `pace()`, `withRetry` and `checkStatus`.
- `AO3HTMLLibraryStore` (T-677, minimal): `Works/<work uuid>.html`, installed by
  `AO3HTMLDownloadCommit`; reading place and text size in `UserDefaults`. No
  SwiftData schema change, so the build installs over a normal build and back.
- `HTMLReaderView` and `HTMLReaderDocument` (T-678, minimal): a read-only
  `UITextView`. No web view, no `NSAttributedString(html:)`, no data detectors,
  links coloured only, missing images shown as `[Image: alt]`.
- Wiring: Library open, remote card open and Work Detail Read go through the plan
  when no EPUB is on the device. Delete removes the HTML copy and its place.
- `AO3HTMLLibraryGate.isEnabled = true` in this branch only.

## Not in this build

- Download, Want to Read preservation, Keep Offline, bulk save and series preserve
  still use the EPUB path. Opening a work is what saves its HTML copy.
- No backup, Folder Sync or iCloud of the HTML copy or its reading place.
- No update check for an HTML copy (a new chapter needs Delete and open again).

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

## Mac needs

- Run `Scripts/build-check.sh` (regenerates the lint baseline merged by union).
- Run the unit tests, including the unrun ones listed in each round.
- Install on the phone from Xcode.
