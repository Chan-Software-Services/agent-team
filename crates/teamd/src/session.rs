use std::time::Duration;

use team_model::error::{Error, Reason};

use crate::Streams;

pub fn activity(
    _os: &str,
    _parse_after: Duration,
    _streams: &mut Streams<'_>,
) -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "session activity".to_owned(),
    )))
}

pub fn list(_os: &str, _all: bool, _streams: &mut Streams<'_>) -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet("session list".to_owned())))
}

pub fn logs(_os: &str, _id: &str, _streams: &mut Streams<'_>) -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet("session logs".to_owned())))
}
