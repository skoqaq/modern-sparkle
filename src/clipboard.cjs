const {clipboard, ipcMain} = require('electron');
const path = require('node:path');
const {fileURLToPath} = require('node:url');

const dashboard = path.join(__dirname, 'index.html');
ipcMain.handle('cfw-clipboard', (event, action, text) => {
  const frame = event.senderFrame;
  if (!frame || frame !== event.sender.mainFrame || !frame.url.startsWith('file:') ||
      path.resolve(fileURLToPath(frame.url)) !== dashboard) throw Error('Unknown clipboard caller');
  if (action === 'read') return clipboard.readText();
  if (action === 'write' && typeof text === 'string') return clipboard.writeText(text);
  throw Error('Unknown clipboard action');
});
