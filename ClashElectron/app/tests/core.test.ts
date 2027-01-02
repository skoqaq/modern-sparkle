import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import { sanitizeYamlText } from '../src/shared/yaml-sanitize';
import {
  formatServiceCommandError,
  isServiceMissingError,
  parseScQueryOutput,
} from '../src/main/service';
import { buildZip, exportBackup, importBackup, readZip } from '../src/main/backup';
import {
  MihomoController,
  applyJsMixin,
  assertAllowedMihomoIpc,
  findFreePort,
  isLoopbackHostName,
  mergeYamlMixin,
  mihomoTimeoutLabel,
  parseControllerAddress,
  resolveActiveInterfaceName,
} from '../src/main/mihomo';
import { buildDefaultPacScript } from '../src/main/pac';
import { CronSchedule } from '../src/main/profile-cron';
import { applyParsers } from '../src/main/parsers';
import { formatProxyServer } from '../src/main/sysproxy';
import { canEnableTun } from '../src/main/tun-gate';
import {
  CFW_TRAY_TOOLTIP,
  TRAY_DOUBLE_CLICK,
  TRAY_LEFT_CLICK,
  resolveTrayIconPath,
} from '../src/main/tray-icon';
import { translate } from '../src/shared/i18n';
import {
  clampInterval,
  deleteProfile,
  deriveNameFromHeaders,
  duplicateProfile,
  importLocalProfile,
  assertSafeSubscriptionUrl,
  isBlockedPrivateHost,
  parseProfileHeaders,
  parseSubscriptionUserinfo,
  CorruptSettingsError,
  readCatalog,
  readCatalogWithDigest,
  readProfileContent,
  readSettings,
  writeSettings,
  reorderProfiles,
  saveProfileSelected,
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

describe('isServiceMissingError', () => {
  it('treats only sc exit 1060 as not installed', () => {
    expect(isServiceMissingError({ code: 1060 })).toBe(true);
    expect(isServiceMissingError({ status: 1060 })).toBe(true);
    expect(isServiceMissingError({ code: 1053, message: 'timed out' })).toBe(false);
    expect(isServiceMissingError(new Error('sc.exe query timed out'))).toBe(false);
  });
});

describe('mihomoTimeoutLabel', () => {
  it('names delay routes separately from controller timeouts', () => {
    expect(mihomoTimeoutLabel('/proxies/a/delay?timeout=5000')).toBe('delay timeout');
    expect(mihomoTimeoutLabel('/version')).toBe('controller timeout');
  });
});

describe('formatServiceCommandError', () => {
  it('includes sc action, service name, exit status and stderr', () => {
    const err = Object.assign(new Error('Command failed: sc.exe start CFWMihomoMIUIX'), {
      status: 1053,
      stdout: '',
      stderr: '[SC] StartService FAILED 1053:\r\nThe service did not respond to the start or control request in a timely fashion.\r\n',
    });
    expect(formatServiceCommandError('start', 'CFWMihomoMIUIX', err)).toBe(
      'sc.exe start CFWMihomoMIUIX failed (1053): [SC] StartService FAILED 1053: The service did not respond to the start or control request in a timely fashion.',
    );
  });

  it('falls back to the original message when sc output is empty', () => {
    expect(
      formatServiceCommandError('stop', 'CFWMihomoClassic', new Error('spawn sc.exe ENOENT')),
    ).toBe('sc.exe stop CFWMihomoClassic failed: spawn sc.exe ENOENT');
  });
});

describe('parseSubscriptionUserinfo', () => {
  it('parses standard subscription-userinfo headers', () => {
    const res = parseSubscriptionUserinfo('upload=100; download=200; total=1000; expire=1800000000');
    expect(res).toEqual({ upload: 100, download: 200, total: 1000, expire: 1800000000 });
    expect(parseSubscriptionUserinfo(null)).toBeUndefined();
    expect(parseSubscriptionUserinfo('invalid')).toBeUndefined();
    expect(parseSubscriptionUserinfo('upload=-1')).toBeUndefined();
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
  it('roundtrips settings and profiles with unified cfw-backup manifest', async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-backup-'));
    try {
      const profiles = path.join(root, 'profiles');
      fs.mkdirSync(profiles, { recursive: true });
      fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: dark\n');
      fs.writeFileSync(path.join(root, 'config.yaml'), 'mixed-port: 17890\n');
      fs.writeFileSync(path.join(profiles, '111.yml'), 'port: 17890\n');
      writeCatalog(profiles, { files: [{ time: '111.yml', name: 'Test' }], index: 0 });

      const archive = await exportBackup(root, profiles);
      expect(path.basename(archive)).toMatch(/^cfw-backup-\d{8}-\d{6}\.zip$/);

      fs.rmSync(profiles, { recursive: true, force: true });
      fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: light\n');

      const res = await importBackup(archive, root, profiles);
      expect(res.profiles).toBe(1);
      expect(fs.existsSync(path.join(profiles, '111.yml'))).toBe(true);
      const settings = fs.readFileSync(path.join(root, 'cfw-settings.yaml'), 'utf8');
      expect(settings).toMatch(/theme:\s*dark/);
      expect(settings).toMatch(/mixed-port:\s*17890/);
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });

  it('accepts cross-product manifests and rejects zip-slip entries', async () => {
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
        const res = await importBackup(zipPath, root, profiles);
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

describe('MihomoController.renderRuntimeConfig TUN persistence', () => {
  it('writes tun and dns enable into config.yaml when tunEnable is true', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-tun-'));
    try {
      const profile = path.join(dir, 'p.yml');
      fs.writeFileSync(profile, 'mixed-port: 7890\nproxies: []\n', 'utf8');
      const fakeSvc = { queryState: async () => 'not_installed' } as never;
      const ctl = new MihomoController(dir, 'mihomo.exe', fakeSvc);
      const enabled = ctl.renderRuntimeConfig(profile, {
        tunEnable: true,
        tun: { stack: 'gvisor', 'auto-route': true, 'auto-detect-interface': true },
        dns: {
          nameserver: ['223.5.5.5'],
          fallback: ['https://1.1.1.1/dns-query'],
          'fake-ip-filter': ['*.local'],
        },
      });
      expect(enabled.tun).toMatchObject({
        enable: true,
        stack: 'gvisor',
        'auto-route': true,
        'auto-detect-interface': true,
      });
      expect(enabled.dns).toMatchObject({
        enable: true,
        nameserver: ['223.5.5.5'],
        fallback: ['https://1.1.1.1/dns-query'],
        'fake-ip-filter': ['*.local'],
      });

      const disabled = ctl.renderRuntimeConfig(profile, { tunEnable: false });
      expect(disabled.tun).toBeUndefined();

      fs.writeFileSync(profile, 'mixed-port: 7890\ntun:\n  enable: true\n', 'utf8');
      const disabledExplicit = ctl.renderRuntimeConfig(profile, { tunEnable: false });
      expect((disabledExplicit.tun as Record<string, unknown>).enable).toBe(false);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('adds a usable dns block in system-proxy mode when the profile has none', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-dns-'));
    try {
      const profile = path.join(dir, 'p.yml');
      fs.writeFileSync(profile, 'mixed-port: 7890\nproxies: []\n', 'utf8');
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const cfg = ctl.renderRuntimeConfig(profile, { interfaceName: 'WLAN' });
      expect(cfg.dns).toMatchObject({ enable: true });
      expect(Array.isArray((cfg.dns as Record<string, unknown>).nameserver)).toBe(true);
      expect((cfg.dns as Record<string, unknown>)['proxy-server-nameserver']).toBeDefined();

      // A profile that already ships its own dns section keeps its nameserver
      // while gaining bootstrap resolvers when missing.
      fs.writeFileSync(
        profile,
        'mixed-port: 7890\ndns:\n  enable: true\n  nameserver:\n    - 1.1.1.1\n',
        'utf8',
      );
      const kept = ctl.renderRuntimeConfig(profile, { interfaceName: 'WLAN' });
      expect((kept.dns as Record<string, unknown>).nameserver).toEqual(['1.1.1.1']);
      expect((kept.dns as Record<string, unknown>)['proxy-server-nameserver']).toEqual([
        '223.5.5.5',
        '119.29.29.29',
      ]);
      expect((kept.dns as Record<string, unknown>)['default-nameserver']).toEqual([
        '223.5.5.5',
        '119.29.29.29',
      ]);

      // An explicit proxy-server-nameserver in the profile is preserved.
      fs.writeFileSync(
        profile,
        'mixed-port: 7890\ndns:\n  enable: true\n  nameserver:\n    - 1.1.1.1\n  proxy-server-nameserver:\n    - 8.8.8.8\n',
        'utf8',
      );
      const keptExplicit = ctl.renderRuntimeConfig(profile, {});
      expect((keptExplicit.dns as Record<string, unknown>)['proxy-server-nameserver']).toEqual([
        '8.8.8.8',
      ]);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe('resolveActiveInterfaceName', () => {
  it('rejects link-local-only and missing adapters while accepting routed adapters', () => {
    const spy = vi.spyOn(os, 'networkInterfaces').mockReturnValue({
      LinkLocalV6Only: [
        {
          address: 'fe80::1234:5678:abcd:ef01',
          netmask: 'ffff:ffff:ffff:ffff::',
          family: 'IPv6',
          mac: '00:00:00:00:00:00',
          internal: false,
          cidr: 'fe80::1234:5678:abcd:ef01/64',
          scopeid: 1,
        },
      ],
      ApipaV4Only: [
        {
          address: '169.254.10.20',
          netmask: '255.255.0.0',
          family: 'IPv4',
          mac: '00:00:00:00:00:00',
          internal: false,
          cidr: '169.254.10.20/16',
        },
      ],
      ActiveEth: [
        {
          address: '192.168.1.50',
          netmask: '255.255.255.0',
          family: 'IPv4',
          mac: '00:11:22:33:44:55',
          internal: false,
          cidr: '192.168.1.50/24',
        },
      ],
    });
    try {
      expect(resolveActiveInterfaceName('LinkLocalV6Only')).toBe('');
      expect(resolveActiveInterfaceName('ApipaV4Only')).toBe('');
      expect(resolveActiveInterfaceName('MissingAdapter')).toBe('');
      expect(resolveActiveInterfaceName('activeeth')).toBe('ActiveEth');
    } finally {
      spy.mockRestore();
    }
  });
});

describe('renderRuntimeConfig', () => {
  const activeInterface = Object.entries(os.networkInterfaces()).find(([, entries]) =>
    (entries ?? []).some((entry) => !entry.internal && entry.address),
  )?.[0];

  it('renders interface-name and merges staticHost YAML map into hosts', () => {
    expect(activeInterface).toBeTruthy();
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
        interfaceName: `  ${activeInterface}  `,
        staticHost: 'router.lan: 192.168.1.1\nexisting.local: 5.6.7.8\n',
      });
      expect(cfg['interface-name']).toBe(activeInterface);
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

  it('drops stale or disconnected interface-name instead of binding DNS to a dead adapter', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-iface-'));
    try {
      const profilePath = path.join(dir, 'profile.yml');
      fs.writeFileSync(
        profilePath,
        'mixed-port: 17890\ninterface-name: Stale-Profile-Adapter\nproxies: []\n',
        'utf8',
      );
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const cfg = ctl.renderRuntimeConfig(profilePath, {
        interfaceName: 'Stale-Adapter-Does-Not-Exist',
      });
      expect(cfg['interface-name']).toBeUndefined();

      // A profile-shipped adapter also gets dropped when it is not currently active.
      const cfgProfileStale = ctl.renderRuntimeConfig(profilePath, {});
      expect(cfgProfileStale['interface-name']).toBeUndefined();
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

describe('applyJsMixin and code parsers', () => {
  it('executes JavaScript mixin parse hook safely', () => {
    const out = applyJsMixin(
      { 'mixed-port': 7890, rules: ['MATCH,DIRECT'] },
      `module.exports.parse = (content) => ({ ...content, 'log-level': 'debug', rules: ['DOMAIN,test.local,PROXY', ...content.rules] });`,
    );
    expect(out['log-level']).toBe('debug');
    expect(out.rules).toEqual(['DOMAIN,test.local,PROXY', 'MATCH,DIRECT']);
  });

  it('runs user JavaScript in an isolated child process without host process/require globals', () => {
    const out = applyJsMixin(
      {},
      `module.exports.parse = () => ({ processType: typeof process, requireType: typeof require });`,
    );
    expect(out).toEqual({ processType: 'undefined', requireType: 'undefined' });
  });

  it('executes JavaScript code parser in applyParsers', () => {
    const sub = 'mixed-port: 7890\nrules:\n  - MATCH,DIRECT\n';
    const parsers = `
parsers:
  - reg: "^https://sub\\\\.example\\\\.com/"
    code: |
      module.exports.parse = (raw, { yaml }) => {
        const obj = yaml.parse(raw);
        obj['log-level'] = 'warning';
        return yaml.stringify(obj);
      };
`;
    const out = applyParsers('https://sub.example.com/test', sub, parsers);
    expect(out).toContain('log-level: warning');
  });
});

describe('profile helpers, free port, and i18n coverage', () => {
  it('persists selected proxy per group, derives filenames, and clamps intervals', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-sel-'));
    try {
      fs.writeFileSync(path.join(dir, '1.yml'), 'port: 7890\n');
      writeCatalog(dir, { files: [{ time: '1.yml', name: 'One' }], index: 0 });
      saveProfileSelected(dir, 'Proxy', 'HK-01');
      saveProfileSelected(dir, 'Proxy', 'JP-02');
      saveProfileSelected(dir, 'AI', 'US-01');
      const loaded = readCatalog(dir);
      expect(loaded.files[0].selected).toEqual([
        { name: 'Proxy', now: 'JP-02' },
        { name: 'AI', now: 'US-01' },
      ]);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
    expect(
      deriveNameFromHeaders('https://example.com/sub', "attachment; filename*=UTF-8''%E6%B5%8B%E8%AF%95.yaml"),
    ).toBe('测试');
    expect(clampInterval('24')).toBe(24);
    expect(clampInterval('99999')).toBe(8760);
    expect(clampInterval('-5')).toBe(0);
  });

  it('allocates an ephemeral free TCP port on loopback', async () => {
    const port = await findFreePort();
    expect(Number.isInteger(port)).toBe(true);
    expect(port).toBeGreaterThan(0);
    expect(port).toBeLessThanOrEqual(65535);
  });

  it('translates key service, terminal, and tray labels to zh-CN', () => {
    expect(translate('Service management', 'zh-CN')).toBe('服务管理');
    expect(translate('Open terminal with proxy set up', 'zh-CN')).toBe('打开已配置代理的终端');
    expect(translate('Dashboard', 'zh-CN')).toBe('主窗口');
    expect(translate('Install update', 'zh-CN')).toBe('安装更新');
  });
});

describe('security hardening regressions', () => {
  it('escapes newlines in PAC bypass patterns so they cannot break the script', () => {
    const script = buildDefaultPacScript(7890, 'localhost\n"; return "DIRECT"; //');
    expect(script).not.toContain('localhost\n";');
    expect(script.split('\n').filter((l) => l.includes('shExpMatch')).length).toBeLessThanOrEqual(2);
  });

  it('blocks private/link-local hosts but keeps loopback for local subconverter', () => {
    expect(isBlockedPrivateHost('169.254.169.254')).toBe(true);
    expect(isBlockedPrivateHost('10.0.0.1')).toBe(true);
    expect(isBlockedPrivateHost('172.16.5.4')).toBe(true);
    expect(isBlockedPrivateHost('192.168.1.1')).toBe(true);
    expect(isBlockedPrivateHost('fd00::1')).toBe(true);
    expect(isBlockedPrivateHost('127.0.0.1')).toBe(false);
    expect(isBlockedPrivateHost('localhost')).toBe(false);
    expect(isBlockedPrivateHost('example.com')).toBe(false);
    expect(isBlockedPrivateHost('100.64.1.1')).toBe(true);
    expect(isBlockedPrivateHost('::ffff:10.0.0.1')).toBe(true);
    expect(isBlockedPrivateHost('foo.localhost')).toBe(true);
  });

  it('rejects subscription redirects that are not http(s) or private', () => {
    expect(() =>
      assertSafeSubscriptionUrl(new URL('file:///etc/passwd'), 'redirect'),
    ).toThrow(/HTTP or HTTPS/);
    expect(() =>
      assertSafeSubscriptionUrl(new URL('http://169.254.169.254/meta'), 'redirect'),
    ).toThrow(/private address/);
    expect(() =>
      assertSafeSubscriptionUrl(new URL('http://127.0.0.1/sub'), 'redirect'),
    ).toThrow(/private address/);
    expect(() =>
      assertSafeSubscriptionUrl(new URL('http://127.0.0.1/sub'), 'request'),
    ).not.toThrow();
    expect(() =>
      assertSafeSubscriptionUrl(new URL('https://example.com/sub'), 'request'),
    ).not.toThrow();
    const idna = new URL('https://xn--fsq.com/');
    expect(() => assertSafeSubscriptionUrl(idna, 'request')).not.toThrow();
    expect(idna.hostname).toBe('xn--fsq.com');
  });

  it('uses CFW 0.20.21 tray tooltip text', () => {
    expect(CFW_TRAY_TOOLTIP).toBe('Clash for Windows');
  });

  it('keeps user-required tray click overlay', () => {
    expect(TRAY_LEFT_CLICK).toBe('toggle');
    expect(TRAY_DOUBLE_CLICK).toBe('show');
  });

  it('refuses TUN unless service mode is running (except isolated homes)', () => {
    expect(
      canEnableTun({ isolatedHome: false, mode: 'normal', serviceState: 'stopped' }),
    ).toBe(false);
    expect(
      canEnableTun({ isolatedHome: false, mode: 'service', serviceState: 'running' }),
    ).toBe(true);
    expect(
      canEnableTun({ isolatedHome: true, mode: 'normal', serviceState: 'stopped' }),
    ).toBe(true);
  });

  it('resolves tray ico from existing files without leaving clashPath', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-tray-ico-'));
    try {
      const bundled = path.join(dir, 'app.ico');
      const custom = path.join(dir, 'on.ico');
      fs.writeFileSync(bundled, 'x');
      fs.writeFileSync(custom, 'y');
      expect(
        resolveTrayIconPath({
          clashPath: dir,
          bundled: [bundled],
          systemProxy: false,
        }),
      ).toBe(bundled);
      expect(
        resolveTrayIconPath({
          clashPath: dir,
          bundled: [bundled],
          systemProxy: true,
          iconSystemProxy: 'on.ico',
        }),
      ).toBe(custom);
      expect(
        resolveTrayIconPath({
          clashPath: dir,
          bundled: [bundled],
          systemProxy: false,
          iconDefault: '../escape.ico',
        }),
      ).toBe(bundled);

      const appAssetRoot = dir;
      const overlay = path.join(appAssetRoot, 'assets', 'cfw-tray-local', 'tray', 'win', 'on_rule.png');
      fs.mkdirSync(path.dirname(overlay), { recursive: true });
      fs.writeFileSync(overlay, 'png');
      expect(
        resolveTrayIconPath({
          clashPath: dir,
          bundled: [bundled],
          systemProxy: false,
          appAssetRoot,
          useModeIcons: true,
          mode: 'rule',
          connected: true,
        }),
      ).toBe(overlay);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('allowlists renderer mihomo-request endpoints', () => {
    expect(() => assertAllowedMihomoIpc('GET', '/proxies')).not.toThrow();
    expect(() =>
      assertAllowedMihomoIpc('GET', '/proxies/HK/delay?url=https%3A%2F%2Fa&timeout=5000'),
    ).not.toThrow();
    expect(() =>
      assertAllowedMihomoIpc('GET', '/dns/query?name=example.com&type=A'),
    ).not.toThrow();
    expect(() => assertAllowedMihomoIpc('GET', '/dns/query?name=evil%0d%0a')).toThrow();
    expect(() => assertAllowedMihomoIpc('PATCH', '/configs')).toThrow(/not allowed/);
    expect(() => assertAllowedMihomoIpc('GET', '/../etc/passwd')).toThrow(/rejected|not allowed/);
  });

  it('clamps a non-loopback controller to loopback even with an explicit secret', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-ec-'));
    try {
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const cfg = ctl.renderRuntimeConfig(null, {
        'external-controller': '0.0.0.0:9090',
      });
      expect(cfg['external-controller']).toBe('127.0.0.1:9090');

      const authed = ctl.renderRuntimeConfig(null, {
        'external-controller': '0.0.0.0:9090',
        secret: 's3cret',
      });
      expect(authed['external-controller']).toBe('127.0.0.1:9090');
      expect(authed.secret).toBe('s3cret');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
    expect(isLoopbackHostName('::1')).toBe(true);
    expect(isLoopbackHostName('192.168.1.2')).toBe(false);
    expect(parseControllerAddress('0.0.0.0:9090')).toEqual({ host: '0.0.0.0', port: 9090 });
  });

  it('rejects oversized ZIP entries to prevent zip bombs', () => {
    // Build a zip entry whose central-directory declared uncompressed size exceeds the limit.
    const zip = buildZip([{ name: 'a.txt', data: 'small' }]);
    // Overwrite the declared uncompressed size in the central directory with a huge value.
    const cdMarker = zip.indexOf(Buffer.from([0x50, 0x4b, 0x01, 0x02]));
    expect(cdMarker).toBeGreaterThan(-1);
    zip.writeUInt32LE(0x7fffffff, cdMarker + 24);
    expect(() => readZip(zip)).toThrow(/size/i);
  });

  it('preserves corrupt cfw-settings instead of overwriting', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-corrupt-settings-'));
    const settingsPath = path.join(dir, 'cfw-settings.yaml');
    try {
      fs.writeFileSync(settingsPath, 'mode: [broken yaml', 'utf8');
      expect(() => readSettings(dir)).toThrow(CorruptSettingsError);
      expect(fs.readFileSync(settingsPath, 'utf8')).toBe('mode: [broken yaml');
      const backups = fs
        .readdirSync(dir)
        .filter((name) => name.startsWith('cfw-settings.yaml.corrupt-'));
      expect(backups.length).toBe(1);

      expect(() => writeSettings(dir, { language: 'en' })).toThrow(CorruptSettingsError);
      expect(fs.readFileSync(settingsPath, 'utf8')).toBe('mode: [broken yaml');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('supports optimistic catalog digest checks', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-digest-'));
    try {
      fs.writeFileSync(path.join(dir, '1.yml'), 'port: 7890\n');
      writeCatalog(dir, { files: [{ time: '1.yml', name: 'One' }], index: 0 });
      const { catalog, digest } = readCatalogWithDigest(dir);
      expect(digest).toBeTypeOf('string');
      expect(() =>
        writeCatalog(dir, catalog, 'stale-digest'),
      ).toThrow(/modified externally/);
      expect(() => writeCatalog(dir, catalog, digest)).not.toThrow();
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('drops traversal profile names from the shared catalog', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-catalog-'));
    try {
      fs.writeFileSync(path.join(dir, '1.yml'), 'mixed-port: 7890\n');
      fs.writeFileSync(path.join(dir, 'escape.yml'), 'mixed-port: 7890\n');
      fs.writeFileSync(
        path.join(dir, 'list.yml'),
        [
          'files:',
          '  - {time: ../escape.yml, name: Evil}',
          '  - {time: 1.yml, name: Good}',
          'index: 0',
          '',
        ].join('\n'),
      );
      const catalog = readCatalog(dir);
      expect(catalog.files.map((f) => f.time)).toEqual(['1.yml']);
      expect(catalog.index).toBe(-1);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('strips extra controller listeners and clamps bare :port endpoints', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-ctrl-'));
    try {
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const profile = path.join(dir, 'p.yml');
      fs.writeFileSync(
        profile,
        [
          'mixed-port: 7890',
          'external-controller-tls: "0.0.0.0:19443"',
          'external-controller-unix: /tmp/core.sock',
          'external-controller-pipe: \\\\.\\pipe\\core',
          'proxies: []',
          '',
        ].join('\n'),
      );
      const cfg = ctl.renderRuntimeConfig(profile, {
        'external-controller': ':9090',
        randomControllerPort: false,
      });
      expect(cfg['external-controller']).toBe('127.0.0.1:9090');
      expect(cfg['external-controller-tls']).toBeUndefined();
      expect(cfg['external-controller-unix']).toBeUndefined();
      expect(cfg['external-controller-pipe']).toBeUndefined();
      expect(parseControllerAddress(':9090')).toEqual({ host: '', port: 9090 });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('keeps profile dns under TUN and syncs ipv6 into dns.ipv6', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-ts-dnspol-'));
    try {
      const ctl = new MihomoController(dir, 'mihomo.exe', {} as never);
      const profile = path.join(dir, 'p.yml');
      fs.writeFileSync(
        profile,
        [
          'proxies: []',
          'ipv6: true',
          'dns:',
          '  enable: true',
          '  enhanced-mode: redir-host',
          '  nameserver:',
          '    - 1.1.1.1',
          '  fallback:',
          '    - 8.8.8.8',
          '  fake-ip-filter:',
          '    - "*.corp"',
          '',
        ].join('\n'),
      );
      const cfg = ctl.renderRuntimeConfig(profile, {
        tunEnable: true,
        tun: { enable: true, stack: 'system' },
        ipv6: true,
      });
      const dns = cfg.dns as Record<string, unknown>;
      expect(dns.nameserver).toEqual(['1.1.1.1']);
      expect(dns.fallback).toEqual(['8.8.8.8']);
      expect(dns['fake-ip-filter']).toEqual(['*.corp']);
      expect(dns['enhanced-mode']).toBe('redir-host');
      expect(dns.ipv6).toBe(true);
      const tun = cfg.tun as Record<string, unknown>;
      expect(tun.stack).toBe('system'); // explicit setting wins over default gvisor
      expect(tun['dns-hijack']).toEqual(['any:53']);

      // No dns block: minimal fallback + gvisor + fake-ip + ipv6 sync.
      fs.writeFileSync(profile, 'proxies: []\n');
      const bare = ctl.renderRuntimeConfig(profile, { tunEnable: true, ipv6: true });
      const bdns = bare.dns as Record<string, unknown>;
      expect(bdns.enable).toBe(true);
      expect(bdns['enhanced-mode']).toBe('fake-ip');
      expect(bdns['proxy-server-nameserver']).toEqual(['223.5.5.5', '119.29.29.29']);
      expect(bdns.ipv6).toBe(true);
      expect((bare.tun as Record<string, unknown>).stack).toBe('gvisor');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it('expands single-value cron steps to the field maximum', () => {
    const step = CronSchedule.parse('0/30 * * * *');
    expect(step.matches(new Date(2026, 0, 1, 0, 0))).toBe(true);
    expect(step.matches(new Date(2026, 0, 1, 0, 30))).toBe(true);
    const hours = CronSchedule.parse('5 2/6 * * *');
    expect(hours.matches(new Date(2026, 0, 1, 2, 5))).toBe(true);
    expect(hours.matches(new Date(2026, 0, 1, 8, 5))).toBe(true);
    expect(hours.matches(new Date(2026, 0,1, 14, 5))).toBe(true);
  });
});
