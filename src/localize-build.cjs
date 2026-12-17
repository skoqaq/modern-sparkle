// Rewrite presentation strings at their original call sites so API keys and user data keep their meaning.
const fs=require('node:fs');
const path=require('node:path');
const dir=process.argv[2];
const parser=require(require.resolve('@babel/parser',{paths:[dir]}));
const words=require('./zh-CN.json');
function transform(file,main){
  const source=fs.readFileSync(file,'utf8'), edits=new Map();
  function wrap(node,method='text'){
    if(!edits.has(node.start))edits.set(node.start,{end:node.end,method});
  }
  function display(node){
    if(!node)return;
    switch(node.type){
      case 'StringLiteral':if(Object.hasOwn(words,node.value.trim().replace(/\s+/g,' ')))wrap(node);break;
      case 'BinaryExpression':if(node.operator==='+'){display(node.left);display(node.right)}break;
      case 'ConditionalExpression':display(node.consequent);display(node.alternate);break;
      case 'ArrayExpression':node.elements.forEach(display);break;
      case 'CallExpression':
        if(node.callee.property?.name==='concat'){display(node.callee.object);node.arguments.forEach(display)}
        if(node.callee.property?.name==='_s')display(node.arguments[0]);
        break;
    }
  }
  function visit(node,parent){
    if(!node?.type)return;
    if(node.type==='CallExpression'){
      const method=node.callee.property?.name;
      const [tag, options, children]=node.arguments;
      const classes=options?.properties?.find(prop=>prop.key?.name==='staticClass')?.value?.value;
      if(tag?.type==='StringLiteral' && classes?.split(/\s+/).includes('icon') && children?.type==='ArrayExpression'){
        // Material Icons render text ligatures. Keep their names while translating the tooltip.
        visit(options,node);
        return;
      }
      if(method==='_v')node.arguments.forEach(arg=>{if(arg.type!=='StringLiteral'||!['info','warning','error','close'].includes(arg.value.trim()))display(arg)});
      if(['$select','$input','$alert'].includes(method)&&node.arguments[0]){wrap(node.arguments[0],'dialog');return}
      if(method==='$menu' && node.arguments[0]){wrap(node.arguments[0],'menu');return}
    }
    if(node.type==='ObjectProperty'){
      const key=node.key.name;
      if(main?['label','title','message','buttons'].includes(key):['hint','placeholder','title','text','items'].includes(key)){
        // State records use title as a stable identifier. Only renderer attrs are presentation values.
        if(main || parent?.properties && attrObjects.has(parent))display(node.value);
      }
      if(!main && key==='attrs')attrObjects.add(node.value);
    }
    for(const value of Object.values(node)){
      if(Array.isArray(value))value.forEach(n=>visit(n,node));
      else if(value?.type)visit(value,node);
    }
  }
  const attrObjects=new WeakSet();
  visit(parser.parse(source,{sourceType:'script'}).program);
  let result=source;
  for(const [start,{end,method}] of [...edits].sort((a,b)=>b[0]-a[0])){
    result=result.slice(0,start)+'CfwLanguage.'+method+'('+result.slice(start,end)+')'+result.slice(end);
  }
  fs.writeFileSync(file,result);
}
transform(path.join(dir,'dist/electron/renderer.js'),false);
transform(path.join(dir,'dist/electron/main.js'),true);
