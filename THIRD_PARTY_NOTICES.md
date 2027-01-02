# Third-Party Open Source Notices

This repository is licensed under the **GNU General Public License v3.0** (see [`LICENSE`](LICENSE)) for its original source code. Third-party open-source components, fonts, and upstream tools retain their respective licenses listed below. Copies of this notice and the project `LICENSE` are bundled with ClashElectron, ClashNative, ClashModern and the standalone subconverter package.

## Scope and Upstream Boundary

- **`ClashElectron/`** contains the native Vue 3 + TypeScript Electron client, build/packaging scripts, and the Rust service host. It does **not** include the proprietary Clash for Windows `0.20.21` installer, extracted `app.asar`, or original `renderer.js` / `main.js` bundles. Local builds may use assets from the `base-0.20.21` release where explicitly listed below.
- **`ClashNative/`** and **`ClashModern/`** are independent cross-platform client implementations compatible with `0.20.21` profile formats.
- This project is an unofficial maintenance/rebuild effort and is not affiliated with, sponsored by, or endorsed by the original Clash for Windows author.

---

## Core, Runtime, and Packaging Components

| Component | Version / Pin | License | Upstream | Local License / Notice |
| --- | --- | --- | --- | --- |
| **Mihomo** | `v1.19.36` (`ClashElectron/`, `ClashNative/`, `ClashModern/android-core`) | GPL-3.0 | https://github.com/MetaCubeX/mihomo | [`ClashNative/tools/Mihomo-LICENSE`](ClashNative/tools/Mihomo-LICENSE); also bundled in runtime/package `native/` |
| **subconverter** *(distributed separately, never bundled in client installers)* | `v0.9.2` | GPL-3.0 | https://github.com/MetaCubeX/subconverter | [`subconverter/LICENSE`](subconverter/LICENSE), [`subconverter/NOTICE.txt`](subconverter/NOTICE.txt); archives verified by `ClashElectron/fetch-subconverter.ps1` |
| **sub-web** *(adapted Vue 3 frontend)* | repo copy | MIT | https://github.com/careywong/sub-web | [`sub-web/LICENSE`](sub-web/LICENSE) |
| **Electron** *(bundled in `ClashElectron/` builds)* | `v45.8.3` | MIT | https://github.com/electron/electron | `LICENSES.chromium.html` retained in the Electron runtime stage |
| **tap-windows6** *(Windows TAP driver in ClashNative/ClashModern installers)* | `9.27.0` (from `base-0.20.21` assets) | GPL-2.0 | https://github.com/OpenVPN/tap-windows6 | Signed driver/catalog from OpenVPN; license text must accompany redistribution |
| **Wintun** *(Windows TUN driver)* | `0.14.1` | Prebuilt binary license (WireGuard) | https://www.wintun.net/ | Signed by `CN=WireGuard LLC` |
| **EnableLoopback.exe** *(UWP loopback helper)* | from `base-0.20.21` assets | Third-party helper, © Eric Lawrence; redistribution terms require confirmation | Distributed with Clash for Windows 0.20.21 base assets | Signed by `CN=Eric Lawrence`; upstream signature is preserved untouched (verified by `tools/binary-policy.json`) |
| **go-tun2socks.exe** *(ClashNative/ClashModern TAP helper)* | from `base-0.20.21` assets | Upstream project license to be confirmed | https://github.com/Dreamacro/go-tun2socks | Unsigned; hash recorded in package build checks |
| **rcedit** | `5.0.2` (locked in `ClashElectron/tools/package-lock.json`, redistributed unsigned) | MIT | https://github.com/electron/rcedit | `rcedit-LICENSE.txt` copied into runtime maintenance folder |
| **@electron/asar** | `4.3.4` (locked in `ClashElectron/tools/package-lock.json`) | MIT | https://github.com/electron/asar | Build tool only |
| **Flutter / Dart SDK** | Flutter `3.50.4` | BSD-3-Clause | https://github.com/flutter/flutter | Upstream SDK |
| **Inno Setup** | `7.1.1` | Inno Setup License | https://jrsoftware.org/isinfo.php | Build tool only |
| **GeoIP database (`Country.mmdb`)** | aggregated MetaCubeX `country.mmdb` (SHA-256 pinned) | Upstream database terms | https://github.com/MetaCubeX/meta-rules-dat | Bundled database; MaxMind GeoLite fallback is used only when explicitly configured |

---

## Fonts and Emoji Assets

| Asset | File(s) | License | Upstream / Notice |
| --- | --- | --- | --- |
| **MiSans Variable Font** | `ClashNative/desktop/assets/MiSansVF.ttf`, `ClashModern/app/assets/MiSansVF.ttf` *(unmodified full font)* | MiSans Font Intellectual Property License (Xiaomi) | [`ClashNative/desktop/assets/MiSans-License.pdf`](ClashNative/desktop/assets/MiSans-License.pdf), [`ClashModern/app/assets/MiSans-License.pdf`](ClashModern/app/assets/MiSans-License.pdf), also bundled in `ClashElectron/` runtime maintenance |
| **Twemoji Mozilla** | `ClashNative/desktop/assets/TwemojiMozilla.ttf`, `ClashModern/app/assets/TwemojiMozilla.ttf` | CC-BY 4.0 (graphics) / MPL-2.0 (Mozilla font packaging) | https://github.com/mozilla/twemoji-colr |

---

## Key Direct Dependencies by Subproject

Complete transitive dependency lists and exact resolved versions are pinned in each subproject's lockfile (`go.sum`, `Cargo.lock`, `pubspec.lock`, `package-lock.json`, `yarn.lock`).

### `ClashNative/bridge` (Go `1.27.5`)
- `filippo.io/age` `v1.4.0` — BSD-3-Clause
- `github.com/dop251/goja` — MIT
- `github.com/epiclabs-io/diff3` — MIT
- `github.com/getsentry/sentry-go` — BSD-2-Clause
- `github.com/gofrs/flock` — BSD-3-Clause
- `github.com/oschwald/maxminddb-golang` — ISC
- `github.com/robfig/cron/v3` — MIT
- `github.com/skip2/go-qrcode` — MIT
- `go.starlark.net` — BSD-3-Clause
- `go.yaml.in/yaml/v3` — MIT / Apache-2.0

### `ClashModern/android-core` (Go `1.27.5`)
- `github.com/metacubex/mihomo` `v1.19.36` — GPL-3.0 (plus transitive dependencies in `ClashModern/android-core/go.sum`)

### `ClashModern/core`, `ClashModern/core-service`, `ClashElectron/service` (Rust `1.101.0`)
- `age` `0.13` — MIT / Apache-2.0
- `windows-service` — MIT / Apache-2.0
- `serde`, `serde_json` — MIT / Apache-2.0
- `serde_yaml_ng` — MIT
- `boa_engine` — Unlicense / MIT
- `ureq`, `rustls`, `webpki-roots` — MIT / Apache-2.0 / ISC
- `diffy`, `maxminddb`, `qrcode`, `png`, `regex`, `url`, `sha2`, `base64`, `flate2`, `tar`, `zip`, `ipnet`, `chrono`, `rand`, `winreg`, `windows-sys`, `libc` — permissive licenses (MIT / Apache-2.0 / BSD-3-Clause / ISC / Zlib)

### `ClashNative/desktop` and `ClashModern/app` (Flutter / Dart)
- `material_ui`, `ffi`, `file_selector`, `window_manager`, `tray_manager`, `hotkey_manager`, `desktop_drop` — BSD-3-Clause / MIT
- `sentry_flutter` *(`ClashNative/desktop` only)* — MIT

### `ClashElectron/app` (Node / Vue 3)
- Vue 3, Vue Router, Pinia, CodeMirror 6, `age-encryption` (`0.4.0`), `yaml`, `qrcode`, `re2js`, Vite, esbuild, Vitest, `vue-tsc`, `@types/node` (`26.6.12`) — MIT / BSD; TypeScript (`6.0.3`) — Apache-2.0 (see `ClashElectron/app/package-lock.json`)

### `sub-web` (Node / Vue 3)
- Vue 3, Vue Router, Element Plus, Axios, Vite — MIT (see `sub-web/package.json` and `sub-web/yarn.lock`)

---

## Notice Maintenance

When adding, upgrading, or removing bundled binaries, fonts, or direct dependencies, update this file alongside the corresponding lockfile (`go.sum`, `Cargo.lock`, `pubspec.lock`, `package-lock.json`, `yarn.lock`) and refresh the copied notices in `ClashNative/desktop/assets/` and `ClashModern/app/assets/`.
