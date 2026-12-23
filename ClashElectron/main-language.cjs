const {ipcMain}=require('electron');
const translate=require('./messages.cjs');
let language='en';
ipcMain.on('cfw-language',(event,locale)=>{
  if(event.senderFrame?.url.startsWith('file:'))language=locale==='zh-CN'?'zh-CN':'en';
});
module.exports={
  text:value=>translate(value,language),
  messageBox:options=>translate.messageBox(options,language,require('./edition.json')),
};
