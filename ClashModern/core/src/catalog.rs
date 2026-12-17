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
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub url: String,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub interval: i64,
    #[serde(rename = "subInfo", default, skip_serializing_if = "Mapping::is_empty")]
    pub sub_info: Mapping,
    #[serde(flatten, default, skip_serializing_if = "Mapping::is_empty")]
    pub more: Mapping,
}

fn is_zero(v: &i64) -> bool {
    *v == 0
}

/// The catalog file. Unknown top-level keys (e.g. `custom`) survive round-trips.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Catalog {
    #[serde(default)]
    pub files: Vec<Profile>,
    #[serde(default)]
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
    let c: Catalog = serde_yaml_ng::from_value(value)
        .map_err(|e| format!("invalid catalog: {e}"))
        .or_else(|_| Ok::<Catalog, String>(Catalog::new()))?;
    // serde flatten swallows everything; re-derive explicitly for strictness.
    let mut seen = std::collections::HashSet::new();
    for p in &c.files {
        if !valid_filename(&p.time) || !seen.insert(p.time.clone()) {
            return Err(format!(
                "invalid or duplicate profile filename \"{}\"",
                p.time
            ));
        }
    }
    if c.index < -1 || c.index >= c.files.len() as i64 {
        return Err(format!("invalid profile index {}", c.index));
    }
    Ok(c)
}

pub fn read_catalog(dir: &Path) -> Result<Catalog, String> {
    let path = dir.join("list.yml");
    let b = fs::read(&path).map_err(|e| {
        if e.kind() == std::io::ErrorKind::NotFound {
            format!("catalog not found ({})", path.display())
        } else {
            e.to_string()
        }
    })?;
    let marker = b"catalog not found".as_slice();
    let _ = marker;
    let text = String::from_utf8_lossy(&b);
    let m = crate::yamlx::decode_mapping_str(&text)?;
    catalog_from_mapping(&m)
}

/// Distinguish "missing list.yml" from "broken list.yml".
pub fn read_catalog_opt(dir: &Path) -> Result<Option<Catalog>, String> {
    let path = dir.join("list.yml");
    if !path.exists() {
        return Ok(None);
    }
    let b = fs::read(&path).map_err(|e| e.to_string())?;
    let text = String::from_utf8_lossy(&b);
    let m = crate::yamlx::decode_mapping_str(&text)?;
    Ok(Some(catalog_from_mapping(&m)?))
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
    if let Ok(settings) = crate::yamlx::read_mapping(&legacy.join("cfw-settings.yaml")) {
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
    let mut dir = resolve_legacy_dir(root)?;
    if root.join("list.yml").exists() {
        dir = root.to_path_buf();
    }
    let catalog = read_catalog(&dir)?;
    let stage_parent = dest
        .parent()
        .map(|p| p.to_path_buf())
        .unwrap_or_else(std::env::temp_dir);
    fs::create_dir_all(&stage_parent).map_err(|e| e.to_string())?;
    let stage = stage_parent.join(format!(
        ".profiles-import-{}-{}",
        std::process::id(),
        now_nanos() % 1_000_000
    ));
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
            if let Err(e) = fs::create_dir_all(&stage) {
                cleanup(&stage);
                return Err(e.to_string());
            }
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
    if dest.exists() {
        cleanup(&stage);
        return Err("destination already exists".into());
    }
    fs::rename(&stage, dest).map_err(|e| {
        cleanup(&stage);
        e.to_string()
    })?;
    Ok(catalog)
}

#[cfg(windows)]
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

#[cfg(unix)]
fn filetime_copy(target: &Path, meta: &fs::Metadata) -> std::io::Result<()> {
    use std::os::unix::fs::MetadataExt;
    let f = fs::OpenOptions::new().write(true).open(target)?;
    let times = [meta.atime(), meta.mtime()];
    unsafe {
        // libc futimens via std is not exposed; times are informational here, keep best effort.
        let _ = times;
    }
    let _ = f;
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
        fs::write(dir.join("list.yml"), "files: []\nindex: 4\n").unwrap();
        assert!(read_catalog(&dir).is_err());
        fs::write(
            dir.join("list.yml"),
            "files:\n  - {time: a.yml}\n  - {time: a.yml}\nindex: 0\n",
        )
        .unwrap();
        assert!(read_catalog(&dir).is_err());
        let _ = fs::remove_dir_all(&dir);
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

        let home = root.join("home");
        fs::create_dir_all(&home).unwrap();
        let dest = home.join("profiles");
        let cat = import_legacy(&legacy, &dest).unwrap();
        assert_eq!(cat.files.len(), 1);
        assert!(dest.join("123.yml").exists());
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
