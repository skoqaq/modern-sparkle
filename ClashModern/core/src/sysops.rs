//! OS integration: open URL/folder, reveal file, desktop notification, network
//! interface enumeration, working-set trim and the service-need-update digest
//! check (port of `Native/system` helpers that ClashModern folds in-process).

use serde_json::{json, Value as Json};
use std::path::{Path, PathBuf};

/// ShellExecuteW-based URL open (Windows) / xdg-open (Linux).
pub fn open_url(url: &str) -> Result<(), String> {
    validate_http_url(url)?;
    open_path_or_url(url)
}

#[cfg(any(target_os = "linux", test))]
fn escape_gvariant_string(s: &str) -> String {
    s.replace('\\', "\\\\").replace('"', "\\\"")
}

#[cfg(any(target_os = "linux", test))]
fn percent_encode_file_uri(path: &Path) -> String {
    use percent_encoding::{utf8_percent_encode, AsciiSet, CONTROLS};
    const PATH_ENCODE_SET: &AsciiSet = &CONTROLS
        .add(b' ')
        .add(b'"')
        .add(b'#')
        .add(b'%')
        .add(b'\'')
        .add(b'<')
        .add(b'>')
        .add(b'?')
        .add(b'[')
        .add(b'\\')
        .add(b']')
        .add(b'^')
        .add(b'`')
        .add(b'{')
        .add(b'|')
        .add(b'}');
    let encoded = utf8_percent_encode(&path.to_string_lossy(), PATH_ENCODE_SET).to_string();
    format!("file://{encoded}")
}

#[cfg(any(target_os = "linux", test))]
fn file_manager_show_items_arg(path: &Path) -> String {
    let uri = percent_encode_file_uri(path);
    let escaped = escape_gvariant_string(&uri);
    format!("[\"{escaped}\"]")
}

pub fn open_folder(path: &Path) -> Result<(), String> {
    if !path.exists() {
        std::fs::create_dir_all(path).map_err(|e| e.to_string())?;
    }
    open_path_or_url(&path.to_string_lossy())
}

pub fn reveal_file(path: &Path) -> Result<(), String> {
    #[cfg(windows)]
    {
        std::process::Command::new("explorer.exe")
            .arg(format!("/select,{}", path.display()))
            .stdin(std::process::Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        Ok(())
    }
    #[cfg(target_os = "linux")]
    {
        // Try the freedesktop file manager D-Bus, then fall back to the folder.
        let uri = std::process::Command::new("gio")
            .args(["info", "-a", "standard::name"])
            .arg(path)
            .output();
        let mut selected = false;
        if let Ok(out) = uri {
            if out.status.success() {
                if let Ok(status) = std::process::Command::new("gdbus")
                    .args([
                        "call",
                        "--session",
                        "--dest",
                        "org.freedesktop.FileManager1",
                        "--object-path",
                        "/org/freedesktop/FileManager1",
                        "--method",
                        "org.freedesktop.FileManager1.ShowItems",
                        &file_manager_show_items_arg(path),
                        "",
                    ])
                    .status()
                {
                    selected = status.success();
                }
            }
        }
        if selected {
            return Ok(());
        }
        open_folder(path.parent().ok_or("invalid path")?)
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {
        let _ = path;
        Err("unsupported platform".into())
    }
}

fn open_path_or_url(target: &str) -> Result<(), String> {
    #[cfg(windows)]
    {
        use windows_sys::Win32::UI::Shell::ShellExecuteW;
        let wide: Vec<u16> = target.encode_utf16().chain(Some(0)).collect();
        let result = unsafe {
            ShellExecuteW(
                std::ptr::null_mut(),
                std::ptr::null(),
                wide.as_ptr(),
                std::ptr::null(),
                std::ptr::null(),
                1, // SW_SHOWNORMAL
            )
        };
        if result as isize <= 32 {
            return Err(format!("Unable to open ({})", result as isize));
        }
        Ok(())
    }
    #[cfg(not(windows))]
    {
        std::process::Command::new("xdg-open")
            .arg(target)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .map_err(|e| e.to_string())?;
        Ok(())
    }
}

fn validate_http_url(url: &str) -> Result<(), String> {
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

/// Desktop notification via Shell_NotifyIconW (Win) / notify-send (Linux).
pub fn notify(title: &str, body: &str) -> Result<(), String> {
    #[cfg(windows)]
    {
        use windows_sys::Win32::UI::Shell::{
            Shell_NotifyIconW, NIF_ICON, NIF_INFO, NIF_TIP, NIIF_INFO, NIM_ADD, NIM_DELETE,
            NIM_MODIFY, NOTIFYICONDATAW,
        };
        use windows_sys::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DestroyWindow, LoadIconW, HWND_MESSAGE, IDI_APPLICATION,
        };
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
                return Err(std::io::Error::last_os_error().to_string());
            }
            let mut note: NOTIFYICONDATAW = std::mem::zeroed();
            note.cbSize = std::mem::size_of::<NOTIFYICONDATAW>() as u32;
            note.hWnd = hwnd;
            note.uID = 1;
            note.uFlags = NIF_ICON | NIF_TIP;
            note.hIcon = LoadIconW(std::ptr::null_mut(), IDI_APPLICATION);
            copy_wide("ClashModern", &mut note.szTip);
            if Shell_NotifyIconW(NIM_ADD, &note) == 0 {
                DestroyWindow(hwnd);
                return Err("notification icon registration failed".into());
            }
            note.uFlags = NIF_INFO;
            note.dwInfoFlags = NIIF_INFO;
            copy_wide(title, &mut note.szInfoTitle);
            copy_wide(body, &mut note.szInfo);
            let shown = Shell_NotifyIconW(NIM_MODIFY, &note) != 0;
            std::thread::sleep(std::time::Duration::from_secs(2));
            Shell_NotifyIconW(NIM_DELETE, &note);
            DestroyWindow(hwnd);
            if !shown {
                return Err("notification was not accepted by the shell".into());
            }
        }
        Ok(())
    }
    #[cfg(not(windows))]
    {
        let out = std::process::Command::new("notify-send")
            .args(["--app-name=ClashModern", "--", title, body])
            .output()
            .map_err(|e| e.to_string())?;
        if !out.status.success() {
            return Err(format!(
                "notify-send: {}",
                String::from_utf8_lossy(&out.stderr).trim()
            ));
        }
        Ok(())
    }
}

#[cfg(windows)]
unsafe fn copy_wide(text: &str, dst: &mut [u16]) {
    let limit = dst.len() - 1;
    for (slot, unit) in dst[..limit].iter_mut().zip(text.encode_utf16()) {
        *slot = unit;
    }
}

/// Drop the current process working set (Windows) / malloc_trim (Linux).
pub fn trim_process_memory() {
    #[cfg(windows)]
    unsafe {
        use windows_sys::Win32::System::ProcessStatus::K32EmptyWorkingSet;
        use windows_sys::Win32::System::Threading::{GetCurrentProcess, GetCurrentProcessId};
        let _ = GetCurrentProcessId();
        let handle = GetCurrentProcess();
        K32EmptyWorkingSet(handle);
    }
    #[cfg(all(unix, target_os = "linux"))]
    unsafe {
        // malloc_trim(0) returns the freed amount; ignore failures silently.
        extern "C" {
            fn malloc_trim(pad: usize) -> i32;
        }
        malloc_trim(0);
    }
    #[cfg(not(any(windows, target_os = "linux")))]
    {}
}

/// Network interface enumeration with Name/Family/Address/Mask/MAC/Prefix/Internal.
pub fn network_interfaces() -> Result<Json, String> {
    #[cfg(windows)]
    {
        windows_interfaces()
    }
    #[cfg(not(windows))]
    {
        unix_interfaces()
    }
}

#[cfg(windows)]
fn windows_interfaces() -> Result<Json, String> {
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        GetAdaptersAddresses, IP_ADAPTER_ADDRESSES_LH,
    };
    use windows_sys::Win32::Networking::WinSock::{AF_INET, AF_INET6, AF_UNSPEC};
    const GAA_FLAG_INCLUDE_PREFIX: u32 = 0x0010;
    const GAA_FLAG_SKIP_ANYCAST: u32 = 0x0002;
    const GAA_FLAG_SKIP_MULTICAST: u32 = 0x0004;
    const GAA_FLAG_SKIP_DNS_SERVER: u32 = 0x0008;

    unsafe {
        let mut size: u32 = 16 << 10;
        let mut buf: Vec<u8> = Vec::new();
        let mut ok = false;
        for _ in 0..4 {
            buf.resize(size as usize, 0);
            let rc = GetAdaptersAddresses(
                AF_UNSPEC as u32,
                GAA_FLAG_INCLUDE_PREFIX
                    | GAA_FLAG_SKIP_ANYCAST
                    | GAA_FLAG_SKIP_MULTICAST
                    | GAA_FLAG_SKIP_DNS_SERVER,
                std::ptr::null_mut(),
                buf.as_mut_ptr() as *mut _,
                &mut size,
            );
            if rc == 0 {
                ok = true;
                break;
            }
            // ERROR_BUFFER_OVERFLOW (111): grow and retry.
            if rc != 111 {
                return Err(format!("GetAdaptersAddresses failed ({rc})"));
            }
        }
        if !ok {
            return Err("GetAdaptersAddresses failed (buffer sizing)".into());
        }
        let mut adapter = buf.as_ptr() as *const IP_ADAPTER_ADDRESSES_LH;
        let mut out = Vec::new();
        while !adapter.is_null() {
            let a = &*adapter;
            let mut end = 0usize;
            while *a.FriendlyName.add(end) != 0 {
                end += 1;
            }
            let name = String::from_utf16_lossy(std::slice::from_raw_parts(a.FriendlyName, end));
            let mac = if a.PhysicalAddressLength > 0 {
                let bytes = std::slice::from_raw_parts(
                    a.PhysicalAddress.as_ptr(),
                    a.PhysicalAddressLength as usize,
                );
                bytes
                    .iter()
                    .map(|b| format!("{b:02x}"))
                    .collect::<Vec<_>>()
                    .join(":")
            } else {
                String::new()
            };
            let is_loopback = a.IfType == 72; // IF_TYPE_SOFTWARE_LOOPBACK
            let mut unicast = a.FirstUnicastAddress;
            while !unicast.is_null() {
                let sa = (*unicast).Address.lpSockaddr;
                if !sa.is_null() {
                    let family = (*sa).sa_family as i32;
                    if family == AF_INET as i32 {
                        let sin = sa as *const windows_sys::Win32::Networking::WinSock::SOCKADDR_IN;
                        let b = (*sin).sin_addr.S_un.S_un_b;
                        let octets: [u8; 4] = [b.s_b1, b.s_b2, b.s_b3, b.s_b4];
                        let ip = std::net::Ipv4Addr::from(octets);
                        let pfx = (*unicast).OnLinkPrefixLength;
                        out.push(json!({
                            "Name": name,
                            "Family": "IPv4",
                            "Address": ip.to_string(),
                            "Mask": ipv4_mask(pfx),
                            "MAC": mac,
                            "Prefix": pfx as i64,
                            "Internal": ip.is_loopback() || is_loopback,
                        }));
                    } else if family == AF_INET6 as i32 {
                        let sin6 =
                            sa as *const windows_sys::Win32::Networking::WinSock::SOCKADDR_IN6;
                        let ip = std::net::Ipv6Addr::from((*sin6).sin6_addr.u.Byte);
                        let pfx = (*unicast).OnLinkPrefixLength;
                        out.push(json!({
                            "Name": name,
                            "Family": "IPv6",
                            "Address": ip.to_string(),
                            "Mask": "",
                            "MAC": mac,
                            "Prefix": pfx as i64,
                            "Internal": ip.is_loopback() || is_loopback,
                        }));
                    }
                }
                unicast = (*unicast).Next;
            }
            adapter = a.Next;
        }
        Ok(Json::Array(out))
    }
}

#[cfg(windows)]
fn ipv4_mask(prefix: u8) -> String {
    let bits = if prefix == 0 {
        0u32
    } else {
        u32::MAX << (32 - prefix.min(32) as u32)
    };
    std::net::Ipv4Addr::from(bits).to_string()
}

#[cfg(not(windows))]
fn unix_interfaces() -> Result<Json, String> {
    use std::net::{IpAddr, Ipv4Addr};
    unsafe {
        let mut ifap: *mut libc::ifaddrs = std::ptr::null_mut();
        if libc::getifaddrs(&mut ifap) != 0 {
            return Err(std::io::Error::last_os_error().to_string());
        }
        let mut out = Vec::new();
        let mut mac_by_name: std::collections::HashMap<String, String> =
            std::collections::HashMap::new();
        let mut cur = ifap;
        loop {
            let ifa = if !cur.is_null() { &*cur } else { break };
            let name = std::ffi::CStr::from_ptr(ifa.ifa_name)
                .to_string_lossy()
                .to_string();
            if !ifa.ifa_addr.is_null() {
                let family = (*ifa.ifa_addr).sa_family as i32;
                if family == libc::AF_PACKET {
                    let sll = ifa.ifa_addr as *const libc::sockaddr_ll;
                    let bytes = std::slice::from_raw_parts((*sll).sll_addr.as_ptr(), 6usize);
                    mac_by_name.insert(
                        name.clone(),
                        bytes
                            .iter()
                            .map(|b| format!("{b:02x}"))
                            .collect::<Vec<_>>()
                            .join(":"),
                    );
                }
            }
            cur = ifa.ifa_next;
        }
        let mut cur = ifap;
        loop {
            let ifa = if !cur.is_null() { &*cur } else { break };
            let name = std::ffi::CStr::from_ptr(ifa.ifa_name)
                .to_string_lossy()
                .to_string();
            if !ifa.ifa_addr.is_null() {
                let family = (*ifa.ifa_addr).sa_family as i32;
                match family {
                    f if f == libc::AF_INET => {
                        let sin = ifa.ifa_addr as *const libc::sockaddr_in;
                        let octets: [u8; 4] = (*sin).sin_addr.s_addr.to_ne_bytes();
                        let ip = Ipv4Addr::from(octets);
                        let (mask, prefix) = if !ifa.ifa_netmask.is_null() {
                            let nm = ifa.ifa_netmask as *const libc::sockaddr_in;
                            let moctets: [u8; 4] = (*nm).sin_addr.s_addr.to_ne_bytes();
                            let mask = Ipv4Addr::from(moctets).to_string();
                            let prefix = moctets.iter().map(|b| b.count_ones()).sum::<u32>() as i64;
                            (mask, prefix)
                        } else {
                            (String::new(), 0)
                        };
                        out.push(json!({
                            "Name": name,
                            "Family": "IPv4",
                            "Address": ip.to_string(),
                            "Mask": mask,
                            "MAC": mac_by_name.get(&name).cloned().unwrap_or_default(),
                            "Prefix": prefix,
                            "Internal": ip.is_loopback(),
                        }));
                    }
                    f if f == libc::AF_INET6 => {
                        let sin6 = ifa.ifa_addr as *const libc::sockaddr_in6;
                        let ip = IpAddr::V6(std::net::Ipv6Addr::from((*sin6).sin6_addr.s6_addr));
                        let (mask, prefix) = if !ifa.ifa_netmask.is_null() {
                            let nm = ifa.ifa_netmask as *const libc::sockaddr_in6;
                            let mo = (*nm).sin6_addr.s6_addr;
                            let mask = std::net::Ipv6Addr::from(mo).to_string();
                            let prefix = mo.iter().map(|b| b.count_ones()).sum::<u32>() as i64;
                            (mask, prefix)
                        } else {
                            (String::new(), 0)
                        };
                        out.push(json!({
                            "Name": name,
                            "Family": "IPv6",
                            "Address": ip.to_string(),
                            "Mask": mask,
                            "MAC": mac_by_name.get(&name).cloned().unwrap_or_default(),
                            "Prefix": prefix,
                            "Internal": ip.is_loopback(),
                        }));
                    }
                    _ => {}
                }
            }
            cur = ifa.ifa_next;
        }
        libc::freeifaddrs(ifap);
        Ok(Json::Array(out))
    }
}

#[cfg(any(windows, test))]
fn is_default_modern_install_dir(base: &Path, dir: &Path) -> bool {
    paths_equal(dir, &base.join("ModernSparkle").join("native"))
        || paths_equal(dir, &base.join("ClashModern").join("native"))
}

/// The program path reported for firewall entries (Go firewallProgram).
pub fn firewall_program(bundled: &Path, engine_bin: &Path, managed: bool) -> PathBuf {
    #[cfg(not(windows))]
    let _ = (bundled, managed);
    #[cfg(windows)]
    if managed {
        let base = std::env::var_os("ProgramW6432")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("ProgramFiles").map(PathBuf::from));
        if let Some(base) = base {
            if bundled
                .parent()
                .map(|p| !is_default_modern_install_dir(&base, p))
                .unwrap_or(true)
            {
                return base.join("ClashModern Service").join("mihomo.exe");
            }
        }
    }
    engine_bin.to_path_buf()
}

#[cfg(any(windows, test))]
fn paths_equal(a: &Path, b: &Path) -> bool {
    #[cfg(windows)]
    {
        a.to_string_lossy().to_lowercase() == b.to_string_lossy().to_lowercase()
    }
    #[cfg(not(windows))]
    {
        a == b
    }
}

/// Whether the installed Windows service runtime differs from the bundled files
/// (Go serviceNeedsUpdate).
pub fn service_needs_update(bundled: &Path, helper: &Path, managed: bool) -> bool {
    #[cfg(windows)]
    {
        if !managed {
            return false;
        }
        let base = std::env::var_os("ProgramW6432")
            .map(PathBuf::from)
            .or_else(|| std::env::var_os("ProgramFiles").map(PathBuf::from));
        let Some(base) = base else { return false };
        if bundled
            .parent()
            .map(|p| is_default_modern_install_dir(&base, p))
            .unwrap_or(false)
        {
            return false;
        }
        let svc_dir = base.join("ClashModern Service");
        !same_file_digest(bundled, &svc_dir.join("mihomo.exe"))
            || !same_file_digest(helper, &svc_dir.join("clashmodern-service.exe"))
    }
    #[cfg(not(windows))]
    {
        let _ = (bundled, helper, managed);
        false
    }
}

#[cfg(any(windows, test))]
fn file_digest_cache_key(_path: &Path, meta: &std::fs::Metadata) -> Option<(u64, u64, u128)> {
    let modified = meta
        .modified()
        .ok()?
        .duration_since(std::time::UNIX_EPOCH)
        .ok()?;
    Some((
        meta.len(),
        modified.as_secs(),
        modified.subsec_nanos() as u128,
    ))
}

#[cfg(any(windows, test))]
fn sha256_bytes(bytes: &[u8]) -> [u8; 32] {
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    h.update(bytes);
    h.finalize().into()
}

#[cfg(any(windows, test))]
type DigestCache = std::sync::Mutex<
    Option<std::collections::HashMap<std::path::PathBuf, (u64, u64, u128, [u8; 32])>>,
>;

#[cfg(any(windows, test))]
fn cached_file_digest(path: &Path) -> Option<[u8; 32]> {
    use std::collections::HashMap;
    static CACHE: DigestCache = std::sync::Mutex::new(None);
    let meta = std::fs::metadata(path).ok()?;
    let key = file_digest_cache_key(path, &meta)?;
    let mut guard = CACHE.lock().ok()?;
    let cache = guard.get_or_insert_with(HashMap::new);
    if let Some(entry) = cache.get(path) {
        if entry.0 == key.0 && entry.1 == key.1 && entry.2 == key.2 {
            return Some(entry.3);
        }
    }
    let bytes = std::fs::read(path).ok()?;
    let digest = sha256_bytes(&bytes);
    cache.insert(path.to_path_buf(), (key.0, key.1, key.2, digest));
    Some(digest)
}

#[cfg(any(windows, test))]
fn same_file_digest(a: &Path, b: &Path) -> bool {
    let Ok(am) = std::fs::metadata(a) else {
        return false;
    };
    let Ok(bm) = std::fs::metadata(b) else {
        return false;
    };
    if am.len() != bm.len() {
        return false;
    }
    match (cached_file_digest(a), cached_file_digest(b)) {
        (Some(da), Some(db)) => da == db,
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn url_validation() {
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

    #[test]
    fn same_file_digest_uses_mtime_cache() {
        let dir = std::env::temp_dir().join(format!(
            "cm-digest-cache-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let a = dir.join("a.bin");
        let b = dir.join("b.bin");
        std::fs::write(&a, b"payload").unwrap();
        std::fs::write(&b, b"payload").unwrap();
        assert!(same_file_digest(&a, &b));
        std::fs::write(&b, b"changed").unwrap();
        assert!(!same_file_digest(&a, &b));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn firewall_program_defaults_to_engine_bin() {
        let bundled = PathBuf::from("C:/apps/modern/native/mihomo.exe");
        let engine = PathBuf::from("C:/apps/modern/native/mihomo.exe");
        assert_eq!(firewall_program(&bundled, &engine, false), engine);
    }

    #[test]
    fn service_digest_mismatch_detected() {
        let dir = std::env::temp_dir().join(format!(
            "cfm-sysops-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let a = dir.join("a.bin");
        let b = dir.join("b.bin");
        std::fs::write(&a, b"same").unwrap();
        std::fs::write(&b, b"same").unwrap();
        assert!(same_file_digest(&a, &b));
        std::fs::write(&b, b"different").unwrap();
        assert!(!same_file_digest(&a, &b));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn interfaces_returned() {
        let list = network_interfaces().unwrap();
        assert!(list.is_array());
        // Every machine has at least a loopback interface.
        assert!(!list.as_array().unwrap().is_empty());
    }

    #[test]
    fn reveal_file_gvariant_and_uri_escaping() {
        assert_eq!(escape_gvariant_string(r#"a\b"c"#), r#"a\\b\"c"#);
        let arg = file_manager_show_items_arg(Path::new("/tmp/my file\"name\\#1?.yml"));
        assert!(
            arg.starts_with("[\"file:///tmp/my%20file%22name%5C%231%3F.yml\"]"),
            "{arg}"
        );
        assert!(!arg.contains("\\\""));
    }
}
