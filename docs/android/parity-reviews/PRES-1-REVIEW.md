# PRES-1 adversarial review: a disabled EPUB download is not a deleted work (A-061, iOS T-684)

Branch `claude/android-parity-pres-1`, head 90bd4e2d, base 60fdbb3a (`git diff 60fdbb3a HEAD`).
iOS truth: merge 60b04f4a on `claude/kudos-iphone-redesign-74f213` (`git diff 60b04f4a^1 60b04f4a`),
plus `Services/WorkAvailability.swift`, `ReadingQueueService.swift`, `WorkMetadataRefresh.swift`,
`AO3Client.swift` at that branch's head. Method: docs/ADVERSARIAL_REVIEW_TEMPLATE.md. The builder's
note (docs/android/parity-reviews/PRES-1.md) was read as a claim and checked against the tree. No
Android SDK: code read only, nothing run, nothing contacted.

## Verdict: FIX (small)

The live bug is fixed and the port is faithful: ordinary downloads no longer flag, preservation asks
the work page once on a download 404, the ten-minute window stops a double read, the series run
re-checks flagged works with iOS's pacing and counts, and the Retry lines are iOS's word for word.
No P1. One P2: for **restricted** works the new check is a request that can never succeed, spent on
every series run, and those works (flagged by the old Android build) have no way left to heal on
Android, while iOS heals them. A one-line guard fixes the wasted request; whether a sign-in redirect
counts as "present" is the owner's call the builder already raised (decision 3).

## Findings

### P2-1. A flagged restricted work costs a known-refused read on every series run and never heals on Android

- `android/app/src/main/java/io/github/cidy02/kudos/library/ReadingQueueRepository.kt:1100-1101`
  runs `availability.confirm(existing.id)` for any flagged existing work **before** the restricted
  check at `:1145-1147` ("Owner 2026-10-07 ... Do not attempt a known refusal").
- `works/WorkAvailabilityCheck.kt:78-83`: `confirm` reads through `AO3WorkMetadataRepository.fetch`,
  which is anonymous (`network/ao3/work/AO3WorkMetadataRepository.kt:24-27`). For a restricted work
  AO3 redirects an anonymous read to `/users/login`; `OkHttpAO3Client.mapResponse`
  (`network/ao3/AO3Client.kt`, the `isLoginUrl(finalUrl)` check) returns `AuthenticationRequired`,
  which `confirm` maps to `Inconclusive`. Nothing is written, so the flag stays.
- Mechanism of "never heals": every Android read that can clear the flag is anonymous: this check,
  the sweep (`works/WorkAvailabilitySweep.kt` via `WorkTagsRepository.refreshTags`), the tag
  backfill (`WorkRepository.backfillTagsFromAO3`, and `needsAO3Refresh` is false for a flagged work
  anyway, `core/model/SavedWork.kt:196`), and Work Detail's Refresh Metadata
  (`works/WorkMetadataRefresh.kt:40`, `metadataRepository.fetch`, although
  `fetchSignedIn` exists in the same repository). Add to Queue / Save for Later pass
  `allowDownload = false` for a restricted work (`works/WorkDetailScreen.kt:631,668`), so no download
  and no check happens there either.
- iOS: the anonymous fetch path (`AO3Client.fetchDataWithURL`/`performFetch`) has no login-redirect
  check, and `parseWorkMetadata` does not require a work landmark, so iOS's anonymous `confirm` on a
  restricted work lands on the login page with a 200 and records `.present` (flag cleared). iOS's
  `WorkMetadataRefresh.refresh` also reads **signed in** (`authenticatedRequest(workID:auth:)`), so a
  manual Refresh heals it there too. So Android is worse than iOS here, both in requests and in
  outcome. (CONFIRMED by reading both clients; not run.)
- Failure scenario: a reader signed in, with restricted works in a series that the old Android build
  flagged after 2026-12-04 (old `WorkImporter.download`/`downloadExisting` set the flag on any download
  404, and DownloadQueue and Work Detail's Retry do not check `isRestricted`; PLAUSIBLE that such rows
  exist, proven by finding one on a phone). Each series run: one anonymous page read per such work that
  is certain to bounce to sign-in, plus the 2 s pause, then "N unavailable"; the Library keeps the
  Last Copy / Unavailable badge and Delete keeps "no longer on AO3" for a work that is still on AO3.
- Fix: (a) in `preserveSeries`, skip the confirm when `summary.isRestricted` (count it as today's
  `unavailable` or `skipped`, no request); the listing itself is AO3's evidence that the work exists,
  so clearing the flag there without a request is also defensible. (b) Owner's call (builder's
  decision 3): either treat the work page's sign-in redirect as Present in `confirm` (AO3 only sends
  a work that exists to sign-in; a deleted one is 404), or let Work Detail's Refresh Metadata read
  through `fetchSignedIn` as iOS does, so at least a manual refresh heals it.

### P3-1. Retry on a restricted work now spends two refused requests

`works/WorkDetailScreen.kt:1169` calls `preserveQueuedWork(work)` with the default
`allowDownload = true`, unlike Add to Queue and Save for Later (`:631`, `:668`). For a restricted work:
anonymous download (redirected to `/404`) and now an anonymous page read (redirected to sign-in), then
"The EPUB couldn't be preserved right now." The download was there before; the read is new. iOS has no
`allowDownload` at all and does the same two requests, so this is parity, but Android already knows
the answer (`state.remote?.isRestricted`). Same `:1169` passes `state.local`, a snapshot that
`preserveQueuedWork`'s first line upserts whole (`works/WorkImporter.kt:172`): a flag cleared
meanwhile by a series run is written back and then re-checked with one more read (pre-existing
snapshot write; self-heals).

### P3-2. Healing does not stick across synced devices (disclosed, same on iOS)

`backup/BackupMergeService.kt:1006` and `:1470` OR the flag unconditionally (iOS
`KudosBackup.swift:6843` too), and `lastAvailabilityCheck` merges as the newer date (`:1005`). A work
healed here is flagged again by a sync snapshot from a device on an older build, and now carries a
fresh check date, so the 7-day sweep skips it; the next preservation heals it again for one more
read. The builder notes this under "For iOS"; no Android-only fix is right without iOS.

### P3-3. Tests that would still pass with parts of the fix reverted

- Restoring the `!work.ao3Unavailable` guards in Work Detail's Add to Queue / Save for Later
  (`works/WorkDetailScreen.kt:629`, `:667`) fails no test: only the importer is tested.
- No test covers a sign-in redirect verdict (Inconclusive, nothing written), a flagged restricted
  listing in the series run (would document P2-1's request), or cancellation during `confirm`
  (claimed in decision 2: `preserveQueuedWork` writes "queued" and rethrows; a series run counts
  cancelled).
- The tests that matter do bite: re-adding the flag to `downloadExisting` fails
  `anOrdinaryDownload404NeitherFlagsTheWorkNorReadsItsPage` and the `lastModifiedAt` assertion in
  `downloadNotFoundWithALivePageKeepsTheWorkAvailable`; dropping the ten-minute window fails
  `aDownloadThatFailsRightAfterTheRepairCheckDoesNotFetchThePageAgain`; restoring the series skip
  fails `aFlaggedWorkWhosePageLoadsIsUnflaggedAndPreservedInTheSeriesRun`.

## Checked and holds

- **Request volume vs iOS.** New reads come only from `preserveQueuedWork` (Work Detail Add to Queue,
  Save for Later, Retry; series runs) and the series run's flagged check. Every `preserveSeries`
  caller is a user action (`works/WorkDetailScreen.kt:652,654,1127,1129`,
  `library/WorkMembershipDialogs.kt:299,302`), including the small-series auto-preserve after a Save
  for Later tap. DownloadQueue, reader preparation, Home, the sweep, folder sync and backup make no
  new request (`WorkImporter.download`/`downloadExisting` just return the error). Per series work:
  download + at most one page read + the 2 s pause; a flagged work's check is followed by the pause
  and its later download 404 uses the ten-minute window instead of a second read. This matches iOS
  `preserveSeries`/`preserve` line for line. iOS's own bulk paths (`preserveMissingWorks`, bulk move
  in `ReadingQueues.swift`) now do download + read per work with no pause; Android's equivalents go
  through DownloadQueue and make fewer requests than iOS. All reads use the shared paced client
  (0.6 s gap, 40/60 s budget in `AO3RequestCoordinator`, maintenance hold fails fast), and 404 is
  never retried. The `/404` redirect follow is unpaced, as before this package and as on iOS.
- **No loop or storm.** `confirm` is at most one request per call, never retried by itself, never
  triggered by observation or recomposition; a 429 or maintenance answer is Inconclusive and the run
  moves on paced (same as iOS; the maintenance hold stops further requests for 60 s).
- **Deletion still detected.** A work-page 404 still sets the flag in `confirm`, the sweep,
  `WorkMetadataRefresh`, `WorkRepository.refreshMetadata` and `backfillTagsFromAO3`. Only a download
  404 outside preservation no longer flags, which is iOS's behaviour (iOS DownloadQueue/WorkImporter
  never set the flag).
- **Flag cleared only by an AO3 work-page 2xx.** Maintenance (418/non-2xx page), overload, 403, 429,
  5xx, sign-in redirect and offline are Failure, so Inconclusive. A 2xx page is not checked for a work
  landmark (`AO3WorkMetadataParser` never throws on a missing title) and an off-host redirect is
  followed with cookies stripped, so in theory a non-work 200 would read as Present; iOS's parser is
  equally lenient and the existing metadata refresh already behaves this way. Not a regression.
- **Races.** `confirm` re-reads after the request and writes through `rewriteFresh` (a transaction on
  the current row), leaves a work deleted meanwhile alone, and moves `lastModifiedAt` only when the
  flag changes. `preserveQueuedWork`'s failure branch re-reads after the check, so it does not write
  the old flag back. A sync merge landing between the read and the write keeps its other fields; the
  fresher verdict wins for the flag.
- **Every reader/writer of `ao3Unavailable` / `lastAvailabilityCheck`** (model badge and
  `isProtected`/`needsAO3Refresh`, Delete copy, sweep list and ordering, Settings "Last" date, backup
  mappers and merge, entity mappers, migrations, metadata refresh, repository refresh/backfill, the
  new check, the preserved-download stamp): no reader assumes a download 404 sets the flag. The
  preserved-download stamp matches iOS `preserve`.
- **Changed signatures.** `WorkImportResult.Failure` gained `preservation` with a default; every
  construction site in `WorkImporter.kt` and every `when` over the result still compiles and keeps
  its meaning. `preserveQueuedWork` callers: the series run and Work Detail's three, all reviewed.
  `WorkImporter.availability` is internal and used only by the series run and tests.
- **UI copy.** Retry's three lines and "N not downloadable from AO3" are iOS's strings, name no work,
  and `completed` counts the new bucket so progress reaches total.
- **Empty targets.** Android checks `queues.isEmpty()` after the flagged check
  (`ReadingQueueRepository.kt:1139`), iOS before it; unreachable from the UI, whose callers require a
  non-empty target list.

## Caveats

- Nothing was compiled or run. The builder's CI claim (run 51812525980 on c4351899, only listed
  flaky tests failed) was not re-checked.
- That AO3's `/404` answers 404, and that a restricted work's anonymous page redirects to sign-in
  rather than 404, are taken from otwarchive's spec and the client code, not observed.
- docs/AO3_NETWORKING_POLICY.md's 404 row ("callers mark `ao3Unavailable`") is now true only for
  work-page reads on both platforms; iOS T-684 did not update it either.


---

# PRES-1 adversarial re-review, fix round 1 (A-061, iOS T-684)

Branch `claude/android-parity-pres-1`, head b98b3baa. Round-1 review was on 90bd4e2d; this
re-review read `git diff 90bd4e2d HEAD` (fix round) against `git diff 60fdbb3a HEAD` (whole
package). iOS truth: `claude/kudos-iphone-redesign-74f213` head, `Services/WorkAvailability.swift`,
`Services/WorkMetadataRefresh.swift`, `Features/WorkDetail/WorkDetailView.swift`. Method:
docs/ADVERSARIAL_REVIEW_TEMPLATE.md; the "Fix round 1" section of
docs/android/parity-reviews/PRES-1.md was read as a claim and checked against the tree.
docs/AO3_NETWORKING_POLICY.md read. No Android SDK: code read only, nothing run, nothing contacted.
Fourth-round discipline: only real behavioural defects are reported.

## Verdict: LAND

P2-1, P3-1 and P3-3 are fixed as claimed. No new P1, P2 or P3. The new signed-in reads come
only from a reader's tap on Work Detail (Save for Later, Add to Queue, Retry, Refresh Metadata).
Each is one plain GET of `/works/<id>?view_adult=true` through the shared paced client, fenced
against a session change, and never sent from the series run, DownloadQueue, Home, Library
lists, the sweep or any background path. P3-2 is still open as recorded (it needs iOS).

## Round-1 findings

### P2-1. Flagged restricted work: known-refused read per series run, never heals. FIXED

- Series run: `android/app/src/main/java/io/github/cidy02/kudos/library/ReadingQueueRepository.kt:1106-1110`
  counts a flagged work whose listing says restricted as `unavailable` before `confirm`. No
  request, no pause, no membership change (the old Inconclusive path skipped membership too).
  The run still passes no session (`:1112`, `:1184`), so the "no authenticated bulk read" rule
  holds.
- Heal: `works/WorkAvailabilityCheck.kt:90-107` reads in the given session. `works/WorkImporter.kt:197-205`
  (`allowDownload = false`) checks only a **flagged** work and only with a session. After a
  Present verdict the flag is clear, so a second tap returns early with no request.
  `works/WorkMetadataRefresh.kt:46-55` and Work Detail's remote-only branch
  (`works/WorkDetailScreen.kt:1480`) read signed in, as iOS `refresh`/`remoteMetadata` do
  (`authenticatedRequest(workID:auth:)`, confirmed on the iOS branch). So a manual Refresh heals
  it too.
- Bites: removing the series guard makes `aFlaggedRestrictedWorkInASeriesRunMakesNoAnonymousRead`
  fail, because the fake answers 68414's page with a 200, so `pageFetches` would hold it.
  Dropping the session from the importer fails `aSignedInCheckHealsAFlaggedRestrictedWorkWithOneRead`.

### P3-1. Retry on a restricted work spent two refused requests. FIXED

`works/WorkDetailScreen.kt:1180-1182` now passes `allowDownload = state.remote?.isRestricted != true`
and the session, and hands over `workRepository.getWork(work.id)`, not the `state.local`
snapshot. For a known-restricted work that is not flagged, Retry makes no request (it made two
before) and shows the same "couldn't be preserved" line. If a Library-opened page doesn't know
the work is restricted, it is still download + one read, as on iOS (disclosed).

### P3-2. Healing does not stick across synced devices. OPEN (recorded, needs iOS)

Not changed. The builder's note records it for iOS.

### P3-3. Tests that pass with parts of the fix reverted. FIXED

- `works/WorkDetailFlaggedPreservationTest.kt`: restoring the `!work.ao3Unavailable` guards in
  Save for Later or Add to Queue makes `awaitHealed` time out. If Retry dropped `signedIn`,
  `pageReads.none` and the `before + 1` signed-in count would fail.
- Sign-in redirect is Inconclusive (`aSignInRedirectForTheWorkPageIsInconclusiveAndRecordsNothing`).
  The series restricted case and cancellation in `confirm` (`cancellationDuringTheCheckPropagates`,
  `cancellationDuringTheSeriesCheckCountsTheRunCancelled`) are now covered, and each assertion
  matches the code path it names.
- 13 new tests counted: 9 in `library/PreservationAvailabilityTest.kt`, 3 Compose, 1 in
  `works/WorkAvailabilityTest.kt`.

## New findings

None.

## Checked and holds

- **Signed-in requests where iOS makes none.** There are none. Every new signed-in read
  replaces a read iOS also makes, or a download plus a read:
  - Download 404 then confirm: iOS sends an anonymous read; Android sends the same read signed in.
  - Flagged restricted work with `allowDownload = false`: iOS sends download + read; Android sends
    one signed-in read, or nothing when signed out.
  - Refresh Metadata: iOS reads signed in; Android now does the same.

  No call site was added outside Work Detail. `preservationSession()` (`works/WorkDetailScreen.kt:622-623`)
  is read at the tap and is null unless `authState` is `SignedIn`. `signedInClient` is wired only at
  `app/AppNavHost.kt:1425`.
- **Bulk/background/refresh paths stay anonymous.** `HomeViewModel.kt:86` and the four
  `WorkMetadataRefresh(...)` sites in `app/AppNavHost.kt` (284, 388, 623, 654) use the two-argument
  constructor (session null). `preserveSeries` passes no session. DownloadQueue,
  `WorkImporter.download`/`downloadExisting`, the sweep and backfill don't call `confirm`. This
  is stricter than iOS, whose list refresh reads signed in. It meets policy line 65 ("pages
  opened through explicit profile/work navigation").
- **Result written after a sign-out or account switch.** `DefaultAO3AuthenticatedClient.getAuthenticated`
  (`network/ao3/writes/AO3AuthenticatedClient.kt:69-81`) throws when the generation moved during
  the request.
  - `confirm` maps that to Inconclusive and writes only the recovered numeric id, which is not
    account data.
  - `WorkMetadataRefresh` writes nothing.
  - Work Detail's remote-only branch ends the coroutine through its own rethrow, and `finally`
    clears `working`.
  - A caller's real cancellation still propagates (`ensureActive` before the swallow; the
    anonymous path rethrows unchanged).
  - The availability verdict is not per-account. `hasGivenKudos` was already computed from the
    current username on the anonymous path, so a signed-in read doesn't change what is recorded.
- **Server/user state on AO3.** Only `getAuthenticated` (GET) is used. Both fake sessions in the
  tests throw on `postAuthenticated`. Note: AO3 records a signed-in work-page view in the
  reader's History. Work Detail's existing signed-in `fetchWorkActionStates` read on open already
  does that, and iOS's signed-in refresh does too. So the new read adds a visit to an entry
  that already exists; it doesn't create one. A signed-in read that lands on sign-in calls
  `sessionDidExpire` for its own generation only. This is app-wide behaviour and right for an
  expired session.
- **Doubling the open's work-page read.** Signed in, Work Detail reads the page for
  Subscribe/Bookmark on open, and a later download 404 reads it again. iOS has the same two
  reads (actions prefetch and `confirm`). The builder discloses this under "Seen, not changed".
  It is one read per tap, not a loop. The ten-minute window and the flag clearing mean a second
  queue tap makes no further read, in both the download path and the `allowDownload = false` path.
- **Refresh Metadata signed in and stored metadata for restricted works.** The fields written
  (`works/WorkMetadataRefresh.kt:63-89`) are the same ones a public work already refreshes. They
  are the work's members-visible blurb data, not reader-private data. No restricted marker exists
  on `SavedWork` to change, and backups carry the same fields as before. A refreshed rating or
  warning can change Library privacy visibility, which is correct and matches iOS.
- **Changed signatures, every caller.**
  - `WorkAvailabilityCheck(…, fetchPage: (Long, AO3AuthenticatedClient?))`: one construction
    (`works/WorkImporter.kt:70`).
  - `confirm(workId, signedIn = null)`: series run (anonymous) and the two importer sites.
  - `preserveQueuedWork(work, allowDownload, signedIn = null)`: series run plus Work Detail's three.
  - `WorkMetadataRefresh(…, signedIn = null)`: Work Detail (session) plus five anonymous sites.
  - All compile under CI and keep their meaning.
- **Cancellation states.** Cancelled in the download path: left "queued" (tested). Cancelled in
  the `allowDownload = false` path: left "failed", which was already written before the check. It
  is harmless and the same status a refused attempt leaves.

## Caveats

- Nothing compiled or run here. The CI claim (run 51828565654 on dc963a31, main job green; the
  Kokoro job failed on infrastructure, and its last full run was 51821602168 on 31fe11a5 with one
  flaky-list failure) was not re-checked.
- The History side effect of a signed-in work-page GET comes from otwarchive's `works#show`
  (`Reading.update_or_create` for a signed-in user), not observed.
- Pre-existing and not this package's change: `getAuthenticated` takes the Cookie before the
  shared pacer's wait (`network/ao3/AO3Client.kt:173-194`, pacing inside `executeWithRetry`), so a
  GET queued just before a sign-out can still go out in the left account. Its answer is fenced
  and never written. The fix round adds three call sites to this existing mechanism; the POST
  path closed the same gap in audit A17-3.
- `aSessionChangeDuringTheSignedInCheckIsInconclusive` would catch a removed fence-catch only if
  `runTest` surfaces a `CancellationException` thrown from its body as a failure. Not checked
  against the coroutines-test version in use.
