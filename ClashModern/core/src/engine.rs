//! Engine state and mihomo lifecycle. One `Engine` instance backs each
//! `cm_engine_open` handle; RPC dispatch (`dispatch.rs`) mutates it under a lock.

use crate::catalog::{Catalog, Profile};
use crate::conns::ConnectionSnapshot;
use crate::util::{atomic_file, RingLog};
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub struct Engine {
    pub root: PathBuf,
    pub legacy: PathBuf,
    pub bundled_core: PathBuf,
    pub platform_mode: String,
    pub profiles: PathBuf,
    pub catalog: Catalog,
    /// Catalog snapshot last read from / written to disk; the base for the
    /// optimistic rebase when another product writes to the shared catalog.
    pub catalog_base: Catalog,
    pub catalog_stamp: u64,
    pub settings: Mapping,
    pub startup_error: String,
    pub detach: bool,
    pub core: CoreEngine,
    pub log: Arc<RingLog>,
    pub conns: ConnectionSnapshot,
    pub subconv: crate::subsconv::SubconverterManager,
    pub tap: crate::tap::TapForwarder,
    pub pac: Option<crate::sysproxy::PacServer>,
    pub version_cache: Mutex<VersionCache>,
    pub children: Mutex<Vec<std::process::Child>>,
    pub vpn_state: Mutex<Mapping>,
    pub event_target: Arc<EventTarget>,
    pub refresh_ctl: Mutex<Option<mpsc::Sender<RefreshCmd>>>,
    pub shutting_down: Arc<AtomicBool>,
    /// Set by the 60s ticker; consumed on the next `cm_engine_call` under the engine lock.
    pub refresh_due: Arc<AtomicBool>,
    pub refresh_attempts: Mutex<std::collections::HashMap<String, std::time::Instant>>,
    pub refresh_outcomes: Arc<Mutex<Vec<RefreshOutcome>>>,
    /// Last local minute a cron subscription refresh was started (`profile.time` -> minute start).
    pub cron_last_fire: Mutex<std::collections::HashMap<String, chrono::DateTime<chrono::Local>>>,
    _lock: crate::util::InstanceLock,
}

/// Registered FFI event callback (function pointer + user data).
pub struct EventTarget {
    callback: AtomicUsize,
    user_data: AtomicUsize,
}

pub type CmEventCallback = unsafe extern "C" fn(
    event_json: *const std::os::raw::c_char,
    user_data: *mut std::os::raw::c_void,
);

impl Default for EventTarget {
    fn default() -> Self {
        EventTarget {
            callback: AtomicUsize::new(0),
            user_data: AtomicUsize::new(0),
        }
    }
}

impl EventTarget {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn set(&self, callback: CmEventCallback, user_data: *mut std::os::raw::c_void) {
        self.callback.store(callback as usize, Ordering::Release);
        self.user_data.store(user_data as usize, Ordering::Release);
    }

    /// Invoke the callback with a JSON payload; failures are swallowed (the UI
    /// isolate may be gone).
    pub fn emit(&self, payload: &str) {
        let cb = self.callback.load(Ordering::Acquire);
        if cb == 0 {
            return;
        }
        if let Ok(cstring) = std::ffi::CString::new(payload) {
            let user = self.user_data.load(Ordering::Acquire) as *mut std::os::raw::c_void;
            let f: CmEventCallback = unsafe { std::mem::transmute(cb) };
            unsafe { f(cstring.as_ptr(), user) };
            // cstring lives until here, past the synchronous call.
        }
    }
}

#[derive(Default)]
pub struct VersionCache {
    pub bin: Option<String>,
}

pub enum RefreshCmd {
    Tick,
    Stop,
}

/// The mihomo child/controller state.
/// Completed background subscription refresh waiting to be committed on the
/// next RPC, so network fetches never hold the engine lock.
pub struct RefreshOutcome {
    pub profile: Profile,
    pub result: Result<Vec<u8>, String>,
}

#[derive(Clone)]
enum PeerIdentity {
    LocalPid(u32),
    Managed,
}

#[derive(Default)]
struct PeerTrust {
    trusted: bool,
    endpoint: String,
    secret: String,
    identity: Option<PeerIdentity>,
    owner_pid: Option<u32>,
}

pub struct CoreEngine {
    pub bin: PathBuf,
    pub endpoint: String,
    pub secret: String,
    pub managed: bool,
    pub log: Arc<RingLog>,
    /// Mihomo memory limit in MiB (0 = unlimited, default 64).
    pub mem_limit_mb: i64,
    pub child: Option<std::process::Child>,
    random_controller: bool,
    peer: Mutex<PeerTrust>,
}

struct RuntimeBackup {
    running: bool,
    config: Option<Vec<u8>>,
}

fn is_mixed_port_conflict(err: &str) -> bool {
    err.contains("mixed port")
        && (err.contains("already in use") || err.contains("could not listen"))
}

fn set_yaml_mixed_port(body: &[u8], port: i64) -> Result<Vec<u8>, String> {
    let mut map = crate::yamlx::decode_mapping_bytes(body)?;
    map.insert(Yaml::String("mixed-port".into()), Yaml::Number(port.into()));
    let text = serde_yaml_ng::to_string(&Yaml::Mapping(map)).map_err(|e| e.to_string())?;
    Ok(text.into_bytes())
}

fn read_runtime(path: &Path) -> Result<Option<Vec<u8>>, String> {
    match std::fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}

fn spawn_log_drain<S: Read + Send + 'static>(stream: S, log: Arc<RingLog>) {
    std::thread::spawn(move || {
        let mut reader = std::io::BufReader::new(stream);
        let mut buf = [0u8; 4096];
        loop {
            match reader.read(&mut buf) {
                Ok(0) | Err(_) => return,
                Ok(n) => {
                    let chunk = String::from_utf8_lossy(&buf[..n]).to_string();
                    log.push(&chunk);
                }
            }
        }
    });
}

impl CoreEngine {
    pub fn new(bin: PathBuf, log: Arc<RingLog>) -> Self {
        CoreEngine {
            bin,
            endpoint: String::new(),
            secret: String::new(),
            managed: false,
            log,
            mem_limit_mb: 64,
            child: None,
            random_controller: true,
            peer: Mutex::new(PeerTrust::default()),
        }
    }

    fn clear_trusted(&self) {
        let mut peer = self.peer.lock().unwrap();
        *peer = PeerTrust::default();
    }

    fn mark_trusted_local(&self, pid: u32) {
        let mut peer = self.peer.lock().unwrap();
        peer.trusted = true;
        peer.endpoint = self.endpoint.clone();
        peer.secret = self.secret.clone();
        peer.identity = Some(PeerIdentity::LocalPid(pid));
        peer.owner_pid = Some(pid);
    }

    fn mark_trusted_managed(&self, owner_pid: u32) {
        let mut peer = self.peer.lock().unwrap();
        peer.trusted = true;
        peer.endpoint = self.endpoint.clone();
        peer.secret = self.secret.clone();
        peer.identity = Some(PeerIdentity::Managed);
        peer.owner_pid = Some(owner_pid);
    }

    fn verify_trusted(&self) -> Result<(), String> {
        let mut peer = self.peer.lock().unwrap();
        if !peer.trusted || peer.endpoint != self.endpoint || peer.secret != self.secret {
            return Err("Mihomo controller peer is not verified".into());
        }
        let port = crate::util::endpoint_port(&self.endpoint)?;
        let result = match &peer.identity {
            Some(PeerIdentity::LocalPid(pid)) => {
                crate::util::ensure_listener_owned_by_pid(port, *pid)
            }
            Some(PeerIdentity::Managed) => peer
                .owner_pid
                .ok_or_else(|| "Mihomo controller peer is not verified".to_string())
                .and_then(|pid| crate::util::ensure_listener_owned_by_pid(port, pid)),
            None => Err("Mihomo controller peer is not verified".into()),
        };
        if result.is_err() {
            peer.trusted = false;
        }
        result
    }

    pub fn setup(&mut self, settings: &Mapping) -> Result<(), String> {
        self.clear_trusted();
        self.random_controller =
            crate::util::ybool(settings, "randomControllerPort") != Some(false);
        if self.random_controller {
            self.endpoint = crate::util::available_endpoint()?;
        } else {
            self.endpoint = "127.0.0.1:9090".into();
        }
        self.secret = crate::util::yscalar_str(settings, "coreSecret");
        if self.secret.is_empty() {
            self.secret = crate::util::new_secret()?;
        }
        let limit = crate::util::ynumber(settings, "coreMemLimitMb", 64);
        self.mem_limit_mb = if limit < 0 { 64 } else { limit };
        Ok(())
    }

    /// Controller request returning parsed JSON (errors carry the body).
    pub fn request(
        &self,
        method: &str,
        route: &str,
        body: Option<&serde_json::Value>,
    ) -> Result<serde_json::Value, String> {
        self.request_raw(method, route, body).map(|(_, v)| v)
    }

    pub fn request_raw(
        &self,
        method: &str,
        route: &str,
        body: Option<&serde_json::Value>,
    ) -> Result<(u16, serde_json::Value), String> {
        self.verify_trusted()?;
        let agent = ureq::AgentBuilder::new()
            .timeout_connect(Duration::from_secs(10))
            .timeout(if route.contains("/delay?") {
                Duration::from_secs(65)
            } else {
                Duration::from_secs(12)
            })
            // Never follow redirects: the Authorization bearer must not be
            // replayed to another origin.
            .redirects(0)
            .build();
        let url = format!("http://{}{}", self.endpoint, route);
        let response = match body {
            Some(b) => {
                let mut req = agent
                    .request(method, &url)
                    .set("Content-Type", "application/json");
                if !self.secret.is_empty() {
                    req = req.set("Authorization", &format!("Bearer {}", self.secret));
                }
                req.send_string(&serde_json::to_string(b).map_err(|e| e.to_string())?)
            }
            None => {
                let mut req = agent.request(method, &url);
                if !self.secret.is_empty() {
                    req = req.set("Authorization", &format!("Bearer {}", self.secret));
                }
                req.call()
            }
        };
        let resp = match response {
            Ok(resp) | Err(ureq::Error::Status(_, resp)) => resp,
            Err(e) => return Err(e.to_string()),
        };
        let status = resp.status();
        const LIMIT: u64 = 64 << 20;
        let mut text = Vec::new();
        resp.into_reader()
            .take(LIMIT + 1)
            .read_to_end(&mut text)
            .map_err(|e| e.to_string())?;
        if text.len() as u64 > LIMIT {
            return Err("Mihomo response exceeds 64 MiB".into());
        }
        if status / 100 != 2 {
            if status == 401 || status / 100 == 3 {
                // A 401 or a redirect attempt means the verified listener may
                // have been replaced; drop trust so the next request
                // re-verifies listener ownership first.
                self.clear_trusted();
            }
            return Err(format!(
                "Mihomo HTTP {status}: {}",
                String::from_utf8_lossy(&text)
            ));
        }
        let value: serde_json::Value = if text.is_empty() {
            serde_json::Value::Null
        } else {
            serde_json::from_slice(&text).map_err(|e| format!("invalid Mihomo response: {e}"))?
        };
        Ok((status, value))
    }

    /// Render the full runtime config (profile + settings + overrides).
    pub fn render(
        &self,
        profile: Option<&Mapping>,
        settings: &Mapping,
        current: Option<&Profile>,
        home: &Path,
    ) -> Result<Yaml, String> {
        crate::render::render(profile, settings, current, home, &self.endpoint)
    }

    /// Validate a rendered config with `mihomo -t`.
    pub fn validate(&self, home: &Path, body: &[u8]) -> Result<(), String> {
        let pending = home.join(format!(
            "apply-{}-{}.yaml",
            std::process::id(),
            crate::util::now_nanos()
        ));
        std::fs::write(&pending, body).map_err(|e| e.to_string())?;
        let result = (|| -> Result<(), String> {
            let out = std::process::Command::new(&self.bin)
                .args(["-t", "-d"])
                .arg(home)
                .arg("-f")
                .arg(&pending)
                .stdin(std::process::Stdio::null())
                .stdout(std::process::Stdio::piped())
                .stderr(std::process::Stdio::piped())
                .output()
                .map_err(|e| e.to_string())?;
            if !out.status.success() {
                let text = format!(
                    "{}{}",
                    String::from_utf8_lossy(&out.stdout),
                    String::from_utf8_lossy(&out.stderr)
                );
                return Err(format!("configuration validation: {}", text.trim()));
            }
            Ok(())
        })();
        let _ = std::fs::remove_file(&pending);
        result
    }

    /// Whether the core is currently running (child alive or managed probe OK).
    fn is_running(&mut self) -> Result<bool, String> {
        if self.managed {
            return Ok(self.request("GET", "/version", None).is_ok());
        }
        match &mut self.child {
            Some(child) => child
                .try_wait()
                .map(|s| s.is_none())
                .map_err(|e| e.to_string()),
            None => Ok(false),
        }
    }

    fn reload(&self, body: &[u8]) -> Result<(), String> {
        self.request(
            "PUT",
            "/configs?force=true",
            Some(&serde_json::json!({"payload": String::from_utf8_lossy(body)})),
        )?;
        Ok(())
    }

    fn restore(&mut self, home: &Path, backup: &RuntimeBackup) -> Result<(), String> {
        let path = home.join("runtime.yaml");
        if backup.running {
            let body = backup
                .config
                .as_deref()
                .ok_or("previous runtime.yaml unavailable")?;
            self.reload(body)?;
            self.verify_port(body)?;
        } else {
            self.stop(home)?;
        }
        match &backup.config {
            Some(data) => atomic_file(&path, data).map_err(|e| e.to_string()),
            None => std::fs::remove_file(path).map_err(|e| e.to_string()),
        }
    }

    /// Preserve the actual running YAML. The editor may already hold unapplied changes.
    fn apply(&mut self, home: &Path, body: &[u8]) -> Result<RuntimeBackup, String> {
        let config = home.join("runtime.yaml");
        let backup = RuntimeBackup {
            running: self.is_running()?,
            config: read_runtime(&config)?,
        };
        if backup.running {
            // Validation does not touch the running core, so fail without restore.
            self.validate(home, body)?;
        }
        let result = if backup.running {
            self.reload(body).and_then(|()| {
                self.verify_port(body)?;
                atomic_file(&config, body).map_err(|e| e.to_string())
            })
        } else {
            atomic_file(&config, body)
                .map_err(|e| e.to_string())
                .and_then(|()| self.start(home, &config, body))
        };
        if let Err(e) = result {
            if let Err(rollback) = self.restore(home, &backup) {
                return Err(format!("{e}. Restoring runtime failed: {rollback}"));
            }
            return Err(e);
        }
        Ok(backup)
    }

    fn probe_binary_version(&self) -> String {
        std::process::Command::new(&self.bin)
            .arg("-v")
            .stdin(std::process::Stdio::null())
            .output()
            .ok()
            .and_then(|out| {
                let rx = regex::Regex::new(r"(?im)^Mihomo(?:\s+Meta)?\s+(\S+)").unwrap();
                rx.captures(&String::from_utf8_lossy(&out.stdout))
                    .and_then(|c| c.get(1).map(|g| g.as_str().to_string()))
            })
            .unwrap_or_default()
    }

    fn update_controller_endpoint(
        &self,
        config: &Path,
        body: &[u8],
        endpoint: &str,
    ) -> Result<Vec<u8>, String> {
        let mut map = match serde_yaml_ng::from_slice::<Yaml>(body) {
            Ok(Yaml::Mapping(m)) => m,
            _ => return Err("invalid runtime configuration".into()),
        };
        map.insert(
            Yaml::String("external-controller".into()),
            Yaml::String(endpoint.to_string()),
        );
        let next = serde_yaml_ng::to_string(&Yaml::Mapping(map))
            .map_err(|e| e.to_string())?
            .into_bytes();
        atomic_file(config, &next).map_err(|e| e.to_string())?;
        Ok(next)
    }

    fn prepare_endpoint(&mut self, config: &Path, body: &mut Vec<u8>) -> Result<(), String> {
        let port = crate::util::endpoint_port(&self.endpoint)?;
        if crate::util::check_loopback_port_free(port).is_ok() {
            return Ok(());
        }
        if !self.random_controller {
            return Err(format!("controller port {port} is already in use"));
        }
        for _ in 0..crate::util::MAX_CONTROLLER_PORT_ATTEMPTS {
            let endpoint = crate::util::available_endpoint()?;
            let next_port = crate::util::endpoint_port(&endpoint)?;
            if next_port == port || crate::util::check_loopback_port_free(next_port).is_err() {
                continue;
            }
            let next = self.update_controller_endpoint(config, body, &endpoint)?;
            *body = next;
            self.endpoint = endpoint;
            self.clear_trusted();
            return Ok(());
        }
        Err("could not allocate a free controller port".into())
    }

    fn spawn_local(&mut self, home: &Path, config: &Path) -> Result<(), String> {
        let mut cmd = std::process::Command::new(&self.bin)
            .envs(self.child_env())
            .arg("-d")
            .arg(home)
            .arg("-f")
            .arg(config)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .spawn()
            .map_err(|e| e.to_string())?;
        let log = Arc::clone(&self.log);
        if let Some(out) = cmd.stdout.take() {
            spawn_log_drain(out, Arc::clone(&log));
        }
        if let Some(err_out) = cmd.stderr.take() {
            spawn_log_drain(err_out, Arc::clone(&log));
        }
        self.child = Some(cmd);
        Ok(())
    }

    fn start(&mut self, home: &Path, config: &Path, body: &[u8]) -> Result<(), String> {
        self.clear_trusted();
        let expected_tag = self.probe_binary_version();
        if expected_tag.trim().is_empty() {
            return Err("could not determine Mihomo version".into());
        }
        let attempts = if self.random_controller {
            crate::util::MAX_CONTROLLER_PORT_ATTEMPTS
        } else {
            1
        };
        let mut body_vec = body.to_vec();
        let mut last_err = String::new();
        for attempt in 1..=attempts {
            self.prepare_endpoint(config, &mut body_vec)?;
            match self.start_once(home, config, &body_vec, &expected_tag) {
                Ok(()) => return Ok(()),
                Err(e) => {
                    self.clear_trusted();
                    let _ = self.stop(home);
                    last_err = e;
                    if !self.random_controller
                        || !last_err.contains("already in use")
                        || attempt == attempts
                    {
                        return Err(last_err);
                    }
                }
            }
        }
        Err(last_err)
    }

    fn start_once(
        &mut self,
        home: &Path,
        config: &Path,
        body: &[u8],
        expected_tag: &str,
    ) -> Result<(), String> {
        if self.managed {
            let started = {
                #[cfg(windows)]
                {
                    crate::service_ctl::ps_action("service-start", &self.bin, home).map(|_| ())
                }
                #[cfg(not(windows))]
                {
                    crate::service_ctl::systemd_control("service-start", &self.bin, home)
                }
            };
            if let Err(e) = started {
                self.log
                    .push(&format!("SERVICE_START_ERR (falling back to local): {e}"));
                let _ = self.stop(home);
                self.managed = false;
            }
        }
        if !self.managed {
            self.spawn_local(home, config)?;
        }
        let port = crate::util::endpoint_port(&self.endpoint)?;
        let deadline = Instant::now() + Duration::from_secs(10);
        while Instant::now() < deadline {
            let child_id = if !self.managed {
                if let Some(handle) = &mut self.child {
                    match handle.try_wait().map_err(|e| e.to_string())? {
                        Some(status) => {
                            self.child = None;
                            let conflict = crate::util::listener_owner_pids(port)
                                .map(|pids| !pids.is_empty())
                                .unwrap_or(false);
                            if conflict {
                                return Err(format!("controller port {port} is already in use"));
                            }
                            let lines = self.log.read();
                            let tail = if lines.len() > 8 {
                                lines[lines.len() - 8..].join("")
                            } else {
                                lines.join("")
                            };
                            let tail = tail.trim();
                            if !tail.is_empty() {
                                return Err(format!("core stopped: {tail} ({status:?})"));
                            }
                            return Err(format!("core stopped: {status:?}"));
                        }
                        None => handle.id(),
                    }
                } else {
                    return Err("core process is not running".into());
                }
            } else {
                0
            };
            let owners = crate::util::listener_owner_pids(port)?;
            if owners.is_empty() {
                std::thread::sleep(Duration::from_millis(20));
                continue;
            }
            if !self.managed {
                if owners.len() != 1 || owners[0] != child_id {
                    return Err(format!("controller port {port} is already in use"));
                }
                self.mark_trusted_local(child_id);
            } else {
                if owners.len() != 1 {
                    return Err(format!("controller port {port} is already in use"));
                }
                let pid = owners[0];
                let info = crate::util::process_identity(pid)?;
                let expected = self.bin.to_string_lossy().into_owned();
                let path_ok = crate::util::paths_match_process(&info.path, &expected);
                let expected_name = Path::new(&expected)
                    .file_name()
                    .map(|n| n.to_string_lossy().to_ascii_lowercase())
                    .unwrap_or_default();
                let name_ok = info.name.to_ascii_lowercase() == expected_name;
                let ancestor_ok = if !path_ok && name_ok {
                    crate::util::process_has_service_ancestor(pid, "CFWModernMihomo")?
                } else {
                    false
                };
                if !(path_ok || (name_ok && ancestor_ok)) {
                    return Err(format!("controller port {port} is already in use"));
                }
                self.mark_trusted_managed(pid);
            }
            match self.request("GET", "/version", None) {
                Ok(value) => {
                    let version = value
                        .get("version")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .trim()
                        .to_string();
                    if version.is_empty() {
                        self.clear_trusted();
                        return Err("Mihomo /version response missing version".into());
                    }
                    if version != expected_tag {
                        self.clear_trusted();
                        return Err(format!(
                            "Mihomo version mismatch: expected {expected_tag}, got {version}"
                        ));
                    }
                    if let Err(e) = self.verify_port(body) {
                        self.clear_trusted();
                        return Err(e);
                    }
                    return Ok(());
                }
                Err(e) => {
                    self.clear_trusted();
                    if e.contains("401") || e.to_ascii_lowercase().contains("unauthorized") {
                        return Err("Mihomo controller rejected the secret".into());
                    }
                }
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        self.clear_trusted();
        Err("core controller startup timed out".into())
    }

    fn child_env(&self) -> Vec<(String, String)> {
        let mut env = vec![
            ("GOGC".into(), "50".into()),
            ("GODEBUG".into(), "madvdontneed=1".into()),
        ];
        if self.mem_limit_mb != 0 {
            env.insert(
                1,
                ("GOMEMLIMIT".into(), format!("{}MiB", self.mem_limit_mb)),
            );
        }
        env
    }

    /// Confirm mihomo actually listens on the rendered mixed-port.
    /// Verify a loopback listener is owned by the current core process.
    /// Returns (owned, conflict).
    fn mixed_listener_state(&self, port: u16) -> Result<(bool, bool), String> {
        let owners = crate::util::listener_owner_pids(port)?;
        if owners.is_empty() {
            return Ok((false, false));
        }
        if !self.managed {
            let matches = self
                .child
                .as_ref()
                .map(|c| owners.len() == 1 && owners[0] == c.id())
                .unwrap_or(false);
            return Ok((matches, !matches));
        }
        if owners.len() != 1 {
            return Ok((false, true));
        }
        let pid = owners[0];
        let info = crate::util::process_identity(pid)?;
        let expected = self.bin.to_string_lossy().into_owned();
        let path_ok = crate::util::paths_match_process(&info.path, &expected);
        let expected_name = Path::new(&expected)
            .file_name()
            .map(|n| n.to_string_lossy().to_ascii_lowercase())
            .unwrap_or_default();
        let name_ok = info.name.to_ascii_lowercase() == expected_name;
        let ancestor_ok = if !path_ok && name_ok {
            crate::util::process_has_service_ancestor(pid, "CFWModernMihomo")?
        } else {
            false
        };
        let owned = path_ok || (name_ok && ancestor_ok);
        Ok((owned, !owned))
    }

    /// Confirm mihomo actually listens on the rendered mixed-port. A bind
    /// failure leaves mihomo alive (controller still answers), so checking
    /// /configs alone is not enough; the listener must exist and belong to us.
    pub fn verify_port(&mut self, body: &[u8]) -> Result<(), String> {
        let wanted: i64 = match serde_yaml_ng::from_slice::<Yaml>(body) {
            Ok(Yaml::Mapping(m)) => crate::util::ynumber(&m, "mixed-port", 0),
            _ => 0,
        };
        if wanted == 0 {
            return Ok(());
        }
        for _ in 0..10 {
            let config = self.request("GET", "/configs", None)?;
            if config.get("mixed-port").and_then(|v| v.as_i64()) == Some(wanted) {
                break;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        let port = u16::try_from(wanted).map_err(|_| "invalid mixed port".to_string())?;
        let deadline = Instant::now() + Duration::from_secs(2);
        while Instant::now() < deadline {
            let (owned, conflict) = self.mixed_listener_state(port)?;
            if owned {
                return Ok(());
            }
            if conflict {
                return Err(format!("mixed port {wanted} is already in use"));
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        Err(format!("Mihomo could not listen on mixed port {wanted}"))
    }

    pub fn stop(&mut self, home: &Path) -> Result<(), String> {
        self.clear_trusted();
        if self.managed {
            #[cfg(windows)]
            {
                return crate::service_ctl::ps_action("service-stop", &self.bin, home).map(|_| ());
            }
            #[cfg(not(windows))]
            {
                return crate::service_ctl::systemd_control("service-stop", &self.bin, home);
            }
        }
        if let Some(child) = &mut self.child {
            if child.try_wait().map_err(|e| e.to_string())?.is_none() {
                child.kill().map_err(|e| e.to_string())?;
                child.wait().map_err(|e| e.to_string())?;
            }
            self.child = None;
        }
        Ok(())
    }

    pub fn disconnect_all(&self) {
        if let Err(e) = self.request("DELETE", "/connections", None) {
            self.log
                .push(&format!("Disconnecting connections failed: {e}"));
        }
    }

    /// Restore per-group selections saved in list.yml (`selected` inline key).
    pub fn restore_choices(&self, profile: &Profile) {
        let choices = profile
            .more
            .get("selected")
            .and_then(|v| v.as_sequence())
            .cloned()
            .unwrap_or_default();
        for item in choices {
            let Yaml::Mapping(m) = item else { continue };
            let name = crate::util::yscalar_str(&m, "name");
            let now = crate::util::yscalar_str(&m, "now");
            if !name.is_empty() && !now.is_empty() {
                let _ = self.request(
                    "PUT",
                    &format!("/proxies/{}", url_path_escape(&name)),
                    Some(&serde_json::json!({"name": now})),
                );
            }
        }
    }
}

/// Default Mihomo memory limit in MiB; `0` means unlimited.
pub const DEFAULT_CORE_MEM_LIMIT_MB: i64 = 64;

pub fn url_path_escape(s: &str) -> String {
    let mut out = String::new();
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

impl Engine {
    /// Port of Go `openApp`: load settings, import legacy catalog, set up the
    /// core engine, copy geo databases, apply the active profile and start
    /// child processes. Startup errors are recorded, not fatal.
    pub fn open(
        home: &Path,
        legacy: &Path,
        core_bin: &Path,
        platform_mode: &str,
    ) -> Result<Engine, String> {
        let root = crate::util::canonical_path(home);
        std::fs::create_dir_all(&root).map_err(|e| e.to_string())?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(&root, std::fs::Permissions::from_mode(0o700));
        }
        let lock = crate::util::InstanceLock::acquire(&root).map_err(|e| e.to_string())?;
        let profiles = root.join("profiles");
        let log = Arc::new(RingLog::default());
        log.push(&format!("Starting ClashModern {VERSION_LABEL}"));

        // ---- settings.yaml ------------------------------------------------
        let local = root.join("settings.yaml");
        let mut settings = match crate::yamlx::read_mapping_opt(&local) {
            Ok(Some(m)) => m,
            Ok(None) => {
                // Missing file: seed defaults, import legacy core settings.
                let mut m = Mapping::new();
                for (k, v) in [
                    ("language", Yaml::String("en".into())),
                    ("mixed-port", Yaml::Number(7890.into())),
                    ("mode", Yaml::String("rule".into())),
                    ("log-level", Yaml::String("info".into())),
                    ("allow-lan", Yaml::Bool(false)),
                    ("ipv6", Yaml::Bool(true)),
                ] {
                    m.insert(Yaml::String(k.into()), v);
                }
                if let Ok(cfg) = crate::yamlx::read_mapping(&legacy.join("config.yaml")) {
                    for k in ["mixed-port", "allow-lan", "ipv6", "mode", "log-level"] {
                        if let Some(v) = cfg.get(k) {
                            m.insert(Yaml::String(k.into()), v.clone());
                        }
                    }
                }
                m
            }
            Err(e) => return Err(e),
        };
        let catalog = crate::prefs::load_catalog();
        catalog.apply_defaults(&mut settings, false, platform_os(platform_mode));
        if crate::util::yscalar_str(&settings, "coreSecret").is_empty() {
            settings.insert(
                Yaml::String("coreSecret".into()),
                Yaml::String(crate::util::new_secret()?),
            );
        }
        if crate::util::ybool(&settings, "randomMixedPort") == Some(true) {
            let endpoint = crate::util::available_endpoint()?;
            let port: i64 = endpoint
                .rsplit_once(':')
                .and_then(|(_, p)| p.parse().ok())
                .unwrap_or(7890);
            settings.insert(Yaml::String("mixed-port".into()), Yaml::Number(port.into()));
        }
        persist_settings(&root, &settings)?;

        // ---- catalog ------------------------------------------------------
        let catalog_data = match crate::catalog::read_catalog_opt(&profiles) {
            Ok(Some(c)) => c,
            Ok(None) => {
                // First launch: share the CFW 0.20.21 catalog by linking it in
                // place; fall back to a copy when linking is not possible.
                let dir = if legacy
                    .join("list.yml")
                    .try_exists()
                    .map_err(|e| e.to_string())?
                {
                    legacy.to_path_buf()
                } else {
                    crate::catalog::resolve_legacy_dir(legacy)?
                };
                if dir
                    .join("list.yml")
                    .try_exists()
                    .map_err(|e| e.to_string())?
                {
                    match link_legacy_profiles(&profiles, &dir) {
                        Ok(()) => {
                            log.push(&format!(
                                "Linked subscription profiles to {}",
                                dir.display()
                            ));
                            crate::catalog::read_catalog(&profiles)?
                        }
                        Err(e) => {
                            eprintln!("link legacy profiles failed ({e}); importing a copy");
                            log.push(&format!(
                                "Linked profiles unavailable ({e}); imported a copy"
                            ));
                            crate::catalog::import_legacy(&dir, &profiles)?
                        }
                    }
                } else {
                    let empty = Catalog::new();
                    crate::catalog::save_catalog(&profiles, &empty)?;
                    empty
                }
            }
            Err(e) => return Err(e),
        };

        // ---- core engine --------------------------------------------------
        let mut core = CoreEngine::new(core_bin.to_path_buf(), Arc::clone(&log));
        core.setup(&settings)?;
        core.managed = crate::util::ybool(&settings, "serviceMode") == Some(true);
        if let Some(tag) = settings.get("activeCore").and_then(|v| v.as_str()) {
            if tag == "bundled" || crate::util::valid_filename(tag) {
                let path = crate::coreupd::core_path(&root, core_bin, tag);
                if path != core_bin && path.exists() {
                    core.bin = path;
                }
            }
        }

        // Copy geo databases from the legacy dir / core dir when missing.
        // Validate Country.mmdb magic before copying so a corrupt legacy file never blocks startup.
        for file in ["Country.mmdb", "geoip.metadb", "GeoSite.dat", "GeoIP.dat"] {
            let dest = root.join(file);
            let needs_copy = if !dest.exists() {
                true
            } else if file == "Country.mmdb" {
                !crate::geo::validate_mmdb_file(&dest)
            } else {
                false
            };
            if needs_copy {
                for dir in [legacy, core_bin.parent().unwrap_or(Path::new("."))] {
                    if let Ok(bytes) = std::fs::read(dir.join(file)) {
                        if file == "Country.mmdb" && !crate::geo::validate_mmdb_bytes(&bytes) {
                            continue;
                        }
                        if atomic_file(&dest, &bytes).is_ok() {
                            break;
                        }
                    }
                }
            }
        }

        let bundled_core = core_bin.to_path_buf();
        let mut engine = Engine {
            root: root.clone(),
            legacy: legacy.to_path_buf(),
            bundled_core: bundled_core.clone(),
            platform_mode: platform_mode.to_string(),
            profiles: profiles.clone(),
            catalog: catalog_data,
            catalog_base: Catalog::default(),
            catalog_stamp: 0,
            settings,
            startup_error: String::new(),
            detach: false,
            core,
            log: Arc::clone(&log),
            conns: ConnectionSnapshot::default(),
            subconv: crate::subsconv::SubconverterManager::new(),
            tap: crate::tap::TapForwarder::new(),
            pac: None,
            version_cache: Mutex::new(VersionCache::default()),
            children: Mutex::new(Vec::new()),
            vpn_state: Mutex::new(Mapping::new()),
            event_target: Arc::new(EventTarget::new()),
            refresh_ctl: Mutex::new(None),
            shutting_down: Arc::new(AtomicBool::new(false)),
            refresh_due: Arc::new(AtomicBool::new(false)),
            refresh_attempts: Mutex::new(std::collections::HashMap::new()),
            refresh_outcomes: Arc::new(Mutex::new(Vec::new())),
            cron_last_fire: Mutex::new(std::collections::HashMap::new()),
            _lock: lock,
        };
        engine.reset_catalog_baseline();

        // Stop a stale managed service so apply() owns the lifecycle.
        if engine.core.managed {
            if let Err(e) = engine.core.stop(&root) {
                engine.log.push(&format!("SERVICE_STOP_ERR: {e}"));
            }
        }

        if let Err(e) = engine.apply_index(engine.catalog.index) {
            engine.startup_error = e;
        }
        engine.start_children();
        engine.start_refresh_ticker();
        crate::util::write_log(
            &root,
            "gui",
            &format!("Starting ClashModern {VERSION_LABEL}"),
        );
        Ok(engine)
    }

    pub fn platform_os(&self) -> &'static str {
        platform_os(&self.platform_mode)
    }

    /// Persist settings.yaml atomically.
    pub fn persist(&self) -> Result<(), String> {
        persist_settings(&self.root, &self.settings)
    }

    /// Apply profile at `index`: render + engine.apply + TAP reconcile + restore choices.
    pub fn apply_index(&mut self, index: i64) -> Result<(), String> {
        self.load_index(index, None)
    }

    /// The caller restores its in-memory catalog and profile files on failure.
    pub fn commit_index(&mut self, previous: &Catalog) -> Result<(), String> {
        self.load_index(self.catalog.index, Some(previous))
    }

    pub(crate) fn load_index(
        &mut self,
        index: i64,
        previous: Option<&Catalog>,
    ) -> Result<(), String> {
        let mut profile_mapping: Option<Mapping> = None;
        let mut current: Option<Profile> = None;
        if index >= 0 {
            let idx = index as usize;
            if idx >= self.catalog.files.len() {
                return Err(format!("invalid profile index {index}"));
            }
            let p = &self.catalog.files[idx];
            profile_mapping = Some(crate::yamlx::read_mapping(&self.profiles.join(&p.time))?);
            current = Some(p.clone());
        }
        let settings = self.settings.clone();
        let rendered = self.core.render(
            profile_mapping.as_ref(),
            &settings,
            current.as_ref(),
            &self.root,
        )?;
        let body = serde_yaml_ng::to_string(&rendered).map_err(|e| e.to_string())?;
        if self.platform_mode == "android" {
            atomic_file(&self.root.join("runtime.yaml"), body.as_bytes())
                .map_err(|e| e.to_string())?;
            if previous.is_some() {
                self.save_catalog()?;
            }
            self.startup_error.clear();
            return Ok(());
        }
        // A port conflict is fatal for fixed ports, but randomMixedPort mode
        // must pick a fresh port and retry instead of leaving a half-started core.
        let random_mixed = crate::util::ybool(&self.settings, "randomMixedPort") == Some(true);
        let attempts = if random_mixed {
            crate::util::MAX_CONTROLLER_PORT_ATTEMPTS
        } else {
            1
        };
        let mut body_bytes = body.clone().into_bytes();
        let mut backup = None;
        let mut last_err = String::new();
        for attempt in 1..=attempts {
            match self.core.apply(&self.root, &body_bytes) {
                Ok(b) => {
                    backup = Some(b);
                    last_err.clear();
                    break;
                }
                Err(e) => {
                    if random_mixed && is_mixed_port_conflict(&e) && attempt < attempts {
                        let endpoint = crate::util::available_endpoint()?;
                        let port = crate::util::endpoint_port(&endpoint)? as i64;
                        body_bytes = set_yaml_mixed_port(&body_bytes, port)?;
                        self.settings
                            .insert(Yaml::String("mixed-port".into()), Yaml::Number(port.into()));
                        self.persist()?;
                        last_err = e;
                        continue;
                    }
                    return Err(e);
                }
            }
        }
        let backup = match backup {
            Some(b) => b,
            None => return Err(last_err),
        };
        let result = self.reconcile_tap(&body_bytes).and_then(|()| {
            if previous.is_some() {
                self.save_catalog()?;
            }
            Ok(())
        });
        if let Err(e) = result {
            if let Err(rollback) = self.core.restore(&self.root, &backup) {
                return Err(format!("{e}. Restoring runtime failed: {rollback}"));
            }
            if backup.running {
                if let Some(old) = backup.config {
                    self.reconcile_tap(&old)
                        .map_err(|r| format!("{e}. Restoring TAP failed: {r}"))?;
                }
                let catalog = previous.unwrap_or(&self.catalog);
                if let Some(p) = catalog.files.get(catalog.index as usize) {
                    self.core.restore_choices(p);
                }
            } else {
                self.tap.stop();
            }
            return Err(e);
        }
        self.startup_error.clear();
        if let Some(profile) = current {
            self.core.restore_choices(&profile);
        }
        Ok(())
    }

    pub fn reconcile_tap(&self, body: &[u8]) -> Result<(), String> {
        crate::tap::reconcile_tap(&self.tap, body, &self.settings, &self.bundled_core)
    }

    /// Save the catalog atomically (list.yml). When another product sharing
    /// the linked profiles directory changed list.yml since our last read, our
    /// edits are rebased onto the on-disk catalog instead of overwriting it.
    pub fn save_catalog(&mut self) -> Result<(), String> {
        let path = self.profiles.join("list.yml");
        let mut merged = self.catalog.clone();
        let disk_stamp = std::fs::read(&path)
            .ok()
            .map(|b| crate::catalog::catalog_digest(&b));
        if let Some(stamp) = disk_stamp {
            if stamp != self.catalog_stamp {
                let disk = crate::catalog::read_catalog(&self.profiles)
                    .map_err(|e| format!("catalog changed on disk: {e}"))?;
                merged = crate::catalog::three_way_merge(&self.catalog_base, &disk, &self.catalog);
            }
        }
        let text = crate::catalog::serialize_catalog(&merged)?;
        atomic_file(&path, text.as_bytes()).map_err(|e| e.to_string())?;
        self.catalog = merged;
        self.reset_catalog_baseline();
        Ok(())
    }

    /// Record the current catalog as the base snapshot for optimistic rebases.
    pub fn reset_catalog_baseline(&mut self) {
        let disk = std::fs::read(self.profiles.join("list.yml")).unwrap_or_default();
        self.catalog_base = self.catalog.clone();
        self.catalog_stamp = crate::catalog::catalog_digest(&disk);
    }

    /// Whether the catalog is linked, the shared legacy target when it exists
    /// and differs from ours, and whether the one-time merge prompt applies.
    pub fn profiles_link_info(&self) -> (bool, Option<PathBuf>, bool) {
        let linked = crate::catalog::is_link(&self.profiles);
        let local = crate::util::canonical_path(&self.profiles);
        let legacy_target = crate::catalog::resolve_legacy_dir(&self.legacy)
            .ok()
            .filter(|d| d.join("list.yml").is_file())
            .map(|d| crate::util::canonical_path(&d))
            .filter(|t| *t != local);
        let dismissed =
            crate::util::ybool(&self.settings, "profilesLinkPromptDismissed") == Some(true);
        let prompt = !linked
            && legacy_target.is_some()
            && !dismissed
            && self.profiles.join("list.yml").is_file();
        (linked, legacy_target, prompt)
    }

    /// Remember that the user declined the merge-and-link prompt.
    pub fn dismiss_profiles_link(&mut self) -> Result<(), String> {
        self.settings.insert(
            Yaml::String("profilesLinkPromptDismissed".into()),
            Yaml::Bool(true),
        );
        persist_settings(&self.root, &self.settings)
    }

    /// Merge local-only subscriptions into the shared legacy catalog, back up
    /// the local copy and replace `<root>/profiles` with a link to it.
    pub fn link_default_profiles(&mut self) -> Result<(usize, PathBuf), String> {
        let target = crate::catalog::resolve_legacy_dir(&self.legacy)?;
        let target = crate::util::canonical_path_checked(&target).map_err(|e| e.to_string())?;
        if !target.join("list.yml").is_file() {
            return Err("The shared subscription catalog was not found".into());
        }
        let local = crate::util::canonical_path(&self.profiles);
        if local == target {
            return Ok((0, target));
        }
        if !self.profiles.is_dir() || crate::catalog::is_link(&self.profiles) {
            return Err("Current profiles directory is not an independent copy".into());
        }
        let merged = crate::catalog::merge_missing_profiles(&self.profiles, &target)?;
        let backup = self
            .root
            .join(format!("profiles-backup-{}", crate::util::now_nanos()));
        std::fs::rename(&self.profiles, &backup)
            .map_err(|e| format!("back up the current profiles directory: {e}"))?;
        if let Err(e) = crate::catalog::link_dir(&target, &self.profiles) {
            let _ = std::fs::rename(&backup, &self.profiles);
            return Err(e);
        }
        let old_catalog = self.catalog.clone();
        let reloaded = match crate::catalog::read_catalog(&self.profiles) {
            Ok(c) => c,
            Err(e) => {
                restore_profiles_link(&self.profiles, &backup);
                return Err(e);
            }
        };
        self.catalog = reloaded;
        if let Err(e) = self.apply_index(self.catalog.index) {
            restore_profiles_link(&self.profiles, &backup);
            self.catalog = old_catalog;
            let _ = self.apply_index(self.catalog.index);
            return Err(e);
        }
        self.reset_catalog_baseline();
        Ok((merged, target))
    }

    pub fn select_at(&mut self, index: i64) -> Result<(), String> {
        let old = self.catalog.clone();
        self.catalog.index = index;
        if let Err(e) = self.commit_index(&old) {
            self.catalog = old;
            return Err(e);
        }
        if old.index != index && crate::util::ybool(&self.settings, "connProfile") == Some(true) {
            self.core.disconnect_all();
        }
        Ok(())
    }

    fn start_children(&mut self) {
        let defs = crate::render::child_definitions(&crate::util::yscalar_str(
            &self.settings,
            "childProcessText",
        ))
        .unwrap_or_default();
        for d in defs {
            let mut cmd = std::process::Command::new(&d.command);
            cmd.args(&d.args);
            if !d.options.cwd.is_empty() {
                cmd.current_dir(&d.options.cwd);
            }
            for (k, v) in &d.options.env {
                cmd.env(k, v);
            }
            if let Ok(child) = cmd.spawn() {
                self.children.lock().unwrap().push(child);
            }
        }
    }

    pub fn stop_children(&mut self) {
        let mut children = self.children.lock().unwrap();
        for child in children.iter_mut() {
            let _ = child.kill();
            let _ = child.wait();
        }
        children.clear();
    }

    /// Background ticker: mark due-refresh every minute; FFI dispatch performs the work.
    fn start_refresh_ticker(&mut self) {
        let (tx, rx) = mpsc::channel::<RefreshCmd>();
        *self.refresh_ctl.lock().unwrap() = Some(tx);
        let due = Arc::clone(&self.refresh_due);
        std::thread::spawn(move || loop {
            match rx.recv_timeout(Duration::from_secs(60)) {
                Ok(RefreshCmd::Stop) | Err(mpsc::RecvTimeoutError::Disconnected) => return,
                Ok(RefreshCmd::Tick) | Err(mpsc::RecvTimeoutError::Timeout) => {
                    due.store(true, Ordering::Relaxed);
                }
            }
        });
    }

    pub fn shutdown_signal(&self) {
        self.shutting_down.store(true, Ordering::Relaxed);
        if let Some(tx) = self.refresh_ctl.lock().unwrap().as_ref() {
            let _ = tx.send(RefreshCmd::Stop);
        }
    }

    /// Full teardown (Go closeApp): children, TAP, subconverter, and — unless
    /// detached — system proxy off and core stop.
    pub fn close(&mut self) {
        self.shutdown_signal();
        self.stop_children();
        self.tap.stop();
        crate::subsconv::stop(&self.subconv);
        if !self.detach {
            let _ = crate::sysproxy::proxy_off(&self.root);
            let _ = self.core.stop(&self.root);
        }
        crate::util::write_log(&self.root, "gui", "Dashboard closed");
    }

    /// Version string: live /version when running, else `mihomo -v` banner parse.
    pub fn resolve_version(&self) -> (serde_json::Value, bool) {
        if let Ok(v) = self.core.request("GET", "/version", None) {
            if v.get("version")
                .and_then(|x| x.as_str())
                .map(|s| !s.trim().is_empty())
                .unwrap_or(false)
            {
                return (v, true);
            }
        }
        if !self.core.bin.exists() {
            return (serde_json::json!({"version": ""}), false);
        }
        {
            let mut cache = self.version_cache.lock().unwrap();
            if cache.bin.is_none() {
                let version = std::process::Command::new(&self.core.bin)
                    .arg("-v")
                    .stdin(std::process::Stdio::null())
                    .output()
                    .ok()
                    .and_then(|out| {
                        let rx = regex::Regex::new(r"(?im)^Mihomo(?:\s+Meta)?\s+(\S+)").unwrap();
                        rx.captures(&String::from_utf8_lossy(&out.stdout))
                            .and_then(|c| c.get(1).map(|g| g.as_str().to_string()))
                    })
                    .unwrap_or_default();
                cache.bin = Some(version);
            }
        }
        let version = self
            .version_cache
            .lock()
            .unwrap()
            .bin
            .clone()
            .unwrap_or_default();
        (serde_json::json!({"version": version}), false)
    }
}

pub const VERSION_LABEL: &str = env!("CFW_RELEASE_VERSION");

fn platform_os(platform_mode: &str) -> &'static str {
    if platform_mode == "android" {
        "android"
    } else if cfg!(windows) {
        "windows"
    } else if cfg!(target_os = "linux") {
        "linux"
    } else {
        "other"
    }
}

/// Link `<root>/profiles` to the legacy profiles dir when it is absent or an
/// empty leftover directory from an interrupted first launch.
fn link_legacy_profiles(dest: &Path, target: &Path) -> Result<(), String> {
    let target = crate::util::canonical_path_checked(target).map_err(|e| e.to_string())?;
    if dest.exists() || crate::catalog::is_link(dest) {
        let empty = fs_read_dir_is_empty(dest);
        if !empty {
            return Err("destination already exists".into());
        }
        crate::catalog::unlink_dir(dest).map_err(|e| e.to_string())?;
    }
    crate::catalog::link_dir(&target, dest)
}

fn fs_read_dir_is_empty(dir: &Path) -> bool {
    std::fs::read_dir(dir)
        .map(|mut it| it.next().is_none())
        .unwrap_or(false)
}

fn restore_profiles_link(link: &Path, backup: &Path) {
    let _ = crate::catalog::unlink_dir(link);
    let _ = std::fs::rename(backup, link);
}

pub fn persist_settings(root: &Path, settings: &Mapping) -> Result<(), String> {
    let mut text = serde_yaml_ng::to_string(settings).map_err(|e| e.to_string())?;
    if !text.ends_with('\n') {
        text.push('\n');
    }
    atomic_file(&root.join("settings.yaml"), text.as_bytes()).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn android_open_renders_runtime_without_spawning_desktop_core() {
        let root =
            std::env::temp_dir().join(format!("clashmodern-android-open-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let engine = Engine::open(
            &root,
            &root.join("legacy"),
            Path::new("missing/mihomo"),
            "android",
        )
        .unwrap();
        assert!(engine.startup_error.is_empty());
        assert!(engine.core.child.is_none());
        assert!(root.join("runtime.yaml").is_file());
        engine.shutdown_signal();
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn first_launch_links_the_legacy_catalog() {
        let root = std::env::temp_dir().join(format!("cm-link-first-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let legacy = root.join("legacy");
        let legacy_profiles = legacy.join("profiles");
        fs::create_dir_all(&legacy_profiles).unwrap();
        fs::write(legacy_profiles.join("1.yml"), b"rules: []\n").unwrap();
        let mut cat = Catalog::new();
        cat.files.push(Profile {
            time: "1.yml".into(),
            name: "shared".into(),
            ..Default::default()
        });
        cat.index = 0;
        crate::catalog::save_catalog(&legacy_profiles, &cat).unwrap();
        let home = root.join("home");
        fs::create_dir_all(&home).unwrap();
        let mut engine =
            Engine::open(&home, &legacy, Path::new("missing/mihomo"), "android").unwrap();
        assert!(crate::catalog::is_link(&home.join("profiles")));
        assert_eq!(engine.catalog.files.len(), 1);
        assert_eq!(engine.catalog.files[0].name, "shared");
        let (linked, target, prompt) = engine.profiles_link_info();
        assert!(linked);
        assert_eq!(target, None);
        assert!(!prompt);
        // Writes go through the link to the shared catalog.
        engine.catalog.files[0].name = "renamed".into();
        engine.save_catalog().unwrap();
        assert_eq!(
            crate::catalog::read_catalog(&legacy_profiles)
                .unwrap()
                .files[0]
                .name,
            "renamed"
        );
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn link_default_profiles_merges_local_entries_and_backs_up() {
        let root = std::env::temp_dir().join(format!("cm-link-default-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let legacy = root.join("legacy");
        let legacy_profiles = legacy.join("profiles");
        fs::create_dir_all(&legacy_profiles).unwrap();
        fs::write(legacy_profiles.join("1.yml"), b"rules: []\n").unwrap();
        let mut shared = Catalog::new();
        shared.files.push(Profile {
            time: "1.yml".into(),
            name: "shared".into(),
            ..Default::default()
        });
        shared.index = 0;
        crate::catalog::save_catalog(&legacy_profiles, &shared).unwrap();
        let home = root.join("home");
        let local = home.join("profiles");
        fs::create_dir_all(&local).unwrap();
        fs::write(local.join("1.yml"), b"rules: []\n").unwrap();
        fs::write(local.join("99.yml"), b"rules: []\n").unwrap();
        let mut catalog = Catalog::new();
        catalog.files.push(Profile {
            time: "1.yml".into(),
            name: "local-copy".into(),
            ..Default::default()
        });
        catalog.files.push(Profile {
            time: "99.yml".into(),
            name: "local-only".into(),
            ..Default::default()
        });
        catalog.index = 0;
        crate::catalog::save_catalog(&local, &catalog).unwrap();
        let mut engine =
            Engine::open(&home, &legacy, Path::new("missing/mihomo"), "android").unwrap();
        let (linked, target, prompt) = engine.profiles_link_info();
        assert!(!linked);
        assert!(target.is_some());
        assert!(prompt);
        // Dismiss hides the prompt but the explicit action still works.
        engine.dismiss_profiles_link().unwrap();
        assert!(!engine.profiles_link_info().2);
        let (merged, target) = engine.link_default_profiles().unwrap();
        assert_eq!(merged, 1);
        assert_eq!(target, crate::util::canonical_path(&legacy_profiles));
        assert!(crate::catalog::is_link(&home.join("profiles")));
        let shared_after = crate::catalog::read_catalog(&legacy_profiles).unwrap();
        let names: Vec<&str> = shared_after.files.iter().map(|p| p.name.as_str()).collect();
        assert_eq!(names, vec!["shared", "local-only"]);
        assert!(legacy_profiles.join("99.yml").is_file());
        let backups: Vec<_> = fs::read_dir(&home)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("profiles-backup-")
            })
            .collect();
        assert_eq!(backups.len(), 1);
        assert!(engine.profiles_link_info().1.is_none());
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn core_env_matches_plan() {
        let log = Arc::new(RingLog::default());
        let mut core = CoreEngine::new(PathBuf::from("mihomo"), log);
        let mut settings = Mapping::new();
        settings.insert(
            Yaml::String("coreMemLimitMb".into()),
            Yaml::Number(96.into()),
        );
        core.setup(&settings).unwrap();
        let env = core.child_env();
        assert_eq!(
            env,
            vec![
                ("GOGC".to_string(), "50".to_string()),
                ("GOMEMLIMIT".to_string(), "96MiB".to_string()),
                ("GODEBUG".to_string(), "madvdontneed=1".to_string())
            ]
        );
        // 0 = unlimited: GOMEMLIMIT omitted.
        settings.insert(
            Yaml::String("coreMemLimitMb".into()),
            Yaml::Number(0.into()),
        );
        core.setup(&settings).unwrap();
        let env = core.child_env();
        assert_eq!(env.len(), 2);
        assert!(!env.iter().any(|(k, _)| k == "GOMEMLIMIT"));
        // Default is 64 MiB.
        settings.remove(Yaml::String("coreMemLimitMb".into()));
        core.setup(&settings).unwrap();
        assert_eq!(core.mem_limit_mb, 64);
        assert!(core
            .child_env()
            .iter()
            .any(|(k, v)| k == "GOMEMLIMIT" && v == "64MiB"));
        // Negative values fall back to the default rather than crashing the core.
        settings.insert(
            Yaml::String("coreMemLimitMb".into()),
            Yaml::Number((-5).into()),
        );
        core.setup(&settings).unwrap();
        assert_eq!(core.mem_limit_mb, 64);
    }

    #[test]
    fn path_escape() {
        assert_eq!(url_path_escape("OLD"), "OLD");
        assert_eq!(url_path_escape("a b"), "a%20b");
        assert_eq!(url_path_escape("组"), "%E7%BB%84");
    }

    #[test]
    fn engine_setup_uses_random_endpoint() {
        let log = Arc::new(RingLog::default());
        let mut core = CoreEngine::new(PathBuf::from("mihomo"), log);
        let mut settings = Mapping::new();
        core.setup(&settings).unwrap();
        assert!(core.endpoint.starts_with("127.0.0.1:"));
        assert!(!core.secret.is_empty());
        settings.insert(
            Yaml::String("coreSecret".into()),
            Yaml::String("s3cret".into()),
        );
        core.setup(&settings).unwrap();
        assert_eq!(core.secret, "s3cret");
        settings.insert(
            Yaml::String("randomControllerPort".into()),
            Yaml::Bool(false),
        );
        core.setup(&settings).unwrap();
        assert_eq!(core.endpoint, "127.0.0.1:9090");
    }

    #[test]
    fn refresh_ticker_tick_sets_due_flag_then_dispatch_consumes_it() {
        let root = std::env::temp_dir().join(format!("cm-refresh-tick-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        fs::create_dir_all(&root).unwrap();
        let mut engine = Engine::open(
            &root,
            &root.join("legacy"),
            Path::new("missing/mihomo"),
            "android",
        )
        .unwrap();
        engine
            .refresh_due
            .store(false, std::sync::atomic::Ordering::Relaxed);
        engine
            .refresh_ctl
            .lock()
            .unwrap()
            .as_ref()
            .expect("ticker started")
            .send(RefreshCmd::Tick)
            .unwrap();
        let mut set = false;
        for _ in 0..50 {
            if engine
                .refresh_due
                .load(std::sync::atomic::Ordering::Relaxed)
            {
                set = true;
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        assert!(set, "Tick must set refresh_due");
        crate::dispatch::run_due_refreshes(&mut engine);
        assert!(!engine
            .refresh_due
            .load(std::sync::atomic::Ordering::Relaxed));
        engine.shutdown_signal();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn mixed_port_conflict_helpers_patch_and_classify() {
        assert!(is_mixed_port_conflict("mixed port 7890 is already in use"));
        assert!(is_mixed_port_conflict(
            "Mihomo could not listen on mixed port 7890"
        ));
        assert!(!is_mixed_port_conflict(
            "controller port 9090 is already in use"
        ));
        let patched = set_yaml_mixed_port(b"mixed-port: 7890\nproxies: []\n", 19999).unwrap();
        let m = crate::yamlx::decode_mapping_bytes(&patched).unwrap();
        assert_eq!(crate::util::ynumber(&m, "mixed-port", 0), 19999);
        assert!(m.contains_key(Yaml::String("proxies".into())));
    }
}
