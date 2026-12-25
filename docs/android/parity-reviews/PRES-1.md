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
