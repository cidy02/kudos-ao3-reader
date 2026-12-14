# editor-core performance (regression guard)

Spec 6.10 and 9.1: timings for a 510,000-character chapter, recorded so a future change that makes parsing or serializing
much slower is noticed. These are Node numbers on a laptop, **not device budgets** (B4, B8, B10, B11 are measured on
devices in E3). `test/perf.test.ts` fails if load exceeds 15 s or a canonical serialize exceeds 3 s, which is far above
these numbers on purpose: it catches an accidental quadratic, not a few percent.

The fixture (`test/fixture.ts`, seeded, exactly 510,000 characters) follows 9.1: paragraphs of 40 to 120 words, about 5%
formatted runs, blockquotes, lists, `hr`, one table, one work-skin `div`, non-Latin text. `html` is `<p>`-wrapped, `plain`
is blank-line-separated text that AO3 paragraphs itself.

Run `npm run perf`. Recorded 2026-12-14 on Node v22.23.5, linux/x64 (a cloud container, slower than the Apple silicon
laptop of earlier recordings), one run, cold JIT:

| Step | html fixture | plain fixture |
|---|---:|---:|
| clean: AO3-compatible cleaning (paragraph stage + sanitizer) | 182 ms | 111 ms |
| load: clean + parse5 + build document | 233 ms | 214 ms |
| serialize the whole document, canonical | 14 ms | 4.2 ms |
| serialize, no edit, with source slices (first call computes locality) | 74 ms | 220 ms |
| serialize after one edit (slices for untouched blocks) | 1.2 ms | 0.8 ms |
| snapshot with no edit (original bytes, caret map built on first use) | 155 ms | 130 ms |
| activate / caret offset to position (first / map cached) | 0.2 / <0.1 ms | 0.1 / <0.1 ms |

Top-level blocks: 1,190 (html), 1,179 (plain). Locality (slices) and the caret map are computed on first use and cached
per load, so they are off the load path and off the keystroke path.

## The editor page (part 2b)

`npm run bundle` (2026-12-14): `editor.js` 495,927 B minified, 152,050 B gzip at level 9 (parse5 142 KB, editor-core
115 KB, prosemirror-view 99 KB, prosemirror-model 45 KB, prosemirror-transform 32 KB, entities 27 KB, the rest 39 KB);
`editor.css` 7,149 B; `editor.html` 680 B. It ships inside the app and is never downloaded.

`node test-web/perf.ts`, 2026-12-14, Node v22.23.5, linux/x64 (cloud container), html fixture (510,000 characters,
1,190 blocks), one run:

| Step | Time |
|---|---:|
| load (part 1: clean + parse5 + build) | 315 ms |
| word count, first (every block once) / again (cached per block) | 21 ms / 0.1 ms |
| snapshot after one edit, first (part 1's locality computed) | 93 ms |
| snapshot after the next keystroke (one block re-serialized) | 1.5 ms |
| switch check leaving Rich Text, one edited block | 2.6 ms |
| switch check leaving HTML, fresh preload (computes locality) | 82 ms |
| caret through the serializer after a switch back (first use builds part 1's caret map) | 123 ms |

`test-web/roundtrip.test.ts` fails if a checkpoint after a keystroke exceeds 16 ms (B4) at p95, or if the switch check
after one edit reparses more than the edited block or exceeds 500 ms (B11's 150 ms is a device budget; under the full
parallel test run the check has been seen at 170 ms). These are Node numbers, not device budgets.

`test/scan.test.ts` and `test/cleaning-limits.test.ts` hold 200,000-character adversarial inputs (long whitespace runs,
brace-less `<style>` blocks, many-line URL authorities, deep nesting around many blank lines) to under a second or a
fast `ParseLimitError`; before the 2026-12-14 fixes each took 9 to 32 s here (the deep nesting about 70 s).
