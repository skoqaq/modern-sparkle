const words=require('./zh-CN.json');
function translate(value,locale){
  if(locale!=='zh-CN'||typeof value!=='string')return value==='国庆中秋'?'Holiday':value;
  const raw=value.trim(), key=raw.replace(/\s+/g,' ');
  if(Object.hasOwn(words,key))return value.replace(raw,()=>words[key]);
  if(/^It might take a while\.\s+The APP will be relaunched automatically\.\s+Current status:/.test(key))
    return '操作可能需要一些时间，完成后应用会自动重启。\n\n当前状态：'+translate(key.split(':').pop().trim(),locale);
  const failures=key.match(/^Fail to (install|uninstall|update) service$/);
  if(failures)return {install:'安装服务失败',uninstall:'卸载服务失败',update:'更新服务失败'}[failures[1]];
  const deletion=raw.match(/^Are you sure to delete "(.*)"\??$/s);
  if(deletion)return '确定删除“'+deletion[1]+'”吗？';
  const service=key.match(/^Make sure you have (updated|installed) Service Mode to control system proxy\.$/);
  if(service)return '请先'+(service[1]==='updated'?'更新':'安装')+'服务模式，然后才能控制系统代理。';
  const cert=raw.match(/^Failed verify the certificate for (.*?)\. This may be because the certificate is self-signed or the certificate authority is not recognized\. Do you want to trust this certificate\?$/s);
  if(cert)return '无法验证 '+cert[1]+' 的证书：证书可能是自签名的，或证书颁发机构不受认可。要信任此证书吗？';
  const failure=raw.match(/^Fail, error: ([\s\S]*)$/s);
  if(failure)return '失败，错误信息：'+failure[1];
  const success=raw.match(/^Success, result: ([\s\S]*)$/s);
  if(success)return '成功，结果：'+success[1];
  return value;
}
// Native message boxes. Electron turns these exact labels into OS-localized
// TaskDialog buttons (是(Y)/否(N) on zh-CN Windows), so an all-standard set
// must stay in English. Translating a mixed set would also lose Electron's
// default cancelId (first "cancel"/"no" label, else 0) and make Esc/X return
// "Yes", so recompute it from the original labels before translating.
const standardButtons=new Set(['OK','Yes','No','Cancel','Retry','Close']);
function messageBox(options,locale,brand){
  const source=options&&typeof options==='object'?options:{};
  const result={...source};
  result.title=brand;
  for(const key of ['message','detail','checkboxLabel'])
    if(typeof result[key]==='string')result[key]=translate(result[key],locale);
  const labels=Array.isArray(result.buttons)?result.buttons:[];
  if(labels.length&&!labels.every(label=>standardButtons.has(label))){
    result.buttons=labels.map(label=>translate(label,locale));
    const cancel=labels.findIndex(label=>/^(cancel|no)$/i.test(label));
    if(cancel>=0)result.cancelId=cancel;
  }
  return result;
}
module.exports=translate;
module.exports.messageBox=messageBox;
