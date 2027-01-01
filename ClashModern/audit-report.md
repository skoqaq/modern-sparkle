# ClashModern Verification & Audit Report (2026-12-12)

> **Historical snapshot (2026-12-12):** This report predates the `2027.01.002` release line, directory rename (`modern/` → `ClashModern/`), toolchain upgrades, and subsequent security fixes. See [docs/test-report.md](../docs/test-report.md) for current verification status.

## 1. Release Artifacts (`modern/dist/`)

All packages were built inside `D:\gerenxiangmu\clashforwindows\ClashModern` against pinned toolchains (`Flutter 3.50.1`, `Rust/Cargo` isolated in `modern/.build/{rustup,cargo}`, `Go 1.27.4`, `Android NDK 27.2.12479018`, `Inno Setup 7.1.1`) without modifying `mihomo v1.19.34` source, `src/`, or `Native/`.

| Artifact | Bytes | MiB | Verification |
|---|---:|---:|---|
| [ClashModern.Setup.2026.12.windows-x64.exe](file:///D:/gerenxiangmu/clashforwindows/modern/dist/ClashModern.Setup.2026.12.windows-x64.exe) | `33,429,064` | `31.88` | Authenticode `Valid` (`074C16A79C04B5B6A6B115DD7970424541923C25`, DigiCert); SHA256 OK |
| [ClashModern.2026.12.linux-amd64.deb](file:///D:/gerenxiangmu/clashforwindows/modern/dist/ClashModern.2026.12.linux-amd64.deb) | `40,704,304` | `38.82` | `dpkg-deb` built; SHA256 OK (`libclashmodern_core.so` `8,668,920` B <= 12 MiB) |
| [ClashModern.2026.12.android.apk](file:///D:/gerenxiangmu/clashforwindows/modern/dist/ClashModern.2026.12.android.apk) | `256,577,020` | `244.69` | Universal APK (`libclash.so` + `libclashmodern_core.so` + `libflutter.so`); SHA256 OK |
| [ClashModern.2026.12.android-arm64-v8a.apk](file:///D:/gerenxiangmu/clashforwindows/modern/dist/ClashModern.2026.12.android-arm64-v8a.apk) | `87,929,151` | `83.86` | Split ABI APK; SHA256 OK |
| [ClashModern.2026.12.android-armeabi-v7a.apk](file:///D:/gerenxiangmu/clashforwindows/modern/dist/ClashModern.2026.12.android-armeabi-v7a.apk) | `79,159,357` | `75.49` | Split ABI APK; SHA256 OK |
| [ClashModern.2026.12.android-x86_64.apk](file:///D:/gerenxiangmu/clashforwindows/modern/dist/ClashModern.2026.12.android-x86_64.apk) | `95,079,184` | `90.67` | Split ABI APK; SHA256 OK |

Both [SHA256SUMS.txt](file:///D:/gerenxiangmu/clashforwindows/modern/dist/SHA256SUMS.txt) and all 6 `.sha256` sidecars passed `sha256sum -c`.

- **Certum Signing Test (separate requested test)**: Executed `signtool sign /fd sha256 /tr http://time.certum.pl /td sha256 /sha1 f52a1927506131bef3bd0f1db7031f036ba532cb` on an isolated copy of `dist\CFW.Mihomo.Classic.Setup.2026.12.x64.exe` -> `SIGN_EXIT=0`, `VERIFY_EXIT=0`, `Status: Valid`, `Subject: CN=陈佳祺`, `Timestamp: CN=Certum Timestamp 2026`. Release installers in `dist/` and `modern/dist/` retain the project `074C16A7...` signature unless explicitly switched.

## 2. Gate Verification Matrix

| Gate | Scope | Result | Evidence |
|---|---|---|---|
| `V-SAFETY` | Live CFW (`Clash for Windows.exe` PIDs `24444, 52064, 54776`; `mihomo.exe` PID `47124`), `%USERPROFILE%\.config\clash`, `src/`, `Native/` untouched | **PASS** | `modern/tests/safety_check.ps1` `"failures": []` |
| `V-RUST` | `cargo test --workspace --locked --offline` | **PASS** | `129/129` passed (`clashmodern-service` `1/1`, `clashmodern_core` `128/128` including strengthened `schema_json_shape`) |
| `V-GO` | `android_core` `go test ./...` | **PASS** | `ok clashmodern/android_core` (`4.228s`) |
| `V-FLUTTER` | `flutter test` & `flutter analyze --no-fatal-infos` | **PASS** | `62/62` passed (including `20/20` `390x844` mobile goldens + deterministic `nowOverride` clock), `0` analyzer issues |
| `V-E2E-CORE` | `core_flow.py --windows` & `general_flow.py --windows` against real `mihomo v1.19.34` + external `subconverter` | **PASS** | `core_flow.py`: `{"passed": true, "version": {"meta": true, "version": "v1.19.34"}, "preferencesGroups": 16}`; `general_flow.py`: `{"passed": true}` (isolated non-mutating system proxy mode) |
| `V-BUILD-3P` | 3-platform builds (`build-windows.ps1`, WSL `build-linux.sh`, `build-android.ps1`) | **PASS** | All 6 artifacts built & checksummed; Windows installer Authenticode `Valid` |
| `V-MEM` | `mem_bench.py` 3-way benchmark | **MIXED** | Tray soft-trim (`28.9–29.4 MiB`) and Lightweight (`7.4–7.6 MiB`) **PASS** cleanly; Active Desktop Idle (`230.2–231.9 MiB`) and Loaded (`236.4–237.1 MiB`) beat `Native/` (`235.6` / `243.0 MiB`) but exceed `<= 75` / `<= 95 MiB` targets due to Flutter/ANGLE active window surface (`MEM_BENCH_REPORT.md`) |
| `V-UI-AUDIT` | Desktop (`850x603`, `1280x800` Light/Dark) + Mobile (`390x844` Light/Dark) screenshot audit | **PASS (after fix)** | Fixed critical `prefs.rs` Settings `null` regression + re-verified real screenshots (`Core Secret`, `Allow Unsafe URLs`, `Settings Editor`, conditional `when="editor=Custom"`). Minor polish note at `390px` mobile width: `General` row `Clash Core` truncates to `Clas...` beside 3 tool icons + version, and `Auto (url-test)` truncates to `Au...` beside group badges/icons (no crash/overflow). |

## 3. Notable Fixes Applied During Verification

1. **`core-service/src/main.rs`**: Fixed `super::core_env(&home)` resolution and `Command` temporary borrow (`E0425`/`E0716`).
2. **`app/test/ui_audit_test.dart` & `app/test/golden_mobile_test.dart`**: Fixed stray `` `n `` typo, missing `h` bindings, `DefaultTextStyle` `MiSans` font sizing in `connections_view.dart`, deterministic `nowOverride` clock in `app_state.dart` + `mocks.dart`, and fixed golden output path from `../../../dist/screenshots/mobile` to `../../dist/screenshots/mobile` so mobile screenshots stay strictly inside `modern/dist/`.
3. **`core/src/prefs.rs`**: The initial visual audit found every Settings row rendering `"null"` on real desktop captures, because `PrefItem`/`item_json()` omitted `en`, `zh`, `help`, `helpZh`, `when`, `unless`, and `unit`. All 7 fields were preserved in `prefs.rs`, `schema_json_shape` was strengthened, all 3 platforms were rebuilt, and the fix was confirmed via refreshed desktop captures (`populated-light-1280x800-settings.png`, `populated-dark-850x603-settings.png`).
