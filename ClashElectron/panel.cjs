const runtime = require('./runtime.cjs');
const lang = require('./language.cjs');
const subconverter = require('./subconverter.cjs');
const backup = require('./backup.cjs');
const fs = require('node:fs');
const path = require('node:path');
const exec = require('node:util').promisify(require('node:child_process').execFile);
const {ipcRenderer, shell} = require('electron');
function controller(view) {
  for(let vm=view;vm;vm=vm.$parent) if(typeof vm.spawnClash==='function') return vm;
  throw Error('Core controller unavailable.');
}
module.exports = {
  data(){return {running:'',available:'',message:'',error:false,working:false,canRestore:fs.existsSync(runtime.previous),subconv:subconverter.status()}},
  async mounted(){try{this.running=(await controller(this).clashAxiosClient.get('/version')).data.version}catch{} this.subconv=subconverter.status();},
  methods:{
    async perform(operation){
      if(this.working)return;
      this.working=true;this.message='';this.error=false;
      try{
        const vm=controller(this);
        if(operation==='check'){
          const tag=await runtime.latest();
          this.available=tag!==this.running?tag:'';
          this.message=this.available?lang.text('Available')+' · '+tag:lang.text('Up to date');
        } else if(operation==='update'||operation==='rollback'){
          if(operation==='rollback' && !confirm(lang.text('Did you mean to restore the previous core?'))) return;
          await runtime.replaceCore(vm,operation==='update'?'Update':'Rollback',operation==='update'?this.available:undefined);
          this.running=(await vm.clashAxiosClient.get('/version')).data.version;
          this.available='';
          this.message='Mihomo '+this.running;
        }else if(operation==='restart'){
          await runtime.stop(vm);
          await runtime.start(vm);
          if(vm.profiles?.index>=0){const applied=await vm.refreshProfile();if(!applied.success)throw Error(applied.message);}
          this.running=(await vm.clashAxiosClient.get('/version')).data.version;
          this.message=lang.text('Core restarted');
        }else if(operation==='profiles'){
          const shared=await require('./profiles.cjs').ensure(vm.clashPath,vm.profilesPath,vm.userPath);
          this.message=lang.text('Subscription profiles shared at')+' '+shared+' · '+lang.text('Used by CFW 0.20.21, CFW Native and ClashModern; ~/.config/mihomo is a compatibility alias.');
        }else if(operation==='backup-export'){
          const saved=backup.exportBackup(vm.clashPath,vm.profilesPath);
          this.message=lang.text('Backup saved')+' · '+saved;
        }else if(operation==='backup-import'){
          const picked=await ipcRenderer.invoke('dialog','showOpenDialogSync',{properties:['openFile'],filters:[{name:'CFW Backup',extensions:['zip']}]});
          if(!Array.isArray(picked)||!picked[0])return;
          if(!confirm(lang.text('Restore replaces the current settings, subscription catalog and profile files with the backup contents. Continue?')))return;
          backup.importBackup(picked[0],vm.clashPath,vm.profilesPath);
          await runtime.stop(vm);
          await runtime.start(vm);
          if(typeof vm.refreshProfile==='function'&&vm.profiles?.index>=0){await vm.refreshProfile().catch(()=>{});}
          this.message=lang.text('Backup restored');
        }else if(operation==='test'){
          await exec(runtime.core,['-t','-d',vm.clashPath],{windowsHide:true,timeout:60000});
          this.message=lang.text('Configuration is valid');
        }else if(operation==='flush-fakeip'){
          await vm.clashAxiosClient.post('/cache/fakeip/flush');
          this.message=lang.text('FakeIP cache flushed');
        }else if(operation==='flush-dns'){
          await vm.clashAxiosClient.post('/cache/dns/flush');
          this.message=lang.text('DNS cache flushed');
        }else if(operation==='subconv-open'){
          const info=await subconverter.start(vm.userPath);
          this.subconv=info;
          await runtime.openExternal(info.url);
          this.message=lang.text('Subconverter running at')+' '+info.url;
        }else if(operation==='subconv-stop'){
          this.subconv=subconverter.stop();
          this.message=lang.text('Subconverter stopped');
        }else{
          const error=await shell.openPath(operation==='logs'?path.join(vm.clashPath,'logs'):vm.clashPath);
          if(error)throw Error(error);
        }
      }catch(error){this.error=true;this.message=error.stderr?.trim() || error.stdout?.trim() || error.message}
      finally{this.working=false;this.canRestore=fs.existsSync(runtime.previous);this.subconv=subconverter.status();}
    }
  },
  render(h){
    const t=lang.text;
    const button=(label,action,primary=false)=>h('button',{class:primary?'primary-action':null,attrs:{type:'button',disabled:this.working},on:{click:()=>this.perform(action)}},t(label));
    const section=(title,items)=>h('section',{class:'operation-section'},[h('h2',t(title)),...items]);
    return h('div',{attrs:{id:'main-about-view'},class:'maintenance-view'},[
      section('Core updates',[
        h('p',{class:'core-version-line'},[
          t('Running core'),' · ',this.running?'Mihomo '+this.running:t('Unknown'),
          this.available?h('span',{class:'core-available-badge'},t('Available')+' · '+this.available):null
        ]),
        h('div',{class:'action-row'},[
          button('Check for updates','check',!this.available),
          this.available?button('Install update','update',true):null,
          this.canRestore?button('Restore previous core','rollback'):null
        ])
      ]),
      section('Core & Profiles',[
        h('div',{class:'action-row'},[
          button('Validate configuration','test'),
          button('Restart core','restart'),
          button('Open core logs','logs'),
          button('Open configuration folder','dir'),
          button('Link subscription profiles','profiles'),
          button('Export backup','backup-export'),
          button('Import backup','backup-import'),
          button('Flush FakeIP','flush-fakeip'),
          button('Flush DNS','flush-dns'),
          this.subconv.available?button(this.subconv.running?'Open Subconverter':'Local Subconverter','subconv-open'):null,
          this.subconv.running?button('Stop Subconverter','subconv-stop'):null
        ])
      ]),
      section('Language',[h('select',{attrs:{'aria-label':t('Language')},domProps:{value:lang.locale},on:{change:e=>lang.select(e.target.value,this.$root)}},[
        h('option',{attrs:{value:'en'}},'English'),h('option',{attrs:{value:'zh-CN'}},'简体中文')
      ])]),
      h('small',t('MiSans typeface by Xiaomi.')),
      (this.working || this.message)?h('p',{class:['status-banner',{'is-error':this.error}],attrs:{role:'status','aria-live':'polite'}},this.working?t('Working…'):t(this.message)):null
    ]);
  }
};
