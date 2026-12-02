use std::path::Path;
use std::time::Duration;

use team_model::error::{Error, Reason};
use team_platform::Platform;

use crate::Streams;

pub fn run(_platform: Box<dyn Platform>, _idle_exit: Option<Duration>) -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet("teamd serve".to_owned())))
}

pub fn replay_check(
    _platform: &dyn Platform,
    _ledger: &Path,
    _streams: &mut Streams<'_>,
) -> Result<(), Error> {
    Err(Error::bug(Reason::NotBuiltYet(
        "teamd ledger replay-check".to_owned(),
    )))
}
