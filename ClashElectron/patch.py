"""Apply changes to the Prettier-formatted CFW 0.20.21 application bundles."""

import ast
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

src = Path(__file__).resolve().parent
app = Path(sys.argv[1])
edition = sys.argv[2]
dst = app / "dist/electron"
assert edition in ("Classic", "MIUIX")
brand = f"CFW Mihomo {edition}"
if len(sys.argv) > 6:
    manifest = app / "package.json"
    package = json.loads(manifest.read_text(encoding="utf-8"))
    package["version"] = sys.argv[6]
    manifest.write_text(json.dumps(package, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
s = Path(sys.argv[3]).read_text(encoding="utf-8")
main = Path(sys.argv[4]).read_text(encoding="utf-8")


def block(start, end, repl, offset=0):
    global s
    a = s.index(start, offset)
    b = s.index(end, a)
    s = s[:a] + repl + s[b:]


def once(a, b):
    global s
    assert s.count(a) == 1, a
    s = s.replace(a, b)


def lint_anchors(source):
    """Check every anchor against the pristine staged bundle before patching.

    The anchors stay next to their replacement logic; reading them from the AST
    gives a single preflight pass that reports every stale anchor at once
    instead of failing on the first one during mutation.
    """
    tree = ast.parse(Path(__file__).read_text(encoding="utf-8"))
    anchors = []
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.Call)
            and isinstance(node.func, ast.Name)
            and node.func.id == "once"
            and node.args
            and isinstance(node.args[0], ast.Constant)
            and isinstance(node.args[0].value, str)
        ):
            anchors.append((node.lineno, node.args[0].value))
    for node in ast.walk(tree):
        if (
            isinstance(node, ast.For)
            and isinstance(node.target, ast.Name)
            and node.target.id == "call"
            and isinstance(node.iter, (ast.Tuple, ast.List))
        ):
            for elt in node.iter.elts:
                if isinstance(elt, ast.Constant) and isinstance(elt.value, str):
                    anchors.append((elt.lineno, elt.value))
    stale = []
    for line, anchor in anchors:
        count = source.count(anchor)
        if count != 1:
            preview = anchor[:72].replace("\n", "\\n")
            stale.append(f"  line {line}: expected 1 occurrence, found {count}: {preview!r}")
    if stale:
        raise SystemExit(f"patch.py: {len(stale)} stale anchor(s) against the staged bundle:\n" + "\n".join(stale))


lint_anchors(s)

# The subscription header can supply an expiration time independently of its quota.
block("          subInfoArr: function", "          pasteURL:", "")
block(
    "                                      e.subInfoArr(t.subInfo || {})",
    '\n                                    ]),\n                                    e._v(" "),',
    "                                      CfwSubscriptionInfo(e.$createElement, t.subInfo, e.now, b.j) || e._e(),",
)
once(
    """                            e._l(new Array(20), function (e, t) {
                              return i("i", { key: "hidden" + t });
                            }),""",
    "",
)
once('var t = "local file";', 'var t = CfwLanguage.text("Local file");')
once('n || "empty host"', 'n || CfwLanguage.text("Empty host")')
once('return "missing file";', 'return CfwLanguage.text("Missing file");')
block(
    "          preDownloadAds: function",
    "          profileUpdater:",
    "          preDownloadAds: async function () {},\n",
)
block(
    "          checkForUpdate: function", "          loadConfData:", "          checkForUpdate: async function () {},\n"
)
once('{ title: "Feedback", path: "/home/about" }', '{ title: "Core", path: "/home/about" }')
# Native message boxes: the shared renderer helper injects the upstream title
# into every dialog, so route its argument through CfwLanguage once instead of
# wrapping each of the 15 call sites. Same for the General page wordmark.
once('_({ title: "Clash for Windows" }, t)', "CfwLanguage.messageBox(t)")
once('e._v("Clash for Windows")', f'e._v("{brand}")')
a = s.index("      components: { LazyImageView: n }")
a = s.rindex("    ((r = {", 0, a)
b = s.index("      (t.default = r.exports));", a) + len("      (t.default = r.exports));")
s = s[:a] + "    t.default = require('./panel.cjs');" + s[b:]
once('l()(i, C.g, "clash-win64.exe")', 'l()(i, C.g, "mihomo.exe")')
a = s.index("          fetchCoreVersion: function")
b = s.index("          },\n        },", a) + len("          },")
s = (
    s[:a]
    + """          async fetchCoreVersion() {
            const client = this.clashAxiosClient;
            const version = await CfwRuntime.version(client);
            if (!this._isDestroyed && client === this.clashAxiosClient)
              this.clashCoreVersion = version ? 'Meta.Core ' + version : 'Meta.Core';
            const st = await CfwRuntime.service.state().catch(()=>0);
            if (this._isDestroyed) return;
            this.serviceHealthy = !this.isLocalMode && st === 4;
            this.serviceNeedUpdate = CfwRuntime.service.needsUpdate(this.clashPath);
            clearTimeout(this._serviceCheckTimer);
            if (!this.isLocalMode && st === 2) {
              this._serviceCheckTimer = setTimeout(() => {
                if (!this._isDestroyed) this.fetchCoreVersion();
              }, 500);
            }
          },"""
    + s[b:]
)
once('          clashCoreVersion: "",', '          clashCoreVersion: "Meta.Core",')
once(
    'e._s(e.clashCoreVersion) +\n                                " (" +\n                                e._s(e.controllerPort) +\n                                ")\\n        "',
    'e._s(e.clashCoreVersion) +\n                                "\\n        "',
)
once(
    "t.setupComponent(),\n                        setTimeout(t.setupSwitches",
    "t.fetchCoreVersion(), t.setupComponent(),\n                        setTimeout(t.setupSwitches",
)
once(
    "e.settings.randomMixedPort =\n                                      !e.settings.randomMixedPort;",
    'e.$set(e.settings,"randomMixedPort",!e.settings.randomMixedPort);',
)
once(
    "0 <= +e &&\n                                    +e <= 65353",
    "0 <= +e &&\n                                    +e <= 65535",
)
s = s.replace("0 to 65353", "0 to 65535")
block(
    "          openCmdWithProxy: function",
    "          handleEditMixedPort:",
    """          async openCmdWithProxy() {
            const items = ["CMD", "PowerShell", "Windows Terminal", "Copy Commands Only"];
            let choice;
            try { choice = await this.$select({title:"Open terminal with proxy set up",message:"Select a terminal",items,checkList:[{key:CfwLanguage.text("run as admin"),value:false}]}); }
            catch { return; }
            const [index,checks] = choice;
            if (index === 3) return this.handlePortClick();
            try { await CfwRuntime.windows('Terminal',{terminal:items[index],port:this.port,admin:!!checks[0].value}); }
            catch (error) { this.$alert({content:error.message}); }
          },
""",
)
block(
    "          setupTapDevice: function",
    "          spawnTun2socks:",
    """          setupTapDevice(install=true) {
            const info = p.a.get(E.a.TAP_INFO) || {};
            return CfwRuntime.windows(install ? 'TapInstall' : 'TapRemove', {
              ip:info.ip || '10.0.0.1', subnet:info.subnet || '255.255.255.0', gateway:info.gateway || '10.0.0.0'
            });
          },
""",
)
# The original firewall helpers identify every edition with the same description.
a = s.index('      f = "Work with Clash for Windows."')
b = s.index("\n  },\n  function", a)
s = (
    s[:a]
    + """      m = async () => (await CfwRuntime.windows('FirewallStatus')) === 'true',
      v = () => CfwRuntime.windows('FirewallAdd'),
      b = () => CfwRuntime.windows('FirewallRemove');"""
    + s[b:]
)
once("pasteURL: function () {", "pasteURL: async function () {")
once("M.clipboard.readText()", 'await M.ipcRenderer.invoke("cfw-clipboard","read")')
once("A.clipboard.writeText(r)", 'A.ipcRenderer.invoke("cfw-clipboard","write",r)')
once(
    'i(26).clipboard.writeText("".concat(n, ".yaml"))',
    'i(26).ipcRenderer.invoke("cfw-clipboard","write","".concat(n, ".yaml"))',
)
once("v.clipboard.writeText(e)", 'v.ipcRenderer.invoke("cfw-clipboard","write",e)')
once("copyPayload: function (e) {", "copyPayload: async function (e) {")
once("p.clipboard.writeText(e.value)", 'await p.ipcRenderer.invoke("cfw-clipboard","write",e.value)')
block(
    "          handlePortClick: function",
    "          autoFix:",
    """          async handlePortClick() {
            const items=["CMD","PowerShell","Custom"];
            const choice=await this.$select({title:"Copy proxy setting commands",message:"Select a terminal",items}).catch(()=>null);
            if(choice===null || choice===undefined) return;
            const index=Array.isArray(choice)?choice[0]:choice;
            const proxy='http://127.0.0.1:'+this.port;
            let command;
            if(index===0) command='set "http_proxy='+proxy+'" & set "https_proxy='+proxy+'"';
            if(index===1) command='$Env:http_proxy="'+proxy+'";$Env:https_proxy="'+proxy+'"';
            if(index===2){
              const key=E.a.SYSTEM_PROXY_COMMAND;
              const defaultCommand='export https_proxy=http://127.0.0.1:%mixedPort%;export http_proxy=http://127.0.0.1:%mixedPort%;export all_proxy=socks5://127.0.0.1:%mixedPort%';
              const result=await this.$input({title:"Copy Command",data:[{name:"",key:"command",value:N.a.get(key)||defaultCommand}]}).catch(()=>null);
              if(!result)return;
              N.a.put(key,result.command);
              const interfaces=Object(I.b)();
              command=result.command.replaceAll('%mixedPort%',this.port).replace(/%([^%]+)%/g,(_,name)=>interfaces.find(i=>i.name===name)?.address||'');
            }
            if(command){
              await A.ipcRenderer.invoke("cfw-clipboard","write",command);
              Object(P.i)("Commands have been copied to Clipboad!", command, true);
            }
          },
""",
)
once("          serviceNeedUpdate: !1,", "          serviceNeedUpdate: !1, serviceHealthy:false,")
once(
    """        clashPath: function () {
          this.serviceNeedUpdate = q();
        },""",
    """        clashPath: function () {
          this.serviceNeedUpdate = q();
        },
        isLocalMode: function () {
          this.fetchCoreVersion();
        },""",
)
once("color: e.isLocalMode", "color: e.isLocalMode || !e.serviceHealthy || e.clashStatus !== O.a.CONNECTED")
a = s.index(
    '    function n(e) {\n      return new Promise(function (t, i) {\n        Object(b.exec)(e, { name: "ClashforWindows" }'
)
b = s.index("\n  },\n  function (e, t, i)", a)
s = (
    s[:a]
    + """    i.r(t);
    const states={Active:Symbol(),Inactive:Symbol(),NonExistent:Symbol(),Unknown:Symbol()};
    const folder=()=>i(52).a.state.app.clashPath;
    t.status=states;
    t.statusService=async()=>await CfwRuntime.service.state()===4?states.Active:states.Inactive;
    t.installService=()=>CfwRuntime.service.install(folder());
    t.uninstallService=()=>CfwRuntime.service.remove(folder());
    t.updateService=()=>CfwRuntime.service.update(folder());
    t.needUpdate=()=>CfwRuntime.service.needsUpdate(folder());"""
    + s[b:]
)
block(
    "          killClashCore: function",
    "          handlerRestartClash:",
    "          killClashCore: function () {return CfwRuntime.stop(this)},\n",
)
block(
    "          spawnClash: function",
    "          sudoRunBAT:",
    """          async spawnClash() {
            try { await CfwRuntime.start(this); this.setClashStatus({status:await this.getClashStatus()}); }
            catch(error){ P.error(error); this.setClashStatus({status:f.a.DISCONNECTED}); }
          },
""",
)
once(
    """                        (c = p.a.get(E.a.LAST_CLASH_PID)) &&
                          e.killSpawned({ pid: c }),""",
    "",
)
once(
    "this.localCopy(V.basename(n.path), V.resolve(n.path));",
    "const filePath=M.webUtils.getPathForFile(n); if(filePath)this.localCopy(V.basename(filePath), V.resolve(filePath));",
)
once(
    "            reloadElectron: function () {\n              return a()(",
    """            reloadElectron: async function () {
              let owner=this; while(owner && !owner.killClashCore)owner=owner.$parent;
              if(owner) await owner.killClashCore();
              return a()(""",
)
once("      u.a.mixin({", "      CfwLanguage.bind(u.a),\n      u.a.mixin({")
a = s.index("components: { Hint: n.a, ConnectionInfoView: r }")
s = s[:a] + s[a:].replace('searchText: "",', 'searchText: "", query:"", top:0, viewHeight:700,', 1)
a = s.index("components: { Hint: n.a, ConnectionInfoView: r }")
block(
    "            searchTextReg: function",
    "          },\n        ),\n        methods:",
    """            rows(){return CfwConnections.snapshot(this.data.connections||[],this.lastData.connections||[])},
            sorted(){return CfwConnections.sorted(this.rows,this.labelSelected,this.isReverse)},
            orderedConnections(){return CfwConnections.filter(this.sorted,this.query)},
            firstRow(){return Math.max(0,Math.min(this.orderedConnections.length-1,Math.floor(this.top/54)-5))},
            visibleRows(){return this.orderedConnections.slice(this.firstRow,this.firstRow+Math.ceil(this.viewHeight/54)+11)},
""",
    a,
)
a = s.index("components: { Hint: n.a, ConnectionInfoView: r }")
s = s[:a] + s[a:].replace(
    "        watch: {",
    """        mounted(){this.resize=new ResizeObserver(()=>this.viewHeight=this.$refs.viewport.clientHeight);this.resize.observe(this.$refs.viewport)},
        beforeDestroy(){clearTimeout(this.searchTimer);this.resize?.disconnect();this.closeStream()},
        watch: {
          searchText(value){clearTimeout(this.searchTimer);this.searchTimer=setTimeout(()=>{this.query=value;this.top=0;if(this.$refs.viewport)this.$refs.viewport.scrollTop=0},100)},""",
    1,
)
once(
    "((t = JSON.parse(t)), (e.lastData = e.data), (e.data = t));",
    "if(e.client===this){t=JSON.parse(t);e.lastData=e.data;e.data=Object.freeze({...t,connections:t.connections||[]})}",
)
once(
    """                { staticClass: "scroll-view" },
                e._l(e.orderedConnections, function (t) {""",
    """                { staticClass: "scroll-view",ref:"viewport",on:{scroll:ev=>{e.top=ev.target.scrollTop}} },
                [i("div",{style:{height:(54*e.firstRow)+"px"}}),...e._l(e.visibleRows, function (t) {""",
)
a = s.index("...e._l(e.visibleRows")
s = s[:a] + s[a:].replace(
    "                }),\n                0,",
    '                }),i("div",{style:{height:(54*Math.max(0,e.orderedConnections.length-e.firstRow-e.visibleRows.length))+"px"}})],\n                0,',
    1,
)
# Proxy list navigation. Upstream scrolled with `$refs.list[e].offsetTop - 120`:
# v-for ref arrays keep creation order (so keyed moves desync them from
# proxyInMode) and offsetTop is measured against an offsetParent that is not the
# `.scroll-view`, so clicks landed on the wrong group or had no effect. Measure
# from viewport rects against the scroll container and index groups by DOM order
# (scroll.cjs contentChildren skips the mini navigator, which is a sibling
# inside the same `.scroll-view`).
block(
    "          handleListScroll: function () {",
    "          handleProxyRightClick: function (e, t) {",
    """          handleListScroll: function () {
            this.isScrolling = !0;
            var e = this.$refs["mixin-scroll-content"];
            if (e) {
              var t = CfwScroll.contentChildren(e, ".proxy-list"),
                i = CfwScroll.activeIndex(t, e, 8);
              this.topItemIndex = i;
              this.topProxyIndex = t[i]
                ? CfwScroll.activeIndex(
                    t[i].querySelectorAll(".proxy-item"),
                    e,
                    8,
                  )
                : 0;
            }
            return this.debounceScroll();
          },
""",
)
block(
    "          saveShowSecIdxs: function () {",
    "          switchHideTimeout: function (e) {",
    """          saveShowSecIdxs: function () {
            v.a.put(b.a.PROXY_SHOW_SEC_IDXS, this.showSecIdxs);
          },
          handleNavigatToGroup: function (e) {
            (this.showSecIdxs.includes(e) || this.showSecIdxs.push(e),
              (this.groupBlinkIndex = e));
            var t = this.$refs["mixin-scroll-content"];
            this.$nextTick(function () {
              var i = t && CfwScroll.contentChildren(t, ".proxy-list")[e];
              i && (t.scrollTop = CfwScroll.revealOffset(i, t, 8));
            });
          },
          scrollToSelected: function (e) {
            this.proxyBlinkIndex = e;
            var t = (this.$refs["selected".concat(e)] || [])[0],
              i = this.$refs["mixin-scroll-content"];
            if (!t || !i) return;
            var n = CfwScroll.contentTop(t, i) - 160;
            (n < i.scrollTop || n > i.scrollTop + i.clientHeight - 200) &&
              this.$nextTick(function () {
                i.scrollTop = CfwScroll.revealOffset(t, i, 160);
              });
          },
""",
)
block(
    "          switchVisiable: function (e) {",
    "          nodeHint: function (e) {",
    """          switchVisiable: function (e) {
            var t = this.$refs["mixin-scroll-content"],
              i = t && CfwScroll.contentChildren(t, ".proxy-list")[e],
              n = i && i.children[0];
            if (this.showSecIdxs.includes(e)) {
              this.showSecIdxs = this.showSecIdxs.filter(function (t) {
                return t !== e;
              });
              this.$nextTick(function () {
                if (!t || !n) return;
                var i = n.children[0],
                  o = n.children[1];
                if (!i || !o) return;
                CfwScroll.contentTop(i, t) > CfwScroll.contentTop(o, t) &&
                  (t.scrollTop = CfwScroll.revealOffset(n, t, 8));
              });
            } else this.showSecIdxs.push(e);
            this.saveShowSecIdxs();
          },
""",
)
# The profile editor's section navigator uses the same offsetTop-based jump.
# Its scroller lists plain section wrappers followed by the navigator, so
# contentChildren without a selector skips the navigator and keeps DOM order.
block(
    """          handleNavigatToGroup: function (e) {
            var t = this.$refs["mixin-scroll-content"],
              i = t.children[e];
            this.$nextTick(function () {
              t.scrollTop = i.offsetTop - 110;
            });
          },
          cancelExternalEdit: function () {""",
    "          edit: function (e) {",
    """          handleNavigatToGroup: function (e) {
            var t = this.$refs["mixin-scroll-content"];
            this.$nextTick(function () {
              var i = t && CfwScroll.contentChildren(t)[e];
              i && (t.scrollTop = CfwScroll.revealOffset(i, t, 8));
            });
          },
          cancelExternalEdit: function () {
            P && P();
          },
""",
)
# Localize only product-owned text. Profile names, connection data and rule payloads can contain arbitrary words.
dictionary = json.loads((src / "zh-CN.json").read_text(encoding="utf-8"))
literal = r'"(?:[^"\\]|\\.)*"'


def localize(match):
    value = json.loads(match[2]).strip()
    return match[1] + "CfwLanguage.text(" + match[2] + ")" + match[3] if value in dictionary else match[0]


s = re.sub(r"(\b(?:placeholder|hint):\s*)(" + literal + r")()", localize, s)
once("e._v(e._s(t.title)),", "e._v(CfwLanguage.text(t.title)),")
once('e._s(e.isPause ? "Resume" : "Pause")', 'CfwLanguage.text(e.isPause ? "Resume" : "Pause")')
once(
    "                        e.initProfilesFolder(),",
    '                        e.initProfilesFolder(),\n                        !e.portableMode && require("./profiles.cjs").ensure(e.clashPath,e.profilesPath,e.userPath).catch(err=>P.warn(err.message)),',
)
once("new v(i))", 'new v(i).on("error",function(error){console.debug("Core stream:",error.message)}))')
once(
    'baseURL: "http://127.0.0.1:".concat(i, "/"),',
    'baseURL: "http://127.0.0.1:".concat(i, "/"),adapter:"http",proxy:false,',
)
block(
    "                        (function (e) {\n                          var t =\n                              1 < arguments.length && void 0 !== arguments[1]\n                                ? arguments[1]\n                                : {},",
    "                    case 4:",
    """                        CfwSubscriptionFetch.fetch(
                          i,
                          { cancelToken: n },
                          o,
                          l.a.state.app.settings,
                          p.a,
                          l.a.state.app.clashPath
                        )
                      );
                    """,
)
once(
    """                      try {
                        (_ =
                          null === (v = Object(S.parse)(k)) ||
                          void 0 === v ||
                          null === (b = v.parameters) ||
                          void 0 === b
                            ? void 0
                            : b.filename) && (d = _);
                      } catch (e) {}
                      if (
                        ((w = parseInt(N) || 0),""",
    """                      d = CfwSubscriptionFetch.extractFilename(k, d);
                      if (
                        ((w = CfwSubscriptionFetch.clampInterval(N)),""",
)
once(
    """                    case 22:
                      if (
                        ((D = e.sent),""",
    """                    case 22:
                      if (
                        ((D = CfwSubscriptionFetch.validateYaml(e.sent, p.a)),""",
)
once("e._s(e.statusHint)", "CfwLanguage.text(e.statusHint)")
once(
    "          setFont: function (e) {",
    '          setFont: function (e) {\n            const custom=this.settings?.fontFamily; if(custom)document.documentElement.style.setProperty("--cfw-custom-font",custom);else document.documentElement.style.removeProperty("--cfw-custom-font");',
)
once("e._s(e.upperCaseFirstLetter(t))", "CfwLanguage.text(e.upperCaseFirstLetter(t))")
once("e._s(e.getBtnText)", "CfwLanguage.text(e.getBtnText)")
a = s.index(
    "buttonText: function () {", s.index("searchTextReg: function", s.index("t.default = require('./panel.cjs')"))
)
s = s[:a] + s[a:].replace("e._s(e.buttonText)", "CfwLanguage.text(e.buttonText)", 1)
once('e._v("mode: " + e._s(e.mode))', 'e._v(CfwLanguage.text("mode: ") + CfwLanguage.text(e.mode))')
once('text: e.settings.interfaceName || "Select"', 'text: e.settings.interfaceName || CfwLanguage.text("Select")')
once('suffix: "lines"', 'suffix: CfwLanguage.text("lines")')
once("e._s(e.autoLaunchHint)", "CfwLanguage.text(e.autoLaunchHint)")
once("e._s(e.logLevel)", "CfwLanguage.text(e.logLevel)")
a = s.index('staticClass: "item-key"')
s = s[:a] + s[a:].replace("e._s(t)", "CfwLanguage.text(t)", 1)
once(
    "    function n(e, t, ...i) {\n      return (function (e, t)",
    "    function n(e, t, ...i) {\n      t=CfwLanguage.text(t);\n      return (function (e, t)",
)
once("e.orderedConnections.map(function (t)", "CfwConnections.filter(e.sorted,e.searchText).map(function (t)")
# The upstream PAC listener is the only consumer of Koa.
once('e.exports = require("koa");', 'e.exports = require("./pac-server.cjs");')
pac_start = s.index("(i = new q()).use(")
pac_end = s.index('i.listen(t, "127.0.0.1"),', pac_start)
once(
    s[pac_start:pac_end],
    """(i = q(() => ({
                      template: $.a.state.app.settings.pacContentText ?? K.a,
                      port: $.a.getters.mixedPort,
                    }))),
                    """,
)
once(
    'e.exports = require("get-port");',
    'const getPort=require("get-port");e.exports=Object.assign(options=>getPort({host:"127.0.0.1",...options}),getPort);',
)
once(
    """'powershell.exe -ExecutionPolicy Bypass -Command "'.concat(""",
    """('"' + CfwShell + '" -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "').concat(""",
)
for call in (
    "r.shell.openExternal(e)",
    "A.shell.openExternal(r)",
    "M.shell.openExternal(this.url)",
    "M.shell.openExternal(e)",
    "v.shell.openExternal(e)",
    "s.shell.openExternal(e)",
):
    once(call, "CfwRuntime.openExternal(" + call.split("(", 1)[1])
s = (
    "const CfwSubscriptionInfo=require('./subscription-info.cjs'), CfwSubscriptionFetch=require('./subscription-fetch.cjs'), CfwRuntime=require('./runtime.cjs'), CfwConnections=require('./connections.cjs'), CfwLanguage=require('./language.cjs'), CfwScroll=require('./scroll.cjs');\n"
    "const CfwShell=(()=>{try{const p=require('path').join(process.env.ProgramW6432||process.env.ProgramFiles||'','PowerShell','7','pwsh.exe');return require('fs').existsSync(p)?p:'powershell.exe'}catch{return 'powershell.exe'}})();\n"
) + s
(dst / "renderer.js").write_text(s, encoding="utf-8")
main = main.replace('          preload: w.resolve(w.join(__dirname, "preload.js")),', "")
assert "          contextIsolation: !1," in main
main = main.replace(
    "          contextIsolation: !1,",
    '          contextIsolation: !1,\n          v8CacheOptions: "bypassHeatCheck",',
    1,
)
main = main.replace(
    'l.app.setAsDefaultProtocolClient("clash"),',
    '!l.app.commandLine.hasSwitch("user-data-dir") && l.app.setAsDefaultProtocolClient("clash"),',
)
main = main.replace(
    "    t = l.app.requestSingleInstanceLock();",
    f"""    if (!l.app.commandLine.hasSwitch('user-data-dir')) l.app.setPath('userData', w.join(l.app.getPath('appData'),'CFW Mihomo {edition}'));
    t = l.app.requestSingleInstanceLock();""",
)
main = main.replace("com.lbyczf.clashwin", f"local.moelab.cfwmihomo.{edition.lower()}")
main = main.replace(
    'icon: _() ? w.join(__static, "imgs", "icon_512.png") : void 0', 'icon: w.join(__static, "imgs", "icon_512.png")'
)
# Brand the remaining OS-visible surfaces: tray hover text, the crash dialog
# title, and the upstream certificate prompt (wrapped like the renderer ones).
assert main.count('.setToolTip("Clash for Windows")') == 1
main = main.replace('.setToolTip("Clash for Windows")', f'.setToolTip("{brand}")')
assert main.count('title: "Clash for Windows"') == 1
main = main.replace('title: "Clash for Windows"', f'title: "{brand}"')
cert_open = """l.dialog.showMessageBox({
                        type: "warning",
                        buttons: ["Trust", "Cancel"],
                        title: "Certificate Error",
                        message: "Failed verify the certificate for ".concat(
                          r,
                          ". This may be because the certificate is self-signed or the certificate authority is not recognized. Do you want to trust this certificate?",
                        ),
                      })"""
assert main.count(cert_open) == 1
main = main.replace(
    cert_open,
    """l.dialog.showMessageBox(
                        CfwLanguage.messageBox({
                          type: "warning",
                          buttons: ["Trust", "Cancel"],
                          title: "Certificate Error",
                          message: "Failed verify the certificate for ".concat(
                            r,
                            ". This may be because the certificate is self-signed or the certificate authority is not recognized. Do you want to trust this certificate?",
                          ),
                        }),
                      )""",
)
(dst / "main.js").write_text(
    "require('./clipboard.cjs');\nconst CfwLanguage=require('./main-language.cjs');\n" + main, encoding="utf-8"
)
for p in (
    [p for p in src.glob("*.cjs") if p.name != "localize-build.cjs"] + list(src.glob("*.css")) + [src / "zh-CN.json"]
):
    shutil.copy2(p, dst / p.name)
(dst / "edition.json").write_text(json.dumps(edition), encoding="utf-8")
html = (Path(sys.argv[5]) / "dist/electron/index.html").read_text(encoding="utf-8")
assert "<title>Clash for Windows</title>" in html
html = html.replace("<title>Clash for Windows</title>", f"<title>{brand}</title>", 1)
html = html.replace("<html>", '<html class="miuix">' if edition == "MIUIX" else "<html>")
styles = '<link rel="stylesheet" href="common.css">'
if edition == "MIUIX":
    styles += '<link rel="stylesheet" href="miuix.css">'
assert "</head>" in html
html = html.replace("</head>", styles + "</head>", 1)
(dst / "index.html").write_text(html, encoding="utf-8")

font_src = src.parent / "ClashNative/desktop/assets/MiSansVF.ttf"
if not font_src.exists() and os.environ.get("CFW_MISANS"):
    font_src = Path(os.environ["CFW_MISANS"])
assert font_src.is_file(), (
    f"Missing MiSans font: {font_src} (place it at ClashNative/desktop/assets/MiSansVF.ttf or set CFW_MISANS)"
)
emoji_font_src = src.parent / "ClashNative/desktop/assets/TwemojiMozilla.ttf"
fonts_dir = dst / "fonts"
fonts_dir.mkdir(parents=True, exist_ok=True)
wawoff2_js = src.parent / ".build/work/tools/node_modules/wawoff2/index.js"
if wawoff2_js.is_file():
    woff2_cache = src.parent / ".build/work/MiSansVF.woff2"
    if not woff2_cache.is_file() or woff2_cache.stat().st_mtime < font_src.stat().st_mtime:
        subprocess.run(
            [
                "node",
                "-e",
                (
                    "const fs=require('node:fs'),wa=require(process.argv[1]);"
                    "Promise.resolve(wa.compress(fs.readFileSync(process.argv[2])))"
                    ".then(b=>fs.writeFileSync(process.argv[3],Buffer.from(b)))"
                ),
                str(wawoff2_js),
                str(font_src),
                str(woff2_cache),
            ],
            check=True,
        )
    shutil.copy2(woff2_cache, fonts_dir / "MiSansVF.woff2")
    stale_ttf = fonts_dir / "MiSansVF.ttf"
    if stale_ttf.is_file():
        stale_ttf.unlink()
else:
    shutil.copy2(font_src, fonts_dir / "MiSansVF.ttf")
    stale_woff2 = fonts_dir / "MiSansVF.woff2"
    if stale_woff2.is_file():
        stale_woff2.unlink()
# Reuse the identical TwemojiMozilla--assets.ttf from the base bundle when present.
if (fonts_dir / "TwemojiMozilla--assets.ttf").is_file():
    stale_emoji = fonts_dir / "TwemojiMozilla.ttf"
    if stale_emoji.is_file():
        stale_emoji.unlink()
else:
    assert emoji_font_src.is_file(), f"Missing emoji font: {emoji_font_src}"
    shutil.copy2(emoji_font_src, fonts_dir / "TwemojiMozilla.ttf")
subprocess.run(["node", src / "localize-build.cjs", app], check=True)
# rolldown ships platform-specific native bindings; prefer the build tools copy
# (installed per-OS by prepare.ps1) and fall back to sub-web's node_modules.
rolldown_exp = next(
    (
        p
        for p in (
            src.parent / ".build/work/tools/node_modules/rolldown/dist/experimental-index.mjs",
            src.parent / "sub-web/node_modules/rolldown/dist/experimental-index.mjs",
        )
        if p.is_file()
    ),
    None,
)
if rolldown_exp is not None:
    minify_js = """
import fs from 'node:fs';
import { pathToFileURL } from 'node:url';
const [modPath, ...files] = process.argv.slice(1);
const { minifySync } = await import(pathToFileURL(modPath).href);
for (const file of files) {
  const code = fs.readFileSync(file, 'utf8');
  const res = minifySync(file, code, { compress: false, mangle: false, codegen: { removeWhitespace: true } });
  if (res.errors && res.errors.length) {
    console.error('Minify failed for', file, res.errors);
    process.exit(1);
  }
  fs.writeFileSync(file, res.code, 'utf8');
  console.log('Minified', file, code.length, '->', res.code.length);
}
"""
    subprocess.run(
        [
            "node",
            "--input-type=module",
            "-e",
            minify_js,
            str(rolldown_exp),
            str(dst / "renderer.js"),
            str(dst / "main.js"),
        ],
        check=True,
    )
for chk in (dst / "renderer.js", dst / "main.js"):
    subprocess.run(["node", "--check", str(chk)], check=True)
