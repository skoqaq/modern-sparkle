const fs=require('node:fs').promises;
const path=require('node:path');
const same=(a,b)=>path.resolve(a).toLowerCase()===path.resolve(b).toLowerCase();
async function exists(p){try {await fs.lstat(p);return true}catch(error){if(error.code==='ENOENT')return false;throw error}}
async function link(target,alias){
  try {await fs.symlink(target,alias,'dir')}
  catch(error){
    if(error.code==='EPERM') {try {await fs.symlink(target,alias,'junction')} catch(inner){if(inner.code!=='EEXIST')throw inner}}
    else if(error.code!=='EEXIST')throw error;
  }
}
async function ensure(config,profiles,home) {
  const alias=path.join(home,'.config','mihomo');
  const destination=path.join(alias,'profiles');
  const wanted=await fs.realpath(profiles);
  if(!await exists(alias) && same(profiles,path.join(config,'profiles'))) {
    await fs.mkdir(path.dirname(alias),{recursive:true});
    await link(config,alias);
  }
  if(!await exists(destination)){
    await fs.mkdir(alias,{recursive:true});
    await link(wanted,destination);
  }
  if(!same(await fs.realpath(destination),wanted)) throw Error('An existing Mihomo profiles directory points elsewhere. CFW will use its configured Profiles folder.');
  return destination;
}
module.exports={ensure};
