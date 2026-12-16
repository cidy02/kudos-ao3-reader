# Kudos editor: AO3-compatible HTML cleaning, behaviour specification (v2, clean-room)

Spec author: the Kudos licence thread (Claude), 2026-12-13. The author has read the old code. The writer must not.

## What this is

Kudos's writing editor shows a writer what AO3 will store when they post. AO3 accepts a limited set of HTML,
adds paragraphs to plain text, and removes what it does not allow. This document describes that behaviour
from the outside: inputs, outputs and rules. It does not describe how any existing program is organized, and
it gives no code. Where this document and a golden file disagree, the golden file is right.

The golden files record, for 1,975 sample inputs, exactly what AO3's cleaning produces. They are program
outputs, not code. Your job is to write new TypeScript that reproduces them.

## Rules for the writer

- Work only inside the folder you were given (`editor-core/`). Do not open any other folder in the shared
  project space, any git repository or history, any package cache, or any built app bundle.
- Never look for, download or read otwarchive (github.com/otwcode/otwarchive, the program behind AO3), any port
  or copy of it, or any earlier Kudos version of these modules. Never open archiveofourown.org.
- You may read the published source of these permissively licensed projects: the `sanitize` gem 6.1.0 (MIT),
  `nokogiri` 1.19.4 (MIT), the `addressable` gem 2.9.0 (Apache-2.0), Ruby's `uri` gem 1.1.1 (BSD-2-Clause) and
  parse5 (MIT, already in node_modules). Nothing else.
- Keep a log as you go (`WRITER-LOG.md` next to `editor-core/`): every web page and file outside `editor-core/`
  that you opened, and every command that downloaded something. This log becomes part of the process record.
- Start every new file with:
  `// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.`

## Files to write and what they must export

The rest of editor-core imports these names, so they are fixed. How you organize the code behind them is up to
you; add more files under `src/` if you like.

- `src/sanitize.ts`: `type SanitizeReport = { elements: Record<string, number>; attributes: Record<string,
  number>; normalized: number }`; `newReport()` returning all-empty/zero; `type Variant = 'content' | 'notes' |
  'summary'`; `type CleanOptions = { appUrl?: string; report?: SanitizeReport }`; `DEFAULT_APP_URL =
  'https://archiveofourown.org'` (a constant string, never fetched); `class SanitizerFailure extends Error`
  (constructor name `SanitizerFailure`).
- `src/clean.ts`: `fixBadCharacters(text)`, `paragraphStage(value)`, `sanitizeValue(variant, value, opts = {})`,
  and a re-export of `newReport`.
- `src/paragraph-maker.ts`: `REMOVE_CONTENTS`, an array of the element names listed under "Elements removed with
  their contents" below, plus whatever paragraphing function `clean.ts` needs.
- `src/words/index.ts`: `countText(text)`, `countWords(html)`, `countNode(node)` (node is a prosemirror-model
  Node).
- `src/addressable.ts`: any URL helpers you need (only your own files import it).

Existing helpers you can use, all Kudos's own: `src/dom.ts` (a small mutable DOM; text nodes are named `#text`,
comments `#comment`; adjacent text merges as in libxml2), `src/html5.ts` (`parseIn(contextName, html)` parses a
fragment in an element's context; `toHtml` / `childrenToHtml` serialize exactly like Nokogiri's HTML5 writer,
with an optional flag that preserves a leading newline; `ParseLimitError` for too-deep trees), `src/ruby.ts`
(Ruby's ASCII `strip` family, `isBlank` = Ruby `blank?`, a POSIX whitespace class, `dropInvalidUtf16`).

## A. Character fixes: `fixBadCharacters(text)`

The result has: no lone UTF-16 surrogates; every `<3` written as `&lt;3`; every line ending as a single LF (CRLF
and lone CR both become LF); and no occurrences of the literal text `____spacer____`.

Implementation note (2026-12-14, observed, matches goldens): the placeholder is removed until none is left, so text
that only forms one once another is taken out goes too (`x____spa____spacer____cer____y` gives `xy`). The goldens
have no input of that kind; every golden with the placeholder gives the same result either way. Removal comes
before `<3` is escaped (golden `spacer-lt3`: `<____spacer____3` gives `&lt;3`).

Implementation note (2026-12-14, chosen order, not covered by any golden): where placeholders overlap, the order of
removal changes the result. Kudos removes them in whole left-to-right passes (each pass takes out every placeholder
that does not overlap one taken out earlier in the same pass), repeated until none is left: the reading of a global
replace run again while the text still holds the placeholder. `_____spacer_______spacer____spacer____` gives
`____spacer` this way; taking out one leftmost placeholder at a time would give `spacer____`. Linear: after the first
pass only the text around the places where something was taken out is searched.

Implementation note (2026-12-14): the serializer and the paste cleaner never write the literal placeholder; every
`spacer` with four `_` on each side has its `s` written as `&#115;`, which cannot form a new one (see editor-core
README, departure 1).

## B. Adding paragraphs: `paragraphStage(value)`

Input: a string of user HTML. Output: HTML in which text sits in paragraphs, the way AO3 stores it. The value is
first trimmed (Ruby strip) and character-fixed (A), then parsed as HTML in `body` context, and the result is
serialized with `html5.ts`. An input that parses to nothing gives the empty string.

Observable rules:

1. **Untouched elements.** Nothing inside these elements is changed by this stage (their subtree is left alone,
   and they act as a boundary for paragraph wrapping): a, abbr, acronym, address, audio, dl, embed, figure,
   h1–h6, hr, img, ol, object, p, pre, source, summary, table, track, video, ul, button, input, label, map,
   select, textarea, and the elements removed with their contents (below).
2. **Whitespace next to blocks.** Whitespace (Ruby's ASCII strip set) is trimmed from the side of a text run that
   touches one of these elements, whether the element is the adjacent sibling or the enclosing parent: audio,
   blockquote, br, center, details, dl, div, figure, figcaption, h1–h6, hr, ol, p, pre, source, summary, table,
   track, ul, video, fieldset, form, and the elements removed with their contents. A run that becomes empty
   disappears. This trimming happens before newlines are interpreted, so a newline right next to such an
   element produces nothing.
3. **Newlines in text.** A newline in text, together with any POSIX whitespace around it, means: one newline, a
   line break (serialized as `<br>` followed by a newline); exactly two newlines, a paragraph boundary; three or
   more, a paragraph boundary with an empty paragraph between (`<p>&nbsp;</p>`). Text with no newline is left as
   it is.
4. **Runs of `<br>`.** Two directly adjacent `<br>` elements (no node of any kind between them, not even
   whitespace) act as a paragraph boundary; three or more act as a boundary with an empty `&nbsp;` paragraph.
5. **Wrapping.** Outside untouched elements and outside existing paragraphs, each maximal run of consecutive
   inline content becomes one `<p>`. Inline content is text and these elements: a, abbr, acronym, b, big, br,
   cite, code, del, dfn, em, i, img, ins, kbd, q, rp, rt, ruby, s, samp, small, span, strike, strong, sub, sup, tt,
   u, var, button, input, label, map, select, textarea. Other elements break runs, and their own children are
   wrapped by the same rule.
6. **No blocks inside paragraphs.** These never end up inside a `<p>` at any depth: audio, details, dl, figure,
   h1–h6, hr, ol, p, pre, source, summary, table, track, ul, video. Each enclosing element up to and including the
   paragraph is split around the block; the part after the block becomes a copy of the enclosing element (same
   name, namespace and attributes). No empty copy is made when the block is first or last.
7. **Boundaries.** Paragraph boundaries from rules 3 and 4 split enclosing paragraphs the same way, then become a
   newline in the output, or a newline, `<p>&nbsp;</p>`, newline for the long kind.
8. **Empty paragraphs.** A `<p>` with no child nodes at all is removed. One holding only whitespace stays.

Implementation notes (2026-12-14, observed, matches goldens). These record what the code and the goldens do where
the rules above say otherwise or say nothing; the behaviour is not changed.
- **Rule 6 is not implemented, and the goldens agree.** Blocks do end up inside `<p>`: a tag scan of the 1,975
  golden paragraph outputs finds 436 with one of rule 6's elements inside an open `<p>` (412 counting only elements
  other than `p`), for example `pm-p-in-span` (`<p><span>a<p>b</p>c</span></p>`) and `media-in-p`
  (`<p>x <audio …></audio> y</p>`). The code wraps and splits only by rules 5 and 7.
- **Rule 3's whitespace excludes the no-break space (U+00A0).** The whitespace taken together with a newline is
  POSIX whitespace other than U+00A0; a no-break space next to a newline stays as text, as the goldens keep it.
- **Literal `<split>` and `</myroot>` in the input lose text.** The stage uses a `split` element as its internal
  boundary marker and parses the value inside a `myroot` wrapper. `a<split>b</split>c` gives `<p>a</p>` newline
  `<p>c</p>` (golden `pm-split-literal`), and `a</myroot>b` gives `<p>a</p>` (golden `pm-myroot-close`).

Counts reported alongside (used by `sanitizeValue`): one for each text run trimmed by rule 2, one for each group
of newlines or `<br>`s turned into a break or boundary by rules 3 and 4, one for each run wrapped by rule 5, and
one for each paragraph removed by rule 8. Blocks moved by rule 6 are not counted.

## C. Cleaning: `sanitizeValue(variant, value, opts)`

1. A blank value (Ruby `blank?`) gives the empty string.
2. Otherwise the value is trimmed, character-fixed and paragraphed (B), then sanitized (D) for the variant, using
   `opts.appUrl` or `DEFAULT_APP_URL`. If `opts.report` is given, its `normalized` grows by B's counts, and D
   adds to it as described there.
3. The sanitized HTML is parsed again as a `body` fragment and serialized with the default serializer, and every
   `&nbsp;` in that output becomes U+00A0.
4. `ParseLimitError` and `SanitizerFailure` propagate to the caller.

## D. Sanitizing

The behaviour is that of the Sanitize gem 6.1.0 (MIT) over a Nokogiri HTML5 fragment, with the configuration and
extra rules below. Sanitize's own documentation and source describe how allowlists, removed elements,
whitespace elements, protocols and transformers behave; reproduce that behaviour.

Before parsing, these characters are removed: U+0001–U+0008, U+000B, U+000E–U+001F, U+007F–U+009F,
U+FDD0–U+FDEF, U+FFFE, U+FFFF, and the last two code points of every supplementary plane. The result is the
fragment's children serialized with the leading-newline flag on.

### D.1 Allowed HTML (AO3's allowlist, observed in the goldens)

- **Elements:** a, abbr, acronym, address, b, big, blockquote, br, caption, center, cite, code, col, colgroup,
  dd, del, details, dfn, div, dl, dt, em, figcaption, figure, h1–h6, hr, i, img, ins, kbd, li, ol, p, pre, q, rp,
  rt, ruby, s, samp, small, span, strike, strong, sub, summary, sup, table, tbody, td, tfoot, th, thead, tr, tt,
  u, ul, var.
- **Attributes on any allowed element:** align, dir, lang, title; plus class for `content` and `notes` (not
  `summary`).
- **Element attributes:** a: href, name. blockquote: cite. col and colgroup: span, width. details: open. hr:
  align, width. img: align, alt, border, height, src, width. ol: start, type. q: cite. table: border, summary,
  width. td: abbr, axis, colspan, height, rowspan, width. th: abbr, axis, colspan, height, rowspan, scope, width.
  ul: type.
- **Always set:** `rel="nofollow"` on every `a`.
- **Allowed URL schemes:** a href: ftp, http, https, mailto, or a relative URL. blockquote cite and q cite: http,
  https, relative. img src: http, https only.
- **Elements removed with their contents:** iframe, math, noembed, noframes, noscript, plaintext, script, style,
  svg, xmp.
- **Elements that leave spaces when removed** (a space before, and after if they had children): address,
  article, aside, blockquote, br, dd, div, dl, dt, footer, h1–h6, header, hgroup, hr, li, nav, ol, p, pre,
  section, ul.
- Any other element is removed and its children kept. Comments and doctypes are removed.
- A kept URL attribute is trimmed. In href, src and action, and in `name` on `a`, spaces become `%20` and double
  quotes `%22`.
- A kept `iframe` loses its children; a kept `noscript` is removed.

### D.2 Extra rules (all variants unless stated)

- `details` with `open` gets `open="open"`.
- `img src` is made absolute against the app URL exactly as Ruby's `URI.join(app_url, src).to_s` (uri 1.1.1)
  would. When that raises an invalid-URI error (for example non-ASCII), src is left as it was. A change counts
  one in `report.normalized`.
- `content` and `notes`: a non-blank `class` keeps only tokens made of an ASCII letter followed by one or more
  ASCII letters, digits, `_` or `-`, joined by single spaces (possibly leaving it empty).
  Blank means `isBlank` (Ruby `blank?`): U+FEFF is not blank, so `class="\uFEFF"` becomes `class=""` and counts
  one in `report.attributes.class` (D.5).

### D.3 Embedded players (`content` only)

An `iframe`, an `embed`, or a `param` inside an `object` survives only when its URL is from one of these sources
(AO3's list of allowed embed hosts, observed in the goldens). The URL is the element's `src`, or for a param the
`value` of the first sibling-or-cousin `param` named `movie` inside the same object.

The URL is compared after removing an optional `http:` or `https:`, the `//` and an optional `www.`
(case-insensitive), then normalizing with Addressable 2.9.0 (`parse` then `normalize`; an invalid URL means no
match). It matches a source when it starts with (at the start of the string or of any line):
4shared.com/web/embed; audio.com/embed/audio/; archive.org/embed/; bilibili.com/ or player.bilibili.com/;
criticalcommons.org/; podfic.com/; soundcloud.com/ or w.soundcloud.com/; spotify.com/ or open.spotify.com/;
vidders.net/; viddertube.com/; vimeo.com/ or player.vimeo.com/; youtube.com/ or youtube-nocookie.com/.

For a matching element:
- Every source except criticalcommons is served over https: `http:` in src becomes `https:`. For the sources that
  may pass player settings (criticalcommons, podfic, soundcloud, spotify, vidders.net), `flashvars` is kept and,
  where https applies, its `http:` and `http%3A` become `https:` and `https%3A`.
- Inside an `object`, the object keeps only embed, object and param elements, with embed: allowfullscreen,
  height, src, type, width; object: height, width; param: name, value.
- A standalone `embed` keeps allowfullscreen, height, src, type, width (plus wmode and flashvars for the sources
  above, otherwise `flashvars=""`). An `iframe` keeps allow, allowfullscreen, frameborder, height, src, title,
  class, type, width; its `allow` becomes `fullscreen` if one of its tokens (split on whitespace, `;` and `,`) is
  exactly `fullscreen`, and is removed otherwise.
- Embeds and objects get `allowscriptaccess="never"` and `allownetworking="internal"`, and any param of either
  name is removed.

Implementation note (2026-12-14, observed, matches goldens): the `object` and `param` path above has no effect. No
golden output contains an `object` or a `param`: `object` is not in the allowlist, so it is unwrapped and its
`param` children dropped, and only a matching `embed` inside it survives (golden `embed-object` keeps just the
`embed`; `embed-object-bad` gives the empty string). The code implements the `iframe` and `embed` cases only.

### D.4 Audio and video (`content` only)

audio, video, source and track are allowed, along with everything in D.1, with: audio: class, controls,
crossorigin, dir, loop, muted, preload, src, title; video: the same plus height, playsinline, poster, width;
source: src, type; track: default, kind, label, src, srclang. audio and video always get controls="controls",
crossorigin="anonymous" and preload="metadata", and video also playsinline="playsinline". Their src, poster
and source/track src accept http and https only. default, loop and muted take their own name as value. A
non-empty src whose host Addressable cannot parse (after adding `https://` when it has no `http`) throws
`SanitizerFailure`.

### D.5 Report

Each element removed counts once in `report.elements[name]` (comments as `#comment`). Each attribute removed
counts once in `report.attributes[name]`. A class value that lost tokens counts one in `report.attributes.class`.

### D.6 URLs

Where this spec says Addressable or Ruby uri, reproduce those libraries' results (including their errors) for the
inputs in the goldens. You may read their source. Internationalized hosts may be approximated with NFKC plus
lowercasing; no allowed embed host is non-ASCII.

## E. Word count: `src/words/index.ts`

- `countText(text)`: `--` counts as an em dash; `'`, `’`, `‘` and `-` are ignored, so "don't" and "well-known"
  are one word. Each Han, Hiragana, Katakana or Thai character is one word. Each maximal run of other word
  characters is one word, where word characters are Unicode Alphabetic, marks, decimal digits, connector
  punctuation and Join_Control (ZWNJ and ZWJ join words).
- `countWords(html)`: 0 for the empty string; otherwise the HTML is parsed as a document with parse5
  (`scriptingEnabled: false`) and every text node under `body` is counted, including inside `<template>`
  contents. Text is counted per text node, so `<b>foo</b>bar` is two words. When the input contains `<svg` or
  `<math` followed by whitespace, `>` or `/` (case-insensitive), each CDATA section (to its `]]>` or the end) is
  replaced by an empty comment before parsing.
- `countNode(node)`: a text node counts its text; a `raw_block` or `raw_inline` node counts
  `countWords(String(attrs.source ?? ''))`; any other node is the sum of its children.

## Done means

- `node --experimental-strip-types --test test/*.test.ts test-web/*.test.ts` passes, including
  `test/golden.test.ts` (all 1,975 cases at each stage and variant) and `test-web/words.test.ts`, and
  `npx tsc --noEmit` passes.
- No file outside the five you write (and any new helpers) changed.
- `WRITER-LOG.md` lists everything opened outside `editor-core/`, and a short list of anything here that was
  wrong or missing.
