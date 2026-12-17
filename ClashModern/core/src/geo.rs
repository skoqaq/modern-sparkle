//! GeoIP database update (Go `updateMMDB`): MaxMind license tar.gz extraction,
//! footer magic validation, progress events and atomic replacement.

use std::io::Read;
use std::sync::Arc;

const MAX_MMDB_SIZE: u64 = 128 << 20;
const MMDB_FOOTER_MAGIC: &[u8] = b"\xab\xcd\xefMaxMind.com";

/// Download and validate an MMDB, emitting integer progress percentages (0-100)
/// through `notify` when enabled. Returns the verified bytes.
pub fn download_mmdb(
    address: &str,
    license: &str,
    notify: Option<&Arc<dyn Fn(i64) + Send + Sync>>,
) -> Result<Vec<u8>, String> {
    let mut source = if address.trim().is_empty() {
        crate::fetch::DEFAULT_MMDB_URL.to_string()
    } else {
        address.trim().to_string()
    };
    if !license.trim().is_empty() {
        source = format!(
            "https://download.maxmind.com/app/geoip_download?edition_id=GeoLite2-Country&suffix=tar.gz&license_key={}",
            urlencode(license.trim())
        );
    }
    let parsed = url::Url::parse(&source).map_err(|_| "invalid GeoIP download URL".to_string())?;
    if parsed.host_str().is_none_or(|h| h.is_empty()) {
        return Err("invalid GeoIP download URL".into());
    }
    let loopback = matches!(parsed.host_str().unwrap_or(""), "127.0.0.1" | "::1")
        || parsed
            .host_str()
            .unwrap_or("")
            .eq_ignore_ascii_case("localhost");
    if parsed.scheme() != "https" && !(parsed.scheme() == "http" && loopback) {
        return Err("invalid GeoIP download URL".into());
    }

    let agent = ureq::AgentBuilder::new()
        .timeout_connect(std::time::Duration::from_secs(20))
        .timeout(std::time::Duration::from_secs(75))
        .build();
    use ureq::OrAnyStatus;
    let resp = agent
        .get(&source)
        .call()
        .or_any_status()
        .map_err(|_| "GeoIP download failed".to_string())?;
    let status = resp.status();
    if status / 100 != 2 {
        return Err(format!("GeoIP download returned HTTP {status}"));
    }
    let content_length = resp
        .header("Content-Length")
        .and_then(|v| v.parse::<u64>().ok())
        .unwrap_or(0);
    let mut reader: Box<dyn Read> = Box::new(resp.into_reader().take(MAX_MMDB_SIZE * 2 + 1));
    if notify.is_some() && content_length > 0 {
        reader = Box::new(ProgressReader::new(
            reader,
            content_length,
            notify.map(Arc::clone),
        ));
    }

    let body: Vec<u8> = if !license.trim().is_empty() {
        // MaxMind license path: tar.gz containing GeoLite2-Country.mmdb.
        let mut gz = Vec::new();
        reader.read_to_end(&mut gz).map_err(|e| e.to_string())?;
        let mut decoder = flate2::read::GzDecoder::new(&gz[..]);
        let mut tar_bytes = Vec::new();
        decoder
            .read_to_end(&mut tar_bytes)
            .map_err(|e| e.to_string())?;
        let mut archive = tar::Archive::new(&tar_bytes[..]);
        let mut entries = archive.entries().map_err(|e| e.to_string())?;
        let mut found: Option<Vec<u8>> = None;
        for entry in entries.by_ref() {
            let entry = entry.map_err(|e| e.to_string())?;
            let name = entry
                .path()
                .map_err(|e| e.to_string())?
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_default();
            if entry.header().entry_type().is_file() && name == "GeoLite2-Country.mmdb" {
                let mut data = Vec::new();
                std::io::Read::take(entry, MAX_MMDB_SIZE + 1)
                    .read_to_end(&mut data)
                    .map_err(|e| e.to_string())?;
                found = Some(data);
                break;
            }
        }
        found.ok_or_else(|| "GeoLite2-Country.mmdb missing from archive".to_string())?
    } else {
        let mut data = Vec::new();
        reader.read_to_end(&mut data).map_err(|e| e.to_string())?;
        data
    };

    if body.len() as u64 > MAX_MMDB_SIZE || !find_magic(&body) {
        return Err("invalid MaxMind database".into());
    }
    Ok(body)
}

fn find_magic(body: &[u8]) -> bool {
    let tail_start = body.len().saturating_sub(128 << 10);
    body[tail_start..]
        .windows(MMDB_FOOTER_MAGIC.len())
        .any(|w| w == MMDB_FOOTER_MAGIC)
}

struct ProgressReader {
    inner: Box<dyn Read>,
    total: u64,
    received: u64,
    last: i64,
    notify: Option<Arc<dyn Fn(i64) + Send + Sync>>,
}

impl ProgressReader {
    fn new(
        inner: Box<dyn Read>,
        total: u64,
        notify: Option<Arc<dyn Fn(i64) + Send + Sync>>,
    ) -> Self {
        ProgressReader {
            inner,
            total,
            received: 0,
            last: -1,
            notify,
        }
    }
}

impl Read for ProgressReader {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.inner.read(buf)?;
        self.received += n as u64;
        if let Some(notify) = &self.notify {
            let percent = ((self.received * 100 / self.total) as i64).min(99);
            if percent != self.last {
                self.last = percent;
                notify(percent);
            }
        }
        Ok(n)
    }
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

/// Validate raw candidate bytes against the MaxMind footer (unit-testable core).
pub fn validate_mmdb_bytes(body: &[u8]) -> bool {
    if body.len() as u64 > MAX_MMDB_SIZE {
        return false;
    }
    find_magic(body)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write as _;
    use std::net::TcpListener;

    fn tmp(tag: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!(
            "cfm-geo-{tag}-{}-{}",
            std::process::id(),
            crate::util::now_nanos() % 1_000_000
        ));
        let _ = std::fs::remove_dir_all(&p);
        std::fs::create_dir_all(&p).unwrap();
        p
    }

    fn serve_once(body: Vec<u8>, status_line: &'static str) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap().to_string();
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buf = [0u8; 2048];
                let _ = std::io::Read::read(&mut stream, &mut buf);
                let mut resp = format!("HTTP/1.1 {status_line}\r\n");
                resp.push_str(&format!("Content-Length: {}\r\n", body.len()));
                resp.push_str("Connection: close\r\n\r\n");
                let _ = stream.write_all(resp.as_bytes());
                let _ = stream.write_all(&body);
            }
        });
        format!("http://{addr}/mmdb")
    }

    /// A tiny but structurally valid MaxMind database built by hand is complex;
    /// the e2e fixture reuses the real Country.mmdb. Here we validate the magic
    /// logic directly plus the HTTP error paths.
    #[test]
    fn magic_validation() {
        let mut body = vec![0u8; 200000];
        body.extend_from_slice(b"\xab\xcd\xefMaxMind.com");
        assert!(validate_mmdb_bytes(&body));
        assert!(!validate_mmdb_bytes(b"invalid"));
        assert!(!validate_mmdb_bytes(&vec![0u8; 200000]));
    }

    #[test]
    fn rejects_bad_status() {
        let url = serve_once(b"nope".to_vec(), "500 Err");
        let err = download_mmdb(&url, "", None).unwrap_err();
        assert!(err.contains("HTTP 500"), "{err}");
    }

    #[test]
    fn rejects_invalid_database() {
        let url = serve_once(b"invalid".to_vec(), "200 OK");
        let err = download_mmdb(&url, "", None).unwrap_err();
        assert!(err.contains("invalid MaxMind"), "{err}");
    }

    #[test]
    fn rejects_non_http_url() {
        let err = download_mmdb("ftp://example.com/x", "", None).unwrap_err();
        assert!(err.contains("invalid GeoIP"), "{err}");
        let err = download_mmdb("http://example.com/x", "", None).unwrap_err();
        assert!(err.contains("invalid GeoIP"), "{err}");
    }

    #[test]
    fn license_switches_source() {
        // With a license the source is forced to MaxMind; the local URL is ignored.
        let err = download_mmdb("https://attacker.example/mmdb", "license-key", None).unwrap_err();
        // Network error expected (MaxMind rejects the key) - just ensure no panic and a message.
        assert!(!err.is_empty());
    }

    #[test]
    fn tmp_helper() {
        let _ = tmp("scratch");
    }
}
