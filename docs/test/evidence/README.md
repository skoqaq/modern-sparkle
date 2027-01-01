# Audit evidence (2027-01-02)

Read-only captures for goal closeout. Not CI artifacts.

| File | Description |
| --- | --- |
| `p05-convert-smoke-20270102.txt` | `tools/smoke-profiles-convert.ps1` stdout (Go unit pass; HTTP skip without PE) |
| `tray-cdp-probe-20270102.txt` | `tools/probe-electron-cdp.ps1 -RelaxTrayShellCheck` capture |

Regenerate:

```powershell
pwsh -File tools/smoke-profiles-convert.ps1 | Tee-Object docs/test/evidence/p05-convert-smoke-20270102.txt
pwsh -File tools/probe-electron-cdp.ps1 -RelaxTrayShellCheck | Tee-Object docs/test/evidence/tray-cdp-probe-20270102.txt
```