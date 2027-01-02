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

// SEC-09: service logs live under %ProgramData%\ModernSparkle\<Product>\Service\Logs,
// owned by SYSTEM/Administrators with inherited access removed. Redaction and
// rotation are shared by the host lifecycle/error log and the piped core output.
#[cfg(any(windows, test))]
mod logging {
    use std::fs::{self, File, OpenOptions};
    use std::io::{self, Read, Write};
    use std::path::{Path, PathBuf};
    use std::sync::{Arc, Mutex};
    use std::thread::JoinHandle;

    pub const PRODUCT: &str = "ClashModern";
    pub const LOG_FILE: &str = "service.log";
    pub const MAX_BYTES: u64 = 10 * 1024 * 1024;
    pub const ARCHIVES: u32 = 5;

    pub fn service_log_dir_in(program_data: &Path, product: &str) -> PathBuf {
        program_data
            .join("ModernSparkle")
            .join(product)
            .join("Service")
            .join("Logs")
    }

    pub fn program_data_root() -> io::Result<PathBuf> {
        let base = std::env::var_os("ProgramData")
            .filter(|value| !value.is_empty())
            .ok_or_else(|| io::Error::new(io::ErrorKind::NotFound, "ProgramData is not set"))?;
        let path = PathBuf::from(base);
        if !path.is_absolute() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "ProgramData must be an absolute path",
            ));
        }
        Ok(path)
    }

    fn starts_with_ignore_ascii_case(hay: &[u8], needle: &[u8]) -> bool {
        hay.len() >= needle.len()
            && hay[..needle.len()]
                .iter()
                .zip(needle)
                .all(|(a, b)| a.eq_ignore_ascii_case(b))
    }

    fn redact_urls(input: &str) -> String {
        let bytes = input.as_bytes();
        let mut out = String::with_capacity(input.len());
        let mut last = 0usize;
        let mut i = 0usize;
        while i < bytes.len() {
            let rest = &bytes[i..];
            if starts_with_ignore_ascii_case(rest, b"https://")
                || starts_with_ignore_ascii_case(rest, b"http://")
            {
                let mut end = i;
                while end < bytes.len() {
                    let b = bytes[end];
                    if b.is_ascii_whitespace()
                        || matches!(
                            b,
                            b'"' | b'\'' | b'`' | b'<' | b'>' | b')' | b']' | b'}' | b','
                        )
                    {
                        break;
                    }
                    end += 1;
                }
                out.push_str(&input[last..i]);
                out.push_str("[REDACTED_URL]");
                last = end;
                i = end;
                continue;
            }
            i += 1;
        }
        out.push_str(&input[last..]);
        out
    }

    fn is_key_char(b: u8) -> bool {
        b.is_ascii_alphanumeric() || b == b'_' || b == b'-'
    }

    fn is_sensitive_key(key: &str) -> bool {
        let lower = key.to_ascii_lowercase();
        matches!(
            lower.as_str(),
            "password"
                | "passwd"
                | "pass"
                | "pwd"
                | "secret"
                | "token"
                | "access_token"
                | "refresh_token"
                | "id_token"
                | "api_key"
                | "apikey"
                | "api-key"
                | "secret_key"
                | "secret-key"
                | "authorization"
                | "proxy-authorization"
                | "auth"
                | "bearer"
                | "cookie"
                | "set-cookie"
                | "session"
                | "private_key"
                | "privatekey"
        ) || lower.ends_with("_token")
            || lower.ends_with("-token")
            || lower.ends_with("_secret")
            || lower.ends_with("-secret")
            || lower.ends_with("_password")
            || lower.ends_with("-password")
    }

    fn redact_keys(input: &str) -> String {
        let bytes = input.as_bytes();
        let mut out = String::with_capacity(input.len());
        let mut last = 0usize;
        let mut i = 0usize;
        while i < bytes.len() {
            if !is_key_char(bytes[i]) || (i > 0 && is_key_char(bytes[i - 1])) {
                i += 1;
                continue;
            }
            let key_start = i;
            let mut key_end = i;
            while key_end < bytes.len() && is_key_char(bytes[key_end]) {
                key_end += 1;
            }
            let key = &input[key_start..key_end];
            let lower = key.to_ascii_lowercase();
            if !is_sensitive_key(key) {
                i = key_end;
                continue;
            }
            let mut p = key_end;
            if p < bytes.len() && matches!(bytes[p], b'"' | b'\'') {
                p += 1;
            }
            while p < bytes.len() && (bytes[p] == b' ' || bytes[p] == b'\t') {
                p += 1;
            }
            let has_sep = if p < bytes.len() && matches!(bytes[p], b':' | b'=') {
                p += 1;
                true
            } else {
                lower == "bearer" && p > key_end
            };
            if !has_sep {
                i = key_end;
                continue;
            }
            while p < bytes.len() && (bytes[p] == b' ' || bytes[p] == b'\t') {
                p += 1;
            }
            if p >= bytes.len() {
                i = key_end;
                continue;
            }
            let quote = matches!(bytes[p], b'"' | b'\'');
            let (value_start, value_end) = if quote {
                let q = bytes[p];
                let start = p + 1;
                let mut end = start;
                while end < bytes.len() && bytes[end] != q {
                    if bytes[end] == b'\\' && end + 1 < bytes.len() {
                        end += 2;
                    } else {
                        end += 1;
                    }
                }
                (start, end.min(bytes.len()))
            } else {
                let start = p;
                let mut end = p;
                let is_auth = lower == "authorization" || lower == "proxy-authorization";
                while end < bytes.len() {
                    let b = bytes[end];
                    if matches!(
                        b,
                        b'\r' | b'\n' | b',' | b';' | b'&' | b'"' | b'\'' | b')' | b']' | b'}'
                    ) {
                        break;
                    }
                    if !is_auth && b.is_ascii_whitespace() {
                        break;
                    }
                    end += 1;
                }
                (start, end)
            };
            if value_end <= value_start {
                i = key_end;
                continue;
            }
            out.push_str(&input[last..value_start]);
            out.push_str("[REDACTED]");
            last = value_end;
            i = if quote {
                (value_end + 1).min(bytes.len())
            } else {
                value_end
            };
        }
        out.push_str(&input[last..]);
        out
    }

    pub fn redact_sensitive(input: &str) -> String {
        let urls = redact_urls(input);
        redact_keys(&urls)
    }

    fn path_exists_no_follow(path: &Path) -> io::Result<bool> {
        match fs::symlink_metadata(path) {
            Ok(_) => Ok(true),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
            Err(e) => Err(e),
        }
    }

    #[cfg(windows)]
    fn validate_log_path(path: &Path) -> io::Result<()> {
        super::winsec::validate_file_path(path)
    }

    #[cfg(not(windows))]
    fn validate_log_path(path: &Path) -> io::Result<()> {
        let meta = fs::symlink_metadata(path)?;
        if meta.file_type().is_symlink() || !meta.is_file() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "unsafe log file type",
            ));
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if meta.nlink() != 1 {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "log file has hard links",
                ));
            }
        }
        Ok(())
    }

    #[cfg(windows)]
    fn validate_open_log_file(file: &File) -> io::Result<()> {
        super::winsec::validate_open_file(file)
    }

    #[cfg(not(windows))]
    fn validate_open_log_file(file: &File) -> io::Result<()> {
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if file.metadata()?.nlink() != 1 {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "log file has hard links",
                ));
            }
        }
        Ok(())
    }

    fn open_append_checked(path: &Path) -> io::Result<File> {
        if path_exists_no_follow(path)? {
            validate_log_path(path)?;
        }
        let file = OpenOptions::new().create(true).append(true).open(path)?;
        validate_open_log_file(&file)?;
        Ok(file)
    }

    struct LogState {
        file: Option<File>,
        size: u64,
    }

    pub struct ServiceLog {
        dir: PathBuf,
        file_name: &'static str,
        state: Mutex<LogState>,
    }

    impl ServiceLog {
        pub fn new_unchecked(dir: PathBuf, file_name: &'static str) -> io::Result<Self> {
            let log = Self {
                dir,
                file_name,
                state: Mutex::new(LogState {
                    file: None,
                    size: 0,
                }),
            };
            {
                let mut guard = log.state.lock().unwrap_or_else(|e| e.into_inner());
                log.open_locked(&mut guard)?;
            }
            Ok(log)
        }

        pub fn path(&self) -> PathBuf {
            self.dir.join(self.file_name)
        }

        pub fn archive_path(&self, index: u32) -> PathBuf {
            self.dir.join(format!("{}.{}", self.file_name, index))
        }

        fn open_locked(&self, state: &mut LogState) -> io::Result<()> {
            let active = self.path();
            if path_exists_no_follow(&active)? {
                validate_log_path(&active)?;
                let len = fs::metadata(&active)?.len();
                if len >= MAX_BYTES {
                    self.rotate_locked(state)?;
                }
            }
            let file = open_append_checked(&active)?;
            state.size = file.metadata()?.len();
            state.file = Some(file);
            Ok(())
        }

        fn rotate_locked(&self, state: &mut LogState) -> io::Result<()> {
            state.file = None;
            let active = self.path();
            if path_exists_no_follow(&active)? {
                validate_log_path(&active)?;
            }
            for index in 1..=ARCHIVES {
                let path = self.archive_path(index);
                if path_exists_no_follow(&path)? {
                    validate_log_path(&path)?;
                }
            }
            let oldest = self.archive_path(ARCHIVES);
            if path_exists_no_follow(&oldest)? {
                fs::remove_file(&oldest)?;
            }
            for index in (1..ARCHIVES).rev() {
                let src = self.archive_path(index);
                if !path_exists_no_follow(&src)? {
                    continue;
                }
                let dst = self.archive_path(index + 1);
                if path_exists_no_follow(&dst)? {
                    fs::remove_file(&dst)?;
                }
                fs::rename(&src, &dst)?;
            }
            if path_exists_no_follow(&active)? {
                fs::rename(&active, self.archive_path(1))?;
            }
            Ok(())
        }

        pub fn write_line(&self, line: &str) -> io::Result<()> {
            let mut text = redact_sensitive(line);
            if !text.ends_with('\n') {
                text.push('\n');
            }
            self.write_bytes(text.as_bytes())
        }

        pub fn write_bytes(&self, bytes: &[u8]) -> io::Result<()> {
            let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if guard.file.is_none() {
                self.open_locked(&mut guard)?;
            }
            if guard.size > 0 && guard.size.saturating_add(bytes.len() as u64) > MAX_BYTES {
                self.rotate_locked(&mut guard)?;
                self.open_locked(&mut guard)?;
            }
            let file = guard
                .file
                .as_mut()
                .ok_or_else(|| io::Error::other("service log is not open"))?;
            file.write_all(bytes)?;
            file.flush()?;
            guard.size = guard.size.saturating_add(bytes.len() as u64);
            Ok(())
        }
    }

    pub fn spawn_log_reader<R: Read + Send + 'static>(
        reader: R,
        log: Arc<ServiceLog>,
    ) -> JoinHandle<()> {
        std::thread::spawn(move || pump_reader(reader, log))
    }

    pub fn pump_reader<R: Read>(mut reader: R, log: Arc<ServiceLog>) {
        const MAX_LINE: usize = 64 * 1024;
        let mut buf = [0u8; 8192];
        let mut line: Vec<u8> = Vec::new();
        let mut truncated = false;
        loop {
            let n = match reader.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            };
            for &byte in &buf[..n] {
                if byte == b'\n' {
                    flush_log_line(&mut line, &mut truncated, &log);
                } else if byte != b'\r' {
                    if line.len() < MAX_LINE {
                        line.push(byte);
                    } else {
                        truncated = true;
                    }
                }
            }
        }
        flush_log_line(&mut line, &mut truncated, &log);
    }

    fn flush_log_line(line: &mut Vec<u8>, truncated: &mut bool, log: &ServiceLog) {
        if line.is_empty() && !*truncated {
            return;
        }
        let mut text = String::from_utf8_lossy(line).into_owned();
        if *truncated {
            text.push_str(" ... [truncated]");
        }
        let _ = log.write_line(&text);
        line.clear();
        *truncated = false;
    }
}

#[cfg(windows)]
mod winsec {
    use std::ffi::c_void;
    use std::fs::{self, File};
    use std::io;
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::fs::MetadataExt;
    use std::os::windows::io::AsRawHandle;
    use std::path::{Path, PathBuf};
    use std::ptr;

    const SE_FILE_OBJECT: i32 = 1;
    const OWNER_SECURITY_INFORMATION: u32 = 0x1;
    const DACL_SECURITY_INFORMATION: u32 = 0x4;
    const SE_DACL_PROTECTED: u16 = 0x1000;
    const ACL_SIZE_INFORMATION_CLASS: i32 = 2;
    const ACCESS_ALLOWED_ACE_TYPE: u8 = 0;
    const INHERITED_ACE: u8 = 0x10;
    const FILE_ALL_ACCESS: u32 = 0x001F_01FF;
    const GENERIC_ALL: u32 = 0x1000_0000;
    // FILE_GENERIC_READ | FILE_EXECUTE: what icacls (OI)(CI)RX grants to Users.
    const USERS_SID: &str = "S-1-5-32-545";
    const USERS_READ_MASK: u32 = 0x0012_00A9;
    const PROTECTED_DACL_SECURITY_INFORMATION: u32 = 0x8000_0000;
    const SDDL_REVISION_1: u32 = 1;
    // SYSTEM/Administrators full control, Users read+execute only; exact protected DACL.
    const SECURE_DIRECTORY_SDDL: &str = "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200A9;;;BU)";
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    const FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10;
    const FILE_READ_ATTRIBUTES: u32 = 0x80;
    const FILE_SHARE_READ: u32 = 1;
    const FILE_SHARE_WRITE: u32 = 2;
    const FILE_SHARE_DELETE: u32 = 4;
    const OPEN_EXISTING: u32 = 3;
    const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000;
    const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;

    type Sid = c_void;
    type Acl = c_void;
    type Psd = c_void;

    #[repr(C)]
    struct AclSizeInformation {
        ace_count: u32,
        acl_bytes_in_use: u32,
        acl_bytes_free: u32,
    }

    #[repr(C)]
    struct AceHeader {
        ace_type: u8,
        ace_flags: u8,
        ace_size: u16,
    }

    #[repr(C)]
    struct FileTime {
        low: u32,
        high: u32,
    }

    #[repr(C)]
    struct ByHandleFileInformation {
        file_attributes: u32,
        creation_time: FileTime,
        last_access_time: FileTime,
        last_write_time: FileTime,
        volume_serial_number: u32,
        file_size_high: u32,
        file_size_low: u32,
        number_of_links: u32,
        file_index_high: u32,
        file_index_low: u32,
    }

    #[link(name = "advapi32")]
    extern "system" {
        fn GetNamedSecurityInfoW(
            p_object_name: *const u16,
            object_type: i32,
            security_info: u32,
            ppsid_owner: *mut *mut Sid,
            ppsid_group: *mut *mut Sid,
            ppdacl: *mut *mut Acl,
            ppsacl: *mut *mut Acl,
            ppsecurity_descriptor: *mut *mut Psd,
        ) -> u32;
        fn GetSecurityDescriptorControl(
            p_security_descriptor: *mut Psd,
            p_control: *mut u16,
            p_revision: *mut u32,
        ) -> i32;
        fn GetAclInformation(
            p_acl: *mut Acl,
            p_acl_information: *mut c_void,
            n_acl_information_length: u32,
            acl_information_class: i32,
        ) -> i32;
        fn GetAce(p_acl: *mut Acl, ace_index: u32, p_ace: *mut *mut c_void) -> i32;
        fn EqualSid(p_sid1: *mut Sid, p_sid2: *mut Sid) -> i32;
        fn ConvertStringSidToSidW(string_sid: *const u16, sid: *mut *mut Sid) -> i32;
        fn ConvertStringSecurityDescriptorToSecurityDescriptorW(
            string_security_descriptor: *const u16,
            string_sd_revision: u32,
            security_descriptor: *mut *mut Psd,
            security_descriptor_size: *mut u32,
        ) -> i32;
        fn GetSecurityDescriptorDacl(
            p_security_descriptor: *mut Psd,
            lpb_dacl_present: *mut i32,
            p_dacl: *mut *mut Acl,
            lpb_dacl_defaulted: *mut i32,
        ) -> i32;
        fn SetNamedSecurityInfoW(
            p_object_name: *mut u16,
            object_type: i32,
            security_info: u32,
            psid_owner: *mut Sid,
            psid_group: *mut Sid,
            p_dacl: *mut Acl,
            p_sacl: *mut Acl,
        ) -> u32;
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn LocalFree(h_mem: *mut c_void) -> *mut c_void;
        fn CreateFileW(
            lp_file_name: *const u16,
            dw_desired_access: u32,
            dw_share_mode: u32,
            lp_security_attributes: *mut c_void,
            dw_creation_disposition: u32,
            dw_flags_and_attributes: u32,
            h_template_file: *mut c_void,
        ) -> *mut c_void;
        fn GetFileInformationByHandle(
            h_file: *mut c_void,
            lp_file_information: *mut ByHandleFileInformation,
        ) -> i32;
        fn CloseHandle(h_object: *mut c_void) -> i32;
    }

    struct SdGuard(*mut Psd);

    impl Drop for SdGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    LocalFree(self.0);
                }
            }
        }
    }

    struct OwnedSid(*mut Sid);

    impl OwnedSid {
        fn parse(text: &str) -> io::Result<Self> {
            let wide: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
            let mut sid: *mut Sid = ptr::null_mut();
            let ok = unsafe { ConvertStringSidToSidW(wide.as_ptr(), &mut sid) };
            if ok == 0 || sid.is_null() {
                return Err(io::Error::last_os_error());
            }
            Ok(Self(sid))
        }
    }

    impl Drop for OwnedSid {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    LocalFree(self.0);
                }
            }
        }
    }

    fn wide_path(path: &Path) -> io::Result<Vec<u16>> {
        let mut wide: Vec<u16> = path.as_os_str().encode_wide().collect();
        if wide.is_empty() || wide.contains(&0) {
            return Err(io::Error::new(io::ErrorKind::InvalidInput, "invalid path"));
        }
        wide.push(0);
        Ok(wide)
    }

    fn unsafe_path(message: &str) -> io::Error {
        io::Error::new(io::ErrorKind::PermissionDenied, message)
    }

    // Test hook: validate only the DACL ACE walk. The full check also requires
    // a SYSTEM/Administrators owner, which temp fixtures created by an
    // unprivileged test process cannot have.
    #[cfg(test)]
    pub(super) fn validate_dir_aces_for_test(dir: &Path) -> io::Result<()> {
        let wide = wide_path(dir)?;
        let mut dacl: *mut Acl = ptr::null_mut();
        let mut sd: *mut Psd = ptr::null_mut();
        let rc = unsafe {
            GetNamedSecurityInfoW(
                wide.as_ptr(),
                SE_FILE_OBJECT,
                DACL_SECURITY_INFORMATION,
                ptr::null_mut(),
                ptr::null_mut(),
                &mut dacl,
                ptr::null_mut(),
                &mut sd,
            )
        };
        if rc != 0 {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
        let _guard = SdGuard(sd);
        if dacl.is_null() {
            return Err(unsafe_path("service log directory has no DACL"));
        }
        validate_dacl_aces(dacl)
    }

    pub(super) fn apply_secure_acl(dir: &Path) -> io::Result<()> {
        apply_secure_acl_sddl(dir, SECURE_DIRECTORY_SDDL)
    }

    #[cfg(test)]
    pub(super) fn apply_secure_acl_sddl_for_test(dir: &Path, sddl: &str) -> io::Result<()> {
        apply_secure_acl_sddl(dir, sddl)
    }

    fn apply_secure_acl_sddl(dir: &Path, sddl: &str) -> io::Result<()> {
        let mut wide = wide_path(dir)?;
        let sddl_wide: Vec<u16> = sddl.encode_utf16().chain(Some(0)).collect();
        let mut sd: *mut Psd = ptr::null_mut();
        let ok = unsafe {
            ConvertStringSecurityDescriptorToSecurityDescriptorW(
                sddl_wide.as_ptr(),
                SDDL_REVISION_1,
                &mut sd,
                ptr::null_mut(),
            )
        };
        if ok == 0 || sd.is_null() {
            return Err(io::Error::last_os_error());
        }
        let _guard = SdGuard(sd);
        let mut present: i32 = 0;
        let mut dacl: *mut Acl = ptr::null_mut();
        let mut defaulted: i32 = 0;
        if unsafe { GetSecurityDescriptorDacl(sd, &mut present, &mut dacl, &mut defaulted) } == 0
            || present == 0
            || dacl.is_null()
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "failed to build service log directory DACL",
            ));
        }
        let rc = unsafe {
            SetNamedSecurityInfoW(
                wide.as_mut_ptr(),
                SE_FILE_OBJECT,
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
                ptr::null_mut(),
                ptr::null_mut(),
                dacl,
                ptr::null_mut(),
            )
        };
        if rc != 0 {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
        Ok(())
    }

    pub(super) fn validate_secure_dir(dir: &Path) -> io::Result<()> {
        let wide = wide_path(dir)?;
        let mut owner: *mut Sid = ptr::null_mut();
        let mut dacl: *mut Acl = ptr::null_mut();
        let mut sd: *mut Psd = ptr::null_mut();
        let rc = unsafe {
            GetNamedSecurityInfoW(
                wide.as_ptr(),
                SE_FILE_OBJECT,
                OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                &mut owner,
                ptr::null_mut(),
                &mut dacl,
                ptr::null_mut(),
                &mut sd,
            )
        };
        if rc != 0 {
            return Err(io::Error::from_raw_os_error(rc as i32));
        }
        let _guard = SdGuard(sd);
        if owner.is_null() || dacl.is_null() {
            return Err(unsafe_path("service log directory has no owner or DACL"));
        }
        let system = OwnedSid::parse("S-1-5-18")?;
        let admins = OwnedSid::parse("S-1-5-32-544")?;
        let owner_trusted =
            unsafe { EqualSid(owner, system.0) != 0 || EqualSid(owner, admins.0) != 0 };
        if !owner_trusted {
            return Err(unsafe_path("service log directory owner is not trusted"));
        }
        let mut control: u16 = 0;
        let mut revision: u32 = 0;
        if unsafe { GetSecurityDescriptorControl(sd, &mut control, &mut revision) } == 0 {
            return Err(io::Error::last_os_error());
        }
        if control & SE_DACL_PROTECTED == 0 {
            return Err(unsafe_path("service log directory DACL is not protected"));
        }
        validate_dacl_aces(dacl)
    }

    fn validate_dacl_aces(dacl: *mut Acl) -> io::Result<()> {
        let system = OwnedSid::parse("S-1-5-18")?;
        let admins = OwnedSid::parse("S-1-5-32-544")?;
        let users = OwnedSid::parse(USERS_SID)?;
        let mut info = AclSizeInformation {
            ace_count: 0,
            acl_bytes_in_use: 0,
            acl_bytes_free: 0,
        };
        if unsafe {
            GetAclInformation(
                dacl,
                (&mut info as *mut AclSizeInformation).cast(),
                std::mem::size_of::<AclSizeInformation>() as u32,
                ACL_SIZE_INFORMATION_CLASS,
            )
        } == 0
        {
            return Err(io::Error::last_os_error());
        }
        let mut has_system = false;
        let mut has_admins = false;
        for index in 0..info.ace_count {
            let mut ace_ptr: *mut c_void = ptr::null_mut();
            if unsafe { GetAce(dacl, index, &mut ace_ptr) } == 0 || ace_ptr.is_null() {
                return Err(unsafe_path("service log directory has an invalid DACL"));
            }
            let header = unsafe { ptr::read_unaligned(ace_ptr as *const AceHeader) };
            if header.ace_type != ACCESS_ALLOWED_ACE_TYPE {
                return Err(unsafe_path("service log directory has an unexpected ACE"));
            }
            if header.ace_flags & INHERITED_ACE != 0 {
                return Err(unsafe_path("service log directory has inherited ACEs"));
            }
            let ace_size = header.ace_size as usize;
            const SID_OFFSET: usize = 8;
            if ace_size < SID_OFFSET + 8 {
                return Err(unsafe_path("service log directory has a truncated ACE"));
            }
            let mask = unsafe { ptr::read_unaligned((ace_ptr as *const u8).add(4) as *const u32) };
            let sid_raw = unsafe { (ace_ptr as *const u8).add(SID_OFFSET) };
            let revision = unsafe { *sid_raw };
            let sub_count = unsafe { *sid_raw.add(1) } as usize;
            if revision != 1 || sub_count > 15 || ace_size < SID_OFFSET + 8 + sub_count * 4 {
                return Err(unsafe_path("service log directory has an invalid SID"));
            }
            let sid = sid_raw as *mut Sid;
            let is_system = unsafe { EqualSid(sid, system.0) != 0 };
            let is_admins = unsafe { EqualSid(sid, admins.0) != 0 };
            if is_system || is_admins {
                if (mask & FILE_ALL_ACCESS) != FILE_ALL_ACCESS && (mask & GENERIC_ALL) == 0 {
                    return Err(unsafe_path(
                        "service log directory trusted ACE is not full control",
                    ));
                }
                if is_system {
                    has_system = true;
                } else {
                    has_admins = true;
                }
            } else {
                // Normal users may hold an explicit read-only ACE so the GUI can
                // display service logs; any write or untrusted access is rejected.
                if unsafe { EqualSid(sid, users.0) } == 0
                    || mask == 0
                    || (mask & !USERS_READ_MASK) != 0
                {
                    return Err(unsafe_path(
                        "service log directory grants write or untrusted access",
                    ));
                }
            }
        }
        if !has_system || !has_admins {
            return Err(unsafe_path(
                "service log directory is missing SYSTEM or Administrators control",
            ));
        }
        Ok(())
    }

    pub fn ensure_secure_dir(program_data: &Path, product: &str) -> io::Result<PathBuf> {
        let base_meta = fs::symlink_metadata(program_data)?;
        if base_meta.file_type().is_symlink()
            || base_meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
            || !base_meta.is_dir()
        {
            return Err(unsafe_path("ProgramData is not a safe directory"));
        }
        let mut current = program_data.to_path_buf();
        for part in ["ModernSparkle", product, "Service", "Logs"] {
            current.push(part);
            match fs::symlink_metadata(&current) {
                Ok(meta) => {
                    if meta.file_type().is_symlink()
                        || meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
                    {
                        return Err(unsafe_path("service log path is a reparse point"));
                    }
                    if !meta.is_dir() {
                        return Err(unsafe_path("service log path is not a directory"));
                    }
                    validate_secure_dir(&current)?;
                }
                Err(e) if e.kind() == io::ErrorKind::NotFound => {
                    fs::create_dir(&current)?;
                    if let Err(err) =
                        apply_secure_acl(&current).and_then(|_| validate_secure_dir(&current))
                    {
                        let _ = fs::remove_dir(&current);
                        return Err(err);
                    }
                }
                Err(e) => return Err(e),
            }
        }
        Ok(super::logging::service_log_dir_in(program_data, product))
    }

    fn validate_file_information(info: &ByHandleFileInformation) -> io::Result<()> {
        if info.file_attributes & FILE_ATTRIBUTE_REPARSE_POINT != 0 {
            return Err(unsafe_path("service log file is a reparse point"));
        }
        if info.file_attributes & FILE_ATTRIBUTE_DIRECTORY != 0 {
            return Err(unsafe_path("service log file is a directory"));
        }
        if info.number_of_links != 1 {
            return Err(unsafe_path("service log file has hard links"));
        }
        Ok(())
    }

    pub fn validate_file_path(path: &Path) -> io::Result<()> {
        let wide = wide_path(path)?;
        let handle = unsafe {
            CreateFileW(
                wide.as_ptr(),
                FILE_READ_ATTRIBUTES,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                ptr::null_mut(),
                OPEN_EXISTING,
                FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                ptr::null_mut(),
            )
        };
        if handle.is_null() || handle as isize == -1 {
            return Err(io::Error::last_os_error());
        }
        let mut info: ByHandleFileInformation = unsafe { std::mem::zeroed() };
        let ok = unsafe { GetFileInformationByHandle(handle, &mut info) };
        let error = io::Error::last_os_error();
        unsafe {
            CloseHandle(handle);
        }
        if ok == 0 {
            return Err(error);
        }
        validate_file_information(&info)
    }

    pub fn validate_open_file(file: &File) -> io::Result<()> {
        let mut info: ByHandleFileInformation = unsafe { std::mem::zeroed() };
        let handle = file.as_raw_handle();
        if unsafe { GetFileInformationByHandle(handle, &mut info) } == 0 {
            return Err(io::Error::last_os_error());
        }
        validate_file_information(&info)
    }
}

#[cfg(windows)]
mod eventlog {
    use std::ffi::c_void;

    pub const INFO: u16 = 0x0004;
    pub const ERROR: u16 = 0x0001;

    #[link(name = "advapi32")]
    extern "system" {
        fn RegisterEventSourceW(
            lp_unc_server_name: *const u16,
            lp_source_name: *const u16,
        ) -> *mut c_void;
        fn DeregisterEventSource(h_event_log: *mut c_void) -> i32;
        fn ReportEventW(
            h_event_log: *mut c_void,
            w_type: u16,
            w_category: u16,
            dw_event_id: u32,
            lp_user_sid: *mut c_void,
            w_num_strings: u16,
            dw_data_size: u32,
            lp_strings: *const *const u16,
            lp_raw_data: *mut c_void,
        ) -> i32;
    }

    pub fn report(source: &str, event_type: u16, event_id: u32, message: &str) {
        let redacted = super::logging::redact_sensitive(message);
        let limited: String = redacted.chars().take(1024).collect();
        let source_wide: Vec<u16> = source.encode_utf16().chain(Some(0)).collect();
        let message_wide: Vec<u16> = limited.encode_utf16().chain(Some(0)).collect();
        let strings = [message_wide.as_ptr()];
        unsafe {
            let handle = RegisterEventSourceW(std::ptr::null(), source_wide.as_ptr());
            if !handle.is_null() {
                ReportEventW(
                    handle,
                    event_type,
                    0,
                    event_id,
                    std::ptr::null_mut(),
                    1,
                    0,
                    strings.as_ptr(),
                    std::ptr::null_mut(),
                );
                DeregisterEventSource(handle);
            }
        }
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

#[cfg(windows)]
mod win {
    use super::eventlog;
    use super::logging::{self, spawn_log_reader, ServiceLog, LOG_FILE, PRODUCT};
    use super::winsec;
    use std::ffi::{c_void, OsString};
    use std::os::windows::io::AsRawHandle;
    use std::path::PathBuf;
    use std::process::{Child, Command, Stdio};
    use std::sync::{mpsc, Arc};
    use std::time::Duration;

    const JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS: i32 = 9;
    const JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE: u32 = 0x2000;

    #[repr(C)]
    struct IoCounters {
        read_operation_count: u64,
        write_operation_count: u64,
        other_operation_count: u64,
        read_transfer_count: u64,
        write_transfer_count: u64,
        other_transfer_count: u64,
    }

    #[repr(C)]
    struct JobObjectBasicLimitInformation {
        per_process_user_time_limit: i64,
        per_job_user_time_limit: i64,
        limit_flags: u32,
        minimum_working_set_size: usize,
        maximum_working_set_size: usize,
        active_process_limit: u32,
        affinity: usize,
        priority_class: u32,
        scheduling_class: u32,
    }

    #[repr(C)]
    struct JobObjectExtendedLimitInformation {
        basic_limit_information: JobObjectBasicLimitInformation,
        io_info: IoCounters,
        process_memory_limit: usize,
        job_memory_limit: usize,
        peak_process_memory_used: usize,
        peak_job_memory_used: usize,
    }

    #[link(name = "kernel32")]
    extern "system" {
        fn CreateJobObjectW(security_attributes: *mut c_void, name: *const u16) -> *mut c_void;
        fn SetInformationJobObject(
            job: *mut c_void,
            info_class: i32,
            info: *const c_void,
            info_length: u32,
        ) -> i32;
        fn AssignProcessToJobObject(job: *mut c_void, process: *mut c_void) -> i32;
        fn CloseHandle(handle: *mut c_void) -> i32;
    }

    /// Kill-on-close Job Object: when the service host dies (crash, SCM kill,
    /// forced termination), the OS closes the handle and terminates mihomo too.
    struct JobGuard(*mut c_void);

    impl JobGuard {
        fn attach(child: &Child) -> Option<Self> {
            // SAFETY: Both security-attributes and name pointers are documented
            // as optional and passed as null. On success the returned handle is
            // owned solely by this function until moved into `Some(Self(job))`;
            // on failure it is null and returned as `None` without closing.
            let job = unsafe { CreateJobObjectW(std::ptr::null_mut(), std::ptr::null()) };
            if job.is_null() {
                return None;
            }
            // SAFETY: `JobObjectExtendedLimitInformation` is a plain C data
            // structure; all-zero bytes are valid and only `limit_flags` is
            // subsequently set. The handle comes from `CreateJobObjectW` and is
            // still open here.
            let mut info: JobObjectExtendedLimitInformation = unsafe { std::mem::zeroed() };
            info.basic_limit_information.limit_flags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            // SAFETY: `job` is a valid non-null job handle, `info_class` matches
            // the layout of `info`, and `info_length` is exactly the struct
            // size. The OS copies the struct during the call and retains no
            // pointer. A zero return is an error and the handle stays owned by
            // this function.
            let ok = unsafe {
                SetInformationJobObject(
                    job,
                    JOB_OBJECT_EXTENDED_LIMIT_INFORMATION_CLASS,
                    (&info as *const JobObjectExtendedLimitInformation).cast(),
                    std::mem::size_of::<JobObjectExtendedLimitInformation>() as u32,
                )
            };
            if ok == 0 {
                // SAFETY: `job` is a non-null owned handle not yet transferred
                // or closed; closing it once drops the job and kills no process
                // because assignment has not happened.
                unsafe {
                    CloseHandle(job);
                }
                return None;
            }
            // SAFETY: `job` is a valid non-null job handle. `child` is alive for
            // this call, so its borrowed raw process handle is valid and has
            // PROCESS_SET_QUOTA/PROCESS_TERMINATE access as required by
            // `AssignProcessToJobObject`. Success transfers effective ownership
            // of the job to `Self`; failure (zero) leaves the job handle owned
            // by this function for cleanup below.
            if unsafe { AssignProcessToJobObject(job, child.as_raw_handle()) } == 0 {
                // SAFETY: `job` is a non-null owned handle that has not been
                // transferred; closing it once releases the job and terminates
                // any processes that were assigned.
                unsafe {
                    CloseHandle(job);
                }
                return None;
            }
            Some(Self(job))
        }
    }

    impl Drop for JobGuard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                // SAFETY: `self.0` is a non-null job handle created by
                // `CreateJobObjectW` and uniquely owned by this `JobGuard`
                // (the type is neither `Copy` nor `Clone`). Drop runs once, so
                // `CloseHandle` is called exactly once; closing the last handle
                // triggers kill-on-close for all assigned processes.
                unsafe {
                    CloseHandle(self.0);
                }
            }
        }
    }

    #[cfg(test)]
    mod job_guard_tests {
        use super::*;

        #[test]
        fn dropping_job_kills_child() {
            let mut child = Command::new("cmd")
                .args(["/C", "ping", "-n", "30", "127.0.0.1"])
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .spawn()
                .unwrap();
            let job = JobGuard::attach(&child).unwrap();
            drop(job);
            let deadline = std::time::Instant::now() + Duration::from_secs(5);
            loop {
                match child.try_wait().unwrap() {
                    Some(_) => break,
                    None if std::time::Instant::now() < deadline => {
                        std::thread::sleep(Duration::from_millis(20));
                    }
                    None => {
                        let _ = child.kill();
                        let _ = child.wait();
                        panic!("child survived job close");
                    }
                }
            }
        }
    }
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

    fn open_fixed_log() -> std::io::Result<Arc<ServiceLog>> {
        let program_data = logging::program_data_root()?;
        let dir = winsec::ensure_secure_dir(&program_data, PRODUCT)?;
        Ok(Arc::new(ServiceLog::new_unchecked(dir, LOG_FILE)?))
    }

    fn log_fixed(line: &str) {
        if let Ok(log) = open_fixed_log() {
            let _ = log.write_line(line);
        }
    }

    fn service_main(_args: Vec<OsString>) {
        if let Err(e) = run() {
            let message = format!("[clashmodern-service] service error: {e}");
            log_fixed(&message);
            eventlog::report(NAME, eventlog::ERROR, 1002, &message);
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
            let log = open_fixed_log()?;
            let _ = log.write_line("[clashmodern-service] service starting");
            eventlog::report(
                NAME,
                eventlog::INFO,
                1000,
                "CFWModernMihomo service starting",
            );
            let mut cmd = Command::new(binary);
            cmd.arg("-d")
                .arg(home)
                .arg("-f")
                .arg(home.join("runtime.yaml"))
                .stdin(Stdio::null())
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .envs(super::core_env(home));
            let mut core = cmd.spawn()?;
            // Fail closed: never report Running with an unbound child process.
            let _job = match JobGuard::attach(&core) {
                Some(job) => job,
                None => {
                    let _ = core.kill();
                    let _ = core.wait();
                    return Err("failed to bind core process to job object".into());
                }
            };
            let stdout_reader = core
                .stdout
                .take()
                .map(|pipe| spawn_log_reader(pipe, Arc::clone(&log)));
            let stderr_reader = core
                .stderr
                .take()
                .map(|pipe| spawn_log_reader(pipe, Arc::clone(&log)));
            if let Err(err) = report(
                ServiceState::Running,
                ServiceControlAccept::STOP | ServiceControlAccept::SHUTDOWN,
                0,
            ) {
                let _ = core.kill();
                let _ = core.wait();
                if let Some(reader) = stdout_reader {
                    let _ = reader.join();
                }
                if let Some(reader) = stderr_reader {
                    let _ = reader.join();
                }
                return Err(err.into());
            }
            let _ = log.write_line("[clashmodern-service] service running");
            eventlog::report(
                NAME,
                eventlog::INFO,
                1001,
                "CFWModernMihomo service running",
            );
            let outcome: Result<(), Box<dyn std::error::Error>> = loop {
                if rx.recv_timeout(Duration::from_millis(150)).is_ok() {
                    let _ = log.write_line("[clashmodern-service] service stopping");
                    let _ = core.kill();
                    let _ = core.wait();
                    break Ok(());
                }
                match core.try_wait() {
                    Ok(Some(status)) => {
                        break Err(format!("core exited unexpectedly ({status})").into())
                    }
                    Ok(None) => {}
                    Err(err) => break Err(err.into()),
                }
            };
            if let Some(reader) = stdout_reader {
                let _ = reader.join();
            }
            if let Some(reader) = stderr_reader {
                let _ = reader.join();
            }
            outcome?;
            let _ = log.write_line("[clashmodern-service] service stopped");
            eventlog::report(
                NAME,
                eventlog::INFO,
                1003,
                "CFWModernMihomo service stopped",
            );
            Ok(())
        })();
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
                    eprintln!(
                        "service host failed: {}",
                        logging::redact_sensitive(&e.to_string())
                    );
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

    fn temp_dir(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "cm-svc-{name}-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn core_env_matches_dashboard_tuning() {
        let tmp = temp_dir("env");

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
    fn service_log_appends_and_rotates_at_10_mib_with_5_archives() {
        use super::logging::{ServiceLog, ARCHIVES, LOG_FILE, MAX_BYTES};

        let tmp = temp_dir("log");
        let log = ServiceLog::new_unchecked(tmp.clone(), LOG_FILE).unwrap();
        log.write_line("first error").unwrap();
        log.write_line("second error").unwrap();
        let text = std::fs::read_to_string(tmp.join(LOG_FILE)).unwrap();
        assert!(text.contains("first error") && text.contains("second error"));

        std::fs::write(log.path(), vec![b'x'; MAX_BYTES as usize]).unwrap();
        drop(log);
        let log = ServiceLog::new_unchecked(tmp.clone(), LOG_FILE).unwrap();
        assert!(log.archive_path(1).is_file());
        assert_eq!(
            std::fs::metadata(log.archive_path(1)).unwrap().len(),
            MAX_BYTES
        );
        assert_eq!(std::fs::metadata(log.path()).unwrap().len(), 0);
        log.write_line("after rotate").unwrap();
        let rotated = std::fs::read_to_string(tmp.join(LOG_FILE)).unwrap();
        assert!(rotated.contains("after rotate"));
        assert!(rotated.len() < 1024);
        drop(log);

        for (index, content) in ["one", "two", "three", "four", "five"].iter().enumerate() {
            std::fs::write(tmp.join(format!("{LOG_FILE}.{}", index + 1)), content).unwrap();
        }
        std::fs::write(tmp.join(LOG_FILE), vec![b'y'; MAX_BYTES as usize]).unwrap();
        let log = ServiceLog::new_unchecked(tmp.clone(), LOG_FILE).unwrap();
        assert!(!log.archive_path(ARCHIVES + 1).exists());
        assert_eq!(
            std::fs::read_to_string(tmp.join(format!("{LOG_FILE}.2"))).unwrap(),
            "one"
        );
        assert_eq!(
            std::fs::read_to_string(tmp.join(format!("{LOG_FILE}.3"))).unwrap(),
            "two"
        );
        assert_eq!(
            std::fs::read_to_string(tmp.join(format!("{LOG_FILE}.4"))).unwrap(),
            "three"
        );
        assert_eq!(
            std::fs::read_to_string(tmp.join(format!("{LOG_FILE}.5"))).unwrap(),
            "four"
        );
        assert_eq!(
            std::fs::metadata(log.archive_path(1)).unwrap().len(),
            MAX_BYTES
        );
        drop(log);
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn redacts_credentials_and_fixed_log_path() {
        use super::logging::{redact_sensitive, service_log_dir_in, PRODUCT};
        let redacted = redact_sensitive(
            "sub https://sub.example/sub?token=abc123 Authorization: Bearer sk-secret password=hunter2",
        );
        assert!(!redacted.contains("abc123"));
        assert!(!redacted.contains("sk-secret"));
        assert!(!redacted.contains("hunter2"));
        assert!(redacted.contains("[REDACTED_URL]"));
        assert_eq!(
            service_log_dir_in(std::path::Path::new(r"C:\ProgramData"), PRODUCT),
            std::path::Path::new(r"C:\ProgramData\ModernSparkle\ClashModern\Service\Logs")
        );
    }

    // The GUI reads service logs as the normal user, so the secure DACL must
    // carry a read-only ACE for Users (S-1-5-32-545) while still rejecting any
    // write access for non-admin principals.
    #[cfg(windows)]
    #[test]
    fn secure_dir_allows_users_read_but_rejects_users_write() {
        let dir = temp_dir("acl");
        super::winsec::apply_secure_acl(&dir).unwrap();
        assert!(super::winsec::validate_dir_aces_for_test(&dir).is_ok());

        // A full-control grant for Users must be rejected.
        super::winsec::apply_secure_acl_sddl_for_test(
            &dir,
            "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;BU)",
        )
        .unwrap();
        assert!(super::winsec::validate_dir_aces_for_test(&dir).is_err());

        // Any write bit must be rejected too (RX + FILE_WRITE_DATA).
        super::winsec::apply_secure_acl_sddl_for_test(
            &dir,
            "D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200AB;;;BU)",
        )
        .unwrap();
        assert!(super::winsec::validate_dir_aces_for_test(&dir).is_err());

        // Restoring the shipped read-only grant validates again.
        super::winsec::apply_secure_acl(&dir).unwrap();
        assert!(super::winsec::validate_dir_aces_for_test(&dir).is_ok());

        let _ = std::fs::remove_dir_all(&dir);
    }
}
