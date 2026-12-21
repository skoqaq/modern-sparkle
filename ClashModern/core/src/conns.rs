//! Connection snapshot and the Rust-side filter/sort/paginate view
//! (port of `Native/bridge/connection_view.go`).

use serde_json::{Map as JsonMap, Value as Json};
use std::collections::HashMap;
use std::time::{Duration, Instant};

#[derive(Default)]
pub struct ConnectionSnapshot {
    when: Option<Instant>,
    previous: HashMap<String, (f64, f64)>,
    rows: Vec<Json>,
    search: HashMap<String, String>,
    up: f64,
    down: f64,
    ordered: Vec<Json>,
    last_text: String,
    last_key: String,
    last_reverse: bool,
}

const SNAPSHOT_TTL: Duration = Duration::from_millis(800);

fn num(row: &Json, key: &str) -> f64 {
    row.get(key).and_then(|v| v.as_f64()).unwrap_or(0.0)
}

impl ConnectionSnapshot {
    /// Refresh from the live `/connections` payload when stale.
    pub fn refresh(&mut self, data: &Json) -> Result<(), String> {
        if !data.is_object() {
            return Err("unexpected /connections payload".into());
        }
        let now = Instant::now();
        let delta = self
            .when
            .map(|w| now.duration_since(w).as_secs_f64())
            .unwrap_or(0.0);
        let mut counts = HashMap::new();
        let mut search = HashMap::new();
        let mut rows = Vec::new();
        if let Some(list) = data.get("connections").and_then(|v| v.as_array()) {
            for item in list {
                let Some(obj) = item.as_object() else {
                    continue;
                };
                let id = obj
                    .get("id")
                    .and_then(|v| v.as_str())
                    .unwrap_or("")
                    .to_string();
                let c = (num(item, "upload"), num(item, "download"));
                counts.insert(id.clone(), c);
                let mut row = obj.clone();
                match self.previous.get(&id) {
                    Some(last) if delta > 0.0 => {
                        row.insert(
                            "uploadSpeed".into(),
                            Json::from(((c.0 - last.0) / delta).max(0.0)),
                        );
                        row.insert(
                            "downloadSpeed".into(),
                            Json::from(((c.1 - last.1) / delta).max(0.0)),
                        );
                    }
                    _ => {
                        row.insert("uploadSpeed".into(), Json::from(0.0));
                        row.insert("downloadSpeed".into(), Json::from(0.0));
                    }
                }
                let meta = obj.get("metadata").cloned().unwrap_or(Json::Null);
                search.insert(
                    id,
                    format!(
                        "{} {} {} {} {} {}",
                        meta,
                        obj.get("rule").and_then(|v| v.as_str()).unwrap_or(""),
                        obj.get("rulePayload")
                            .and_then(|v| v.as_str())
                            .unwrap_or(""),
                        obj.get("chains").map(|v| v.to_string()).unwrap_or_default(),
                        obj.get("start").and_then(|v| v.as_str()).unwrap_or(""),
                        obj.get("id").and_then(|v| v.as_str()).unwrap_or(""),
                    )
                    .to_lowercase(),
                );
                rows.push(Json::Object(row));
            }
        }
        self.when = Some(now);
        self.previous = counts;
        self.rows = rows;
        self.ordered = Vec::new();
        self.search = search;
        self.up = num(data, "uploadTotal");
        self.down = num(data, "downloadTotal");
        Ok(())
    }

    fn filter_and_sort(&mut self, text: &str, key: &str, reverse: bool) {
        let query = text.to_lowercase();
        let pattern = if query.contains([
            '.', '*', '+', '?', '^', '$', '(', ')', '[', ']', '{', '}', '|', '\\',
        ]) {
            regex::Regex::new(&format!("(?i){text}")).ok()
        } else {
            None
        };
        let mut out: Vec<Json> = self
            .rows
            .iter()
            .filter(|row| {
                let id = row.get("id").and_then(|v| v.as_str()).unwrap_or("");
                let hay = self.search.get(id).map(String::as_str).unwrap_or("");
                match &pattern {
                    Some(p) => p.is_match(hay),
                    None => hay.contains(&query),
                }
            })
            .cloned()
            .collect();
        let key = match key {
            "Upload Speed" => "uploadSpeed",
            "Download Speed" => "downloadSpeed",
            "Upload Traffic" | "Upload" => "upload",
            "Download Traffic" | "Download" => "download",
            other => other,
        };
        out.sort_by(|a, b| {
            if key == "Time" {
                let l = a.get("start").and_then(|v| v.as_str()).unwrap_or("");
                let r = b.get("start").and_then(|v| v.as_str()).unwrap_or("");
                return l.cmp(r);
            }
            if key == "Destination" {
                let dest = |row: &Json| -> String {
                    let meta = row.get("metadata").cloned().unwrap_or(Json::Null);
                    let host = meta
                        .get("host")
                        .and_then(|v| v.as_str())
                        .filter(|s| !s.is_empty())
                        .map(String::from)
                        .unwrap_or_else(|| {
                            meta.get("destinationIP")
                                .and_then(|v| v.as_str())
                                .unwrap_or("")
                                .to_string()
                        });
                    host
                };
                return dest(a).cmp(&dest(b));
            }
            num(b, key)
                .partial_cmp(&num(a, key))
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        if reverse {
            out.reverse();
        }
        self.ordered = out;
        self.last_text = text.to_string();
        self.last_key = key.to_string();
        self.last_reverse = reverse;
    }

    /// Produce the connection-list view. With `key == "close-matches"` the
    /// matching rows are closed through `closer` and `{closed: n}` returned.
    pub fn view(
        &mut self,
        text: &str,
        key: &str,
        reverse: bool,
        offset: usize,
        limit: usize,
        closer: &mut dyn FnMut(&str) -> Result<(), String>,
    ) -> Result<Json, String> {
        if self.ordered.is_empty()
            || self.last_text != text
            || self.last_key != key
            || self.last_reverse != reverse
        {
            self.filter_and_sort(text, key, reverse);
        }
        if key == "close-matches" {
            let mut closed = 0;
            for row in &self.ordered.clone() {
                let id = row.get("id").and_then(|v| v.as_str()).unwrap_or("");
                if id.is_empty() {
                    continue;
                }
                closer(id)?;
                closed += 1;
            }
            self.when = None;
            return Ok(Json::Object(JsonMap::from_iter([(
                "closed".into(),
                Json::from(closed),
            )])));
        }
        let start = offset.min(self.ordered.len());
        let limit = if limit == 0 || limit > 500 {
            100
        } else {
            limit
        };
        let end = (start + limit).min(self.ordered.len());
        Ok(Json::Object(JsonMap::from_iter([
            (
                "connections".into(),
                Json::Array(self.ordered[start..end].to_vec()),
            ),
            ("count".into(), Json::from(self.ordered.len())),
            ("total".into(), Json::from(self.rows.len())),
            ("offset".into(), Json::from(start)),
            ("uploadTotal".into(), Json::from(self.up)),
            ("downloadTotal".into(), Json::from(self.down)),
        ])))
    }

    pub fn stale(&self) -> bool {
        self.when.is_none()
            || self
                .when
                .map(|w| w.elapsed() > SNAPSHOT_TTL)
                .unwrap_or(true)
    }

    /// Go semantics: refresh when no snapshot exists, or when not frozen and
    /// older than the 800 ms TTL.
    pub fn needs_refresh(&self, frozen: bool) -> bool {
        self.when.is_none() || (!frozen && self.stale())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn sample() -> Json {
        json!({
            "uploadTotal": 100.0,
            "downloadTotal": 250.0,
            "connections": [
                {"id": "a", "upload": 10.0, "download": 20.0, "start": "2026-01-02T00:00:00Z",
                 "rule": "DOMAIN-SUFFIX", "rulePayload": "alpha.test", "chains": ["A"],
                 "metadata": {"host": "alpha.test", "destinationIP": "1.1.1.1", "network": "tcp"}},
                {"id": "b", "upload": 50.0, "download": 5.0, "start": "2026-01-01T00:00:00Z",
                 "rule": "MATCH", "rulePayload": "", "chains": ["B", "A"],
                 "metadata": {"host": "", "destinationIP": "2.2.2.2:443", "network": "udp"}},
            ],
        })
    }

    #[test]
    fn speeds_computed_and_paginated() {
        let mut snap = ConnectionSnapshot::default();
        snap.refresh(&sample()).unwrap();
        let view = snap
            .view("", "Time", false, 0, 50, &mut |_| Ok(()))
            .unwrap();
        assert_eq!(view["count"], json!(2));
        assert_eq!(view["uploadTotal"], json!(100.0));
        let conns = view["connections"].as_array().unwrap();
        // Sorted by start ascending: b first.
        assert_eq!(conns[0]["id"], json!("b"));
        assert_eq!(conns[0]["uploadSpeed"], json!(0.0));
    }

    #[test]
    fn regex_and_plain_filtering() {
        let mut snap = ConnectionSnapshot::default();
        snap.refresh(&sample()).unwrap();
        let view = snap
            .view("127\\.0\\.0\\.1|alpha", "Time", false, 0, 50, &mut |_| {
                Ok(())
            })
            .unwrap();
        assert_eq!(view["count"], json!(1));
        assert_eq!(view["connections"][0]["id"], json!("a"));
        let view = snap
            .view("udp", "Time", false, 0, 50, &mut |_| Ok(()))
            .unwrap();
        assert_eq!(view["count"], json!(1));
        assert_eq!(view["connections"][0]["id"], json!("b"));
    }

    #[test]
    fn sort_keys_and_reverse() {
        let mut snap = ConnectionSnapshot::default();
        snap.refresh(&sample()).unwrap();
        let view = snap
            .view("", "Upload Traffic", false, 0, 50, &mut |_| Ok(()))
            .unwrap();
        let conns = view["connections"].as_array().unwrap();
        assert_eq!(conns[0]["id"], json!("b")); // 50 > 10
        let view = snap
            .view("", "Upload Traffic", true, 0, 50, &mut |_| Ok(()))
            .unwrap();
        let conns = view["connections"].as_array().unwrap();
        assert_eq!(conns[0]["id"], json!("a"));
        let view = snap
            .view("", "Destination", false, 0, 50, &mut |_| Ok(()))
            .unwrap();
        let conns = view["connections"].as_array().unwrap();
        // Lexical comparison: "2.2.2.2:443" < "alpha.test" (digits sort before letters).
        assert_eq!(conns[0]["id"], json!("b"));
    }

    #[test]
    fn close_matches_closes_filtered_rows() {
        let mut snap = ConnectionSnapshot::default();
        snap.refresh(&sample()).unwrap();
        let mut closed = Vec::new();
        let view = snap
            .view("alpha", "close-matches", false, 0, 50, &mut |id| {
                closed.push(id.to_string());
                Ok(())
            })
            .unwrap();
        assert_eq!(view["closed"], json!(1));
        assert_eq!(closed, vec!["a"]);
    }

    #[test]
    fn offset_window() {
        let mut snap = ConnectionSnapshot::default();
        snap.refresh(&sample()).unwrap();
        let view = snap.view("", "Time", false, 1, 1, &mut |_| Ok(())).unwrap();
        assert_eq!(view["offset"], json!(1));
        assert_eq!(view["connections"].as_array().unwrap().len(), 1);
        assert_eq!(view["connections"][0]["id"], json!("a"));
    }

    #[test]
    fn non_mapping_payload_rejected() {
        let mut snap = ConnectionSnapshot::default();
        assert!(snap.refresh(&json!(42)).is_err());
    }
}
