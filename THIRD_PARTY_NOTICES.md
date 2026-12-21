# Third-Party Open Source Notices

This repository is licensed under the **GNU General Public License v3.0** (see [`LICENSE`](LICENSE)) for its original source code. Third-party open-source components, fonts, and upstream tools retain their respective licenses listed below.

## Scope and Upstream Boundary

- **`electron/`** contains build-time patch scripts, stylesheets, localization dictionaries, and runtime maintenance helpers. It does **not** include the proprietary Clash for Windows `0.20.21` installer, extracted `app.asar`, or original `renderer.js` / `main.js` bundles. Users building `electron/` must supply the original `0.20.21` installer locally (SHA-256 verified during build).
- **`Native/`** and **`modern/`** are independent cross-platform client implementations compatible with `0.20.21` profile formats.
- This project is an unofficial maintenance/rebuild effort and is not affiliated with, sponsored by, or endorsed by the original Clash for Windows author.

---

## Core, Runtime, and Packaging Components

| Component | Version / Pin | License | Upstream | Local License |
| --- | --- | --- | --- | --- |
| **Mihomo** | `v1.19.35` (`electron/`, `modern/android_core`); `v1.19.34` (`Native/.build`) | GPL-3.0 | https://github.com/MetaCubeX/mihomo | [`Native/tools/Mihomo-LICENSE`](Native/tools/Mihomo-LICENSE) |
| **subconverter** *(distributed separately, never bundled in client installers)* | `v0.9.2` | GPL-3.0 | https://github.com/MetaCubeX/subconverter | Distributed in standalone archive |
| **sub-web** *(adapted Vue 3 frontend)* | repo copy | MIT | https://github.com/careywong/sub-web | [`sub-web/LICENSE`](sub-web/LICENSE) |
| **Electron** *(bundled in `electron/` builds)* | `v45.7.0` | MIT | https://github.com/electron/electron | Upstream release |
| **WinSW** *(Windows service wrapper in `electron/`)* | `v2.14.2` | MIT | https://github.com/winsw/winsw | Fetched by `electron/prepare.sh` |
| **tap-windows6** *(Windows TAP driver in installers)* | `9.27.0` | GPL-2.0 | https://github.com/OpenVPN/tap-windows6 | Upstream release |
| **Wintun** *(Windows TUN driver)* | bundled binary | Prebuilt binary license (WireGuard) | https://www.wintun.net/ | Upstream release |
| **rcedit** *(version/icon editor, redistributed unsigned)* | `5.0.2` | MIT | https://github.com/electron/rcedit | Fetched by `electron/prepare.sh` |
| **Flutter / Dart SDK** | Flutter `3.50.1` | BSD-3-Clause | https://github.com/flutter/flutter | Upstream SDK |
| **Inno Setup** *(build-time installer compiler)* | `7.1.1` | Inno Setup License | https://jrsoftware.org/isinfo.php | Build tool only |
| **GeoIP database (`Country.mmdb`)** | bundled artifact | Upstream database terms | https://www.maxmind.com / MetaCubeX geodata | Build artifact |

---

## Fonts and Emoji Assets

| Asset | File(s) | License | Upstream / Notice |
| --- | --- | --- | --- |
| **MiSans Variable Font** | `Native/desktop/assets/MiSansVF.ttf`, `modern/app/assets/MiSansVF.ttf` *(subset)* | MiSans Font Intellectual Property License (Xiaomi) | [`Native/desktop/assets/MiSans-License.pdf`](Native/desktop/assets/MiSans-License.pdf) |
| **Twemoji Mozilla** | `Native/desktop/assets/TwemojiMozilla.ttf`, `modern/app/assets/TwemojiMozilla.ttf` *(also copied to `electron/` bundle at build time)* | CC-BY 4.0 (graphics) / MPL-2.0 (Mozilla font packaging) | https://github.com/mozilla/twemoji-colr |

---

## Key Direct Dependencies by Subproject

Complete transitive dependency lists and exact resolved versions are pinned in each subproject's lockfile (`go.sum`, `Cargo.lock`, `pubspec.lock`, `package-lock.json`, `yarn.lock`).

### `Native/bridge` (Go `1.27.4`)
- `github.com/dop251/goja` — MIT
- `github.com/epiclabs-io/diff3` — MIT
- `github.com/getsentry/sentry-go` — BSD-2-Clause
- `github.com/gofrs/flock` — BSD-3-Clause
- `github.com/oschwald/maxminddb-golang` — ISC
- `github.com/robfig/cron/v3` — MIT
- `github.com/skip2/go-qrcode` — MIT
- `go.starlark.net` — BSD-3-Clause
- `go.yaml.in/yaml/v3` — MIT / Apache-2.0

### `modern/android_core` (Go `1.27.4`)
- `github.com/metacubex/mihomo` `v1.19.35` — GPL-3.0 (plus transitive dependencies in `modern/android_core/go.sum`)

### `modern/core` and `modern/core-service` (Rust)
- `serde`, `serde_json` — MIT / Apache-2.0
- `serde_yaml_ng` — MIT
- `boa_engine` — Unlicense / MIT
- `ureq`, `rustls`, `webpki-roots` — MIT / Apache-2.0 / ISC
- `diffy`, `maxminddb`, `qrcode`, `png`, `regex`, `url`, `sha2`, `base64`, `flate2`, `tar`, `zip`, `ipnet`, `chrono`, `rand`, `winreg`, `windows-sys`, `libc` — permissive licenses (MIT / Apache-2.0 / BSD-3-Clause / ISC / Zlib)

### `Native/desktop` and `modern/app` (Flutter / Dart)
- `material_ui`, `ffi`, `file_selector`, `window_manager`, `tray_manager`, `hotkey_manager`, `desktop_drop` — BSD-3-Clause / MIT
- `sentry_flutter` *(`Native/desktop` only)* — MIT

### `sub-web` (Node / Vue 3)
- Vue 3, Vue Router 4, Element Plus, Axios, Vite 8 — MIT (see `sub-web/package.json` and `sub-web/yarn.lock`)

---

## Notice Maintenance

When adding, upgrading, or removing bundled binaries, fonts, or direct dependencies, update this file alongside the corresponding lockfile (`go.sum`, `Cargo.lock`, `pubspec.lock`, `package-lock.json`, `yarn.lock`).
