// The linear scans of src/scan.ts against the regular expressions they replace (differential, 100,000+ random strings
// per scan from alphabets heavy in what each pattern cares about), and 200,000-character inputs through the places
// that used those expressions, bounded generously: each took seconds (quadratic) before and takes milliseconds now.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  cssRuleMatches, dropCssComments, dropImportant, hasMsoProperty, imageUrlOk, isAsciiSpace, isHtmlSpace, isJsSpace,
  isSpaceOrTab, newlineRuns, trimBy, trimEndBy, trimStartBy, userinfoMatch,
} from '../src/scan.ts';
import { POSIX_SPACE } from '../src/ruby.ts';
import { load } from '../src/load.ts';
import { detectSource, precleanPaste } from '../src/paste/index.ts';
import { normalizeUrl, parseUrl } from '../src/addressable.ts';
import { IncrementalSerializer } from '../src/editor/incremental.ts';
import { layoutIsSound, trimListEdges } from '../src/editor/verify.ts';
import { insertImage } from '../src/editor/commands.ts';
import { EditorState } from 'prosemirror-state';
import { schema } from '../src/schema.ts';

const RUNS = 100_000;

/** Deterministic strings of 0 to 40 pieces drawn from `alphabet` (pieces may be longer than one character). */
function* strings(alphabet: string[], seed: number, count = RUNS): Generator<string> {
  let x = seed >>> 0 || 1;
  const next = () => { x ^= x << 13; x >>>= 0; x ^= x >>> 17; x ^= x << 5; x >>>= 0; return x; };
  for (let k = 0; k < count; k++) {
    const len = next() % 41;
    let s = '';
    for (let i = 0; i < len; i++) s += alphabet[next() % alphabet.length];
    yield s;
  }
}

const WS = [' ', '\t', '\n', '\r', '\f', '\v', '\0', '\u0085', ' ', ' ', ' ', ' ', '​', ' ', ' ', ' ', ' ', '　', '﻿', 'a', 'x', '<', '😀'];
const BRACES = ['{', '}', '{', '}', 'a', 'p.p1', ' ', '\n', ',', '.', ':', ';', '/', '*', '/*', '*/', 'b', ' '];

const time = (f: () => void): number => { const t = performance.now(); f(); return performance.now() - t; };
const linear = (ms: number) => assert.ok(ms < 1_000, `${ms.toFixed(0)} ms`);

test('trim scans match the anchored regexes they replace', () => {
  const cases: [string, (s: string) => string][] = [
    ['[ \\t]+$', (s) => trimEndBy(s, isSpaceOrTab)],
    ['^[ \\t]+', (s) => trimStartBy(s, isSpaceOrTab)],
    ['[ \\t\\r\\n\\f]+$', (s) => trimEndBy(s, isHtmlSpace)],
    ['\\s*$', (s) => trimEndBy(s, isJsSpace)],
    ['^\\s*', (s) => trimStartBy(s, isJsSpace)],
  ];
  for (const [src, scan] of cases) {
    const re = new RegExp(src, src === '\\s*$' || src === '^\\s*' ? 'u' : '');
    for (const s of strings(WS, src.length * 7919)) assert.equal(scan(s), s.replace(re, ''), `${src} on ${JSON.stringify(s)}`);
  }
  const edges = /^[ \t\n\v\f\r]+|[ \t\n\v\f\r]+$/g;
  for (const s of strings(WS, 17)) assert.equal(trimBy(s, isAsciiSpace), s.replace(edges, ''), JSON.stringify(s));
});

test('newlineRuns matches /[[:space:]]*\\n[[:space:]]*/g', () => {
  const re = new RegExp(`[${POSIX_SPACE}]*\\n[${POSIX_SPACE}]*`, 'g');
  for (const s of strings(WS, 23)) {
    const want = [...s.matchAll(re)].map((m) => ({ index: m.index, text: m[0], newlines: m[0].split('\n').length - 1 }));
    assert.deepEqual([...newlineRuns(s)], want, JSON.stringify(s));
  }
});

test('dropImportant matches /\\s*!important$/', () => {
  const alphabet = [...WS, '!important', '!important', '!', 'important', 'bold', ';'];
  for (const s of strings(alphabet, 29)) assert.equal(dropImportant(s), s.replace(/\s*!important$/, ''), JSON.stringify(s));
});

test('the CSS scans match /\\/\\*[\\s\\S]*?\\*\\//g and /([^{}]+)\\{([^{}]*)\\}/g', () => {
  for (const s of strings(BRACES, 31)) {
    assert.equal(dropCssComments(s), s.replace(/\/\*[\s\S]*?\*\//g, ''), JSON.stringify(s));
    assert.deepEqual([...cssRuleMatches(s)], [...s.matchAll(/([^{}]+)\{([^{}]*)\}/g)].map((m) => [m[1], m[2]]), JSON.stringify(s));
  }
});

test('userinfoMatch matches /^([^\\[\\]]*)@/m', () => {
  const alphabet = ['@', '[', ']', '\n', '\r', ' ', ' ', 'a', ':', ' ', '\u0085', 'u'];
  for (const s of strings(alphabet, 37)) {
    const m = /^([^\[\]]*)@/m.exec(s);
    assert.deepEqual(userinfoMatch(s), m ? [m.index, m.index + m[1]!.length] : null, JSON.stringify(s));
    assert.equal(userinfoMatch(s) === null ? s : s.slice(0, userinfoMatch(s)![0]) + s.slice(userinfoMatch(s)![1] + 1), s.replace(/^([^\[\]]*)@/m, ''));
  }
});

test('hasMsoProperty matches /mso-[a-z-]+\\s*:/i', () => {
  const alphabet = ['mso-', 'MSO-', 'Mso-', 'm', 's', 'o', '-', 'a', 'Z', 'ſ', 'K', ' ', '\t', ':', ':', ' ', '﻿', '_', '1', '\n'];
  for (const s of strings(alphabet, 41)) assert.equal(hasMsoProperty(s), /mso-[a-z-]+\s*:/i.test(s), JSON.stringify(s));
});

test('imageUrlOk matches /^https?:\\/\\/[^\\s<>"/]+[^\\s<>"]*$/i', () => {
  const alphabet = ['http://', 'https://', 'HTTPS://', 'http:/', 'a', '/', '/', '<', '>', '"', ' ', ' ', '﻿', '.', 'x'];
  for (const s of strings(alphabet, 43)) assert.equal(imageUrlOk(s), /^https?:\/\/[^\s<>"/]+[^\s<>"]*$/i.test(s), JSON.stringify(s));
});

// ---- 200,000-character inputs through the code that used the expressions ----

const N = 200_000;

test('slice map (sources.blocks) is linear in long space runs with and without newlines', () => {
  for (const run of [' 　'.repeat(N / 2), ' '.repeat(N), ' \t'.repeat(N / 2) + '\n\n' + ' '.repeat(N)]) {
    const loaded = load(`a${run}b\n\nc`, 'content');
    linear(time(() => loaded.sources.blocks));
  }
});

test('list-item edge trim (build and the switch check) is linear in a run of spaces mid-text', () => {
  const html = `<ul><li>a${' \t'.repeat(N / 2)}b </li></ul>`;
  let loaded!: ReturnType<typeof load>;
  linear(time(() => { loaded = load(html, 'content'); }));
  linear(time(() => trimListEdges(loaded.doc)));
  const inc = new IncrementalSerializer(loaded.sources);
  linear(time(() => layoutIsSound(loaded, 'content', inc)));
  const spaced = load(`<p>a</p>${'\n '.repeat(N / 2)}<p>b</p>`, 'content');
  linear(time(() => layoutIsSound(spaced, 'content', new IncrementalSerializer(spaced.sources))));
});

test('paste clean-up is linear in long style values and <style> blocks', () => {
  linear(time(() => precleanPaste(`<span style="font-weight: bold${' ﻿'.repeat(N / 2)}x">y</span>`)));
  linear(time(() => precleanPaste(`<style>${' a'.repeat(N / 2)}}</style><p>x</p>`)));
  linear(time(() => precleanPaste(`<style>${'/* '.repeat(N / 3)}</style><p>x</p>`)));
  linear(time(() => precleanPaste(`<style>.s1 {${' a'.repeat(N / 2)}</style><p>x</p>`)));
  linear(time(() => assert.equal(detectSource('-mso'.repeat(N / 4)), 'web')));
  assert.equal(detectSource('<p style="mso-list: l0">x</p>'), 'word');
});

test('URL parsing is linear in an authority of many lines with no @', () => {
  linear(time(() => assert.throws(() => parseUrl(`http://${'\n'.repeat(N)}x`))));
  linear(time(() => { try { normalizeUrl(`http://${'a\r'.repeat(N / 2)}`); } catch { /* invalid either way */ } }));
});

test('the image sheet check is linear in a long address with a bad last character', () => {
  const state = EditorState.create({ schema });
  linear(time(() => assert.equal(insertImage({ address: `https://${'\\'.repeat(N)}<` })(state), false)));
  assert.equal(insertImage({ address: 'https://example.org/a.png' })(state), true);
});
