//! RPC dispatch: the full ClashModern method surface (port of
//! `Native/bridge/main.go dispatch` + profile actions + system integration).

use crate::catalog::{json_of_yaml, Catalog, Profile};
use crate::engine::{url_path_escape, Engine};
use crate::util::{atomic_file, companion, ybool, ynumber, yscalar_str, ystr};
use serde_json::{json, Map as JsonMap, Value as Json};
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::path::{Path, PathBuf};
use std::sync::Arc;

pub struct Args<'a> {
    pub raw: &'a Json,
}

impl<'a> Args<'a> {
    pub fn new(raw: &'a Json) -> Self {
        Args { raw }
    }
    pub fn str(&self, key: &str) -> String {
        match self.raw.get(key) {
            Some(Json::String(s)) => s.clone(),
            Some(Json::Number(n)) => n.to_string(),
            Some(Json::Bool(b)) => b.to_string(),
            _ => String::new(),
        }
    }
    pub fn value(&self, key: &str) -> Option<Json> {
        self.raw.get(key).cloned()
    }
    pub fn int(&self, key: &str) -> i64 {
        self.raw.get(key).and_then(|v| v.as_i64()).unwrap_or(0)
    }
    pub fn bool(&self, key: &str) -> bool {
        self.raw.get(key).and_then(|v| v.as_bool()).unwrap_or(false)
    }
    pub fn list(&self, key: &str) -> Vec<Json> {
        self.raw
            .get(key)
            .and_then(|v| v.as_array())
            .cloned()
            .unwrap_or_default()
    }
}

pub fn json_to_yaml_value(v: &Json) -> Yaml {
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
        Json::Array(arr) => Yaml::Sequence(arr.iter().map(json_to_yaml_value).collect()),
        Json::Object(obj) => {
            let mut m = Mapping::new();
            for (k, v) in obj {
                m.insert(Yaml::String(k.clone()), json_to_yaml_value(v));
            }
            Yaml::Mapping(m)
        }
    }
}

pub fn yaml_to_json(v: &Yaml) -> Json {
    json_of_yaml(v)
}

/// Entry point used by the FFI layer.
pub fn call(engine: &mut Engine, method: &str, args: &Json) -> Result<Json, String> {
    if crate::protocol::method(method).is_none() {
        return Err(format!("unknown method \"{method}\""));
    }
    if method != "quit" {
        run_due_refreshes(engine);
    }
    match method {
        "quit" => Ok(json!(true)),
        _ => dispatch(engine, method, &Args::new(args)),
    }
}

fn cron_text(p: &crate::catalog::Profile) -> String {
    p.more
        .get(Yaml::String("cron".into()))
        .and_then(|v| v.as_str().map(str::to_string))
        .unwrap_or_default()
}

fn profile_refresh_due(
    p: &crate::catalog::Profile,
    modified: std::time::SystemTime,
    now: chrono::DateTime<chrono::Local>,
    cron_last: Option<chrono::DateTime<chrono::Local>>,
) -> bool {
    use chrono::{DateTime, Local, Timelike};
    let modified_local = DateTime::<Local>::from(modified);
    if p.interval > 0 && now.signed_duration_since(modified_local).num_hours() >= p.interval {
        return true;
    }
    let rule = cron_text(p);
    if rule.is_empty() {
        return false;
    }
    match crate::cronx::CronSchedule::parse(&rule) {
        Ok(schedule) => {
            let minute = now
                .with_nanosecond(0)
                .and_then(|t| t.with_second(0))
                .unwrap_or(now);
            if schedule.matches(minute) {
                return true;
            }
            match cron_last {
                Some(from) => schedule.matches_between(from, minute),
                // No recorded fire yet: only the current minute may match. Using
                // the profile mtime would make an old profile fire as soon as
                // any earlier scheduled slot falls between mtime and now.
                None => false,
            }
        }
        Err(_) => false,
    }
}

fn apply_refresh_outcomes(engine: &mut Engine) {
    let outcomes = {
        let mut guard = engine.refresh_outcomes.lock().unwrap();
        std::mem::take(&mut *guard)
    };
    for outcome in outcomes {
        match outcome.result {
            Ok(bytes) => {
                let result =
                    match crate::catalog::find_profile(&engine.catalog, &outcome.profile.time) {
                        Ok(i) => commit_profile(
                            engine,
                            "refresh",
                            i as i64,
                            outcome.profile.clone(),
                            bytes,
                        )
                        .map(|_| ()),
                        Err(e) => Err(e),
                    };
                if let Err(e) = result {
                    let hours = outcome.profile.interval.clamp(1, 8760) as u64;
                    let backoff = std::time::Duration::from_secs(hours.saturating_mul(3600));
                    engine.refresh_attempts.lock().unwrap().insert(
                        outcome.profile.time.clone(),
                        std::time::Instant::now() + backoff,
                    );
                    crate::util::write_log(
                        &engine.root,
                        "gui",
                        &format!(
                            "Subscription refresh failed for {}: {}",
                            outcome.profile.name,
                            crate::util::redact_secrets(&e)
                        ),
                    );
                }
            }
            Err(e) => {
                let hours = outcome.profile.interval.clamp(1, 8760) as u64;
                let backoff = std::time::Duration::from_secs(hours.saturating_mul(3600));
                engine.refresh_attempts.lock().unwrap().insert(
                    outcome.profile.time.clone(),
                    std::time::Instant::now() + backoff,
                );
                crate::util::write_log(
                    &engine.root,
                    "gui",
                    &format!(
                        "Subscription refresh failed for {}: {}",
                        outcome.profile.name,
                        crate::util::redact_secrets(&e)
                    ),
                );
            }
        }
    }
}

/// Consume the 60s ticker flag and refresh due subscriptions (Native `scheduleRefresh` cap 4).
/// Network fetches run on background threads; completed results are committed on a later RPC.
pub fn run_due_refreshes(engine: &mut Engine) {
    apply_refresh_outcomes(engine);
    if !engine
        .refresh_due
        .swap(false, std::sync::atomic::Ordering::Relaxed)
    {
        return;
    }
    let now = chrono::Local::now();
    let files = engine.catalog.files.clone();
    let mut started = 0usize;
    let mut more_pending = false;
    for p in files {
        if started >= 4 {
            more_pending = true;
            break;
        }
        if p.url.is_empty() {
            continue;
        }
        {
            let attempts = engine.refresh_attempts.lock().unwrap();
            if let Some(until) = attempts.get(&p.time) {
                if std::time::Instant::now() < *until {
                    continue;
                }
            }
        }
        let path = engine.profiles.join(&p.time);
        let meta = match std::fs::metadata(&path) {
            Ok(m) => m,
            Err(_) => continue,
        };
        let rule = cron_text(&p);
        if !rule.is_empty() {
            if let Err(cron_err) = crate::cronx::CronSchedule::parse(&rule) {
                crate::util::write_log(
                    &engine.root,
                    "gui",
                    &format!("refresh: invalid cron for {}: {cron_err}", p.time),
                );
                continue;
            }
        }
        let modified = meta.modified().unwrap_or(std::time::SystemTime::UNIX_EPOCH);
        let cron_last = engine.cron_last_fire.lock().unwrap().get(&p.time).cloned();
        if !profile_refresh_due(&p, modified, now, cron_last) {
            continue;
        }
        let mut copy = p.clone();
        let opts = download_options(engine);
        started += 1;
        if !cron_text(&p).is_empty() {
            use chrono::Timelike;
            let minute = now
                .with_nanosecond(0)
                .and_then(|t| t.with_second(0))
                .unwrap_or(now);
            engine
                .cron_last_fire
                .lock()
                .unwrap()
                .insert(p.time.clone(), minute);
        }
        *engine
            .refresh_attempts
            .lock()
            .unwrap()
            .entry(copy.time.clone())
            .or_insert_with(std::time::Instant::now) =
            std::time::Instant::now() + std::time::Duration::from_secs(60);
        let outcomes = std::sync::Arc::clone(&engine.refresh_outcomes);
        std::thread::spawn(move || {
            let result = crate::fetch::fetch_profile(&mut copy, &opts);
            outcomes
                .lock()
                .unwrap()
                .push(crate::engine::RefreshOutcome {
                    profile: copy,
                    result,
                });
        });
    }
    if more_pending {
        engine
            .refresh_due
            .store(true, std::sync::atomic::Ordering::Relaxed);
    }
}

fn dispatch(engine: &mut Engine, method: &str, q: &Args) -> Result<Json, String> {
    match method {
        "preferences-schema" => {
            let catalog = crate::prefs::load_catalog();
            Ok(catalog.schema_json(engine.platform_os()))
        }
        "reset-preferences" => reset_preferences(engine).map(|_| Json::Null),
        "renew-secret" => {
            renew_secret(engine)?;
            Ok(json!(engine.core.secret))
        }
        "clear-fakeip" => engine
            .core
            .request("POST", "/cache/fakeip/flush", None)
            .map(|_v| Json::Null),
        "clear-dns" => engine
            .core
            .request("POST", "/cache/dns/flush", None)
            .map(|_v| Json::Null),
        "subconverter-status" => {
            let asset = crate::subsconv::discover_asset_dir(&engine.bundled_core);
            Ok(crate::subsconv::status_json(&engine.subconv, &asset))
        }
        "subconverter-start" => {
            let asset = crate::subsconv::discover_asset_dir(&engine.bundled_core);
            let info = crate::subsconv::start(&engine.subconv, &engine.root, &asset)?;
            if q.str("key") == "open" {
                if let Some(url) = info.get("url").and_then(|v| v.as_str()) {
                    let _ = crate::sysops::open_url(url);
                }
            }
            Ok(info)
        }
        "subconverter-stop" => {
            crate::subsconv::stop(&engine.subconv);
            Ok(json!({"running": false}))
        }
        "profiles-convert-download" => profiles_convert_download(engine, q),
        "parser-log" => Ok(Json::String(crate::util::read_log(&engine.root, "parsers"))),
        "actions-log" => Ok(Json::String(crate::util::read_log(&engine.root, "actions"))),
        "tray-run" => tray_run(engine),
        "run-action" => run_action(engine, q),
        "refresh-rule-provider" => {
            let name = q.str("name");
            engine.core.request(
                "PUT",
                &format!("/providers/rules/{}", url_path_escape(&name)),
                None,
            )
        }
        "providers" => engine.core.request("GET", "/providers/proxies", None),
        "provider-read" | "provider-write" => provider_file(engine, method, q),
        "detach-service" => {
            let managed = engine.core.managed;
            if !managed || ybool(&engine.settings, "lightweightMode") != Some(true) {
                return Err("Lightweight mode requires Service Mode".into());
            }
            if yscalar_str(&engine.settings, "systemProxyType") == "PAC" {
                return Err("Keep the dashboard in the tray while it is serving PAC".into());
            }
            engine.detach = true;
            Ok(json!(true))
        }
        "profile-info" | "profile-settings" | "profile-copy" | "profile-reveal"
        | "profile-external" | "profile-home" | "profile-qr" | "profile-parsers"
        | "profile-diff" | "profile-section" | "profile-add-rule" | "profile-model"
        | "profile-model-save" => profile_action(engine, method, q),
        "profile-times" => {
            let mut times = JsonMap::new();
            for p in &engine.catalog.files {
                let mut mtime: i64 = 0;
                if let Ok(meta) = std::fs::metadata(engine.profiles.join(&p.time)) {
                    if let Ok(modified) = meta.modified() {
                        if let Ok(d) = modified.duration_since(std::time::UNIX_EPOCH) {
                            mtime = d.as_secs() as i64;
                        }
                    }
                }
                times.insert(p.time.clone(), json!(mtime));
            }
            Ok(Json::Object(times))
        }
        "update-geo" => engine
            .core
            .request("POST", "/upgrade/geo", None)
            .map(|_v| Json::Null),
        "dashboard" => {
            let url = dashboard_url(engine);
            crate::sysops::open_url(&url).map(|_| Json::Null)
        }
        "mixin-docs" => crate::sysops::open_url("https://docs.cfw.lbyczf.com/contents/mixin.html")
            .map(|_| Json::Null),
        "script-docs" => crate::sysops::open_url(
            "https://github.com/Dreamacro/clash/wiki/Clash-Premium-Features#script",
        )
        .map(|_| Json::Null),
        "open-logs" => {
            let dir = engine.root.join("logs");
            std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
            crate::sysops::open_folder(&dir).map(|_| Json::Null)
        }
        "open-downloads" => {
            let home = std::env::var_os("HOME")
                .or_else(|| std::env::var_os("USERPROFILE"))
                .map(PathBuf::from)
                .ok_or("no home directory")?;
            crate::sysops::open_folder(&home.join("Downloads")).map(|_| Json::Null)
        }
        "network-interfaces" => crate::sysops::network_interfaces(),
        "script-test" => script_test(engine, q),
        "dns-query" => {
            let host = q.str("name").trim().to_string();
            if host.is_empty() {
                return Err("enter a host".into());
            }
            let typ = {
                let t = q.str("key").trim().to_uppercase();
                if t.is_empty() {
                    "A".to_string()
                } else {
                    t
                }
            };
            engine.core.request(
                "GET",
                &format!(
                    "/dns/query?name={}&type={}",
                    urlencode(&host),
                    urlencode(&typ)
                ),
                None,
            )
        }
        "preview-config" => std::fs::read_to_string(engine.root.join("runtime.yaml"))
            .map(Json::String)
            .map_err(|e| e.to_string()),
        "repair-core" => repair_core(engine).map(|_| Json::Null),
        "reconcile-tap" => engine.apply_index(engine.catalog.index).map(|_| Json::Null),
        "general-options" => {
            if q.str("key") == "defaults" {
                return Ok(yaml_to_json(&Yaml::Mapping(crate::prefs::tun_defaults())));
            }
            Ok(yaml_to_json(&Yaml::Mapping(crate::prefs::tun_options(
                &engine.settings,
            ))))
        }
        "geo-options" => Ok(json!({
            "url": yscalar_str(&engine.settings, "geoURL"),
            "license": yscalar_str(&engine.settings, "geoLicense"),
        })),
        "update-mmdb" => update_mmdb(engine, q).map(|_| Json::Null),
        "state" => state(engine),
        "service-status" => service_status(engine),
        "service-mode" => service_mode(engine, q).map(|_| Json::Null),
        "check-core" => crate::coreupd::official_asset().map(|a| json!(a.tag)),
        "update-core" => update_core(engine),
        "rollback-core" => {
            let tag = yscalar_str(&engine.settings, "previousCore");
            activate(engine, &tag)?;
            Ok(json!(tag))
        }
        "import-folder" | "link-folder" => {
            import_folder(engine, &q.str("path"), method == "link-folder").map(|_| Json::Null)
        }
        "link-default-profiles" => {
            let (merged, target) = engine.link_default_profiles()?;
            Ok(json!({"merged": merged, "profiles": target.to_string_lossy()}))
        }
        "dismiss-profiles-link" => engine.dismiss_profiles_link().map(|_| Json::Null),
        "validate" => validate_config(engine).map(|_| Json::Null),
        "restart" => {
            engine.core.stop(&engine.root)?;
            engine.apply_index(engine.catalog.index).inspect_err(|e| {
                engine.startup_error = e.clone();
            })?;
            Ok(Json::Null)
        }
        "logs" => logs(engine),
        "traffic-totals" => traffic_totals(engine),
        "connection-list" => connection_list(engine, q),
        "proxies" => engine.core.request("GET", "/proxies", None),
        "connections" => engine.core.request("GET", "/connections", None),
        "configs" => engine.core.request("GET", "/configs", None),
        "rules" => engine.core.request("GET", "/rules", None),
        "rule-providers" => engine.core.request("GET", "/providers/rules", None),
        "close" => {
            let id = q.str("id");
            let path = if id.is_empty() {
                "/connections".to_string()
            } else {
                format!("/connections/{}", url_path_escape(&id))
            };
            engine
                .core
                .request("DELETE", &path, None)
                .map(|_v| Json::Null)
        }
        "group-delay" => {
            let name = q.str("name");
            let timeout = ynumber(&engine.settings, "latencyTimeout", 5000);
            let url = yscalar_str(&engine.settings, "latencyUrl");
            engine.core.request(
                "GET",
                &format!(
                    "/group/{}/delay?timeout={}&url={}",
                    url_path_escape(&name),
                    timeout,
                    urlencode(&url)
                ),
                None,
            )
        }
        "delay" => {
            let name = q.str("name");
            let timeout = ynumber(&engine.settings, "latencyTimeout", 5000);
            let url = yscalar_str(&engine.settings, "latencyUrl");
            engine.core.request(
                "GET",
                &format!(
                    "/proxies/{}/delay?timeout={}&url={}",
                    url_path_escape(&name),
                    timeout,
                    urlencode(&url)
                ),
                None,
            )
        }
        "choice" => choice(engine, q).map(|_| Json::Null),
        "select" => {
            let id = q.str("id");
            let i = crate::catalog::find_profile(&engine.catalog, &id)?;
            engine.select_at(i as i64).map(|_| Json::Null)
        }
        "import" | "download" | "refresh" | "edit" => write_profile(engine, method, q),
        "read" | "rename" | "delete" => read_rename_delete(engine, method, q),
        "reorder" => reorder(engine, q).map(|_| Json::Null),
        "setting" => {
            set_preference(engine, &q.str("key"), q.value("value"))?;
            Ok(Json::Null)
        }
        "proxy-on" | "proxy-off" | "proxy-status" => system_proxy(engine, method),
        "open-folder" => {
            let arg = match q.str("key").as_str() {
                "profiles" => crate::util::canonical_path(&engine.profiles),
                "logs" => {
                    let dir = engine.root.join("logs");
                    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
                    dir
                }
                _ => engine.root.clone(),
            };
            crate::sysops::open_folder(&arg).map(|_| Json::Null)
        }
        "android-render-runtime" => android_render_runtime(engine, q),
        "android-vpn-state" => android_vpn_state(engine, q),
        "backup-export" => {
            let pass = q.str("passphrase");
            let recip = q.str("recipient");
            let pass_opt = if pass.is_empty() {
                None
            } else {
                Some(pass.as_str())
            };
            let recip_opt = if recip.is_empty() {
                None
            } else {
                Some(recip.as_str())
            };
            let path = crate::backup::export_with_options(engine, pass_opt, recip_opt)?;
            Ok(json!({ "path": path }))
        }
        "backup-keygen" => {
            let (public_key, secret_key) = crate::age_crypto::generate_keypair();
            Ok(json!({
                "public_key": public_key,
                "secret_key": secret_key,
            }))
        }
        "backup-import" => {
            let path = q.str("path");
            let pass = q.str("passphrase");
            let identity = q.str("identity");
            let pass_opt = if pass.is_empty() {
                None
            } else {
                Some(pass.as_str())
            };
            let id_opt = if identity.is_empty() {
                None
            } else {
                Some(identity.as_str())
            };
            crate::backup::import_with_options(
                engine,
                std::path::Path::new(&path),
                pass_opt,
                id_opt,
            )?;
            Ok(json!({ "restored": true }))
        }
        "trim-memory" => {
            crate::sysops::trim_process_memory();
            Ok(Json::Null)
        }
        other => Err(format!("unknown method \"{other}\"")),
    }
}

// ---------------------------------------------------------------- helpers

fn profiles_convert_download(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let asset = crate::subsconv::discover_asset_dir(&engine.bundled_core);
    let backend = crate::subsconv::status_json(&engine.subconv, &asset)
        .get("backend")
        .and_then(|v| v.as_str())
        .filter(|s| !s.is_empty())
        .map(String::from);
    let backend = match backend {
        Some(b) => b,
        None => {
            let info = crate::subsconv::start(&engine.subconv, &engine.root, &asset)?;
            info.get("backend")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(String::from)
                .ok_or_else(|| "subconverter backend unavailable".to_string())?
        }
    };
    let raw = q.str("url");
    if raw.is_empty() {
        return Err("empty subscription URL".into());
    }
    let target = {
        let t = q.str("key");
        if t.is_empty() {
            "clash".to_string()
        } else {
            t
        }
    };
    let convert_url = format!(
        "{backend}target={}&url={}",
        urlencode(&target),
        urlencode(&raw)
    );
    write_profile(
        engine,
        "download",
        &Args::new(&json!({"url": convert_url, "name": q.str("name")})),
    )
}

fn urlencode(s: &str) -> String {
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

fn download_options(engine: &Engine) -> crate::fetch::DownloadOptions {
    crate::fetch::DownloadOptions {
        root: engine.root.clone(),
        headers_text: yscalar_str(&engine.settings, "headersText"),
        unsafe_urls_text: yscalar_str(&engine.settings, "unsafeURLsText"),
        parsers_text: yscalar_str(&engine.settings, "profileParsersText"),
    }
}

pub fn dashboard_url(engine: &Engine) -> String {
    let (host, port) = engine.core.endpoint.rsplit_once(':').unwrap_or(("", ""));
    format!(
        "https://clash.razord.top/#/?host={}&port={}",
        urlencode(host),
        urlencode(port),
    )
}

fn emit_geo_progress(engine: &Engine, percent: i64) {
    engine
        .event_target
        .emit(&json!({"event": "geo-progress", "value": percent}).to_string());
}

// ---------------------------------------------------------------- state

fn state(engine: &mut Engine) -> Result<Json, String> {
    let geo_modified: i64 = std::fs::metadata(engine.root.join("Country.mmdb"))
        .ok()
        .and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let (version, connected) = engine.resolve_version();
    if !connected && !engine.core.managed && crate::sysproxy::proxy_owned(&engine.root) == Ok(true)
    {
        let _ = crate::sysproxy::proxy_off(&engine.root);
        engine
            .settings
            .insert(Yaml::String("systemProxy".into()), Yaml::Bool(false));
        let _ = engine.persist();
        crate::util::write_log(
            &engine.root,
            "gui",
            "Local core exited; system proxy restored",
        );
    }
    let mut public = engine.settings.clone();
    public.remove(Yaml::String("coreSecret".into()));
    public.remove(Yaml::String("geoLicense".into()));
    if connected {
        if let Ok(live) = engine.core.request("GET", "/configs", None) {
            for key in ["mixed-port", "allow-lan", "ipv6", "log-level"] {
                if let Some(v) = live.get(key) {
                    public.insert(Yaml::String(key.into()), json_to_yaml_value(v));
                }
            }
        }
    }
    let catalog_json = json!({
        "files": engine.catalog.files.iter().map(|p| p.to_public_json()).collect::<Vec<_>>(),
        "index": engine.catalog.index,
    });
    let profiles_path = crate::util::canonical_path(&engine.profiles);
    let (profiles_linked, legacy_profiles, profiles_link_prompt) = engine.profiles_link_info();
    let core_path = crate::sysops::firewall_program(
        &engine.bundled_core,
        &engine.core.bin,
        engine.core.managed,
    );
    let service_need_update = crate::sysops::service_needs_update(
        &engine.bundled_core,
        &engine
            .bundled_core
            .parent()
            .map(|d| d.join("clashmodern-service.exe"))
            .unwrap_or_else(|| PathBuf::from("clashmodern-service.exe")),
        engine.core.managed,
    );
    let asset = crate::subsconv::discover_asset_dir(&engine.bundled_core);
    let subconverter = crate::subsconv::status_json(&engine.subconv, &asset);
    Ok(json!({
        "catalog": catalog_json,
        "home": engine.root,
        "profiles": profiles_path,
        "profilesLinked": profiles_linked,
        "legacyProfiles": legacy_profiles.map(|p| p.to_string_lossy().to_string()),
        "profilesLinkPrompt": profiles_link_prompt,
        "settings": yaml_to_json(&Yaml::Mapping(public)),
        "version": version,
        "controller": engine.core.endpoint,
        "corePath": core_path,
        "geoModified": geo_modified,
        "newClient": newer_installer(),
        "connected": connected,
        "serviceNeedUpdate": service_need_update,
        "subconverter": subconverter,
        "error": engine.startup_error,
    }))
}

fn newer_installer() -> Json {
    let home = match std::env::var_os("HOME")
        .or_else(|| std::env::var_os("USERPROFILE"))
        .map(PathBuf::from)
    {
        Some(h) => h,
        None => return Json::Null,
    };
    let Ok(entries) = std::fs::read_dir(home.join("Downloads")) else {
        return Json::Null;
    };
    let rx = regex::Regex::new(
        r"(?i)^modern\.(?:Setup\.)?(\d{4})\.(\d{1,2})(?:\.(\d+))?\.(windows-x64\.exe|linux-amd64\.deb)$",
    )
    .unwrap();
    let mut best = (2026i64, 12i64, 0i64);
    let mut best_name = String::new();
    for entry in entries.flatten() {
        let file_name = entry.file_name().to_string_lossy().to_string();
        let Some(m) = rx.captures(&file_name) else {
            continue;
        };
        let year: i64 = m.get(1).unwrap().as_str().parse().unwrap_or(0);
        let month: i64 = m.get(2).unwrap().as_str().parse().unwrap_or(0);
        let patch: i64 = m.get(3).and_then(|g| g.as_str().parse().ok()).unwrap_or(0);
        if (year, month, patch) > best {
            best = (year, month, patch);
            best_name = entry.file_name().to_string_lossy().to_string();
        }
    }
    if best_name.is_empty() {
        Json::Null
    } else {
        json!(best_name)
    }
}

// ---------------------------------------------------------------- preferences ops

fn set_preference(engine: &mut Engine, key: &str, value: Option<Json>) -> Result<(), String> {
    let value = value.ok_or_else(|| format!("missing value for {key}"))?;
    let yaml_value = json_to_yaml_value(&value);
    let catalog = crate::prefs::load_catalog();
    let validated = crate::prefs::validate_preference(
        &catalog,
        key,
        &yaml_value,
        engine.platform_os(),
        &engine.root,
    )?;
    if key == "lightweightMode" && validated.as_bool() == Some(true) && !engine.core.managed {
        return Err("Lightweight mode requires Service Mode".into());
    }
    let hide_tray = ybool(&engine.settings, "hideTrayIcon") == Some(true);
    let hide_after = ybool(&engine.settings, "hideAfterStartup") == Some(true);
    if (key == "hideTrayIcon" && validated.as_bool() == Some(true) && hide_after)
        || (key == "hideAfterStartup" && validated.as_bool() == Some(true) && hide_tray)
    {
        return Err("A visible tray icon is required to reopen the dashboard".into());
    }

    let old_settings = engine.settings.clone();
    engine
        .settings
        .insert(Yaml::String(key.to_string()), validated.clone());

    // connectionOrder bookkeeping (Go setPreference).
    if key == "connectionOrder" {
        let order = ystr(&validated);
        let mut prior = old_settings
            .get("connectionOrder")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        if prior.is_empty() {
            prior = "Time".into();
        }
        let reversed = old_settings
            .get("connectionReverse")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let mut tags = old_settings
            .get("connectionReverseByOrder")
            .and_then(|v| v.as_mapping())
            .cloned()
            .unwrap_or_default();
        tags.insert(Yaml::String(prior.clone()), Yaml::Bool(reversed));
        if prior == order {
            tags.insert(Yaml::String(order.clone()), Yaml::Bool(!reversed));
        }
        let next_reverse = tags
            .get(Yaml::String(order))
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        engine.settings.insert(
            Yaml::String("connectionReverseByOrder".into()),
            Yaml::Mapping(tags.clone()),
        );
        engine.settings.insert(
            Yaml::String("connectionReverse".into()),
            Yaml::Bool(next_reverse),
        );
    }

    let core_trigger = (key == "tunOptions" && crate::render::tun_enabled(&engine.settings))
        || [
            "mixed-port",
            "allow-lan",
            "mode",
            "log-level",
            "ipv6",
            "tun",
            "tapOptions",
            "mixinEnabled",
            "interfaceName",
            "sniffer-text",
            "override-dns-text",
            "override-rules-text",
        ]
        .contains(&key)
        || (key.starts_with("mixin") && ybool(&engine.settings, "mixinEnabled") == Some(true));

    let proxy_change = key == "mixed-port"
        || cfg!(windows)
            && [
                "systemProxyType",
                "staticSystemProxyHost",
                "specifyHttpProxyProtocol",
                "bypassText",
                "pacContentText",
            ]
            .contains(&key);
    let tun_enabling = key == "tun"
        && crate::render::tun_enabled(&engine.settings)
        && !crate::render::tun_enabled(&old_settings);
    let mut proxy_active = false;
    let result: Result<(), String> = (|| {
        #[cfg(target_os = "linux")]
        if tun_enabling {
            linux_tun_preflight(engine)?;
        }
        #[cfg(not(target_os = "linux"))]
        let _ = tun_enabling;
        if proxy_change && engine.root.join("proxy-before.json").exists() {
            proxy_active = crate::sysproxy::proxy_owned(&engine.root)?;
        }
        if core_trigger {
            engine.apply_index(engine.catalog.index)?;
        }
        if key == "autoLaunch" {
            let on = validated.as_bool().unwrap_or(false);
            let exe = auto_launch_exe(&engine.bundled_core);
            crate::sysproxy::platform::autostart(on, &exe.to_string_lossy())?;
        }
        if proxy_active {
            apply_proxy_on(engine)?;
        }
        engine.persist()?;
        Ok(())
    })();

    if let Err(e) = result {
        engine.settings = old_settings.clone();
        if core_trigger {
            let _ = engine.apply_index(engine.catalog.index);
        }
        if key == "autoLaunch" {
            let was_on = old_settings
                .get("autoLaunch")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);
            let exe = auto_launch_exe(&engine.bundled_core);
            let _ = crate::sysproxy::platform::autostart(was_on, &exe.to_string_lossy());
        }
        if proxy_active {
            let _ = apply_proxy_on(engine);
        }
        return Err(e);
    }

    if key == "mode"
        && old_settings.get("mode") != engine.settings.get("mode")
        && ybool(&engine.settings, "connMode") == Some(true)
    {
        engine.core.disconnect_all();
    }
    Ok(())
}

fn auto_launch_exe(bundled_core: &Path) -> PathBuf {
    // bundled_core = <bundle>/native/mihomo(.exe); app lives at <bundle>.
    let bundle = bundled_core
        .parent()
        .and_then(|p| p.parent())
        .unwrap_or_else(|| Path::new("."));
    if cfg!(windows) {
        bundle.join("ModernSparkle.exe")
    } else {
        bundle.join("ModernSparkle")
    }
}

fn reset_preferences(engine: &mut Engine) -> Result<(), String> {
    let old = engine.settings.clone();
    let catalog = crate::prefs::load_catalog();
    let os = engine.platform_os();
    catalog.apply_defaults(&mut engine.settings, true, os);
    let was_on = if engine.root.join("proxy-before.json").exists() {
        match crate::sysproxy::proxy_owned(&engine.root) {
            Ok(v) => v,
            Err(e) => {
                engine.settings = old;
                return Err(e);
            }
        }
    } else {
        false
    };
    let result = (|| -> Result<(), String> {
        engine.apply_index(engine.catalog.index)?;
        if was_on {
            apply_proxy_on(engine)?;
        }
        engine.persist()?;
        Ok(())
    })();
    if let Err(e) = result {
        engine.settings = old;
        let _ = engine.apply_index(engine.catalog.index);
        if was_on {
            let _ = apply_proxy_on(engine);
        }
        return Err(e);
    }
    Ok(())
}

fn renew_secret(engine: &mut Engine) -> Result<(), String> {
    let new_secret = crate::util::new_secret()?;
    let old = engine.core.secret.clone();
    engine.core.stop(&engine.root)?;
    engine.core.secret = new_secret;
    engine.settings.insert(
        Yaml::String("coreSecret".into()),
        Yaml::String(engine.core.secret.clone()),
    );
    let result = (|| -> Result<(), String> {
        engine.apply_index(engine.catalog.index)?;
        engine.persist()?;
        Ok(())
    })();
    if let Err(e) = result {
        engine.core.stop(&engine.root)?;
        engine.core.secret = old.clone();
        engine
            .settings
            .insert(Yaml::String("coreSecret".into()), Yaml::String(old));
        let _ = engine.apply_index(engine.catalog.index);
        return Err(e);
    }
    Ok(())
}

// ---------------------------------------------------------------- core lifecycle

fn validate_config(engine: &mut Engine) -> Result<(), String> {
    let mut profile_mapping: Option<Mapping> = None;
    let mut current: Option<Profile> = None;
    if engine.catalog.index >= 0 {
        let idx = engine.catalog.index as usize;
        let p = engine.catalog.files[idx].clone();
        profile_mapping = Some(crate::yamlx::read_mapping(&engine.profiles.join(&p.time))?);
        current = Some(p);
    }
    let settings = engine.settings.clone();
    let rendered = engine.core.render(
        profile_mapping.as_ref(),
        &settings,
        current.as_ref(),
        &engine.root,
    )?;
    let body = serde_yaml_ng::to_string(&rendered).map_err(|e| e.to_string())?;
    engine.core.validate(&engine.root, body.as_bytes())
}

fn repair_core(engine: &mut Engine) -> Result<(), String> {
    let fresh_src = engine
        .bundled_core
        .parent()
        .unwrap_or(Path::new("."))
        .join("Country.mmdb");
    let fresh = std::fs::read(fresh_src).map_err(|e| e.to_string())?;
    replace_database(engine, &fresh)
}

fn replace_database(engine: &mut Engine, fresh: &[u8]) -> Result<(), String> {
    let database = engine.root.join("Country.mmdb");
    let previous = read_optional(&database)?;
    engine.core.stop(&engine.root)?;
    let error = match atomic_file(&database, fresh) {
        Ok(()) => match engine.apply_index(engine.catalog.index) {
            Ok(()) => return Ok(()),
            Err(e) => {
                let restored = match previous {
                    Some(old) => atomic_file(&database, &old),
                    None => std::fs::remove_file(&database),
                };
                match restored {
                    Ok(()) => e,
                    Err(r) => format!("{e}. Restoring Country.mmdb failed: {r}"),
                }
            }
        },
        Err(e) => e.to_string(),
    };
    if let Err(e) = engine.apply_index(engine.catalog.index) {
        engine.startup_error = e.clone();
        return Err(format!("{error}. Restart failed: {e}"));
    }
    Err(error)
}

fn activate(engine: &mut Engine, tag: &str) -> Result<(), String> {
    if tag != "bundled" && !crate::coreupd::valid_tag(tag) {
        return Err("invalid core version".into());
    }
    if engine.core.managed && cfg!(windows) && tag != "bundled" {
        return Err("Turn off Windows service mode before switching the core".into());
    }
    let engine_bin = engine.core.bin.clone();
    let previous = engine
        .settings
        .get("activeCore")
        .and_then(|v| v.as_str())
        .unwrap_or("bundled")
        .to_string();
    if previous == tag {
        return Ok(());
    }
    let next = crate::coreupd::core_path(&engine.root, &engine.bundled_core, tag);
    if !next.is_file() {
        return Err(format!("core missing: {}", next.display()));
    }
    engine.core.stop(&engine.root)?;
    engine.core.bin = next;
    engine.version_cache.lock().unwrap().bin = None;
    if let Err(e) = engine.apply_index(engine.catalog.index) {
        engine.core.bin = engine_bin.clone();
        if let Err(e2) = engine.apply_index(engine.catalog.index) {
            return Err(format!("{e}; restoring previous core: {e2}"));
        }
        return Err(e);
    }
    let old_rollback = engine.settings.get("previousCore").cloned();
    engine.settings.insert(
        Yaml::String("activeCore".into()),
        Yaml::String(tag.to_string()),
    );
    engine.settings.insert(
        Yaml::String("previousCore".into()),
        Yaml::String(previous.clone()),
    );
    if let Err(e) = engine.persist() {
        engine.core.stop(&engine.root)?;
        engine.core.bin = engine_bin;
        engine
            .settings
            .insert(Yaml::String("activeCore".into()), Yaml::String(previous));
        if let Some(r) = old_rollback {
            engine
                .settings
                .insert(Yaml::String("previousCore".into()), r);
        } else {
            engine.settings.remove("previousCore");
        }
        let _ = engine.apply_index(engine.catalog.index);
        return Err(e);
    }
    Ok(())
}

fn update_core(engine: &mut Engine) -> Result<Json, String> {
    let asset = crate::coreupd::official_asset()?;
    let bytes = crate::coreupd::unpack_core(&asset)?;
    let dest = crate::coreupd::core_path(&engine.root, &engine.bundled_core, &asset.tag);
    if engine.core.bin == dest {
        return Ok(json!(asset.tag));
    }
    std::fs::create_dir_all(dest.parent().unwrap()).map_err(|e| e.to_string())?;
    atomic_file(&dest, &bytes).map_err(|e| e.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&dest, std::fs::Permissions::from_mode(0o700));
    }
    activate(engine, &asset.tag)?;
    Ok(json!(asset.tag))
}

fn service_status(engine: &mut Engine) -> Result<Json, String> {
    if !engine.core.managed {
        return Ok(json!(false));
    }
    let running =
        crate::service_ctl::status(engine.core.managed, &engine.bundled_core, &engine.root)?;
    if !running {
        return Ok(json!(false));
    }
    Ok(json!(engine.core.request("GET", "/version", None).is_ok()))
}

fn service_mode(engine: &mut Engine, q: &Args) -> Result<(), String> {
    if q.str("key") == "update" {
        if cfg!(windows) && engine.core.bin != engine.bundled_core {
            return Err(
                "Restore the bundled signed core before updating the Windows service".into(),
            );
        }
        engine.core.stop(&engine.root)?;
        let _ = crate::service_ctl::ps_install_remove_update(
            "service-remove",
            &engine.bundled_core,
            &engine.root,
        );
        crate::service_ctl::ps_install_remove_update(
            "service-install",
            &engine.bundled_core,
            &engine.root,
        )?;
        engine.core.managed = true;
        engine
            .settings
            .insert(Yaml::String("serviceMode".into()), Yaml::Bool(true));
        engine.apply_index(engine.catalog.index)?;
        return engine.persist();
    }
    let enabled = q
        .value("value")
        .and_then(|v| v.as_bool())
        .ok_or("expected service mode switch")?;
    if enabled && cfg!(windows) && engine.core.bin != engine.bundled_core {
        return Err("Restore the bundled signed core before starting the Windows service".into());
    }
    if enabled {
        #[cfg(windows)]
        crate::service_ctl::ps_install_remove_update(
            "service-install",
            &engine.bundled_core,
            &engine.root,
        )?;
        #[cfg(not(windows))]
        crate::service_ctl::systemd_control("service-install", &engine.core.bin, &engine.root)?;
    }
    let old = engine.core.managed;
    engine.core.stop(&engine.root)?;
    engine.core.managed = enabled;
    engine
        .settings
        .insert(Yaml::String("serviceMode".into()), Yaml::Bool(enabled));
    let result = (|| -> Result<(), String> {
        engine.apply_index(engine.catalog.index)?;
        if enabled && !engine.core.managed {
            return Err(
                "Service mode could not start; the core fell back to a local process".into(),
            );
        }
        engine.persist()?;
        Ok(())
    })();
    if let Err(e) = result {
        engine.core.stop(&engine.root)?;
        engine.core.managed = old;
        engine
            .settings
            .insert(Yaml::String("serviceMode".into()), Yaml::Bool(old));
        let _ = engine.apply_index(engine.catalog.index);
        return Err(e);
    }
    if !enabled {
        #[cfg(windows)]
        {
            let _ = crate::service_ctl::ps_install_remove_update(
                "service-remove",
                &engine.bundled_core,
                &engine.root,
            );
        }
        #[cfg(not(windows))]
        {
            let _ = crate::service_ctl::systemd_control(
                "service-remove",
                &engine.core.bin,
                &engine.root,
            );
        }
    }
    Ok(())
}

// ---------------------------------------------------------------- system proxy

fn apply_proxy_on(engine: &mut Engine) -> Result<(), String> {
    let port = u16::try_from(ynumber(&engine.settings, "mixed-port", 7890))
        .ok()
        .filter(|&port| port != 0)
        .ok_or("enable a mixed port before enabling system proxy")?;
    #[cfg(not(windows))]
    {
        let target = crate::sysproxy::wanted("", port)?;
        return crate::sysproxy::proxy_on(&engine.root, &target);
    }
    #[cfg(windows)]
    {
        let mut host = yscalar_str(&engine.settings, "staticSystemProxyHost");
        if host.is_empty() {
            host = "127.0.0.1".into();
        }
        let host = host.trim_matches(['[', ']']);
        let server = if host.contains(':') {
            format!("[{host}]:{port}")
        } else {
            format!("{host}:{port}")
        };
        let bypass = crate::yamlx::decode_mapping_str(&yscalar_str(&engine.settings, "bypassText"))
            .ok()
            .and_then(|m| {
                m.get("bypass")
                    .and_then(|v| v.as_sequence())
                    .map(|seq| seq.iter().map(ystr).collect::<Vec<_>>().join(";"))
            })
            .unwrap_or_default();
        let target = if yscalar_str(&engine.settings, "systemProxyType") == "PAC" {
            let source = yscalar_str(&engine.settings, "pacContentText");
            let address = crate::sysproxy::PacServer::ensure(&mut engine.pac, &source, port)?;
            json!([0, null, null, address])
        } else {
            let server = if ybool(&engine.settings, "specifyHttpProxyProtocol") == Some(true) {
                format!("http={server};https={server}")
            } else {
                server
            };
            json!([1, server, bypass, null])
        };
        let result = crate::sysproxy::proxy_on(&engine.root, &target);
        if result.is_ok() && yscalar_str(&engine.settings, "systemProxyType") != "PAC" {
            engine.pac = None;
        }
        result
    }
}

fn system_proxy(engine: &mut Engine, method: &str) -> Result<Json, String> {
    match method {
        "proxy-off" => {
            if !engine.root.join("proxy-before.json").exists() {
                engine.pac = None;
                return Ok(Json::Null);
            }
            let result = crate::sysproxy::proxy_off(&engine.root);
            if result.is_ok() {
                engine.pac = None;
            }
            result.map(|_| Json::Null)
        }
        "proxy-status" => {
            #[cfg(windows)]
            {
                let owned = crate::sysproxy::proxy_owned(&engine.root)?;
                Ok(json!(owned))
            }
            #[cfg(not(windows))]
            {
                let port = ynumber(&engine.settings, "mixed-port", 7890) as u16;
                Ok(json!(crate::sysproxy::proxy_status(port)?))
            }
        }
        _ => apply_proxy_on(engine).map(|_| Json::Null),
    }
}

// ---------------------------------------------------------------- logs & connections

fn logs(engine: &mut Engine) -> Result<Json, String> {
    if engine.core.managed {
        #[cfg(windows)]
        {
            // SEC-09: the service writes under the SYSTEM-only ProgramData tree;
            // a read-only ACE for Users lets the GUI read it directly. Old
            // user-home service.log files are intentionally left untouched.
            let base = std::env::var_os("ProgramData")
                .map(std::path::PathBuf::from)
                .unwrap_or_else(|| std::path::PathBuf::from(r"C:\ProgramData"));
            let path = base
                .join("ModernSparkle")
                .join("ClashModern")
                .join("Service")
                .join("Logs")
                .join("service.log");
            match std::fs::read(&path) {
                Ok(data) => {
                    let start = data.len().saturating_sub(65536);
                    // Skip to a line boundary when truncated.
                    let slice = &data[start..];
                    let text = String::from_utf8_lossy(slice);
                    let text = if start > 0 {
                        text.split_once('\n').map(|(_, rest)| rest).unwrap_or(&text)
                    } else {
                        &text
                    };
                    return Ok(json!([text]));
                }
                Err(e) => {
                    // Graceful fallback: pre-ACL installs may still deny reads.
                    return Ok(json!([format!("service log unavailable: {e}")]));
                }
            }
        }
        #[cfg(not(windows))]
        {
            let _ = crate::service_ctl::systemd_control(
                "service-logs",
                &engine.core.bin,
                &engine.root,
            )?;
            return Ok(json!(["service logs are available via journalctl"]));
        }
    }
    Ok(json!(engine.log.read()))
}

fn traffic_totals(engine: &mut Engine) -> Result<Json, String> {
    let data = engine.core.request("GET", "/connections", None)?;
    Ok(json!({
        "uploadTotal": data.get("uploadTotal").and_then(|v| v.as_f64()).unwrap_or(0.0),
        "downloadTotal": data.get("downloadTotal").and_then(|v| v.as_f64()).unwrap_or(0.0),
    }))
}

fn connection_list(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let text = q.str("text");
    let key = {
        let k = q.str("key");
        if k.is_empty() {
            "Time".to_string()
        } else {
            k
        }
    };
    let reverse = q.bool("reverse");
    let frozen = q.bool("frozen");
    let offset = q.int("offset").max(0) as usize;
    let limit = q.int("limit") as usize;
    if engine.conns.needs_refresh(frozen) {
        let data = engine.core.request("GET", "/connections", None)?;
        engine.conns.refresh(&data)?;
    }
    let mut closer = |id: &str| -> Result<(), String> {
        engine
            .core
            .request(
                "DELETE",
                &format!("/connections/{}", url_path_escape(id)),
                None,
            )
            .map(|_| ())
    };
    engine
        .conns
        .view(&text, &key, reverse, offset, limit, &mut closer)
}

fn choice(engine: &mut Engine, q: &Args) -> Result<(), String> {
    let group = q.str("group");
    let choice_name = q.str("choice");
    engine.core.request(
        "PUT",
        &format!("/proxies/{}", url_path_escape(&group)),
        Some(&json!({"name": choice_name})),
    )?;
    if let Err(e) = break_proxy_connections(engine, &group) {
        engine
            .log
            .push(&format!("Disconnecting proxy connections failed: {e}"));
    }
    if engine.catalog.index < 0 {
        return Ok(());
    }
    let idx = engine.catalog.index as usize;
    let old = engine.catalog.files[idx].more.clone();
    let selected = engine.catalog.files[idx]
        .more
        .get("selected")
        .and_then(|v| v.as_sequence())
        .cloned()
        .unwrap_or_default();
    let mut out: Vec<Yaml> = Vec::new();
    for item in &selected {
        if let Yaml::Mapping(m) = item {
            if yscalar_str(m, "name") != group {
                out.push(item.clone());
            }
        } else {
            out.push(item.clone());
        }
    }
    let mut entry = Mapping::new();
    entry.insert(Yaml::String("name".into()), Yaml::String(group));
    entry.insert(Yaml::String("now".into()), Yaml::String(choice_name));
    out.push(Yaml::Mapping(entry));
    engine.catalog.files[idx]
        .more
        .insert(Yaml::String("selected".into()), Yaml::Sequence(out));
    if let Err(e) = engine.save_catalog() {
        engine.catalog.files[idx].more = old;
        return Err(e);
    }
    Ok(())
}

fn break_proxy_connections(engine: &mut Engine, group: &str) -> Result<(), String> {
    match yscalar_str(&engine.settings, "connProxy").as_str() {
        "all" => engine
            .core
            .request("DELETE", "/connections", None)
            .map(|_| ()),
        "chain" => {
            let list = engine.core.request("GET", "/connections", None)?;
            if let Some(conns) = list.get("connections").and_then(|v| v.as_array()) {
                for c in conns {
                    let id = c.get("id").and_then(|v| v.as_str()).unwrap_or("");
                    let chains = c.get("chains").and_then(|v| v.as_array());
                    let in_chain = chains
                        .map(|ch| ch.iter().any(|x| x.as_str() == Some(group)))
                        .unwrap_or(false);
                    if in_chain && !id.is_empty() {
                        engine.core.request(
                            "DELETE",
                            &format!("/connections/{}", url_path_escape(id)),
                            None,
                        )?;
                    }
                }
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

// ---------------------------------------------------------------- profiles

fn write_profile(engine: &mut Engine, method: &str, q: &Args) -> Result<Json, String> {
    let mut i: i64 = -1;
    let mut p = Profile {
        time: format!("{}.yml", crate::util::now_nanos()),
        url: q.str("url"),
        name: q.str("name"),
        ..Default::default()
    };
    if method == "refresh" || method == "edit" {
        i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))? as i64;
        p = engine.catalog.files[i as usize].clone();
    } else if method == "download" {
        let url = q.str("url");
        for (n, x) in engine.catalog.files.iter().enumerate() {
            if x.url == url {
                i = n as i64;
                p = x.clone();
                break;
            }
        }
    }
    let bytes: Vec<u8>;
    match method {
        "edit" => bytes = q.str("text").into_bytes(),
        "import" => {
            bytes = std::fs::read(q.str("path")).map_err(|e| e.to_string())?;
            p.name = Path::new(&q.str("path"))
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default();
        }
        _ => {
            let opts = download_options(engine);
            let fetched = crate::fetch::fetch_profile(&mut p, &opts)?;
            bytes = fetched;
        }
    }
    commit_profile(engine, method, i, p, bytes)
}

fn read_optional(path: &Path) -> Result<Option<Vec<u8>>, String> {
    match std::fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
}

struct FileChange {
    path: PathBuf,
    before: Option<Vec<u8>>,
    after: Vec<u8>,
}

fn write_changes(changes: &[FileChange]) -> Result<(), String> {
    for (i, c) in changes.iter().enumerate() {
        match atomic_file(&c.path, &c.after) {
            Ok(()) => {}
            Err(e) => {
                // Roll back what we already wrote.
                for prev in changes[..i].iter().rev() {
                    match &prev.before {
                        None => {
                            let _ = std::fs::remove_file(&prev.path);
                        }
                        Some(old) => {
                            let _ = atomic_file(&prev.path, old);
                        }
                    }
                }
                return Err(e.to_string());
            }
        }
    }
    Ok(())
}

fn subscription_changes(
    method: &str,
    path: &Path,
    active: &[u8],
    incoming: &[u8],
) -> Result<(Vec<u8>, Vec<FileChange>), String> {
    let base_path = companion(&path.to_string_lossy(), ".base");
    let edit_path = companion(&path.to_string_lossy(), ".change");
    let base = read_optional(Path::new(&base_path))?;
    let edit = read_optional(Path::new(&edit_path))?;
    if method == "edit" {
        let updated_base = base.clone().unwrap_or_else(|| active.to_vec());
        return Ok((
            incoming.to_vec(),
            vec![
                FileChange {
                    path: PathBuf::from(&base_path),
                    before: base,
                    after: updated_base,
                },
                FileChange {
                    path: PathBuf::from(&edit_path),
                    before: edit,
                    after: incoming.to_vec(),
                },
            ],
        ));
    }
    let Some(edit_bytes) = edit else {
        return Ok((incoming.to_vec(), Vec::new()));
    };
    let Some(base_bytes) = base else {
        return Err(format!(
            "missing base for {}",
            Path::new(&edit_path)
                .file_name()
                .unwrap_or_default()
                .to_string_lossy()
        ));
    };
    let edit_text = String::from_utf8_lossy(&edit_bytes);
    if edit_text.contains("<<<<<<<") {
        return Err("resolve the conflict in Edit before refreshing".into());
    }
    let base_text = String::from_utf8_lossy(&base_bytes);
    let incoming_text = String::from_utf8_lossy(incoming);
    // diffy returns the marked document in Err. Save it only in the editor copy.
    let (merged_text, conflict) = match diffy::merge(&base_text, &edit_text, &incoming_text) {
        Ok(merged) => (merged, false),
        Err(marked) => (marked, true),
    };
    let changes = vec![
        FileChange {
            path: PathBuf::from(&base_path),
            before: Some(base_bytes),
            after: incoming.to_vec(),
        },
        FileChange {
            path: PathBuf::from(&edit_path),
            before: Some(edit_bytes),
            after: merged_text.clone().into_bytes(),
        },
    ];
    if conflict {
        write_changes(&changes)?;
        return Err(
            "subscription conflicts with local edits. Open Edit to resolve the marked lines".into(),
        );
    }
    Ok((merged_text.into_bytes(), changes))
}

fn commit_profile(
    engine: &mut Engine,
    method: &str,
    i: i64,
    p: Profile,
    b: Vec<u8>,
) -> Result<Json, String> {
    crate::yamlx::decode_mapping_bytes(&b)?;
    let old_catalog = engine.catalog.clone();
    let file = engine.profiles.join(&p.time);
    let mut prev: Option<Vec<u8>> = None;
    if i >= 0 {
        prev = Some(std::fs::read(&file).map_err(|e| e.to_string())?);
    } else if file.try_exists().map_err(|e| e.to_string())? {
        return Err("new profile filename already exists".into());
    }
    let mut changes: Vec<FileChange> = Vec::new();
    let mut final_bytes = b;
    if i >= 0 && !p.url.is_empty() {
        let (merged, sub_changes) =
            subscription_changes(method, &file, prev.as_deref().unwrap_or(&[]), &final_bytes)?;
        final_bytes = merged;
        changes = sub_changes;
        crate::yamlx::decode_mapping_bytes(&final_bytes)?;
    }
    changes.push(FileChange {
        path: file.clone(),
        before: prev,
        after: final_bytes.clone(),
    });
    write_changes(&changes)?;

    let mut index = i;
    if i < 0 {
        engine.catalog.files.push(p.clone());
        index = engine.catalog.files.len() as i64 - 1;
    } else {
        engine.catalog.files[i as usize] = p.clone();
    }
    let select_after = (method == "download" || method == "refresh")
        && ybool(&engine.settings, "selectAfterUpdated") == Some(true);
    if engine.catalog.index < 0 || select_after {
        engine.catalog.index = index;
    }
    let old_index = old_catalog.index;
    // A text edit saves only the file. Never apply pending edits on a failed save.
    let result = if method != "edit" && engine.catalog.index == index {
        engine.commit_index(&old_catalog)
    } else {
        engine.save_catalog()
    };
    if let Err(e) = result {
        engine.catalog = old_catalog;
        for c in changes.iter().rev() {
            match &c.before {
                None => {
                    let _ = std::fs::remove_file(&c.path);
                }
                Some(old) => {
                    let _ = atomic_file(&c.path, old);
                }
            }
        }
        return Err(e);
    }
    if old_index != engine.catalog.index
        && old_index >= 0
        && ybool(&engine.settings, "connProfile") == Some(true)
    {
        engine.core.disconnect_all();
    }
    if (method == "download" || method == "refresh")
        && ybool(&engine.settings, "showNotifications") == Some(true)
    {
        let (title, body) = if yscalar_str(&engine.settings, "language") == "zh-CN" {
            ("配置已更新", p.name.clone())
        } else {
            ("Profile updated", p.name.clone())
        };
        let _ = crate::sysops::notify(title, &body);
    }
    Ok(p.to_public_json())
}

fn read_rename_delete(engine: &mut Engine, method: &str, q: &Args) -> Result<Json, String> {
    let id = q.str("id");
    let i = crate::catalog::find_profile(&engine.catalog, &id)?;
    let p = engine.catalog.files[i].clone();
    let path = engine.profiles.join(&p.time);
    if method == "read" {
        if !p.url.is_empty() {
            let change = companion(&path.to_string_lossy(), ".change");
            if let Some(edit) = read_optional(Path::new(&change))? {
                return Ok(Json::String(String::from_utf8_lossy(&edit).to_string()));
            }
        }
        let b = std::fs::read(&path).map_err(|e| e.to_string())?;
        return Ok(Json::String(String::from_utf8_lossy(&b).to_string()));
    }
    if method == "rename" {
        let name = q.str("name");
        if name.trim().is_empty() {
            return Err("empty name".into());
        }
        let old = p.name.clone();
        engine.catalog.files[i].name = name;
        if let Err(e) = engine.save_catalog() {
            engine.catalog.files[i].name = old;
            return Err(e);
        }
        return Ok(Json::Null);
    }
    let old = engine.catalog.clone();
    let paths = [
        path.clone(),
        PathBuf::from(companion(&path.to_string_lossy(), ".base")),
        PathBuf::from(companion(&path.to_string_lossy(), ".change")),
    ];
    let active = old.index == i as i64;
    let result = delete_files(engine, &paths, |engine| {
        engine.catalog.files.remove(i);
        if engine.catalog.index >= i as i64 {
            engine.catalog.index -= 1;
        }
        if !active {
            return engine.save_catalog();
        }
        if engine.catalog.index < 0 && !engine.catalog.files.is_empty() {
            engine.catalog.index = 0;
        }
        engine.commit_index(&old)
    });
    if let Err(e) = result {
        engine.catalog = old;
        return Err(e);
    }
    if active && ybool(&engine.settings, "connProfile") == Some(true) {
        engine.core.disconnect_all();
    }
    Ok(Json::Null)
}

/// Stage removals beside the original files, also for linked profiles on other volumes.
fn delete_files(
    engine: &mut Engine,
    paths: &[PathBuf],
    commit: impl FnOnce(&mut Engine) -> Result<(), String>,
) -> Result<(), String> {
    use std::fs;
    let dir = engine
        .profiles
        .join(format!(".delete-{}", crate::util::now_nanos()));
    fs::create_dir(&dir).map_err(|e| e.to_string())?;
    let mut moved = Vec::new();
    let result = (|| {
        for path in paths {
            match fs::symlink_metadata(path) {
                Ok(meta) if meta.is_dir() => {
                    return Err(format!("{} is a directory", path.display()))
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
                Err(e) => return Err(e.to_string()),
                _ => {}
            }
            let staged = dir.join(path.file_name().ok_or("missing profile filename")?);
            fs::rename(path, &staged).map_err(|e| e.to_string())?;
            moved.push((path, staged));
        }
        commit(engine)
    })();
    let mut result = result;
    for (path, staged) in moved {
        if let Err(error) = &mut result {
            if let Err(e) = fs::rename(&staged, path) {
                error.push_str(&format!(". Restoring {} failed: {e}", staged.display()));
            }
        } else if let Err(e) = fs::remove_file(&staged) {
            engine
                .log
                .push(&format!("Cannot delete {}: {e}", staged.display()));
        }
    }
    let _ = fs::remove_dir(dir);
    result
}

fn reorder(engine: &mut Engine, q: &Args) -> Result<(), String> {
    let order = q.list("order");
    if order.len() != engine.catalog.files.len() {
        return Err("list changed".into());
    }
    let selected = if engine.catalog.index >= 0 {
        engine.catalog.files[engine.catalog.index as usize]
            .time
            .clone()
    } else {
        String::new()
    };
    let mut seen = std::collections::HashSet::new();
    let mut items: Vec<Profile> = Vec::new();
    for id in &order {
        let id = id.as_str().ok_or("invalid profile order")?;
        let i = crate::catalog::find_profile(&engine.catalog, id)?;
        if !seen.insert(id.to_string()) {
            return Err("invalid profile order".into());
        }
        items.push(engine.catalog.files[i].clone());
    }
    let old_catalog = engine.catalog.clone();
    engine.catalog.files = items;
    engine.catalog.index = engine
        .catalog
        .files
        .iter()
        .position(|p| p.time == selected)
        .map(|p| p as i64)
        .unwrap_or(-1);
    if let Err(e) = engine.save_catalog() {
        engine.catalog = old_catalog;
        return Err(e);
    }
    Ok(())
}

fn import_folder(engine: &mut Engine, source: &str, link: bool) -> Result<(), String> {
    let holder = engine
        .root
        .join(format!("profiles-import-{}", crate::util::now_nanos()));
    std::fs::create_dir_all(&holder).map_err(|e| e.to_string())?;
    let candidate = holder.join("profiles");
    let catalog: Catalog;
    if link {
        let mut dir = PathBuf::from(source);
        if !dir.join("list.yml").exists() {
            dir = crate::catalog::resolve_legacy_dir(&dir)?;
        }
        let dir = crate::util::canonical_path_checked(&dir).map_err(|e| e.to_string())?;
        let local = crate::util::canonical_path(&engine.profiles);
        if local == dir || dir.starts_with(&local) {
            std::fs::remove_dir_all(&holder).ok();
            return Err("Select a profiles directory outside the current catalog".into());
        }
        let c = crate::catalog::read_catalog(&dir)?;
        catalog = c;
        if let Err(e) = crate::catalog::link_dir(&dir, &candidate) {
            std::fs::remove_dir_all(&holder).ok();
            return Err(e);
        }
    } else {
        catalog = crate::catalog::import_legacy(Path::new(source), &candidate)?;
    }
    // Apply before committing the folder, retaining the previous catalog on error.
    let old_catalog = engine.catalog.clone();
    let old_profiles = engine.profiles.clone();
    engine.catalog = catalog;
    engine.profiles = candidate.clone();
    if let Err(e) = engine.apply_index(engine.catalog.index) {
        engine.catalog = old_catalog;
        engine.profiles = old_profiles;
        let _ = engine.apply_index(engine.catalog.index);
        std::fs::remove_dir_all(&holder).ok();
        return Err(e);
    }
    let backup = engine
        .root
        .join(format!("profiles-backup-{}", crate::util::now_nanos()));
    let swap = std::fs::rename(&old_profiles, &backup)
        .and_then(|_| std::fs::rename(&candidate, &old_profiles));
    match swap {
        // The candidate (junction or imported dir) was renamed onto the original
        // profiles path, so keep `engine.profiles` there: writes then go through
        // the link into the shared folder. Leaving it at the candidate path would
        // silently recreate `profiles-import-*/profiles` on the next catalog save.
        Ok(()) => {
            engine.profiles = old_profiles;
            engine.reset_catalog_baseline();
            Ok(())
        }
        Err(e) => {
            let _ = std::fs::rename(&backup, &old_profiles);
            engine.catalog = old_catalog;
            engine.profiles = old_profiles;
            let _ = engine.apply_index(engine.catalog.index);
            std::fs::remove_dir_all(&holder).ok();
            Err(e.to_string())
        }
    }
}

// ---------------------------------------------------------------- scripts

fn tray_run(engine: &mut Engine) -> Result<Json, String> {
    let path = yscalar_str(&engine.settings, "trayScriptPath");
    if path.is_empty() {
        return Err("Choose a tray script first".into());
    }
    let bytes = crate::fetch::local_file_body(&engine.root, &path)?;
    let code = String::from_utf8_lossy(&bytes).to_string();
    let (value, _) = crate::scripts::script(&engine.root, "tray", &code, "run", &Json::Null, &[])?;
    Ok(Json::String(match value {
        Json::String(s) => s,
        other => other.to_string(),
    }))
}

fn run_action(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let key = q.str("key");
    let scripts_text = yscalar_str(&engine.settings, "scriptsText");
    let m = crate::yamlx::decode_mapping_str(&scripts_text)?;
    let spec = m
        .get("scripts")
        .and_then(|v| v.as_mapping())
        .and_then(|s| s.get(&key))
        .and_then(|v| v.as_mapping())
        .cloned()
        .ok_or_else(|| format!("no script configured for {key:?}"))?;
    let code = {
        let inline = yscalar_str(&spec, "code");
        if !inline.is_empty() {
            inline
        } else {
            let file = yscalar_str(&spec, "file");
            if file.is_empty() {
                return Err("configure a script with code or file".into());
            }
            String::from_utf8_lossy(&crate::fetch::local_file_body(&engine.root, &file)?)
                .to_string()
        }
    };
    let data: Json = match key.as_str() {
        "profile" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            engine.catalog.files[i].to_public_json()
        }
        "proxy" => {
            let name = q.str("name");
            engine
                .core
                .request("GET", &format!("/proxies/{}", url_path_escape(&name)), None)?
        }
        _ => return Err("invalid action".into()),
    };
    let (value, _) = crate::scripts::script(&engine.root, "actions", &code, "run", &data, &[])?;
    Ok(value)
}

fn script_test(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let text = q.str("text");
    let metadata = q.value("value").unwrap_or(json!({}));
    if !metadata.is_object() {
        return Err("invalid test metadata".into());
    }
    // Persist the script as a preference (Go setPreference testScriptContent).
    set_preference(engine, "testScriptContent", Some(json!(text)))?;

    // Parse rule providers from the running config.
    let mut providers = Vec::new();
    if let Ok(runtime) = std::fs::read_to_string(engine.root.join("runtime.yaml")) {
        if let Ok(m) = crate::yamlx::decode_mapping_str(&runtime) {
            if let Some(rps) = m.get("rule-providers").and_then(|v| v.as_mapping()) {
                for (name, spec) in rps {
                    if let Yaml::Mapping(sm) = spec {
                        providers.push(crate::starlark::ProviderSpec {
                            name: ystr(name),
                            r#type: yscalar_str(sm, "type"),
                            behavior: yscalar_str(sm, "behavior"),
                            format: yscalar_str(sm, "format"),
                            path: yscalar_str(sm, "path"),
                            payload: sm
                                .get("payload")
                                .and_then(|v| v.as_sequence())
                                .map(|s| s.iter().map(ystr).collect())
                                .unwrap_or_default(),
                        });
                    }
                }
            }
        }
    }
    let env = crate::starlark::ScriptEnv {
        home: engine.root.clone(),
        endpoint: engine.core.endpoint.clone(),
        secret: engine.core.secret.clone(),
        providers,
    };
    let outcome = crate::starlark::evaluate(&text, &metadata, &env)?;
    Ok(json!({"result": outcome.result, "logs": outcome.logs}))
}

// ---------------------------------------------------------------- profile actions

fn profile_action(engine: &mut Engine, method: &str, q: &Args) -> Result<Json, String> {
    match method {
        "profile-model" | "profile-model-save" => {
            let id = q.str("id");
            let i = crate::catalog::find_profile(&engine.catalog, &id)?;
            profile_model(engine, i, q, method == "profile-model-save")
        }
        "profile-info" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            let p = &engine.catalog.files[i];
            Ok(json!({
                "name": p.name,
                "url": p.url,
                "interval": p.interval,
                "headers": p.more.get("headers").and_then(|v| v.as_str()).unwrap_or(""),
                "cron": p.more.get("cron").and_then(|v| v.as_str()).unwrap_or(""),
                "homeWeb": p.more.get("homeWeb").and_then(|v| v.as_str()).unwrap_or(""),
            }))
        }
        "profile-settings" => {
            let id = q.str("id");
            let i = crate::catalog::find_profile(&engine.catalog, &id)?;
            let value = q.value("value").ok_or("invalid profile settings")?;
            profile_settings(engine, i, &value).map(|_| Json::Null)
        }
        "profile-copy" => {
            let name = q.str("name").trim().to_string();
            if name.is_empty() {
                return Err("enter a name".into());
            }
            let id = q.str("id");
            let i = crate::catalog::find_profile(&engine.catalog, &id)?;
            let bytes = std::fs::read(engine.profiles.join(&engine.catalog.files[i].time))
                .map_err(|e| e.to_string())?;
            let p = Profile {
                name,
                time: format!("{}.yml", crate::util::now_nanos()),
                ..Default::default()
            };
            commit_profile(engine, "import", -1, p, bytes)
        }
        "profile-reveal" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            let path = engine.profiles.join(&engine.catalog.files[i].time);
            crate::sysops::reveal_file(&path).map(|_| Json::Null)
        }
        "profile-external" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            let path = engine.profiles.join(&engine.catalog.files[i].time);
            crate::sysops::open_folder(&path).map(|_| Json::Null)
        }
        "profile-home" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            let address = engine.catalog.files[i]
                .more
                .get("homeWeb")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .to_string();
            if !web_address(&address) {
                return Err("no profile home page".into());
            }
            crate::sysops::open_url(&address).map(|_| Json::Null)
        }
        "profile-qr" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            let url = engine.catalog.files[i].url.clone();
            if !web_address(&url) {
                return Err("no subscription URL".into());
            }
            let value = if q.str("key") == "scheme" {
                format!(
                    "clash://install-config?url={}",
                    urlencode(&url).replace('+', "%20")
                )
            } else {
                url
            };
            let png = qr_png(&value)?;
            Ok(Json::String(base64_encode(&png)))
        }
        "profile-parsers" => {
            let i = crate::catalog::find_profile(&engine.catalog, &q.str("id"))?;
            let url = engine.catalog.files[i].url.clone();
            let parsers_text = yscalar_str(&engine.settings, "profileParsersText");
            let mut matches = Vec::new();
            if let Ok(m) = crate::yamlx::decode_mapping_str(&parsers_text) {
                if let Some(rules) = m.get("parsers").and_then(|v| v.as_sequence()) {
                    for rule in rules {
                        if let Yaml::Mapping(rm) = rule {
                            let exact = yscalar_str(rm, "url");
                            let pattern = yscalar_str(rm, "reg");
                            if !exact.is_empty() {
                                if exact == url {
                                    matches.push(exact);
                                }
                                continue;
                            }
                            if !pattern.is_empty() {
                                if let Ok(rx) = regex::Regex::new(&pattern) {
                                    if rx.is_match(&url) {
                                        matches.push(pattern);
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Ok(json!(matches))
        }
        "profile-diff" => profile_diff(engine, q),
        "profile-add-rule" => profile_add_rule(engine, q),
        "profile-section" => profile_section(engine, q),
        other => Err(format!("unknown profile action {other:?}")),
    }
}

fn web_address(value: &str) -> bool {
    url::Url::parse(value)
        .map(|u| ["https", "http"].contains(&u.scheme()) && u.host_str().is_some())
        .unwrap_or(false)
}

fn qr_png(value: &str) -> Result<Vec<u8>, String> {
    use qrcode::types::EcLevel;
    use qrcode::QrCode;
    let code = QrCode::with_error_correction_level(value.as_bytes(), EcLevel::M)
        .map_err(|e| e.to_string())?;
    let colors = code.to_colors();
    let width = code.width();
    let quiet = 4;
    let total = (width + quiet * 2) as u32;
    let scale = 8u32;
    let pixels = (total * scale) as usize;
    let mut img = vec![255u8; pixels * pixels];
    for my in 0..total {
        for mx in 0..total {
            let qx = mx as i64 - quiet as i64;
            let qy = my as i64 - quiet as i64;
            let dark = qx >= 0
                && qy >= 0
                && qx < width as i64
                && qy < width as i64
                && colors[qy as usize * width + qx as usize] == qrcode::Color::Dark;
            if dark {
                for sy in 0..scale as usize {
                    for sx in 0..scale as usize {
                        let px = (my as usize * scale as usize + sy) * pixels
                            + (mx as usize * scale as usize + sx);
                        img[px] = 0;
                    }
                }
            }
        }
    }
    let mut out = Vec::new();
    {
        let mut encoder = png::Encoder::new(&mut out, pixels as u32, pixels as u32);
        encoder.set_color(png::ColorType::Grayscale);
        encoder.set_depth(png::BitDepth::Eight);
        let mut writer = encoder.write_header().map_err(|e| e.to_string())?;
        writer.write_image_data(&img).map_err(|e| e.to_string())?;
    }
    Ok(out)
}

fn base64_encode(data: &[u8]) -> String {
    use base64::Engine as _;
    base64::engine::general_purpose::STANDARD.encode(data)
}

fn profile_settings(engine: &mut Engine, i: usize, value: &Json) -> Result<(), String> {
    let name = crate::util::scalar_str(Some(value), "name")
        .trim()
        .to_string();
    let address = crate::util::scalar_str(Some(value), "url")
        .trim()
        .to_string();
    let interval = crate::util::scalar_str(Some(value), "interval")
        .trim()
        .parse::<i64>()
        .unwrap_or(i64::MIN);
    if name.is_empty()
        || (!address.is_empty() && !web_address(&address))
        || interval == i64::MIN
        || !(0..=8760).contains(&interval)
    {
        return Err(
            "enter a name, a valid subscription URL and an update interval between 0 and 8760"
                .into(),
        );
    }
    let schedule = crate::util::scalar_str(Some(value), "cron")
        .trim()
        .to_string();
    if !schedule.is_empty() {
        crate::cronx::CronSchedule::parse(&schedule)?;
    }
    let old = engine.catalog.files[i].clone();
    let p = &mut engine.catalog.files[i];
    p.name = name;
    p.url = address;
    p.interval = interval;
    for key in ["headers", "cron"] {
        let v = crate::util::scalar_str(Some(value), key);
        if !v.is_empty() {
            p.more.insert(Yaml::String(key.into()), Yaml::String(v));
        } else {
            p.more.remove(Yaml::String(key.into()));
        }
    }
    if let Err(e) = engine.save_catalog() {
        engine.catalog.files[i] = old;
        return Err(e);
    }
    Ok(())
}

/// Profile model read/save with a SHA256 revision guard. Unchanged top-level
/// sections keep their raw text (comments and formatting), mirroring the Go
/// yaml.Node behavior at section granularity.
fn profile_model(engine: &mut Engine, i: usize, q: &Args, save: bool) -> Result<Json, String> {
    use sha2::{Digest, Sha256};
    let profile = &engine.catalog.files[i];
    let id = &profile.time;
    let path = engine.profiles.join(id);
    let mut raw = std::fs::read(&path).map_err(|e| e.to_string())?;
    let mut hash = Sha256::digest(&raw);
    if !profile.url.is_empty() {
        let change = companion(&path.to_string_lossy(), ".change");
        if let Some(edit) = read_optional(Path::new(&change))? {
            hash = Sha256::new()
                .chain_update(hash)
                .chain_update(&edit)
                .finalize();
            raw = edit;
        }
    }
    let revision: String = hash.iter().map(|b| format!("{b:02x}")).collect();
    if save && revision != q.str("text") {
        return Err("profile changed on disk: reopen the editor before saving".into());
    }
    let mapping = crate::yamlx::decode_mapping_bytes(&raw)?;
    let keys = ["proxies", "proxy-groups", "rules"];
    let mut model = JsonMap::new();
    model.insert("revision".into(), json!(revision));
    for key in keys {
        let value = match mapping.get(key) {
            None | Some(Yaml::Null) => json!([]),
            Some(seq @ Yaml::Sequence(_)) => yaml_to_json(seq),
            _ => return Err(format!("{key} must be a list")),
        };
        model.insert(key.into(), value);
    }
    if !save {
        return Ok(Json::Object(model));
    }
    let changes = q.value("value").ok_or("expected profile lists")?;
    if !changes.is_object() {
        return Err("expected profile lists".into());
    }
    let mut replacements: Vec<(String, Yaml)> = Vec::new();
    for key in keys {
        let Some(update) = changes.get(key) else {
            continue;
        };
        if !update.is_array() {
            return Err(format!("{key} must be a list"));
        }
        let current = model.get(key).cloned().unwrap_or(json!([]));
        if current != *update {
            replacements.push((key.to_string(), json_to_yaml_value(update)));
        }
    }
    if replacements.is_empty() {
        return Ok(Json::Null);
    }
    let text = String::from_utf8_lossy(&raw);
    let out = crate::yamlx::replace_sections(&text, mapping, replacements)?;
    let edit_payload = json!({"id": id, "text": out});
    write_profile(engine, "edit", &Args::new(&edit_payload))
}

fn profile_add_rule(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let rule = q.str("text").trim().to_string();
    if rule.is_empty() || rule.contains(['\r', '\n']) {
        return Err("enter a valid rule".into());
    }
    let parts: Vec<&str> = rule.split(',').collect();
    if parts.len() < 2 || parts[0].trim().is_empty() || parts[1].trim().is_empty() {
        return Err("invalid rule format".into());
    }
    let id = q.str("id");
    // Use `read` semantics (change-file overlay included).
    let read_payload = json!({"id": id});
    let read_args = Args::new(&read_payload);
    let raw = read_rename_delete(engine, "read", &read_args)?;
    let text = raw.as_str().unwrap_or("");
    // Legacy profiles can carry control characters; sanitize like the apply path.
    let mapping = crate::yamlx::decode_mapping_bytes(text.as_bytes())?;
    let mut rules = match mapping.get("rules") {
        None | Some(Yaml::Null) => vec![],
        Some(Yaml::Sequence(items)) => items.clone(),
        _ => return Err("rules must be a list".into()),
    };
    if rules
        .iter()
        .any(|v| v.as_str().is_some_and(|s| s.trim() == rule))
    {
        return Ok(json!({"added": false, "rule": rule}));
    }
    rules.insert(0, Yaml::String(rule.clone()));
    let out = crate::yamlx::replace_sections(
        text,
        mapping,
        vec![("rules".into(), Yaml::Sequence(rules))],
    )?;
    let edit_payload = json!({"id": id, "text": out});
    write_profile(engine, "edit", &Args::new(&edit_payload))?;
    Ok(json!({"added": true, "rule": rule}))
}

fn profile_diff(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let id = q.str("id");
    let i = crate::catalog::find_profile(&engine.catalog, &id)?;
    let path = engine.profiles.join(&engine.catalog.files[i].time);
    let base_path = PathBuf::from(companion(&path.to_string_lossy(), ".base"));
    let change_path = PathBuf::from(companion(&path.to_string_lossy(), ".change"));
    let before_base = read_optional(&base_path)?;
    let before_change = read_optional(&change_path)?;
    match q.str("key").as_str() {
        "init" => {
            if before_base.is_some() || before_change.is_some() {
                return Err("diff files already exist".into());
            }
            let b = std::fs::read(&path).map_err(|e| e.to_string())?;
            write_changes(&[
                FileChange {
                    path: PathBuf::from(&base_path),
                    before: None,
                    after: b.clone(),
                },
                FileChange {
                    path: PathBuf::from(&change_path),
                    before: None,
                    after: b.clone(),
                },
            ])?;
            return Ok(
                json!({"exists": true, "base": String::from_utf8_lossy(&b), "change": String::from_utf8_lossy(&b)}),
            );
        }
        "delete" => {
            delete_files(engine, &[base_path, change_path], |_| Ok(()))?;
            return Ok(Json::Null);
        }
        "save" => {
            if before_base.is_none() || before_change.is_none() {
                return Err("initialize diff files first".into());
            }
            let text = q.str("text");
            crate::yamlx::decode_mapping_bytes(text.as_bytes())?;
            atomic_file(&change_path, text.as_bytes()).map_err(|e| e.to_string())?;
            return Ok(Json::Null);
        }
        _ => {}
    }
    Ok(json!({
        "exists": before_base.is_some() || before_change.is_some(),
        "base": before_base.as_deref().map(|b| String::from_utf8_lossy(b).to_string()).unwrap_or_default(),
        "change": before_change.as_deref().map(|b| String::from_utf8_lossy(b).to_string()).unwrap_or_default(),
    }))
}

fn profile_section(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let key = q.str("key");
    if ![
        "proxies",
        "proxy-groups",
        "rules",
        "proxy-providers",
        "rule-providers",
    ]
    .contains(&key.as_str())
    {
        return Err("unknown section".into());
    }
    let id = q.str("id");
    let read_payload = json!({"id": id});
    let read_args = Args::new(&read_payload);
    let raw = read_rename_delete(engine, "read", &read_args)?;
    let text = raw.as_str().unwrap_or("");
    // Legacy profiles can carry control characters; sanitize like the apply path.
    let mapping = crate::yamlx::decode_mapping_bytes(text.as_bytes())?;
    let value = q.value("value");
    match value {
        None => {
            let node = mapping.get(&key).cloned().unwrap_or_else(|| {
                if key.ends_with("providers") {
                    Yaml::Mapping(Mapping::new())
                } else {
                    Yaml::Sequence(vec![])
                }
            });
            Ok(Json::String(
                serde_yaml_ng::to_string(&node).map_err(|e| e.to_string())?,
            ))
        }
        Some(v) => {
            let yaml_text = v.as_str().ok_or("expected YAML text")?;
            let node: Yaml = serde_yaml_ng::from_str(yaml_text).map_err(|e| e.to_string())?;
            let kind_ok = if key.ends_with("providers") {
                node.is_mapping()
            } else {
                node.is_sequence()
            };
            if !kind_ok {
                return Err(format!("invalid YAML for {key}"));
            }
            let out = crate::yamlx::replace_sections(text, mapping, vec![(key, node)])?;
            let edit_payload = json!({"id": id, "text": out});
            write_profile(engine, "edit", &Args::new(&edit_payload))
        }
    }
}

// ---------------------------------------------------------------- provider files

fn provider_file(engine: &mut Engine, method: &str, q: &Args) -> Result<Json, String> {
    let name = q.str("name");
    let mut data: Option<Mapping> = None;
    if engine.catalog.index >= 0 {
        let idx = engine.catalog.index as usize;
        data = Some(crate::yamlx::read_mapping(
            &engine.profiles.join(&engine.catalog.files[idx].time),
        )?);
    }
    let path = data
        .as_ref()
        .and_then(|m| m.get("proxy-providers"))
        .and_then(|v| v.as_mapping())
        .and_then(|p| p.get(&name))
        .and_then(|v| v.as_mapping())
        .and_then(|p| p.get("path"))
        .and_then(|v| v.as_str())
        .map(String::from)
        .ok_or("This provider has no local file")?;
    let resolved = if Path::new(&path).is_absolute() {
        PathBuf::from(&path)
    } else {
        engine.root.join(&path)
    };
    let resolved = crate::util::canonical_path_checked(&resolved).map_err(|e| e.to_string())?;
    let root = crate::util::canonical_path_checked(&engine.root).map_err(|e| e.to_string())?;
    if !resolved.starts_with(&root) {
        return Err("provider file is outside the core data directory".into());
    }
    if method == "provider-read" {
        let b = std::fs::read(&resolved).map_err(|e| e.to_string())?;
        return Ok(Json::String(String::from_utf8_lossy(&b).to_string()));
    }
    let bytes = q.str("text").into_bytes();
    let m = crate::yamlx::decode_mapping_bytes(&bytes)?;
    if !m.get("proxies").map(|v| v.is_sequence()).unwrap_or(false) {
        return Err("expected a provider proxies list".into());
    }
    let old = std::fs::read(&resolved).map_err(|e| e.to_string())?;
    if old == bytes {
        return Ok(Json::Null);
    }
    atomic_file(&resolved, &bytes).map_err(|e| e.to_string())?;
    if let Err(e) = engine.apply_index(engine.catalog.index) {
        let _ = atomic_file(&resolved, &old);
        let _ = engine.apply_index(engine.catalog.index);
        return Err(e);
    }
    Ok(Json::Null)
}

// ---------------------------------------------------------------- mmdb update

fn update_mmdb(engine: &mut Engine, q: &Args) -> Result<(), String> {
    let address = q.str("url");
    let license = q.str("text");
    let notify_progress = q.str("choice") == "progress";
    let target = Arc::clone(&engine.event_target);
    let notify: Option<Arc<dyn Fn(i64) + Send + Sync>> = if notify_progress {
        Some(Arc::new(move |percent: i64| {
            target.emit(&json!({"event": "geo-progress", "value": percent}).to_string());
        }))
    } else {
        None
    };
    let body = crate::geo::download_mmdb(&address, &license, notify.as_ref())?;
    replace_database(engine, &body)?;
    if notify_progress {
        emit_geo_progress(engine, 100);
    }
    engine.settings.insert(
        Yaml::String("geoURL".into()),
        Yaml::String(address.trim().to_string()),
    );
    engine.settings.insert(
        Yaml::String("geoLicense".into()),
        Yaml::String(license.trim().to_string()),
    );
    engine.persist()
}

// ---------------------------------------------------------------- android

fn android_render_runtime(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    let dns_servers: Vec<String> = q
        .value("dnsServers")
        .and_then(|v| v.as_array().cloned())
        .map(|arr| {
            arr.into_iter()
                .filter_map(|x| x.as_str().map(String::from))
                .collect()
        })
        .unwrap_or_default();
    let tun_fd = q
        .value("tunFd")
        .or_else(|| q.value("fileDescriptor"))
        .and_then(|v| v.as_i64());
    let base = match std::fs::read_to_string(engine.root.join("runtime.yaml")) {
        Ok(text) => text,
        Err(_) => {
            // Render a fresh config when runtime.yaml is missing.
            let settings = engine.settings.clone();
            let rendered = engine.core.render(None, &settings, None, &engine.root)?;
            serde_yaml_ng::to_string(&rendered).map_err(|e| e.to_string())?
        }
    };
    let yaml = crate::android::render_runtime_yaml(&base, &dns_servers, tun_fd)
        .ok_or_else(|| "invalid runtime configuration for the VPN tunnel".to_string())?;
    Ok(json!({
        "yaml": yaml,
        "coreSecret": yscalar_str(&engine.settings, "coreSecret"),
    }))
}

fn android_vpn_state(engine: &mut Engine, q: &Args) -> Result<Json, String> {
    if let Some(endpoint) = q
        .value("controllerEndpoint")
        .and_then(|v| v.as_str().map(str::to_string))
        .filter(|s| !s.is_empty())
    {
        engine.core.endpoint = endpoint;
    }
    if let Some(secret) = q
        .value("coreSecret")
        .and_then(|v| v.as_str().map(str::to_string))
        .filter(|s| !s.is_empty())
    {
        engine.core.secret = secret;
    }
    let mut state = engine.vpn_state.lock().unwrap();
    if let Json::Object(obj) = q.raw {
        for (k, v) in obj {
            state.insert(Yaml::String(k.clone()), json_to_yaml_value(v));
        }
    }
    // Normalize the Android mem-limit convention (0 = unlimited, negative =
    // 36 MiB default) if a raw limit is present, keeping bookkeeping consistent
    // with the M2 nativeStart contract.
    if let Some(raw) = state.get("memLimitMb").and_then(|v| v.as_i64()) {
        let normalized = crate::android::normalize_android_mem_limit_mb(raw)
            .map(|v| Yaml::Number(v.into()))
            .unwrap_or(Yaml::String("unlimited".into()));
        state.insert(Yaml::String("memLimitMbNormalized".into()), normalized);
    }
    Ok(yaml_to_json(&Yaml::Mapping(state.clone())))
}

#[cfg(any(target_os = "linux", test))]
fn parse_cap_eff_has_net_admin(status_text: &str) -> bool {
    const CAP_NET_ADMIN_BIT: u64 = 1u64 << 12;
    for line in status_text.lines() {
        if let Some(rest) = line.strip_prefix("CapEff:") {
            let hex = rest.trim();
            if let Ok(mask) = u64::from_str_radix(hex, 16) {
                return (mask & CAP_NET_ADMIN_BIT) != 0;
            }
        }
    }
    false
}

#[cfg(target_os = "linux")]
fn core_binary_has_cap_net_admin(bin: &std::path::Path) -> bool {
    for tool in ["getcap", "/usr/sbin/getcap", "/sbin/getcap"] {
        if let Ok(out) = std::process::Command::new(tool).arg(bin).output() {
            if out.status.success() {
                let text = String::from_utf8_lossy(&out.stdout).to_ascii_lowercase();
                if text.contains("cap_net_admin") {
                    return true;
                }
            }
            break;
        }
    }
    false
}

#[cfg(target_os = "linux")]
fn linux_tun_preflight(engine: &Engine) -> Result<(), String> {
    // A systemd --user unit does not gain CAP_NET_ADMIN by itself, so service
    // mode cannot be treated as proof that TUN setup will succeed.
    if let Ok(status_text) = std::fs::read_to_string("/proc/self/status") {
        if parse_cap_eff_has_net_admin(&status_text) {
            return Ok(());
        }
    }
    if core_binary_has_cap_net_admin(&engine.core.bin) {
        return Ok(());
    }
    let msg = "Start TUN listening error: configure tun interface: operation not permitted (cap_net_admin required)";
    let stamp = chrono::Local::now().to_rfc3339();
    engine
        .log
        .push(&format!("time=\"{stamp}\" level=error msg=\"{msg}\""));
    Err(msg.to_string())
}

#[cfg(test)]
mod tun_preflight_tests {
    use super::parse_cap_eff_has_net_admin;

    #[test]
    fn cap_eff_detects_cap_net_admin_bit_12() {
        assert!(!parse_cap_eff_has_net_admin(
            "Name:\ttest\nCapEff:\t0000000000000000\n"
        ));
        assert!(parse_cap_eff_has_net_admin(
            "Name:\ttest\nCapEff:\t0000000000001000\n"
        ));
        assert!(parse_cap_eff_has_net_admin(
            "Name:\ttest\nCapEff:\t000001ffffffffff\n"
        ));
        assert!(!parse_cap_eff_has_net_admin(
            "Name:\ttest\nCapEff:\t0000000000000fff\n"
        ));
    }
}

#[cfg(test)]
mod refresh_schedule_tests {
    use super::*;
    use chrono::TimeZone;
    use serde_yaml_ng::{Mapping, Value as Yaml};

    fn profile(interval: i64, cron: &str) -> Profile {
        let mut more = Mapping::new();
        if !cron.is_empty() {
            more.insert(Yaml::String("cron".into()), Yaml::String(cron.into()));
        }
        Profile {
            time: "a.yml".into(),
            url: "http://127.0.0.1/sub".into(),
            interval,
            more,
            ..Default::default()
        }
    }

    fn local(y: i32, m: u32, d: u32, h: u32, mi: u32) -> chrono::DateTime<chrono::Local> {
        chrono::Local.with_ymd_and_hms(y, m, d, h, mi, 0).unwrap()
    }

    #[test]
    fn interval_hours_and_cron_local_minute() {
        let old = std::time::SystemTime::UNIX_EPOCH;
        assert!(profile_refresh_due(
            &profile(1, ""),
            old,
            local(2026, 12, 1, 3, 0),
            None
        ));
        assert!(!profile_refresh_due(
            &profile(0, "0 9 * * *"),
            old,
            local(2026, 12, 1, 8, 0),
            None
        ));
        assert!(profile_refresh_due(
            &profile(0, "0 9 * * *"),
            old,
            local(2026, 12, 1, 9, 0),
            None
        ));
        assert!(!profile_refresh_due(
            &profile(0, "60 * * * *"),
            old,
            local(2026, 12, 1, 9, 0),
            None
        ));
    }

    #[test]
    fn run_due_refreshes_is_noop_until_ticker_flag() {
        let root = std::env::temp_dir().join(format!("cm-due-noop-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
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
        run_due_refreshes(&mut engine);
        assert!(!engine
            .refresh_due
            .load(std::sync::atomic::Ordering::Relaxed));
        engine.shutdown_signal();
        let _ = std::fs::remove_dir_all(&root);
    }
}
