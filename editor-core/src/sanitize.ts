// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
//
// The sanitizing stage (spec D). It reproduces the published behaviour of the Sanitize gem 6.1.0 (MIT) over an
// HTML5 fragment: a top-down walk where each node passes through the custom transformers and then the element,
// comment and doctype cleaners, with the allowlists and extra rules that the spec lists for each variant.

import { Kind, N } from './dom.ts';
import { childrenToHtml, parseIn } from './html5.ts';
import { isBlank, strip } from './ruby.ts';
import { InvalidUriError, joinUrl, normalizeUrl, parseUrl } from './addressable.ts';
import { REMOVE_CONTENTS } from './paragraph-maker.ts';

/**
 * What the sanitizer removed, by element and attribute name, and how many values it changed. The counts are kept in
 * objects without a prototype, so a name such as `constructor` or `__proto__` is counted like any other.
 */
export type SanitizeReport = { elements: Record<string, number>; attributes: Record<string, number>; normalized: number };
const newCounts = (): Record<string, number> => Object.create(null) as Record<string, number>;
export const newReport = (): SanitizeReport => ({ elements: newCounts(), attributes: newCounts(), normalized: 0 });
export type Variant = 'content' | 'notes' | 'summary';
export type CleanOptions = { appUrl?: string; report?: SanitizeReport };
export const DEFAULT_APP_URL = 'https://archiveofourown.org';

/** Raised where the cleaning cannot continue (spec D.4); the caller gets it unchanged. */
export class SanitizerFailure extends Error {
  constructor(message = 'sanitizer failure') {
    super(message);
    this.name = 'SanitizerFailure';
  }
}

// ---------------------------------------------------------------------------------------------------------
// Configuration (spec D.1, D.3, D.4)
// ---------------------------------------------------------------------------------------------------------

const RELATIVE = ':relative';

type Config = {
  elements: Set<string>;
  /** Allowed attributes per element, already merged with the attributes allowed on every element. */
  attributes: Map<string, Set<string>>;
  all: Set<string>;
  protocols: Map<string, Map<string, Set<string>>>;
  addAttributes: Map<string, [string, string][]>;
  removeContents: Set<string>;
  whitespace: Set<string>;
};

const HEADINGS = ['h1', 'h2', 'h3', 'h4', 'h5', 'h6'];

const ELEMENTS = [
  'a', 'abbr', 'acronym', 'address', 'b', 'big', 'blockquote', 'br', 'caption', 'center', 'cite', 'code', 'col',
  'colgroup', 'dd', 'del', 'details', 'dfn', 'div', 'dl', 'dt', 'em', 'figcaption', 'figure', ...HEADINGS, 'hr', 'i',
  'img', 'ins', 'kbd', 'li', 'ol', 'p', 'pre', 'q', 'rp', 'rt', 'ruby', 's', 'samp', 'small', 'span', 'strike',
  'strong', 'sub', 'summary', 'sup', 'table', 'tbody', 'td', 'tfoot', 'th', 'thead', 'tr', 'tt', 'u', 'ul', 'var',
];

const ELEMENT_ATTRIBUTES: Record<string, string[]> = {
  a: ['href', 'name'],
  blockquote: ['cite'],
  col: ['span', 'width'],
  colgroup: ['span', 'width'],
  details: ['open'],
  hr: ['align', 'width'],
  img: ['align', 'alt', 'border', 'height', 'src', 'width'],
  ol: ['start', 'type'],
  q: ['cite'],
  table: ['border', 'summary', 'width'],
  td: ['abbr', 'axis', 'colspan', 'height', 'rowspan', 'width'],
  th: ['abbr', 'axis', 'colspan', 'height', 'rowspan', 'scope', 'width'],
  ul: ['type'],
};

/**
 * A frozen copy of `o` without a prototype, so that a lookup by an untrusted name (an element or variant name) sees
 * only the table's own entries: `constructor`, `__proto__` or `toString` read as unknown, not as Object members.
 */
const table = <T>(o: Record<string, T>): Readonly<Record<string, T>> =>
  Object.freeze(Object.assign(Object.create(null) as Record<string, T>, o));

const MEDIA_ATTRIBUTES = table<string[]>({
  audio: ['class', 'controls', 'crossorigin', 'dir', 'loop', 'muted', 'preload', 'src', 'title'],
  video: [
    'class', 'controls', 'crossorigin', 'dir', 'height', 'loop', 'muted', 'playsinline', 'poster', 'preload', 'src',
    'title', 'width',
  ],
  source: ['src', 'type'],
  track: ['default', 'kind', 'label', 'src', 'srclang'],
});

/** Whether `name` (lower case) is one of the media elements of D.3 (own entries only). Exported for the tests. */
export const isMediaElement = (name: string): boolean => Object.hasOwn(MEDIA_ATTRIBUTES, name);

const WEB = ['http', 'https'];
const PROTOCOLS: Record<string, Record<string, string[]>> = {
  a: { href: ['ftp', 'http', 'https', 'mailto', RELATIVE] },
  blockquote: { cite: ['http', 'https', RELATIVE] },
  q: { cite: ['http', 'https', RELATIVE] },
  img: { src: WEB },
};
const MEDIA_PROTOCOLS: Record<string, Record<string, string[]>> = {
  audio: { src: WEB },
  video: { src: WEB, poster: WEB },
  source: { src: WEB },
  track: { src: WEB },
};

const WHITESPACE = [
  'address', 'article', 'aside', 'blockquote', 'br', 'dd', 'div', 'dl', 'dt', 'footer', ...HEADINGS, 'header',
  'hgroup', 'hr', 'li', 'nav', 'ol', 'p', 'pre', 'section', 'ul',
];

function makeConfig(c: {
  elements: string[];
  all?: string[];
  attributes?: Record<string, string[]>;
  protocols?: Record<string, Record<string, string[]>>;
  add?: Record<string, [string, string][]>;
  removeContents?: string[];
  whitespace?: string[];
}): Config {
  const all = new Set(c.all ?? []);
  const attributes = new Map<string, Set<string>>();
  for (const [el, list] of Object.entries(c.attributes ?? {})) attributes.set(el, new Set([...list, ...all]));
  const protocols = new Map<string, Map<string, Set<string>>>();
  for (const [el, byAttr] of Object.entries(c.protocols ?? {})) {
    protocols.set(el, new Map(Object.entries(byAttr).map(([a, list]) => [a, new Set(list)])));
  }
  return {
    elements: new Set(c.elements),
    attributes,
    all,
    protocols,
    addAttributes: new Map(Object.entries(c.add ?? {})),
    removeContents: new Set(c.removeContents ?? []),
    whitespace: new Set(c.whitespace ?? []),
  };
}

const MEDIA_ADD: Record<string, [string, string][]> = {
  audio: [['controls', 'controls'], ['crossorigin', 'anonymous'], ['preload', 'metadata']],
  video: [['controls', 'controls'], ['playsinline', 'playsinline'], ['crossorigin', 'anonymous'], ['preload', 'metadata']],
};

const CONFIGS: Readonly<Record<Variant, Config>> = table<Config>({
  content: makeConfig({
    elements: [...ELEMENTS, 'audio', 'video', 'source', 'track'],
    all: ['align', 'dir', 'lang', 'title', 'class'],
    attributes: { ...ELEMENT_ATTRIBUTES, ...MEDIA_ATTRIBUTES },
    protocols: { ...PROTOCOLS, ...MEDIA_PROTOCOLS },
    add: { a: [['rel', 'nofollow']], ...MEDIA_ADD },
    removeContents: REMOVE_CONTENTS,
    whitespace: WHITESPACE,
  }),
  notes: makeConfig({
    elements: ELEMENTS,
    all: ['align', 'dir', 'lang', 'title', 'class'],
    attributes: ELEMENT_ATTRIBUTES,
    protocols: PROTOCOLS,
    add: { a: [['rel', 'nofollow']] },
    removeContents: REMOVE_CONTENTS,
    whitespace: WHITESPACE,
  }),
  summary: makeConfig({
    elements: ELEMENTS,
    all: ['align', 'dir', 'lang', 'title'],
    attributes: ELEMENT_ATTRIBUTES,
    protocols: PROTOCOLS,
    add: { a: [['rel', 'nofollow']] },
    removeContents: REMOVE_CONTENTS,
    whitespace: WHITESPACE,
  }),
});

/** The configuration of a variant; anything else, a name such as `constructor` included, is refused. */
function configFor(variant: Variant): Config {
  if (!Object.hasOwn(CONFIGS, variant)) throw new TypeError(`unknown variant: ${String(variant)}`);
  return CONFIGS[variant];
}

/**
 * Whether the variant's allowlist can keep attribute `attr` (lower case) on element `tag`: an upper bound on what
 * survives (protocol checks and transformers may still drop it). The paragraph stage uses it to size its splits.
 */
export function keepsAttribute(variant: Variant): (tag: string, attr: string) => boolean {
  const c = configFor(variant);
  return (tag, attr) => (c.attributes.get(tag) ?? c.all).has(attr) || (c.addAttributes.get(tag) ?? []).some(([k]) => k === attr);
}

// Embedded players (D.3). Each source: its name, the start the normalized URL must have, and whether it may pass
// player settings (flashvars).
type EmbedSource = { name: string; starts: string[]; flashvars: boolean };
const EMBED_SOURCES: EmbedSource[] = [
  { name: '4shared', starts: ['4shared.com/web/embed'], flashvars: false },
  { name: 'audio.com', starts: ['audio.com/embed/audio/'], flashvars: false },
  { name: 'archive.org', starts: ['archive.org/embed/'], flashvars: false },
  { name: 'bilibili', starts: ['bilibili.com/', 'player.bilibili.com/'], flashvars: false },
  { name: 'criticalcommons', starts: ['criticalcommons.org/'], flashvars: true },
  { name: 'podfic', starts: ['podfic.com/'], flashvars: true },
  { name: 'soundcloud', starts: ['soundcloud.com/', 'w.soundcloud.com/'], flashvars: true },
  { name: 'spotify', starts: ['spotify.com/', 'open.spotify.com/'], flashvars: true },
  { name: 'vidders.net', starts: ['vidders.net/'], flashvars: true },
  { name: 'viddertube', starts: ['viddertube.com/'], flashvars: false },
  { name: 'vimeo', starts: ['vimeo.com/', 'player.vimeo.com/'], flashvars: false },
  { name: 'youtube', starts: ['youtube.com/', 'youtube-nocookie.com/'], flashvars: false },
];
const escapeRe = (s: string) => s.replace(/[.*+?^${}()|[\]\\/-]/g, '\\$&');
const EMBED_MATCHERS = EMBED_SOURCES.map((s) => ({
  source: s,
  re: new RegExp(`(?:^|(?<=\\n))(?:${s.starts.map(escapeRe).join('|')})`),
}));

const IFRAME_CONFIG = makeConfig({
  elements: ['iframe'],
  attributes: { iframe: ['allow', 'allowfullscreen', 'frameborder', 'height', 'src', 'title', 'class', 'type', 'width'] },
});
const embedConfig = (flashvars: boolean) => makeConfig({
  elements: ['embed'],
  attributes: { embed: ['allowfullscreen', 'height', 'src', 'type', 'width', ...(flashvars ? ['wmode', 'flashvars'] : [])] },
  add: {
    embed: [
      ['allowscriptaccess', 'never'],
      ['allownetworking', 'internal'],
      ...(flashvars ? [] : [['flashvars', '']] as [string, string][]),
    ],
  },
});
const EMBED_CONFIGS = { true: embedConfig(true), false: embedConfig(false) };

/** The source an embed URL comes from, or null (D.3). */
function embedSource(url: string): EmbedSource | null {
  const bare = url.replace(/(?:^|(?<=\n))(?:https?:)?\/\/(?:www\.)?/i, '');
  let normalized: string;
  try {
    normalized = normalizeUrl(bare);
  } catch (e) {
    if (e instanceof InvalidUriError) return null;
    throw e;
  }
  for (const m of EMBED_MATCHERS) if (m.re.test(normalized)) return m.source;
  return null;
}

// ---------------------------------------------------------------------------------------------------------
// The walk and the cleaners
// ---------------------------------------------------------------------------------------------------------

/**
 * The protocol at the start of an attribute value, or null when it has none (spec D.1). Gives the same result as the
 * pattern `^[ \t\r\n\f\v]*([^/#]*?)(?::|&#0*58|&#x0*3a)` (case-insensitive), but in one pass: that pattern backtracks
 * over a long run of leading whitespace and takes time quadratic in its length.
 *
 * Leading ASCII whitespace is skipped; the protocol is everything from there up to the first `:`, `&#58` or `&#x3a`
 * (any number of leading zeros, any case), provided no `/` or `#` comes first.
 */
export function protocolOf(value: string): string | null {
  const n = value.length;
  let start = 0;
  while (start < n && ASCII_SPACE.has(value.charCodeAt(start))) start++;
  for (let i = start; i < n; i++) {
    const c = value.charCodeAt(i);
    if (c === 0x3a /* : */) return value.slice(start, i);
    if (c === 0x26 /* & */ && value.charCodeAt(i + 1) === 0x23 /* # */ && isColonReference(value, i + 2)) return value.slice(start, i);
    if (c === 0x2f /* / */ || c === 0x23 /* # */) return null;
  }
  return null;
}

/** ASCII whitespace as Ruby's `\s` has it: space, tab, CR, LF, FF, VT. */
const ASCII_SPACE = new Set([0x20, 0x09, 0x0d, 0x0a, 0x0c, 0x0b]);

/** Whether `0*58` or `[xX]0*3[aA]` starts at `i` (what follows it does not matter). */
function isColonReference(s: string, i: number): boolean {
  const hex = s.charCodeAt(i) === 0x78 || s.charCodeAt(i) === 0x58;
  if (hex) i++;
  while (s.charCodeAt(i) === 0x30) i++;
  return hex ? s[i] === '3' && (s[i + 1] === 'a' || s[i + 1] === 'A') : s[i] === '5' && s[i + 1] === '8';
}
const UNSAFE_ESCAPES = table<string>({ ' ': '%20', '"': '%22' });

type Env = { node: N; name: string; allowlisted: boolean };
type Transformer = (env: Env) => void;

/** Adds one to `key`, reading only own properties (a report built by a caller may have a prototype). */
const bump = (counts: Record<string, number>, key: string) => {
  if (Object.hasOwn(counts, key)) counts[key] += 1;
  else Object.defineProperty(counts, key, { value: 1, writable: true, enumerable: true, configurable: true });
};

class Sanitizer {
  readonly allowlist = new Set<N>();
  private readonly config: Config;
  private readonly transformers: Transformer[];
  private readonly report: SanitizeReport | undefined;

  constructor(config: Config, transformers: Transformer[], report: SanitizeReport | undefined) {
    this.config = config;
    this.transformers = transformers;
    this.report = report;
  }

  run(root: N): void {
    this.traverse(root);
  }

  private traverse(node: N): void {
    this.transform(node);
    let child = node.first;
    while (child) {
      const prev = child.prev;
      this.traverse(child);
      if (child.parent === node) child = child.next;
      else child = prev ? prev.next : node.first;
    }
  }

  private transform(node: N): void {
    for (const t of this.transformers) {
      t({ node, name: node.name.toLowerCase(), allowlisted: this.allowlist.has(node) });
    }
    this.cleanElement({ node, name: node.name.toLowerCase(), allowlisted: this.allowlist.has(node) });
    if ((node.kind === Kind.Comment || node.kind === Kind.Doctype) && node.parent) {
      if (node.kind === Kind.Comment) this.countElement('#comment');
      node.unlink();
    }
  }

  private countElement(name: string): void {
    if (this.report) bump(this.report.elements, name);
  }

  private removeAttribute(node: N, name: string): void {
    node.removeAttr(name);
    if (this.report) bump(this.report.attributes, name);
  }

  private cleanElement(env: Env): void {
    const { node, name } = env;
    if (node.kind !== Kind.Element || env.allowlisted) return;
    const c = this.config;
    if (!c.elements.has(name)) {
      if (!node.parent) return;
      if (c.whitespace.has(name)) {
        node.insertBefore(N.text(' '));
        if (node.first) node.insertAfter(N.text(' '));
      }
      if (node.first && !c.removeContents.has(name)) {
        for (const kid of node.children()) node.insertBefore(kid);
      }
      node.unlink();
      this.countElement(name);
      return;
    }
    const allowed = c.attributes.get(name) ?? c.all;
    const protocols = c.protocols.get(name);
    for (const attr of [...node.attrs]) {
      const attrName = attr.name.toLowerCase();
      if (!allowed.has(attrName)) {
        this.removeAttribute(node, attr.name);
        continue;
      }
      const list = protocols?.get(attrName);
      if (list) {
        const protocol = protocolOf(attr.value);
        if (protocol !== null ? !list.has(protocol.toLowerCase()) : !list.has(RELATIVE)) {
          this.removeAttribute(node, attr.name);
          continue;
        }
        attr.value = strip(attr.value);
      }
      if (attrName === 'action' || attrName === 'href' || attrName === 'src' || (name === 'a' && attrName === 'name')) {
        attr.value = attr.value.replace(/[ "]/g, (ch) => UNSAFE_ESCAPES[ch]);
      }
    }
    for (const [key, value] of c.addAttributes.get(name) ?? []) node.setAttr(key, value);
    if (name === 'iframe') {
      for (const kid of node.children()) kid.unlink();
    } else if (name === 'noscript') {
      node.unlink();
    }
  }
}

/** Sanitize.node! on one subtree with its own configuration (used for embedded players). */
function cleanSubtree(node: N, config: Config, report: SanitizeReport | undefined): void {
  new Sanitizer(config, [], report).run(node);
}

// ---------------------------------------------------------------------------------------------------------
// Custom transformers (D.2, D.3, D.4)
// ---------------------------------------------------------------------------------------------------------

const CLASS_TOKEN = /^[A-Za-z][A-Za-z0-9_-]+$/;

function classTransformer(report: SanitizeReport | undefined): Transformer {
  return ({ node }) => {
    if (node.kind !== Kind.Element) return;
    const value = node.attr('class');
    if (value === undefined || isBlank(value)) return; // blank as ActiveSupport has it: U+FEFF is not blank
    const tokens = value.split(/[ \t\n\v\f\r\0]+/).filter((t) => t !== '');
    const kept = tokens.filter((t) => CLASS_TOKEN.test(t));
    node.setAttr('class', kept.join(' '));
    if (kept.length < tokens.length && report) bump(report.attributes, 'class');
  };
}

const detailsTransformer: Transformer = ({ node, name }) => {
  if (node.kind === Kind.Element && name === 'details' && node.hasAttr('open')) node.setAttr('open', 'open');
};

function imageTransformer(appUrl: string, report: SanitizeReport | undefined): Transformer {
  return ({ node, name }) => {
    if (node.kind !== Kind.Element || name !== 'img') return;
    const src = node.attr('src');
    if (src === undefined) return;
    let joined: string;
    try {
      joined = joinUrl(appUrl, src);
    } catch (e) {
      if (e instanceof InvalidUriError) return;
      throw e;
    }
    if (joined !== src) {
      node.setAttr('src', joined);
      if (report) report.normalized += 1;
    }
  };
}

function embedTransformer(allowlist: () => Set<N>, report: SanitizeReport | undefined): Transformer {
  return ({ node, name }) => {
    if (node.kind !== Kind.Element || (name !== 'iframe' && name !== 'embed')) return;
    const src = node.attr('src');
    if (src === undefined) return;
    const source = embedSource(src);
    if (!source) return;
    const https = source.name !== 'criticalcommons';
    if (https) node.setAttr('src', src.replace(/^http:/, 'https:'));
    if (name === 'iframe') {
      const allow = node.attr('allow');
      if (allow !== undefined && allow !== '') {
        if (allow.split(/[\s;,]+/).includes('fullscreen')) node.setAttr('allow', 'fullscreen');
        else {
          node.removeAttr('allow');
          if (report) bump(report.attributes, 'allow');
        }
      }
      cleanSubtree(node, IFRAME_CONFIG, report);
    } else {
      const flashvars = node.attr('flashvars');
      if (source.flashvars && https && flashvars !== undefined) {
        node.setAttr('flashvars', flashvars.replace(/http:/g, 'https:').replace(/http%3A/g, 'https%3A'));
      }
      cleanSubtree(node, EMBED_CONFIGS[source.flashvars ? 'true' : 'false'], report);
    }
    allowlist().add(node);
  };
}

const OWN_NAME_VALUES = ['default', 'loop', 'muted'];

const mediaTransformer: Transformer = ({ node, name }) => {
  if (node.kind !== Kind.Element || !isMediaElement(name)) return;
  const src = name === 'audio' || name === 'video' ? node.attr('src') : undefined;
  if (src !== undefined && src !== '') {
    const url = /^http/.test(src) ? src : 'https://' + src;
    try {
      parseUrl(url);
    } catch (e) {
      if (e instanceof InvalidUriError) throw new SanitizerFailure(`invalid media URL: ${e.message}`);
      throw e;
    }
  }
  for (const a of OWN_NAME_VALUES) if (node.hasAttr(a)) node.setAttr(a, a);
};

// ---------------------------------------------------------------------------------------------------------
// Entry point
// ---------------------------------------------------------------------------------------------------------

// U+0001-0008, 000B, 000E-001F, 007F-009F, FDD0-FDEF, FFFE-FFFF and the last two code points of every
// supplementary plane (written as surrogate pairs).
const UNSUITABLE = /[\u0001-\u0008\u000b\u000e-\u001f\u007f-\u009f\ufdd0-\ufdef\ufffe\uffff]|[\ud83f\ud87f\ud8bf\ud8ff\ud93f\ud97f\ud9bf\ud9ff\uda3f\uda7f\udabf\udaff\udb3f\udb7f\udbbf\udbff][\udffe\udfff]/g;

/** Sanitizes an already-paragraphed HTML string for one variant (spec D). */
export function sanitizeHtml(variant: Variant, html: string, appUrl: string, report?: SanitizeReport): string {
  const frag = parseIn('body', html.replace(UNSUITABLE, ''));
  const transformers: Transformer[] = [];
  let sanitizer: Sanitizer | null = null;
  if (variant !== 'summary') transformers.push(classTransformer(report));
  transformers.push(detailsTransformer, imageTransformer(appUrl, report));
  if (variant === 'content') transformers.push(embedTransformer(() => sanitizer!.allowlist, report), mediaTransformer);
  sanitizer = new Sanitizer(configFor(variant), transformers, report);
  sanitizer.run(frag);
  return childrenToHtml(frag, true);
}
