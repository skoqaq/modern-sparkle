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
mkdir -p "$appdir/usr/bin" "$appdir/usr/share/applications" \
    "$appdir/usr/share/icons/hicolor/256x256/apps" \
    "$appdir/opt/modernsparkle/lib" "$appdir/opt/modernsparkle/native"

cp -a "$bundle/." "$appdir/opt/modernsparkle/"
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

icon_src="$root/app/assets/cfw.png"
[[ -f "$icon_src" ]] || icon_src="$repo_root/ClashNative/desktop/assets/cfw.png"
if [[ -f "$icon_src" ]]; then
    install -m 644 "$icon_src" "$appdir/usr/share/icons/hicolor/256x256/apps/modernsparkle.png"
    install -m 644 "$icon_src" "$appdir/modernsparkle.png"
fi

cat > "$appdir/usr/share/applications/modernsparkle.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=ModernSparkle
Exec=modernsparkle
Icon=modernsparkle
Terminal=false
Categories=Network;
X-AppImage-Version=$version
DESKTOP

# linuxdeploy bundles the linked libraries (GTK and friends) into the
# AppDir and produces the final image. LINUXDEPLOY_OUTPUT_VERSION drives the
# output name (ModernSparkle-<version>-<arch>.AppImage) and the AppImage metadata
# (legacy VERSION is deprecated by linuxdeploy).
export LINUXDEPLOY_OUTPUT_VERSION="$version"
ld_tag="1-alpha-20251107-1"
case "$arch" in
    aarch64) ld_sha="620095110d693282b8ebeb244a95b5e911cf8f65f76c88b4b47d16ae6346fcff" ;;
    x86_64)  ld_sha="c20cd71e3a4e3b80c3483cef793cda3f4e990aca14014d23c544ca3ce1270b4d" ;;
    *) echo "[package-appimage] unsupported architecture: $arch" >&2; exit 1 ;;
esac
ld_url="https://github.com/linuxdeploy/linuxdeploy/releases/download/$ld_tag/linuxdeploy-$arch.AppImage"
curl -fLsS --retry 3 -o "$work/linuxdeploy.AppImage" "$ld_url"
echo "$ld_sha  $work/linuxdeploy.AppImage" | sha256sum -c -
chmod +x "$work/linuxdeploy.AppImage"
(cd "$work" && "./linuxdeploy.AppImage" --appimage-extract-and-run \
    --appdir "$appdir" \
    -d "$appdir/usr/share/applications/modernsparkle.desktop" \
    -i "$appdir/modernsparkle.png" \
    --output appimage)

out="$repo_root/dist/ClashModern/ModernSparkle-$version-linux-$arch.AppImage"
built=$(ls "$work"/ModernSparkle-*-"$arch".AppImage 2>/dev/null | head -n 1)
if [[ -z "$built" || ! -f "$built" ]]; then
    echo "[package-appimage] linuxdeploy did not produce ModernSparkle-*-$arch.AppImage" >&2
    exit 1
fi
mv "$built" "$out"
(cd "$repo_root/dist/ClashModern" && sha256sum "$(basename "$out")" > "$(basename "$out").sha256")
echo "[package-appimage] -> $out"
