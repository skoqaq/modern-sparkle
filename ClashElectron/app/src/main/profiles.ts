import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import type { ProfileCatalog, ProfileItem, SettingsMap, SubscriptionUserinfo } from '@shared/types';
import { applyParsers } from './parsers';

const LIST_FILE = 'list.yml';
const SETTINGS_FILE = 'cfw-settings.yaml';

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
    if (!k || !Number.isFinite(v)) continue;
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
  try {
    const parsed: unknown = YAML.parse(sanitizeYamlText(fs.readFileSync(filePath)));
    if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
      return parsed as SettingsMap;
    }
  } catch {
    // degrade gracefully
  }
  return {};
}

export function writeSettings(clashPath: string, patch: SettingsMap): SettingsMap {
  fs.mkdirSync(clashPath, { recursive: true });
  const current = readSettings(clashPath);
  const next = { ...current, ...patch };
  const filePath = path.join(clashPath, SETTINGS_FILE);
  const tmp = `${filePath}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, YAML.stringify(next), 'utf8');
  fs.renameSync(tmp, filePath);
  return next;
}

export function readCatalog(profilesDir: string): ProfileCatalog {
  const listPath = path.join(profilesDir, LIST_FILE);
  if (!fs.existsSync(listPath)) {
    return { files: [], index: -1 };
  }
  const parsed = YAML.parse(sanitizeYamlText(fs.readFileSync(listPath))) as {
    files?: unknown;
    index?: unknown;
  } | null;
  const rawFiles = Array.isArray(parsed?.files) ? (parsed.files as ProfileItem[]) : [];
  const validFiles = rawFiles.filter(
    (item) =>
      item &&
      typeof item.time === 'string' &&
      item.time.length > 0 &&
      fs.existsSync(path.join(profilesDir, item.time)),
  );
  const rawIndex = typeof parsed?.index === 'number' ? parsed.index : -1;
  const index = rawIndex >= 0 && rawIndex < validFiles.length ? rawIndex : -1;
  return { files: validFiles, index };
}

export function writeCatalog(
  profilesDir: string,
  catalog: ProfileCatalog,
  expectedDigest?: string,
): string {
  fs.mkdirSync(profilesDir, { recursive: true });
  const listPath = path.join(profilesDir, LIST_FILE);
  if (expectedDigest && fs.existsSync(listPath)) {
    const curDigest = catalogDigest(fs.readFileSync(listPath, 'utf8'));
    if (curDigest !== expectedDigest) {
      throw new Error('Catalog modified externally; reload and retry.');
    }
  }
  const next = YAML.stringify({
    files: catalog.files,
    index: catalog.index,
  });
  const tmp = `${listPath}.${process.pid}.tmp`;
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

function deriveNameFromHeaders(url: string, contentDisp: string | null): string {
  if (contentDisp) {
    const mUtf = /filename\*=UTF-8''([^;\r\n]+)/i.exec(contentDisp);
    if (mUtf?.[1]) {
      try {
        return decodeURIComponent(mUtf[1]).replace(/\.ya?ml$/i, '');
      } catch {
        // fallback below
      }
    }
    const mPlain = /filename="?([^";\r\n]+)"?/i.exec(contentDisp);
    if (mPlain?.[1]) return mPlain[1].replace(/\.ya?ml$/i, '');
  }
  try {
    const u = new URL(url);
    return path.basename(u.pathname).replace(/\.ya?ml$/i, '') || u.hostname;
  } catch {
    return 'Subscription';
  }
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
    const headers: Record<string, string> = {};
    for (const [k, v] of Object.entries(parsed as Record<string, unknown>)) {
      const key = k.trim();
      if (!key || v === null || v === undefined) continue;
      headers[key] = String(v);
    }
    return headers;
  } catch {
    return {};
  }
}

export async function downloadProfile(
  url: string,
  profilesDir: string,
  existingIndex?: number,
  parsersYaml?: string,
  profileHeadersYaml?: string,
): Promise<ProfileCatalog> {
  const customHeaders = parseProfileHeaders(profileHeadersYaml);
  const res = await fetch(url, {
    headers: { 'User-Agent': 'clash-verge/v2.0.0 Mihomo', ...customHeaders },
    signal: AbortSignal.timeout(25000),
  });
  if (!res.ok) {
    throw new Error(`HTTP ${res.status}`);
  }
  let body = sanitizeYamlText(await res.text());
  YAML.parse(body); // validate YAML syntax before applying parsers
  body = applyParsers(url, body, parsersYaml);

  fs.mkdirSync(profilesDir, { recursive: true });
  const catalog = readCatalog(profilesDir);
  const subInfo = parseSubscriptionUserinfo(res.headers.get('subscription-userinfo'));
  const name = deriveNameFromHeaders(url, res.headers.get('content-disposition'));

  if (existingIndex !== undefined && catalog.files[existingIndex]) {
    const target = catalog.files[existingIndex];
    fs.writeFileSync(path.join(profilesDir, target.time), body, 'utf8');
    if (subInfo) target.subInfo = subInfo;
  } else {
    const file = uniqueProfileFile(profilesDir);
    fs.writeFileSync(path.join(profilesDir, file), body, 'utf8');
    catalog.files.push({ time: file, name, url, subInfo });
    if (catalog.index < 0) catalog.index = catalog.files.length - 1;
  }
  writeCatalog(profilesDir, catalog);
  return catalog;
}

export function importLocalProfile(srcPath: string, profilesDir: string): ProfileCatalog {
  const body = sanitizeYamlText(fs.readFileSync(srcPath));
  YAML.parse(body);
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
  patch: { name?: string; url?: string; interval?: number; home?: string },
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
  writeCatalog(profilesDir, catalog);
  return catalog;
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
  const tmp = `${fp}.${process.pid}.tmp`;
  fs.writeFileSync(tmp, clean, 'utf8');
  fs.renameSync(tmp, fp);
}
