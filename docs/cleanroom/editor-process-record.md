# Editor cleaning code: clean-room process record

Writer: a Claude session started only for this piece, working in a cloud container. Date: 2026-12-13. All times
are UTC.

## Inputs and limits

- Only branch read: `claude/cleanroom-editor-inputs` (commit 1044447), cloned with
  `git clone --depth 1 --single-branch --branch claude/cleanroom-editor-inputs`, so no other branch and no history
  was ever on disk.
- Not opened: any other branch (including `claude/rd-license-editor`), any older commit or log of editor-core, the
  project's shared files, notes or memory, other threads, the otwarchive (AO3) source or its sanitizer
  configuration, the Ruby files that used to sit in this repository, and archiveofourown.org.
- The only outside source code read is the published source of three permissive gems that the spec names as
  allowed: sanitize 6.1.0 (MIT), uri 1.1.1 (BSD-2-Clause) and addressable 2.9.0 (Apache-2.0). Each was downloaded
  as a .gem from rubygems.org into its own folder outside the repository. No code was copied from them; they were
  read to reproduce their behaviour, which the spec asks for (D, D.6).

## Everything opened, in order

| Time | Opened | Why |
| --- | --- | --- |
| 03:12 | GitHub repository cidy02/kudos-ao3-reader (attached to the session) | to clone the inputs branch |
| 03:13 | clone of `claude/cleanroom-editor-inputs` only | the brief's only input |
| 03:13 | README-CLEANROOM.md, docs/clean-room/editor-v2-spec.md | the instructions and the spec (source of truth) |
| 03:13 | `npm ci` in editor-core (packages from the npm registry as pinned in package-lock.json: parse5, prosemirror-*, typescript, fast-check, jsdom and their dependencies) | to run the tests |
| 03:14 | editor-core/package.json, tsconfig.json, src/dom.ts, src/html5.ts, src/ruby.ts, src/index.ts, src/load.ts, src/sources.ts | the existing helpers the spec says to use, and the imports my files must satisfy |
| 03:14 | test/golden.test.ts, test/golden/corpus.ts, test/unit.test.ts, test-web/words.test.ts, test/paste-fixtures/expected.json, test/bridge-fixtures | the tests the spec names, and how the report is checked |
| 03:14-03:35 | test/golden/sanitize.golden.json, corpus.json, words.golden.json, words-cases.json (printed case by case) | to compare my output with the expected output |
| 03:20 | https://rubygems.org/downloads/sanitize-6.1.0.gem: lib/sanitize.rb, lib/sanitize/config.rb, lib/sanitize/transformers/clean_element.rb, clean_comment.rb, clean_doctype.rb, clean_cdata.rb, LICENSE | Sanitize's walk order, element and attribute cleaning, protocol check (D) |
| 03:21 | https://rubygems.org/downloads/uri-1.1.1.gem: lib/uri/rfc3986_parser.rb, generic.rb (initialize, ports, query=, fragment=, merge, merge_path, to_s), http.rb, https.rb, ftp.rb, mailto.rb, common.rb, BSDL | `URI.join` for img src (D.2) |
| 03:21 | https://rubygems.org/downloads/addressable-2.9.0.gem: lib/addressable/uri.rb (parse, initialize and setters, validate, normalize and the normalized_* readers, normalize_component, encode_component, unencode, normalize_path, to_s, constants) | URL matching for embeds (D.3) and the media URL check (D.4) |

Scratch scripts that compare my output with the goldens were kept in /tmp and are not part of the commit.

## What I wrote and why

All new files start with the clean-room header line the spec requires, and all are inside editor-core/src.

- `src/words/index.ts` (03:14-03:19), spec E: `countText`, `countWords`, `countNode`. Words are runs of letters,
  marks, digits and connectors; each Han, Hiragana, Katakana or Thai character counts alone; apostrophes and hyphens
  join words and `--` splits them. Result: 0 mismatches against the word goldens.
- `src/paragraph-maker.ts` and `src/clean.ts` (03:14-03:19), spec A, B, C: character fixes, the paragraph stage
  (trim, newlines to breaks and boundaries, runs of breaks, wrapping inline runs, splitting at boundaries) and the
  `sanitizeValue` pipeline. Result: 0 mismatches of 1,960 paragraph goldens.
- `src/addressable.ts` (03:21-03:30), spec D.2, D.3, D.4, D.6: `joinUrl` reproduces `URI.join(base, ref).to_s`
  (uri 1.1.1) including its invalid-URI errors; `parseUrl` and `normalizeUrl` reproduce Addressable 2.9.0's
  `parse` and `normalize.to_s` including its errors.
- `src/sanitize.ts` (03:25-03:33), spec D: the top-down walk, element and attribute allowlists per variant,
  removal with or without contents, the whitespace elements, protocol checks, `rel="nofollow"`, comments and
  doctypes, and the custom rules: class tokens, `details open`, absolute img src, embedded players, audio and video,
  and the report.
- Final results: `sanitize_value` matches every golden for content, notes and summary (1,975 cases each).

## Decisions where the spec was unclear

- Paragraphs: decided from the goldens. A literal `</myroot>` in the input drops what follows (the stage parses
  inside a wrapper element named `myroot`); literal `<split>` and `<split long>` elements act as boundaries and lose
  their contents; inside `<title>` a boundary is the literal text `<split>`; a no-break space is not absorbed into
  the whitespace around a newline; an empty `<p>` inside an inline run is kept, and rule 8 removes only empty
  paragraphs at container level and a paragraph emptied by a split; a boundary first in an element goes before it,
  last goes after it, in the middle splits it; the split happens at the outermost `<p>`. Rule 6 (moving blocks out
  of paragraphs) never changes any golden, so it is not implemented.
- Embeds (D.3): the walk visits an `object` before its children, and `object` is not on the allowlist, so it is
  always removed first and its `param` elements are then no longer inside an object. So the param-in-object path
  can never run; it is not implemented, and an `embed` inside an object is handled as a standalone embed (the
  goldens agree). Source starts are compared literally and case-sensitively, at the start of the string or of a
  line. A removed `allow` counts in `report.attributes`, like any other removed attribute.
- Media (D.4): audio, video, source and track are on the content allowlist with the attributes allowed on every
  element merged in, like the other elements. The `SanitizerFailure` check applies to the `src` of audio and video
  only: the golden for `<source src="javascript:x">` inside audio expects no error.
- Class (D.2): split on ASCII whitespace; a value that lost tokens counts once in `report.attributes.class` when the
  rule runs, even if the element is removed later.
- URLs (D.6): IPv6 literals are checked with the uri gem's grammar written out in full; internationalized hosts
  use NFKC plus lowercasing, as the spec allows.
- `SanitizerFailure` sets its `name` too, so its constructor name and its printed name are both `SanitizerFailure`.

## Tests run in the container

Node v22.23.5 (the package asks for 24 or later; everything ran). Command:
`node --experimental-strip-types --test test/*.test.ts test-web/*.test.ts` gave 159 of 160 passing, including
test/golden.test.ts (paragraph stage and all three `sanitize_value` variants, 1,975 cases each) and
test-web/words.test.ts. The one failure is "corpus.json is what corpus.ts generates": it reads
`KudosTests/Fixtures` at the repository root, which the inputs branch does not contain, so it cannot pass there
and does not involve my files. `npx tsc --noEmit` passes.
