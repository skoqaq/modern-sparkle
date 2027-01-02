#!/usr/bin/env bash
# Run after flutter build linux --release and the Rust release builds.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$script_dir/.." && pwd)
repo_root=$(cd "$root/.." && pwd)
version=${VERSION:-$(tr -d '[:space:]' < "$repo_root/VERSION")}

bundle=${1:-"$root/app/build/linux/x64/release/bundle"}
components=${2:-"$root/.build/components/linux"}

[[ -d "$bundle" ]] || { echo "Flutter release bundle not found: $bundle" >&2; exit 1; }
[[ -d "$components" ]] || { echo "Components directory not found: $components" >&2; exit 1; }

mkdir -p "$root/.build"
deb_cache="${LINUX_BUILD_CACHE:-$HOME/.cache}/pkg-staging"
mkdir -p "$deb_cache"
work=$(mktemp -d "$deb_cache/clashmodern-deb.XXXXXXXX")
trap 'rm -rf "$work"' EXIT

# On a Windows-mounted source tree DrvFS reports 0777 for every new file.
chmod 0755 "$work"
if [[ $(stat -c %a "$work") != 755 && -z ${FAKEROOTKEY:-} ]]; then
    rmdir "$work"
    exec fakeroot -- bash "$0" "$bundle" "$components"
fi

app="$work/pkg/opt/modernsparkle"
deb_arch=amd64
case "$(uname -m)" in aarch64|arm64) deb_arch=arm64 ;; esac
mkdir -p \
    "$app/lib" \
    "$app/native" \
    "$work/pkg/DEBIAN" \
    "$work/pkg/usr/bin" \
    "$work/pkg/usr/share/applications" \
    "$work/pkg/usr/share/icons/hicolor/256x256/apps" \
    "$repo_root/dist/ClashModern"

cp -a "$bundle/." "$app/"

if [[ -f "$components/libclashmodern_core.so" ]]; then
    install -m 755 "$components/libclashmodern_core.so" "$app/lib/libclashmodern_core.so"
elif [[ -f "$root/target/release/libclashmodern_core.so" ]]; then
    install -m 755 "$root/target/release/libclashmodern_core.so" "$app/lib/libclashmodern_core.so"
elif [[ ! -f "$app/lib/libclashmodern_core.so" ]]; then
    echo "Missing libclashmodern_core.so; build the Rust core before packaging." >&2
    exit 1
fi

for file in clashmodern-service mihomo; do
    install -m 755 "$components/$file" "$app/native/$file"
done
install -m 644 "$components/Country.mmdb" "$app/native/Country.mmdb"
if [[ -f "$repo_root/ClashNative/tools/Mihomo-LICENSE" ]]; then
    install -m 644 "$repo_root/ClashNative/tools/Mihomo-LICENSE" "$app/native/Mihomo-LICENSE"
fi
for notice in "$repo_root/LICENSE" "$repo_root/THIRD_PARTY_NOTICES.md" "$root/app/assets/MiSans-License.pdf"; do
    if [[ -f "$notice" ]]; then
        install -m 644 "$notice" "$app/native/$(basename "$notice")"
    fi
done

# Never bundle subconverter inside the desktop package.
find "$app" -iname '*subconverter*' -exec rm -rf {} + || true

ln -s /opt/modernsparkle/ModernSparkle "$work/pkg/usr/bin/modernsparkle"

# Keep the Modern diamond. Never fall back to Native/CFW cat PNG.
icon_src="$root/app/assets/tray-diamond.png"
if [[ ! -f "$icon_src" ]]; then
    echo "missing $icon_src (Modern diamond; do not substitute CFW cat)" >&2
    exit 1
fi
mkdir -p "$work/pkg/usr/share/icons/hicolor/256x256/apps"
cp "$icon_src" "$work/pkg/usr/share/icons/hicolor/256x256/apps/modernsparkle.png"

cat > "$work/pkg/usr/share/applications/modernsparkle.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=ModernSparkle
Exec=/opt/modernsparkle/ModernSparkle
Icon=modernsparkle
Terminal=false
Categories=Network;
DESKTOP

cat > "$work/pkg/DEBIAN/control" <<CONTROL
Package: modernsparkle
Version: $version
Architecture: $deb_arch
Maintainer: ClashModern local build <build@localhost>
Depends: libc6, libkeybinder-3.0-0, libgtk-3-0 | libgtk-3-0t64, libayatana-appindicator3-1, libstdc++6, libglib2.0-0 | libglib2.0-0t64
Replaces: clashmodern
Conflicts: clashmodern
Provides: clashmodern
Recommends: gsettings-desktop-schemas, xdg-utils, libnotify-bin
Description: ModernSparkle cross-platform proxy client compatible with Clash for Windows 0.20.21.
CONTROL

find "$work/pkg" -type d -exec chmod 0755 {} +
find "$work/pkg" -type f -exec chmod 0644 {} +
chmod 0755 "$app/ModernSparkle" "$app/native/clashmodern-service" "$app/native/mihomo"
if [[ -f "$app/lib/libclashmodern_core.so" ]]; then
    chmod 0755 "$app/lib/libclashmodern_core.so"
fi

dpkg-deb --root-owner-group -Zxz -z9 --build "$work/pkg" "$work/clashmodern.deb"
install -m 644 "$work/clashmodern.deb" "$repo_root/dist/ClashModern/.clashmodern.deb.pending"
mv -f "$repo_root/dist/ClashModern/.clashmodern.deb.pending" "$repo_root/dist/ClashModern/ModernSparkle-$version-linux-$deb_arch.deb"
(cd "$repo_root/dist/ClashModern" && sha256sum "ModernSparkle-$version-linux-$deb_arch.deb" > "ModernSparkle-$version-linux-$deb_arch.deb.sha256" && sha512sum "ModernSparkle-$version-linux-$deb_arch.deb" > "ModernSparkle-$version-linux-$deb_arch.deb.sha512")
