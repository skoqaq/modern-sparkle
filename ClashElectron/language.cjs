const translate=require('./messages.cjs');
const brand='CFW Mihomo '+require('./edition.json');
const moment=require('moment');
require('moment/locale/zh-cn');
const {ipcRenderer}=require('electron');
let state={locale:localStorage.getItem('cfw.language')==='zh-CN'?'zh-CN':'en'};
function apply(){
  document.documentElement.lang=state.locale;
  moment.locale(state.locale==='zh-CN'?'zh-cn':'en');
  ipcRenderer.send('cfw-language',state.locale);
}
apply();
function text(value){return translate(value,state.locale)}
function menu(entries){return entries.map(e=>({...e,text:text(e.text)}))}
function dialog(options){
  if(typeof options==='string')return text(options);
  if(!options || typeof options!=='object') return options;
  const result={...options};
  for(const key of ['title','message','hint','content','html','placeholder'])if(key in result)result[key]=text(result[key]);
  for(const key of ['items','buttons'])if(Array.isArray(result[key]))result[key]=result[key].map(text);
  if(Array.isArray(result.data))result.data=result.data.map(field=>({...field,name:text(field.name),placeholder:text(field.placeholder)}));
  return result;
}
function messageBox(options){return translate.messageBox(options,state.locale,brand)}
function select(locale,root){
  localStorage.setItem('cfw.language',locale);
  state.locale=locale;
  apply();
  function refresh(vm){vm._staticTrees=null;vm.$forceUpdate();vm.$children.forEach(refresh)}
  refresh(root);
}
module.exports={text,menu,dialog,messageBox,select,bind(Vue){state=Vue.observable(state)},get locale(){return state.locale}};
