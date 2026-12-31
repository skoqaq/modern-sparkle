//! Core (mihomo) update plumbing: GitHub release discovery with digest
//! verification, archive unpacking, activation and rollback
//! (port of `Native/bridge/operations.go`).

use serde_json::Value as Json;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::time::Duration;

#[derive(Debug, Clone)]
pub struct CoreAsset {
    pub tag: String,
    pub name: String,
    pub url: String,
    pub digest: String,
}

pub fn core_path(home: &Path, bundled: &Path, tag: &str) -> PathBuf {
    if tag.is_empty() || tag == "bundled" {
        return bundled.to_path_buf();
    }
    let name = if cfg!(windows) {
        "mihomo.exe"
    } else {
        "mihomo"
    };
    home.join("cores").join(tag).join(name)
}

pub fn valid_tag(tag: &str) -> bool {
    regex::Regex::new(r"^v[0-9]+\.[0-9]+\.[0-9]+$")
        .unwrap()
        .is_match(tag)
}

/// Build the expected official MetaCubeX/mihomo release asset filename.
pub fn official_asset_name(os: &str, arch: &str, tag: &str) -> Result<String, String> {
    let arch_tag = match arch {
        "x86_64" => "amd64-v1",
        "aarch64" => "arm64",
        other => return Err(format!("unsupported architecture: {other}")),
    };
    let ext = if os == "windows" { ".zip" } else { ".gz" };
    Ok(format!("mihomo-{os}-{arch_tag}-{tag}{ext}"))
}

/// Query the latest MetaCubeX/mihomo release for this platform's core.
pub fn official_asset() -> Result<CoreAsset, String> {
    let agent = ureq::AgentBuilder::new()
        .timeout(Duration::from_secs(15))
        .build();
    let resp = agent
        .get("https://api.github.com/repos/MetaCubeX/mihomo/releases/latest")
        .set("User-Agent", "ClashModern")
        .call()
        .map_err(|e| match e {
            ureq::Error::Status(403, _) => "GitHub HTTP 403 (rate limited or blocked)".to_string(),
            ureq::Error::Status(code, _) => format!("GitHub HTTP {code}"),
            other => other.to_string(),
        })?;
    let status = resp.status();
    if status != 200 {
        return Err(if status == 403 {
            "GitHub HTTP 403 (rate limited or blocked)".into()
        } else {
            format!("GitHub HTTP {status}")
        });
    }
    let mut body = Vec::new();
    resp.into_reader()
        .take(4 << 20)
        .read_to_end(&mut body)
        .map_err(|e| e.to_string())?;
    let release: Json = serde_json::from_slice(&body).map_err(|e| e.to_string())?;
    let tag = release
        .get("tag_name")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if !valid_tag(&tag) {
        return Err("invalid release tag".into());
    }
    let name = official_asset_name(std::env::consts::OS, std::env::consts::ARCH, &tag)?;
    let digest_rx = regex::Regex::new(r"^sha256:[a-f0-9]{64}$").unwrap();
    if let Some(assets) = release.get("assets").and_then(|v| v.as_array()) {
        for a in assets {
            let asset_name = a.get("name").and_then(|v| v.as_str()).unwrap_or("");
            let url = a
                .get("browser_download_url")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let digest = a.get("digest").and_then(|v| v.as_str()).unwrap_or("");
            if asset_name == name
                && url.starts_with("https://github.com/MetaCubeX/mihomo/releases/download/")
                && digest_rx.is_match(digest)
            {
                return Ok(CoreAsset {
                    tag,
                    name,
                    url: url.to_string(),
                    digest: digest.to_string(),
                });
            }
        }
    }
    Err("no verified x64 core available".into())
}

/// Download and verify the archive, then extract the core binary.
pub fn unpack_core(asset: &CoreAsset) -> Result<Vec<u8>, String> {
    let agent = ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(30))
        .timeout(Duration::from_secs(180))
        .build();
    let resp = agent.get(&asset.url).call().map_err(|e| e.to_string())?;
    let status = resp.status();
    if status != 200 {
        return Err(format!("download: HTTP {status}"));
    }
    const LIMIT: u64 = 192 << 20;
    let mut body = Vec::new();
    resp.into_reader()
        .take(LIMIT + 1)
        .read_to_end(&mut body)
        .map_err(|e| e.to_string())?;
    unpack_verified(asset, &body, LIMIT)
}

fn unpack_verified(asset: &CoreAsset, body: &[u8], limit: u64) -> Result<Vec<u8>, String> {
    use sha2::{Digest, Sha256};
    let mut hasher = Sha256::new();
    hasher.update(body);
    let hex: String = hasher
        .finalize()
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    if body.len() as u64 > limit || asset.digest != format!("sha256:{hex}") {
        return Err("core archive verification failed".into());
    }
    if asset.name.ends_with(".zip") {
        let mut out: Option<Vec<u8>> = None;
        let mut archive =
            zip::ZipArchive::new(std::io::Cursor::new(body)).map_err(|e| e.to_string())?;
        for i in 0..archive.len() {
            let file = archive.by_index(i).map_err(|e| e.to_string())?;
            let name = file.name().map_err(|e| e.to_string())?.to_string();
            if name.ends_with(".exe") {
                if out.is_some() {
                    return Err("multiple executables in archive".into());
                }
                let mut data = Vec::new();
                file.take(limit + 1)
                    .read_to_end(&mut data)
                    .map_err(|e| e.to_string())?;
                if data.len() as u64 > limit {
                    return Err("core too large".into());
                }
                out = Some(data);
            }
        }
        out.ok_or_else(|| "empty core archive".to_string())
    } else {
        let decoder = flate2::read::GzDecoder::new(body);
        let mut out = Vec::new();
        decoder
            .take(limit + 1)
            .read_to_end(&mut out)
            .map_err(|e| e.to_string())?;
        if out.len() as u64 > limit {
            return Err("core too large".into());
        }
        Ok(out)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asset_name_by_platform() {
        assert_eq!(
            official_asset_name("windows", "x86_64", "v1.19.36").unwrap(),
            "mihomo-windows-amd64-v1-v1.19.36.zip"
        );
        assert_eq!(
            official_asset_name("windows", "aarch64", "v1.19.36").unwrap(),
            "mihomo-windows-arm64-v1.19.36.zip"
        );
        assert_eq!(
            official_asset_name("linux", "x86_64", "v1.19.36").unwrap(),
            "mihomo-linux-amd64-v1-v1.19.36.gz"
        );
        assert_eq!(
            official_asset_name("linux", "aarch64", "v1.19.36").unwrap(),
            "mihomo-linux-arm64-v1.19.36.gz"
        );
        assert!(official_asset_name("linux", "riscv64", "v1.19.36").is_err());
    }

    #[test]
    fn tag_validation() {
        assert!(valid_tag("v1.19.34"));
        assert!(!valid_tag("1.19.34"));
        assert!(!valid_tag("v1.19.34-beta"));
        assert!(!valid_tag("vX.Y.Z"));
        assert!(!valid_tag(""));
    }

    #[test]
    fn core_path_layout() {
        let home = Path::new("/tmp/h");
        let bundled = Path::new("/app/native/mihomo.exe");
        assert_eq!(
            core_path(home, bundled, "bundled"),
            PathBuf::from("/app/native/mihomo.exe")
        );
        let p = core_path(home, bundled, "v1.20.0");
        assert!(p.starts_with(home.join("cores").join("v1.20.0")));
    }

    #[test]
    fn unpack_rejects_bad_digest() {
        let mut asset = CoreAsset {
            tag: "v1.0.0".into(),
            name: "mihomo-windows-amd64-v1-v1.0.0.zip".into(),
            url: String::new(),
            digest: "sha256:deadbeef".into(),
        };
        use sha2::{Digest, Sha256};
        use std::io::Write;
        let mut writer = zip::ZipWriter::new(std::io::Cursor::new(Vec::new()));
        writer
            .start_file("mihomo.exe", zip::write::SimpleFileOptions::default())
            .unwrap();
        writer.write_all(&[0; 2048]).unwrap();
        let body = writer.finish().unwrap().into_inner();
        assert_eq!(
            unpack_verified(&asset, &body, 4096).unwrap_err(),
            "core archive verification failed"
        );
        let digest_hex: String = Sha256::digest(&body)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        asset.digest = format!("sha256:{digest_hex}");
        assert_eq!(
            unpack_verified(&asset, &body, 1024).unwrap_err(),
            "core too large"
        );
        assert_eq!(unpack_verified(&asset, &body, 4096).unwrap().len(), 2048);
    }
}
