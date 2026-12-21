#!/usr/bin/env bash
# Run under WSL from this project. Build inputs are the original installer and pinned upstream releases.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v node >/dev/null 2>&1 && [ -d "$HOME/.nvm/versions/node" ]; then
  export PATH="$HOME/.nvm/versions/node/$(ls -1 "$HOME/.nvm/versions/node" | sort -V | tail -n1)/bin:$PATH"
fi
work_dir=.build/work
tools_dir="$work_dir/tools"
original_dir="$work_dir/original"
app_dir="$work_dir/app"
base_dir=.build/base-stage
stage=.build/runtime-stage
export CFW_RUNTIME_STAGE="$stage"
export WSLENV="${WSLENV:+$WSLENV:}CFW_RUNTIME_STAGE"
seven='/mnt/c/Program Files/7-Zip/7z.exe'
rm -rf "$original_dir" "$app_dir" "$stage"
mkdir -p "$tools_dir" "$original_dir" "$app_dir" .build/packages "$stage" dist
echo 'e52c6091f7c35ef1587ffc346e805503163681aef8ab2f872814729d31859b60  Clash.for.Windows.Setup.0.20.21.exe' | sha256sum -c -
npm install --prefix "$tools_dir" @electron/asar@4.3.4 prettier@3.10.3 rcedit@5.0.2 --no-audit --no-fund
if [ ! -f "$base_dir/resources/app.asar" ] || [ ! -d "$base_dir/resources/static" ] || [ ! -f "$base_dir/resources/elevate.exe" ]; then
  "$seven" e -y -o.build Clash.for.Windows.Setup.0.20.21.exe '*/app-64.7z'
  "$seven" x -aos "-o$(wslpath -w "$base_dir")" .build/app-64.7z
fi
"$tools_dir/node_modules/.bin/asar" extract "$base_dir/resources/app.asar" "$original_dir"
cp -r "$original_dir/dist" "$app_dir/"
cp ClashElectron/package*.json "$app_dir/"
(cd "$app_dir" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund)
# Prettier 3.10.3 silently passes large files through unchanged when given a
# DrvFS (/mnt/...) input path, so feed the code over stdin instead.
for file in renderer main; do "$tools_dir/node_modules/.bin/prettier" --parser babel --stdin-filepath "$file.js" < "$original_dir/dist/electron/$file.js" > "$work_dir/cfw-$file.js"; done
mv "$work_dir/cfw-renderer.js" "$work_dir/cfw-render.js"
# All release downloads fire in parallel; each is hash-checked right after its wait.
mkdir -p "$stage/resources/maintenance"
curl -fLsS --retry 3 https://github.com/electron/electron/releases/download/v45.7.0/electron-v45.7.0-win32-x64.zip -o "$work_dir/cfw-electron.zip" & d_electron=$!
curl -fLsS --retry 3 https://github.com/OpenVPN/tap-windows6/releases/download/9.27.0/dist.win10.zip -o "$work_dir/tap-windows.zip" & d_tap=$!
curl -fLsS --retry 3 https://github.com/MetaCubeX/mihomo/releases/download/v1.19.35/mihomo-windows-amd64-v1-v1.19.35.zip -o "$work_dir/cfw-mihomo.zip" & d_mihomo=$!
curl -fLsS --retry 3 https://github.com/winsw/winsw/releases/download/v2.14.2/WinSW-x64.exe -o "$stage/resources/maintenance/MihomoService.exe" & d_winsw=$!
curl -fLsS https://raw.githubusercontent.com/winsw/winsw/v2.14.2/LICENSE.txt -o "$stage/resources/maintenance/WinSW-LICENSE.txt" & d_winsw_lic=$!
curl -fLsS https://raw.githubusercontent.com/MetaCubeX/mihomo/v1.19.35/LICENSE -o "$stage/resources/maintenance/mihomo-LICENSE" & d_mihomo_lic=$!
curl -fLsS 'https://hyperos.mi.com/font-download/MiSans%E5%AD%97%E4%BD%93%E7%9F%A5%E8%AF%86%E4%BA%A7%E6%9D%83%E8%AE%B8%E5%8F%AF%E5%8D%8F%E8%AE%AE.pdf' -o "$stage/resources/maintenance/MiSans-License.pdf" & d_misans_lic=$!
wait $d_electron
echo '911cf1d9f6f0af55971f53a3e316b5c22706eaba6c54095f976446932c3cfd82  .build/work/cfw-electron.zip' | sha256sum -c -
unzip -oq "$work_dir/cfw-electron.zip" -d "$stage" -x 'LICENSES.chromium.html' 'electron_wer.dll' 'dxcompiler.dll' 'vk_swiftshader.dll' 'vk_swiftshader_icd.json' 'vulkan-1.dll' 'resources/default_app.asar'
find "$stage/locales" -maxdepth 1 -type f ! -name 'en-US.pak' ! -name 'zh-CN.pak' -delete
cp "$stage/electron.exe" .build/electron-unsigned.exe
mv "$stage/electron.exe" "$stage/Clash for Windows.exe"
cp -r "$base_dir/resources/static" "$stage/resources/"
wait $d_tap
echo '36e2609b7ceefedcb978ce5c48caf9e0e5af83423717c4e2e3c1d7ebca8f62a5  .build/work/tap-windows.zip' | sha256sum -c -
unzip -oj "$work_dir/tap-windows.zip" 'dist.win10/amd64/OemVista.inf' 'dist.win10/amd64/tap0901.cat' 'dist.win10/amd64/tap0901.sys' -d "$stage/resources/static/files/win/common/tun2socks/amd64"
cp "$base_dir/resources/elevate.exe" "$stage/resources/"
wait $d_mihomo
echo '41c6bb95874d4975a4438e7afbebbb148cfc3167bf81d421a7243ceb9a338962  .build/work/cfw-mihomo.zip' | sha256sum -c -
unzip -p "$work_dir/cfw-mihomo.zip" '*.exe' > "$stage/resources/static/files/win/x64/mihomo.exe"
wait $d_winsw
echo "77bc980a0ad882ada588d7682ad4281fcdf4a540e6dd599e35d3a28d1f622448  $stage/resources/maintenance/MihomoService.exe" | sha256sum -c -
wait $d_winsw_lic $d_mihomo_lic $d_misans_lic
chmod -R u+w "$stage" || true
for _rm_try in 1 2 3 4 5; do
  rm -rf "$stage/LICENSES.chromium.html" "$stage/electron_wer.dll" "$stage/dxcompiler.dll" "$stage/vk_swiftshader.dll" "$stage/vk_swiftshader_icd.json" "$stage/vulkan-1.dll" "$stage/resources/default_app.asar" "$stage/resources/subconverter" "$stage/resources/static/files/win/x64/clash-win64.exe" "$stage/resources/static/files/win/x64/clash-win64.exe.sign" "$stage/resources/static/files/win/x64/service/service.exe" "$stage/resources/static/files/win/x64/service/clash-core-service.exe" "$stage/resources/static/files/win/common/service.yml" "$stage/resources/static/files/win/common/tun2socks/tap-windows-installer.exe" "$stage/resources/static/files/win/common/tun2socks/i386" && break
  sleep 2
done
cp ClashElectron/maintenance.ps1 ClashElectron/sign.ps1 ClashElectron/sign-policy.ps1 ClashElectron/brand-core.ps1 ClashElectron/app.ico "$stage/resources/maintenance/"
# The in-app core updater brands the downloaded core on the user's machine, so rcedit ships too.
# It stays unsigned (see $CfwSignSkipList) because we redistribute it rather than build it.
cp "$tools_dir/node_modules/rcedit/bin/rcedit-x64.exe" "$stage/resources/maintenance/"
cp "$tools_dir/node_modules/rcedit/LICENSE" "$stage/resources/maintenance/rcedit-LICENSE.txt"
'/mnt/c/Program Files/PowerShell/7/pwsh.exe' -NoProfile -File ClashElectron/brand-core.ps1 -Editor "$(wslpath -w "$tools_dir/node_modules/rcedit/bin/rcedit-x64.exe")" -Core "$(wslpath -w "$stage/resources/static/files/win/x64/mihomo.exe")" -Icon "$(wslpath -w ClashElectron/app.ico)"
if [ -z "${CFW_SKIP_SIGN:-}" ]; then
  '/mnt/c/Program Files/PowerShell/7/pwsh.exe' -NoProfile -File ClashElectron/sign-runtime.ps1 -StagePath "$stage"
fi
skip_args=""
if [ -n "${CFW_SKIP_SIGN:-}" ]; then
  skip_args="--skip-sign"
fi
python3 ClashElectron/package.py Classic MIUIX $skip_args
