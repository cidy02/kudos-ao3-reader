// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
//
// URL helpers for the sanitizer. Two behaviours are reproduced here, from the published behaviour of two
// permissive Ruby libraries (spec D.2, D.3, D.4, D.6):
//   - joinUrl(base, ref): what Ruby's `URI.join(base, ref).to_s` gives with the uri gem 1.1.1 (BSD-2-Clause),
//     including its InvalidURIError for references it cannot parse.
//   - parseUrl(text) / normalizeUrl(text): what Addressable 2.9.0 (Apache-2.0) gives for
//     `Addressable::URI.parse(text)` and `.normalize.to_s`, including its InvalidURIError.
// Only the parts the sanitizer needs are covered.

import { strip } from './ruby.ts';
import { userinfoMatch } from './scan.ts';

/** Raised where either library would raise its InvalidURIError. */
export class InvalidUriError extends Error {}

// ---------------------------------------------------------------------------------------------------------
// Ruby uri 1.1.1: RFC 3986 parsing, merging and printing
// ---------------------------------------------------------------------------------------------------------

const H16 = '[0-9A-Fa-f]{1,4}';
const DEC = '(?:[1-9][0-9]|1[0-9]{2}|2[0-4][0-9]|25[0-5]|[0-9])';
const IPV4 = `${DEC}\\.${DEC}\\.${DEC}\\.${DEC}`;
const LS32 = `(?:${H16}:${H16}|${IPV4})`;
const IPV6 = [
  `(?:${H16}:){6}${LS32}`,
  `::(?:${H16}:){5}${LS32}`,
  `[0-9A-Fa-f]{1,4}?::(?:${H16}:){4}${LS32}`,
  `(?:(?:${H16}:)?${H16})?::(?:${H16}:){3}${LS32}`,
  `(?:(?:${H16}:){0,2}${H16})?::(?:${H16}:){2}${LS32}`,
  `(?:(?:${H16}:){0,3}${H16})?::${H16}:${LS32}`,
  `(?:(?:${H16}:){0,4}${H16})?::${LS32}`,
  `(?:(?:${H16}:){0,5}${H16})?::${H16}`,
  `(?:(?:${H16}:){0,6}${H16})?::`,
].join('|');
const IP_FUTURE = 'v[0-9A-Fa-f]+\\.[!$&-.0-9:;=A-Z_a-z~]+';
const HOST = `(?:\\[(?:${IPV6}|${IP_FUTURE})\\]|${IPV4}|(?:%[0-9A-Fa-f]{2}|[!$&-.0-9;=A-Z_a-z~])*)`;
const USERINFO = '(?:%[0-9A-Fa-f]{2}|[!$&-.0-9:;=A-Z_a-z~])*';
const SCHEME = '[A-Za-z][+\\-.0-9A-Za-z]*';
const SEG = '(?:%[0-9A-Fa-f]{2}|[!$&-.0-9:;=@A-Z_a-z~/])';
const SEG_NC = '(?:%[0-9A-Fa-f]{2}|[!$&-.0-9;=@A-Z_a-z~])';
const FRAGMENT = '(?:%[0-9A-Fa-f]{2}|[!$&-.0-9:;=@A-Z_a-z~/?])*';
const AUTHORITY = `(?:(${USERINFO})@)?(${HOST})(?::([0-9]*))?`;

// Groups: 1 scheme, 2 userinfo, 3 host, 4 port, 5 path-abempty, 6 path-absolute, 7 path-rootless, 8 query,
// 9 fragment. An empty path is reported as ''.
const ABSOLUTE = new RegExp(
  `^(${SCHEME}):(?://${AUTHORITY}((?:/${SEG}*)?)|(/(?:(?!/)${SEG}+)?)|((?!/)${SEG}+)|)` +
    `(?:\\?([^#]*))?(?:#(${FRAGMENT}))?$`,
);
// Groups: 1 userinfo, 2 host, 3 port, 4 path-abempty, 5 path-absolute, 6 path-noscheme, 7 query, 8 fragment.
const RELATIVE = new RegExp(
  `^(?://(?:(${USERINFO})@)?(${HOST})?(?::([0-9]*))?((?:/${SEG}*)?)|(/${SEG}*)|(${SEG_NC}+(?:/${SEG}*)?)|)` +
    `(?:\\?([^#]*))?(?:#(${FRAGMENT}))?$`,
);

/**
 * A frozen copy of `o` without a prototype, so that a lookup by an untrusted name (a URL's scheme) sees only the
 * table's own entries: `constructor`, `__proto__` or `toString` read as unknown, not as members of Object.prototype.
 */
const table = <T>(o: Record<string, T>): Readonly<Record<string, T>> =>
  Object.freeze(Object.assign(Object.create(null) as Record<string, T>, o));

/** The table's own entry for `key`, or null (never an inherited member). */
const own = <T>(t: Readonly<Record<string, T>>, key: string): T | null => (Object.hasOwn(t, key) ? t[key]! : null);

const DEFAULT_PORTS = table<number>({
  http: 80, https: 443, ftp: 21, ws: 80, wss: 443, ldap: 389, ldaps: 636,
});

/** Ruby uri's default port for a (lower-case) scheme, or null for a scheme it has none for. Exported for the tests. */
export const rubyDefaultPort = (scheme: string): number | null => own(DEFAULT_PORTS, scheme);

type RubyUri = {
  scheme: string | null;
  user: string | null;
  password: string | null;
  host: string | null;
  port: number | null;
  path: string | null;
  opaque: string | null;
  query: string | null;
  fragment: string | null;
};

const defaultPort = (u: RubyUri): number | null => (u.scheme === null ? null : rubyDefaultPort(u.scheme));

const toPort = (v: string | null | undefined): number | null => (v === undefined || v === null || v === '' ? null : parseInt(v, 10));

const hex2 = (n: number) => '%' + n.toString(16).toUpperCase().padStart(2, '0');

// URI::Generic#query=
function rubyQuery(v: string | null): string | null {
  if (v === null) return null;
  v = v.replace(/[\t\r\n]/g, '');
  if (/%[^0-9A-Fa-f][^0-9A-Fa-f]/.test(v)) throw new InvalidUriError('invalid percent escape');
  return v.replace(/(?!%[0-9A-Fa-f]{2}|[!$-&(-;=?-_a-~])./gs, (c) => hex2(c.charCodeAt(0)));
}

// URI::Generic#fragment=
function rubyFragment(v: string | null): string | null {
  if (v === null) return null;
  return v.replace(/[\t\r\n]/g, '').replace(/(?!%[0-9A-Fa-f]{2}|[!-~])./gs, (c) => hex2(c.charCodeAt(0)));
}

function splitUserinfo(ui: string | null): [string | null, string | null] {
  if (ui === null || ui === undefined) return [null, null];
  const i = ui.indexOf(':');
  return i < 0 ? [ui, null] : [ui.slice(0, i), ui.slice(i + 1)];
}

function rubyParse(text: string): RubyUri {
  if (!/^[\x00-\x7f]*$/.test(text)) throw new InvalidUriError('URI must be ascii only');
  let scheme: string | null = null;
  let userinfo: string | null = null;
  let host: string | null = null;
  let port: string | null = null;
  let path: string | null = null;
  let opaque: string | null = null;
  let query: string | null = null;
  let fragment: string | null = null;
  const a = ABSOLUTE.exec(text);
  if (a) {
    scheme = a[1];
    query = a[8] ?? null;
    fragment = a[9] ?? null;
    if (a[7] !== undefined) {
      opaque = query === null ? a[7] : `${a[7]}?${query}`;
      query = null;
    } else {
      userinfo = a[2] ?? null;
      host = a[3] ?? null;
      port = a[4] ?? null;
      path = a[5] ?? a[6] ?? '';
    }
  } else {
    const r = RELATIVE.exec(text);
    if (!r) throw new InvalidUriError('bad URI (is not URI?)');
    userinfo = r[1] ?? null;
    host = r[2] ?? null;
    port = r[3] ?? null;
    path = r[4] ?? r[5] ?? r[6] ?? '';
    query = r[7] ?? null;
    fragment = r[8] ?? null;
    // `//` with nothing after it still has an (empty) authority.
    if (host === null && text.startsWith('//')) host = '';
  }
  const lower = scheme === null ? null : scheme.toLowerCase();
  if (lower === 'ftp') {
    if (path === null) throw new InvalidUriError('ftp URI without path');
    path = path.replace(/^\//, '').replace(/^%2F/, '/');
  }
  const [user, password] = splitUserinfo(userinfo);
  const u: RubyUri = {
    scheme: lower,
    user,
    password,
    host,
    port: toPort(port),
    path,
    opaque,
    query: rubyQuery(query),
    fragment: rubyFragment(fragment),
  };
  if (u.path === null && u.opaque === null) u.path = '';
  if (u.port === null) u.port = defaultPort(u);
  if (lower === 'ftp') {
    const t = u.path!.indexOf(';type=');
    if (t >= 0) u.path = u.path!.slice(0, t);
  }
  if (lower === 'mailto') {
    if (u.opaque === null) throw new InvalidUriError('missing opaque part for mailto URL');
    const to = u.opaque.split('?')[0];
    if (!/^(?:[^@,;]+@[^@,;]+(?:$|[,;]))*$/.test(to)) throw new InvalidUriError('mailto: invalid address');
  }
  return u;
}

function rubySplitPath(p: string): string[] {
  return p === '' ? [] : p.split('/');
}

function mergePath(base: string, rel: string): string {
  let basePath = rubySplitPath(base);
  const relPath = rubySplitPath(rel);
  if (basePath[basePath.length - 1] === '..') basePath.push('');
  for (let i = basePath.indexOf('..'); i >= 0; i = basePath.indexOf('..')) {
    if (i === 0) basePath.splice(-1 + basePath.length, 1);
    else basePath.splice(i - 1, 2);
  }
  if (relPath.length > 0 && relPath[0] === '') {
    basePath = [];
    relPath.shift();
  }
  const last = relPath[relPath.length - 1];
  if (last === '.' || last === '..') relPath.push('');
  const rp = relPath.filter((x) => x !== '.');
  const tmp: string[] = [];
  for (const x of rp) {
    if (x === '..' && !(tmp.length === 0 || tmp[tmp.length - 1] === '..')) tmp.pop();
    else tmp.push(x);
  }
  let addTrailerSlash = tmp.length > 0;
  if (basePath.length === 0) basePath = [''];
  else if (addTrailerSlash) basePath.pop();
  while (tmp.length > 0) {
    const x = tmp.shift()!;
    if (x === '..') {
      if (basePath.length > 1) basePath.pop();
    } else {
      basePath.push(x, ...tmp);
      tmp.length = 0;
      addTrailerSlash = false;
      break;
    }
  }
  if (addTrailerSlash) basePath.push('');
  return basePath.join('/');
}

function rubyToString(u: RubyUri): string {
  let s = '';
  if (u.scheme !== null) s += `${u.scheme}:`;
  if (u.opaque !== null) {
    s += u.opaque;
  } else {
    if (u.host !== null || u.scheme === 'file' || u.scheme === 'postgres') s += '//';
    if (u.user !== null) s += (u.password === null ? u.user : `${u.user}:${u.password}`) + '@';
    if (u.host !== null) s += u.host;
    if (u.port !== null && u.port !== defaultPort(u)) s += `:${u.port}`;
    const path = u.path ?? '';
    if ((u.host !== null || u.port !== null) && path !== '' && !path.startsWith('/')) s += '/';
    s += path;
    if (u.query !== null) s += `?${u.query}`;
  }
  if (u.fragment !== null) s += `#${u.fragment}`;
  return s;
}

/** Ruby `URI.join(base, ref).to_s` (uri 1.1.1). Throws InvalidUriError where Ruby raises InvalidURIError. */
export function joinUrl(base: string, ref: string): string {
  const b = rubyParse(base);
  const rel = rubyParse(ref);
  if (rel.scheme !== null) return rubyToString(rel);
  if (b.scheme === null) throw new InvalidUriError('both URI are relative');
  const out: RubyUri = { ...b };
  const hasAuthority = rel.user !== null || rel.password !== null || rel.host !== null || rel.port !== null;
  if ((rel.path === null || rel.path === '') && !hasAuthority && rel.query === null) {
    if (rel.fragment !== null) out.fragment = rel.fragment;
    return rubyToString(out);
  }
  out.query = null;
  out.fragment = null;
  if (hasAuthority) {
    out.user = rel.user;
    out.password = rel.password;
    out.host = rel.host;
    out.port = rel.port ?? defaultPort(out);
    out.path = rel.path;
  } else if (out.path !== null && rel.path !== null) {
    out.path = mergePath(out.path, rel.path);
  }
  if (rel.query !== null) out.query = rel.query;
  if (rel.fragment !== null) out.fragment = rel.fragment;
  return rubyToString(out);
}

// ---------------------------------------------------------------------------------------------------------
// Addressable 2.9.0: parse, validate, normalize, to_s
// ---------------------------------------------------------------------------------------------------------

const ALPHA = 'a-zA-Z';
const DIGIT = '0-9';
const SUB_DELIMS = "!$&'()*+,;=";
const UNRESERVED = `${ALPHA}${DIGIT}\\-._~`;
const PCHAR = `${UNRESERVED}${SUB_DELIMS}:@`;
const not = (cls: string) => new RegExp(`[^${cls.replace(/[\]\[]/g, '\\$&')}]`);
const N_HOST = not(`${UNRESERVED}${SUB_DELIMS}[:]`);
const N_UNRESERVED = not(UNRESERVED);
const N_PCHAR = not(PCHAR);
const N_SCHEME = not(`${ALPHA}${DIGIT}\\-+.`);
const N_FRAGMENT = not(`${PCHAR}/?`);
const N_RESERVED_AND_UNRESERVED = not(`:/?#[]@${SUB_DELIMS}${UNRESERVED}`);
// The query class: '%' passes unless it starts an encoded '+' (which stays encoded).
const QUERY_OK = /[a-zA-Z0-9\-._~!$'()*+,=:@/?%]/;

const IP_BASED = new Set(['http', 'https', 'ftp', 'tftp', 'telnet', 'ssh', 'svn+ssh', 'git']);
const PORTS = table<number>({
  http: 80, https: 443, ftp: 21, tftp: 69, sftp: 22, ssh: 22, 'svn+ssh': 22, telnet: 23, nntp: 119, gopher: 70,
  wais: 210, ldap: 389, prospero: 1525,
});

/** Addressable's default port for a normalized scheme, or null for a scheme it has none for. Exported for the tests. */
export const addressableDefaultPort = (scheme: string): number | null => own(PORTS, scheme);

const NORMPATH = /^(?!\/)[^/:]*:/;
const encoder = new TextEncoder();
const strictDecoder = new TextDecoder('utf-8', { fatal: true });

/** Addressable's unencode on bytes: %hh becomes the byte, unless that byte's character is in `leave`. */
function unencodeBytes(text: string, leave = ''): Uint8Array {
  const src = encoder.encode(text);
  const out: number[] = [];
  for (let i = 0; i < src.length; i++) {
    const b = src[i];
    if (b === 0x25 && i + 2 < src.length + 0 && isHex(src[i + 1]) && isHex(src[i + 2])) {
      const v = parseInt(String.fromCharCode(src[i + 1], src[i + 2]), 16);
      if (leave.includes(String.fromCharCode(v))) out.push(b, src[i + 1], src[i + 2]);
      else out.push(v);
      i += 2;
    } else out.push(b);
  }
  return Uint8Array.from(out);
}

function isHex(b: number | undefined): boolean {
  return b !== undefined && ((b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66));
}

/** Percent-encodes, as upper-case %XX, every byte matched by `bad` (tested one byte at a time). */
function encodeBytes(bytes: Uint8Array, bad: (byte: number, i: number, all: Uint8Array) => boolean): string {
  let s = '';
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    s += bad(b, i, bytes) ? hex2(b) : String.fromCharCode(b);
  }
  return s;
}

const byClass = (re: RegExp) => (b: number) => b >= 0x80 || re.test(String.fromCharCode(b));

/** Addressable::URI.normalize_component with one of its character classes. */
function normalizeComponent(text: string, bad: RegExp | 'query'): string {
  const leave = bad === 'query' ? '+' : '';
  const raw = unencodeBytes(text, leave);
  let decoded: string | null;
  try {
    decoded = strictDecoder.decode(raw);
  } catch {
    decoded = null;
  }
  let encoded: string;
  if (decoded === null) {
    encoded = encodeBytes(raw, byClass(N_RESERVED_AND_UNRESERVED));
  } else {
    const bytes = encoder.encode(decoded.normalize('NFC'));
    if (bad === 'query') {
      encoded = encodeBytes(bytes, (b, i, all) => {
        if (b >= 0x80) return true;
        const c = String.fromCharCode(b);
        if (!QUERY_OK.test(c)) return true;
        if (c === '%') return !(all[i + 1] === 0x32 && (all[i + 2] === 0x42 || all[i + 2] === 0x62));
        return false;
      });
      encoded = encoded.replace(/%2b/g, '%2B');
    } else {
      encoded = encodeBytes(bytes, byClass(bad));
    }
  }
  return encoded;
}

export type AddressableUri = {
  scheme: string | null;
  user: string | null;
  password: string | null;
  host: string | null;
  port: number | null;
  path: string;
  query: string | null;
  fragment: string | null;
};

function authorityOf(u: AddressableUri): string | null {
  if (u.host === null) return null;
  let a = '';
  if (u.user !== null) a += (u.password === null ? u.user : `${u.user}:${u.password}`) + '@';
  a += u.host;
  if (u.port !== null) a += `:${u.port}`;
  return a;
}

function validate(u: AddressableUri): void {
  if (u.scheme !== null && IP_BASED.has(u.scheme) && (u.host === null || u.host === '') && u.path === '') {
    throw new InvalidUriError('Absolute URI missing hierarchical segment');
  }
  if (u.host === null && (u.port !== null || u.user !== null || u.password !== null)) {
    throw new InvalidUriError('Hostname not supplied');
  }
  const authority = authorityOf(u);
  if (u.path !== '' && u.path[0] !== '/' && authority !== null) {
    throw new InvalidUriError('Cannot have a relative path with an authority set');
  }
  if (u.path.startsWith('//') && authority === null) {
    throw new InvalidUriError('Cannot have a path with two leading slashes without an authority set');
  }
  if (u.host !== null) {
    const inner = /^\[(.*)\]$/m.exec(u.host);
    if (/[<>{}/\\?#@"\s\u0085\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]/.test(u.host) ||
        (inner !== null && !new RegExp(`^[${UNRESERVED}${SUB_DELIMS.replace(/[\]\[]/g, '\\$&')}:]*$`, 'm').test(inner[1]))) {
      throw new InvalidUriError('Invalid character in host');
    }
  }
}

function setPort(raw: string | null): number | null {
  if (raw === null) return null;
  const text = new TextDecoder().decode(unencodeBytes(raw));
  if (!/^[0-9]+$/m.test(text)) throw new InvalidUriError('Invalid port number');
  const n = parseInt(/^[0-9]*/.exec(text)![0] || '0', 10);
  return n === 0 ? null : n;
}

// Ruby's /^(([^:\/?#]+):)?(\/\/([^\/?#]*))?([^?#]*)(\?([^#]*))?(#(.*))?$/ where `$` may also stop before a newline.
const URIREGEX = /^(([^:/?#]+):)?(\/\/([^/?#]*))?([^?#]*)(\?([^#]*))?(#([^\n]*))?(?=\n|$)/;

function build(parts: {
  scheme?: string | null; user?: string | null; password?: string | null; host?: string | null;
  port?: string | null; authority?: string | null; path?: string | null; query?: string | null; fragment?: string | null;
}): AddressableUri {
  const u: AddressableUri = { scheme: null, user: null, password: null, host: null, port: null, path: '', query: null, fragment: null };
  if (parts.scheme != null) {
    if (!/^[a-z][a-z0-9.+\-]*$/i.test(parts.scheme)) throw new InvalidUriError('Invalid scheme format');
    u.scheme = strip(parts.scheme) === '' ? null : parts.scheme;
  }
  if (parts.user != null) u.user = parts.user;
  if (parts.password != null) {
    u.password = parts.password;
    if (u.user === null) u.user = '';
  }
  if (parts.host != null) u.host = parts.host;
  if (parts.port != null) u.port = setPort(parts.port);
  if (parts.authority !== undefined && parts.authority !== null) {
    const a = splitAuthority(parts.authority);
    u.user = a.user;
    u.password = a.password;
    if (u.password !== null && u.user === null) u.user = '';
    u.host = a.host;
    u.port = a.port === null ? null : setPort(a.port);
  }
  if (parts.path != null) {
    u.path = parts.path;
    if (u.path !== '' && u.path[0] !== '/' && u.host !== null) u.path = `/${u.path}`;
  }
  if (parts.query != null) u.query = parts.query;
  if (parts.fragment != null) u.fragment = parts.fragment;
  validate(u);
  return u;
}

function splitAuthority(authority: string): { user: string | null; password: string | null; host: string; port: string | null } {
  let user: string | null = null;
  let password: string | null = null;
  // /^([^\[\]]*)@/m, as a scan (the regex is quadratic over many lines with no `@`)
  const ui = userinfoMatch(authority);
  if (ui) {
    const s = strip(authority.slice(ui[0], ui[1]));
    user = /^([^:]*):?/m.exec(s)![1];
    const pw = /:([^\n]*)$/m.exec(s);
    password = pw ? pw[1] : null;
  }
  const host = (ui ? authority.slice(0, ui[0]) + authority.slice(ui[1] + 1) : authority).replace(/:([^:@\[\]]*?)$/m, '');
  const pm = /:([^:@\[\]]*?)$/m.exec(authority);
  let port: string | null = pm ? pm[1] : null;
  if (port === '') port = null;
  return { user, password, host, port };
}

/** Addressable::URI.parse. Throws InvalidUriError where Addressable raises InvalidURIError. */
export function parseUrl(text: string): AddressableUri {
  const m = URIREGEX.exec(text)!;
  const authority = m[4];
  let user: string | null = null;
  let password: string | null = null;
  let host: string | null = null;
  let port: string | null = null;
  if (authority !== undefined) {
    const a = splitAuthority(authority);
    user = a.user;
    password = a.password;
    host = a.host;
    port = a.port;
  }
  return build({ scheme: m[2] ?? null, user, password, host, port, path: m[5] ?? null, query: m[7] ?? null, fragment: m[9] ?? null });
}

// Addressable::URI.normalize_path
function normalizePathDots(path: string): string {
  let p = path;
  for (;;) {
    let mod = false;
    const sub = (re: RegExp, by: string) => {
      const next = p.replace(re, by);
      if (next !== p) {
        p = next;
        return true;
      }
      return false;
    };
    mod = sub(/\/\.\/|\/\.$/gm, '/');
    const pair = /\/([^/]*)\/\.\.\/|\/([^/]*)\/\.\.$/m.exec(p);
    const parent = pair ? pair[1] : undefined;
    const current = pair ? pair[2] : undefined;
    if (!mod && pair && ((parent !== '.' && parent !== '..') || (current !== '.' && current !== '..'))) {
      const esc = (s: string | undefined) => (s ?? '').replace(/[.*+?^${}()|[\]\\/-]/g, '\\$&');
      mod = sub(new RegExp(`/${esc(parent)}/\\.\\./|(/${esc(current)}/\\.\\.$)`, 'gm'), '/');
    }
    if (!mod) mod = sub(/^\.\.?\/?/gm, '');
    if (!mod) mod = sub(/^\/\.\.?\/|^(\/\.\.?)+\/?$/gm, '/');
    if (!mod) break;
  }
  return p;
}

function normalizedHost(u: AddressableUri): string | null {
  if (u.host === null) return null;
  if (strip(u.host) === '') return '';
  // Spec D.6: internationalized hosts may be approximated with NFKC plus lowercasing.
  let r = new TextDecoder().decode(unencodeBytes(strip(u.host).toLowerCase())).normalize('NFKC').toLowerCase();
  if (/[^.]\.$/.test(r)) r = r.slice(0, -1);
  return normalizeComponent(r, N_HOST);
}

/** `Addressable::URI.parse(text).normalize.to_s`. Throws InvalidUriError where Addressable raises. */
export function normalizeUrl(text: string): string {
  const u = parseUrl(text);
  const scheme = u.scheme === null ? null : /^\s*ssh\+svn\s*$/i.test(u.scheme) ? 'svn+ssh' : normalizeComponent(strip(u.scheme).toLowerCase(), N_SCHEME);
  let authority: string | null = null;
  if (authorityOf(u) !== null) {
    const https = scheme !== null && /https?/.test(scheme);
    const user = u.user === null ? null : https && strip(u.user) === '' && (u.password === null || strip(u.password) === '') ? null : normalizeComponent(strip(u.user), N_UNRESERVED);
    const password = u.password === null ? null : https && strip(u.password) === '' && (u.user === null || strip(u.user) === '') ? null : normalizeComponent(strip(u.password), N_UNRESERVED);
    let a = '';
    if (user !== null) a += (password === null ? user : `${user}:${password}`) + '@';
    a += normalizedHost(u);
    const port = u.port !== null && scheme !== null && addressableDefaultPort(scheme) === u.port ? null : u.port;
    if (port !== null) a += `:${port}`;
    authority = a;
  }
  let path = u.path;
  if (u.scheme === null && NORMPATH.test(path)) path = path.replace(':', '%2F');
  path = rubySplitKeep(strip(path)).map((seg) => normalizeComponent(seg, N_PCHAR)).join('/');
  path = normalizePathDots(path);
  if (path === '' && scheme !== null && ['http', 'https', 'ftp', 'tftp'].includes(scheme)) path = '/';
  let query: string | null = null;
  if (u.query !== null) {
    const q = u.query.split('&').map((pair) => normalizeComponent(pair, 'query')).join('&');
    query = q === '' ? null : q;
  }
  let fragment: string | null = null;
  if (u.fragment !== null) {
    const f = normalizeComponent(u.fragment, N_FRAGMENT);
    fragment = f === '' ? null : f;
  }
  const n = build({ scheme, authority, path, query, fragment });
  if (n.scheme === null && n.path !== '' && NORMPATH.test(n.path)) throw new InvalidUriError('ambiguous path');
  let s = '';
  if (n.scheme !== null) s += `${n.scheme}:`;
  const auth = authorityOf(n);
  if (auth !== null) s += `//${auth}`;
  s += n.path;
  if (n.query !== null) s += `?${n.query}`;
  if (n.fragment !== null) s += `#${n.fragment}`;
  return s;
}

// Ruby's String#split('/', -1): an empty string gives no fields.
function rubySplitKeep(s: string): string[] {
  return s === '' ? [] : s.split('/');
}
