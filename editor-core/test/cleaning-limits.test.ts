import { test } from 'node:test';
import assert from 'node:assert/strict';
import fc from 'fast-check';
import { fixBadCharacters, newReport, paragraphStage, sanitizeValue } from '../src/clean.ts';
import { protocolOf } from '../src/sanitize.ts';
import { strip } from '../src/ruby.ts';
import { ParseLimitError } from '../src/html5.ts';
import { load } from '../src/load.ts';

// Guards against work that grows with the square of the input. The bounds are generous: each case takes a few
// milliseconds to about a hundred on a laptop, and took seconds before.

test('paragraph splitting is linear: 20,000 boundaries inside one <b> finish well under a second', () => {
  const n = 20_000;
  const t = performance.now();
  const out = paragraphStage('<b>' + 'word word\n\n'.repeat(n));
  const ms = performance.now() - t;
  assert.equal(out, Array(n).fill('<p><b>word word</b></p>').join('\n'));
  assert.ok(ms < 1_000, `${ms} ms`);
});

test('the protocol check is linear in leading whitespace (200,000 spaces)', () => {
  const spaces = ' '.repeat(200_000);
  const t = performance.now();
  assert.equal(protocolOf(spaces), null);
  assert.equal(protocolOf(spaces + 'javascript:x'), 'javascript');
  const out = sanitizeValue('content', `<a href="${spaces}">l</a> <a href="${spaces}javascript:alert(1)">m</a>`);
  const ms = performance.now() - t;
  assert.equal(out, '<p><a href="" rel="nofollow">l</a> <a rel="nofollow">m</a></p>');
  assert.ok(ms < 1_000, `${ms} ms`);
});

test('protocolOf: leading ASCII whitespace skipped, colon or its references end it, / or # first means none', () => {
  assert.equal(protocolOf(' \t\nHTTP://x'), 'HTTP');
  assert.equal(protocolOf('java&#0058;script'), 'java');
  assert.equal(protocolOf('java&#X03A;script'), 'java');
  assert.equal(protocolOf('java&#59;script'), null);
  assert.equal(protocolOf('/a:b'), null);
  assert.equal(protocolOf('a#b:c'), null);
  assert.equal(protocolOf(' http:x'), ' http');
});

test('Ruby strip is linear on a long whitespace run in the middle', () => {
  const s = 'x' + ' '.repeat(200_000) + 'y';
  const t = performance.now();
  assert.equal(strip(` \t${s}\v\0`), s);
  assert.ok(performance.now() - t < 1_000);
});

test('fixBadCharacters leaves no ____spacer____, even one formed by taking another out', () => {
  assert.equal(fixBadCharacters('x____spa____spacer____cer____y'), 'xy');
  assert.equal(fixBadCharacters('<____spa____spacer____cer____3'), '&lt;3');
  const nested = '____spa'.repeat(30_000) + '____spacer____' + 'cer____'.repeat(30_000);
  const t = performance.now();
  assert.equal(fixBadCharacters(`a${nested}b`), 'ab');
  assert.ok(performance.now() - t < 1_000);
});

test('fixBadCharacters removes placeholders as whole left-to-right passes repeated until none is left', () => {
  // The reference: Ruby-style global replace, repeated while the text still holds the placeholder (spec A note).
  const S = '____spacer____';
  const passes = (s: string) => { while (s.includes(S)) s = s.replaceAll(S, ''); return s; };
  assert.equal(fixBadCharacters('____spacer____spacer____'), 'spacer____');
  assert.equal(fixBadCharacters('a____spacer_____spacer____b'), 'a_spacer____b');
  // where the order shows: taking out one leftmost placeholder at a time would give 'spacer____'
  assert.equal(fixBadCharacters('_____spacer_______spacer____spacer____'), '____spacer');
  // every string of up to 7 pieces, then random longer ones
  const pieces = ['_', '____', 'spacer', 'spa', 'cer', 'x'];
  const all = (n: number, pre: string, out: string[]) => { out.push(pre); if (n) for (const p of pieces) all(n - 1, pre + p, out); return out; };
  for (const s of all(7, '', [])) assert.equal(fixBadCharacters(s), passes(s), JSON.stringify(s));
  fc.assert(fc.property(fc.array(fc.constantFrom(...pieces, '__', 's', '____spacer____', '____spa', 'cer____'), { maxLength: 60 }), (a) => {
    const s = a.join('');
    assert.equal(fixBadCharacters(s), passes(s));
  }), { seed: 1214, numRuns: 30_000 });
  // many removal sites per pass, many passes: still fast
  const wide = ('____spa'.repeat(200) + '____spacer____' + 'cer____'.repeat(200) + '_spacer____').repeat(300);
  const want = passes(wide);
  const t = performance.now();
  assert.equal(fixBadCharacters(wide), want);
  assert.ok(performance.now() - t < 1_000, `${performance.now() - t} ms`);
});

test('a class of only U+FEFF is not blank: it becomes class="" and is counted', () => {
  const report = newReport();
  assert.equal(sanitizeValue('content', '<p class="﻿">x</p>', { report }), '<p class="">x</p>');
  assert.equal(report.attributes.class, 1);
  const blank = newReport();
  assert.equal(sanitizeValue('content', '<p class=" \u00a0\u3000">x</p>', { report: blank }), '<p class=" \u00a0\u3000">x</p>');
  assert.equal(blank.attributes.class, undefined);
});

test('paragraph splits that would copy deep nesting into tens of MB fail fast with ParseLimitError(output-size)', () => {
  // 300 nested <b> around 33,333 blank lines: each split copies all 300, about 70 MB of tags (over a minute before).
  const value = '<b>'.repeat(300) + 'x\n\n'.repeat(33_333);
  const t = performance.now();
  assert.throws(() => sanitizeValue('content', value), (e: unknown) => e instanceof ParseLimitError && e.code === 'output-size');
  assert.throws(() => load(value, 'content'), ParseLimitError);
  assert.ok(performance.now() - t < 2_000, `${performance.now() - t} ms`);
  // the same nesting with few boundaries, and many boundaries with shallow nesting, still clean
  assert.ok(sanitizeValue('content', '<b>'.repeat(300) + 'x\n\n'.repeat(100)).length > 0);
  assert.equal(sanitizeValue('content', '<b>' + 'x\n\n'.repeat(33_333)).split('<p>').length - 1, 33_333);
});

test('the output-size limit counts only attributes the variant keeps, with a wider cap on everything copied', () => {
  // a long style the sanitizer drops, around 4,200 short paragraphs: about 4.3 MB of copies before the sanitizer, but
  // a cleaned value of a few hundred KB, so it cleans
  const style = 'color: red; font-family: Georgia, serif; '.repeat(25);
  const value = `<span style="${style}">` + 'Short line of text here.\n\n'.repeat(4_200) + '</span>';
  const out = sanitizeValue('content', value);
  assert.equal(out.split('<p>').length - 1, 4_200);
  assert.ok(!out.includes('style'));
  assert.ok(load(value, 'content').doc.childCount >= 4_200);
  // the paragraph stage alone keeps the style, so there the copies count
  assert.throws(() => paragraphStage(value), (e: unknown) => e instanceof ParseLimitError && e.code === 'output-size');
  // a kept attribute that long still counts
  const titled = `<span title="${style}">` + 'Short line of text here.\n\n'.repeat(4_200) + '</span>';
  assert.throws(() => sanitizeValue('content', titled), (e: unknown) => e instanceof ParseLimitError && e.code === 'output-size');
  // so does a dropped one so long that the stage's own output would run to gigabytes
  const huge = `<span style="${'x'.repeat(100_000)}">` + 'y\n\n'.repeat(30_000);
  const t = performance.now();
  assert.throws(() => sanitizeValue('content', huge), (e: unknown) => e instanceof ParseLimitError && e.code === 'output-size');
  assert.ok(performance.now() - t < 1_000, `${performance.now() - t} ms`);
});
