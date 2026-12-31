#!/usr/bin/env bash
# Run after flutter build linux --release and the Go/Rust release builds.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
repo_root=$(cd "$root/.." && pwd)
version=${VERSION:-$(tr -d '[:space:]' < "$repo_root/VERSION")}
bundle=${1:?Flutter release bundle}
components=${2:?directory containing mihomo, cfw-bridge, cfw-system and Country.mmdb}
mkdir -p "$root/.build"
deb_cache="${LINUX_BUILD_CACHE:-$HOME/.cache}/pkg-staging"
mkdir -p "$deb_cache"
work=$(mktemp -d "$deb_cache/cfw-deb.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# On a Windows-mounted source tree DrvFS reports 0777 for every new file.
chmod 0755 "$work"
if [[ $(stat -c %a "$work") != 755 && -z ${FAKEROOTKEY:-} ]]; then
    rmdir "$work"
    exec fakeroot -- bash "$0" "$@"
fi
app="$work/pkg/opt/cfw-native"
mkdir -p "$app/native" "$work/pkg/DEBIAN" "$work/pkg/usr/bin" "$work/pkg/usr/share/applications" "$work/pkg/usr/share/icons/hicolor/256x256/apps" "$repo_root/dist/ClashNative"
cp -a "$bundle/." "$app/"
# Sentry runtime state can exist in a locally exercised build bundle.
rm -rf "$app/.sentry-native"
for file in cfw-bridge cfw-system mihomo; do install -m 755 "$components/$file" "$app/native/$file"; done
install -m 644 "$components/Country.mmdb" "$app/native/Country.mmdb"
install -m 644 "$root/tools/Mihomo-LICENSE" "$app/native/Mihomo-LICENSE"
for notice in "$repo_root/LICENSE" "$repo_root/THIRD_PARTY_NOTICES.md" "$root/desktop/assets/MiSans-License.pdf"; do
    if [[ -f "$notice" ]]; then
        install -m 644 "$notice" "$app/native/$(basename "$notice")"
    fi
done
ln -s /opt/cfw-native/cfw_native "$work/pkg/usr/bin/cfw-native"
cp "$root/desktop/assets/cfw.png" "$work/pkg/usr/share/icons/hicolor/256x256/apps/cfw-native.png"
cat > "$work/pkg/usr/share/applications/cfw-native.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Clash for Windows Native
Exec=/opt/cfw-native/cfw_native
Icon=cfw-native
Terminal=false
Categories=Network;
DESKTOP
cat > "$work/pkg/DEBIAN/control" <<CONTROL
Package: cfw-native
Version: $version
Architecture: amd64
Maintainer: CFW Native local build <build@localhost>
Depends: libc6, libkeybinder-3.0-0, libgtk-3-0 | libgtk-3-0t64, libayatana-appindicator3-1, libstdc++6, libglib2.0-0 | libglib2.0-0t64
Recommends: gsettings-desktop-schemas, xdg-utils, libnotify-bin
Description: Flutter desktop client for Clash for Windows 0.20.21 subscription catalogs.
CONTROL
find "$work/pkg" -type d -exec chmod 0755 {} +
find "$work/pkg" -type f -exec chmod 0644 {} +
chmod 0755 "$app/cfw_native" "$app/native/cfw-bridge" "$app/native/cfw-system" "$app/native/mihomo"
dpkg-deb --root-owner-group -Zxz -z9 --build "$work/pkg" "$work/cfw-native.deb"
install -m 644 "$work/cfw-native.deb" "$repo_root/dist/ClashNative/.cfw-native.deb.pending"
mv -f "$repo_root/dist/ClashNative/.cfw-native.deb.pending" "$repo_root/dist/ClashNative/CFW.Native.$version.linux-amd64.deb"
(cd "$repo_root/dist/ClashNative" && sha256sum "CFW.Native.$version.linux-amd64.deb" > "CFW.Native.$version.linux-amd64.deb.sha256")


