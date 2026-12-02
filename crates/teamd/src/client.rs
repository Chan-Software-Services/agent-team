use std::time::Duration;

use team_core::ledger;
use team_model::error::Error;
use team_platform::Platform;

use crate::{Streams, say, stdin_text};

pub fn append(
    platform: &dyn Platform,
    writer: &str,
    wait: Option<Duration>,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    let input = stdin_text(streams.stdin)?;
    let home = platform.team_home()?;
    let from = ledger::lifecycle_from_environment();
    let appended = ledger::append(platform, &home, writer, &input, wait, from.as_deref())?;
    for warning in &appended.warnings {
        say(streams.stderr, warning)?;
    }
    say(
        streams.stdout,
        &format!(
            "{} {} {} {}",
            appended.push, appended.inbox, appended.task, appended.kind
        ),
    )
}
