//! Backup / restore of dashboard state (settings.yaml + the subscription
//! catalog + profile files) as a single zip. The archive format is shared
//! with the desktop build, so a backup created on Windows restores on
//! Android and vice versa (`backup-export` / `backup-import` RPCs).
//!
//! Import only keeps settings keys the schema recognises on the importing
//! platform: unknown keys from a newer export are skipped, desktop-only
//! keys are skipped on Android, and Android-only keys are skipped on the
//! desktop. Profile files are replaced wholesale.

use std::fs;
use std::io::{Read, Write};
use std::path::Path;

use serde_json::json;

const MANIFEST: &str = "backup.json";
const SETTINGS: &str = "settings.yaml";
const CATALOG: &str = "list.yml";
const PROFILE_PREFIX: &str = "profiles/";

/// Write the archive and return its path.
pub fn export(engine: &crate::engine::Engine) -> Result<String, String> {
    let dir = engine.root.join("backups");
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let stamp = chrono::Local::now().format("%Y%m%d-%H%M%S");
    let path = dir.join(format!("cfw-backup-{stamp}.zip"));
    let file = fs::File::create(&path).map_err(|e| e.to_string())?;
    let mut zip = zip::ZipWriter::new(file);
    let options = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated);

    let manifest = json!({
        "app": "cfw-backup",
        "source": "clashmodern",
        "format": 1,
        "created": chrono::Local::now().format("%Y-%m-%dT%H:%M:%S%:z").to_string(),
        "profiles": engine.catalog.files.len(),
    });
    zip.start_file(MANIFEST, options)
        .map_err(|e| e.to_string())?;
    zip.write_all(
        serde_json::to_string(&manifest)
            .map_err(|e| e.to_string())?
            .as_bytes(),
    )
    .map_err(|e| e.to_string())?;

    let settings_text = serde_yaml_ng::to_string(&engine.settings).map_err(|e| e.to_string())?;
    zip.start_file(SETTINGS, options)
        .map_err(|e| e.to_string())?;
    zip.write_all(settings_text.as_bytes())
        .map_err(|e| e.to_string())?;

    let catalog_text = serde_yaml_ng::to_string(&engine.catalog).map_err(|e| e.to_string())?;
    zip.start_file(CATALOG, options)
        .map_err(|e| e.to_string())?;
    zip.write_all(catalog_text.as_bytes())
        .map_err(|e| e.to_string())?;

    for p in &engine.catalog.files {
        let file = engine.profiles.join(&p.time);
        if !file.is_file() {
            continue;
        }
        zip.start_file(format!("{PROFILE_PREFIX}{}", p.time), options)
            .map_err(|e| e.to_string())?;
        let mut source = fs::File::open(&file).map_err(|e| e.to_string())?;
        std::io::copy(&mut source, &mut zip).map_err(|e| e.to_string())?;
    }

    zip.finish().map_err(|e| e.to_string())?;
    Ok(path.to_string_lossy().to_string())
}

/// Restore from an archive. Settings keys unknown to this build (or gated to
/// another platform) are skipped; profile files are replaced wholesale; the
/// runtime configuration is re-rendered and a live desktop core re-applies it.
pub fn import(engine: &mut crate::engine::Engine, archive_path: &Path) -> Result<(), String> {
    let file = fs::File::open(archive_path).map_err(|e| e.to_string())?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| e.to_string())?;

    let mut manifest = String::new();
    let mut settings_yaml: Option<String> = None;
    let mut catalog_yaml: Option<String> = None;
    let mut profiles: Vec<(String, Vec<u8>)> = Vec::new();
    for i in 0..archive.len() {
        let mut entry = archive.by_index(i).map_err(|e| e.to_string())?;
        // Reject absolute paths and traversal (zip-slip) before anything else.
        let name = entry.name().map_err(|e| e.to_string())?.to_string();
        if name.starts_with('/') || name.starts_with('\\') || name.contains("..") {
            continue;
        }
        let mut bytes = Vec::new();
        entry.read_to_end(&mut bytes).map_err(|e| e.to_string())?;
        if name == MANIFEST {
            manifest = String::from_utf8_lossy(&bytes).to_string();
        } else if name == SETTINGS {
            settings_yaml = Some(String::from_utf8_lossy(&bytes).to_string());
        } else if name == CATALOG {
            catalog_yaml = Some(String::from_utf8_lossy(&bytes).to_string());
        } else if let Some(rest) = name.strip_prefix(PROFILE_PREFIX) {
            if !rest.is_empty() && !rest.contains('/') && !rest.contains('\\') {
                profiles.push((rest.to_string(), bytes));
            }
        }
    }

    let manifest_val: serde_json::Value =
        serde_json::from_str(&manifest).map_err(|_| "not a valid CFW backup".to_string())?;
    let app_id = manifest_val
        .get("app")
        .and_then(|v| v.as_str())
        .unwrap_or("");
    let format = manifest_val
        .get("format")
        .and_then(|v| v.as_u64())
        .unwrap_or(0);
    if format != 1
        || !matches!(
            app_id,
            "cfw-backup" | "clashmodern" | "clashnative" | "clashelectron"
        )
    {
        return Err("not a supported CFW backup".into());
    }
    let settings_text = settings_yaml.ok_or("backup missing settings.yaml")?;
    let catalog_text = catalog_yaml.ok_or("backup missing list.yml")?;

    // Parse before touching anything so a broken archive never corrupts the
    // live state.
    let new_settings: serde_yaml_ng::Mapping =
        serde_yaml_ng::from_str(&settings_text).map_err(|e| format!("invalid settings: {e}"))?;
    let new_catalog: crate::catalog::Catalog = {
        let mapping = crate::yamlx::decode_mapping_str(&catalog_text)?;
        crate::catalog::catalog_from_mapping(&mapping)?
    };

    // Keep only keys this build recognises on this platform; everything else
    // (foreign keys, newer keys, other-platform keys) is skipped.
    let schema = crate::prefs::load_catalog();
    let platform = engine.platform_os();
    let mut imported = serde_yaml_ng::Mapping::new();
    for (key, value) in &new_settings {
        let key_str = match key {
            serde_yaml_ng::Value::String(s) => s.as_str(),
            _ => continue,
        };
        if let Ok(valid) =
            crate::prefs::validate_preference(&schema, key_str, value, platform, &engine.root)
        {
            imported.insert(key.clone(), valid);
        }
    }

    // Replace profile files: drop every tracked file first so removed
    // subscriptions do not linger as orphans.
    for p in &engine.catalog.files {
        let old = engine.profiles.join(&p.time);
        if old.is_file() {
            fs::remove_file(&old).map_err(|e| e.to_string())?;
        }
    }
    fs::write(engine.profiles.join(CATALOG), &catalog_text).map_err(|e| e.to_string())?;
    for (name, bytes) in &profiles {
        let target = engine.profiles.join(name);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        fs::write(&target, bytes).map_err(|e| e.to_string())?;
    }

    engine.settings = imported;
    crate::engine::persist_settings(&engine.root, &engine.settings)?;
    engine.catalog = new_catalog;
    engine.catalog_base = engine.catalog.clone();
    engine.save_catalog()?;
    engine.load_index(engine.catalog.index, None)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn export_import_roundtrip_restores_settings_and_profiles() {
        let root = std::env::temp_dir().join(format!("clashmodern-backup-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root).unwrap();
        let mut engine = crate::engine::Engine::open(
            &root,
            &root.join("legacy"),
            Path::new("missing/mihomo"),
            "android",
        )
        .unwrap();

        engine.settings.insert(
            serde_yaml_ng::Value::String("mixed-port".into()),
            17890.into(),
        );
        engine.settings.insert(
            serde_yaml_ng::Value::String("unified-delay".into()),
            true.into(),
        );
        let time = "111.yml";
        fs::write(engine.profiles.join(time), "port: 17890\n").unwrap();
        engine.catalog.files.push(crate::catalog::Profile {
            time: time.into(),
            name: "Test".into(),
            url: "https://example.invalid/sub".into(),
            ..Default::default()
        });
        engine.catalog.index = 0;

        let archive = export(&engine).unwrap();

        // Wipe the live state the way a fresh install would look.
        engine.settings = serde_yaml_ng::Mapping::new();
        engine.catalog.files.clear();
        engine.catalog.index = -1;
        fs::remove_file(engine.profiles.join(time)).unwrap();

        import(&mut engine, Path::new(&archive)).unwrap();

        assert_eq!(
            engine
                .settings
                .get(serde_yaml_ng::Value::String("mixed-port".into())),
            Some(&17890.into())
        );
        assert_eq!(
            engine
                .settings
                .get(serde_yaml_ng::Value::String("unified-delay".into())),
            Some(&true.into())
        );
        assert_eq!(engine.catalog.files.len(), 1);
        assert_eq!(engine.catalog.files[0].time, time);
        assert!(engine.profiles.join(time).is_file());
        // The android load_index re-rendered the tunnel config.
        assert!(engine.root.join("runtime.yaml").is_file());
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn import_accepts_legacy_and_cross_product_manifests() {
        for (app, source) in [
            ("clashmodern", ""),
            ("cfw-backup", "clashnative"),
            ("cfw-backup", "clashelectron"),
        ] {
            let root = std::env::temp_dir().join(format!(
                "clashmodern-backup-compat-{}-{}-{}",
                app,
                source,
                std::process::id()
            ));
            let _ = fs::remove_dir_all(&root);
            fs::create_dir_all(&root).unwrap();
            let mut engine = crate::engine::Engine::open(
                &root,
                &root.join("legacy"),
                Path::new("missing/mihomo"),
                "android",
            )
            .unwrap();
            let zip_path = root.join("compat.zip");
            {
                let f = fs::File::create(&zip_path).unwrap();
                let mut z = zip::ZipWriter::new(f);
                let opts = zip::write::SimpleFileOptions::default();
                let manifest = if source.is_empty() {
                    json!({"app": app, "format": 1, "profiles": 1})
                } else {
                    json!({"app": app, "source": source, "format": 1, "profiles": 1})
                };
                z.start_file(MANIFEST, opts).unwrap();
                z.write_all(serde_json::to_string(&manifest).unwrap().as_bytes())
                    .unwrap();
                z.start_file(SETTINGS, opts).unwrap();
                z.write_all(b"mixed-port: 17891\n").unwrap();
                z.start_file(CATALOG, opts).unwrap();
                z.write_all(b"files:\n  - time: 222.yml\n    name: Cross\n    url: ''\nindex: 0\n")
                    .unwrap();
                z.start_file("profiles/222.yml", opts).unwrap();
                z.write_all(b"port: 17891\n").unwrap();
                z.finish().unwrap();
            }
            import(&mut engine, &zip_path).unwrap();
            assert_eq!(engine.catalog.files.len(), 1);
            assert_eq!(engine.catalog.files[0].time, "222.yml");
            assert_eq!(
                engine
                    .settings
                    .get(serde_yaml_ng::Value::String("mixed-port".into())),
                Some(&17891.into())
            );
            engine.shutdown_signal();
            let _ = fs::remove_dir_all(&root);
        }
    }
}
