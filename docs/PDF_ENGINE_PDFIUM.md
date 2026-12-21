# PDF engine: PDFium

Kudos reads PDF text through PDFium (BSD-3-Clause and Apache-2.0), using the prebuilt binaries from
[pdfium-binaries](https://github.com/bblanchon/pdfium-binaries) tag `chromium/8206` (PDFium 161.0.8206.0).
It replaced MuPDF (AGPL-3.0) in December 2026 so that Kudos has no copyleft PDF dependency.

## Getting the binaries

`Scripts/fetch-pdfium.sh` downloads the iOS device, iOS simulator (arm64 and x86_64) and macOS builds, checks each
sha256 against the pinned values in the script, and assembles `Vendor/PDFium.xcframework` (dynamic frameworks) plus
`Vendor/PDFium/include` (headers) and `Vendor/PDFium/licenses`. `Vendor/` is gitignored; never commit it.
To move to a new PDFium build, change the tag and every checksum in the script together.

## What is Kudos's own code

PDFium only gives characters with their font, size, weight, angle and position. Everything above that is Kudos's
own clean-room code, written from `docs/cleanroom/specs/pdf-pdfium-spec.md` without reading MuPDF:

- `Reading/KudosPDFLayout.c`: characters to lines (baselines, gaps, reading order, rotation and crop handling).
- `Reading/KudosPDFParagraphs.c`: lines to paragraph blocks, scene breaks, centred headings, verse and hyphen joins.
- `Reading/KudosPDFText.m` / `KudosPDFText.h`: the Objective-C bridge the Swift converter calls.

`Services/PDFParagraphRepair.swift` still joins paragraphs split across pages, as before. A repeated edge
block comes off whole, including one of several lines. A repeated line is dropped on its own when the rest of
that block does not repeat; a line that remains after that peel and itself repeats is dropped too.

## Scripts, direction and odd glyphs

How `KudosPDFLayout.c` treats text that is not plain left-to-right Latin:

- **Characters above U+FFFF** (emoji, mathematical letters) come from PDFium as two indices holding UTF-16
  surrogate halves at one origin: high then low, or low then high inside right-to-left text, where PDFium reverses
  the run unit by unit. Either order is joined into one character (low then high only at one origin); a lone half
  becomes U+FFFD. Reading moves past both halves of a joined pair whatever becomes of the character, so a glyph dropped
  or made up beside it (a kashida stroke, a control character, a space PDFium makes up) never leaves a half behind. A
  character above U+FFFF is never taken for a kashida stroke, whatever its glyph's shape.
- **Control characters and kashida.** C0 controls other than tab, line feed and carriage return, and DEL, are dropped as
  they are read; none belong in a book's text. A C1 control (U+0080 to U+009F) is read as the Windows-1252 character
  with that code, since a font whose text map was written from that code page gives curly quotes, dashes and the
  ellipsis there (U+0093 reads as "“", U+0085 as "…"); the five codes Windows-1252 leaves unused are dropped. A control
  character PDFium marks as a hyphen (its U+0002 for a hyphen ending a line) becomes "-". A kashida (the stroke a
  justified Arabic line draws inside a word to stretch it) comes through as whatever the embedded font's text map says:
  PDFium has reported LibreOffice's as U+0002, U+0003, U+0004, "$", "#" and ".". A control character, or any glyph whose
  ink is a thin stroke lying on the baseline between two right-to-left letters, is dropped: its bottom from 0.05 em
  below the baseline to 0.08 em above it, at most 0.15 em tall, 0.05 to 4 em wide and at least twice as wide as tall, on
  a baseline within 0.3 em of the letter before it. A long stretch may be drawn as up to four such strokes in a row,
  which count as between the same two letters. No real character of that shape stands there: a hyphen or dash stands
  higher, a serif face's about 0.2 em up, so a Hebrew word's "-" is kept; an underscore stands lower, and a full stop is
  about as tall as it is wide. An ellipsis is never taken for one: U+2024 to U+2026 are kept, and so is a run of full
  stops at one origin (PDFium gives an ellipsis glyph as three full stops there). A stroke glyph that PDFium reads as
  two other characters at one origin ("~~") is still a stroke. The letter read before the stroke takes in its width, so
  the word is not split where the stretch stood. LibreOffice writes a stretched word in pieces, and PDFium can read the
  word's closing space between them; a drawn space whose middle lies outside the two characters read either side of it,
  while those two touch, is dropped for that reason (the word's real end still shows as a gap).
- **Fallback-font glyphs.** Word processors draw a glyph the main font lacks (an emoji, a dingbat) after the rest of its
  line, back in a gap left for it. A character on the open line's baseline whose box falls inside the line and fits a
  gap there without covering a neighbouring glyph is put into the line at its place, as long as that place is within the
  last 512 characters of the line (real lines are far shorter; the bound keeps a page with tens of thousands of such
  glyphs on one baseline linear). Anything else that moves backwards still starts a new line, as before, so overprinted
  copies are not glued. A glyph that stands for several code points (an emoji sequence: a flag, a skin tone, a family)
  is not handled as one: only its first code point is put in at its place (see REVIEW-LATER).
- **Columns.** Text that moves backwards on one baseline starts a new line. A gap of more than 2.5 em between two
  letters on one baseline (measured from the last letter, so a space glyph drawn at the end of the left text, as Word
  draws one, changes nothing; also a gap over 3 em where PDFium hints a line break) starts a new line only when it is
  a column gutter, and where the evidence is unclear the line is kept whole (a whole line is never lost; a split one
  can be). Whitespace glyphs the PDF drew in the gap keep the line whole when they fill most of it, when there are
  several or one is a tab, or when one stands inside the gap away from both ends. A single space glyph against an end
  of the gap is ambiguous: a line's trailing space before a gutter, or a word space stretched by word spacing (Tw),
  which PDFium reports at its natural width (about 3 pt), so the stretch looks empty. It keeps the line whole when
  another drawn space on the same line (up to 256 characters either way) is followed by a gap as wide (within half an
  em or a tenth of the gap), as Tw widens every space of a line alike. Otherwise the page's runs decide: text drawn
  in stream order on one baseline, a run ending at another baseline or at an empty gap over 2.5 em (the same space
  rules), so two columns drawn row by row give two runs per row; runs drawn one after another on one baseline also
  keep their joint extent. Looking at the runs on the baselines within 4 em above and below:
  - one of them runs across the gap (the lines of one paragraph): no gutter;
  - lines that have text on both sides of the gap, where all of that text on one side is narrower than 8.5 em (4.25 em
    when every such line is cut in three or more pieces): a block set on tab stops ("JOHN:" then the speech, a
    contents list without leaders, verse with a short caesura), no gutter;
  - lines that have text on both sides of the gap drawn in one go (verse with a caesura whose halves are both wider
    than 8.5 em, or columns drawn row by row): a gutter only where both edges facing the gap line up as justified
    columns do, within 0.3 em, on at least two of these lines (the gap's own included) and two thirds of them.
    Ragged-right columns drawn row by row look exactly like such verse and are kept whole;
  - otherwise a gutter when one of them starts or ends where the text after the gap starts or ends (a line below may
    start up to 3 em further in, for an indented first line): two columns, drawn column by column or row by row.

  A text run inside the gap on a neighbouring line counts with the text before the gap, since the gap's own line may
  end short (a paragraph's last line) while the text after it starts at its column's edge.

  A running head or foot has no such evidence, and the body next to it may run across its gap. The gap is split as
  one when the line is the page's top or bottom line, lies in the top or bottom 12% of the page, is cut in at most
  three pieces, the gap is at least 3.5 em wide (a footnote's number or a section number stands closer to its text),
  the tab-stop rule above does not hold (a contents list's first and last entries), and the line does not have a
  chapter heading's shape: a page number first (at the left in a left-to-right line), then a title that starts
  before the middle of the text measure and ends more than 1.5 em short of its far edge, with neither the title nor
  the whole line centred on the measure (within 2 em), as "3 ⇥ The Fall". A running head with its number first has
  its title at the far edge or centred ("17 ⇥ THE LANTERNS"); one with its number last may stop at any tab stop
  ("The Lanterns ⇥ 7" with the 7 short of the right margin). The measure is the 10th percentile of where the page's
  runs start and the 90th of where they end, read only on pages with at least six runs; where it is unknown, a line
  with its number first is split only on the first evidence below or on the 2.5 em and 6 em evidence of the second.
  Then either
  - the line lies in the outer margin band the paragraph rules use for page chrome (top 6.5%, bottom 8%,
    `KPL_TOP_MARGIN_BAND`/`KPL_BOTTOM_MARGIN_BAND`, shared through `KudosPDFLayout.h`), its baseline is at least
    2.5 em from any other line's, and the gap is at least 6 em wide; or
  - one whole side of the gap is a page number of 1 to 4 digits with dashes or dots around it ("CHAPTER ONE", then
    "17"; "18", then "THE LANTERNS"), neither character next to the gap is bold or set larger than 1.15 times the
    larger of the page's body size (the size that covers the middle of its text, by width) and the size of the body
    line next to it, and either its baseline is at least 2.5 em from the body's and the gap at least 6 em, or the line
    is cut in at most two pieces and its baseline stands from the body's by at least the body's own line step there
    plus 0.3 em, and by at least 1.5 em (a word processor's default header, about 1.75 em above the body). The line
    step is read next to the line: from the nearest line on the body's side to the next line further in that overlaps
    it horizontally (looking at most 64 runs on), so a block quote or a second column on other baselines elsewhere
    on the page does not change it; where no such line is found, 2.5 em is needed.

  Roman numerals are not read ("vi" may be a word). So the margin page-number rules can drop the number and repeated
  heads can be recognised, while a body line at the page's edge at the body's own spacing (a justified line drawn a word
  at a time, a line under or over the body, a footnote) keeps its words together; `REVIEW-LATER.md` item 34 lists the
  cases the rule gets wrong. The rules were written and tested on left-to-right pages; a running head on a right-to-left
  page may not be recognised (see REVIEW-LATER). In right-to-left lines the gap is measured only between two
  right-to-left letters, because at a change of direction the next character in logical order is not the visual
  neighbour. At most 256 runs (those on the gap's own baseline included) are read per gap; a gap with more around it
  keeps its line whole.
- **Drop caps.** An outsized initial (one or two glyphs with a letter or a figure, at least 1.8 times the text size) set
  beside the opening lines of a paragraph is joined to the start of the topmost line that starts just right of it and
  whose baseline lies between the initial's capital top (taken as 0.7 of its size above its baseline, or 0.85 for a
  capital with a mark above it, É or Ä, which a word processor sizes to fit the mark so the letter stands lower; plus
  0.3 of the line's size) and its baseline, whether it was drawn before or after them, so the last line of the paragraph
  above is never taken. While lines are built, an initial with text beside it stands alone on its line: it is never
  inserted into, or continued by, the text beside it. Text beside it means a character at least 1.8 times smaller whose
  baseline lies within the initial's capital height, at least about a line (0.9 of its size) above the initial's
  baseline, starting within 2.5 of its sizes right of the initial, with nothing on its baseline to its left over the
  initial (so it starts a line there). A large chapter number before its title, a word after a small superscript, or a
  large word inside a paragraph has none, and stays in its line. That look reads the whole page, so it is made at most
  64 times a page; a line's leading spaces are skipped once, not for each glyph, so a line of spaces stays fast, and the
  initial is the first glyph after them, so spaces drawn before it do not hide it. A word space follows it when
  whitespace stood between them before lines were trimmed (a space glyph or PDFium's space hint, as after a one-letter
  word such as "I" or "A"), or when the gap from the initial's advance is wider than half an em; otherwise it joins with
  no space. That line keeps its own box, baseline and sizes, so the paragraph is not split at its indent and is not
  flagged larger or as a heading. A line that holds a joined initial always starts a paragraph. Lines beside the initial
  are measured from their own left edge, and lines below it from the initial's, for the first-line indent; a line beside
  it counts the initial's left edge as its own for the centred test, so a short last line beside it does not read as
  centred, and a line counts as beside the block that holds the initial when it ends right of the initial's left edge,
  so that short line also stays in the paragraph. An initial already joined to a line is not joined again, so two
  stacked initials (a large "O" above a large "N") each keep their letter. Left-to-right text only. A word processor
  that does not enlarge the initial (LibreOffice leaves it at text size when the paragraph is shorter than the initial's
  lines) still draws the gap set after it, which reads as a word space ("T he").
- **Right-to-left text** (Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic, their presentation forms and the
  right-to-left blocks of the supplementary planes) arrives in logical order with x decreasing. A line may run leftward
  once it holds such a letter, or when the next letter of a strong direction ahead (up to PDFium's next line break) is
  one, so a line that opens with a dash, digits or a Latin word is not split there. Characters keep the order PDFium
  gives them, which for right-to-left text is logical order; a run of two or more left-to-right words inside a
  right-to-left line is the exception and comes out with its words in right-to-left order ("Kudos 1140 lantern" for
  "lantern 1140 Kudos"), and a full stop after such a word can be set apart by a space (see REVIEW-LATER). Inside a run
  of one direction gaps are measured between neighbouring glyphs; where a word changes direction (a Hebrew prefix letter
  on a year, digits inside an Arabic word, a Hebrew word between Latin letters) the gap is measured between the two
  runs' extents, the distance a reader sees, so no space is invented there; where a third run's glyph is drawn between
  the two (the hyphen in "ב-1990", which PDFium hands back after the digits), the gap is the widest stretch between them
  that no glyph covers (a word longer than 64 characters is not looked into: the whole distance between the two runs
  counts). The same holds where a run of characters of no direction meets a run of letters, because a writer can draw
  "..." left to right beside a Hebrew word. Those are the characters that are neither digits nor letters of the scripts
  named here or of Latin (to Latin Extended-B), Greek, Cyrillic, Armenian, Hangul, Chinese or Japanese: punctuation and
  symbols, but also combining marks, IPA, Latin Extended Additional (Vietnamese) and the letters of scripts such as Thai
  or Devanagari (see REVIEW-LATER). Spaces are never part of such a run. Digits, Arabic-Indic digits included, count as
  left to right. A line is marked right-to-left when it has more right-to-left than left-to-right letters, and a
  right-to-left paragraph's first-line indent is looked for at the right edge. One glyph that stands for several
  characters (an Arabic lam-alef) gives each of them the same box and baseline, and PDFium hands them back in reverse; a
  run of such characters that holds a right-to-left letter is turned back to reading order ("لا", not "ال"). Brackets
  and guillemets in a right-to-left line come back either as meant (most writers map the drawn glyph back) or as the
  glyph drawn, which a right-to-left run mirrors (LibreOffice: "(" opening a word reads as ")"). A line shows which when
  its brackets pair up only as given or only once each is swapped for its pair, and the page goes by its right-to-left
  lines' votes. Brackets are paired over a run of up to four right-to-left lines set one under another in the same
  column (each overlapping the one above and at most 3.5 type sizes below it, so 250% line spacing still counts), so a
  parenthesis opened on one line and closed on the next votes, and is swapped, as one pair. The run ends on the first
  line that settles it; a line between may close brackets and open others (")… (…"). A run only counts when its first
  line does not settle on its own, closes no bracket it did not open (counted per kind, so "(… [x] …" leaves its
  parenthesis open and "[… «…] …»" still pairs), and leaves brackets open, the last of them after its first word, so a
  list marker's lone bracket ("1)" or "(א") is not paired with a bracket on a later line; and only when its lines are
  set at one step (the widest step in the run at most a tenth and half a point wider than the narrowest, counting the
  steps to the lines just above and below it that would join it), so a run does not reach across the space between two
  paragraphs. On a page that votes for drawn glyphs, a line whose brackets pair up only once swapped is swapped whole,
  so "(הים)" reads as written; with no vote, or a tie, every bracket keeps its code. A line that mixes runs (a bracket
  beside a Latin word or a number can be drawn in a left-to-right run) or has a bracket left unpaired in its run ("1)",
  "3 < 5") keeps its codes, so such a line can still read mirrored (see REVIEW-LATER). Points and vowel marks with boxes
  of their own are not handled (see REVIEW-LATER).
- **Chinese and Japanese** (Han, kana, Bopomofo, CJK punctuation, fullwidth and halfwidth forms) never get a space
  between two such characters, inside a line or where wrapped lines join. Hangul is deliberately not in that set:
  Korean spaces its words, and its gaps are measured like any other script's.
- **Word gaps** are measured between the glyphs' advances (PDFium's loose boxes), not their ink, so narrow or round
  glyphs do not look like separate words. A letter-spaced line only takes a space where the gap is wider than its
  letter spacing, even where PDFium hints a space between every letter. A line is letter-spaced when the median gap
  between its letters is clearly above zero (six or more gaps), or, for a short heading ("THE END", "Act II"), when
  two to five gaps are all clearly positive and equal, as tracking makes them.
- **Joining wrapped lines.** Lines of one paragraph join with a space, except: a line ending in a letter and a hyphen,
  followed by a line starting with a lowercase letter, loses the hyphen and joins with nothing (so a compound broken at
  its own hyphen, "well-" then "known", also becomes one word; see REVIEW-LATER), unless the next line starts with the
  word "and", "or", "nor" or "to" followed by a hyphenated word (a suspended hyphen, "pre-" then "and post-storm", which
  keeps the hyphen and a space; "col-" then "or", "pho-" then "to" lose it), or the next line's first word is itself
  hyphenated and its first part has four letters or more or is a common short word ("a", "and", "at", "by", "do", "for",
  "go", "in", "it", "me", "of", "on", "or", "the", "to", "up"): a compound broken at its own hyphen ("face-" then
  "to-face", "mother-" then "in-law", "forget-" then "me-not"), which keeps the hyphen and joins with nothing; "moth-"
  then "er-in-law" and "dou-" then "ble-edged" lose it. Or the hyphen follows a fragment at a word's start that the next
  line's word starts with, of one letter or of two or three letters with no vowel (a, e, i, o, u, y): a stammer, "I d-"
  then "don't", "th-" then "that", which keeps the hyphen and joins with nothing (in capitals on both sides the fragment
  may hold a vowel, since a shout is spelled out letter by letter: "NO-" then "NOT" or "NO!", "WHA-" then "WHAT?", "AN-"
  then "ANGRY"; a word in capitals broken after a syllable that its rest repeats, "CO-" then "CONUT", "PA-" then "PA'S",
  "MUR-" then "MUR", keeps its hyphen too, see REVIEW-LATER); "mur-" then "mured", "Bar-" then "bara" and "co-" then
  "coon" lose it. A hyphen after a letter, followed by a line starting with a capital or a figure, keeps the hyphen and
  joins with nothing ("non-" then "English", "COVID-" then "19", "W-" then "What", "Mac-" then "Donald"), unless the
  line ends in a word in capitals (two capitals or more before the hyphen) and the next starts with two capitals: a word
  set in capitals and broken, which loses the hyphen ("UNBELIEV-" then "ABLE"; "LIGHT-" then "HOUSE" and "ANGLO-" then
  "SAXON" lose it too, see REVIEW-LATER); a word of two to six capitals followed by a lowercase word ("DNA-" then
  "based", "FBI DNA-" then "based", "UNESCO-" then "listed") keeps its hyphen and joins with nothing, since it is an
  abbreviation in a compound, unless the two words before it are also in capitals, with three capitals or more between
  them (a line set in capitals, "THE COLDEST WIN-", "IT WAS A COLD WIN-" or "THE KEEPER'S WIN-" then "ter", loses it; a
  one-letter word counts, and an apostrophe between letters is part of its word), and "teen" and "teenth" never count as
  a compound's own word ("nine-" then "teenth-century" reads "nineteenth-century"); a line ending in an em or en dash
  after a letter, or a line starting with an em dash that runs straight into the next word after a line ending in a
  letter, joins with nothing; Chinese and Japanese join with nothing. A short line whose next line's first word would
  have fitted on it keeps its line break (verse, letters), unless it ends in a letter and a hyphen.
  "Letter", "lowercase" and "capital" in these rules are Unicode's (general category L, Ll, and Lu or Lt), read from
  tables that `Tests/pdf-layout/gen_unicode_tables.py` generates from Python's `unicodedata` into a marked section of
  `KudosPDFParagraphs.c` (`make test` checks that the section matches), so Polish, Greek and Cyrillic words break and
  join as English ones do: "ma-" then "ły" reads "mały", "га-" then "вань" reads "гавань", "ŻÓŁ-" then "TY" reads
  "ŻÓŁTY", "ΕΙΣΟ-" then "ΔΟΣ" reads "ΕΙΣΟΔΟΣ". A stammer's fragment is matched through Unicode's one-letter lowercase
  ("Ł-" then "ładnie", "Н-" then "нет" keep the hyphen); no capital outside basic Latin lowers to a basic Latin letter
  there (the Kelvin sign is left out), and the vowel test for two- and three-letter fragments and the English word
  lists stay basic Latin, so English text joins exactly as before.
- **Scene breaks.** A drawn rule across the text, a centred line of spaces at a page edge, or an empty band clearly
  taller than the document's usual paragraph gap (at least 2.2 times its median and two line heights) becomes a scene
  break. In a document whose paragraphs mostly follow one another with no space between (three or more such boundaries,
  and more of them than all other gaps), the usual gap counts as none. A boundary counts as one with no space when its
  gap is at most the usual line gap inside the block above (the median of its lines' gaps, so one large word does not
  set it; or below, when the block above has one line; between two one-line blocks, the median line gap of the page's
  blocks of two lines or more) plus a point, and at least two points, so loose spacing such as 1.15 is no obstacle. In
  such a document a band wider than the line gap above it (the block's own; the page's usual one when that is wider and
  the block's last line is set at body size; or, when its last line is set smaller, the space above that line when that
  is narrower) by at least three quarters of a line's height, one blank line even when that line is set smaller or more
  tightly than the text, is a break only between two blocks of body text (lines at the text column's left edge, one of
  them at least 0.85 of the page's measure wide, or a short paragraph that starts where the page's paragraphs start
  their first line, between half an em and six ems in, and goes on, if at all, at the left edge or there: a line of
  dialogue or a run of them, but not two or more lines all at that indent that end within the indent of the right edge
  and each but the last past three quarters of that inset measure, a quote set in by the indent on both sides, unless
  they are lines of dialogue as below); beside verse, an inset poem or quote, a short heading or a page number it takes
  two line heights, as elsewhere. Where it is one of three or more boundaries in a row with about the same gap (within
  15% and a point; a run goes on across a page turn when the paragraph between crosses it), as in a run of paragraphs
  set apart by space after each in a book that otherwise has none, the band must also be at least nine tenths of a
  line's height plus the line gap, a whole blank line. Two in a row are the breaks around a scene of one paragraph and
  need no more. A page number within 15% of the page's height from its foot, with no text below it and a line's height
  of space above it, is page chrome like one in the bottom band, and gets no scene break above it. A band next to a
  heading (a one-line block set larger than the body, a centred line, or a single bold line of at most 80 characters),
  above it or below it, is the heading's own space and does not (a centred line of spaces at a page edge still does); so
  a centred text dinkus ("~", "* * *") with space around it is the break itself and gets no second marker. A one-line
  block counts as centred when both margins are over a tenth of the page and differ by at most 8% of the page width if
  the line is shorter than 0.6 of the measure; a longer line is measured inside the text column (the left and right
  edges of the page's lines at least 0.85 of the measure wide), where its two margins may differ by at most 2% of the
  page width, so a book with a wide gutter is no obstacle; unless it starts within a point of where one of the page's
  indented paragraphs starts its first line (a one-line paragraph after a first-line indent stands roughly mid-page too,
  and must not read as centred). While lines are built, a line that looks centred but starts at the page's paragraph
  indent edge and goes on at the text's left, right after a centred line that does not start there (a dinkus, "* * *",
  then a ragged paragraph's first line), counts as uncentred, so it stays with its paragraph. Only one-line blocks are
  flagged centred, so a heading of two centred lines still gets a scene break above it after a wide band (see
  REVIEW-LATER).
- **One-line paragraphs between indented ones.** A first-line indent is measured from the block's lines below its first,
  so a block that so far holds one indented line cannot show the next paragraph's indent. When the next line starts at
  that same indent, the line after it starts at least 0.9 em to its left (and no more than 0.35 of the page) no farther
  down than the line spacing, the one line ends at least two em short of them, and the next line ends no more than 6 em
  short of the line after it (a shorter one is the last line of an inset block), the next line opens a new paragraph
  (left-to-right text, and never beside a drop cap, whose lines start right of the initial). A chat log set with a
  hanging indent and no space between messages looks the same and is split there (see REVIEW-LATER). A line at the
  text's left edge wholly left of a one-line block that opens at the paragraph indent edge is that paragraph's second
  line, not text set beside it, when the first line ends within the second line's own width of the right edge (a last
  word that did not fit, "fog?"). A number alone there ("12", "II", "3.", "4)") is a page number, a heading or a list's
  mark and stays apart; "I." and a year ending a sentence ("1952.") count as words. A Roman numeral counts only when it
  is written the standard way (it reads back the same when its value is written out again), so "XIV" is one and a word
  in capitals such as "DID." or "MILD" is not; a word that is also a numeral written the standard way ("MIX.", "LIV.",
  "DC.", "CD.", "XL.") still counts as one (see REVIEW-LATER).
- **Dialogue.** Two lines that both start at the page's first-line indent, where the first ends a sentence (".", "!",
  "?" or "…" before any closing quotation marks) and the second opens a speech (an opening quotation mark, "„", or an em
  or horizontal dash), are two paragraphs: a line of dialogue after narration or after another line of dialogue. Layout
  keeps such lines in one block, as it keeps a quote set in by the indent, so the paragraph step splits them. Left to
  right only. A quote's wrapped line that ends a sentence just before an opening quotation mark gains a paragraph break
  there (see REVIEW-LATER). In layout, a one-line paragraph at the indent that runs past the inset's right edge ends its
  block when the next line, from the indent and also past that edge, is followed by a line at the text's left edge (that
  paragraph's second line), so a run of dialogue after it starts a new block; when the line after that starts at the
  indent again, the lines are kept as a block set in on the left only.
- **Block quotes.** While lines are built into blocks, a change between a centred line and an uncentred one ends the
  block only when the two lines do not share an edge (the left one, or the right one when both run right to left, within
  half an em), so a short last line of an inset quote, which looks centred, stays in its quote. A block of two lines or
  more whose lines all start at one left edge (within half an em) ends where the next line starts at least 0.9 em left
  of that edge and runs at least as far right (within half an em): body text after a quote inset on the left. Left to
  right only, not beside a drop cap or other text standing left of the block (a word set large that is not joined as
  an initial), and not when both lines look centred (a centred stanza's longer line).
- **First-line indent edge.** Each page's paragraph indent edge is the left edge seen most often (within a point) on a
  left-to-right line followed, a normal line gap below, by a line at the page's leftmost edge 0.9 to 6 em to its left. A
  normal gap is one within the page's paragraph break ratio, or 1.6 sizes if that is less, so 1.5 and double line
  spacing count. Lines that start there are paragraph starts, not an inset: the out-of-inset rule above does not apply
  to a block at that edge (a line there that runs past the inset's right edge is handled as Dialogue says), and a line
  there followed by one at the margin never splits as a change of alignment, however balanced it looks (a ragged first
  line can sit mid-page). The shared-edge rule applies there only to a block set in on both sides by the indent (a quote
  or letter whose lines start where the first lines do): two lines at that edge stay together when the first ends within
  3 em of where such a block would end (as far in from the text's right edge as the indent is from its left) and the
  second does not pass it, or the first runs the full measure (a block inset on the left only), or the first, in a block
  of two lines or more, runs past that right edge but stops short of the margin, the second's first word would not have
  fitted after it, and the second does not go on at the margin (a ragged block set in on the left only, wrapping); but
  not when the second and the line after it, both at that edge, each end a quarter of that block's measure short of it
  (a run of dialogue lines). A block of two or more such lines ends where a line at that edge runs more than an em past
  that right edge: the next paragraph's first line; unless the long line wrapped inside a block set in on the left only
  (the line after it starts at that edge again, the long line stops short of the margin, and the next line's first word
  would not have fitted after it). A block that already holds a line past that edge, a one-line block included, ends at
  such a line only when the line after it goes on at the margin; for a one-line block more than half an em past that
  edge, a line from that edge ending anywhere past it is enough. A long line counts as wrapped inside a block set in on
  the left only only when the line after the next one does not go on at the margin, as a new paragraph's second line
  would. Set ragged, a quote's lines and the next paragraph's first line can end anywhere, so this is only reliable on
  justified pages (see REVIEW-LATER).
- **Blank lines and line pitch.** The in-paragraph pitch is the lowest well-populated cluster of baseline steps (a
  paragraph gap is larger and rarer than a line gap). When that cluster is a blank line (2.5 sizes or more), a tighter
  pair of at most 1.6 sizes is the line pitch, so one wrapped line and two paragraph gaps are not read as double
  spacing. When there is no such pair and every gap is a blank line, the page uses ordinary single spacing even when
  another page has set a larger document pitch, so a blank line starts a new block and a bare page number is not
  joined onto the line above it. A double-spaced pair (under 2.5 sizes) beside those gaps keeps the document pitch,
  so the wrapped lines stay one block. A page with too few ordinary gaps to judge still uses the document pitch. Double
  spacing, about 2.0 to 2.3 sizes, is under 2.5 and stays the pitch. `PDFParagraphRepair` peels a bare page number
  from the first or last line of an edge block when the line is labelled (`Page 3`) or the numbers at that edge
  count up by one on consecutive pages in the same form (bare integers, or `1/9` then `2/9`). A code, a year, a
  fraction with another total, or the same numbers with unnumbered pages between them, stay in the paragraph. A repeated header or
  footer line is peeled when the rest of the block does not repeat. A line that remains after that peel and itself
  repeats is dropped too. A block that repeats in full still comes off whole. The first copy of a repeated chapter
  heading is kept on each pass.
- **Small caps.** A line's leading is compared with its largest character size (`KPLLine.maxSize`), and a type-size
  change needs both the median and the largest sizes to differ, so small caps lines stay one paragraph.
- **Rotated text.** Each character's direction comes from its text matrix (`FPDFText_GetMatrix`) mapped to the page. A
  negative font size turns the glyphs half a turn, so it turns the direction too (and its size counts as positive): a
  negative size under a text matrix turned half a turn sets text upright. A Type 3 font whose own matrix mirrors its
  glyphs can turn them back: where the glyphs of a negative size still step forward (a neighbouring glyph's origin in
  the same text object lies along the text direction), the direction stands. When most of a page's characters run in one
  other direction (a landscape page drawn turned without `/Rotate`, or a portrait page with `/Rotate 90`), the whole
  page is read in that direction. On such a turned page PDFium lists the lines of a column by their place across the
  screen, which for text running down the screen is last line first; a run of lines of one column that each sit above
  the one before is therefore put back top first (columns and separate runs keep their order). `/Rotate 180` and `270`
  pages already come in order.
- **Sideways groups.** A page is turned only for a group of two or more lines that has more lines and more
  characters than its left-to-right text, and then that left-to-right text is still read, however little there is,
  so no letters are lost ("THE END" on a page with a long sideways stamp). Otherwise text in one other quarter-turn
  direction is read when it is two or more lines holding at least a fifth of the page's characters (a page half set
  sideways). Such a group is read in its own turned frame: its lines and blocks come after the main text's (before
  them when it comes first in the text stream), and the page records which blocks they are and their own page box
  (`sideFirstBlock`, `sideBlockCount`, `sideBox`), so centring and margin tests use the right frame. A single
  sideways line (a margin stamp such as "DRAFT - NOT FOR DISTRIBUTION", whatever share of a sparse page it holds,
  and also when that line is the page's only text) and text more than about 10 degrees off any quarter turn (a
  diagonal watermark) are page furniture: marked `KPL_CHAR_ROTATED` and kept out of lines and blocks, so they never
  become paragraphs or set the larger/heading flag. A scanned page whose only selectable text is that stamp is left
  with no text layer.
- **Huge pages.** A page too large for 64 device units per point in an int is mapped at fewer units per point, and
  the mapping is built from the page box's own corner, so a normal-size page whose box starts tens of millions of
  points from the origin keeps its text. Coordinates are single-precision floats, so on a page tens of millions of
  points across, text far from its top left corner loses position detail and its lines may break wrongly.

## Errors and entry points

- A page PDFium cannot read keeps its own slot as an empty page with its error (`KPPPage.error`, never
  `KPL_ERR_MEMORY`); the converter OCRs it like any page without text.
- Memory running out is never such a page error. When any allocation fails while a page is read or laid out
  (`KudosPDFLayout.c`), or while the document's line pitch is estimated first, `kpl_document_load_page` returns NULL
  instead of an emptied page; a failed estimate is not kept, so the next call makes it again. Every allocation in
  `KudosPDFLayout.c` is checked: none is passed over with a page laid out on less, or read without its fonts.
- When memory runs out while pages are read, laid out, or turned into paragraphs or lines (`kpp_styled_paragraphs`,
  `kpp_lines`, `kpp_first_page_lines`), the call returns NULL with `KPL_ERR_MEMORY`, never a document with a page
  emptied or cut short, or later pages in the wrong slots. A `KPPBuilder` whose add failed stays failed: later adds
  fail too and `kpp_builder_finish` frees it and returns NULL; a page handed to it (or to `kpp_page_lines`) whose own
  error is `KPL_ERR_MEMORY` fails it the same way. The bridge's `readStyledParagraphsPerPage(forPDFAtPath:)` throws
  that as `KudosPDFTextErrorOutOfMemory` in `KudosPDFTextErrorDomain` (other codes are the other `KPLError` values),
  and `PDFWorkConverter` fails the import on it instead of falling back to OCR, which would import a short book as a
  whole one; the bridge's other entry points (`paragraphsPerPage`, `styledParagraphsPerPage`, `linesPerPage`,
  `linesOfFirstPage`) return nil, never some of the pages. The bridge also fails any document that still holds a page
  marked `KPL_ERR_MEMORY`. The C unit tests are built with `KPP_TESTING`, which routes every allocation in both
  `KudosPDFLayout.c` and `KudosPDFParagraphs.c` through one counter, so they can fail each allocation of both files in
  turn and check that every one fails the document (in all three entry points), the page load, or the layout of a
  page built by hand. Without `KPP_TESTING` the allocation wrappers are the C library's own functions.
- `kpp_first_page_lines` (bridge: `linesOfFirstPage(forPDFAtPath:)`) gives the first page's lines alone, as
  `kpp_lines` would, for the metadata page `PDFWorkConverter` parses; it lays out no other page (the line-pitch
  estimate every page's layout uses still samples up to 12 pages).

The process record is `docs/cleanroom/pdf-process-record.md`.

## Tests

- `Tests/pdf-layout/`: C tests of the layout code against generated PDFs, run on Linux with `make test`
  (and `make libreoffice` for PDFs exported by LibreOffice). `.github/workflows/pdf-layout.yml` runs them in CI.
- `KudosTests/PDFConversionQualityTests.swift`, `PDFConversionT579fTests.swift`, `PDFStyledTextTests.swift`,
  `PDFParagraphRepairTests.swift`: the app-level tests, run with Xcode.

## Licences

PDFium itself is under BSD-3-Clause and Apache-2.0 (both texts are in the package's `licenses/pdfium.txt`).
The embedded `pdfium.framework` carries that file as its `LICENSE`, pdfium-binaries' MIT licence for its build
scripts as `LICENSE.pdfium-binaries` (the package's own top-level `LICENSE` is that MIT text, not PDFium's), and a
`licenses/` folder with one file for every component built into PDFium (FreeType, libjpeg-turbo, OpenJPEG, libpng,
zlib, ICU, HarfBuzz, Little CMS and others, all permissive). `Legal/ThirdPartyNotices.txt` reproduces PDFium's BSD
text, points to the Apache 2.0 text reproduced in the same file, and lists the components with the FreeType and IJG
credit lines those licences ask for.
