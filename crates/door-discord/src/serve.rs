use std::collections::{HashMap, VecDeque};
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use team_api::client::{Client, Next};
use team_api::wire::{DoorJob, DoorJobResult, StreamFrame, UnreadJob};
use tracing::level_filters::LevelFilter;
use tracing::{Level, info, warn};
use tracing_appender::rolling::{RollingFileAppender, Rotation};
use tracing_subscriber::filter::filter_fn;
use tracing_subscriber::layer::SubscriberExt;
use tracing_subscriber::util::SubscriberInitExt;
use tracing_subscriber::{Layer, fmt};

use crate::config::{self, Secret};
use crate::jobs::Door;

pub const LOG_DIRECTORY: &str = "door-discord";
pub const LOG_PREFIX: &str = "door-discord.log";
pub const LOGS_KEPT: usize = 7;
pub const RETRIES: [u64; 4] = [1, 2, 4, 8];
pub const RETRY_AFTER: u64 = 15;
pub const ANSWERED_KEPT: usize = 256;
pub const QUIET_CHECK: Duration = Duration::from_secs(30);

#[derive(Debug)]
pub struct Backoff {
    tries: usize,
    steps: Vec<Duration>,
}

impl Default for Backoff {
    fn default() -> Backoff {
        Backoff::of(&RETRIES.map(Duration::from_secs))
    }
}

impl Backoff {
    #[must_use]
    pub fn of(steps: &[Duration]) -> Backoff {
        Backoff {
            tries: 0,
            steps: steps.to_vec(),
        }
    }

    pub fn next_wait(&mut self) -> Duration {
        let wait = self
            .steps
            .get(self.tries)
            .copied()
            .unwrap_or(Duration::from_secs(RETRY_AFTER));
        self.tries = self.tries.saturating_add(1);
        wait
    }

    pub fn reset(&mut self) {
        self.tries = 0;
    }
}

#[derive(Debug, Default)]
pub struct Answered {
    order: VecDeque<String>,
    results: HashMap<String, DoorJobResult>,
}

impl Answered {
    #[must_use]
    pub fn get(&self, id: &str) -> Option<&DoorJobResult> {
        self.results.get(id)
    }

    pub fn keep(&mut self, id: &str, result: DoorJobResult) {
        if self.results.insert(id.to_owned(), result).is_none() {
            self.order.push_back(id.to_owned());
        }
        while self.order.len() > ANSWERED_KEPT {
            if let Some(oldest) = self.order.pop_front() {
                self.results.remove(&oldest);
            }
        }
    }
}

pub struct Stream {
    pub runtime_dir: PathBuf,
    pub team_home: PathBuf,
    pub token_file: PathBuf,
}

impl Stream {
    fn open(&self) -> Result<(Client, team_api::client::Events), String> {
        let token: Secret = config::door_token(&self.token_file)?;
        let client = Client::connect_as_door(&self.runtime_dir, &self.team_home, token.reveal())
            .map_err(|error| error.to_string())?;
        let events = client.events(None).map_err(|error| error.to_string())?;
        Ok((client, events))
    }
}

pub fn serve(door: &Door, stream: &Stream, idle_exit: Option<Duration>) {
    serve_with(door, stream, idle_exit, Backoff::default());
}

pub fn serve_with(door: &Door, stream: &Stream, idle_exit: Option<Duration>, mut backoff: Backoff) {
    let mut answered = Answered::default();
    let mut last_job = Instant::now();
    let idle_left =
        |last_job: Instant| idle_exit.map(|idle| idle.saturating_sub(last_job.elapsed()));
    info!(
        "door-discord serves teamd's stream for {}{}",
        stream.team_home.display(),
        idle_exit.map_or_else(String::new, |idle| format!(
            ", exiting after {} seconds with no job",
            idle.as_secs()
        ))
    );
    loop {
        if idle_left(last_job).is_some_and(|left| left.is_zero()) {
            info!("no job came for the idle time, so door-discord exits");
            return;
        }
        match stream.open() {
            Ok((client, mut events)) => {
                info!("connected to teamd's stream");
                backoff.reset();
                loop {
                    let wait =
                        idle_left(last_job).map_or(QUIET_CHECK, |left| left.min(QUIET_CHECK));
                    match client.next_within(&mut events, wait.max(Duration::from_millis(10))) {
                        Ok(Next::Frame(StreamFrame::Job { data })) => {
                            last_job = Instant::now();
                            take(door, &client, &mut answered, &data);
                        }
                        Ok(Next::UnreadJob(unread)) => {
                            last_job = Instant::now();
                            take_unread(door, &client, &unread);
                        }
                        Ok(Next::Frame(StreamFrame::Ledger { .. })) => {}
                        Ok(Next::Quiet) => {
                            if idle_left(last_job).is_some_and(|left| left.is_zero()) {
                                info!("no job came for the idle time, so door-discord exits");
                                return;
                            }
                        }
                        Ok(Next::Ended) => {
                            warn!("teamd ended the stream");
                            break;
                        }
                        Err(error) => {
                            warn!("the stream broke: {error}");
                            break;
                        }
                    }
                }
            }
            Err(reason) => warn!("cannot connect to teamd's stream: {reason}"),
        }
        let pause = backoff.next_wait();
        let pause = idle_left(last_job).map_or(pause, |left| pause.min(left));
        info!(
            "trying the stream again in {} s",
            pause.as_secs_f64().ceil()
        );
        std::thread::sleep(pause);
    }
}

fn take(door: &Door, client: &Client, answered: &mut Answered, job: &DoorJob) {
    let result = if let Some(result) = answered.get(&job.id) {
        info!(
            "job {} ({}) came again: sending its answer again",
            job.id,
            job.kind().name()
        );
        result.clone()
    } else {
        let result = door.answer(job);
        info!(
            "job {} ({}): {}",
            job.id,
            job.kind().name(),
            summary(&result)
        );
        answered.keep(&job.id, result.clone());
        result
    };
    send(client, &job.id, &result);
}

fn take_unread(door: &Door, client: &Client, unread: &UnreadJob) {
    warn!("job {} does not read: {}", unread.id, unread.reason);
    send(client, &unread.id, &door.answer_unread(unread));
}

fn send(client: &Client, id: &str, result: &DoorJobResult) {
    match client.door_result(id, result) {
        Ok(_) => {}
        Err(error) => warn!("teamd refused job {id}'s answer: {error}"),
    }
}

fn summary(result: &DoorJobResult) -> String {
    match result.0.get("failure") {
        Some(failure) => format!(
            "failed, {}",
            failure
                .get("reason")
                .and_then(serde_json::Value::as_str)
                .unwrap_or("with no reason")
        ),
        None => result
            .0
            .get("read")
            .and_then(serde_json::Value::as_str)
            .map_or_else(|| "done".to_owned(), |read| format!("read {read}")),
    }
}

pub fn log_to_files(state_dir: &Path) -> Result<(), String> {
    let directory = state_dir.join(LOG_DIRECTORY);
    fs::create_dir_all(&directory)
        .map_err(|cause| format!("cannot make {}: {cause}", directory.display()))?;
    let file = RollingFileAppender::builder()
        .rotation(Rotation::DAILY)
        .filename_prefix(LOG_PREFIX)
        .max_log_files(LOGS_KEPT)
        .build(&directory)
        .map_err(|cause| format!("cannot log to {}: {cause}", directory.display()))?;
    let to_file = fmt::layer()
        .with_ansi(false)
        .with_writer(file)
        .with_filter(LevelFilter::INFO);
    let to_stderr = fmt::layer()
        .with_ansi(false)
        .with_writer(io::stderr)
        .with_filter(filter_fn(|metadata| *metadata.level() <= Level::WARN));
    tracing_subscriber::registry()
        .with(to_file)
        .with(to_stderr)
        .try_init()
        .map_err(|cause| format!("the log did not start: {cause}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Map, Value};

    #[test]
    fn the_retries_wait_one_two_four_eight_then_fifteen_seconds_and_start_over_on_a_connect() {
        let mut backoff = Backoff::default();
        let waits: Vec<u64> = (0..7).map(|_| backoff.next_wait().as_secs()).collect();
        assert_eq!(waits, vec![1, 2, 4, 8, 15, 15, 15]);
        backoff.reset();
        assert_eq!(backoff.next_wait().as_secs(), 1);
    }

    #[test]
    fn the_answered_jobs_keep_the_newest_and_drop_the_oldest() {
        let mut answered = Answered::default();
        for number in 0..=ANSWERED_KEPT {
            let mut map = Map::new();
            map.insert("n".to_owned(), Value::from(number));
            answered.keep(&format!("job-{number}"), DoorJobResult(map));
        }
        assert!(answered.get("job-0").is_none());
        assert!(answered.get("job-1").is_some());
        assert!(answered.get(&format!("job-{ANSWERED_KEPT}")).is_some());
    }
}
