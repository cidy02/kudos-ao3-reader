import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fixBadCharacters, paragraphStage, sanitizeValue } from '../src/clean.ts';
import { SanitizerFailure } from '../src/sanitize.ts';
import { buildCorpus, s15Documents } from './golden/corpus.ts';
import { parseCleaned } from '../src/load.ts';
import type { Variant } from '../src/sanitize.ts';

const here = dirname(fileURLToPath(import.meta.url));
const golden = JSON.parse(readFileSync(join(here, 'golden/sanitize.golden.json'), 'utf8'));
const corpus = JSON.parse(readFileSync(join(here, 'golden/corpus.json'), 'utf8'));
const inputs = new Map<string, string>(corpus.cases.map((c: any) => [c.id, c.input]));

test('corpus.json is what corpus.ts generates (regenerate with: node test/golden/make-corpus.ts)', () => {
  assert.deepEqual(JSON.parse(JSON.stringify(buildCorpus(resolve(here, '../..')))), corpus);
});

test('golden file covers the corpus', () => {
  assert.deepEqual(golden.cases.map((c: any) => c.id), corpus.cases.map((c: any) => c.id));
});

const attempt = (f: () => string): { html: string } | { error: string } => {
  try { return { html: f() }; } catch (e) { return { error: (e as Error).constructor.name }; }
};

/** The JS error class each Ruby error recorded in the goldens corresponds to (spec C.4, D.4). */
const RUBY_ERRORS: Record<string, string> = {
  ArgumentError: 'ParseLimitError', // Nokogiri's tree-depth and attribute limits
  'Addressable::URI::InvalidURIError': 'SanitizerFailure', // a media src that Addressable cannot parse
};
const jsErrorFor = (ruby: string): string => {
  const js = RUBY_ERRORS[ruby];
  assert.ok(js, `no JS error class mapped for the Ruby error ${ruby}`);
  return js;
};

test('every Ruby error in the goldens has a JS error class', () => {
  for (const g of golden.cases) {
    if (g.paragraphs.startsWith('!')) jsErrorFor(g.paragraphs.slice(1));
    for (const v of ['content', 'notes', 'summary']) if ('error' in g[v]) jsErrorFor(g[v].error);
  }
});

// Gumbo keeps <![CDATA[...]]> inside <svg> as a node; parse5 turns it into text. The svg is removed with its contents by
// the sanitizer either way, so the full pipeline matches (the sanitizeValue tests below cover it).
const KNOWN_STAGE_DIFFERENCES = new Set(['cdata-svg']);

test('the paragraph stage reproduces every golden', () => {
  const bad: string[] = [];
  for (const g of golden.cases) {
    const input = inputs.get(g.id)!;
    if (input.trim() === '') continue;
    let got: string;
    try { got = paragraphStage(input); } catch (e) { got = `!${(e as Error).constructor.name}`; }
    if (KNOWN_STAGE_DIFFERENCES.has(g.id)) continue;
    const want = g.paragraphs.startsWith('!') ? `!${jsErrorFor(g.paragraphs.slice(1))}` : g.paragraphs;
    if (got !== want) bad.push(`${g.id}\n  input:    ${JSON.stringify(input).slice(0, 300)}\n  expected: ${JSON.stringify(want).slice(0, 300)}\n  got:      ${JSON.stringify(got).slice(0, 300)}`);
  }
  assert.equal(bad.length, 0, `${bad.length} mismatches\n` + bad.slice(0, 8).join('\n'));
});

for (const variant of ['content', 'notes', 'summary'] as Variant[]) {
  test(`sanitizeValue(${variant}) reproduces every golden`, () => {
    const bad: string[] = [];
    for (const g of golden.cases) {
      const input = inputs.get(g.id)!;
      const want = g[variant];
      const got = attempt(() => sanitizeValue(variant, input));
      const same = 'error' in want
        ? 'error' in got && got.error === jsErrorFor(want.error)
        : 'html' in got && got.html === want.html;
      if (!same) bad.push(`${g.id}\n  input:    ${JSON.stringify(input).slice(0, 300)}\n  expected: ${JSON.stringify(want.html ?? 'ERR ' + want.error).slice(0, 400)}\n  got:      ${JSON.stringify('html' in got ? got.html : 'ERR ' + got.error).slice(0, 400)}`);
    }
    assert.equal(bad.length, 0, `${bad.length} of ${golden.cases.length} mismatches\n` + bad.slice(0, 10).join('\n'));
  });
}

test('a media src Addressable cannot parse makes sanitizeValue throw SanitizerFailure (content only)', () => {
  const bad = ['<video src="https://clips.example:8o/v.mp4"></video>', '<audio src="tunes.example:pt/a.ogg"></audio>'];
  for (const html of bad) {
    assert.throws(() => sanitizeValue('content', html), SanitizerFailure);
    assert.equal(sanitizeValue('notes', html), ''); // notes and summaries drop media before any check
  }
  assert.doesNotThrow(() => sanitizeValue('content', '<audio src="https://tunes.example:8443/a.ogg"></audio>'));
});

test('fixBadCharacters drops lone surrogates (not representable in the JSON corpus)', () => {
  assert.equal(fixBadCharacters('a\ud800b\udc00c\u{1f600}'), 'abc\u{1f600}');
});

test('S15 against Ruby: the golden cleaning of every generated document parses back to that document', () => {
  const docs = s15Documents();
  const byId = new Map<string, any>(golden.cases.map((c: any) => [c.id, c]));
  docs.forEach((d, i) => {
    const g = byId.get(`s15-${i}`);
    assert.ok(g && g.content.html !== undefined, `golden for s15-${i}`);
    assert.ok(parseCleaned(g.content.html).eq(d), `s15-${i}: Ruby's cleaning of ${JSON.stringify(inputs.get(`s15-${i}`))} is ${JSON.stringify(g.content.html)}`);
  });
});
