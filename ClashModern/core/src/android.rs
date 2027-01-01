//! Android VPN coordination methods (`android-render-runtime`, `android-vpn-state`).
//!
//! ## `android-render-runtime`
//! Renders the runtime YAML handed to `ClashVpnService` → `libclash.so` (unmodified mihomo):
//! - forces `tun.enable: true` with `auto-route`/`auto-detect-interface`/`auto-redirect` all
//!   `false` (the VpnService owns routing; TUN is fed via `tun.file-descriptor`);
//! - sets `tun.file-descriptor` when the caller supplies one (`tunFd`/`fileDescriptor` arg);
//! - ensures `dns.enable: true` and populates `default-nameserver` and
//!   `proxy-server-nameserver` from the caller-supplied link-properties DNS list
//!   (`ConnectivityManager.getLinkProperties().dnsServers` on the Kotlin side), falling back to
//!   `223.5.5.5` / `119.29.29.29` when that list is empty or unavailable. PLAN §4.2 assigns this
//!   fallback to the Rust renderer because neither the Kotlin side nor the Go engine provides it.
//!
//! ## `android-vpn-state`
//! Records the active `ClashVpnService` snapshot so a freshly attached UI engine can rebind to
//! the still-running VPN session.
//!
//! ## Memory-limit convention (shared with the M2 Android core, keep consistent)
//! `nativeStart(memLimitMb=0)` on Android means **unlimited** (`debug.SetMemoryLimit(MaxInt64)`),
//! while `memLimitMb < 0` means the 36 MiB VPN default. The desktop engine uses a different
//! convention (`GOMEMLIMIT=<coreMemLimitMb>MiB`, default 64, `0` = unlimited); both are
//! normalized through [`normalize_android_mem_limit_mb`] so the bookkeeping reported through
//! `android-vpn-state` never mixes the two.

use serde_yaml_ng::{Mapping, Value as Yaml};

/// Android VPN DNS fallback when link properties carry no resolvers (PLAN §4.2).
pub const ANDROID_DNS_FALLBACK: [&str; 2] = ["223.5.5.5", "119.29.29.29"];

/// Default VPN memory limit (MiB) applied when the caller passes a negative value.
pub const ANDROID_DEFAULT_MEM_LIMIT_MB: i64 = 36;

/// Normalize a raw `memLimitMb` from the Android VPN channel.
///
/// * `0`  → `None`, meaning unlimited (Go side passes `MaxInt64` to `debug.SetMemoryLimit`).
/// * `< 0` → [`ANDROID_DEFAULT_MEM_LIMIT_MB`] (36 MiB).
/// * `> 0` → the value itself.
pub fn normalize_android_mem_limit_mb(raw: i64) -> Option<i64> {
    if raw == 0 {
        None // unlimited
    } else if raw < 0 {
        Some(ANDROID_DEFAULT_MEM_LIMIT_MB)
    } else {
        Some(raw)
    }
}

/// Strip brackets/zone suffixes and validate that an entry is a usable resolver literal.
fn clean_dns(entry: &str) -> Option<String> {
    let trimmed = entry.trim();
    // Bracketed form "[2001:db8::53]:53" carries an explicit port.
    let (host_part, rest) = if trimmed.starts_with('[') {
        let end = trimmed.find(']')?;
        (&trimmed[1..end], &trimmed[end + 1..])
    } else {
        (trimmed, "")
    };
    // Unbracketed entries are used verbatim: bare IPv6 contains colons and has
    // no reliable port separator.
    let host = rest
        .strip_prefix(':')
        .map(|_| host_part)
        .unwrap_or(host_part);
    let host = host.split('%').next().unwrap_or(host);
    if host.is_empty() || host.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return None;
    }
    if host.parse::<std::net::IpAddr>().is_ok() {
        Some(host.to_string())
    } else {
        None
    }
}

/// Resolve the resolver list for `default-nameserver` / `proxy-server-nameserver`.
pub fn resolve_android_dns(dns_servers: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for entry in dns_servers {
        if let Some(clean) = clean_dns(entry) {
            if !out.contains(&clean) {
                out.push(clean);
            }
        }
    }
    if out.is_empty() {
        out.extend(ANDROID_DNS_FALLBACK.iter().map(|s| s.to_string()));
    }
    out
}

/// Apply the Android VPN runtime overrides onto a rendered config (in place).
pub fn apply_android_overrides(config: &mut Yaml, dns_servers: &[String], tun_fd: Option<i64>) {
    let Yaml::Mapping(root) = config else {
        return;
    };

    // --- tun section -----------------------------------------------------
    let tun = root
        .entry(Yaml::String("tun".into()))
        .or_insert_with(|| Yaml::Mapping(Mapping::new()))
        .clone();
    if let Yaml::Mapping(mut tun_map) = tun {
        tun_map.insert(Yaml::String("enable".into()), Yaml::Bool(true));
        tun_map.insert(Yaml::String("auto-route".into()), Yaml::Bool(false));
        tun_map.insert(
            Yaml::String("auto-detect-interface".into()),
            Yaml::Bool(false),
        );
        tun_map.insert(Yaml::String("auto-redirect".into()), Yaml::Bool(false));
        if let Some(fd) = tun_fd.filter(|fd| *fd >= 0) {
            tun_map.insert(
                Yaml::String("file-descriptor".into()),
                Yaml::Number(fd.into()),
            );
        } else {
            tun_map.remove(Yaml::String("file-descriptor".into()));
        }
        root.insert(Yaml::String("tun".into()), Yaml::Mapping(tun_map));
    }

    // VPN apps must not expose mixed/SOCKS to the LAN.
    root.insert(Yaml::String("allow-lan".into()), Yaml::Bool(false));

    // --- dns section -----------------------------------------------------
    let resolvers = resolve_android_dns(dns_servers);
    let dns = root
        .entry(Yaml::String("dns".into()))
        .or_insert_with(|| Yaml::Mapping(Mapping::new()))
        .clone();
    if let Yaml::Mapping(mut dns_map) = dns {
        dns_map.insert(Yaml::String("enable".into()), Yaml::Bool(true));
        let enhanced = dns_map
            .get(Yaml::String("enhanced-mode".into()))
            .filter(|v| v.is_string())
            .cloned()
            .unwrap_or_else(|| Yaml::String("fake-ip".into()));
        dns_map.insert(Yaml::String("enhanced-mode".into()), enhanced);
        for key in ["default-nameserver", "proxy-server-nameserver"] {
            dns_map.insert(
                Yaml::String(key.into()),
                Yaml::Sequence(resolvers.iter().map(|r| Yaml::String(r.clone())).collect()),
            );
        }
        root.insert(Yaml::String("dns".into()), Yaml::Mapping(dns_map));
    }
}

/// Parse an existing runtime config and produce the Android VPN runtime YAML.
/// Invalid YAML yields `None` so the caller can surface a clean error.
pub fn render_runtime_yaml(
    base_yaml: &str,
    dns_servers: &[String],
    tun_fd: Option<i64>,
) -> Option<String> {
    let mut config: Yaml = serde_yaml_ng::from_str(base_yaml).ok()?;
    if !config.is_mapping() {
        return None;
    }
    apply_android_overrides(&mut config, dns_servers, tun_fd);
    serde_yaml_ng::to_string(&config).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    const BASE: &str = "mixed-port: 7890\nmode: rule\nproxy-groups:\n  - {name: G, type: select, proxies: [DIRECT]}\nrules:\n  - MATCH,DIRECT\n";

    fn yaml_map(text: &str) -> Mapping {
        match serde_yaml_ng::from_str::<Yaml>(text).unwrap() {
            Yaml::Mapping(m) => m,
            other => panic!("expected mapping, got {other:?}"),
        }
    }

    #[test]
    fn dns_fallback_used_when_link_dns_unavailable() {
        // Kotlin returns an empty list when ConnectivityManager has no link DNS; the Rust
        // renderer must supply the PLAN §4.2 fallback.
        let out = render_runtime_yaml(BASE, &[], None).unwrap();
        let root = yaml_map(&out);
        let dns = match root.get(Yaml::String("dns".into())) {
            Some(Yaml::Mapping(m)) => m.clone(),
            other => panic!("dns section missing: {other:?}"),
        };
        let expected = Yaml::Sequence(
            ANDROID_DNS_FALLBACK
                .iter()
                .map(|s| Yaml::String((*s).to_string()))
                .collect(),
        );
        assert_eq!(
            dns.get(Yaml::String("default-nameserver".into())),
            Some(&expected)
        );
        assert_eq!(
            dns.get(Yaml::String("proxy-server-nameserver".into())),
            Some(&expected)
        );
        assert_eq!(
            dns.get(Yaml::String("enable".into())),
            Some(&Yaml::Bool(true))
        );
        // Everything else survives untouched.
        assert_eq!(
            root.get(Yaml::String("mode".into())),
            Some(&Yaml::String("rule".into()))
        );
    }

    #[test]
    fn link_dns_preferred_over_fallback() {
        let servers = vec!["192.168.1.1".to_string(), "2001:db8::53".to_string()];
        let out = render_runtime_yaml(BASE, &servers, None).unwrap();
        let root = yaml_map(&out);
        let dns = match root.get(Yaml::String("dns".into())) {
            Some(Yaml::Mapping(m)) => m.clone(),
            other => panic!("dns section missing: {other:?}"),
        };
        let expected = Yaml::Sequence(vec![
            Yaml::String("192.168.1.1".into()),
            Yaml::String("2001:db8::53".into()),
        ]);
        assert_eq!(
            dns.get(Yaml::String("default-nameserver".into())),
            Some(&expected)
        );
        assert_eq!(
            dns.get(Yaml::String("proxy-server-nameserver".into())),
            Some(&expected)
        );
    }

    #[test]
    fn invalid_dns_entries_dropped_then_fallback() {
        let servers = vec!["not-an-ip".to_string(), "".to_string()];
        let out = render_runtime_yaml(BASE, &servers, None).unwrap();
        assert!(out.contains("223.5.5.5"));
        assert!(out.contains("119.29.29.29"));
        assert!(!out.contains("not-an-ip"));
    }

    #[test]
    fn tun_flags_forced_for_vpn_service() {
        let base = "tun:\n  enable: true\n  auto-route: true\n  auto-detect-interface: true\n  auto-redirect: true\ndns:\n  enable: false\n";
        let out = render_runtime_yaml(base, &[], None).unwrap();
        let root = yaml_map(&out);
        let tun = match root.get(Yaml::String("tun".into())) {
            Some(Yaml::Mapping(m)) => m.clone(),
            other => panic!("tun section missing: {other:?}"),
        };
        assert_eq!(
            tun.get(Yaml::String("enable".into())),
            Some(&Yaml::Bool(true))
        );
        assert_eq!(
            tun.get(Yaml::String("auto-route".into())),
            Some(&Yaml::Bool(false))
        );
        assert_eq!(
            tun.get(Yaml::String("auto-detect-interface".into())),
            Some(&Yaml::Bool(false))
        );
        assert_eq!(
            tun.get(Yaml::String("auto-redirect".into())),
            Some(&Yaml::Bool(false))
        );
        assert!(tun.get(Yaml::String("file-descriptor".into())).is_none());
        assert_eq!(
            root.get(Yaml::String("allow-lan".into())),
            Some(&Yaml::Bool(false))
        );
    }

    #[test]
    fn tun_file_descriptor_passthrough() {
        let out = render_runtime_yaml(BASE, &[], Some(42)).unwrap();
        let root = yaml_map(&out);
        let tun = match root.get(Yaml::String("tun".into())) {
            Some(Yaml::Mapping(m)) => m.clone(),
            other => panic!("tun section missing: {other:?}"),
        };
        assert_eq!(
            tun.get(Yaml::String("file-descriptor".into())),
            Some(&Yaml::Number(42.into()))
        );
        // Negative descriptors are never serialized.
        let out2 = render_runtime_yaml(BASE, &[], Some(-1)).unwrap();
        assert!(!out2.contains("file-descriptor"));
    }

    #[test]
    fn invalid_base_yaml_rejected() {
        assert!(render_runtime_yaml("rules: [", &[], None).is_none());
        assert!(render_runtime_yaml("- just\n- a list\n", &[], None).is_none());
    }

    #[test]
    fn mem_limit_convention_matches_android_core() {
        // 0 = unlimited (Go side: debug.SetMemoryLimit(MaxInt64)).
        assert_eq!(normalize_android_mem_limit_mb(0), None);
        // negative = 36 MiB default.
        assert_eq!(
            normalize_android_mem_limit_mb(-1),
            Some(ANDROID_DEFAULT_MEM_LIMIT_MB)
        );
        assert_eq!(normalize_android_mem_limit_mb(-500), Some(36));
        // positive passes through.
        assert_eq!(normalize_android_mem_limit_mb(64), Some(64));
    }
}
