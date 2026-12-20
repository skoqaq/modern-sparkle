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

linux_sdk="$repo_root/Native/.build/linux-sdk"
flutter_bin="$linux_sdk/flutter/bin/flutter"
src_rustup="$linux_sdk/rustup"
src_cargo="$linux_sdk/cargo"

rustup_home="$root/.build/rustup-linux"
cargo_home="$root/.build/cargo-linux"
target_dir="$root/target"
components_out="$root/.build/components/linux"
native_components="$repo_root/Native/.build/components/linux"

mkdir -p "$root/.build" "$components_out"

if [[ ! -f "$rustup_home/.copied.ok" && -d "$src_rustup" ]]; then
    echo "[build-linux] Seeding isolated rustup-linux from Native/.build/linux-sdk/rustup..."
    mkdir -p "$rustup_home"
    cp -a "$src_rustup/." "$rustup_home/"
    printf 'ok' > "$rustup_home/.copied.ok"
fi
if [[ ! -f "$cargo_home/.copied.ok" && -d "$src_cargo" ]]; then
    echo "[build-linux] Seeding isolated cargo-linux from Native/.build/linux-sdk/cargo..."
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

bundle_dir="$root/app/build/linux/x64/release/bundle"
if [[ "$SKIP_FLUTTER" -eq 0 ]]; then
    [[ -x "$flutter_bin" ]] || { echo "Flutter binary not found: $flutter_bin" >&2; exit 1; }
    pushd "$root/app" >/dev/null
    echo "[build-linux] Running flutter pub get..."
    "$flutter_bin" pub get --enforce-lockfile
    echo "[build-linux] Running flutter build linux --release..."
    git_sha=$(git -C "$repo_root" rev-parse --short=7 HEAD 2>/dev/null || true)
    if [[ -n "$git_sha" ]]; then
        "$flutter_bin" build linux --release "--dart-define=CM_GIT_SHA=$git_sha"
    else
        "$flutter_bin" build linux --release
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
