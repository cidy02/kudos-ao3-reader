# Kudos word counter (AO3-compatible): behaviour specification (clean-room)

Spec author: the Kudos licence thread (Claude), 2026-12-13. The author has read the old code. The writer must not.

## What this is

Kudos shows writers a word count that must equal the count AO3 prints after posting. This document describes the
counting rules from the outside. The golden files record AO3's own counts for about 2,000 inputs; where this
document and a golden disagree, the golden is right.

## Rules for the writer

- Read only the files you were given. Do not open any other branch, git history, folder in the shared project
  space or app bundle, and never look for or read otwarchive (github.com/otwcode/otwarchive) or any earlier
  Kudos word counter. Never open archiveofourown.org.
- Keep `WRITER-LOG.md`: every web page and file outside your inputs that you opened, and anything you downloaded.
- Start the file with:
  `// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.`

## What to write

One Swift file, `kudos-ao3-reader/Models/AO3WordCounter.swift` (iOS 17+, Swift 6, the app already depends on
SwiftSoup). The app calls these names, so they are fixed:

```swift
nonisolated enum AO3WordCounter {
    struct Breakdown: Equatable, Sendable { let total: Int; let scriptCharacters: Int }
    static func count(_ html: String) -> Int          // measure(html).total
    static func measure(_ html: String) -> Breakdown
    static func countText(_ text: String) -> Int      // measureText(text).total
    static func measureText(_ text: String) -> Breakdown
}
```

## Counting plain text: `measureText`

1. Two hyphens in a row count as an em dash (so `Stop--now` is two words, `wait---no` is two).
2. The apostrophes `'`, `’`, `‘` and the hyphen `-` are ignored, so "don't", "‘quote’" and "well-known" are one
   word each.
3. Each character in the Han, Hiragana, Katakana or Thai scripts is one word on its own.
4. Each maximal run of other word characters is one word. Word characters are Unicode Alphabetic, combining marks
   (General Category M), decimal digits (Nd), connector punctuation (Pc) and Join_Control (ZWNJ U+200C, ZWJ
   U+200D). So `Ⓐ`, `Ⅷ` and fullwidth `０` are words; `²` and `①` are not; `a`+ZWNJ+`b` is one word.
   A run stops at a character from rule 3: `東京でcoffee` is four words.
5. Everything else (spaces, punctuation, symbols) separates words and is not counted.

`scriptCharacters` is how many characters matched rule 3. `total` is all words.

## Counting HTML: `measure`

- The empty string is 0 words.
- The HTML is parsed as a body fragment with SwiftSoup. Only text nodes count: tags, attribute values, comments,
  and the contents of `script` and `style` (which SwiftSoup keeps as data, not text) are not words. Entities count
  as the characters they stand for (`caf&eacute; &amp; tea` is two words).
- Each text node is counted on its own and the results added, so `<b>foo</b>bar` is two words.
- If SwiftSoup cannot parse the input, count the raw string as plain text.
- Linear time in the input; callers run whole chapters off the main thread.

## Inputs you get

- This spec.
- `KudosTests/AO3WordCounterTests.swift` and `KudosTests/AO3WordCounterGoldenTests.swift` (the tests your file
  must pass).
- `editor-core/test/golden/words.golden.json`, `words-cases.json` and `sanitize.golden.json` (AO3's recorded
  counts; program output, not code).

## Done means

- Both test files pass on the Mac (`xcodebuild test -only-testing:KudosTests/AO3WordCounterTests
  -only-testing:KudosTests/AO3WordCounterGoldenTests`). You can't run Xcode in your container, so before handing
  over, check your rules against `words.golden.json` with any tool you have (for example a short script that
  applies the same rules to `words-cases.json`), and say in `WRITER-LOG.md` how you checked.
- `WRITER-LOG.md` lists anything opened outside your inputs, and anything in this spec that was wrong or missing.
