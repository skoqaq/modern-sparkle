#!/usr/bin/env bash
# Package the Flutter Linux bundle + native components as an AppImage.
# Usage: package-appimage.sh <flutter-bundle> <components-dir>
# Produces: dist/ClashModern/ModernSparkle-<version>-linux-<arch>.AppImage
# Requires network for linuxdeploy (bundled per-arch) and FUSE, or run with
# --appimage-extract-and-run (handled below).
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$script_dir/.." && pwd)
repo_root=$(cd "$root/.." && pwd)
version=${VERSION:-$(tr -d '[:space:]' < "$repo_root/VERSION")}

bundle=${1:-"$root/app/build/linux/x64/release/bundle"}
components=${2:-"$root/.build/components/linux"}

[[ -d "$bundle" ]] || { echo "Flutter release bundle not found: $bundle" >&2; exit 1; }
[[ -d "$components" ]] || { echo "Components directory not found: $components" >&2; exit 1; }

arch=x86_64
case "$(uname -m)" in aarch64|arm64) arch=aarch64 ;; esac

staging_root="${LINUX_BUILD_CACHE:-$HOME/.cache}"
mkdir -p "$staging_root" "$repo_root/dist/ClashModern"
work=$(mktemp -d "$staging_root/appimage-staging.XXXXXX")
trap 'rm -rf "$work"' EXIT

appdir="$work/AppDir"
app_id=io.github.skoqaq.modernsparkle
mkdir -p "$appdir/usr/bin" "$appdir/usr/share/applications" \
    "$appdir/usr/share/metainfo" \
    "$appdir/usr/share/icons/hicolor/256x256/apps" \
    "$appdir/opt/modernsparkle/lib" "$appdir/opt/modernsparkle/native"

cp -a "$bundle/." "$appdir/opt/modernsparkle/"
if [[ -f "$components/libclashmodern_core.so" ]]; then
    install -m 755 "$components/libclashmodern_core.so" "$appdir/opt/modernsparkle/lib/libclashmodern_core.so"
elif [[ -f "$root/target/release/libclashmodern_core.so" ]]; then
    install -m 755 "$root/target/release/libclashmodern_core.so" "$appdir/opt/modernsparkle/lib/libclashmodern_core.so"
elif [[ ! -f "$appdir/opt/modernsparkle/lib/libclashmodern_core.so" ]]; then
    echo "Missing libclashmodern_core.so; build the Rust core before packaging." >&2
    exit 1
fi
for file in clashmodern-service mihomo; do
    install -m 755 "$components/$file" "$appdir/opt/modernsparkle/native/$file"
done
install -m 644 "$components/Country.mmdb" "$appdir/opt/modernsparkle/native/Country.mmdb"
if [[ -f "$repo_root/ClashNative/tools/Mihomo-LICENSE" ]]; then
    install -m 644 "$repo_root/ClashNative/tools/Mihomo-LICENSE" "$appdir/opt/modernsparkle/native/Mihomo-LICENSE"
fi
for notice in "$repo_root/LICENSE" "$repo_root/THIRD_PARTY_NOTICES.md" "$root/app/assets/MiSans-License.pdf"; do
    if [[ -f "$notice" ]]; then
        install -m 644 "$notice" "$appdir/opt/modernsparkle/native/$(basename "$notice")"
    fi
done
find "$appdir" -iname '*subconverter*' -exec rm -rf {} + || true

ln -s ../../opt/modernsparkle/ModernSparkle "$appdir/usr/bin/modernsparkle"

icon_src="$root/app/assets/tray-diamond.png"
if [[ ! -f "$icon_src" ]]; then
    echo "missing $icon_src (Modern diamond; do not substitute CFW cat)" >&2
    exit 1
fi
install -m 644 "$icon_src" "$appdir/usr/share/icons/hicolor/256x256/apps/${app_id}.png"
install -m 644 "$icon_src" "$appdir/${app_id}.png"

cat > "$appdir/usr/share/applications/${app_id}.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=ModernSparkle
Exec=modernsparkle
Icon=${app_id}
Terminal=false
Categories=Network;
X-AppImage-Version=$version
DESKTOP

cat > "$appdir/usr/share/metainfo/${app_id}.appdata.xml" <<APPDATA
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>${app_id}</id>
  <metadata_license>FSFAP</metadata_license>
  <project_license>GPL-3.0-or-later</project_license>
  <name>ModernSparkle</name>
  <summary>Cross-platform proxy client compatible with Clash for Windows 0.20.21</summary>
  <developer id="io.github.skoqaq">
    <name>ModernSparkle Contributors</name>
  </developer>
  <description>
    <p>ModernSparkle is a cross-platform desktop proxy client backed by Mihomo and compatible with Clash for Windows 0.20.21 subscription catalogs.</p>
  </description>
  <url type="homepage">https://github.com/skoqaq/modern-sparkle</url>
  <launchable type="desktop-id">${app_id}.desktop</launchable>
  <content_rating type="oars-1.1"/>
  <releases>
    <release version="$version" date="2027-01-01"/>
  </releases>
</component>
APPDATA

# linuxdeploy bundles the linked libraries (GTK and friends) into the
# AppDir and produces the final image. LINUXDEPLOY_OUTPUT_VERSION drives the
# output name (ModernSparkle-<version>-<arch>.AppImage) and the AppImage metadata
# (legacy VERSION is deprecated by linuxdeploy).
export LINUXDEPLOY_OUTPUT_VERSION="$version"
cache_dir="${APPIMAGE_CACHE_DIR:-$staging_root/appimage-cache}"
mkdir -p "$cache_dir"

ld_tag="1-alpha-20251107-1"
case "$arch" in
    aarch64) ld_sha="620095110d693282b8ebeb244a95b5e911cf8f65f76c88b4b47d16ae6346fcff" ;;
    x86_64)  ld_sha="c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d" ;;
    *) echo "[package-appimage] unsupported architecture: $arch" >&2; exit 1 ;;
esac
ld_file="$cache_dir/linuxdeploy-$ld_tag-$arch.AppImage"
if [[ ! -f "$ld_file" ]] || ! echo "$ld_sha  $ld_file" | sha256sum -c - >/dev/null 2>&1; then
    ld_url="https://github.com/linuxdeploy/linuxdeploy/releases/download/$ld_tag/linuxdeploy-$arch.AppImage"
    curl -fLsS --retry 3 -o "$ld_file.tmp" "$ld_url"
    echo "$ld_sha  $ld_file.tmp" | sha256sum -c -
    chmod +x "$ld_file.tmp"
    mv -f "$ld_file.tmp" "$ld_file"
else
    echo "$ld_sha  $ld_file" | sha256sum -c -
fi

rt_tag="20251108"
case "$arch" in
    aarch64) rt_sha="00cbdfcf917cc6c0ff6d3347d59e0ca1f7f45a6df1a428a0d6d8a78664d87444" ;;
    x86_64)  rt_sha="2fca8b443c92510f1483a883f60061ad09b46b978b2631c807cd873a47ec260d" ;;
    *) echo "[package-appimage] unsupported architecture: $arch" >&2; exit 1 ;;
esac
rt_file="$cache_dir/runtime-$rt_tag-$arch"
if [[ ! -f "$rt_file" ]] || ! echo "$rt_sha  $rt_file" | sha256sum -c - >/dev/null 2>&1; then
    rt_url="https://github.com/AppImage/type2-runtime/releases/download/$rt_tag/runtime-$arch"
    curl -fLsS --retry 3 -o "$rt_file.tmp" "$rt_url"
    echo "$rt_sha  $rt_file.tmp" | sha256sum -c -
    mv -f "$rt_file.tmp" "$rt_file"
else
    echo "$rt_sha  $rt_file" | sha256sum -c -
fi

export LDAI_RUNTIME_FILE="$rt_file"
(cd "$work" && "$ld_file" --appimage-extract-and-run \
    --appdir "$appdir" \
    -d "$appdir/usr/share/applications/${app_id}.desktop" \
    -i "$appdir/${app_id}.png" \
    --output appimage)

out="$repo_root/dist/ClashModern/ModernSparkle-$version-linux-$arch.AppImage"
built=$(ls "$work"/ModernSparkle-*-"$arch".AppImage 2>/dev/null | head -n 1)
if [[ -z "$built" || ! -f "$built" ]]; then
    echo "[package-appimage] linuxdeploy did not produce ModernSparkle-*-$arch.AppImage" >&2
    exit 1
fi
mv "$built" "$out"
(cd "$repo_root/dist/ClashModern" && sha256sum "$(basename "$out")" > "$(basename "$out").sha256" && sha512sum "$(basename "$out")" > "$(basename "$out").sha512")
echo "[package-appimage] -> $out"
