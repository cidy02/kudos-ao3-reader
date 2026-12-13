// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// Adding paragraphs to user HTML (spec section 3), on the small libxml2-like DOM of dom.ts.
import { Kind, N } from './dom.ts';
import { childrenToHtml, parseIn, toHtml } from './html5.ts';
import { POSIX_SPACE, lstrip, rstrip } from './ruby.ts';

export const REMOVE_CONTENTS = ['iframe', 'math', 'noembed', 'noframes', 'noscript', 'plaintext', 'script', 'style', 'svg', 'xmp'];

const HEADINGS = ['h1', 'h2', 'h3', 'h4', 'h5', 'h6'];
const INLINE_INVALID = ['button', 'input', 'label', 'map', 'select', 'textarea'];
const BLOCK_INVALID = ['fieldset', 'form'];

const SKIP = new Set([
  'a', 'abbr', 'acronym', 'address', 'audio', 'dl', 'embed', 'figure', ...HEADINGS, 'hr', 'img', 'ol', 'object', 'p',
  'pre', 'source', 'summary', 'table', 'track', 'video', 'ul', ...INLINE_INVALID, ...REMOVE_CONTENTS,
]);
const WRAP = new Set([
  'a', 'abbr', 'acronym', 'b', 'big', 'br', 'cite', 'code', 'del', 'dfn', 'em', 'i', 'img', 'ins', 'kbd', 'q', 'rp',
  'rt', 'ruby', 's', 'samp', 'small', 'span', 'strike', 'strong', 'sub', 'sup', 'tt', 'u', 'var', ...INLINE_INVALID,
]);
const UNWRAP = new Set([
  'audio', 'details', 'dl', 'figure', ...HEADINGS, 'hr', 'ol', 'p', 'pre', 'source', 'summary', 'table', 'track', 'ul',
  'video',
]);
const STRIP_WHITESPACE = new Set([
  'audio', 'blockquote', 'br', 'center', 'details', 'dl', 'div', 'figure', 'figcaption', ...HEADINGS, 'hr', 'ol', 'p',
  'pre', 'source', 'summary', 'table', 'track', 'ul', 'video', ...BLOCK_INVALID, ...REMOVE_CONTENTS,
]);

export type ParagraphCounts = { stripped: number; splits: number; wraps: number; unwraps: number; emptyDeleted: number };

/** The name as the DOM stores it, for set lookups (text and comment nodes never match an element name). */
const nameOf = (n: N): string => (n.kind === Kind.Element ? n.name : n.kind === Kind.Text ? '#text' : n.kind === Kind.Comment ? '#comment' : n.name);

function traverse(node: N, step: (n: N) => void): void {
  step(node);
  if (SKIP.has(nameOf(node))) return;
  for (const c of node.children()) traverse(c, step);
}

function hasParagraphAncestor(n: N): boolean {
  for (let p = n.parent; p; p = p.parent) if (p.kind === Kind.Element && p.name === 'p') return true;
  return false;
}

function insertHtmlBefore(node: N, html: string): void {
  const parent = node.parent!;
  const frag = parseIn(parent.name, html);
  for (const c of frag.children()) node.insertBefore(c);
}

function replaceWithHtml(node: N, html: string): void {
  insertHtmlBefore(node, html);
  node.unlink();
}

function shallowCopy(n: N): N {
  const c = N.element(n.name, n.ns);
  c.attrs = n.attrs.map((a) => ({ name: a.name, value: a.value }));
  return c;
}

function extract(node: N): void {
  while (hasParagraphAncestor(node)) {
    const parent = node.parent!;
    if (parent.first === node) {
      parent.insertBefore(node);
    } else if (parent.last === node) {
      parent.insertAfter(node);
    } else {
      const copy = shallowCopy(parent);
      parent.insertAfter(copy);
      let s = node.next;
      while (s) {
        const nx = s.next;
        copy.appendChild(s);
        s = nx;
      }
      parent.insertAfter(node);
    }
  }
}

const SPLIT_RE = new RegExp(`([${POSIX_SPACE}]*\\n[${POSIX_SPACE}]*)`);

/** Ruby's String#split with a capturing regexp: trailing empty strings are dropped. */
function rubySplit(s: string): string[] {
  const parts = s.split(SPLIT_RE);
  while (parts.length && parts[parts.length - 1] === '') parts.pop();
  return parts;
}

function stripWhitespace(root: N, counts: ParagraphCounts): void {
  traverse(root, (n) => {
    if (n.kind !== Kind.Text) return;
    const prevName = n.prev ? nameOf(n.prev) : nameOf(n.parent!);
    const nextName = n.next ? nameOf(n.next) : nameOf(n.parent!);
    let t = n.text;
    if (STRIP_WHITESPACE.has(prevName)) t = lstrip(t);
    if (STRIP_WHITESPACE.has(nextName)) t = rstrip(t);
    if (t !== n.text) {
      counts.stripped += 1;
      n.text = t;
    }
    if (t === '') n.unlink();
  });
}

function splitNewlines(root: N, counts: ParagraphCounts): void {
  traverse(root, (n) => {
    if (n.kind !== Kind.Text || !n.parent) return;
    const pieces = rubySplit(toHtml(n));
    if (pieces.length === 1) return;
    for (const piece of pieces) {
      if (piece === '') continue;
      let lfs = 0;
      for (const ch of piece) if (ch === '\n') lfs++;
      insertHtmlBefore(n, lfs === 0 ? piece : lfs === 1 ? '<br>\n' : lfs === 2 ? '<split>' : '<split long>');
    }
    n.unlink();
    counts.splits += 1;
  });
}

const isBr = (n: N | null): boolean => !!n && n.kind === Kind.Element && n.name === 'br';

function mergeBrs(root: N, counts: ParagraphCounts): void {
  traverse(root, (n) => {
    if (!isBr(n) || isBr(n.next) || !isBr(n.prev)) return;
    let total = 1;
    while (isBr(n.prev)) {
      n.prev!.unlink();
      total++;
    }
    counts.splits += 1;
    replaceWithHtml(n, total === 2 ? '<split>' : '<split long>');
  });
}

const wrappable = (n: N): boolean => n.kind === Kind.Text || (n.kind === Kind.Element && WRAP.has(n.name));

function wrap(e: N, counts: ParagraphCounts): void {
  if (SKIP.has(nameOf(e)) || hasParagraphAncestor(e) || (e.kind === Kind.Element && e.name === 'p')) return;
  const runs: { wrap: boolean; nodes: N[] }[] = [];
  for (const c of e.children()) {
    const w = wrappable(c);
    const last = runs[runs.length - 1];
    if (last && last.wrap === w) last.nodes.push(c);
    else runs.push({ wrap: w, nodes: [c] });
  }
  for (const run of runs) {
    if (run.wrap) {
      const p = N.element('p');
      run.nodes[0]!.insertBefore(p);
      for (const x of run.nodes) p.appendChild(x);
      counts.wraps += 1;
    } else {
      for (const x of run.nodes) wrap(x, counts);
    }
  }
}

function unwrapBlocks(root: N, counts: ParagraphCounts): void {
  traverse(root, (n) => {
    if (n.kind === Kind.Element && UNWRAP.has(n.name) && hasParagraphAncestor(n)) {
      extract(n);
      counts.unwraps += 1;
    }
  });
}

function replaceSplits(root: N): void {
  const splits = root.descendants((n) => n.kind === Kind.Element && n.name === 'split');
  for (const s of splits) {
    extract(s);
    replaceWithHtml(s, s.hasAttr('long') ? '\n<p>&nbsp;</p>\n' : '\n');
  }
}

function deleteEmpty(root: N, counts: ParagraphCounts): void {
  traverse(root, (n) => {
    if (n.kind === Kind.Element && n.name === 'p' && !n.first) {
      n.unlink();
      counts.emptyDeleted += 1;
    }
  });
}

export function newCounts(): ParagraphCounts {
  return { stripped: 0, splits: 0, wraps: 0, unwraps: 0, emptyDeleted: 0 };
}

/** Adds paragraphs to an HTML string (spec 3.3). Counts, if given, are added to. */
export function addParagraphs(html: string, counts: ParagraphCounts = newCounts()): string {
  const frag = parseIn('body', `<myroot>${html}</myroot>`);
  const root = frag.first;
  if (!root) return '';
  stripWhitespace(root, counts);
  splitNewlines(root, counts);
  mergeBrs(root, counts);
  wrap(root, counts);
  unwrapBlocks(root, counts);
  replaceSplits(root);
  deleteEmpty(root, counts);
  return childrenToHtml(root);
}
