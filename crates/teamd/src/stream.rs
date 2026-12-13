use std::convert::Infallible;
use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::PathBuf;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll};
use std::time::Duration;

use hyper::body::{Body, Bytes, Frame};
use serde_json::Value;
use team_api::wire::{DoorJob, StreamFrame};
use team_core::ledger::ledger_path;
use team_model::authority::Principal;
use team_model::error::{Error, LedgerReason, TeamdReason};
use team_model::rename::wire_upcast;
use tokio::sync::{mpsc, watch};
use tokio::time::{Instant, MissedTickBehavior};

use crate::api::{Hold, Shared};
use crate::doors::Connected;

pub const KEEP_ALIVE: Duration = Duration::from_secs(15);

const KEEP_ALIVE_FRAME: &str = ": keep-alive\n\n";
const BUFFERED_FRAMES: usize = 64;

#[derive(Debug)]
pub struct EventBody {
    frames: mpsc::Receiver<Bytes>,
}

impl Body for EventBody {
    type Data = Bytes;
    type Error = Infallible;

    fn poll_frame(
        self: Pin<&mut Self>,
        context: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Bytes>, Infallible>>> {
        self.get_mut()
            .frames
            .poll_recv(context)
            .map(|frame| frame.map(|bytes| Ok(Frame::data(bytes))))
    }
}

pub fn after(query: Option<&str>) -> Result<Option<u64>, Error> {
    let mut after = None;
    for pair in query
        .unwrap_or("")
        .split('&')
        .filter(|pair| !pair.is_empty())
    {
        match pair.split_once('=') {
            Some(("after", value)) => {
                after = Some(value.parse::<u64>().map_err(|_| {
                    Error::from(TeamdReason::RequestUnreadable(format!(
                        "after={value} is not a ledger line's number"
                    )))
                })?);
            }
            Some(_) | None => {
                return Err(Error::from(TeamdReason::RequestUnreadable(format!(
                    "the event stream takes only after=<line>, not {pair}"
                ))));
            }
        }
    }
    Ok(after)
}

pub fn open(
    shared: &Arc<Shared>,
    principal: &Principal,
    after: Option<u64>,
    stopping: watch::Receiver<bool>,
) -> Result<EventBody, Error> {
    let lines = shared.snapshot.borrow().lines;
    let after = match after {
        Some(after) if after > lines => {
            return Err(Error::from(LedgerReason::EventsPastTheLedger {
                after,
                lines,
            }));
        }
        Some(after) => after,
        None => lines,
    };
    let door = match principal {
        Principal::Door { kind } => Some(shared.doors.connect(*kind)),
        Principal::DanielAtCommandLine
        | Principal::DanielThroughDoor
        | Principal::Engine
        | Principal::Session { .. } => None,
    };
    let (sender, frames) = mpsc::channel(BUFFERED_FRAMES);
    let producer = Producer {
        _hold: Hold::of(shared),
        door: door.map(|connected| Leaving {
            shared: Arc::clone(shared),
            connected,
        }),
        cursor: Cursor::new(ledger_path(&shared.identity.team_home), after),
        sender,
        snapshot: shared.snapshot.clone(),
        stopping,
        keep_alive: shared.keep_alive,
    };
    tokio::spawn(producer.run());
    Ok(EventBody { frames })
}

struct Leaving {
    shared: Arc<Shared>,
    connected: Connected,
}

impl Drop for Leaving {
    fn drop(&mut self) {
        self.shared
            .doors
            .disconnect(self.connected.door, self.connected.connection);
    }
}

struct Producer {
    _hold: Hold,
    door: Option<Leaving>,
    cursor: Cursor,
    sender: mpsc::Sender<Bytes>,
    snapshot: watch::Receiver<Arc<crate::api::Snapshot>>,
    stopping: watch::Receiver<bool>,
    keep_alive: Duration,
}

impl Producer {
    async fn run(mut self) {
        self.snapshot.mark_unchanged();
        let mut ticks = tokio::time::interval_at(Instant::now() + self.keep_alive, self.keep_alive);
        ticks.set_missed_tick_behavior(MissedTickBehavior::Delay);
        loop {
            if !self.send_lines().await {
                return;
            }
            let frame = tokio::select! {
                () = self.sender.closed() => return,
                changed = self.snapshot.changed() => match changed {
                    Ok(()) => continue,
                    Err(_) => return,
                },
                Some(job) = next_job(self.door.as_mut()) => match job_frame(job) {
                    Some(frame) => frame,
                    None => continue,
                },
                _ = ticks.tick() => Bytes::from_static(KEEP_ALIVE_FRAME.as_bytes()),
                _ = self.stopping.wait_for(|stop| *stop) => return,
            };
            if self.sender.send(frame).await.is_err() {
                return;
            }
        }
    }

    async fn send_lines(&mut self) -> bool {
        let mut cursor = self.cursor.clone();
        let read = tokio::task::spawn_blocking(move || {
            let frames = cursor.read();
            (cursor, frames)
        })
        .await;
        let (cursor, frames) = match read {
            Ok(read) => read,
            Err(error) => {
                tracing::warn!("the event stream could not read the ledger: {error}");
                return true;
            }
        };
        self.cursor = cursor;
        match frames {
            Ok(frames) => {
                for frame in frames {
                    if self.sender.send(frame).await.is_err() {
                        return false;
                    }
                }
            }
            Err(error) => {
                tracing::warn!(
                    "the event stream could not read {}: {error}",
                    self.cursor.path.display()
                );
            }
        }
        true
    }
}

async fn next_job(door: Option<&mut Leaving>) -> Option<DoorJob> {
    match door {
        Some(leaving) => leaving.connected.jobs.recv().await,
        None => std::future::pending().await,
    }
}

fn job_frame(job: DoorJob) -> Option<Bytes> {
    let id = job.id.clone();
    match (StreamFrame::Job { data: job }).to_sse() {
        Ok(frame) => Some(Bytes::from(frame)),
        Err(error) => {
            tracing::error!(
                "door job {id} could not be written to its stream, so none is sent: {error}"
            );
            None
        }
    }
}

#[derive(Debug, Clone)]
struct Cursor {
    path: PathBuf,
    offset: u64,
    line: u64,
    after: u64,
}

impl Cursor {
    fn new(path: PathBuf, after: u64) -> Cursor {
        Cursor {
            path,
            offset: 0,
            line: 0,
            after,
        }
    }

    fn read(&mut self) -> io::Result<Vec<Bytes>> {
        let mut file = match File::open(&self.path) {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => return Err(error),
        };
        file.seek(SeekFrom::Start(self.offset))?;
        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes)?;
        let mut frames = Vec::new();
        let mut start = 0;
        while let Some(end) = bytes
            .get(start..)
            .and_then(|rest| rest.iter().position(|byte| *byte == b'\n'))
        {
            let line = bytes.get(start..start + end).unwrap_or_default();
            self.line += 1;
            self.offset += end as u64 + 1;
            start += end + 1;
            if self.line <= self.after {
                continue;
            }
            if let Ok(value) = serde_json::from_slice::<Value>(line) {
                frames.push(Bytes::from(StreamFrame::ledger_sse(
                    self.line,
                    &wire_upcast(&value),
                )));
            }
        }
        Ok(frames)
    }
}
