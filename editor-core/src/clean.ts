// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// The cleaning pipeline (spec sections A, B and C).
import { parseIn, toHtml } from './html5.ts';
import { dropInvalidUtf16, isBlank, strip } from './ruby.ts';
import { makeParagraphs } from './paragraph-maker.ts';
import { DEFAULT_APP_URL, keepsAttribute, newReport, sanitizeHtml } from './sanitize.ts';
import type { CleanOptions, Variant } from './sanitize.ts';

export { newReport };

const SPACER = '____spacer____';

/** Section A: lone surrogates out, `<3` escaped, LF line endings, no spacer placeholders. */
export function fixBadCharacters(text: string): string {
  const s = dropInvalidUtf16(text).replace(/\r\n?/g, '\n');
  return (s.includes(SPACER) ? removeSpacers(s) : s).split('<3').join('&lt;3');
}

/**
 * `s` with every `____spacer____` taken out, including one that only forms once another is taken out
 * (`____spa____spacer____cer____` leaves nothing). The order is that of whole passes repeated until none is left:
 * each pass takes out, left to right, every placeholder that does not overlap one already taken out in that pass,
 * and only the next pass sees the ones that the removals form (spec A, implementation note). Overlapping
 * placeholders are where the order shows: `_____spacer_______spacer____spacer____` gives `____spacer`.
 *
 * Linear: a placeholder that a pass forms must span a place where the previous pass took text out, so after the first
 * pass only the 26 characters around each such place are searched, and every place is either closed by another
 * removal or searched once more and dropped.
 */
function removeSpacers(s: string): string {
  const n = s.length;
  const L = SPACER.length;
  // the text as a doubly linked list of its characters; -1 ends it on either side
  const next = new Int32Array(n);
  const prev = new Int32Array(n);
  for (let i = 0; i < n; i++) { next[i] = i + 1 < n ? i + 1 : -1; prev[i] = i - 1; }
  let head = n ? 0 : -1;
  /** Takes out the placeholders starting at `starts` (in text order, not overlapping); returns the junctions left. */
  const remove = (starts: number[]): number[] => {
    const junctions: number[] = [];
    for (const st of starts) {
      let end = st;
      for (let k = 1; k < L; k++) end = next[end]!;
      const before = prev[st]!;
      const after = next[end]!;
      if (before >= 0) next[before] = after; else head = after;
      if (after >= 0) prev[after] = before;
      // a junction is the character before the gap; one with nothing on a side can't be spanned
      if (before >= 0 && after >= 0 && junctions[junctions.length - 1] !== before) junctions.push(before);
    }
    return junctions;
  };
  // pass 1: the whole text, left to right
  const first: number[] = [];
  for (let i = s.indexOf(SPACER); i >= 0; i = s.indexOf(SPACER, i + L)) first.push(i);
  let junctions = remove(first);
  while (junctions.length) {
    // every placeholder in the text now spans a junction: look in the 13 characters on each side of each one
    const found: number[] = [];
    for (const j of junctions) {
      const nodes: number[] = [];
      for (let x = j, k = 0; x >= 0 && k < L - 1; x = prev[x]!, k++) nodes.push(x);
      nodes.reverse();
      const left = nodes.length;
      for (let x = next[j]!, k = 0; x >= 0 && k < L - 1; x = next[x]!, k++) nodes.push(x);
      let w = '';
      for (const x of nodes) w += s[x];
      // a start in the left part, so that the placeholder covers both sides of the gap
      for (let i = w.indexOf(SPACER); i >= 0 && i < left; i = w.indexOf(SPACER, i + 1)) found.push(nodes[i]!);
    }
    // text order is index order (characters are only ever taken out); then left to right without overlaps
    found.sort((a, b) => a - b);
    const starts: number[] = [];
    let lastEnd = -1;
    for (const st of found) {
      if (st <= lastEnd) continue; // a duplicate, or overlapping one already taken
      let end = st;
      for (let k = 1; k < L; k++) end = next[end]!;
      starts.push(st);
      lastEnd = end;
    }
    junctions = remove(starts);
  }
  let r = '';
  const out: number[] = [];
  for (let x = head; x >= 0; x = next[x]!) {
    out.push(s.charCodeAt(x));
    if (out.length === 8192) { r += String.fromCharCode(...out); out.length = 0; }
  }
  return r + String.fromCharCode(...out);
}

function paragraphs(value: string, variant?: Variant): { html: string; changes: number } {
  const v = fixBadCharacters(strip(value));
  if (v === '') return { html: '', changes: 0 };
  // the variant only tells the size limit which copied attributes the sanitizer will drop
  return makeParagraphs(v, variant && keepsAttribute(variant));
}

/** Section B: the HTML with paragraphs added. */
export function paragraphStage(value: string): string {
  return paragraphs(value).html;
}

/** Section C: what AO3 stores for a field of the given kind. */
export function sanitizeValue(variant: Variant, value: string, opts: CleanOptions = {}): string {
  if (isBlank(value)) return '';
  const para = paragraphs(value, variant);
  if (opts.report) opts.report.normalized += para.changes;
  const clean = sanitizeHtml(variant, para.html, opts.appUrl ?? DEFAULT_APP_URL, opts.report);
  return toHtml(parseIn('body', clean)).split('&nbsp;').join('\u00a0');
}
