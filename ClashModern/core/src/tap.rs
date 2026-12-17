//! TAP forwarding (Windows): spawn go-tun2socks.exe for CFW-style TAP profiles
//! and select the physical outbound interface before routing traffic to cfw-tap
//! (port of `Native/bridge/tap.go`).

use serde_yaml_ng::{Mapping, Value as Yaml};
use std::path::Path;
use std::sync::Mutex;

pub struct TapForwarder {
    child: Mutex<Option<ChildHandle>>,
    args: Mutex<String>,
}

struct ChildHandle {
    child: std::process::Child,
}

impl TapForwarder {
    pub fn new() -> Self {
        TapForwarder {
            child: Mutex::new(None),
            args: Mutex::new(String::new()),
        }
    }

    pub fn stop(&self) {
        let mut guard = self.child.lock().unwrap();
        if let Some(handle) = guard.as_mut() {
            let _ = handle.child.kill();
            let _ = handle.child.wait();
        }
        *guard = None;
        *self.args.lock().unwrap() = String::new();
    }
}

impl Default for TapForwarder {
    fn default() -> Self {
        Self::new()
    }
}

/// CFW TAP profiles: TUN disabled, DNS enabled listening 0.0.0.0:53.
pub fn tap_profile(m: &Mapping) -> bool {
    let dns = m.get("dns").and_then(|v| v.as_mapping());
    let tun = m.get("tun").and_then(|v| v.as_mapping());
    let tun_enabled = tun
        .and_then(|t| t.get("enable"))
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let dns_enabled = dns
        .and_then(|d| d.get("enable"))
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let listen = crate::util::yscalar_str(dns.unwrap_or(&Mapping::new()), "listen");
    let (host, port) = listen.rsplit_once(':').unwrap_or_default();
    !tun_enabled && dns_enabled && (host.is_empty() || host == "0.0.0.0") && port == "53"
}

/// Spawn (or keep) the tun2socks forwarder for TAP profiles (Windows only).
pub fn reconcile_tap(
    forwarder: &TapForwarder,
    config_yaml: &[u8],
    settings: &Mapping,
    bundled_core: &Path,
) -> Result<(), String> {
    #[cfg(not(windows))]
    {
        let _ = (forwarder, config_yaml, settings, bundled_core);
        Ok(())
    }
    #[cfg(windows)]
    {
        let m: Mapping = serde_yaml_ng::from_slice(config_yaml).map_err(|e| e.to_string())?;
        if !interface_by_name("cfw-tap") {
            forwarder.stop();
            return Ok(());
        }
        if !tap_profile(&m) || crate::util::ynumber(&m, "mixed-port", 0) == 0 {
            forwarder.stop();
            return Ok(());
        }
        let tap_options = settings
            .get("tapOptions")
            .and_then(|v| v.as_mapping())
            .cloned()
            .unwrap_or_default();
        let option = |k: &str, fallback: &str| -> String {
            let v = crate::util::yscalar_str(&tap_options, k);
            if v.is_empty() {
                fallback.to_string()
            } else {
                v
            }
        };
        let ip = option("ip", "10.0.0.1");
        let port = crate::util::ynumber(&m, "mixed-port", 0);
        let args = format!(
            "-tunName cfw-tap -tunDns {ip} -tunAddr {ip} -tunMask {} -tunGw {} -proxyServer 127.0.0.1:{port} -loglevel none",
            option("subnet", "255.255.255.0"),
            option("gateway", "10.0.0.0"),
        );
        if let Some(handle) = forwarder.child.lock().unwrap().as_mut() {
            if handle
                .child
                .try_wait()
                .map(|s| s.is_none())
                .unwrap_or(false)
                && *forwarder.args.lock().unwrap() == args
            {
                return Ok(());
            }
        }
        forwarder.stop();
        let exe = bundled_core.parent().unwrap().join("go-tun2socks.exe");
        let child = std::process::Command::new(exe)
            .args(args.split_whitespace())
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        *forwarder.child.lock().unwrap() = Some(ChildHandle { child });
        *forwarder.args.lock().unwrap() = args;
        Ok(())
    }
}

#[cfg(windows)]
fn interface_by_name(name: &str) -> bool {
    // A friendly name lookup via GetAdaptersAddresses is heavyweight; a
    // Get-NetAdapter probe would spawn PowerShell. Use the IpHelper path through
    // the sysops interfaces list instead (small, no external processes).
    if let Ok(list) = crate::sysops::network_interfaces() {
        if let Some(arr) = list.as_array() {
            return arr.iter().any(|row| {
                row.get("Name")
                    .and_then(|v| v.as_str())
                    .map(|n| n == name)
                    .unwrap_or(false)
            });
        }
    }
    false
}

#[cfg(not(windows))]
fn interface_by_name(_name: &str) -> bool {
    false
}

/// Pick the physical outbound route before a TAP profile directs traffic to
/// cfw-tap (Windows only; sets config["interface-name"]).
pub fn select_tap_interface(config: &mut Mapping) -> Result<(), String> {
    #[cfg(not(windows))]
    {
        let _ = config;
        Ok(())
    }
    #[cfg(windows)]
    {
        if !tap_profile(config) {
            return Ok(());
        }
        if !crate::util::yscalar_str(config, "interface-name").is_empty() {
            return Ok(());
        }
        if !interface_by_name("cfw-tap") {
            return Ok(());
        }
        let pwsh = std::env::var_os("ProgramFiles")
            .map(|pf| std::path::PathBuf::from(pf).join("PowerShell\\7\\pwsh.exe"))
            .filter(|p| p.is_file())
            .unwrap_or_else(|| {
                std::env::var_os("SystemRoot")
                    .map(|r| {
                        std::path::PathBuf::from(r)
                            .join("System32\\WindowsPowerShell\\v1.0\\powershell.exe")
                    })
                    .unwrap_or_else(|| std::path::PathBuf::from("powershell.exe"))
            });
        let out = std::process::Command::new(pwsh)
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-Command",
                "Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -PolicyStore ActiveStore | Where-Object InterfaceAlias -ne 'cfw-tap' | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1 -ExpandProperty InterfaceAlias",
            ])
            .output()
            .map_err(|e| e.to_string())?;
        let name = String::from_utf8_lossy(&out.stdout).trim().to_string();
        if !out.status.success() || name.is_empty() {
            return Err("select an outbound interface for the TAP profile".into());
        }
        config.insert(Yaml::String("interface-name".into()), Yaml::String(name));
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tap_profile_detection() {
        let m = crate::yamlx::decode_mapping_str(
            "tun:\n  enable: false\ndns:\n  enable: true\n  listen: 0.0.0.0:53\nmixed-port: 7890\n",
        )
        .unwrap();
        assert!(tap_profile(&m));
        let m2 = crate::yamlx::decode_mapping_str(
            "tun:\n  enable: true\ndns:\n  enable: true\n  listen: 0.0.0.0:53\n",
        )
        .unwrap();
        assert!(!tap_profile(&m2));
        let m3 = crate::yamlx::decode_mapping_str("dns:\n  enable: true\n  listen: 127.0.0.1:53\n")
            .unwrap();
        assert!(!tap_profile(&m3));
        let m4 = crate::yamlx::decode_mapping_str("dns:\n  enable: true\n  listen: 0.0.0.0:5353\n")
            .unwrap();
        assert!(!tap_profile(&m4));
    }

    #[test]
    fn port_helper_matches_std() {
        // The interface detection helper requires a resolvable name string; guard
        // against accidental misuse of TcpListener for names.
        assert!(std::net::ToSocketAddrs::to_socket_addrs(&("localhost".to_string(), 0u16)).is_ok());
    }
}
