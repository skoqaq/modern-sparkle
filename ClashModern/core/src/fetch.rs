//! Hardened subscription fetching (Go `fetchProfile`): clash.meta UA, per-request
//! header injection, direct/proxy fallback, BOM stripping, non-mapping rejection,
//! 32 MiB guard, Subscription-Userinfo / Profile-Update-Interval / Content-Disposition
//! parsing and a per-URL insecure-TLS allowlist.

use crate::catalog::Profile;
use serde_yaml_ng::{Mapping, Value as Yaml};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

pub const SUBSCRIPTION_BODY_LIMIT: u64 = 32 << 20;
pub const FETCH_TIMEOUT: Duration = Duration::from_secs(40);
pub const DEFAULT_UA: &str = "clash.meta";
pub const DEFAULT_MMDB_URL: &str =
    "https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/country.mmdb";

#[derive(Debug, Clone, Default)]
pub struct DownloadOptions {
    /// Engine home: script roots and log destinations for parsers.
    pub root: PathBuf,
    pub headers_text: String,
    pub unsafe_urls_text: String,
    pub parsers_text: String,
}

// ---------------------------------------------------------------- TLS allowlist

/// rustls client config that skips certificate verification entirely.
fn insecure_tls_config() -> Arc<rustls::ClientConfig> {
    #[derive(Debug)]
    struct SkipVerify {
        provider: Arc<rustls::crypto::CryptoProvider>,
    }
    impl rustls::client::danger::ServerCertVerifier for SkipVerify {
        fn verify_server_cert(
            &self,
            _end_entity: &rustls::pki_types::CertificateDer<'_>,
            _intermediates: &[rustls::pki_types::CertificateDer<'_>],
            _server_name: &rustls::pki_types::ServerName<'_>,
            _ocsp_response: &[u8],
            _now: rustls::pki_types::UnixTime,
        ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
            Ok(rustls::client::danger::ServerCertVerified::assertion())
        }

        fn verify_tls12_signature(
            &self,
            _message: &[u8],
            _cert: &rustls::pki_types::CertificateDer<'_>,
            _dss: &rustls::DigitallySignedStruct,
        ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
            Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
        }

        fn verify_tls13_signature(
            &self,
            _message: &[u8],
            _cert: &rustls::pki_types::CertificateDer<'_>,
            _dss: &rustls::DigitallySignedStruct,
        ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
            Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
        }

        fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
            self.provider
                .signature_verification_algorithms
                .supported_schemes()
        }
    }

    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let config = rustls::ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .expect("default protocol versions")
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(SkipVerify { provider }))
        .with_no_client_auth();
    Arc::new(config)
}

struct RustlsUreqStream(rustls::StreamOwned<rustls::ClientConnection, Box<dyn ureq::ReadWrite>>);

impl std::fmt::Debug for RustlsUreqStream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RustlsUreqStream").finish_non_exhaustive()
    }
}

impl Read for RustlsUreqStream {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        match self.0.read(buf) {
            Ok(n) => Ok(n),
            Err(e) if e.kind() == std::io::ErrorKind::ConnectionAborted => Ok(0),
            Err(e) => Err(e),
        }
    }
}

impl std::io::Write for RustlsUreqStream {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.write(buf)
    }
    fn flush(&mut self) -> std::io::Result<()> {
        self.0.flush()
    }
}

impl ureq::ReadWrite for RustlsUreqStream {
    fn socket(&self) -> Option<&std::net::TcpStream> {
        self.0.get_ref().socket()
    }
}

struct InsecureConnector {
    config: Arc<rustls::ClientConfig>,
}

impl ureq::TlsConnector for InsecureConnector {
    fn connect(
        &self,
        dns_name: &str,
        mut io: Box<dyn ureq::ReadWrite>,
    ) -> Result<Box<dyn ureq::ReadWrite>, ureq::Error> {
        let dns_name = dns_name
            .strip_prefix('[')
            .and_then(|s| s.strip_suffix(']'))
            .unwrap_or(dns_name);
        let sni = rustls::pki_types::ServerName::try_from(dns_name.to_string()).map_err(|e| {
            std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                format!("parsing '{dns_name}': {e}"),
            )
        })?;
        let mut sess =
            rustls::ClientConnection::new(Arc::clone(&self.config), sni).map_err(|e| {
                std::io::Error::new(
                    std::io::ErrorKind::InvalidData,
                    format!("tls connection creation failed: {e}"),
                )
            })?;
        sess.complete_io(&mut io).map_err(|e| {
            std::io::Error::new(
                std::io::ErrorKind::ConnectionAborted,
                format!("tls connection init failed: {e}"),
            )
        })?;
        Ok(Box::new(RustlsUreqStream(rustls::StreamOwned::new(
            sess, io,
        ))))
    }
}

fn base_builder() -> ureq::AgentBuilder {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(20))
        .timeout(FETCH_TIMEOUT)
        .redirects(0)
        .resolver(crate::scripts::safe_resolve)
}

fn same_origin(a: &str, b: &str) -> bool {
    let (Ok(ua), Ok(ub)) = (url::Url::parse(a), url::Url::parse(b)) else {
        return false;
    };
    ua.scheme().eq_ignore_ascii_case(ub.scheme())
        && ua.host_str().map(str::to_ascii_lowercase) == ub.host_str().map(str::to_ascii_lowercase)
        && ua.port_or_known_default() == ub.port_or_known_default()
}

fn resolve_redirect_url(current: &str, location: &str) -> Result<String, String> {
    if let Ok(abs) = url::Url::parse(location) {
        return Ok(abs.to_string());
    }
    let base = url::Url::parse(current).map_err(|_| "invalid redirect location".to_string())?;
    base.join(location)
        .map(|u| u.to_string())
        .map_err(|_| "invalid redirect location".to_string())
}

fn env_proxy() -> Option<ureq::Proxy> {
    for key in [
        "ALL_PROXY",
        "all_proxy",
        "HTTPS_PROXY",
        "https_proxy",
        "HTTP_PROXY",
        "http_proxy",
    ] {
        if let Ok(val) = std::env::var(key) {
            if !val.trim().is_empty() {
                if let Ok(p) = ureq::Proxy::new(val.trim()) {
                    return Some(p);
                }
            }
        }
    }
    None
}

/// The four transports mirrors Go's proxy/direct × normal/insecure matrix.
#[derive(Clone)]
pub struct FetchAgents {
    pub env: ureq::Agent,
    pub direct: ureq::Agent,
    pub env_insecure: ureq::Agent,
    pub direct_insecure: ureq::Agent,
    pub unsafe_urls: Vec<String>,
}

pub fn build_fetch_agents(opts: &DownloadOptions) -> FetchAgents {
    let env_proxy = env_proxy();
    let unsafe_urls = parse_unsafe_urls(&opts.unsafe_urls_text);
    let with_proxy = |b: ureq::AgentBuilder| match &env_proxy {
        Some(p) => b.proxy(p.clone()),
        None => b,
    };
    let insecure_connector = || {
        Arc::new(InsecureConnector {
            config: insecure_tls_config(),
        })
    };
    FetchAgents {
        env: with_proxy(base_builder()).build(),
        direct: base_builder().build(),
        env_insecure: with_proxy(base_builder())
            .tls_connector(insecure_connector())
            .build(),
        direct_insecure: base_builder().tls_connector(insecure_connector()).build(),
        unsafe_urls,
    }
}

pub fn parse_unsafe_urls(text: &str) -> Vec<String> {
    if text.trim().is_empty() {
        return Vec::new();
    }
    crate::yamlx::decode_mapping_str(text)
        .ok()
        .and_then(|m| m.get("urls").cloned())
        .and_then(|v| v.as_sequence().cloned())
        .map(|seq| {
            seq.iter()
                .map(crate::util::ystr)
                .filter(|s| !s.is_empty())
                .collect()
        })
        .unwrap_or_default()
}

// ---------------------------------------------------------------- headers

/// Apply raw `key: value` header lines; `X-CFW-Proxy: direct` forces the direct
/// transport instead of being sent (returns true when it did).
pub fn apply_header_lines(req: &mut ureq::Request, raw: &str) -> bool {
    let mut force_direct = false;
    for line in raw.split('\n') {
        let Some((key, val)) = line.split_once(':') else {
            continue;
        };
        let k = key.trim();
        let v = val.trim();
        if k.is_empty() {
            continue;
        }
        if k.eq_ignore_ascii_case("X-CFW-Proxy") {
            if v.eq_ignore_ascii_case("direct") {
                force_direct = true;
            }
            continue;
        }
        *req = req.clone().set(k, v);
    }
    force_direct
}

/// Pre-compute the forced-direct hint from settings + profile headers.
pub fn direct_hint(opts: &DownloadOptions, profile_headers: Option<&str>) -> bool {
    let mut hint = false;
    let scan = |raw: &str, hint: &mut bool| {
        for line in raw.split('\n') {
            if let Some((k, v)) = line.split_once(':') {
                if k.trim().eq_ignore_ascii_case("X-CFW-Proxy")
                    && v.trim().eq_ignore_ascii_case("direct")
                {
                    *hint = true;
                }
            }
        }
    };
    if let Ok(m) = crate::yamlx::decode_mapping_str(&opts.headers_text) {
        if let Some(headers) = m.get("headers").and_then(|v| v.as_mapping()).cloned() {
            for (k, v) in headers {
                if crate::util::ystr(&k).eq_ignore_ascii_case("X-CFW-Proxy")
                    && crate::util::ystr(&v).eq_ignore_ascii_case("direct")
                {
                    hint = true;
                }
            }
        }
    }
    if let Some(h) = profile_headers {
        scan(h, &mut hint);
    }
    hint
}

// ---------------------------------------------------------------- fetch

pub struct Fetched {
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
}

/// Loopback subscriptions (local test servers) match Go `isLoopbackHost` direct fetch.
fn subscription_fetch_loopback_allowed(url: &str) -> bool {
    let Ok(parsed) = url::Url::parse(url) else {
        return false;
    };
    let Some(host) = parsed.host_str() else {
        return false;
    };
    host.eq_ignore_ascii_case("localhost")
        || host
            .trim_matches(['[', ']'])
            .parse::<std::net::IpAddr>()
            .map(|ip| ip.is_loopback())
            .unwrap_or(false)
}

/// SSRF rules apply on redirect hops; the initial loopback URL is allowed for fetch.
fn validate_subscription_fetch_hop(current: &str, initial: &str) -> Result<(), String> {
    if current == initial && subscription_fetch_loopback_allowed(current) {
        return Ok(());
    }
    crate::scripts::validate_subscription_url(current).map(|_| ())
}

fn do_once(
    agents: &FetchAgents,
    direct: bool,
    url: &str,
    profile_headers: Option<&str>,
    opts: &DownloadOptions,
) -> Result<Fetched, String> {
    let mut current = url.to_string();
    for _ in 0..10 {
        validate_subscription_fetch_hop(&current, url)?;
        let hop_unsafe = agents.unsafe_urls.iter().any(|u| u == &current);
        let agent = match (hop_unsafe, direct) {
            (true, true) => &agents.direct_insecure,
            (true, false) => &agents.env_insecure,
            (false, true) => &agents.direct,
            (false, false) => &agents.env,
        };
        let mut req = agent
            .get(&current)
            .set("User-Agent", DEFAULT_UA)
            .set("Pragma", "no-cache");
        // Subscription credentials/custom headers stay scoped to the initial
        // origin; a cross-origin redirect must not receive them.
        if same_origin(url, &current) {
            if let Ok(m) = crate::yamlx::decode_mapping_str(&opts.headers_text) {
                if let Some(headers) = m.get("headers").and_then(|v| v.as_mapping()).cloned() {
                    for (k, v) in headers {
                        let key = crate::util::ystr(&k);
                        let val = crate::util::ystr(&v);
                        if key.is_empty() || key.eq_ignore_ascii_case("X-CFW-Proxy") {
                            continue;
                        }
                        req = req.set(&key, &val);
                    }
                }
            }
            if let Some(headers) = profile_headers {
                let _ = apply_header_lines(&mut req, headers);
            }
        }
        use ureq::OrAnyStatus;
        let resp = req.call().or_any_status().map_err(|e| e.to_string())?;
        let status = resp.status();
        if (301..=308).contains(&status) && status != 304 {
            let loc = resp
                .header("Location")
                .ok_or_else(|| "redirect without Location".to_string())?;
            current = resolve_redirect_url(&current, loc)?;
            continue;
        }
        if !(200..300).contains(&status) {
            return Err(format!("subscription returned HTTP {status}"));
        }
        let mut headers = Vec::new();
        for name in resp.headers_names() {
            if let Some(v) = resp.header(&name) {
                headers.push((name.to_ascii_lowercase(), v.to_string()));
            }
        }
        let mut body: Vec<u8> = Vec::new();
        resp.into_reader()
            .take(SUBSCRIPTION_BODY_LIMIT + 1)
            .read_to_end(&mut body)
            .map_err(|e| e.to_string())?;
        if body.len() as u64 > SUBSCRIPTION_BODY_LIMIT {
            return Err("subscription exceeds 32 MiB".into());
        }
        let body = crate::yamlx::sanitize_yaml_bytes(body);
        if body.iter().all(|c| c.is_ascii_whitespace()) {
            return Err("subscription returned an empty response".into());
        }
        return Ok(Fetched { headers, body });
    }
    Err("stopped after 10 redirects".into())
}

fn header_value<'a>(headers: &'a [(String, String)], name: &str) -> &'a str {
    headers
        .iter()
        .find(|(k, _)| k.eq_ignore_ascii_case(name))
        .map(|(_, v)| v.as_str())
        .unwrap_or("")
}

fn normalize_subscription_url(raw: &str) -> Result<String, String> {
    let mut parsed =
        url::Url::parse(raw).map_err(|_| "enter an HTTP or HTTPS subscription URL".to_string())?;
    let Some(host) = parsed.host_str() else {
        return Ok(raw.to_string());
    };
    let ascii = if host.is_ascii() {
        host.to_string()
    } else {
        idna::domain_to_ascii(host).map_err(|_| "invalid domain in subscription URL".to_string())?
    };
    if !ascii.is_ascii() {
        return Err("invalid domain in subscription URL".into());
    }
    parsed
        .set_host(Some(ascii.as_str()))
        .map_err(|_| "invalid domain in subscription URL".to_string())?;
    Ok(parsed.to_string())
}

/// Fetch a subscription, applying parsers when configured.
pub fn fetch_profile(profile: &mut Profile, opts: &DownloadOptions) -> Result<Vec<u8>, String> {
    let fetch_url = normalize_subscription_url(&profile.url)?;
    let parsed = url::Url::parse(&fetch_url)
        .map_err(|_| "enter an HTTP or HTTPS subscription URL".to_string())?;
    if parsed.host_str().is_none_or(|h| h.is_empty())
        || !["http", "https"].contains(&parsed.scheme())
    {
        return Err("enter an HTTP or HTTPS subscription URL".into());
    }
    let agents = build_fetch_agents(opts);
    let profile_headers = profile
        .more
        .get("headers")
        .and_then(|v| v.as_str())
        .map(String::from);
    let forced_direct = direct_hint(opts, profile_headers.as_deref());

    let host = parsed.host_str().unwrap_or("").to_string();
    let loopback = host.eq_ignore_ascii_case("localhost")
        || host
            .trim_matches(['[', ']'])
            .parse::<std::net::IpAddr>()
            .map(|ip| ip.is_loopback())
            .unwrap_or(false);

    // First attempt through any configured environment proxy; fall back to direct.
    // Loopback hosts are always fetched directly (Go isLoopbackHost).
    let direct = forced_direct || loopback;
    let mut result = do_once(
        &agents,
        direct,
        &fetch_url,
        profile_headers.as_deref(),
        opts,
    );
    if result.is_err() && !direct && !loopback {
        if let Ok(second) = do_once(&agents, true, &fetch_url, profile_headers.as_deref(), opts) {
            result = Ok(second);
        }
    }
    let fetched = result?;

    let mut body = fetched.body;
    body = apply_parsers(profile, &body, opts)?;
    crate::yamlx::decode_mapping_bytes(&body).map_err(|e| format!("invalid subscription: {e}"))?;

    if profile.name.is_empty() {
        let mut name = parsed.path().rsplit('/').next().unwrap_or("").to_string();
        if name.is_empty() || name == "." || name == "/" {
            name = parsed.host_str().unwrap_or("").to_string();
        }
        profile.name = name;
        let disposition = header_value(&fetched.headers, "content-disposition");
        let filename = extract_disposition_filename(disposition);
        if !filename.is_empty() {
            profile.name = filename;
        }
    }

    profile.sub_info = subinfo(header_value(&fetched.headers, "subscription-userinfo"));
    if profile.sub_info.is_empty() {
        if let Some(line) = first_subscription_comment(&body) {
            profile.sub_info = subinfo(&line);
        }
    }
    if let Some(hrs) = header_value(&fetched.headers, "profile-update-interval")
        .trim()
        .parse::<i64>()
        .ok()
        .filter(|h| *h >= 0)
    {
        profile.interval = hrs.min(8760);
    }
    let homepage = header_value(&fetched.headers, "profile-web-page-url");
    if !homepage.is_empty() {
        profile.more.insert(
            Yaml::String("homeWeb".into()),
            Yaml::String(homepage.to_string()),
        );
    }
    Ok(body)
}

fn first_subscription_comment(body: &[u8]) -> Option<String> {
    let text = String::from_utf8_lossy(body);
    for line in text.lines() {
        let trimmed = line.trim_start();
        if let Some(rest) = trimmed.strip_prefix('#') {
            let rest = rest.trim_start();
            if let Some(value) = rest
                .strip_prefix("subscription-userinfo:")
                .or_else(|| rest.strip_prefix("Subscription-Userinfo:"))
            {
                return Some(value.trim().to_string());
            }
        }
        if !trimmed.is_empty() && !trimmed.starts_with('#') {
            break;
        }
    }
    None
}

/// Parse `upload=..; download=..; total=..; expire=..` into the subInfo mapping.
pub fn subinfo(header: &str) -> Mapping {
    let mut m = Mapping::new();
    for part in header.split(';') {
        let Some((k, v)) = part.trim().split_once('=') else {
            continue;
        };
        let k = k.trim();
        let v = v.trim();
        if let Ok(n) = v.parse::<i64>() {
            if n >= 0 && ["upload", "download", "total", "expire"].contains(&k) {
                m.insert(Yaml::String(k.to_string()), Yaml::Number(n.into()));
            }
        }
    }
    m
}

/// RFC 5987 / 6266 Content-Disposition filename extraction.
pub fn extract_disposition_filename(header: &str) -> String {
    if header.is_empty() {
        return String::new();
    }
    let rx5987 = regex::Regex::new(r#"(?i)filename\*=(?:UTF-8''|utf-8'')?([^;\r\n]+)"#).unwrap();
    if let Some(m) = rx5987.captures(header) {
        let raw = m
            .get(1)
            .map(|g| g.as_str())
            .unwrap_or("")
            .trim()
            .trim_matches('"');
        if let Ok(decoded) = percent_encoding::percent_decode_str(raw).decode_utf8() {
            let decoded = decoded.to_string();
            if !decoded.trim().is_empty() {
                return basename_of(&decoded);
            }
        }
    }
    let rx = regex::Regex::new(r#"(?i)filename="?([^";\r\n]+)"?"#).unwrap();
    if let Some(m) = rx.captures(header) {
        let name = m.get(1).map(|g| g.as_str()).unwrap_or("").trim();
        if !name.is_empty() {
            return basename_of(name);
        }
    }
    String::new()
}

fn basename_of(p: &str) -> String {
    std::path::Path::new(p)
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| p.to_string())
}

/// Apply matching profile parsers (yaml patch / code) to fetched bytes.
pub fn apply_parsers(
    profile: &Profile,
    body: &[u8],
    opts: &DownloadOptions,
) -> Result<Vec<u8>, String> {
    if opts.parsers_text.trim().is_empty() {
        return Ok(body.to_vec());
    }
    let m = crate::yamlx::decode_mapping_str(&opts.parsers_text)?;
    let rules = m
        .get("parsers")
        .and_then(|v| v.as_sequence())
        .cloned()
        .unwrap_or_default();
    let mut out = body.to_vec();
    for rule in &rules {
        let rule = match rule {
            Yaml::Mapping(m) => m.clone(),
            _ => continue,
        };
        let exact = crate::util::yscalar_str(&rule, "url");
        let pattern = crate::util::yscalar_str(&rule, "reg");
        if !exact.is_empty() {
            if exact != profile.url {
                continue;
            }
        } else if !pattern.is_empty() {
            let rx = regex::Regex::new(&pattern).map_err(|e| e.to_string())?;
            if !rx.is_match(&profile.url) {
                continue;
            }
        } else {
            continue;
        }

        let mut inline = rule.get("yaml").cloned();
        let mut code = crate::util::yscalar_str(&rule, "code");
        let file = crate::util::yscalar_str(&rule, "file");
        if !file.is_empty() && code.is_empty() && inline.is_none() {
            let data = local_file_body(&opts.root, &file)?;
            if file.to_ascii_lowercase().ends_with(".js") {
                code = String::from_utf8_lossy(&data).to_string();
            } else {
                inline = Some(serde_yaml_ng::from_slice::<Yaml>(&data).map_err(|e| e.to_string())?);
            }
        }
        let result = if !code.is_empty() {
            let arg = serde_json::json!(String::from_utf8_lossy(&out).to_string());
            let extras = [serde_json::json!({"url": profile.url, "name": profile.name})];
            let (value, _) =
                crate::scripts::script(&opts.root, "parsers", &code, "parse", &arg, &extras)?;
            crate::scripts::yaml_result(&value)?
        } else if let Some(inline) = inline {
            let patches = match inline {
                Yaml::String(s) => crate::yamlx::decode_mapping_str(&s)?,
                Yaml::Mapping(m) => m,
                Yaml::Null => return Err("invalid parser YAML".into()),
                other => return Err(format!("invalid parser YAML: {other:?}")),
            };
            crate::render::patch_profile(&out, &patches)?
        } else {
            return Err("configure a parser with yaml or code".into());
        };
        out = result;
    }
    Ok(out)
}

/// Resolve a possibly-relative script file against the engine home.
pub fn local_file_body(root: &Path, name: &str) -> Result<Vec<u8>, String> {
    let p = Path::new(name);
    let p = if p.is_absolute() { p } else { &root.join(name) };
    std::fs::read(p).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write as _;
    use std::net::TcpListener;
    use std::thread;

    fn temp_dir(tag: &str) -> PathBuf {
        let p = std::env::temp_dir().join(format!(
            "cfm-fetch-{tag}-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        p
    }

    /// One scripted response: path, status code, headers and body.
    type Route = (String, u16, Vec<(String, String)>, Vec<u8>);

    /// Minimal HTTP/1.1 test server on 127.0.0.1:0 with scripted responses.
    struct TestServer {
        _addr_keep: (),
        handle: Option<thread::JoinHandle<()>>,
        pub addr: String,
    }

    impl TestServer {
        fn start(routes: Vec<Route>) -> TestServer {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = listener.local_addr().unwrap().to_string();
            let handle = thread::spawn(move || {
                for stream in listener.incoming() {
                    let Ok(mut stream) = stream else { continue };
                    let mut buf = [0u8; 4096];
                    let _ = stream.read(&mut buf);
                    let req = String::from_utf8_lossy(&buf);
                    let path = req.split_whitespace().nth(1).unwrap_or("/").to_string();
                    let hit = routes
                        .iter()
                        .find(|(p, _, _, _)| p == &path)
                        .cloned()
                        .unwrap_or_else(|| ("/miss".into(), 404, vec![], b"not found".to_vec()));
                    let (_p, status, headers, body) = hit;
                    let status_text = if status == 200 {
                        "200 OK".to_string()
                    } else {
                        format!("{status} Err")
                    };
                    let mut resp = format!("HTTP/1.1 {status_text}\r\n");
                    for (k, v) in headers {
                        resp.push_str(&format!("{k}: {v}\r\n"));
                    }
                    resp.push_str(&format!("Content-Length: {}\r\n", body.len()));
                    resp.push_str("Connection: close\r\n\r\n");
                    let _ = stream.write_all(resp.as_bytes());
                    let _ = stream.write_all(&body);
                }
            });
            TestServer {
                _addr_keep: (),
                handle: Some(handle),
                addr,
            }
        }

        fn url(&self, path: &str) -> String {
            format!("http://{}{}", self.addr, path)
        }
    }

    impl Drop for TestServer {
        fn drop(&mut self) {
            if let Some(h) = self.handle.take() {
                let _ = h;
            }
        }
    }

    fn opts() -> DownloadOptions {
        DownloadOptions {
            root: temp_dir("root"),
            ..Default::default()
        }
    }

    #[test]
    fn subinfo_parsing() {
        let m = subinfo("expire=1924922096; upload=1024; download=4096; total=16384");
        assert_eq!(
            m.get(Yaml::String("expire".into())),
            Some(&Yaml::Number(1924922096.into()))
        );
        assert_eq!(
            m.get(Yaml::String("download".into())),
            Some(&Yaml::Number(4096.into()))
        );
        assert!(subinfo("garbage").is_empty());
        assert!(subinfo("upload=-5").is_empty());
    }

    #[test]
    fn disposition_filename() {
        assert_eq!(
            extract_disposition_filename("attachment; filename*=UTF-8''e2e-demo.yaml"),
            "e2e-demo.yaml"
        );
        assert_eq!(
            extract_disposition_filename("attachment; filename=\"bom-import.yaml\""),
            "bom-import.yaml"
        );
        assert_eq!(
            extract_disposition_filename("attachment; filename=plain.yaml"),
            "plain.yaml"
        );
        assert_eq!(extract_disposition_filename(""), "");
    }

    #[test]
    fn fetch_headers_and_guardrails() {
        let server = TestServer::start(vec![
            (
                "/sub".into(),
                200,
                vec![
                    ("Content-Type".into(), "text/yaml".into()),
                    (
                        "Subscription-Userinfo".into(),
                        "expire=1924922096; upload=1024; download=4096; total=16384".into(),
                    ),
                    ("Profile-Update-Interval".into(), "24".into()),
                    (
                        "Content-Disposition".into(),
                        "attachment; filename*=UTF-8''e2e-demo.yaml".into(),
                    ),
                ],
                b"\xEF\xBB\xBFproxies:\n  - {name: DemoNode, type: http, server: 127.0.0.1, port: 65534}\nproxy-groups:\n  - {name: UPDATED, type: select, proxies: [DIRECT]}\nrules:\n  - MATCH,UPDATED\n".to_vec(),
            ),
            ("/empty".into(), 200, vec![], vec![]),
            ("/notmap".into(), 200, vec![], b"just a string".to_vec()),
            ("/badstatus".into(), 500, vec![], b"boom".to_vec()),
        ]);

        let mut p = Profile {
            url: server.url("/sub"),
            ..Default::default()
        };
        let body = fetch_profile(&mut p, &opts()).unwrap();
        assert_eq!(p.name, "e2e-demo.yaml");
        assert_eq!(p.interval, 24);
        assert_eq!(
            p.sub_info
                .get(Yaml::String("download".into()))
                .and_then(|v| v.as_i64()),
            Some(4096)
        );
        assert!(
            !body.starts_with(&[0xEF, 0xBB, 0xBF]),
            "BOM must be stripped"
        );

        let mut p2 = Profile {
            url: server.url("/empty"),
            ..Default::default()
        };
        let err = fetch_profile(&mut p2, &opts()).unwrap_err();
        assert!(err.contains("empty"), "{err}");

        let mut p3 = Profile {
            url: server.url("/notmap"),
            ..Default::default()
        };
        let err = fetch_profile(&mut p3, &opts()).unwrap_err();
        assert!(err.contains("mapping") || err.contains("invalid"), "{err}");

        let mut p5 = Profile {
            url: server.url("/badstatus"),
            ..Default::default()
        };
        let err = fetch_profile(&mut p5, &opts()).unwrap_err();
        assert!(err.contains("HTTP 500"), "{err}");
    }

    #[test]
    fn fetch_blocks_redirect_to_loopback() {
        let server = TestServer::start(vec![(
            "/redir".into(),
            302,
            vec![("Location".into(), "http://127.0.0.1/secret".into())],
            vec![],
        )]);
        let mut p = Profile {
            url: server.url("/redir"),
            ..Default::default()
        };
        let err = fetch_profile(&mut p, &opts()).unwrap_err();
        assert!(
            err.contains("loopback")
                || err.contains("blocked")
                || err.contains("private")
                || err.contains("reserved"),
            "{err}"
        );
    }

    #[test]
    fn interval_clamped() {
        let server = TestServer::start(vec![(
            "/sub".into(),
            200,
            vec![("Profile-Update-Interval".into(), "99999".into())],
            b"rules:\n  - MATCH,DIRECT\n".to_vec(),
        )]);
        let mut p = Profile {
            url: server.url("/sub"),
            ..Default::default()
        };
        fetch_profile(&mut p, &opts()).unwrap();
        assert_eq!(p.interval, 8760);
    }

    #[test]
    fn userinfo_from_comment_line() {
        let server = TestServer::start(vec![(
            "/sub".into(),
            200,
            vec![],
            b"# subscription-userinfo: upload=2048; download=8192; total=32768; expire=1924922096\nproxy-groups:\n  - {name: G, type: select, proxies: [DIRECT]}\nrules:\n  - MATCH,G\n".to_vec(),
        )]);
        let mut p = Profile {
            url: server.url("/sub"),
            ..Default::default()
        };
        fetch_profile(&mut p, &opts()).unwrap();
        assert_eq!(
            p.sub_info
                .get(Yaml::String("download".into()))
                .and_then(|v| v.as_i64()),
            Some(8192)
        );
    }

    #[test]
    fn invalid_url_rejected() {
        let mut p = Profile {
            url: "ftp://example.com/sub".into(),
            ..Default::default()
        };
        let err = fetch_profile(&mut p, &opts()).unwrap_err();
        assert!(err.contains("HTTP or HTTPS"), "{err}");
    }

    #[test]
    fn unsafe_url_allowlist_parse() {
        let urls =
            parse_unsafe_urls("urls:\n  - https://a.example/sub\n  - https://b.example/sub\n");
        assert_eq!(urls.len(), 2);
        assert!(parse_unsafe_urls("").is_empty());
        assert!(parse_unsafe_urls("urls: []").is_empty());
    }

    #[test]
    fn direct_hint_detection() {
        let o = DownloadOptions {
            headers_text: "headers:\n  X-CFW-Proxy: direct\n".into(),
            ..Default::default()
        };
        assert!(direct_hint(&o, None));
        let o = DownloadOptions::default();
        assert!(direct_hint(&o, Some("X-CFW-Proxy: direct\n")));
        let o = DownloadOptions::default();
        assert!(!direct_hint(&o, Some("X-Other: 1\n")));
    }

    #[test]
    fn normalizes_idna_subscription_host() {
        let got = normalize_subscription_url("https://例子.com/sub").unwrap();
        assert!(got.contains("xn--"), "{got}");
        assert_eq!(
            normalize_subscription_url("https://xn--fsq.com/sub").unwrap(),
            "https://xn--fsq.com/sub"
        );
    }

    #[test]
    fn redirect_same_origin_only() {
        assert!(same_origin(
            "https://example.com/a",
            "https://example.com/b"
        ));
        assert!(same_origin(
            "https://example.com/a",
            "https://example.com:443/b"
        ));
        assert!(!same_origin(
            "https://example.com/a",
            "https://cdn.example.net/a"
        ));
        assert!(!same_origin(
            "https://example.com/a",
            "http://example.com/a"
        ));
    }
}
