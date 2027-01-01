//! `clashmodern-service.exe` — the Windows SCM host for the `CFWModernMihomo`
//! service (lightweight mode / `detach-service`). Registered by
//! `tools/service.ps1` as `"<exe>" service-host "<home>"`; the service body
//! spawns `mihomo.exe -d <home> -f runtime.yaml` (both files sit beside this
//! executable) and stops it on SCM Stop/Shutdown, mirroring
//! `Native/system/src/service.rs`.
//!
//! Linux is a thin CLI: `service-host <home>` runs mihomo in the foreground;
//! real service management happens through systemd user units driven by the
//! core (`service_ctl.rs`).

#[cfg(any(windows, test))]
const SERVICE_LOG_MAX_BYTES: u64 = 8 * 1024 * 1024;

#[cfg(any(windows, test))]
fn open_service_log(home: &std::path::Path) -> std::io::Result<std::fs::File> {
    let path = home.join("service.log");
    if let Ok(meta) = std::fs::metadata(&path) {
        if meta.len() >= SERVICE_LOG_MAX_BYTES {
            let rotated = home.join("service.log.1");
            let _ = std::fs::remove_file(&rotated);
            let _ = std::fs::rename(&path, &rotated);
        }
    }
    std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
}

#[cfg(any(windows, test))]
fn log_service_error(home: &std::path::Path, msg: &str) {
    use std::io::Write;
    if let Ok(mut f) = open_service_log(home) {
        let _ = writeln!(f, "[clashmodern-service] error: {msg}");
    }
}

#[cfg(windows)]
mod win {
    use std::ffi::OsString;
    use std::path::PathBuf;
    use std::process::Command;
    use std::sync::mpsc;
    use std::time::Duration;
    use windows_service::{
        define_windows_service,
        service::{
            ServiceControl, ServiceControlAccept, ServiceExitCode, ServiceState, ServiceStatus,
            ServiceType,
        },
        service_control_handler::{self, ServiceControlHandlerResult},
        service_dispatcher,
    };

    pub const NAME: &str = "CFWModernMihomo";

    define_windows_service!(ffi_service_main, service_main);

    fn service_main(_args: Vec<OsString>) {
        if let Err(e) = run() {
            if let Some(home) = std::env::args_os().nth(2).map(PathBuf::from) {
                super::log_service_error(&home, &e.to_string());
            }
        }
    }

    fn run() -> Result<(), Box<dyn std::error::Error>> {
        let (tx, rx) = mpsc::channel();
        let handler = service_control_handler::register(NAME, move |control| match control {
            ServiceControl::Stop | ServiceControl::Shutdown => {
                let _ = tx.send(());
                ServiceControlHandlerResult::NoError
            }
            ServiceControl::Interrogate => ServiceControlHandlerResult::NoError,
            _ => ServiceControlHandlerResult::NotImplemented,
        })?;
        let report = |state, accepts, code| {
            handler.set_service_status(ServiceStatus {
                service_type: ServiceType::OWN_PROCESS,
                current_state: state,
                controls_accepted: accepts,
                exit_code: ServiceExitCode::Win32(code),
                checkpoint: 0,
                wait_hint: Duration::default(),
                process_id: None,
            })
        };
        let home = std::env::args_os().nth(2).map(PathBuf::from);
        let result = (|| -> Result<(), Box<dyn std::error::Error>> {
            let home = home.as_ref().ok_or("missing service home")?;
            let binary = std::env::current_exe()?.with_file_name("mihomo.exe");
            let log = super::open_service_log(home)?;
            let mut cmd = Command::new(binary);
            cmd.arg("-d")
                .arg(home)
                .arg("-f")
                .arg(home.join("runtime.yaml"))
                .stdin(std::process::Stdio::null())
                .stdout(log.try_clone()?)
                .stderr(log)
                .envs(super::core_env(home));
            let mut core = cmd.spawn()?;
            report(
                ServiceState::Running,
                ServiceControlAccept::STOP | ServiceControlAccept::SHUTDOWN,
                0,
            )?;
            loop {
                if rx.recv_timeout(Duration::from_millis(150)).is_ok() {
                    let _ = core.kill();
                    core.wait()?;
                    return Ok(());
                }
                if core.try_wait()?.is_some() {
                    return Err("core exited".into());
                }
            }
        })();
        if let (Err(ref e), Some(ref home)) = (&result, &home) {
            super::log_service_error(home, &e.to_string());
        }
        let _ = report(
            ServiceState::Stopped,
            ServiceControlAccept::empty(),
            if result.is_ok() { 0 } else { 1 },
        );
        result
    }

    pub fn host() -> Result<(), Box<dyn std::error::Error>> {
        service_dispatcher::start(NAME, ffi_service_main)?;
        Ok(())
    }
}

fn usage() -> ! {
    eprintln!("usage: clashmodern-service.exe service-host <home>");
    std::process::exit(2)
}

/// Mirror the dashboard's core environment tuning (`engine.rs child_env`):
/// GOGC=50, GODEBUG=madvdontneed=1, and GOMEMLIMIT=<coreMemLimitMb>MiB with 0
/// meaning unlimited (missing/invalid/negative falls back to 64 MiB). The
/// settings file is written by the engine, so a line scan is sufficient.
fn core_env(home: &std::path::Path) -> Vec<(String, String)> {
    let mut mem_limit: i64 = 64;
    if let Ok(text) = std::fs::read_to_string(home.join("settings.yaml")) {
        for line in text.lines() {
            if let Some(rest) = line.strip_prefix("coreMemLimitMb:") {
                if let Ok(v) = rest.trim().parse::<i64>() {
                    mem_limit = if v < 0 { 64 } else { v };
                }
                break;
            }
        }
    }
    let mut env = vec![
        ("GOGC".to_string(), "50".to_string()),
        ("GODEBUG".to_string(), "madvdontneed=1".to_string()),
    ];
    if mem_limit != 0 {
        env.insert(1, ("GOMEMLIMIT".to_string(), format!("{mem_limit}MiB")));
    }
    env
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("service-host") => {
            if args.get(2).map(String::is_empty).unwrap_or(true) {
                usage();
            }
            #[cfg(windows)]
            {
                if let Err(e) = win::host() {
                    eprintln!("service host failed: {e}");
                    std::process::exit(1);
                }
            }
            #[cfg(not(windows))]
            {
                let home = &args[2];
                let binary = std::env::current_exe()
                    .ok()
                    .and_then(|p| p.parent().map(|d| d.join("mihomo")))
                    .unwrap_or_else(|| "mihomo".into());
                let status = std::process::Command::new(binary)
                    .arg("-d")
                    .arg(home)
                    .arg("-f")
                    .arg(std::path::Path::new(home).join("runtime.yaml"))
                    .envs(core_env(std::path::Path::new(home)))
                    .status();
                match status {
                    Ok(s) if s.success() => {}
                    Ok(s) => std::process::exit(s.code().unwrap_or(1)),
                    Err(e) => {
                        eprintln!("mihomo: {e}");
                        std::process::exit(1);
                    }
                }
            }
        }
        Some("detach-service") => {
            // Informational: detach is an RPC on the running engine; the service
            // itself keeps running regardless of the UI process.
            println!("CFWModernMihomo keeps running while the dashboard exits");
        }
        _ => usage(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn core_env_matches_dashboard_tuning() {
        let tmp = std::env::temp_dir().join(format!("cm-svc-env-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();

        // Missing settings.yaml -> default 64 MiB with GOGC/GODEBUG.
        let env = core_env(&tmp);
        assert!(env.iter().any(|(k, v)| k == "GOGC" && v == "50"));
        assert!(env
            .iter()
            .any(|(k, v)| k == "GODEBUG" && v == "madvdontneed=1"));
        assert!(env.iter().any(|(k, v)| k == "GOMEMLIMIT" && v == "64MiB"));

        // 0 = unlimited: GOMEMLIMIT omitted.
        std::fs::write(tmp.join("settings.yaml"), "mode: rule\ncoreMemLimitMb: 0\n").unwrap();
        let env = core_env(&tmp);
        assert!(!env.iter().any(|(k, _)| k == "GOMEMLIMIT"));

        // Explicit limit and negative fallback.
        std::fs::write(tmp.join("settings.yaml"), "coreMemLimitMb: 96\n").unwrap();
        let env = core_env(&tmp);
        assert!(env.iter().any(|(k, v)| k == "GOMEMLIMIT" && v == "96MiB"));
        std::fs::write(tmp.join("settings.yaml"), "coreMemLimitMb: -5\n").unwrap();
        let env = core_env(&tmp);
        assert!(env.iter().any(|(k, v)| k == "GOMEMLIMIT" && v == "64MiB"));

        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn service_log_appends_and_rotates_at_8_mib() {
        let tmp = std::env::temp_dir().join(format!("cm-svc-log-test-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&tmp);
        std::fs::create_dir_all(&tmp).unwrap();

        log_service_error(&tmp, "first error");
        log_service_error(&tmp, "second error");
        let text = std::fs::read_to_string(tmp.join("service.log")).unwrap();
        assert!(text.contains("first error") && text.contains("second error"));

        // Exceed 8 MiB threshold and verify rotation to service.log.1.
        let big = vec![b'x'; SERVICE_LOG_MAX_BYTES as usize];
        std::fs::write(tmp.join("service.log"), &big).unwrap();
        log_service_error(&tmp, "after rotate");
        assert!(tmp.join("service.log.1").is_file());
        let rotated = std::fs::read_to_string(tmp.join("service.log")).unwrap();
        assert!(rotated.contains("after rotate"));
        assert!(rotated.len() < 1024);

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
