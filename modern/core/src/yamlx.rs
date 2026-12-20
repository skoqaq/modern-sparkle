//! YAML helpers on top of `serde_yaml_ng`: sanitized mapping decoding and
//! top-level section splicing used by the profile model editor / add-rule flows.

use serde_yaml_ng::{Mapping, Value as Yaml};
use std::fs;

/// Strip a UTF-8 BOM, replace invalid sequences, and drop C0/C1 control
/// characters other than tab/CR/LF, mirroring Go's `sanitizeYAMLBytes`.
/// Upstream CFW tolerates subscription metadata carrying such characters
/// (they show up in real-world list.yml files); the strict libyaml parse
/// would otherwise reject the whole document.
pub fn sanitize_yaml_bytes(mut b: Vec<u8>) -> Vec<u8> {
    if b.starts_with(&[0xEF, 0xBB, 0xBF]) {
        b.drain(0..3);
    }
    let s = match String::from_utf8(b) {
        Ok(s) => s,
        // Invalid sequences become U+FFFD, matching Go's `bytes.ToValidUTF8`.
        Err(e) => String::from_utf8_lossy(e.as_bytes()).into_owned(),
    };
    s.chars()
        .filter(|c| !c.is_control() || matches!(c, '\t' | '\n' | '\r'))
        .collect::<String>()
        .into_bytes()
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
    match fs::read(path) {
        Ok(b) => decode_mapping_bytes(&b).map(Some),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("{}: {e}", path.display())),
    }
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
    for line in text.split_inclusive('\n') {
        let bare = line.trim_end();
        // A block scalar's non-empty content is always indented.
        if !line.starts_with([' ', '\t', '#', '\n'])
            && !bare.starts_with("- ")
            && bare.contains(':')
        {
            let key_part = bare.split(':').next().unwrap_or("").trim();
            let is_quoted_key = (key_part.starts_with('"') && key_part.ends_with('"'))
                || (key_part.starts_with('\'') && key_part.ends_with('\''));
            if !key_part.is_empty() && (bare.contains(':') || is_quoted_key) {
                if let Some(sec) = current.take() {
                    sections.push(sec);
                }
                current = Some(RawSection {
                    key: key_part.trim_matches(['"', '\'']).to_string(),
                    raw: String::new(),
                });
            }
        }
        if let Some(sec) = current.as_mut() {
            sec.raw.push_str(line);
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

/// Prefer a small textual edit. For flow mappings, indented documents and other
/// layouts the line splitter cannot represent, serialize the entire mapping.
/// Only return a document that parses to exactly the intended keys and values.
pub fn replace_sections(
    text: &str,
    mut expected: Mapping,
    replacements: Vec<(String, Yaml)>,
) -> Result<String, String> {
    let text = text.trim_start_matches('\u{feff}');
    let sections = split_top_level_sections(text);
    let head_len = text.len() - sections.iter().map(|s| s.raw.len()).sum::<usize>();
    let mut out = text[..head_len].to_owned();
    for section in &sections {
        if let Some((key, value)) = replacements.iter().find(|(k, _)| k == &section.key) {
            out.push_str(&format_section(key, value)?);
            // Keep comments introducing the next key.
            let mut tail = section.raw.len();
            for line in section.raw.split_inclusive('\n').rev() {
                if !line.trim().is_empty() && !line.starts_with('#') {
                    break;
                }
                tail -= line.len();
            }
            out.push_str(&section.raw[tail..]);
        } else {
            out.push_str(&section.raw);
        }
    }
    for (key, value) in replacements {
        if !sections.iter().any(|section| section.key == key) {
            if !out.is_empty() && !out.ends_with('\n') {
                out.push('\n');
            }
            out.push_str(&format_section(&key, &value)?);
        }
        expected.insert(Yaml::String(key), value);
    }
    // Validate through the sanitized decode so untouched sections carrying
    // control characters do not silently force a full-document rewrite.
    if decode_mapping_bytes(out.as_bytes()).as_ref() != Ok(&expected) {
        out = text
            .split_inclusive('\n')
            .take_while(|line| line.trim().is_empty() || line.trim_start().starts_with('#'))
            .collect();
        out.push_str(&serde_yaml_ng::to_string(&expected).map_err(|e| e.to_string())?);
        if decode_mapping_bytes(out.as_bytes())? != expected {
            return Err("cannot preserve the other profile sections".into());
        }
    }
    Ok(out)
}

/// Deep equality for YAML values (ignores nothing — full structural equality).
pub fn yaml_equal(a: &Yaml, b: &Yaml) -> bool {
    a == b
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn c1_control_characters_stripped() {
        // Upstream CFW tolerates subscription metadata carrying C1 control
        // characters (seen in a real list.yml at byte 5666: "CE 8F" = U+008F).
        let b = decode_mapping_bytes(
            "files:\n  - {time: a.yml, name: N\u{8f}X, url: 'https://example.invalid'}\nindex: 0\n"
                .as_bytes(),
        )
        .unwrap();
        let files = b
            .get(Yaml::String("files".into()))
            .unwrap()
            .as_sequence()
            .unwrap();
        let name = files[0]
            .as_mapping()
            .unwrap()
            .get(Yaml::String("name".into()))
            .unwrap()
            .as_str()
            .unwrap();
        assert_eq!(name, "NX");
        // Tab/CR/LF survive sanitizing.
        let b = decode_mapping_bytes("a: \"x\ty\"\n".as_bytes()).unwrap();
        assert_eq!(
            b.get(Yaml::String("a".into())).unwrap().as_str().unwrap(),
            "x\ty"
        );
    }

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
    fn edits_preserve_unknown_keys_and_headers() {
        for text in [
            "# header\nmode: rule",
            "# header\n  mode: rule\n  rules: []",
            "# header\n{\"mode\":\"rule\", \"rules\":[]}",
            "# header\nnote: |\nrules: []\n# mode\nmode: rule",
        ] {
            let mapping = decode_mapping_str(text).unwrap();
            let rules = Yaml::Sequence(vec![Yaml::String("MATCH,DIRECT".into())]);
            let out =
                replace_sections(text, mapping, vec![("rules".into(), rules.clone())]).unwrap();
            assert!(out.starts_with("# header\n"), "{out}");
            if text.contains("# mode") {
                assert!(out.contains("# mode\nmode: rule"), "{out}");
            }
            let parsed = decode_mapping_str(&out).unwrap();
            assert_eq!(parsed["rules"], rules);
            assert_eq!(parsed["mode"], "rule");
        }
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
