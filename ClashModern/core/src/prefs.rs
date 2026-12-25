//! Preference catalog (16 groups embedded as JSON), defaults application and
//! per-key validation. Port of `Native/bridge/preferences.go`.

use crate::util::{ynumber, ystr};
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::path::Path;

pub const PREFERENCES_JSON: &str = include_str!("preferences.json");

#[derive(Debug, Clone)]
pub struct PrefItem {
    pub key: String,
    pub typ: String,
    pub en: String,
    pub zh: String,
    pub unit: String,
    pub when: String,
    pub unless: String,
    pub help: String,
    pub help_zh: String,
    pub platform: String,
    pub default: Option<Yaml>,
    pub options: Vec<String>,
    pub min: Option<i64>,
    pub max: Option<i64>,
}

#[derive(Debug, Clone)]
pub struct PrefGroup {
    pub en: String,
    pub zh: String,
    pub platform: String,
    pub items: Vec<PrefItem>,
}

pub struct PrefCatalog {
    pub groups: Vec<PrefGroup>,
    pub items: std::collections::BTreeMap<String, PrefItem>,
}

fn json_str(v: &serde_json::Value, key: &str) -> String {
    v.get(key)
        .and_then(|x| x.as_str())
        .unwrap_or("")
        .to_string()
}

pub fn load_catalog() -> PrefCatalog {
    let raw: Vec<serde_json::Value> =
        serde_json::from_str(PREFERENCES_JSON).expect("embedded preferences.json must parse");
    let mut groups = Vec::new();
    let mut items = std::collections::BTreeMap::new();
    for g in &raw {
        let group_platform = json_str(g, "platform");
        let mut list = Vec::new();
        if let Some(arr) = g.get("items").and_then(|x| x.as_array()) {
            for it in arr {
                let key = json_str(it, "key");
                if key.is_empty() {
                    continue;
                }
                let platform = match it.get("platform").and_then(|x| x.as_str()) {
                    Some(p) if !p.is_empty() => p.to_string(),
                    _ => group_platform.clone(),
                };
                let default = it.get("default").and_then(json_to_yaml);
                let item = PrefItem {
                    key: key.clone(),
                    typ: json_str(it, "type"),
                    en: json_str(it, "en"),
                    zh: json_str(it, "zh"),
                    unit: json_str(it, "unit"),
                    when: json_str(it, "when"),
                    unless: json_str(it, "unless"),
                    help: json_str(it, "help"),
                    help_zh: json_str(it, "helpZh"),
                    platform,
                    default,
                    options: it
                        .get("options")
                        .and_then(|x| x.as_array())
                        .map(|a| {
                            a.iter()
                                .filter_map(|s| s.as_str().map(String::from))
                                .collect()
                        })
                        .unwrap_or_default(),
                    min: it.get("min").and_then(|x| x.as_i64()),
                    max: it.get("max").and_then(|x| x.as_i64()),
                };
                items.insert(key, item.clone());
                list.push(item);
            }
        }
        groups.push(PrefGroup {
            en: json_str(g, "en"),
            zh: json_str(g, "zh"),
            platform: group_platform,
            items: list,
        });
    }
    PrefCatalog { groups, items }
}

fn json_to_yaml(v: &serde_json::Value) -> Option<Yaml> {
    match v {
        serde_json::Value::Null => Some(Yaml::Null),
        serde_json::Value::Bool(b) => Some(Yaml::Bool(*b)),
        serde_json::Value::Number(n) => Some(Yaml::Number(serde_yaml_ng::Number::from(
            n.as_i64()
                .unwrap_or_else(|| n.as_f64().unwrap_or(0.0) as i64),
        ))),
        serde_json::Value::String(s) => Some(Yaml::String(s.clone())),
        serde_json::Value::Array(arr) => Some(Yaml::Sequence(
            arr.iter().filter_map(json_to_yaml).collect(),
        )),
        serde_json::Value::Object(obj) => {
            let mut m = Mapping::new();
            for (k, v) in obj {
                if let Some(y) = json_to_yaml(v) {
                    m.insert(Yaml::String(k.clone()), y);
                }
            }
            Some(Yaml::Mapping(m))
        }
    }
}

/// Public JSON→YAML conversion used by parser commands and mixins.
pub fn json_to_yaml_pub(v: &serde_json::Value) -> Yaml {
    json_to_yaml(v).unwrap_or(Yaml::Null)
}

/// CMFA-style platform gate: `desktop` matches both desktop targets (the
/// Flutter side hides such items on Android the same way).
fn platform_matches(item_platform: &str, platform: &str) -> bool {
    match item_platform {
        "" => true,
        "desktop" => platform == "windows" || platform == "linux",
        other => other == platform,
    }
}

impl PrefCatalog {
    /// Groups visible on the given OS. Windows shows all 16; Linux drops the
    /// windows-only System Proxy group (15).
    pub fn schema_json(&self, platform: &str) -> serde_json::Value {
        let mut out = Vec::new();
        for g in &self.groups {
            if !platform_matches(&g.platform, platform) {
                continue;
            }
            let items: Vec<serde_json::Value> = g
                .items
                .iter()
                .filter(|it| platform_matches(&it.platform, platform))
                .map(|it| serde_json::json!({"key": it.key}))
                .collect();
            let _ = items;
            // The UI consumes the raw embedded entries; re-serialize them faithfully.
            out.push(serde_json::json!({
                "en": g.en,
                "zh": g.zh,
                "platform": if g.platform.is_empty() { serde_json::Value::Null } else { serde_json::json!(g.platform) },
                "items": g.items.iter()
                    .filter(|it| platform_matches(&it.platform, platform))
                    .map(item_json)
                    .collect::<Vec<_>>(),
            }));
        }
        serde_json::Value::Array(out)
    }

    pub fn apply_defaults(&self, settings: &mut Mapping, reset: bool, platform: &str) {
        for item in self.items.values() {
            if item.typ == "action" {
                continue;
            }
            if !platform_matches(&item.platform, platform) {
                continue;
            }
            if reset || settings.get(item.key.as_str()).is_none() {
                settings.insert(
                    Yaml::String(item.key.clone()),
                    item.default.clone().unwrap_or(Yaml::Null),
                );
            }
        }
    }
}

fn item_json(it: &PrefItem) -> serde_json::Value {
    let mut obj = serde_json::Map::new();
    obj.insert("key".into(), serde_json::json!(it.key));
    obj.insert("type".into(), serde_json::json!(it.typ));
    obj.insert("en".into(), serde_json::json!(it.en));
    obj.insert("zh".into(), serde_json::json!(it.zh));
    if !it.unit.is_empty() {
        obj.insert("unit".into(), serde_json::json!(it.unit));
    }
    if !it.when.is_empty() {
        obj.insert("when".into(), serde_json::json!(it.when));
    }
    if !it.unless.is_empty() {
        obj.insert("unless".into(), serde_json::json!(it.unless));
    }
    if !it.help.is_empty() {
        obj.insert("help".into(), serde_json::json!(it.help));
    }
    if !it.help_zh.is_empty() {
        obj.insert("helpZh".into(), serde_json::json!(it.help_zh));
    }
    if !it.platform.is_empty() {
        obj.insert("platform".into(), serde_json::json!(it.platform));
    }
    if let Some(d) = &it.default {
        obj.insert("default".into(), crate::catalog::json_of_yaml(d));
    }
    if !it.options.is_empty() {
        obj.insert("options".into(), serde_json::json!(it.options));
    }
    if let Some(min) = it.min {
        obj.insert("min".into(), serde_json::json!(min));
    }
    if let Some(max) = it.max {
        obj.insert("max".into(), serde_json::json!(max));
    }
    serde_json::Value::Object(obj)
}

/// Tun/TAP option validation (mirrors Go validateGeneralOptions).
pub fn validate_general_options(value: &Yaml) -> Result<Yaml, String> {
    let m = value
        .as_mapping()
        .ok_or_else(|| "expected settings object".to_string())?;
    for (k, v) in m {
        let key = ystr(k);
        match key.as_str() {
            "stack" => {
                let s = ystr(v);
                if !["gvisor", "system", "mixed"].contains(&s.as_str()) {
                    return Err("invalid TUN stack".into());
                }
            }
            "auto-detect-interface" | "auto-route" | "auto-redirect" => {
                if !v.is_bool() {
                    return Err(format!("expected boolean for {key}"));
                }
            }
            "interface-name" => {
                if !v.is_string() {
                    return Err("invalid interface name".into());
                }
            }
            "dns-hijack" | "nameserver" | "fallback" | "fake-ip-filter" => {
                let list = v
                    .as_sequence()
                    .ok_or_else(|| format!("expected list for {key}"))?;
                for x in list {
                    let s = ystr(x);
                    if s.trim().is_empty() {
                        return Err(format!("invalid entry in {key}"));
                    }
                }
            }
            "ip" | "subnet" | "gateway" => {}
            other => return Err(format!("unknown TUN option {other}")),
        }
    }
    Ok(value.clone())
}

/// Defaults used when TUN is enabled (Go tunOptions defaults).
pub fn tun_defaults() -> Mapping {
    // Windows adds connectivity-test exclusions on top of the shared defaults,
    // so the vec is only mutated there.
    #[cfg_attr(not(windows), allow(unused_mut))]
    let mut filters: Vec<Yaml> = [
        "+.stun.*.*",
        "+.stun.*.*.*",
        "+.stun.*.*.*.*",
        "+.stun.*.*.*.*.*",
        "*.n.n.srv.nintendo.net",
        "+.stun.playstation.net",
        "xbox.*.*.microsoft.com",
        "*.*.xboxlive.com",
    ]
    .iter()
    .map(|s| Yaml::String((*s).to_string()))
    .collect();
    #[cfg(windows)]
    filters.extend([
        Yaml::String("*.msftncsi.com".into()),
        Yaml::String("*.msftconnecttest.com".into()),
        Yaml::String("WORKGROUP".into()),
    ]);
    let mut m = Mapping::new();
    m.insert(Yaml::String("stack".into()), Yaml::String("gvisor".into()));
    m.insert(
        Yaml::String("auto-detect-interface".into()),
        Yaml::Bool(true),
    );
    m.insert(
        Yaml::String("interface-name".into()),
        Yaml::String(String::new()),
    );
    m.insert(
        Yaml::String("nameserver".into()),
        Yaml::Sequence(vec![
            Yaml::String("114.114.114.114".into()),
            Yaml::String("223.5.5.5".into()),
            Yaml::String("8.8.8.8".into()),
        ]),
    );
    m.insert(Yaml::String("fallback".into()), Yaml::Sequence(vec![]));
    m.insert(
        Yaml::String("fake-ip-filter".into()),
        Yaml::Sequence(filters),
    );
    m.insert(
        Yaml::String("dns-hijack".into()),
        Yaml::Sequence(vec![Yaml::String("any:53".into())]),
    );
    m.insert(Yaml::String("auto-redirect".into()), Yaml::Bool(false));
    m.insert(Yaml::String("auto-route".into()), Yaml::Bool(true));
    m
}

/// Compute the effective TUN options: defaults <- legacy tun keys <- custom tunOptions.
pub fn tun_options(settings: &Mapping) -> Mapping {
    let mut opts = tun_defaults();
    if let Some(Yaml::Mapping(legacy)) = settings.get("tun") {
        for k in [
            "stack",
            "auto-detect-interface",
            "dns-hijack",
            "auto-route",
            "auto-redirect",
        ] {
            if let Some(v) = legacy.get(k) {
                opts.insert(Yaml::String(k.into()), v.clone());
            }
        }
    }
    if let Some(Yaml::Mapping(cm)) = settings.get("tunOptions") {
        for (k, v) in cm {
            opts.insert(k.clone(), v.clone());
        }
    }
    opts
}

/// Validate a preference value; returns the (possibly normalized) value to store.
pub fn validate_preference(
    catalog: &PrefCatalog,
    key: &str,
    value: &Yaml,
    platform: &str,
    _home: &Path,
) -> Result<Yaml, String> {
    let known = catalog.items.get(key);
    let (typ, options, min, max) = if let Some(item) = known {
        if !platform_matches(&item.platform, platform) {
            return Err("unavailable setting".into());
        }
        if item.typ == "action" {
            return Err("unavailable setting".into());
        }
        (item.typ.clone(), item.options.clone(), item.min, item.max)
    } else {
        match key {
            "mixed-port" => {
                let (mn, mx) = (Some(0), Some(65535));
                return validate_number(key, value, mn, mx);
            }
            "mode" => (
                "choice".into(),
                ["global", "rule", "direct"]
                    .iter()
                    .map(|s| s.to_string())
                    .collect(),
                None,
                None,
            ),
            "language" => (
                "choice".into(),
                ["en", "zh-CN"].iter().map(|s| s.to_string()).collect(),
                None,
                None,
            ),
            "log-level" => (
                "choice".into(),
                ["silent", "error", "warning", "info", "debug"]
                    .iter()
                    .map(|s| s.to_string())
                    .collect(),
                None,
                None,
            ),
            "allow-lan" | "ipv6" | "autoLaunch" | "mixinEnabled" | "connectionReverse"
            | "minimizeToTray" => ("switch".into(), Vec::new(), None, None),
            "unified-delay" | "tcp-concurrent" | "geodata-mode" => {
                ("switch".into(), Vec::new(), None, None)
            }
            "find-process-mode" => (
                "choice".into(),
                ["off", "strict", "always"]
                    .iter()
                    .map(|s| s.to_string())
                    .collect(),
                None,
                None,
            ),
            "sniffer-text" | "override-dns-text" | "override-rules-text" => {
                ("document".into(), Vec::new(), None, None)
            }
            "androidAccessMode" => (
                "choice".into(),
                ["", "allow", "block"]
                    .iter()
                    .map(|s| s.to_string())
                    .collect(),
                None,
                None,
            ),
            "androidBypassPrivateNetwork"
            | "androidAllowBypass"
            | "androidSystemProxy"
            | "androidDynamicColor" => ("switch".into(), Vec::new(), None, None),
            "androidAccessPackages" => {
                let Some(arr) = value.as_sequence() else {
                    return Err(format!("invalid value for {key}"));
                };
                if arr.iter().any(|v| !v.is_string()) {
                    return Err(format!("invalid value for {key}"));
                }
                return Ok(value.clone());
            }
            "proxyCommand" | "testScriptContent" | "connectionOrder" | "menuOrder" => {
                ("text".into(), Vec::new(), None, None)
            }
            "tapOptions" | "tunOptions" => return validate_general_options(value),
            "tun" => {
                let m = value.as_mapping().ok_or("invalid TUN configuration")?;
                match m.get("enable") {
                    Some(Yaml::Bool(_)) => return Ok(value.clone()),
                    _ => return Err("invalid TUN configuration".into()),
                }
            }
            other => return Err(format!("unknown setting \"{other}\"")),
        }
    };
    match typ.as_str() {
        "switch" => {
            if !value.is_bool() {
                return Err(format!("invalid value for {key}"));
            }
            Ok(value.clone())
        }
        "number" => validate_number(key, value, min, max),
        "choice" => {
            let s = value
                .as_str()
                .ok_or_else(|| format!("invalid value for {key}"))?;
            if !options.iter().any(|o| o == s) {
                return Err(format!("invalid value for {key}"));
            }
            Ok(value.clone())
        }
        "file" => {
            let s = ystr(value);
            if s.is_empty() {
                return Ok(value.clone());
            }
            let p = Path::new(&s);
            if !p.is_absolute() {
                return Err(format!("invalid value for {key}"));
            }
            let meta = std::fs::metadata(p).map_err(|e| e.to_string())?;
            if meta.is_dir() {
                return Err(format!("invalid value for {key}"));
            }
            Ok(value.clone())
        }
        _ => {
            // text / document / order / interface
            let s = value
                .as_str()
                .ok_or_else(|| format!("invalid value for {key}"))?;
            if s.len() > 2 << 20 {
                return Err(format!("invalid value for {key}"));
            }
            match key {
                "mixinJsText" | "pacContentText" => {
                    crate::scripts::compile_check(s).map_err(|e| e.to_string())?;
                }
                "latencyUrl" => {
                    let u = url::Url::parse(s).map_err(|_| format!("invalid value for {key}"))?;
                    if u.host_str().is_none_or(|h| h.is_empty())
                        || !["http", "https"].contains(&u.scheme())
                    {
                        return Err(format!("invalid value for {key}"));
                    }
                }
                "trayColorForeground" => {
                    if s.len() != 7 || !s.starts_with('#') {
                        return Err(format!("invalid value for {key}"));
                    }
                    if u32::from_str_radix(&s[1..], 16).is_err() {
                        return Err(format!("invalid value for {key}"));
                    }
                }
                "staticSystemProxyHost" => {
                    if !s.is_empty()
                        && (s.len() > 253 || s.contains(['/', ';', '=', ' ', '\r', '\n', '\t']))
                    {
                        return Err(format!("invalid value for {key}"));
                    }
                }
                "trayOrders" => {
                    for token in s.split([',', ' ']).filter(|t| !t.is_empty()) {
                        if !["icon", "text", "speed"].contains(&token) {
                            return Err(format!("invalid value for {key}"));
                        }
                    }
                }
                _ => {
                    if typ == "document" {
                        crate::yamlx::decode_mapping_str(s)?;
                        let required = match key {
                            "unsafeURLsText" => Some(("urls", true)),
                            "bypassText" => Some(("bypass", true)),
                            "childProcessText" => Some(("processes", true)),
                            "profileParsersText" => Some(("parsers", true)),
                            "headersText" => Some(("headers", false)),
                            "scriptsText" => Some(("scripts", false)),
                            _ => None,
                        };
                        if let Some((field, want_list)) = required {
                            let m = crate::yamlx::decode_mapping_str(s)?;
                            let v = m
                                .get(field)
                                .ok_or_else(|| format!("expected {field} section"))?;
                            let ok = if want_list {
                                v.is_sequence()
                            } else {
                                v.is_mapping()
                            };
                            if !ok {
                                return Err(format!(
                                    "expected {} \"{}\"",
                                    if want_list { "list" } else { "mapping" },
                                    field
                                ));
                            }
                        }
                        if key == "childProcessText" {
                            crate::render::child_definitions(s)?;
                        }
                    }
                }
            }
            Ok(value.clone())
        }
    }
}

fn validate_number(
    key: &str,
    value: &Yaml,
    min: Option<i64>,
    max: Option<i64>,
) -> Result<Yaml, String> {
    let n = ynumber(
        &Mapping::from_iter([(Yaml::String("v".into()), value.clone())]),
        "v",
        i64::MIN,
    );
    let (lo, hi) = (min.unwrap_or(i64::MIN), max.unwrap_or(i64::MAX));
    if n < lo || n > hi {
        return Err(format!("invalid value for {key}"));
    }
    Ok(Yaml::Number(n.into()))
}

// Re-exported for other modules that need simple scalar lookups on settings.
pub use crate::util::scalar_str as _json_scalar_str;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::{ybool, yscalar_str};

    fn catalog() -> PrefCatalog {
        load_catalog()
    }

    #[test]
    fn sixteen_groups_embedded() {
        let c = catalog();
        assert_eq!(c.groups.len(), 16);
        assert!(c.items.len() > 40);
        // The Linux-visible set drops the windows-only System Proxy group.
        let linux = c.schema_json("linux");
        assert_eq!(linux.as_array().unwrap().len(), 15);
        let win = c.schema_json("windows");
        assert_eq!(win.as_array().unwrap().len(), 16);
    }

    #[test]
    fn group_names_and_order_locked() {
        let c = catalog();
        let names: Vec<&str> = c.groups.iter().map(|g| g.en.as_str()).collect();
        assert_eq!(
            names,
            vec![
                "Security",
                "General",
                "Appearance",
                "System Proxy",
                "Mixin",
                "Proxies",
                "Connections",
                "Providers",
                "Outbound",
                "Child Processes",
                "Profiles",
                "Logs",
                "Actions",
                "Shortcuts",
                "CFW Editor",
                "Cache",
            ]
        );
    }

    #[test]
    fn defaults_applied_and_reset() {
        let c = catalog();
        let mut settings = Mapping::new();
        settings.insert(
            Yaml::String("fontFamily".into()),
            Yaml::String("MiSans".into()),
        );
        c.apply_defaults(&mut settings, false, "windows");
        assert_eq!(
            settings.get("fontFamily"),
            Some(&Yaml::String("MiSans".into()))
        );
        // mixed-port is seeded by the engine's fresh-settings path, not by the
        // catalog (matching Go applyDefaults over embedded items only).
        assert_eq!(settings.get("showNotifications"), Some(&Yaml::Bool(true)));
        // Windows-only keys are set on Windows but not on Linux.
        assert!(settings.get("systemProxyType").is_some());
        let mut linux_settings = Mapping::new();
        c.apply_defaults(&mut linux_settings, false, "linux");
        assert!(linux_settings.get("systemProxyType").is_none());

        // Reset forces the default back.
        c.apply_defaults(&mut settings, true, "windows");
        assert_eq!(
            settings.get("fontFamily"),
            Some(&Yaml::String(String::new()))
        );
    }

    #[test]
    fn validation_paths() {
        let c = catalog();
        let tmp = std::env::temp_dir();
        assert!(
            validate_preference(&c, "mixinEnabled", &Yaml::Bool(true), "windows", &tmp).is_ok()
        );
        assert!(validate_preference(
            &c,
            "mixinEnabled",
            &Yaml::String("yes".into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "mixed-port",
            &Yaml::Number(7890.into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "mixed-port",
            &Yaml::Number(70000.into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(
            validate_preference(&c, "mode", &Yaml::String("global".into()), "windows", &tmp)
                .is_ok()
        );
        assert!(
            validate_preference(&c, "mode", &Yaml::String("bogus".into()), "windows", &tmp)
                .is_err()
        );
        assert!(validate_preference(
            &c,
            "log-level",
            &Yaml::String("debug".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(&c, "madeUpKey", &Yaml::Bool(true), "windows", &tmp).is_err());
        assert!(validate_preference(
            &c,
            "trayColorForeground",
            &Yaml::String("#202020".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "trayColorForeground",
            &Yaml::String("202020".into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "latencyUrl",
            &Yaml::String("https://www.gstatic.com/generate_204".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "latencyUrl",
            &Yaml::String("ftp://x".into()),
            "windows",
            &tmp
        )
        .is_err());
        // Platform guard: windows-only key rejected on linux.
        assert!(
            validate_preference(&c, "trayText", &Yaml::String("x".into()), "linux", &tmp).is_err()
        );
        assert!(
            validate_preference(&c, "trayText", &Yaml::String("x".into()), "windows", &tmp).is_ok()
        );
        // Actions are never settable.
        assert!(validate_preference(&c, "clear-dns", &Yaml::Bool(true), "windows", &tmp).is_err());
    }

    #[test]
    fn document_validation() {
        let c = catalog();
        let tmp = std::env::temp_dir();
        assert!(validate_preference(
            &c,
            "mixin",
            &Yaml::String("mixin:\n  tcp-concurrent: true\n".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "mixin",
            &Yaml::String("foo: [\n".into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "headersText",
            &Yaml::String("headers:\n  X-Test: 1\n".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "headersText",
            &Yaml::String("headers: []\n".into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "unsafeURLsText",
            &Yaml::String("urls:\n  - https://a\n".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "unsafeURLsText",
            &Yaml::String("urls: {}\n".into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "scriptsText",
            &Yaml::String("scripts:\n  proxy: {}\n  profile: {}\n".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "scriptsText",
            &Yaml::String("scripts: []\n".into()),
            "windows",
            &tmp
        )
        .is_err());
    }

    #[test]
    fn js_compile_validation() {
        let c = catalog();
        let tmp = std::env::temp_dir();
        assert!(validate_preference(
            &c,
            "mixinJsText",
            &Yaml::String("module.exports.parse=({content})=>content\n".into()),
            "windows",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "mixinJsText",
            &Yaml::String("module.exports.parse=({content})=>{\n".into()),
            "windows",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "pacContentText",
            &Yaml::String("function FindProxyForURL(u,h){return 'DIRECT';}\n".into()),
            "windows",
            &tmp
        )
        .is_ok());
    }

    #[test]
    fn android_and_meta_settings_validate() {
        let c = catalog();
        let tmp = std::env::temp_dir();

        // Android VPN access control: mode is a closed choice, the package
        // list must be a sequence of strings, the toggles are switches.
        assert!(validate_preference(
            &c,
            "androidAccessMode",
            &Yaml::String("allow".into()),
            "android",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "androidAccessMode",
            &Yaml::String("".into()),
            "android",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "androidAccessMode",
            &Yaml::String("nope".into()),
            "android",
            &tmp
        )
        .is_err());
        assert!(validate_preference(
            &c,
            "androidAccessPackages",
            &Yaml::Sequence(vec![
                Yaml::String("com.foo".into()),
                Yaml::String("com.bar".into())
            ]),
            "android",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "androidAccessPackages",
            &Yaml::Sequence(vec![Yaml::Bool(true)]),
            "android",
            &tmp
        )
        .is_err());
        for key in [
            "androidBypassPrivateNetwork",
            "androidAllowBypass",
            "androidSystemProxy",
            "unified-delay",
            "tcp-concurrent",
            "geodata-mode",
        ] {
            assert!(validate_preference(&c, key, &Yaml::Bool(true), "android", &tmp).is_ok());
        }
        assert!(validate_preference(
            &c,
            "find-process-mode",
            &Yaml::String("strict".into()),
            "android",
            &tmp
        )
        .is_ok());
        assert!(validate_preference(
            &c,
            "find-process-mode",
            &Yaml::String("bogus".into()),
            "android",
            &tmp
        )
        .is_err());
    }

    #[test]
    fn tun_options_merge() {
        let mut settings = Mapping::new();
        let opts = tun_options(&settings);
        assert_eq!(yscalar_str(&opts, "stack"), "gvisor");
        assert_eq!(ynumber(&opts, "fake-ip-filter", 0), 0);
        assert!(ybool(&opts, "auto-detect-interface") == Some(true));

        let mut custom = Mapping::new();
        custom.insert(Yaml::String("stack".into()), Yaml::String("system".into()));
        custom.insert(
            Yaml::String("nameserver".into()),
            Yaml::Sequence(vec![Yaml::String("1.1.1.1".into())]),
        );
        settings.insert(Yaml::String("tunOptions".into()), Yaml::Mapping(custom));
        let opts = tun_options(&settings);
        assert_eq!(yscalar_str(&opts, "stack"), "system");
        assert_eq!(
            opts.get("nameserver"),
            Some(&Yaml::Sequence(vec![Yaml::String("1.1.1.1".into())]))
        );
        // Untouched defaults survive.
        assert!(ybool(&opts, "auto-route") == Some(true));
    }

    #[test]
    fn general_option_validation() {
        let mut m = Mapping::new();
        m.insert(Yaml::String("stack".into()), Yaml::String("gvisor".into()));
        m.insert(Yaml::String("auto-route".into()), Yaml::Bool(true));
        m.insert(
            Yaml::String("nameserver".into()),
            Yaml::Sequence(vec![Yaml::String("1.1.1.1".into())]),
        );
        assert!(validate_general_options(&Yaml::Mapping(m.clone())).is_ok());
        m.insert(Yaml::String("stack".into()), Yaml::String("bogus".into()));
        assert!(validate_general_options(&Yaml::Mapping(m)).is_err());
        let mut bad = Mapping::new();
        bad.insert(Yaml::String("madeUp".into()), Yaml::Bool(true));
        assert!(validate_general_options(&Yaml::Mapping(bad)).is_err());
    }

    #[test]
    fn schema_json_shape() {
        let c = catalog();
        let win = c.schema_json("windows");
        let arr = win.as_array().unwrap();
        for g in arr {
            assert!(!g["en"].as_str().unwrap_or("").is_empty());
            assert!(!g["zh"].as_str().unwrap_or("").is_empty());
            for item in g["items"].as_array().unwrap() {
                assert!(
                    !item["en"].as_str().unwrap_or("").is_empty(),
                    "missing en label on {:?}",
                    item["key"]
                );
                assert!(
                    !item["zh"].as_str().unwrap_or("").is_empty(),
                    "missing zh label on {:?}",
                    item["key"]
                );
            }
        }
        let security = arr.iter().find(|g| g["en"] == "Security").unwrap();
        let renew = security["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|i| i["key"] == "renew-secret")
            .unwrap();
        assert_eq!(renew["en"], "Core Secret");
        assert_eq!(renew["zh"], "内核密钥");
        assert!(!renew["help"].as_str().unwrap_or("").is_empty());
        assert!(!renew["helpZh"].as_str().unwrap_or("").is_empty());

        let general = arr.iter().find(|g| g["en"] == "General").unwrap();
        assert!(general["items"].as_array().unwrap().len() >= 10);
        let custom_cmd = general["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|i| i["key"] == "editorCustomCommand")
            .unwrap();
        assert_eq!(custom_cmd["when"], "editor=Custom");

        let proxies = arr.iter().find(|g| g["en"] == "Proxies").unwrap();
        let width = proxies["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|i| i["key"] == "proxyItemWidth")
            .unwrap();
        assert_eq!(width["unit"], "px");

        // Windows-only items are filtered out on other platforms.
        let linux = c.schema_json("linux");
        let appearance = linux
            .as_array()
            .unwrap()
            .iter()
            .find(|g| g["en"] == "Appearance")
            .unwrap();
        let keys: Vec<&str> = appearance["items"]
            .as_array()
            .unwrap()
            .iter()
            .map(|i| i["key"].as_str().unwrap())
            .collect();
        assert!(!keys.contains(&"trayOrders"));
    }

    #[test]
    fn embedded_json_matches_plan_counts() {
        // Direct raw parse: 16 groups, 1 windows-only group, so Linux = 15.
        let raw: Vec<serde_json::Value> = serde_json::from_str(PREFERENCES_JSON).unwrap();
        assert_eq!(raw.len(), 16);
        let windows_only = raw
            .iter()
            .filter(|g| g.get("platform").and_then(|p| p.as_str()) == Some("windows"))
            .count();
        assert_eq!(windows_only, 1);
    }

    #[test]
    fn preferences_parity_with_native() {
        let native = include_str!("../../../ClashNative/bridge/preferences.json");
        let mut native: serde_json::Value = serde_json::from_str(native).unwrap();
        let modern: serde_json::Value = serde_json::from_str(PREFERENCES_JSON).unwrap();
        // Declared per-product delta: Native's help text names the Native
        // installer. Every other field must stay byte-for-byte equivalent.
        native[1]["items"][10]["help"] = serde_json::json!(
            "Show a marker when your Downloads folder contains a newer installer."
        );
        assert_eq!(modern, native, "settings schema drifted from ClashNative");
    }
}
