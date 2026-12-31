use std::sync::Arc;
use std::time::Duration;

use harness_claude_code::verbs::{ClaudeCode, Places};
use serde::{Serialize, Serializer};
use serde_json::Value;
use team_clock::SystemClock;
use team_core::sessions;
use team_harness::harness::{Harness, LaunchSpec};
use team_harness::listing::{Activity, SessionListing};
use team_model::error::{Error, HarnessReason, PlatformReason, Reason};
use teamd::api::Observe;

use crate::{Adapter, Streams, json_line, no_adapter, output_failed, own_uid, say, stdin_text};

const VERB_LIMIT: Duration = Duration::from_secs(60);

struct Found(Vec<(String, Activity)>);

impl Found {
    fn note(&mut self, session_id: String, activity: Activity) {
        match self.0.iter_mut().find(|(known, _)| *known == session_id) {
            Some((_, known)) => *known = activity,
            None => self.0.push((session_id, activity)),
        }
    }
}

impl Serialize for Found {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.collect_map(
            self.0
                .iter()
                .map(|(session_id, activity)| (session_id, activity)),
        )
    }
}

pub(crate) fn observe_harness() -> Observe {
    Arc::new(|| sessions::observe(&adapter(std::env::consts::OS)?, &SystemClock))
}

pub(crate) fn boxed_adapter() -> Result<Box<dyn Harness>, Error> {
    Ok(Box::new(adapter(std::env::consts::OS)?))
}

pub(crate) fn adapter(os: &str) -> Result<ClaudeCode, Error> {
    match Adapter::for_os(os)? {
        #[cfg(target_os = "linux")]
        Adapter::Linux => {
            let platform = team_platform_linux::LinuxPlatform::from_process()?;
            let places = Places::of(platform.environment(), own_uid());
            Ok(ClaudeCode::new(Box::new(platform), places))
        }
        #[cfg(target_os = "macos")]
        Adapter::Macos => {
            let platform = team_platform_macos::MacPlatform::from_process()?;
            let places = Places::of(platform.environment(), own_uid());
            Ok(ClaudeCode::new(Box::new(platform), places))
        }
        #[cfg(not(target_os = "linux"))]
        Adapter::Linux => Err(no_adapter(os)),
        #[cfg(not(target_os = "macos"))]
        Adapter::Macos => Err(no_adapter(os)),
    }
}

fn session_list(text: &str) -> Result<Vec<Value>, Error> {
    let value: Value = serde_json::from_str(text).map_err(|error| {
        Error::from(HarnessReason::SessionListFromStdinNotJson(
            error.to_string(),
        ))
    })?;
    match value {
        Value::Array(sessions) => Ok(sessions),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) | Value::Object(_) => {
            Err(Error::from(HarnessReason::SessionListFromStdinNotArray))
        }
    }
}

pub fn launch(os: &str, limit: Duration, streams: &mut Streams<'_>) -> Result<(), Error> {
    let harness = adapter(os)?;
    let spec: LaunchSpec = serde_json::from_str(&stdin_text(streams.stdin)?).map_err(|error| {
        Error::from(HarnessReason::LaunchFromStdinUnreadable(error.to_string()))
    })?;
    let launched = harness.launch(&spec, limit).map_err(|error| {
        if let Reason::Platform(PlatformReason::CommandTimedOut { .. }) = error.reason {
            Error::from(HarnessReason::LaunchUnanswered {
                name: spec.name.clone(),
                limit,
            })
        } else {
            error
        }
    })?;
    say(streams.stdout, &json_line(&launched))
}

pub fn activity(os: &str, parse_after: Duration, streams: &mut Streams<'_>) -> Result<(), Error> {
    let harness = adapter(os)?;
    let sessions = session_list(&stdin_text(streams.stdin)?)?;
    let mut found = Found(Vec::new());
    for session in sessions.iter().filter_map(SessionListing::from_value) {
        if let Some(activity) = harness.read_transcript(&session, parse_after, VERB_LIMIT)?
            && let Some(session_id) = session.session_id
        {
            found.note(session_id, activity);
        }
    }
    say(streams.stdout, &json_line(&found))
}

pub fn list(os: &str, all: bool, streams: &mut Streams<'_>) -> Result<(), Error> {
    let sessions = adapter(os)?.list(all, VERB_LIMIT)?;
    say(streams.stdout, &json_line(&sessions))
}

pub fn logs(os: &str, id: &str, streams: &mut Streams<'_>) -> Result<(), Error> {
    let text = adapter(os)?.logs(id, VERB_LIMIT)?;
    write!(streams.stdout, "{text}").map_err(|error| output_failed(&error))
}
