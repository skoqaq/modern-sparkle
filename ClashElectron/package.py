import os
import shutil
import subprocess
import sys
from datetime import datetime
from pathlib import Path

src = Path(__file__).resolve().parent
root = src.parent
stage = root / os.environ.get("CFW_RUNTIME_STAGE", ".build/runtime")
work = root / ".build/work"
tools = work / "tools"
app = Path(os.environ.get("CFW_APP_BUILD", str(work / "app")))


def windows_path(path):
    if os.name == "nt":
        return str(Path(path).resolve())
    return subprocess.check_output(["wslpath", "-w", str(path)], text=True).strip()


def pwsh_exe():
    if os.name == "nt":
        found = shutil.which("pwsh")
        if found:
            return found
        candidate = r"C:\Program Files\PowerShell\7\pwsh.exe"
        if Path(candidate).is_file():
            return candidate
        raise SystemExit("PowerShell 7 (pwsh) is required")
    return "/mnt/c/Program Files/PowerShell/7/pwsh.exe"


# The release stays YYYY.mm; the internal version code is the build timestamp.
version_code = datetime.now().strftime("%Y%m%d-%H%M%S")
skip_sign = "--skip-sign" in sys.argv[1:]
no_inno = "--no-inno" in sys.argv[1:]
version_override = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--version=")), None)
arch = next((a.split("=", 1)[1] for a in sys.argv[1:] if a.startswith("--arch=")), "x64")
editions = [a for a in sys.argv[1:] if not a.startswith("--")]
for edition in editions or ["Classic", "MIUIX"]:
    version = version_override or "2026.12"
    subprocess.run(
        [
            sys.executable,
            src / "patch.py",
            app,
            edition,
            work / "cfw-render.js",
            work / "cfw-main.js",
            work / "original",
            version,
        ],
        check=True,
    )
    pwsh = pwsh_exe()
    editor = windows_path(tools / "node_modules/rcedit/bin/rcedit-x64.exe")
    branded = root / f".build/packages/CFWMihomo-{edition}.exe"
    reuse_branded = os.environ.get("CFW_REUSE_BRANDED", "") == "1" and branded.is_file()
    if reuse_branded:
        print(f"Reusing already-branded/signed {branded}")
    else:
        if skip_sign:
            branded = root / f".build/packages/CFWMihomo-{edition}-unsigned.exe"
        subprocess.run(
            [
                pwsh,
                "-NoProfile",
                "-File",
                "ClashElectron/brand.ps1",
                "-Edition",
                edition,
                "-Editor",
                editor,
                "-Version",
                version,
            ]
            + (["-SkipSign"] if skip_sign else []),
            cwd=root,
            check=True,
        )
    archive = root / f".build/packages/{edition}-{version_code}.asar"
    pack_app = work / f"pack-{edition}"
    shutil.rmtree(pack_app, ignore_errors=True)
    drop_pkgs = {"prettier", "csstype", "source-map", "source-map-js"}
    drop_dirs = {"test", "tests", "__tests__", "docs", "doc", "example", "examples", ".github"}

    def ignore_pack(cur, names, drop_pkgs=drop_pkgs, drop_dirs=drop_dirs):
        p = Path(cur)
        ignored = set()
        if p == app / "node_modules":
            ignored.update(n for n in names if n in drop_pkgs or n == ".bin")
        elif p == app / "node_modules/@vue":
            if "compiler-sfc" in names:
                ignored.add("compiler-sfc")
        elif p == app / "node_modules/@babel":
            ignored.update(n for n in names if n != "runtime")
        elif p == app / "node_modules/lodash":
            ignored.update(n for n in names if n not in {"lodash.js", "package.json", "LICENSE"})
        elif p == app / "node_modules/moment":
            ignored.update(n for n in names if n in {"min", "src", "ts3.1-typings"})
        elif p == app / "node_modules/moment/locale":
            ignored.update(n for n in names if n != "zh-cn.js")
        elif p == app / "node_modules/vue":
            ignored.update(n for n in names if n in {"packages", "src", "types"})
        elif p == app / "node_modules/vue/dist":
            keep_vue = {"vue.runtime.common.js", "vue.runtime.common.prod.js", "vue.runtime.common.dev.js"}
            ignored.update(n for n in names if n not in keep_vue)
        elif p == app / "node_modules/vue-router/dist":
            ignored.update(n for n in names if n != "vue-router.common.js")
        elif p == app / "node_modules/vuex/dist":
            ignored.update(n for n in names if n != "vuex.common.js")
        elif p == app / "node_modules/pngjs":
            if "browser.js" in names:
                ignored.add("browser.js")
        elif (app / "node_modules") in p.parents:
            is_pkg_root = (p.parent == app / "node_modules" and not p.name.startswith("@")) or (
                p.parent.name.startswith("@") and p.parent.parent == app / "node_modules"
            )
            for n in names:
                nl = n.lower()
                if (
                    (is_pkg_root and nl in drop_dirs)
                    or n.endswith((".map", ".d.ts", ".d.mts", ".md", ".markdown"))
                    or nl.startswith(("readme", "changelog", "history", "authors"))
                ):
                    ignored.add(n)
        return ignored

    shutil.copytree(app, pack_app, symlinks=True, ignore=ignore_pack)
    moon_cake = pack_app / "dist/electron/static/imgs/moon_cake.png"
    if moon_cake.is_file():
        moon_cake.unlink()
    subprocess.run(["node", tools / "node_modules/@electron/asar/bin/asar.mjs", "pack", pack_app, archive], check=True)
    if not archive.is_file():
        raise RuntimeError(f"asar archive missing after pack: {archive}")
    audit_js = r"""
import fs from 'node:fs';
import path from 'node:path';
import { builtinModules, createRequire } from 'node:module';
import { listPackage } from './.build/work/tools/node_modules/@electron/asar/lib/asar.js';
const [asarPath, dirPath] = process.argv.slice(1);
const packRoot = path.resolve(dirPath, '../..');
const entries = new Set(listPackage(asarPath).map(x => x.replace(/^[\\/]+/, '').replace(/\\/g, '/')));
const pkgs = new Set([...entries].filter(f => f.startsWith('node_modules/')).map(f => {
  const p = f.split('/');
  return p[1].startsWith('@') ? p[1] + '/' + p[2] : p[1];
}));
const builtins = new Set(builtinModules.concat(['electron', 'original-fs']));
const skipLoad = new Set(['electron-log', 'electron-window-bounds', 'vue-electron', 'mousetrap', 'velocity-animate', 'vuedraggable']);
const req = createRequire(path.join(dirPath, 'main.js'));
const pkgSpecs = new Set();
const missing = [];
for (const name of fs.readdirSync(dirPath).filter(x => x.endsWith('.js') || x.endsWith('.cjs'))) {
  const txt = fs.readFileSync(path.join(dirPath, name), 'utf8');
  for (const m of txt.matchAll(/require\((["'])([^"']+)\1\)/g)) {
    const r = m[2];
    if (r.startsWith('./') || r.startsWith('../')) {
      const rel = path.relative(packRoot, path.resolve(dirPath, r)).replace(/\\/g, '/').replace(/\/+$/, '');
      const ok = entries.has(rel) || entries.has(rel + '.js') || entries.has(rel + '.cjs') || entries.has(rel + '.json') || entries.has(rel + '/index.js') || entries.has(rel + '/index.cjs');
      if (!ok) missing.push(`${name}: ${r} -> ${rel}`);
      continue;
    }
    if (r.startsWith('/') || builtins.has(r) || builtins.has(r.replace(/^node:/, ''))) continue;
    const rootPkg = r.startsWith('@') ? r.split('/').slice(0, 2).join('/') : r.split('/')[0];
    if (!pkgs.has(rootPkg)) {
      missing.push(`${name}: ${r} (package missing in asar)`);
      continue;
    }
    pkgSpecs.add(r);
    try {
      const resolved = req.resolve(r);
      const rel = path.relative(packRoot, resolved).replace(/\\/g, '/');
      if (!entries.has(rel)) missing.push(`${name}: ${r} -> ${rel} (resolved path missing in asar)`);
    } catch (e) {
      missing.push(`${name}: ${r} (resolve failed: ${e.message})`);
    }
  }
}
const toLoad = new Set([...pkgSpecs].filter(r => !skipLoad.has(r)));
toLoad.add('tunnel');
let loadedCount = 0;
for (const r of toLoad) {
  try {
    req(r);
    loadedCount++;
  } catch (e) {
    missing.push(`runtime require(${r}) failed: ${e.message}`);
  }
}
if (missing.length) { console.error('Missing packages in asar:', missing.join('; ')); process.exit(1); }
console.log('ASAR require audit passed:', entries.size, 'entries,', loadedCount, 'modules loaded');
"""
    subprocess.run(
        ["node", "--input-type=module", "-e", audit_js, str(archive), str(pack_app / "dist/electron")],
        cwd=root,
        check=True,
    )
    shutil.rmtree(pack_app, ignore_errors=True)
    if no_inno:
        print(f"Archive: {archive}", flush=True)
        continue
    filename = f"CFW.Mihomo.{edition}.Setup.{version}.{arch}.exe"
    output_dir = root / ".build/packages"
    if skip_sign:
        output_dir = output_dir / "unsigned" / version_code
    outfile = output_dir / filename
    subprocess.run(
        [
            pwsh,
            "-NoProfile",
            "-File",
            "ClashElectron/build-inno.ps1",
            "-Edition",
            edition,
            "-Arch",
            arch,
            "-Version",
            version,
            "-VersionCode",
            version_code,
            "-Runtime",
            windows_path(stage),
            "-Branded",
            windows_path(branded),
            "-Archive",
            windows_path(archive),
            "-Maintenance",
            windows_path(stage / "resources/maintenance/maintenance.ps1"),
            "-OutputPath",
            windows_path(outfile.parent),
        ]
        + (["-SkipSign"] if skip_sign else []),
        cwd=root,
        check=True,
    )
    if not skip_sign:
        dest_dir = root / "dist" / "ClashElectron"
        dest_dir.mkdir(parents=True, exist_ok=True)
        os.replace(outfile, dest_dir / filename)
        outfile = dest_dir / filename
    print(f"Installer: {outfile}", flush=True)
