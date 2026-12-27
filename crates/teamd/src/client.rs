use std::thread;
use std::time::{Duration, Instant};

use serde_json::Value;
use team_api::client::{Client, ClientError};
use team_api::wire::{AppendAnswer, AppendRequest};
use team_core::ledger;
use team_model::error::{Error, Reason, TeamdReason};
use team_platform::Platform;

use crate::{Streams, say, stdin_text};

const SERVICE_WAIT: Duration = Duration::from_secs(30);
const RETRY_EVERY: Duration = Duration::from_millis(100);

pub fn append(
    platform: &dyn Platform,
    writer: &str,
    wait: Option<Duration>,
    streams: &mut Streams<'_>,
) -> Result<(), ClientError> {
    let input = stdin_text(streams.stdin)?;
    let event = Value::Object(ledger::one_object(&input)?);
    let home = platform.team_home()?;
    let request = AppendRequest {
        writer: writer.to_owned(),
        event,
        wait_seconds: wait.map(|wait| wait.as_secs()),
        key: None,
    };
    let answer = through_service(platform, &home, &request, wait.unwrap_or(SERVICE_WAIT))?;
    for warning in &answer.warnings {
        say(streams.stderr, warning)?;
    }
    Ok(say(
        streams.stdout,
        &format!("{} {} {}", answer.push, answer.task, answer.kind),
    )?)
}

fn through_service(
    platform: &dyn Platform,
    home: &std::path::Path,
    request: &AppendRequest,
    service_wait: Duration,
) -> Result<AppendAnswer, ClientError> {
    let started = Instant::now();
    loop {
        let answered = Client::connect(&platform.runtime_dir(), home)
            .and_then(|client| client.append(request));
        match answered {
            Err(error)
                if matches!(
                    error.as_local(),
                    Some(Error {
                        reason: Reason::Teamd(TeamdReason::TeamdNotRunning(_)),
                        ..
                    })
                ) && started.elapsed() + RETRY_EVERY <= service_wait =>
            {
                thread::sleep(RETRY_EVERY);
            }
            answered => return answered,
        }
    }
}
