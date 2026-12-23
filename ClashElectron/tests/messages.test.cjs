const test = require('node:test');
const assert = require('node:assert/strict');
const translate = require('../messages.cjs');

// The messageBox shaping is pure so it can be pinned here: every upstream
// 0.20.21 call shape must survive a round trip without breaking Electron's
// cancel semantics (Esc/X must never resolve to a destructive button).
const zh = 'zh-CN';

test('dictionary lookups keep working through translate()', () => {
  assert.equal(translate('Are you sure to delete diff files?', zh), '确定删除差异文件吗？');
  assert.equal(translate('Are you sure to delete diff files?', 'en'), 'Are you sure to delete diff files?');
});

test('deletion confirm keeps the profile name untranslated', () => {
  assert.equal(translate('Are you sure to delete "Kitty Network"?', zh), '确定删除“Kitty Network”吗？');
  assert.equal(translate('Are you sure to delete "Delete"?', zh), '确定删除“Delete”吗？');
});

test('all-standard button sets stay English so Electron maps them to OS-localized buttons', () => {
  const out = translate.messageBox(
    {type: 'warning', message: 'Are you sure to delete "Kitty Network"?', buttons: ['Yes', 'No']},
    zh,
    'CFW Mihomo MIUIX',
  );
  assert.deepEqual(out, {
    type: 'warning',
    title: 'CFW Mihomo MIUIX',
    message: '确定删除“Kitty Network”吗？',
    buttons: ['Yes', 'No'],
  });
  assert.equal('cancelId' in out, false);
});

test('mixed button sets are translated and cancelId is pinned to the original cancel label', () => {
  const out = translate.messageBox(
    {type: 'warning', message: 'Do you want to save the changes?', buttons: ['Save', "Don't Save", 'Cancel']},
    zh,
    'CFW Mihomo Classic',
  );
  assert.equal(out.title, 'CFW Mihomo Classic');
  assert.equal(out.message, '是否保存更改？');
  assert.deepEqual(out.buttons, ['保存', '不保存', '取消']);
  assert.equal(out.cancelId, 2);
});

test('mixed set without a cancel label gets translated but no cancelId', () => {
  const out = translate.messageBox(
    {type: 'error', message: 'Could not switch to this profile!', buttons: ['OK', 'Edit in Text Mode']},
    zh,
    'CFW Mihomo MIUIX',
  );
  assert.deepEqual(out.buttons, ['确定', '文本模式编辑']);
  assert.equal('cancelId' in out, false);
});

test('port dialog pins cancelId to Cancel and keeps arbitrary detail text as-is', () => {
  const out = translate.messageBox(
    {
      type: 'error',
      message: 'It seems that Port is not listening, you might need to set a new port.',
      detail: 'core said something in its own words',
      buttons: ['Open dashboard', 'Cancel'],
    },
    zh,
    'CFW Mihomo Classic',
  );
  assert.equal(out.message, '端口似乎未在监听，可能需要更换端口。');
  assert.equal(out.detail, 'core said something in its own words');
  assert.deepEqual(out.buttons, ['打开主窗口', '取消']);
  assert.equal(out.cancelId, 1);
});

test('all-standard mixed case stays untouched: [OK, Cancel] keeps Electron defaults', () => {
  const out = translate.messageBox({type: 'error', message: 'x', buttons: ['OK', 'Cancel']}, zh, 'B');
  assert.deepEqual(out.buttons, ['OK', 'Cancel']);
  assert.equal('cancelId' in out, false);
});

test('dialogs without buttons keep missing buttons so Electron shows its default OK', () => {
  const out = translate.messageBox({type: 'error', message: 'The service is already installed.'}, zh, 'B');
  assert.deepEqual(out, {type: 'error', title: 'B', message: '服务已经安装。'});
});

test('title is always rebranded, even when the caller passes one', () => {
  const out = translate.messageBox(
    {title: 'Clash for Windows', type: 'warning', message: 'Please confirm', buttons: ['Yes', 'No']},
    zh,
    'CFW Mihomo MIUIX',
  );
  assert.equal(out.title, 'CFW Mihomo MIUIX');
});

test('non-object options still yield the branded default', () => {
  assert.deepEqual(translate.messageBox(undefined, zh, 'B'), {title: 'B'});
  assert.deepEqual(translate.messageBox(null, zh, 'B'), {title: 'B'});
});

test('english locale only rebrands the title', () => {
  const out = translate.messageBox(
    {type: 'warning', message: 'Are you sure to delete "Kitty Network"?', buttons: ['Yes', 'No']},
    'en',
    'CFW Mihomo Classic',
  );
  assert.equal(out.message, 'Are you sure to delete "Kitty Network"?');
  assert.equal(out.title, 'CFW Mihomo Classic');
});

test('service mode prompt translates both variants as one sentence', () => {
  assert.equal(
    translate('Make sure you have updated Service Mode to control system proxy.', zh),
    '请先更新服务模式，然后才能控制系统代理。',
  );
  assert.equal(
    translate('Make sure you have installed Service Mode to control system proxy.', zh),
    '请先安装服务模式，然后才能控制系统代理。',
  );
});

test('service mode action buttons translate as runtime-assembled labels', () => {
  const update = translate.messageBox(
    {
      type: 'error',
      message: 'Make sure you have updated Service Mode to control system proxy.',
      buttons: ['Update Now', 'Later'],
    },
    zh,
    'B',
  );
  assert.equal(update.message, '请先更新服务模式，然后才能控制系统代理。');
  assert.deepEqual(update.buttons, ['立即更新', '稍后']);
  const install = translate.messageBox(
    {
      type: 'error',
      message: 'Make sure you have installed Service Mode to control system proxy.',
      buttons: ['Install Now', 'Later'],
    },
    zh,
    'B',
  );
  assert.deepEqual(install.buttons, ['立即安装', '稍后']);
});

test('certificate prompt translates title, buttons and message, pinning cancelId to Cancel', () => {
  const out = translate.messageBox(
    {
      type: 'warning',
      buttons: ['Trust', 'Cancel'],
      title: 'Certificate Error',
      message:
        'Failed verify the certificate for https://example.com. This may be because the certificate is self-signed or the certificate authority is not recognized. Do you want to trust this certificate?',
    },
    zh,
    'B',
  );
  assert.equal(out.title, 'B');
  assert.equal(
    out.message,
    '无法验证 https://example.com 的证书：证书可能是自签名的，或证书颁发机构不受认可。要信任此证书吗？',
  );
  assert.deepEqual(out.buttons, ['信任', '取消']);
  assert.equal(out.cancelId, 1);
});

test('script test result dialogs translate the prefix and keep core output raw', () => {
  assert.equal(translate('Success, result: 42 rules', zh), '成功，结果：42 rules');
  assert.equal(translate('Fail, error: connect ECONNREFUSED', zh), '失败，错误信息：connect ECONNREFUSED');
});
