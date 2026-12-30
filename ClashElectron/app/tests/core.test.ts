import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it } from 'vitest';
import { sanitizeYamlText } from '../src/shared/yaml-sanitize';
import { parseScQueryOutput } from '../src/main/service';
import { buildZip, exportBackup, importBackup } from '../src/main/backup';
import { MihomoController, mergeYamlMixin } from '../src/main/mihomo';
import { buildDefaultPacScript } from '../src/main/pac';
import { applyParsers } from '../src/main/parsers';
import { formatProxyServer } from '../src/main/sysproxy';
import {
  deleteProfile,
  duplicateProfile,
  importLocalProfile,
  parseProfileHeaders,
  parseSubscriptionUserinfo,
  readCatalog,
  readProfileContent,
  reorderProfiles,
  updateProfileMeta,
  writeCatalog,
  writeProfileContent,
} from '../src/main/profiles';

describe('sanitizeYamlText', () => {
  it('strips UTF-8 BOM and C0/C1 control characters while keeping tab/LF/CR', () => {
    const raw = '\uFEFFname: test\x00\x07\x1f\tvalue\r\nline2\n';
    expect(sanitizeYamlText(raw)).toBe('name: test\tvalue\r\nline2\n');
  });
});

describe('parseScQueryOutput', () => {
  it('maps Windows SCM query states accurately', () => {
    const make = (code: number) =>
      `SERVICE_NAME: CFWMihomoClassic\r\n        TYPE : 10 WIN32_OWN_PROCESS\r\n        STATE : ${code} X`;
    expect(parseScQueryOutput(make(1))).toBe('stopped');
    expect(parseScQueryOutput(make(2))).toBe('start_pending');
    expect(parseScQueryOutput(make(3))).toBe('stop_pending');
    expect(parseScQueryOutput(make(4))).toBe('running');
    expect(parseScQueryOutput('')).toBe('not_installed');
  });
});

describe('parseSubscriptionUserinfo', () => {
  it('parses standard subscription-userinfo headers', () => {
    const res = parseSubscriptionUserinfo('upload=100; download=200; total=1000; expire=1800000000');
    expect(res).toEqual({ upload: 100, download: 200, total: 1000, expire: 1800000000 });
    expect(parseSubscriptionUserinfo(null)).toBeUndefined();
    expect(parseSubscriptionUserinfo('invalid')).toBeUndefined();
  });
});

describe('mergeYamlMixin', () => {
  it('merges shallow nested objects and overrides scalar keys', () => {
    const base = { 'mixed-port': 7890, dns: { enable: false, ipv6: false } };
    const merged = mergeYamlMixin(base, 'log-level: debug\ndns:\n  enable: true\n');
    expect(merged['mixed-port']).toBe(7890);
    expect(merged['log-level']).toBe('debug');
    expect(merged.dns).toEqual({ enable: true, ipv6: false });
  });
});

describe('backup export/import', () => {
  it('roundtrips settings and profiles with unified cfw-backup manifest', () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-backup-'));
    try {
      const profiles = path.join(root, 'profiles');
      fs.mkdirSync(profiles, { recursive: true });
      fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: dark\n');
      fs.writeFileSync(path.join(root, 'config.yaml'), 'mixed-port: 17890\n');
      fs.writeFileSync(path.join(profiles, '111.yml'), 'port: 17890\n');
      writeCatalog(profiles, { files: [{ time: '111.yml', name: 'Test' }], index: 0 });

      const archive = exportBackup(root, profiles);
      expect(path.basename(archive)).toMatch(/^cfw-backup-\d{8}-\d{6}\.zip$/);

      fs.rmSync(profiles, { recursive: true, force: true });
      fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: light\n');

      const res = importBackup(archive, root, profiles);
      expect(res.profiles).toBe(1);
      expect(fs.existsSync(path.join(profiles, '111.yml'))).toBe(true);
      const settings = fs.readFileSync(path.join(root, 'cfw-settings.yaml'), 'utf8');
      expect(settings).toMatch(/theme:\s*dark/);
      expect(settings).toMatch(/mixed-port:\s*17890/);
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });

  it('accepts cross-product manifests and rejects zip-slip entries', () => {
    for (const [app, source] of [
      ['clashmodern', ''],
      ['cfw-backup', 'clashmodern'],
      ['cfw-backup', 'clashnative'],
    ]) {
      const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-compat-'));
      try {
        const profiles = path.join(root, 'profiles');
        const manifest = source ? { app, source, format: 1, profiles: 1 } : { app, format: 1, profiles: 1 };
        const zipPath = path.join(root, 'compat.zip');
        fs.writeFileSync(
          zipPath,
          buildZip([
            { name: 'backup.json', data: JSON.stringify(manifest) },
            { name: 'settings.yaml', data: 'mixed-port: 17891\nunknown-future-key: 1\n' },
            { name: 'list.yml', data: 'files:\n  - time: 222.yml\n    name: Cross\nindex: 0\n' },
            { name: 'profiles/222.yml', data: 'port: 17891\n' },
            { name: 'profiles/../escape.yml', data: 'bad' },
          ]),
        );
        const res = importBackup(zipPath, root, profiles);
        expect(res.profiles).toBe(1);
        expect(fs.existsSync(path.join(profiles, '222.yml'))).toBe(true);
        expect(fs.existsSync(path.join(root, 'escape.yml'))).toBe(false);
        const settings = fs.readFileSync(path.join(root, 'cfw-settings.yaml'), 'utf8');
        expect(settings).toMatch(/mixed-port:\s*17891/);
        expect(settings).not.toMatch(/unknown-future-key/);
      } finally {
        fs.rmSync(root, { recursive: true, force: true });
      }
    }
  });
});

describe('profiles CRUD and optimistic write', () => {
  it('supports import, duplicate, read/write, delete, and digest conflict', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-cat-'));
    const src = path.join(dir, 'sample.yaml');
    try {
      fs.writeFileSync(src, 'mixed-port: 27892\n');
      const imported = importLocalProfile(src, dir);
      expect(imported.files.length).toBe(1);
      expect(imported.index).toBe(0);

      const duped = duplicateProfile(0, dir);
      expect(duped.files.length).toBe(2);

      const time = duped.files[0].time;
      writeProfileContent(time, 'mixed-port: 27893\n', dir);
      expect(readProfileContent(time, dir)).toContain('27893');

      const afterDel = deleteProfile(1, dir);
      expect(afterDel.files.length).toBe(1);

      const digest = writeCatalog(dir, {
        files: [
          { time, name: 'A' },
          { time: 'missing.yml', name: 'Missing' },
        ],
        index: 99,
      });
      const loaded = readCatalog(dir);
      expect(loaded.files.length).toBe(1);
      expect(loaded.index).toBe(-1);

      expect(() =>
        writeCatalog(dir, { files: [], index: -1 }, 'stale-digest'),
      ).toThrow(/modified externally/);
      expect(typeof digest).toBe('string');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('reorders profiles while tracking active index and updates metadata', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-order-'));
    try {
      fs.writeFileSync(path.join(dir, 'a.yml'), 'port: 1\n');
      fs.writeFileSync(path.join(dir, 'b.yml'), 'port: 2\n');
      fs.writeFileSync(path.join(dir, 'c.yml'), 'port: 3\n');
      writeCatalog(dir, {
        files: [
          { time: 'a.yml', name: 'A' },
          { time: 'b.yml', name: 'B' },
          { time: 'c.yml', name: 'C' },
        ],
        index: 1,
      });

      const reordered = reorderProfiles(dir, 0, 2);
      expect(reordered.files.map((f) => f.name)).toEqual(['B', 'C', 'A']);
      expect(reordered.files[reordered.index]?.name).toBe('B');

      const updated = updateProfileMeta(dir, 0, {
        name: 'B-renamed',
        url: 'https://example.com/b.yml',
        interval: 12,
        home: 'https://example.com',
      });
      expect(updated.files[0]).toMatchObject({
        name: 'B-renamed',
        url: 'https://example.com/b.yml',
        interval: 12,
        home: 'https://example.com',
      });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe('applyParsers', () => {
  it('prepends rules and merges mix-object when regex matches', () => {
    const sub = 'mixed-port: 7890\nrules:\n  - MATCH,DIRECT\n';
    const parsers = `
parsers:
  - reg: "^https://sub\\\\.example\\\\.com/"
    yaml:
      prepend-rules:
        - DOMAIN-SUFFIX,openai.com,PROXY
      mix-object:
        log-level: debug
`;
    const out = applyParsers('https://sub.example.com/cfg', sub, parsers);
    expect(out).toContain('DOMAIN-SUFFIX,openai.com,PROXY');
    expect(out).toContain('log-level: debug');
    expect(out.indexOf('openai.com')).toBeLessThan(out.indexOf('MATCH,DIRECT'));

    const untouched = applyParsers('https://other.example.com/cfg', sub, parsers);
    expect(untouched).toBe(sub);
  });
});

describe('buildDefaultPacScript', () => {
  it('generates valid FindProxyForURL with bypass rules and port', () => {
    const script = buildDefaultPacScript(27895, 'localhost;*.local;192.168.*');
    expect(script).toContain('function FindProxyForURL(url, host)');
    expect(script).toContain('PROXY 127.0.0.1:27895');
    expect(script).toContain('shExpMatch(host, "*.local")');
  });
});

describe('parseProfileHeaders', () => {
  it('parses valid YAML header maps and degrades gracefully on empty or invalid YAML', () => {
    expect(
      parseProfileHeaders('User-Agent: CustomUA/1.0\nX-Token: 12345\nX-Empty:\n'),
    ).toEqual({
      'User-Agent': 'CustomUA/1.0',
      'X-Token': '12345',
    });
    expect(parseProfileHeaders('')).toEqual({});
    expect(parseProfileHeaders('   \n  ')).toEqual({});
    expect(parseProfileHeaders(undefined)).toEqual({});
    expect(parseProfileHeaders('- list-item')).toEqual({});
    expect(parseProfileHeaders('just-a-string')).toEqual({});
    expect(parseProfileHeaders('bad: [unterminated')).toEqual({});
  });
});

describe('renderRuntimeConfig', () => {
  it('renders interface-name and merges staticHost YAML map into hosts', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-render-'));
    try {
      const profilePath = path.join(dir, 'profile.yml');
      fs.writeFileSync(
        profilePath,
        'mixed-port: 17890\nhosts:\n  existing.local: 1.2.3.4\n',
        'utf8',
      );
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const cfg = ctl.renderRuntimeConfig(profilePath, {
        interfaceName: '  eth0  ',
        staticHost: 'router.lan: 192.168.1.1\nexisting.local: 5.6.7.8\n',
      });
      expect(cfg['interface-name']).toBe('eth0');
      expect(cfg.hosts).toEqual({
        'existing.local': '5.6.7.8',
        'router.lan': '192.168.1.1',
      });

      const cfgInvalid = ctl.renderRuntimeConfig(profilePath, {
        interfaceName: '   ',
        staticHost: 'invalid: [yaml',
      });
      expect(cfgInvalid['interface-name']).toBeUndefined();
      expect(cfgInvalid.hosts).toEqual({ 'existing.local': '1.2.3.4' });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe('formatProxyServer', () => {
  it('formats plain or protocol-specific proxy server strings', () => {
    expect(formatProxyServer(7890, false)).toBe('127.0.0.1:7890');
    expect(formatProxyServer(7890)).toBe('127.0.0.1:7890');
    expect(formatProxyServer(7890, true)).toBe(
      'http=127.0.0.1:7890;https=127.0.0.1:7890;socks=127.0.0.1:7890',
    );
  });
});
