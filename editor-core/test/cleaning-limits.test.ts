import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fixBadCharacters, newReport, paragraphStage, sanitizeValue } from '../src/clean.ts';
import { protocolOf } from '../src/sanitize.ts';
import { strip } from '../src/ruby.ts';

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

test('a class of only U+FEFF is not blank: it becomes class="" and is counted', () => {
  const report = newReport();
  assert.equal(sanitizeValue('content', '<p class="﻿">x</p>', { report }), '<p class="">x</p>');
  assert.equal(report.attributes.class, 1);
  const blank = newReport();
  assert.equal(sanitizeValue('content', '<p class=" \u00a0\u3000">x</p>', { report: blank }), '<p class=" \u00a0\u3000">x</p>');
  assert.equal(blank.attributes.class, undefined);
});
