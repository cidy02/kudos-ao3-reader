# editor-core

The shared JavaScript package behind Kudos's Rich Text mode (`docs/WRITING_EDITOR_ARCHITECTURE.md`, D5, E2).
It turns an AO3 field's HTML into a ProseMirror document and back, with AO3's cleaning reproduced exactly (Kudos's own clean-room code; see NOTICE).
Parsing uses parse5 only, never a platform `DOMParser`, so Apple, Android and Node CI parse identically.

**Part 2b (T-576a2) is the editor page and the JavaScript side of the bridge; see "The editor page" below.**
**This is part 1 (T-576a).** Done: loading pipeline, AO3 cleaning, tiers, schema, serializer (S1 to S16), loss report,
caret maps, golden harness, property tests, the 510,000-character fixture. Part 2 (T-576b): the paste cleaner (6.8), the
AO3 word counter (3.6), the editor page and the JS side of the bridge (7.2), and the bundle for the apps. `npm run build`
already bundles `src/index.ts` with esbuild, but nothing consumes it yet.

## Run the tests

```
cd editor-core
npm ci
npm test            # tsc --noEmit, then every test file with node:test (Node 24 or newer; developed on 26)
npm run test:props  # property tests only; FC_SEED=<n> FC_RUNS=<n> to replay or lengthen (seed is printed)
npm run perf        # timings for the 510,000-character fixture (see PERF.md)
npm run test:web    # the editor page and bridge tests only (jsdom)
npm run bundle      # build dist/ and copy it to kudos-ao3-reader/Resources/EditorCore/
node test-web/perf.ts  # editor-side timings on the fixture
```

Tests are TypeScript run directly by Node's type stripping; sources avoid enums and parameter properties for that reason.
Runtime dependencies, all pinned in `package.json`: `parse5` and the ProseMirror packages `prosemirror-commands`,
`-history`, `-keymap`, `-model`, `-schema-list`, `-state`, `-transform` and `-view`. The app's `editor.js` bundles
those nine plus four they pull in, thirteen in all: `entities` (BSD-2-Clause, through parse5), `orderedmap`,
`rope-sequence` and `w3c-keyname` (MIT); everything else is MIT too. `npm run bundle` lists them from esbuild's metafile
and writes their licences to `THIRD-PARTY-NOTICES.txt`; `NOTICE` lists them with versions.

## Regenerate the goldens

The goldens come from otwarchive's own Ruby (`HtmlCleaner#sanitize_value`, ParagraphMaker, the sanitizer transformers)
at commit `452391b648f2fb06b55c36133812449747634504`. They are not in the repository: `npm run golden` downloads them
into `test/golden/generate/upstream/otwarchive/` (gitignored) with `fetch-upstream.sh`, which checks each sha256. You need Ruby 3.4 (macOS system Ruby 2.6 is
too old for Nokogiri 1.19: `brew install ruby@3.4` and put it first on `PATH`). Gems are pinned in `generate/Gemfile` and
`Gemfile.lock` to otwarchive's `Gemfile.lock` at that commit (otwarchive pins Ruby 3.4.12; the goldens were made with 3.4.13).

```
node test/golden/make-corpus.ts            # writes test/golden/corpus.json (inputs)
test/golden/generate/fetch-upstream.sh     # downloads the pinned otwarchive files, checks each sha256
cd test/golden/generate && bundle install && bundle exec ruby generate.rb   # writes test/golden/sanitize.golden.json
```

`npm run golden` does not regenerate the word-count goldens (`words.rb`); `test/golden/generate/README.md` says how.

The corpus (1,975 cases): synthetic cases for every rule in spec 3 and 6, realistic chapters, textareas and epub chapter
bodies from `KudosTests/Fixtures/`, 1,200 seeded fuzz inputs, and 300 serializations of generated documents (so Ruby itself
judges S15). A test fails if `corpus.json` is stale. Each case records, for `content`, `notes` (equal to `endnotes`, asserted)
and `summary`, either the HTML Ruby produced or the error class it raised, plus the ParagraphMaker stage on its own.

## Public API (`src/index.ts`)

```ts
type Variant = 'content' | 'notes' | 'summary';            // spec 6.6; FIELD_LIMITS gives 510000 / 5000 / 1250

load(html: string, variant: Variant, opts?: { appUrl?: string }): LoadResult
  // { doc, loss: LossReport, sources, cleaned, timing: { cleanMs, buildMs } }   -- the bridge's `load`
parse(html, variant): Node                                  // S14/S15's "parse"
parseCleaned(cleanHtml): Node                               // build only, no AO3 cleaning (S15's check)

serialize(doc, { sources?, head? }): string
serializeDoc(doc, { sources?, head? }): { html, headOffset: number | null }
serializeBlock(node): string                                // canonical text of one top-level block

snapshot(loaded, doc, { head? }): { html, headOffset }      // the bridge's `snapshot`: R1 if doc is unedited, else R2
activate(loaded, htmlOffsetUtf16): { pos, caretFound }      // the bridge's `activate` caret step (7.5)
lint(html, variant): LossReport                             // the bridge's `lint`

sanitizeValue(variant, html, { appUrl?, report? }): string  // same output as AO3's cleaning; throws where AO3 does
schema, SCHEMA_VERSION                                      // ProseMirror schema (6.3 to 6.5)
```

* `LossReport` is spec 6.9. `dropped` counts what AO3 removes (elements with their tag name, attributes by name; an element
  that is removed is counted once, its own attributes are not counted again; comments appear as `#comment`).
  `unwrapped` is attribute-less `span` (schema-level). `preserved` counts raw blocks and inlines. `normalized` counts
  edits that change bytes but not meaning: paragraph-stage restructuring (whitespace strips, splits, wraps, deleted empty
  paragraphs), `rel` on links, relative image URLs made absolute, newline-to-space in text, `<br>` runs split, list-item
  edge whitespace. It is a count of changes, not of characters.
* `sources` (on `LoadResult`) holds the original text, the slice map (S16) and the caret maps. Both are built on first use,
  not at load. Slices are cut from the character-fixed view of the text (spec A: CRLF to LF, `<3` to `&lt;3`), so an edited
  document written back through `serialize` normalizes those and nothing else in untouched blocks.
* `appUrl` is the base for relative `img src` (default `https://archiveofourown.org`; otwarchive's own default config says
  `example.org`, production sets its own value, and the goldens use the production one).
* Errors: `ParseLimitError` (Nokogiri's tree depth of 400 and 400 attributes per element, which raise in AO3 too, and
  `output-size`: a text whose paragraph splits would add more than 4,080,000 characters of copied tags that survive the
  variant's sanitizer (or 16,320,000 counting attributes it drops), e.g. `<b>` 300 deep around tens of thousands of blank lines; AO3 has no such limit but could not store the result) and
  `SanitizerFailure` (an audio/video `src` Ruby's Addressable cannot parse raises in AO3 too). Callers should treat both as
  "Rich Text can't open this text".
* Top-level blocks come out as `raw_block`/`raw_inline` for the Preserved tier (6.2); their `source` is the cleaned HTML
  slice (what AO3 would keep), so S15 holds for them.

## How a load works (6.1)

`sanitizeValue` (string in, string out, Kudos's clean-room reimplementation of AO3's field cleaning, matched to the goldens:
strip, fix bad characters, add paragraphs, sanitize for the field, re-serialize with Nokogiri's HTML5 writer rules) then parse5 again with source
locations, then `build.ts` makes the ProseMirror document. It runs the same parse/serialize round trips AO3 does, because
those round trips are observable.

Files: `html5.ts` (parse5 to a small DOM; Nokogiri-compatible serializer), `dom.ts` (libxml2-like sibling and text-merge
rules), `paragraph-maker.ts`, `sanitize.ts` (Sanitize 6.1.0 behaviour and AO3's extra rules), `addressable.ts` (the URI
behaviour those rules use), `clean.ts`, `schema.ts`, `build.ts`, `serialize.ts`, `sources.ts` (S16 and caret maps),
`decode.ts` (character-reference walker), `load.ts`, `index.ts`.

## Departures from the spec, and why

See the "Departures" list in the part 1 report and the commit messages; the ones a reader of the code needs:

1. **S5.** Text, attribute values, raw sources and pasted HTML write the `s` of every `spacer` that has four `_` on each side as `&#115;` (`____&#115;pacer____`): AO3 deletes the literal marker when it saves (spec A), which would silently eat the writer's text. The escape adds no `_`, so overlapping markers (`____spacer_____spacer____`) cannot re-form one. AO3 stores the escape decoded, so loading also escapes the marker before cleaning (`load.ts`, `sources.ts`): marker text in what is opened stays the writer's text instead of being deleted on the next open, where AO3's own cleaner would delete it. An unedited document is still handed back byte for byte (R1), marker included. On a switch from Rich Text to HTML with no edit the app restores the loaded text itself; on Done, Save or Post from Rich Text it saves the core's snapshot, so there R1 decides and a stored literal marker goes out as stored, as it does from HTML mode. AO3 then deletes it from the writer's text. Escaping it on the way out belongs in the app's AO3 submit path (docs/cleanroom/REVIEW-LATER.md item 37).
2. **S6.** No newline between two sibling blocks that are both `address`, `iframe`, `embed` or `object`: AO3 strips whitespace around every other block but not these, and turns the newline into a `<br>` paragraph. Found by the S15 property test against Ruby.
3. **S9 / empty field.** A document that is one empty plain paragraph serializes to the empty string, so an emptied field stays empty.
4. **Empty block containers** (`<div></div>`, `<blockquote></blockquote>`, an empty list, `<details></details>`) become a preserved raw block rather than gaining an invented empty paragraph.
5. **`details`** is `summary? block*` (AO3 accepts a `details` with no `summary`).
6. **Adjacent `<br>` (S10)** inside a paragraph split it, matching AO3's observed output (three or more add a spacer paragraph); inside a heading or summary a run collapses to one.
7. **Scope of the Preserved tier:** also orphan `li`, `dd`, `dt`, `summary`, and anything the schema has no home for (a block inside `p` or a heading keeps that whole container).
8. **Locality (S16)** cuts slices only where a one-chunk-one-block alignment is verified by reloading the chunk; anything else falls back to canonical output for that block. A blank paragraph between blank lines is written from source only when both neighbours are too.
9. **Caret mapping (7.5)** aligns decoded text characters (ignoring whitespace) between the original parse and the document, instead of carrying source ranges through the cleaner, because the cleaner re-parses its own output. It is exact for text outside Preserved atoms; whitespace-only positions snap to the nearest text. Documents containing `____spacer____` or lone surrogates get no caret map (offsets are not modelled across those edits).
10. **Gumbo versus parse5.** Nokogiri parses with Gumbo; editor-core parses with parse5 (scripting disabled to match Gumbo's `noscript`). The corpus shows no difference in cleaned output. One known difference below the cleaner: Gumbo keeps `<![CDATA[..]]>` inside `<svg>` as a node, parse5 as text; the svg is removed with its contents either way.
11. **IDNA** for non-ASCII embed hosts is approximated (`addressable.ts`); allow-list outcomes are unaffected.

## Known limits

* `normalized` is a change count, not a character count.
* A document whose cleaned form still has an `<a>` nested in an `<a>` (an anchor `raw_inline` inside a link mark) cannot round-trip; the editor's commands must not create it (the generators exclude it).
* Whitespace-only text next to a mark boundary in list items is treated as formatting and trimmed at the item's edges.

## The editor page (part 2b)

The Rich Text canvas the apps load: ProseMirror in a WebView on part 1's schema, the JavaScript side of every bridge call
and event in spec 7.2 (`bridgeVersion = 1`), and the bundle.

```
src/editor/   editor.ts (the EditorView and the bridge operations), render.ts (node and mark views: the schema has no
              toDOM), commands.ts (every FormatCommand and the keys-bar commands), state.ts (FormatState),
              incremental.ts (9.4), verify.ts (7.11), paste.ts (paste, drop, copy, cut), plugins.ts (invariants, caret
              tracking), words.ts (AO3's count, 3.6)
src/bridge/   protocol.ts (calls, argument checks, events, rate limits), transport.ts (Apple and Android), theme.ts
              (CSS variables), events.ts (throttle), main.ts (the page's entry point)
page/         editor.html (the 11 CSP), editor.css
scripts/      bundle.ts: esbuild, deterministic; dist/ = editor.html, editor.css, editor.js, THIRD-PARTY-NOTICES.txt
test-web/     node:test on jsdom (MIT; chosen over happy-dom and linkedom because ProseMirror's view needs a faithful
              Selection, Range and MutationObserver; it has no layout, so tests stub rectangles)
```

### The bridge as implemented

Native calls `window.KudosEditor.call(name, args)` (Apple, `callAsyncJavaScript`) or posts `{id, name, args}` (Android,
answered with `{id, ok, result | error}` through `kudosNative`). Calls run one at a time in arrival order. Every failure
rejects with `{code, message}`: `unknown-call`, `bad-args`, `not-loaded`, `too-large` (part 1's ParseLimitError),
`sanitizer`, `internal`. Events go to `window.webkit.messageHandlers.kudos` (Apple) or `kudosNative.postMessage(JSON)`
(Android), flat: `{type, ...payload}`.

| Call | Args | Result |
|---|---|---|
| `configure` | `{bridgeVersion, schemaVersion, variant, theme?, locale?, labels?, autocorrect?}` | `{bridgeVersion, schemaVersion, bundleVersion}` |
| `load` | `{html, revision}` | `{revision, loss, timing: {parseMs, buildMs, renderMs}}`; read-only, history reset |
| `activate` | `{caret: number \| null, focus}` | `{caretFound}`; with a caret, a hand-off in (an offset in the text HTML mode holds: the loaded text, or the last snapshot after an edited switch out; history starts empty); without one, Rich Text resumes with its history |
| `freeze` | `{}` | `{revision}`; blur, read-only, waits for IME composition (cap 500 ms, then an `error` event `composition-timeout`) |
| `snapshot` | `{caret}` | `{revision, html, caretOffset, words}`; the original bytes when the document is the loaded one (R1) |
| `command` | `{name, attrs}` | `{applied, state: FormatState, paste?}` |
| `lint` | `{html}` | `{loss}` |
| `setTheme` | theme | `{}` |
| `setAppearance` | `{fontFamily, fontSizePx, lineHeight, contentSizeCategory, isAccessibilityCategory, colorScheme, increaseContrast, boldText}` | `{}` |
| `setMirror` | `{enabled}` | `{}`; the HTML mirror's `mirrorBlocks` flow only while enabled |
| `dispose` | `{}` | `{}` |
| `verifySwitch` (alias `verify`) | `{direction: 'richToSource' \| 'sourceToRich', html?}` | `{ok, candidateHtml, reason?}` |

Commands (576c's `FormatCommand`, by case name): `toggleMark {mark: bold|italic|underline|strikethrough|superscript|
subscript|smaller|code}`, `setBlock {block: body|heading|subheading|centred|quote|bulletedList|numberedList|foldOut,
title?}` (the current style again turns it off), `setAlignment {alignment: left|centre|right|justify}`, `setDirection
{direction: leftToRight|rightToLeft}`, `setLink {url}` (http, https, mailto), `unlink`, `insertImage {address,
description, width, height}`, `insertSceneBreak {style: asterism|asterisks|line}`, `insertFootnote`, `openTableInHTML`
(native; applies nothing here), `undo`, `redo`, `clearFormatting`. For the keys bar: `insertText {text}`, `insertQuotes
{open?, close?}`, `moveCaret {by}`, `insertLineBreak`. And `paste {html?, text?}` for a native Paste button.

Events: `ready {bundleVersion, schemaVersion, bridgeVersion}`; `edited {revision}` (no text; at most 4 a second, the last
one always sent); `toolbarState` = FormatState `{marks, block, align, dir, canUndo, canRedo, inLink, linkURL, undoTitle,
redoTitle}` (at most 10 a second, only when it changed); `caretRect {x, y, width, height, block}` (page CSS px and the
top-level block index, at most once a frame and only when the caret's line or block changes); `mirrorBlocks` (splices of
the HTML mirror, only while `setMirror {enabled: true}`); `paste {loss, words, kind}`; `error {code, message}`. The full
contract, as reconciled with the native side in T-576i, is spec §7.2 rev 3; `test/bridge-fixtures/bridge.json` is a
recorded session both sides test against (regenerate with `node test-web/bridge-fixtures.ts`).

### Choices worth knowing

* **Rendering.** Semantic elements (`strong`, `em`, real `h1`-`h6`, `a href`) for VoiceOver; `class` is never rendered;
  alignment and direction are the `align` and `dir` attributes; `hr` is drawn as a centred ⁂; fold-outs show open while
  editing (`data-open` keeps AO3's state); preserved HTML is a locked chip with its tag and a text preview; remote
  images are placeholders naming the host (OD2; the CSP would block them anyway). Atoms carry `contenteditable=false`.
* **No HTML string reaches the page.** Paste and drop run through part 1's `load` (parse5 and Kudos's AO3-compatible cleaning) and
  insert the document it builds; copy and cut write our own serializer's HTML. A test counts `innerHTML` writes.
* **Invariants kept O(edit).** An implicit list paragraph that moves out of a list becomes `<p>`; two adjacent breaks split
  the paragraph (matching AO3's observed output), or collapse in a heading or fold-out title.
* **The switch check is O(edited blocks)** (verify.ts): the slice layout is proven once per load, then each block rich
  mode writes itself is reparsed with its neighbours, cached per block. Leaving Rich Text it costs under a millisecond for
  a typical edit of the 510,000-character fixture. Equality is modulo the edge-space trim the builder applies to list
  items (a typed trailing space in `<li>` collapses in HTML).
* **The way back without a reparse.** After an edited switch out, HTML mode holds the snapshot; `activate` maps its caret
  through the incremental serializer (binary search inside one block).
* **Footnotes** are an anchor pair AO3 keeps: `<a href="#fnN" name="fnrefN"><sup>N</sup></a>` at the caret and
  `<p><a href="#fnrefN" name="fnN">N.</a> </p>` at the end, with the caret in the note. Numbers follow insertion order.

### Changes made to part 1's files (part 1's owner released them)

* `sources.ts`: each chunk is reloaded with a sentinel paragraph after it, so a slice that leaks an open element into the
  next block (`<p><b>a</p><p>b</b></p>`) is refused.
* `serialize.ts`: with the head inside a text node the halves were escaped separately, so a `____spacer____` the head cut
  was written raw (AO3 would delete it on save); now escaped whole. New `serializeBlockAt(node, head)`.
* `unit.test.ts`: accepts the `&#95;` a head may now sit before. `package.json`: new dependencies, `bundle`, `test:web`,
  and `npm test` runs `test-web/` too. `tsconfig.json`: includes `test-web` and `scripts`.

### Open issues

* **S15 on loaded input** (T-576g). AO3's cleaning is not idempotent on some preserved HTML (saving its own output
  again wraps an orphan `<dd>` or `<li>` in `<p>`, for example), so a preserved source can come back from a reparse with
  different bytes. Rich Text writes preserved HTML unchanged and AO3 then does to it what it does to the same text
  saved from HTML mode, so the switch check compares preserved sources at AO3's fixed point (`verify.ts`). That took
  S15 failures on the loaded corpus from 590 to 77 (26 inputs in three variants); `test-web/s15-loaded.test.ts` lists
  them by name: all fuzz or synthetic, each a structural change (orphan `<li>`/`<dd>` content, nested anchors, the
  parser's depth limit). The switch check refuses those, so Rich Text can't open them and nothing is lost.
* **The slice layout** of some fuzz documents (foster parenting out of broken tables) does not reassemble; those fall
  back to a full reparse per switch.
* Licences: dependencies must be permissive (MIT, BSD, ISC, Apache-2.0; the owner's reading of "MIT only",
  2026-11-26). `entities` (parse5's dependency) is BSD-2-Clause, the one bundled package that is not MIT; its licence
  text is in `THIRD-PARTY-NOTICES.txt` with the others.
* Android events are flat (`JSON.stringify(event)`), the same protocol as Apple (spec §7.2 rev 3). Untested until E5.
