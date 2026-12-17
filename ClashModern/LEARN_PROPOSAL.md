# `/learn` Proposal — Reusable Rules & Skills from ClashModern

This proposal distills verified engineering guardrails from building and auditing **ClashModern** across Windows, Linux, and Android. Per `/learn` workflow, **no global rules or skill files outside `ClashModern/` have been modified**; review before promoting any item to `.gemini/rules/` or `.gemini/skills/`.

## 1. Proposed Rule Additions (Verification & Boundary Discipline)

### R-SCHEMA-ROUNDTRIP: Assert Full UI-Consumed Fields at the FFI/Bridge Boundary
- **Incident**: `ClashModern/core/src/prefs.rs` parsed `preferences.json` into `PrefItem` without `en`, `zh`, `help`, `helpZh`, `when`, `unless`, and `unit`. Rust unit tests only checked `key` strings, while Flutter widget tests used hardcoded mock fixtures in `mocks.dart`, allowing all real-app Settings rows to render `"null"` until visual screenshot inspection caught it.
- **Rule**: Whenever a native bridge/FFI crate transforms an embedded schema consumed by a UI layer, add a unit test asserting every UI-consumed display/conditional field (`en`, `zh`, `help`, `when`, `unless`, `unit`) on concrete serialized output, never relying solely on UI mock fixtures.

### R-GRADLEC-ISOLATION: Pin `GRADLE_USER_HOME` Inside Project `.build/`
- **Incident**: Running `build-android.ps1` without `GRADLE_USER_HOME` caused Gradle Wrapper to hang attempting a fresh `gradle-9.5.0-all.zip` download under `%USERPROFILE%\.gradle`, even though `ClashModern\.build\gradle-home` already held the complete warmed wrapper & dependency cache.
- **Rule**: Android build scripts in proxy/offline-sensitive Windows workspaces must explicitly set `GRADLE_USER_HOME` to the repo-local `.build/gradle-home` directory.

### R-GOLDEN-PATH-BOUNDARY: Anchor Relative Test Outputs Inside the Subproject
- **Incident**: `ClashModern/app/test/golden_mobile_test.dart` used `../../../dist/screenshots/mobile/...`, writing 20 PNGs outside `ClashModern/` into the parent repo `dist/screenshots/`.
- **Rule**: Relative test output paths in nested apps (`<subproject>/app/test/`) must count directory depth carefully (`../../dist/...`) and workspace-boundary checks should verify zero unintended outputs outside the target project directory.

## 2. Proposed Skill Patterns (Cross-Platform Rust FFI + Memory Architecture)

1. **No-`bindgen` Cross-Platform Rust FFI (`Windows MSVC + Linux + Android NDK`)**:
   - Avoid crates requiring `libclang`/`bindgen` (`rquickjs-sys`, `aws-lc-rs`) in tri-platform pipelines without prebuilt `libclang`. Use pure-Rust `boa_engine` (`default-features = false` + wall-clock/loop-budget bounds), pure-Rust Starlark evaluators, and `ureq`/`rustls` (`ring` with explicit NDK `CC_<triple>`/`AR_<triple>`).
2. **Visibility-Gated Polling & Working-Set Trim for Tray Desktop Apps**:
   - Suspend 1s UI polling while hidden in tray, clear transient caches (`imageCache`, view buffers), and invoke OS trim (`EmptyWorkingSet` on Windows / `malloc_trim(0)` on Linux) to cut resident footprint (`230 MiB -> 28.9 MiB` measured).
3. **Skip-Flutter Sync Guard in Multi-Language Build Scripts**:
   - When Windows build scripts support `-SkipFlutter` to rebuild only native DLLs/binaries, still copy updated DLLs/binaries into the pre-existing `runner/Release/` directory so local test probes and UI screenshot harnesses never run stale binaries.
