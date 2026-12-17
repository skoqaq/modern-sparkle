//! YAML helpers on top of `serde_yaml_ng`: sanitized mapping decoding and
//! top-level section splicing used by the profile model editor / add-rule flows.

use serde_yaml_ng::{Mapping, Value as Yaml};
use std::fs;

/// Strip a UTF-8 BOM and replace invalid sequences, like Go's `sanitizeYAMLBytes`.
pub fn sanitize_yaml_bytes(mut b: Vec<u8>) -> Vec<u8> {
    if b.starts_with(&[0xEF, 0xBB, 0xBF]) {
        b.drain(0..3);
    }
    match String::from_utf8(b) {
        Ok(s) => s.into_bytes(),
        // Invalid sequences become U+FFFD, matching Go's `bytes.ToValidUTF8`.
        Err(e) => String::from_utf8_lossy(e.as_bytes())
            .into_owned()
            .into_bytes(),
    }
}

/// Decode a YAML (or JSON, which YAML supersedes) document into a mapping.
/// Empty input and non-mapping documents are rejected before any overwrite happens.
pub fn decode_mapping_bytes(b: &[u8]) -> Result<Mapping, String> {
    let b = sanitize_yaml_bytes(b.to_vec());
    if b.iter().all(|c| c.is_ascii_whitespace()) {
        return Err("empty YAML configuration".into());
    }
    let text = String::from_utf8(b).map_err(|e| e.to_string())?;
    decode_mapping_str(&text)
}

pub fn decode_mapping_str(text: &str) -> Result<Mapping, String> {
    if text.trim().is_empty() {
        return Err("empty YAML configuration".into());
    }
    let parsed: Yaml = serde_yaml_ng::from_str(text).map_err(|e| format!("invalid YAML: {e}"))?;
    match parsed {
        Yaml::Mapping(m) => Ok(m),
        _ => Err("expected a YAML mapping".into()),
    }
}

/// Read a file as a decoded mapping (with BOM handling).
pub fn read_mapping(path: &std::path::Path) -> Result<Mapping, String> {
    let b = fs::read(path).map_err(|e| e.to_string())?;
    decode_mapping_bytes(&b)
}

/// Read a mapping, returning `Ok(None)` when the file does not exist.
pub fn read_mapping_opt(path: &std::path::Path) -> Result<Option<Mapping>, String> {
    if !path.exists() {
        return Ok(None);
    }
    read_mapping(path).map(Some)
}

/// A parsed top-level section of a YAML file, kept as raw text so untouched
/// sections (with their comments and formatting) can be re-emitted verbatim.
pub struct RawSection {
    pub key: String,
    pub raw: String,
}

/// Split a YAML document into top-level `key:` sections, preserving raw text.
/// Lines at indent 0 that begin with `- ` are treated as part of the previous
/// section (serde_yaml_ng and Go both emit sequences that way).
pub fn split_top_level_sections(text: &str) -> Vec<RawSection> {
    let mut sections: Vec<RawSection> = Vec::new();
    let mut current: Option<RawSection> = None;
    let mut in_block_scalar = false;
    let mut block_indent = 0usize;
    for line in text.split_inclusive('\n') {
        let trimmed_start = line.len() - line.trim_start().len();
        let bare = line.trim_end();
        let looks_like_key = !line.starts_with([' ', '\t', '\n'])
            && !bare.is_empty()
            && !bare.starts_with("- ")
            && bare != "-"
            && !bare.starts_with('#')
            && bare != "---"
            && bare != "..."
            && !in_block_scalar;
        if in_block_scalar && (trimmed_start > block_indent || bare.is_empty()) {
            if let Some(sec) = current.as_mut() {
                sec.raw.push_str(line);
            }
            if !bare.is_empty() {
                in_block_scalar = false;
            }
            continue;
        }
        in_block_scalar = false;
        if looks_like_key {
            let key_part = bare.split(':').next().unwrap_or("").trim();
            let is_quoted_key = (key_part.starts_with('"') && key_part.ends_with('"'))
                || (key_part.starts_with('\'') && key_part.ends_with('\''));
            if !key_part.is_empty() && (bare.contains(':') || is_quoted_key) {
                if let Some(sec) = current.take() {
                    sections.push(sec);
                }
                // Block scalar detection: key ends with `|` or `>` (+ modifiers).
                let after_colon = bare.split_once(':').map(|(_, v)| v.trim()).unwrap_or("");
                let core = after_colon
                    .trim_end_matches(['+', '-'])
                    .trim_end()
                    .to_string();
                if core == "|" || core == ">" {
                    in_block_scalar = true;
                    block_indent = trimmed_start;
                }
                current = Some(RawSection {
                    key: key_part.trim_matches(['"', '\'']).to_string(),
                    raw: String::new(),
                });
            }
        }
        if let Some(sec) = current.as_mut() {
            sec.raw.push_str(line);
        } else {
            // Preamble (comments before the first key) is dropped from splicing.
        }
    }
    if let Some(sec) = current.take() {
        sections.push(sec);
    }
    sections
}

/// Serialize one `key: value` pair using serde_yaml_ng formatting, indented under
/// the key for nested sequences/maps.
pub fn format_section(key: &str, value: &Yaml) -> Result<String, String> {
    let one = Mapping::from_iter([(Yaml::String(key.to_string()), value.clone())]);
    let text = serde_yaml_ng::to_string(&Yaml::Mapping(one)).map_err(|e| e.to_string())?;
    Ok(text)
}

/// Deep equality for YAML values (ignores nothing — full structural equality).
pub fn yaml_equal(a: &Yaml, b: &Yaml) -> bool {
    a == b
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bom_and_utf8_sanitizing() {
        let b = decode_mapping_bytes(b"\xEF\xBB\xBFproxies:\n  - name: a\n").unwrap();
        assert!(b.contains_key(Yaml::String("proxies".into())));
        assert!(decode_mapping_bytes(b"").is_err());
        assert!(decode_mapping_bytes(b"   \n").is_err());
    }

    #[test]
    fn non_mapping_rejected() {
        assert!(decode_mapping_bytes(b"- a\n- b\n").is_err());
        assert!(decode_mapping_bytes(b"42\n").is_err());
        assert!(decode_mapping_bytes(b"hello\n").is_err()); // scalar
        assert!(decode_mapping_bytes(b"foo: [\n").is_err()); // broken
    }

    #[test]
    fn json_documents_decode() {
        let b = decode_mapping_bytes(b"{\"files\": [], \"index\": 0}").unwrap();
        assert_eq!(b.len(), 2);
    }

    #[test]
    fn section_split_preserves_blocks() {
        let text = "# top comment\nrules:\n  - MATCH,DIRECT\n  - DOMAIN,a,DIRECT\nproxies:\n  - name: p1\n    port: 1\nmixed-port: 7890\n";
        let secs = split_top_level_sections(text);
        let keys: Vec<&str> = secs.iter().map(|s| s.key.as_str()).collect();
        assert_eq!(keys, vec!["rules", "proxies", "mixed-port"]);
        assert!(secs[0].raw.contains("MATCH,DIRECT"));
        assert!(secs[0].raw.contains("DOMAIN,a,DIRECT"));
        assert!(!secs[0].raw.contains("proxies:"));
        assert!(secs[2].raw.trim() == "mixed-port: 7890");
    }

    #[test]
    fn section_split_handles_sequence_dash_indent() {
        // serde_yaml_ng emits sequence items at column 0; they must not be mistaken
        // for new top-level keys.
        let text = "rules:\n- MATCH,DIRECT\n- DOMAIN,a,DIRECT\nproxy-groups:\n- name: G\n";
        let secs = split_top_level_sections(text);
        let keys: Vec<&str> = secs.iter().map(|s| s.key.as_str()).collect();
        assert_eq!(keys, vec!["rules", "proxy-groups"]);
    }

    #[test]
    fn format_section_shape() {
        let rules = Yaml::Sequence(vec![
            Yaml::String("MATCH,DIRECT".into()),
            Yaml::String("DOMAIN,a,DIRECT".into()),
        ]);
        let text = format_section("rules", &rules).unwrap();
        assert!(text.starts_with("rules:"));
        assert!(text.contains("- MATCH,DIRECT"));
        let map = decode_mapping_str(&text).unwrap();
        assert!(map.contains_key(Yaml::String("rules".into())));
    }
}
