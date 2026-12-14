// Linear-time scans that stand in for regular expressions which backtrack quadratically on long runs.
// A pattern like `[ \t]+$` or `[^{}]+\{` is retried from every position of a run that does not end the way it needs,
// so a 100,000-character run costs 10^10 steps. Each function here names the pattern it replaces and gives the same
// result in one pass.

/** A predicate on a UTF-16 code unit. */
export type CharTest = (c: number) => boolean;

/** POSIX `[[:space:]]` as in ruby.ts's POSIX_SPACE (Unicode White_Space): \t-\r, space, U+0085, U+00A0, U+1680, U+2000-U+200A, U+2028, U+2029, U+202F, U+205F, U+3000. */
export const isPosixSpace: CharTest = (c) =>
  (c >= 0x09 && c <= 0x0d) || c === 0x20 || c === 0x85 || c === 0xa0 || c === 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
  c === 0x2028 || c === 0x2029 || c === 0x202f || c === 0x205f || c === 0x3000;

/** JavaScript's `\s` (without the u flag the same set): POSIX space less U+0085, plus U+FEFF. */
export const isJsSpace: CharTest = (c) =>
  (c >= 0x09 && c <= 0x0d) || c === 0x20 || c === 0xa0 || c === 0x1680 || (c >= 0x2000 && c <= 0x200a) ||
  c === 0x2028 || c === 0x2029 || c === 0x202f || c === 0x205f || c === 0x3000 || c === 0xfeff;

/** `[ \t]` */
export const isSpaceOrTab: CharTest = (c) => c === 0x20 || c === 0x09;
/** `[ \t\r\n\f]` (HTML's ASCII whitespace) */
export const isHtmlSpace: CharTest = (c) => c === 0x20 || c === 0x09 || c === 0x0a || c === 0x0c || c === 0x0d;
/** `[ \t\n\v\f\r]` */
export const isAsciiSpace: CharTest = (c) => c === 0x20 || (c >= 0x09 && c <= 0x0d);

/** `s.replace(/^[set]+/, '')` */
export function trimStartBy(s: string, test: CharTest): string {
  let i = 0;
  while (i < s.length && test(s.charCodeAt(i))) i++;
  return i === 0 ? s : s.slice(i);
}

/** `s.replace(/[set]+$/, '')` */
export function trimEndBy(s: string, test: CharTest): string {
  let i = s.length;
  while (i > 0 && test(s.charCodeAt(i - 1))) i--;
  return i === s.length ? s : s.slice(0, i);
}

/** `s.replace(/^[set]+|[set]+$/g, '')` */
export const trimBy = (s: string, test: CharTest): string => trimEndBy(trimStartBy(s, test), test);

/**
 * The matches of `/[S]*\n[S]*\/g` where S is POSIX space (which includes \n): each maximal run of POSIX space that
 * holds a newline, whole. (The regex's first `[S]*` takes the run and gives back to its last newline; the second takes
 * the rest; a run with no newline matches from none of its positions.)
 */
export function* newlineRuns(s: string): Generator<{ index: number; text: string; newlines: number }> {
  let i = 0;
  while (i < s.length) {
    if (!isPosixSpace(s.charCodeAt(i))) { i++; continue; }
    const start = i;
    let newlines = 0;
    for (; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if (!isPosixSpace(c)) break;
      if (c === 0x0a) newlines++;
    }
    if (newlines > 0) yield { index: start, text: s.slice(start, i), newlines };
  }
}

/** `value.replace(/\s*!important$/, '')` */
export function dropImportant(value: string): string {
  const MARK = '!important';
  if (!value.endsWith(MARK)) return value;
  return trimEndBy(value.slice(0, value.length - MARK.length), isJsSpace);
}

/** `css.replace(/\/\*[\s\S]*?\*\//g, '')`: an unclosed comment and everything after it stay. */
export function dropCssComments(css: string): string {
  let out = '';
  let i = 0;
  for (;;) {
    const open = css.indexOf('/*', i);
    if (open < 0) break;
    const close = css.indexOf('*/', open + 2);
    if (close < 0) break; // no later `/*` can close either
    out += css.slice(i, open);
    i = close + 2;
  }
  return i === 0 ? css : out + css.slice(i);
}

/**
 * The matches of `/([^{}]+)\{([^{}]*)\}/g` as [selectors, body] pairs. A start inside a run of non-braces matches only
 * if the run ends at `{` and the next brace after that is `}`; every other start in the same run fails the same way.
 */
export function* cssRuleMatches(css: string): Generator<[string, string]> {
  let i = 0;
  const n = css.length;
  const nextBrace = (from: number) => {
    let k = from;
    while (k < n) { const c = css.charCodeAt(k); if (c === 0x7b || c === 0x7d) break; k++; }
    return k;
  };
  while (i < n) {
    const c = css.charCodeAt(i);
    if (c === 0x7b || c === 0x7d) { i++; continue; }
    const open = nextBrace(i);
    if (open >= n) return;
    if (css.charCodeAt(open) === 0x7d) { i = open + 1; continue; }
    const close = nextBrace(open + 1);
    if (close >= n) return;
    // the body ran into another `{`: starts up to that `{` fail, but one just after the first `{` may not
    if (css.charCodeAt(close) === 0x7b) { i = open + 1; continue; }
    yield [css.slice(i, open), css.slice(open + 1, close)];
    i = close + 1;
  }
}

const isLineTerminator: CharTest = (c) => c === 0x0a || c === 0x0d || c === 0x2028 || c === 0x2029;

/**
 * The match of `/^([^\[\]]*)@/m` as [start, index of its `@`], or null. From a line start the class takes the run up to
 * the next bracket and gives back to the run's last `@`; a later line start inside that run sees the same run.
 */
export function userinfoMatch(s: string): [number, number] | null {
  let p = 0;
  for (;;) {
    let end = p;
    let at = -1;
    for (; end < s.length; end++) {
      const c = s.charCodeAt(end);
      if (c === 0x5b || c === 0x5d) break;
      if (c === 0x40) at = end;
    }
    if (at >= 0) return [p, at];
    let t = end;
    while (t < s.length && !isLineTerminator(s.charCodeAt(t))) t++;
    if (t >= s.length) return null;
    p = t + 1;
  }
}

const isAsciiLetterOrDash: CharTest = (c) => c === 0x2d || (c >= 0x61 && c <= 0x7a) || (c >= 0x41 && c <= 0x5a);

/**
 * `/mso-[a-z-]+\s*:/i.test(s)`. A match can only end its `[a-z-]+` where the run of letters and dashes ends (`\s` and
 * `:` are neither), so each run is checked once: it holds `mso-` with something after it, and `\s*:` follows.
 */
export function hasMsoProperty(s: string): boolean {
  let i = 0;
  while (i < s.length) {
    if (!isAsciiLetterOrDash(s.charCodeAt(i))) { i++; continue; }
    const start = i;
    while (i < s.length && isAsciiLetterOrDash(s.charCodeAt(i))) i++;
    const at = s.slice(start, i).toLowerCase().indexOf('mso-');
    if (at < 0 || start + at + 4 >= i) continue;
    let k = i;
    while (k < s.length && isJsSpace(s.charCodeAt(k))) k++;
    if (s.charCodeAt(k) === 0x3a) return true;
  }
  return false;
}

/** `/^https?:\/\/[^\s<>"/]+[^\s<>"]*$/i.test(s)` (the two adjacent classes backtrack quadratically on a bad last character). */
export function imageUrlOk(s: string): boolean {
  const scheme = /^https?:\/\//i.exec(s);
  if (!scheme) return false;
  const rest = s.slice(scheme[0].length);
  return rest !== '' && rest[0] !== '/' && !/[\s<>"]/.test(rest);
}
