import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it } from 'vitest';
import YAML from 'yaml';
import { buildZip, exportBackup, importBackup, readZip } from '../src/main/backup';
import { applyParsers } from '../src/main/parsers';

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

describe('readZip bounds checks', () => {
  it('rejects central directory offset past EOCD', () => {
    const zip = buildZip([{ name: 'a.txt', data: 'hello' }]);
    const eocd = zip.length - 22;
    zip.writeUInt32LE(eocd + 1, eocd + 16);
    expect(() => readZip(zip)).toThrow('Corrupt ZIP central directory offset.');
  });

  it('rejects truncated central directory header', () => {
    const eocd = Buffer.alloc(22);
    eocd.writeUInt32LE(0x06054b50, 0);
    eocd.writeUInt16LE(1, 8);
    eocd.writeUInt16LE(1, 10);
    eocd.writeUInt32LE(0, 12);
    eocd.writeUInt32LE(0, 16);
    expect(() => readZip(eocd)).toThrow('Corrupt ZIP central directory.');
  });

  it('rejects central directory entry extending past buffer', () => {
    const zip = buildZip([{ name: 'a.txt', data: 'hello' }]);
    const eocd = zip.length - 22;
    const cdOffset = zip.readUInt32LE(eocd + 16);
    zip.writeUInt16LE(60000, cdOffset + 32); // huge commentLen
    expect(() => readZip(zip)).toThrow('Corrupt ZIP central directory entry.');
  });

  it('rejects local header offset out of bounds', () => {
    const zip = buildZip([{ name: 'a.txt', data: 'hello' }]);
    const eocd = zip.length - 22;
    const cdOffset = zip.readUInt32LE(eocd + 16);
    zip.writeUInt32LE(zip.length - 5, cdOffset + 42);
    expect(() => readZip(zip)).toThrow('Corrupt ZIP local header.');
  });

  it('rejects entry payload extending past buffer', () => {
    const zip = buildZip([{ name: 'a.txt', data: 'hello' }]);
    const eocd = zip.length - 22;
    const cdOffset = zip.readUInt32LE(eocd + 16);
    zip.writeUInt32LE(99999, cdOffset + 20); // compSize beyond EOF
    expect(() => readZip(zip)).toThrow('Corrupt ZIP entry payload.');
  });
});

describe('backup profile filename validation', () => {
  it('skips traversal profile names in exportBackup and stale cleanup in importBackup', () => {
    const root = makeTempDir('cfw-backup-guard-');
    try {
      const profilesDir = path.join(root, 'profiles');
      fs.mkdirSync(profilesDir, { recursive: true });
      const outsideSecret = path.join(root, 'outside.yml');
      fs.writeFileSync(outsideSecret, 'secret: 1\n', 'utf8');
      fs.writeFileSync(path.join(profilesDir, 'valid.yml'), 'proxies: []\n', 'utf8');
      fs.writeFileSync(
        path.join(profilesDir, 'list.yml'),
        YAML.stringify({
          files: [{ time: '../outside.yml' }, { time: 'valid.yml' }],
          index: 1,
        }),
        'utf8',
      );

      const archive = exportBackup(root, profilesDir);
      const entries = readZip(fs.readFileSync(archive));
      expect(entries.has('profiles/valid.yml')).toBe(true);
      expect(entries.has('profiles/../outside.yml')).toBe(false);

      // Simulate an old catalog referencing ../outside.yml during importBackup.
      const importRoot = makeTempDir('cfw-backup-import-');
      try {
        const importProfiles = path.join(importRoot, 'profiles');
        fs.mkdirSync(importProfiles, { recursive: true });
        const victim = path.join(importRoot, 'outside.yml');
        fs.writeFileSync(victim, 'keep: true\n', 'utf8');
        fs.writeFileSync(
          path.join(importProfiles, 'list.yml'),
          YAML.stringify({ files: [{ time: '../outside.yml' }], index: 0 }),
          'utf8',
        );

        importBackup(archive, importRoot, importProfiles);
        expect(fs.existsSync(victim)).toBe(true);
        expect(fs.existsSync(path.join(importProfiles, 'valid.yml'))).toBe(true);
      } finally {
        fs.rmSync(importRoot, { recursive: true, force: true });
      }
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });
});

describe('applyParsers deepMerge prototype-pollution guard', () => {
  it('ignores __proto__, constructor, and prototype keys in mix-object', () => {
    const parsersYaml = `
parsers:
  - reg: .*
    yaml:
      mix-object:
        __proto__:
          polluted: yes
        constructor:
          prototype:
            pollutedCtor: yes
        prototype:
          pollutedProto: yes
        dns:
          enable: true
`;
    const result = applyParsers('https://example.com/sub', 'dns:\n  ipv6: false\n', parsersYaml);
    const parsed = YAML.parse(result) as Record<string, unknown>;
    expect(({} as Record<string, unknown>).polluted).toBeUndefined();
    expect(({} as Record<string, unknown>).pollutedCtor).toBeUndefined();
    expect(({} as Record<string, unknown>).pollutedProto).toBeUndefined();
    expect(parsed.dns).toEqual({ ipv6: false, enable: true });
  });
});
