//! Ephemeral Boa JavaScript runtime for mixin/parsers/actions/tray scripts.
//! Port of `Native/bridge/scripts.go` `script()`: each execution instantiates a
//! fresh `Context` (0 KB persistent JS heap), installs the `console`/`yaml`/`axios`
//! helpers and enforces an 8-second deadline via a worker thread plus a loop
//! iteration budget (instruction-limit proxy, Goja parity).

use boa_engine::object::builtins::JsPromise;
use boa_engine::property::Attribute;
use boa_engine::{
    js_string, Context, JsArgs, JsNativeError, JsResult, JsString, JsValue, NativeFunction, Script,
    Source,
};
use serde_json::{Map as JsonMap, Value as Json};
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::cell::RefCell;
use std::io::Read;
use std::path::Path;
use std::sync::mpsc;
use std::time::Duration;

/// Wall-clock deadline for one script execution.
pub const SCRIPT_TIMEOUT: Duration = Duration::from_secs(8);

/// Loop-iteration budget: a hard ceiling on interpreter steps so an abandoned
/// worker thread terminates on its own after a deadline overrun.
const LOOP_ITERATION_BUDGET: u64 = 20_000_000;

/// Cap on log lines captured per execution.
const MAX_LOGS: usize = 256;

thread_local! {
    static SCRIPT_LOGS: RefCell<Vec<String>> = const { RefCell::new(Vec::new()) };
    /// Per-execution HTTP agent for the `axios.get` helper. The worker thread installs
    /// it before compiling the script, which keeps native functions free of non-`Trace`
    /// captures (Boa requires `Copy` captures or `Trace` types).
    static SCRIPT_AGENT: RefCell<Option<ureq::Agent>> = const { RefCell::new(None) };
}

fn log_native(_this: &JsValue, args: &[JsValue], ctx: &mut Context) -> JsResult<JsValue> {
    let mut parts = Vec::with_capacity(args.len());
    for a in args {
        parts.push(a.to_string(ctx)?.to_std_string_escaped());
    }
    SCRIPT_LOGS.with(|l| {
        let mut logs = l.borrow_mut();
        if logs.len() < MAX_LOGS {
            logs.push(parts.join(" "));
        }
    });
    Ok(JsValue::undefined())
}

fn console_object(ctx: &mut Context) -> boa_engine::JsObject {
    let console = boa_engine::object::JsObject::with_object_proto(ctx.intrinsics());
    for name in ["log", "info", "warn", "error"] {
        let f = NativeFunction::from_fn_ptr(log_native).to_js_function(ctx.realm());
        let _ = console.set(js_string!(name), f, true, ctx);
    }
    console
}

fn json_to_yaml(v: &Json) -> Yaml {
    match v {
        Json::Null => Yaml::Null,
        Json::Bool(b) => Yaml::Bool(*b),
        Json::Number(n) => {
            if let Some(i) = n.as_i64() {
                Yaml::Number(i.into())
            } else {
                Yaml::Number(serde_yaml_ng::Number::from(n.as_f64().unwrap_or(0.0)))
            }
        }
        Json::String(s) => Yaml::String(s.clone()),
        Json::Array(arr) => Yaml::Sequence(arr.iter().map(json_to_yaml).collect()),
        Json::Object(obj) => {
            let mut m = Mapping::new();
            for (k, val) in obj {
                m.insert(Yaml::String(k.clone()), json_to_yaml(val));
            }
            Yaml::Mapping(m)
        }
    }
}

fn yaml_parse_native(_this: &JsValue, args: &[JsValue], ctx: &mut Context) -> JsResult<JsValue> {
    let input = args
        .get_or_undefined(0)
        .to_string(ctx)?
        .to_std_string_escaped();
    let parsed: Yaml = serde_yaml_ng::from_str(&input)
        .map_err(|e| JsNativeError::error().with_message(format!("yaml parse: {e}")))?;
    let json = crate::catalog::json_of_yaml(&parsed);
    JsValue::from_json(&json, ctx)
}

fn yaml_stringify_native(
    _this: &JsValue,
    args: &[JsValue],
    ctx: &mut Context,
) -> JsResult<JsValue> {
    let value = args.get_or_undefined(0).to_json(ctx)?;
    if value.is_null() {
        return Err(JsNativeError::error()
            .with_message("cannot stringify null")
            .into());
    }
    let yaml = serde_yaml_ng::to_string(&json_to_yaml(&value))
        .map_err(|e| JsNativeError::error().with_message(format!("yaml stringify: {e}")))?;
    Ok(JsValue::from(js_string!(yaml)))
}

fn helpers_object(ctx: &mut Context, home: &Path) -> boa_engine::JsObject {
    let helpers = boa_engine::object::JsObject::with_object_proto(ctx.intrinsics());
    let home_str: std::borrow::Cow<'_, str> = home.to_string_lossy();
    let _ = helpers.set(
        js_string!("homeDir"),
        JsString::from(home_str.as_ref()),
        true,
        ctx,
    );
    let _ = helpers.set(js_string!("console"), console_object(ctx), true, ctx);
    let _ = helpers.set(
        js_string!("notify"),
        NativeFunction::from_fn_ptr(log_native).to_js_function(ctx.realm()),
        true,
        ctx,
    );

    let yaml = boa_engine::object::JsObject::with_object_proto(ctx.intrinsics());
    let _ = yaml.set(
        js_string!("parse"),
        NativeFunction::from_fn_ptr(yaml_parse_native).to_js_function(ctx.realm()),
        true,
        ctx,
    );
    let _ = yaml.set(
        js_string!("stringify"),
        NativeFunction::from_fn_ptr(yaml_stringify_native).to_js_function(ctx.realm()),
        true,
        ctx,
    );
    let _ = helpers.set(js_string!("yaml"), yaml, true, ctx);

    let axios = boa_engine::object::JsObject::with_object_proto(ctx.intrinsics());
    let _ = axios.set(
        js_string!("get"),
        NativeFunction::from_fn_ptr(axios_get_native).to_js_function(ctx.realm()),
        true,
        ctx,
    );
    let _ = helpers.set(js_string!("axios"), axios, true, ctx);
    helpers
}

fn axios_get_native(_this: &JsValue, args: &[JsValue], ctx: &mut Context) -> JsResult<JsValue> {
    let address = args
        .get_or_undefined(0)
        .to_string(ctx)?
        .to_std_string_escaped();
    http_get_for_script(address, ctx)
}

fn is_blocked_ipv4(v4: std::net::Ipv4Addr) -> bool {
    let o = v4.octets();
    v4.is_loopback()
        || v4.is_private()
        || v4.is_link_local()
        || v4.is_unspecified()
        || v4.is_broadcast()
        || (o[0] == 100 && (64..=127).contains(&o[1]))
}

pub(crate) fn is_blocked_ip(ip: std::net::IpAddr) -> bool {
    match ip {
        std::net::IpAddr::V4(v4) => is_blocked_ipv4(v4),
        std::net::IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return is_blocked_ipv4(v4);
            }
            let s0 = v6.segments()[0];
            v6.is_loopback()
                || v6.is_unspecified()
                || (s0 & 0xfe00) == 0xfc00
                || (s0 & 0xffc0) == 0xfe80
        }
    }
}

/// Subscription downloads use the same SSRF rules as tray/mixin HTTP helpers.
pub fn validate_subscription_url(address: &str) -> Result<url::Url, String> {
    validate_script_url(address)
}

/// ureq resolver that validates every resolved address before a socket is
/// opened, preventing DNS-based SSRF and rebinding. Literal loopback hosts and
/// `localhost` stay allowed for local subscription test servers; scripts and
/// redirects reject them in URL validation before reaching the resolver.
pub(crate) fn safe_resolve(netloc: &str) -> std::io::Result<Vec<std::net::SocketAddr>> {
    use std::net::ToSocketAddrs;
    let addrs: Vec<std::net::SocketAddr> = netloc.to_socket_addrs()?.collect();
    if addrs.is_empty() {
        return Ok(addrs);
    }
    let host = netloc
        .rsplit_once(':')
        .map(|(h, _)| h)
        .unwrap_or(netloc)
        .trim_matches(['[', ']']);
    let is_literal_loopback = host
        .parse::<std::net::IpAddr>()
        .map(|ip| ip.is_loopback())
        .unwrap_or(false);
    let allow_loopback = is_literal_loopback || host.eq_ignore_ascii_case("localhost");
    for addr in &addrs {
        if allow_loopback {
            if !addr.ip().is_loopback() {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::PermissionDenied,
                    "loopback host resolved outside loopback",
                ));
            }
        } else if is_blocked_ip(addr.ip()) {
            return Err(std::io::Error::new(
                std::io::ErrorKind::PermissionDenied,
                "blocked private, loopback, or link-local address",
            ));
        }
    }
    Ok(addrs)
}

fn validate_script_url(address: &str) -> Result<url::Url, String> {
    let parsed = url::Url::parse(address).map_err(|_| "invalid request URL".to_string())?;
    if parsed.host_str().is_none_or(|h| h.is_empty())
        || !["http", "https"].contains(&parsed.scheme())
    {
        return Err("invalid request URL".into());
    }
    let host = parsed
        .host_str()
        .unwrap_or("")
        .trim_matches(['[', ']'])
        .trim_end_matches('.');
    let lower = host.to_ascii_lowercase();
    if lower == "localhost" || lower.ends_with(".localhost") {
        return Err("loopback requests are blocked in scripts".into());
    }
    if let Ok(ip) = host
        .split('%')
        .next()
        .unwrap_or(host)
        .parse::<std::net::IpAddr>()
    {
        if is_blocked_ip(ip) {
            return Err("loopback, private, or link-local requests are blocked in scripts".into());
        }
    }
    Ok(parsed)
}

fn http_get_for_script(address: String, ctx: &mut Context) -> JsResult<JsValue> {
    let agent = SCRIPT_AGENT
        .with(|a| a.borrow().clone())
        .ok_or_else(|| JsNativeError::error().with_message("script http agent unavailable"))?;
    validate_script_url(&address).map_err(|m| JsNativeError::error().with_message(m))?;
    let response = agent
        .get(&address)
        .timeout(SCRIPT_TIMEOUT)
        .call()
        .map_err(|e| JsNativeError::error().with_message(format!("HTTP: {e}")))?;
    let status = response.status();
    if status / 100 != 2 {
        return Err(JsNativeError::error()
            .with_message(format!("HTTP {status}"))
            .into());
    }
    // Capture headers before moving the response into its reader.
    let mut headers = JsonMap::new();
    for name in [
        "Content-Type",
        "Content-Length",
        "Content-Disposition",
        "Subscription-Userinfo",
        "Profile-Update-Interval",
        "Profile-Web-Page-Url",
        "Location",
    ] {
        if let Some(v) = response.header(name) {
            headers.insert(name.to_string(), Json::String(v.to_string()));
        }
    }
    let content_type = response.header("Content-Type").unwrap_or("").to_string();
    const SCRIPT_BODY_LIMIT: u64 = 8 << 20;
    let mut bytes: Vec<u8> = Vec::new();
    response
        .into_reader()
        .take(SCRIPT_BODY_LIMIT + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| JsNativeError::error().with_message(format!("HTTP body: {e}")))?;
    if bytes.len() as u64 > SCRIPT_BODY_LIMIT {
        return Err(JsNativeError::error()
            .with_message("script response exceeds 8 MiB")
            .into());
    }
    let mut data = Json::String(String::from_utf8_lossy(&bytes).to_string());
    if content_type.to_ascii_lowercase().contains("json") {
        if let Ok(parsed) = serde_json::from_slice::<Json>(&bytes) {
            data = parsed;
        }
    }
    let out = Json::Object(JsonMap::from_iter([
        ("data".into(), data),
        ("status".into(), Json::Number((status as u64).into())),
        ("headers".into(), Json::Object(headers)),
    ]));
    JsValue::from_json(&out, ctx)
}

/// Parse-only compile check used when validating `mixinJsText` / `pacContentText`.
pub fn compile_check(code: &str) -> Result<(), String> {
    let result = std::thread::scope(|scope| {
        let handle = scope.spawn(|| {
            let mut ctx = Context::default();
            ctx.runtime_limits_mut()
                .set_loop_iteration_limit(LOOP_ITERATION_BUDGET);
            Script::parse(Source::from_bytes(code), None, &mut ctx)
                .map(|_| ())
                .map_err(|e| e.to_string())
        });
        match handle.join() {
            Ok(r) => r,
            Err(_) => Err("script thread panicked".into()),
        }
    });
    result
}

/// Execute `module.exports.<function>(arg, helpers, ...)`. Returns the JSON-converted
/// result and the captured console lines.
pub fn script(
    home: &Path,
    log_name: &str,
    code: &str,
    function: &str,
    arg: &Json,
    extras: &[Json],
) -> Result<(Json, Vec<String>), String> {
    if code.len() > 4 << 20 {
        return Err("script exceeds 4 MiB".into());
    }
    let home = home.to_path_buf();
    let arg = arg.clone();
    let extras = extras.to_vec();
    let (tx, rx) = mpsc::channel::<Result<(Json, Vec<String>), String>>();
    let code_owned = code.to_string();
    let function_owned = function.to_string();
    let log_name_owned = log_name.to_string();
    std::thread::spawn(move || {
        let out = run_in_context(
            &home,
            &log_name_owned,
            &code_owned,
            &function_owned,
            &arg,
            &extras,
        );
        let _ = tx.send(out);
    });
    match rx.recv_timeout(SCRIPT_TIMEOUT) {
        Ok(result) => result,
        Err(_) => Err("script timed out".into()),
    }
}

fn run_in_context(
    home: &Path,
    log_name: &str,
    code: &str,
    function: &str,
    arg: &Json,
    extras: &[Json],
) -> Result<(Json, Vec<String>), String> {
    SCRIPT_LOGS.with(|l| l.borrow_mut().clear());
    let result = run_in_context_inner(home, code, function, arg, extras);
    let logs = SCRIPT_LOGS.with(|l| std::mem::take(&mut *l.borrow_mut()));
    match result {
        Ok(value) => {
            crate::util::write_log(home, log_name, &logs.join("\n"));
            Ok((value, logs))
        }
        Err(err) => {
            crate::util::write_log(home, log_name, &format!("{err}\n{}", logs.join("\n")));
            Err(err)
        }
    }
}

fn run_in_context_inner(
    home: &Path,
    code: &str,
    function: &str,
    arg: &Json,
    extras: &[Json],
) -> Result<Json, String> {
    let agent = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(8))
        .redirects(0)
        .resolver(safe_resolve)
        .build();
    SCRIPT_AGENT.with(|slot| *slot.borrow_mut() = Some(agent));
    let outcome =
        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<Json, String> {
            let mut ctx = Context::default();
            ctx.runtime_limits_mut()
                .set_loop_iteration_limit(LOOP_ITERATION_BUDGET);

            let module = boa_engine::object::JsObject::with_object_proto(ctx.intrinsics());
            let exports = boa_engine::object::JsObject::with_object_proto(ctx.intrinsics());
            module
                .set(js_string!("exports"), exports.clone(), true, &mut ctx)
                .map_err(|e| e.to_string())?;
            ctx.register_global_property(js_string!("module"), module.clone(), Attribute::all())
                .map_err(|e| e.to_string())?;
            ctx.register_global_property(js_string!("exports"), exports.clone(), Attribute::all())
                .map_err(|e| e.to_string())?;

            ctx.eval(Source::from_bytes(code))
                .map_err(|e| format!("script error: {e}"))?;

            let exports_key = js_string!("exports");
            let module_key = js_string!("module");
            let module_value = ctx
                .global_object()
                .get(module_key, &mut ctx)
                .map_err(|e| e.to_string())?;
            let module_obj = module_value
                .as_object()
                .ok_or_else(|| "module is not an object".to_string())?;
            let exports_value = module_obj
                .get(exports_key, &mut ctx)
                .map_err(|e| e.to_string())?;
            let exports = exports_value
                .as_object()
                .ok_or_else(|| "module.exports is not an object".to_string())?;
            let function_key = js_string!(function);
            let func_value = exports
                .get(function_key, &mut ctx)
                .map_err(|e| e.to_string())?;
            let JsValue::Object(func_obj) = &func_value else {
                return Err(format!("export module.exports.{function}"));
            };

            let helpers = helpers_object(&mut ctx, home);
            let arg_value = JsValue::from_json(arg, &mut ctx).map_err(|e| e.to_string())?;
            let mut call_args = vec![arg_value, JsValue::Object(helpers)];
            for extra in extras {
                call_args.push(JsValue::from_json(extra, &mut ctx).map_err(|e| e.to_string())?);
            }
            let out = func_obj
                .call(&JsValue::undefined(), &call_args, &mut ctx)
                .map_err(|e| format!("script error: {e}"))?;
            if let JsValue::Object(obj) = &out {
                if JsPromise::from_object(obj.clone()).is_ok() {
                    return Err("script is waiting for an unavailable event source".into());
                }
            }
            out.to_json(&mut ctx)
                .map_err(|e| format!("script error: {e}"))
        }));
    match outcome {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(e)) => Err(e),
        Err(_) => Err("script panicked".into()),
    }
}

/// Convert a script result into YAML bytes (Go `yamlResult`): strings pass through,
/// objects marshal, null is an error.
pub fn yaml_result(v: &Json) -> Result<Vec<u8>, String> {
    match v {
        Json::String(s) => Ok(s.clone().into_bytes()),
        Json::Null => Err("script returned no configuration".into()),
        other => serde_yaml_ng::to_string(&json_to_yaml(other))
            .map(|s| s.into_bytes())
            .map_err(|e| e.to_string()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn tmp_home(tag: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!(
            "cfm-scripts-{tag}-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        p
    }

    #[test]
    fn compile_check_rejects_broken_code() {
        assert!(compile_check("module.exports.parse = ({content}) => content").is_ok());
        assert!(compile_check("module.exports.parse = ({content}) => {").is_err());
        assert!(compile_check("function FindProxyForURL(u, h) { return 'DIRECT'; }").is_ok());
    }

    #[test]
    fn parse_helper_roundtrip() {
        let home = tmp_home("roundtrip");
        let code = "module.exports.parse = ({ content }, { yaml }) => yaml.stringify({ version: yaml.parse(content).version + 1 })";
        let (out, _) = script(
            &home,
            "parsers",
            code,
            "parse",
            &json!({"content": "version: 4\n"}),
            &[],
        )
        .unwrap();
        assert_eq!(out, json!("version: 5\n"));
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn console_logs_captured_and_written() {
        let home = tmp_home("logs");
        let code = "module.exports.run = (data, { console }) => { console.log('hello', data.name); return data.name; }";
        let (out, logs) =
            script(&home, "actions", code, "run", &json!({"name": "上海"}), &[]).unwrap();
        assert_eq!(out, json!("上海"));
        assert_eq!(logs, vec!["hello 上海"]);
        let persisted = crate::util::read_log(&home, "actions");
        assert!(persisted.contains("hello 上海"), "log file: {persisted}");
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn missing_export_is_an_error() {
        let home = tmp_home("noexport");
        let err = script(&home, "parsers", "const x = 1", "parse", &json!({}), &[]).unwrap_err();
        assert!(err.contains("module.exports.parse"), "{err}");
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn loop_budget_stops_infinite_loop() {
        let home = tmp_home("infloop");
        let started = std::time::Instant::now();
        let err = script(
            &home,
            "parsers",
            "module.exports.parse = () => { let i = 0; while (true) { i++; } }",
            "parse",
            &json!({}),
            &[],
        )
        .unwrap_err();
        let elapsed = started.elapsed();
        assert!(
            err.contains("timed out") || err.contains("script"),
            "expected budget/deadline error, got: {err}"
        );
        assert!(elapsed < Duration::from_secs(20), "took {elapsed:?}");
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn deadline_enforced_on_slow_script() {
        // A finite loop under the iteration budget that still exceeds the wall-clock
        // deadline: every iteration does real (sub-µs) work via string ops, so the
        // 20M budget would take far longer than 8s. The 8s thread deadline must fire.
        let home = tmp_home("deadline");
        let code = "module.exports.parse = () => { let s = ''; for (let i = 0; i < 20000000; i++) { s = (s + i).slice(-32); } return s; }";
        let started = std::time::Instant::now();
        let err = script(&home, "parsers", code, "parse", &json!({}), &[]).unwrap_err();
        let elapsed = started.elapsed();
        assert!(err.contains("timed out"), "{err}");
        assert!(
            elapsed >= Duration::from_secs(7) && elapsed < Duration::from_secs(20),
            "took {elapsed:?}"
        );
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn loopback_and_private_requests_blocked() {
        let home = tmp_home("loopback");
        let code = "module.exports.parse = (c, { axios }) => axios.get('http://127.0.0.1:1/x')";
        let err = script(&home, "parsers", code, "parse", &json!({}), &[]).unwrap_err();
        assert!(err.contains("loopback"), "{err}");
        let code2 = "module.exports.parse = (c, { axios }) => axios.get('http://localhost/x')";
        let err2 = script(&home, "parsers", code2, "parse", &json!({}), &[]).unwrap_err();
        assert!(err2.contains("loopback"), "{err2}");
        for blocked in [
            "http://localhost./x",
            "http://sub.localhost/x",
            "http://10.0.0.1/x",
            "http://172.16.0.1/x",
            "http://192.168.1.1/x",
            "http://169.254.169.254/latest/meta-data/",
            "http://100.64.0.1/x",
            "http://[::1]/x",
            "http://[::]/x",
            "http://[::ffff:127.0.0.1]/x",
            "http://[::ffff:10.0.0.1]/x",
            "http://[fc00::1]/x",
            "http://[fd12:3456::1]/x",
            "http://[fe80::1]/x",
        ] {
            assert!(
                validate_script_url(blocked).is_err(),
                "expected SSRF block for {blocked}"
            );
        }
        assert!(validate_script_url("https://1.1.1.1/dns-query").is_ok());
        assert!(validate_script_url("https://[2606:4700:4700::1111]/").is_ok());
        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn yaml_result_shapes() {
        assert_eq!(yaml_result(&json!("a: 1\n")).unwrap(), b"a: 1\n");
        assert!(yaml_result(&Json::Null).is_err());
        let bytes = yaml_result(&json!({"a": 1})).unwrap();
        let m = crate::yamlx::decode_mapping_bytes(&bytes).unwrap();
        assert_eq!(
            m.get(Yaml::String("a".into())),
            Some(&Yaml::Number(1.into()))
        );
    }
}
