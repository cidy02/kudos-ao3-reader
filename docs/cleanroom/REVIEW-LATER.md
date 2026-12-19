# For another model to review later

The owner asked (2026-12-14) to land this work on one model's best effort and to list what a second model should
review afterwards. Highest risk first. Nothing here has had a second model's review.

## Must check on the Mac first (not compiled anywhere yet)
1. `Features/ReaderReadium/OnnxKokoroTTSService.swift`, the `OnnxKokoroEngine` class (from line ~858): Swift never
   compiled; ONNX handle as `OpaquePointer`, voice style row by token count, G2P asset seeding.
2. `Scripts/fluidaudio-kudos.patch`, patch 8 (exposes FluidAudio's English frontend to the app).
3. `Features/ReaderReadium/KudosKokoroOnnx.c`: needs `<onnxruntime/onnxruntime_c_api.h>` from the OnnxRuntimeKit
   product; ran correctly on Linux against ORT 1.27.1.
4. `Reading/KudosPDFText.m` and `Services/PDFWorkConverter.swift`: Objective-C/Swift bridge to PDFium, never
   compiled (the C layout code is tested on Linux).
5. `Models/AO3WordCounter.swift`: never compiled; Python check matched 1,969 of 1,969 goldens.
6. Project file changes (`pdfium-xcodeproj.patch`, `tts-onnx-xcodeproj.patch`, both applied on this branch): Embed
   Frameworks phase for PDFium.xcframework, header path, sherpa-onnx removed, OnnxRuntimeKit added.

## Behaviour to compare
7. PDF import quality, PDFium vs MuPDF, on the private corpus (`PDFCorpusBenchmarkTests`). converterVersion 11 to
   12 re-converts every imported PDF.
8. Read Aloud on iOS 26: BART G2P Core ML on the 26.x line (guarded by `KokoroOnnxG2PHealth`), and ORT's Core ML
   provider with dynamic shapes (falls back to CPU). Listen to af_heart and a British voice.
9. Old Sherpa packs are deleted on launch and saved speaker numbers map to v1.0 voices: check one upgrade.

## Clean-room and licence questions
10. Editor v2 similarity: runs of 60+ tokens shared with the old port (attribute allowlist table, attribute escaping
    after Sanitize's MIT `clean_element`, INLINE tag list, path merge after Ruby uri's BSD `merge_path`). Judged as
    facts or permissive-sourced; a second opinion is welcome. The analysis is section 6, "Similarity check", of
    `docs/audits/editor-clean-room-record.md` on branch `claude/rd-license-editor` (commit 722c4949e). That file is
    not on this branch, and `editor-process-record.md` has no similarity section.
11. otwarchive citations (`otwarchive-citations-check.md`): densest files `Models/AO3ExtraSearchFilters.swift`,
    `Services/AO3WorkUpdateSearch.swift`, `Models/AO3Markup.swift`. Android was not checked (other lane).
12. Read Aloud data licences (`tts-licences.md`): Kokoro voices, the Misaki lexicon and the BART G2P model are
    accepted as Apache-2.0 from their repositories' licences; none has a file-level statement.
13. `Legal/ThirdPartyNotices.txt` now says AGPL-3.0-only to match LICENSE (it said GPL-3.0).

## Loose ends
14. SWCompression is no longer used by the app but is still a dependency.
15. Older docs (REDESIGN_PLAN.md, docs/reports/*, TASKS.md) still describe MuPDF and sherpa-onnx as history.

## From the adversarial review, round 1 (2026-12-14)
Three fresh-context reviewers checked the branch; their findings were fixed in the commit after 5806d2a75.
These are what was left open on purpose:
16. `KudosTests/AO3WordCounterGoldenTests.swift` finds its fixtures through `#filePath`. That works on a simulator on
    the build Mac but not on a device or on the sandboxed macOS host. Bundling the JSON as test resources would fix it.
17. PDF layout: vertical CJK (tategaki) is not handled; rotated text that is a minority on a page is dropped as page
    furniture; fallback-glyph re-insertion is limited to left-to-right lines; Hangul keeps word spaces by gap.
18. Read Aloud: (the per-sentence energy envelope and diagnostics in `generateChunk` moved to the synthesis queue in
    round 3.) KokoroCastPreflight still treats the ONNX engine as having no scan frontend.
19. `docs/WRITING_EDITOR_ARCHITECTURE.md` still calls editor-core "ports" and names otwarchive functions; it must stay
    byte-identical with the Android branch, so it changes there and here together.

### Round 2 (2026-12-14)
20. Done (round 3): LuxTTS is removed from the build entirely. `Scripts/fetch-fluidaudio.sh` deletes its code and
    data and `Scripts/fluidaudio-kudos.patch` drops every reference (see `tts-licences.md`).
21. Licence texts: KleidiAI's NOTICE (Apache-2.0, built into ONNX Runtime via XNNPACK) could not be fetched; the
    copyright lines of the small Rust crates inside NemoTextProcessing need `cargo tree` for text-processing-rs
    v0.3.0.
22. PDF layout, known limits after round 2: 32-bit float coordinates break lines on pages around 2e9 points wide; PDFium
    orders "ב-1990" as "ב1990-" and Kudos keeps its order; glyphs put back more than 512 characters behind start a new
    line; (wide tab stops inside a line: fixed in rounds 3 and 4, see `PDF_ENGINE_PDFIUM.md`, Columns); a short line of
    single-letter words with no space glyphs can be read as letter-spaced.
23. Editor: a paste just under the 8 × 510,000-byte output cap still takes about 3 s.
24. `android/Scripts/fetch-sherpa-onnx.sh` still names the deleted `build-mupdf.sh` (Android lane).
25. SWCompression and BitByteData are still linked in project.pbxproj though nothing imports them (see item 14).

### Round 3: licence notices (2026-12-16)
26. MPL-2.0 ships in two places: Eigen (header-only, inside the ONNX Runtime static library) and uniffi, uniffi_core
    and uniffi_pipeline (inside KudosMail.xcframework), plus the Swift bindings uniffi's bindgen generates from its
    MPL-2.0 templates (`kudos-ao3-reader/Generated/KudosMail/kudos_mail_core.swift`; the build script only wraps it in
    `#if os(iOS)` and trims trailing whitespace). Best-effort decision on this branch: accepted, because MPL-2.0 is a
    file-level licence and Kudos ships these files unmodified, with the full MPL-2.0 text and pointers to their
    source in `ThirdPartyNotices.txt`. The owner may want a second opinion, including on whether the wrapper and
    whitespace trimming count as modifying the generated file.
27. KudosMail (section 16 of `ThirdPartyNotices.txt`) is generated by `Scripts/generate-mail-notices.py` from
    `cargo tree` for the iOS targets (proc-macro and build-only crates left out). Choices worth checking:
    self_cell is "Apache-2.0 OR GPL-2.0-only" and only its Apache-2.0 side is reproduced; dual-licensed crates have
    every licence file they ship reproduced; imap-proto's copyright line comes from its repository's LICENSE-MIT
    (the package has none); stop-token, pin-project, pin-project-lite, uniffi* and webpki-roots publish no copyright
    line, so the file names authors from Cargo.toml or says none is named.
28. Nothing runs `generate-mail-notices.py --check` yet. Wiring it into `Scripts/check-invariants.sh` or
    `Scripts/verify.sh` would catch a stale KudosMail section after a Cargo.lock change, and a stale copy of the
    editor's THIRD-PARTY-NOTICES.txt (section 17) after editor.js is rebuilt. It needs cargo, so it may belong in
    verify.sh rather than the grep-only invariants script.
29. Readium bundled scripts: the npm package list in the Readium section is the full runtime closure from the fork's
    pnpm-lock.yaml, so it may name packages webpack dropped; the bundles' source maps are not committed, so the exact
    module list was not checked. The Hypothesis client LICENSE and approx-string-match's LICENSE were read from their
    repositories' default branches, not from the exact commit or tag the code came from.
30. OpenDyslexic (CC BY 3.0 + Bitstream Vera): the Bitstream Vera licence text was taken from the DejaVu fonts'
    LICENSE, since the link in the font's name table (opendyslexic.org/legal) was not opened.
31. FreeType credit: the FTL asks for the year of the FreeType version used. The year given (1996-2002, 2006) is the
    copyright line of the FTL text that ships in pdfium.framework; PDFium's pinned FreeType revision could not be
    looked up (pdfium.googlesource.com was not reachable from the cloud machine).
32. `Scripts/check-invariants.sh` runs only from `Scripts/verify.sh` (not the Xcode build, not pre-push) and checks
    only that each Package.resolved identity has an entry; the notices header now says so.

### Round 4 (2026-12-16)
33. AO3 HTML download (merged from the integration branch, not written in this clean-room process):
    `kudos-ao3-reader/Services/AO3HTMLDownloadSanitizer.swift` documents its allowed-tag table as otwarchive's
    sanitizer config minus `img`, and its class-name check as otwarchive's user class sanitizer (both under
    otwarchive's `config/` and `lib/`), and `docs/html-library/AO3_HTML_DOWNLOAD_FACTS.md` lists otwarchive `lib/`,
    helper and model files as read. The ao3-ground-truth skill forbids copying otwarchive's tables and regexes and
    translating `lib/**` logic. Owner decision: rewrite both parts from a behaviour-only description by a writer who
    has not read the Ruby (the tag list can be taken from observed AO3 output), or accept them. Neither file is in
    `otwarchive-citations-check.md` yet. This branch changes neither file.
34. PDF layout (rounds 4 to 9): wide gaps on one baseline are split only on clear evidence, as
    `docs/PDF_ENGINE_PDFIUM.md` (Columns) describes. Known limits of the final rule: (a) tab-stop text is told from
    row-by-row columns by width (the narrow side under 8.5 em, or 4.25 em when every line has three or more pieces);
    (b) lines drawn across the gap in one go (verse with a caesura whose halves are both over 8.5 em, or columns drawn
    row by row) are split only when both facing edges line up like justified columns (within 0.3 em, on two thirds of
    the lines within 4 em), so ragged-right columns drawn row by row stay glued row by row (rare in fiction), and
    justified columns whose window is mostly short paragraph-end lines (dense dialogue) may too; (c) a running head
    or foot is split only as described in `PDF_ENGINE_PDFIUM.md` (top or bottom line in the 12% band, at most three
    pieces, not shaped as a chapter heading, then the outer-band rule or the page-number rule). Known limits: a
    three-piece header set closer than 2.5 em ("Jane Author ⇥ The Lanterns ⇥ 1") keeps its number; a header set
    nearer the body than one of its line steps plus 0.3 em and also closer than 2.5 em (or with a gap under 6 em)
    keeps its number, so one close over a double-spaced body stays glued; a two-piece line with a number at one end
    set apart from the body by extra paragraph space, at the page's top or bottom (or below a block quote's last line
    followed by the body's wider spacing), can count as clear and lose its number to the edge page-number rule; a
    chapter heading "3 ⇥ The Fall" that is not bold and no larger than 1.15 times the body is split like a head when
    the whole line or its title alone is centred, or its title starts past the middle or reaches the far edge (a bold
    heading in the outer margin band is split too), and the app may then drop the "3" as an edge page number; a head
    with its number first and its title on a tab stop left of the middle ("17 ⇥ The Lanterns", the title short of
    centre) keeps its number; a header or footer that stays glued and is set at the body's own line step (a
    LibreOffice document whose default paragraph style is 1.5 or double spaced spaces its header the same way)
    is joined into the body's first or last paragraph ("The Lanterns 1 Mara counted…"), where the app's edge rules
    cannot remove it; the measure is read only on pages with six or more runs and is a percentile of
    run edges, so a page of mostly short or indented runs may misplace it, and on a sparser page a number-first line
    is judged on the wider evidence alone; roman numerals are not read, so a roman-numbered head below the outer band
    stays whole; the right-to-left branch of the chapter-heading shape, the three-piece limit, the 1.5 em floor and
    2.5 em fallback on the close spacing, the near line's size and the 64-run scan limit have no test of their own;
    and a lone line set like a head at a page's top or bottom (a contents entry "Epilogue … 41" alone
    at a page's foot) is split too, and the app then drops its number as an edge page number; (d) a two-word line
    justified by word spacing (Tw) has no second stretched space to tell it from a trailing space before a gutter.
35. PDF paragraphs: `kpp_has_text_in_vertical_band` scans every block for each gap between blocks, so a page with
    thousands of blocks takes seconds (about 4 s on a 16,000-segment test page, the same in every earlier build).
36. KudosMail notices: the Rust standard library entry names its crates and licences in general terms (no rust-src
    was available in the cloud to read each crate's own copyright lines for the toolchain that builds the library).
    Dual-licensed crates that ship no licence file (imap-proto, stop-token) are stated as used under Apache-2.0.
    memchr (Unlicense OR MIT) is stated as used under MIT, with its own copyright line; whether compiler_builtins'
    MIT-only code is linked for iOS, and who holds it, was not checked, so its full licence expression is given
    without named holders.
37. Editor: loading keeps literal `____spacer____` text (escaping it before the cleaner), where AO3's own cleaner
    would delete it; Kudos's `cleaned` string therefore differs from AO3's for such input (README, departure S5). An
    unedited document is still handed back byte for byte (R1), marker included. Round 5 switched R1 off for such text;
    round 6 reverted that, because on a switch from Rich Text to HTML with no edit the app restores the loaded text
    itself (`DraftSession+Handoff.swift`), so the switch there only moved the caret. Round 7 found that Done, Save and
    Post from Rich Text save the core's snapshot instead (`DraftSession+Checkpoints.swift`), where round 5's change
    had escaped the marker. So a stored literal marker reaches AO3 unescaped whenever the text goes out as loaded: an
    unedited document from Rich Text, any text from HTML mode, a marker typed in HTML mode. AO3 then deletes it from
    the writer's text (a marker alone between blank lines leaves a blank paragraph). The fix belongs in the app's AO3
    submit path (escape the `s` of a flanked `spacer` in the posted chapter HTML fields) and needs a Mac build to test.
38. Read Aloud: Core ML `CPUAndGPU` keeps the Kokoro model off the Neural Engine only; Core ML may still fall back to
    the CPU (BNNS), so the iOS 26 BNNS crash path is not ruled out for this model.
39. PDF import (app side, round 9): a running head's page number that the layout splits off but whose ink lies just
    below the paragraph rules' margin band (a LibreOffice header with default 2 cm margins, or `running_heads`
    pages 1 and 2) stays a paragraph of its own, second on the page ("The Lanterns", "1", body…).
    `PDFParagraphRepair.withoutRunningHeadersAndFooters` drops bare numbers only from a page's first and last blocks,
    before it removes repeated heads, so the number survives as a stray paragraph, and `joinBrokenParagraphs` can join
    it to the previous page's paragraph when that ends in a comma. Fix in Swift (run the edge bare-number pass again
    after repeated heads are removed), or mark split-off head numbers in the C layout so the app drops them wherever
    they sit. Needs a Mac build to test.

### Round 10 (2026-12-16)
40. PDF layout, mixed direction: a run of two or more left-to-right words inside a right-to-left line comes out with
    its words in right-to-left order ("Kudos 1140 lantern" for "lantern 1140 Kudos" in a LibreOffice Hebrew
    paragraph), and a full stop after such a word can be set apart ("harbour ."). Characters keep PDFium's order; a
    fix would reorder each left-to-right run inside a right-to-left line by x, and needs test PDFs of both kinds
    (PDFium's order differs between producers). `PDF_ENGINE_PDFIUM.md` now states the limit.
41. PDF paragraphs, line joins: a line ending in letter + hyphen followed by a lowercase letter now loses the hyphen
    (round 10; the Swift test `dehyphenatesWordsBrokenAcrossLines` in `KudosTests/PDFWorkConverterTests.swift`
    expects this and should now pass, which needs the Mac). A compound broken at its own hyphen ("well-" then
    "known") is joined to "wellknown" too; telling the two apart needs a word list. Em and en dashes at a line end,
    and an em dash opening the next line, now join with no space.
42. PDF drop caps: LibreOffice does not enlarge a drop cap in a paragraph shorter than the cap's lines, but still draws
    the gap set after it, which PDFium marks as a space ("T he"); with no first-line indent such a paragraph also
    joins the paragraph above. The round 10 sweep found no other drop-cap errors in LibreOffice output (seeds 1 to
    12, two- and three-line caps).
43. PDF scene breaks: a wide band above a heading (larger than the body, or a centred line) no longer makes a scene
    break; a centred line that is not a heading (an epigraph after a real scene gap) loses its break too.

### Round 11 (2026-12-16)
Fixed in round 11, each with a test: a large first glyph or superscript inside a line no longer splits the line
or stands alone (a drop cap now needs smaller text set beside it); the drop-cap search is capped, so pages that
alternate large and small glyphs no longer take seconds; long lines a few points off centre, and a one-line
paragraph at the first-line indent, are no longer marked centred; kashida strokes in justified Arabic join the
letters on either side instead of splitting words or reading as hyphens; a suspended hyphen ("pre-" then "and
post-storm") and a stammer ("I d-" then "don't") keep their hyphen; scene gaps in books whose paragraphs have no
space between them are found; and a one-line paragraph followed by an indented one is no longer joined to it.
(Round 16 found that a ragged paragraph's first line right after a centred dinkus could still read as centred; fixed
then.)

44. PDF scene breaks: a heading of two centred lines after a wide band still gets a scene break above it, because only
    one-line blocks are flagged centred (item 43 covers one-line headings). A fix would flag a block centred when
    each of its lines is, and needs a test that a centred two-line epigraph after a real scene gap keeps its break.
    Round 13 found the same for a heading of two lines set larger: only a one-line block is flagged larger.
45. PDF drop caps: correcting item 42, round 11 found more drop-cap cases that come out wrong. A cap that is an opening
    quote mark (a large "“" before the large letter), a cap that LibreOffice enlarges as a whole word ("Their"), and
    a text-size quote mark hung left of the cap are each mishandled (the quote or the word's tail lands in the wrong
    place, or the cap joins the paragraph above). Each needs its own test PDF from LibreOffice before a fix.
46. PDF scene breaks: a text dinkus ("~" or "* * *" typed as a centred line) with generous space above and below gets
    an extra scene-break marker next to it, so the reader shows two breaks. Fixed in round 12: a band next to a centred
    line is that line's own space, so the dinkus stands alone.
47. PDF layout, kashida: LibreOffice's PDFs map the kashida stroke to different codes (U+0002, U+0003, and in one
    font "$"). Control codes are dropped and join the letters; a printable code is recognised only by its shape (a
    thin horizontal stroke on the baseline between two right-to-left letters, kpl_is_kashida_stroke). Another
    producer's stroke drawn as a taller glyph, or a real "$" or "_" drawn between two Arabic letters with no space,
    would be read the other way. Tested with LibreOffice and DejaVu Sans only. Round 13 added FreeSans, "#" and "."
    codes, and up to four strokes in a row.
48. PDF paragraphs, indent-only documents: a chat log set with a hanging indent (speaker, then a message whose wrapped
    lines start under its first word) and no space between messages splits a two-line wrap after its first line,
    because that looks like a one-line paragraph followed by an indented one; with any space between messages (the
    usual LibreOffice setting) it stays whole. The speaker's own first line is already a block apart from its wrapped
    lines (unchanged since round 10).

### Round 12 (2026-12-16)
Fixed in round 12, each with a test: a Hebrew hyphen or full stop between letters is no longer dropped as a kashida; a
heading (a bold one-line block, or a centred or larger one) no longer gets a scene break below it in books with no
space between paragraphs, and a single blank line there now counts as a break; a two-line paragraph beside a ragged
drop cap stays whole; "face-" then "to-face" keeps its hyphen, while "col-" then "or" and "pho-" then "to" lose it;
stammers of two or three letters ("th-" then "that") keep theirs; and a long centred line in a book with a wide gutter
is measured inside the text column.

49. PDF paragraphs, indent-only documents: a run of one-line dialogue paragraphs (each a short line at the first-line
    indent, with no space between paragraphs) is joined into one block, because each line starts at the indent and the
    next one is not to its left. An indented block of verse or song lyrics looks the same and must stay one block, so
    a fix needs another signal (a closing quote mark at the line's end, say) and tests for both.
    Round 13 note: lines at the page's paragraph indent edge now count as paragraph starts, not an inset, so such a
    run no longer splits the paragraph after it; the one-line paragraphs within the run can still join one another.
    Fixed in round 15: a line that opens with a quotation mark or dash after one that ends a sentence starts a new
    paragraph (see item 73 for what that costs), with a test. Round 16: that covers a line opening with a curly double
    quotation mark, "„" or an em or horizontal dash after a sentence end; other forms still join (item 79).
50. PDF paragraphs: an indented block quote (every line set in from both margins) with no space around it joins the
    paragraph above or below it. The round 11 build does the same; a fix would compare both margins of the block with
    the text column, and needs a test with a quote that has a first-line indent of its own.
    Partly fixed in round 13: a quote inset on the left now ends where the next line starts left of it and runs at
    least as far right (body text). A short last line of the paragraph below, or a quote set in from the right too
    followed by a short body line, can still join.
51. PDF layout, Arabic: with GNU FreeSerif, PDFium's text map gives a few Arabic letters in a LibreOffice PDF as their
    neighbours (two letters swap places in the output). The round 11 build does the same; it probably comes from the
    font's text map, not from Kudos's ordering. Needs a check with another Arabic font before anything changes.
    Corrected in round 13: the swapped pairs were lam-alef ligatures (one glyph read as two characters with one box),
    which reversing the right-to-left line turned round. Fixed in round 13 for every font.
52. PDF paragraphs, line joins: a broken word whose second half is itself the word "or", "to" or "nor" followed by a
    hyphenated word ("col-" then "or black-and-white") keeps its hyphen and a space, read as a suspended hyphen. No
    rule on these lines alone can tell the two apart; a dictionary check of the joined word would.

### Round 13 (2026-12-16)
Fixed in round 13, each with a test: in books with no space between paragraphs, a page number in the footer no
longer gets a scene break above it, a blank line beside verse, an inset quote or a plain heading no longer counts
as a break (only a blank line between two blocks of body text does), and slightly loose spacing (1.15) is measured
against the page's own line gap; hyphens are dropped again in words such as "mur-" then "mured" and "Bar-" then
"bara", while compounds such as "mother-" then "in-law" keep theirs; an inset block quote stays whole
and keeps the scene break below it; a short last line beside a drop cap stays with its paragraph; two stacked
initials keep both letters; lam-alef ligatures read in the right order; kashida stretches drawn as two strokes, or
mapped to "#" or ".", join the word; and a stretched word's closing space that PDFium reads in the middle of the
word (LibreOffice with FreeSans) no longer splits it; body text after a quote inset on the left starts a new
paragraph, while a centred stanza or a right-set block whose later line is longer stays one block; and in books with
no space between paragraphs a blank line after a line of dialogue is a break, and a ragged first line that happens to
sit mid-page no longer splits from its paragraph (40 generated LibreOffice books: 65 paragraphs cut, 72 before).

53. PDF layout, Hebrew and Arabic marks: points and vowel marks (niqqud, tashkeel) that PDFium gives boxes of their
    own can come out after the wrong letter, or split from it, when the right-to-left line is reversed. Needs test
    PDFs with pointed Hebrew and vowelled Arabic in several fonts before a fix.
54. PDF paragraphs, line joins: the compound rule keeps a line-end hyphen when the next line's first word is itself
    hyphenated and its first part has four letters or more or is a common short word ("in", "the", "to" and so on).
    When that part has two or three letters and is no such word, the hyphen is lost: "devil-" then "may-care" reads
    "devilmay-care". Telling that from "moth-" then "er-in-law" needs a dictionary.
55. PDF paragraphs, line joins: a stammer is a fragment of two or three letters with no vowel ("th-", "wh-"). One with
    a vowel ("Wha-" then "what") loses its hyphen and joins the word.
56. PDF paragraphs, indent-only documents: a blank line counts as a scene break only between two blocks of body text
    (lines nearly as wide as the column, starting at its left edge). A long line of verse set flush left could pass
    for body text, and a blank line beside it would then still count.
57. PDF layout, stray spaces: a drawn space whose middle lies outside the two characters read either side of it, while
    those touch, is dropped. The check that the two touch is defensive: no test or sample needs it.
58. PDF paragraphs, line gap: a tight boundary is judged against the line gap of the block above, or of the block
    below when the one above has a single line. No test needs the second choice.
59. PDF paragraphs: in a block set flush right (an epigraph's attribution, an address), a line shorter than the one
    above it starts right of it and reads as a first-line indent, so the block splits there. The round 12 build does
    the same. A fix would notice that the lines share a right edge and not a left one, and needs a test.
60. PDF layout, one-line paragraphs: a line at the indent opens a new paragraph after a one-liner when it ends no more
    than 6 em short of the line after it (2.5 em in round 13's first draft). The value came from a sweep of generated
    LibreOffice books (it splits a few more one-liners correctly); no test needs it, and a long word in ragged text can
    still leave more.
61. PDF paragraphs, blank-line breaks: a short block that starts at the page's paragraph indent edge counts as body
    text, so a stanza or a heading set at exactly that indent, with a blank line beside it, would still count as a
    break.
62. PDF layout, drop caps: an initial that is a whole word ("Float", or a quote mark and a word) set three lines tall
    in a hand-made PDF is joined to the first line, and the second line then starts a new block. LibreOffice's own
    word drop caps come out whole. The round 12 build does the same; needs a look at how wide an initial may be.

### Round 14 (2026-12-16)
Fixed in round 14, each with a test: at 1.5 and double line spacing the page's paragraph indent edge is found again,
so no paragraph's first line is cut off, and a last word wrapped under an indented first line stays with it; a quote
set in on both sides by just the paragraph indent stays whole, apart from the paragraph after it, with no scene break
beside it, while a run of short dialogue lines at that indent is not read as such a quote; brackets and guillemets in
right-to-left lines read in their own order; an ellipsis between right-to-left letters is no longer dropped as a
kashida stroke; Syriac, Thaana, NKo, Samaritan, Mandaic and the supplementary right-to-left blocks count as
right-to-left; text drawn with a negative font size under a half-turned matrix reads upright; accented capitals and
figures work as drop caps; a hyphen before a capital or a figure, and "nine-" then "teenth", keep their hyphen; and a
line of many leading spaces no longer slows the drop-cap check (40 generated LibreOffice books: 409 errors, 477
before; 64 paragraphs cut, 65 before).

63. PDF layout, quotes set in by the indent: the rules for a quote whose lines start where the paragraphs' first lines
    do assume it is set in on both sides and the page is justified. A quote set in on the left only, or one on a
    ragged page, can still merge with the next paragraph or be cut ("qq" documents in the round 14 repros: 4 of 13
    still wrong), a one-line quote with a blank paragraph either side reads as one line between two scene breaks, and a
    ragged one-line paragraph that nearly fills its line, followed by an indented one, looks the same as the end of a
    left-only inset quote followed by unindented body text, so they stay one block. The numbers (3 em, a quarter of
    the inset measure, an em past the inset's edge) came from sweeps of generated books.
64. PDF paragraphs, line joins: "ab-" then "sent-minded" and "grand-" then "mother-in-law" lose their hyphen
    ("absent-minded" is right, "grandmother-in-law" is not); "nineteenth-" then "century" and "grandmother-" then
    "in-law" join as in item 41. All need a word list.
65. PDF layout, mixed direction: a right-to-left phrase inside a left-to-right line comes out in visual order (the
    mirror of item 40), and a line such as "Kudos ליד" can come out reversed. A bracket pair inside a left-to-right
    line around right-to-left text ("(طيور)") keeps the mirrored glyphs PDFium gives; mirroring is done only in
    right-to-left lines.
66. PDF layout, letter spacing: a single letter-spaced word inside a normally spaced line is not detected and reads as
    separate letters.
67. PDF drop caps: with FreeSerif, LibreOffice draws an accented drop cap (Á) as the capital and a separate accent
    glyph that also maps to "Á", so the first word keeps a duplicate letter (6 of 40 accented-cap documents in the
    round 14 repros; Liberation Serif is fine).
68. PDF layout, Arabic with FreeSans: Arabic punctuation set in LibreOffice's FreeSans can split the word next to it
    (seen in a round 14 reviewer's repros); not looked into. A round 16 reviewer saw more such splits with FreeSans than
    with the other fonts tried.
69. PDF layout: a Hebrew prefix letter joined to a year by a hyphen ("ב-1990") still comes out "ב1990-" (item 22).

### Round 15 (2026-12-16)
Fixed in round 15, each with a test: a drop cap after leading spaces is found again; right-to-left brackets go by a vote
of the page's lines, so a page whose writer maps glyphs back keeps them as written; a scene break between two one-line
paragraphs uses the page's usual line gap; a one-line paragraph that fills its line, a long line wrapping inside a block
set in on the left only, and a run of dialogue lines after narration each split where they should; a word in capitals
broken across lines joins without its hyphen; a number alone under a one-line paragraph stays apart; text in a Type 3
font whose matrix mirrors it, set at a negative size, reads in order; and a stroke glyph read as two characters is
dropped as a kashida (40 generated LibreOffice books: 223 errors, 409 before; 64 paragraphs cut, as before).

70. PDF layout, right-to-left brackets: a line that mixes runs or has a lone bracket keeps its codes, so in
    LibreOffice's PDFs "(abc)" and "(good morning)" inside Hebrew still read mirrored, "3 < 5" now reads "3 > 5" on a
    page that votes for drawn glyphs (round 14 had it right), brackets around digits or an ellipsis gain spaces
    ("( 123 )"), and "()" alone reads ")(". A writer that maps glyphs back once for the whole document leaves no way to
    tell; a fix needs the glyph's direction from the font. Round 16: a parenthesis opened on one line and closed on the
    next is now paired over the run of lines and reads right; "3 < 5" still reads "3 > 5" on such a page.
71. PDF layout, scripts (reviewers' notes, not looked into): Hebrew drop caps; the list of capitals with a mark above
    used for drop caps has wrong entries; punctuation in the newer right-to-left scripts (Syriac, Thaana, NKo and the
    rest) is not classed.
72. PDF paragraphs, line joins: a word in capitals broken at its own hyphen ("ANGLO-" then "SAXON", "NON-" then
    "ENGLISH") now loses the hyphen, as "UNBELIEV-" then "ABLE" should. Needs a word list.
73. PDF paragraphs, dialogue: a quote set in by the indent whose wrapped line ends a sentence just before a line opening
    with a quotation mark or dash gains a paragraph break there.
74. PDF layout, quotes set in on the left only on a ragged page (item 63): one generated book (seed 32) has 14 errors,
    against 10 in round 13; the quote's middle and last lines can still be cut off.
75. PDF layout, first-line indent edge: the edge is found only for indents of 0.9 to 6 em, so a one-inch indent at 10 to
    12 point text (6 to 7 em) is not found. Round 16: the scan also needs the indented line's paragraph to go on at the
    margin a normal line gap below, so a page of one-line paragraphs, or one where most paragraphs fit on one line,
    shows no edge at all (item 78).
76. PDF layout and paragraphs, dialogue: two rules now split a one-line paragraph from what follows, the layout rule for
    a one-line paragraph that runs past the inset's edge and the paragraph rule for a sentence end before a speech. The
    generated LibreOffice dialogue books pass without the layout rule but not without the paragraph rule; the layout
    rule is kept because it also splits a paragraph that opens without a quotation mark (dialogue_turns, page 3). A
    one-line paragraph that ends less than an em past the inset's edge is not covered by it.

### Round 16 (2026-12-17)
Fixed in round 16, each with a test: a parenthesis that opens on one right-to-left line and closes on the next reads
right; a word in capitals such as "DID." under a one-line paragraph is no longer taken for a Roman numeral; a one-line
paragraph near the margin no longer glues to the indented paragraph after it, and one that runs past a left inset's
edge splits from the next; a shouted stammer ("NO-" then "NOT") and an abbreviation in a compound ("DNA-" then "based")
keep their hyphen; C1 control codes read as the Windows-1252 quotes, dashes and ellipsis they stand for; no space is
invented beside an ellipsis drawn left to right next to a Hebrew word; a dinkus before a ragged paragraph no longer
pulls the paragraph's first line out as centred; a blank-line scene break in a document with no space between
paragraphs is measured against the line step, so it is found in fonts with a tall line gap (FreeSerif); and the drop-cap
scan and a single mirrored Type 3 glyph were fixed (generated LibreOffice books, 40 seeds: 254 merged paragraphs, 259
before; 7 scene breaks missed, 17 before; no new error of any kind in three sweeps). Round 17 found that these changes
did bring new errors that those sweeps did not cover: brackets paired between lines far apart or with a list marker's
lone bracket, "ב-1990" read as "ב 1990-", words in a line set in capitals keeping their hyphen ("WIN-" then "ter", "PA-"
then "PA'S"), and blank lines set smaller or tighter than the text missed as scene breaks. All are fixed in round 17.

77. PDF layout, line pitch: a quote set single-spaced inside a document set at 1.5 or double spacing gives the page a
    line pitch of its own (the smallest well-populated spacing is taken as the line pitch), so the body's 1.5 spacing
    reads as a paragraph gap and its paragraphs are cut into single lines (round 17: 20 paragraphs cut on one generated
    page; the same in rounds 15 and 16).
78. PDF layout, first-line indent edge (item 75): the edge comes only from an indented line followed, a normal line gap
    below, by a line at the margin. A page made mostly of one-line paragraphs (dialogue) shows none, and the rules that
    depend on the edge (one-line paragraphs, quotes set in by the indent, dialogue) are then off for that page.
79. PDF paragraphs, dialogue (item 49): a line that ends a speech with a dash inside the quote ("—”"), speech in
    straight or single quotation marks, and an en dash used as the speech mark are not read as dialogue, so such
    one-line paragraphs can still join.
80. PDF layout, fallback glyphs: an emoji drawn as several code points (a flag, a skin tone, a family joined with
    zero-width joiners) is put back into its line by its first code point only; the rest are not placed with it.
81. PDF layout, right-to-left running heads: the running-head and page-number rules were written for left-to-right
    pages; a round 16 reviewer reported a right-to-left running head handled wrongly. Not reproduced or looked into.
82. PDF layout, direction: a left-to-right line holding a few Hebrew letters can come out with its words in reverse
    order (reproduced in round 17). The line is still marked left to right; the order is the one PDFium hands back.
83. PDF layout, columns: a round 16 reviewer reported very narrow columns (a few words a line) and text written row by
    row across columns read wrongly. Not looked into.
84. PDF layout, Type 3 fonts: a font matrix that mirrors the glyphs at a positive size is handled only for a single
    glyph (round 16); a run of such text breaks into one letter per line (reproduced in round 17).
85. PDF layout, inset lines: a run of short indented lines that are not dialogue (a list, an address) stays one block,
    its lines joined with line breaks, as before round 14. The last line on a page cannot see the line after it, so
    the rules that look one or two lines ahead keep it with its block.
86. PDF paragraphs, dialogue: a blank line after a one-line speech, followed by a flush one-line paragraph that is not
    body text, is not read as a scene break; and in some generated FreeSerif books (seeds 21 and 22) two speeches in a
    row still join.
87. PDF paragraphs, minor: a line opening "— she" after a speech is joined back to it. (The second half of this item,
    the -1 that kpp_block_line_gap used for a block of one line, was fixed in round 17: a block with overlapping line
    boxes now gives its negative gap.)

### Round 17 (2026-12-17)
Fixed in round 17, each with a test: the round 16 regressions named above (bracket runs now need right-to-left lines set
one under another in one column, at most 2.5 type sizes apart, starting on a line whose last bracket opens after its
first word; the gap between two runs of a word is the widest stretch no glyph covers; a stammer in capitals needs a
two-letter fragment and a next word one or two letters longer; an abbreviation in a compound needs two to five capitals
not after another word in capitals; in a book with no space between paragraphs, a blank line between two of them is a
scene break when it adds three quarters of a line's height to the line gap); and an ellipsis written as U+0085 between
two right-to-left letters is kept, not dropped as a kashida. The blank-line sweeps of the round 17 reviewer (21
generated books in seven settings) missed 5 scene breaks, 45 in round 16, with no false ones; three sweeps of 40
generated books each and the earlier merge and split checks show no change from round 16, and the LibreOffice check and
the sanitizer run over 1161 files pass; a Hebrew book with many brackets reads 18 of 30 bracketed paragraphs right (16
in round 15, 12 in round 16). (Round 18 found three of these round 17 rules too strict, see Round 18: the bracket rule
missed nested brackets and lines that close one bracket and open another, so brackets in ordinary Hebrew prose read
right in 168 of 212 paragraphs, 211 in round 16; the stammer rule dropped the hyphen from shouts such as "NO-" then
"NO!"; and the scene-break rule found breaks in runs of paragraphs set apart by space.) 88. PDF paragraphs, stammers in
capitals: a word in capitals broken after a syllable that its rest repeats ("FRESH CO-" then "CONUT", "PA-" then "PA'S",
"MUR-" then "MUR", "BAR-" then "BARA", "BA-" then "BAN") keeps its hyphen, because it cannot be told from a shouted
stammer ("NO-" then "NO!") by spelling. Round 17 dropped the hyphen from such words and lost it from shouts; round 18
went back to keeping it.
89. PDF layout, right-to-left lines: the characters measured as having no direction include combining marks, IPA,
    Latin Extended Additional (Vietnamese) and the letters of Thai, Devanagari and other scripts not named in the
    engine notes, so such a word inside a right-to-left line is measured as punctuation would be. Not tested.
90. PDF layout, brackets: a parenthesis that opens in a right-to-left line's first word and closes on the next line, one
    split by a page or column break, or one spanning more than four lines is not paired across lines, so it can read
    mirrored. Nested brackets ("(… [x] …"), brackets of two kinds that cross ("[… «…] …»") and a line that closes one
    bracket and opens another (")… (…") are paired since round 18 (the first and the last with tests); one Hebrew
    paragraph of 212 in the round 18 reviewer's set still reads mirrored, as in round 16.
91. PDF layout, Roman numerals: "MIX.", "LIV.", "DC.", "CD." and "XL." are numerals written the standard way, so such a
    word alone under a one-line paragraph still stays apart as a page number or heading.
92. PDF layout, centred lines: a centred subtitle that starts at the paragraph indent edge still joins the paragraph
    below it on some ragged pages (fewer than in round 15).
93. PDF paragraphs, trade-offs from rounds 14 to 16: a letter set in on the left only, justified in Liberation Serif,
    can split at a line that starts at the indent edge, and a stanza whose last line is long can split from it.
94. PDF paragraphs, scene breaks: a blank line set smaller or more tightly than the text is still missed now and then
    (5 times in the round 17 sweeps, against 45 in round 16).

### Round 18 (2026-12-17)
Fixed in round 18, each with a test: the round 17 regressions named above (bracket runs count brackets per kind, so
nested and crossing brackets pair, and may run through a line that closes one bracket and opens another, with lines up
to 3.5 type sizes apart, as at 250% spacing; a shouted stammer keeps its hyphen again, item 88; an abbreviation in a
compound may have up to six capitals and only loses its hyphen after two words in capitals, so "FBI DNA-" then "based"
keeps it; a paragraph's line gap is the median of its lines' gaps, the page's usual gap where that is wider, so one
large word at exact spacing makes no scene break; and in a run of paragraphs set apart by space after each, inside a
book with none, a boundary needs a whole blank line to be a scene break). Brackets in the round 18 reviewer's Hebrew
prose read right in 211 of 212 paragraphs (168 in round 17, 211 in round 16); false scene breaks in the other round 18
reviewer's books fell from 148 to 87 with no new ones, and the missed ones did not change. The round 17 sweeps, the
merge and split checks, the right-to-left and bracket comparisons and the LibreOffice check show no change from round
17 apart from these, and the sanitizer runs over the round 17 files and the round 18 reviewers' 443 PDFs pass.

95. PDF layout, right-to-left lines: letter-spaced (tracked) Hebrew or Arabic comes apart into single letters, because
    PDFium reports the spacing it adds inside a right-to-left run as real text, not as generated. Not fixed.
96. PDF layout, tracked headings: a short heading set with wide letter spacing and drawn with no space glyph ("THE
    END", "Act II") reads letter by letter in LibreOffice's PDFs. Not fixed.
97. PDF layout, right-to-left lines: a right-to-left line that opens with two Latin words is cut after them. Not fixed.
98. PDF layout, Arabic with FreeSans: the root of item 68 is that LibreOffice draws FreeSans's missing Arabic
    punctuation from a fallback font after the line, so it lands at the line's end; Thaana and N'Ko text comes out
    scrambled. Not fixed.
99. PDF layout, brackets and lists: a right-aligned list whose markers end in a bracket ("1)") votes the page the wrong
    way, so the brackets in its items read mirrored (0 of 108 such paragraphs right in the round 18 reviewer's set, the
    same in rounds 16 and 17).
100. PDF layout, control codes: a backspace (U+0008) dropped from inside a left-to-right word leaves a space there.
101. PDF paragraphs, headings: a bold one-line heading set at body size with no space above can be joined to the end of
     the paragraph above it (also in rounds 16 and 17).
102. PDF paragraphs, attributions: a right-aligned attribution line ("— Mara") can be joined to the paragraph after it
     (also in rounds 16 and 17).
103. PDF paragraphs, scene breaks: a page number in Roman numerals in the footer can get a false scene break above it
     (also in rounds 16 and 17).
104. PDF paragraphs, dialogue: a one-line speech followed by a one-line paragraph of narration can be joined into one
     paragraph (also in rounds 16 and 17; see item 49).
105. PDF paragraphs, hyphens: "mtDNA-" then "based" reads "mtDNAbased" (a lowercase letter before the capitals), and
     "x-" then "ray" loses its hyphen (also in round 16).
106. PDF paragraphs, columns: a two-column page set ragged keeps stray line breaks inside paragraphs, because short
     lines are measured against the whole page's width, not the column's.
107. PDF paragraphs, scene breaks: the 87 false scene breaks left in the round 18 reviewer's books are at 200% line
     spacing (Caladea, Liberation Serif) and come from the line pitch problem of item 77; round 16 had them too.

### Round 19 (2026-12-17)
Fixed in round 19, each with a test: the round 18 regressions the two reviewers found. In a book with no space between
paragraphs, a scene of one paragraph keeps both its breaks (only three or more boundaries in a row with the same gap
count as a spaced passage, and such a run goes on across a page turn); a paragraph whose last lines are set smaller is
measured against the space above its last line, so the band below it still counts as a blank line; and a word in
capitals broken after two words in capitals loses its hyphen when one of them has a single letter or an apostrophe ("IT
WAS A COLD WIN-", "THE KEEPER'S WIN-"). A right-to-left bracket run no longer reaches across the space between two
paragraphs, at single or wide spacing (its lines must be set at one step), and a first line that opens with a bracket
can start a run again (only the last bracket it leaves open must come after its first word). Against round 17, the
round 19 reviewers' books show no new missed or false scene breaks, 32 fewer false ones and 7 fewer missed ones, and
their right-to-left
paragraphs read right in 786 of 1344 (752 in round 18, 265 in round 17), with none that round 17 read right read wrong.
The round 17 sweeps, the merge and split checks, the right-to-left and bracket comparisons and the LibreOffice check
show no change from round 18 apart from these, and the sanitizer runs pass.

108. PDF layout, right-to-left lines: a bracket run can still pair a line with the first line of the next paragraph when
     no extra space sets the two paragraphs apart and the step stays the same (a run whose first line settles nothing
     and the paragraph after it opens with a closer), so both lines read mirrored. Not fixed.
109. PDF layout, right-to-left lines: a parenthesis that runs over more than four lines is never paired, and a line with
     more than 16 brackets of one kind left open is not counted, so such lines read as given on a page that votes for
     drawn glyphs. Not fixed.
110. PDF paragraphs, hyphens: "MARA'S WIN-" then "dow" keeps its hyphen ("WIN-dow"), because only one of the two words
     before is in capitals. Not fixed.
111. PDF paragraphs, scene breaks: in a book with no space between paragraphs, a paragraph whose last line alone is set
     smaller (a one-line tail in smaller type) can lose the scene break below it, because the boundary is measured
     against the page's line gap; round 17 missed these too. Not fixed.

### Outside review: GPT Astra (2026-12-18)
GPT Astra reviewed `15010da4d..0a41a7ac2` (verdict HOLD, 19 findings) and every finding was fixed in round 20, each
with a test where one could be written: paste no longer turns a lone line reading "short", "long" or "br" into
formatting; the PDFium fetch script deletes only its own work folder inside `PDFIUM_WORK_DIR`; the FluidAudio fetch
script stamps its checkout and the IPA build and `verify.sh` refuse a checkout made by an older recipe; an iPhone on
iOS 27 that gave up on the Core ML engine gets the ONNX engine, its download and its voices, and Settings and playback
share one engine choice; the note about the removed old voice pack shows whenever that pack was removed; a half-copied
Int8 pack no longer counts as installed, so it can be downloaded again; the legacy-folder test uses literal folder
names; out-of-memory failures in the PDF paragraph builder fail the import instead of shifting or dropping pages;
Polish, Greek and Cyrillic words broken with a hyphen join again (generated Unicode tables); the scene-break run scan
stops at three; a failed final allocation no longer leaks pages; the PDF metadata page is read without laying out the
whole document a second time, and OCR stops between pages when an import is cancelled; the editor's loss counters use
objects with no prototype; the voice pack script checks its output against the pinned digest and size;
`editor-core/NOTICE`, `review-rounds-record.md` and the voices row of `tts-licences.md` now say what happened; and the
pinned ONNX Runtime build is recorded in `tts-licences.md`. Left open:

112. ONNX Runtime from Microsoft: the plan is to move iOS (and Android) to a Microsoft-published 1.32.0 build. No
     1.32.0 release of `microsoft/onnxruntime-swift-package-manager` was found on 2026-12-18; the newest seen there was
     1.24.2, older than the pinned 1.27.1 (a page copy, since GitHub could not be opened live from the cloud machine).
     ONNX Runtime 1.32.0 itself is out (PyPI, NuGet, Maven). Until Microsoft publishes it, the choices are to wait, to
     use Microsoft's CocoaPods `onnxruntime-c` pod if it carries 1.32.0 (not checked), or to build Microsoft's `v1.32.0`
     tag ourselves and host the xcframework with our own checksum. The move touches `project.pbxproj` (package
     reference and product), `Package.resolved`, `KudosKokoroOnnx.c` (header include and `OrtGetApiBase`, Core ML
     options), the CPU retry in `OnnxKokoroTTSService.swift`, and the notices, which must be worked out again from the
     new tag. Not done; the pin was left as it is on purpose.
113. Shared voice pack: the iOS pack (`kokoro-onnx-v1_0-1`, root `kokoro-onnx-v1_0`, no manifest, 119,019,524 bytes)
     cannot serve the Android app as it is (root `kokoro-v1_0-onnx-en`, a format-1 manifest, 77,898,299 bytes). The
     smallest shared release would be one versioned root folder with a manifest, a single copy of the weights and
     voices, a token map checked against both apps, both lexicons, and each platform's G2P files, with both apps
     changed together. Not done; the release was left as it is on purpose.
114. Kokoro voices: which speakers each of the 28 voices was made from is not published, so speaker provenance is
     unverified (see the voices row of `tts-licences.md`).
115. The round 20 Swift changes (Read Aloud engine choice, pack completeness check, PDF bridge errors, first-page lines,
     cancellation) were syntax-checked only; Swift cannot be compiled on the cloud machine. They need a Mac build and
     the unit tests before the branch lands.
116. Existing checkouts: a `Packages/FluidAudio` fetched before round 20 has no stamp, so the next `verify.sh` or IPA
     build stops with a message to run `Scripts/fetch-fluidaudio.sh --force` once.
117. The round 20 PDF fixer kept to the PDF reading rules by its own report, but its full read list was not saved.

### Outside review: Gemini Carbon (2026-12-19)
Gemini Carbon reviewed `15010da4d..4735dc64c` (verdict HOLD: 1 P1, 8 P2). It found no GPL, AGPL or LGPL code compiled,
linked, fetched or bundled, judged the MPL-2.0 handling of Eigen and uniffi sound, and confirmed 18 of the 19 round 20
fixes. Fixed in round 21, each with a test that fails without it where one could be written: memory running out
anywhere in `KudosPDFLayout.c` (fonts, body metrics, the line pitch estimate, page loading) now fails the document in
every entry point instead of leaving an empty page for OCR to fill, and the allocation sweep test now fails every
allocation in both PDF files (round 20's fix covered only the paragraph builder); surrogate pairs are stepped over in
one place in `kpl_read_chars` (the fixer showed that no stray U+FFFD could appear, because a joined pair can reach
none of the early exits, and kept the change as hardening; its new test passes with or without it); the ONNX glue
refuses a model whose audio output is not float32, when the model loads and again on each run, and checks the sample
count before copying (new `Tests/kokoro-onnx`, run on Linux against Microsoft's ONNX Runtime 1.27.1 release); the
ONNX engine reads the speed for every chunk, as the Core ML engine does, so a rate change reaches the next sentence;
the port, media, variant and escape tables in `addressable.ts` and `sanitize.ts` have no prototype, so names such as
"constructor" are unknown (the fixer found this changed no output through the public functions: a latent bug); the
pronunciation editor converts respellings with an installed ONNX pack on a device that reads with the ONNX engine,
instead of asking for the Core ML pack; section 17 of `ThirdPartyNotices.txt` names the current editor bundle, and
`Scripts/check-invariants.sh` now runs `generate-mail-notices.py --check-editor` (no cargo needed), so a rebuilt
`editor.js` can no longer leave it stale (item 28's editor half; the KudosMail half still needs cargo); and round 1's
comment-only edit to `AO3WordCounter.swift` is now in `README.md` and `review-rounds-record.md`. Left open:

118. ONNX Runtime from Microsoft (Carbon's finding 2, item 112): Carbon agrees the pinned third-party build is
     acceptable to land, being pinned by commit and checksum. Its migration plan, for the owner to choose, since it
     touches Android and the published app: (A) if Microsoft publishes a 1.32.0 tag of
     `microsoft/onnxruntime-swift-package-manager`, pin it exactly (product `onnxruntime`); (B) otherwise add a
     `Scripts/fetch-onnxruntime.sh` that downloads Microsoft's official `onnxruntime-c` iOS xcframework, checks its
     SHA-256, and serves it to Xcode as a local package; (C) or put both apps on the newest version Microsoft
     publishes for both. In every case `KudosKokoroOnnx.c` should accept both `<onnxruntime/onnxruntime_c_api.h>` and
     `<onnxruntime_c_api.h>`, `Tests/kokoro-onnx` should run against the new version, and the component list in
     `tts-licences.md` and the ONNX Runtime notices in `ThirdPartyNotices.txt` must be worked out again from that tag's
     `cmake/deps.txt`. Not done; the pin was left as it is on purpose.
119. Shared voice pack (Carbon confirms item 113): the model, the 28 voices and the token table are the same on both
     platforms; the folder name, the manifest, the lexicon (iOS `us_lexicon_cache.json`, Android Misaki's
     `us_gold`/`us_silver`) and the G2P model (Core ML on iOS, ONNX on Android) differ. Carbon's shared design: one
     layout `kokoro-v1_0-onnx-en/` with `manifest.json`, one lexicon (after a check of Misaki's `us_gold`/`us_silver`
     for eSpeak-derived entries), and either the ONNX mini-BART G2P on both platforms or a small per-platform G2P
     companion download. Not done; it needs a new published release and both apps changed together.
120. Eigen's source: the MPL-2.0 offer in `ThirdPartyNotices.txt` points at `github.com/eigen-mirror/eigen`, which
     Carbon reports is deprecated. Mirroring the exact Eigen source ONNX Runtime builds (commit 1d8b82b0 with ORT's
     `cmake/patches/eigen`) as a tarball in a Kudos-controlled release would keep the offer working. Needs a release
     upload, so it is the owner's step.
121. The Int8 model file is checked for completeness after install, not hashed again (the zip is hashed on download):
     a model replaced on disk later is not caught by a digest, though the ONNX glue now refuses one whose output type
     is wrong. Carbon's note; not changed.
122. `Tests/kokoro-onnx/run.sh` needs a Linux ONNX Runtime release and the `onnx` Python package, so it is not part of
     `verify.sh`; it was run on the cloud machine with Microsoft's 1.27.1 Linux release.
123. The round 21 Swift changes (live speed, the respelling frontend and `KokoroRespellingSource`, the bridge's
     memory errors) were syntax-checked only; they need the Mac build and unit tests.
124. A PDF page that PDFium itself cannot load could not be produced from a test PDF (PDFium falls back to a Letter page
     for broken page boxes), so the rule that such a page keeps its own empty slot is tested with a hand-built page.
