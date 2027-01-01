#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$script_dir/.." && pwd)
repo_root=$(cd "$root/.." && pwd)

SKIP_TESTS=0
SKIP_FLUTTER=0
PACKAGE=0
for arg in "$@"; do
    case "$arg" in
        --skip-tests) SKIP_TESTS=1 ;;
        --skip-flutter) SKIP_FLUTTER=1 ;;
        --package) PACKAGE=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 2 ;;
    esac
done

# Heavy build artifacts live on ext4: tens of thousands of small rmeta/rlib
# files over DrvFS (9P) dominate the build time. Override with LINUX_BUILD_CACHE.
cache_root="${LINUX_BUILD_CACHE:-$HOME/.cache}"
target_dir="$cache_root/cargo-targets/clashmodern"
export GOCACHE="${GOCACHE:-$cache_root/go-build}"
export GOMODCACHE="${GOMODCACHE:-$cache_root/go-mod}"
export PUB_CACHE="${PUB_CACHE:-$cache_root/pub}"
mkdir -p "$target_dir" "$GOCACHE" "$GOMODCACHE" "$PUB_CACHE"

# Linux SDK tree (Flutter/Go/rustup on Linux) is WSL-only; see
# .build-tool/manifests/TOOLCHAIN-POLICY.md and toolchain-manifest.json policy.wslLinuxSdk.
# Prefer ext4 copy under ~/.cache when the repo lives on DrvFS (/mnt/*).
linux_sdk="${LINUX_SDK_ROOT:-}"
if [[ -z "$linux_sdk" ]]; then
    linux_sdk_candidates=(
        "${CFW_LINUX_SDK_ROOT:-}"
        "$HOME/.cache/cfw-linux-sdk"
        "$repo_root/ClashNative/.build/linux-sdk"
    )
    for candidate in "${linux_sdk_candidates[@]}"; do
        [[ -z "$candidate" ]] && continue
        if [[ -d "$candidate/flutter/bin" || -d "$candidate/rustup" ]]; then
            linux_sdk="$candidate"
            break
        fi
    done
fi
if [[ -z "$linux_sdk" ]]; then
    linux_sdk="$repo_root/ClashNative/.build/linux-sdk"
fi
if [[ "$repo_root" == /mnt/* && "$linux_sdk" == /mnt/* ]]; then
    echo "[build-linux] WARNING: repo and linux-sdk are on DrvFS; rustc/Flutter builds are much slower. Copy SDK to ext4 (e.g. ~/.cache/cfw-linux-sdk) and set LINUX_SDK_ROOT." >&2
fi
echo "[build-linux] Using linux-sdk at $linux_sdk"

flutter_bin="${LINUX_FLUTTER_BIN:-}"
if [[ -z "$flutter_bin" ]]; then
    if [[ -x "$linux_sdk/flutter/bin/flutter" ]]; then
        flutter_bin="$linux_sdk/flutter/bin/flutter"
    else
        flutter_bin="$(command -v flutter || true)"
    fi
fi
src_rustup="$linux_sdk/rustup"
src_cargo="$linux_sdk/cargo"

# Seeded Rust homes are heavy caches too; keep them on ext4 with the rest of
# the Linux build cache rather than under the repo's DrvFS mount.
rustup_home="$cache_root/rustup-linux"
cargo_home="$cache_root/cargo-linux"
components_out="$root/.build/components/linux"
native_components="$repo_root/ClashNative/.build/components/linux"

mkdir -p "$root/.build" "$components_out"

if [[ ! -f "$rustup_home/.copied.ok" && -d "$src_rustup" ]]; then
    echo "[build-linux] Seeding isolated rustup-linux from $src_rustup..."
    mkdir -p "$rustup_home"
    cp -a "$src_rustup/." "$rustup_home/"
    printf 'ok' > "$rustup_home/.copied.ok"
fi
if [[ ! -f "$cargo_home/.copied.ok" && -d "$src_cargo" ]]; then
    echo "[build-linux] Seeding isolated cargo-linux from $src_cargo..."
    mkdir -p "$cargo_home"
    cp -a "$src_cargo/." "$cargo_home/"
    printf 'ok' > "$cargo_home/.copied.ok"
fi

if [[ -d "$cargo_home/bin" ]]; then
    export RUSTUP_HOME="$rustup_home"
    export CARGO_HOME="$cargo_home"
    export PATH="$cargo_home/bin:$PATH"
fi

pushd "$root" >/dev/null
if [[ "$SKIP_TESTS" -eq 0 ]]; then
    echo "[build-linux] Running cargo test --locked..."
    cargo test --locked --target-dir "$target_dir"
fi
echo "[build-linux] Building clashmodern_core and clashmodern-service (release)..."
cargo build --locked --release -p clashmodern_core -p clashmodern-service --target-dir "$target_dir"
popd >/dev/null

core_so="$target_dir/release/libclashmodern_core.so"
service_bin="$target_dir/release/clashmodern-service"
[[ -f "$core_so" ]] || { echo "Missing $core_so" >&2; exit 1; }
[[ -f "$service_bin" ]] || { echo "Missing $service_bin" >&2; exit 1; }

strip --strip-unneeded "$core_so" || true
max_bytes=$((12 * 1024 * 1024))
so_bytes=$(stat -c %s "$core_so")
echo "[build-linux] libclashmodern_core.so size: $so_bytes bytes (limit $max_bytes)"
if [[ "$so_bytes" -gt "$max_bytes" ]]; then
    echo "libclashmodern_core.so exceeds 12 MiB guardrail" >&2
    exit 1
fi

install -m 755 "$core_so" "$components_out/libclashmodern_core.so"
install -m 755 "$service_bin" "$components_out/clashmodern-service"
install -m 755 "$native_components/mihomo" "$components_out/mihomo"
install -m 644 "$native_components/Country.mmdb" "$components_out/Country.mmdb"

bundle_arch="x64"
case "$(uname -m)" in aarch64|arm64) bundle_arch="arm64" ;; esac
bundle_dir="$root/app/build/linux/$bundle_arch/release/bundle"
if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
    [[ -x "$flutter_bin" ]] || { echo "Flutter binary not found: $flutter_bin" >&2; exit 1; }
    pushd "$root/app" >/dev/null
    echo "[build-linux] Running flutter pub get..."
    "$flutter_bin" pub get --enforce-lockfile
    # Redirect the Flutter Linux build tree to ext4 via a symlink; the Windows
    # build only uses build/windows, so this does not affect it.
    mkdir -p "$cache_root/flutter-linux/clashmodern" "$root/app/build"
    rm -rf "$root/app/build/linux"
    ln -sfn "$cache_root/flutter-linux/clashmodern" "$root/app/build/linux"
    echo "[build-linux] Running flutter build linux --release..."
    git_sha=$(git -C "$repo_root" rev-parse --short=7 HEAD 2>/dev/null || true)
    if [[ -n "$git_sha" ]]; then
        "$flutter_bin" build linux --release --no-pub "--dart-define=CM_GIT_SHA=$git_sha"
    else
        "$flutter_bin" build linux --release --no-pub
    fi
    popd >/dev/null

    if [[ -d "$bundle_dir" ]]; then
        mkdir -p "$bundle_dir/lib" "$bundle_dir/native"
        install -m 755 "$core_so" "$bundle_dir/lib/libclashmodern_core.so"
        install -m 755 "$service_bin" "$bundle_dir/native/clashmodern-service"
        install -m 755 "$components_out/mihomo" "$bundle_dir/native/mihomo"
        install -m 644 "$components_out/Country.mmdb" "$bundle_dir/native/Country.mmdb"
    fi
fi

if [[ "$PACKAGE" -eq 1 ]]; then
    bash "$script_dir/package-linux.sh" "$bundle_dir" "$components_out"
fi
