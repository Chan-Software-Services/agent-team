use team_model::zone::{DIGEST_FILE, Daniel, FILE, Problem, Shown};

use crate::Clock;

pub type Reader<'a> = &'a dyn Fn(&str) -> Result<Option<String>, String>;

fn text(read: Reader<'_>, file: &'static str) -> Result<Option<String>, Problem> {
    read(file).map_err(|cause| Problem::unreadable(file, &cause))
}

pub fn daniel(read: Reader<'_>) -> Result<Daniel, Problem> {
    let zone_json = text(read, FILE)?;
    let digest = if zone_json.is_some() {
        None
    } else {
        text(read, DIGEST_FILE)?
    };
    Daniel::choose(zone_json.as_deref(), digest.as_deref())
}

#[must_use]
pub fn shown(read: Reader<'_>) -> Shown {
    daniel(read).map_or_else(|_| Shown::fallback(), |daniel| daniel.shown)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Texts {
    pub day: String,
    pub clock: String,
}

#[must_use]
pub fn texts(clock: &dyn Clock, zone: &Shown) -> Texts {
    let now = clock.now();
    Texts {
        day: zone.day(now),
        clock: zone.clock(now),
    }
}
