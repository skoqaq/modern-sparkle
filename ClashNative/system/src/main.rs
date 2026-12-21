mod service;
use serde_json::{json, Value};
use std::{
    env, fs,
    path::{Path, PathBuf},
    process::Command,
};
type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
#[cfg(not(windows))]
fn command(exe: &str, args: &[&str]) -> Result<String> {
    let out = Command::new(exe).args(args).output()?;
    if !out.status.success() {
        return Err(format!("{}: {}", exe, String::from_utf8_lossy(&out.stderr).trim()).into());
    }
    Ok(String::from_utf8(out.stdout)?.trim().to_owned())
}
fn endpoint(arg: &str) -> Result<u16> {
    let (host, port) = arg.rsplit_once(':').ok_or("invalid endpoint")?;
    let n: u16 = port.parse()?;
    if host != "127.0.0.1" || n == 0 {
        return Err("expected a loopback proxy endpoint".into());
    };
    Ok(n)
}
fn backup() -> Result<PathBuf> {
    let root = env::var_os("CFW_NATIVE_HOME").ok_or("CFW_NATIVE_HOME is required")?;
    Ok(PathBuf::from(root).join("proxy-before.json"))
}
fn save_backup(path: &Path, val: &Value) -> Result<()> {
    use std::io::Write;
    let tmp = path.with_extension("tmp");
    let mut file = fs::File::create(&tmp)?;
    file.write_all(serde_json::to_string(val)?.as_bytes())?;
    file.sync_all()?;
    fs::rename(tmp, path)?;
    Ok(())
}
#[cfg(target_os = "linux")]
mod platform {
    use super::*;
    const KEYS: [(&str, &str); 5] = [
        ("org.gnome.system.proxy", "mode"),
        ("org.gnome.system.proxy.http", "host"),
        ("org.gnome.system.proxy.http", "port"),
        ("org.gnome.system.proxy.https", "host"),
        ("org.gnome.system.proxy.https", "port"),
    ];
    fn get(schema: &str, key: &str) -> Result<String> {
        command("gsettings", &["get", schema, key])
    }
    fn set(schema: &str, key: &str, val: &str) -> Result<()> {
        command("gsettings", &["set", schema, key, val])?;
        Ok(())
    }
    pub fn snapshot() -> Result<Value> {
        let mut vals = Vec::new();
        for (schema, key) in KEYS {
            vals.push(get(schema, key)?)
        }
        Ok(json!(vals))
    }
    pub fn restore(v: &Value) -> Result<()> {
        for i in [1, 2, 3, 4, 0] {
            set(
                KEYS[i].0,
                KEYS[i].1,
                v[i].as_str().ok_or("invalid stored proxy value")?,
            )?
        }
        Ok(())
    }
    pub fn target(port: u16) -> Value {
        json!([
            "'manual'",
            "'127.0.0.1'",
            port.to_string(),
            "'127.0.0.1'",
            port.to_string()
        ])
    }
    pub fn notify(title: &str, body: &str) -> Result<()> {
        command(
            "notify-send",
            &["--app-name=Clash for Windows", "--", title, body],
        )?;
        Ok(())
    }
    pub fn open_url(url: &str) -> Result<()> {
        validate_http_url(url)?;
        open(url)
    }
    pub fn open(path: &str) -> Result<()> {
        Command::new("xdg-open")
            .arg(path)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()?;
        Ok(())
    }
    pub fn autostart(on: bool, app: &str) -> Result<()> {
        let base = env::var_os("XDG_CONFIG_HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                PathBuf::from(env::var_os("HOME").unwrap_or_default()).join(".config")
            });
        let path = base.join("autostart/cfw-native.desktop");
        if on {
            if app.chars().any(|c| matches!(c, '\r' | '\n' | '\0')) {
                return Err("invalid autostart executable path".into());
            }
            fs::create_dir_all(path.parent().unwrap())?;
            let quoted = app
                .replace('\\', "\\\\")
                .replace('"', "\\\"")
                .replace('$', "\\$")
                .replace('`', "\\`")
                .replace('%', "%%");
            fs::write(path,format!("[Desktop Entry]\nType=Application\nName=Clash for Windows Native\nExec=\"{}\"\n",quoted))?
        } else if path.exists() {
            fs::remove_file(path)?
        };
        Ok(())
    }
}
#[cfg(windows)]
mod platform {
    use super::*;
    use std::io;
    use windows_sys::Win32::Networking::WinInet::{
        InternetSetOptionW, INTERNET_OPTION_REFRESH, INTERNET_OPTION_SETTINGS_CHANGED,
    };
    use winreg::{enums::*, RegKey};
    fn keys() -> Result<RegKey> {
        Ok(RegKey::predef(HKEY_CURRENT_USER).open_subkey_with_flags(
            r"Software\Microsoft\Windows\CurrentVersion\Internet Settings",
            KEY_READ | KEY_WRITE,
        )?)
    }
    pub fn snapshot() -> Result<Value> {
        let k = keys()?;
        Ok(json!([
            k.get_value::<u32, _>("ProxyEnable").ok(),
            k.get_value::<String, _>("ProxyServer").ok(),
            k.get_value::<String, _>("ProxyOverride").ok(),
            k.get_value::<String, _>("AutoConfigURL").ok()
        ]))
    }
    pub fn target(port: u16) -> Value {
        json!([1, format!("127.0.0.1:{}", port), null, null])
    }
    pub fn restore(v: &Value) -> Result<()> {
        let k = keys()?;
        for (index, key) in [
            (1, "ProxyServer"),
            (2, "ProxyOverride"),
            (3, "AutoConfigURL"),
        ] {
            if let Some(value) = v.get(index) {
                if let Some(s) = value.as_str() {
                    k.set_value(key, &s)?;
                } else if let Err(e) = k.delete_value(key) {
                    if e.kind() != io::ErrorKind::NotFound {
                        return Err(e.into());
                    }
                }
            }
        }
        if let Some(n) = v[0].as_u64() {
            k.set_value("ProxyEnable", &(n as u32))?
        } else {
            let _ = k.delete_value("ProxyEnable");
        }
        unsafe {
            for opt in [INTERNET_OPTION_SETTINGS_CHANGED, INTERNET_OPTION_REFRESH] {
                if InternetSetOptionW(std::ptr::null(), opt, std::ptr::null_mut(), 0) == 0 {
                    return Err(io::Error::last_os_error().into());
                }
            }
        };
        Ok(())
    }
    pub fn notify(title: &str, body: &str) -> Result<()> {
        use windows_sys::Win32::UI::Shell::{
            Shell_NotifyIconW, NIF_ICON, NIF_INFO, NIF_TIP, NIIF_INFO, NIM_ADD, NIM_DELETE,
            NIM_MODIFY, NOTIFYICONDATAW,
        };
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DestroyWindow, LoadIconW, HWND_MESSAGE, IDI_APPLICATION,
        };
        fn copy_wide(text: &str, dst: &mut [u16]) {
            let limit = dst.len() - 1;
            for (slot, unit) in dst[..limit].iter_mut().zip(text.encode_utf16()) {
                *slot = unit
            }
        }
        unsafe {
            let class: Vec<u16> = "STATIC\0".encode_utf16().collect();
            let hwnd = CreateWindowExW(
                0,
                class.as_ptr(),
                std::ptr::null(),
                0,
                0,
                0,
                0,
                0,
                HWND_MESSAGE,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                std::ptr::null(),
            );
            if hwnd.is_null() {
                return Err(io::Error::last_os_error().into());
            }
            let mut note: NOTIFYICONDATAW = std::mem::zeroed();
            note.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
            note.hWnd = hwnd;
            note.uID = 1;
            note.uFlags = NIF_ICON | NIF_TIP;
            note.hIcon = LoadIconW(std::ptr::null_mut(), IDI_APPLICATION);
            copy_wide("Clash for Windows", &mut note.szTip);
            if Shell_NotifyIconW(NIM_ADD, &note) == 0 {
                DestroyWindow(hwnd);
                return Err(io::Error::last_os_error().into());
            }
            note.uFlags = NIF_INFO;
            note.dwInfoFlags = NIIF_INFO;
            copy_wide(title, &mut note.szInfoTitle);
            copy_wide(body, &mut note.szInfo);
            let shown = Shell_NotifyIconW(NIM_MODIFY, &note) != 0;
            std::thread::sleep(std::time::Duration::from_secs(7));
            Shell_NotifyIconW(NIM_DELETE, &note);
            DestroyWindow(hwnd);
            if !shown {
                return Err("notification was not accepted by the shell".into());
            }
        }
        Ok(())
    }
    pub fn open_url(url: &str) -> Result<()> {
        validate_http_url(url)?;
        use windows_sys::Win32::UI::Shell::ShellExecuteW;
        let target: Vec<u16> = url.encode_utf16().chain(Some(0)).collect();
        let result = unsafe {
            ShellExecuteW(
                std::ptr::null_mut(),
                std::ptr::null(),
                target.as_ptr(),
                std::ptr::null(),
                std::ptr::null(),
                1,
            )
        };
        if result as isize <= 32 {
            return Err(format!("Unable to open browser ({})", result as isize).into());
        }
        Ok(())
    }
    pub fn open(path: &str) -> Result<()> {
        Command::new("explorer.exe")
            .arg(path)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()?;
        Ok(())
    }
    pub fn autostart(on: bool, app: &str) -> Result<()> {
        let (k, _) = RegKey::predef(HKEY_CURRENT_USER)
            .create_subkey(r"Software\Microsoft\Windows\CurrentVersion\Run")?;
        if on {
            if app.chars().any(|c| matches!(c, '\r' | '\n' | '\0' | '"')) {
                return Err("invalid autostart executable path".into());
            }
            k.set_value("CFW Native", &format!("\"{}\"", app))?
        } else if let Err(e) = k.delete_value("CFW Native") {
            if e.kind() != io::ErrorKind::NotFound {
                return Err(e.into());
            }
        };
        Ok(())
    }
}
fn matches_target(now: &Value, target: &Value) -> bool {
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
fn wanted(arg: &str) -> Result<Value> {
    #[cfg(windows)]
    if arg.starts_with('[') {
        let v: Value = serde_json::from_str(arg)?;
        if v.as_array().map(Vec::len) != Some(4) || !matches!(v[0].as_u64(), Some(0 | 1)) {
            return Err("invalid system proxy target".into());
        }
        return Ok(v);
    }
    Ok(platform::target(endpoint(arg)?))
}
// A failed change must leave the old target and its backup in sync. Otherwise
// a later proxy-off would forget what to restore.
fn change_proxy(
    path: &Path,
    now: &Value,
    target: &Value,
    mut apply: impl FnMut(&Value) -> Result<()>,
) -> Result<()> {
    let stored: Option<Value> = match std::fs::read(path) {
        Ok(bytes) => Some(serde_json::from_slice(&bytes)?),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    let previous = match &stored {
        Some(data) if matches_target(now, &data["target"]) => {
            let mut prev = previous_proxy(data)?.clone();
            if let (Some(p), Some(t)) = (prev.as_array_mut(), target.as_array()) {
                if p.len() == 3 && t.len() == 4 {
                    p.push(Value::Null);
                }
            }
            prev
        }
        _ => now.clone(),
    };
    save_backup(path, &json!({"previous": previous, "target": target}))?;
    if let Err(err) = apply(target) {
        apply(now)?;
        if let Some(data) = stored {
            save_backup(path, &data)?;
        } else {
            std::fs::remove_file(path)?;
        }
        return Err(err);
    }
    Ok(())
}

fn previous_proxy(data: &Value) -> Result<&Value> {
    match (data["previous"].as_array(), data["target"].as_array()) {
        (Some(prev), Some(target)) if prev.len() == target.len() => Ok(&data["previous"]),
        _ => Err("invalid system proxy backup".into()),
    }
}

fn run() -> Result<()> {
    let args: Vec<String> = env::args().collect();
    let action = args.get(1).ok_or("missing action")?;
    let arg = args.get(2).map(String::as_str).unwrap_or("");
    match action.as_str() {
        a if a.starts_with("service-") => service::control(a, arg)?,
        "notify" => platform::notify(arg, args.get(3).map(String::as_str).unwrap_or(""))?,
        "reveal-file" => {
            let file = std::path::Path::new(arg);
            #[cfg(windows)]
            std::process::Command::new("explorer.exe")
                .arg(format!("/select,{}", file.display()))
                .spawn()?;
            #[cfg(target_os = "linux")]
            {
                let uri = std::process::Command::new("gio")
                    .args(["info", "-a", "standard::name", arg])
                    .output()?;
                let info = String::from_utf8_lossy(&uri.stdout);
                let selected = info
                    .lines()
                    .find_map(|v| v.strip_prefix("uri: "))
                    .and_then(|u| {
                        std::process::Command::new("gdbus")
                            .args([
                                "call",
                                "--session",
                                "--dest",
                                "org.freedesktop.FileManager1",
                                "--object-path",
                                "/org/freedesktop/FileManager1",
                                "--method",
                                "org.freedesktop.FileManager1.ShowItems",
                                &format!("[{}]", serde_json::to_string(u).ok()?),
                                "",
                            ])
                            .status()
                            .ok()
                    })
                    .is_some_and(|s| s.success());
                if !selected {
                    platform::open(
                        file.parent()
                            .ok_or("invalid file path")?
                            .to_str()
                            .ok_or("invalid path")?,
                    )?;
                }
            }
        }
        "open-folder" => platform::open(arg)?,
        "open-url" => platform::open_url(arg)?,
        "proxy-owned" => {
            let path = backup()?;
            let owned = if path.exists() {
                let data: Value = serde_json::from_slice(&fs::read(path)?)?;
                matches_target(&platform::snapshot()?, &data["target"])
            } else {
                false
            };
            println!("{owned}");
        }
        "proxy-status" => println!(
            "{}",
            platform::snapshot()? == platform::target(endpoint(arg)?)
        ),
        "proxy-on" => change_proxy(
            &backup()?,
            &platform::snapshot()?,
            &wanted(arg)?,
            platform::restore,
        )?,
        "proxy-off" => {
            let path = backup()?;
            if path.exists() {
                let data: Value = serde_json::from_slice(&fs::read(&path)?)?;
                if matches_target(&platform::snapshot()?, &data["target"]) {
                    platform::restore(previous_proxy(&data)?)?
                }
                fs::remove_file(path)?;
            }
        }
        "autostart-on" | "autostart-off" => platform::autostart(action == "autostart-on", arg)?,
        _ => return Err("unknown action".into()),
    };
    Ok(())
}
fn validate_http_url(url: &str) -> Result<()> {
    if url.is_empty() || url.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err("invalid URL".into());
    }
    let rest = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))
        .ok_or("unsupported URL scheme")?;
    let host = rest.split(['/', '?', '#']).next().unwrap_or("");
    if host.is_empty() {
        return Err("missing URL host".into());
    }
    Ok(())
}
fn main() {
    if let Err(e) = run() {
        eprintln!("{e}");
        std::process::exit(1)
    }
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
        let updated: Value = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        assert_eq!(updated["previous"], original);
        assert_eq!(updated["target"], next);
        assert!(!matches_target(&first, &json!([1])));
        assert!(previous_proxy(&json!({"previous":[],"target":[1,"host",null,null]})).is_err());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn loopback() {
        assert_eq!(endpoint("127.0.0.1:7890").unwrap(), 7890);
        for s in ["0.0.0.0:7890", "127.0.0.1:0", "127.0.0.1:65536"] {
            assert!(endpoint(s).is_err())
        }
    }
    #[test]
    fn http_url_validation() {
        assert!(validate_http_url("https://example.com/a?b=1").is_ok());
        assert!(validate_http_url("http://127.0.0.1:8080/").is_ok());
        for bad in [
            "",
            "file:///etc/passwd",
            r"\\server\share\evil.exe",
            "javascript:alert(1)",
            "https://example.com/\nfoo",
            "https://",
        ] {
            assert!(validate_http_url(bad).is_err(), "expected error for {bad}");
        }
    }
}
