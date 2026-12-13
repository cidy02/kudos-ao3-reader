// Kudos original code, written from a behaviour specification (clean-room). Contains no otwarchive code.
// URL helpers for the sanitizer (spec 4.4 to 4.7): a model of Addressable 2.9.0's parse + normalize and of Ruby uri
// 1.1.1's URI.join(base, src).to_s, for the inputs the cleaning pipeline hands them.
import { strip } from './ruby.ts';

/** Addressable::URI::InvalidURIError or URI::InvalidURIError. */
export class InvalidURIError extends Error {}
/** Any other Ruby error those libraries can raise on odd input (ArgumentError, InvalidComponentError, ...). */
export class RubyLibraryError extends Error {}

// ---------------------------------------------------------------------------------------------------------------
// Ruby regexp helpers: `^` and `$` are line anchors in Ruby, and `.` excludes only LF.
const BOL = '(?:^|(?<=\\n))';
const EOL = '(?=\\n|$)';
const DOT = '[^\\n]';

const enc = new TextEncoder();
const strictDec = new TextDecoder('utf-8', { fatal: true });

function utf8(s: string): number[] { return Array.from(enc.encode(s)); }
function tryDecode(bytes: number[]): string | null {
  try { return strictDec.decode(Uint8Array.from(bytes)); } catch { return null; }
}
const HEX = '0123456789ABCDEF';
const pct = (b: number) => '%' + HEX[b >> 4] + HEX[b & 15];
const isHex = (b: number | undefined) => b !== undefined && ((b >= 48 && b <= 57) || (b >= 65 && b <= 70) || (b >= 97 && b <= 102));
const hexVal = (b: number) => (b <= 57 ? b - 48 : (b | 32) - 87);

// ---------------------------------------------------------------------------------------------------------------
// Addressable character classes (the characters that are NOT percent encoded)
const ALPHA = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';
const DIGIT = '0123456789';
const GEN_DELIMS = ':/?#[]@';
const SUB_DELIMS = "!$&'()*+,;=";
const UNRESERVED = ALPHA + DIGIT + '-._~';
const PCHAR = UNRESERVED + SUB_DELIMS + ':@';
const set = (s: string) => new Set(Array.from(s, (c) => c.charCodeAt(0)));

type Allowed = (bytes: number[], i: number) => boolean;
const fromSet = (s: string): Allowed => { const st = set(s); return (b, i) => st.has(b[i]!); };
const C_HOST = fromSet(UNRESERVED + SUB_DELIMS + '[:]');
const C_UNRESERVED = fromSet(UNRESERVED);
const C_PCHAR = fromSet(PCHAR);
const C_SCHEME = fromSet(ALPHA + DIGIT + '-+.');
const C_FRAGMENT = fromSet(PCHAR + '/?');
const C_RESERVED_AND_UNRESERVED = fromSet(GEN_DELIMS + SUB_DELIMS + UNRESERVED);
const QUERY_SET = set(ALPHA + DIGIT + "-._~!$'()*+,=:@/?%");
const C_QUERY: Allowed = (b, i) => {
  const c = b[i]!;
  if (c === 37) {
    // `%(?!2B|2b)` is encoded
    return b[i + 1] === 50 && (b[i + 2] === 66 || b[i + 2] === 98);
  }
  return QUERY_SET.has(c);
};

function encodeBytes(bytes: number[], allowed: Allowed, upcasePlus: boolean): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) out += allowed(bytes, i) ? String.fromCharCode(bytes[i]!) : pct(bytes[i]!);
  if (upcasePlus) out = out.replace(/%2b/g, '%2B');
  return out;
}

/** Addressable::URI.unencode on bytes (leaving `+` encoded if asked). */
function unencodeBytes(bytes: number[], leavePlus: boolean): number[] {
  const out: number[] = [];
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i]!;
    if (b === 37 && isHex(bytes[i + 1]) && isHex(bytes[i + 2])) {
      const v = hexVal(bytes[i + 1]!) * 16 + hexVal(bytes[i + 2]!);
      if (leavePlus && v === 43) { out.push(b, bytes[i + 1]!, bytes[i + 2]!); } else out.push(v);
      i += 2;
    } else out.push(b);
  }
  return out;
}

/** Addressable::URI.normalize_component with a Regexp character class. */
function normalizeComponent(component: string, allowed: Allowed, leavePlus = false): string {
  return normalizeComponentBytes(utf8(component), allowed, leavePlus);
}
function normalizeComponentBytes(bytes: number[], allowed: Allowed, leavePlus = false): string {
  const unencoded = unencodeBytes(bytes, leavePlus);
  const s = tryDecode(unencoded);
  if (s === null) return encodeBytes(unencoded, C_RESERVED_AND_UNRESERVED, false); // ArgumentError rescue
  return encodeBytes(utf8(s.normalize('NFC')), allowed, leavePlus);
}

// ---------------------------------------------------------------------------------------------------------------
// IDNA (Addressable::IDNA pure Ruby to_ascii)
const PUNY = { base: 36, tmin: 1, tmax: 26, skew: 38, damp: 700, initialBias: 72, initialN: 128 };
function adapt(delta: number, numPoints: number, first: boolean): number {
  delta = first ? Math.floor(delta / PUNY.damp) : delta >> 1;
  delta += Math.floor(delta / numPoints);
  let k = 0;
  while (delta > ((PUNY.base - PUNY.tmin) * PUNY.tmax) >> 1) { delta = Math.floor(delta / (PUNY.base - PUNY.tmin)); k += PUNY.base; }
  return k + Math.floor(((PUNY.base - PUNY.tmin + 1) * delta) / (delta + PUNY.skew));
}
const digit = (d: number) => String.fromCharCode(d + 22 + 75 * (d < 26 ? 1 : 0));
function punycodeEncode(s: string): string {
  const input = Array.from(s, (c) => c.codePointAt(0)!);
  let out = '';
  for (const c of input) if (c < 0x80) out += String.fromCharCode(c);
  let h = out.length;
  const b = h;
  if (b > 0) out += '-';
  let n = PUNY.initialN, delta = 0, bias = PUNY.initialBias;
  while (h < input.length) {
    let m = Infinity;
    for (const c of input) if (c >= n && c < m) m = c;
    delta += (m - n) * (h + 1);
    n = m;
    for (const c of input) {
      if (c < n) delta++;
      if (c === n) {
        let q = delta;
        for (let k = PUNY.base; ; k += PUNY.base) {
          const t = k <= bias ? PUNY.tmin : k >= bias + PUNY.tmax ? PUNY.tmax : k - bias;
          if (q < t) break;
          out += digit(t + ((q - t) % (PUNY.base - t)));
          q = Math.floor((q - t) / (PUNY.base - t));
        }
        out += digit(q);
        bias = adapt(delta, h + 1, h === b);
        delta = 0;
        h++;
      }
    }
    delta++;
    n++;
  }
  return out;
}
const ASCII_OK = /^[\t\n\r\x20-\x7e\u0080-\u{10ffff}]*$/u;
const isMultibyteValid = (s: string) => ASCII_OK.test(s) && /[^\x00-\x7f]/.test(s);
/** Ruby's String#split(sep) without a limit: trailing empty strings are dropped. */
function rubySplitStr(s: string, sep: string): string[] {
  if (s === '') return [];
  const parts = s.split(sep);
  while (parts.length && parts[parts.length - 1] === '') parts.pop();
  return parts;
}
function idnaToAscii(bytes: number[]): string {
  const s0 = tryDecode(bytes);
  if (s0 === null) throw new RubyLibraryError('invalid byte sequence in UTF-8');
  const input = s0.normalize('NFKC');
  if (!isMultibyteValid(input)) return input;
  return rubySplitStr(input.toLowerCase(), '.').map((part) => (isMultibyteValid(part) ? 'xn--' + punycodeEncode(part) : part)).join('.');
}

// ---------------------------------------------------------------------------------------------------------------
// Addressable::URI
const PORT_MAPPING: Record<string, number> = {
  http: 80, https: 443, ftp: 21, tftp: 69, sftp: 22, ssh: 22, 'svn+ssh': 22, telnet: 23, nntp: 119, gopher: 70,
  wais: 210, ldap: 389, prospero: 1525,
};

const URIREGEX = new RegExp(`${BOL}(([^:\\/?#]+):)?(\\/\\/([^\\/?#]*))?([^?#]*)(\\?([^#]*))?(#(${DOT}*))?${EOL}`);
const USERINFO_RE = new RegExp(`${BOL}([^\\[\\]]*)@`);
const USER_RE = new RegExp(`${BOL}([^:]*):?`);
const PASSWORD_RE = new RegExp(`:(${DOT}*)${EOL}`);
const PORT_RE = new RegExp(`:([^:@\\[\\]]*?)${EOL}`);
const PORT_DIGITS = new RegExp(`${BOL}\\d+${EOL}`);
const NORMPATH = new RegExp(`${BOL}(?!\\/)[^\\/:]*:${DOT}*${EOL}`);
const POSIX_SPACE_U = '\\t-\\r \\u0085\\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000';
const TRAILING_DOT = new RegExp(`[^.]\\.${EOL}`);
const BAD_HOST = new RegExp(`[<>{}\\/\\\\?#@"${POSIX_SPACE_U}]`);

type Opts = { scheme?: string | null; user?: string | null; password?: string | null; host?: string | null; port?: string | number | null; authority?: string | null; path?: string | null; query?: string | null; fragment?: string | null };

class AUri {
  scheme: string | null = null;
  user: string | null = null;
  password: string | null = null;
  host: string | null = null;
  port: number | null = null;
  path = '';
  query: string | null = null;
  fragment: string | null = null;

  constructor(o: Opts) {
    // setters in Addressable's order, validation deferred
    if (o.scheme != null) this.setScheme(o.scheme);
    if (o.user != null) this.setUser(o.user);
    if (o.password != null) this.setPassword(o.password);
    if (o.host != null) this.host = o.host;
    if (o.port != null) this.setPort(o.port);
    if (o.authority != null) this.setAuthority(o.authority);
    if (o.path != null) this.setPath(o.path);
    if (o.query != null) this.query = o.query;
    if (o.fragment != null) this.fragment = o.fragment;
    this.validate();
    this.toString(); // path validation
  }

  private setScheme(s: string): void {
    if (!/^[a-z][a-z0-9.+-]*$/i.test(s)) throw new InvalidURIError(`Invalid scheme format: '${s}'`);
    this.scheme = strip(s) === '' ? null : s;
  }
  private setUser(u: string | null): void {
    this.user = u;
    if (this.password !== null && this.user === null) this.user = '';
  }
  private setPassword(p: string | null): void {
    this.password = p;
    if (p !== null && this.user === null) this.user = '';
  }
  private setPort(p: string | number | null): void {
    let s: string | null = null;
    if (typeof p === 'number') s = String(p);
    else if (p !== null) {
      const bytes = unencodeBytes(utf8(p), false);
      s = tryDecode(bytes);
      if (s === null) throw new InvalidURIError('Invalid encoding in port');
    }
    if (s !== null && !PORT_DIGITS.test(s)) throw new InvalidURIError(`Invalid port number: ${JSON.stringify(s)}`);
    const v = s === null ? 0 : rubyToI(s);
    this.port = v === 0 ? null : v;
  }
  private setAuthority(a: string): void {
    const ui = a.match(USERINFO_RE);
    let u: string | null = null, pw: string | null = null;
    if (ui) {
      const st = strip(ui[1]!);
      u = st.match(USER_RE)?.[1] ?? null;
      pw = st.match(PASSWORD_RE)?.[1] ?? null;
    }
    const host = a.replace(USERINFO_RE, '').replace(PORT_RE, '');
    const port = a.match(PORT_RE)?.[1] ?? null;
    this.setPassword(pw);
    this.setUser(u);
    this.host = host;
    this.setPort(port);
  }
  private setPath(p: string): void {
    this.path = p;
    if (p !== '' && p[0] !== '/' && this.host !== null) this.path = '/' + p;
  }

  get userinfo(): string | null {
    if (this.user === null && this.password === null) return null;
    if (this.user !== null && this.password !== null) return `${this.user}:${this.password}`;
    if (this.user !== null) return this.user;
    return null;
  }
  get authority(): string | null {
    if (this.host === null) return null;
    let a = '';
    if (this.userinfo !== null) a += this.userinfo + '@';
    a += this.host;
    if (this.port !== null) a += ':' + this.port;
    return a;
  }

  private validate(): void {
    if (this.scheme !== null && this.scheme.trim().toLowerCase() in PORT_MAPPING && (this.host === null || this.host === '') && this.path === '') {
      throw new InvalidURIError('Absolute URI missing hierarchical segment');
    }
    if (this.host === null && (this.port !== null || this.user !== null || this.password !== null)) throw new InvalidURIError('Hostname not supplied');
    if (this.path !== '' && this.path[0] !== '/' && this.authority !== null) throw new InvalidURIError('Cannot have a relative path with an authority set');
    if (this.path !== '' && this.path.startsWith('//') && this.authority === null) throw new InvalidURIError('Cannot have a path with two leading slashes without an authority set');
    if (this.host !== null) {
      const inner = this.host.match(/^\[(.*)\]$/m);
      if (BAD_HOST.test(this.host) || (inner && !new RegExp(`^[${escapeClass(UNRESERVED + SUB_DELIMS)}:]*$`, 'm').test(inner[1]!))) {
        throw new InvalidURIError(`Invalid character in host: '${this.host}'`);
      }
    }
  }

  toString(): string {
    if (this.scheme === null && this.path !== '' && NORMPATH.test(this.path)) {
      throw new InvalidURIError(`Cannot assemble URI string with ambiguous path: '${this.path}'`);
    }
    let s = '';
    if (this.scheme !== null) s += this.scheme + ':';
    if (this.authority !== null) s += '//' + this.authority;
    s += this.path;
    if (this.query !== null) s += '?' + this.query;
    if (this.fragment !== null) s += '#' + this.fragment;
    return s;
  }

  // ---- normalization
  normalizedScheme(): string | null {
    if (this.scheme === null) return null;
    if (/^\s*ssh\+svn\s*$/im.test(this.scheme)) return 'svn+ssh';
    return normalizeComponent(strip(this.scheme).toLowerCase(), C_SCHEME);
  }
  normalizedUser(): string | null {
    if (this.user === null) return null;
    if (/https?/.test(this.normalizedScheme() ?? '') && strip(this.user) === '' && (this.password === null || strip(this.password) === '')) return null;
    return normalizeComponent(strip(this.user), C_UNRESERVED);
  }
  normalizedPassword(): string | null {
    if (this.password === null) return null;
    if (/https?/.test(this.normalizedScheme() ?? '') && strip(this.password) === '' && (this.user === null || strip(this.user) === '')) return null;
    return normalizeComponent(strip(this.password), C_UNRESERVED);
  }
  normalizedUserinfo(): string | null {
    if (this.userinfo === null) return null;
    const u = this.normalizedUser(), p = this.normalizedPassword();
    if (u === null && p === null) return null;
    if (u !== null && p !== null) return `${u}:${p}`;
    if (u !== null) return u;
    return null;
  }
  normalizedHost(): string | null {
    if (this.host === null) return null;
    const h = strip(this.host);
    if (h === '') return '';
    let result = idnaToAscii(unencodeBytes(utf8(h.toLowerCase()), false));
    if (TRAILING_DOT.test(result)) result = result.slice(0, -1);
    return normalizeComponent(result, C_HOST);
  }
  normalizedPort(): number | null {
    if (this.port === null) return null;
    const ns = this.normalizedScheme();
    return ns !== null && PORT_MAPPING[ns] === this.port ? null : this.port;
  }
  normalizedAuthority(): string | null {
    if (this.authority === null) return null;
    let a = '';
    const ui = this.normalizedUserinfo();
    if (ui !== null) a += ui + '@';
    a += this.normalizedHost();
    const p = this.normalizedPort();
    if (p !== null) a += ':' + p;
    return a;
  }
  normalizedPath(): string {
    let path = this.path;
    if (this.scheme === null && NORMPATH.test(path)) path = path.replace(':', '%2F');
    let result = strip(path).split('/').map((seg) => normalizeComponent(seg, C_PCHAR)).join('/');
    result = normalizePath(result);
    if (result === '' && ['http', 'https', 'ftp', 'tftp'].includes(this.normalizedScheme() ?? '')) result = '/';
    return result;
  }
  normalizedQuery(): string | null {
    if (this.query === null) return null;
    const c = this.query.split('&').map((pair) => normalizeComponent(pair, C_QUERY, true)).join('&');
    return c === '' ? null : c;
  }
  normalizedFragment(): string | null {
    if (this.fragment === null) return null;
    const c = normalizeComponent(this.fragment, C_FRAGMENT);
    return c === '' ? null : c;
  }

  normalize(): AUri {
    if (this.normalizedScheme() === 'feed') {
      const s = this.toString();
      const m = s.match(new RegExp(`${BOL}feed:\\/*(http:\\/*${DOT}*)`));
      if (new RegExp(`${BOL}feed:\\/*http:\\/*`).test(s) && m) return parseAddressable(m[1]!).normalize();
    }
    return new AUri({
      scheme: this.normalizedScheme(),
      authority: this.normalizedAuthority(),
      path: this.normalizedPath(),
      query: this.normalizedQuery(),
      fragment: this.normalizedFragment(),
    });
  }
}

function escapeClass(s: string): string { return s.replace(/[\\\]\[^-]/g, '\\$&'); }

/** Ruby's String#to_i for a string of digits (leading digits, else 0). */
function rubyToI(s: string): number {
  const m = s.match(/^\s*([+-]?\d+)/);
  return m ? parseInt(m[1]!, 10) : 0;
}

const reEscape = (s: string) => s.replace(/[.*+?^${}()|[\]\\\/-]/g, '\\$&');

/** Addressable::URI.normalize_path (Ruby line anchors kept). */
function normalizePath(path: string): string {
  let p = path;
  for (;;) {
    let mod = false;
    const gsub = (re: RegExp, rep: string) => {
      if (!re.test(p)) return false;
      p = p.replace(new RegExp(re.source, 'g'), rep);
      return true;
    };
    // Ruby's gsub! returns nil only when nothing matched
    mod = gsub(new RegExp(`\\/\\.\\/|\\/\\.${EOL}`), '/');
    if (!mod) {
      const pair = p.match(new RegExp(`\\/([^\\/]*)\\/\\.\\.\\/|\\/([^\\/]*)\\/\\.\\.${EOL}`));
      const parent = pair ? pair[1] : undefined;
      const current = pair ? pair[2] : undefined;
      const re = new RegExp(`/${reEscape(parent ?? '')}/\\.\\./|(/${reEscape(current ?? '')}/\\.\\.${EOL})`);
      if (pair && ((parent !== '.' && parent !== '..') || (current !== '.' && current !== '..'))) mod = gsub(re, '/');
    }
    if (!mod) mod = gsub(new RegExp(`${BOL}\\.\\.?\\/?`), '');
    if (!mod) mod = gsub(new RegExp(`${BOL}\\/\\.\\.?\\/|${BOL}(\\/\\.\\.?)+\\/?${EOL}`), '/');
    if (!mod) break;
  }
  return p;
}

export function parseAddressable(uri: string): AUri {
  const m = URIREGEX.exec(uri);
  if (!m) throw new RubyLibraryError('no match');
  const scheme = m[2] ?? null;
  const authority = m[4] ?? null;
  const path = m[5] ?? null;
  const query = m[7] ?? null;
  const fragment = m[9] ?? null;
  let user: string | null = null, password: string | null = null, host: string | null = null, port: string | null = null;
  if (authority !== null) {
    const ui = authority.match(USERINFO_RE);
    if (ui) {
      const st = strip(ui[1]!);
      user = st.match(USER_RE)?.[1] ?? null;
      password = st.match(PASSWORD_RE)?.[1] ?? null;
    }
    host = authority.replace(USERINFO_RE, '').replace(PORT_RE, '');
    port = authority.match(PORT_RE)?.[1] ?? null;
    if (port === '') port = null;
  }
  return new AUri({ scheme, user, password, host, port, path, query, fragment });
}

/** `Addressable::URI.parse(s).normalize.to_s`; throws InvalidURIError where Addressable does. */
export function addressableNormalize(s: string): string {
  return parseAddressable(s).normalize().toString();
}

/** `Addressable::URI.parse(s).normalize.host`. */
export function addressableNormalizedHost(s: string): string | null {
  return parseAddressable(s).normalize().host;
}

// ---------------------------------------------------------------------------------------------------------------
// Ruby uri 1.1.1: URI.join(base, src).to_s with the RFC 3986 parser
const H = '[0-9A-Fa-f]';
const DEC_OCTET = '(?:[1-9]\\d|1\\d{2}|2[0-4]\\d|25[0-5]|\\d)';
const IPV4 = `(?:${DEC_OCTET}\\.${DEC_OCTET}\\.${DEC_OCTET}\\.${DEC_OCTET})`;
const LS32 = `(?:${H}{1,4}:${H}{1,4}|${IPV4})`;
const IPV6 = [
  `(?:${H}{1,4}:){6}${LS32}`,
  `::(?:${H}{1,4}:){5}${LS32}`,
  `${H}{0,4}::(?:${H}{1,4}:){4}${LS32}`,
  `(?:(?:${H}{1,4}:)?${H}{1,4})?::(?:${H}{1,4}:){3}${LS32}`,
  `(?:(?:${H}{1,4}:){0,2}${H}{1,4})?::(?:${H}{1,4}:){2}${LS32}`,
  `(?:(?:${H}{1,4}:){0,3}${H}{1,4})?::${H}{1,4}:${LS32}`,
  `(?:(?:${H}{1,4}:){0,4}${H}{1,4})?::${LS32}`,
  `(?:(?:${H}{1,4}:){0,5}${H}{1,4})?::${H}{1,4}`,
  `(?:(?:${H}{1,4}:){0,6}${H}{1,4})?::`,
].join('|');
const IPVFUTURE = `v${H}+\\.[!$&-.0-9:;=A-Z_a-z~]+`;
const HOST3986 = `(?:\\[(?:${IPV6}|${IPVFUTURE})\\]|${IPV4}|(?:%${H}${H}|[!$&-.0-9;=A-Z_a-z~])*)`;
const USERINFO3986 = `(?:%${H}${H}|[!$&-.0-9:;=A-Z_a-z~])*`;
const SCHEME3986 = '[A-Za-z][+\\-.0-9A-Za-z]*';
const SEG = `(?:%${H}${H}|[!$&-.0-9:;=@A-Z_a-z~/])`;
const SEG_NC = `(?:%${H}${H}|[!$&-.0-9;=@A-Z_a-z~])`;
const FRAG3986 = `(?:%${H}${H}|[!$&-.0-9:;=@A-Z_a-z~/?])*`;
const RFC3986_URI = new RegExp(
  `^(?<scheme>${SCHEME3986}):(?:\\/\\/(?:(?<userinfo>${USERINFO3986})@)?(?<host>${HOST3986})(?::(?<port>\\d*))?(?<pathabempty>(?:\\/${SEG}*)?)` +
  `|(?<pathabsolute>\\/(?:(?!\\/)${SEG}+)?)|(?<pathrootless>(?!\\/)${SEG}+)|(?<pathempty>))(?:\\?(?<query>[^#]*))?(?:#(?<fragment>${FRAG3986}))?$`,
);
const RFC3986_REL = new RegExp(
  `^(?:\\/\\/(?:(?<userinfo>${USERINFO3986})@)?(?<host>${HOST3986}(?<!\\/))?(?::(?<port>\\d*))?(?<pathabempty>(?:\\/${SEG}*)?)` +
  `|(?<pathabsolute>\\/${SEG}*)|(?<pathnoscheme>${SEG_NC}+(?:\\/${SEG}*)?)|(?<pathempty>))(?:\\?(?<query>[^#]*))?(?:#(?<fragment>${FRAG3986}))?$`,
);

const DEFAULT_PORTS: Record<string, number> = { http: 80, https: 443, ftp: 21, ws: 80, wss: 443, ldap: 389, ldaps: 636 };

type RUri = {
  scheme: string | null; user: string | null; password: string | null; host: string | null; port: number | null;
  path: string | null; opaque: string | null; query: string | null; fragment: string | null; defaultPort: number | null;
};

function rubyQuery(v: string | null): string | null {
  if (v === null) return null;
  const bytes = utf8(v.replace(/[\t\r\n]/g, ''));
  for (let i = 0; i + 2 < bytes.length; i++) {
    if (bytes[i] === 37 && !isHex(bytes[i + 1]) && !isHex(bytes[i + 2])) throw new InvalidURIError('invalid percent escape');
  }
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i]!;
    if (b === 37 && isHex(bytes[i + 1]) && isHex(bytes[i + 2])) { out += String.fromCharCode(b, bytes[i + 1]!, bytes[i + 2]!); i += 2; continue; }
    const ok = b === 0x21 || (b >= 0x24 && b <= 0x26) || (b >= 0x28 && b <= 0x3b) || b === 0x3d || (b >= 0x3f && b <= 0x5f) || (b >= 0x61 && b <= 0x7e);
    out += ok ? String.fromCharCode(b) : pct(b);
  }
  return out;
}
function rubyFragment(v: string | null): string | null {
  if (v === null) return null;
  const bytes = utf8(v.replace(/[\t\r\n]/g, ''));
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i]!;
    if (b === 37 && isHex(bytes[i + 1]) && isHex(bytes[i + 2])) { out += String.fromCharCode(b, bytes[i + 1]!, bytes[i + 2]!); i += 2; continue; }
    out += b >= 0x21 && b <= 0x7e ? String.fromCharCode(b) : pct(b);
  }
  return out;
}

function makeRUri(scheme: string | null, userinfo: string | null, host: string | null, port: string | null, path: string | null, opaque: string | null, query: string | null, fragment: string | null): RUri {
  const sch = scheme === null ? null : scheme.toLowerCase();
  if (sch === 'mailto' || sch === 'ldap' || sch === 'ldaps') throw new RubyLibraryError(`unsupported scheme class ${sch}`);
  let user: string | null = null, password: string | null = null;
  if (userinfo !== null) {
    const i = userinfo.indexOf(':');
    if (i < 0) user = userinfo; else { user = userinfo.slice(0, i); password = userinfo.slice(i + 1); }
  }
  const defaultPort = sch !== null && sch in DEFAULT_PORTS ? DEFAULT_PORTS[sch]! : null;
  let p = path;
  if (sch === 'ftp') {
    if (p === null) throw new InvalidURIError('ftp path');
    p = p.replace(/^\//, '').replace(/^%2F/, '/');
  }
  const u: RUri = {
    scheme: sch, user, password, host, port: port === null ? null : port === '' ? null : parseInt(port, 10),
    path: p, opaque, query: rubyQuery(query), fragment: rubyFragment(fragment), defaultPort,
  };
  if (u.path === null && u.opaque === null) u.path = '';
  if (u.defaultPort !== null && u.port === null) u.port = u.defaultPort;
  return u;
}

function parseRuby(uri: string): RUri {
  if (!/^[\x00-\x7f]*$/.test(uri)) throw new InvalidURIError('URI must be ascii only');
  let m = RFC3986_URI.exec(uri);
  if (m) {
    const g = m.groups!;
    let opaque = g.pathrootless ?? null;
    if (opaque !== null) {
      if (g.query !== undefined) opaque += '?' + g.query;
      return makeRUri(g.scheme!, null, null, null, null, opaque, null, g.fragment ?? null);
    }
    return makeRUri(g.scheme!, g.userinfo ?? null, g.host ?? null, g.port ?? null, g.pathabempty ?? g.pathabsolute ?? g.pathempty ?? null, null, g.query ?? null, g.fragment ?? null);
  }
  m = RFC3986_REL.exec(uri);
  if (m) {
    const g = m.groups!;
    return makeRUri(null, g.userinfo ?? null, g.host ?? null, g.port ?? null, g.pathabempty ?? g.pathabsolute ?? g.pathnoscheme ?? g.pathempty ?? null, null, g.query ?? null, g.fragment ?? null);
  }
  throw new InvalidURIError(`bad URI (is not URI?): ${uri}`);
}

function rubyUserinfo(u: RUri): string | null {
  if (u.user === null) return null;
  if (u.password === null) return u.user;
  return u.user + ':' + u.password;
}

function rubyToS(u: RUri): string {
  let s = '';
  if (u.scheme !== null) s += u.scheme + ':';
  if (u.opaque !== null) s += u.opaque;
  else {
    if (u.host !== null || u.scheme === 'file' || u.scheme === 'postgres') s += '//';
    const ui = rubyUserinfo(u);
    if (ui !== null) s += ui + '@';
    if (u.host !== null) s += u.host;
    if (u.port !== null && u.port !== u.defaultPort) s += ':' + u.port;
    const path = u.path ?? '';
    if ((u.host !== null || u.port !== null) && path !== '' && !path.startsWith('/')) s += '/';
    s += path;
    if (u.query !== null) s += '?' + u.query;
  }
  if (u.fragment !== null) s += '#' + u.fragment;
  return s;
}

/** Ruby's String#split('/', -1). */
const splitAll = (s: string): string[] => (s === '' ? [] : s.split('/'));

function mergePath(base: string, rel: string): string {
  let basePath = splitAll(base);
  const relPath = splitAll(rel);
  if (basePath[basePath.length - 1] === '..') basePath.push('');
  let i: number;
  while ((i = basePath.indexOf('..')) >= 0) basePath.splice(i - 1 < 0 ? basePath.length + i - 1 : i - 1, 2);
  if (relPath.length && relPath[0] === '') { basePath = []; relPath.shift(); }
  if (relPath[relPath.length - 1] === '.' || relPath[relPath.length - 1] === '..') relPath.push('');
  const rp = relPath.filter((x) => x !== '.');
  const tmp: string[] = [];
  for (const x of rp) {
    if (x === '..' && !(tmp.length === 0 || tmp[tmp.length - 1] === '..')) tmp.pop();
    else tmp.push(x);
  }
  let addTrailerSlash = tmp.length > 0;
  if (basePath.length === 0) basePath = [''];
  else if (addTrailerSlash) basePath.pop();
  while (tmp.length) {
    const x = tmp.shift()!;
    if (x === '..') { if (basePath.length > 1) basePath.pop(); }
    else { basePath.push(x); for (const t of tmp) basePath.push(t); addTrailerSlash = false; break; }
  }
  if (addTrailerSlash) basePath.push('');
  return basePath.join('/');
}

/** `URI.join(base, src).to_s` (uri 1.1.1). Throws InvalidURIError where Ruby does. */
export function uriJoin(base: string, src: string): string {
  const b = parseRuby(base);
  const rel = parseRuby(src);
  if (rel.scheme !== null) return rubyToS(rel);
  if (b.scheme === null) throw new RubyLibraryError('both URI are relative');
  const out: RUri = { ...b };
  const hasAuthority = rel.user !== null || rel.password !== null || rel.host !== null || rel.port !== null;
  if ((rel.path === null || rel.path === '') && !hasAuthority && rel.query === null) {
    if (rel.fragment !== null) out.fragment = rel.fragment;
    return rubyToS(out);
  }
  out.query = null;
  out.fragment = null;
  if (hasAuthority) {
    out.user = rel.user; out.password = rel.password; out.host = rel.host; out.port = rel.port ?? out.defaultPort;
    out.path = rel.path;
  } else if (out.path !== null && rel.path !== null) {
    out.path = mergePath(out.path, rel.path);
  }
  if (rel.query !== null) out.query = rel.query;
  if (rel.fragment !== null) out.fragment = rel.fragment;
  return rubyToS(out);
}
