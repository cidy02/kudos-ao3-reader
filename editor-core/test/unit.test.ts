import { test } from 'node:test';
import assert from 'node:assert/strict';
import fc from 'fast-check';
import type { Node as PMNode } from 'prosemirror-model';
import { EditorState } from 'prosemirror-state';
import { activate, load, parse, sanitizeValue, schema, serialize, serializeDoc, snapshot, lint, FIELD_LIMITS } from '../src/index.ts';
import { docArb } from './arb.ts';
import { paragraphStage } from '../src/clean.ts';
import { addressableDefaultPort, joinUrl, normalizeUrl, rubyDefaultPort } from '../src/addressable.ts';
import { isMediaElement } from '../src/sanitize.ts';

const n = schema.nodes;
const m = schema.marks;
const html = (s: string, v: 'content' | 'notes' | 'summary' = 'content') => serialize(parse(s, v));
const text = (s: string, ...marks: ReturnType<typeof m.strong.create>[]) => schema.text(s, marks);
const para = (...c: PMNode[]) => n.paragraph!.create(null, c);
const doc = (...b: PMNode[]) => n.doc!.create(null, b);
/** A loss report's counts: an object without a prototype, so any element or attribute name counts as itself. */
const dict = (o: Record<string, number>) => Object.assign(Object.create(null) as Record<string, number>, o);

test('S1-S3: fragment, void elements without a slash, quoting and escapes', () => {
  assert.equal(serialize(doc(para(text('a'), n.hard_break!.create(), text('b')), n.horizontal_rule!.create({ width: '5"0&' }))), '<p>a<br>b</p>\n<hr width="5&quot;0&amp;">');
  assert.equal(serialize(doc(para(n.image!.create({ src: 'http://x.org/a.png', alt: 'a&b" ' })))), '<p><img alt="a&amp;b&quot;&nbsp;" src="http://x.org/a.png"></p>');
});

test('S4: attribute order is own attributes, then align dir lang title, then class', () => {
  const d = doc(n.blockquote!.create({ class: 'c1', title: 't', lang: 'en', dir: 'rtl', align: 'left', cite: 'http://x.org/' }, [para(text('x'))]));
  assert.equal(serialize(d), '<blockquote cite="http://x.org/" align="left" dir="rtl" lang="en" title="t" class="c1"><p>x</p></blockquote>');
  assert.equal(serialize(doc(n.horizontal_rule!.create({ width: '9', align: 'center', title: 't' }))), '<hr align="center" width="9" title="t">');
  assert.equal(serialize(parse('<a title="t" name="n" href="http://x.org/">l</a>', 'content')), '<p><a href="http://x.org/" name="n" title="t">l</a></p>');
});

test('S5 and S8: only & < > and U+00A0 are escaped; newlines never reach a text node', () => {
  assert.equal(serialize(doc(para(text('a & b < c > d   é 日 😀 "q"')))), '<p>a &amp; b &lt; c &gt; d &nbsp; é 日 😀 "q"</p>');
  assert.equal(html('<p>one\ntwo</p>'), '<p>one two</p>');
  // AO3 deletes the literal marker from typed HTML, so the serializer must not emit it from the writer's text
  const marker = doc(para(text('x ____spacer____ y')));
  assert.equal(serialize(marker), '<p>x ____&#115;pacer____ y</p>');
  assert.equal(parse(serialize(marker), 'content').textContent, 'x ____spacer____ y');
  // AO3's own cleaner deletes it (spec A), but Kudos keeps loaded marker text as the writer's (README departure)
  assert.equal(sanitizeValue('content', 'x ____spacer____ y'), '<p>x  y</p>');
  assert.equal(html('x ____spacer____ y'), '<p>x ____&#115;pacer____ y</p>');
  // AO3 stores the escape decoded; reopening that stored value keeps the text, and saving escapes it again
  const stored = sanitizeValue('content', serialize(marker));
  assert.equal(stored, '<p>x ____spacer____ y</p>');
  assert.equal(parse(stored, 'content').textContent, 'x ____spacer____ y');
  assert.equal(serialize(parse(stored, 'content')), '<p>x ____&#115;pacer____ y</p>');
  // unedited, the snapshot is still the stored bytes (R1): the app sends unedited text back as it was loaded
  const reopened = load(stored, 'content');
  assert.equal(snapshot(reopened, reopened.doc).html, stored);
});

test('S5: overlapping placeholders and attribute values never write a literal ____spacer____, and reload unchanged', () => {
  const both = doc(para(text('a____spacer_____spacer____b')));
  assert.equal(serialize(both), '<p>a____&#115;pacer_____&#115;pacer____b</p>');
  assert.equal(parse(serialize(both), 'content').textContent, 'a____spacer_____spacer____b');
  // the caret offset counts the `&#115;` escapes before the head
  for (let k = 0; k <= 27; k++) {
    const { html: out, headOffset } = serializeDoc(both, { head: 1 + k });
    assert.equal(out.slice(3, headOffset!).replaceAll('&#115;', 's'), 'a____spacer_____spacer____b'.slice(0, k), `head ${k}`);
  }
  const shared = doc(para(text('____spacer____spacer____')));
  assert.equal(serialize(shared), '<p>____&#115;pacer____&#115;pacer____</p>');
  const titled = doc(n.horizontal_rule!.create({ title: 'x____spacer____y' }));
  assert.equal(serialize(titled), '<hr title="x____&#115;pacer____y">');
  assert.equal(parse(serialize(titled), 'content').child(0).attrs.title, 'x____spacer____y');
});

test('S5 fuzz: text and attributes made of placeholder pieces round-trip, and no literal placeholder is written', () => {
  const piece = fc.constantFrom('_', '__', '____', 's', 'spa', 'cer', 'spacer', '____spacer____', 'x', ' ');
  const str = fc.array(piece, { minLength: 1, maxLength: 12 }).map((a) => a.join(''));
  fc.assert(fc.property(str, str, (t, title) => {
    const body = 'x' + t + 'x'; // keeps the paragraph stage's whitespace trimming out of the comparison
    const d = doc(n.paragraph!.create({ title }, [text(body)]));
    const out = serialize(d);
    assert.ok(!out.includes('____spacer____'), out);
    const back = parse(out, 'content').child(0);
    assert.equal(back.textContent, body);
    assert.equal(back.attrs.title, title);
  }), { seed: 4242, numRuns: 2000 });
});

test('S6: one newline between sibling blocks, none elsewhere, nothing at the ends', () => {
  assert.equal(html('<div>a\n\n\nb</div>\n\n<ul><li>x</li><li>y</li></ul>\n'), '<div><p>a</p>\n<p>&nbsp;</p>\n<p>b</p></div>\n<ul><li>x</li>\n<li>y</li></ul>');
  assert.equal(html('  \n  '), '');
});

test('S7 and S9: inline content only in inline blocks; an empty paragraph is <p>&nbsp;</p>', () => {
  assert.equal(html('<p>a</p><p>&nbsp;</p>'), '<p>a</p>\n<p>&nbsp;</p>');
  assert.equal(serialize(doc(para())), ''); // an empty field
  assert.equal(serialize(doc(para(), para())), '<p>&nbsp;</p>\n<p>&nbsp;</p>');
  assert.equal(html('<ul><li>implicit<ul><li>nested</li></ul></li></ul>'), '<ul><li>implicit<ul><li>nested</li></ul></li></ul>');
  assert.equal(html('<ul><li><p>explicit</p></li></ul>'), '<ul><li><p>explicit</p></li></ul>');
});

test('S10: adjacent <br> split the paragraph as AO3 would (three or more add a spacer)', () => {
  assert.equal(html('<p>a<br><br>b</p>'), '<p>a</p>\n<p>b</p>');
  assert.equal(html('<p>a<br><br><br>b</p>'), '<p>a</p>\n<p>&nbsp;</p>\n<p>b</p>');
  assert.equal(html('<h2>a<br><br>b</h2>'), '<h2>a<br>b</h2>');
});

test('S11 and S12: marks nest in spec order, adjacent identical marks merge, the written tag is the parsed one', () => {
  assert.equal(html('<p><i><b>x</b></i><b><i>y</i></b></p>'), '<p><b><i>xy</i></b></p>');
  assert.equal(html('<p><u>u</u><s>s</s><strike>k</strike><del>d</del><sup>1</sup><big>b</big><kbd>k</kbd><abbr title="t">a</abbr></p>'), '<p><u>u</u><s>s</s><strike>k</strike><del>d</del><sup>1</sup><big>b</big><kbd>k</kbd><abbr title="t">a</abbr></p>');
  assert.equal(serialize(doc(para(text('x', m.em!.create(), m.strong!.create(), m.underline!.create())))), '<p><b>x</b></p>'.replace('<b>x</b>', '<strong><em><u>x</u></em></strong>'));
  assert.equal(serialize(doc(para(text('a', m.strong!.create()), text('b', m.strong!.create({ tag: 'b' }))))), '<p><strong>a</strong><b>b</b></p>');
});

test('S13 and the tiers: tables, pre, embeds and empty inline elements are kept verbatim; a plain span is unwrapped', () => {
  const src = '<p>a <span>plain</span> <span class="skin">styled</span> <a name="ch1"></a>b</p>\n<table border="1"><tr><td>c</td></tr></table>\n<pre>  keep\n  this</pre>\n<iframe src="https://www.youtube.com/embed/x" allowfullscreen=""></iframe>';
  const r = load(src, 'content');
  assert.equal(r.doc.childCount, 4);
  assert.equal(r.doc.child(1).type.name, 'raw_block');
  assert.equal(r.doc.child(2).attrs.source, '<pre>  keep\n  this</pre>');
  assert.equal(r.doc.child(3).type.name, 'raw_block');
  assert.deepEqual(r.loss.unwrapped, { span: 1 });
  assert.equal(r.loss.preserved, 4);
  assert.equal(serialize(r.doc), '<p>a plain <span class="skin">styled</span> <a name="ch1" rel="nofollow"></a>b</p>\n<table border="1"><tbody><tr><td>c</td></tr></tbody></table>\n<pre>  keep\n  this</pre>\n<iframe src="https://www.youtube.com/embed/x" allowfullscreen=""></iframe>');
});

test('field variants: class survives in content and notes, never in summary; embeds only in content', () => {
  assert.equal(html('<p class="ab">x</p>', 'content'), '<p class="ab">x</p>');
  assert.equal(html('<p class="ab">x</p>', 'notes'), '<p class="ab">x</p>');
  assert.equal(html('<p class="ab">x</p>', 'summary'), '<p>x</p>');
  assert.equal(html('<iframe src="https://www.youtube.com/embed/x"></iframe>', 'notes'), '');
  assert.deepEqual(FIELD_LIMITS, { content: 510000, notes: 5000, summary: 1250 });
});

test('loss report (6.9): dropped elements and attributes are counted, with the AO3 rule that removes them', () => {
  const r = lint('<p style="a" id="b"><font color="red">x</font><font>y</font><marquee>z</marquee><script>1</script></p><p onclick="x" style="c">w</p>', 'content');
  assert.deepEqual(r.dropped.elements, dict({ font: 2, marquee: 1, script: 1 }));
  // a removed element's own attributes are not counted again
  assert.deepEqual(r.dropped.attributes, dict({ style: 2, id: 1, onclick: 1 }));
  assert.equal(lint('<p class="x y">a</p>', 'summary').dropped.attributes.class, 1);
  const clean = lint('<p>fine <b>text</b></p>', 'content');
  assert.deepEqual(clean.dropped, { elements: dict({}), attributes: dict({}) });
  assert.equal(clean.preserved, 0);
});

test('loss report: javascript: links lose the attribute, unknown tags are unwrapped by AO3 and counted as dropped', () => {
  const r = lint('<a href="javascript:x">l</a><section>s</section>', 'content');
  assert.deepEqual(r.dropped, { elements: dict({ section: 1 }), attributes: dict({ href: 1 }) });
});

test('loss report: elements and attributes named like Object members are counted as numbers', () => {
  const names = ['constructor', 'tostring', 'hasownproperty', 'valueof', '__proto__'];
  const attrs = names.map((a, i) => `${a}="${i}"`).join(' ');
  const r = lint(`<p ${attrs}>x</p><p ${attrs}>y</p><constructor>z</constructor><tostring>w</tostring>`, 'content');
  assert.deepEqual(r.dropped.elements, dict({ constructor: 1, tostring: 1 }));
  const want = dict({});
  const two = { value: 2, enumerable: true, writable: true, configurable: true };
  for (const a of names) Object.defineProperty(want, a, two);
  assert.deepEqual(r.dropped.attributes, want);
  assert.equal(Object.getPrototypeOf(r.dropped.attributes), null);
  for (const a of names) assert.equal(typeof r.dropped.attributes[a], 'number', a);
  assert.equal(JSON.parse(JSON.stringify(r.dropped)).attributes.__proto__, 2, 'the bridge sends an ordinary count');
  // a name never dropped reads as absent, not as an inherited member
  const clean = lint('<p>fine</p>', 'content');
  for (const a of names) assert.equal(clean.dropped.elements[a], undefined, a);
});

test('lookup tables: names like Object members are unknown schemes, media elements and variants', () => {
  const names = ['constructor', '__proto__', 'toString', 'tostring', 'hasOwnProperty', 'valueOf', 'valueof'];
  for (const a of names) {
    // a scheme with no default port in either URL library, like any unknown scheme
    assert.equal(rubyDefaultPort(a), null, a);
    assert.equal(addressableDefaultPort(a), null, a);
    assert.equal(isMediaElement(a), false, a);
    // not a variant: refused like any other unknown name, before any cleaning is attempted
    const refused = { name: 'TypeError', message: `unknown variant: ${a}` };
    assert.throws(() => sanitizeValue(a as 'content', '<p>x</p>'), refused);
  }
  assert.throws(() => sanitizeValue('nope' as 'content', 'x'), { name: 'TypeError', message: /^unknown variant/ });
  // the known entries still read as before
  assert.equal(rubyDefaultPort('https'), 443);
  assert.equal(rubyDefaultPort('ldaps'), 636);
  assert.equal(addressableDefaultPort('svn+ssh'), 22);
  assert.equal(addressableDefaultPort('ws'), null, 'Addressable has no default port for ws');
  for (const t of ['audio', 'video', 'source', 'track']) assert.equal(isMediaElement(t), true, t);
  assert.equal(isMediaElement('img'), false);
  // through the public functions: a scheme named like an Object member keeps its explicit port, as an unknown one does
  assert.equal(joinUrl('constructor://h:80/a/b', '../c'), 'constructor://h:80/c');
  assert.equal(joinUrl('constructor://h/a/b', '//o/p'), 'constructor://o/p');
  assert.equal(normalizeUrl('constructor://H:80/'), 'constructor://h:80/');
  assert.equal(normalizeUrl('http://H:80/'), 'http://h/');
  assert.equal(sanitizeValue('content', '<constructor loop="x">z</constructor>'), '<p>z</p>');
});

test('plain-text lines that read "br", "short" or "long" stay text at the start, middle and end', () => {
  for (const w of ['br', 'short', 'long']) {
    assert.equal(paragraphStage(`${w}\na`), `<p>${w}<br>\na</p>`);
    assert.equal(paragraphStage(`a\n${w}\nb`), `<p>a<br>\n${w}<br>\nb</p>`);
    assert.equal(paragraphStage(`a\n${w}`), `<p>a<br>\n${w}</p>`);
    assert.equal(paragraphStage(`a\n\n${w}\n\nb`), `<p>a</p>\n<p>${w}</p>\n<p>b</p>`);
    // the word behaves exactly like any other word, whatever newlines surround it
    for (const tpl of ['W\n\n\nx', 'x\n\n\nW', 'x\nW\n\nW\n\n\nW', 'W', '<b>x\nW</b>', '<title>x\nW\n\ny</title>']) {
      const like = paragraphStage(tpl.replaceAll('W', 'word')).replaceAll('word', w);
      assert.equal(paragraphStage(tpl.replaceAll('W', w)), like, tpl);
    }
    const value = `${w}\nmiddle ${w}\n${w}\n\n${w}`;
    assert.equal(sanitizeValue('content', value), `<p>${w}<br>\nmiddle ${w}<br>\n${w}</p>\n<p>${w}</p>`);
    // load, snapshot with no edit, an edit, and a reload of what the edit wrote
    const loaded = load(value, 'content');
    assert.equal(loaded.doc.textContent.split(w).length - 1, 4);
    assert.equal(snapshot(loaded, loaded.doc).html, value);
    const st = EditorState.create({ doc: loaded.doc });
    const edited = st.apply(st.tr.insertText('X', 1)).doc;
    const written = snapshot(loaded, edited).html;
    assert.equal(written, `<p>X${w}<br>middle ${w}<br>${w}</p>\n${w}`); // the untouched block keeps its source bytes
    assert.ok(parse(written, 'content').eq(edited));
  }
});

test('R1 through snapshot: an unedited document returns the original bytes, an edited one the serializer output', () => {
  const src = '<P>a</P>\r\n\r\n\r\nb &amp; c'; // whitespace around a block is insignificant to AO3
  const loaded = load(src, 'content');
  assert.equal(snapshot(loaded, loaded.doc).html, src);
  const st = EditorState.create({ doc: loaded.doc });
  const edited = st.apply(st.tr.insertText('X', 2)).doc;
  assert.equal(snapshot(loaded, edited).html, '<p>aX</p>\n<p>b &amp; c</p>');
});

// ---- caret maps (7.5) ------------------------------------------------------------------------------------

function textPositions(d: PMNode): { pos: number; ch: string }[] {
  const out: { pos: number; ch: string }[] = [];
  d.descendants((node, pos) => { if (node.isText) for (let i = 0; i < node.text!.length; i++) out.push({ pos: pos + i, ch: node.text![i]! }); });
  return out;
}

test('caret: HTML offset -> position -> HTML offset lands on the same character (entities, tags, CRLF, comments)', () => {
  const src = '<p class="x">Hello &amp; <b>wor&lt;ld</b> &#x1F600;!</p>\r\n\r\nSecond <!-- c --> para\r\nwith &copy; and <i>more</i>\r\n<table><tr><td>cell</td></tr></table>\r\nLast <3 line';
  const loaded = load(src, 'content');
  let checked = 0;
  for (const { pos, ch } of textPositions(loaded.doc)) {
    if (/\s/.test(ch) || /[\udc00-\udfff]/.test(ch)) continue; // no caret between the halves of a surrogate pair
    const off = loaded.sources.offsetForPos(pos);
    assert.notEqual(off, null, `no offset for pos ${pos} (${ch})`);
    const back = activate(loaded, off!);
    assert.deepEqual(back, { pos, caretFound: true }, `char ${JSON.stringify(ch)} at pos ${pos}, offset ${off}`);
    checked++;
  }
  assert.ok(checked > 40);
  // the offset is where the character is written in the original text
  const posOfCopy = textPositions(loaded.doc).find((p) => p.ch === '©')!.pos;
  assert.equal(src.slice(loaded.sources.offsetForPos(posOfCopy)!).slice(0, 6), '&copy;');
});

test('caret: offsets inside a tag, a comment or a reference move to the end of that token; past the end is not found', () => {
  const src = '<p>ab <b>cd</b> &amp; ef</p>';
  const loaded = load(src, 'content');
  const at = (o: number) => activate(loaded, o);
  const posOf = (ch: string, nth = 0) => textPositions(loaded.doc).filter((p) => p.ch === ch)[nth]!.pos;
  assert.deepEqual(at(src.indexOf('<b>') + 1), { pos: posOf('c'), caretFound: true });
  assert.deepEqual(at(src.indexOf('&amp;') + 2), { pos: posOf('e'), caretFound: true });
  assert.deepEqual(at(src.indexOf('d')), { pos: posOf('d'), caretFound: true });
  assert.equal(at(src.length + 50).caretFound, false);
  assert.equal(at(-5).caretFound, true);
});

test('caret: an offset inside a preserved atom lands in the text after it', () => {
  const src = '<p>before</p>\n<table><tr><td>cell</td></tr></table>\n<p>after</p>';
  const loaded = load(src, 'content');
  const r = activate(loaded, src.indexOf('cell'));
  const afterPos = textPositions(loaded.doc).find((p) => p.ch === 'a' && loaded.doc.textBetween(p.pos, p.pos + 5) === 'after')!.pos;
  assert.deepEqual(r, { pos: afterPos, caretFound: true });
});

test('caret after an edit: the serializer reports the output offset of the head, escapes included', () => {
  fc.assert(fc.property(docArb('content'), fc.nat(), (d, pick) => {
    const chars = textPositions(d);
    fc.pre(chars.length > 0);
    const { pos, ch } = chars[pick % chars.length]!;
    const { html: out, headOffset } = serializeDoc(d, { head: pos });
    assert.notEqual(headOffset, null);
    const esc = ch === '&' ? '&amp;' : ch === '<' ? '&lt;' : ch === '>' ? '&gt;' : ch === ' ' ? '&nbsp;' : ch;
    const rest = out.slice(headOffset!);
    // the head sits before the character, possibly just before a closing/opening tag boundary that shares the offset
    // (or before the `&#115;` that keeps a literal ____spacer____ from being deleted by AO3, departure 1)
    assert.ok(rest.startsWith(esc) || (ch === 's' && rest.startsWith('&#115;')) || /^(<\/?[a-z0-9]+[^>]*>)+/.test(rest), `head ${pos} in ${out}`);
  }), { seed: 576576, numRuns: 500 });
});

test('caret in an untouched block of an edited document is mapped through the slice', () => {
  const src = 'First para\n\nSecond para\n\nThird para';
  const loaded = load(src, 'content');
  const st = EditorState.create({ doc: loaded.doc });
  const edited = st.apply(st.tr.insertText('X', loaded.doc.child(0).nodeSize + 1)).doc; // edit block 1
  // head in block 2 ("Third"): block 2 is untouched, its slice is the original text
  let p2 = 0;
  for (let i = 0; i < 2; i++) p2 += edited.child(i).nodeSize;
  const res = serializeDoc(edited, { sources: loaded.sources, head: p2 + 1 + 2 });
  assert.equal(res.html.slice(res.headOffset!, res.headOffset! + 3), 'ird');
});
