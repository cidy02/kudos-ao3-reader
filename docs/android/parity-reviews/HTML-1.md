# HTML-1: AO3 HTML download guard, sanitiser, parser and commit decision (iOS T-673, T-675, T-676)

Branch `claude/android-parity-html-1`, cut from `claude/android-parity-wave2` (89216267). Board row
A-065. Not in `PARITY_AUDIT.md`; the spec is iOS `TASKS.md` T-673, T-675 and T-676 and
`docs/android/IOS_DELTA_2026-12-25.md`. iOS truth on `origin/claude/kudos-iphone-redesign-74f213`
(8999ca50): merges b8478ebd (T-673 design note and fixtures, T-676 tokenizer, sanitiser, parser,
commit) and ca4fcaa3 (T-675 content guard). None of those files has changed on iOS since.

Pure logic only, as iOS has it today. Nothing calls it: no download path, schema, store, reader,
import or UI (those follow iOS T-674 and T-677 to T-682). No new dependency: Jsoup was already one.

## What changed

New package `android/app/src/main/java/io/github/cidy02/kudos/works/htmldownload/`, one file per
iOS file, same type and member names:

| Android | iOS (`kudos-ao3-reader/Services/`) |
| --- | --- |
| `AO3HTMLDownloadTokenizer.kt` | `AO3HTMLDownloadTokenizer.swift` |
| `AO3HTMLDownloadSanitizer.kt` | `AO3HTMLDownloadSanitizer.swift` |
| `AO3HTMLDownloadParser.kt` (with `AO3HTMLDownloadRegionScanner` and the region types) | `AO3HTMLDownloadParser.swift` |
| `AO3HTMLDownloadCommit.kt` (decision half) | `AO3HTMLDownloadCommit.swift` |
| `AO3DownloadGuard.kt` | `AO3DownloadGuard.swift` |
| `AO3DownloadURL.kt` | the parts of Foundation `URL`/`URLComponents` those files read |
| `SwiftText.kt` | Swift's `whitespacesAndNewlines`, `Character.isWhitespace` and grapheme `count` |

- **Tokenizer.** The strict byte grammar ported line for line: the doctype, the 64-character name
  cap, 64 attributes, quoted values only, no NUL in a value, the comment rules, raw-text elements
  that must end exactly, void-only self-closing, the forbidden set (`select`, `svg`, `math`,
  `template`, `form`, `frameset`, `frame`, `plaintext`), implied ends, the table/list/ruby/heading
  scope rules, the paragraph-closer rule, depth 64 (72 in the document pass), 262,144 nodes per
  region. `fragment` is the only input the HTML parser ever sees.
- **Tokenizer semantics and Jsoup.** iOS feeds each balanced fragment to SwiftSoup, which is a port
  of Jsoup. Android feeds the same fragment to Jsoup 1.22.2. The tokenizer leaves the HTML5 tree
  builder nothing to reparent, foster or reconstruct, and the output is written by the port's own
  iterative serialiser (sorted attributes, `&amp; &lt; &gt; &quot; &#xa0;` escaping, C0 controls
  dropped), not by either library. iOS's probe `paragraphClosersCoverSwiftSoupInBodyRules` is
  mirrored against Jsoup (`paragraphClosersCoverJsoupInBodyRules`) and passes.
- **Byte parity.** For the five shared fixtures iOS pins (`realDownloadBytesAndIndexesMatchBeforeRebuild`:
  one chapter, multi chapter, no chapters, inline image, WIP 1/?) Android's sanitised file has
  iOS's byte count and SHA-256, and the chapter index (titles and content hashes) is identical,
  from both the sanitised and the raw bytes.
- **Sanitiser.** Region by region (preface, each direct child of `#chapters`, afterword), 16 MiB per
  region, 64 MiB per file; the allowlist, the dropped subtrees, `on*`, `style` and `data-*`
  removed, per-tag attributes, the class and id rules (including the reserved landmark ids and
  the `kudos-missing-image` class only the sanitiser may write), the link policy (fragment,
  http/https with a host, archive routes), `img` replaced by the escaped alt span, the neutral
  `<title>Kudos</title>`, the CSP meta, the fixed document shell.
- **Parser.** The region scanner (three landmarks in order, direct children only, `endnotesN`,
  literal ASCII classes, 65,536 regions), chapter titles (`h2.heading` in `div.meta.group`, or
  the single-chapter `h2.toc-heading`, else "Chapter N"), prose from `div.userstuff` with the
  placeholder spans moved to `missingImageAltTexts`, SHA-256 content hash, `isReadable`, and the
  index JSON.
- **Commit.** `decide` as iOS, plus `prepare`: everything iOS's `commit` does before its first file
  operation (sanitise, decide, digest), returning the sanitised bytes and `CommittedFile`, or the
  rejection with the previous timestamp unchanged.
- **Guard.** Status (418 and non-2xx maintenance, including `nomaintenance.html`), host (https, the
  session host, no userinfo, port 443 only), the exact `/downloads/<id>/<name>.<ext>?updated_at=`
  route on the percent-encoded path, empty body, the HTML arm (64 MiB cap, `text/html`, the full
  XHTML Strict doctype at byte 0, landmarks outside comments and in order, closing `</html>`, the
  preface work link) and the EPUB arm (`application/epub`, ZIP magic, the temp file equal to the
  body, then `EpubImportMetadata.isReadablePackage`, Android's existing port of
  `EPUBDocument.inspectPackage`). Rejection deletes the temp file and returns no timestamp.

## Tests

`android/app/src/test/java/io/github/cidy02/kudos/works/htmldownload/`, plain JUnit (no
Robolectric). Each iOS test is mirrored under its own name; a parameterised iOS test is one
Android test that loops over the same arguments.

- `AO3HTMLDownloadSanitizerTest` (43): every test in `AO3HTMLDownloadSanitizerTests.swift`,
  including `acceptsStoredEditorOutputsInDownloadChapters`, which reads
  `editor-core/test/golden/sanitize.golden.json` in place (about 5,900 stored outputs, `nested-399`
  and `nested-400` refused at depth 64). `rejectsNonDownloadPagesAndPreservesLegacyHTMLWorkSanitizer`
  is `rejectsNonDownloadPages`: Android's community HTML-to-EPUB converter is untouched.
- `AO3HTMLDownloadParserTest` (19): every test in `AO3HTMLDownloadParserTests.swift`, plus
  `encodedIndexMatchesFoundationSortedKeysJSON`.
- `AO3DownloadGuardTest` (79): every test in `AO3DownloadGuardTests.swift`, plus
  `directoryAsTheEPUBTempFileIsRefusedAndKept`.
- `AO3HTMLDownloadCommitTest` (4): the four decision tests of `AO3HTMLDownloadCommitTests.swift`
  (skeleton, empty alt, meaningful alt, unsupported wrapper), checking `prepare`'s bytes where iOS
  reads the installed file.
- `AO3HTMLDownloadHostileInputTest` (12, Android only, from the brief): `javascript:`, `vbscript:`,
  `data:`, entity-spelled and `&colon;` schemes, protocol-relative, backslash and dot-segment paths,
  `file:`/`intent:`/`content:`/`blob:` links in `href` and `cite`; `on*` in any case, `style`,
  `srcset`, `background`, `ping`, `target`, `formaction`; head injections (refresh, a second CSP,
  `base`, `link`, `script`, `style`); iframes, objects, embeds, media, buttons, inputs, textareas;
  forms, SVG, MathML, templates, `noscript`/`style`/`title` with markup inside, which refuse the
  whole download; entity tricks; invalid UTF-8, a BOM, UTF-16 and UTF-7; forged landmark ids;
  unterminated tags and truncated files; the 64 MiB and 16 MiB caps and a 1 MB attribute. Every
  accepted output is reparsed and checked for allowlisted elements and attributes and allowed
  links only.

Fixtures: the 15 `ao3_download_*` files from iOS b8478ebd are copied byte for byte into
`android/app/src/test/resources/ao3/html-download/` (this branch's `KudosTests/Fixtures/` predates
them; copied files verified with `cmp`). `ao3_maintenance.html` is read in place from
`KudosTests/Fixtures/`.

## Decisions

1. **Durable install not ported.** iOS's `AO3HTMLDownloadCommit.commit` installs the file in
   `Works/` (staged rename, rollback copy, a check that the file is not excluded from backup, a
   process lock). That needs the file path, the backup and protection attributes (iOS owner
   decision 3) and the store fields T-677 adds, so it waits for Android's port of T-677. iOS's
   install tests (`replacingDestinationNamedPreviousHTMLInstallsTheNewBytes` to
   `sourceAliasThroughAParentSymlinkCannotRemoveTheInstalledFile`, ten tests) are not mirrored,
   nor the install halves of the first four (the raw source removed after a commit, the installed
   file not excluded from backup).
   Reverse: port `installDurableHTMLFile` beside `prepare` in that lane.
2. **Strict URL parsing.** `AO3DownloadURL` is strict RFC 3986, like `URLComponents(string:)`:
   a link with a character RFC 3986 does not allow (non-ASCII, `"`, `<`, a bad `%` escape, `[`
   outside a host) does not parse, and the sanitiser drops that href (its text stays). iOS's guard
   reads the preface link with `URL(string:)`, which on current iOS percent-encodes such characters
   instead; Android refuses such a preface link (`prefaceMismatch`). AO3's own preface link is
   always clean, and both differences are on the stricter side. Reverse: percent-encode invalid
   characters in `AO3DownloadURL.parse` before validating.
3. **Temp file that is a directory.** iOS's `reject` calls `removeItem`, which removes a directory
   recursively. Android deletes only a regular file and refuses a directory as the EPUB temp file
   (`notEPUB`), leaving it in place (iOS follow-up P2 on T-675). Reverse: `deleteRecursively()`
   in `AO3DownloadGuard.reject`.
4. **EPUB body compared in chunks.** iOS loads the temp file whole to compare it with the body
   (follow-up P2 "holds a second copy of the EPUB in memory"); Android compares 64 KiB at a time.
   Same result.
5. **Index JSON.** Written as Foundation's `JSONEncoder` with `.sortedKeys` writes it (`/` as `\/`,
   non-ASCII raw); a control character in a title is written `\u00xx` in lower-case hex, which I
   believe Foundation does but have not checked. Decoding takes any valid JSON of that shape.
6. **`workID` is a `Long`** (Swift `Int` is 64-bit).

## Not verified

- No Android SDK in this session. The new files and tests were compiled and run locally on a plain
  JVM (Kotlin 2.0.21, Jsoup 1.22.2, JUnit 4) with two stand-ins: `AO3Client.isMaintenancePage`
  (copied) and an approximate `EpubImportMetadata.isReadablePackage`. All 157 tests passed there.
  CI runs them against the real classes.
- Byte parity is proven only where iOS pins bytes (five fixtures) and where tests pin substrings.
  SwiftSoup and Jsoup may still differ on inputs no test covers: `text()` spacing around unusual
  block elements, zero-width and soft-hyphen characters, carriage returns (no fixture has a CR),
  and rare entity edge cases. A difference there changes a content hash, not safety: the output
  is still written by the port's own serialiser from the allowlist.
- Nothing here runs on a phone; there is nothing a person can check until a download path and a
  reader use it (iOS T-674, T-677, T-678).

## iOS notes (for the iOS orchestrator, not changed here)

- None found that need an iOS change. The two iOS follow-ups already filed on T-675 (directory temp
  file, second copy of the EPUB) are handled on Android as decisions 3 and 4.

## CI

- Run 51995345565 (06bf320e, code and tests): the Kokoro v1.0 job (build and all unit tests) passed;
  the main job ran 5,856 tests with one failure, `CoverArtBackupTest`
  (`aCoverEditLeavesTheWorkClockAloneMarksSyncDirtyAndHealsAFarFutureStamp`, "Sync was not marked
  dirty within 5 s"), which is on the flaky list in `docs/android/LESSONS.md` and is outside this
  package. Lint: 0 errors. One Kotlin warning in the new test helper, fixed in the next push.
- **Final run 51999593976 (b559e5c3): pass.** Both jobs green ("Build and unit tests", BUILD
  SUCCESSFUL, every unit test passing; Kokoro v1.0 variant green). Lint 0 errors, no warning in the
  new files. The repository "CI" workflow's Lint & format job (iOS) was cancelled before any step
  on the docs-only push ab50ffe1; this branch changes no iOS file.
