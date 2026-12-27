const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');
const YAML = require('yaml');

const MANIFEST_FILE = 'backup.json';
const SETTINGS_FILE = 'settings.yaml';
const CATALOG_FILE = 'list.yml';
const PROFILE_PREFIX = 'profiles/';
const ALLOWED_APPS = new Set([
  'cfw-backup',
  'clashmodern',
  'clashnative',
  'clashelectron',
]);

// Known CFW/Mihomo settings keys accepted when importing from other products.
const KNOWN_SETTINGS_KEYS = new Set([
  'mixed-port', 'port', 'socks-port', 'redir-port', 'tproxy-port',
  'allow-lan', 'bind-address', 'ipv6', 'log-level', 'mode',
  'unified-delay', 'tcp-concurrent', 'find-process-mode',
  'tun', 'dns', 'profile', 'sniffer', 'hosts', 'authentication',
  'theme', 'systemTheme', 'fontFamily', 'language', 'showNewVersionIcon',
  'hideAfterStartup', 'hideTrayIcon', 'randomMixedPort', 'autoLaunch',
  'bypass', 'bypassText', 'pac', 'staticHost', 'systemProxy',
  'mixin', 'mixinType', 'mixinJsText', 'parsers', 'profileActions',
  'childProcesses', 'enhancedTray', 'shortcut', 'lightweightMode',
  'breakConnections', 'connectionOrder', 'connectionReverse',
  'logPreloadLineCount', 'trayScript', 'customCSS',
]);

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let c = i;
    for (let j = 0; j < 8; j++) {
      c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    }
    table[i] = c >>> 0;
  }
  return table;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) {
    c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  }
  return (c ^ 0xffffffff) >>> 0;
}

function sanitizeYamlText(buf) {
  let s = Buffer.isBuffer(buf) ? buf.toString('utf8') : String(buf);
  if (s.charCodeAt(0) === 0xfeff) s = s.slice(1);
  // Drop C0/C1 control characters except tab, LF, CR.
  return s.replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]/g, '');
}

function buildZip(entries) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const {name, data} of entries) {
    const nameBuf = Buffer.from(name, 'utf8');
    const raw = Buffer.isBuffer(data) ? data : Buffer.from(data, 'utf8');
    const compressed = zlib.deflateRawSync(raw);
    const crc = crc32(raw);

    const local = Buffer.alloc(30);
    local.writeUInt32LE(0x04034b50, 0);
    local.writeUInt16LE(20, 4);
    local.writeUInt16LE(0x0800, 6); // UTF-8
    local.writeUInt16LE(8, 8); // DEFLATE
    local.writeUInt16LE(0, 10);
    local.writeUInt16LE(0, 12);
    local.writeUInt32LE(crc, 14);
    local.writeUInt32LE(compressed.length, 18);
    local.writeUInt32LE(raw.length, 22);
    local.writeUInt16LE(nameBuf.length, 26);
    local.writeUInt16LE(0, 28);
    localParts.push(local, nameBuf, compressed);

    const central = Buffer.alloc(46);
    central.writeUInt32LE(0x02014b50, 0);
    central.writeUInt16LE(20, 4);
    central.writeUInt16LE(20, 6);
    central.writeUInt16LE(0x0800, 8); // UTF-8
    central.writeUInt16LE(8, 10); // DEFLATE
    central.writeUInt16LE(0, 12);
    central.writeUInt16LE(0, 14);
    central.writeUInt32LE(crc, 16);
    central.writeUInt32LE(compressed.length, 20);
    central.writeUInt32LE(raw.length, 24);
    central.writeUInt16LE(nameBuf.length, 28);
    central.writeUInt16LE(0, 30);
    central.writeUInt16LE(0, 32);
    central.writeUInt16LE(0, 34);
    central.writeUInt16LE(0, 36);
    central.writeUInt32LE(0, 38);
    central.writeUInt32LE(offset, 42);
    centralParts.push(central, nameBuf);

    offset += local.length + nameBuf.length + compressed.length;
  }

  const centralBuf = Buffer.concat(centralParts);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(0, 4);
  end.writeUInt16LE(0, 6);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(centralBuf.length, 12);
  end.writeUInt32LE(offset, 16);
  end.writeUInt16LE(0, 20);

  return Buffer.concat([...localParts, centralBuf, end]);
}

function readZip(buf) {
  let eocd = -1;
  const minPos = Math.max(0, buf.length - 65557);
  for (let i = buf.length - 22; i >= minPos; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd === -1) throw Error('Invalid ZIP archive.');

  const totalEntries = buf.readUInt16LE(eocd + 10);
  const cdOffset = buf.readUInt32LE(eocd + 16);
  const entries = new Map();
  let pos = cdOffset;

  for (let i = 0; i < totalEntries; i++) {
    if (buf.readUInt32LE(pos) !== 0x02014b50) throw Error('Corrupt ZIP central directory.');
    const method = buf.readUInt16LE(pos + 10);
    const compSize = buf.readUInt32LE(pos + 20);
    const nameLen = buf.readUInt16LE(pos + 28);
    const extraLen = buf.readUInt16LE(pos + 30);
    const commentLen = buf.readUInt16LE(pos + 32);
    const localOffset = buf.readUInt32LE(pos + 42);
    const name = buf.subarray(pos + 46, pos + 46 + nameLen).toString('utf8');
    pos += 46 + nameLen + extraLen + commentLen;

    // Reject absolute paths and path traversal (zip-slip).
    if (name.startsWith('/') || name.startsWith('\\') || name.includes('..')) {
      continue;
    }
    if (buf.readUInt32LE(localOffset) !== 0x04034b50) throw Error('Corrupt ZIP local header.');
    const lNameLen = buf.readUInt16LE(localOffset + 26);
    const lExtraLen = buf.readUInt16LE(localOffset + 28);
    const dataStart = localOffset + 30 + lNameLen + lExtraLen;
    const rawSlice = buf.subarray(dataStart, dataStart + compSize);

    let data;
    if (method === 0) {
      data = Buffer.from(rawSlice);
    } else if (method === 8) {
      data = zlib.inflateRawSync(rawSlice);
    } else {
      throw Error(`Unsupported ZIP compression method: ${method}`);
    }
    entries.set(name, data);
  }
  return entries;
}

function readYamlSafe(filePath) {
  if (!fs.existsSync(filePath)) return {};
  const parsed = YAML.parse(sanitizeYamlText(fs.readFileSync(filePath)));
  return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {};
}

function timestamp() {
  const d = new Date();
  const pad = n => String(n).padStart(2, '0');
  return `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
}

function exportBackup(clashPath, profilesPath) {
  const backupsDir = path.join(clashPath, 'backups');
  fs.mkdirSync(backupsDir, {recursive: true});
  const pDir = profilesPath || path.join(clashPath, 'profiles');

  const cfwSettings = readYamlSafe(path.join(clashPath, 'cfw-settings.yaml'));
  const coreCfg = readYamlSafe(path.join(clashPath, 'config.yaml'));
  const mergedSettings = Object.assign({}, cfwSettings);
  for (const key of ['mixed-port', 'port', 'socks-port', 'allow-lan', 'ipv6', 'log-level', 'mode']) {
    if (coreCfg[key] !== undefined && mergedSettings[key] === undefined) {
      mergedSettings[key] = coreCfg[key];
    }
  }

  const catalog = readYamlSafe(path.join(pDir, CATALOG_FILE));
  const files = Array.isArray(catalog.files) ? catalog.files : [];
  const entries = [
    {
      name: MANIFEST_FILE,
      data: JSON.stringify({
        app: 'cfw-backup',
        source: 'clashelectron',
        format: 1,
        created: new Date().toISOString(),
        profiles: files.length,
      }),
    },
    {name: SETTINGS_FILE, data: YAML.stringify(mergedSettings)},
    {name: CATALOG_FILE, data: YAML.stringify({files, index: typeof catalog.index === 'number' ? catalog.index : -1})},
  ];

  for (const item of files) {
    if (!item || typeof item.time !== 'string' || !item.time) continue;
    const fp = path.join(pDir, item.time);
    if (fs.existsSync(fp) && fs.statSync(fp).isFile()) {
      entries.push({name: PROFILE_PREFIX + item.time, data: fs.readFileSync(fp)});
    }
  }

  const outPath = path.join(backupsDir, `cfw-backup-${timestamp()}.zip`);
  fs.writeFileSync(outPath, buildZip(entries));
  return outPath;
}

function importBackup(archivePath, clashPath, profilesPath) {
  const buf = fs.readFileSync(archivePath);
  const entries = readZip(buf);

  const manifestBuf = entries.get(MANIFEST_FILE);
  if (!manifestBuf) throw Error('Not a valid CFW backup (missing backup.json).');
  let manifest;
  try {
    manifest = JSON.parse(manifestBuf.toString('utf8'));
  } catch {
    throw Error('Not a valid CFW backup (invalid backup.json).');
  }
  if (!manifest || manifest.format !== 1 || !ALLOWED_APPS.has(manifest.app)) {
    throw Error('Not a supported CFW backup.');
  }

  const settingsBuf = entries.get(SETTINGS_FILE);
  const catalogBuf = entries.get(CATALOG_FILE);
  if (!settingsBuf) throw Error('Backup missing settings.yaml.');
  if (!catalogBuf) throw Error('Backup missing list.yml.');

  const newSettings = YAML.parse(sanitizeYamlText(settingsBuf));
  if (!newSettings || typeof newSettings !== 'object' || Array.isArray(newSettings)) {
    throw Error('Invalid settings.yaml in backup.');
  }
  const newCatalog = YAML.parse(sanitizeYamlText(catalogBuf));
  if (!newCatalog || typeof newCatalog !== 'object' || !Array.isArray(newCatalog.files)) {
    throw Error('Invalid list.yml in backup.');
  }

  const pDir = profilesPath || path.join(clashPath, 'profiles');
  fs.mkdirSync(pDir, {recursive: true});
  const oldCatalog = readYamlSafe(path.join(pDir, CATALOG_FILE));
  if (Array.isArray(oldCatalog.files)) {
    for (const item of oldCatalog.files) {
      if (!item || typeof item.time !== 'string') continue;
      const oldFile = path.join(pDir, item.time);
      if (fs.existsSync(oldFile) && fs.statSync(oldFile).isFile()) {
        fs.unlinkSync(oldFile);
      }
    }
  }

  let restored = 0;
  for (const [name, data] of entries.entries()) {
    if (!name.startsWith(PROFILE_PREFIX)) continue;
    const rel = name.slice(PROFILE_PREFIX.length);
    if (!rel || rel.includes('/') || rel.includes('\\')) continue;
    fs.writeFileSync(path.join(pDir, rel), data);
    restored++;
  }
  fs.writeFileSync(path.join(pDir, CATALOG_FILE), sanitizeYamlText(catalogBuf), 'utf8');

  const currentSettings = readYamlSafe(path.join(clashPath, 'cfw-settings.yaml'));
  for (const [k, v] of Object.entries(newSettings)) {
    if (KNOWN_SETTINGS_KEYS.has(k)) currentSettings[k] = v;
  }
  fs.writeFileSync(path.join(clashPath, 'cfw-settings.yaml'), YAML.stringify(currentSettings), 'utf8');

  return {profiles: newCatalog.files.length, files: restored};
}

module.exports = {exportBackup, importBackup, buildZip, readZip};
