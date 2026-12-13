// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// Word counting (spec section E): text, HTML (parsed with parse5) and editor documents.
import { parse } from 'parse5';
import type { DefaultTreeAdapterTypes } from 'parse5';
import type { Node as PMNode } from 'prosemirror-model';

/** Characters that count one word each, whatever surrounds them. */
const SINGLE = '\\p{Script=Han}\\p{Script=Hiragana}\\p{Script=Katakana}\\p{Script=Thai}';
/** Characters that make up words. */
const WORD = '\\p{Alphabetic}\\p{M}\\p{Nd}\\p{Pc}\\p{Join_Control}';
const TOKEN = new RegExp(`[${SINGLE}]|(?:(?![${SINGLE}])[${WORD}])+`, 'gu');
const IGNORED = /['\u2019\u2018-]/g;

/** Number of words in plain text. */
export function countText(text: string): number {
  if (text === '') return 0;
  // A double hyphen is a dash, which separates words; single hyphens and apostrophes join them.
  const t = text.replace(/--/g, '\u2014').replace(IGNORED, '');
  let n = 0;
  TOKEN.lastIndex = 0;
  while (TOKEN.exec(t) !== null) n++;
  return n;
}

type P5Node = DefaultTreeAdapterTypes.Node;

/** In foreign content, a CDATA section (to its terminator or the end of input) becomes an empty comment. */
function blankCdata(html: string): string {
  if (!/<(?:svg|math)[\s>/]/i.test(html)) return html;
  let out = '';
  let i = 0;
  for (;;) {
    const at = html.indexOf('<![CDATA[', i);
    if (at < 0) return out + html.slice(i);
    out += html.slice(i, at) + '<!---->';
    const end = html.indexOf(']]>', at + 9);
    if (end < 0) return out;
    i = end + 3;
  }
}

function sumText(node: P5Node): number {
  let n = 0;
  const stack: P5Node[] = [node];
  while (stack.length) {
    const cur = stack.pop()!;
    if (cur.nodeName === '#text') { n += countText((cur as DefaultTreeAdapterTypes.TextNode).value); continue; }
    const content = (cur as { content?: P5Node }).content;
    if (content) stack.push(content);
    const kids = (cur as { childNodes?: P5Node[] }).childNodes;
    if (kids) for (let i = kids.length - 1; i >= 0; i--) stack.push(kids[i]!);
  }
  return n;
}

/** Number of words in the text of an HTML string's body (each text node counted on its own). */
export function countWords(html: string): number {
  if (html === '') return 0;
  const doc = parse(blankCdata(html), { scriptingEnabled: false });
  const root = doc.childNodes.find((c) => c.nodeName === 'html') as DefaultTreeAdapterTypes.Element | undefined;
  const body = root?.childNodes.find((c) => c.nodeName === 'body');
  return body ? sumText(body) : 0;
}

/** Number of words in an editor document node. */
export function countNode(node: PMNode): number {
  if (node.isText) return countText(node.text ?? '');
  const name = node.type.name;
  if (name === 'raw_block' || name === 'raw_inline') return countWords(String(node.attrs.source ?? ''));
  let n = 0;
  node.forEach((child) => { n += countNode(child); });
  return n;
}
