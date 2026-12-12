# HTML as a library format

Facts: [AO3_HTML_DOWNLOAD_FACTS.md](AO3_HTML_DOWNLOAD_FACTS.md). HTML is stored and read as HTML. It is not converted to EPUB. EPUB stays. When the work page's download menu has an EPUB link again, Save takes that link with no further change.

## Format choice

`AO3DownloadFormat.choose` reads `li.download ul.expandable.secondary a` on the work page the app already fetched. An EPUB link wins: one GET of that href (the existing EPUB writer, plus the content guard). Otherwise an HTML link: one GET of that href. Otherwise write nothing and say downloads are off. No per-chapter fetch, no `view_full_work`. The href is the one AO3 printed, including `updated_at`. That integer is stored as `ao3DownloadUpdatedAt`. It is not the preface date.

Files: new `kudos-ao3-reader/Services/AO3DownloadFormat.swift`; `AO3Client.downloadEPUB` (`AO3Client.swift:1945`) becomes the EPUB arm of this choice. T-674 switches Save, `DownloadQueue` and `ReadingQueueService` onto `choose`. The EPUB arm still uses today's library write. The HTML arm stops at a temp file that passed the guard; T-677 stores it. T-681 puts that file in the backup and deletes it with the work. No second downloader.

## Storage

One sanitised HTML file at `Application Support/Works/<uuid>.html`, beside `<uuid>.epub`. `Storage.safeEPUBAssetIdentifier` stays EPUB-only. A new helper returns the HTML name. The chapter index is JSON on the row (`htmlChapterIndexJSON`), not a second file, and is rebuilt from the sanitised file if missing.

`SavedWork` gains additive defaults: `hasHTML: Bool = false`, `readingFormatRaw: String = "epub"` (`epub` or `html`), `ao3DownloadUpdatedAt: Int64 = 0`, `htmlChapterIndexJSON: String = ""`. `hasEPUB` stays. The reader opens `readingFormatRaw`. Saving EPUB does not delete an HTML copy already there. Progress (chapter index and fraction) is shared. Highlights stay on the format they were made in.

RM-63: when the HTML file is written, set `FileProtectionType.completeUntilFirstUserAuthentication` and `isExcludedFromBackup`. Not `.complete` (a locked phone must still run Folder Sync). Do not restamp existing EPUB files; that audit is RM-63's.

RM-28: HTML is one file, not a zip. Reject a body over `MiniZip.Limits.epub.maxSingleEntryUncompressedSize` (`MiniZip.swift:76`, 200_000_000 bytes) before writing. Also reject a body with no closing `</html>` or no `#afterword`.

Downgrade: `MyApp.sharedModelContainer` calls `fatalError` when the store will not open (`MyApp.swift:28`). A build from before T-677 cannot be patched and will crash if it opens a store this schema wrote. T-677 replaces that `fatalError` with a blocking "this library was written by a newer version" screen, so a later TestFlight downgrade onto the T-677 build refuses cleanly. Forward migration is the additive defaults.

## Content guard

`AO3HTMLDownloadGuard.assess` runs on the raw body, before the sanitiser, using the final `URLResponse` after redirects. Reject, delete the temp, and do not change the library row unless all of these hold:

1. Status 2xx, and not maintenance. Maintenance is status 418, `AO3Client.isMaintenancePage` (`AO3Client.swift:535`), or the snapshot page: `#main` class `error-503-maintenance`, `h2` "Error 503", `h3` "AO3 is temporarily down for maintenance." (`ao3_download_maintenance.html`). A 200 work is not maintenance.
2. Final URL path is still under `/downloads/<id>/`. Not `/404`, not `/users/login`, not `/works/<id>`.
3. Content-Type is `text/html`, charset ignored. Do not require `application/xhtml+xml`.
4. Body has the XHTML 1.0 Strict doctype, `id="preface"`, `id="afterword"`, and `</html>`. `#chapters` is not enough; the work page has it.
5. Non-empty and at most 200_000_000 bytes.

A restricted work's real download (200, that shape) passes. The login page fails the URL and the shape. A followed redirect to the work page fails both, which is the case `downloadEPUB` accepts today.

## Sanitiser and chapter index

New `AO3HTMLDownloadSanitizer` and `AO3HTMLDownloadParser`. Do not reuse `HTMLWorkSanitizer`: that one drops images and styles in order to build an EPUB, and the community HTML→EPUB import keeps it.

Allowlist, SwiftSoup, deterministic (stable attribute order; same bytes in, same bytes out). Keep the skeleton (`#preface`, `#chapters`, `#afterword`, chapter headings, `#endnotes` and `#endnotesN`) so the parser can find chapters. Strip `script`, `iframe`, `object`, `embed`, `form`, `input`, `button`, `textarea`, `audio`, `video`, `source`, `track`, `link`, meta refresh, `on*` attributes, `style` attributes, the head `<style>`, every `url(`, and every `img`. Do not fetch images and do not insert the alt. Rewrite `http` and `https` hrefs so the web view cannot load them; fragment links (`#endnotes`) stay. The stored file is the sanitiser's output. The raw download is discarded.

Chapter index, one object per posted chapter: `position` (1-based, matching "Chapter N"), `title`, and the plain-text of that chapter's `div.userstuff` is not stored twice — the index holds position, title, and a content hash. The expected-equals-1 file is one chapter whose title is the work title, even though AO3 hid "Chapter 1". A `div#endnotesN` is notes, not a chapter. A 1/? file uses the chapter partial; the parser follows the markup, not the chapter count in the preface.

## Reader

Sanitised `WKWebView`, not Readium. The fork (`Package.resolved` identity `swift-toolkit`, revision `f599dd84b1c6ad1dc1001543123f85c44416d04a`) parses a web publication only when the asset conforms to `.rwpm` (`ReadiumWebPubParser.swift:55-57`) or the container conforms to `.rpf` and contains `manifest.json` (`:97-103`). A lone HTML file fails that. `HTMLFormatSniffer` only classifies (`HTMLFormatSniffer.swift:13-29`). Its string doctype check is `<!doctype html>` (`:66`), which this download's XHTML 1.0 Strict doctype does not match. Search and `HTMLResourceContentIterator` run only after a manifest whose reading order is HTML (`:143-150`). Positions are installed only when the manifest conforms to EPUB (`:120-121`). Synthesizing a manifest would be a second stored format. `ReadiumPublicationLoader` opens with `EPUBParser()` only (`ReadiumPublicationLoader.swift:53`) and builds a `DefaultHTTPClient` even for a local file (`:51`); the HTML reader must not.

The view loads the sanitised file with `WKWebpagePreferences.allowsContentJavaScript = false` and a navigation delegate that cancels every request that is not that file or a fragment. The sanitiser injects `<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src 'none'; media-src 'none'; frame-src 'none'; connect-src 'none'; script-src 'none'">`. AO3 links the user taps go through the app's existing link path.

One injected stylesheet, after AO3's head style has been removed, using the same theme tokens as the EPUB reader: Light, Sepia, Dark, OLED, font, margins, Dynamic Type. Scroll only. CSS multi-column pagination clips at accessibility text sizes; do not add a paginator.

Read Aloud speaks the current chapter's plain text through the existing TTS path. Sentence-level karaoke is a gap. Find uses `WKWebView.find` over the one document. Highlights, notes and bookmarks use the anchor below and are not shown while the other format is open. Illustrations are a gap (remote `img` is stripped and not fetched). The creator's work skin is not in the AO3 HTML file. The EPUB chapter-end card stays on the Readium path.

`readiumLocator` stays empty for an HTML reading position so sync does not clobber it. Reuse `lastSpineIndex` as the chapter index and `lastScrollFraction` as the fraction inside that chapter.

## Anchors

A highlight, note or bookmark stores `readingFormatRaw`, chapter position, chapter title, the quote (exact, prefix, suffix) and a 0...1 fraction of that chapter's plain text. Not a byte offset: a preface edit would move every later offset. On re-download, match position and title. If the title at that position changed, try the same title elsewhere. If neither matches, keep the annotation and flag it unresolved. Do not slide later chapters' highlights onto the wrong chapter. `ReadingAnnotation.locatorString` (`Models.swift:1438`) stays the EPUB locator. HTML anchors are new fields with defaults, not a second meaning of the locator.

## Concealment

The HTML copy is the same `SavedWork`, so it inherits that work's hiding. Rating and warnings come from `parseWorkMetadata` / `SavedWork.rating`, never from the file alone. A missing rating is undetermined (`MatureContent.swift`: `isAdult(nil)` is true; a blank rating is covered by `PrivacyGate.isPrivacyUndetermined`). A new label, confirmation, count or VoiceOver value names a concealed work only when the same surface would name it today. The web view's accessibility label speaks the title only when the work is not concealed.

## Import, updates, the rest of the library

A `.html` from Files that has the download shape (doctype, `#preface`, `#afterword`) goes through the same guard, sanitiser and store and becomes an HTML library copy. With no work page, rating and warnings come from that preface, and an unrecognized or missing rating is concealed. Any other HTML keeps `HTMLWorkConverter` (HTML→EPUB). Both doors stay.

Replace a copy only when the menu href's `updated_at` integer changes. Map progress, highlights and notes by the anchor above. If the menu's preferred format changed from HTML to EPUB, download EPUB, set `readingFormatRaw` to `epub`, carry the chapter progress, and leave the HTML highlights on the HTML file.

Preservation, `DownloadQueue` and `ReadingQueueService.preserve` use this path: user-triggered, `AO3Client.requestBudgetLimit` (40 starts per minute, `AO3Client.swift:234`), the global 429 hold, at least 2 seconds between batch starts, cancellation. Insights' displayed word count stays the work-page count. A local recount uses chapter `div.userstuff` only, the same exclusion of preface, notes and afterword as `AO3EPUBChapterWordCounter`. Storage size includes the HTML file. Recently Deleted, Erase all and free-space delete the HTML file the same way as the EPUB. Share and export send the stored HTML file, not a conversion.

## Backups and Folder Sync

`.kudosbackup` goes from version 8 to 9 (`KudosBackup.swift:600-601`). Version 9 adds `Works/<uuid>.html` and the new work fields. `supportedVersions` keeps 1...8 and adds 9. A version-8 backup still restores. A version-9 backup is refused by an older build with the existing `KudosBackupError.unsupportedVersion` (`KudosBackup.swift:183`, `:380`, `:486`, message at `:3374-3375`). Folder sync uses that same check (`:486`).

This bumps on purpose. The comment at `KudosBackup.swift:616-623` says not to bump, because Android `BackupVersion` only accepts 1...8. Staying on 8 would let an old iOS reader ignore the new keys and drop the HTML entries. Android will hard-fail a version-9 archive. Android parity is out of scope for these lanes. T-681 must not put the bump back.

RM-32: the version-9 build still opens a version-8 backup and a store written by the previous build. The fixture for that is T-681's.

## Lane table

Nine lanes, not re-split. Tests call the production function. This lane adds fixtures only.

| Lane | Size | Risk | Depends | Files | Tests |
| --- | --- | --- | --- | --- | --- |
| T-674 format choice | M | medium | T-675 | `AO3DownloadFormat.swift`, `AO3Client.swift` download entry, Save / `DownloadQueue` / `ReadingQueueService` call sites | `choose` on a menu fixture: EPUB link wins; HTML link when EPUB is absent; no `li.download` writes nothing. Deleting the menu walk fails it. |
| T-675 content guard | S | medium | T-673 | `AO3HTMLDownloadGuard.swift` | `assess` on each `ao3_download_*.html`: three successes pass; 404, login and both maintenance shapes fail; a 200 work-page URL fails. Deleting a check fails that case. |
| T-676 sanitiser and parser | M | medium | T-673 | `AO3HTMLDownloadSanitizer.swift`, `AO3HTMLDownloadParser.swift` | `sanitize` is deterministic and drops script, iframe, `on*`, `url(`, `img`; `chapters` on the one-chapter, multi-chapter and image fixtures. Deleting the allowlist or the chapter walk fails it. `HTMLWorkSanitizer` stays. |
| T-677 store and schema | L | high, two-family | T-674, T-675, T-676 | `Models.swift`, `Storage.swift`, `MyApp.swift:28` | Round-trip the sanitised file and the index; EPUB and HTML side by side; opening a pre-change store still works; a failed open does not `fatalError`. Deleting the new fields' defaults or the HTML path fails it. |
| T-678 HTML reader | L | high | T-677 | new `Features/ReaderHTML/` (WKWebView). Not `ReadiumPublicationLoader` | Host the view on a sanitised fixture: JS flag off, fragment navigation allowed, a remote load cancelled, theme stylesheet applied, progress written to `lastSpineIndex` / `lastScrollFraction` and not `readiumLocator`. |
| T-679 updates | M | medium | T-674, T-677, T-678 | the Save/update caller, annotation remap next to `ReadingAnnotation` | Same `updated_at` does not replace the file; a new integer does, and a highlight whose chapter title moved is rematched or flagged, not shifted. |
| T-680 import | M | medium | T-676, T-677 | the Files import branch beside `HTMLWorkConverter` | An AO3-shaped file becomes `hasHTML`; a missing rating on that path is concealed; a non-AO3 HTML file still becomes an EPUB. |
| T-681 backup, Folder Sync, Preservation | L | high | T-677, T-674 | `KudosBackup.swift`, Folder Sync, Preservation | A v8 backup restores; a v9 round-trips the HTML file; version 10 throws `unsupportedVersion`; Preservation uses the paced chooser and deletes the HTML file with the work. |
| T-682 wording | S | low | the behavior it names | the new Save, reader, import and error strings | A concealed work's new confirmation and VoiceOver label do not include the title. Copy review, not a second writer. |

## Owner decisions

None. The reader, the import split, the version bump and leaving cross-format highlights unmapped are decided above.
