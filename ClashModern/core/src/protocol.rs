//! Canonical engine RPC protocol registry.
//!
//! `protocol.json` is the single source of truth for every method name and
//! its argument/result shape. Rust dispatch validates incoming names against
//! it, and the Dart typed client is generated from it. Unit tests pin the
//! registry against the Rust match arms, the Dart mock, and the Python E2E
//! calls so a protocol change cannot drift silently.

use serde::Deserialize;
use std::collections::BTreeMap;
use std::sync::OnceLock;

pub const PROTOCOL_JSON: &str = include_str!("../protocol.json");

#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
pub struct MethodSpec {
    #[serde(default)]
    pub args: BTreeMap<String, String>,
    pub result: String,
}

#[derive(Debug, Deserialize)]
struct ProtocolDoc {
    version: u32,
    methods: BTreeMap<String, MethodSpec>,
}

#[derive(Debug)]
pub struct Protocol {
    pub version: u32,
    pub methods: BTreeMap<String, MethodSpec>,
}

pub fn protocol() -> &'static Protocol {
    static PROTOCOL: OnceLock<Protocol> = OnceLock::new();
    PROTOCOL.get_or_init(|| {
        let doc: ProtocolDoc =
            serde_json::from_str(PROTOCOL_JSON).expect("embedded protocol.json must parse");
        Protocol {
            version: doc.version,
            methods: doc.methods,
        }
    })
}

pub fn method(name: &str) -> Option<&'static MethodSpec> {
    protocol().methods.get(name)
}

pub fn method_names() -> Vec<&'static str> {
    protocol().methods.keys().map(String::as_str).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use regex::Regex;
    use std::collections::BTreeSet;
    use std::fs;
    use std::path::{Path, PathBuf};

    fn clang_modern_root() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .parent()
            .expect("core crate lives under ClashModern/")
            .to_path_buf()
    }

    fn collect_files(dir: &Path, ext: &str, out: &mut Vec<PathBuf>) {
        let Ok(entries) = fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.is_dir() {
                collect_files(&path, ext, out);
            } else if path.extension().and_then(|e| e.to_str()) == Some(ext) {
                out.push(path);
            }
        }
    }

    fn dispatch_methods() -> BTreeSet<String> {
        let src = include_str!("dispatch.rs");
        let start = src.find("fn dispatch(").expect("dispatch fn exists");
        let rest = &src[start..];
        let match_pos = rest.find("match method {").expect("dispatch match exists");
        let mut lines = rest[match_pos..].lines();
        lines.next();
        let mut names = BTreeSet::new();
        let mut pattern = String::new();
        let mut collecting = false;
        for line in lines {
            if line == "    }" {
                break;
            }
            if !collecting {
                if let Some(body) = line.strip_prefix("        ") {
                    if !body.starts_with(' ') && body.starts_with('"') {
                        collecting = true;
                        pattern.clear();
                        pattern.push_str(body.trim());
                    }
                }
            } else {
                pattern.push(' ');
                pattern.push_str(line.trim());
            }
            if collecting && pattern.contains("=>") {
                let lhs = pattern.split("=>").next().unwrap_or_default();
                for part in lhs.split('|') {
                    let p = part.trim();
                    if p.starts_with('"') && p.ends_with('"') {
                        names.insert(p.trim_matches('"').to_string());
                    }
                }
                collecting = false;
            }
        }
        names
    }

    #[test]
    fn registry_is_well_formed() {
        let p = protocol();
        assert_eq!(p.version, 1);
        assert!(p.methods.len() >= 70);
        let arg_types = ["string", "bool", "int", "object", "array", "any"];
        let result_types = [
            "string",
            "bool",
            "null",
            "object",
            "object|null",
            "array",
            "any",
        ];
        for (name, spec) in &p.methods {
            assert!(!name.is_empty());
            assert!(
                result_types.contains(&spec.result.as_str()),
                "{name}: unknown result type {}",
                spec.result
            );
            for (arg, typ) in &spec.args {
                assert!(
                    arg_types.contains(&typ.as_str()),
                    "{name}.{arg}: unknown arg type {typ}"
                );
            }
        }
    }

    #[test]
    fn dispatch_arms_match_registry() {
        let mut arms = dispatch_methods();
        arms.insert("quit".into());
        let registered: BTreeSet<String> = protocol().methods.keys().cloned().collect();
        let missing: Vec<_> = registered.difference(&arms).cloned().collect();
        let extra: Vec<_> = arms.difference(&registered).cloned().collect();
        assert!(
            missing.is_empty() && extra.is_empty(),
            "protocol.json and dispatch.rs disagree; missing={missing:?} extra={extra:?}"
        );
    }

    #[test]
    fn dart_mock_cases_are_registered() {
        let mock = clang_modern_root().join("app/test/mocks.dart");
        let src = fs::read_to_string(&mock).expect("read mocks.dart");
        let case_re = Regex::new(r"case\s+'([a-z][a-z0-9-]*)'\s*:").unwrap();
        let mut checked = 0;
        for cap in case_re.captures_iter(&src) {
            let name = &cap[1];
            assert!(
                method(name).is_some(),
                "mock method not in registry: {name}"
            );
            checked += 1;
        }
        assert!(checked >= 20, "expected mock cases, found {checked}");
    }

    #[test]
    fn dart_call_sites_use_registry() {
        let root = clang_modern_root();
        let mut files = Vec::new();
        collect_files(&root.join("app/lib"), "dart", &mut files);
        let call_re = Regex::new(r#"core\.call\(\s*['"]([a-z][a-z0-9-]*)['"]"#).unwrap();
        let mut found = 0;
        for path in files {
            if path.ends_with("app/lib/src/core/protocol.dart") {
                continue;
            }
            let src = fs::read_to_string(&path).expect("read dart source");
            for cap in call_re.captures_iter(&src) {
                let name = &cap[1];
                assert!(
                    method(name).is_some(),
                    "{}: raw RPC method not in registry: {name}",
                    path.display()
                );
                found += 1;
            }
        }
        assert_eq!(found, 0, "untyped core.call string literals remain");
    }

    #[test]
    fn python_e2e_calls_are_registered() {
        let root = clang_modern_root();
        let mut files = Vec::new();
        collect_files(&root.join("tests/e2e"), "py", &mut files);
        let call_re = Regex::new(r#"\.call\(\s*["']([a-z][a-z0-9-]*)["']"#).unwrap();
        let mut checked = 0;
        for path in files {
            let src = fs::read_to_string(&path).expect("read python source");
            for cap in call_re.captures_iter(&src) {
                let name = &cap[1];
                assert!(
                    method(name).is_some(),
                    "{}: E2E method not in registry: {name}",
                    path.display()
                );
                checked += 1;
            }
        }
        assert!(checked >= 50, "expected E2E calls, found {checked}");
    }
}
