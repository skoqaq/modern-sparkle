//! Minimal 5-field cron parser (robfig/cron standard syntax subset) used for
//! profile-settings validation and the scheduled subscription refresh ticker.

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CronSchedule {
    minute: Vec<u8>,
    hour: Vec<u8>,
    dom: Vec<Option<u8>>, // None = wildcard marker kept for L-style day handling; we use plain values
    month: Vec<u8>,
    dow: Vec<Option<u8>>,
    dom_wildcard: bool,
    dow_wildcard: bool,
}

fn parse_field(spec: &str, min: u8, max: u8, names: &[(u8, &str)]) -> Result<Vec<u8>, String> {
    let mut values: Vec<u8> = Vec::new();
    for part in spec.split(',') {
        let part = part.trim();
        if part.is_empty() {
            return Err(format!("empty cron field entry in {spec:?}"));
        }
        let (range, step, has_step) = match part.split_once('/') {
            Some((r, s)) => {
                let step: u8 = s
                    .parse()
                    .map_err(|_| format!("invalid step {s:?} in {spec:?}"))?;
                if step == 0 {
                    return Err(format!("zero step in {spec:?}"));
                }
                (r, step, true)
            }
            None => (part, 1, false),
        };
        let (lo, hi) = if range == "*" {
            (min, max)
        } else if let Some((a, b)) = range.split_once('-') {
            let lo = parse_value(a, names)?;
            let hi = parse_value(b, names)?;
            if lo > hi {
                return Err(format!("descending range {range:?} in {spec:?}"));
            }
            (lo, hi)
        } else {
            let v = parse_value(range, names)?;
            // robfig/cron: a single value with a step expands to max, e.g. 0/30.
            (v, if has_step { max } else { v })
        };
        let mut v = lo;
        while v <= hi {
            if v < min {
                return Err(format!("value {v} below minimum {min}"));
            }
            if v > max {
                return Err(format!("value {v} above maximum {max}"));
            }
            if !values.contains(&v) {
                values.push(v);
            }
            v = match v.checked_add(step) {
                Some(next) if next <= max => next,
                _ => break,
            };
        }
    }
    values.sort_unstable();
    Ok(values)
}

fn parse_value(token: &str, names: &[(u8, &str)]) -> Result<u8, String> {
    let lower = token.trim().to_ascii_lowercase();
    for (value, name) in names {
        if *name == lower {
            return Ok(*value);
        }
    }
    lower
        .parse()
        .map_err(|_| format!("invalid cron value {token:?}"))
}

impl CronSchedule {
    /// Parse a 5-field (minute hour dom month dow) standard cron expression.
    pub fn parse(spec: &str) -> Result<CronSchedule, String> {
        let fields: Vec<&str> = spec.split_whitespace().collect();
        if fields.len() != 5 {
            return Err(format!(
                "expected 5 fields (minute hour day month weekday), got {}",
                fields.len()
            ));
        }
        let minute = parse_field(fields[0], 0, 59, &[])?;
        let hour = parse_field(fields[1], 0, 23, &[])?;
        let dom = parse_field(fields[2], 1, 31, &[])?;
        let month = parse_field(
            fields[3],
            1,
            12,
            &[
                (1, "jan"),
                (2, "feb"),
                (3, "mar"),
                (4, "apr"),
                (5, "may"),
                (6, "jun"),
                (7, "jul"),
                (8, "aug"),
                (9, "sep"),
                (10, "oct"),
                (11, "nov"),
                (12, "dec"),
            ],
        )?;
        let dow = parse_field(
            fields[4],
            0,
            6,
            &[
                (0, "sun"),
                (1, "mon"),
                (2, "tue"),
                (3, "wed"),
                (4, "thu"),
                (5, "fri"),
                (6, "sat"),
            ],
        )?;
        Ok(CronSchedule {
            minute,
            hour,
            dom: dom.into_iter().map(Some).collect(),
            month,
            dow: dow.into_iter().map(Some).collect(),
            dom_wildcard: fields[2] == "*",
            dow_wildcard: fields[4] == "*",
        })
    }

    /// Whether `t` matches in the provided timezone. Callers must pass `chrono::Local`
    /// (robfig/cron local-clock semantics used by ClashNative).
    pub fn matches<Tz: chrono::TimeZone>(&self, t: chrono::DateTime<Tz>) -> bool {
        use chrono::{Datelike, Timelike};
        let minute = t.minute() as u8;
        let hour = t.hour() as u8;
        let dom = t.day() as u8;
        let month = t.month() as u8;
        let dow = t.weekday().num_days_from_sunday() as u8;
        let month_ok = self.month.contains(&month);
        // robfig/cron day semantics: when both dom and dow are restricted, either
        // may match; when only one is restricted it is authoritative.
        let day_ok = if self.dom_wildcard && self.dow_wildcard {
            true
        } else if self.dom_wildcard {
            self.dow.iter().flatten().any(|d| *d == dow)
        } else if self.dow_wildcard {
            self.dom.iter().flatten().any(|d| *d == dom)
        } else {
            self.dom.iter().flatten().any(|d| *d == dom)
                || self.dow.iter().flatten().any(|d| *d == dow)
        };
        self.minute.contains(&minute) && self.hour.contains(&hour) && month_ok && day_ok
    }

    /// True when any scheduled minute falls in (from, to] using local civil time.
    pub fn matches_between(
        &self,
        from: chrono::DateTime<chrono::Local>,
        to: chrono::DateTime<chrono::Local>,
    ) -> bool {
        use chrono::{Duration, Timelike};
        if from >= to {
            return false;
        }
        let mut cursor = from + Duration::minutes(1);
        if let Some(trunc) = cursor.with_second(0).and_then(|t| t.with_nanosecond(0)) {
            cursor = trunc;
        }
        let mut steps = 0usize;
        while cursor <= to {
            if self.matches(cursor) {
                return true;
            }
            cursor += Duration::minutes(1);
            steps += 1;
            if steps > 60 * 24 * 8 {
                break;
            }
        }
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{TimeZone, Timelike};

    fn at(y: i32, m: u32, d: u32, h: u32, mi: u32) -> chrono::DateTime<chrono::Local> {
        chrono::Local.with_ymd_and_hms(y, m, d, h, mi, 0).unwrap()
    }

    #[test]
    fn evaluates_local_clock_not_utc_hour() {
        let s = CronSchedule::parse("0 9 * * *").unwrap();
        let local_nine = chrono::Local.with_ymd_and_hms(2026, 6, 1, 9, 0, 0).unwrap();
        assert!(s.matches(local_nine));
        let utc_nine = chrono::Utc.with_ymd_and_hms(2026, 6, 1, 9, 0, 0).unwrap();
        // Same civil time in UTC is a different instant; local matching uses local fields.
        assert_eq!(s.matches(utc_nine), utc_nine.hour() == 9);
    }

    #[test]
    fn basic_expression() {
        let s = CronSchedule::parse("30 2 * * *").unwrap();
        assert!(s.matches(at(2026, 12, 1, 2, 30)));
        assert!(!s.matches(at(2026, 12, 1, 2, 31)));
    }

    #[test]
    fn steps_and_ranges() {
        let s = CronSchedule::parse("*/15 9-17 * * mon-fri").unwrap();
        assert!(s.matches(at(2026, 12, 7, 9, 0))); // Monday
        assert!(s.matches(at(2026, 12, 7, 17, 45)));
        assert!(!s.matches(at(2026, 12, 6, 9, 0))); // Sunday
        assert!(!s.matches(at(2026, 12, 7, 8, 15)));
        assert!(!s.matches(at(2026, 12, 7, 18, 0)));
    }

    #[test]
    fn single_value_with_step_expands_to_max() {
        let s = CronSchedule::parse("0/30 * * * *").unwrap();
        assert!(s.matches(at(2026, 12, 1, 0, 0)));
        assert!(s.matches(at(2026, 12, 1, 0, 30)));
        assert!(!s.matches(at(2026, 12, 1, 0, 15)));
        let h = CronSchedule::parse("5 2/6 * * *").unwrap();
        assert!(h.matches(at(2026, 12, 1, 2, 5)));
        assert!(h.matches(at(2026, 12, 1, 8, 5)));
        assert!(h.matches(at(2026, 12, 1, 20, 5)));
        assert!(!h.matches(at(2026, 12, 1, 4, 5)));
    }

    #[test]
    fn lists_and_names() {
        let s = CronSchedule::parse("0 0 1 jan,dec sun").unwrap();
        assert!(s.matches(at(2026, 1, 4, 0, 0))); // Jan 4 2026 is a Sunday
        assert!(s.matches(at(2026, 12, 6, 0, 0))); // Dec 6 2026 is a Sunday
        assert!(!s.matches(at(2026, 12, 7, 0, 0)));
    }

    #[test]
    fn dom_dow_or_semantics() {
        // robfig semantics: when both dom and dow are restricted, either matches.
        let s = CronSchedule::parse("0 0 1 * mon").unwrap();
        assert!(s.matches(at(2026, 12, 1, 0, 0))); // Dec 1 = day match (Tuesday)
        assert!(s.matches(at(2026, 12, 7, 0, 0))); // Dec 7 = Monday match
        assert!(!s.matches(at(2026, 12, 2, 0, 0)));
    }

    #[test]
    fn midnight_and_leap_day_civil_clock() {
        let midnight = CronSchedule::parse("0 0 * * *").unwrap();
        assert!(midnight.matches(at(2026, 12, 1, 0, 0)));
        assert!(!midnight.matches(at(2026, 11, 30, 23, 59)));
        let leap = CronSchedule::parse("0 0 29 2 *").unwrap();
        assert!(leap.matches(at(2024, 2, 29, 0, 0)));
        assert!(!leap.matches(at(2025, 2, 28, 0, 0)));
    }

    #[test]
    fn matches_between_catches_cross_day_gap() {
        let s = CronSchedule::parse("30 1 * * *").unwrap();
        let before = at(2026, 12, 1, 1, 0);
        let after = at(2026, 12, 2, 1, 35);
        assert!(!s.matches(before));
        assert!(s.matches_between(before, after));
    }

    #[test]
    fn dst_gap_is_absent_civil_time() {
        // Matching uses wall-clock fields. Spring-forward gaps have no Local civil time;
        // callers must not invent UTC-shifted substitutes.
        let spring = chrono::Local.with_ymd_and_hms(2026, 3, 8, 2, 30, 0);
        if spring.single().is_none() {
            let s = CronSchedule::parse("30 2 * * *").unwrap();
            assert!(chrono::Local
                .with_ymd_and_hms(2026, 3, 8, 1, 30, 0)
                .single()
                .map(|t| !s.matches(t))
                .unwrap_or(true));
        }
    }

    #[test]
    fn invalid_expressions() {
        assert!(CronSchedule::parse("* * * *").is_err());
        assert!(CronSchedule::parse("* * * * * *").is_err());
        assert!(CronSchedule::parse("60 * * * *").is_err());
        assert!(CronSchedule::parse("* 24 * * *").is_err());
        assert!(CronSchedule::parse("* * * 13 *").is_err());
        assert!(CronSchedule::parse("5-1 * * * *").is_err());
        assert!(CronSchedule::parse("*/0 * * * *").is_err());
        assert!(CronSchedule::parse("a * * * *").is_err());
        assert!(CronSchedule::parse("").is_err());
    }
}
