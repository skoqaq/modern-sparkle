//! clashmodern_core — consolidated Rust core for ClashModern.
//!
//! Loaded by the Flutter desktop app through `dart:ffi` (see `app/lib/src/core/core_ffi.dart`)
//! and by the Python black-box harness (`tests/e2e/ffi_harness.py`). The crate is also built
//! as an `rlib` so the workspace unit tests can exercise internals directly.

pub mod age_crypto;
pub mod android;
pub mod backup;
pub mod catalog;
pub mod conns;
pub mod coreupd;
pub mod cronx;
pub mod dispatch;
pub mod engine;
pub mod fetch;
pub mod ffi;
pub mod geo;
pub mod prefs;
pub mod protocol;
pub mod render;
pub mod scripts;
pub mod service_ctl;
pub mod starlark;
pub mod subsconv;
pub mod sysops;
pub mod sysproxy;
pub mod tap;
pub mod util;
pub mod yamlx;

/// Library version reported through diagnostics.
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
