//! Shared small helpers: atomic file IO, free ports, secrets, YAML value accessors,
//! ring logs and on-disk GUI logs. Ports of the scattered helpers in `Native/bridge`.

use serde_json::Value as Json;
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::fs;
use std::io::Write;
use std::net::{TcpListener, UdpSocket};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

/// 127.0.0.1:<free port> picked by binding an ephemeral TCP listener and releasing it.
pub fn available_endpoint() -> Result<String, String> {
    let l = TcpListener::bind("127.0.0.1:0").map_err(|e| e.to_string())?;
    Ok(l.local_addr().map_err(|e| e.to_string())?.to_string())
}

/// A free UDP port (used by tests).
pub fn free_udp_port() -> std::io::Result<u16> {
    let s = UdpSocket::bind("127.0.0.1:0")?;
    Ok(s.local_addr()?.port())
}

/// UUID-like random secret in the same shape as Go's `newSecret`.
pub fn new_secret() -> String {
    let mut token = [0u8; 16];
    // Non-cryptographic fallback would be a bug; use the OS RNG via getrandom-like helper.
    fill_random(&mut token);
    token[6] = token[6] & 0x0f | 0x40;
    token[8] = token[8] & 0x3f | 0x80;
    let hex = |s: &[u8]| s.iter().map(|b| format!("{b:02x}")).collect::<String>();
    format!(
        "{}-{}-{}-{}-{}",
        hex(&token[..4]),
        hex(&token[4..6]),
        hex(&token[6..8]),
        hex(&token[8..10]),
        hex(&token[10..])
    )
}

fn fill_random(buf: &mut [u8]) {
    // getrandom is not in the dependency set; read from OS RNG sources directly.
    #[cfg(windows)]
    {
        // BCryptGenRandom through bcrypt.dll (no bindgen, no extra crates).
        #[link(name = "bcrypt")]
        extern "C" {
            fn BCryptGenRandom(
                halgorithm: usize,
                pbuffer: *mut u8,
                cbbuffer: u32,
                dwflags: u32,
            ) -> i32;
        }
        // BCRYPT_USE_SYSTEM_PREFERRED_RNG = 0x00000002
        let ok = unsafe { BCryptGenRandom(0, buf.as_mut_ptr(), buf.len() as u32, 2) };
        if ok == 0 {
            return;
        }
        fallback_random(buf);
    }
    #[cfg(unix)]
    {
        use std::io::Read;
        if let Ok(mut f) = fs::File::open("/dev/urandom") {
            if f.read_exact(buf).is_ok() {
                return;
            }
        }
        fallback_random(buf);
    }
}

fn fallback_random(buf: &mut [u8]) {
    // Extremely rare fallback; mix time and address entropy so the output is still unique.
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let mut state = (now as u64) ^ (&buf as *const _ as u64).rotate_left(17) ^ 0x9E3779B97F4A7C15;
    for b in buf.iter_mut() {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        *b = (state >> 24) as u8;
    }
}

/// Write bytes to a temp file in the same directory and atomically rename over the target.
pub fn atomic_file(path: &Path, data: &[u8]) -> std::io::Result<()> {
    let dir = path.parent().unwrap_or_else(|| Path::new("."));
    fs::create_dir_all(dir)?;
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| "file".into());
    let mut candidate = None;
    for i in 0..64u32 {
        let p = dir.join(format!(".cfm-{i:04}-{name}"));
        if !p.exists() {
            candidate = Some(p);
            break;
        }
    }
    let tmp = candidate.ok_or_else(|| {
        std::io::Error::new(
            std::io::ErrorKind::AlreadyExists,
            "no temp slot for atomic write",
        )
    })?;
    let write = (|| -> std::io::Result<()> {
        let mut f = fs::File::create(&tmp)?;
        f.write_all(data)?;
        f.sync_all()?;
        Ok(())
    })();
    match write {
        Ok(()) => {
            let r = rename_replace(&tmp, path);
            if r.is_err() {
                let _ = fs::remove_file(&tmp);
            }
            r
        }
        Err(e) => {
            let _ = fs::remove_file(&tmp);
            Err(e)
        }
    }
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
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0)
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

/// GUI log file with a 2 MiB rotation guard (name.log -> name.log.old).
pub fn write_log(root: &Path, name: &str, line: &str) {
    let dir = root.join("logs");
    if fs::create_dir_all(&dir).is_err() {
        return;
    }
    let path = dir.join(format!("{name}.log"));
    if let Ok(meta) = fs::metadata(&path) {
        if meta.len() > 2 << 20 {
            let _ = fs::rename(&path, path.with_extension("log.old"));
        }
    }
    let stamp = chrono::Local::now().format("%Y-%m-%dT%H:%M:%S%z");
    if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(&path) {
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

/// Advisory single-instance lock keyed by a PID file with stale detection.
pub struct InstanceLock {
    path: PathBuf,
    held: bool,
}

impl InstanceLock {
    pub fn acquire(home: &Path) -> std::io::Result<InstanceLock> {
        let path = home.join("instance.lock");
        let mut lock = InstanceLock { path, held: false };
        let pid_self = std::process::id();
        if let Ok(existing) = fs::read_to_string(&lock.path) {
            if let Ok(pid) = existing.trim().parse::<u32>() {
                // Same-process re-acquisition means the lock is already held here.
                if pid == pid_self || pid_alive(pid) {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::AddrInUse,
                        "data directory is already in use by another ClashModern instance",
                    ));
                }
            }
        }
        fs::write(&lock.path, pid_self.to_string())?;
        lock.held = true;
        Ok(lock)
    }
}

impl Drop for InstanceLock {
    fn drop(&mut self) {
        if self.held {
            let _ = fs::remove_file(&self.path);
        }
    }
}

fn pid_alive(pid: u32) -> bool {
    #[cfg(windows)]
    {
        use windows_sys::Win32::System::Threading::{
            GetExitCodeProcess, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
        };
        const STILL_ACTIVE: u32 = 259;
        unsafe {
            let h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid);
            if h.is_null() {
                return false;
            }
            let mut code: u32 = 0;
            let ok = GetExitCodeProcess(h, &mut code);
            windows_sys::Win32::Foundation::CloseHandle(h);
            ok != 0 && code == STILL_ACTIVE
        }
    }
    #[cfg(unix)]
    {
        unsafe { libc::kill(pid as i32, 0) == 0 }
    }
}

// ---------------------------------------------------------------- tests

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn secret_shape() {
        let s = new_secret();
        let parts: Vec<&str> = s.split('-').collect();
        assert_eq!(parts.len(), 5);
        assert_eq!(parts[2].len(), 4);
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
