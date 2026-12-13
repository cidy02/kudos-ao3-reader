// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// AO3's word count (spec section 5): text of the body of the parsed HTML, counted word by word.
import { parse } from 'parse5';
import type { DefaultTreeAdapterTypes } from 'parse5';
import type { Node as PMNode } from 'prosemirror-model';

const SINGLE = /[\p{sc=Han}\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Thai}]/u;
const WORD = /[\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\p{Join_Control}]/u;

export function countText(text: string): number {
  const t = text.replace(/--/g, '—').replace(/['’‘-]/g, '');
  let count = 0;
  let inRun = false;
  for (const ch of t) {
    if (SINGLE.test(ch)) {
      count++;
      inRun = false;
    } else if (WORD.test(ch)) {
      if (!inRun) count++;
      inRun = true;
    } else inRun = false;
  }
  return count;
}

type P5Node = DefaultTreeAdapterTypes.Node;
type P5Parent = DefaultTreeAdapterTypes.ParentNode;

const FOREIGN = /<(?:svg|math)[\s>/]/i;

function sumText(node: P5Parent): number {
  let total = 0;
  for (const c of (node as { childNodes: P5Node[] }).childNodes) {
    if (c.nodeName === '#text') total += countText((c as DefaultTreeAdapterTypes.TextNode).value);
    else if ('childNodes' in c) {
      const content = (c as unknown as { content?: P5Parent }).content;
      if (content) total += sumText(content);
      total += sumText(c as P5Parent);
    }
  }
  return total;
}

export function countWords(html: string): number {
  if (html === '') return 0;
  let src = html;
  if (FOREIGN.test(src)) src = src.replace(/<!\[CDATA\[[\s\S]*?(?:\]\]>|$)/g, '<!---->');
  const doc = parse(src, { scriptingEnabled: false });
  const htmlEl = doc.childNodes.find((n) => n.nodeName === 'html') as P5Parent | undefined;
  if (!htmlEl) return 0;
  const body = (htmlEl as { childNodes: P5Node[] }).childNodes.find((n) => n.nodeName === 'body') as P5Parent | undefined;
  if (!body) return 0;
  return sumText(body);
}

export function countNode(node: PMNode): number {
  if (node.isText) return countText(node.text ?? '');
  if (node.type.name === 'raw_block' || node.type.name === 'raw_inline') return countWords(String(node.attrs.source ?? ''));
  let total = 0;
  node.forEach((c) => { total += countNode(c); });
  return total;
}
