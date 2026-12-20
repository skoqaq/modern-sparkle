# `/learn` Proposal — Reusable Rules & Skills from ClashModern

This document records engineering guardrails verified during the build and audit of **ClashModern** across Windows, Linux, and Android. Per the `/learn` workflow, no global rules or skill files outside `ClashModern/` are modified. Review each item before promoting it to `.gemini/rules/` or `.gemini/skills/`.

## 1. Proposed Rule Additions (Verification & Boundary Discipline)

### R-SCHEMA-ROUNDTRIP: Assert Full UI-Consumed Fields at the FFI/Bridge Boundary
- **Incident**: `ClashModern/core/src/prefs.rs` parsed `preferences.json` into `PrefItem` without `en`, `zh`, `help`, `helpZh`, `when`, `unless`, and `unit`. Rust unit tests only checked `key` strings, while Flutter widget tests used hardcoded mock fixtures in `mocks.dart`, so all real-app Settings rows rendered `"null"` until visual screenshot inspection detected the issue.
- **Rule**: When a native bridge/FFI crate transforms an embedded schema consumed by a UI layer, add a unit test that asserts every UI-consumed display/conditional field (`en`, `zh`, `help`, `when`, `unless`, `unit`) on concrete serialized output. Do not rely on UI mock fixtures alone.

### R-GRADLEC-ISOLATION: Pin `GRADLE_USER_HOME` Inside Project `.build/`
- **Incident**: Running `build-android.ps1` without `GRADLE_USER_HOME` caused the Gradle Wrapper to hang while attempting a fresh `gradle-9.5.0-all.zip` download under `%USERPROFILE%\.gradle`, even though `ClashModern\.build\gradle-home` already held the complete warmed wrapper and dependency cache.
- **Rule**: Android build scripts in proxy/offline-sensitive Windows workspaces must explicitly set `GRADLE_USER_HOME` to the repo-local `.build/gradle-home` directory.

### R-GOLDEN-PATH-BOUNDARY: Anchor Relative Test Outputs Inside the Subproject
- **Incident**: `ClashModern/app/test/golden_mobile_test.dart` used `../../../dist/screenshots/mobile/...`, writing 20 PNGs outside `ClashModern/` into the parent repo `dist/screenshots/`.
- **Rule**: Relative test output paths in nested apps (`<subproject>/app/test/`) must account for directory depth (`../../dist/...`). Workspace-boundary checks must verify that no output lands outside the target project directory.

## 2. Proposed Skill Patterns (Cross-Platform Rust FFI + Memory Architecture)

1. **No-`bindgen` Cross-Platform Rust FFI (`Windows MSVC + Linux + Android NDK`)**:
   - If a tri-platform pipeline lacks a prebuilt `libclang`, avoid crates that require `libclang`/`bindgen` (`rquickjs-sys`, `aws-lc-rs`). Use pure-Rust `boa_engine` (`default-features = false` + wall-clock/loop-budget bounds), pure-Rust Starlark evaluators, and `ureq`/`rustls` (`ring` with explicit NDK `CC_<triple>`/`AR_<triple>`).
2. **Visibility-Gated Polling & Working-Set Trim for Tray Desktop Apps**:
   - If a tray desktop app is hidden, suspend 1s UI polling, clear transient caches (`imageCache`, view buffers), and invoke the OS working-set trim (`EmptyWorkingSet` on Windows / `malloc_trim(0)` on Linux) to reduce resident footprint (measured: `230 MiB -> 28.9 MiB`).
3. **Skip-Flutter Sync Guard in Multi-Language Build Scripts**:
   - If a Windows build script supports `-SkipFlutter` to rebuild only native DLLs and binaries, copy the updated files into the existing `runner/Release/` directory, so local test probes and UI screenshot harnesses do not run stale binaries.
