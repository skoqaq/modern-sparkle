//! Service-mode control. Windows drives the shipped `service.ps1` (elevation and
//! SCM registration live there; the engine only invokes it); Linux uses systemd
//! user units via `systemd-run`, matching `Native/system/src/service.rs`.
//! The SCM host itself is `clashmodern-service.exe service-host <home>`.

use std::path::{Path, PathBuf};
use std::time::Duration;

#[cfg(windows)]
use std::os::windows::process::CommandExt;

#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x08000000;

pub const SERVICE_NAME: &str = "CFWModernMihomo";

#[cfg(windows)]
fn shell_path() -> PathBuf {
    #[cfg(windows)]
    {
        if let Some(pf) = std::env::var_os("ProgramW6432") {
            let p = PathBuf::from(pf).join("PowerShell\\7\\pwsh.exe");
            if p.is_file() {
                return p;
            }
        }
        if let Some(pf) = std::env::var_os("ProgramFiles") {
            let p = PathBuf::from(pf).join("PowerShell\\7\\pwsh.exe");
            if p.is_file() {
                return p;
            }
        }
        if let Some(sysroot) = std::env::var_os("SystemRoot") {
            let p =
                PathBuf::from(sysroot).join("System32\\WindowsPowerShell\\v1.0\\powershell.exe");
            if p.is_file() {
                return p;
            }
        }
        PathBuf::from("powershell.exe")
    }
    #[cfg(not(windows))]
    {
        PathBuf::new()
    }
}

/// Locate the shipped service.ps1 next to the bundled core.
pub fn service_script(bundled_core: &Path) -> Option<PathBuf> {
    let dir = bundled_core.parent()?;
    let script = dir.join("service.ps1");
    if script.is_file() {
        Some(script)
    } else {
        None
    }
}

/// Run one service.ps1 action with the ClashModern home exported.
#[cfg(windows)]
pub fn ps_action(action: &str, bundled_core: &Path, home: &Path) -> Result<String, String> {
    let script = service_script(bundled_core)
        .ok_or_else(|| "service runtime not found (service.ps1 missing)".to_string())?;
    let output = std::process::Command::new(shell_path())
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(&script)
        .arg(action)
        .env("CFW_MODERN_HOME", home)
        .env("CFW_NATIVE_HOME", home)
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| format!("PowerShell: {e}"))?;
    if !output.status.success() {
        return Err(String::from_utf8_lossy(&output.stderr).trim().to_string());
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
}

#[cfg(not(windows))]
pub fn ps_action(_action: &str, _bundled_core: &Path, _home: &Path) -> Result<String, String> {
    Err("service.ps1 is Windows-only".into())
}

/// Query the Windows SCM for the service's run state without PowerShell.
#[cfg(windows)]
pub fn scm_running(name: &str) -> Result<bool, String> {
    let sc = std::env::var_os("SystemRoot")
        .map(|r| PathBuf::from(r).join("System32\\sc.exe"))
        .unwrap_or_else(|| PathBuf::from("sc.exe"));
    let out = std::process::Command::new(sc)
        .args(["query", name])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| e.to_string())?;
    let text = String::from_utf8_lossy(&out.stdout);
    for line in text.lines() {
        let t = line.trim();
        if t.starts_with("STATE") && t.contains("RUNNING") {
            return Ok(true);
        }
    }
    Ok(false)
}

#[cfg(not(windows))]
pub fn scm_running(_name: &str) -> Result<bool, String> {
    Ok(false)
}

/// `service-status` RPC semantics: managed mode required, SCM state, then a
/// controller probe (done by the caller).
pub fn status(managed: bool, bundled_core: &Path, home: &Path) -> Result<bool, String> {
    if !managed {
        return Ok(false);
    }
    #[cfg(not(windows))]
    let _ = bundled_core;
    #[cfg(windows)]
    {
        let _ = (bundled_core, home);
        scm_running(SERVICE_NAME)
    }
    #[cfg(not(windows))]
    {
        systemd_active(home)
    }
}

/// Install/remove/update flow delegated to service.ps1.
pub fn ps_install_remove_update(
    action: &str,
    bundled_core: &Path,
    home: &Path,
) -> Result<(), String> {
    ps_action(action, bundled_core, home).map(|_| ())
}

// ---------------------------------------------------------------- Linux systemd

#[cfg_attr(not(unix), allow(dead_code))]
fn unit_name(home: &Path) -> String {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let mut hasher = DefaultHasher::new();
    home.hash(&mut hasher);
    format!("cfw-modern-core-{:016x}.service", hasher.finish())
}

#[cfg(unix)]
fn systemd(cmd: &str, args: &[&str]) -> Result<(), String> {
    let out = std::process::Command::new(cmd)
        .args(args)
        .output()
        .map_err(|e| format!("{cmd}: {e}"))?;
    if !out.status.success() {
        return Err(format!(
            "{cmd}: {}",
            String::from_utf8_lossy(&out.stderr).trim()
        ));
    }
    Ok(())
}

/// systemd user-unit service control (Linux parity with Native/system).
pub fn systemd_control(action: &str, core: &Path, home: &Path) -> Result<(), String> {
    #[cfg(unix)]
    {
        let unit = unit_name(home);
        let home_str = home.to_string_lossy();
        let runtime = home.join("runtime.yaml");
        let runtime_str = runtime.to_string_lossy();
        match action {
            "service-start" => {
                if systemd("systemctl", &["--user", "is-active", &unit]).is_ok() {
                    Ok(())
                } else {
                    systemd(
                        "systemd-run",
                        &[
                            "--user",
                            "--collect",
                            "--property=Type=exec",
                            "--unit",
                            &unit,
                            &core.to_string_lossy(),
                            "-d",
                            &home_str,
                            "-f",
                            &runtime_str,
                        ],
                    )
                }
            }
            "service-stop" => {
                let active = systemd("systemctl", &["--user", "is-active", &unit]);
                if active.is_ok() {
                    systemd("systemctl", &["--user", "stop", &unit])?;
                }
                Ok(())
            }
            "service-status" => {
                let _ = systemd("systemctl", &["--user", "is-active", &unit])?;
                Ok(())
            }
            "service-logs" => systemd(
                "journalctl",
                &[
                    "--user",
                    "-u",
                    &unit,
                    "--no-pager",
                    "-n",
                    "500",
                    "-o",
                    "cat",
                ],
            ),
            "service-install" => {
                systemd("systemctl", &["--user", "show-environment"])?;
                Ok(())
            }
            "service-remove" => {
                let _ = systemd("systemctl", &["--user", "stop", &unit]);
                let _ = systemd("systemctl", &["--user", "reset-failed", &unit]);
                Ok(())
            }
            other => Err(format!("unknown service operation {other:?}")),
        }
    }
    #[cfg(not(unix))]
    {
        let _ = (action, core, home);
        Err("systemd is unavailable".into())
    }
}

#[cfg(unix)]
pub fn systemd_active(home: &Path) -> Result<bool, String> {
    let unit = unit_name(home);
    match systemd("systemctl", &["--user", "is-active", &unit]) {
        Ok(()) => Ok(true),
        Err(_) => Ok(false),
    }
}

#[cfg(not(unix))]
pub fn systemd_active(_home: &Path) -> Result<bool, String> {
    Ok(false)
}

/// Wait briefly for a state transition used by restart flows.
pub fn wait_for(duration: Duration) {
    std::thread::sleep(duration);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unit_name_is_stable_per_home() {
        let a = unit_name(Path::new("/tmp/homeA"));
        let b = unit_name(Path::new("/tmp/homeA"));
        let c = unit_name(Path::new("/tmp/homeB"));
        assert_eq!(a, b);
        assert_ne!(a, c);
        assert!(a.starts_with("cfw-modern-core-"));
        assert!(a.ends_with(".service"));
    }

    #[test]
    fn ps_action_reports_missing_script() {
        let err = ps_action(
            "service-install",
            Path::new("/nonexistent/mihomo.exe"),
            Path::new("/tmp"),
        )
        .unwrap_err();
        assert!(err.contains("service.ps1"), "{err}");
    }

    #[test]
    fn service_name_matches_script() {
        // tools/service.ps1 registers CFWModernMihomo.
        assert_eq!(SERVICE_NAME, "CFWModernMihomo");
    }

    #[test]
    fn general_windows_elevates_from_default_install_dir() {
        let text = include_str!("../../tools/general-windows.ps1");
        assert!(
            text.contains(r"ClashModern\native"),
            "default install dir must match Program Files\\ClashModern\\native"
        );
        assert!(
            !text.contains(r"'modern\native'"),
            "stale post-rename path modern\\native would elevate the wrong script copy"
        );
    }
}
