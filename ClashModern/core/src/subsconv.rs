//! External subconverter discovery and lifecycle (port of `Native/bridge/subconverter.go`).

use rand::TryRng;
use serde_json::{json, Value as Json};
use std::io::{self, Read};
use std::path::{Path, PathBuf};
use std::process::Child;
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub struct SubconverterManager {
    inner: Mutex<Inner>,
}

struct Inner {
    child: Option<Child>,
    port: u16,
    dir: Option<WorkDir>,
}

struct WorkDir(PathBuf);

impl Drop for WorkDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

impl Default for SubconverterManager {
    fn default() -> Self {
        SubconverterManager {
            inner: Mutex::new(Inner {
                child: None,
                port: 0,
                dir: None,
            }),
        }
    }
}

impl SubconverterManager {
    pub fn new() -> Self {
        Self::default()
    }

    fn still_running(inner: &mut Inner) -> bool {
        if let Some(child) = &mut inner.child {
            match child.try_wait() {
                Ok(Some(_)) => {
                    inner.child = None;
                    inner.port = 0;
                    inner.dir = None;
                    false
                }
                Ok(None) => true,
                Err(_) => false,
            }
        } else {
            false
        }
    }
}

pub fn status_json(mgr: &SubconverterManager, asset_dir: &Option<PathBuf>) -> Json {
    let mut inner = mgr.inner.lock().unwrap();
    let running = SubconverterManager::still_running(&mut inner);
    if !running {
        return json!({"running": false, "available": asset_dir.is_some()});
    }
    json!({
        "running": true,
        "available": true,
        "port": inner.port,
        "url": format!("http://127.0.0.1:{}/", inner.port),
        "backend": format!("http://127.0.0.1:{}/sub?", inner.port),
    })
}

/// Search order per AGENTS.md privilege-boundary convention (no user-writable paths).
pub fn discover_asset_dir(bundled_core: &Path) -> Option<PathBuf> {
    let exe_dir = bundled_core.parent()?;
    let bin_name = if cfg!(windows) {
        "subconverter.exe"
    } else {
        "subconverter"
    };
    for c in candidate_dirs(exe_dir) {
        if c.as_os_str().is_empty() {
            continue;
        }
        if c.join("pref.toml").is_file() && c.join(bin_name).is_file() {
            return Some(c);
        }
    }
    None
}

fn candidate_dirs(exe_dir: &Path) -> Vec<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Some(env_dir) = std::env::var_os("CFW_SUBCONVERTER_DIR") {
        let env_dir = PathBuf::from(env_dir);
        if !env_dir.as_os_str().is_empty() {
            candidates.push(env_dir);
        }
    }
    candidates.push(exe_dir.join("subconverter"));
    if let Some(parent) = exe_dir.parent() {
        candidates.push(parent.join("subconverter"));
    }
    #[cfg(windows)]
    {
        if let Some(pf) = std::env::var_os("ProgramFiles") {
            candidates.push(PathBuf::from(pf).join("CFW Subconverter"));
        }
    }
    #[cfg(not(windows))]
    {
        candidates.push(PathBuf::from("/opt/cfw-subconverter"));
    }
    candidates
}

pub(crate) enum AttemptError {
    Conflict(String),
    Fatal(String),
}

struct StartedSubconverter {
    child: Child,
    port: u16,
    dir: WorkDir,
    info: Json,
}

pub fn start(
    mgr: &SubconverterManager,
    home: &Path,
    asset_dir: &Option<PathBuf>,
) -> Result<Json, String> {
    let mut inner = mgr.inner.lock().unwrap();
    if SubconverterManager::still_running(&mut inner) {
        return Ok(json!({
            "running": true,
            "port": inner.port,
            "url": format!("http://127.0.0.1:{}/", inner.port),
            "backend": format!("http://127.0.0.1:{}/sub?", inner.port),
        }));
    }
    let Some(src) = asset_dir else {
        return Err("subconverter assets are unavailable".into());
    };
    let bin_name = if cfg!(windows) {
        "subconverter.exe"
    } else {
        "subconverter"
    };
    if !src.join(bin_name).is_file() {
        return Err(format!("missing {bin_name} in {}", src.display()));
    }
    let mut last_err = String::new();
    for attempt in 1..=crate::util::MAX_CONTROLLER_PORT_ATTEMPTS {
        match start_attempt(home, src, bin_name) {
            Ok(started) => {
                inner.port = started.port;
                inner.child = Some(started.child);
                inner.dir = Some(started.dir);
                return Ok(started.info);
            }
            Err(AttemptError::Conflict(msg)) => {
                last_err = msg;
                if attempt < crate::util::MAX_CONTROLLER_PORT_ATTEMPTS {
                    continue;
                }
                return Err(last_err);
            }
            Err(AttemptError::Fatal(msg)) => return Err(msg),
        }
    }
    Err(last_err)
}

fn start_attempt(
    home: &Path,
    src: &Path,
    bin_name: &str,
) -> Result<StartedSubconverter, AttemptError> {
    let listener = std::net::TcpListener::bind("127.0.0.1:0")
        .map_err(|e| AttemptError::Fatal(e.to_string()))?;
    let port = listener
        .local_addr()
        .map_err(|e| AttemptError::Fatal(e.to_string()))?
        .port();
    drop(listener);
    if crate::util::check_loopback_port_free(port).is_err() {
        return Err(AttemptError::Conflict(format!(
            "subconverter loopback port {port} is already in use"
        )));
    }

    let path = home.join(format!(
        "subconverter-run-{}-{}",
        std::process::id(),
        crate::util::now_nanos()
    ));
    std::fs::create_dir(&path).map_err(|e| AttemptError::Fatal(e.to_string()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o700));
    }
    let dir = WorkDir(path);
    let work = dir.0.clone();
    copy_tree(src, &work).map_err(AttemptError::Fatal)?;
    let pref_path = work.join("pref.toml");
    let pref =
        std::fs::read_to_string(&pref_path).map_err(|e| AttemptError::Fatal(e.to_string()))?;
    let port_rx = regex::Regex::new(r"(?m)^[ \t]*port[ \t]*=[ \t]*\d+").unwrap();
    let listen_rx =
        regex::Regex::new(r#"(?m)^[ \t]*listen[ \t]*=[ \t]*("[^"\r\n]*"|'[^'\r\n]*')"#).unwrap();
    let token_rx =
        regex::Regex::new(r#"(?m)^[ \t]*api_access_token[ \t]*=[ \t]*"[^"\r\n]*""#).unwrap();
    let api_mode_rx =
        regex::Regex::new(r"(?m)^[ \t]*api_mode[ \t]*=[ \t]*(?:true|false)[ \t]*$").unwrap();
    let managed_prefix_rx = regex::Regex::new(
        r#"(?m)^([ \t]*managed_config_prefix[ \t]*=[ \t]*")http://127\.0\.0\.1:\d+(")"#,
    )
    .unwrap();
    if !port_rx.is_match(&pref)
        || !listen_rx.is_match(&pref)
        || !token_rx.is_match(&pref)
        || !api_mode_rx.is_match(&pref)
    {
        return Err(AttemptError::Fatal(
            "pref.toml requires listen, port, api_access_token and api_mode entries".into(),
        ));
    }
    let mut token = [0u8; 32];
    rand::rngs::SysRng
        .try_fill_bytes(&mut token)
        .map_err(|e| AttemptError::Fatal(format!("OS random source: {e}")))?;
    let token_hex: String = token.iter().map(|b| format!("{b:02x}")).collect();
    let pref = port_rx.replace_all(&pref, format!("port = {port}"));
    let pref = listen_rx.replace_all(&pref, "listen = \"127.0.0.1\"");
    let pref = token_rx.replace_all(&pref, format!(r#"api_access_token = "{token_hex}""#));
    // api_mode=false registers unauthenticated /get and /getlocal endpoints.
    let pref = api_mode_rx.replace_all(&pref, "api_mode = true");
    let pref = managed_prefix_rx.replace_all(
        &pref,
        format!(r#"${{1}}http://127.0.0.1:{port}${{2}}"#).as_str(),
    );
    std::fs::write(&pref_path, pref.as_bytes()).map_err(|e| AttemptError::Fatal(e.to_string()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&pref_path, std::fs::Permissions::from_mode(0o600));
    }
    let web_dir = work.join("web");
    if web_dir.is_dir() {
        let cfg = format!(
            "window.__SUB_WEB_CONFIG__ = {{ VITE_SUBCONVERTER_DEFAULT_BACKEND: \"http://127.0.0.1:{port}/sub?\", VITE_MYURLS_API: \"\", VITE_CONFIG_UPLOAD_API: \"\" }};\n"
        );
        std::fs::write(web_dir.join("config.js"), cfg)
            .map_err(|e| AttemptError::Fatal(e.to_string()))?;
    }

    let mut child = std::process::Command::new(work.join(bin_name))
        .current_dir(&work)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map_err(|e| AttemptError::Fatal(e.to_string()))?;

    let kill_child = |child: &mut Child| {
        let _ = child.kill();
        let _ = child.wait();
    };
    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_millis(800))
        // Never follow redirects: the token must not be replayed to
        // another origin during the handshake.
        .redirects(0)
        .build();
    let auth_url = format!("http://127.0.0.1:{port}/flushcache?token={token_hex}");
    let version_url = format!("http://127.0.0.1:{port}/version");
    let deadline = Instant::now() + Duration::from_secs(6);
    let mut last_error = String::from("subconverter startup timed out");
    while Instant::now() < deadline {
        match child.try_wait() {
            Ok(Some(_)) => {
                let conflict = crate::util::listener_owner_pids(port)
                    .map(|pids| !pids.is_empty())
                    .unwrap_or(false);
                if conflict {
                    return Err(AttemptError::Conflict(format!(
                        "subconverter loopback port {port} is already in use"
                    )));
                }
                return Err(AttemptError::Fatal("subconverter exited early".into()));
            }
            Ok(None) => {}
            Err(e) => {
                kill_child(&mut child);
                return Err(AttemptError::Fatal(e.to_string()));
            }
        }
        let owners = match crate::util::listener_owner_pids(port) {
            Ok(owners) => owners,
            Err(e) => {
                kill_child(&mut child);
                return Err(AttemptError::Fatal(e));
            }
        };
        if !owners.is_empty() {
            let child_id = child.id();
            if owners.len() != 1 || owners[0] != child_id {
                kill_child(&mut child);
                return Err(AttemptError::Conflict(format!(
                    "subconverter loopback port {port} is already in use"
                )));
            }
            match agent.get(&auth_url).call() {
                Ok(resp) if resp.status() == 200 => {
                    let mut body = String::new();
                    let _ = resp.into_reader().take(64).read_to_string(&mut body);
                    if body.trim() != "done" {
                        kill_child(&mut child);
                        return Err(AttemptError::Fatal(
                            "subconverter authentication handshake failed".into(),
                        ));
                    }
                    match agent.get(&version_url).call() {
                        Ok(resp) if resp.status() == 200 => {
                            if matches!(child.try_wait(), Ok(Some(_))) {
                                return Err(AttemptError::Fatal(
                                    "subconverter exited early".into(),
                                ));
                            }
                            // Re-verify listener ownership after the
                            // authenticated handshake: an impostor that
                            // answered 200 during the race is rejected
                            // before the port is reported ready.
                            reverify_subconverter_owner(port, child.id())?;
                            return Ok(StartedSubconverter {
                                child,
                                port,
                                dir,
                                info: json!({
                                    "running": true,
                                    "port": port,
                                    "url": format!("http://127.0.0.1:{port}/"),
                                    "backend": format!("http://127.0.0.1:{port}/sub?"),
                                }),
                            });
                        }
                        Ok(resp) => {
                            last_error =
                                format!("subconverter /version failed (HTTP {})", resp.status());
                        }
                        Err(ureq::Error::Status(_, _)) => {
                            last_error = "subconverter /version failed".into();
                        }
                        Err(ureq::Error::Transport(_)) => {
                            last_error = "subconverter /version unavailable".into();
                        }
                    }
                }
                Ok(resp) => {
                    kill_child(&mut child);
                    return Err(AttemptError::Fatal(format!(
                        "subconverter authentication handshake failed (HTTP {})",
                        resp.status()
                    )));
                }
                Err(ureq::Error::Status(401 | 403, _)) => {
                    kill_child(&mut child);
                    return Err(AttemptError::Fatal(
                        "subconverter rejected authentication token".into(),
                    ));
                }
                Err(ureq::Error::Status(404, _)) => {
                    kill_child(&mut child);
                    return Err(AttemptError::Fatal(
                        "subconverter does not support authenticated handshake".into(),
                    ));
                }
                Err(ureq::Error::Status(code, _)) => {
                    kill_child(&mut child);
                    return Err(AttemptError::Fatal(format!(
                        "subconverter authentication handshake failed (HTTP {code})"
                    )));
                }
                Err(ureq::Error::Transport(_)) => {
                    // Listener may be created just before the accept loop is ready.
                }
            }
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    kill_child(&mut child);
    Err(AttemptError::Fatal(last_error))
}

/// Post-handshake listener re-verification: the single owner of the loopback
/// port must still be the spawned subconverter process. An impostor that won
/// the ownership race and answered HTTP 200 during the handshake is rejected
/// here, before the port is reported ready.
pub(crate) fn reverify_subconverter_owner(port: u16, pid: u32) -> Result<(), AttemptError> {
    let owners = crate::util::listener_owner_pids(port).map_err(AttemptError::Fatal)?;
    if owners.len() == 1 && owners[0] == pid {
        Ok(())
    } else {
        Err(AttemptError::Conflict(format!(
            "subconverter loopback port {port} is already in use"
        )))
    }
}

pub fn stop(mgr: &SubconverterManager) {
    let mut inner = mgr.inner.lock().unwrap();
    if let Some(child) = &mut inner.child {
        if child.try_wait().map(|s| s.is_none()).unwrap_or(false) {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
    inner.child = None;
    inner.port = 0;
    inner.dir = None;
}

fn copy_tree(src: &Path, dst: &Path) -> Result<(), String> {
    std::fs::create_dir_all(dst).map_err(|e| e.to_string())?;
    let source = crate::util::canonical_path_checked(src).map_err(|e| e.to_string())?;
    if crate::util::canonical_path_checked(dst)
        .map_err(|e| e.to_string())?
        .starts_with(source)
    {
        return Err("subconverter work directory is inside its source".into());
    }
    walk_copy(src, src, dst).map_err(|e| e.to_string())
}

fn walk_copy(root: &Path, src: &Path, dst: &Path) -> io::Result<()> {
    for entry in std::fs::read_dir(src)? {
        let entry = entry?;
        let path = entry.path();
        let rel = path.strip_prefix(root).map_err(io::Error::other)?;
        let target = dst.join(rel);
        if entry.file_type()?.is_dir() {
            std::fs::create_dir_all(&target)?;
            // `dst` stays the original destination root so `rel` keeps mapping
            // onto the mirrored tree.
            walk_copy(root, &path, dst)?;
        } else {
            std::fs::copy(&path, &target)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tmp(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!(
            "cfm-subconv-{tag}-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn status_json_shapes() {
        let mgr = SubconverterManager::new();
        let status = status_json(&mgr, &None);
        assert_eq!(status["running"], json!(false));
        assert_eq!(status["available"], json!(false));
        let fake = Some(PathBuf::from("/nonexistent"));
        let status = status_json(&mgr, &fake);
        assert_eq!(status["available"], json!(true));
        assert_eq!(status["running"], json!(false));
    }

    #[test]
    fn start_requires_assets() {
        let mgr = SubconverterManager::new();
        let home = tmp("home");
        let err = start(&mgr, &home, &None).unwrap_err();
        assert!(err.contains("unavailable"), "{err}");
        assert!(status_json(&mgr, &None)["running"] == json!(false));
    }

    #[test]
    fn failed_start_preserves_existing_files_and_cleans_private_copy() {
        let mgr = SubconverterManager::new();
        let home = tmp("failure");
        let src = home.join("assets");
        let old = home.join("subconverter-run");
        std::fs::create_dir(&old).unwrap();
        std::fs::create_dir(&src).unwrap();
        std::fs::write(old.join("keep"), "keep").unwrap();
        std::fs::write(
            src.join(if cfg!(windows) {
                "subconverter.exe"
            } else {
                "subconverter"
            }),
            "",
        )
        .unwrap();
        std::fs::write(src.join("pref.toml"), "port = 25500").unwrap();
        let err = start(&mgr, &home, &Some(src)).unwrap_err();
        assert!(
            err.contains("listen") || err.contains("api_access_token"),
            "{err}"
        );
        assert!(old.join("keep").is_file());
        assert_eq!(std::fs::read_dir(&home).unwrap().count(), 2);
        assert!(copy_tree(&home, &old).is_err());
        std::fs::remove_dir_all(home).unwrap();
    }

    #[test]
    fn copy_tree_recurses() {
        let src = tmp("src");
        let dst = tmp("dst").join("new");
        std::fs::create_dir_all(src.join("a/b")).unwrap();
        std::fs::write(src.join("pref.toml"), "port = 25500\n").unwrap();
        std::fs::write(src.join("a/x.txt"), "x").unwrap();
        std::fs::write(src.join("a/b/deep.txt"), "deep").unwrap();
        copy_tree(&src, &dst).unwrap();
        assert!(dst.join("pref.toml").is_file());
        assert!(dst.join("a/b/deep.txt").is_file());
    }

    #[test]
    fn post_handshake_reverify_accepts_owner_rejects_impostor() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        // Owner: the current test process.
        assert!(reverify_subconverter_owner(port, std::process::id()).is_ok());
        // Impostor: any other pid.
        assert!(matches!(
            reverify_subconverter_owner(port, std::process::id().wrapping_add(100_000)),
            Err(AttemptError::Conflict(_))
        ));
        drop(listener);
    }

    #[test]
    fn discover_excludes_user_writable_paths() {
        let exe_dir = tmp("exe-dir");
        let dirs = candidate_dirs(&exe_dir);
        for d in &dirs {
            let s = d.to_string_lossy();
            assert!(
                !s.contains("CFW-Subconverter"),
                "unexpected writable path: {s}"
            );
            assert!(
                !s.contains(".local/share/cfw-subconverter")
                    && !s.contains(".local\\share\\cfw-subconverter"),
                "unexpected writable path: {s}"
            );
        }
        assert!(dirs.contains(&exe_dir.join("subconverter")));
        if let Some(parent) = exe_dir.parent() {
            assert!(dirs.contains(&parent.join("subconverter")));
        }
        #[cfg(not(windows))]
        assert!(dirs.contains(&PathBuf::from("/opt/cfw-subconverter")));
        let _ = std::fs::remove_dir_all(&exe_dir);
    }
}
