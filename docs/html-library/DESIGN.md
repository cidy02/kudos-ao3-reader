# HTML as a library format

Facts: [AO3_HTML_DOWNLOAD_FACTS.md](AO3_HTML_DOWNLOAD_FACTS.md). HTML is stored and read as HTML. It is not converted to EPUB. EPUB stays. When the trusted download menu has an EPUB link again, Save takes that link. No code change is required to prefer it, and a failed EPUB response does not silently become an HTML download.

## Format choice

`AO3DownloadPlan.acquire` is the one function Save, `DownloadQueue` and `ReadingQueueService.preserve` call. It does not assume a work page is already in hand. Work Detail may have one. A search blurb, a queue item after relaunch (`DownloadQueue.swift:373`) and Preservation by id (`ReadingQueueService.swift:859-863`, start at `:1260`) do not. `AO3Client` metadata parsing does not return the menu (`AO3Client.swift:1980` onward).

1. Reuse a work-page document this session already verified for that id and the same sign-in generation. No second GET.
2. Otherwise GET the work page once, through the pacer, and count it. Cache the verified identity, the metadata and the menu on the session.
3. Read links only from `ul.work.navigation.actions > li.download > ul.expandable.secondary > li > a`. That list is outside `#workskin` (FACTS). Ignore every other `li.download`, including one inside `#chapters`. Authored HTML may keep those classes (`user_class_sanitizer.rb:30-38`).
4. Before the request, and again on every redirect and on the final response: https, archive host (the session's host, not a path check), path `/downloads/<id>/<name>.<ext>`, `id` equal to this work, `ext` of `epub` or `html`, `updated_at` an integer. Anything else is not requested.

An EPUB link wins: one GET of that href. An HTML link otherwise: one GET of that href. No `li.download`: write nothing and say downloads are off. A login page (`/users/login`, including `restricted=true`): write nothing and say sign in. Do not call that "downloads are off". A missing work page: say the work is gone. No per-chapter fetch, no `view_full_work`, no synthesized slug.

Signed out, a restricted work's download URL would still be a 200 file (`downloads_controller.rb:54-65` does not check `restricted`). This plan does not request it, because no trusted menu was printed. A signed-in restricted work still downloads. That drops today's guest download of a restricted work. The brief's rule is to request the href the work page printed.

If the menu listed EPUB and the EPUB guard rejects the body: write nothing, show that AO3 did not return an EPUB, and do not send a second request. One request was the decision. A fallback GET would spend another pacer slot and could store the other format under an EPUB tap.

Each format stores its own menu integer: `epubDownloadUpdatedAt` and `htmlDownloadUpdatedAt` (`Int64`, default 0). The integer is written only after that format's bytes are validated and stored. Fetching a missing copy does not replace the other file and does not refresh the other integer. A shared `ao3DownloadUpdatedAt` is wrong: an HTML save at T=200 would make a stale EPUB from T=100 look current, and the reverse would rewrite an EPUB that had not changed.

Production call sites keep calling `downloadEPUB` until `AO3HTMLLibraryGate.isEnabled`. T-674 adds the gate, default false. T-677 release B sets it true in the same change that can store the file. Builds in between do not download HTML into nowhere.

## Content guard

`AO3DownloadGuard.assess` runs on the raw body and the final `URLResponse`, before the sanitiser. Common checks, then one format arm. Reject, delete the temp, and leave the library row and any previous file untouched unless every check holds.

Common:

1. Status 2xx. Status 418 is maintenance regardless of body. A non-2xx body that matches `AO3Client.isMaintenancePage` (`AO3Client.swift:535`) is maintenance.
2. Final URL host is the archive host. Path is still under `/downloads/<id>/` with the extension that was requested. Not `/404`, not `/users/login`, not `/works/<id>`.
3. Non-empty, at most 64 MiB (67_108_864 bytes). This is an engineering cap, not an AO3 limit and not `MiniZip.Limits.epub.maxSingleEntryUncompressedSize` (`MiniZip.swift:76`, 200_000_000). That figure bounds a zip entry. One SwiftSoup document of that size is a memory denial of service. The HTML download contains no image bytes (FACTS), so 64 MiB is several million words of markup. Over the cap: reject, keep the previous copy, say the download is too large.

Maintenance wording inside a body that already passed its format arm is not maintenance. `AO3Client.check` does not read a 2xx body (`AO3Client.swift:516-517`: "a work's own text may say the words"). Match `isMaintenancePage` or the snapshot page (`#main` class `error-503-maintenance`, `h2` "Error 503", `h3` "AO3 is temporarily down for maintenance.") only when the format arm has already failed, or when status is 418 or non-2xx. A chapter that contains the sentence stays a chapter.

EPUB arm, when the chooser requested EPUB: Content-Type `application/epub` (`mime_types.rb:5-6`; do not require `application/epub+zip`). First bytes are ZIP magic `PK\x03\x04`. `EPUBDocument.inspectPackage` accepts it, the same call `ReadingQueueService.replaceEPUB` makes (`ReadingQueueService.swift:1344`). HTML bytes labelled EPUB fail here.

HTML arm: Content-Type `text/html`, charset ignored. Do not require `application/xhtml+xml`. Body has the XHTML 1.0 Strict doctype, `id="preface"`, `id="afterword"`, and `</html>`. `#chapters` is not enough; the work page has it (`works/show.html.erb:44`).

A later commit check, `AO3HTMLDownloadCommit.decide` (T-676, after the sanitiser): at least one readable chapter. The skeleton fixture has the HTML markers and zero chapters (`downloads/show.html.erb:9-15`, `ao3_download_no_chapters.html`). Sanitising an image-only chapter can also leave no prose. Readable means the chapter's `div.userstuff` still has non-whitespace prose, or a preserved meaningful alt (below). Zero readable chapters: do not write, do not replace, do not move the timestamp. A 200 download of a restricted work that has the HTML shape and a readable chapter passes. The login page fails the URL and the shape.

Files import never has a status, a final URL or a MIME type. It calls `AO3HTMLDocument.assess` (shape, known refusal documents, truncation, then the commit check). It does not call `AO3DownloadGuard.assess`. An AO3-shaped file that fails the document check is rejected. It must not fall through to `HTMLWorkConverter.wholeBodyChapter` (`HTMLWorkConverter.swift:177-184`).

## Storage

One sanitised HTML file at `Application Support/Works/<uuid>.html`, beside `<uuid>.epub`. `Storage.safeEPUBAssetIdentifier` stays EPUB-only. A new helper returns the HTML name. The chapter index is JSON on the row (`htmlChapterIndexJSON`), rebuilt from the sanitised file if missing.

`SavedWork` gains additive defaults: `hasHTML: Bool = false`, `readingFormatRaw: String = "epub"`, `epubDownloadUpdatedAt: Int64 = 0`, `htmlDownloadUpdatedAt: Int64 = 0`, `htmlChapterIndexJSON: String = ""`, `htmlDigest: String = ""`, `htmlPending: Bool = false`, `htmlChapterPosition: Int = 0`, `htmlChapterFraction: Double = 0`, `htmlProgressModifiedAt: Date? = nil`, `importRatingUnverified: Bool = false`. `hasEPUB`, `lastSpineIndex` and `readiumLocator` stay EPUB-only. The reader opens `readingFormatRaw` when that file exists. Saving one format does not delete the other.

Write the HTML file the way `ReadingQueueService.replaceEPUB` writes the EPUB (`:1342-1354`: `copyItem` / `replaceItemAt`, no `isExcludedFromBackup`, no extra protection class). RM-69 keeps saved copies in device backup, export, share and sync. Excluding only the HTML file would drop every new save from an iCloud device restore while old EPUBs survived. RM-63 is an audit of every folder and is not decided for this format. T-677 compares the two files' `isExcludedFromBackup` and protection class; they match.

RM-28 for this file is the 64 MiB guard plus the per-region cap in the sanitiser, not the zip-entry cap.

Downgrade, two releases. `MyApp.sharedModelContainer` calls `fatalError` when the store will not open (`MyApp.swift:28`), during `init`, before any screen (`:32-38`). Replacing that call inside the schema build protects a later downgrade onto that build. It does not protect the first boundary: the previous TestFlight still traps.

- Release A ships alone. No new fields and no HTML files. `LibraryStoreOpener.open` replaces the `fatalError`. An unloadable store shows a blocking "this library was written by a newer version" screen. Test: that opener returns `.newerVersion`, does not trap, and the directory bytes are unchanged. A normal store still opens.
- Release B waits until Release A is the build a user can install over. Then the fields above. Test: open a copy of a Release-B store with Release A's opener, expect `.newerVersion`, and expect the copy's bytes unchanged. A unit test cannot launch the previous TestFlight binary. The release order is what makes that binary contain the opener.

RM-32 (Release B, the T-677 row): Release B opens a store written by the pre-change schema. Forward migration is the additive defaults. The version-9 backup fixture is T-681's, and it is a different artifact.

## Sanitiser and chapter index

New `AO3HTMLDownloadSanitizer` and `AO3HTMLDownloadParser`. Do not reuse `HTMLWorkSanitizer`: that one drops images and styles in order to build an EPUB, and the community HTML→EPUB import keeps it.

Do not parse the whole file as one DOM. Split the raw bytes into the preface, each posted chapter (the `div.meta.group` plus the following `div.userstuff`, or the single-chapter `h2.toc-heading` plus `div.userstuff`), each `div#endnotesN`, and the afterword. Sanitize one region at a time. A region over 16 MiB (16_777_216 bytes) rejects the download the same way the file cap does. Output is deterministic: stable attribute order, same bytes in, same bytes out.

Allowlist, SwiftSoup, on each region. Keep the skeleton (`#preface`, `#chapters`, `#afterword`, chapter headings, `#endnotes` and `#endnotesN`) so the parser can find chapters. Strip `script`, `iframe`, `object`, `embed`, `form`, `input`, `button`, `textarea`, `audio`, `video`, `source`, `track`, `link`, meta refresh, `on*` attributes, `style` attributes, the head `<style>`, and every CSS `url(`.

`img`: do not keep `src`, and do not fetch. Until the owner says otherwise (below), a non-empty `alt` is replaced by escaped text in `span.kudos-missing-image`. Empty or whitespace `alt` is dropped. That span is what VoiceOver and Read Aloud read. It is not chapter prose: Insights' local recount skips it.

Links, from the ARCHIVE protocol list (`sanitizer_config.rb:33-38`):

- A `#fragment` stays.
- `http` and `https` hrefs stay in the DOM so the app's existing link path can take the tap. The web view never loads them (navigation delegate plus CSP).
- A relative href that is not a fragment is not resolved against a base (`base-uri 'none'`). An archive path (`/works/…`, `/users/…`) is handed to that same link path. Any other relative href is removed; the text stays.
- `mailto:` and `ftp:` hrefs are removed; the text stays. The reader does not open Mail or an ftp client.

The network download's raw bytes are discarded after a successful commit. A Files import's original is not (Import).

Chapter index, one object per posted chapter: 1-based `position` (matching "Chapter N"), `title`, and a content hash of that chapter's `div.userstuff` plain text, excluding `.kudos-missing-image`. The plain text is not stored a second time. The expected-equals-1 file is one chapter whose title is the work title, even though AO3 hid "Chapter 1". A `div#endnotesN` is notes, not a chapter. A 1/? file uses the chapter partial (`ao3_download_wip_one_chapter.html`); the parser follows the markup, not the preface's chapter count. The skeleton has an empty index and fails the commit check.

## Reader

Sanitised `WKWebView`, not Readium. The fork (`Package.resolved` identity `swift-toolkit`, revision `f599dd84b1c6ad1dc1001543123f85c44416d04a`) parses a web publication only when the asset conforms to `.rwpm` (`ReadiumWebPubParser.swift:55-57`) or the container conforms to `.rpf` and contains `manifest.json` (`:97-103`). A lone HTML file fails those guards. `HTMLFormatSniffer` only classifies (`HTMLFormatSniffer.swift:13-29`). Its XML parse classifies this XHTML before the `<!doctype html>` string check at `:66`, so that string is not the reason the file is rejected. The parser guards are. Search and `HTMLResourceContentIterator` run only after a manifest whose reading order is HTML (`:143-150`). Positions are installed only when the manifest conforms to EPUB (`:120-121`). Synthesizing a manifest would be a second stored format. `ReadiumPublicationLoader` opens with `EPUBParser()` only (`ReadiumPublicationLoader.swift:53`) and builds a `DefaultHTTPClient` even for a local file (`:51`). The HTML reader uses neither.

The view loads the sanitised file with `loadFileURL` whose read access is that file only, not the Works directory. `WKWebpagePreferences.allowsContentJavaScript = false`. The navigation delegate cancels every request that is not that file or a fragment, and hands archive links to the existing link path. The sanitiser injects:

`<meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'; font-src data:; img-src 'none'; media-src 'none'; frame-src 'none'; connect-src 'none'; script-src 'none'">`

`font-src data:` is only the face the app injects for `CustomFont` (registered at `MyApp.swift:18`). No `http` or `https` font source. AO3's head `<style>` is removed first. One injected stylesheet uses the EPUB reader's theme tokens: Light, Sepia, Dark, OLED, font, margins, Dynamic Type.

T-678 ships scroll, which is the web view's own scrolling. Paginated mode is a gap filed as its own T-row. It is not dropped as a product decision. An earlier claim that CSS columns clip at accessibility sizes is withdrawn: Readium's own paginator is CSS columns, and this design has no measurement that they fail here.

Read Aloud does not call `ReaderSpeechController.prepare(publication:)` (`ReaderSpeechController.swift:419-453`). That function requires a Readium publication. T-678 adds `prepare(htmlSource:)` beside it. `HTMLSpeechSource` supplies the sanitised chapter plain text (prose plus meaningful alt, not the preface, notes or afterword), sentence ranges, and resume at `htmlChapterPosition` + `htmlChapterFraction`. The test speaks the one-chapter fixture and advances across the multi-chapter fixture through that function. Sentence-level karaoke, the macOS legacy reader, the creator's work skin (it is not in the HTML file) and the EPUB chapter-end card are gaps, each filed as a T-row.

Find uses `WKWebView.find` over the one document. Highlights, notes and bookmarks use the anchor below and are not drawn while the other format is open.

Opening. `WorkDetailView.read` (`WorkDetailView.swift:1622-1638`) and `WorkCardActions.prepareForReading` (`WorkCardActions.swift:138-154`) today call `hasReadableEPUB` / `restoreReadableEPUB`. T-678 routes on the selected format that is actually on disk. An HTML-only work, offline, opens `HTMLReaderView`. It does not start an EPUB restore. The shared privacy boundary stays (`ReadiumReaderView.swift:52`). The branch inside it picks the HTML view or the EPUB view. Tests open from those two production functions, including a work that has both files.

Progress is not stored in `lastSpineIndex` or `readiumLocator`. Those are the EPUB spine index and the EPUB locator. macOS resumes from the spine index (`ReadiumReaderPersistence.swift:60-62`). iOS falls back to it (`ReadiumReaderView.swift:2050-2055`). The spine has preface items before story chapters (`ReaderSection.swift:153-170`). Writing an HTML chapter index into `lastSpineIndex` opens the EPUB at the wrong item. An empty `readiumLocator` is also a reset: `PersistenceSync` treats nil as absent and `""` as clear (`PersistenceSync.swift:659-663`, `:786-788`). HTML progress writes `htmlChapterPosition` (1-based story chapter, 0 means none), `htmlChapterFraction` and `htmlProgressModifiedAt`, and leaves the EPUB fields untouched. A backup of an HTML position omits the locator key. It does not export `""`.

The card percent follows the format the reader last used, by comparing `htmlProgressModifiedAt` with `progressModifiedAt`. The HTML percent is the chapter fraction across the index, not `Models.swift:736-748` (that formula is `lastSpineIndex + 1` over the spine). Switching formats maps story chapter N through `ReaderSection.spineIndex(forStoryChapter:)` (`ReaderSection.swift:157-159`) and does not write the other format's fields. No mapped chapter: leave the other format where it was.

## Anchors

A highlight, note or bookmark keeps `locatorString` as the EPUB locator (`Models.swift:1438`, default `""`). HTML adds its own fields, all defaulted: `anchorFormatRaw` (`epub` or `html`), `htmlChapterPosition`, `htmlChapterTitle`, `htmlContentHash` (the chapter hash at annotation time), `htmlQuoteExact`, `htmlQuotePrefix`, `htmlQuoteSuffix`, `htmlFraction`. Not a byte offset.

v9 export and restore write those fields on every annotation (`KudosBackupAnnotation` today is the EPUB locator only, `KudosBackup.swift:2303-2317`). `dedupeSamePassageAnnotations` groups on work, kind and `locatorString` (`:6090-6094`) and will collapse two HTML highlights that both have an empty locator, then salvage one note onto the other (`:6103-6129`). The HTML key is format + chapter position + exact quote + fraction. An empty or unresolved anchor is never a group. Test: two highlights in one HTML work, a note on the first, restore into an empty library, both remain, the note stays on the first, no tombstone. The same for a bookmark and a note, and for a second sync.

On re-download, a candidate matches only when its new content hash equals `htmlContentHash`, or the exact quote occurs once in that chapter and the prefix and suffix still flank it. Position and title are where to look first, not a match. Generated titles ("Chapter N", `_download_chapter.html.erb:4-12`) and two chapters with one title both fail the title test. Search the other chapters. A repeated quotation that is not unique stays unresolved. Do not move the highlight. Do not slide later chapters forward to fill a gap.

## Concealment

The HTML copy is the same `SavedWork`, so it inherits that work's hiding. Rating and warnings for a work fetched from AO3 come from `parseWorkMetadata` / the existing `SavedWork.rating`, never from the file. A missing rating is undetermined (`MatureContent.swift:24-26`; `isAdult(nil)` is true; a blank rating on a work with an AO3 id is covered, `:438-441`).

A Files import has no verified page. The preface rating is not used, including when it says General Audiences (`ao3_download_one_chapter.html`). Set `ao3WorkID` from the preface's work URL when that URL is there, leave `rating` blank, and set `importRatingUnverified`. `PrivacyGate` treats that flag like a blank AO3 rating even if the id could not be parsed, so the "no AO3 id stays uncovered" sentence (`MatureContent.swift:26`) does not open this import. A verified work-page rating, from a fetch the user triggers later or from a record already saved, clears the flag and sets the rating. The file never does. An existing concealed record keeps its rating and its hiding when a new file is attached. Import confirmation and VoiceOver use the concealed labels. A non-AO3 HTML file stays on `HTMLWorkConverter` and does not set the flag.

The web view's accessibility label speaks the title only when the work is not concealed.

## Import, updates, library files

Network bytes and Files bytes are different. The download's raw body is disposable. A file the user imported keeps the exact original in `Application Support/Originals`, the path `UserDocumentImport` already stages (`UserDocumentImport.swift:71-77`) and installs before `ExternalFileImport` deletes the Inbox copy (`ExternalFileImport.swift:76-80`). The original is hashed when the existing checksum column exists; until then the bytes are still kept (`NON_EPUB_IMPORT_OWNER_INPUT.md:116-123`). It is not what the web view loads. Permanent delete removes it. Freeing the download does not (`:127-129`). `.kudosbackup` still does not carry originals. That gap is older than this design and is not closed here.

Replace one format's file only when that format's `updated_at` integer changes. Map progress, highlights and notes by the anchor above. If the menu's preferred format changes from HTML to EPUB, download EPUB, set `readingFormatRaw` to `epub`, map the story chapter through `ReaderSection`, and leave the HTML highlights on the HTML anchor.

`hasLocalCopy` is `hasEPUB || hasHTML`. These callers use it, and T-677 owns the edits and the tests:

- `LocalDataClearDialogs.freedHistory` (`:26-28`) and the history classifier (`Models.swift` around `:721`). An HTML-only download is not "history only" and is not moved to Recently Deleted by Clear Reading History.
- `LocalDataClearing.selectFreeableDownloads` (`:29-30`).
- `WorkLifecycle.WorkDeletionFiles` (`:329-342`) removes the HTML file as well as the EPUB, the reader directory and the original. Erase all and permanent delete use that. Recently Deleted recovery puts the HTML file back. A failure to delete the HTML file fails the test that deletes the work.
- Storage size adds the HTML byte count.
- `WorkShareLink` (`WorkShareLink.swift:9-24`) shares the HTML file when that is the copy being shared. No conversion.

Insights' displayed word count stays the work-page count. A local recount uses chapter `div.userstuff` only, skips `.kudos-missing-image`, and skips preface, notes and afterword, as `AO3EPUBChapterWordCounter` skips non-chapter EPUB text.

Preservation, `DownloadQueue` and `ReadingQueueService.preserve` use `AO3DownloadPlan` once the gate is on: user-triggered, the work-page GET counted, then at most one download GET, `AO3Client.requestBudgetLimit` (40 starts per minute, `AO3Client.swift:234`), at least 2 seconds between batch starts, cancellation.

The global 429 hold does not exist for these callers. `maintenanceHoldUntil` (`AO3Client.swift:226`, `:318`) is maintenance. `queueSourceHoldKey` (`:765-766`) is queue-source counts. A 429 today is a per-call delay (`:522`, `:628-632`). T-674 adds a process-wide `rateLimitHoldUntil`, set from `Retry-After` before the slot is released. `pace` (`AO3Client.swift:246`) already refuses a start while `throwIfHeldForMaintenance` (`:251`) is set, and it does that before the slot claim. The rate-limit deadline is checked in that same place, and again after a wait. Save, the queue and Preservation all go through that `pace`. Test with a controllable clock: Save receives `Retry-After: 120`, and a queue start two seconds later does not run. Deleting the check in `pace` fails it.

## Backups and Folder Sync

`.kudosbackup` goes from version 8 to 9 (`KudosBackup.swift:600-601`) when T-681 lands. Version 9 adds `Works/<uuid>.html`, the new work fields, `htmlDigest`, `htmlPending`, and the HTML annotation fields. `supportedVersions` keeps 1...8 and adds 9. A version-8 backup still restores. An older iOS build refuses version 9 with `KudosBackupError.unsupportedVersion` (`KudosBackup.swift:183`, `:380`, `:486`, message at `:3374-3375`).

Android does not hard-fail Folder Sync. `BackupValidator.kt:43-44` throws `UnsupportedVersion`, and `BackupImporter.kt:111-112` lets that throw when the user opens a v9 ZIP, so a v9 `.kudosbackup` file fails that import. Folder Sync catches the same failure: `SyncRepository.decodeManifestOrNull` (`SyncRepository.kt:258-266`) returns null, `:146-148` skips the import, and `:172-224` still writes Android's v8 manifest and lists only `hasEpub` names (`:193-199`). `removeOrphans` (`:365-369`) then deletes every other file in `Works/`, including `Works/<uuid>.html`, and at v9 also the EPUBs of works only the iPhone has. The comment at `KudosBackup.swift:621-623` describes the ZIP importer. It is the wrong description of Folder Sync. iOS and Android share that folder (`docs/KUDOSBACKUP_FORMAT.md:3-4`).

T-681 cannot land until the owner picks an option below. The lane is specified so it can be built after that, and it does not write HTML or a v9 manifest into a shared folder before then.

When it does land, the iOS contract is:

- `htmlDigest` is the same digest function as `epubDigest`. Equal size is not equal content (`FolderSyncService.swift:908-920`).
- `htmlPending` matches `remoteEPUBPending` (`KudosBackup.swift:1174-1179`): a manifest must not publish a copy whose bytes are not in the folder yet, and a missing local file is pending rather than "no HTML".
- Validate before install. Prune only after the manifest commit. Retained names include `<uuid>.html` when the committed manifest lists that copy. Dual-format works keep both names. Deleting a work on every device converges: the HTML name leaves the manifest, then the file is pruned.
- `KudosBackupExport.swift:156-163` is the streamed exporter Settings uses (`SettingsBackupPage.swift:216`, `:270`). It writes the HTML entry as well as the EPUB entry. The test exports through that path and restores into an empty library, HTML-only and dual-format, and compares the restored bytes.
- Concealment never loosens on restore. A concealed work stays concealed. `importRatingUnverified` round-trips. A safe-looking rating in the archive does not clear the flag.
- Annotations round-trip as the anchor section says, including a second sync with no new tombstones.

RM-32's store fixture stays on T-677. T-681's v8 test is the backup file, not the SwiftData store.

## Lane table

Tests call the production function. This lane adds fixtures only. T-677 is two releases. T-681 is blocked on the owner.

| Lane | Size | Risk | Depends | Files | Tests |
| --- | --- | --- | --- | --- | --- |
| T-674 format choice and the shared 429 hold | L | high | T-675 | `AO3DownloadPlan.swift`, `AO3DownloadFormat.swift`, `AO3Client.swift` (`pace`, the hold), Save / `DownloadQueue` / `ReadingQueueService` behind `AO3HTMLLibraryGate` (default false) | `acquire` on `ao3_work_download_menu.html` (EPUB wins), `_html_only.html`, `_unavailable.html`. A decoy EPUB link inserted under `#chapters` of the HTML-only fixture does not win. Mismatched id, host or extension is not requested. A caller with no page does one counted work-page GET. Login page: "sign in", no download. No `li.download`: downloads off, nothing written. EPUB link plus a non-EPUB body: nothing written, no second request. Gate off: call sites still hit `downloadEPUB`. 429 hold across Save and the queue. Deleting the navigation walk, the pacer count, the EPUB-failure stop, or the hold check fails that case. |
| T-675 content guard | M | medium | T-673 | `AO3DownloadGuard.swift` | One valid HTML response (200, archive host, `/downloads/900000001/…html`, `text/html`, `ao3_download_one_chapter.html`). Vary one field: status, final path, host, MIME, 64 MiB, truncated before `</html>`. Each failure names its reason. EPUB: `application/epub` plus ZIP magic plus `inspectPackage` passes; HTML labelled EPUB fails; EPUB labelled `text/html` fails the HTML arm. Both maintenance documents fail only as a failed shape or a non-2xx/418. The one-chapter fixture with the maintenance sentence inserted in the chapter passes. Deleting one check makes only its case pass. |
| T-676 sanitiser, parser, commit | L | high | T-673 | `AO3HTMLDownloadSanitizer.swift`, `AO3HTMLDownloadParser.swift`, `AO3HTMLDownloadCommit.swift` | `sanitize` is deterministic and drops script, iframe, `on*`, `url(`, remote `img`. Meaningful alt survives as escaped text; empty alt does not. `mailto` and `ftp` lose the href. Regions are sanitized one at a time. `chapters` on the one-chapter, multi-chapter, image, and 1/? fixtures, including the 1/? prose and with notes not counted as chapters. Skeleton and an image-only chapter whose alt was empty fail `decide` and do not replace a previous file. Deleting the allowlist, the chapter walk, or the readable-chapter check fails it. `HTMLWorkSanitizer` stays. |
| T-677 release A, store opener | S | high, two-family | none; must ship before release B | `MyApp.swift:28`, `LibraryStoreOpener.swift` | Unloadable directory: `.newerVersion`, no trap, bytes unchanged. A normal store opens. Deleting the opener and restoring `fatalError` fails it. |
| T-677 release B, schema and files | L | high, two-family | release A shipped; T-674, T-675, T-676 | `Models.swift`, `Storage.swift`, `WorkLifecycle.swift`, `LocalDataClearDialogs.swift`, `LocalDataClearing.swift`, `WorkShareLink.swift`, the gate constant | Sanitised file and index round-trip. EPUB and HTML side by side, separate timestamps. HTML file's backup exclusion and protection class match an EPUB written by `replaceEPUB`. `hasLocalCopy` keeps an HTML-only download out of Clear Reading History. Erase all and permanent delete remove the HTML file. Share sends it. RM-32: this build opens a pre-change store. Release A's opener refuses a copy of this store and leaves the bytes. Gate becomes true. Deleting a new field's default, the HTML delete, or the protection comparison fails it. |
| T-678 HTML reader | L | high | T-677 release B | `Features/ReaderHTML/`, `WorkDetailView.read`, `WorkCardActions.prepareForReading`, the branch inside `ReadiumReaderView`'s privacy boundary, `ReaderSpeechController.prepare(htmlSource:)` | Offline Read from detail and from the card opens the HTML view and does not call `restoreReadableEPUB`. JS off, read access is the one file, remote load cancelled, theme stylesheet applied, progress in the HTML fields only. Speech source speaks the fixture chapter and advances. Both copies: switching format does not clear the other position. Gaps filed, not implemented: pagination, sentence karaoke, work skin, chapter-end card, macOS. |
| T-679 updates | M | medium | T-674, T-677 release B, T-678 | the Save/update caller, annotation remap next to `ReadingAnnotation` | Same integer does not replace that format's file and does not rewrite the other format. A new integer does, after validation. Remap keeps a highlight when the hash or the flanked quote is unique, including a repeated title, a generated "Chapter N", an inserted chapter, and a repeated sentence that is not unique (that one stays unresolved). |
| T-680 import | M | high | T-676, T-677 release B | Files import beside `HTMLWorkConverter`, `UserDocumentImport.swift`, `ExternalFileImport.swift` | `AO3HTMLDocument.assess` on a real download fixture stores `hasHTML` and the original bytes. Preface rating General Audiences, no verified metadata: concealed, `importRatingUnverified`, VoiceOver and the confirmation omit the title. No work URL: still concealed. Existing concealed record keeps its rating. Truncated, login, maintenance and the skeleton are rejected and do not reach `wholeBodyChapter`. A non-AO3 HTML file still becomes an EPUB. Deleting the original install or the unverified flag fails it. |
| T-681 backup, Folder Sync, Preservation | L | high, two-family | T-677 release B, and the owner decision | `KudosBackup.swift`, `KudosBackupExport.swift`, `FolderSyncService.swift`, Preservation's use of the plan | T-681's shared-sync HTML path is gated on T-685; the rest of T-681 can land, with a test that a shared Folder Sync tree gets no HTML file and no v9 manifest while the gate is off. v8 backup restores; streamed Settings export of HTML-only and dual-format restores into an empty library with the same bytes; version 10 throws `unsupportedVersion`; HTML digest replaces an equal-size file; pending and missing files are not pruned early; two HTML highlights and a note survive backup and a second sync with no tombstone; concealment and `importRatingUnverified` survive restore. Preservation uses the paced plan. |
| T-682 wording | S | low | the behavior it names | the new Save, reader, import and error strings | A concealed work's new confirmation and VoiceOver label do not include the title. "Sign in" and "downloads are off" are different strings. Copy review, not a second writer. |

## Pre-existing bugs found in review

Not fixed here. Each needs its own lane.

- Preservation treats a disabled EPUB download as a deleted work. `AO3Client.downloadEPUB` maps the followed 404 to `notFound` (`AO3Client.swift:524`, `:1956`). `ReadingQueueService.preserve` then marks the work unavailable (`ReadingQueueService.swift:885-889`). Later bulk runs skip it (`:994-997`). `Models.swift:526-529` stops the metadata refresh. The snapshot's spec for a disabled format is `downloads_controller_spec.rb:9-22` @ `212662125`. A live work whose EPUB URL 404s while HTML is still offered is not gone.
- The AO3 HTML import test does not use AO3's chapter markup. `KudosTests/ImportedDocumentConverterTests.swift:121-139` wraps each chapter in `div.chapter` and puts the heading inside it. `HTMLWorkConverter.ao3Chapters` looks for `#chapters div.chapter` (`HTMLWorkConverter.swift:114-130`) and otherwise walks heading siblings (`:155-174`). The download puts the heading in `div.meta.group` and the prose in the next `div.userstuff` (`_download_chapter.html.erb:3-40`, `ao3_download_multi_chapter.html`). Keep the synthetic case as a generic test. A new lane should run the template-derived multi-chapter fixture through `ImportedDocumentConverter.convert` and assert the chapter prose, in order, with notes not merged into the chapters.

## Owner decisions

### 1. Folder Sync with Android

Decided 2026-12-12: option (a). Android task T-685 (Android lane) is fixed first. An unsupported or unreadable manifest stops export and pruning, and pruning never deletes files it did not write or does not recognise.

Until T-685 ships, iOS never writes HTML copies or a v9 manifest into a shared Folder Sync tree. HTML copies stay in the app's own library and in device and Settings backups meanwhile.

Evidence is the Backups section. Today's Android Folder Sync skips a v9 manifest and then deletes files it does not know.

- (a) Decided. Android learns to keep entries it does not know, and to refuse a v9 manifest without exporting or pruning, before iOS writes HTML into a shared folder. T-685 is that fix. It is the property the folder needs. A ZIP the user opens already refuses. Folder Sync does not.
- (b) Android ships that behavior first, and iOS keeps HTML out of Folder Sync until it has shipped. That is the schedule for (a). The iOS guard above is that schedule until T-685 ships.
- (c) iOS detects an Android peer and blocks. This misses a peer that syncs later, and a folder that was last written by Android.

### 2. Images inside an HTML download

The file never contains image bytes (FACTS). Fetching each `img` at save time is another AO3 request per image, on top of the work page and the one download, and it stores remote bytes next to the HTML.

- (a) Do not fetch. Keep a meaningful alt as escaped text. Empty alt is dropped. Recommended, and it is what T-676 builds. It stays inside one download request.
- (b) Fetch each image once at save, count every request on the pacer, store the bytes beside the HTML, and point the sanitised file at those local files only.

T-676 is not blocked. If (b) is picked before it lands, the lane grows the downloader. Illustrations beyond the alt text are a filed gap either way.
