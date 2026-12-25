# PRES-1: A disabled EPUB download is not a deleted work (iOS T-684, live bug)

Branch `claude/android-parity-pres-1`, cut from `claude/android-parity-wave2` (60fdbb3a). Board row
A-061. Spec: iOS T-684 (merge 60b04f4a on `claude/kudos-iphone-redesign-74f213`) and
`docs/android/IOS_DELTA_2026-12-25.md`.

## The bug

AO3 has had EPUB downloads switched off since 2026-12-04: `/downloads/<id>/<name>.epub` redirects to
`/404` (otwarchive `spec/controllers/downloads_controller_spec.rb` @212662125, lines 9-22). Android's
client follows redirects itself (`AO3RedirectCookieRelayInterceptor`, with OkHttp's own following
off) and maps the status it lands on, so the download reads as `AO3Error.NotFound`, the same error a
deleted work's page gives. The new `AO3EpubDownloadRedirectTest` shows this with a local server
(302 to `/404`, then 404; two requests, no retry). A 200 HTML page at the end of the redirect would
instead be `AO3Error.Parse` ("an HTML page instead of an EPUB") from `AO3EpubDownloader.validate`,
which was never read as "gone".

Android then did more damage than iOS did:

- `WorkImporter.download` and `downloadExisting` set `ao3Unavailable = true` on **any** download 404:
  Work Detail's Download, the download queue, reader preparation and preservation alike. iOS's
  ordinary downloads never set the flag; only its preservation did.
- `WorkImporter.preserveQueuedWork` then refused a flagged work outright, so Retry in My Copy
  answered "AO3 could not find that page." without a request, and Work Detail's Save for Later and
  Add to Queue skipped preservation for a flagged work. iOS has no such refusal.
- `ReadingQueueRepository.preserveSeries` skipped flagged works for good and counted any download
  404 as "unavailable".
- `SavedWork.needsAO3Refresh` returns false for a flagged work (as iOS `Models`), so the Library's tag
  backfill never asked again, and the Last Copy badge, Delete's "no longer on AO3" copy and the
  availability sweep's list all showed it as gone.

## What changed (iOS files followed)

iOS: `Services/WorkAvailability.swift` (`confirm`, `Verdict`, `record`, `wasRecentlyConfirmedPresent`,
`recentCheckWindow`), `Services/ReadingQueueService.swift` (`PreservationOutcome`,
`preservationFailureMessage`, `preserve`'s `catch AO3Error.notFound`, `preserveSeries`,
`pauseBetweenRequests`, `downloadUnavailable` count), `Features/WorkDetail/WorkDetailView.swift`
(`retryPreservation`).

- **`works/WorkAvailabilityCheck.kt`** (new): `PreservationOutcome` (Preserved, Failed,
  DownloadUnavailable, NoLongerOnAO3) with iOS's three lines word for word, and
  `WorkAvailabilityCheck.confirm(workId)`, one anonymous work-page read through
  `AO3WorkMetadataRepository.fetch` (the paced client, `/works/<id>?view_adult=true`, as iOS
  `workMetadata(workID:)`). Present clears the flag and stamps `lastAvailabilityCheck`; a 404 sets
  the flag and stamps it; anything else (429, 5xx, maintenance, offline, sign-in wall, parse) records
  nothing, not even the date. `lastModifiedAt` moves only when the flag changes (iOS `markModified`).
  No request for a work in Recently Deleted or without an AO3 id; a work deleted while AO3 answered
  is left alone. The answer is written onto the row as it is after the request (`rewriteFresh`).
  `wasRecentlyConfirmedPresent` and the ten-minute window are iOS's.
- **`WorkImporter.preserveQueuedWork`**: no longer refuses a flagged work. On a download 404 it uses
  a page proven present in the last ten minutes, or else asks `confirm` once, and maps the verdict as
  iOS: Deleted is NoLongerOnAO3 (flag set), Present is DownloadUnavailable (flag cleared, kept
  available), Inconclusive/Unchecked is Failed. The status is "failed" in all three. Any other
  download error is Failed with no page read. A preserved download now stamps
  `lastAvailabilityCheck`, as iOS `preserve` does. `WorkImportResult.Failure` carries the outcome in
  a new `preservation` field (default Failed, so every other caller is unchanged).
- **`WorkImporter.download` / `downloadExisting`**: a download 404 no longer sets the flag. The error
  is still returned, so every caller shows what it showed before.
- **`ReadingQueueRepository.preserveSeries`**: a flagged work is re-checked with one paced work-page
  read instead of skipped; a page that loads clears the flag and the work is preserved as normal
  (after the usual 2 s pause), a 404 or no answer keeps the skip (and the pause follows when more
  works remain). Counting follows iOS: flag set → unavailable; DownloadUnavailable → the new
  `downloadUnavailable` count; preserved → preserved; else failed. The pause is now the shared
  `pauseBetweenRequests`, as iOS.
- **`SeriesPreservationResult`**: `downloadUnavailable`, counted in `completed`, and the summary part
  "N not downloadable from AO3" after "unavailable", as iOS `summaryParts`.
- **`WorkDetailScreen`**: Retry in My Copy shows `PreservationOutcome.failureMessage(outcome)`, as iOS
  `retryPreservation`; Save for Later and Add to Queue preserve a flagged work too (iOS
  `addToSavedForLater` / `addAndPreserve` have no such guard), so works flagged on phones today heal
  the next time they are queued or retried.

Requests (docs/AO3_NETWORKING_POLICY.md): at most one work-page read per failed download, through the
same paced client, never retried beyond the client's own policy (404 is never retried), and none
when a page answered within ten minutes. A series run's confirming read for a flagged work costs one
request where it cost none before, and saves the download that used to follow nothing.

Unchanged on purpose: backup and folder-sync semantics of `ao3Unavailable` (`BackupMergeService`
still ORs it, as iOS `KudosBackup.swift:6842`), the availability sweep, the Library tag backfill and
the metadata refresh (Home, Work Detail's Refresh Metadata): all three were already work-page reads
that set the flag on a 404 and clear it on an answer. Also unchanged: `needsAO3Refresh`, the Last
Copy badge and Delete's copy.

## Tests added

`library/PreservationAvailabilityTest.kt` (Robolectric, in-memory Room, fake client):

- iOS `PreservationAvailabilityTests`, one each: `downloadNotFoundWithALivePageKeepsTheWorkAvailable`,
  `downloadNotFoundWithAMissingPageMarksTheWorkUnavailable`,
  `downloadNotFoundWithARateLimitedPageRecordsNothingAboutAvailability`,
  `aFlaggedWorkWhosePageLoadsIsUnflaggedAndPreservedInTheSeriesRun`,
  `aFlaggedWorkWhosePage404sStaysSkippedForOneRequest`,
  `aDownloadThatFailsRightAfterTheRepairCheckDoesNotFetchThePageAgain`.
- Android's own: Retry on a flagged work heals it (`retryingAFlaggedWorkWhosePageLoadsClearsTheFlag`);
  the ten-minute window both ways; an ordinary download 404 neither flags nor reads the page; a
  preserved download stamps the check; `confirm` makes no request for a deleted or id-less work, and
  records the id read from the source address (iOS `confirm` sets `ao3WorkID`).

`network/ao3/work/AO3EpubDownloadRedirectTest.kt`: a download redirected to `/404` is `NotFound`,
two requests, no retry (local MockWebServer, invented bodies).

`library/ReadingQueueRepositorySeriesTest.kt`, updated as iOS updated `ReadingQueueTests`
(`preserveSeries...unavailable`): the flagged-copy test now expects one work-page read and no
download; the 404 test now needs the page's 404 too, and checks the read comes 600 ms after the
download (the pacer); a new test counts "1 not downloadable from AO3" for a live page.

## Decisions (and how to reverse each)

1. **Ordinary downloads no longer flag a work.** iOS never did; the brief names these lines. A
   download 404 outside preservation now only fails, with the same error text as before. To
   reverse: restore the two `NotFound` branches in `WorkImporter.download`/`downloadExisting`
   (git show 86f3ac55^).
2. **Cancellation propagates from `confirm`.** iOS folds a cancelled check into "inconclusive" and
   returns `.failed`; a Kotlin coroutine must not swallow cancellation, and `preserveQueuedWork`
   already records "queued" and rethrows. A series run counts it as cancelled, not failed.
3. **A sign-in wall is inconclusive.** Android maps a redirect to the login page to
   `AuthenticationRequired`; iOS's anonymous read would follow it to a 200 and call the work present.
   A restricted work wrongly flagged by an older build therefore stays flagged on Android: every
   page read that could clear it (this check, the sweep, the metadata refresh) is anonymous. To match
   iOS: treat `AuthenticationRequired` as Present in `WorkAvailabilityCheck.confirm`. Owner's call.
4. **DownloadUnavailable's error is `Validation(iOS's line)`**, not the download's `NotFound`, so no
   caller that shows `error.displayMessage()` says "AO3 could not find that page." for a live work,
   and none can mistake it for a missing work. NoLongerOnAO3 and Failed keep the download's error.
5. **Retry's failure line is iOS's three lines only.** Before, Retry showed the raw error (for
   example "AO3 is rate-limiting requests"); iOS shows "The EPUB couldn't be preserved right now."
   for every Failed. Reverse in `WorkDetailScreen`'s `onRetryPreservation` if the specific text is
   wanted.
6. **No `metadataSyncStatus` write.** iOS also sets `metadataSyncStatus = .failed` for a deleted
   work; Android's preservation never wrote that column, before or now.
7. **A preserved download stamps `lastAvailabilityCheck` but keeps a set flag**, exactly as iOS
   `preserve` does (see the iOS note below).

## For iOS (not changed here)

- `preserve` stamps `lastAvailabilityCheck` on a successful download but leaves `ao3Unavailable`
  set, although AO3 just served the work. A flagged work that downloads keeps its Last Copy badge
  until a page read. Android copies this.
- Backup merge ORs `ao3Unavailable` on both platforms, so a work healed on one device can be flagged
  again by a sync from a device that still carries the old flag, until that device heals it too.

## Not verified

- CI is the only build; no local SDK. No UI test covers Retry's line (it is a plain string from
  `PreservationOutcome.failureMessage`, unit tested).
- Real AO3: the `/404` page's status is taken from iOS's note and otwarchive's spec, not observed.
- On a phone: queue a work whose EPUB AO3 won't serve and check it is not badged Last Copy; open a
  work flagged by an older build, tap Retry in My Copy (expect "AO3 didn't provide a download for
  this work. It's still on AO3." and the badge gone); preserve a series containing a flagged work
  and read the summary.

## CI

Android run 51812525980 on c4351899 (the code and tests; later commits are docs only).
Attempt 1: "Build and unit tests" 5669 tests, 2 failed, 10 skipped. Both failures are on the flaky
list: `AO3ResultsParityComposeTest` (Room "connection pool has been closed", the teardown race) and
`SettingsSet1ParityTest.storageLegendUsesTheSameFootprintAndOnlyOpensAvailabilityOnTap` (the storage
legend still loading, "16 KB not shown"; the screen this package does not touch). The Kokoro v1.0
variant job passed. No new or changed test failed. Attempt 2 (failed job rerun) broke on
infrastructure: 107 classes could not fetch Robolectric's `android-all-instrumented` artifact.

## Fix round 1

Review: verdict FIX (P2-1, P3-1, P3-3 fixed; P3-2 recorded). iOS re-read at
`claude/kudos-iphone-redesign-74f213` head: `Services/WorkAvailability.swift` (`confirm` reads
anonymously through `AO3Client.shared.workMetadata(workID:)`), `Services/WorkMetadataRefresh.swift`
(`refresh` and `remoteMetadata` read **signed in** through `authenticatedRequest(workID:auth:)`,
falling back to anonymous when signed out), `Services/ReadingQueueService.swift` (`preserveSeries`
confirms every flagged work, restricted or not).

### P2-1: restricted works

- **Series run** (`ReadingQueueRepository.preserveSeries`): a flagged work whose listing says
  restricted is counted `unavailable` with no request and no pause. Anonymously AO3 sends its page
  to sign-in, which `confirm` must read as inconclusive, so the read was certain to be wasted on
  every run. The run still reads nothing signed in (owner 2026-10-07 "nor add an authenticated bulk
  read"; docs/AO3_NETWORKING_POLICY.md "No background or bulk scraping of logged-in pages").
- **Signed-in heal**: `WorkAvailabilityCheck.confirm(workId, signedIn)` reads the work page through
  `AO3WorkMetadataRepository.fetchSignedIn` when given the reader's session (the same paced client,
  the same one request, never retried for a 404 or a sign-in redirect). The verdicts are unchanged: a
  page that loads clears the flag, a 404 sets it, a sign-in redirect (the session expired) or any
  other failure records nothing. A session that changes while AO3 answers (the authenticated
  client's own fence throws) is inconclusive; a real cancellation still propagates.
  `WorkImporter.preserveQueuedWork(work, allowDownload, signedIn)` passes it to the check after a
  download 404, and with `allowDownload = false` (a restricted work: the anonymous download can't
  serve it) it checks a **flagged** work once in the session, with no download; an unflagged
  restricted work, or any restricted work signed out, makes no request, as before. Only Work
  Detail passes a session (Save for Later, Add to Queue, Retry), read at the tap from `authState`;
  the series run, DownloadQueue and every background path pass none.
- **Refresh Metadata** (`WorkMetadataRefresh`, and Work Detail's remote-only branch): reads signed
  in when the reader is, as iOS `refresh` / `remoteMetadata` do. Same one read; signed out it is the
  anonymous read it was. A session change mid-read writes nothing.
- Requests against iOS: a flagged restricted work in a series run costs 0 (iOS 1: an anonymous read
  that lands on a 200 sign-in page). Work Detail on a flagged restricted work known restricted
  (`state.remote.isRestricted`): 1 signed-in read signed in, 0 signed out (iOS: download + read).
  Opened from the Library (restricted unknown): download + 1 read, signed in when the reader is (iOS:
  download + anonymous read). No new request anywhere.

### P3-1: Retry

Work Detail's Retry passes `allowDownload = state.remote?.isRestricted != true` and the session,
as Add to Queue and Save for Later do, and hands `preserveQueuedWork` the row as it is now
(`workRepository.getWork`), not the sheet's `state.local` snapshot, so a flag a series run cleared
meanwhile is not written back.

### P3-3: tests

- `library/PreservationAvailabilityTest.kt`: `aSignInRedirectForTheWorkPageIsInconclusiveAndRecordsNothing`,
  `aFlaggedRestrictedWorkInASeriesRunMakesNoAnonymousRead`, `aSignedInCheckHealsAFlaggedRestrictedWorkWithOneRead`,
  `aSignedInCheckKeepsTheRulesFor404AndSignIn`, `aRestrictedWorkMakesNoRequestSignedOutOrWhenNotFlagged`,
  `aSignedInRetryReadsTheWorkPageInTheSession`, `aSessionChangeDuringTheSignedInCheckIsInconclusive`,
  `cancellationDuringTheCheckPropagates` (left "queued", flag and date untouched),
  `cancellationDuringTheSeriesCheckCountsTheRunCancelled`.
- `works/WorkDetailFlaggedPreservationTest.kt` (Compose): Save for Later and Add to Queue on a
  flagged work download once, read the page once and clear the flag (they skipped it before
  PRES-1); signed-in Retry reads the page in the session (one more signed-in read, no anonymous one).
- `works/WorkAvailabilityTest.refreshMetadataReadsSignedInWhenTheReaderIsSignedIn`.
- The Compose test uses the v2 rule and `testing/IdlingRoomExecutor`, and removes the screen
  before closing its database (LESSONS): its first run on 3dff1c96 hit the teardown race
  ("connection pool has been closed") after its assertions had passed.

### Decisions (fix round 1), and how to reverse each

1. **A flagged restricted work in a series run is counted unavailable, no request.** iOS reads it
   anonymously and (its client does not detect the sign-in redirect) clears the flag. Clearing it
   from the listing alone, with no request, would match iOS's outcome; not done, since nothing has
   read the work page. To reverse: delete the `existing.ao3Unavailable && summary.isRestricted`
   block in `preserveSeries`.
2. **The sign-in redirect stays inconclusive** (decision 3 above, unchanged); healing
   comes from the signed-in read instead. To read it as present: map `AO3Error.AuthenticationRequired`
   to `Verdict.Present` in `WorkAvailabilityCheck.confirm` (owner's call).
3. **The check reads signed in from Work Detail for any work, not only restricted ones,** because
   a Library-opened page does not know whether the work is restricted. Same one request. To limit
   it: pass `signedIn` only when `state.remote?.isRestricted == true`.
4. **Refresh Metadata reads signed in**, as iOS. To reverse: drop the third argument at
   `WorkDetailScreen`'s `WorkMetadataRefresh(...)` and use `repo.fetch` in its remote branch.
5. **`allowDownload = false` checks only a flagged work, and only with a session.** iOS checks only
   after a download 404, and Android makes no download there. To reverse: restore the early
   `return WorkImportResult.Failure(..., AO3Error.AuthenticationRequired)` in `preserveQueuedWork`.

### P3-2 (follow-up, also for iOS)

Backup merge ORs `ao3Unavailable` on both platforms (Android `BackupMergeService`, iOS
`KudosBackup.swift`), and `lastAvailabilityCheck` merges as the newer date, so a work healed here
can be flagged again by a snapshot from a device on an older build and then skipped by the 7-day
sweep. Not changed: it needs iOS to agree (for example, the newer `lastAvailabilityCheck` decides
the flag).

### Seen, not changed

- Signed in, Work Detail already reads the same work page (`AO3WriteUrls.workUrl`) for the
  Subscribe/Bookmark states on open (`fetchWorkActionStates`). Its answer could clear a wrong flag
  at no extra request; neither platform does that today.
- docs/AO3_NETWORKING_POLICY.md's 404 row ("callers mark `ao3Unavailable`") is now true only for
  work-page reads; the doc is outside this package's files, so it is not edited here.

### Not verified (fix round 1)

Nothing run locally (no SDK); CI only. On a phone, signed in: a restricted work flagged by an older
build, opened from a search listing, Save for Later (expect the Last Copy badge gone and "AO3 didn't
provide a download" on Retry); the same signed out (expect no request and the flag kept); a series
containing it (expect "1 unavailable" and no delay for that work).

### CI (fix round 1)

Android run 51828565654 on dc963a31 (the last code commit; later commits are docs only).
"Build and unit tests": passed (BUILD SUCCESSFUL, every test including the 13 new ones).
"Kokoro v1.0 variant": attempt 1 failed on infrastructure only (108 classes could not fetch
Robolectric's `android-all-instrumented` SDK 34 artifact, at `classMethod`; no test assertion
failed); the one rerun (attempt 2) failed before any test ran (Maven Central 429 resolving
`nativeruntime-dist-compat`). The Kokoro job's last full test run on this code was run
51821602168 on 31fe11a5: 5682 tests, 1 failed, `AO3ResultsParityComposeTest` (flaky list, the
teardown race); the Compose test added here passed there and in both main-job runs after its
teardown fix. Earlier: run 51824810547 on 3dff1c96, main job 5682 tests, 2 failed
(`AO3ResultsParityComposeTest`, and the new `WorkDetailFlaggedPreservationTest` in teardown,
fixed in dc963a31). The separate "CI" workflow (Lint & format) is cancelled or failed on every
commit of this branch, the builder's docs-only ones included; it is not the Android build.
