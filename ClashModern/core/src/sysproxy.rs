//! System proxy integration: WinINet registry (Windows) / gsettings (Linux),
//! the `proxy-before.json` backup protocol, and the local PAC server.

use serde_json::{json, Value as Json};
use std::io::{Read, Write};
use std::net::TcpListener;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

pub struct PacServer {
    pub address: String,
    stop: Arc<AtomicBool>,
    content: Arc<Mutex<String>>,
}

impl PacServer {
    pub fn ensure(
        existing: &mut Option<PacServer>,
        source: &str,
        port: u16,
    ) -> Result<String, String> {
        if !source.contains("FindProxyForURL") {
            return Err("PAC must define FindProxyForURL".into());
        }
        let source = source.replace("%mixed-port%", &port.to_string());
        if let Some(p) = existing {
            *p.content.lock().unwrap() = source;
            return Ok(p.address.clone());
        }
        let listener = TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
        listener.set_nonblocking(true).map_err(|e| e.to_string())?;
        let address = format!("http://{}/proxy.pac", listener.local_addr().unwrap());
        let stop = Arc::new(AtomicBool::new(false));
        let content = Arc::new(Mutex::new(source));
        let stop2 = Arc::clone(&stop);
        let content2 = Arc::clone(&content);
        std::thread::spawn(move || loop {
            if stop2.load(Ordering::Relaxed) {
                return;
            }
            match listener.accept() {
                Ok((mut stream, _)) => {
                    use std::io::BufRead;
                    let timeout = Some(std::time::Duration::from_secs(3));
                    let mut req = String::new();
                    if stream.set_nonblocking(false).is_err()
                        || stream.set_read_timeout(timeout).is_err()
                        || stream.set_write_timeout(timeout).is_err()
                        || std::io::BufReader::new((&stream).take(2048))
                            .read_line(&mut req)
                            .is_err()
                    {
                        continue;
                    }
                    let ok =
                        req.starts_with("GET /proxy.pac ") || req.starts_with("GET /proxy.pac?");
                    let body = if ok {
                        let content = content2.lock().unwrap().clone();
                        format!(
                                "HTTP/1.1 200 OK\r\nContent-Type: application/x-ns-proxy-autoconfig\r\nCache-Control: no-store\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{content}",
                                content.len()
                            )
                    } else {
                        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                            .into()
                    };
                    let _ = stream.write_all(body.as_bytes());
                }
                Err(ref e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                    std::thread::sleep(std::time::Duration::from_millis(120));
                }
                Err(_) => return,
            }
        });
        *existing = Some(PacServer {
            address: address.clone(),
            stop,
            content,
        });
        Ok(address)
    }
}

impl Drop for PacServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

pub fn backup_path(home: &Path) -> PathBuf {
    home.join("proxy-before.json")
}

pub fn save_backup(path: &Path, val: &Json) -> Result<(), String> {
    let bytes = serde_json::to_vec(val).map_err(|e| e.to_string())?;
    crate::util::atomic_file(path, &bytes).map_err(|e| e.to_string())
}

// ---------------------------------------------------------------- platform proxy

#[cfg(target_os = "linux")]
pub mod platform {
    use super::*;
    use std::process::Command;

    const KEYS: [(&str, &str); 5] = [
        ("org.gnome.system.proxy", "mode"),
        ("org.gnome.system.proxy.http", "host"),
        ("org.gnome.system.proxy.http", "port"),
        ("org.gnome.system.proxy.https", "host"),
        ("org.gnome.system.proxy.https", "port"),
    ];

    fn gsettings(args: &[&str]) -> Result<String, String> {
        let out = Command::new("gsettings")
            .args(args)
            .output()
            .map_err(|e| format!("gsettings: {e}"))?;
        if !out.status.success() {
            return Err(format!(
                "gsettings: {}",
                String::from_utf8_lossy(&out.stderr).trim()
            ));
        }
        Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
    }

    pub fn snapshot() -> Result<Json, String> {
        let mut vals = Vec::new();
        for (schema, key) in KEYS {
            vals.push(Json::String(gsettings(&["get", schema, key])?));
        }
        Ok(Json::Array(vals))
    }

    pub fn restore(v: &Json) -> Result<(), String> {
        let arr = v.as_array().ok_or("invalid stored proxy value")?;
        for i in [1, 2, 3, 4, 0] {
            let (schema, key) = KEYS[i];
            let val = arr
                .get(i)
                .and_then(|x| x.as_str())
                .ok_or("invalid stored proxy value")?;
            gsettings(&["set", schema, key, val])?;
        }
        Ok(())
    }

    pub fn target(port: u16) -> Json {
        json!([
            "'manual'",
            "'127.0.0.1'",
            port.to_string(),
            "'127.0.0.1'",
            port.to_string()
        ])
    }

    pub fn autostart(on: bool, app: &str) -> Result<(), String> {
        let base = std::env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(std::env::var_os("HOME").unwrap_or_default()).join(".config")
            });
        let path = base.join("autostart/clashmodern.desktop");
        if on {
            if app.chars().any(|c| matches!(c, '\r' | '\n' | '\0')) {
                return Err("invalid autostart executable path".into());
            }
            std::fs::create_dir_all(path.parent().unwrap()).map_err(|e| e.to_string())?;
            let quoted = app
                .replace('\\', "\\\\")
                .replace('"', "\\\"")
                .replace('$', "\\$")
                .replace('`', "\\`")
                .replace('%', "%%");
            std::fs::write(
                &path,
                format!("[Desktop Entry]\nType=Application\nName=modern\nExec=\"{quoted}\"\n"),
            )
            .map_err(|e| e.to_string())?;
        } else if path.exists() {
            std::fs::remove_file(&path).map_err(|e| e.to_string())?;
        }
        Ok(())
    }
}

// Android apps have no system-wide proxy or autostart API; the Flutter UI hides
// these toggles on Android, so every operation is a harmless no-op. `snapshot()`
// returns `null` (never equal to the empty `target()`), keeping `proxy_status`
// false and the proxy-before.json backup protocol inert.
#[cfg(target_os = "android")]
pub mod platform {
    use super::*;

    pub fn snapshot() -> Result<Json, String> {
        Ok(Json::Null)
    }

    pub fn restore(_v: &Json) -> Result<(), String> {
        Ok(())
    }

    pub fn target(_port: u16) -> Json {
        json!([])
    }

    pub fn autostart(_on: bool, _app: &str) -> Result<(), String> {
        Ok(())
    }
}

#[cfg(windows)]
pub mod platform {
    use super::*;
    use windows_sys::Win32::Networking::WinInet::{
        InternetSetOptionW, INTERNET_OPTION_REFRESH, INTERNET_OPTION_SETTINGS_CHANGED,
    };
    use winreg::enums::*;
    use winreg::RegKey;

    fn keys() -> Result<RegKey, String> {
        RegKey::predef(HKEY_CURRENT_USER)
            .open_subkey_with_flags(
                r"Software\Microsoft\Windows\CurrentVersion\Internet Settings",
                KEY_READ | KEY_WRITE,
            )
            .map_err(|e| e.to_string())
    }

    pub fn snapshot() -> Result<Json, String> {
        let k = keys()?;
        Ok(json!([
            k.get_value::<u32, _>("ProxyEnable").ok(),
            k.get_value::<String, _>("ProxyServer").ok(),
            k.get_value::<String, _>("ProxyOverride").ok(),
            k.get_value::<String, _>("AutoConfigURL").ok(),
        ]))
    }

    pub fn restore(v: &Json) -> Result<(), String> {
        let k = keys()?;
        for (index, key) in [
            (1usize, "ProxyServer"),
            (2, "ProxyOverride"),
            (3, "AutoConfigURL"),
        ] {
            if let Some(value) = v.get(index) {
                if let Some(s) = value.as_str() {
                    k.set_value(key, &s).map_err(|e| e.to_string())?;
                } else if let Err(e) = k.delete_value(key) {
                    if e.kind() != std::io::ErrorKind::NotFound {
                        return Err(e.to_string());
                    }
                }
            }
        }
        if let Some(n) = v[0].as_u64() {
            k.set_value("ProxyEnable", &(n as u32))
                .map_err(|e| e.to_string())?;
        } else {
            let _ = k.delete_value("ProxyEnable");
        }
        unsafe {
            for opt in [INTERNET_OPTION_SETTINGS_CHANGED, INTERNET_OPTION_REFRESH] {
                if InternetSetOptionW(std::ptr::null(), opt, std::ptr::null_mut(), 0) == 0 {
                    return Err(std::io::Error::last_os_error().to_string());
                }
            }
        }
        Ok(())
    }

    pub fn target(port: u16) -> Json {
        json!([1, format!("127.0.0.1:{port}"), null, null])
    }

    pub fn autostart(on: bool, app: &str) -> Result<(), String> {
        let (k, _) = RegKey::predef(HKEY_CURRENT_USER)
            .create_subkey(r"Software\Microsoft\Windows\CurrentVersion\Run")
            .map_err(|e| e.to_string())?;
        if on {
            if app.chars().any(|c| matches!(c, '\r' | '\n' | '\0' | '"')) {
                return Err("invalid autostart executable path".into());
            }
            k.set_value("ClashModern", &format!("\"{app}\""))
                .map_err(|e| e.to_string())?;
        } else if let Err(e) = k.delete_value("ClashModern") {
            if e.kind() != std::io::ErrorKind::NotFound {
                return Err(e.to_string());
            }
        }
        Ok(())
    }
}

fn matches_target(now: &Json, target: &Json) -> bool {
    match (now.as_array(), target.as_array()) {
        (Some(actual), Some(old)) => {
            !old.is_empty()
                && (actual == old
                    || (old.len() == 3
                        && actual.len() == 4
                        && actual[3].is_null()
                        && actual.starts_with(old)))
        }
        _ => false,
    }
}

#[cfg_attr(windows, allow(dead_code))]
#[cfg(test)]
fn parse_endpoint(arg: &str) -> Result<u16, String> {
    let (host, port) = arg.rsplit_once(':').ok_or("invalid endpoint")?;
    let n: u16 = port.parse().map_err(|_| "invalid endpoint")?;
    if host != "127.0.0.1" || n == 0 {
        return Err("expected a loopback proxy endpoint".into());
    }
    Ok(n)
}

/// Parse the Windows PAC/manual target JSON (Go `wanted`).
pub fn wanted(arg: &str, port: u16) -> Result<Json, String> {
    #[cfg(windows)]
    if arg.starts_with('[') {
        let v: Json = serde_json::from_str(arg).map_err(|e| e.to_string())?;
        if v.as_array().map(|a| a.len()) != Some(4) || !matches!(v[0].as_u64(), Some(0 | 1)) {
            return Err("invalid system proxy target".into());
        }
        return Ok(v);
    }
    let _ = arg;
    Ok(platform::target(port))
}

/// Apply a proxy target and persist the previous state (Go `proxy-on`).
pub fn proxy_on(home: &Path, target: &Json) -> Result<(), String> {
    change_proxy(
        &backup_path(home),
        &platform::snapshot()?,
        target,
        platform::restore,
    )
}

// A failed change must leave the old target and its backup in sync. Otherwise
// a later proxy-off would forget what to restore.
fn change_proxy(
    path: &Path,
    now: &Json,
    target: &Json,
    mut apply: impl FnMut(&Json) -> Result<(), String>,
) -> Result<(), String> {
    let stored: Option<Json> = match std::fs::read(path) {
        Ok(bytes) => Some(serde_json::from_slice(&bytes).map_err(|e| e.to_string())?),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.to_string()),
    };
    let previous = match &stored {
        Some(data) if matches_target(now, &data["target"]) => previous_proxy(data)?,
        _ => now,
    };
    save_backup(path, &json!({"previous": previous, "target": target}))?;
    if let Err(err) = apply(target) {
        apply(now)?;
        if let Some(data) = stored {
            save_backup(path, &data)?;
        } else {
            std::fs::remove_file(path).map_err(|e| e.to_string())?;
        }
        return Err(err);
    }
    Ok(())
}

fn previous_proxy(data: &Json) -> Result<&Json, String> {
    match (data["previous"].as_array(), data["target"].as_array()) {
        (Some(prev), Some(target)) if prev.len() == target.len() => Ok(&data["previous"]),
        _ => Err("invalid system proxy backup".into()),
    }
}

/// Restore the pre-proxy state and remove the backup (Go `proxy-off`).
pub fn proxy_off(home: &Path) -> Result<(), String> {
    let path = backup_path(home);
    if path.exists() {
        let data: Json = serde_json::from_slice(&std::fs::read(&path).map_err(|e| e.to_string())?)
            .map_err(|e| e.to_string())?;
        if matches_target(&platform::snapshot()?, &data["target"]) {
            platform::restore(previous_proxy(&data)?)?;
        }
        std::fs::remove_file(&path).map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// True when the current system proxy state still matches our stored target.
pub fn proxy_owned(home: &Path) -> Result<bool, String> {
    let path = backup_path(home);
    if path.exists() {
        let data: Json = serde_json::from_slice(&std::fs::read(&path).map_err(|e| e.to_string())?)
            .map_err(|e| e.to_string())?;
        Ok(matches_target(&platform::snapshot()?, &data["target"]))
    } else {
        Ok(false)
    }
}

/// Direct comparison of the current state against the would-be target.
pub fn proxy_status(port: u16) -> Result<bool, String> {
    Ok(platform::snapshot()? == platform::target(port))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn failed_proxy_change_preserves_original_settings() {
        let root = std::env::temp_dir().join(format!(
            "proxy-test-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&root).unwrap();
        let path = root.join("proxy-before.json");
        let original = json!([0, null, null, "user.pac"]);
        let first = json!([1, "127.0.0.1:8123", null, null]);
        let next = json!([1, "127.0.0.1:8124", null, null]);
        let mut current = original.clone();
        change_proxy(&path, &original, &first, |value| {
            current = value.clone();
            Ok(())
        })
        .unwrap();
        let before = std::fs::read(&path).unwrap();
        let result = change_proxy(&path, &first, &next, |value| {
            current = value.clone();
            if value == &next {
                Err("mock apply failed".into())
            } else {
                Ok(())
            }
        });
        assert!(result.is_err());
        assert_eq!(current, first);
        assert_eq!(std::fs::read(&path).unwrap(), before);
        change_proxy(&path, &first, &next, |_| Ok(())).unwrap();
        let updated: Json = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(updated["previous"], original);
        assert_eq!(updated["target"], next);
        assert!(!matches_target(&first, &json!([1])));
        assert!(previous_proxy(&json!({"previous":[],"target":[1,"host",null,null]})).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn pac_requires_findproxy() {
        let mut server = None;
        assert!(PacServer::ensure(&mut server, "nope", 7890).is_err());
        let url = PacServer::ensure(
            &mut server,
            "function FindProxyForURL(url, host) { return \"DIRECT\"; }",
            7890,
        )
        .unwrap();
        // Fetch the PAC via plain HTTP and confirm content + content type.
        let (ctype, body) = std::thread::spawn(move || {
            let mut last_err = String::new();
            for _ in 0..50 {
                match ureq::get(&url).call() {
                    Ok(resp) => {
                        let ctype = resp.header("Content-Type").unwrap_or("").to_string();
                        let mut out = Vec::new();
                        std::io::Read::read_to_end(&mut resp.into_reader(), &mut out).unwrap();
                        return Ok((ctype, String::from_utf8(out).unwrap()));
                    }
                    Err(e) => {
                        last_err = e.to_string();
                        std::thread::sleep(std::time::Duration::from_millis(100));
                    }
                }
            }
            Err(last_err)
        })
        .join()
        .unwrap()
        .unwrap();
        assert!(body.contains("FindProxyForURL"), "{body}");
        assert_eq!(ctype, "application/x-ns-proxy-autoconfig");
    }

    #[test]
    fn pac_update_keeps_address() {
        let mut server = None;
        let source =
            r#"function FindProxyForURL(url, host) { return "PROXY 127.0.0.1:%mixed-port%"; }"#;
        let addr = PacServer::ensure(&mut server, source, 7890).unwrap();
        let updated = PacServer::ensure(&mut server, source, 7891).unwrap();
        assert_eq!(updated, addr);
        for _ in 0..2 {
            let body = ureq::get(&addr)
                .timeout(std::time::Duration::from_secs(2))
                .call()
                .unwrap()
                .into_string()
                .unwrap();
            assert!(body.contains("127.0.0.1:7891"), "{body}");
        }
    }

    #[test]
    fn endpoint_validation() {
        assert_eq!(parse_endpoint("127.0.0.1:7890").unwrap(), 7890);
        assert!(parse_endpoint("0.0.0.0:7890").is_err());
        assert!(parse_endpoint("127.0.0.1:0").is_err());
        assert!(parse_endpoint("127.0.0.1:65536").is_err());
    }

    #[test]
    fn wanted_target_parsing() {
        let t = wanted("", 7890).unwrap();
        assert_eq!(t, platform::target(7890));
        if cfg!(windows) {
            assert_eq!(t[0], json!(1));
            assert_eq!(t[1], json!("127.0.0.1:7890"));
            let bad = wanted("[1,2,3]", 7890);
            assert!(bad.is_err());
        }
    }

    #[test]
    fn backup_roundtrip() {
        let dir = std::env::temp_dir().join(format!(
            "cfm-sysproxy-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = backup_path(&dir);
        save_backup(
            &path,
            &json!({"previous": [0, null, null, null], "target": [1, "127.0.0.1:1", null, null]}),
        )
        .unwrap();
        let data: Json = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert!(matches_target(
            &json!([1, "127.0.0.1:1", null, null]),
            &data["target"]
        ));
        assert!(!matches_target(
            &json!([0, "x", null, null]),
            &data["target"]
        ));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
