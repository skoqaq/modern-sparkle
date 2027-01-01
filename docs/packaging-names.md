# Release artifact names

Canonical pattern (PascalCase product, hyphen separators, no `latest`, no channel on stable):

```
ModernSparkle[-Edition]-{VERSION}-{os}-{arch}[-setup|-portable|-universal].{ext}
```

| Product | Example |
| :--- | :--- |
| Electron Classic | `ModernSparkle-Classic-2027.01.003-windows-x64-setup.exe` |
| Electron MIUIX | `ModernSparkle-MIUIX-2027.01.003-windows-x64-setup.exe` |
| Native Windows | `ModernSparkle-Native-2027.01.003-windows-x64-setup.exe` |
| Native Linux deb | `ModernSparkle-Native-2027.01.003-linux-amd64.deb` |
| Modern Windows setup | `ModernSparkle-2027.01.003-windows-x64-setup.exe` |
| Modern Windows portable | `ModernSparkle-2027.01.003-windows-x64-portable.zip` |
| Modern Windows ARM64 portable | `ModernSparkle-2027.01.003-windows-arm64-portable.zip` |
| Modern Linux deb | `ModernSparkle-2027.01.003-linux-amd64.deb` |
| Modern Linux ARM64 deb | `ModernSparkle-2027.01.003-linux-arm64.deb` |
| Modern Linux ARM64 portable | `ModernSparkle-2027.01.003-linux-arm64-portable.tar.gz` |
| Modern AppImage | `ModernSparkle-2027.01.003-linux-x86_64.AppImage` |
| Modern Android | `ModernSparkle-2027.01.003-android-universal.apk` / `android-arm64-v8a` |

Linux arch is **not** unified: deb uses `amd64`/`arm64`; AppImage uses `x86_64`/`aarch64`.

Subconverter keeps `CFW.Subconverter.{VERSION}.{os}-{arch}.zip|tar.gz` plus `.sha256`.

Portable zip/tar root is `ModernSparkle[-Edition]-{VERSION}-{os}-{arch}/`.

Install directories (AppId / service names / `%APPDATA%` unchanged):

| Product | `{app}` | Main exe |
| :--- | :--- | :--- |
| Classic | `{autopf}\ModernSparkle-Classic` | `ModernSparkle-Classic.exe` |
| MIUIX | `{autopf}\ModernSparkle-MIUIX` | `ModernSparkle-MIUIX.exe` |
| Native | `{autopf}\ModernSparkle-Native` | `ModernSparkle-Native.exe` |
| Modern | `{autopf}\ModernSparkle` | `ModernSparkle.exe` |

Do not rename `clashmodern_core`, `libclash.so`, `mihomo`, `wintun.dll`, `MihomoService.exe`, `clashmodern-service`, `cfw-bridge`, or `cfw-system`.

Check: `pwsh -File tools/check-artifact-names.ps1`.

Known legacy dist exception: `CFW.Mihomo.MIUIX.Setup.2026.12.003.x64.exe` is explicitly allowlisted in `tools/check-artifact-names.ps1` until that old local artifact is removed or archived.
