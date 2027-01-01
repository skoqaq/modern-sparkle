import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import YAML from 'yaml';
import { sanitizeYamlText } from '@shared/yaml-sanitize';
import type { BackupExportOptions, BackupImportOptions } from '@shared/ipc';
import type { BackupManifest } from '@shared/types';
import {
  decryptAgeIdentity,
  decryptAgePassphrase,
  encryptAgePassphrase,
  encryptAgeRecipient,
  isAgeEncrypted,
} from './age-crypto';

const MANIFEST_FILE = 'backup.json';
const SETTINGS_FILE = 'settings.yaml';
const CATALOG_FILE = 'list.yml';
const PROFILE_PREFIX = 'profiles/';

const ALLOWED_APPS = new Set<string>([
  'cfw-backup',
  'clashmodern',
  'clashnative',
  'clashelectron',
]);

const KNOWN_SETTINGS_KEYS = new Set<string>([
  'mixed-port', 'port', 'socks-port', 'redir-port', 'tproxy-port',
  'allow-lan', 'bind-address', 'ipv6', 'log-level', 'mode',
  'unified-delay', 'tcp-concurrent', 'find-process-mode',
  'tun', 'tunEnable', 'dns', 'profile', 'sniffer', 'hosts', 'authentication',
  'theme', 'systemTheme', 'fontFamily', 'language', 'showNewVersionIcon',
  'hideAfterStartup', 'hideTrayIcon', 'randomMixedPort', 'randomPort',
  'randomControllerPort', 'autoLaunch', 'closeToTray', 'silentStart',
  'bypass', 'bypassText', 'pac', 'pacScript', 'staticHost', 'systemProxy',
  'proxyType', 'specifyProtocol', 'interfaceName', 'systemProxyCommand',
  'mixin', 'mixinType', 'mixinJs', 'mixinJsText', 'mixinEnable',
  'parsers', 'profileParsersText', 'headersText', 'unsafeURLsText',
  'profileActions', 'enhancedTray', 'shortcut', 'hotkeys', 'lightweightMode',
  'breakConnections', 'breakConnectionsMode', 'breakOnProfileChange',
  'breakOnModeChange', 'connectionOrder', 'connectionReverse',
  'logPreloadLineCount', 'logPreloadLines', 'trayScript', 'trayScriptPath',
  'trayScriptInterval', 'trayText', 'trayOrders', 'trayColorForeground',
  'trayColorTransparent', 'trayProxyGroupsStyle', 'trayProxiesStyle',
  'customCSS', 'customFont', 'editorFontSize',
  'useModeIcons', 'iconDefault', 'iconSystemProxy',
]);

const BLOCKED_IMPORT_KEYS = new Set<string>(['childProcesses', 'childProcessText']);

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let j = 0; j < 8; j++) {
      c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    }
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf: Buffer): number {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

export interface ZipEntry {
  name: string;
  data: Buffer | string;
  unixMode?: number;
}

export function buildZip(entries: ZipEntry[]): Buffer {
  const localParts: Buffer[] = [];
  const centralParts: Buffer[] = [];
  let offset = 0;

  for (const entry of entries) {
    const nameBuf = Buffer.from(entry.name, 'utf8');
    const raw = Buffer.isBuffer(entry.data)
      ? entry.data
      : Buffer.from(entry.data, 'utf8');
    const compressed = zlib.deflateRawSync(raw);
    const crc = crc32(raw);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6);
    local.writeUInt16LE(8, 8);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(raw.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    localParts.push(local, nameBuf, compressed);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    if (typeof entry.unixMode === 'number') {
      central.writeUInt16LE(0x0314, 4);
      central.writeUInt32LE(((entry.unixMode & 0xffff) << 16) >>> 0, 38);
    } else {
      central.writeUInt16LE(20, 4);
    }
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0x0800, 8);
    central.writeUInt16LE(8, 10);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(compressed.length, 20);
    central.writeUInt32LE(raw.length, 24);
    central.writeUInt16LE(nameBuf.length, 28);
    central.writeUInt32LE(offset, 42);
    centralParts.push(central, nameBuf);

    offset += local.length + nameBuf.length + compressed.length;
  }

  const centralBuf = Buffer.concat(centralParts);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(centralBuf.length, 12);
  end.writeUInt32LE(offset, 16);

  return Buffer.concat([...localParts, centralBuf, end]);
}

const MAX_ZIP_ENTRIES = 4096;
const MAX_ZIP_ENTRY_BYTES = 64 * 1024 * 1024;
const MAX_ZIP_TOTAL_BYTES = 128 * 1024 * 1024;

export function readZip(buf: Buffer): Map<string, Buffer> {
  let eocd = -1;
  const minPos = Math.max(0, buf.length - 65557);
  for (let i = buf.length - 22; i >= minPos; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd === -1) throw new Error('Invalid ZIP archive.');

  const totalEntries = buf.readUInt16LE(eocd + 10);
  if (totalEntries > MAX_ZIP_ENTRIES) {
    throw new Error('ZIP archive has too many entries.');
  }
  const cdOffset = buf.readUInt32LE(eocd + 16);
  if (cdOffset > eocd) {
    throw new Error('Corrupt ZIP central directory offset.');
  }
  const entries = new Map<string, Buffer>();
  let pos = cdOffset;
  let totalDeclared = 0;
  let totalUncompressed = 0;

  for (let i = 0; i < totalEntries; i++) {
    if (pos + 46 > buf.length || buf.readUInt32LE(pos) !== 0x02014b50) {
      throw new Error('Corrupt ZIP central directory.');
    }
    const method = buf.readUInt16LE(pos + 10);
    const compSize = buf.readUInt32LE(pos + 20);
    const declaredSize = buf.readUInt32LE(pos + 24);
    const nameLen = buf.readUInt16LE(pos + 28);
    const extraLen = buf.readUInt16LE(pos + 30);
    const commentLen = buf.readUInt16LE(pos + 32);
    const extAttr = buf.readUInt32LE(pos + 38);
    const localOffset = buf.readUInt32LE(pos + 42);
    if (pos + 46 + nameLen + extraLen + commentLen > buf.length) {
      throw new Error('Corrupt ZIP central directory entry.');
    }
    const name = buf.subarray(pos + 46, pos + 46 + nameLen).toString('utf8');
    pos += 46 + nameLen + extraLen + commentLen;

    const unixMode = (extAttr >>> 16) & 0xffff;
    if ((unixMode & 0o170000) === 0o120000) {
      throw new Error('ZIP archive contains a symlink.');
    }
    if (name.startsWith('/') || name.startsWith('\\') || name.includes('..')) {
      continue;
    }
    if (declaredSize > MAX_ZIP_ENTRY_BYTES) {
      throw new Error('ZIP entry exceeds maximum allowed size.');
    }
    totalDeclared += declaredSize;
    if (totalDeclared > MAX_ZIP_TOTAL_BYTES) {
      throw new Error('ZIP archive exceeds maximum total size.');
    }
    if (localOffset + 30 > buf.length || buf.readUInt32LE(localOffset) !== 0x04034b50) {
      throw new Error('Corrupt ZIP local header.');
    }
    const lNameLen = buf.readUInt16LE(localOffset + 26);
    const lExtraLen = buf.readUInt16LE(localOffset + 28);
    const dataStart = localOffset + 30 + lNameLen + lExtraLen;
    if (dataStart + compSize > buf.length) {
      throw new Error('Corrupt ZIP entry payload.');
    }
    const rawSlice = buf.subarray(dataStart, dataStart + compSize);

    const data =
      method === 0
        ? Buffer.from(rawSlice)
        : method === 8
          ? zlib.inflateRawSync(rawSlice, { maxOutputLength: MAX_ZIP_ENTRY_BYTES })
          : (() => {
              throw new Error(`Unsupported ZIP method: ${method}`);
            })();
    if (data.length > MAX_ZIP_ENTRY_BYTES) {
      throw new Error('ZIP entry exceeds maximum allowed size.');
    }
    totalUncompressed += data.length;
    if (totalUncompressed > MAX_ZIP_TOTAL_BYTES) {
      throw new Error('ZIP archive exceeds maximum total size.');
    }
    entries.set(name, data);
  }
  return entries;
}

function isSafeProfileName(name: string): boolean {
  return Boolean(
    name &&
      !name.includes('/') &&
      !name.includes('\\') &&
      !name.includes('..') &&
      path.basename(name) === name,
  );
}

function isReservedProfileName(name: string): boolean {
  const lower = name.toLowerCase();
  return (
    lower === 'list.yml' ||
    lower.endsWith('.base') ||
    lower.endsWith('.change') ||
    lower.endsWith('.base.yml') ||
    lower.endsWith('.change.yml')
  );
}

function readYamlObject(filePath: string): Record<string, unknown> {
  if (!fs.existsSync(filePath)) return {};
  const parsed: unknown = YAML.parse(sanitizeYamlText(fs.readFileSync(filePath)));
  if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
    return parsed as Record<string, unknown>;
  }
  return {};
}

function stampNow(): string {
  const d = new Date();
  const p = (n: number) => String(n).padStart(2, '0');
  return `${d.getFullYear()}${p(d.getMonth() + 1)}${p(d.getDate())}-${p(d.getHours())}${p(d.getMinutes())}${p(d.getSeconds())}`;
}

function writeFileAtomic(filePath: string, data: Buffer | string): void {
  const tmpPath = `${filePath}.${crypto.randomBytes(6).toString('hex')}.tmp`;
  try {
    if (typeof data === 'string') {
      fs.writeFileSync(tmpPath, data, 'utf8');
    } else {
      fs.writeFileSync(tmpPath, data);
    }
    fs.renameSync(tmpPath, filePath);
  } catch (err) {
    try {
      fs.rmSync(tmpPath, { force: true });
    } catch {
      // best-effort cleanup
    }
    throw err;
  }
}

export async function exportBackup(
  clashPath: string,
  profilesPath?: string,
  passphraseOrOptions?: string | BackupExportOptions,
): Promise<string> {
  const opts: BackupExportOptions =
    typeof passphraseOrOptions === 'string'
      ? { passphrase: passphraseOrOptions }
      : (passphraseOrOptions ?? {});
  const passphrase = typeof opts.passphrase === 'string' ? opts.passphrase : '';
  const recipient = typeof opts.recipient === 'string' ? opts.recipient.trim() : '';
  if (passphrase.length > 0 && recipient.length > 0) {
    throw new Error('Specify either passphrase or recipient for backup encryption, not both.');
  }

  const backupsDir = path.join(clashPath, 'backups');
  fs.mkdirSync(backupsDir, { recursive: true });
  const pDir = profilesPath || path.join(clashPath, 'profiles');

  const settings = { ...readYamlObject(path.join(clashPath, 'cfw-settings.yaml')) };
  const coreCfg = readYamlObject(path.join(clashPath, 'config.yaml'));
  for (const key of ['mixed-port', 'port', 'socks-port', 'allow-lan', 'ipv6', 'log-level', 'mode']) {
    if (coreCfg[key] !== undefined && settings[key] === undefined) {
      settings[key] = coreCfg[key];
    }
  }

  const catalog = readYamlObject(path.join(pDir, CATALOG_FILE));
  const files = (
    Array.isArray(catalog.files) ? (catalog.files as Array<{ time?: string }>) : []
  ).filter(
    (item) =>
      typeof item?.time === 'string' &&
      isSafeProfileName(item.time) &&
      !isReservedProfileName(item.time),
  );
  const manifest: BackupManifest = {
    app: 'cfw-backup',
    source: 'clashelectron',
    format: 1,
    created: new Date().toISOString(),
    profiles: files.length,
  };

  const entries: ZipEntry[] = [
    { name: MANIFEST_FILE, data: JSON.stringify(manifest) },
    { name: SETTINGS_FILE, data: YAML.stringify(settings) },
    {
      name: CATALOG_FILE,
      data: YAML.stringify({
        files,
        index: typeof catalog.index === 'number' ? catalog.index : -1,
      }),
    },
  ];

  for (const item of files) {
    if (!item?.time || !isSafeProfileName(item.time)) continue;
    const fp = path.join(pDir, item.time);
    if (fs.existsSync(fp) && fs.statSync(fp).isFile()) {
      entries.push({ name: PROFILE_PREFIX + item.time, data: fs.readFileSync(fp) });
    }
  }

  const zipBuf = buildZip(entries);
  const useEncryption = passphrase.length > 0 || recipient.length > 0;
  const payload =
    recipient.length > 0
      ? await encryptAgeRecipient(zipBuf, recipient)
      : passphrase.length > 0
        ? await encryptAgePassphrase(zipBuf, passphrase)
        : zipBuf;
  const ext = useEncryption ? '.zip.age' : '.zip';
  const outPath = path.join(backupsDir, `cfw-backup-${stampNow()}${ext}`);
  writeFileAtomic(outPath, payload);
  return outPath;
}

export async function importBackup(
  archivePath: string,
  clashPath: string,
  profilesPath?: string,
  passphraseOrOptions?: string | BackupImportOptions,
): Promise<{ profiles: number; files: number }> {
  const opts: BackupImportOptions =
    typeof passphraseOrOptions === 'string'
      ? { passphrase: passphraseOrOptions }
      : (passphraseOrOptions ?? {});
  const passphrase = typeof opts.passphrase === 'string' ? opts.passphrase : '';
  const identity = typeof opts.identity === 'string' ? opts.identity.trim() : '';

  const raw = fs.readFileSync(archivePath);
  let zipBuf: Buffer;
  if (isAgeEncrypted(raw)) {
    if (identity.length > 0) {
      zipBuf = await decryptAgeIdentity(raw, identity);
    } else if (passphrase.length > 0) {
      zipBuf = await decryptAgePassphrase(raw, passphrase);
    } else {
      throw new Error('Backup is encrypted; a passphrase or identity is required.');
    }
  } else {
    zipBuf = raw;
  }
  const entries = readZip(zipBuf);
  const manifestBuf = entries.get(MANIFEST_FILE);
  if (!manifestBuf) throw new Error('Not a valid CFW backup (missing backup.json).');
  const manifest = JSON.parse(manifestBuf.toString('utf8')) as Partial<BackupManifest>;
  if (!manifest || manifest.format !== 1 || !manifest.app || !ALLOWED_APPS.has(manifest.app)) {
    throw new Error('Not a supported CFW backup.');
  }

  const settingsBuf = entries.get(SETTINGS_FILE);
  const catalogBuf = entries.get(CATALOG_FILE);
  if (!settingsBuf) throw new Error('Backup missing settings.yaml.');
  if (!catalogBuf) throw new Error('Backup missing list.yml.');

  const newSettings = YAML.parse(sanitizeYamlText(settingsBuf)) as unknown;
  if (!newSettings || typeof newSettings !== 'object' || Array.isArray(newSettings)) {
    throw new Error('Invalid settings.yaml in backup.');
  }
  const newCatalog = YAML.parse(sanitizeYamlText(catalogBuf)) as { files?: unknown };
  if (!newCatalog || typeof newCatalog !== 'object' || !Array.isArray(newCatalog.files)) {
    throw new Error('Invalid list.yml in backup.');
  }
  for (const item of newCatalog.files) {
    const time =
      item && typeof item === 'object' && 'time' in item
        ? (item as { time?: unknown }).time
        : undefined;
    if (typeof time !== 'string' || !isSafeProfileName(time) || isReservedProfileName(time)) {
      throw new Error('Invalid profile filename in backup catalog.');
    }
  }

  const pDir = profilesPath || path.join(clashPath, 'profiles');
  fs.mkdirSync(pDir, { recursive: true });
  const oldCatalog = readYamlObject(path.join(pDir, CATALOG_FILE));
  const oldFileNames = new Set<string>();
  if (Array.isArray(oldCatalog.files)) {
    for (const item of oldCatalog.files as Array<{ time?: string }>) {
      if (item?.time) oldFileNames.add(item.time);
    }
  }

  const currentSettings = readYamlObject(path.join(clashPath, 'cfw-settings.yaml'));
  for (const [k, v] of Object.entries(newSettings as Record<string, unknown>)) {
    if (KNOWN_SETTINGS_KEYS.has(k) && !BLOCKED_IMPORT_KEYS.has(k)) currentSettings[k] = v;
  }

  // Keep a rollback snapshot of every file we touch so a mid-way failure
  // restores the previous state cleanly.
  const rollback: Array<{ filePath: string; prev: Buffer | null }> = [];
  const snapshotAndWrite = (filePath: string, data: Buffer | string) => {
    const prev = fs.existsSync(filePath) && fs.statSync(filePath).isFile()
      ? fs.readFileSync(filePath)
      : null;
    writeFileAtomic(filePath, data);
    rollback.push({ filePath, prev });
  };

  let restored = 0;
  const catalogFileNames = new Set<string>();
  for (const item of newCatalog.files) {
    const time =
      item && typeof item === 'object' && 'time' in item
        ? (item as { time?: unknown }).time
        : undefined;
    if (typeof time === 'string' && isSafeProfileName(time)) {
      catalogFileNames.add(time);
    }
  }
  try {
    for (const [name, data] of entries.entries()) {
      if (!name.startsWith(PROFILE_PREFIX)) continue;
      const rel = name.slice(PROFILE_PREFIX.length);
      if (!isSafeProfileName(rel)) continue;
      if (isReservedProfileName(rel)) {
        throw new Error(`Invalid profile entry ${name} in backup.`);
      }
      snapshotAndWrite(path.join(pDir, rel), data);
      restored++;
    }
    snapshotAndWrite(path.join(pDir, CATALOG_FILE), sanitizeYamlText(catalogBuf));
    snapshotAndWrite(path.join(clashPath, 'cfw-settings.yaml'), YAML.stringify(currentSettings));
  } catch (err) {
    for (let i = rollback.length - 1; i >= 0; i--) {
      const { filePath, prev } = rollback[i];
      try {
        if (prev !== null) {
          writeFileAtomic(filePath, prev);
        } else {
          fs.rmSync(filePath, { force: true });
        }
      } catch {
        // best-effort rollback
      }
    }
    throw err;
  }

  for (const oldName of oldFileNames) {
    if (catalogFileNames.has(oldName) || !isSafeProfileName(oldName)) continue;
    const oldFile = path.join(pDir, oldName);
    if (fs.existsSync(oldFile) && fs.statSync(oldFile).isFile()) {
      fs.unlinkSync(oldFile);
    }
  }

  return { profiles: newCatalog.files.length, files: restored };
}
