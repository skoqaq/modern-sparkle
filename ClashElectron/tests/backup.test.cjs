const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {exportBackup, importBackup, buildZip} = require('../backup.cjs');

test('exportBackup / importBackup roundtrip restores settings and profiles', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-electron-backup-'));
  try {
    const profiles = path.join(root, 'profiles');
    fs.mkdirSync(profiles, {recursive: true});
    fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: dark\n');
    fs.writeFileSync(path.join(root, 'config.yaml'), 'mixed-port: 17890\n');
    fs.writeFileSync(path.join(profiles, '111.yml'), 'port: 17890\n');
    fs.writeFileSync(path.join(profiles, 'list.yml'), 'files:\n  - time: 111.yml\n    name: Test\nindex: 0\n');

    const archive = exportBackup(root, profiles);
    assert.ok(fs.existsSync(archive));
    assert.match(path.basename(archive), /^cfw-backup-\d{8}-\d{6}\.zip$/);

    fs.rmSync(profiles, {recursive: true, force: true});
    fs.writeFileSync(path.join(root, 'cfw-settings.yaml'), 'theme: light\n');

    const res = importBackup(archive, root, profiles);
    assert.equal(res.profiles, 1);
    assert.ok(fs.existsSync(path.join(profiles, '111.yml')));
    assert.match(fs.readFileSync(path.join(root, 'cfw-settings.yaml'), 'utf8'), /theme:\s*dark/);
    assert.match(fs.readFileSync(path.join(root, 'cfw-settings.yaml'), 'utf8'), /mixed-port:\s*17890/);
  } finally {
    fs.rmSync(root, {recursive: true, force: true});
  }
});

test('importBackup accepts cross-product manifests and rejects zip-slip entries', () => {
  for (const [app, source] of [
    ['clashmodern', ''],
    ['cfw-backup', 'clashmodern'],
    ['cfw-backup', 'clashnative'],
  ]) {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-electron-compat-'));
    try {
      const profiles = path.join(root, 'profiles');
      const manifest = source ? {app, source, format: 1, profiles: 1} : {app, format: 1, profiles: 1};
      const zipPath = path.join(root, 'compat.zip');
      fs.writeFileSync(zipPath, buildZip([
        {name: 'backup.json', data: JSON.stringify(manifest)},
        {name: 'settings.yaml', data: 'mixed-port: 17891\nunknown-future-key: 1\n'},
        {name: 'list.yml', data: 'files:\n  - time: 222.yml\n    name: Cross\nindex: 0\n'},
        {name: 'profiles/222.yml', data: 'port: 17891\n'},
        {name: 'profiles/../escape.yml', data: 'bad'},
      ]));

      const res = importBackup(zipPath, root, profiles);
      assert.equal(res.profiles, 1);
      assert.ok(fs.existsSync(path.join(profiles, '222.yml')));
      assert.equal(fs.existsSync(path.join(root, 'escape.yml')), false);
      const settingsText = fs.readFileSync(path.join(root, 'cfw-settings.yaml'), 'utf8');
      assert.match(settingsText, /mixed-port:\s*17891/);
      assert.doesNotMatch(settingsText, /unknown-future-key/);
    } finally {
      fs.rmSync(root, {recursive: true, force: true});
    }
  }
});
