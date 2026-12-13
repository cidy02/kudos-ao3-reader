# Clean-room process record: AO3WordCounter

Writer: a Claude thread session started for this piece only, 2026-12-13 (all times UTC).
Output: `kudos-ao3-reader/Models/AO3WordCounter.swift`, written from
`docs/clean-room/word-counter-spec.md` and the recorded counts. Nothing else was a source.

## What I was told

The project's coordinator session briefed me: implement the word counter from the behaviour spec on
`claude/cleanroom-wordcounter-inputs`, read nothing else in the repository (no other branch, older commit or
history), do not open the project's shared folder, notes, memory or other threads, never read otwarchive or any
existing word counter, never open archiveofourown.org, push only to `claude/cleanroom-wordcounter-work`.

## Everything I opened, in order

| Time (UTC) | What | Why |
|---|---|---|
| 03:12:57 | `git clone --depth 1 --single-branch --branch claude/cleanroom-wordcounter-inputs` of cidy02/kudos-ao3-reader | Get the inputs. Single-branch and depth 1, so no other branch or older commit was downloaded. |
| 03:13:00 | `git log --oneline -3`, `git ls-files` on that clone | See what the branch holds. It has one commit (b92a01b, "Clean-room inputs for the wordcounter writer") and 7 files. |
| 03:13:02 | `README-CLEANROOM.md`, `docs/clean-room/word-counter-spec.md` | The spec, my source of truth. |
| 03:13:10 | `KudosTests/AO3WordCounterTests.swift`, `KudosTests/AO3WordCounterGoldenTests.swift` | The tests my file must pass. |
| 03:13:30 | `editor-core/test/golden/words-cases.json`, `words.golden.json`, `sanitize.golden.json` (structure, the generator metadata, all 94 hand-written cases with their counts) | AO3's recorded counts. |
| 03:14:23 | Tried to fetch a Swift toolchain from download.swift.org | To compile and run the real tests. The network refused the host (HTTP 403); nothing was downloaded. |
| 03:14:40 | Checked locally installed tools: Ruby 3.3.6 (Unicode 15.0.0), Python 3.13 with BeautifulSoup 4.15.0 and lxml 6.1.3 | Already in the container; nothing installed. |
| 03:15 | Ran `wordcounter-tools/script_ranges.rb` (my own script) | Asked Ruby's regex engine which code points have Script Han, Hiragana, Katakana or Thai, and (for the check harness only) which are word characters. |
| 03:16 | Ran `wordcounter-tools/check.py` (my own script) | Applied the spec's rules to every golden input. |

No web pages were opened. No packages were installed. No file outside the inputs branch and my own tools was read.
The session's starting context listed the names of some files in the project's shared folder (one of them is a
word-counter spec); I did not open any of them or anything else there.

## What I wrote and why

- `kudos-ao3-reader/Models/AO3WordCounter.swift`: the counter, with the fixed names from the spec.
  - `measureText` makes one pass over the Unicode scalars, so it is linear. A small state machine handles hyphens:
    a second `-` right after a first makes a dash (separates words); a lone `-` is dropped. `'`, `’` and `‘` are
    dropped. A Han, Hiragana, Katakana or Thai scalar is one word and ends any run. Otherwise a maximal run of word
    characters (Alphabetic, Mn/Mc/Me, Nd, Pc, Join_Control, read from Swift's own `Unicode.Scalar.Properties`) is
    one word, and anything else separates.
  - Swift has no Unicode Script property, so the four scripts are a sorted range table (41 ranges) searched by
    binary search. The table was generated from Ruby's regex engine (Unicode 15.0.0, the version Ruby uses), by my
    own script, which is committed beside this record.
  - `measure` parses with `SwiftSoup.parseBodyFragment`, walks the tree iteratively (no recursion, so deep nesting
    can't overflow the stack), counts each `TextNode`'s whole text on its own and adds the results. `DataNode`
    (script/style) and comments are skipped. A parse error falls back to counting the raw string as text. The empty
    string is 0.
  - `Breakdown` and the private scanner are marked `nonisolated` so they can be used off the main thread even when
    the app's default isolation is the main actor.
- `docs/cleanroom/wordcounter-tools/`: `script_ranges.rb` (generates the range table), `scripts.txt` (its output),
  `check.py` (the check harness).
- `WRITER-LOG.md` at the top level, as the spec asks.

## How I checked (no Xcode here)

`check.py` applies the same rules to the goldens, with character classes from Ruby and BeautifulSoup as a stand-in
for SwiftSoup:

- Hand-written cases (`words-cases.json`, 94): 88 match AO3. The 6 that differ are all on the test's own
  `rawOnlyDifferences` list (`w-script-in-body`, `w-style-in-body`, `w-title-first`, `w-noscript`, `w-template`,
  `w-doctype-html-body`), which the test skips because the parser tree differs from AO3's on raw input.
- Stored (cleaned) content (`sanitize.golden.json` against `words.golden.json` `stored`): 1,969 checked, 0 differ.
  The test needs more than 1,900.
- Both results are the same with Python's own HTML parser and with lxml.

Not run: the Swift tests themselves, because no Swift toolchain could be downloaded. Things only the Mac build can
confirm: that the file compiles against the app's SwiftSoup version (it uses `parseBodyFragment`, `body()`,
`childNodeSize()`, `childNode(_:)`, `TextNode.getWholeText()`), and that SwiftSoup's tree splits text nodes the way
the stand-in parsers did.

## Decisions where the spec was silent

1. Order of rules 1 and 2: the spec lists the double hyphen first, so `--` is found before apostrophes are dropped.
   `-'-` is therefore two lone hyphens with an apostrophe between (all dropped, one word), not a dash. I ran the
   harness with the other order too: the results are identical, so no golden distinguishes the two.
2. Unicode version of the script table: 15.0.0, from Ruby, to match the version the goldens were recorded with
   (Ruby 3.4). Characters added to these scripts later (for example CJK Extension I in 15.1) are not in the table;
   if Swift's newer data calls them Alphabetic they count as a run instead of one each.
3. Characters in the four scripts that are not word characters (for example CJK radicals or Thai `๏`) count as one
   word each, because the spec says each character in those scripts is a word. No golden input contains such a
   character, so this is untested.
4. SwiftSoup's `CDataNode` (if the parser ever makes one) is a kind of `TextNode` and would be counted. AO3 doesn't
   count CDATA, but the test already lists `w-cdata` as a raw-only difference, and cleaned content has no CDATA.

## Spec notes (wrong or missing)

- The spec asks for `WRITER-LOG.md`; the brief asked for this record. Both are here.
- `AO3WordCounterTests.theEditorCountIsAO3s` calls `WritingWordCount.count`, which is not in my inputs. It passes only
  if the app's `WritingWordCount` calls `AO3WordCounter`.
- The spec doesn't name a Unicode version for the scripts (see decision 2).
