# READ-3: Multi-chapter conversion for HTML and plain text

Branch `claude/android-parity-read-3`, cut from `claude/android-parity-wave2` at 5984b3f4.

## What changed and why

Android built every imported HTML, text and ZIP work as one spine document
(`OEBPS/content.html`, one NCX entry "Content"), so Contents showed one item and
chapter ends and per-chapter progress had nothing to work with. iOS splits these
files into chapters and writes one spine document per chapter. READ-3 ports that.

iOS files followed: `kudos-ao3-reader/Services/HTMLWorkConverter.swift`,
`Services/PlainTextWorkConverter.swift`, `Services/HTMLWorkSanitizer.swift`
(`fragment(of:)`, `fragment(ofAll:)`, `paragraphs(from:)`),
`Services/ImportedDocumentConverter.swift` (`convertArchive`, converter version
history), `Reading/EPUBBuilder.swift`, `Services/UserDocumentImport.swift` and
`Services/WorkReconversion.swift` (how a converted EPUB's metadata reaches the work).

All under `android/app/src/main/java/io/github/cidy02/kudos/works/`:

- `converters/EpubBuilder.kt` — new `Metadata` and `archive(metadata, chapters, modified)`,
  a port of iOS `EPUBBuilder.archive`: `mimetype`, `META-INF/container.xml`,
  `OEBPS/content.opf` (`unique-identifier="bookid"`, `dc:identifier`, title, language
  defaulting to `en`, `dcterms:modified` as UTC without fractions, creator, description,
  source, `calibre:word_count`, `dc:subject`s), `OEBPS/nav.xhtml` (EPUB 3 nav, no NCX),
  `OEBPS/style.css`, then `OEBPS/chapter-N.xhtml` each with its `<h1>` title. Same
  escaping (quotes too) and the same tag-stripped word count. Every entry is stored, as
  iOS's MiniZip writes them. `buildEpub(title, chapters)` now calls `archive`; the
  single-body `buildEpub(title, body)` (PDF, demo works, many tests) is unchanged.
- `converters/HTMLWorkConverter.kt` — `convertHtml(html, fallbackTitle)` returns
  metadata plus chapters, as iOS `convert(html:fallbackTitle:)`. Metadata: iOS's title
  selectors with the " [Archive of Our Own]", " | Archive of Our Own" and " | FanFiction"
  suffixes stripped, author, summary, the AO3 work link found anywhere in the markup,
  `<html lang>` (default `en`), and tag subjects (`dd.tags a, dd a.tag, .tags a.tag`,
  at most 100 characters, case-insensitive dedupe). Chapters, most specific first: AO3
  `#chapters div.chapter` (heading from `h2.heading, h2, h3.title, h3`, else "Chapter N";
  skipped when there is one empty division), fanfiction.net `#storytext, #storycontent`
  named by `#chap_select option[selected]` or the work title, two or more `h1`/`h2`
  headings (siblings up to the next heading), then the whole body named after the work.
  Sanitising keeps Android's allowlist; it now marks notes on a copy, and returns
  nothing when no text survives, as iOS does.
- `converters/PlainTextWorkConverter.kt` — `convertText(text, fallbackTitle)`, a port of
  iOS `convert(text:fallbackTitle:)`: CRLF/CR/form feed normalised to newlines; a line
  that `ChapterHeadingRules.isChapterHeading` accepts (READ-1's port of iOS's rule:
  Chapter + digits / roman numerals / one to twenty spelled out, `Ch.` + digits, Part,
  `12.`/`12)`, `***`, Markdown `#`–`###`; a trailing title needs a separator; prose
  subtitles refused) closes the chapter. Untitled leading text takes the work title,
  later untitled chunks are "Chapter N". Paragraphs are blank-line separated with hard
  wraps joined; author's notes wrapped by the existing `paragraphsWithAuthorNotes`.
  The old in-chapter `<h2>` heading rule is gone.
- `converters/ArchiveWorkConverter.kt` — as iOS `convertArchive`: each readable member is
  converted on its own (by extension: html/htm/xhtml, else text; `.text` and `.markdown`
  now count too), keeps its own chapters and file-name title, and the first member that
  states an author, summary, link or subjects supplies them.
- `converters/ChapterHeadingRules.kt` — comment only.
- `WorkImporter.kt` — iOS imports a converted file through its EPUB path, so the
  converter's metadata reaches the work. For HTML, text and ZIP imports the built EPUB
  is read with `EpubImportMetadata.inspect` and applied fill-only after the calibre
  label block: the page's own title wins over the file name, and author, summary, link,
  language, subjects, word count and "N/N" chapters fill empty fields. A rebuild of
  those formats applies the rebuilt EPUB's metadata fill-only as well.
- `WorkConversionRecord.kt` — `CURRENT_VERSION` 2 → 3, and staleness is now per format:
  `outputVersion(format)` says at which stamp each format's output last changed
  (`pdf` 2, `html`/`plainText`/`zip` 3, unknown formats `CURRENT_VERSION`).

### What the version bump does for existing users

New conversions are stamped 3. For an Android-stamped work converted from HTML, plain
text or ZIP at 1 or 2, `conversionIsStale` turns true: the reader shows its Rebuild
action, Work Details' My Copy sheet stops saying "Up to date", and the rebuild dialog
rebuilds straight away instead of asking. Nothing rebuilds on its own. A rebuild reads
the kept original again, replaces only the EPUB, keeps reading progress and local
fields, and (new) fills empty metadata fields from the rebuilt EPUB. PDFs stamped 2 stay
current (their output did not change); PDFs stamped 1 were already stale. iOS and
unstamped records are never judged, as before. A reading position saved against the old
single `content.html` names a document the rebuilt file no longer has; how far the reader
can recover it (total progression or the start) was not checked on a device.

## Tests

- `works/converters/ImportedDocumentChaptersTest.kt` — mirrors iOS
  `ImportedDocumentConverterTests` (`ao3HTMLDownloadSplitsIntoItsOwnChapters`,
  `ao3HTMLKeepsTheWorkURLSoAO3IdentitySurvivesConversion`, `ao3TagsBecomeSubjects`,
  `archiveSuffixIsStrippedFromABareTitleTag`, `fanfictionNetSaveUsesItsStoryTextAndSelectedChapter`,
  `scriptsAndHandlersAndRemoteImagesAreStripped`, `aPageWithNoProseIsRejectedRatherThanImportedBlank`,
  `plainTextSplitsOnChapterHeadings`, `proseMentioningAChapterNumberIsNotASplitPoint`,
  `wordNumberedChaptersSplitToo`, `plainTextEscapesMarkupCharacters`, `emptyFileIsRejected`,
  `zipOfChapterFilesBecomesOneWorkInNaturalOrder`, `zipWithNothingReadableFails`), plus
  language, heading split, single heading, numbered AO3 chapters, notes, roman numerals /
  Part / `Ch.` / `12.`, the separator rule, form feed, line endings, scene-break and
  Markdown chapters, and archive metadata.
- `works/converters/EpubBuilderArchiveTest.kt` — mirrors iOS `EPUBBuilderTests` (all 11),
  plus no extra field on `mimetype` even for a pre-1980 date, and the timestamp shape.
- `works/ConvertedDocumentImportTest.kt` (Robolectric) — mirrors iOS `UserDocumentImportTests`
  (`htmlImportCreatesAReadableWorkAndReportsItsFormat`, `anImportedWorkGetsAWordCount`,
  `plainTextImportSplitsChaptersAndKeepsItsOriginal`, `aConvertedAO3DownloadKeepsItsAO3Identity`,
  `reimportingTheSameConvertedFileIsTreatedAsADuplicate`), plus a rebuild of a stamp-2 text work.
- `works/WorkConversionRecordTest.kt` — per-format staleness.
- Updated for the new entry names (`chapter-1.xhtml` instead of `content.html`), no other
  change: `HTMLWorkConverterXhtmlTest` (still parses the chapter as strict XML),
  `AuthorNoteMarkupTest`, `TxtPdfAuthorNoteConversionTest`, and `TextDecodingTest`'s
  archive-order test (each member is now its own chapter document).

All test documents are invented. The converter and EPUB tests were also compiled and run
locally against the real sources with the Kotlin compiler (56 passing); Robolectric tests
run only in CI.

## Decisions

- **Archive conversion changed too.** The package lists HTML and text only, but iOS
  defines the ZIP path in terms of those converters, and leaving it would have kept the
  old heading rule and single-document EPUB alive for ZIPs alone. Reverse: restore
  `ArchiveWorkConverter.chapterFrom` and drop `"zip"` from `OUTPUT_CHANGED_AT` (then 2).
- **Per-format staleness.** One global bump would have offered a pointless rebuild for
  every PDF. Reverse: make `isStale` compare with `CURRENT_VERSION` again.
- **Metadata applied fill-only, on import and on rebuild.** iOS applies a rebuilt EPUB's
  metadata with `fillOnly: false`; Android never overwrites a field the work already has,
  so an AO3 refresh or a user edit survives a rebuild. Reverse: pass `fillOnly = false` in
  `rebuildFromOriginal`.
- **Stored entries and a random identifier.** iOS gives each conversion a new UUID and
  date; the old Android builder wrote a fixed `urn:uuid:12345`. Matching iOS, sizes stay
  equal for the same input only because every entry is stored, which the title/author/size
  duplicate check relies on. Entry times come from `modified`, floored at 1980-01-02 so
  Java never adds an extra field to `mimetype`.
- **Kept Android sanitiser details:** `epub:type="note"` on note asides and Jsoup's
  `xhtml` escaping (iOS's `base` escaping would write `&nbsp;`, which is not defined in
  XHTML); iOS's extra `class` allowlist is not ported (sanitiser parity, not chapters).
- **Calibre label block still read for HTML and text** (Android-only), and it wins over
  the page's own metadata.

## Possible iOS issues (not changed)

- `HTMLWorkSanitizer.fragment(ofAll:)` does not mark AO3 note containers, so heading-split
  chapters never get `author-note` asides; Android follows iOS here.
- A `***` line is a chapter heading in plain text, so a scene break starts a new chapter
  named "Chapter N". Android follows iOS.
- `escapeMode(.base)` with XML syntax can emit `&nbsp;` into chapter XHTML.
- `dcterms:modified` is read back as the work's updated date for converted works.

## Not checked here; needs a phone

- Import an AO3 "Download → HTML" multi-chapter file and a long `.txt`: Contents lists
  the chapters, chapter-end and per-chapter progress behave, Read Aloud moves between
  chapter documents.
- An older HTML/text import shows Rebuild, and rebuilding keeps the reading position
  sensible (see above).
- Readium's handling of the nav-only (no NCX) package on device.

## CI

Final run: see the report for the run id and result.
