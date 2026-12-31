use super::*;

#[cfg(not(windows))]
pub fn control(action: &str, core: &str) -> Result<()> {
    use std::hash::{DefaultHasher, Hash, Hasher};
    let home = PathBuf::from(env::var_os("CFW_NATIVE_HOME").ok_or("missing native home")?);
    let mut hash = DefaultHasher::new();
    home.hash(&mut hash);
    let unit = format!("cfw-native-core-{:016x}.service", hash.finish());
    fn value(s: &Path) -> std::result::Result<&str, &'static str> {
        s.to_str().ok_or("unsupported path encoding")
    }
    match action {
        "service-start" => {
            if command("systemctl", &["--user", "is-active", &unit]).is_err() {
                command(
                    "systemd-run",
                    &[
                        "--user",
                        "--collect",
                        "--property=Type=exec",
                        "--unit",
                        &unit,
                        core,
                        "-d",
                        value(&home)?,
                        "-f",
                        value(&home.join("runtime.yaml"))?,
                    ],
                )?;
            }
        }
        "service-stop" => {
            if command("systemctl", &["--user", "is-active", &unit]).is_ok() {
                command("systemctl", &["--user", "stop", &unit])?;
            }
        }
        "service-status" => println!(
            "{}",
            command("systemctl", &["--user", "is-active", &unit]).is_ok()
        ),
        "service-logs" => println!(
            "{}",
            command(
                "journalctl",
                &[
                    "--user",
                    "-u",
                    &unit,
                    "--no-pager",
                    "-n",
                    "500",
                    "-o",
                    "cat"
                ]
            )?
        ),
        "service-install" => {
            command("systemctl", &["--user", "show-environment"])?;
        }
        "service-remove" => {
            let _ = command("systemctl", &["--user", "stop", &unit]);
            let _ = command("systemctl", &["--user", "reset-failed", &unit]);
        }
        _ => return Err("unknown service operation".into()),
    }
    Ok(())
}

#[cfg(windows)]
mod win {
    use super::*;
    use std::{ffi::OsString, sync::mpsc, time::Duration};
    use windows_service::{
        define_windows_service,
        service::{
            ServiceControl, ServiceControlAccept, ServiceExitCode, ServiceState, ServiceStatus,
            ServiceType,
        },
        service_control_handler::{self, ServiceControlHandlerResult},
        service_dispatcher,
    };
    const NAME: &str = "CFWNativeMihomo";
    define_windows_service!(entry, run);
    // PowerShell 7 is optional on end user machines, so fall back to the inbox shell.
    fn shell() -> PathBuf {
        let modern = env::var_os("ProgramFiles")
            .map(PathBuf::from)
            .map(|base| base.join("PowerShell/7/pwsh.exe"));
        if let Some(path) = modern {
            if path.is_file() {
                return path;
            }
        }
        let legacy = env::var_os("SystemRoot")
            .map(PathBuf::from)
            .map(|root| root.join("System32/WindowsPowerShell/v1.0/powershell.exe"));
        if let Some(path) = legacy {
            if path.is_file() {
                return path;
            }
        }
        PathBuf::from("powershell.exe")
    }
    pub fn host() -> Result<()> {
        service_dispatcher::start(NAME, entry)?;
        Ok(())
    }
    fn run(_: Vec<OsString>) {
        let (tx, rx) = mpsc::channel();
        let handle = match service_control_handler::register(NAME, move |c| match c {
            ServiceControl::Stop | ServiceControl::Shutdown => {
                let _ = tx.send(());
                ServiceControlHandlerResult::NoError
            }
            ServiceControl::Interrogate => ServiceControlHandlerResult::NoError,
            _ => ServiceControlHandlerResult::NotImplemented,
        }) {
            Ok(h) => h,
            Err(_) => return,
        };
        let report = |state, accepts, code| {
            handle.set_service_status(ServiceStatus {
                service_type: ServiceType::OWN_PROCESS,
                current_state: state,
                controls_accepted: accepts,
                exit_code: ServiceExitCode::Win32(code),
                checkpoint: 0,
                wait_hint: Duration::default(),
                process_id: None,
            })
        };
        const MAX_SERVICE_LOG_BYTES: u64 = 8 * 1024 * 1024;
        fn open_service_log(home: &Path) -> std::io::Result<fs::File> {
            let log_path = home.join("service.log");
            if let Ok(meta) = fs::metadata(&log_path) {
                if meta.len() >= MAX_SERVICE_LOG_BYTES {
                    let backup = home.join("service.log.1");
                    let _ = fs::remove_file(&backup);
                    let _ = fs::rename(&log_path, &backup);
                }
            }
            fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(log_path)
        }
        let service_home = env::args_os().nth(2).map(PathBuf::from);
        let result = (|| -> Result<()> {
            let home = service_home.clone().ok_or("missing service home")?;
            let binary = env::current_exe()?.with_file_name("mihomo.exe");
            let log = open_service_log(&home)?;
            let mut core = Command::new(binary)
                .arg("-d")
                .arg(&home)
                .arg("-f")
                .arg(home.join("runtime.yaml"))
                .stdin(std::process::Stdio::null())
                .stdout(log.try_clone()?)
                .stderr(log)
                .spawn()?;
            if let Err(err) = report(
                ServiceState::Running,
                ServiceControlAccept::STOP | ServiceControlAccept::SHUTDOWN,
                0,
            ) {
                let _ = core.kill();
                let _ = core.wait();
                return Err(err.into());
            }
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
        if let Err(ref err) = result {
            if let Some(ref home) = service_home {
                if let Ok(mut log) = open_service_log(home) {
                    use std::io::Write;
                    let _ = writeln!(log, "service error: {err}");
                }
            }
        }
        let _ = report(
            ServiceState::Stopped,
            ServiceControlAccept::empty(),
            if result.is_ok() { 0 } else { 1 },
        );
    }
    pub fn control(action: &str, _: &str) -> Result<()> {
        if action == "service-host" {
            return host();
        }
        if action == "service-status" {
            let sc = env::var_os("SystemRoot")
                .map(PathBuf::from)
                .map(|r| r.join("System32/sc.exe"))
                .unwrap_or_else(|| PathBuf::from("sc.exe"));
            let output = Command::new(sc).args(["query", NAME]).output()?;
            let text = String::from_utf8_lossy(&output.stdout);
            let running = text
                .lines()
                .any(|l| l.trim().starts_with("STATE") && l.contains("RUNNING"));
            println!("{}", running);
            return Ok(());
        }
        let script = env::current_exe()?.with_file_name("service.ps1");
        let output = Command::new(shell())
            .args([
                "-NoProfile",
                "-NonInteractive",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
            ])
            .arg(script)
            .arg(action)
            .output()
            .map_err(|e| format!("PowerShell: {e}"))?;
        if !output.status.success() {
            return Err(String::from_utf8_lossy(&output.stderr)
                .trim()
                .to_string()
                .into());
        }
        print!("{}", String::from_utf8_lossy(&output.stdout));
        Ok(())
    }
}
#[cfg(windows)]
pub use win::control;
