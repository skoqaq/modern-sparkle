# Architecture Review Summary — 2027-01-01

- **Full visual report**: [architecture-review-2027-01-01.html](file:///C:/Users/Kare/AppData/Local/Temp/architecture-review-2027-01-01.html)
- **Revision**: `v2027.01.001` (`HEAD 3bb9a5e`)
- **Hot spots inspected since 2026-12-23**: `5c33601` (Rust SCM host), `19b710c` (LocalSystem & installers), `779c2be` (Vue 3 TS rewrite & sandbox), `acb8195` (startup/chunk/signing audit), `3bb9a5e` (security & FFI ABI v1)
- **ADR honored**: [0001-engine-protocol-pinned-by-fixture-not-codegen.md](../adr/0001-engine-protocol-pinned-by-fixture-not-codegen.md)

## Top Recommendation

**#2 — Pin the subconverter discovery seam across all three products** (`Strong`, `ports & adapters`).
The `779c2be` hardening that removed user-writable discovery paths (`%LOCALAPPDATA%\CFW-Subconverter`, `~/.local/share/cfw-subconverter`) landed only in Electron (`ClashElectron/app/src/main/subconverter.ts`); `ClashModern/core/src/subsconv.rs:97-112` and `ClashNative/bridge/subconverter.go:41-52` still probe them. Pinning one shared fixture gives immediate security parity and **locality** across all three adapters without adding codegen.

## Candidates

| # | Title | Strength | Dependency category | Key files |
|---|---|---|---|---|
| 1 | Consolidate the three Windows SCM host modules | `Strong` | `ports & adapters` | `ClashElectron/service/src/main.rs`, `ClashModern/core-service/src/main.rs`, `ClashNative/system/src/service.rs` |
| 2 | Pin the subconverter discovery seam across all three products | `Strong` | `ports & adapters` | `ClashElectron/app/src/main/subconverter.ts`, `ClashModern/core/src/subsconv.rs`, `ClashNative/bridge/subconverter.go` |
| 3 | Pin Electron's IPC surface and pull handlers out of `main/index.ts` | `Strong` | `in-process` | `ClashElectron/app/src/shared/ipc.ts`, `ClashElectron/app/src/preload/index.ts`, `ClashElectron/app/src/main/index.ts` |
| 4 | Deepen Electron's Windows shell execution seam | `Strong` | `ports & adapters` | `ClashElectron/app/src/main/service.ts`, `ClashElectron/app/src/main/sysproxy.ts` |
| 5 | Shrink ClashModern `dispatch.rs` behind the existing protocol seam | `Worth exploring` | `in-process` | `ClashModern/core/src/dispatch.rs`, `ClashModern/core/src/protocol.rs`, `ClashModern/core/src/catalog.rs` |
| 6 | Collapse Electron's profile-transform call chain | `Worth exploring` | `local-substitutable` | `ClashElectron/app/src/main/profiles.ts`, `ClashElectron/app/src/main/parsers.ts`, `ClashElectron/app/src/main/js-sandbox.ts` |
