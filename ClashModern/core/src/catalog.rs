//! Profile catalog (`list.yml`) with order/index/selected/unknown-key preservation.
//! Port of `Native/bridge/profiles.go` catalog handling plus the legacy import.

use crate::util::{atomic_file, now_nanos, valid_filename};
use serde::{Deserialize, Serialize};
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};

/// One profile row. Unknown inline keys (e.g. `selected`) survive round-trips.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Profile {
    #[serde(default)]
    pub time: String,
    #[serde(default, deserialize_with = "null_default")]
    pub name: String,
    #[serde(default, deserialize_with = "null_default")]
    pub url: String,
    #[serde(
        default,
        deserialize_with = "interval",
        skip_serializing_if = "is_zero"
    )]
    pub interval: i64,
    #[serde(
        rename = "subInfo",
        default,
        deserialize_with = "null_default",
        skip_serializing_if = "Mapping::is_empty"
    )]
    pub sub_info: Mapping,
    #[serde(flatten, default, skip_serializing_if = "Mapping::is_empty")]
    pub more: Mapping,
}

fn is_zero(v: &i64) -> bool {
    *v == 0
}

fn null_default<'de, D, T>(de: D) -> Result<T, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de> + Default,
{
    Ok(Option::<T>::deserialize(de)?.unwrap_or_default())
}

fn interval<'de, D: serde::Deserializer<'de>>(de: D) -> Result<i64, D::Error> {
    match Option::<Yaml>::deserialize(de)? {
        None => Ok(0),
        Some(Yaml::String(s)) => s.trim().parse().map_err(serde::de::Error::custom),
        Some(value) => value
            .as_i64()
            .ok_or_else(|| serde::de::Error::custom("invalid interval")),
    }
}

fn no_selection() -> i64 {
    -1
}

/// The catalog file. Unknown top-level keys (e.g. `custom`) survive round-trips.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Catalog {
    #[serde(default, deserialize_with = "null_default")]
    pub files: Vec<Profile>,
    #[serde(default = "no_selection")]
    pub index: i64,
    #[serde(flatten, default, skip_serializing_if = "Mapping::is_empty")]
    pub more: Mapping,
}

impl Catalog {
    pub fn new() -> Self {
        Catalog {
            files: Vec::new(),
            index: -1,
            more: Mapping::new(),
        }
    }
}

impl Profile {
    /// JSON shape exposed to the UI (inline extras intentionally omitted, matching Go `json:"-"`).
    pub fn to_public_json(&self) -> serde_json::Value {
        let mut sub = serde_json::Map::new();
        for (k, v) in &self.sub_info {
            sub.insert(crate::util::ystr(k), json_of_yaml(v));
        }
        serde_json::json!({
            "time": self.time,
            "name": self.name,
            "url": self.url,
            "interval": self.interval,
            "subInfo": serde_json::Value::Object(sub),
        })
    }
}

pub fn json_of_yaml(v: &Yaml) -> serde_json::Value {
    match v {
        Yaml::Null => serde_json::Value::Null,
        Yaml::Bool(b) => serde_json::Value::Bool(*b),
        Yaml::Number(n) => {
            if let Some(i) = n.as_i64() {
                serde_json::json!(i)
            } else if let Some(f) = n.as_f64() {
                serde_json::json!(f)
            } else {
                serde_json::Value::Null
            }
        }
        Yaml::String(s) => serde_json::Value::String(s.clone()),
        Yaml::Sequence(seq) => serde_json::Value::Array(seq.iter().map(json_of_yaml).collect()),
        Yaml::Mapping(m) => {
            let mut obj = serde_json::Map::new();
            for (k, v) in m {
                obj.insert(crate::util::ystr(k), json_of_yaml(v));
            }
            serde_json::Value::Object(obj)
        }
        Yaml::Tagged(t) => json_of_yaml(&t.value),
    }
}

/// Convert a decoded mapping into a typed Catalog, validating filenames and index.
pub fn catalog_from_mapping(m: &Mapping) -> Result<Catalog, String> {
    let value = Yaml::Mapping(m.clone());
    let mut c: Catalog =
        serde_yaml_ng::from_value(value).map_err(|e| format!("invalid catalog: {e}"))?;
    let mut seen = std::collections::HashSet::from(["list.yml".to_string()]);
    for p in &c.files {
        for name in [
            p.time.clone(),
            crate::util::companion(&p.time, ".base"),
            crate::util::companion(&p.time, ".change"),
        ] {
            #[cfg(windows)]
            let name = name.trim_end_matches(['.', ' ']).to_lowercase();
            if !valid_filename(&name) || !seen.insert(name) {
                return Err(format!(
                    "invalid or duplicate profile filename \"{}\"",
                    p.time
                ));
            }
        }
    }
    if c.index < -1 || c.index >= c.files.len() as i64 {
        // Legacy lists can drift out of range (manually deleted profiles):
        // treat as "no selection" instead of rejecting the whole catalog.
        c.index = -1;
    }
    Ok(c)
}

pub fn read_catalog(dir: &Path) -> Result<Catalog, String> {
    read_catalog_opt(dir)?
        .ok_or_else(|| format!("catalog not found ({})", dir.join("list.yml").display()))
}

/// Distinguish "missing list.yml" from "broken list.yml".
pub fn read_catalog_opt(dir: &Path) -> Result<Option<Catalog>, String> {
    let path = dir.join("list.yml");
    crate::yamlx::read_mapping_opt(&path)?
        .as_ref()
        .map(catalog_from_mapping)
        .transpose()
}

pub fn serialize_catalog(catalog: &Catalog) -> Result<String, String> {
    let mut text = serde_yaml_ng::to_string(catalog).map_err(|e| e.to_string())?;
    if !text.ends_with('\n') {
        text.push('\n');
    }
    Ok(text)
}

pub fn save_catalog(dir: &Path, catalog: &Catalog) -> Result<(), String> {
    let path = dir.join("list.yml");
    let text = serialize_catalog(catalog)?;
    atomic_file(&path, text.as_bytes()).map_err(|e| e.to_string())
}

/// Content digest of a list.yml snapshot, used for optimistic concurrency.
pub fn catalog_digest(bytes: &[u8]) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    bytes.hash(&mut hasher);
    hasher.finish()
}

fn id_key(time: &str) -> String {
    time.trim_end_matches(['.', ' ']).to_lowercase()
}

/// True when `path` is a symlink or an NTFS junction (Rust reports both as symlinks).
pub fn is_link(path: &Path) -> bool {
    fs::symlink_metadata(path)
        .map(|m| m.file_type().is_symlink())
        .unwrap_or(false)
}

/// Create a directory link at `link` pointing to `target`: a symlink on Unix
/// and on Windows with Developer Mode, or an NTFS junction otherwise.
pub fn link_dir(target: &Path, link: &Path) -> Result<(), String> {
    #[cfg(windows)]
    {
        if std::os::windows::fs::symlink_dir(target, link).is_ok() {
            return Ok(());
        }
        if link.exists() || is_link(link) {
            return Err("link profiles: destination already exists".into());
        }
        create_junction(link, target)
    }
    #[cfg(not(windows))]
    {
        std::os::unix::fs::symlink(target, link).map_err(|e| format!("link profiles: {e}"))
    }
}

/// NTFS junction via FSCTL_SET_REPARSE_POINT. No cmd.exe / PowerShell child.
#[cfg(windows)]
fn create_junction(link: &Path, target: &Path) -> Result<(), String> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::Storage::FileSystem::{
        CreateDirectoryW, CreateFileW, RemoveDirectoryW, FILE_FLAG_BACKUP_SEMANTICS,
        FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ, FILE_SHARE_WRITE, OPEN_EXISTING,
    };
    use windows_sys::Win32::System::IO::DeviceIoControl;

    const IO_REPARSE_TAG_MOUNT_POINT: u32 = 0xA000_0003;
    const FSCTL_SET_REPARSE_POINT: u32 = 0x0009_00A4;
    const GENERIC_WRITE: u32 = 0x4000_0000;

    fn wide(s: &OsStr) -> Vec<u16> {
        s.encode_wide().chain(std::iter::once(0)).collect()
    }

    let target = crate::util::canonical_path(target);
    let mut subst: Vec<u16> = OsStr::new(r"\??\").encode_wide().collect();
    subst.extend(target.as_os_str().encode_wide());
    let subst_bytes = (subst.len() * 2) as u16;
    let mut pathbuf = subst;
    pathbuf.push(0);
    pathbuf.push(0);
    let reparse_data_len = 8 + (pathbuf.len() * 2) as u16;
    let mut buf = vec![0u8; 8 + reparse_data_len as usize];
    buf[0..4].copy_from_slice(&IO_REPARSE_TAG_MOUNT_POINT.to_le_bytes());
    buf[4..6].copy_from_slice(&reparse_data_len.to_le_bytes());
    buf[8..10].copy_from_slice(&0u16.to_le_bytes());
    buf[10..12].copy_from_slice(&subst_bytes.to_le_bytes());
    buf[12..14].copy_from_slice(&(subst_bytes + 2).to_le_bytes());
    buf[14..16].copy_from_slice(&0u16.to_le_bytes());
    for (i, unit) in pathbuf.iter().enumerate() {
        let off = 16 + i * 2;
        buf[off..off + 2].copy_from_slice(&unit.to_le_bytes());
    }

    let link_w = wide(link.as_os_str());
    unsafe {
        if CreateDirectoryW(link_w.as_ptr(), std::ptr::null_mut()) == 0 {
            return Err(format!(
                "link profiles: {}",
                std::io::Error::last_os_error()
            ));
        }
        let handle = CreateFileW(
            link_w.as_ptr(),
            GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            std::ptr::null_mut(),
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
            std::ptr::null_mut(),
        );
        if handle == INVALID_HANDLE_VALUE {
            let err = std::io::Error::last_os_error();
            RemoveDirectoryW(link_w.as_ptr());
            return Err(format!("link profiles: {err}"));
        }
        let mut returned = 0u32;
        let ok = DeviceIoControl(
            handle,
            FSCTL_SET_REPARSE_POINT,
            buf.as_ptr() as *const _,
            buf.len() as u32,
            std::ptr::null_mut(),
            0,
            &mut returned,
            std::ptr::null_mut(),
        );
        CloseHandle(handle);
        if ok == 0 {
            let err = std::io::Error::last_os_error();
            RemoveDirectoryW(link_w.as_ptr());
            return Err(format!("link profiles: {err}"));
        }
    }
    Ok(())
}

/// Remove a directory link itself without touching its target.
pub fn unlink_dir(link: &Path) -> std::io::Result<()> {
    #[cfg(windows)]
    {
        fs::remove_dir(link)
    }
    #[cfg(not(windows))]
    {
        fs::remove_file(link)
    }
}

/// Copy profiles that exist only in `local_dir` into `target_dir` (main file
/// plus `.base`/`.change` companions) and append them to the target catalog.
/// Run before linking an independent copy to the shared CFW catalog so no
/// locally added subscription disappears. Keeps the target's order, index and
/// unknown keys untouched.
pub fn merge_missing_profiles(local_dir: &Path, target_dir: &Path) -> Result<usize, String> {
    let local = read_catalog(local_dir)?;
    let mut target = read_catalog(target_dir)?;
    let normalize_key = |name: &str| -> String {
        #[cfg(windows)]
        let name = name.trim_end_matches(['.', ' ']);
        name.to_lowercase()
    };
    let existing: HashSet<String> = target.files.iter().map(|p| id_key(&p.time)).collect();
    let mut seen: HashSet<String> = HashSet::from(["list.yml".to_string()]);
    for p in &target.files {
        for name in [
            p.time.clone(),
            crate::util::companion(&p.time, ".base"),
            crate::util::companion(&p.time, ".change"),
        ] {
            seen.insert(normalize_key(&name));
        }
    }
    let mut pending: Vec<&Profile> = Vec::new();
    for p in &local.files {
        if existing.contains(&id_key(&p.time)) || !local_dir.join(&p.time).is_file() {
            continue;
        }
        let mut keys = Vec::new();
        for name in [
            p.time.clone(),
            crate::util::companion(&p.time, ".base"),
            crate::util::companion(&p.time, ".change"),
        ] {
            let key = normalize_key(&name);
            if !seen.insert(key) {
                return Err(format!(
                    "profile filename collision while merging {}: {}",
                    local_dir.display(),
                    p.time
                ));
            }
            keys.push(name);
        }
        let _ = keys;
        pending.push(p);
    }
    let mut merged = 0usize;
    for p in pending {
        let stem = p
            .time
            .strip_suffix(&crate::util::ext_of(&p.time))
            .unwrap_or(&p.time);
        for (i, name) in [
            p.time.clone(),
            format!("{stem}.base.yml"),
            format!("{stem}.change.yml"),
        ]
        .iter()
        .enumerate()
        {
            let src = local_dir.join(name);
            let bytes = match fs::read(&src) {
                Ok(b) => b,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound && i > 0 => continue,
                Err(e) => return Err(format!("{}: {e}", src.display())),
            };
            let out = target_dir.join(name);
            atomic_file(&out, &bytes).map_err(|e| e.to_string())?;
            if let Ok(meta) = fs::metadata(&src) {
                let _ = filetime_copy(&out, &meta);
            }
        }
        target.files.push(p.clone());
        merged += 1;
    }
    if merged > 0 {
        save_catalog(target_dir, &target)?;
    }
    Ok(merged)
}

/// Rebase concurrent catalog edits: `base` is the snapshot `ours` derives from
/// and `disk` is what another product sharing the linked profiles directory
/// wrote meanwhile. Entries we changed or added win; entries we left alone
/// follow disk; disk-only additions are appended. The selected profile stays
/// ours when we changed it, otherwise follows disk. Unknown top-level keys are
/// merged key by key.
pub fn three_way_merge(base: &Catalog, disk: &Catalog, ours: &Catalog) -> Catalog {
    let base_by: HashMap<String, &Profile> =
        base.files.iter().map(|p| (id_key(&p.time), p)).collect();
    let disk_by: HashMap<String, &Profile> =
        disk.files.iter().map(|p| (id_key(&p.time), p)).collect();
    let mut files: Vec<Profile> = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for ours_entry in &ours.files {
        let key = id_key(&ours_entry.time);
        if !seen.insert(key.clone()) {
            continue;
        }
        let base_entry = base_by.get(&key).copied();
        let disk_entry = disk_by.get(&key).copied();
        match (base_entry, disk_entry) {
            // Deleted on disk: keep it only when we changed or added it.
            (_, None) => {
                if base_entry != Some(ours_entry) {
                    files.push(ours_entry.clone());
                }
            }
            // Only the other side changed it: take disk.
            (Some(b), Some(d)) if ours_entry == b => files.push(d.clone()),
            // We changed it (or both did): ours wins.
            (Some(_), Some(_)) => files.push(ours_entry.clone()),
            // Added on both sides: ours wins.
            (None, Some(_)) => files.push(ours_entry.clone()),
        }
    }
    for d in &disk.files {
        let key = id_key(&d.time);
        if !seen.contains(&key) && !base_by.contains_key(&key) {
            seen.insert(key);
            files.push(d.clone());
        }
    }
    let selected_id = |c: &Catalog| -> Option<String> {
        if c.index >= 0 {
            c.files.get(c.index as usize).map(|p| id_key(&p.time))
        } else {
            None
        }
    };
    let base_sel = selected_id(base);
    let target_sel = if selected_id(ours) != base_sel {
        selected_id(ours)
    } else {
        selected_id(disk)
    };
    let index = target_sel
        .and_then(|key| files.iter().position(|p| id_key(&p.time) == key))
        .map(|i| i as i64)
        .unwrap_or(-1);
    let mut more = disk.more.clone();
    for (k, v) in &ours.more {
        if base.more.get(k) != Some(v) {
            more.insert(k.clone(), v.clone());
        }
    }
    for (k, _) in &base.more {
        if !ours.more.contains_key(k) {
            more.remove(k);
        }
    }
    Catalog { files, index, more }
}

pub fn find_profile(catalog: &Catalog, id: &str) -> Result<usize, String> {
    catalog
        .files
        .iter()
        .position(|p| p.time == id)
        .ok_or_else(|| format!("unknown profile \"{id}\""))
}

/// Resolve the legacy profile directory: `cfw-settings.yaml` `profilePath` if set,
/// otherwise `<legacy>/profiles`.
pub fn resolve_legacy_dir(legacy: &Path) -> Result<PathBuf, String> {
    let mut dir = legacy.join("profiles");
    // A broken cfw-settings.yaml must not brick the first launch: fall back to
    // the default profiles directory.
    if let Ok(Some(settings)) = crate::yamlx::read_mapping_opt(&legacy.join("cfw-settings.yaml")) {
        if let Some(p) = settings.get("profilePath").and_then(|v| v.as_str()) {
            if !p.trim().is_empty() {
                let candidate = Path::new(p);
                dir = if candidate.is_absolute() {
                    candidate.to_path_buf()
                } else {
                    legacy.join(p)
                };
            }
        }
    }
    Ok(dir)
}

/// Copy the complete legacy catalog (list.yml + profiles + .base/.change companions)
/// into a staging directory, preserving modification times, then swap it into place.
pub fn import_legacy(root: &Path, dest: &Path) -> Result<Catalog, String> {
    let dir = if root
        .join("list.yml")
        .try_exists()
        .map_err(|e| e.to_string())?
    {
        root.to_path_buf()
    } else {
        resolve_legacy_dir(root)?
    };
    let catalog = read_catalog(&dir)?;
    // Entries whose main file is gone (manually deleted profiles) are dropped
    // instead of failing the whole import, matching upstream CFW tolerance.
    let mut catalog = catalog;
    let before = catalog.files.len();
    catalog
        .files
        .retain(|p| dir.join(&p.time).try_exists().unwrap_or(false));
    if catalog.files.len() != before {
        eprintln!(
            "import_legacy: dropped {} catalog entries with missing files",
            before - catalog.files.len()
        );
    }
    if catalog.index >= catalog.files.len() as i64 {
        catalog.index = -1;
    }
    let stage_parent = dest
        .parent()
        .map(|p| p.to_path_buf())
        .unwrap_or_else(std::env::temp_dir);
    fs::create_dir_all(&stage_parent).map_err(|e| e.to_string())?;
    let stage = stage_parent.join(format!(
        ".profiles-import-{}-{}",
        std::process::id(),
        now_nanos()
    ));
    fs::create_dir(&stage).map_err(|e| e.to_string())?;
    let cleanup = |stage: &Path| {
        let _ = fs::remove_dir_all(stage);
    };
    for p in &catalog.files {
        let stem = p
            .time
            .strip_suffix(&crate::util::ext_of(&p.time))
            .unwrap_or(&p.time);
        let names = [
            p.time.clone(),
            format!("{stem}.base.yml"),
            format!("{stem}.change.yml"),
        ];
        for (i, name) in names.iter().enumerate() {
            let src = dir.join(name);
            let bytes = match fs::read(&src) {
                Ok(b) => b,
                Err(e) if e.kind() == std::io::ErrorKind::NotFound && i > 0 => continue,
                Err(e) => {
                    cleanup(&stage);
                    return Err(e.to_string());
                }
            };
            let out = stage.join(name);
            if let Err(e) = fs::write(&out, &bytes) {
                cleanup(&stage);
                return Err(e.to_string());
            }
            if let Ok(meta) = fs::metadata(&src) {
                let _ = filetime_copy(&out, &meta);
            }
        }
    }
    if let Err(e) = save_catalog(&stage, &catalog) {
        cleanup(&stage);
        return Err(e);
    }
    // Legacy local providers live at the legacy root (upstream ran mihomo with
    // `-d` there). Byte-copy only: rule-provider files can be binary MRS or
    // zstd blobs that must never be YAML-decoded.
    let providers_src = root.join("providers");
    if providers_src.is_dir() {
        if let Err(e) = copy_dir_recursive(&providers_src, &stage.join("providers")) {
            cleanup(&stage);
            return Err(e);
        }
    }
    if dest.exists() {
        // A leftover empty profiles directory from an interrupted first launch
        // must not brick the import; only refuse a non-empty destination.
        let empty = fs::read_dir(dest)
            .map(|mut it| it.next().is_none())
            .unwrap_or(false);
        if !empty {
            cleanup(&stage);
            return Err("destination already exists".into());
        }
        fs::remove_dir(dest).map_err(|e| {
            cleanup(&stage);
            e.to_string()
        })?;
    }
    fs::rename(&stage, dest).map_err(|e| {
        cleanup(&stage);
        e.to_string()
    })?;
    Ok(catalog)
}

fn filetime_copy(target: &Path, meta: &fs::Metadata) -> std::io::Result<()> {
    let f = fs::OpenOptions::new().write(true).open(target)?;
    let modified = meta.modified()?;
    let accessed = meta.accessed()?;
    f.set_times(
        std::fs::FileTimes::new()
            .set_accessed(accessed)
            .set_modified(modified),
    )?;
    Ok(())
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> Result<(), String> {
    fs::create_dir_all(dst).map_err(|e| e.to_string())?;
    for entry in fs::read_dir(src).map_err(|e| e.to_string())? {
        let entry = entry.map_err(|e| e.to_string())?;
        let out = dst.join(entry.file_name());
        let ty = entry.file_type().map_err(|e| e.to_string())?;
        if ty.is_dir() {
            copy_dir_recursive(&entry.path(), &out)?;
        } else if ty.is_file() {
            fs::copy(entry.path(), &out).map_err(|e| e.to_string())?;
            if let Ok(meta) = entry.metadata() {
                let _ = filetime_copy(&out, &meta);
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp_root(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!(
            "cfm-catalog-{tag}-{}-{}",
            std::process::id(),
            now_nanos() % 1_000_000
        ));
        let _ = fs::remove_dir_all(&p);
        fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn import_legacy_tolerates_dirty_catalog() {
        let root = tmp_root("legacy-dirty");
        let dir = root.join("profiles");
        fs::create_dir_all(&dir).unwrap();
        // Control characters, out-of-range index, an entry whose main file is
        // gone: all tolerated, matching upstream CFW.
        let mut dirty = vec![0xEF, 0xBB, 0xBF];
        dirty.extend_from_slice(
            "files:\n  - {time: 789.yml, name: N\u{0}\u{8f}X, url: 'https://example.invalid', interval: 12}\n  - {time: 999.yml, name: Ghost, url: 'https://example.invalid'}\nindex: 9\n"
                .as_bytes(),
        );
        fs::write(dir.join("list.yml"), dirty).unwrap();
        fs::write(dir.join("789.yml"), "rules: [MATCH,DIRECT]").unwrap();
        fs::create_dir_all(root.join("providers/rule")).unwrap();
        fs::write(
            root.join("providers/rule/cache.yaml"),
            [0x28u8, 0xB5, 0x2F, 0xFD, 0x00, 0x01],
        )
        .unwrap();
        // A leftover empty destination from an interrupted launch must not brick it.
        let dest = root.join("dest-profiles");
        fs::create_dir(&dest).unwrap();
        let c = import_legacy(&root, &dest).unwrap();
        assert_eq!(c.files.len(), 1);
        assert_eq!(c.files[0].name, "NX");
        assert_eq!(c.index, -1);
        let migrated = fs::read(dest.join("providers/rule/cache.yaml")).unwrap();
        assert_eq!(migrated, [0x28u8, 0xB5, 0x2F, 0xFD, 0x00, 0x01]);
        assert!(dest.join("789.yml").exists());
    }

    #[test]
    fn roundtrip_preserves_unknown_keys() {
        let dir = tmp_root("roundtrip");
        let list = r#"
files:
  - time: 123.yml
    name: 上海
    url: http://example.com/sub
    interval: 24
    subInfo: {expire: 1924922096, upload: 1024}
    selected:
      - {name: OLD, now: REJECT}
  - time: 456.yml
    name: local
    url: ""
index: 0
custom: keep
"#;
        fs::write(dir.join("list.yml"), list).unwrap();
        let cat = read_catalog(&dir).unwrap();
        assert_eq!(cat.index, 0);
        assert_eq!(cat.files.len(), 2);
        assert_eq!(cat.files[0].name, "上海");
        assert_eq!(
            cat.files[0]
                .more
                .get(Yaml::String("selected".into()))
                .map(|v| v.as_sequence().unwrap().len())
                .unwrap(),
            1
        );
        assert_eq!(
            cat.more.get(Yaml::String("custom".into())),
            Some(&Yaml::String("keep".into()))
        );

        // Mutate one row and re-save: unknown keys must survive.
        let mut cat2 = cat.clone();
        cat2.files[1].name = "本地测试".into();
        save_catalog(&dir, &cat2).unwrap();
        let cat3 = read_catalog(&dir).unwrap();
        assert_eq!(cat3.files[1].name, "本地测试");
        assert_eq!(
            cat3.files[0]
                .more
                .get(Yaml::String("selected".into()))
                .map(|v| v.as_sequence().unwrap().len())
                .unwrap(),
            1
        );
        assert_eq!(
            cat3.more.get(Yaml::String("custom".into())),
            Some(&Yaml::String("keep".into()))
        );
        // interval 0 is omitted; present intervals serialize.
        assert!(!serde_yaml_ng::to_string(&cat3.files[1])
            .unwrap()
            .contains("interval:"));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn json_list_yml_is_valid_yaml() {
        let dir = tmp_root("json");
        fs::write(
            dir.join("list.yml"),
            r#"{"files": [{"time": "123.yml", "name": "上海", "url": "http://x/y", "subInfo": {"expire": 1924922096}, "selected": [{"name": "OLD", "now": "REJECT"}]}], "index": 0, "custom": "keep"}"#,
        )
        .unwrap();
        let cat = read_catalog(&dir).unwrap();
        assert_eq!(cat.files[0].name, "上海");
        assert_eq!(
            cat.files[0]
                .sub_info
                .get(Yaml::String("expire".into()))
                .and_then(|v| v.as_i64()),
            Some(1924922096)
        );
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejects_bad_filenames_and_index() {
        let dir = tmp_root("bad");
        fs::write(
            dir.join("list.yml"),
            "files:\n  - {time: '../evil.yml'}\nindex: 0\n",
        )
        .unwrap();
        assert!(read_catalog(&dir).is_err());
        // An out-of-range index no longer rejects the catalog: it clamps to
        // "no selection" so a drifted legacy list cannot brick the import.
        fs::write(dir.join("list.yml"), "files: []\nindex: 4\n").unwrap();
        let c = read_catalog(&dir).unwrap();
        assert_eq!(c.index, -1);
        fs::write(
            dir.join("list.yml"),
            "files:\n  - {time: a.yml}\n  - {time: a.yml}\nindex: 0\n",
        )
        .unwrap();
        assert!(read_catalog(&dir).is_err());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn malformed_catalog_is_not_treated_as_empty() {
        for invalid in [
            "files: invalid",
            "files: [{time: a.yml, interval: bad}]",
            "files: [{time: list.yml}]",
            "files: [{time: a.yml}, {time: a.change.yml}]",
        ] {
            let m = crate::yamlx::decode_mapping_str(invalid).unwrap();
            assert!(catalog_from_mapping(&m).is_err());
        }
        let legacy = crate::yamlx::decode_mapping_str(
            "files: [{time: a.yml, url: null, subInfo: null, interval: '12'}]",
        )
        .unwrap();
        let c = catalog_from_mapping(&legacy).unwrap();
        assert_eq!(c.index, -1);
        assert_eq!(c.files[0].interval, 12);
    }

    #[test]
    fn legacy_import_copies_companions_and_times() {
        let root = tmp_root("legacy-root");
        let legacy = root.join("legacy");
        let profiles = legacy.join("订阅 profiles");
        fs::create_dir_all(&profiles).unwrap();
        fs::write(
            legacy.join("cfw-settings.yaml"),
            "profilePath: '订阅 profiles'\n",
        )
        .unwrap();
        fs::write(
            profiles.join("list.yml"),
            "files:\n  - {time: 123.yml, name: 上海}\nindex: 0\n",
        )
        .unwrap();
        fs::write(profiles.join("123.yml"), "rules: [MATCH,DIRECT]\n").unwrap();
        fs::write(profiles.join("123.base.yml"), "rules: [MATCH,DIRECT]\n").unwrap();
        fs::write(profiles.join("123.change.yml"), "rules: [MATCH,PROXY]\n").unwrap();
        let file = fs::File::options()
            .write(true)
            .open(profiles.join("123.yml"))
            .unwrap();
        file.set_modified(std::time::UNIX_EPOCH + std::time::Duration::from_secs(1_700_000_000))
            .unwrap();
        let modified = file.metadata().unwrap().modified().unwrap();
        drop(file);

        let home = root.join("home");
        fs::create_dir_all(&home).unwrap();
        let dest = home.join("profiles");
        let cat = import_legacy(&legacy, &dest).unwrap();
        assert_eq!(cat.files.len(), 1);
        assert!(dest.join("123.yml").exists());
        assert_eq!(
            fs::metadata(dest.join("123.yml"))
                .unwrap()
                .modified()
                .unwrap(),
            modified
        );
        assert!(dest.join("123.base.yml").exists());
        assert!(dest.join("123.change.yml").exists());
        assert!(dest.join("list.yml").exists());
        // Legacy tree is untouched by the import.
        assert_eq!(
            fs::read_to_string(profiles.join("list.yml")).unwrap(),
            "files:\n  - {time: 123.yml, name: 上海}\nindex: 0\n"
        );
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn legacy_resolve_defaults_to_profiles_dir() {
        let root = tmp_root("resolve");
        let dir = resolve_legacy_dir(&root).unwrap();
        assert!(dir.ends_with("profiles"));
        fs::write(
            root.join("cfw-settings.yaml"),
            "profilePath: 'custom dir'\n",
        )
        .unwrap();
        let dir = resolve_legacy_dir(&root).unwrap();
        assert!(dir.ends_with("custom dir"));
        #[cfg(windows)]
        let absolute = "C:\\abs\\path";
        #[cfg(not(windows))]
        let absolute = "/abs/legacy-path";
        fs::write(
            root.join("cfw-settings.yaml"),
            format!("profilePath: '{absolute}'\n"),
        )
        .unwrap();
        let dir = resolve_legacy_dir(&root).unwrap();
        assert_eq!(dir, PathBuf::from(absolute));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn public_json_omits_extras() {
        let mut p = Profile {
            time: "1.yml".into(),
            name: "x".into(),
            url: "http://u".into(),
            ..Default::default()
        };
        p.more
            .insert(Yaml::String("selected".into()), Yaml::Sequence(vec![]));
        let j = p.to_public_json();
        assert!(j.get("selected").is_none());
        assert_eq!(j["interval"], serde_json::json!(0));
    }

    fn profile(time: &str, name: &str) -> Profile {
        Profile {
            time: time.into(),
            name: name.into(),
            ..Default::default()
        }
    }

    #[test]
    fn three_way_merge_keeps_both_products_edits() {
        let base = Catalog {
            files: vec![profile("1.yml", "a"), profile("2.yml", "b")],
            index: 0,
            more: {
                let mut m = Mapping::new();
                m.insert(Yaml::String("custom".into()), Yaml::String("keep".into()));
                m
            },
        };
        // Other product renamed 2.yml and selected it; we renamed 1.yml.
        let mut disk = base.clone();
        disk.files[1].name = "b-other".into();
        disk.index = 1;
        let mut ours = base.clone();
        ours.files[0].name = "a-mine".into();
        let merged = three_way_merge(&base, &disk, &ours);
        assert_eq!(merged.files.len(), 2);
        assert_eq!(merged.files[0].name, "a-mine");
        assert_eq!(merged.files[1].name, "b-other");
        // Selection follows disk because we did not change ours.
        assert_eq!(merged.index, 1);
        assert_eq!(
            merged.more.get("custom"),
            Some(&Yaml::String("keep".into()))
        );
        // Disk-only addition is appended, ours-only addition is kept.
        let mut disk2 = base.clone();
        disk2.files.push(profile("3.yml", "new-other"));
        let mut ours2 = base.clone();
        ours2.files.push(profile("4.yml", "new-mine"));
        let merged2 = three_way_merge(&base, &disk2, &ours2);
        let names: Vec<&str> = merged2.files.iter().map(|p| p.name.as_str()).collect();
        assert_eq!(names, vec!["a", "b", "new-mine", "new-other"]);
        // Our explicit selection wins over disk's.
        let mut ours3 = base.clone();
        ours3.index = 1;
        let mut disk3 = base.clone();
        disk3.index = 0;
        let mut disk3 = disk3;
        disk3.files[0].name = "a-other".into();
        assert_eq!(three_way_merge(&base, &disk3, &ours3).index, 1);
        // Disk deletion drops the entry when we did not touch it.
        let mut disk4 = base.clone();
        disk4.files.remove(1);
        disk4.index = 0;
        let merged4 = three_way_merge(&base, &disk4, &base);
        assert_eq!(merged4.files.len(), 1);
        assert_eq!(merged4.files[0].name, "a");
    }

    #[test]
    fn merge_missing_profiles_appends_only_local_entries() {
        let root = std::env::temp_dir().join(format!("cm-merge-missing-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let local = root.join("local");
        let target = root.join("target");
        fs::create_dir_all(&local).unwrap();
        fs::create_dir_all(&target).unwrap();
        fs::write(local.join("1.yml"), b"local-1").unwrap();
        fs::write(local.join("2.yml"), b"local-2").unwrap();
        fs::write(local.join("2.base.yml"), b"base-2").unwrap();
        fs::write(target.join("1.yml"), b"target-1").unwrap();
        let mut target_cat = Catalog::new();
        target_cat.files.push(profile("1.yml", "shared"));
        target_cat.index = 0;
        save_catalog(&target, &target_cat).unwrap();
        let mut local_cat = Catalog::new();
        local_cat.files.push(profile("1.yml", "shared-renamed"));
        local_cat.files.push(profile("2.yml", "only-local"));
        save_catalog(&local, &local_cat).unwrap();
        assert_eq!(merge_missing_profiles(&local, &target).unwrap(), 1);
        let merged = read_catalog(&target).unwrap();
        assert_eq!(merged.files.len(), 2);
        assert_eq!(merged.files[0].name, "shared");
        assert_eq!(merged.files[1].name, "only-local");
        assert_eq!(merged.index, 0);
        assert_eq!(fs::read(target.join("1.yml")).unwrap(), b"target-1");
        assert_eq!(fs::read(target.join("2.yml")).unwrap(), b"local-2");
        assert_eq!(fs::read(target.join("2.base.yml")).unwrap(), b"base-2");
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn link_dir_creates_a_removable_link() {
        let root = std::env::temp_dir().join(format!("cm-link-dir-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let target = root.join("target");
        let link = root.join("profiles");
        fs::create_dir_all(&target).unwrap();
        fs::write(target.join("list.yml"), b"files: []\n").unwrap();
        link_dir(&target, &link).unwrap();
        assert!(is_link(&link));
        assert!(link.join("list.yml").is_file());
        unlink_dir(&link).unwrap();
        assert!(!link.exists());
        assert!(target.join("list.yml").is_file());
        let _ = fs::remove_dir_all(&root);
    }
}
