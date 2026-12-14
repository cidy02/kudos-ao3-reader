// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// The cleaning pipeline (spec sections A, B and C).
import { parseIn, toHtml } from './html5.ts';
import { dropInvalidUtf16, isBlank, strip } from './ruby.ts';
import { makeParagraphs } from './paragraph-maker.ts';
import { DEFAULT_APP_URL, newReport, sanitizeHtml } from './sanitize.ts';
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
 * (`____spa____spacer____cer____` leaves nothing). One pass: the text is copied out, and whenever what has been copied
 * ends with the placeholder, the placeholder is dropped from it again.
 */
function removeSpacers(s: string): string {
  const out = new Uint16Array(s.length);
  const last = SPACER.length - 1;
  let len = 0;
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    out[len++] = c;
    if (c !== 0x5f || len <= last) continue;
    let k = 0;
    while (k <= last && out[len - 1 - k] === SPACER.charCodeAt(last - k)) k++;
    if (k > last) len -= SPACER.length;
  }
  let r = '';
  for (let i = 0; i < len; i += 8192) r += String.fromCharCode(...out.subarray(i, Math.min(len, i + 8192)));
  return r;
}

function paragraphs(value: string): { html: string; changes: number } {
  const v = fixBadCharacters(strip(value));
  if (v === '') return { html: '', changes: 0 };
  return makeParagraphs(v);
}

/** Section B: the HTML with paragraphs added. */
export function paragraphStage(value: string): string {
  return paragraphs(value).html;
}

/** Section C: what AO3 stores for a field of the given kind. */
export function sanitizeValue(variant: Variant, value: string, opts: CleanOptions = {}): string {
  if (isBlank(value)) return '';
  const para = paragraphs(value);
  if (opts.report) opts.report.normalized += para.changes;
  const clean = sanitizeHtml(variant, para.html, opts.appUrl ?? DEFAULT_APP_URL, opts.report);
  return toHtml(parseIn('body', clean)).split('&nbsp;').join('\u00a0');
}
