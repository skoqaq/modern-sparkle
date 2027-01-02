import crypto from 'node:crypto';
import dns from 'node:dns';
import fs from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import tls from 'node:tls';
import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import type { ProfileCatalog, ProfileItem, SettingsMap, SubscriptionUserinfo } from '@shared/types';
import { applyParsers } from './parsers';
import { assertProfileFilename } from '@shared/ipc';

const LIST_FILE = 'list.yml';
const SETTINGS_FILE = 'cfw-settings.yaml';

export class CorruptSettingsError extends Error {
  readonly backupPath: string;

  constructor(backupPath: string) {
    super(
      `Settings file could not be parsed; the original was preserved at ${backupPath}.`,
    );
    this.name = 'CorruptSettingsError';
    this.backupPath = backupPath;
  }
}

let tmpSeq = 0;

function makeTempPath(filePath: string): string {
  tmpSeq = (tmpSeq + 1) >>> 0;
  return `${filePath}.${process.pid}.${tmpSeq}.${crypto.randomBytes(4).toString('hex')}.tmp`;
}

export function catalogDigest(text: string): string {
  return crypto.createHash('sha256').update(text, 'utf8').digest('hex');
}

export function parseSubscriptionUserinfo(header: string | null): SubscriptionUserinfo | undefined {
  if (!header) return undefined;
  const info: SubscriptionUserinfo = {};
  let found = false;
  for (const part of header.split(';')) {
    const [kRaw, vRaw] = part.split('=');
    const k = kRaw?.trim().toLowerCase();
    const v = Number(vRaw?.trim());
    if (!k || !Number.isFinite(v) || v < 0) continue;
    if (k === 'upload' || k === 'download' || k === 'total' || k === 'expire') {
      info[k] = v;
      found = true;
    }
  }
  return found ? info : undefined;
}

export function readSettings(clashPath: string): SettingsMap {
  const filePath = path.join(clashPath, SETTINGS_FILE);
  if (!fs.existsSync(filePath)) return {};
  const raw = fs.readFileSync(filePath, 'utf8');
  try {
    const parsed: unknown = YAML.parse(sanitizeYamlText(raw));
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as SettingsMap;
    }
  } catch {
    const backupPath = path.join(
      clashPath,
      `${SETTINGS_FILE}.corrupt-${Date.now()}`,
    );
    fs.copyFileSync(filePath, backupPath);
    throw new CorruptSettingsError(backupPath);
  }
  const backupPath = path.join(clashPath, `${SETTINGS_FILE}.corrupt-${Date.now()}`);
  fs.copyFileSync(filePath, backupPath);
  throw new CorruptSettingsError(backupPath);
}

export function writeSettings(clashPath: string, patch: SettingsMap): SettingsMap {
  fs.mkdirSync(clashPath, { recursive: true });
  const current = readSettings(clashPath);
  const next = { ...current, ...patch };
  const filePath = path.join(clashPath, SETTINGS_FILE);
  const tmp = makeTempPath(filePath);
  fs.writeFileSync(tmp, YAML.stringify(next), 'utf8');
  fs.renameSync(tmp, filePath);
  return next;
}

export function readCatalog(profilesDir: string): ProfileCatalog {
  const listPath = path.join(profilesDir, LIST_FILE);
  if (!fs.existsSync(listPath)) {
    return { files: [], index: -1 };
  }
  const parsed = YAML.parse(sanitizeYamlText(fs.readFileSync(listPath))) as Record<
    string,
    unknown
  > | null;
  const rawFiles = Array.isArray(parsed?.files) ? (parsed.files as ProfileItem[]) : [];
  const rawIndex = typeof parsed?.index === 'number' ? parsed.index : -1;
  const selectedTime =
    rawIndex >= 0 && rawIndex < rawFiles.length ? rawFiles[rawIndex]?.time : undefined;
  const validFiles = rawFiles.filter((item) => {
    if (!item || typeof item.time !== 'string') return false;
    try {
      assertProfileFilename(item.time);
    } catch {
      return false;
    }
    return fs.existsSync(path.join(profilesDir, item.time));
  });
  const index = selectedTime ? validFiles.findIndex((f) => f.time === selectedTime) : -1;
  const result: ProfileCatalog = { files: validFiles, index };
  if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
    for (const [k, v] of Object.entries(parsed)) {
      if (k !== 'files' && k !== 'index') {
        result[k] = v;
      }
    }
  }
  return result;
}

/** Unix seconds (mtime) per profile file, matching Native `profile-times` / Modern dispatch. */
export function readProfileTimes(
  profilesDir: string,
  files: ProfileItem[],
): Record<string, number> {
  const times: Record<string, number> = {};
  for (const item of files) {
    if (!item?.time) continue;
    try {
      const st = fs.statSync(path.join(profilesDir, item.time));
      times[item.time] = Math.floor(st.mtimeMs / 1000);
    } catch {
      // missing file — omit
    }
  }
  return times;
}

export function writeCatalog(
  profilesDir: string,
  catalog: ProfileCatalog,
  expectedDigest?: string,
): string {
  fs.mkdirSync(profilesDir, { recursive: true });
  const listPath = path.join(profilesDir, LIST_FILE);
  let existingTopLevel: Record<string, unknown> = {};
  if (fs.existsSync(listPath)) {
    const raw = fs.readFileSync(listPath, 'utf8');
    if (expectedDigest && catalogDigest(raw) !== expectedDigest) {
      throw new Error('Catalog modified externally; reload and retry.');
    }
    try {
      const parsed = YAML.parse(sanitizeYamlText(raw)) as unknown;
      if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
        existingTopLevel = parsed as Record<string, unknown>;
      }
    } catch {
      existingTopLevel = {};
    }
  }
  const merged: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(existingTopLevel)) {
    if (k !== 'files' && k !== 'index') {
      merged[k] = v;
    }
  }
  for (const [k, v] of Object.entries(catalog)) {
    if (k !== 'files' && k !== 'index') {
      merged[k] = v;
    }
  }
  merged.files = catalog.files;
  merged.index = catalog.index;
  const next = YAML.stringify(merged);
  const tmp = makeTempPath(listPath);
  fs.writeFileSync(tmp, next, 'utf8');
  fs.renameSync(tmp, listPath);
  return catalogDigest(next);
}

function uniqueProfileFile(profilesDir: string): string {
  let id = Date.now();
  while (fs.existsSync(path.join(profilesDir, `${id}.yml`))) {
    id++;
  }
  return `${id}.yml`;
}

export function deriveNameFromHeaders(url: string, contentDisp: string | null): string {
  if (contentDisp) {
    const mUtf = /filename\*=(?:UTF-8''|utf-8'')?([^;\r\n]+)/i.exec(contentDisp);
    if (mUtf?.[1]) {
      try {
        const decoded = decodeURIComponent(mUtf[1].trim().replace(/^["']|["']$/g, ''));
        if (decoded) return path.basename(decoded).replace(/\.ya?ml$/i, '');
      } catch {
        // fallback below
      }
    }
    const mPlain = /filename="?([^";\r\n]+)"?/i.exec(contentDisp);
    if (mPlain?.[1]?.trim()) return path.basename(mPlain[1].trim()).replace(/\.ya?ml$/i, '');
  }
  try {
    const u = new URL(url);
    return path.basename(u.pathname).replace(/\.ya?ml$/i, '') || u.hostname;
  } catch {
    return 'Subscription';
  }
}

export function clampInterval(raw: string | null | undefined): number {
  const n = parseInt(String(raw ?? ''), 10);
  if (!Number.isFinite(n) || n < 0) return 0;
  return Math.min(n, 8760);
}

export function parseProfileHeaders(raw?: string): Record<string, string> {
  if (typeof raw !== 'string') return {};
  const trimmed = sanitizeYamlText(raw).trim();
  if (!trimmed) return {};
  try {
    const parsed: unknown = YAML.parse(trimmed);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return {};
    }
    const target =
      'headers' in parsed &&
      parsed.headers &&
      typeof parsed.headers === 'object' &&
      !Array.isArray(parsed.headers)
        ? (parsed.headers as Record<string, unknown>)
        : (parsed as Record<string, unknown>);
    const headers: Record<string, string> = {};
    for (const [k, v] of Object.entries(target)) {
      const key = k.trim();
      if (!key || v === null || v === undefined) continue;
      headers[key] = String(v);
    }
    return headers;
  } catch {
    return {};
  }
}

function parseHeaderLines(raw?: string): Record<string, string> {
  if (typeof raw !== 'string') return {};
  const out: Record<string, string> = {};
  for (const line of sanitizeYamlText(raw).split(/\r?\n/)) {
    const idx = line.indexOf(':');
    if (idx <= 0) continue;
    const key = line.slice(0, idx).trim();
    const val = line.slice(idx + 1).trim();
    if (key) out[key] = val;
  }
  return out;
}

function isLoopbackHost(hostname: string): boolean {
  const clean = hostname.replace(/^\[|\]$/g, '').toLowerCase();
  if (!clean || clean === 'localhost') return true;
  if (net.isIP(clean)) return isLoopbackIp(clean);
  return false;
}

export function assertSafeSubscriptionUrl(target: URL, kind: 'request' | 'redirect' = 'request'): void {
  if (target.protocol !== 'http:' && target.protocol !== 'https:') {
    throw new Error(
      kind === 'redirect'
        ? 'Subscription redirect must use HTTP or HTTPS.'
        : 'Enter an HTTP or HTTPS subscription URL.',
    );
  }
  let asciiHost: string;
  try {
    asciiHost = new URL(target.toString()).hostname;
  } catch {
    throw new Error('Subscription host failed IDNA normalization.');
  }
  if (!asciiHost || /[^\x00-\x7F]/.test(asciiHost)) {
    throw new Error('Subscription host failed IDNA normalization.');
  }
  if (kind === 'redirect' && isLoopbackHost(asciiHost)) {
    throw new Error('Subscription redirect target is a blocked private address.');
  }
  if (isBlockedPrivateHost(asciiHost)) {
    throw new Error(
      kind === 'redirect'
        ? 'Subscription redirect target is a blocked private address.'
        : 'Subscription target is a blocked private address.',
    );
  }
}

function ipv4IsBlocked(a: number, b: number): boolean {
  if (a === 0) return true;
  if (a === 10) return true;
  if (a === 100 && b >= 64 && b <= 127) return true;
  if (a === 127) return false;
  if (a === 169 && b === 254) return true;
  if (a === 172 && b >= 16 && b <= 31) return true;
  if (a === 192 && b === 168) return true;
  if (a === 198 && (b === 18 || b === 19)) return true;
  if (a >= 224) return true;
  return false;
}

export function isBlockedPrivateHost(hostname: string): boolean {
  const h = hostname.replace(/^\[|\]$/g, '').toLowerCase();
  if (!h) return true;
  if (h === 'localhost') return false;
  if (h.endsWith('.localhost') || h === 'localhost.') return true;
  const kind = net.isIP(h);
  if (kind === 4) {
    const parts = h.split('.').map(Number);
    return ipv4IsBlocked(parts[0], parts[1]);
  }
  if (kind === 6) {
    if (h === '::1') return false;
    if (h === '::') return true;
    const mapped = mappedIpv4(h);
    if (mapped) {
      const parts = mapped.split('.').map(Number);
      if (parts[0] === 127) return false;
      return ipv4IsBlocked(parts[0], parts[1]);
    }
    if (h.startsWith('fc') || h.startsWith('fd')) return true;
    if (h.startsWith('fe80')) return true;
    if (h.startsWith('ff')) return true;
    return false;
  }
  return false;
}

function mappedIpv4(ip: string): string | null {
  const m = /^::ffff:(.+)$/i.exec(ip);
  if (!m) return null;
  const rest = m[1];
  if (rest.includes('.')) return rest;
  const h = /^([0-9a-f]{1,4}):([0-9a-f]{1,4})$/i.exec(rest);
  if (!h) return null;
  const hi = parseInt(h[1], 16);
  const lo = parseInt(h[2], 16);
  return `${(hi >> 8) & 255}.${hi & 255}.${(lo >> 8) & 255}.${lo & 255}`;
}

function isLoopbackIp(ip: string): boolean {
  const h = ip.replace(/^\[|\]$/g, '').toLowerCase();
  const kind = net.isIP(h);
  if (kind === 4) return h.startsWith('127.');
  if (kind === 6) {
    if (h === '::1' || /^0*:0*:0*:0*:0*:0*:0*:0*1$/.test(h)) return true;
    const mapped = mappedIpv4(h);
    return mapped !== null && mapped.startsWith('127.');
  }
  return false;
}

function addressBlockedForHost(address: string, hostname: string): boolean {
  const host = hostname.replace(/^\[|\]$/g, '').toLowerCase();
  const allowLoopback = host === 'localhost' || isLoopbackIp(host);
  if (!allowLoopback && isLoopbackIp(address)) return true;
  return isBlockedPrivateHost(address);
}

const safeLookup = ((
  hostname: string,
  options: dns.LookupOptions,
  callback: (err: NodeJS.ErrnoException | null, address: string, family?: number) => void,
): void => {
  dns.lookup(hostname, { all: true, verbatim: true }, (err, addresses) => {
    if (err) {
      callback(err, '');
      return;
    }
    const list = addresses as unknown as dns.LookupAddress[];
    if (!list.length) {
      callback(new Error('Host resolved to no IP addresses.'), '');
      return;
    }
    for (const entry of list) {
      if (addressBlockedForHost(entry.address, hostname)) {
        callback(new Error('Subscription target resolves to a blocked private address.'), '');
        return;
      }
    }
    const wanted =
      typeof options?.family === 'number' && options.family !== 0
        ? list.find((e) => e.family === options.family) ?? list[0]
        : list[0];
    if (options?.all) {
      (callback as unknown as (err: null, addresses: dns.LookupAddress[]) => void)(null, list);
    } else {
      callback(null, wanted.address, wanted.family);
    }
  });
}) as unknown as typeof dns.lookup;

export function readCatalogWithDigest(profilesDir: string): {
  catalog: ProfileCatalog;
  digest: string | undefined;
} {
  const listPath = path.join(profilesDir, LIST_FILE);
  const digest = fs.existsSync(listPath)
    ? catalogDigest(fs.readFileSync(listPath, 'utf8'))
    : undefined;
  return { catalog: readCatalog(profilesDir), digest };
}

function isUnsafeAllowed(rawUrl: string, unsafeUrlsYaml?: string): boolean {
  if (!unsafeUrlsYaml?.trim()) return false;
  try {
    const parsed: unknown = YAML.parse(sanitizeYamlText(unsafeUrlsYaml));
    if (Array.isArray(parsed)) return parsed.includes(rawUrl);
    if (parsed && typeof parsed === 'object' && Array.isArray((parsed as { urls?: unknown }).urls)) {
      return ((parsed as { urls: unknown[] }).urls).includes(rawUrl);
    }
  } catch {
    // ignore malformed yaml
  }
  return false;
}

function mergeHeadersCaseInsensitive(
  ...maps: Array<Record<string, string> | undefined>
): { headers: Record<string, string>; forceDirect: boolean } {
  const byLower = new Map<string, [string, string]>();
  for (const map of maps) {
    if (!map) continue;
    for (const [k, v] of Object.entries(map)) {
      const key = k.trim();
      if (!key) continue;
      byLower.set(key.toLowerCase(), [key, v.trim()]);
    }
  }
  let forceDirect = false;
  const headers: Record<string, string> = {};
  for (const [lower, [key, val]] of byLower.entries()) {
    if (lower === 'x-cfw-proxy') {
      if (val.toLowerCase() === 'direct') forceDirect = true;
      continue;
    }
    headers[key] = val;
  }
  return { headers, forceDirect };
}

interface HttpFetchResult {
  status: number;
  headers: http.IncomingHttpHeaders;
  body: string;
}

function httpRequestOnce(
  targetUrl: URL,
  headers: Record<string, string>,
  unsafeUrlsYaml: string | undefined,
  proxyPort: number,
  redirectsLeft = 5,
  initialRawUrl?: string,
): Promise<HttpFetchResult> {
  return new Promise((resolve, reject) => {
    const isHttps = targetUrl.protocol === 'https:';
    const targetPort = Number(targetUrl.port || (isHttps ? 443 : 80));
    const maxBytes = 32 * 1024 * 1024;
    const allowInsecure =
      isUnsafeAllowed(targetUrl.toString(), unsafeUrlsYaml) ||
      (initialRawUrl !== undefined &&
        targetUrl.toString() === new URL(initialRawUrl).toString() &&
        isUnsafeAllowed(initialRawUrl, unsafeUrlsYaml));

    const handleResponse = (res: http.IncomingMessage) => {
      const status = res.statusCode ?? 0;
      const loc = res.headers.location;
      if (status >= 300 && status < 400 && loc && redirectsLeft > 0) {
        res.resume();
        let nextUrl: URL;
        try {
          nextUrl = new URL(loc, targetUrl);
          assertSafeSubscriptionUrl(nextUrl, 'redirect');
        } catch (err) {
          reject(err instanceof Error ? err : new Error(String(err)));
          return;
        }
        let nextHeaders = headers;
        if (nextUrl.origin !== targetUrl.origin) {
          // Never forward sensitive custom headers across origins.
          const safe = new Set([
            'user-agent',
            'accept',
            'accept-encoding',
            'pragma',
            'cache-control',
            'range',
          ]);
          nextHeaders = {};
          for (const [k, v] of Object.entries(headers)) {
            if (safe.has(k.toLowerCase())) nextHeaders[k] = v;
          }
        }
        httpRequestOnce(
          nextUrl,
          nextHeaders,
          unsafeUrlsYaml,
          proxyPort,
          redirectsLeft - 1,
          initialRawUrl,
        )
          .then(resolve)
          .catch(reject);
        return;
      }
      const chunks: Buffer[] = [];
      let total = 0;
      res.on('data', (chunk: Buffer) => {
        total += chunk.length;
        if (total > maxBytes) {
          res.destroy(new Error('Subscription response exceeded 32 MB limit.'));
          return;
        }
        chunks.push(chunk);
      });
      res.on('end', () => {
        resolve({
          status,
          headers: res.headers,
          body: Buffer.concat(chunks).toString('utf8'),
        });
      });
      res.on('error', reject);
    };

    if (proxyPort > 0 && isHttps) {
      const connectReq = http.request({
        host: '127.0.0.1',
        port: proxyPort,
        method: 'CONNECT',
        path: `${targetUrl.hostname}:${targetPort}`,
        timeout: 35000,
        lookup: safeLookup,
      });
      connectReq.on('connect', (res, socket) => {
        if (res.statusCode !== 200) {
          socket.destroy();
          reject(new Error(`Proxy CONNECT failed (${res.statusCode})`));
          return;
        }
        const tlsSocket = tls.connect({
          socket,
          servername: targetUrl.hostname,
          rejectUnauthorized: !allowInsecure,
        });
        const req = https.request(
          {
            hostname: targetUrl.hostname,
            port: targetPort,
            path: `${targetUrl.pathname}${targetUrl.search}`,
            method: 'GET',
            headers,
            timeout: 35000,
            createConnection: () => tlsSocket,
          },
          handleResponse,
        );
        req.on('error', reject);
        req.on('timeout', () => req.destroy(new Error('Subscription request timed out.')));
        req.end();
      });
      connectReq.on('error', reject);
      connectReq.on('timeout', () => connectReq.destroy(new Error('Proxy CONNECT timed out.')));
      connectReq.end();
      return;
    }

    if (proxyPort > 0 && !isHttps) {
      const req = http.request(
        {
          host: '127.0.0.1',
          port: proxyPort,
          method: 'GET',
          path: targetUrl.toString(),
          headers: { ...headers, Host: targetUrl.host },
          timeout: 35000,
          lookup: safeLookup,
        },
        handleResponse,
      );
      req.on('error', reject);
      req.on('timeout', () => req.destroy(new Error('Subscription request timed out.')));
      req.end();
      return;
    }

    const req = (isHttps ? https : http).request(
      {
        hostname: targetUrl.hostname,
        port: targetPort,
        path: `${targetUrl.pathname}${targetUrl.search}`,
        method: 'GET',
        headers,
        timeout: 35000,
        lookup: safeLookup,
        ...(isHttps ? { rejectUnauthorized: !allowInsecure } : {}),
      },
      handleResponse,
    );
    req.on('error', reject);
    req.on('timeout', () => req.destroy(new Error('Subscription request timed out.')));
    req.end();
  });
}

export interface DownloadOptions {
  parsersYaml?: string;
  globalHeadersYaml?: string;
  profileHeadersRaw?: string;
  unsafeUrlsYaml?: string;
  localProxyPort?: number;
}

/** Resolve a profile row by stable catalog filename (immune to list reorder). */
export function catalogIndexByTime(catalog: ProfileCatalog, time: string): number {
  return catalog.files.findIndex((f) => f.time === time);
}

export async function downloadProfile(
  url: string,
  profilesDir: string,
  existingTime?: string,
  options: DownloadOptions = {},
): Promise<ProfileCatalog> {
  let parsedUrl: URL;
  try {
    parsedUrl = new URL(url);
  } catch {
    throw new Error('Enter a valid HTTP or HTTPS subscription URL.');
  }
  assertSafeSubscriptionUrl(parsedUrl, 'request');

  const globalHeaders = parseProfileHeaders(options.globalHeadersYaml);
  const profileHeaders = parseHeaderLines(options.profileHeadersRaw);
  const { headers, forceDirect } = mergeHeadersCaseInsensitive(
    { 'User-Agent': 'clash.meta', Pragma: 'no-cache' },
    globalHeaders,
    profileHeaders,
  );
  const localProxyPort = options.localProxyPort ?? 0;
  const directOnly = forceDirect || isLoopbackHost(parsedUrl.hostname);

  const runFetch = async (useProxy: boolean): Promise<HttpFetchResult> => {
    const res = await httpRequestOnce(
      parsedUrl,
      headers,
      options.unsafeUrlsYaml,
      useProxy ? localProxyPort : 0,
      5,
      url,
    );
    if (res.status < 200 || res.status >= 300) {
      throw new Error(`HTTP Response Status Code(${res.status})`);
    }
    if (!sanitizeYamlText(res.body).trim()) {
      throw new Error('Subscription returned an empty response (0 bytes).');
    }
    return res;
  };

  let res: HttpFetchResult;
  try {
    res = await runFetch(false);
  } catch (directError) {
    if (!directOnly && localProxyPort > 0 && localProxyPort <= 65535) {
      try {
        res = await runFetch(true);
      } catch {
        throw directError;
      }
    } else {
      throw directError;
    }
  }

  let body = sanitizeYamlText(res.body);
  const doc: unknown = YAML.parse(body);
  if (!doc || typeof doc !== 'object' || Array.isArray(doc)) {
    throw new Error('This profile could not be parsed as a valid YAML mapping.');
  }
  const validateMapping = (text: string, stage: string): void => {
    const parsedDoc: unknown = YAML.parse(text);
    if (!parsedDoc || typeof parsedDoc !== 'object' || Array.isArray(parsedDoc)) {
      throw new Error(
        stage === 'parser'
          ? 'This profile parser did not return a valid YAML mapping.'
          : 'This profile could not be parsed as a valid YAML mapping.',
      );
    }
    const map = parsedDoc as Record<string, unknown>;
    const hasProfileBody =
      'proxies' in map || 'proxy-groups' in map || 'proxy-providers' in map;
    if (!hasProfileBody) {
      const message = ['message', 'error', 'detail'].find(
        (key) => typeof map[key] === 'string' && (map[key] as string).trim().length > 0,
      );
      if (message) {
        // Subscription backends answer expired/invalid links with 200 + JSON.
        throw new Error('Subscription returned an error response instead of a profile.');
      }
    }
  };
  validateMapping(body, 'download');
  body = applyParsers(url, body, options.parsersYaml);
  validateMapping(body, 'parser');

  fs.mkdirSync(profilesDir, { recursive: true });
  const { catalog, digest } = readCatalogWithDigest(profilesDir);
  const subHeader = res.headers['subscription-userinfo'];
  const subInfo = parseSubscriptionUserinfo(
    Array.isArray(subHeader) ? subHeader[0] : (subHeader ?? null),
  );
  const dispHeader = res.headers['content-disposition'];
  const name = deriveNameFromHeaders(
    url,
    Array.isArray(dispHeader) ? dispHeader[0] : (dispHeader ?? null),
  );
  const intHeader = res.headers['profile-update-interval'];
  const interval = clampInterval(Array.isArray(intHeader) ? intHeader[0] : intHeader);
  const webHeader = res.headers['profile-web-page-url'];
  const homeUrl = Array.isArray(webHeader) ? webHeader[0] : webHeader;

  const stableTime = existingTime?.trim();
  const existingIndex =
    stableTime && stableTime.length > 0 ? catalogIndexByTime(catalog, stableTime) : -1;
  if (stableTime && existingIndex < 0) {
    throw new Error(`Profile ${stableTime} is not in the catalog.`);
  }
  if (existingIndex >= 0) {
    const target = catalog.files[existingIndex];
    fs.writeFileSync(path.join(profilesDir, target.time), body, 'utf8');
    if (subInfo) target.subInfo = subInfo;
    if (interval > 0 && !target.interval) target.interval = interval;
    if (homeUrl && !target.home) target.home = homeUrl;
  } else {
    const file = uniqueProfileFile(profilesDir);
    fs.writeFileSync(path.join(profilesDir, file), body, 'utf8');
    catalog.files.push({
      time: file,
      name,
      url,
      subInfo,
      ...(interval > 0 ? { interval } : {}),
      ...(homeUrl ? { home: homeUrl } : {}),
    });
    if (catalog.index < 0) catalog.index = catalog.files.length - 1;
  }
  writeCatalog(profilesDir, catalog, digest);
  return catalog;
}

export function importLocalProfile(srcPath: string, profilesDir: string): ProfileCatalog {
  const body = sanitizeYamlText(fs.readFileSync(srcPath));
  const doc: unknown = YAML.parse(body);
  if (!doc || typeof doc !== 'object' || Array.isArray(doc)) {
    throw new Error('This profile could not be parsed as a valid YAML mapping.');
  }
  fs.mkdirSync(profilesDir, { recursive: true });
  const catalog = readCatalog(profilesDir);
  const file = uniqueProfileFile(profilesDir);
  fs.writeFileSync(path.join(profilesDir, file), body, 'utf8');
  catalog.files.push({
    time: file,
    name: path.basename(srcPath).replace(/\.ya?ml$/i, '') || 'Local Profile',
  });
  if (catalog.index < 0) catalog.index = catalog.files.length - 1;
  writeCatalog(profilesDir, catalog);
  return catalog;
}

export function duplicateProfile(index: number, profilesDir: string): ProfileCatalog {
  const catalog = readCatalog(profilesDir);
  const src = catalog.files[index];
  if (!src) throw new Error('Profile not found.');
  const file = uniqueProfileFile(profilesDir);
  fs.copyFileSync(path.join(profilesDir, src.time), path.join(profilesDir, file));
  catalog.files.push({ ...src, time: file, name: `${src.name} (Copy)` });
  writeCatalog(profilesDir, catalog);
  return catalog;
}

export function updateProfileMeta(
  profilesDir: string,
  index: number,
  patch: { name?: string; url?: string; interval?: number; home?: string; headers?: string },
): ProfileCatalog {
  const catalog = readCatalog(profilesDir);
  const target = catalog.files[index];
  if (!target) throw new Error('Profile not found.');
  if (typeof patch.name === 'string' && patch.name.trim()) target.name = patch.name.trim();
  if (patch.url !== undefined) target.url = patch.url.trim() || undefined;
  if (patch.interval !== undefined) {
    target.interval = Number.isFinite(patch.interval) && patch.interval > 0 ? patch.interval : undefined;
  }
  if (patch.home !== undefined) target.home = patch.home.trim() || undefined;
  if (patch.headers !== undefined) target.headers = patch.headers.trim() || undefined;
  writeCatalog(profilesDir, catalog);
  return catalog;
}

export function saveProfileSelected(
  profilesDir: string,
  groupName: string,
  proxyName: string,
): void {
  const catalog = readCatalog(profilesDir);
  const active = catalog.index >= 0 ? catalog.files[catalog.index] : undefined;
  if (!active) return;
  const list = Array.isArray(active.selected) ? [...active.selected] : [];
  const existing = list.find((item) => item.name === groupName);
  if (existing) {
    existing.now = proxyName;
  } else {
    list.push({ name: groupName, now: proxyName });
  }
  active.selected = list;
  writeCatalog(profilesDir, catalog);
}

export function reorderProfiles(
  profilesDir: string,
  fromIndex: number,
  toIndex: number,
): ProfileCatalog {
  const catalog = readCatalog(profilesDir);
  const len = catalog.files.length;
  if (fromIndex < 0 || fromIndex >= len || toIndex < 0 || toIndex >= len || fromIndex === toIndex) {
    return catalog;
  }
  const activeTime = catalog.index >= 0 ? catalog.files[catalog.index]?.time : undefined;
  const [moved] = catalog.files.splice(fromIndex, 1);
  catalog.files.splice(toIndex, 0, moved);
  if (activeTime) {
    catalog.index = catalog.files.findIndex((f) => f.time === activeTime);
  }
  writeCatalog(profilesDir, catalog);
  return catalog;
}

export function deleteProfile(index: number, profilesDir: string): ProfileCatalog {
  const catalog = readCatalog(profilesDir);
  const target = catalog.files[index];
  if (!target) throw new Error('Profile not found.');
  const fp = path.join(profilesDir, target.time);
  if (fs.existsSync(fp)) fs.unlinkSync(fp);
  catalog.files.splice(index, 1);
  if (catalog.index === index) {
    catalog.index = catalog.files.length > 0 ? Math.min(index, catalog.files.length - 1) : -1;
  } else if (catalog.index > index) {
    catalog.index -= 1;
  }
  writeCatalog(profilesDir, catalog);
  return catalog;
}

export function readProfileContent(time: string, profilesDir: string): string {
  if (!time || time.includes('/') || time.includes('\\') || time.includes('..')) {
    throw new Error('Invalid profile filename.');
  }
  return fs.readFileSync(path.join(profilesDir, time), 'utf8');
}

export function writeProfileContent(time: string, content: string, profilesDir: string): void {
  if (!time || time.includes('/') || time.includes('\\') || time.includes('..')) {
    throw new Error('Invalid profile filename.');
  }
  const clean = sanitizeYamlText(content);
  YAML.parse(clean);
  const fp = path.join(profilesDir, time);
  const tmp = makeTempPath(fp);
  fs.writeFileSync(tmp, clean, 'utf8');
  fs.renameSync(tmp, fp);
}

export function ensureMihomoProfilesAlias(clashPath: string, profilesPath: string): string {
  const same = (a: string, b: string) =>
    path.resolve(a).toLowerCase() === path.resolve(b).toLowerCase();
  const exists = (p: string) => {
    try {
      fs.lstatSync(p);
      return true;
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code === 'ENOENT') return false;
      throw err;
    }
  };
  const createLink = (target: string, alias: string) => {
    try {
      fs.symlinkSync(target, alias, process.platform === 'win32' ? 'junction' : 'dir');
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== 'EEXIST') throw err;
    }
  };

  fs.mkdirSync(profilesPath, { recursive: true });
  const alias = path.join(os.homedir(), '.config', 'mihomo');
  const destination = path.join(alias, 'profiles');
  const wanted = fs.realpathSync(profilesPath);

  if (!exists(alias) && same(profilesPath, path.join(clashPath, 'profiles'))) {
    fs.mkdirSync(path.dirname(alias), { recursive: true });
    createLink(clashPath, alias);
  }
  if (!exists(destination)) {
    fs.mkdirSync(alias, { recursive: true });
    createLink(wanted, destination);
  }
  if (!same(fs.realpathSync(destination), wanted)) {
    throw new Error(
      'An existing Mihomo profiles directory points elsewhere. CFW will use its configured Profiles folder.',
    );
  }
  return destination;
}
