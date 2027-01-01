//! Backup / restore of dashboard state (settings.yaml + the subscription
//! catalog + profile files) as a single zip, optionally wrapped in `age` v1
//! encryption (`.zip.age`) using either a passphrase (`scrypt`) or a
//! post-quantum hybrid recipient (`mlkem768x25519`, `age1pq1...`). The archive
//! format is shared with the desktop build, so a backup created on Windows
//! restores on Android and vice versa (`backup-export` / `backup-import` RPCs).
//!
//! Import only keeps settings keys the schema recognises on the importing
//! platform: unknown keys from a newer export are skipped, desktop-only
//! keys are skipped on Android, and Android-only keys are skipped on the
//! desktop. Import is transactional: existing files are snapshotted before
//! replacement and restored if writing or applying the config fails.

use std::collections::{HashMap, HashSet};
use std::fs;
use std::io::{Cursor, Read, Seek, Write};
use std::path::Path;

use serde_json::json;

const MANIFEST: &str = "backup.json";
const SETTINGS: &str = "settings.yaml";
const CATALOG: &str = "list.yml";
const PROFILE_PREFIX: &str = "profiles/";

pub const MAX_ZIP_ENTRIES: usize = 4096;
pub const MAX_ZIP_ENTRY_BYTES: u64 = 64 * 1024 * 1024;
pub const MAX_ZIP_TOTAL_BYTES: u64 = 128 * 1024 * 1024;
const MAX_ARCHIVE_FILE_BYTES: u64 = MAX_ZIP_TOTAL_BYTES + (4 * 1024 * 1024);

fn valid_profile_filename(name: &str) -> bool {
    if !crate::util::valid_filename(name) {
        return false;
    }
    // Windows strips trailing dots/spaces from path components; reject them on
    // every platform so archive entries cannot alias reserved companion names.
    if name.trim_end_matches(['.', ' ']) != name || name.trim().is_empty() {
        return false;
    }
    let lower = name.to_ascii_lowercase();
    lower != CATALOG
        && !lower.ends_with(".base")
        && !lower.ends_with(".base.yml")
        && !lower.ends_with(".change")
        && !lower.ends_with(".change.yml")
}

fn ensure_backups_dir(dir: &Path) -> Result<(), String> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
        let mut builder = fs::DirBuilder::new();
        builder.recursive(true).mode(0o700);
        builder.create(dir).map_err(|e| e.to_string())?;
        let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o700));
    }
    #[cfg(not(unix))]
    {
        fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    }
    Ok(())
}

fn write_archive_file(path: &Path, data: &[u8]) -> Result<(), String> {
    let mut opts = fs::OpenOptions::new();
    opts.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut file = opts.open(path).map_err(|e| e.to_string())?;
    file.write_all(data).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o600));
    }
    Ok(())
}

/// Write an unencrypted `.zip` archive and return its path.
pub fn export(engine: &crate::engine::Engine) -> Result<String, String> {
    export_with_passphrase(engine, None)
}

/// Write an archive (`.zip.age` when `passphrase` is non-empty, `.zip`
/// otherwise) and return its path.
pub fn export_with_passphrase(
    engine: &crate::engine::Engine,
    passphrase: Option<&str>,
) -> Result<String, String> {
    export_with_options(engine, passphrase, None)
}

/// Write an archive (`.zip.age` when `recipient` or `passphrase` is non-empty,
/// `.zip` otherwise) and return its path.
pub fn export_with_options(
    engine: &crate::engine::Engine,
    passphrase: Option<&str>,
    recipient: Option<&str>,
) -> Result<String, String> {
    let dir = engine.root.join("backups");
    ensure_backups_dir(&dir)?;

    let mut zip_bytes = Vec::new();
    {
        let mut zip = zip::ZipWriter::new(Cursor::new(&mut zip_bytes));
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

        let settings_text =
            serde_yaml_ng::to_string(&engine.settings).map_err(|e| e.to_string())?;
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
            if !valid_profile_filename(&p.time) {
                continue;
            }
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
    }

    let stamp = chrono::Local::now().format("%Y%m%d-%H%M%S");
    let recip = recipient.map(str::trim).filter(|s| !s.is_empty());
    let pass = passphrase.filter(|s| !s.is_empty());
    let (filename, payload) = if recip.is_some() && pass.is_some() {
        return Err("specify either recipient or passphrase, not both".into());
    } else if let Some(r) = recip {
        let encrypted = crate::age_crypto::encrypt_with_recipient(&zip_bytes, r)?;
        (format!("cfw-backup-{stamp}.zip.age"), encrypted)
    } else if let Some(p) = pass {
        let encrypted = crate::age_crypto::encrypt_with_passphrase(&zip_bytes, p)?;
        (format!("cfw-backup-{stamp}.zip.age"), encrypted)
    } else {
        (format!("cfw-backup-{stamp}.zip"), zip_bytes)
    };
    let path = dir.join(filename);
    write_archive_file(&path, &payload)?;
    Ok(path.to_string_lossy().to_string())
}

/// Restore from an unencrypted archive.
pub fn import(engine: &mut crate::engine::Engine, archive_path: &Path) -> Result<(), String> {
    import_with_passphrase(engine, archive_path, None)
}

/// Restore from a plain `.zip` or `age`-encrypted `.zip.age` archive using a
/// passphrase. Automatically detects the `age-encryption.org/v1\n` header.
pub fn import_with_passphrase(
    engine: &mut crate::engine::Engine,
    archive_path: &Path,
    passphrase: Option<&str>,
) -> Result<(), String> {
    import_with_options(engine, archive_path, passphrase, None)
}

/// Restore from a plain `.zip` or `age`-encrypted `.zip.age` archive using
/// either an `age` identity (`AGE-SECRET-KEY-PQ-...` / `AGE-SECRET-KEY-1...`)
/// or a passphrase (`scrypt`). Automatically detects the
/// `age-encryption.org/v1\n` header.
pub fn import_with_options(
    engine: &mut crate::engine::Engine,
    archive_path: &Path,
    passphrase: Option<&str>,
    identity: Option<&str>,
) -> Result<(), String> {
    let file = fs::File::open(archive_path).map_err(|e| e.to_string())?;
    let mut raw = Vec::new();
    file.take(MAX_ARCHIVE_FILE_BYTES + 1)
        .read_to_end(&mut raw)
        .map_err(|e| e.to_string())?;
    if raw.len() as u64 > MAX_ARCHIVE_FILE_BYTES {
        return Err("backup archive exceeds maximum allowed size".into());
    }

    let zip_bytes = if crate::age_crypto::is_age_encrypted(&raw) {
        let id = identity.map(str::trim).filter(|s| !s.is_empty());
        let pass = passphrase.filter(|s| !s.is_empty());
        if let Some(i) = id {
            crate::age_crypto::decrypt_with_identity(&raw, i)?
        } else if let Some(p) = pass {
            crate::age_crypto::decrypt_with_passphrase(&raw, p)?
        } else {
            return Err("passphrase or identity is required to decrypt backup".into());
        }
    } else {
        raw
    };
    import_zip_reader(engine, Cursor::new(zip_bytes))
}

fn import_zip_reader<R: Read + Seek>(
    engine: &mut crate::engine::Engine,
    reader: R,
) -> Result<(), String> {
    let mut archive = zip::ZipArchive::new(reader).map_err(|e| e.to_string())?;
    if archive.len() > MAX_ZIP_ENTRIES {
        return Err(format!(
            "backup contains too many entries (max {MAX_ZIP_ENTRIES})"
        ));
    }

    let mut manifest = String::new();
    let mut settings_bytes: Option<Vec<u8>> = None;
    let mut catalog_yaml: Option<String> = None;
    let mut profiles: Vec<(String, Vec<u8>)> = Vec::new();
    let mut total_declared: u64 = 0;
    let mut total_bytes: u64 = 0;

    for i in 0..archive.len() {
        let entry = archive.by_index(i).map_err(|e| e.to_string())?;
        // Reject symlinks before reading anything.
        if let Some(mode) = entry.unix_mode() {
            if (mode & 0o170000) == 0o120000 {
                return Err("backup archive contains a symlink".into());
            }
        }
        // Reject absolute paths and traversal (zip-slip).
        let name = entry.name().map_err(|e| e.to_string())?.to_string();
        if name.starts_with('/') || name.starts_with('\\') || name.contains("..") {
            return Err(format!("invalid backup entry path: {name}"));
        }
        if entry.is_dir() {
            continue;
        }

        let declared = entry.size();
        if declared > MAX_ZIP_ENTRY_BYTES {
            return Err(format!("backup entry exceeds size limit: {name}"));
        }
        total_declared = total_declared.saturating_add(declared);
        if total_declared > MAX_ZIP_TOTAL_BYTES {
            return Err("backup archive uncompressed size exceeds limit".into());
        }

        let mut bytes = Vec::new();
        entry
            .take(MAX_ZIP_ENTRY_BYTES + 1)
            .read_to_end(&mut bytes)
            .map_err(|e| e.to_string())?;
        if bytes.len() as u64 > MAX_ZIP_ENTRY_BYTES {
            return Err(format!("backup entry exceeds size limit: {name}"));
        }
        total_bytes = total_bytes.saturating_add(bytes.len() as u64);
        if total_bytes > MAX_ZIP_TOTAL_BYTES {
            return Err("backup archive uncompressed size exceeds limit".into());
        }

        if name == MANIFEST {
            manifest = String::from_utf8_lossy(&bytes).to_string();
        } else if name == SETTINGS {
            settings_bytes = Some(bytes);
        } else if name == CATALOG {
            catalog_yaml = Some(String::from_utf8_lossy(&bytes).to_string());
        } else if let Some(rest) = name.strip_prefix(PROFILE_PREFIX) {
            if !valid_profile_filename(rest) {
                return Err(format!("invalid profile filename in backup: {rest}"));
            }
            profiles.push((rest.to_string(), bytes));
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
    let settings_raw = settings_bytes.ok_or("backup missing settings.yaml")?;
    let catalog_raw = catalog_yaml.ok_or("backup missing list.yml")?;

    // Sanitize settings.yaml / list.yml before parsing so BOM/control chars match legacy contract.
    let settings_clean = crate::yamlx::sanitize_yaml_bytes(settings_raw);
    let settings_text = String::from_utf8_lossy(&settings_clean);
    let new_settings: serde_yaml_ng::Mapping =
        serde_yaml_ng::from_str(&settings_text).map_err(|e| format!("invalid settings: {e}"))?;

    let catalog_clean = crate::yamlx::sanitize_yaml_bytes(catalog_raw.into_bytes());
    let catalog_text = String::from_utf8(catalog_clean).map_err(|e| e.to_string())?;
    let new_catalog: crate::catalog::Catalog = {
        let mapping = crate::yamlx::decode_mapping_str(&catalog_text)?;
        crate::catalog::catalog_from_mapping(&mapping)?
    };
    for p in &new_catalog.files {
        if !valid_profile_filename(&p.time) {
            return Err(format!("invalid profile filename in catalog: {}", p.time));
        }
    }

    // Keep only keys this build recognises on this platform, starting from the
    // schema defaults so security-sensitive keys such as allow-lan cannot fall
    // through to a profile's own value when omitted from the backup.
    let schema = crate::prefs::load_catalog();
    let platform = engine.platform_os();
    let mut imported = serde_yaml_ng::Mapping::new();
    schema.apply_defaults(&mut imported, false, platform);
    for (key, value) in &new_settings {
        let key_str = match key {
            serde_yaml_ng::Value::String(s) => s.as_str(),
            _ => continue,
        };
        // Backups must never enable arbitrary child process execution.
        if key_str == "childProcessText" {
            continue;
        }
        if let Ok(valid) =
            crate::prefs::validate_preference(&schema, key_str, value, platform, &engine.root)
        {
            imported.insert(key.clone(), valid);
        }
    }
    // Preserve engine-managed keys that are not part of the UI preference schema.
    for key in [
        "coreSecret",
        "serviceMode",
        "activeCore",
        "previousCore",
        "geoURL",
        "geoLicense",
    ] {
        if let Some(value) = engine.settings.get(key) {
            imported.insert(serde_yaml_ng::Value::String(key.into()), value.clone());
        }
    }

    // Transactional apply: snapshot old state and files before any mutation.
    let old_settings = engine.settings.clone();
    let old_catalog = engine.catalog.clone();
    let old_catalog_base = engine.catalog_base.clone();
    let old_settings_file = fs::read(engine.root.join(SETTINGS)).ok();
    let old_catalog_file = fs::read(engine.profiles.join(CATALOG)).ok();

    let mut old_profiles_backup: HashMap<String, Option<Vec<u8>>> = HashMap::new();
    let companion_names = |name: &str| -> Vec<String> {
        let stem = name
            .strip_suffix(".yml")
            .or_else(|| name.strip_suffix(".yaml"))
            .unwrap_or(name);
        vec![format!("{stem}.base.yml"), format!("{stem}.change.yml")]
    };
    for p in &old_catalog.files {
        for candidate in std::iter::once(p.time.clone()).chain(companion_names(&p.time)) {
            let path = engine.profiles.join(&candidate);
            old_profiles_backup.insert(candidate.clone(), fs::read(&path).ok());
        }
    }
    for (name, _) in &profiles {
        for candidate in std::iter::once(name.clone()).chain(companion_names(name)) {
            old_profiles_backup
                .entry(candidate.clone())
                .or_insert_with(|| fs::read(engine.profiles.join(&candidate)).ok());
        }
    }

    let new_catalog_names: HashSet<String> =
        new_catalog.files.iter().map(|p| p.time.clone()).collect();
    let apply_result: Result<(), String> = (|| {
        // Write new profile files and list.yml first (never delete old before writing new).
        for (name, bytes) in &profiles {
            let target = engine.profiles.join(name);
            crate::util::atomic_file(&target, bytes).map_err(|e| e.to_string())?;
        }
        crate::util::atomic_file(&engine.profiles.join(CATALOG), catalog_text.as_bytes())
            .map_err(|e| e.to_string())?;

        let mut persist = imported;
        if crate::util::yscalar_str(&persist, "coreSecret").is_empty() {
            persist.insert(
                serde_yaml_ng::Value::String("coreSecret".into()),
                serde_yaml_ng::Value::String(crate::util::new_secret()?),
            );
        }
        engine.settings = persist;
        engine.core.secret = crate::util::yscalar_str(&engine.settings, "coreSecret");
        crate::engine::persist_settings(&engine.root, &engine.settings)?;
        engine.catalog = new_catalog;
        engine.catalog_base = engine.catalog.clone();
        engine.save_catalog()?;
        engine.load_index(engine.catalog.index, None)?;

        // Remove obsolete tracked profile files and stale base/change companions
        // only after everything succeeded, so restored profiles take effect.
        for p in &old_catalog.files {
            if !new_catalog_names.contains(&p.time) {
                let old = engine.profiles.join(&p.time);
                if old.is_file() {
                    let _ = fs::remove_file(&old);
                }
            }
            for companion in companion_names(&p.time) {
                let path = engine.profiles.join(companion);
                if path.is_file() {
                    let _ = fs::remove_file(&path);
                }
            }
        }
        Ok(())
    })();

    if let Err(err) = apply_result {
        // Roll back in-memory state and on-disk files.
        engine.settings = old_settings;
        engine.catalog = old_catalog;
        engine.catalog_base = old_catalog_base;
        match old_settings_file {
            Some(bytes) => {
                let _ = crate::util::atomic_file(&engine.root.join(SETTINGS), &bytes);
            }
            None => {
                let _ = fs::remove_file(engine.root.join(SETTINGS));
            }
        }
        match old_catalog_file {
            Some(bytes) => {
                let _ = crate::util::atomic_file(&engine.profiles.join(CATALOG), &bytes);
            }
            None => {
                let _ = fs::remove_file(engine.profiles.join(CATALOG));
            }
        }
        for (name, maybe_bytes) in old_profiles_backup {
            let target = engine.profiles.join(name);
            match maybe_bytes {
                Some(bytes) => {
                    let _ = crate::util::atomic_file(&target, &bytes);
                }
                None => {
                    let _ = fs::remove_file(&target);
                }
            }
        }
        return Err(err);
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_engine(tag: &str) -> (std::path::PathBuf, crate::engine::Engine) {
        let root = std::env::temp_dir().join(format!(
            "clashmodern-backup-{tag}-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root).unwrap();
        let engine = crate::engine::Engine::open(
            &root,
            &root.join("legacy"),
            Path::new("missing/mihomo"),
            "android",
        )
        .unwrap();
        (root, engine)
    }

    fn build_zip(entries: &[(&str, &[u8], Option<u32>)]) -> Vec<u8> {
        let mut buf = Vec::new();
        {
            let mut z = zip::ZipWriter::new(Cursor::new(&mut buf));
            for (name, data, mode) in entries {
                let mut opts = zip::write::SimpleFileOptions::default();
                if let Some(m) = mode {
                    opts = opts.unix_permissions(*m);
                }
                z.start_file(*name, opts).unwrap();
                z.write_all(data).unwrap();
            }
            z.finish().unwrap();
        }
        buf
    }

    fn patch_cd_uncompressed(raw: &mut [u8], name: &str, size: u32) -> bool {
        if raw.len() < 22 {
            return false;
        }
        let min_pos = raw.len().saturating_sub(65557);
        let mut eocd = None;
        for i in (min_pos..=raw.len() - 22).rev() {
            if u32::from_le_bytes(raw[i..i + 4].try_into().unwrap()) == 0x0605_4b50 {
                eocd = Some(i);
                break;
            }
        }
        let Some(eocd) = eocd else {
            return false;
        };
        let total = u16::from_le_bytes(raw[eocd + 10..eocd + 12].try_into().unwrap()) as usize;
        let mut pos = u32::from_le_bytes(raw[eocd + 16..eocd + 20].try_into().unwrap()) as usize;
        for _ in 0..total {
            if pos + 46 > raw.len()
                || u32::from_le_bytes(raw[pos..pos + 4].try_into().unwrap()) != 0x0201_4b50
            {
                return false;
            }
            let name_len = u16::from_le_bytes(raw[pos + 28..pos + 30].try_into().unwrap()) as usize;
            let extra_len =
                u16::from_le_bytes(raw[pos + 30..pos + 32].try_into().unwrap()) as usize;
            let comment_len =
                u16::from_le_bytes(raw[pos + 32..pos + 34].try_into().unwrap()) as usize;
            if pos + 46 + name_len > raw.len() {
                return false;
            }
            let entry_name = std::str::from_utf8(&raw[pos + 46..pos + 46 + name_len]).unwrap_or("");
            if entry_name == name {
                raw[pos + 24..pos + 28].copy_from_slice(&size.to_le_bytes());
                let local_off =
                    u32::from_le_bytes(raw[pos + 42..pos + 46].try_into().unwrap()) as usize;
                if local_off + 26 <= raw.len()
                    && u32::from_le_bytes(raw[local_off..local_off + 4].try_into().unwrap())
                        == 0x0403_4b50
                {
                    raw[local_off + 22..local_off + 26].copy_from_slice(&size.to_le_bytes());
                }
                return true;
            }
            pos += 46 + name_len + extra_len + comment_len;
        }
        false
    }

    #[test]
    fn import_prunes_by_catalog_not_zip_entries_alone() {
        let (root, mut engine) = test_engine("prune-catalog");
        let kept = "kept.yml";
        let stale = "stale.yml";
        fs::write(engine.profiles.join(kept), "port: 1\n").unwrap();
        fs::write(engine.profiles.join(stale), "port: 2\n").unwrap();
        engine.catalog.files = vec![
            crate::catalog::Profile {
                time: kept.into(),
                name: "Kept".into(),
                ..Default::default()
            },
            crate::catalog::Profile {
                time: stale.into(),
                name: "Stale".into(),
                ..Default::default()
            },
        ];
        engine.catalog.index = 0;

        let manifest =
            r#"{"app":"cfw-backup","source":"clashmodern","format":1,"profiles":2}"#.as_bytes();
        let catalog = "files:\n  - time: kept.yml\n    name: Kept\n  - time: listed.yml\n    name: Listed\nindex: 0\n";
        let zip = build_zip(&[
            ("backup.json", manifest, None),
            ("settings.yaml", b"mixed-port: 17891\n", None),
            ("list.yml", catalog.as_bytes(), None),
            ("profiles/kept.yml", b"port: 9\n", None),
        ]);
        let archive = engine.root.join("partial.zip");
        fs::write(&archive, zip).unwrap();

        import(&mut engine, &archive).unwrap();
        assert_eq!(
            fs::read_to_string(engine.profiles.join(kept)).unwrap(),
            "port: 9\n"
        );
        assert!(!engine.profiles.join("listed.yml").exists());
        assert!(!engine.profiles.join(stale).exists());
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn export_import_roundtrip_restores_settings_and_profiles() {
        let (root, mut engine) = test_engine("plain");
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
        assert!(archive.ends_with(".zip"));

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
        assert!(engine.root.join("runtime.yaml").is_file());
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn encrypted_export_import_and_wrong_passphrase() {
        let (root, mut engine) = test_engine("encrypted");
        engine.settings.insert(
            serde_yaml_ng::Value::String("mixed-port".into()),
            17892.into(),
        );
        let time = "333.yml";
        fs::write(engine.profiles.join(time), "port: 17892\n").unwrap();
        engine.catalog.files.push(crate::catalog::Profile {
            time: time.into(),
            name: "Secret".into(),
            url: "https://example.invalid/secret".into(),
            ..Default::default()
        });
        engine.catalog.index = 0;

        let archive = export_with_passphrase(&engine, Some("s3cr3t-pass")).unwrap();
        assert!(archive.ends_with(".zip.age"), "{archive}");

        // Wipe state.
        engine.settings = serde_yaml_ng::Mapping::new();
        engine.catalog.files.clear();
        engine.catalog.index = -1;
        fs::remove_file(engine.profiles.join(time)).unwrap();

        // Missing or wrong passphrase must fail without restoring anything.
        assert!(import_with_passphrase(&mut engine, Path::new(&archive), None).is_err());
        assert!(import_with_passphrase(&mut engine, Path::new(&archive), Some("wrong")).is_err());
        assert!(engine.catalog.files.is_empty());

        // Correct passphrase restores everything.
        import_with_passphrase(&mut engine, Path::new(&archive), Some("s3cr3t-pass")).unwrap();
        assert_eq!(engine.catalog.files.len(), 1);
        assert_eq!(engine.catalog.files[0].time, time);
        assert_eq!(
            engine
                .settings
                .get(serde_yaml_ng::Value::String("mixed-port".into())),
            Some(&17892.into())
        );
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn pq_recipient_backup_export_import_and_wrong_identity() {
        let (root, mut engine) = test_engine("pq-encrypted");
        engine.settings.insert(
            serde_yaml_ng::Value::String("mixed-port".into()),
            17895.into(),
        );
        let time = "444.yml";
        fs::write(engine.profiles.join(time), "port: 17895\n").unwrap();
        engine.catalog.files.push(crate::catalog::Profile {
            time: time.into(),
            name: "PQSecret".into(),
            url: "https://example.invalid/pq".into(),
            ..Default::default()
        });
        engine.catalog.index = 0;

        let (identity, recipient) = crate::age_crypto::generate_pq_identity();
        assert!(recipient.starts_with("age1pq1"));
        assert!(identity.starts_with("AGE-SECRET-KEY-PQ-"));

        let archive = export_with_options(&engine, None, Some(&recipient)).unwrap();
        assert!(archive.ends_with(".zip.age"), "{archive}");

        // Cannot pass both recipient and passphrase.
        assert!(export_with_options(&engine, Some("pw"), Some(&recipient)).is_err());

        // Wipe state.
        engine.settings = serde_yaml_ng::Mapping::new();
        engine.catalog.files.clear();
        engine.catalog.index = -1;
        fs::remove_file(engine.profiles.join(time)).unwrap();

        // Missing or wrong identity must fail without restoring anything.
        let (wrong_id, _) = crate::age_crypto::generate_pq_identity();
        assert!(import_with_options(&mut engine, Path::new(&archive), None, None).is_err());
        assert!(
            import_with_options(&mut engine, Path::new(&archive), None, Some(&wrong_id)).is_err()
        );
        assert!(engine.catalog.files.is_empty());

        // Correct PQ identity restores everything.
        import_with_options(&mut engine, Path::new(&archive), None, Some(&identity)).unwrap();
        assert_eq!(engine.catalog.files.len(), 1);
        assert_eq!(engine.catalog.files[0].time, time);
        assert_eq!(
            engine
                .settings
                .get(serde_yaml_ng::Value::String("mixed-port".into())),
            Some(&17895.into())
        );
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn import_rejects_traversal_symlink_and_forbidden_names() {
        let (root, mut engine) = test_engine("reject");
        let manifest = br#"{"app":"cfw-backup","format":1,"profiles":1}"#;
        let settings = b"\xEF\xBB\xBFmixed-port: 17890\n";
        let catalog = b"files:\n  - time: 111.yml\n    name: A\n    url: ''\nindex: 0\n";

        // Path traversal.
        let z = build_zip(&[
            (MANIFEST, manifest, None),
            (SETTINGS, settings, None),
            (CATALOG, catalog, None),
            ("../evil.yml", b"x: 1\n", None),
        ]);
        assert!(import_zip_reader(&mut engine, Cursor::new(z)).is_err());

        // Symlink entry.
        let z = build_zip(&[
            (MANIFEST, manifest, None),
            (SETTINGS, settings, None),
            (CATALOG, catalog, None),
            ("profiles/111.yml", b"/etc/passwd", Some(0o120777)),
        ]);
        assert!(import_zip_reader(&mut engine, Cursor::new(z)).is_err());

        // Forbidden profile names: list.yml, .base.yml, .change.yml.
        for bad in [
            "list.yml",
            "111.base.yml",
            "111.change.yml",
            "111.base",
            "111.change",
        ] {
            let entry_name = format!("profiles/{bad}");
            let z = build_zip(&[
                (MANIFEST, manifest, None),
                (SETTINGS, settings, None),
                (CATALOG, catalog, None),
                (&entry_name, b"x: 1\n", None),
            ]);
            assert!(
                import_zip_reader(&mut engine, Cursor::new(z)).is_err(),
                "should reject {bad}"
            );

            let bad_cat =
                format!("files:\n  - time: {bad}\n    name: Bad\n    url: ''\nindex: 0\n");
            let z2 = build_zip(&[
                (MANIFEST, manifest, None),
                (SETTINGS, settings, None),
                (CATALOG, bad_cat.as_bytes(), None),
            ]);
            assert!(
                import_zip_reader(&mut engine, Cursor::new(z2)).is_err(),
                "should reject catalog time {bad}"
            );
        }

        // Too many entries (zip-bomb entry limit).
        let mut many_buf = Vec::new();
        {
            let mut zw = zip::ZipWriter::new(Cursor::new(&mut many_buf));
            let opts = zip::write::SimpleFileOptions::default();
            for i in 0..(MAX_ZIP_ENTRIES + 1) {
                zw.start_file(format!("x/{i}"), opts).unwrap();
            }
            zw.finish().unwrap();
        }
        assert!(import_zip_reader(&mut engine, Cursor::new(many_buf)).is_err());

        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn import_rolls_back_on_load_index_failure() {
        let (root, mut engine) = test_engine("rollback");
        engine.settings.insert(
            serde_yaml_ng::Value::String("mixed-port".into()),
            17890.into(),
        );
        fs::write(engine.profiles.join("orig.yml"), "port: 17890\n").unwrap();
        engine.catalog.files.push(crate::catalog::Profile {
            time: "orig.yml".into(),
            name: "Original".into(),
            url: String::new(),
            ..Default::default()
        });
        engine.catalog.index = 0;
        engine.save_catalog().unwrap();
        crate::engine::persist_settings(&engine.root, &engine.settings).unwrap();

        // Build a backup whose profile YAML is invalid so `load_index` fails.
        let manifest = br#"{"app":"cfw-backup","format":1,"profiles":1}"#;
        let settings = b"mixed-port: 19999\n";
        let catalog = b"files:\n  - time: bad.yml\n    name: Broken\n    url: ''\nindex: 0\n";
        let z = build_zip(&[
            (MANIFEST, manifest, None),
            (SETTINGS, settings, None),
            (CATALOG, catalog, None),
            ("profiles/bad.yml", b":::not valid yaml[[[", None),
        ]);
        assert!(import_zip_reader(&mut engine, Cursor::new(z)).is_err());

        // Original state and profile file must remain intact.
        assert_eq!(engine.catalog.files.len(), 1);
        assert_eq!(engine.catalog.files[0].time, "orig.yml");
        assert_eq!(
            engine
                .settings
                .get(serde_yaml_ng::Value::String("mixed-port".into())),
            Some(&17890.into())
        );
        assert!(engine.profiles.join("orig.yml").is_file());
        assert!(!engine.profiles.join("bad.yml").exists());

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
            let (root, mut engine) = test_engine(&format!("compat-{app}-{source}"));
            let manifest = if source.is_empty() {
                json!({"app": app, "format": 1, "profiles": 1})
            } else {
                json!({"app": app, "source": source, "format": 1, "profiles": 1})
            };
            let z = build_zip(&[
                (
                    MANIFEST,
                    serde_json::to_string(&manifest).unwrap().as_bytes(),
                    None,
                ),
                (SETTINGS, b"\xEF\xBB\xBFmixed-port: 17891\n", None),
                (
                    CATALOG,
                    b"files:\n  - time: 222.yml\n    name: Cross\n    url: ''\nindex: 0\n",
                    None,
                ),
                ("profiles/222.yml", b"port: 17891\n", None),
            ]);
            import_zip_reader(&mut engine, Cursor::new(z)).unwrap();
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

    #[test]
    fn import_rejects_declared_zip_bomb_sizes() {
        let (root, mut engine) = test_engine("zip-bomb-size");

        let mut oversized = build_zip(&[("profiles/big.yml", b"x", None)]);
        assert!(patch_cd_uncompressed(
            &mut oversized,
            "profiles/big.yml",
            (MAX_ZIP_ENTRY_BYTES + 1) as u32,
        ));
        let err = import_zip_reader(&mut engine, Cursor::new(oversized)).unwrap_err();
        assert!(
            err.contains("size limit"),
            "expected per-entry size limit, got {err}"
        );

        let mut total = build_zip(&[
            ("a.yml", b"1", None),
            ("b.yml", b"2", None),
            ("c.yml", b"3", None),
        ]);
        let chunk = (50 * 1024 * 1024) as u32;
        for name in ["a.yml", "b.yml", "c.yml"] {
            assert!(patch_cd_uncompressed(&mut total, name, chunk), "{name}");
        }
        let err = import_zip_reader(&mut engine, Cursor::new(total)).unwrap_err();
        assert!(
            err.contains("uncompressed size exceeds limit"),
            "expected total size limit, got {err}"
        );

        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn import_accepts_dirty_yaml_catalog() {
        let (root, mut engine) = test_engine("dirty-yaml");
        let manifest = br#"{"app":"cfw-backup","source":"clashelectron","format":1,"profiles":1}"#;
        let mut settings = vec![0xEF, 0xBB, 0xBF];
        settings.extend_from_slice(b"mixed-port: 17891\n");
        let mut catalog = vec![0xEF, 0xBB, 0xBF];
        catalog.extend_from_slice(
            "files:\n  - time: 222.yml\n    name: 'N\u{0}\u{8f}X'\n    url: ''\nindex: 0\n"
                .as_bytes(),
        );
        let z = build_zip(&[
            (MANIFEST, manifest, None),
            (SETTINGS, settings.as_slice(), None),
            (CATALOG, catalog.as_slice(), None),
            ("profiles/222.yml", b"port: 17891\n", None),
        ]);
        import_zip_reader(&mut engine, Cursor::new(z)).unwrap();
        assert_eq!(engine.catalog.files.len(), 1);
        assert_eq!(engine.catalog.files[0].time, "222.yml");
        assert_eq!(engine.catalog.files[0].name, "NX");
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }
}
