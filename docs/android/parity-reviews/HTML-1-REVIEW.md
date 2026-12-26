# Adversarial review: HTML-1 (A-065, port of iOS T-673, T-675, T-676)

Branch `claude/android-parity-html-1`, head `db8776a9`. Base `89216267`. I reviewed
`git diff 89216267 HEAD` (29 files, +5,946, all new: 7 main files under
`android/app/src/main/java/io/github/cidy02/kudos/works/htmldownload/`, 6 test files, 15 fixtures, the note).
I followed `docs/ADVERSARIAL_REVIEW_TEMPLATE.md` and treated `docs/android/parity-reviews/HTML-1.md` as a claim.
iOS truth: `git diff b8478ebd^1 b8478ebd` (T-673/T-676: tokenizer, sanitiser, parser, commit, tests, fixtures,
`docs/html-library/DESIGN.md`, `docs/html-library/AO3_HTML_DOWNLOAD_FACTS.md`) and `git diff ca4fcaa3^1 ca4fcaa3`
(T-675 guard and tests) on `origin/claude/kudos-iphone-redesign-74f213`. I read every main file side by side with
its Swift original.

I also ran code. With the Kotlin 2.0.21 compiler, Jsoup 1.22.2, kotlinx-serialization 1.7.3 and JUnit 4 from the
local Gradle cache, I compiled the seven main files and the six test files in a scratch directory outside the repo.
Two stand-ins replaced Android-side dependencies: `AO3Client.isMaintenancePage` (the regex copied from
`network/ao3/AO3Client.kt`) and a rough `EpubImportMetadata.isReadablePackage`. **All 157 tests passed**, including
the five pinned byte counts and SHA-256s. I then ran about 110 hostile chapter bodies of my own and a set of size
and pathology probes (below). Nothing contacted AO3 or any website. I changed nothing in the repo.

## Verdict: LAND

I found no P1. I found no sanitiser bypass: nothing in any output I could produce can run script, load a remote
resource, submit a form or leave the slice. The allowlists, the per-tag attributes, the archive routes and the CSP
are identical to iOS's. The tokenizer is a faithful line-for-line port. The guard rejects every non-download
shape I tried. The pinned parity hashes are iOS's own literals, and the test computes its digest independently.

There are three P2s. None can hurt a user today, because nothing calls this package. Two of them are Android-only
memory blow-ups that become reachable once a caller exists (a download, or iOS's planned Files import, which uses
the same sanitiser on any file the user picks). The third is an unproven text-parity risk that matters once
annotation ranges and progress anchors sync between platforms. **P2-1 and P2-2 should be fixed, or capped at the
call site, before the first caller lands (Android's T-674b/T-680 lanes). P2-3 should be settled before T-678.**
I would record that as a condition on the board row rather than hold this merge.

## Findings

### P2-1: one long attribute value can exhaust a 256 MB heap (Android only)

`AO3HTMLDownloadSanitizer.kt:493` (`isAllowedArchivePath`: `components.path.split('/').drop(1)`, then a second
`nonEmptySegments` list) and `:403-408` (`sanitizeRelTokens` through `SwiftText.kt:35`, `splitOnWhitespace`).

- **Mechanism.** Both functions turn one attribute value into a list of `String` objects, one per segment or
  token. On the JVM and ART, each one-character piece costs an object header, an array and a list slot, about
  40 to 60 bytes. Swift's `split` returns `Substring`s and short `String`s inline, so iOS pays much less for the
  same input. The 16 MiB region cap does not bound this, because one attribute can be almost the whole region.
- **Measured (HotSpot, `-Xmx256m`).** One `<a href="/works/a/a/a/…">` of 14 MB (7 million segments), alone in an
  otherwise valid download: `OutOfMemoryError`. The same happens with `rel="a a a …"` of 14 MB. Both pass at
  6 MB. The href case still fails at `-Xmx512m`.
- **Failure scenario.** Once Files import is wired (DESIGN.md: "Files import … calls `AO3HTMLDocument.assess` …
  then the commit check"), someone shares an AO3-shaped `.html` with one such link. Import throws
  `OutOfMemoryError`. That is an `Error`, not a `SanitizeError`, so a caller that catches the sanitiser's errors
  crashes the app. AO3's own downloads cannot carry this, because AO3 caps a chapter at 500,000 characters.
- **Fix.** Walk the segments without materialising them. The function only needs the first non-empty decoded
  segment, a "has a second segment" bit and the dot-segment checks. Do the same for `rel`. Or refuse any
  `href`, `cite` or `rel` value over a few KB before parsing it, which also bounds the work in
  `AO3DownloadURL.parse`. Add a hostile test at about 12 MB under a small heap.

### P2-2: sanitise plus prepare needs about six times the file in heap, and the 64 MiB cap is iOS's number

`AO3HTMLDownloadSanitizer.kt:69-80` and `:135-162` (`sanitize`, `assembleDocument`),
`AO3HTMLDownloadCommit.kt:68-83` (`prepare`), caps `AO3HTMLDownloadSanitizer.kt:28` and
`AO3DownloadGuard.kt:32,158`.

- **Mechanism.** `sanitize` holds the raw bytes and every sanitised region as a `String`. Then
  `joinToString("\n")` builds one more copy, the template concatenation builds another, and `encodeToByteArray`
  builds a byte copy. `prepare` then keeps the raw bytes and the sanitised bytes, reparses them, and keeps every
  chapter's `proseText`. Fan fiction prose with curly quotes is outside Latin-1, so those strings take 2 bytes
  per character. iOS has the same structure, but iOS has no fixed per-app Java-style heap.
- **Measured (HotSpot, ASCII prose).** A 32 MB download passes `prepare` at `-Xmx192m`. A 63 MB download fails at
  256 MB and 384 MB and passes at 512 MB.
- **Measured (curly-quote prose).** A 33 MB download fails at `-Xmx192m` and passes at 256 MB. A 50 MB download
  fails at 256 MB and passes at 384 MB.
- **Failure scenario.** A very long work (AO3's largest are around 30 to 50 MB as HTML), or any import between
  about 30 and 64 MiB, on a phone with a 192 or 256 MB heap: the guard accepts it, then `prepare` throws
  `OutOfMemoryError`. At the call site the guard's copy of the body and the network buffer add to that.
- **Fix.** Stream the regions into one pre-sized `ByteArrayOutputStream` instead of a `List<String>` plus two
  concatenations, and let `decide` drop each chapter's prose after hashing when the caller does not need it.
  Or set an Android cap from `ActivityManager.memoryClass` at the call site, and turn a refusal into the guard's
  `TooLarge`, not a crash. Either way the wiring lane needs a test at the cap.

### P2-3 (PLAUSIBLE): chapter plain text, and so hashes and UTF-16 ranges, may differ from iOS for common inline formatting

`AO3HTMLDownloadParser.kt:191` (`userstuff.text()`), and the titles at `:158` and `:165`.

- **Mechanism.** The canonical chapter text is the library's `Element.text()`. Its spacing depends on each
  library's block-tag table. Jsoup 1.22.2 treats `del`, `ins` and `s` as inline. Measured:
  `<p>x<s>y</s>z</p><p><del>d</del>e<ins>i</ins>f</p>` gives `xyz deif`. I believe SwiftSoup 2.13.5 still uses
  the older Jsoup table, where `ins` and `del` are block, which would give `xyz d e i f`. I could not check
  that: there is no SwiftSoup source here, and I did not go online. Carriage returns are the other open case.
  Jsoup keeps a raw `\r` in both the sanitised file and the prose, so the hash depends on whether SwiftSoup
  normalises CR.
- **Why it matters.** DESIGN.md (lines 85, 107, 113, 123, 127) uses this one string for the content hash, the
  UTF-16 ranges of highlights and the progress anchor, and those sync between iOS and Android. If the strings
  differ, an iOS highlight lands on different characters on Android and the chapter hash never matches. A
  re-download on the other platform then treats every such chapter as changed.
- **Coverage gap.** No fixture has `<br>`, `<del>`, `<ins>`, `<s>`, `<details>`, `<summary>`, `<figure>` or a CR
  inside a chapter. The only `<br>` is in the preface. The note's "Not verified" says "around unusual block
  elements", but strike-through is common on AO3.
- **What would prove it.** Have iOS pin `proseText` and the hash for one chapter that holds each of those
  elements plus a CRLF, and mirror that test here. If the strings differ, normalise both sides by one explicit
  rule (for example, the port's own text walker) instead of either library's `text()`.

### P3-1: the guard's comment-aware search is quadratic in the number of comments (same on iOS)

`AO3DownloadGuard.kt:214-249` (`firstOutsideComment`), called from `:203-206`, `:304-308` and `:315`.

- **Mechanism.** The first step of each loop looks for the needle from `cursor` to the end. When a comment comes
  first, it skips that one comment and searches for the needle again. With K comments before a far needle
  (the afterword marker sits at the end of the file), the cost is about K times the file length. Each call also
  restarts at byte 0.
- **Measured.** A download whose `#chapters` holds 160,000 empty comments (1.1 MB) took 64 s in `assess`;
  40,000 comments took 4 s.
- **Reachability.** Low. AO3's sanitiser removes comments from chapter HTML (no `allow_comments` in the
  vendored `sanitizer_config.rb`). The host check means the body comes from AO3 over HTTPS, and Files import
  does not call this guard (DESIGN.md:47). iOS has the identical algorithm.
- **Fix if wanted.** Do one forward pass that records comment spans, or search for the next `<!--` and the needle
  together and advance past whichever comes first.

### P3-2: the EPUB check writes a second full copy of the file to disk

`AO3DownloadGuard.kt:361`. `EpubImportMetadata.isReadablePackage(body)` without a `cacheDirectory` writes the
whole body to a new `File.createTempFile`, even though `tempFile` already holds the same verified bytes. A large
EPUB on a nearly full disk is then refused as `NotEPUB`, which misreports the cause. Decision 4 avoids a second
copy in memory but adds one on disk. **Fix if wanted:** give `EpubMetadataReader` a `File` overload and pass
`tempFile`.

### P3-3: the package ships in the release APK with no caller

The release build type sets no `isMinifyEnabled` (`android/app/build.gradle.kts:87-98`), so all of
`works/htmldownload/` (seven files, about 2,000 lines) is in the APK, unreachable, until T-674b. It does no harm, and iOS does the
same. Mention it in the note so nobody takes it for live code.

### P3-4: one fixture is an otwarchive file copied whole, with no notice beside it

`android/app/src/test/resources/ao3/html-download/ao3_download_maintenance.html` is otwarchive's
`public/nomaintenance.html` copied whole (FACTS.md:103; its footer at `:136` cites GPL-2.0-or-later).
GPL-2.0-or-later content can be included in this AGPL-3.0 repository, and it is a test resource that does not ship.
The `editor-core/test/golden/generate/upstream/otwarchive/NOTICE.md` pattern is not followed for it, on iOS or here.
**Fix if wanted:** one line in `docs/android/parity-reviews/NOTICES.md`.

## Checked and holds

- **Fixtures.** I compared all 15 with `cmp` against `git show b8478ebd:KudosTests/Fixtures/…`: byte-identical.
  They are invented. The user is `riley`, the works are 900000001 to 900000005, and the authenticity token is
  `fixture-not-a-real-token`. There are no emails, cookies, session values or IPs. The words "cookie" and
  "session" appear only in AO3's own copy and a page title. The editor-core goldens are read in place, not
  copied.
- **Pinned parity.** I diffed the byte counts and SHA-256s in `realDownloadBytesAndIndexesMatchBeforeRebuild`
  mechanically against the iOS test's literals: identical. The digest is computed with a separate
  `MessageDigest`, not the production helper. The index is checked from both the sanitised and the raw bytes.
  The test passes on Jsoup 1.22.2.
- **Allowlist parity.** I diffed `ALLOWED_TAGS`, `DROPPED_SUBTREE_TAGS`, the global and per-tag attributes,
  `ARCHIVE_ROUTE_PREFIXES` and the CSP string against the Swift literals: identical. Tag names come from
  `normalName()` (lower case) and attribute keys are lower-cased, as in Swift.
- **Tokenizer.** The port is line for line, including the `&&`/`||` precedence in the restricted-text check, the
  `param` end quirk, the depth `+8` in the document pass, implied ends, `canOmit` before a start and before an
  end, the ruby, heading, link and item scope rules, and the paragraph-closer rule.
- **Sanitiser bypass hunt (my own probe, all safe).**
  - Every one of these schemes was dropped: `javascript:` spelled with `&#58;`, `&colon;` or `&#58` (no
    semicolon), a hex `j`, `&Tab;`, `&NewLine;` or `&#x09;` inside, a leading NBSP, U+FEFF or U+0085, mixed case,
    percent-encoded; `vbscript:`; `data:` plain and base64; `//host`, `/\host`, `https:\\host`, `https:host`.
  - Dropped archive paths: `/works/%2e%2e`, `/works/%252e%252e`, unknown routes, a bare `/works`.
  - These attributes were dropped: `on*` in any case, `style`, `data-*`, `xlink:href`, `srcset`, `poster`,
    `background`, `formaction`, `ping`, `target`, `download`, `referrerpolicy`.
  - Dropped with their whole subtree: `iframe`/`srcdoc`, `object`/`param`/`embed`, `script`, `style` with
    `@import`, `meta refresh`, `base`, `link`, `button`, `input`, `video`/`source`/`poster`, `audio`,
    `marquee`, `title` in the body.
  - These refuse the whole download: `form`, `svg`, `math`, `template`, `noscript` with markup, `xmp`,
    `textarea` holding markup, `plaintext`, CDATA, processing instructions, an inner doctype, `<!-->`, `--`
    inside a comment, `--!>`, a raw `<` in text, unquoted or valueless attributes, duplicate attributes, a
    self-closing non-void element, an unclosed tag or attribute, nested `<a>`, table foster cases (stray text,
    `p` in `tr`, `tr` without `tbody`), misnested formatting across a block, nested headings, unknown and custom
    elements, `<image>`.
  - Text and attribute values come out escaped. That covers `<script>` in `title` or in `img alt`, `">` in a
    fragment, and mixed quotes. C0 controls and NUL are stripped. A forged or upper-case `kudos-missing-image`
    class is dropped. Reserved ids are dropped. A hostile `lang` cannot reach the document shell: the root `lang`
    is checked byte for byte, and `&` fails.
  - The output contains no raw-text element except the shell's `<title>Kudos</title>`, and no foreign content,
    so a reparse in a WebView (HTML or XHTML) has no mutation-XSS context. Jsoup never sees anything outside the
    strict subset, so Jsoup-versus-SwiftSoup tree-building differences cannot reach the output.
- **Guard.** Each of these maps to the same failure as iOS: status 418 and non-2xx maintenance (both pages);
  https only, the session host, no userinfo (stricter than iOS: any `@`), port 443 or none; the exact
  four-segment encoded path; the raw id; a lower-case extension not percent-encoded; an all-digits
  `updated_at`, with no `+`, sign or overflow; `text/html` with its parameters ignored; the doctype at byte 0;
  landmarks outside comments and in order; `</html>` as the last non-space bytes; and the preface link inside
  live `p.message` before live `div.meta`. `+5`, `-0` and leading zeros are refused. Login, 404,
  unknown-format and maintenance pages, and a file cut after a chapter's `</html>`, are all refused by the
  mirrored tests. An empty-chapter download passes the guard and is refused by `decide`, as on iOS.
  `reject` deletes only a regular file (decision 3), and a symlink is unlinked, not followed.
- **Size and nesting.** Depth 64 is enforced before Jsoup, and 65 is refused. 65,000 tiny chapters sanitise in
  1.7 s. A 15 MiB text node and a 15 MiB `title` attribute each sanitise in about 0.4 s. A fragment `#` plus
  5 million combining marks counts as one grapheme and is dropped, as in Swift.
- **Strict URLs.** iOS's sanitiser uses `URLComponents(string:)`, which I understand to be strict too, so links
  with non-ASCII characters, spaces or `|` are dropped on both platforms. AO3's own template links (tags
  percent-encoded, `*s*`/`*a*` slugs, ASCII download names per FACTS.md:53) all parse. Only the guard's preface
  link (`URL(string:)` on iOS) is stricter on Android, as decision 2 says, and AO3 writes that link clean.
- **Scope.** The diff touches only the new package, its tests, its fixtures and the note. There are no build
  changes, no new dependency and no machine paths.

## Caveats

- **Memory figures.** The P2-1 and P2-2 numbers are from HotSpot with compact strings, not ART. ART also
  compresses ASCII strings, so I expect the same order of magnitude, but the exact thresholds will differ.
- **SwiftSoup.** P2-3 is PLAUSIBLE, not CONFIRMED. It rests on my reading of SwiftSoup's block-tag table, which I
  could not open here.
- **EPUB stand-in.** My test run used a rough `isReadablePackage`. The real one, and `AO3Client`, are exercised
  only by the CI run the note cites, which I did not re-check.
- **Foundation behaviour.** I did not verify Foundation's `JSONEncoder` control-character escaping (the note's
  decision 5) or whether `URLComponents(string:)` encodes invalid characters on current iOS.
- **Not in scope here.** Links with userinfo, such as `https://archiveofourown.org@evil.example/`, survive on
  both platforms, as AO3 allows. How the future reader presents and opens external links (navigation is not
  covered by the CSP) belongs to the wiring lane's review.
