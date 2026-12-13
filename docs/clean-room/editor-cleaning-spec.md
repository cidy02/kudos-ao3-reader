# editor-core cleaning, paragraphing and word count: behaviour specification

This document is the only description of the required behaviour that the implementer receives. It says what the
code must do, in prose. It deliberately gives no code. The implementer writes every line of the new modules
from this document, the tests and goldens in the repository, and (if needed) the published source of the
permissively licensed libraries named in section 7.

The behaviour reproduces how the AO3 archive cleans user HTML, as recorded in the golden files. The goldens are
the final judge: where this document and a golden disagree, the golden wins, and the implementer adjusts the
code until every golden passes.

## 0. Ground rules for the implementer

- Work only in `/home/user/clean/editor-core`. Write five new files at these exact paths (they are missing now):
  `src/clean.ts`, `src/sanitize.ts`, `src/paragraph-maker.ts`, `src/addressable.ts`, `src/words/index.ts`.
  You may split helpers into more new files under `src/` if you like, but those five paths must exist and must
  export the names in section 1, because other files import them.
- Do not change any other file in `src/`, `test/` or `test-web/` (tests and goldens are the contract). If a test
  seems wrong, report it rather than editing it.
- Do not look for, download or read the source code of otwarchive (the AO3 Rails app, github.com/otwcode/otwarchive)
  or any port or copy of it, including anything in a git history, a package cache or a built bundle. This is a
  clean-room rewrite: none of that code may be seen.
- You may read the published source of these permissive libraries if it helps: Ruby's `uri` gem 1.1.1
  (BSD-2-Clause), the `addressable` gem 2.9.0 (Apache-2.0), the `sanitize` gem 6.1.0 (MIT), `nokogiri` 1.19.4
  (MIT), and parse5 (MIT, already in node_modules).
- Start every new file with this header line:
  `// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.`
- Existing helpers you should use (all Kudos's own code, read them freely): `src/dom.ts` (a small mutable DOM
  with libxml2-like sibling and adjacent-text-merging behaviour: `N`, `Kind`, `Ns`, `fragment`), `src/html5.ts`
  (`parseIn(contextName, html)` parses an HTML fragment in the context of an element name and returns a fragment
  node; `parseBody`; `toHtml(node, preserveNewline?)` and `childrenToHtml(node, preserveNewline?)` serialize
  exactly as Nokogiri's HTML5 writer does; `ParseLimitError` is thrown on too-deep trees or too many
  attributes), `src/ruby.ts` (`strip`, `lstrip`, `rstrip` with Ruby's ASCII strip set NUL, tab, LF, VT, FF, CR,
  space; `POSIX_SPACE` character-class body; `RB_S` = one ASCII whitespace char class; `isBlank` = Ruby's
  `blank?`; `dropInvalidUtf16` drops lone surrogates).
- Test command (Node 22 here, so types are stripped by a flag):
  `node --experimental-strip-types --test test/*.test.ts test-web/*.test.ts`
  Everything must pass, in particular `test/golden.test.ts` (1975 corpus cases, each checked at the paragraph
  stage and through the full pipeline for three variants) and `test-web/words.test.ts`.

## 1. Module contract (exports that other files use)

`src/sanitize.ts`
- type `SanitizeReport = { elements: Record<string, number>; attributes: Record<string, number>; normalized: number }`
- `newReport()` returns `{ elements: {}, attributes: {}, normalized: 0 }`.
- type `Variant = 'content' | 'notes' | 'summary'`
- type `CleanOptions = { appUrl?: string; report?: SanitizeReport }`
- `DEFAULT_APP_URL = 'https://archiveofourown.org'` (a string constant; never fetch it).
- `class SanitizerFailure extends Error` (its constructor name must be `SanitizerFailure`).
- A function that runs the sanitizer on an HTML string for a variant (section 4). Its name and signature are
  your choice, because only `clean.ts` calls it.

`src/clean.ts`
- `fixBadCharacters(text: string): string`
- `paragraphStage(value: string): string`
- `sanitizeValue(variant: Variant, value: string, opts: CleanOptions = {}): string`
- re-export `newReport`.

`src/paragraph-maker.ts`
- `REMOVE_CONTENTS`: the array `iframe, math, noembed, noframes, noscript, plaintext, script, style, svg, xmp`.
- A function that adds paragraphs to an HTML string (section 3), optionally reporting counts.

`src/words/index.ts`
- `countText(text: string): number`, `countWords(html: string): number`,
  `countNode(node: prosemirror-model Node): number`.

`src/addressable.ts`: whatever URL helpers you need for sections 4.4 to 4.6 (nothing outside your own modules
imports it).

## 2. `clean.ts`

**fixBadCharacters(text)**, in this order: drop lone UTF-16 surrogates; replace every `<3` with `&lt;3`;
turn each CRLF and each lone CR into LF; remove every occurrence of the literal `____spacer____`.

**paragraphStage(value)**: strip the value (Ruby strip), apply fixBadCharacters, then add paragraphs
(section 3) and return the HTML.

**sanitizeValue(variant, value, opts)**
1. If the value is blank (Ruby `blank?`), return the empty string.
2. Strip it, apply fixBadCharacters, add paragraphs (section 3) while collecting that stage's counts, then run
   the sanitizer (section 4) for the variant, with the app URL `opts.appUrl` or the default, and the report
   `opts.report` if given.
3. If a report was given, add to `report.normalized` the paragraph stage's stripped + splits + wraps +
   emptyDeleted counts (not unwraps).
4. Parse the sanitizer's output as a fragment in `body` context, serialize its children with the default
   serializer (no preserved leading newline), and replace every `&nbsp;` in the result with U+00A0.
5. Errors propagate: a `ParseLimitError` from parsing, or a `SanitizerFailure` (section 4.6).

## 3. Adding paragraphs

### 3.1 Tag sets
- INLINE_INVALID: button, input, label, map, select, textarea
- BLOCK_INVALID: fieldset, form
- SKIP (the traversal does not go inside these, and wrapping stops at them): a, abbr, acronym, address, audio,
  dl, embed, figure, h1 to h6, hr, img, ol, object, p, pre, source, summary, table, track, video, ul, plus
  INLINE_INVALID, plus REMOVE_CONTENTS.
- WRAP (inline things that go inside a paragraph): a, abbr, acronym, b, big, br, cite, code, del, dfn, em, i, img,
  ins, kbd, q, rp, rt, ruby, s, samp, small, span, strike, strong, sub, sup, tt, u, var, plus INLINE_INVALID.
- UNWRAP (blocks that may not sit inside a paragraph): audio, details, dl, figure, h1 to h6, hr, ol, p, pre,
  source, summary, table, track, ul, video.
- STRIP_WHITESPACE (whitespace next to these is trimmed): audio, blockquote, br, center, details, dl, div, figure,
  figcaption, h1 to h6, hr, ol, p, pre, source, summary, table, track, ul, video, plus BLOCK_INVALID, plus
  REMOVE_CONTENTS.

Names are compared as the DOM stores them (text nodes are named `#text`, comments `#comment`).

### 3.2 Traversal used by the passes
Pre-order: visit the node (run the pass's step on it), then, unless the node's name is in SKIP, take a snapshot
of its current children and visit each in turn. The snapshot is taken after the node's own step ran, so a node
that was moved still has its children visited. "Has a paragraph ancestor" means some ancestor, at any distance,
is named `p`.

"Insert HTML before a node" means: parse the HTML as a fragment in the context of the node's parent's name, and
insert the resulting children, in order, before the node. "Replace a node with HTML" is that followed by removing
the node.

### 3.3 Entry point
Wrap the input as `<myroot>` + input + `</myroot>`, parse it as a fragment in `body` context and take the
fragment's first child as the root. If there is none, the result is the empty string. Run the seven passes below
in order on the root, record the counts (stripped, splits, wraps, unwraps, emptyDeleted; all start at 0), then
return the concatenated serializations (default serializer) of the root's children.

### 3.4 The passes, in order
1. **Strip whitespace.** For every text node reached: its "previous name" is the previous sibling's name, or the
   parent's name if there is no previous sibling. If that name is in STRIP_WHITESPACE, left-strip the text (Ruby
   ASCII strip set). Likewise its "next name" (next sibling, else parent) decides a right-strip. If the text
   changed, stripped += 1. If the text is now empty, remove the node.
2. **Split text at newlines.** For every text node reached: take its serialized (HTML-escaped) form and split it
   at each run of: any number of POSIX whitespace characters, one LF, any number of POSIX whitespace characters
   (the POSIX_SPACE class from ruby.ts), keeping the runs as pieces. If that yields only one piece, leave the node
   alone. Otherwise, for each non-empty piece in order, count the LFs in it: none, insert the piece itself as HTML
   before the node; one, insert `<br>\n`; two, insert `<split>`; three or more, insert `<split long>`. Then remove
   the text node and add 1 to splits.
3. **Merge br runs.** For every `br` element reached whose next sibling is not a `br` and whose previous sibling is
   a `br`: remove the run of directly preceding `br` siblings, counting the total including this one; add 1 to
   splits; replace this node with the HTML `<split>` if the total is exactly 2, else `<split long>`. Siblings
   are adjacent nodes of any kind, so a text node between two `br`s ends a run.
4. **Wrap inline runs in paragraphs.** A recursive step on an element E (starting with the root): do nothing if
   E's name is in SKIP, if E has a paragraph ancestor, or if E is a `p`. Otherwise group E's children into
   maximal runs of consecutive "wrappable" nodes (text nodes, or elements in WRAP) and runs of the others. For a
   wrappable run, create a new `p` element, insert it where the run's first node is, move the run's nodes into it
   in order, and add 1 to wraps. For a non-wrappable run, apply this step to each node in it.
5. **Unwrap blocks from paragraphs.** For every node reached whose name is in UNWRAP and that has a paragraph
   ancestor: extract it (below) and add 1 to unwraps.
   *Extract* a node: while it has a paragraph ancestor, split its parent around it: if the node is its parent's
   first child, move it to just before the parent; else if it is the last child, move it to just after the
   parent; else create a new element with the parent's name, namespace and attributes, insert it right after the
   parent, move every sibling that follows the node into the new element (in order), and move the node to just
   after the parent (so it sits between the parent and the new element).
6. **Replace split markers.** Collect all `split` elements under the root in document order, up front. For each:
   extract it (as in pass 5), then replace it with the HTML `\n<p>&nbsp;</p>\n` if it has a `long` attribute,
   else with `\n`.
7. **Delete empty paragraphs.** For every node reached that is a `p` with no child nodes at all (a whitespace text
   child counts as a child), remove it and add 1 to emptyDeleted.

## 4. Sanitizer

### 4.1 Configurations
**ARCHIVE** (used for `summary`):
- Allowed elements: a, abbr, acronym, address, b, big, blockquote, br, caption, center, cite, code, col,
  colgroup, details, figcaption, figure, dd, del, dfn, div, dl, dt, em, h1, h2, h3, h4, h5, h6, hr, i, img, ins,
  kbd, li, ol, p, pre, q, rp, rt, ruby, s, samp, small, span, strike, strong, sub, summary, sup, table, tbody, td,
  tfoot, th, thead, tr, tt, u, ul, var.
- Attributes allowed on every element: align, dir, lang, title.
- Per element: a: href, name; blockquote: cite; col: span, width; colgroup: span, width; details: open; hr:
  align, width; img: align, alt, border, height, src, width; ol: start, type; q: cite; table: border, summary,
  width; td: abbr, axis, colspan, height, rowspan, width; th: abbr, axis, colspan, height, rowspan, scope, width;
  ul: type.
- Attributes always added: on `a`, rel="nofollow".
- Protocols: a href: ftp, http, https, mailto, relative; blockquote cite: http, https, relative; img src: http,
  https (no relative); q cite: http, https, relative.
- Elements whose contents are removed with them: REMOVE_CONTENTS.

**CSS_ALLOWED** (used for `content` and `notes`): ARCHIVE with `class` added to the every-element attributes.

**Whitespace elements** (when one of these is removed but its children kept, a space goes either side): address,
article, aside, blockquote, br, dd, div, dl, dt, footer, h1 to h6, header, hgroup, hr, li, nav, ol, p, pre,
section, ul.

### 4.2 Running the sanitizer on a string
1. Remove "unsuitable" characters: U+0001 to U+0008, U+000B, U+000E to U+001F, U+007F to U+009F, U+FDD0 to
   U+FDEF, U+FFFE, U+FFFF, and the last two code points of each supplementary plane (U+1FFFE, U+1FFFF, U+2FFFE,
   U+2FFFF, and so on up to U+10FFFE, U+10FFFF). Tab, LF, FF and CR stay.
2. Parse as a fragment in `body` context.
3. Run the transformers (4.3) over the fragment.
4. Return the fragment's children serialized with `preserveNewline` = true.

The variant picks the configuration (summary: ARCHIVE; content, notes: CSS_ALLOWED) and the transformer list, in
this order:
1. details-open (4.4), 2. relative image paths (4.4), 3. content only: embeds (4.5), 4. content only: media
(4.6), 5. content and notes only: user classes (4.4), then the three base transformers: 6. clean element (4.3),
7. remove comments, 8. remove doctypes.

### 4.3 Traversal and base transformers
**Traversal.** Pre-order from the root (parents before children). For each node, call every transformer in order,
even if an earlier one in the list has removed the node. Each call sees the node, its name lowercased, and
whether the node is in this run's "allow-listed" set; a transformer may return nodes to add to that set. Mutation
rule: after finishing a child's whole subtree, if the child is still a child of the same parent, continue with the
child's next sibling; otherwise continue with the next sibling of whatever preceded the child before it was
visited, or with the parent's first child if nothing preceded it.

**Clean element** (for a given configuration), applied to element nodes that are not allow-listed:
- If the element's name is not allowed and it has a parent: if the name is a whitespace element, insert a text
  node " " before it and, if it has children, another " " after it. Unless its name is in the configuration's
  remove-contents set (REMOVE_CONTENTS unless stated), move all its children, in order, to just before it.
  Count `report.elements[name] += 1`, remove the element, and stop.
- Otherwise the element stays. Its allowed attributes are its per-element list together with the every-element
  list; if it has no per-element list, just the every-element list; if the configuration has neither for it,
  remove all its attributes, counting `report.attributes[attribute name as written] += 1` for each.
- Otherwise go through its attributes (over a copy of the list). Lowercase the name. If not allowed, remove it and
  count `report.attributes[lowercased name] += 1`. If the configuration lists protocols for this element and
  attribute: look for a protocol at the start of the value, meaning optional leading ASCII whitespace, then the
  shortest run of characters that are neither `/` nor `#`, then a colon, or `&#` with optional zeros and `58`, or
  `&#x` with optional zeros and `3a` (case-insensitive). If found, the protocol (lowercased) must be in the list,
  else remove the attribute (counted as above). If none is found, remove it unless the list allows relative. A
  kept protocol-checked value is then stripped (Ruby strip). Finally, for attributes named action, href or src,
  and for `name` on an `a`, replace each space with `%20` and each double quote with `%22`.
- Then set each attribute the configuration always adds to this element (overwriting).
- An `iframe` that stays loses all its children; a `noscript` that stays is removed.

**Remove comments**: a comment that is not allow-listed is removed and counted as `report.elements['#comment']`.
**Remove doctypes**: a doctype node that is not allow-listed is removed.

A "nested clean" of a node with a configuration means a separate run of this traversal rooted at that node, with
its own empty allow-listed set and only the three base transformers for that configuration, reporting into the
same report.

### 4.4 Small transformers
- **details-open**: a `details` element that has an `open` attribute gets its value set to `open`.
- **Relative image paths**: an `img` element with a `src` attribute: compute the result of Ruby's
  `URI.join(app URL, src).to_s` (uri gem 1.1.1). If it differs from the original, `report.normalized += 1`. Set
  `src` to it. If Ruby would raise `URI::InvalidURIError` (for example a non-ASCII src), leave `src` unchanged.
  The app URL is always an absolute http(s) URL with no path.
- **User classes**: for any node with a `class` attribute that is not blank: split the value on ASCII whitespace,
  keep only tokens that start with an ASCII letter followed by one or more ASCII letters, digits, `_` or `-`. If
  any token was dropped, `report.attributes['class'] += 1`. Set `class` to the kept tokens joined by single
  spaces (possibly the empty string).

### 4.5 Embeds (content only)
Applies to an element that is not allow-listed and is either a `param` whose parent is an `object`, or an
`embed`, or an `iframe`.
1. Find the URL. For a `param`: among the descendants of its parent, the first `param` whose `name` attribute is
   exactly `movie`; if there is none, stop; the URL is its `value`. Otherwise the URL is the element's `src`.
2. Standardize the URL: if it is missing, stop. Remove a leading `http:` or `https:` (optional) followed by `//`
   and an optional `www.`, case-insensitively. Normalize the rest with Addressable (`Addressable::URI.parse(x)
   .normalize.to_s`, addressable 2.9.0); if Addressable would raise an invalid-URI error, stop.
3. Match the standardized URL against these sources in this order, first match wins; each pattern must match at the
   start of a line (so a match right after an LF counts too):
   - 4shared: `4shared.com/web/embed`
   - audiocom: `audio.com/embed/audio/`
   - archiveorg: `archive.org/embed/`
   - bilibili: optional `player.`, then `bilibili.com/`
   - criticalcommons: `criticalcommons.org/`
   - podfic: `podfic.com/`
   - soundcloud: optional `w.`, then `soundcloud.com/`
   - spotify: optional `open.`, then `spotify.com/`
   - viddersnet: `vidders.net/`
   - viddertube: `viddertube.com/`
   - vimeo: optional `player.`, then `vimeo.com/`
   - youtube: `youtube` or `youtube-nocookie`, then `.com/`
   If none matches, stop.
4. Sources that allow flashvars: criticalcommons, eighttracks, podfic, soundcloud, spotify, viddersnet. Sources
   that support https: 4shared, audiocom, archiveorg, bilibili, eighttracks, podfic, soundcloud, spotify,
   viddersnet, viddertube, vimeo, youtube. If the source supports https and the element has a `src`, replace
   every `http:` in `src` with `https:`; and if the source also allows flashvars and the element has a
   `flashvars`, replace every `http:` there with `https:` and every `http%3A` with `https%3A`.
5. "Disable scripts" on an element means: set `allowscriptaccess="never"` and `allownetworking="internal"`, and
   remove every descendant `param` whose `name`, lowercased, is `allowscriptaccess` or `allownetworking`.
6. If the element's parent is an `object`: nested-clean the parent with the configuration: elements embed, object,
   param; attributes embed: allowfullscreen, height, src, type, width; object: height, width; param: name, value;
   nothing added; no protocols. Disable scripts on the parent. Return the element and the parent as allow-listed.
7. Otherwise nested-clean the element with: elements embed, iframe; attributes embed: allowfullscreen, height,
   src, type, width, plus wmode and flashvars if the source allows flashvars; iframe: allow, allowfullscreen,
   frameborder, height, src, title, class, type, width; nothing added; no protocols. Then for an `embed`: disable
   scripts on it, and if the source does not allow flashvars, set `flashvars=""`. For an `iframe`: if it has a
   non-blank `allow`, split it on whitespace, `;` and `,`; if a token is exactly `fullscreen` set
   `allow="fullscreen"`, else remove `allow`. Return the element as allow-listed.

### 4.6 Media (content only)
Applies to a non-allow-listed element named audio, video, source or track.
1. Let src be its `src` or the empty string. If it is not empty, find the normalized host with Addressable of src
   if it contains `http`, else of `https://` + src. If Addressable would raise an invalid-URI error, throw
   `SanitizerFailure`.
2. Nested-clean the element with the MEDIA configuration: elements audio, video, source, track plus all ARCHIVE
   elements; attributes: ARCHIVE's (every-element and per-element, no class) plus audio: class, controls,
   crossorigin, dir, loop, muted, preload, src, title; video: class, controls, crossorigin, dir, height, loop,
   muted, playsinline, poster, preload, src, title, width; source: src, type; track: default, kind, label, src,
   srclang. Always added: ARCHIVE's (`a` rel=nofollow) plus audio: controls="controls", crossorigin="anonymous",
   preload="metadata"; video: controls="controls", playsinline="playsinline", crossorigin="anonymous",
   preload="metadata". Protocols: ARCHIVE's plus audio src: http, https; video poster and src: http, https; source
   src: http, https; track src: http, https.
3. For each of default, loop, muted that the element has, set its value to its own name.
4. Return the element as allow-listed.

### 4.7 URL behaviour notes
- Reproduce Addressable 2.9.0's `parse` + `normalize` for the inputs the corpus has, including its validation
  errors (invalid scheme, invalid port, missing host with port or userinfo, relative path with authority, two
  leading slashes without authority, invalid characters in a host, ambiguous path), its percent-decoding and
  re-encoding by component, its dot-segment removal (which keeps `..` in relative paths), default-port dropping
  and trailing-dot host trimming. Internationalized hosts may be approximated by NFKC plus lowercasing; no
  allow-listed embed host is non-ASCII.
- Reproduce Ruby uri 1.1.1's `URI.join(base, src).to_s` for an absolute http(s) base with no path: RFC 3986
  parsing, ASCII-only requirement, merge of relative paths, and lowercased scheme with the default port dropped
  for absolute sources.

## 5. Word count (`words/index.ts`)
- **countText(text)**: replace every `--` with an em dash, remove every `'`, `’`, `‘` and `-`, then count words:
  each single character in the Han, Hiragana, Katakana or Thai scripts is one word; each maximal run of other
  word characters is one word. Word characters are Unicode Alphabetic, marks (M), decimal digits (Nd),
  connector punctuation (Pc) and Join_Control (so ZWNJ and ZWJ join words).
- **countWords(html)**: 0 for an empty string. If the string contains `<svg` or `<math` (case-insensitive)
  followed by whitespace, `>` or `/`, first replace each `<![CDATA[` … `]]>` section (or to the end of the input
  if unclosed) with an empty comment `<!---->`. Parse the whole string as an HTML document with parse5
  (`scriptingEnabled: false`), find `html` then `body`, and add up countText over every text node under body,
  also walking into each `<template>`'s content.
- **countNode(node)**: a ProseMirror text node counts its text with countText; a node of type `raw_block` or
  `raw_inline` counts `countWords(String(attrs.source ?? ''))`; any other node is the sum over its children.

## 6. Done means
- The full test command in section 0 passes (all tests, including all goldens).
- The five files exist with the header line, export the names in section 1, and no other `src/`, `test/` or
  `test-web/` file changed.
- A short note of anything in this spec that turned out wrong or missing, so the spec can be corrected.

## 7. Permissive references
Ruby uri 1.1.1 (BSD-2-Clause), addressable 2.9.0 (Apache-2.0), sanitize 6.1.0 (MIT), nokogiri 1.19.4 (MIT),
parse5 (MIT). Nothing else.
