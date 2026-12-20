//! Profile catalog (`list.yml`) with order/index/selected/unknown-key preservation.
//! Port of `Native/bridge/profiles.go` catalog handling plus the legacy import.

use crate::util::{atomic_file, now_nanos, valid_filename};
use serde::{Deserialize, Serialize};
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::fs;
use std::path::{Path, PathBuf};

/// One profile row. Unknown inline keys (e.g. `selected`) survive round-trips.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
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
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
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

pub fn save_catalog(dir: &Path, catalog: &Catalog) -> Result<(), String> {
    let path = dir.join("list.yml");
    let mut text = serde_yaml_ng::to_string(catalog).map_err(|e| e.to_string())?;
    if !text.ends_with('\n') {
        text.push('\n');
    }
    atomic_file(&path, text.as_bytes()).map_err(|e| e.to_string())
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
        fs::write(
            dir.join("list.yml"),
            "files:\n  - {time: 789.yml, name: N\u{8f}X, url: 'https://example.invalid', interval: 12}\n  - {time: 999.yml, name: Ghost, url: 'https://example.invalid'}\nindex: 9\n",
        )
        .unwrap();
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
}
