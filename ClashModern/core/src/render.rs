//! Runtime config rendering (profile + settings + mixin), TUN option application,
//! YAML patch parsers and parser commands. Port of `Native/bridge/core.go render`,
//! `general.go applyTunOptions` and `scripts.go patchProfile/parser_commands.go`.

use crate::util::yscalar_str;
use serde_yaml_ng::{Mapping, Value as Yaml};

/// Render the runtime configuration for mihomo. `home` is the engine home used
/// as the script root for JavaScript mixins; `endpoint` is the controller
/// address the engine reserved for the core.
pub fn render(
    profile: Option<&Mapping>,
    settings: &Mapping,
    current: Option<&crate::catalog::Profile>,
    home: &std::path::Path,
    endpoint: &str,
) -> Result<Yaml, String> {
    let mut config: Mapping = Mapping::new();
    config.insert(
        Yaml::String("rules".into()),
        Yaml::Sequence(vec![Yaml::String("MATCH,DIRECT".into())]),
    );
    if let Some(p) = profile {
        for (k, v) in p {
            config.insert(k.clone(), v.clone());
        }
    }

    if crate::util::ybool(settings, "mixinEnabled") == Some(true) {
        if yscalar_str(settings, "mixinType") == "JavaScript" {
            let p = current.cloned().unwrap_or_default();
            let yaml_text = serde_yaml_ng::to_string(&Yaml::Mapping(config.clone()))
                .map_err(|e| e.to_string())?;
            let arg = serde_json::json!({
                "name": p.name,
                "url": p.url,
                "content": yaml_text,
            });
            let (value, _) = crate::scripts::script(
                home,
                "mixin",
                &yscalar_str(settings, "mixinJsText"),
                "parse",
                &arg,
                &[],
            )?;
            let raw = crate::scripts::yaml_result(&value)?;
            let text = String::from_utf8_lossy(&raw).to_string();
            config = crate::yamlx::decode_mapping_str(&text)?;
        } else if let Some(text) = settings.get("mixin").and_then(|v| v.as_str()) {
            if !text.trim().is_empty() {
                let mut m = crate::yamlx::decode_mapping_str(text)?;
                if let Some(sub) = m.get("mixin").and_then(|v| v.as_mapping()).cloned() {
                    m = sub;
                }
                merge_mappings(&mut config, &m);
            }
        }
    }

    for k in [
        "mixed-port",
        "allow-lan",
        "ipv6",
        "mode",
        "log-level",
        "bind-address",
        "tun",
        // CMFA MetaFeature parity: the mihomo feature switches ride the same
        // settings passthrough (the dashboard exposes them on Android).
        "unified-delay",
        "tcp-concurrent",
        "geodata-mode",
        "find-process-mode",
    ] {
        if let Some(v) = settings.get(k) {
            config.insert(Yaml::String(k.into()), v.clone());
        }
    }
    // Security-sensitive switches stay app-owned even if an older/partial
    // settings file omits them: a remote profile must not enable LAN access
    // or TUN on its own.
    if settings.get("allow-lan").is_none() {
        config.insert(Yaml::String("allow-lan".into()), Yaml::Bool(false));
    }
    if !tun_enabled(settings) {
        if let Some(Yaml::Mapping(tun)) = config.get("tun").cloned() {
            let mut tun = tun;
            tun.insert(Yaml::String("enable".into()), Yaml::Bool(false));
            config.insert(Yaml::String("tun".into()), Yaml::Mapping(tun));
        }
    }
    // Default DNS fallback applies only when the profile has no usable `dns:`
    // section; an existing profile/subscription dns block is never overwritten.
    ensure_default_dns(&mut config);
    sync_dns_ipv6(&mut config);
    if tun_enabled(settings) {
        apply_tun_options(&mut config, settings);
    }
    // CMFA parity: the sniffer block is authored as raw YAML (CMFA's
    // Override panel equivalent) and merged as the `sniffer:` section.
    let sniffer_text = yscalar_str(settings, "sniffer-text");
    if !sniffer_text.trim().is_empty() {
        let m = crate::yamlx::decode_mapping_str(&sniffer_text)?;
        config.insert(Yaml::String("sniffer".into()), Yaml::Mapping(m));
    }
    // CMFA Override panel parity: the DNS and rules override documents.
    // The DNS document is the `dns:` section content; the rules document is
    // the `rules:` sequence. Overrides merge last and win over TUN defaults.
    let dns_text = yscalar_str(settings, "override-dns-text");
    if !dns_text.trim().is_empty() {
        let m = crate::yamlx::decode_mapping_str(&dns_text)?;
        // A profile with a bare `dns:` (Null) must still accept the override.
        let mut dns_map = config
            .get("dns")
            .and_then(|v| v.as_mapping())
            .cloned()
            .unwrap_or_default();
        merge_mappings(&mut dns_map, &m);
        config.insert(Yaml::String("dns".into()), Yaml::Mapping(dns_map));
    }
    let rules_text = yscalar_str(settings, "override-rules-text");
    if !rules_text.trim().is_empty() {
        let parsed = crate::yamlx::decode_mapping_str(&format!("rules:\n{rules_text}"))?;
        if let Some(seq) = parsed
            .get(Yaml::String("rules".into()))
            .and_then(|v| v.as_sequence().cloned())
        {
            config.insert(Yaml::String("rules".into()), Yaml::Sequence(seq));
        }
    }
    let interface = yscalar_str(settings, "interfaceName");
    if !interface.is_empty() {
        config.insert(
            Yaml::String("interface-name".into()),
            Yaml::String(interface),
        );
    }
    config.insert(
        Yaml::String("external-controller".into()),
        Yaml::String(endpoint.to_string()),
    );
    config.insert(
        Yaml::String("secret".into()),
        Yaml::String(yscalar_str(settings, "coreSecret")),
    );
    config.remove(Yaml::String("external-controller-pipe".into()));
    config.remove(Yaml::String("external-controller-unix".into()));
    config.remove(Yaml::String("external-controller-tls".into()));
    crate::tap::select_tap_interface(&mut config)?;
    Ok(Yaml::Mapping(config))
}

pub fn tun_enabled(settings: &Mapping) -> bool {
    settings
        .get("tun")
        .and_then(|v| v.as_mapping())
        .and_then(|m| m.get("enable"))
        .and_then(|v| v.as_bool())
        .unwrap_or(false)
}

/// Inject the minimal default DNS block only when the profile has none.
pub fn ensure_default_dns(config: &mut Mapping) {
    let has_dns = config.get("dns").map(|v| v.is_mapping()).unwrap_or(false);
    if has_dns {
        return;
    }
    let mut dns = Mapping::new();
    dns.insert(Yaml::String("enable".into()), Yaml::Bool(true));
    dns.insert(
        Yaml::String("nameserver".into()),
        Yaml::Sequence(vec![
            Yaml::String("223.5.5.5".into()),
            Yaml::String("119.29.29.29".into()),
        ]),
    );
    dns.insert(
        Yaml::String("proxy-server-nameserver".into()),
        Yaml::Sequence(vec![
            Yaml::String("223.5.5.5".into()),
            Yaml::String("119.29.29.29".into()),
        ]),
    );
    config.insert(Yaml::String("dns".into()), Yaml::Mapping(dns));
}

/// Mirror the effective top-level `ipv6` switch into `dns.ipv6`.
pub fn sync_dns_ipv6(config: &mut Mapping) {
    let Some(ipv6) = config.get("ipv6").and_then(|v| v.as_bool()) else {
        return;
    };
    let mut dns = config
        .get("dns")
        .and_then(|v| v.as_mapping())
        .cloned()
        .unwrap_or_default();
    dns.insert(Yaml::String("ipv6".into()), Yaml::Bool(ipv6));
    config.insert(Yaml::String("dns".into()), Yaml::Mapping(dns));
}

/// Apply TUN defaults (gvisor + fake-ip) without overwriting existing keys.
/// Explicit `tun` / `tunOptions` keys override profile values; DNS overrides
/// are merged later by `render` so `override-dns-text` has highest priority.
pub fn apply_tun_options(config: &mut Mapping, settings: &Mapping) {
    let defaults = crate::prefs::tun_defaults();
    let mut tun = config
        .get("tun")
        .and_then(|v| v.as_mapping())
        .cloned()
        .unwrap_or_default();
    for k in [
        "stack",
        "auto-route",
        "auto-detect-interface",
        "dns-hijack",
        "auto-redirect",
    ] {
        if tun.get(k).is_none() {
            if let Some(v) = defaults.get(k) {
                tun.insert(Yaml::String(k.into()), v.clone());
            }
        }
    }
    if let Some(Yaml::Mapping(legacy)) = settings.get("tun") {
        for k in [
            "stack",
            "auto-detect-interface",
            "dns-hijack",
            "auto-route",
            "auto-redirect",
        ] {
            if let Some(v) = legacy.get(k) {
                tun.insert(Yaml::String(k.into()), v.clone());
            }
        }
    }
    let mut explicit_iface = String::new();
    if let Some(Yaml::Mapping(custom)) = settings.get("tunOptions") {
        for k in [
            "stack",
            "auto-detect-interface",
            "dns-hijack",
            "auto-route",
            "auto-redirect",
        ] {
            if let Some(v) = custom.get(k) {
                tun.insert(Yaml::String(k.into()), v.clone());
            }
        }
        if let Some(v) = custom.get("interface-name").and_then(|v| v.as_str()) {
            explicit_iface = v.to_string();
        }
    }
    tun.insert(Yaml::String("enable".into()), Yaml::Bool(true));
    let auto_detect = tun
        .get("auto-detect-interface")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);
    config.insert(Yaml::String("tun".into()), Yaml::Mapping(tun));
    if !auto_detect && !explicit_iface.is_empty() {
        config.insert(
            Yaml::String("interface-name".into()),
            Yaml::String(explicit_iface),
        );
    }

    // Only fill missing DNS keys for TUN; never overwrite a profile dns block.
    let mut dns = config
        .get("dns")
        .and_then(|v| v.as_mapping())
        .cloned()
        .unwrap_or_default();
    if dns.get("enable").is_none() {
        dns.insert(Yaml::String("enable".into()), Yaml::Bool(true));
    }
    if dns.get("enhanced-mode").is_none() {
        dns.insert(
            Yaml::String("enhanced-mode".into()),
            Yaml::String("fake-ip".into()),
        );
    }
    // Explicit user DNS options from tunOptions still win.
    if let Some(Yaml::Mapping(custom)) = settings.get("tunOptions") {
        for k in ["nameserver", "fallback", "fake-ip-filter"] {
            if let Some(v) = custom.get(k) {
                dns.insert(Yaml::String(k.into()), v.clone());
            }
        }
    }
    config.insert(Yaml::String("dns".into()), Yaml::Mapping(dns));
}

/// Deep merge `src` into `dest` mapping (recursing into mappings only).
pub fn merge_mappings(dest: &mut Mapping, src: &Mapping) {
    for (k, v) in src {
        if let Some(existing) = dest.get_mut(k) {
            if existing.is_mapping() && v.is_mapping() {
                if let (Yaml::Mapping(dm), Yaml::Mapping(sm)) = (existing, v) {
                    merge_mappings(dm, sm);
                    continue;
                }
            }
        }
        dest.insert(k.clone(), v.clone());
    }
}

/// YAML patch parser (Go patchProfile): prepend-/append-/mix-/mix-object/commands.
pub fn patch_profile(body: &[u8], patch: &Mapping) -> Result<Vec<u8>, String> {
    let mut m = crate::yamlx::decode_mapping_bytes(body)?;
    for k in ["rules", "proxies", "proxy-groups"] {
        let pre = patch
            .get(format!("prepend-{k}"))
            .and_then(|v| v.as_sequence())
            .cloned()
            .unwrap_or_default();
        let post = patch
            .get(format!("append-{k}"))
            .and_then(|v| v.as_sequence())
            .cloned()
            .unwrap_or_default();
        if !pre.is_empty() || !post.is_empty() {
            let old = m
                .get(k)
                .and_then(|v| v.as_sequence())
                .cloned()
                .unwrap_or_default();
            let mut combined = pre;
            combined.extend(old);
            combined.extend(post);
            m.insert(Yaml::String(k.into()), Yaml::Sequence(combined));
        }
    }
    for k in ["proxy-providers", "rule-providers"] {
        if let Some(patch_map) = patch
            .get(format!("mix-{k}"))
            .and_then(|v| v.as_mapping())
            .cloned()
        {
            let old = m
                .get(k)
                .and_then(|v| v.as_mapping())
                .cloned()
                .unwrap_or_default();
            let mut old = old;
            merge_mappings(&mut old, &patch_map);
            m.insert(Yaml::String(k.into()), Yaml::Mapping(old));
        }
    }
    if let Some(commands) = patch.get("commands").and_then(|v| v.as_sequence()).cloned() {
        if !commands.is_empty() {
            parser_commands(&mut m, &commands)?;
        }
    }
    if let Some(obj) = patch
        .get("mix-object")
        .and_then(|v| v.as_mapping())
        .cloned()
    {
        for (k, v) in obj {
            m.insert(k, v);
        }
    }
    serde_yaml_ng::to_string(&Yaml::Mapping(m))
        .map(String::into_bytes)
        .map_err(|e| e.to_string())
}

/// Parse one parser command line into path segments, operator and raw value
/// (Go commandParts). Returns (keys, op, raw).
pub fn command_parts(line: &str) -> Result<(Vec<String>, u8, String), String> {
    let mut keys = Vec::new();
    let mut buf = String::new();
    let mut quoted = false;
    let bytes = line.as_bytes();
    for i in 0..bytes.len() {
        let c = bytes[i] as char;
        if c == '(' && !quoted {
            quoted = true;
            continue;
        }
        if c == ')' && quoted {
            quoted = false;
            continue;
        }
        if !quoted {
            if c == '.' {
                keys.push(std::mem::take(&mut buf));
                continue;
            }
            if c == '=' || c == '+' || (c == '-' && i == line.len() - 1) {
                keys.push(std::mem::take(&mut buf));
                return Ok((keys, c as u8, line[i + 1..].to_string()));
            }
        }
        buf.push(c);
    }
    Err(format!("invalid parser command: {line}"))
}

/// Resolve the raw right-hand side of a command into a YAML value
/// (Go commandValue): []proxyNames|rx, []shuffledProxyNames|rx, []groupNames|rx
/// or a JSON literal.
pub fn command_value(raw: &str, config: &Mapping) -> Result<Yaml, String> {
    if let Some(rest) = raw.strip_prefix("[]") {
        let (op, rx) = rest.split_once('|').unwrap_or((rest, ""));
        if op == "proxyNames" || op == "shuffledProxyNames" || op == "groupNames" {
            let r = regex::Regex::new(rx).map_err(|e| e.to_string())?;
            let key = if op == "groupNames" {
                "proxy-groups"
            } else {
                "proxies"
            };
            let nodes = config
                .get(key)
                .and_then(|v| v.as_sequence())
                .cloned()
                .unwrap_or_default();
            let mut values: Vec<Yaml> = Vec::new();
            for n in nodes {
                if let Yaml::Mapping(m) = &n {
                    let name = crate::util::yscalar_str(m, "name");
                    if r.is_match(&name) {
                        values.push(Yaml::String(name));
                    }
                }
            }
            if op == "shuffledProxyNames" {
                // Deterministic shuffle is fine for a parser; use rand.
                use rand::seq::SliceRandom;
                let mut rng = rand::rng();
                values.shuffle(&mut rng);
            }
            return Ok(Yaml::Sequence(values));
        }
    }
    match serde_json::from_str::<serde_json::Value>(raw) {
        Ok(v) => Ok(crate::prefs::json_to_yaml_pub(&v)),
        Err(_) => Ok(Yaml::String(raw.to_string())),
    }
}

/// Apply parser commands with path traversal and +/=/- operators (Go updatePath).
pub fn update_path(node: Yaml, path: &[String], op: u8, v: Yaml) -> Result<Yaml, String> {
    let k = &path[0];
    if let Yaml::Sequence(arr) = node {
        let arr = arr;
        let mut idx: i64 = -1;
        if let Ok(i) = k.parse::<usize>() {
            idx = i as i64;
        } else {
            for (n, entry) in arr.iter().enumerate() {
                if let Yaml::Mapping(m) = entry {
                    if crate::util::yscalar_str(m, "name") == *k {
                        idx = n as i64;
                        break;
                    }
                }
            }
        }
        if path.len() == 1 && op == b'+' {
            if idx < 0 || idx > arr.len() as i64 {
                return Err(format!("unknown insertion position {k:?}"));
            }
            let items = match v {
                Yaml::Sequence(items) => items,
                other => vec![other],
            };
            let at = idx as usize;
            let mut res: Vec<Yaml> = Vec::with_capacity(arr.len() + items.len());
            res.extend_from_slice(&arr[..at]);
            res.extend(items);
            res.extend_from_slice(&arr[at..]);
            return Ok(Yaml::Sequence(res));
        }
        if idx < 0 || idx >= arr.len() as i64 {
            if op == b'-' {
                return Ok(Yaml::Sequence(arr));
            }
            return Err(format!("unknown array entry {k:?}"));
        }
        let i = idx as usize;
        let mut arr = arr;
        if path.len() == 1 {
            if op == b'-' {
                arr.remove(i);
                return Ok(Yaml::Sequence(arr));
            }
            arr[i] = v;
            return Ok(Yaml::Sequence(arr));
        }
        arr[i] = update_path(arr[i].clone(), &path[1..], op, v)?;
        return Ok(Yaml::Sequence(arr));
    }
    let m = match node {
        Yaml::Mapping(m) => m,
        Yaml::Null => Mapping::new(),
        other => return Err(format!("expected mapping before {k:?}, got {other:?}")),
    };
    let mut m = m;
    if path.len() == 1 {
        if op == b'-' {
            m.remove(Yaml::String(k.clone()));
        } else {
            m.insert(Yaml::String(k.clone()), v);
        }
        return Ok(Yaml::Mapping(m));
    }
    let child = m.get(Yaml::String(k.clone())).cloned();
    let child = match child {
        Some(c) => c,
        None => {
            if path[1].parse::<usize>().is_ok() {
                Yaml::Sequence(vec![])
            } else {
                Yaml::Null
            }
        }
    };
    let next = update_path(child, &path[1..], op, v)?;
    m.insert(Yaml::String(k.clone()), next);
    Ok(Yaml::Mapping(m))
}

pub fn parser_commands(config: &mut Mapping, commands: &[Yaml]) -> Result<(), String> {
    for command in commands {
        let line = command
            .as_str()
            .ok_or_else(|| "parser commands must be strings".to_string())?;
        let (path, op, raw) = command_parts(line)?;
        if path.is_empty() {
            return Err(format!("invalid parser command: {line}"));
        }
        let v = command_value(&raw, config)?;
        // Go traverses from the root mapping with the full path (path[0] indexes
        // the top-level key).
        let next = update_path(Yaml::Mapping(config.clone()), &path, op, v)?;
        match next {
            Yaml::Mapping(m) => *config = m,
            _ => return Err("parser command must resolve to a mapping".into()),
        }
    }
    Ok(())
}

/// Validate + decode the child-process document (Go childDefinitions).
#[derive(Debug, Clone, serde::Deserialize)]
pub struct ChildDefinition {
    #[serde(default)]
    pub command: String,
    #[serde(default)]
    pub args: Vec<String>,
    #[serde(default)]
    pub options: ChildOptions,
    #[serde(default)]
    pub log: bool,
}

#[derive(Debug, Clone, Default, serde::Deserialize)]
pub struct ChildOptions {
    #[serde(default)]
    pub cwd: String,
    #[serde(default)]
    pub env: std::collections::BTreeMap<String, String>,
}

pub fn child_definitions(text: &str) -> Result<Vec<ChildDefinition>, String> {
    let m = crate::yamlx::decode_mapping_str(text)?;
    let processes = m
        .get("processes")
        .and_then(|v| v.as_sequence())
        .cloned()
        .unwrap_or_default();
    let mut out = Vec::new();
    for p in processes {
        let value = crate::catalog::json_of_yaml(&p);
        let def: ChildDefinition =
            serde_json::from_value(value).map_err(|e| format!("invalid child process: {e}"))?;
        if def.command.trim().is_empty() {
            return Err("missing child process command".into());
        }
        out.push(def);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::util::ynumber;
    use serde_json::json;

    fn settings(extra: &[(&str, Yaml)]) -> Mapping {
        let mut m = Mapping::new();
        for (k, v) in extra {
            m.insert(Yaml::String((*k).to_string()), v.clone());
        }
        m
    }

    #[test]
    fn render_defaults_and_secret() {
        let s = settings(&[
            ("mode", Yaml::String("rule".into())),
            ("coreSecret", Yaml::String("test +&/=%".into())),
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("mixed-port", Yaml::Number(17890.into())),
        ]);
        let profile = crate::yamlx::decode_mapping_str(
            "proxy-groups:\n  - {name: G, type: select, proxies: [DIRECT]}\nrules:\n  - MATCH,G\n",
        )
        .unwrap();
        let out = render(
            Some(&profile),
            &s,
            None,
            std::path::Path::new("."),
            "127.0.0.1:19090",
        )
        .unwrap();
        let text = serde_yaml_ng::to_string(&out).unwrap();
        assert!(text.contains("external-controller: 127.0.0.1:19090"));
        assert!(text.contains("secret: test +&/=%"));
        assert!(text.contains("mixed-port: 17890"));
        assert!(text.contains("MATCH,G"));
    }

    #[test]
    fn render_meta_settings_passthrough() {
        let mut s = settings(&[
            ("mode", Yaml::String("rule".into())),
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("unified-delay", Yaml::Bool(true)),
            ("tcp-concurrent", Yaml::Bool(true)),
            ("geodata-mode", Yaml::Bool(true)),
            ("find-process-mode", Yaml::String("strict".into())),
            (
                "sniffer-text",
                Yaml::String("sniff:\n  HTTP:\n    ports: [80]\n".into()),
            ),
            (
                "override-dns-text",
                Yaml::String("nameserver:\n  - 223.5.5.5\n".into()),
            ),
            (
                "override-rules-text",
                Yaml::String("- DOMAIN,example.com,DIRECT\n".into()),
            ),
        ]);
        s.insert(Yaml::String("coreSecret".into()), Yaml::String("s".into()));
        let out = render(None, &s, None, std::path::Path::new("."), "127.0.0.1:19090").unwrap();
        let text = serde_yaml_ng::to_string(&out).unwrap();
        assert!(text.contains("unified-delay: true"), "{text}");
        assert!(text.contains("tcp-concurrent: true"), "{text}");
        assert!(text.contains("geodata-mode: true"), "{text}");
        assert!(text.contains("find-process-mode: strict"), "{text}");
        assert!(text.contains("sniff:"), "{text}");
        assert!(text.contains("nameserver:"), "{text}");
        assert!(text.contains("DOMAIN,example.com,DIRECT"), "{text}");
    }

    #[test]
    fn render_yaml_mixin_merge() {
        let mut s = settings(&[
            ("mode", Yaml::String("rule".into())),
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("mixinEnabled", Yaml::Bool(true)),
            (
                "mixin",
                Yaml::String("mixin:\n  tcp-concurrent: true\n  port: 1\n".into()),
            ),
        ]);
        s.insert(Yaml::String("coreSecret".into()), Yaml::String("s".into()));
        let out = render(None, &s, None, std::path::Path::new("."), "127.0.0.1:19090").unwrap();
        let text = serde_yaml_ng::to_string(&out).unwrap();
        assert!(text.contains("tcp-concurrent: true"), "{text}");
        assert!(text.contains("port: 1"), "{text}");
    }

    #[test]
    fn render_js_mixin_roundtrip() {
        let mut s = settings(&[
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("mixinEnabled", Yaml::Bool(true)),
            ("mixinType", Yaml::String("JavaScript".into())),
            (
                "mixinJsText",
                Yaml::String(
                    "module.exports.parse=({content},{yaml})=>{const x=yaml.parse(content);x['unified-delay']=true;return yaml.stringify(x)}".into(),
                ),
            ),
        ]);
        s.insert(Yaml::String("coreSecret".into()), Yaml::String("s".into()));
        let out = render(None, &s, None, std::path::Path::new("."), "127.0.0.1:19090").unwrap();
        let text = serde_yaml_ng::to_string(&out).unwrap();
        assert!(text.contains("unified-delay: true"), "{text}");
    }

    #[test]
    fn render_broken_mixin_is_an_error() {
        let mut s = settings(&[
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("mixinEnabled", Yaml::Bool(true)),
            ("mixin", Yaml::String("mixin: [\n".into())),
        ]);
        s.insert(Yaml::String("coreSecret".into()), Yaml::String("s".into()));
        assert!(render(None, &s, None, std::path::Path::new("."), "127.0.0.1:19090").is_err());
    }

    #[test]
    fn render_tun_options_applied_when_enabled() {
        let mut tun = Mapping::new();
        tun.insert(Yaml::String("enable".into()), Yaml::Bool(true));
        let s = settings(&[
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("tun", Yaml::Mapping(tun)),
        ]);
        let out =
            match render(None, &s, None, std::path::Path::new("."), "127.0.0.1:19090").unwrap() {
                Yaml::Mapping(m) => m,
                _ => panic!(),
            };
        let tun = out.get("tun").unwrap().as_mapping().unwrap();
        assert_eq!(yscalar_str(tun, "stack"), "gvisor");
        assert_eq!(ynumber(tun, "auto-route", 0), 1);
        let dns = out.get("dns").unwrap().as_mapping().unwrap();
        assert_eq!(dns.get("enable"), Some(&Yaml::Bool(true)));
        assert_eq!(yscalar_str(dns, "enhanced-mode"), "fake-ip");
        assert_eq!(
            dns.get("proxy-server-nameserver"),
            Some(&Yaml::Sequence(vec![
                Yaml::String("223.5.5.5".into()),
                Yaml::String("119.29.29.29".into())
            ]))
        );
    }

    #[test]
    fn render_preserves_profile_dns_under_tun_and_syncs_ipv6() {
        let profile = crate::yamlx::decode_mapping_str(
            "ipv6: true\ndns:\n  enable: true\n  enhanced-mode: redir-host\n  nameserver:\n    - https://1.1.1.1/dns-query\n  fallback:\n    - https://8.8.8.8/dns-query\n  fake-ip-filter:\n    - '*.corp'\nproxies: []\n",
        )
        .unwrap();
        let mut tun = Mapping::new();
        tun.insert(Yaml::String("enable".into()), Yaml::Bool(true));
        let s = settings(&[
            ("coreSecret", Yaml::String("s".into())),
            ("ipv6", Yaml::Bool(true)),
            ("tun", Yaml::Mapping(tun)),
        ]);
        let out = render(
            Some(&profile),
            &s,
            None,
            std::path::Path::new("."),
            "127.0.0.1:19090",
        )
        .unwrap();
        let dns = out.get("dns").and_then(|v| v.as_mapping()).unwrap();
        assert_eq!(
            dns.get("nameserver").and_then(|v| v.as_sequence()).unwrap()[0],
            Yaml::String("https://1.1.1.1/dns-query".into())
        );
        assert_eq!(
            dns.get("fake-ip-filter")
                .and_then(|v| v.as_sequence())
                .unwrap()[0],
            Yaml::String("*.corp".into())
        );
        assert_eq!(yscalar_str(dns, "enhanced-mode"), "redir-host");
        assert_eq!(dns.get("ipv6"), Some(&Yaml::Bool(true)));
        let tun = out.get("tun").and_then(|v| v.as_mapping()).unwrap();
        assert_eq!(yscalar_str(tun, "stack"), "gvisor");
    }

    #[test]
    fn render_override_dns_wins_over_tun_defaults() {
        let profile =
            crate::yamlx::decode_mapping_str("dns:\n  nameserver:\n    - 1.1.1.1\nproxies: []\n")
                .unwrap();
        let mut tun = Mapping::new();
        tun.insert(Yaml::String("enable".into()), Yaml::Bool(true));
        let s = settings(&[
            ("coreSecret", Yaml::String("s".into())),
            ("tun", Yaml::Mapping(tun)),
            (
                "override-dns-text",
                Yaml::String("nameserver:\n  - 9.9.9.9\n".into()),
            ),
        ]);
        let out = render(
            Some(&profile),
            &s,
            None,
            std::path::Path::new("."),
            "127.0.0.1:19090",
        )
        .unwrap();
        let dns = out.get("dns").and_then(|v| v.as_mapping()).unwrap();
        assert_eq!(
            dns.get("nameserver").and_then(|v| v.as_sequence()).unwrap()[0],
            Yaml::String("9.9.9.9".into())
        );
    }

    #[test]
    fn patch_profile_prepend_append() {
        let body = b"rules:\n  - MATCH,DIRECT\nproxies: []\n";
        let patch = crate::yamlx::decode_mapping_str(
            "prepend-rules:\n  - DOMAIN,a,DIRECT\nappend-rules:\n  - DOMAIN,b,DIRECT\n",
        )
        .unwrap();
        let out = patch_profile(body, &patch).unwrap();
        let text = String::from_utf8(out).unwrap();
        let m = crate::yamlx::decode_mapping_str(&text).unwrap();
        let rules = m.get("rules").unwrap().as_sequence().unwrap();
        assert_eq!(rules.len(), 3);
        assert_eq!(crate::util::ystr(&rules[0]), "DOMAIN,a,DIRECT");
        assert_eq!(crate::util::ystr(&rules[2]), "DOMAIN,b,DIRECT");
    }

    #[test]
    fn parser_commands_paths() {
        let mut config = crate::yamlx::decode_mapping_str(
            "rules:\n  - MATCH,DIRECT\nproxies:\n  - {name: A, type: http}\nport: 7890\n",
        )
        .unwrap();
        let commands = [
            Yaml::String("rules.0=MATCH,PROXY".into()),
            Yaml::String("mixed-port=7891".into()),
            // Deletion syntax: dash as the last character with no value.
            Yaml::String("port-".into()),
            Yaml::String("proxies.A.type=socks5".into()),
            // CFW grammar: the operator is the single char; "rules.0+VALUE" prepends.
            Yaml::String("rules.0+DOMAIN,x,DIRECT".into()),
        ];
        parser_commands(&mut config, &commands).unwrap();
        assert!(config.get("port").is_none(), "removal must delete the key");
        assert_eq!(crate::util::yscalar_str(&config, "mixed-port"), "7891");
        let proxies = config.get("proxies").unwrap().as_sequence().unwrap();
        if let Yaml::Mapping(p) = &proxies[0] {
            assert_eq!(crate::util::yscalar_str(p, "type"), "socks5");
        } else {
            panic!("expected mapping");
        }
        let rules = config.get("rules").unwrap().as_sequence().unwrap();
        assert_eq!(rules.len(), 2);
        assert_eq!(crate::util::ystr(&rules[0]), "DOMAIN,x,DIRECT");
        assert_eq!(crate::util::ystr(&rules[1]), "MATCH,PROXY");
    }

    #[test]
    fn parser_commands_proxy_names() {
        let config = crate::yamlx::decode_mapping_str(
            "proxies:\n  - {name: HK-1, type: ss}\n  - {name: US-2, type: ss}\nproxy-groups: []\n",
        )
        .unwrap();
        let v = command_value("[]proxyNames|HK-.*", &config).unwrap();
        let list = v.as_sequence().unwrap();
        assert_eq!(crate::util::ystr(&list[0]), "HK-1");
        let v2 = command_value("plain-string", &config).unwrap();
        assert_eq!(crate::util::ystr(&v2), "plain-string");
        let v3 = command_value("123", &config).unwrap();
        assert_eq!(v3, Yaml::Number(123.into()));
    }

    #[test]
    fn invalid_commands_rejected() {
        let mut config = Mapping::new();
        assert!(parser_commands(&mut config, &[Yaml::String("no-op-here".into())]).is_err());
        assert!(parser_commands(&mut config, &[Yaml::Number(1.into())]).is_err());
        assert!(parser_commands(&mut config, &[Yaml::String("x.y=1".into())]).is_ok());
    }

    #[test]
    fn child_definitions_validation() {
        assert!(child_definitions("processes: []\n").unwrap().is_empty());
        let defs = child_definitions(
            "processes:\n  - command: 'C:/x.exe'\n    args: [a, b]\n    options: {cwd: /tmp, env: {K: v}}\n    log: true\n",
        )
        .unwrap();
        assert_eq!(defs.len(), 1);
        assert_eq!(defs[0].args, vec!["a", "b"]);
        assert!(defs[0].log);
        assert!(child_definitions("processes:\n  - command: '  '\n").is_err());
        assert!(child_definitions("processes: [\n").is_err());
    }

    #[test]
    fn json_roundtrip_in_commands() {
        let config = crate::yamlx::decode_mapping_str("port: 1\n").unwrap();
        let v = command_value("[1, 2, 3]", &config).unwrap();
        assert_eq!(
            v,
            Yaml::Sequence(vec![
                Yaml::Number(1.into()),
                Yaml::Number(2.into()),
                Yaml::Number(3.into())
            ])
        );
        let v = command_value("{\"a\": true}", &config).unwrap();
        assert!(v.as_mapping().is_some());
    }

    #[test]
    fn render_json_mixin_accepted() {
        // general_flow feeds mixin as a JSON string (YAML superset).
        let mut s = settings(&[
            ("controllerEndpoint", Yaml::String("127.0.0.1:19090".into())),
            ("mixinEnabled", Yaml::Bool(true)),
        ]);
        s.insert(
            Yaml::String("mixin".into()),
            Yaml::String(json!({"mixin": {"tcp-concurrent": true}}).to_string()),
        );
        s.insert(Yaml::String("coreSecret".into()), Yaml::String("s".into()));
        let out = render(None, &s, None, std::path::Path::new("."), "127.0.0.1:19090").unwrap();
        let text = serde_yaml_ng::to_string(&out).unwrap();
        assert!(text.contains("tcp-concurrent: true"), "{text}");
    }

    #[test]
    fn render_forces_safe_defaults_when_settings_omit_switches() {
        let profile = crate::yamlx::decode_mapping_str(
            "allow-lan: true\ntun:\n  enable: true\n  stack: system\nproxies: []\n",
        )
        .unwrap();
        let s = settings(&[("coreSecret", Yaml::String("s".into()))]);
        let out = render(
            Some(&profile),
            &s,
            None,
            std::path::Path::new("."),
            "127.0.0.1:19090",
        )
        .unwrap();
        assert_eq!(out.get("allow-lan").and_then(|v| v.as_bool()), Some(false));
        assert_eq!(
            out.get("tun")
                .and_then(|v| v.as_mapping())
                .and_then(|m| m.get("enable"))
                .and_then(|v| v.as_bool()),
            Some(false)
        );
    }

    #[test]
    fn render_dns_override_accepts_null_profile_dns() {
        let profile = crate::yamlx::decode_mapping_str("dns:\nproxies: []\n").unwrap();
        let s = settings(&[
            ("coreSecret", Yaml::String("s".into())),
            (
                "override-dns-text",
                Yaml::String("nameserver:\n  - 8.8.8.8\n".into()),
            ),
        ]);
        let out = render(
            Some(&profile),
            &s,
            None,
            std::path::Path::new("."),
            "127.0.0.1:19090",
        )
        .unwrap();
        let dns = out.get("dns").and_then(|v| v.as_mapping()).unwrap();
        assert_eq!(
            dns.get("nameserver")
                .and_then(|v| v.as_sequence())
                .map(|seq| seq.len()),
            Some(1)
        );
    }
}
