use std::path::Path;
use std::time::{SystemTime, UNIX_EPOCH};

use serde::de::DeserializeOwned;
use team_model::error::{LeaseReason, Reason};
use team_model::lease::{
    FENCE, FenceInput, Fenced, LocalLease, OFFLINE, Offline, PROBE, RECORD, Reading, State, Time,
};
use team_model::zone::Shown;
use team_platform::{FileKind, Platform};

#[must_use]
pub fn lease_refusal(platform: &dyn Platform, does: &str) -> Option<Reason> {
    let directory = platform.state_dir();
    let now = now();
    let zone = zone(platform);
    let stamped = |name: &str| -> Option<(Vec<u8>, Time)> {
        let path = directory.join(name);
        match platform.read(&path) {
            Ok(None) => None,
            Ok(Some(bytes)) => Some((bytes, modified(platform, &path).unwrap_or(now))),
            Err(_) => Some((Vec::new(), modified(platform, &path).unwrap_or(now))),
        }
    };
    let machine = platform.machine().ok();
    let homeless = homeless(platform);
    let fenced = stamped(FENCE).map(|(bytes, mtime)| Fenced::read(&bytes, mtime));
    let offline = stamped(OFFLINE).map(|(bytes, mtime)| Offline::read(&bytes, mtime));
    let record = reading(platform, &directory.join(RECORD));
    let probe = reading(platform, &directory.join(PROBE));
    FenceInput {
        machine: machine.as_deref(),
        homeless: homeless.as_deref(),
        state_dir: &directory,
        fenced: fenced.as_ref(),
        offline: offline.as_ref(),
        record: &record,
        probe: &probe,
        now,
        zone: &zone,
    }
    .lease_refusal(does)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Holds {
    Here,
    Elsewhere,
    Unread,
}

impl Holds {
    #[must_use]
    pub const fn why_not(self) -> Option<&'static str> {
        match self {
            Holds::Here => None,
            Holds::Elsewhere => Some("this machine does not hold the lease"),
            Holds::Unread => Some(
                "who holds the lease could not be read (run `team lease status`, which says why)",
            ),
        }
    }
}

#[must_use]
pub fn holds_here(platform: &dyn Platform) -> Holds {
    let Ok(machine) = platform.machine() else {
        return Holds::Elsewhere;
    };
    let named = match reading::<LocalLease>(platform, &platform.state_dir().join(RECORD)) {
        Reading::Read(lease) => {
            if !lease.held_by(&machine) {
                return Holds::Elsewhere;
            }
            true
        }
        Reading::Absent => return Holds::Elsewhere,
        Reading::Unreadable => false,
    };
    match lease_refusal(platform, "") {
        None if named => Holds::Here,
        Some(Reason::Lease(LeaseReason::LeaseRefusalUnread { .. })) => Holds::Unread,
        _ => Holds::Elsewhere,
    }
}

#[must_use]
pub fn released_here(platform: &dyn Platform) -> bool {
    let Ok(machine) = platform.machine() else {
        return false;
    };
    matches!(
        reading::<LocalLease>(platform, &platform.state_dir().join(RECORD)),
        Reading::Read(lease)
            if lease.state == State::Released && lease.holder.as_deref() == Some(machine.as_str())
    )
}

#[must_use]
pub fn held_or_unleased(platform: &dyn Platform) -> Holds {
    match reading::<LocalLease>(platform, &platform.state_dir().join(RECORD)) {
        Reading::Absent => match lease_refusal(platform, "") {
            None => Holds::Here,
            Some(Reason::Lease(LeaseReason::LeaseRefusalUnread { .. })) => Holds::Unread,
            Some(_) => Holds::Elsewhere,
        },
        Reading::Read(_) | Reading::Unreadable => holds_here(platform),
    }
}

pub(crate) fn reading<T: DeserializeOwned>(platform: &dyn Platform, path: &Path) -> Reading<T> {
    match platform.read(path) {
        Ok(bytes) => Reading::of(bytes.as_deref()),
        Err(_) => Reading::Unreadable,
    }
}

fn homeless(platform: &dyn Platform) -> Option<String> {
    match platform.team_home() {
        Err(error) => Some(error.to_string()),
        Ok(home) => match platform
            .file_state(&home)
            .ok()
            .flatten()
            .map(|state| state.kind)
        {
            Some(FileKind::Directory) => None,
            Some(FileKind::File | FileKind::Other) | None => Some(format!(
                "the team home {} is not a directory",
                home.display()
            )),
        },
    }
}

#[must_use]
pub fn zone(platform: &dyn Platform) -> Shown {
    let read = |name: &str| -> Result<Option<String>, String> {
        let path = platform
            .team_home()
            .map_err(|error| error.to_string())?
            .join(name);
        match platform.read(&path) {
            Ok(Some(bytes)) => String::from_utf8(bytes)
                .map(Some)
                .map_err(|_| "it is not UTF-8".to_owned()),
            Ok(None) => Ok(None),
            Err(error) => Err(error.to_string()),
        }
    };
    team_clock::zone::shown(&read)
}

fn now() -> Time {
    seconds(SystemTime::now()).map_or_else(|| Time::from_seconds(0), Time::from_seconds)
}

fn modified(platform: &dyn Platform, path: &Path) -> Option<Time> {
    seconds(platform.file_state(path).ok()??.modified).map(Time::from_seconds)
}

fn seconds(at: SystemTime) -> Option<i64> {
    i64::try_from(at.duration_since(UNIX_EPOCH).ok()?.as_secs()).ok()
}
