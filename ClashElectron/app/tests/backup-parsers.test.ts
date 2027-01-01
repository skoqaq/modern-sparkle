import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it } from 'vitest';
import YAML from 'yaml';
import { buildZip, exportBackup, importBackup, readZip } from '../src/main/backup';
import {
  decryptAgeIdentity,
  decryptAgePassphrase,
  encryptAgePassphrase,
  encryptAgeRecipient,
  generateAgePQIdentity,
  isAgeEncrypted,
} from '../src/main/age-crypto';
import { rotateLogIfNeeded } from '../src/main/mihomo';
import { readCatalog, writeCatalog } from '../src/main/profiles';
import { applyParsers } from '../src/main/parsers';

function makeTempDir(prefix: string): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

function patchZipCDUncompressedSize(zip: Buffer, name: string, size: number): Buffer {
  const out = Buffer.from(zip);
  const eocd = out.length - 22;
  const total = out.readUInt16LE(eocd + 10);
  let pos = out.readUInt32LE(eocd + 16);
  for (let i = 0; i < total; i++) {
    const nameLen = out.readUInt16LE(pos + 28);
    const extraLen = out.readUInt16LE(pos + 30);
    const commentLen = out.readUInt16LE(pos + 32);
    const entryName = out.subarray(pos + 46, pos + 46 + nameLen).toString('utf8');
    if (entryName === name) {
      out.writeUInt32LE(size, pos + 24);
      const localOff = out.readUInt32LE(pos + 42);
      if (localOff + 26 <= out.length && out.readUInt32LE(localOff) === 0x04034b50) {
        out.writeUInt32LE(size, localOff + 22);
      }
      return out;
    }
    pos += 46 + nameLen + extraLen + commentLen;
  }
  throw new Error(`zip entry ${name} not found`);
}

describe('readZip bounds checks', () => {
  it('rejects more than 4096 entries from EOCD count', () => {
    const zip = buildZip([{ name: 'a.txt', data: 'hello' }]);
    const eocd = zip.length - 22;
    zip.writeUInt16LE(4097, eocd + 10);
    expect(() => readZip(zip)).toThrow('ZIP archive has too many entries.');
  });

  it('rejects declared per-entry size above 64 MiB', () => {
    const zip = patchZipCDUncompressedSize(
      buildZip([{ name: 'a.txt', data: 'hello' }]),
      'a.txt',
      64 * 1024 * 1024 + 1,
    );
    expect(() => readZip(zip)).toThrow('ZIP entry exceeds maximum allowed size.');
  });

  it('rejects declared total uncompressed size above 128 MiB', () => {
    let zip = buildZip([
      { name: 'a.txt', data: 'a' },
      { name: 'b.txt', data: 'b' },
      { name: 'c.txt', data: 'c' },
    ]);
    const chunk = 50 * 1024 * 1024;
    zip = patchZipCDUncompressedSize(zip, 'a.txt', chunk);
    zip = patchZipCDUncompressedSize(zip, 'b.txt', chunk);
    zip = patchZipCDUncompressedSize(zip, 'c.txt', chunk);
    expect(() => readZip(zip)).toThrow('ZIP archive exceeds maximum total size.');
  });

  it('rejects symlink entries via unix mode', () => {
    const zip = buildZip([
      { name: 'profiles/link.yml', data: '/etc/passwd', unixMode: 0o120777 },
    ]);
    expect(() => readZip(zip)).toThrow('ZIP archive contains a symlink.');
  });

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
  it('rejects reserved profile names and catalog times', async () => {
    const reserved = ['list.yml', 'foo.base', 'foo.change', 'foo.base.yml', 'foo.change.yml'];
    for (const bad of reserved) {
      const root = makeTempDir('cfw-backup-reserved-');
      try {
        const profiles = path.join(root, 'profiles');
        fs.mkdirSync(profiles, { recursive: true });
        fs.writeFileSync(path.join(profiles, 'existing.yml'), 'port: 7890\n', 'utf8');
        const zipPath = path.join(root, 'bad.zip');
        fs.writeFileSync(
          zipPath,
          buildZip([
            { name: 'backup.json', data: JSON.stringify({ app: 'cfw-backup', format: 1, profiles: 1 }) },
            { name: 'settings.yaml', data: 'mixed-port: 17891\n' },
            { name: 'list.yml', data: 'files:\n  - time: ok.yml\n    name: OK\nindex: 0\n' },
            { name: `profiles/${bad}`, data: 'evil: true\n' },
          ]),
        );
        await expect(importBackup(zipPath, root, profiles)).rejects.toThrow(/invalid profile/i);
        expect(fs.readFileSync(path.join(profiles, 'existing.yml'), 'utf8')).toBe('port: 7890\n');
      } finally {
        fs.rmSync(root, { recursive: true, force: true });
      }
    }

    const catalogRoot = makeTempDir('cfw-backup-reserved-cat-');
    try {
      const profiles = path.join(catalogRoot, 'profiles');
      fs.mkdirSync(profiles, { recursive: true });
      const zipPath = path.join(catalogRoot, 'bad-cat.zip');
      fs.writeFileSync(
        zipPath,
        buildZip([
          { name: 'backup.json', data: JSON.stringify({ app: 'cfw-backup', format: 1, profiles: 1 }) },
          { name: 'settings.yaml', data: 'mixed-port: 17891\n' },
          { name: 'list.yml', data: "files:\n  - time: 'foo.base'\n    name: Bad\nindex: 0\n" },
        ]),
      );
      await expect(importBackup(zipPath, catalogRoot, profiles)).rejects.toThrow(
        /invalid profile filename/i,
      );
    } finally {
      fs.rmSync(catalogRoot, { recursive: true, force: true });
    }
  });

  it('imports a dirty YAML catalog with BOM and C0/C1 controls', async () => {
    const root = makeTempDir('cfw-backup-dirty-');
    try {
      const profiles = path.join(root, 'profiles');
      const zipPath = path.join(root, 'dirty.zip');
      const catalog = Buffer.concat([
        Buffer.from([0xef, 0xbb, 0xbf]),
        Buffer.from("files:\n  - time: 222.yml\n    name: 'N\u0000\u008fX'\nindex: 0\n", 'utf8'),
      ]);
      const settings = Buffer.concat([
        Buffer.from([0xef, 0xbb, 0xbf]),
        Buffer.from('mixed-port: 17891\n', 'utf8'),
      ]);
      fs.writeFileSync(
        zipPath,
        buildZip([
          { name: 'backup.json', data: JSON.stringify({ app: 'cfw-backup', source: 'clashnative', format: 1, profiles: 1 }) },
          { name: 'settings.yaml', data: settings },
          { name: 'list.yml', data: catalog },
          { name: 'profiles/222.yml', data: 'port: 17891\n' },
        ]),
      );
      const res = await importBackup(zipPath, root, profiles);
      expect(res.profiles).toBe(1);
      const loaded = YAML.parse(fs.readFileSync(path.join(profiles, 'list.yml'), 'utf8')) as {
        files: Array<{ time: string; name: string }>;
      };
      expect(loaded.files[0].time).toBe('222.yml');
      expect(loaded.files[0].name).toBe('NX');
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });

  it('prunes removed profiles by catalog, not zip payload alone', async () => {
    const root = makeTempDir('cfw-backup-prune-');
    try {
      const profiles = path.join(root, 'profiles');
      fs.mkdirSync(profiles, { recursive: true });
      fs.writeFileSync(path.join(profiles, 'kept.yml'), 'port: 1\n', 'utf8');
      fs.writeFileSync(path.join(profiles, 'stale.yml'), 'port: 2\n', 'utf8');
      fs.writeFileSync(
        path.join(profiles, 'list.yml'),
        YAML.stringify({
          files: [
            { time: 'kept.yml', name: 'Kept' },
            { time: 'stale.yml', name: 'Stale' },
          ],
          index: 0,
        }),
        'utf8',
      );

      const zipPath = path.join(root, 'partial.zip');
      fs.writeFileSync(
        zipPath,
        buildZip([
          {
            name: 'backup.json',
            data: JSON.stringify({ app: 'cfw-backup', source: 'clashelectron', format: 1, profiles: 2 }),
          },
          { name: 'settings.yaml', data: 'mixed-port: 17891\n' },
          {
            name: 'list.yml',
            data: 'files:\n  - time: kept.yml\n    name: Kept\n  - time: listed.yml\n    name: Listed\nindex: 0\n',
          },
          { name: 'profiles/kept.yml', data: 'port: 9\n' },
        ]),
      );
      await importBackup(zipPath, root, profiles);
      expect(fs.readFileSync(path.join(profiles, 'kept.yml'), 'utf8')).toBe('port: 9\n');
      expect(fs.existsSync(path.join(profiles, 'listed.yml'))).toBe(false);
      expect(fs.existsSync(path.join(profiles, 'stale.yml'))).toBe(false);
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });

  it('skips traversal profile names in exportBackup and stale cleanup in importBackup', async () => {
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

      const archive = await exportBackup(root, profilesDir);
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

        await importBackup(archive, importRoot, importProfiles);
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

describe('age v1 encryption (official age-encryption) and encrypted backup', () => {
  it('roundtrips small and multi-chunk payloads with scrypt passphrase', async () => {
    const plain = Buffer.concat([
      Buffer.from('hello age world\n', 'utf8'),
      Buffer.alloc(70 * 1024, 0x42),
    ]);
    // Use low work factor in unit test for speed while exercising full STREAM path.
    const encrypted = await encryptAgePassphrase(plain, 's3cr3t-pass', 10);
    expect(isAgeEncrypted(encrypted)).toBe(true);
    const headerText = encrypted.subarray(0, encrypted.indexOf(0x0a) + 1).toString('utf8');
    expect(headerText).toBe('age-encryption.org/v1\n');
    const lines = encrypted.toString('utf8').split('\n');
    expect(lines[1]).toMatch(/^-> scrypt [A-Za-z0-9+/]+ 10$/);
    expect(lines[3]).toMatch(/^--- [A-Za-z0-9+/]+$/);

    const decrypted = await decryptAgePassphrase(encrypted, 's3cr3t-pass');
    expect(decrypted.equals(plain)).toBe(true);
  });

  it('rejects wrong or missing passphrase', async () => {
    const encrypted = await encryptAgePassphrase(Buffer.from('secret data'), 'correct-horse', 10);
    await expect(decryptAgePassphrase(encrypted, '')).rejects.toThrow(/passphrase is required/i);
    await expect(decryptAgePassphrase(encrypted, 'wrong-horse')).rejects.toThrow(
      /incorrect backup passphrase/i,
    );
  });

  it('roundtrips post-quantum hybrid mlkem768x25519 recipient and rejects wrong identity', async () => {
    const kp1 = await generateAgePQIdentity();
    const kp2 = await generateAgePQIdentity();
    expect(kp1.identity.startsWith('AGE-SECRET-KEY-PQ-1')).toBe(true);
    expect(kp1.recipient.startsWith('age1pq1')).toBe(true);

    const plain = Buffer.concat([
      Buffer.from('hello post-quantum age\n', 'utf8'),
      Buffer.alloc(70 * 1024, 0x55),
    ]);
    const encrypted = await encryptAgeRecipient(plain, kp1.recipient);
    expect(isAgeEncrypted(encrypted)).toBe(true);
    const lines = encrypted.toString('utf8').split('\n');
    expect(lines[1]).toMatch(/^-> mlkem768x25519 /);

    const decrypted = await decryptAgeIdentity(encrypted, kp1.identity);
    expect(decrypted.equals(plain)).toBe(true);

    await expect(decryptAgeIdentity(encrypted, '')).rejects.toThrow(/identity is required/i);
    await expect(decryptAgeIdentity(encrypted, kp2.identity)).rejects.toThrow(
      /incorrect backup identity/i,
    );
  });

  it('exports and imports plain (.zip), scrypt (.zip.age), and PQ recipient (.zip.age) backups', async () => {
    const root = makeTempDir('cfw-age-backup-');
    try {
      const profilesDir = path.join(root, 'profiles');
      fs.mkdirSync(profilesDir, { recursive: true });
      fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: dark\n', 'utf8');
      fs.writeFileSync(path.join(profilesDir, 'p1.yml'), 'mixed-port: 17890\n', 'utf8');
      writeCatalog(profilesDir, { files: [{ time: 'p1.yml', name: 'P1' }], index: 0 });

      const plainArchive = await exportBackup(root, profilesDir);
      expect(plainArchive.endsWith('.zip')).toBe(true);
      expect(isAgeEncrypted(fs.readFileSync(plainArchive))).toBe(false);

      const encArchiveRaw = await exportBackup(root, profilesDir, 'battery-staple');
      expect(encArchiveRaw.endsWith('.zip.age')).toBe(true);
      const encArchive = path.join(root, 'backups', 'scrypt-test.zip.age');
      fs.renameSync(encArchiveRaw, encArchive);
      expect(isAgeEncrypted(fs.readFileSync(encArchive))).toBe(true);

      const kp = await generateAgePQIdentity();
      const otherKp = await generateAgePQIdentity();
      const pqArchiveRaw = await exportBackup(root, profilesDir, { recipient: kp.recipient });
      expect(pqArchiveRaw.endsWith('.zip.age')).toBe(true);
      const pqArchive = path.join(root, 'backups', 'pq-test.zip.age');
      fs.renameSync(pqArchiveRaw, pqArchive);
      expect(isAgeEncrypted(fs.readFileSync(pqArchive))).toBe(true);

      const destRoot = makeTempDir('cfw-age-restore-');
      try {
        const destProfiles = path.join(destRoot, 'profiles');
        await expect(importBackup(encArchive, destRoot, destProfiles)).rejects.toThrow(
          /passphrase or identity/i,
        );
        await expect(
          importBackup(encArchive, destRoot, destProfiles, 'wrong'),
        ).rejects.toThrow(/passphrase/i);

        const res = await importBackup(encArchive, destRoot, destProfiles, 'battery-staple');
        expect(res.profiles).toBe(1);
        expect(res.files).toBe(1);
        expect(fs.readFileSync(path.join(destProfiles, 'p1.yml'), 'utf8')).toContain('17890');

        const pqDest = makeTempDir('cfw-age-pq-restore-');
        try {
          const pqProfiles = path.join(pqDest, 'profiles');
          await expect(importBackup(pqArchive, pqDest, pqProfiles)).rejects.toThrow(
            /passphrase or identity/i,
          );
          await expect(
            importBackup(pqArchive, pqDest, pqProfiles, { identity: otherKp.identity }),
          ).rejects.toThrow(/identity/i);
          const pqRes = await importBackup(pqArchive, pqDest, pqProfiles, {
            identity: kp.identity,
          });
          expect(pqRes.profiles).toBe(1);
          expect(pqRes.files).toBe(1);
          expect(fs.readFileSync(path.join(pqProfiles, 'p1.yml'), 'utf8')).toContain('17890');
        } finally {
          fs.rmSync(pqDest, { recursive: true, force: true });
        }

        const plainDest = makeTempDir('cfw-plain-restore-');
        try {
          const plainRes = await importBackup(
            plainArchive,
            plainDest,
            path.join(plainDest, 'profiles'),
          );
          expect(plainRes.profiles).toBe(1);
          expect(plainRes.files).toBe(1);
        } finally {
          fs.rmSync(plainDest, { recursive: true, force: true });
        }
      } finally {
        fs.rmSync(destRoot, { recursive: true, force: true });
      }
    } finally {
      fs.rmSync(root, { recursive: true, force: true });
    }
  });
});

describe('catalog unknown keys and selected tracking', () => {
  it('preserves unknown top-level keys and tracks selected file across missing entries', () => {
    const dir = makeTempDir('cfw-cat-extra-');
    try {
      fs.writeFileSync(path.join(dir, 'valid.yml'), 'port: 7890\n', 'utf8');
      fs.writeFileSync(
        path.join(dir, 'list.yml'),
        YAML.stringify({
          files: [{ time: 'missing.yml', name: 'Missing' }, { time: 'valid.yml', name: 'Valid' }],
          index: 1,
          futureMeta: { version: 2 },
        }),
        'utf8',
      );
      const loaded = readCatalog(dir);
      expect(loaded.files.map((f) => f.time)).toEqual(['valid.yml']);
      expect(loaded.index).toBe(0);
      expect(loaded.futureMeta).toEqual({ version: 2 });

      writeCatalog(dir, { files: loaded.files, index: 0 });
      const raw = YAML.parse(fs.readFileSync(path.join(dir, 'list.yml'), 'utf8')) as Record<
        string,
        unknown
      >;
      expect(raw.futureMeta).toEqual({ version: 2 });
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});

describe('rotateLogIfNeeded', () => {
  it('rotates log file to .1 when size reaches limit', () => {
    const dir = makeTempDir('cfw-log-rot-');
    try {
      const logPath = path.join(dir, 'app.log');
      fs.writeFileSync(logPath, 'x'.repeat(128), 'utf8');
      rotateLogIfNeeded(logPath, 256);
      expect(fs.existsSync(logPath)).toBe(true);
      expect(fs.existsSync(`${logPath}.1`)).toBe(false);

      rotateLogIfNeeded(logPath, 64);
      expect(fs.existsSync(logPath)).toBe(false);
      expect(fs.readFileSync(`${logPath}.1`, 'utf8').length).toBe(128);
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
