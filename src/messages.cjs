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
  return value;
}
module.exports=translate;
