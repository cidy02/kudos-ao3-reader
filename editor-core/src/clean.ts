// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// The cleaning pipeline (spec sections A, B and C).
import { parseIn, toHtml } from './html5.ts';
import { dropInvalidUtf16, isBlank, strip } from './ruby.ts';
import { makeParagraphs } from './paragraph-maker.ts';
import { DEFAULT_APP_URL, newReport, sanitizeHtml } from './sanitize.ts';
import type { CleanOptions, Variant } from './sanitize.ts';

export { newReport };

/** Section A: lone surrogates out, `<3` escaped, LF line endings, no spacer placeholders. */
export function fixBadCharacters(text: string): string {
  return dropInvalidUtf16(text)
    .replace(/\r\n?/g, '\n')
    .split('____spacer____').join('')
    .split('<3').join('&lt;3');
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
