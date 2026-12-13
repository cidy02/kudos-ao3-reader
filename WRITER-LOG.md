# WRITER-LOG: AO3WordCounter (clean-room)

The full record, with times, is `docs/cleanroom/wordcounter-process-record.md`. In short:

## Opened outside my inputs

- No web pages. No files outside the inputs branch, except my own scripts in `docs/cleanroom/wordcounter-tools/`.
- Tried to download a Swift toolchain from download.swift.org: refused by the network, nothing downloaded.
- Used tools already in the container: Ruby 3.3.6 (its regex engine, for Unicode script and word classes) and
  Python 3.13 with BeautifulSoup 4.15.0 and lxml 6.1.3 (as an HTML parser in the check harness). Nothing installed.

## How I checked

`docs/cleanroom/wordcounter-tools/check.py` applies the spec's rules to the goldens. Hand-written cases: 88 of 94
match; the 6 that differ are exactly the test's `rawOnlyDifferences`. Stored content: 1,969 checked, 0 differ.
The Swift tests were not run (no toolchain in this container).

## Spec wrong or missing

- No Unicode version named for the scripts; I used 15.0.0 (Ruby's).
- Order of rule 1 and rule 2 when an apostrophe sits between hyphens is unstated; I follow the listed order.
- `theEditorCountIsAO3s` depends on `WritingWordCount`, which isn't in the inputs.
