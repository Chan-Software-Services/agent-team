//! Daniel's zone: the one time zone every time shown to Daniel is in (H372).
//!
//! `zone.json` at the team home's root holds it, `{"zone": "<IANA name>", "machines": {...}}`, and
//! this module is the format, its rules and the pure texts of an instant in the zone; reading the
//! file is `team_clock::zone`'s, since this crate does no I/O.
//! With no `zone.json` the zone is `assistant/digest.json`'s `zone`, else UTC.

use std::fmt;

use jiff::tz::TimeZone;
use jiff::{Timestamp, ZonedDateTime};
use serde_json::{Map, Value, json};

/// The config file at the team home's root.
pub const FILE: &str = "zone.json";
/// The digest's schedule file, whose `zone` is Daniel's zone while no `zone.json` exists.
pub const DIGEST_FILE: &str = "assistant/digest.json";

const UTC: &str = "UTC";

/// Where Daniel's zone was read from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    ZoneJson,
    Digest,
    Default,
}

impl Source {
    #[must_use]
    pub const fn label(self) -> &'static str {
        match self {
            Self::ZoneJson => FILE,
            Self::Digest => DIGEST_FILE,
            Self::Default => "default",
        }
    }
}

/// Why a file breaks the format: the file, the field and the reason, as one line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub file: &'static str,
    pub field: String,
    pub why: String,
}

impl Problem {
    fn new(file: &'static str, field: &str, why: impl Into<String>) -> Self {
        Self {
            file,
            field: field.to_owned(),
            why: why.into(),
        }
    }

    /// A file that exists and could not be read.
    #[must_use]
    pub fn unreadable(file: &'static str, cause: &str) -> Self {
        Self::new(file, "file", format!("cannot be read: {cause}"))
    }
}

impl fmt::Display for Problem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}: {}", self.file, self.field, self.why)
    }
}

/// A zone resolved from the zone database the binary bundles, or the UTC fallback, with the pure
/// texts of an instant in it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Shown {
    zone: TimeZone,
    name: String,
    fallback: bool,
}

impl Shown {
    /// UTC as a zone like any other, shown with no label.
    #[must_use]
    pub fn utc() -> Self {
        Self {
            zone: TimeZone::UTC,
            name: UTC.to_owned(),
            fallback: false,
        }
    }

    /// UTC standing in for a zone that could not be read: every clock text ends in ` UTC`.
    #[must_use]
    pub fn fallback() -> Self {
        Self {
            fallback: true,
            ..Self::utc()
        }
    }

    /// The zone of an IANA name, or why the name breaks the rule.
    pub fn named(name: &str) -> Result<Self, String> {
        let broken = || {
            format!(
                "{name:?} is not an IANA zone name (letters, digits, _, -, + and / only, one the zone database knows, as Asia/Taipei)"
            )
        };
        let allowed = |c: char| c.is_ascii_alphanumeric() || matches!(c, '_' | '-' | '+' | '/');
        if name.is_empty() || !name.chars().all(allowed) {
            return Err(broken());
        }
        let zone = TimeZone::get(name).map_err(|_| broken())?;
        Ok(Self {
            zone,
            name: name.to_owned(),
            fallback: false,
        })
    }

    #[must_use]
    pub fn name(&self) -> &str {
        &self.name
    }

    #[must_use]
    pub const fn is_fallback(&self) -> bool {
        self.fallback
    }

    fn zoned(&self, at: Timestamp) -> ZonedDateTime {
        at.to_zoned_datetime(self.zone.clone())
    }

    /// The wall time `HH:MM` at the instant in the zone at that instant, so a daylight-saving
    /// change is right; on the fallback, the UTC time followed by ` UTC`.
    #[must_use]
    pub fn clock(&self, at: Timestamp) -> String {
        let clock = self.zoned(at).strftime("%H:%M").to_string();
        if self.fallback {
            format!("{clock} UTC")
        } else {
            clock
        }
    }

    /// The date `YYYY-MM-DD` at the instant in the zone.
    #[must_use]
    pub fn day(&self, at: Timestamp) -> String {
        self.zoned(at).strftime("%Y-%m-%d").to_string()
    }

    /// The day and the wall time, `ddd YYYY-MM-DD HH:MM`, with no label.
    #[must_use]
    pub fn stamp(&self, at: Timestamp) -> String {
        self.zoned(at).strftime("%a %Y-%m-%d %H:%M").to_string()
    }

    /// The zone's offset from UTC at the instant, signed, as `+HH:MM`.
    #[must_use]
    pub fn offset(&self, at: Timestamp) -> String {
        let seconds = self.offset_seconds(at);
        let sign = if seconds < 0 { '-' } else { '+' };
        let minutes = seconds.unsigned_abs() / 60;
        format!("{sign}{:02}:{:02}", minutes / 60, minutes % 60)
    }

    #[must_use]
    pub fn offset_seconds(&self, at: Timestamp) -> i32 {
        self.zoned(at).offset().seconds()
    }
}

/// The contents of `zone.json`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    pub zone: String,
    /// The zone intended for each machine, by its name, in the file's order.
    pub machines: Vec<(String, String)>,
}

fn object(file: &'static str, text: &str) -> Result<Map<String, Value>, Problem> {
    match serde_json::from_str::<Value>(text) {
        Ok(Value::Object(map)) => Ok(map),
        Ok(_) => Err(Problem::new(file, "file", "must be a JSON object")),
        Err(error) => Err(Problem::new(file, "file", format!("not JSON: {error}"))),
    }
}

fn name_of(
    file: &'static str,
    field: &str,
    value: Option<&Value>,
    missing: &str,
) -> Result<String, Problem> {
    let name = match value {
        None => return Err(Problem::new(file, field, missing)),
        Some(Value::String(name)) => name,
        Some(_) => {
            return Err(Problem::new(
                file,
                field,
                "must be a string, an IANA zone name",
            ));
        }
    };
    Shown::named(name).map_err(|why| Problem::new(file, field, why))?;
    Ok(name.clone())
}

impl Config {
    pub fn parse(text: &str) -> Result<Self, Problem> {
        let map = object(FILE, text)?;
        let zone = name_of(
            FILE,
            "zone",
            map.get("zone"),
            "missing, Daniel's zone is one IANA name",
        )?;
        let mut machines = Vec::new();
        match map.get("machines") {
            None => {}
            Some(Value::Object(named)) => {
                for (machine, value) in named {
                    let field = format!("machines.{machine}");
                    let name = name_of(FILE, &field, Some(value), "missing")?;
                    machines.push((machine.clone(), name));
                }
            }
            Some(_) => {
                return Err(Problem::new(
                    FILE,
                    "machines",
                    "must be an object of machine name and zone",
                ));
            }
        }
        Ok(Self { zone, machines })
    }
}

/// Daniel's zone as `team zone` shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Daniel {
    pub shown: Shown,
    pub source: Source,
    pub machines: Vec<(String, String)>,
}

impl Daniel {
    /// The zone from the texts of `zone.json` and `assistant/digest.json`, each `None` when the file
    /// does not exist: `zone.json`, else the digest's `zone`, else UTC; a file that exists and breaks
    /// a rule is a problem, never UTC.
    pub fn choose(zone_json: Option<&str>, digest: Option<&str>) -> Result<Self, Problem> {
        if let Some(text) = zone_json {
            let config = Config::parse(text)?;
            let shown =
                Shown::named(&config.zone).map_err(|why| Problem::new(FILE, "zone", why))?;
            return Ok(Self {
                shown,
                source: Source::ZoneJson,
                machines: config.machines,
            });
        }
        if let Some(text) = digest {
            let map = object(DIGEST_FILE, text)?;
            if let Some(value) = map.get("zone") {
                let name = name_of(DIGEST_FILE, "zone", Some(value), "missing")?;
                let shown =
                    Shown::named(&name).map_err(|why| Problem::new(DIGEST_FILE, "zone", why))?;
                return Ok(Self {
                    shown,
                    source: Source::Digest,
                    machines: Vec::new(),
                });
            }
        }
        Ok(Self {
            shown: Shown::utc(),
            source: Source::Default,
            machines: Vec::new(),
        })
    }

    /// The three lines of `team zone`.
    #[must_use]
    pub fn lines(&self, now: Timestamp) -> [String; 3] {
        let machines = if self.machines.is_empty() {
            "none named".to_owned()
        } else {
            self.machines
                .iter()
                .map(|(machine, zone)| format!("{machine} {zone}"))
                .collect::<Vec<_>>()
                .join(", ")
        };
        [
            format!(
                "Daniel's zone: {} ({})",
                self.shown.name(),
                self.source.label()
            ),
            format!(
                "now: {} {} = {} UTC",
                self.shown.stamp(now),
                self.shown.name(),
                Shown::utc().clock(now)
            ),
            format!("machines: {machines}"),
        ]
    }

    /// `team zone --json`: the zone, its source, now and its offset in the zone, the day and the machines.
    #[must_use]
    pub fn json(&self, now: Timestamp) -> Value {
        let machines: Map<String, Value> = self
            .machines
            .iter()
            .map(|(machine, zone)| (machine.clone(), Value::String(zone.clone())))
            .collect();
        json!({
            "zone": self.shown.name(),
            "source": self.source.label(),
            "now": self.shown.stamp(now),
            "offset": self.shown.offset(now),
            "day": self.shown.day(now),
            "machines": machines,
        })
    }
}
