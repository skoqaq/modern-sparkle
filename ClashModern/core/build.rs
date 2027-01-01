//! Inject the single-source release version from the repository VERSION file
//! into the crate so logs and UI never drift from the packaged version.
fn main() {
    let manifest_dir = std::env::var("CARGO_MANIFEST_DIR").unwrap_or_default();
    let version_path = std::path::Path::new(&manifest_dir)
        .join("..")
        .join("..")
        .join("VERSION");
    println!("cargo:rerun-if-changed={}", version_path.display());
    let version = std::fs::read_to_string(&version_path)
        .map(|s| s.trim().to_string())
        .ok()
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| env!("CARGO_PKG_VERSION").to_string());
    println!("cargo:rustc-env=CFW_RELEASE_VERSION={version}");
}
