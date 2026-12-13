// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// The cleaning pipeline for a field value (spec section 2): fix characters, add paragraphs, sanitize.
import { childrenToHtml, parseIn } from './html5.ts';
import { addParagraphs, newCounts } from './paragraph-maker.ts';
import { dropInvalidUtf16, isBlank, strip } from './ruby.ts';
import { DEFAULT_APP_URL, newReport, runSanitizer } from './sanitize.ts';
import type { CleanOptions, Variant } from './sanitize.ts';

export { newReport };

export function fixBadCharacters(text: string): string {
  return dropInvalidUtf16(text)
    .replace(/<3/g, '&lt;3')
    .replace(/\r\n?/g, '\n')
    .split('____spacer____')
    .join('');
}

export function paragraphStage(value: string): string {
  return addParagraphs(fixBadCharacters(strip(value)));
}

export function sanitizeValue(variant: Variant, value: string, opts: CleanOptions = {}): string {
  if (isBlank(value)) return '';
  const counts = newCounts();
  const withParagraphs = addParagraphs(fixBadCharacters(strip(value)), counts);
  const sanitized = runSanitizer(withParagraphs, variant, opts.appUrl ?? DEFAULT_APP_URL, opts.report);
  if (opts.report) opts.report.normalized += counts.stripped + counts.splits + counts.wraps + counts.emptyDeleted;
  return childrenToHtml(parseIn('body', sanitized)).replace(/&nbsp;/g, ' ');
}
