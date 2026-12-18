// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// Adding paragraphs to user HTML the way AO3 stores it (spec section B). Works on the small DOM of dom.ts.
import { Kind, N } from './dom.ts';
import { ParseLimitError, childrenToHtml, parseIn } from './html5.ts';
import { lstrip, rstrip } from './ruby.ts';

/** Elements that are dropped together with everything inside them. */
export const REMOVE_CONTENTS = ['iframe', 'math', 'noembed', 'noframes', 'noscript', 'plaintext', 'script', 'style', 'svg', 'xmp'];

const HEADINGS = ['h1', 'h2', 'h3', 'h4', 'h5', 'h6'];

/** Rule 1: left exactly as they are, inside and out. */
const UNTOUCHED = new Set([
  'a', 'abbr', 'acronym', 'address', 'audio', 'dl', 'embed', 'figure', ...HEADINGS, 'hr', 'img', 'ol', 'object', 'p', 'pre',
  'source', 'summary', 'table', 'track', 'video', 'ul', 'button', 'input', 'label', 'map', 'select', 'textarea', ...REMOVE_CONTENTS,
]);

/** Rule 2: text next to these (as sibling or parent) loses its ASCII whitespace on that side. */
const TRIM_NEXT_TO = new Set([
  'audio', 'blockquote', 'br', 'center', 'details', 'dl', 'div', 'figure', 'figcaption', ...HEADINGS, 'hr', 'ol', 'p', 'pre',
  'source', 'summary', 'table', 'track', 'ul', 'video', 'fieldset', 'form', ...REMOVE_CONTENTS,
]);

/** Rule 5: what a paragraph is made of. */
const INLINE = new Set([
  'a', 'abbr', 'acronym', 'b', 'big', 'br', 'cite', 'code', 'del', 'dfn', 'em', 'i', 'img', 'ins', 'kbd', 'q', 'rp', 'rt', 'ruby',
  's', 'samp', 'small', 'span', 'strike', 'strong', 'sub', 'sup', 'tt', 'u', 'var', 'button', 'input', 'label', 'map', 'select', 'textarea',
]);

/** Elements whose text the HTML parser keeps as text (a boundary marker written there stays literal text). */
const TEXT_ONLY = new Set(['title']);

/** The marker element for a paragraph boundary. A `long` attribute marks the kind with an empty paragraph. */
const MARK = 'split';

/**
 * The most markup the boundary splits may add to the cleaned value, in characters: eight times the largest field
 * (content, 510,000). Each split copies every element between the boundary and its paragraph, so the added markup is
 * about nesting depth times boundaries: `<b>` 300 deep around 33,333 blank lines would add 70 MB and take more than a
 * minute. Past this the stage throws ParseLimitError('output-size') before splitting anything. With a `keeps` test
 * (sanitizeValue passes the variant's allowlist) an attribute the sanitizer drops later is not counted, so a long
 * `style` around many short paragraphs is not refused for markup that never reaches the result.
 */
export const MAX_SPLIT_OUTPUT = 8 * 510_000;

/**
 * The most the splits may add to the stage's own output, dropped attributes included, in characters. That string is
 * built and parsed again before the sanitizer drops anything, so a 100 KB `style` copied 30,000 times (3 GB) is
 * refused here (ParseLimitError('output-size')) even though the cleaned value would be small. About a second of work.
 */
export const MAX_SPLIT_INTERMEDIATE = 32 * 510_000;

/** Whether the sanitizer can keep attribute `attr` on element `tag` (both lower case). */
export type KeepsAttribute = (tag: string, attr: string) => boolean;

/** Whitespace that goes with a newline. A no-break space is not part of it (the goldens keep it as text). */
const NEWLINE_GROUP = new RegExp('[\\t-\\r \\u0085\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000]+', 'g');

export type ParagraphResult = { html: string; changes: number };

const isEl = (n: N | null, set: Set<string>): boolean => !!n && n.kind === Kind.Element && set.has(n.name);
const isMark = (n: N): boolean => n.kind === Kind.Element && n.name === MARK;

function marker(long: boolean): N {
  const m = N.element(MARK);
  if (long) m.attrs.push({ name: 'long', value: '' });
  return m;
}

class Paragrapher {
  changes = 0;

  /** Rules 2, 3 and 4 on the children of `parent`, then on every element below that is not left alone. */
  normalize(parent: N): void {
    // Rule 2: trim text next to block-like elements. Uses the neighbours as they were before any trimming.
    const texts = parent.children().filter((c) => c.kind === Kind.Text);
    const parentTrims = isEl(parent, TRIM_NEXT_TO);
    for (const t of texts) {
      const before = t.text;
      let s = before;
      if (t.prev ? isEl(t.prev, TRIM_NEXT_TO) : parentTrims) s = lstrip(s);
      if (t.next ? isEl(t.next, TRIM_NEXT_TO) : parentTrims) s = rstrip(s);
      if (s !== before) {
        this.changes++;
        if (s === '') t.unlink(); else t.text = s;
      }
    }
    // Rule 3: newlines in text.
    for (const t of parent.children()) if (t.kind === Kind.Text) this.newlines(t);
    // Rule 4: runs of adjacent <br>.
    for (let c = parent.first; c; c = c.next) {
      if (!isBr(c)) continue;
      let end = c;
      let count = 1;
      while (end.next && isBr(end.next)) { end = end.next; count++; }
      if (count >= 2) {
        const m = marker(count >= 3);
        c.insertBefore(m);
        for (let x: N | null = c, stop = end.next; x && x !== stop;) { const nx: N | null = x.next; x.unlink(); x = nx; }
        this.changes++;
        c = m;
      } else c = end;
    }
    for (const c of parent.children()) {
      if (c.kind === Kind.Element && !UNTOUCHED.has(c.name) && !generated.has(c)) this.normalize(c);
    }
  }

  /** Replaces one text node by text, line breaks and boundary markers. */
  private newlines(t: N): void {
    const s = t.text;
    if (!s.includes('\n')) return;
    // Text slices stay strings; the commands between them are symbols, so a line that reads "br" stays text.
    const parts: (string | Command)[] = [];
    let last = 0;
    let changed = false;
    for (const m of s.matchAll(NEWLINE_GROUP)) {
      const nl = countNewlines(m[0]);
      if (nl === 0) continue;
      parts.push(s.slice(last, m.index));
      parts.push(nl === 1 ? BR : nl === 2 ? SHORT : LONG);
      last = m.index + m[0].length;
      changed = true;
      this.changes++;
    }
    if (!changed) return;
    parts.push(s.slice(last));
    const parent = t.parent!;
    if (isEl(parent, TEXT_ONLY)) {
      // The parser would read the markers back as text here.
      const literal = (p: string | Command): string =>
        p === BR ? '<br>\n' : p === SHORT ? `<${MARK}>` : p === LONG ? `<${MARK} long>` : p;
      t.text = parts.map(literal).join('');
      return;
    }
    const nodes: N[] = [];
    for (const p of parts) {
      if (p === BR) { nodes.push(N.element('br'), N.text('\n')); }
      else if (p === SHORT || p === LONG) { const m = marker(p === LONG); generated.add(m); nodes.push(m); }
      else if (p !== '') nodes.push(N.text(p));
    }
    for (const n of nodes) t.insertBefore(n);
    t.unlink();
  }

  /** Rules 5 and 8 on the children of a container, then inside non-inline children. */
  wrap(container: N): void {
    let c = container.first;
    while (c) {
      const next: N | null = c.next;
      if (c.kind === Kind.Element && c.name === 'p' && !c.first) { c.unlink(); this.changes++; c = next; continue; }
      if (isInline(c)) {
        const p = N.element('p');
        c.insertBefore(p);
        let x: N | null = c;
        while (x && isInline(x)) { const nx: N | null = x.next; p.appendChild(x); x = nx; }
        this.changes++;
        c = x;
        continue;
      }
      if (c.kind === Kind.Element && !UNTOUCHED.has(c.name) && !isMark(c)) this.wrap(c);
      c = next;
    }
  }

  /** Rule 7: every boundary marker splits the paragraph around it, then becomes newlines. */
  boundaries(root: N, keeps?: KeepsAttribute): void {
    const marks = root.descendants(isMark);
    checkSplitOutput(marks, root, keeps);
    for (const m of marks) {
      if (!isUnder(m, root)) continue; // inside a marker already replaced
      // The paragraph that is split is the outermost one around the marker.
      let p: N | null = null;
      for (let x = m.parent; x && x !== root; x = x.parent) if (x.kind === Kind.Element && x.name === 'p') p = x;
      if (p) splitUpTo(m, p);
      const long = m.hasAttr('long');
      m.insertBefore(N.text('\n'));
      if (long) {
        const e = N.element('p');
        e.appendChild(N.text('\u00a0'));
        m.insertBefore(e);
        m.insertBefore(N.text('\n'));
      }
      m.unlink();
    }
  }
}

const generated = new WeakSet<N>();

/** What a run of newlines in text becomes: a line break, a boundary, or a boundary with an empty paragraph. */
const BR = Symbol('br');
const SHORT = Symbol('short');
const LONG = Symbol('long');
type Command = typeof BR | typeof SHORT | typeof LONG;

/**
 * The open and close tags a copy of `e` adds when a split duplicates it: `all` counts every attribute, `kept` only those
 * `keeps` allows (every attribute without a test).
 */
function tagSize(e: N, keeps: KeepsAttribute | undefined): { all: number; kept: number } {
  const bare = 2 * e.name.length + 5;
  let all = bare;
  let kept = bare;
  const tag = e.name.toLowerCase();
  for (const a of e.attrs) {
    const n = a.name.length + a.value.length + 4;
    all += n;
    if (!keeps || keeps(tag, a.name.toLowerCase())) kept += n;
  }
  return { all, kept };
}

/**
 * Throws if splitting at `marks` would add more than MAX_SPLIT_OUTPUT of copied tags that survive the sanitizer, or
 * more than MAX_SPLIT_INTERMEDIATE of copied tags of any kind (upper bounds: an end moves, it is not copied).
 */
function checkSplitOutput(marks: N[], root: N, keeps: KeepsAttribute | undefined): void {
  let added = 0;
  let addedAll = 0;
  const sizes = new Map<N, { all: number; kept: number }>();
  for (const m of marks) {
    let upToP = 0;
    let upToPAll = 0;
    let cost = 0;
    let costAll = 0;
    for (let x = m.parent; x && x !== root; x = x.parent) {
      let size = sizes.get(x);
      if (!size) sizes.set(x, (size = tagSize(x, keeps)));
      cost += size.kept;
      costAll += size.all;
      if (x.kind === Kind.Element && x.name === 'p') { upToP = cost; upToPAll = costAll; }
    }
    added += upToP;
    addedAll += upToPAll;
    if (added > MAX_SPLIT_OUTPUT || addedAll > MAX_SPLIT_INTERMEDIATE) throw new ParseLimitError('output-size');
  }
}

const isBr = (n: N): boolean => n.kind === Kind.Element && n.name === 'br';
const isInline = (n: N): boolean => n.kind === Kind.Text || (n.kind === Kind.Element && INLINE.has(n.name));

function countNewlines(s: string): number {
  let n = 0;
  for (const ch of s) if (ch === '\n') n++;
  return n;
}

function isUnder(n: N, root: N): boolean {
  for (let x: N | null = n; x; x = x.parent) if (x === root) return true;
  return false;
}

function copyOf(e: N): N {
  const c = N.element(e.name, e.ns);
  for (const a of e.attrs) c.attrs.push({ name: a.name, value: a.value });
  return c;
}

/**
 * Moves `node` out of every ancestor up to and including `top`. At each level: a node that comes first goes before its
 * parent, one that comes last goes after it, and one in the middle splits the parent in two. A parent left with nothing
 * in it stays where it is.
 *
 * The split moves the part *before* the node into a copy placed in front of the parent, and the parent keeps the rest.
 * Markers are handled in document order, so the part before each one is only what lies since the previous marker: the
 * total work stays linear in the size of the paragraph (moving the part after instead made it quadratic).
 */
function splitUpTo(node: N, top: N): void {
  for (;;) {
    const parent = node.parent!;
    if (!node.prev) parent.insertBefore(node);
    else if (!node.next) parent.insertAfter(node);
    else {
      const copy = copyOf(parent);
      while (parent.first !== node) copy.appendChild(parent.first!);
      parent.insertBefore(copy);
      parent.insertBefore(node);
    }
    if (parent === top) {
      if (!top.first) top.unlink(); // rule 8: a paragraph left empty goes
      return;
    }
  }
}

/**
 * The paragraph stage: input HTML in, paragraphed HTML out, with the number of changes made. `keeps` says which
 * attributes the sanitizer that runs next can keep; it only affects the output-size limit, never the output.
 */
export function makeParagraphs(html: string, keeps?: KeepsAttribute): ParagraphResult {
  const frag = parseIn('body', `<myroot>${html}</myroot>`);
  const root = frag.first && frag.first.kind === Kind.Element && frag.first.name === 'myroot' ? frag.first : frag;
  const work = new Paragrapher();
  work.normalize(root);
  work.wrap(root);
  work.boundaries(root, keeps);
  return { html: childrenToHtml(root), changes: work.changes };
}
