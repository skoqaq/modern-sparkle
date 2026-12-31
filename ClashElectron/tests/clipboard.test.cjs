const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const Module = require('node:module');
const os = require('node:os');
const path = require('node:path');
const {pathToFileURL} = require('node:url');

function loadIsolatedClipboard() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cfw-clip-'));
  for (const name of ['clipboard.cjs', 'main-language.cjs', 'messages.cjs', 'zh-CN.json']) {
    fs.copyFileSync(path.join(__dirname, '..', name), path.join(dir, name));
  }
  fs.writeFileSync(path.join(dir, 'edition.json'), JSON.stringify('MIUIX'));
  const dashboardUrl = pathToFileURL(path.join(dir, 'index.html')).href + '#/general';

  const ipcHandlers = new Map();
  const ipcListeners = new Map();
  const appListeners = new Map();
  let clipboardText = 'seed';
  const popups = [];

  const mockElectron = {
    app: {
      on(ev, fn) { appListeners.set(ev, fn); },
    },
    BrowserWindow: {
      fromWebContents: () => ({id: 1}),
    },
    Menu: {
      buildFromTemplate(template) {
        return {
          popup(opts) { popups.push({template, opts}); },
        };
      },
    },
    clipboard: {
      readText: () => clipboardText,
      writeText: text => { clipboardText = text; },
    },
    ipcMain: {
      handle(ch, fn) { ipcHandlers.set(ch, fn); },
      on(ch, fn) { ipcListeners.set(ch, fn); },
    },
  };

  const originalLoad = Module._load;
  Module._load = function (request) {
    if (request === 'electron') return mockElectron;
    return originalLoad.apply(this, arguments);
  };
  try {
    delete require.cache[path.join(dir, 'main-language.cjs')];
    delete require.cache[path.join(dir, 'clipboard.cjs')];
    require(path.join(dir, 'clipboard.cjs'));
  } finally {
    Module._load = originalLoad;
  }

  return {
    dashboardUrl,
    ipcHandlers,
    ipcListeners,
    appListeners,
    popups,
    getClipboard: () => clipboardText,
    cleanup: () => fs.rmSync(dir, {recursive: true, force: true}),
  };
}

test('cfw-clipboard allows dashboard file URL with hash and rejects others', () => {
  const ctx = loadIsolatedClipboard();
  try {
    const handler = ctx.ipcHandlers.get('cfw-clipboard');
    const goodFrame = {url: ctx.dashboardUrl};
    assert.equal(handler({senderFrame: goodFrame, sender: {mainFrame: goodFrame}}, 'read'), 'seed');
    handler({senderFrame: goodFrame, sender: {mainFrame: goodFrame}}, 'write', 'hello');
    assert.equal(ctx.getClipboard(), 'hello');

    const badFrame = {url: 'https://example.com/'};
    assert.throws(
      () => handler({senderFrame: badFrame, sender: {mainFrame: badFrame}}, 'read'),
      /Unknown clipboard caller/
    );
  } finally {
    ctx.cleanup();
  }
});

test('context-menu shows localized edit items and session permits clipboard for dashboard only', () => {
  const ctx = loadIsolatedClipboard();
  try {
    const wcCreated = ctx.appListeners.get('web-contents-created');
    let permCheck;
    let permReq;
    const wcListeners = new Map();
    const ses = {
      setPermissionCheckHandler(fn) { permCheck = fn; },
      setPermissionRequestHandler(fn) { permReq = fn; },
    };
    const wc = {
      session: ses,
      mainFrame: {url: ctx.dashboardUrl},
      on(ev, fn) { wcListeners.set(ev, fn); },
    };
    wcCreated({}, wc);

    // Switch language to zh-CN
    ctx.ipcListeners.get('cfw-language')({senderFrame: {url: ctx.dashboardUrl}}, 'zh-CN');

    // Permission checks
    assert.equal(permCheck(wc, 'clipboard-read'), true);
    assert.equal(permCheck(wc, 'clipboard-sanitized-write'), true);
    assert.equal(permCheck(wc, 'geolocation'), false);
    assert.equal(permCheck({mainFrame: {url: 'https://example.com/'}}, 'clipboard-read'), false);

    let reqResult = null;
    permReq(wc, 'clipboard-read', v => { reqResult = v; });
    assert.equal(reqResult, true);
    permReq({mainFrame: {url: 'https://example.com/'}}, 'clipboard-read', v => { reqResult = v; });
    assert.equal(reqResult, false);

    const onMenu = wcListeners.get('context-menu');

    // Empty non-editable click: no popup
    onMenu({}, {isEditable: false, selectionText: '   '});
    assert.equal(ctx.popups.length, 0);

    // Selected non-editable text: Copy only
    onMenu({}, {isEditable: false, selectionText: '114.114.114.114'});
    assert.equal(ctx.popups.length, 1);
    assert.deepEqual(
      ctx.popups[0].template.map(i => [i.label, i.role, i.enabled]),
      [['复制', 'copy', true]]
    );

    // Editable input: localized Cut/Copy/Paste/Select All
    onMenu({}, {
      isEditable: true,
      selectionText: '',
      editFlags: {canCut: false, canCopy: false, canPaste: true, canSelectAll: true},
    });
    assert.equal(ctx.popups.length, 2);
    assert.deepEqual(
      ctx.popups[1].template.map(i => i.type || [i.label, i.role, i.enabled]),
      [
        ['剪切', 'cut', false],
        ['复制', 'copy', false],
        ['粘贴', 'paste', true],
        'separator',
        ['全选', 'selectAll', true],
      ]
    );

    // Non-dashboard frame: ignored
    wc.mainFrame = {url: 'https://example.com/'};
    onMenu({}, {isEditable: true, editFlags: {canPaste: true}});
    assert.equal(ctx.popups.length, 2);
  } finally {
    ctx.cleanup();
  }
});
