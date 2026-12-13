// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// The allow-list sanitizer (spec section 4), on the small libxml2-like DOM of dom.ts.
import { Kind, N } from './dom.ts';
import { childrenToHtml, parseIn } from './html5.ts';
import { REMOVE_CONTENTS } from './paragraph-maker.ts';
import { isBlank, strip } from './ruby.ts';
import { InvalidURIError, addressableNormalize, addressableNormalizedHost, uriJoin } from './addressable.ts';

export type SanitizeReport = { elements: Record<string, number>; attributes: Record<string, number>; normalized: number };
export const newReport = (): SanitizeReport => ({ elements: {}, attributes: {}, normalized: 0 });
export type Variant = 'content' | 'notes' | 'summary';
export type CleanOptions = { appUrl?: string; report?: SanitizeReport };
export const DEFAULT_APP_URL = 'https://archiveofourown.org';

export class SanitizerFailure extends Error {
  constructor(message = 'Sanitizer failure') {
    super(message);
    this.name = 'SanitizerFailure';
  }
}

// ---------------------------------------------------------------------------------------------------------------
// Configurations
type ConfigSpec = {
  elements: string[];
  attributes: Record<string, string[]>; // 'all' for every element
  add?: Record<string, Record<string, string>>;
  protocols?: Record<string, Record<string, string[]>>;
  removeContents?: string[];
};

type Config = {
  elements: Set<string>;
  attributes: Map<string, Set<string>>; // per element, already merged with 'all'; 'all' kept under its own key
  add: Record<string, Record<string, string>>;
  protocols: Record<string, Record<string, Set<string>>>;
  removeContents: Set<string>;
};

const WHITESPACE_ELEMENTS = new Set([
  'address', 'article', 'aside', 'blockquote', 'br', 'dd', 'div', 'dl', 'dt', 'footer', 'h1', 'h2', 'h3', 'h4', 'h5',
  'h6', 'header', 'hgroup', 'hr', 'li', 'nav', 'ol', 'p', 'pre', 'section', 'ul',
]);

function makeConfig(spec: ConfigSpec): Config {
  const all = spec.attributes.all;
  const attributes = new Map<string, Set<string>>();
  for (const [el, list] of Object.entries(spec.attributes)) {
    attributes.set(el, el === 'all' ? new Set(list) : new Set([...list, ...(all ?? [])]));
  }
  const protocols: Record<string, Record<string, Set<string>>> = {};
  for (const [el, byAttr] of Object.entries(spec.protocols ?? {})) {
    protocols[el] = {};
    for (const [a, list] of Object.entries(byAttr)) protocols[el]![a] = new Set(list);
  }
  return {
    elements: new Set(spec.elements),
    attributes,
    add: spec.add ?? {},
    protocols,
    removeContents: new Set(spec.removeContents ?? REMOVE_CONTENTS),
  };
}

const ARCHIVE_ELEMENTS = [
  'a', 'abbr', 'acronym', 'address', 'b', 'big', 'blockquote', 'br', 'caption', 'center', 'cite', 'code', 'col',
  'colgroup', 'details', 'figcaption', 'figure', 'dd', 'del', 'dfn', 'div', 'dl', 'dt', 'em', 'h1', 'h2', 'h3', 'h4',
  'h5', 'h6', 'hr', 'i', 'img', 'ins', 'kbd', 'li', 'ol', 'p', 'pre', 'q', 'rp', 'rt', 'ruby', 's', 'samp', 'small',
  'span', 'strike', 'strong', 'sub', 'summary', 'sup', 'table', 'tbody', 'td', 'tfoot', 'th', 'thead', 'tr', 'tt', 'u',
  'ul', 'var',
];
const ARCHIVE_ATTRIBUTES: Record<string, string[]> = {
  all: ['align', 'dir', 'lang', 'title'],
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
const ARCHIVE_ADD: Record<string, Record<string, string>> = { a: { rel: 'nofollow' } };
const ARCHIVE_PROTOCOLS: Record<string, Record<string, string[]>> = {
  a: { href: ['ftp', 'http', 'https', 'mailto', 'relative'] },
  blockquote: { cite: ['http', 'https', 'relative'] },
  img: { src: ['http', 'https'] },
  q: { cite: ['http', 'https', 'relative'] },
};

const ARCHIVE = makeConfig({ elements: ARCHIVE_ELEMENTS, attributes: ARCHIVE_ATTRIBUTES, add: ARCHIVE_ADD, protocols: ARCHIVE_PROTOCOLS });
const CSS_ALLOWED = makeConfig({
  elements: ARCHIVE_ELEMENTS,
  attributes: { ...ARCHIVE_ATTRIBUTES, all: [...ARCHIVE_ATTRIBUTES.all!, 'class'] },
  add: ARCHIVE_ADD,
  protocols: ARCHIVE_PROTOCOLS,
});

const OBJECT_CONFIG = makeConfig({
  elements: ['embed', 'object', 'param'],
  attributes: { embed: ['allowfullscreen', 'height', 'src', 'type', 'width'], object: ['height', 'width'], param: ['name', 'value'] },
});
const embedConfig = (flashvars: boolean) => makeConfig({
  elements: ['embed', 'iframe'],
  attributes: {
    embed: ['allowfullscreen', 'height', 'src', 'type', 'width', ...(flashvars ? ['wmode', 'flashvars'] : [])],
    iframe: ['allow', 'allowfullscreen', 'frameborder', 'height', 'src', 'title', 'class', 'type', 'width'],
  },
});
const EMBED_FLASHVARS = embedConfig(true);
const EMBED_PLAIN = embedConfig(false);

const MEDIA = makeConfig({
  elements: [...ARCHIVE_ELEMENTS, 'audio', 'video', 'source', 'track'],
  attributes: {
    ...ARCHIVE_ATTRIBUTES,
    audio: ['class', 'controls', 'crossorigin', 'dir', 'loop', 'muted', 'preload', 'src', 'title'],
    video: ['class', 'controls', 'crossorigin', 'dir', 'height', 'loop', 'muted', 'playsinline', 'poster', 'preload', 'src', 'title', 'width'],
    source: ['src', 'type'],
    track: ['default', 'kind', 'label', 'src', 'srclang'],
  },
  add: {
    ...ARCHIVE_ADD,
    audio: { controls: 'controls', crossorigin: 'anonymous', preload: 'metadata' },
    video: { controls: 'controls', playsinline: 'playsinline', crossorigin: 'anonymous', preload: 'metadata' },
  },
  protocols: {
    ...ARCHIVE_PROTOCOLS,
    audio: { src: ['http', 'https'] },
    video: { poster: ['http', 'https'], src: ['http', 'https'] },
    source: { src: ['http', 'https'] },
    track: { src: ['http', 'https'] },
  },
});

// ---------------------------------------------------------------------------------------------------------------
// Traversal and transformers
type Env = { node: N; name: string; allowlisted: boolean };
type Transformer = (env: Env) => N[] | void;
type Ctx = { report: SanitizeReport | undefined; appUrl: string };

const bump = (rec: Record<string, number>, key: string) => { rec[key] = (rec[key] ?? 0) + 1; };
const nodeName = (n: N): string => (n.kind === Kind.Element ? n.name.toLowerCase() : n.kind === Kind.Text ? 'text' : n.kind === Kind.Comment ? 'comment' : n.name.toLowerCase());
const isEl = (n: N, name?: string) => n.kind === Kind.Element && (name === undefined || n.name.toLowerCase() === name);

function runTraversal(root: N, transformers: Transformer[]): void {
  const allow = new Set<N>();
  const transform = (node: N) => {
    const name = nodeName(node);
    for (const t of transformers) {
      const res = t({ node, name, allowlisted: allow.has(node) });
      if (res) for (const x of res) allow.add(x);
    }
  };
  const traverse = (node: N) => {
    transform(node);
    let child = node.first;
    while (child) {
      const prev = child.prev;
      traverse(child);
      if (child.parent === node) child = child.next;
      else child = prev ? prev.next : node.first;
    }
  };
  traverse(root);
}

const PROTOCOL_RE = /^[ \t\r\n\f\v]*([^/#]*?)(?::|&#0*58|&#x0*3a)/i;

function cleanElement(config: Config, ctx: Ctx): Transformer {
  return ({ node, name, allowlisted }) => {
    if (node.kind !== Kind.Element || allowlisted) return;
    const report = ctx.report;
    if (!config.elements.has(name) && node.parent) {
      if (WHITESPACE_ELEMENTS.has(name)) {
        node.insertBefore(N.text(' '));
        if (node.first) node.insertAfter(N.text(' '));
      }
      if (node.first && !config.removeContents.has(name)) {
        for (const c of node.children()) node.insertBefore(c);
      }
      if (report) bump(report.elements, name);
      node.unlink();
      return;
    }
    const allowed = config.attributes.get(name) ?? config.attributes.get('all');
    if (!allowed) {
      for (const a of node.attrs) if (report) bump(report.attributes, a.name);
      node.attrs = [];
    } else {
      for (const attr of node.attrs.slice()) {
        const attrName = attr.name.toLowerCase();
        const drop = () => {
          node.attrs = node.attrs.filter((x) => x !== attr);
          if (report) bump(report.attributes, attrName);
        };
        if (!allowed.has(attrName)) { drop(); continue; }
        const protos = config.protocols[name]?.[attrName];
        if (protos) {
          const m = attr.value.match(PROTOCOL_RE);
          if (m) {
            if (!protos.has(m[1]!.toLowerCase())) { drop(); continue; }
          } else if (!protos.has('relative')) { drop(); continue; }
          attr.value = strip(attr.value);
        }
        if (attrName === 'action' || attrName === 'href' || attrName === 'src' || (name === 'a' && attrName === 'name')) {
          attr.value = attr.value.replace(/[ "]/g, (c) => (c === ' ' ? '%20' : '%22'));
        }
      }
    }
    const add = config.add[name];
    if (add) for (const [k, v] of Object.entries(add)) node.setAttr(k, v);
    if (name === 'iframe') {
      for (const c of node.children()) c.unlink();
    } else if (name === 'noscript') {
      node.unlink();
    }
  };
}

function removeComments(ctx: Ctx): Transformer {
  return ({ node, allowlisted }) => {
    if (node.kind === Kind.Comment && !allowlisted) {
      node.unlink();
      if (ctx.report) bump(ctx.report.elements, '#comment');
    }
  };
}

const removeDoctypes: Transformer = ({ node, allowlisted }) => {
  if (node.kind === Kind.Doctype && !allowlisted) node.unlink();
};

const baseTransformers = (config: Config, ctx: Ctx): Transformer[] => [cleanElement(config, ctx), removeComments(ctx), removeDoctypes];

function nestedClean(node: N, config: Config, ctx: Ctx): void {
  runTraversal(node, baseTransformers(config, ctx));
}

const detailsOpen: Transformer = ({ node }) => {
  if (isEl(node, 'details') && node.hasAttr('open')) node.setAttr('open', 'open');
};

function relativeImagePaths(ctx: Ctx): Transformer {
  return ({ node }) => {
    if (!isEl(node, 'img')) return;
    const src = node.attr('src');
    if (src === undefined) return;
    let joined: string;
    try {
      joined = uriJoin(ctx.appUrl, src);
    } catch (e) {
      if (e instanceof InvalidURIError) return;
      throw e;
    }
    if (joined !== src && ctx.report) ctx.report.normalized += 1;
    node.setAttr('src', joined);
  };
}

const CLASS_TOKEN = /^[A-Za-z][A-Za-z0-9_-]+$/;
function userClasses(ctx: Ctx): Transformer {
  return ({ node }) => {
    if (node.kind !== Kind.Element) return;
    const value = node.attr('class');
    if (value === undefined || isBlank(value)) return;
    const tokens = value.split(/[ \t\n\v\f\r]+/).filter((t) => t !== '');
    const kept = tokens.filter((t) => CLASS_TOKEN.test(t));
    if (kept.length !== tokens.length && ctx.report) bump(ctx.report.attributes, 'class');
    node.setAttr('class', kept.join(' '));
  };
}

// ---- embeds
type Source = { name: string; re: RegExp };
const BOL = '(?:^|(?<=\\n))';
const SOURCES: Source[] = [
  ['4shared', '4shared\\.com\\/web\\/embed'],
  ['audiocom', 'audio\\.com\\/embed\\/audio\\/'],
  ['archiveorg', 'archive\\.org\\/embed\\/'],
  ['bilibili', '(?:player\\.)?bilibili\\.com\\/'],
  ['criticalcommons', 'criticalcommons\\.org\\/'],
  ['podfic', 'podfic\\.com\\/'],
  ['soundcloud', '(?:w\\.)?soundcloud\\.com\\/'],
  ['spotify', '(?:open\\.)?spotify\\.com\\/'],
  ['viddersnet', 'vidders\\.net\\/'],
  ['viddertube', 'viddertube\\.com\\/'],
  ['vimeo', '(?:player\\.)?vimeo\\.com\\/'],
  ['youtube', 'youtube(?:-nocookie)?\\.com\\/'],
].map(([name, re]) => ({ name: name!, re: new RegExp(BOL + re) }));
const FLASHVARS = new Set(['criticalcommons', 'eighttracks', 'podfic', 'soundcloud', 'spotify', 'viddersnet']);
const HTTPS = new Set(['4shared', 'audiocom', 'archiveorg', 'bilibili', 'eighttracks', 'podfic', 'soundcloud', 'spotify', 'viddersnet', 'viddertube', 'vimeo', 'youtube']);
const PREFIX_RE = new RegExp(`${BOL}(?:https?:)?\\/\\/(?:www\\.)?`, 'i');

function standardize(url: string | undefined): string | null {
  if (url === undefined) return null;
  const rest = url.replace(PREFIX_RE, '');
  try {
    return addressableNormalize(rest);
  } catch (e) {
    if (e instanceof InvalidURIError) return null;
    throw e;
  }
}

function disableScripts(el: N): void {
  el.setAttr('allowscriptaccess', 'never');
  el.setAttr('allownetworking', 'internal');
  for (const p of el.descendants((n) => isEl(n, 'param'))) {
    const nm = p.attr('name');
    if (nm !== undefined && (nm.toLowerCase() === 'allowscriptaccess' || nm.toLowerCase() === 'allownetworking')) p.unlink();
  }
}

function embeds(ctx: Ctx): Transformer {
  return ({ node, name, allowlisted }) => {
    if (node.kind !== Kind.Element || allowlisted) return;
    const parent = node.parent;
    const parentIsObject = !!parent && isEl(parent, 'object');
    if (!((name === 'param' && parentIsObject) || name === 'embed' || name === 'iframe')) return;
    let url: string | undefined;
    if (name === 'param') {
      const movie = parent!.descendants((n) => isEl(n, 'param') && n.attr('name') === 'movie')[0];
      if (!movie) return;
      url = movie.attr('value');
    } else url = node.attr('src');
    const std = standardize(url);
    if (std === null) return;
    const source = SOURCES.find((s) => s.re.test(std));
    if (!source) return;
    const flash = FLASHVARS.has(source.name);
    if (HTTPS.has(source.name)) {
      const src = node.attr('src');
      if (src !== undefined) node.setAttr('src', src.replace(/http:/g, 'https:'));
      const fv = node.attr('flashvars');
      if (flash && fv !== undefined) node.setAttr('flashvars', fv.replace(/http:/g, 'https:').replace(/http%3A/g, 'https%3A'));
    }
    if (parentIsObject) {
      nestedClean(parent!, OBJECT_CONFIG, ctx);
      disableScripts(parent!);
      return [node, parent!];
    }
    nestedClean(node, flash ? EMBED_FLASHVARS : EMBED_PLAIN, ctx);
    if (name === 'embed') {
      disableScripts(node);
      if (!flash) node.setAttr('flashvars', '');
    } else if (name === 'iframe') {
      const allow = node.attr('allow');
      if (allow !== undefined && !isBlank(allow)) {
        const tokens = allow.split(/[\s;,]+/);
        if (tokens.includes('fullscreen')) node.setAttr('allow', 'fullscreen');
        else node.removeAttr('allow');
      }
    }
    return [node];
  };
}

// ---- media
const MEDIA_NAMES = new Set(['audio', 'video', 'source', 'track']);
function media(ctx: Ctx): Transformer {
  return ({ node, name, allowlisted }) => {
    if (node.kind !== Kind.Element || allowlisted || !MEDIA_NAMES.has(name)) return;
    const src = node.attr('src') ?? '';
    if (src !== '') {
      try {
        addressableNormalizedHost(src.includes('http') ? src : 'https://' + src);
      } catch (e) {
        if (e instanceof InvalidURIError) throw new SanitizerFailure(`Invalid media URL: ${src}`);
        throw e;
      }
    }
    nestedClean(node, MEDIA, ctx);
    for (const a of ['default', 'loop', 'muted']) if (node.hasAttr(a)) node.setAttr(a, a);
    return [node];
  };
}

// ---------------------------------------------------------------------------------------------------------------
const UNSUITABLE = /[\u0001-\u0008\u000b\u000e-\u001f\u007f-\u009f﷐-﷯￾￿]|[\ud83f\ud87f\ud8bf\ud8ff\ud93f\ud97f\ud9bf\ud9ff\uda3f\uda7f\udabf\udaff\udb3f\udb7f\udbbf\udbff][\udffe\udfff]/g;

/** Runs the sanitizer for a variant on an HTML string (spec 4.2) and returns the serialized fragment. */
export function runSanitizer(html: string, variant: Variant, appUrl: string = DEFAULT_APP_URL, report?: SanitizeReport): string {
  const ctx: Ctx = { report, appUrl };
  const config = variant === 'summary' ? ARCHIVE : CSS_ALLOWED;
  const transformers: Transformer[] = [detailsOpen, relativeImagePaths(ctx)];
  if (variant === 'content') transformers.push(embeds(ctx), media(ctx));
  if (variant !== 'summary') transformers.push(userClasses(ctx));
  transformers.push(...baseTransformers(config, ctx));
  const frag = parseIn('body', html.replace(UNSUITABLE, ''));
  runTraversal(frag, transformers);
  return childrenToHtml(frag, true);
}
