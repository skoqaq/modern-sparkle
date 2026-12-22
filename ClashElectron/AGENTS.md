# ClashElectron

Cross-product rules live in `../AGENTS.md`; read it first. Only the Electron rebuild specifics are here.

- This is a patch pipeline over the original 0.20.21 app (`Clash.for.Windows.Setup.0.20.21.exe` at repo root), not a standalone Electron project. Entry: from the repo root under WSL, `export HOME=/home/sako` then `bash ClashElectron/prepare.sh`.
- `patch.py` is exact-string surgery on Prettier-formatted `renderer.js`/`main.js`; `once()` asserts each anchor occurs exactly once. Never reformat the bundles or rewrite anchors. `prepare.sh` must feed prettier over **stdin** (`--parser babel --stdin-filepath`); passing a DrvFS path silently no-ops.
- `package.json`'s `0.20.21` is a template rewritten by `patch.py`; there are no npm scripts. Do not run `npm start` / `npm test`.
- Styles: inject `common.css` always, `miuix.css` + `<html class="miuix">` only for MIUIX. Fonts: `patch.py` bundles `CFW MiSans` (`MiSansVF.ttf`) + `CFW Emoji` (`TwemojiMozilla.ttf`) from `../ClashNative/desktop/assets/`; do not reintroduce system fonts as primary.
- Localization only wraps strings present in `zh-CN.json` (`localize-build.cjs`). Do not translate Material icon ligatures, profile names, connection payloads, or rule text.
- Signing: `sign-policy.ps1` is shared, ASCII-only and PS 5.1 compatible. `build-inno.ps1` reuses a valid signed `general-{Edition}.ps1` when its unsigned body matches `general-windows.ps1`, and requires valid signatures on `-Branded`/`-Maintenance` inputs; `package.py` honors `CFW_REUSE_BRANDED=1`. Authenticode `/d` descriptions are `Clash Electron Classic` / `Clash Electron MIUIX`. Certum SimplySign quota is limited — never re-sign unchanged binaries.
- Outputs go to `../dist/ClashElectron/`; `package-subconverter.ps1` writes `../dist/Subconverter/`. Never bundle `subconverter` into installers. `CFW_SKIP_SIGN=1` on `prepare.sh` skips signing and the signature gates.
- `installer.iss` includes local `wizard-options.iss`, which is also included by `ClashNative` and `ClashModern`; changes to `CloseInstallDirProcesses` or other shared `[Code]` helpers affect all three installers.
- Never edit the live installs (`C:\Program Files\CFW Mihomo *`); E2E probes use portable `data/` + `--user-data-dir=<temp>` + `--remote-debugging-port`.
