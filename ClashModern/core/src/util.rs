//! Shared small helpers: atomic file IO, free ports, secrets, YAML value accessors,
//! ring logs and on-disk GUI logs. Ports of the scattered helpers in `Native/bridge`.

use serde_json::Value as Json;
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::fs;
use std::io::Write;
use std::net::{TcpListener, UdpSocket};
use std::path::Path;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

/// 127.0.0.1:<free port> picked by binding an ephemeral TCP listener and releasing it.
pub fn available_endpoint() -> Result<String, String> {
    let l = TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
    Ok(l.local_addr().map_err(|e| e.to_string())?.to_string())
}

pub const MAX_CONTROLLER_PORT_ATTEMPTS: usize = 5;

/// Extract a validated loopback port from a controller endpoint.
pub fn endpoint_port(endpoint: &str) -> Result<u16, String> {
    let (host, port_str) = endpoint
        .rsplit_once(':')
        .ok_or_else(|| "invalid controller endpoint".to_string())?;
    let host = host.trim_matches(|c| c == '[' || c == ']');
    let loopback = match host.to_ascii_lowercase().as_str() {
        "localhost" => true,
        "::1" => true,
        other => other
            .parse::<std::net::IpAddr>()
            .map(|ip| ip.is_loopback())
            .unwrap_or(false),
    };
    if !loopback {
        return Err("controller endpoint must listen on loopback".into());
    }
    let port: u16 = port_str
        .parse()
        .map_err(|_| "invalid controller port".to_string())?;
    if port == 0 {
        return Err("invalid controller port".into());
    }
    Ok(port)
}

/// Confirm 127.0.0.1:<port> is free, returning a clear fixed-port error otherwise.
pub fn check_loopback_port_free(port: u16) -> Result<(), String> {
    match TcpListener::bind(("127.0.0.1", port)) {
        Ok(listener) => {
            drop(listener);
            Ok(())
        }
        Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => {
            Err(format!("controller port {port} is already in use"))
        }
        Err(e) => Err(format!("controller port {port} unavailable: {e}")),
    }
}

#[cfg(any(target_os = "linux", test))]
pub fn parse_proc_net_tcp_listener_inodes(content: &str, port: u16) -> Vec<u64> {
    let port_hex = format!("{port:04X}");
    let mut out = Vec::new();
    for line in content.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if fields.len() < 10 || fields[0] == "sl" {
            continue;
        }
        if !fields[3].eq_ignore_ascii_case("0A") {
            continue;
        }
        let Some((addr, p)) = fields[1].rsplit_once(':') else {
            continue;
        };
        if !p.eq_ignore_ascii_case(&port_hex) {
            continue;
        }
        let addr_up = addr.to_ascii_uppercase();
        if !matches!(
            addr_up.as_str(),
            "0100007F" | "00000000000000000000000001000000" | "0000000000000000FFFF00000100007F"
        ) {
            continue;
        }
        if let Ok(inode) = fields[9].parse::<u64>() {
            if !out.contains(&inode) {
                out.push(inode);
            }
        }
    }
    out
}

#[cfg(test)]
fn parse_netstat_listener_pids(content: &str, port: u16) -> Vec<u32> {
    let want = format!("127.0.0.1:{port}");
    let mut pids = Vec::new();
    for line in content.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        if fields.len() < 5 || !fields[0].eq_ignore_ascii_case("TCP") {
            continue;
        }
        if fields[1] != want || fields[2] != "0.0.0.0:0" {
            continue;
        }
        if let Ok(pid) = fields[4].parse::<u32>() {
            if pid > 0 && !pids.contains(&pid) {
                pids.push(pid);
            }
        }
    }
    pids.sort_unstable();
    pids
}

#[cfg(target_os = "linux")]
fn linux_proc_net_listener_inodes(port: u16) -> Result<Vec<u64>, String> {
    let mut out = Vec::new();
    let mut readable = false;
    for file in ["/proc/net/tcp", "/proc/net/tcp6"] {
        if let Ok(text) = fs::read_to_string(file) {
            readable = true;
            for inode in parse_proc_net_tcp_listener_inodes(&text, port) {
                if !out.contains(&inode) {
                    out.push(inode);
                }
            }
        }
    }
    if !readable {
        return Err("cannot verify controller listener: /proc/net/tcp is unavailable".into());
    }
    Ok(out)
}

#[cfg(target_os = "linux")]
fn linux_pid_owns_socket(pid: u32, inodes: &[u64]) -> bool {
    if inodes.is_empty() {
        return false;
    }
    let Ok(entries) = fs::read_dir(format!("/proc/{pid}/fd")) else {
        return false;
    };
    for entry in entries.flatten() {
        let Ok(target) = fs::read_link(entry.path()) else {
            continue;
        };
        let text = target.to_string_lossy();
        if let Some(rest) = text.strip_prefix("socket:[") {
            if let Some(num) = rest.strip_suffix(']') {
                if let Ok(inode) = num.parse::<u64>() {
                    if inodes.contains(&inode) {
                        return true;
                    }
                }
            }
        }
    }
    false
}

#[cfg(target_os = "linux")]
pub fn listener_owner_pids(port: u16) -> Result<Vec<u32>, String> {
    let inodes = linux_proc_net_listener_inodes(port)?;
    if inodes.is_empty() {
        return Ok(Vec::new());
    }
    let mut pids = Vec::new();
    let proc_dir =
        fs::read_dir("/proc").map_err(|e| format!("cannot verify controller listener: {e}"))?;
    for entry in proc_dir.flatten() {
        let name = entry.file_name();
        let Ok(pid) = name.to_string_lossy().parse::<u32>() else {
            continue;
        };
        if pid > 0 && linux_pid_owns_socket(pid, &inodes) {
            pids.push(pid);
        }
    }
    pids.sort_unstable();
    pids.dedup();
    Ok(pids)
}

#[cfg(target_os = "linux")]
pub fn listener_owned_by_pid(port: u16, pid: u32) -> Result<bool, String> {
    let inodes = linux_proc_net_listener_inodes(port)?;
    if inodes.is_empty() || !linux_pid_owns_socket(pid, &inodes) {
        return Ok(false);
    }
    let owners = listener_owner_pids(port)?;
    Ok(owners.len() == 1 && owners[0] == pid)
}

#[cfg(windows)]
pub fn listener_owner_pids(port: u16) -> Result<Vec<u32>, String> {
    use windows_sys::Win32::NetworkManagement::IpHelper::{
        GetExtendedTcpTable, MIB_TCPTABLE_OWNER_PID, MIB_TCP_STATE_LISTEN, TCP_TABLE_OWNER_PID_ALL,
    };
    use windows_sys::Win32::Networking::WinSock::AF_INET;
    let mut size: u32 = 0;
    let mut buf: Vec<u32> = Vec::new();
    for _ in 0..4 {
        let ret = unsafe {
            GetExtendedTcpTable(
                if buf.is_empty() {
                    std::ptr::null_mut()
                } else {
                    buf.as_mut_ptr().cast()
                },
                &mut size,
                0,
                AF_INET as u32,
                TCP_TABLE_OWNER_PID_ALL,
                0,
            )
        };
        if ret == 0 && !buf.is_empty() {
            let table = buf.as_ptr() as *const MIB_TCPTABLE_OWNER_PID;
            let count = unsafe { (*table).dwNumEntries as usize };
            let rows = unsafe { std::slice::from_raw_parts((*table).table.as_ptr(), count) };
            let loopback = u32::from_ne_bytes([127, 0, 0, 1]);
            let mut pids = Vec::new();
            for row in rows {
                if row.dwState != MIB_TCP_STATE_LISTEN as u32 {
                    continue;
                }
                if row.dwLocalAddr != loopback {
                    continue;
                }
                let local_port = u16::from_be((row.dwLocalPort & 0xffff) as u16);
                if local_port == port && row.dwOwningPid > 0 {
                    pids.push(row.dwOwningPid);
                }
            }
            pids.sort_unstable();
            pids.dedup();
            return Ok(pids);
        }
        if ret == 122 {
            // ERROR_INSUFFICIENT_BUFFER
            buf.resize((size as usize).div_ceil(4), 0);
            if buf.is_empty() {
                buf.push(0);
            }
            continue;
        }
        return Err(format!(
            "cannot verify controller listener: GetExtendedTcpTable failed ({ret})"
        ));
    }
    Err("cannot verify controller listener: GetExtendedTcpTable size loop".into())
}

#[cfg(windows)]
pub fn listener_owned_by_pid(port: u16, pid: u32) -> Result<bool, String> {
    let pids = listener_owner_pids(port)?;
    Ok(pids.len() == 1 && pids[0] == pid)
}

#[cfg(not(any(target_os = "linux", windows)))]
pub fn listener_owner_pids(_port: u16) -> Result<Vec<u32>, String> {
    Err("controller listener ownership verification is unavailable on this platform".into())
}

#[cfg(not(any(target_os = "linux", windows)))]
pub fn listener_owned_by_pid(_port: u16, _pid: u32) -> Result<bool, String> {
    Err("controller listener ownership verification is unavailable on this platform".into())
}

pub fn ensure_listener_owned_by_pid(port: u16, pid: u32) -> Result<(), String> {
    if listener_owned_by_pid(port, pid)? {
        Ok(())
    } else {
        Err(format!(
            "controller port {port} is not owned by the expected process"
        ))
    }
}

#[cfg(target_os = "linux")]
pub fn process_image_path(pid: u32) -> Result<String, String> {
    fs::read_link(format!("/proc/{pid}/exe"))
        .map(|p| p.to_string_lossy().into_owned())
        .map_err(|e| format!("cannot verify process identity: {e}"))
}

#[cfg(windows)]
pub fn process_image_path(pid: u32) -> Result<String, String> {
    use windows_sys::Win32::Foundation::CloseHandle;
    use windows_sys::Win32::System::Threading::{
        OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION,
    };
    let handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
    if handle.is_null() {
        return Err("cannot verify process identity: OpenProcess failed".into());
    }
    let mut buf = [0u16; 1024];
    let mut len = buf.len() as u32;
    let ok = unsafe { QueryFullProcessImageNameW(handle, 0, buf.as_mut_ptr(), &mut len) };
    unsafe { CloseHandle(handle) };
    if ok == 0 {
        return Err("cannot verify process identity: QueryFullProcessImageNameW failed".into());
    }
    Ok(String::from_utf16_lossy(&buf[..len as usize]))
}

#[cfg(not(any(target_os = "linux", windows)))]
pub fn process_image_path(_pid: u32) -> Result<String, String> {
    Err("process identity verification is unavailable on this platform".into())
}

pub struct ProcessIdentity {
    pub name: String,
    pub parent_pid: u32,
    pub path: String,
}

#[cfg(target_os = "linux")]
pub fn process_identity(pid: u32) -> Result<ProcessIdentity, String> {
    let path = process_image_path(pid)?;
    let stat = fs::read_to_string(format!("/proc/{pid}/stat"))
        .map_err(|e| format!("cannot verify process identity: {e}"))?;
    let open = stat.find('(');
    let close = stat.rfind(')');
    let name = match (open, close) {
        (Some(a), Some(b)) if b > a => stat[a + 1..b].to_string(),
        _ => String::new(),
    };
    let parent_pid = close
        .and_then(|b| stat[b + 1..].split_whitespace().nth(1))
        .and_then(|s| s.parse::<u32>().ok())
        .unwrap_or(0);
    Ok(ProcessIdentity {
        name,
        parent_pid,
        path,
    })
}

#[cfg(windows)]
pub fn process_identity(pid: u32) -> Result<ProcessIdentity, String> {
    let root = std::env::var_os("SystemRoot")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| std::path::PathBuf::from(r"C:\Windows"));
    let shell = root
        .join("System32")
        .join("WindowsPowerShell")
        .join("v1.0")
        .join("powershell.exe");
    if !shell.is_file() {
        return Err("cannot verify process identity: Windows PowerShell is unavailable".into());
    }
    let script = format!(
        "$p = Get-CimInstance Win32_Process -Filter 'ProcessId={pid}'; if ($p) {{ [Console]::Out.Write(($p.Name + '|' + $p.ParentProcessId + '|' + $p.ExecutablePath)) }}"
    );
    let output = std::process::Command::new(&shell)
        .args(["-NoProfile", "-NonInteractive", "-Command", &script])
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| format!("cannot verify process identity: {e}"))?;
    let text = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if text.is_empty() {
        return Err("cannot verify process identity: process not found".into());
    }
    let mut parts = text.splitn(3, '|');
    let name = parts.next().unwrap_or("").to_string();
    let parent_pid = parts
        .next()
        .and_then(|s| s.parse::<u32>().ok())
        .ok_or_else(|| "cannot verify process identity: invalid parent pid".to_string())?;
    if name.is_empty() {
        return Err("cannot verify process identity: unexpected output".into());
    }
    let path = parts.next().unwrap_or("").trim().to_string();
    Ok(ProcessIdentity {
        name,
        parent_pid,
        path,
    })
}

#[cfg(not(any(target_os = "linux", windows)))]
pub fn process_identity(_pid: u32) -> Result<ProcessIdentity, String> {
    Err("process identity verification is unavailable on this platform".into())
}

#[cfg(windows)]
fn windows_service_pid(service_name: &str) -> u32 {
    if service_name.is_empty()
        || !service_name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '.'))
    {
        return 0;
    }
    let root = std::env::var_os("SystemRoot")
        .map(std::path::PathBuf::from)
        .unwrap_or_else(|| std::path::PathBuf::from(r"C:\Windows"));
    let sc = root.join("System32").join("sc.exe");
    if let Ok(output) = std::process::Command::new(sc)
        .args(["queryex", service_name])
        .stdin(std::process::Stdio::null())
        .output()
    {
        let text = String::from_utf8_lossy(&output.stdout);
        for line in text.lines() {
            let trimmed = line.trim();
            if trimmed.to_ascii_uppercase().starts_with("PID") {
                if let Some((_, value)) = trimmed.split_once(':') {
                    if let Ok(pid) = value.trim().parse::<u32>() {
                        if pid > 0 {
                            return pid;
                        }
                    }
                }
            }
        }
    }
    0
}

#[cfg(windows)]
pub fn process_has_service_ancestor(pid: u32, service_name: &str) -> Result<bool, String> {
    let service_pid = windows_service_pid(service_name);
    if service_pid == 0 {
        return Err("cannot verify service process identity".into());
    }
    if pid == service_pid {
        return Ok(true);
    }
    let mut current = pid;
    for _ in 0..6 {
        let info = process_identity(current)?;
        if info.parent_pid == 0 {
            return Ok(false);
        }
        if info.parent_pid == service_pid {
            return Ok(true);
        }
        current = info.parent_pid;
    }
    Ok(false)
}

#[cfg(not(windows))]
pub fn process_has_service_ancestor(_pid: u32, _service_name: &str) -> Result<bool, String> {
    Ok(false)
}

pub fn paths_match_process(a: &str, b: &str) -> bool {
    if a.is_empty() || b.is_empty() {
        return false;
    }
    let normalize = |p: &str| {
        let path = Path::new(p);
        let path = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
        path.to_string_lossy().replace('\\', "/")
    };
    let left = normalize(a);
    let right = normalize(b);
    if cfg!(windows) {
        left.eq_ignore_ascii_case(&right)
    } else {
        left == right
    }
}

pub fn verify_listener_owned_by_path(port: u16, expected: &Path) -> Result<u32, String> {
    let pids = listener_owner_pids(port)?;
    if pids.is_empty() {
        return Err(format!("controller port {port} has no verified listener"));
    }
    if pids.len() != 1 {
        return Err(format!("controller port {port} is already in use"));
    }
    let pid = pids[0];
    let actual = process_image_path(pid)?;
    let expected_str = expected.to_string_lossy();
    if !paths_match_process(&actual, &expected_str) {
        return Err(format!(
            "controller port {port} belongs to an unexpected executable"
        ));
    }
    Ok(pid)
}

/// A free UDP port (used by tests).
pub fn free_udp_port() -> std::io::Result<u16> {
    let s = UdpSocket::bind("127.0.0.1:0")?;
    Ok(s.local_addr()?.port())
}

/// UUID-like random secret in the same shape as Go's `newSecret`.
pub fn new_secret() -> Result<String, String> {
    use rand::TryRng;
    let mut token = [0u8; 16];
    rand::rngs::SysRng
        .try_fill_bytes(&mut token)
        .map_err(|e| format!("OS random source: {e}"))?;
    token[6] = token[6] & 0x0f | 0x40;
    token[8] = token[8] & 0x3f | 0x80;
    let hex = |s: &[u8]| s.iter().map(|b| format!("{b:02x}")).collect::<String>();
    Ok(format!(
        "{}-{}-{}-{}-{}",
        hex(&token[..4]),
        hex(&token[4..6]),
        hex(&token[6..8]),
        hex(&token[8..10]),
        hex(&token[10..])
    ))
}

/// Canonicalize a path for internal use, without the Windows verbatim (`\\?\`) prefix.
///
/// `std::fs::canonicalize` returns `\\?\`-prefixed paths on Windows. Passing
/// those to mihomo breaks every sub-path it derives with `path.Join`
/// (`Country.mmdb`, `cache.db`, ...): Win32 rejects forward slashes inside
/// verbatim paths with ERROR_INVALID_NAME, so GeoIP init fails with
/// "can't remove invalid MMDB" and the core exits. `service.ps1` likewise
/// validates the home against `^[A-Za-z]:\\`. Upstream mihomo works on
/// Windows because plain paths with mixed separators are normalized by Win32.
pub fn canonical_path(path: &Path) -> std::path::PathBuf {
    path.canonicalize()
        .map(strip_verbatim_prefix)
        .unwrap_or_else(|_| path.to_path_buf())
}

/// Like [`canonical_path`] but propagates canonicalization errors (missing path).
pub fn canonical_path_checked(path: &Path) -> std::io::Result<std::path::PathBuf> {
    Ok(strip_verbatim_prefix(path.canonicalize()?))
}

fn strip_verbatim_prefix(path: std::path::PathBuf) -> std::path::PathBuf {
    let text = path.to_string_lossy().into_owned();
    if let Some(rest) = text.strip_prefix(r"\\?\UNC\") {
        return std::path::PathBuf::from(format!(r"\\{rest}"));
    }
    if let Some(rest) = text.strip_prefix(r"\\?\") {
        return std::path::PathBuf::from(rest);
    }
    path
}

/// Write bytes to a temp file in the same directory and atomically rename over the target.
pub fn atomic_file(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let dir = path.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(dir)?;
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(0);
    for _ in 0..64 {
        let seq = NEXT.fetch_add(1, Ordering::Relaxed);
        let tmp = dir.join(format!(".cfm-{}-{seq}.tmp", std::process::id()));
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = match options.open(&tmp) {
            Ok(file) => file,
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e),
        };
        let result = file.write_all(data).and_then(|()| file.sync_all());
        drop(file);
        let result = result.and_then(|()| rename_replace(&tmp, path));
        if result.is_err() {
            let _ = fs::remove_file(&tmp);
        }
        return result;
    }
    Err(std::io::Error::new(
        std::io::ErrorKind::AlreadyExists,
        "no temp slot for atomic write",
    ))
}

#[cfg(windows)]
pub(crate) fn rename_replace(from: &Path, to: &Path) -> std::io::Result<()> {
    // std::fs::rename on Windows fails if `to` exists; REPLACE_EXISTING is required.
    use std::os::windows::ffi::OsStrExt;
    use windows_sys::Win32::Storage::FileSystem::{
        MoveFileExW, MOVEFILE_REPLACE_EXISTING, MOVEFILE_WRITE_THROUGH,
    };
    let mut from_w: Vec<u16> = from.as_os_str().encode_wide().collect();
    from_w.push(0);
    let mut to_w: Vec<u16> = to.as_os_str().encode_wide().collect();
    to_w.push(0);
    // Concurrent MoveFileExW replacements of the same destination can fail
    // with ERROR_ACCESS_DENIED. Only serialize the final rename.
    static REPLACE: Mutex<()> = Mutex::new(());
    let _guard = REPLACE.lock().unwrap_or_else(|e| e.into_inner());
    let ok = unsafe {
        MoveFileExW(
            from_w.as_ptr(),
            to_w.as_ptr(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH,
        )
    };
    if ok == 0 {
        Err(std::io::Error::last_os_error())
    } else {
        Ok(())
    }
}

#[cfg(unix)]
pub(crate) fn rename_replace(from: &Path, to: &Path) -> std::io::Result<()> {
    fs::rename(from, to)
}

pub fn now_unix() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

pub fn now_nanos() -> u128 {
    // Used as a filename, including by simultaneous calls on coarse Windows clocks.
    static LAST: Mutex<u128> = Mutex::new(0);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let mut last = LAST.lock().unwrap_or_else(|e| e.into_inner());
    *last = now.max(*last + 1);
    *last
}

/// `filepath.Ext` equivalent used for companion names.
pub fn ext_of(path: &str) -> &str {
    let bytes = path.as_bytes();
    for i in (0..bytes.len()).rev() {
        match bytes[i] {
            b'/' | b'\\' => break,
            b'.' => return &path[i..],
            _ => {}
        }
    }
    ""
}

/// `<stem><suffix>.yml` companion, e.g. 123.yml + ".base" -> 123.base.yml.
pub fn companion(path: &str, suffix: &str) -> String {
    let ext = ext_of(path);
    format!("{}{}.yml", &path[..path.len() - ext.len()], suffix)
}

pub fn valid_filename(s: &str) -> bool {
    !s.is_empty()
        && s != "."
        && s != ".."
        && !s.contains(['/', '\\', ':', '\0'])
        && Path::new(s)
            .file_name()
            .map(|n| n == Path::new(s).as_os_str())
            .unwrap_or(false)
}

// ---------------------------------------------------------------- value accessors

pub fn ystr(v: &Yaml) -> String {
    match v {
        Yaml::String(s) => s.clone(),
        Yaml::Number(n) => n.to_string(),
        Yaml::Bool(b) => b.to_string(),
        Yaml::Null => String::new(),
        other => serde_yaml_ng::to_string(other)
            .unwrap_or_default()
            .trim()
            .to_string(),
    }
}

pub fn yscalar_str(map: &Mapping, key: &str) -> String {
    map.get(key).map(ystr).unwrap_or_default()
}

pub fn ynumber(map: &Mapping, key: &str, fallback: i64) -> i64 {
    match map.get(key) {
        Some(Yaml::Number(n)) => {
            if let Some(i) = n.as_i64() {
                i
            } else if let Some(f) = n.as_f64() {
                f as i64
            } else {
                fallback
            }
        }
        Some(Yaml::Bool(b)) => *b as i64,
        Some(Yaml::String(s)) => s.trim().parse().unwrap_or(fallback),
        _ => fallback,
    }
}

pub fn ybool(map: &Mapping, key: &str) -> Option<bool> {
    map.get(key).and_then(|v| v.as_bool())
}

pub fn scalar_str(value: Option<&Json>, key: &str) -> String {
    match value.and_then(|m| m.get(key)) {
        Some(Json::String(s)) => s.clone(),
        Some(Json::Number(n)) => n.to_string(),
        Some(Json::Bool(b)) => b.to_string(),
        _ => String::new(),
    }
}

/// Deep-merge `src` over `dest` (maps merge recursively, scalars replace).
pub fn merge_yaml(dest: &mut Yaml, src: &Yaml) {
    match (dest, src) {
        (Yaml::Mapping(dm), Yaml::Mapping(sm)) => {
            for (k, v) in sm {
                if let Some(existing) = dm.get_mut(k) {
                    if existing.is_mapping() && v.is_mapping() {
                        merge_yaml(existing, v);
                        continue;
                    }
                }
                dm.insert(k.clone(), v.clone());
            }
        }
        (d, s) => *d = s.clone(),
    }
}

// ---------------------------------------------------------------- GUI logging

/// Redact credentials that ureq/url errors may embed (userinfo, query, tokens).
pub fn redact_secrets(input: &str) -> String {
    use std::sync::OnceLock;
    static PATTERNS: OnceLock<Vec<(regex::Regex, &'static str)>> = OnceLock::new();
    let patterns = PATTERNS.get_or_init(|| {
        vec![
            (
                regex::Regex::new(r"(?i)(https?://)[^/@\s]+@").expect("url userinfo regex"),
                "${1}[REDACTED]@",
            ),
            (
                regex::Regex::new(r"(?i)(https?://[^\s?#]+)\?[^\s]*")
                    .expect("url query regex"),
                "${1}?[REDACTED]",
            ),
            (
                regex::Regex::new(
                    r#"(?i)\b(token|secret|password|passphrase|authorization|api_access_token|key)=([^&\s;"']+)"#,
                )
                .expect("secret kv regex"),
                "${1}=[REDACTED]",
            ),
        ]
    });
    let mut out = input.to_string();
    for (pattern, replacement) in patterns {
        out = pattern.replace_all(&out, *replacement).into_owned();
    }
    out
}

/// GUI log file with a 2 MiB rotation guard (name.log -> name.log.old).
pub fn write_log(root: &Path, name: &str, line: &str) {
    let dir = root.join("logs");
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&dir, fs::Permissions::from_mode(0o700));
    }
    let path = dir.join(format!("{name}.log"));
    if let Ok(meta) = fs::metadata(&path) {
        if meta.len() > 2 << 20 {
            let _ = fs::rename(&path, path.with_extension("log.old"));
        }
    }
    let stamp = chrono::Local::now().format("%Y-%m-%dT%H:%M:%S%z");
    let mut opts = fs::OpenOptions::new();
    opts.create(true).append(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    if let Ok(mut f) = opts.open(&path) {
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
        }
        let _ = writeln!(f, "{stamp} {line}");
    }
}

pub fn read_log(root: &Path, name: &str) -> String {
    fs::read_to_string(root.join("logs").join(format!("{name}.log"))).unwrap_or_default()
}

// ---------------------------------------------------------------- ring log

/// Bounded stdout ring: 1500 lines or 384 KiB, whichever caps first.
#[derive(Default)]
pub struct RingLog {
    inner: Mutex<RingState>,
}

#[derive(Default)]
struct RingState {
    lines: Vec<String>,
    bytes: usize,
}

impl RingLog {
    pub fn push(&self, chunk: &str) {
        let mut st = self.inner.lock().unwrap();
        let segs: Vec<&str> = chunk.split('\n').collect();
        let last = segs.len().saturating_sub(1);
        for (i, line) in segs.iter().enumerate() {
            // A trailing newline produces one empty tail segment; skip it so the
            // ring stores physical lines only.
            if i == last && line.is_empty() {
                continue;
            }
            st.push_line((*line).to_string());
        }
    }

    pub fn read(&self) -> Vec<String> {
        self.inner.lock().unwrap().lines.clone()
    }
}

const RING_MAX_LINES: usize = 1500;
const RING_MAX_BYTES: usize = 384 * 1024;

impl RingState {
    fn push_line(&mut self, line: String) {
        self.bytes += line.len();
        self.lines.push(line);
        while self.lines.len() > RING_MAX_LINES || self.bytes > RING_MAX_BYTES {
            let front = self.lines.remove(0);
            self.bytes = self.bytes.saturating_sub(front.len());
            if self.lines.is_empty() {
                break;
            }
        }
    }
}

// ---------------------------------------------------------------- instance lock

/// Keep the same inode for all contenders. Closing the handle releases the lock,
/// including after a crash, without having to guess whether a PID is stale.
pub struct InstanceLock {
    _file: fs::File,
}

impl InstanceLock {
    pub fn acquire(home: &Path) -> std::io::Result<InstanceLock> {
        let file = fs::File::options()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(home.join("instance.lock"))?;
        match file.try_lock() {
            Ok(()) => Ok(InstanceLock { _file: file }),
            Err(std::fs::TryLockError::WouldBlock) => Err(std::io::Error::new(
                std::io::ErrorKind::AddrInUse,
                "data directory is already in use by another ClashModern instance",
            )),
            Err(std::fs::TryLockError::Error(e)) => Err(e),
        }
    }
}

// ---------------------------------------------------------------- tests

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn secret_shape() {
        let s = new_secret().unwrap();
        let parts: Vec<&str> = s.split('-').collect();
        assert_eq!(parts.len(), 5);
        assert_eq!(parts[2].len(), 4);
    }

    #[test]
    fn strip_verbatim_prefix_handles_drive_and_unc() {
        assert_eq!(
            strip_verbatim_prefix(std::path::PathBuf::from(r"\\?\C:\Users\Kare\ClashModern")),
            std::path::PathBuf::from(r"C:\Users\Kare\ClashModern")
        );
        assert_eq!(
            strip_verbatim_prefix(std::path::PathBuf::from(r"\\?\UNC\server\share\home")),
            std::path::PathBuf::from(r"\\server\share\home")
        );
        assert_eq!(
            strip_verbatim_prefix(std::path::PathBuf::from(r"C:\plain\path")),
            std::path::PathBuf::from(r"C:\plain\path")
        );
    }

    #[cfg(windows)]
    #[test]
    fn canonical_path_stays_joinable_by_mihomo() {
        let tmp = std::env::temp_dir().join(format!(
            "cm-canonical-path-{}-{:?}",
            std::process::id(),
            std::thread::current().id()
        ));
        fs::create_dir_all(&tmp).unwrap();
        fs::write(tmp.join("Country.mmdb"), b"x").unwrap();
        let root = canonical_path(&tmp);
        let text = root.to_string_lossy().into_owned();
        assert!(!text.starts_with(r"\\?\"), "verbatim prefix leaked: {text}");
        // mihomo derives sub-paths with `path.Join` (forward slash) under `-d <home>`.
        let joined = format!("{text}/Country.mmdb");
        assert!(
            fs::metadata(&joined).is_ok(),
            "mihomo-style joined path rejected: {joined}"
        );
        fs::remove_dir_all(&tmp).unwrap();
    }

    #[test]
    fn filenames_do_not_repeat_on_a_coarse_clock() {
        let mut previous = now_nanos();
        for _ in 0..1000 {
            let next = now_nanos();
            assert!(next > previous);
            previous = next;
        }
    }

    #[test]
    fn companion_naming() {
        assert_eq!(companion("/a/b/123.yml", ".base"), "/a/b/123.base.yml");
        assert_eq!(companion("123.yml", ".change"), "123.change.yml");
        assert_eq!(companion("noext", ".base"), "noext.base.yml");
    }

    #[test]
    fn valid_names() {
        assert!(valid_filename("123.yml"));
        assert!(valid_filename("a b.yml"));
        assert!(!valid_filename(""));
        assert!(!valid_filename(".."));
        assert!(!valid_filename("a/b.yml"));
        assert!(!valid_filename("a\\b.yml"));
        assert!(!valid_filename("a:b.yml"));
    }

    #[test]
    fn atomic_write_roundtrip() {
        let tmp = std::env::temp_dir().join(format!("cfm-atomic-{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let f = tmp.join("data.yml");
        atomic_file(&f, b"hello").unwrap();
        assert_eq!(fs::read(&f).unwrap(), b"hello");
        atomic_file(&f, b"world").unwrap();
        assert_eq!(fs::read(&f).unwrap(), b"world");
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn concurrent_atomic_writers_use_distinct_files() {
        let dir = std::env::temp_dir().join(format!("cfm-write-{}", now_nanos()));
        fs::create_dir(&dir).unwrap();
        let path = dir.join("data");
        let start = std::sync::Barrier::new(8);
        std::thread::scope(|scope| {
            for n in 0..8 {
                let (path, start) = (&path, &start);
                scope.spawn(move || {
                    start.wait();
                    atomic_file(path, &vec![n; 65536]).unwrap();
                });
            }
        });
        let data = fs::read(path).unwrap();
        assert_eq!(data.len(), 65536);
        assert!(data.iter().all(|&n| n == data[0]));
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn ring_caps() {
        let ring = RingLog::default();
        for i in 0..3000 {
            ring.push(&format!("line {i}\n"));
        }
        let lines = ring.read();
        assert_eq!(lines.len(), RING_MAX_LINES);
        assert_eq!(lines.last().unwrap(), "line 2999");
    }

    #[test]
    fn merge_deep() {
        let mut base: Yaml = serde_yaml_ng::from_str("a: {b: 1, c: 2}\nd: 4").unwrap();
        let patch: Yaml = serde_yaml_ng::from_str("a: {c: 9, e: 5}").unwrap();
        merge_yaml(&mut base, &patch);
        let out = serde_yaml_ng::to_string(&base).unwrap();
        assert!(out.contains("c: 9"));
        assert!(out.contains("b: 1"));
        assert!(out.contains("e: 5"));
        assert!(out.contains("d: 4"));
    }

    #[test]
    fn endpoint_is_loopback() {
        let ep = available_endpoint().unwrap();
        assert!(ep.starts_with("127.0.0.1:"));
    }

    #[test]
    fn endpoint_port_requires_loopback_and_valid_port() {
        assert_eq!(endpoint_port("127.0.0.1:9090").unwrap(), 9090);
        assert_eq!(endpoint_port("[::1]:9090").unwrap(), 9090);
        assert!(endpoint_port("0.0.0.0:9090").is_err());
        assert!(endpoint_port("192.168.1.2:9090").is_err());
        assert!(endpoint_port("127.0.0.1:0").is_err());
        assert!(endpoint_port("127.0.0.1:99999").is_err());
        assert!(endpoint_port("localhost").is_err());
    }

    #[test]
    fn listener_table_parsers() {
        let proc = "  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode\n\
            0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 12345 1 0 100 0 0 10 0\n\
            1: 0100007F:1F90 0100007F:C350 01 00000000:00000000 00:00000000 00000000  1000        0 99999 1 0 100 0 0 10 0\n\
            2: 0100007F:1F91 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 54321 1 0 100 0 0 10 0\n";
        assert_eq!(parse_proc_net_tcp_listener_inodes(proc, 8080), vec![12345]);
        let netstat =
            "  TCP    127.0.0.1:62412        0.0.0.0:0              LISTENING       60236\r\n\
              TCP    127.0.0.1:62412        127.0.0.1:55555        ESTABLISHED     60236\r\n\
              TCP    127.0.0.1:62413        0.0.0.0:0              LISTENING       42\r\n";
        assert_eq!(parse_netstat_listener_pids(netstat, 62412), vec![60236]);
        assert!(parse_netstat_listener_pids(netstat, 62499).is_empty());
    }

    #[test]
    fn listener_ownership_matches_current_process() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let owners = listener_owner_pids(port).unwrap();
        assert!(
            owners.contains(&std::process::id()),
            "owners {owners:?} should include current pid {}",
            std::process::id()
        );
        assert!(listener_owned_by_pid(port, std::process::id()).unwrap());
        assert!(!listener_owned_by_pid(port, std::process::id() + 100000).unwrap());
        let exe = std::env::current_exe().unwrap();
        assert_eq!(
            verify_listener_owned_by_path(port, &exe).unwrap(),
            std::process::id()
        );
        assert!(check_loopback_port_free(port)
            .unwrap_err()
            .contains("already in use"));
        drop(listener);
    }

    #[test]
    fn instance_lock_exclusive() {
        let tmp = std::env::temp_dir().join(format!("cfm-lock-{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        fs::create_dir_all(&tmp).unwrap();
        let _g = InstanceLock::acquire(&tmp).unwrap();
        assert!(InstanceLock::acquire(&tmp).is_err());
        drop(_g);
        let g2 = InstanceLock::acquire(&tmp).unwrap();
        drop(g2);
        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn json_helpers() {
        let v = json!({"name": "x", "port": 1});
        assert_eq!(scalar_str(Some(&v), "name"), "x");
        assert_eq!(scalar_str(Some(&v), "port"), "1");
        assert_eq!(scalar_str(Some(&v), "missing"), "");
    }
}
