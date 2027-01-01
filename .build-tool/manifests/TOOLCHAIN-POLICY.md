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

## Stash

Legacy trees under `.build-tool/tmp/legacy/*.legacy-*` are kept until full product builds pass and you confirm deletion.