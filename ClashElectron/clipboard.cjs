const {app, BrowserWindow, Menu, clipboard, ipcMain} = require('electron');
const path = require('node:path');
const {fileURLToPath} = require('node:url');
const lang = require('./main-language.cjs');

const dashboard = path.resolve(__dirname, 'index.html');
const samePath = (a, b) => process.platform === 'win32'
  ? a.toLowerCase() === b.toLowerCase()
  : a === b;
const isDashboardFrame = frame => Boolean(
  frame &&
  typeof frame.url === 'string' &&
  frame.url.startsWith('file:') &&
  samePath(path.resolve(fileURLToPath(frame.url)), dashboard)
);
const CLIPBOARD_PERMISSIONS = new Set(['clipboard-read', 'clipboard-sanitized-write']);
const configuredSessions = new WeakSet();

ipcMain.handle('cfw-clipboard', (event, action, text) => {
  const frame = event.senderFrame;
  if (!frame || frame !== event.sender.mainFrame || !isDashboardFrame(frame)) {
    throw Error('Unknown clipboard caller');
  }
  if (action === 'read') return clipboard.readText();
  if (action === 'write' && typeof text === 'string') return clipboard.writeText(text);
  throw Error('Unknown clipboard action');
});

app.on('web-contents-created', (_event, wc) => {
  const ses = wc.session;
  if (ses && !configuredSessions.has(ses)) {
    configuredSessions.add(ses);
    if (typeof ses.setPermissionCheckHandler === 'function') {
      ses.setPermissionCheckHandler((webContents, permission) => (
        CLIPBOARD_PERMISSIONS.has(permission) && isDashboardFrame(webContents && webContents.mainFrame)
      ));
    }
    if (typeof ses.setPermissionRequestHandler === 'function') {
      ses.setPermissionRequestHandler((webContents, permission, callback) => {
        callback(CLIPBOARD_PERMISSIONS.has(permission) && isDashboardFrame(webContents && webContents.mainFrame));
      });
    }
  }
  wc.on('context-menu', (_ev, params) => {
    if (!isDashboardFrame(wc.mainFrame)) return;
    const hasSelection = Boolean(params && params.selectionText && params.selectionText.trim());
    const isEditable = Boolean(params && params.isEditable);
    if (!isEditable && !hasSelection) return;
    const flags = (params && params.editFlags) || {};
    const template = isEditable
      ? [
          {label: lang.text('Cut'), role: 'cut', enabled: Boolean(flags.canCut)},
          {label: lang.text('Copy'), role: 'copy', enabled: Boolean(flags.canCopy)},
          {label: lang.text('Paste'), role: 'paste', enabled: Boolean(flags.canPaste)},
          {type: 'separator'},
          {label: lang.text('Select All'), role: 'selectAll', enabled: Boolean(flags.canSelectAll)},
        ]
      : [
          {label: lang.text('Copy'), role: 'copy', enabled: true},
        ];
    Menu.buildFromTemplate(template).popup({window: BrowserWindow.fromWebContents(wc) || undefined});
  });
});
