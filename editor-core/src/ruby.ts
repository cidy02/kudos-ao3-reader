// Ruby string semantics that the AO3 code relies on and that differ from JavaScript's.

/** Ruby's String#strip family: NUL, tab, LF, VT, FF, CR, space (ASCII only, no Unicode spaces). */
// Written as loops: the pattern `[...]+$` takes time quadratic in the length of a whitespace run that is not at the end.
const isStripped = (c: number): boolean => c === 0x20 || (c >= 0x09 && c <= 0x0d) || c === 0;
export const lstrip = (s: string): string => {
  let i = 0;
  while (i < s.length && isStripped(s.charCodeAt(i))) i++;
  return i === 0 ? s : s.slice(i);
};
export const rstrip = (s: string): string => {
  let i = s.length;
  while (i > 0 && isStripped(s.charCodeAt(i - 1))) i--;
  return i === s.length ? s : s.slice(0, i);
};
export const strip = (s: string): string => rstrip(lstrip(s));

/** POSIX `[[:space:]]` on a UTF-8 string (Unicode White_Space). JavaScript's \s differs (it has U+FEFF, lacks U+0085). */
export const POSIX_SPACE = '\\t-\\r \\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000';
const BLANK = new RegExp(`^[${POSIX_SPACE}]*$`);
/** ActiveSupport's String#blank?. */
export const isBlank = (s: string): boolean => BLANK.test(s);

/** Ruby's `\s` (no /u): ASCII whitespace only. */
export const RB_S = '[ \\t\\r\\n\\f\\v]';

/** Drop lone surrogates: the closest JavaScript analogue of "get rid of invalid characters" for UTF-8. */
export const dropInvalidUtf16 = (s: string): string =>
  s.replace(/[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]/g, '');
