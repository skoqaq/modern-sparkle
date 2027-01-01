# `.build-tool` toolchain policy

## Tiers

| Tier | Tools | Resolve order | Notes |
|------|--------|---------------|--------|
| **Canonical** | components, inno, go, flutter, rust, jdk (Zulu 25 on D:) | `.build-tool/...` first, legacy junction second | Migrated; junctions keep old paths working |
| **Deferred** | MSVC, Android SDK/NDK | `ClashNative/.build/msvc`, `ClashModern/.build/android-sdk` only | No `.build-tool` copy; batch `Msvc`/`Android` disabled |
| **C: host (record-only)** | JDK 21, `%LOCALAPPDATA%\Android\sdk`, VS under Program Files | Never copied or mutated by repo scripts | CI/local may still see them in `flutter doctor` |

## Android SDK: doctor vs build

- **`flutter doctor -v`** uses PATH / default discovery and often reports the C: user SDK.
- **Local Android builds** (`ClashModern/tools/build-android.ps1`) set `ANDROID_HOME` / `ANDROID_SDK_ROOT` from `resolve-build-tool` → **repo `ClashModern/.build/android-sdk` first** when that tree exists and contains NDK probes.
- Mismatch between doctor and build is expected; trust **build script env** for release APK / NDK rust jobs.

## MSVC

- `import-msvc.ps1` uses `resolve-build-tool` → **`ClashNative/.build/msvc`** while deferred.
- C: Visual Studio installs are fallback via `vswhere` only when vendored `vcvars64.bat` is missing.

## CI vs local

- **GitHub Actions** (`release.yml`, `codeql-android.yml`) install JDK/Android SDK/ISCC on the **runner image** (`sdkmanager`, Program Files Inno). They do not use `ClashModern/.build/android-sdk` or `.build-tool` vendored Android trees.
- **Local Windows builds** use `resolve-build-tool` / `build-android.ps1` env (repo SDK first). CI and local paths may differ; compare **`verify-build-tool.ps1` effective-path** and build script logs, not `flutter doctor` alone.
- Do not change CI Gradle/Flutter **cache keys** when wiring scripts; that is a separate release-risk change.

## Linux SDK (WSL)

- `ClashModern/tools/build-linux.sh` resolves `linux-sdk` via `LINUX_SDK_ROOT` / `CFW_LINUX_SDK_ROOT`, then `~/.cache/cfw-linux-sdk`, then `ClashNative/.build/linux-sdk`.
- Cargo/Go/Flutter build caches and seeded `rustup-linux`/`cargo-linux` homes stay on ext4 (`LINUX_BUILD_CACHE`, default `~/.cache`; symlinked `app/build/linux`). Avoid seeding rustc only from DrvFS when an ext4 copy exists.

## Stash

Legacy trees under `.build-tool/tmp/legacy/*.legacy-*` are kept until full product builds pass and you confirm deletion. Android SDK was restored to `ClashModern/.build/android-sdk`; no long-lived `android-sdk.legacy-*` copy.

## Verify and rollback

- `verify-build-tool.ps1` requires migrated tools to resolve from canonical `.build-tool` trees and each manifest `legacyJunctionPaths` entry to be a junction pointing at that canonical path; deferred MSVC/Android canonical directories under `.build-tool/toolchains/` are forbidden.
- `rollback-toolchain-batch.ps1` is dry-run by default and supports `Components`, `Inno`, `Go`, `Flutter`, `Rust`, and `Jdk`; `-Execute` clears `migratedAt` in the manifest. `Jdk` rollback removes only the legacy junction (canonical provisioned copy is not deleted).
- Product build outputs must not be written through a canonical-components legacy junction; Windows product components use `ClashNative/.build/native-components/windows` and `ClashModern/.build/components/windows`.