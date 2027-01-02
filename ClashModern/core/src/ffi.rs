//! C-ABI surface consumed by `dart:ffi` (`app/lib/src/core/core_ffi.dart`) and the
//! Python ctypes harness (`tests/e2e/ffi_harness.py`).
//!
//! ```c
//! CmEngine* cm_engine_open(const char* home_dir, const char* legacy_dir,
//!                          const char* core_bin, const char* platform_mode,
//!                          char** err_out);
//! void cm_engine_close(CmEngine* engine);
//! void cm_engine_set_event_callback(CmEngine* engine, CmEventCallback cb, void* user_data);
//! char* cm_engine_call(CmEngine* engine, const char* method, const char* args_json);
//! void cm_string_free(char* ptr);
//! void cm_engine_trim_memory(CmEngine* engine);
//! ```
//!
//! Response protocol: `cm_engine_call` returns a JSON document string. Success
//! responses are `{"result": <value>}`; errors are `{"error": "<message>"}`. The
//! Dart worker unwraps `result` and raises on `error`. Never unwinds across the
//! boundary: every entry point is wrapped in `catch_unwind`.

use crate::engine::Engine;
use serde_json::{json, Value as Json};
use std::ffi::{c_char, c_void, CStr, CString};
use std::panic::catch_unwind;
use std::path::{Path, PathBuf};
use std::sync::atomic::Ordering;
use std::sync::{Arc, Mutex, Once, OnceLock};
use std::time::Duration;

/// C-ABI version exported to callers for compatibility verification.
pub const CM_ABI_VERSION: u32 = 1;

static PANIC_HOOK: Once = Once::new();
static PANIC_LOG_HOME: OnceLock<Mutex<Option<PathBuf>>> = OnceLock::new();

fn set_panic_log_home(home: &Path) {
    let slot = PANIC_LOG_HOME.get_or_init(|| Mutex::new(None));
    if let Ok(mut guard) = slot.lock() {
        *guard = Some(home.to_path_buf());
    }
}

fn format_panic_info(info: &std::panic::PanicHookInfo<'_>) -> String {
    let payload = if let Some(s) = info.payload().downcast_ref::<&str>() {
        *s
    } else if let Some(s) = info.payload().downcast_ref::<String>() {
        s.as_str()
    } else {
        "non-string panic payload"
    };
    let location = info
        .location()
        .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
        .unwrap_or_else(|| "unknown location".to_string());
    format!("PANIC at {location}: {payload}")
}

fn install_panic_hook() {
    PANIC_HOOK.call_once(|| {
        let prev = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let line = format_panic_info(info);
            if let Some(lock) = PANIC_LOG_HOME.get() {
                if let Ok(guard) = lock.lock() {
                    if let Some(ref home) = *guard {
                        crate::util::write_log(home, "gui", &line);
                    }
                }
            }
            prev(info);
        }));
    });
}

/// Return the library C-ABI version.
#[no_mangle]
pub extern "C" fn cm_engine_abi_version() -> u32 {
    CM_ABI_VERSION
}

/// Opaque engine handle.
pub struct CmEngine {
    inner: Arc<Mutex<Engine>>,
}

const INVALID_HANDLE: &str = "invalid engine handle";

fn alloc_string(text: &str) -> *mut c_char {
    match CString::new(text.replace('\0', " ")) {
        Ok(s) => s.into_raw(),
        Err(_) => CString::default().into_raw(),
    }
}

fn read_ptr<'a>(ptr: *const c_char) -> &'a str {
    if ptr.is_null() {
        ""
    } else {
        unsafe { CStr::from_ptr(ptr) }.to_str().unwrap_or("")
    }
}

fn spawn_refresh_worker(inner: Arc<Mutex<Engine>>) {
    let weak = Arc::downgrade(&inner);
    std::thread::spawn(move || {
        loop {
            std::thread::sleep(Duration::from_secs(60));
            let Some(inner) = weak.upgrade() else {
                return;
            };
            let Ok(mut engine) = inner.lock() else {
                return;
            };
            if engine.shutting_down.load(Ordering::Relaxed) {
                return;
            }
            engine.refresh_due.store(true, Ordering::Relaxed);
            crate::dispatch::run_due_refreshes(&mut engine);
        }
    });
}

fn engine_from<'a>(handle: *mut CmEngine) -> Result<&'a Arc<Mutex<Engine>>, &'static str> {
    if handle.is_null() {
        Err(INVALID_HANDLE)
    } else {
        unsafe { Ok(&(*handle).inner) }
    }
}

/// Open an engine. On failure returns NULL and stores an error message in
/// `*err_out` (freed by the caller through `cm_string_free`).
///
/// # Safety
/// Every string pointer must be null or point to a NUL-terminated string, and
/// `err_out` must be null or point to a writable `*mut c_char`.
#[no_mangle]
pub unsafe extern "C" fn cm_engine_open(
    home_dir: *const c_char,
    legacy_dir: *const c_char,
    core_bin: *const c_char,
    platform_mode: *const c_char,
    err_out: *mut *mut c_char,
) -> *mut CmEngine {
    install_panic_hook();
    let result = catch_unwind(|| -> Result<*mut CmEngine, String> {
        let home = read_ptr(home_dir);
        let legacy = read_ptr(legacy_dir);
        let core = read_ptr(core_bin);
        let mode = read_ptr(platform_mode);
        if home.is_empty() {
            return Err("home directory is required".into());
        }
        set_panic_log_home(Path::new(home));
        let engine = Engine::open(Path::new(home), Path::new(legacy), Path::new(core), mode)?;
        let inner = Arc::new(Mutex::new(engine));
        spawn_refresh_worker(Arc::clone(&inner));
        Ok(Box::into_raw(Box::new(CmEngine { inner })))
    });
    match result {
        Ok(Ok(ptr)) => {
            if !err_out.is_null() {
                *err_out = std::ptr::null_mut();
            }
            ptr
        }
        Ok(Err(message)) => {
            if !err_out.is_null() {
                *err_out = alloc_string(&message);
            }
            std::ptr::null_mut()
        }
        Err(_) => {
            if !err_out.is_null() {
                *err_out = alloc_string("engine open panicked");
            }
            std::ptr::null_mut()
        }
    }
}

/// Close and drop the engine (stops children and, unless detached, the core).
///
/// # Safety
/// `engine` must be null or a handle returned by [`cm_engine_open`] that has
/// not been closed yet.
#[no_mangle]
pub unsafe extern "C" fn cm_engine_close(engine: *mut CmEngine) {
    let _ = catch_unwind(|| {
        if engine.is_null() {
            return;
        }
        unsafe {
            if let Ok(mut inner) = (*engine).inner.lock() {
                inner.close();
            }
            drop(Box::from_raw(engine));
        }
    });
}

/// Register the event callback (events: JSON objects like
/// `{"event":"geo-progress","value":42}`).
///
/// # Safety
/// `engine` must be null or a live handle; `callback` and `user_data` are
/// stored and invoked synchronously on the thread calling `cm_engine_call`.
/// The event string is valid only until the callback returns.
#[no_mangle]
pub unsafe extern "C" fn cm_engine_set_event_callback(
    engine: *mut CmEngine,
    callback: crate::engine::CmEventCallback,
    user_data: *mut c_void,
) {
    let _ = catch_unwind(|| {
        let Ok(inner) = engine_from(engine) else {
            return;
        };
        if let Ok(guard) = inner.lock() {
            guard.event_target.set(callback, user_data);
        }
    });
}

/// Invoke an RPC method. Returns a JSON string (`{"result": ...}` or
/// `{"error": "..."}`) owned by the engine allocation; free with
/// `cm_string_free`.
///
/// # Safety
/// `engine` must be null or a live handle, and `method`/`args_json` must be
/// null or point to NUL-terminated strings.
#[no_mangle]
pub unsafe extern "C" fn cm_engine_call(
    engine: *mut CmEngine,
    method: *const c_char,
    args_json: *const c_char,
) -> *mut c_char {
    install_panic_hook();
    let payload: Json = catch_unwind(|| -> Json {
        let Ok(inner) = engine_from(engine) else {
            return json!({"error": INVALID_HANDLE});
        };
        let method = read_ptr(method);
        let args_text = read_ptr(args_json);
        let args: Json = if args_text.trim().is_empty() {
            json!({})
        } else {
            serde_json::from_str(args_text).unwrap_or(json!({}))
        };
        let mut guard = match inner.lock() {
            Ok(g) => g,
            Err(_) => return json!({"error": "engine lock poisoned"}),
        };
        match crate::dispatch::call(&mut guard, method, &args) {
            Ok(result) => json!({"result": result}),
            Err(message) => json!({"error": message}),
        }
    })
    .unwrap_or_else(|_| json!({"error": "engine call panicked"}));
    alloc_string(&payload.to_string())
}

/// Free a string returned by this library.
///
/// # Safety
/// `ptr` must be null or a pointer previously returned by this library and
/// not yet freed.
#[no_mangle]
pub unsafe extern "C" fn cm_string_free(ptr: *mut c_char) {
    let _ = catch_unwind(|| {
        if !ptr.is_null() {
            unsafe {
                drop(CString::from_raw(ptr));
            }
        }
    });
}

/// Drop caches and ask the OS to trim the working set.
///
/// # Safety
/// `engine` must be null or a live handle.
#[no_mangle]
pub unsafe extern "C" fn cm_engine_trim_memory(engine: *mut CmEngine) {
    let _ = catch_unwind(|| {
        crate::sysops::trim_process_memory();
        if let Ok(inner) = engine_from(engine) {
            if let Ok(mut guard) = inner.lock() {
                guard.conns = Default::default();
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    extern "C" fn noop_event(_json: *const c_char, _user: *mut c_void) {}

    #[test]
    fn abi_version_matches_constant() {
        assert_eq!(cm_engine_abi_version(), CM_ABI_VERSION);
    }

    #[test]
    fn open_rejects_empty_home() {
        let mut err: *mut c_char = std::ptr::null_mut();
        let handle = unsafe {
            cm_engine_open(
                c"".as_ptr(),
                c"legacy".as_ptr(),
                c"core".as_ptr(),
                c"desktop".as_ptr(),
                &mut err,
            )
        };
        assert!(handle.is_null());
        assert!(!err.is_null());
        let text = unsafe { CStr::from_ptr(err) }.to_str().unwrap().to_string();
        assert!(text.contains("home directory"), "{text}");
        unsafe { cm_string_free(err) };
    }

    #[test]
    fn call_invalid_handle_returns_error_json() {
        let raw =
            unsafe { cm_engine_call(std::ptr::null_mut(), c"state".as_ptr(), c"{}".as_ptr()) };
        let text = unsafe { CStr::from_ptr(raw) }.to_str().unwrap();
        let value: Json = serde_json::from_str(text).unwrap();
        assert!(value.get("error").is_some());
        unsafe { cm_string_free(raw) };
    }

    #[test]
    fn string_roundtrip() {
        let s = alloc_string("hello 世界");
        let text = unsafe { CStr::from_ptr(s) }.to_str().unwrap().to_string();
        assert_eq!(text, "hello 世界");
        unsafe { cm_string_free(s) };
    }

    #[test]
    fn callbacks_accept_null_handles() {
        unsafe {
            cm_engine_set_event_callback(std::ptr::null_mut(), noop_event, std::ptr::null_mut());
            cm_engine_close(std::ptr::null_mut());
            cm_engine_trim_memory(std::ptr::null_mut());
            cm_string_free(std::ptr::null_mut());
        }
    }
}
