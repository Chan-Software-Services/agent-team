//! Reading Daniel's zone (H372): `zone.json` and the digest through a reader the caller gives, since
//! this crate names no file system; the format and the texts are `team_model::zone`'s.

use team_model::zone::{DIGEST_FILE, Daniel, FILE, Problem, Shown};

use crate::Clock;

/// Gives a file of the team home by its name there: its text, `None` when it does not exist, or why it cannot be read.
pub type Reader<'a> = &'a dyn Fn(&str) -> Result<Option<String>, String>;

fn text(read: Reader<'_>, file: &'static str) -> Result<Option<String>, Problem> {
    read(file).map_err(|cause| Problem::unreadable(file, &cause))
}

/// Daniel's zone, or the problem of the file that breaks a rule; the digest is read only with no `zone.json`.
pub fn daniel(read: Reader<'_>) -> Result<Daniel, Problem> {
    let zone_json = text(read, FILE)?;
    let digest = if zone_json.is_some() {
        None
    } else {
        text(read, DIGEST_FILE)?
    };
    Daniel::choose(zone_json.as_deref(), digest.as_deref())
}

/// Daniel's zone for a caller that must go on: UTC marked as the fallback when a file is unreadable or breaks a rule.
#[must_use]
pub fn shown(read: Reader<'_>) -> Shown {
    daniel(read).map_or_else(|_| Shown::fallback(), |daniel| daniel.shown)
}

/// The day and the clock text of an instant in a zone.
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
