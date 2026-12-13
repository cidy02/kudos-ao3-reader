# Process record: editor-core cleaning code rewrite (December 13, 2026)

This file is a factual record of how the five editor-core cleaning files on the branch `claude/rd-license-editor`
(commit 5d00f70c4) were rewritten, and of a similarity check against the code they replace. It includes the gaps.
It is not legal advice, and it does not conclude whether the new code is free of otwarchive's copyright.

## 1. What was replaced

`editor-core/src/clean.ts`, `sanitize.ts`, `paragraph-maker.ts`, `addressable.ts` and `words/index.ts`. Their
headers said "Derived from otwarchive (Organization for Transformative Works), GPL-2.0-or-later". These were a
TypeScript port of otwarchive's `HtmlCleaner#sanitize_value`, `ParagraphMaker`, sanitizer configuration and
transformers, and `WordCounter` (otwarchive commit 452391b6), together with ports of Sanitize 6.1.0 (MIT),
Addressable 2.9.0 (Apache-2.0) and Ruby's uri 1.1.1 (BSD-2-Clause) behaviour.

## 2. Who did what

All the work was done by Claude in a single Claude Duet task thread, in two roles.

**Spec author: the task thread's main Claude session.** Before writing the spec, this session had read in full
the five old files and `editor-core/NOTICE`. It had also read the test files, the golden harness description,
`dom.ts`, `html5.ts`, `ruby.ts`, `load.ts`, `index.ts` and `sources.ts`. It did not read otwarchive's Ruby source
before writing the spec, either the vendored copy in `test/golden/generate/upstream/otwarchive/` or GitHub. It
wrote `docs/clean-room/editor-cleaning-spec.md`, committed on the same branch, unchanged from what the writer
received.

**Writer: a helper agent started by the spec author** (Claude Code's Agent tool, general-purpose type, not a fork).
An agent of this type starts with no conversation history. It receives only the prompt it is given, so it did
not see the spec author's reading or notes through the conversation. It ran in the same container as the spec
author, with the same filesystem and network access.

## 3. What the writer was given

- **Prompt:** told the writer to read the spec and follow it. It set these rules:
  - Never search for, download, open or read otwarchive's source or any port, copy, bundle or git history of it.
  - Read nothing under `/home/user/audit/`, where the old code was.
  - Work only under `/home/user/clean/`.
  - Edit no existing file and install nothing.
  - Fetch only the source of Ruby uri 1.1.1, addressable 2.9.0, sanitize 6.1.0, nokogiri 1.19.4 and parse5.
- **Spec:** `/home/user/clean/SPEC.md`, the same text as `docs/clean-room/editor-cleaning-spec.md`.
- **Workspace:** a copy of `editor-core` at `/home/user/clean/editor-core`, plus `KudosTests/Fixtures` for the
  corpus test. These were deleted from the copy before the writer started:
  - the five old files
  - `NOTICE`, `README.md` and `PERF.md`
  - `dist/` (the old built bundle)
  - `test/golden/generate/` (the golden generator and the vendored otwarchive Ruby)
  - The copy had no `.git` directory.
- **What remained in the copy:** the rest of `src/` (Kudos's own `dom.ts`, `html5.ts`, `ruby.ts` and others,
  first written for the port), every test and golden, `node_modules`, and the corpus fixtures.
  - Some comments in those files describe the old port's approach. For example, `dom.ts` said the cleaning port
    was "written against it, one Ruby call at a time". `test/golden.test.ts` and `test-web/words.test.ts`
    explain parser differences.
  - A search of the copy for "otwarchive" found it in five files, none of them code from it:
    - `test/golden/make-words-cases.ts` and `test-web/words.test.ts`, in comments
    - the generator metadata in both golden JSON files
    - one notice line in `scripts/bundle.ts`

## 4. How the writer was kept apart, and where that falls short

- **Removed from the workspace:** the old files and the vendored otwarchive source were physically absent from
  the writer's workspace.
- **Still reachable on disk:** nothing technically blocked the writer from these. Its rules forbade them.
  - the full Kudos clone with the old files and git history at `/home/user/audit/repo`
  - the old `editor.js` bundle inside that clone
  - the spec author's working notes in the project's shared folder, which name the old modules, their exports
    and line counts, but hold no code
- **Reachable over the network:** the writer could reach GitHub through raw.githubusercontent.com. The old port
  is public there (the Kudos repository is public), and so is otwarchive.
- **Compliance is self-reported.** The writer reported that it read nothing under `/home/user/audit/` and
  nothing from otwarchive or any port. The session's worker process restarted afterwards and no transcript of
  the writer's tool calls was kept, so this cannot be checked independently.
  - What can be checked: the writer's download folder (`/home/user/clean/scratch/ref/`) holds only files from
    Sanitize (`sanitize.rb`, `clean_element.rb`, `clean_comment.rb`, `clean_doctype.rb`), Addressable
    (`addressable_uri.rb`, `idna_pure.rb`) and Ruby uri (`uri_*.rb`).
  - A search of that folder for otwarchive, paragraph_maker, html_cleaner and otw_sanitize found nothing.
- **Same environment, no human wall.** The spec author and the writer are both Claude, in the same task and
  container. Nothing like the separate person or team of a textbook clean room was involved.
- **Training data.** otwarchive's code has been public for years, so any AI writer may have seen it in training.
  No process here can rule that out. The old TypeScript port dates from November 2026, after the model's
  training cutoff, so it is unlikely to be in training data.
- **The spec is detailed.** It describes the required behaviour step by step: the order of the paragraph passes,
  the traversal rules, the allow-lists and the embed host patterns. It was written by someone who had read the
  old port, so it reflects that code's structure, though it contains no code. A spec written only from inputs,
  outputs and the permissive libraries' documentation would be more independent.

## 5. Where the test answers came from

`test/golden/sanitize.golden.json` (1,975 cases) and `test/golden/words.golden.json` were produced by running
otwarchive's own Ruby code (commit 452391b6, Ruby 3.4.13, Nokogiri 1.19.4), not by the old TypeScript port. Their
generator metadata records this. The goldens are output data, and they carry otwarchive's behaviour, quirks
included. The new code was made to match them exactly.

## 6. Similarity check (run December 13, 2026, by the spec author)

**Against the old TypeScript port.** Both versions were tokenized with comments removed. Every identifier was
replaced with one placeholder, so renamed copies would still match.

| File | Old tokens | New tokens | New 12-token windows also in old | Shared runs of 60+ tokens |
| --- | --- | --- | --- | --- |
| clean.ts | 287 | 261 | 41.9% | 1 |
| sanitize.ts | 3,577 | 4,178 | 35.4% | 5 |
| paragraph-maker.ts | 1,773 | 1,955 | 36.6% | 2 |
| addressable.ts | 3,700 | 7,063 | 12.5% | 2 |
| words/index.ts | 465 | 626 | 19.6% | 0 |

The runs of 60 tokens or more, with what they contain:
- `clean.ts`, old 12 to 23 and new 16 to 25: `sanitizeValue`, whose steps the spec lists in order.
- `sanitize.ts`, old 35 to 41 and new 72 to 87: the attribute allow-lists, which are data given in the spec.
- `sanitize.ts`, old 74 to 108 and new 178 to 218 (three runs): the clean-element routine. It follows Sanitize
  6.1.0's MIT `clean_element.rb`, which both versions translate. That covers the whitespace elements, the
  remove-contents check, the protocol test and the `%20`/`%22` replacement table. In form it is the closest part
  to the old file: several lines are near-identical apart from names.
- `sanitize.ts`, old 200 to 205 and new 328 to 333: finding the embed URL from a `movie` param or `src`. This is
  near-identical in form, including the same `} else url = node.attr('src');` line.
- `paragraph-maker.ts`, old 13 to 29 and new 14 to 30: the tag-set lists, which are data given in the spec.
- `addressable.ts`, old 223 to 233 and new 564 to 577: path merging for `URI.join`. Both versions translate
  Ruby uri's BSD-licensed `merge_path`.

The full list of runs of 25 tokens or more is longer: 2 in clean.ts, 23 in sanitize.ts, 14 in paragraph-maker.ts,
12 in addressable.ts and 3 in words/index.ts. Most are imports and signatures fixed by the module contract, data
lists from the spec, and short lines built on the same `dom.ts` calls. The paragraph code also groups children
into runs with the same `{ wrap, nodes }` shape as the old code.

**Against otwarchive's Ruby source.** This used the vendored copy at the same commit, 8 files. Token similarity
across Ruby and TypeScript means little, so every string and regex literal of 6 or more characters in the new
files was checked against the otwarchive files. These literals also appear in otwarchive:
- sanitize.ts: 58
- paragraph-maker.ts: 26
- addressable.ts: 3
- clean.ts: 1
- words/index.ts: 0

All but one of these are written out in the spec: element, attribute and tag-name lists, protocol names, and
embed host names. The one exception is the generic phrase "no match". No otwarchive code structure was compared
line by line, because of the language difference.

## 7. Summary of the facts

- The new files are not textual copies of the old port. Names and wording differ throughout, and a little over a
  third of short token sequences match once names are ignored.
- They follow the old port's structure closely. That is because the spec described the algorithm step by step,
  and because both versions translate the same MIT and BSD library code.
- A few lines are near-identical in form.
- The writer's isolation rested on instructions and on removing files from its workspace, not on technical
  barriers. Its compliance is self-reported.
- Stronger steps, if wanted:
  - an independent spec written only from the goldens and the permissive libraries by an author who never saw
    the port
  - a writer with no network access and no access to the old clone
  - a lawyer's review
- `kudos-ao3-reader/Models/AO3WordCounter.swift`, which describes itself as following otwarchive's WordCounter, is
  outside this rewrite and unchanged.
