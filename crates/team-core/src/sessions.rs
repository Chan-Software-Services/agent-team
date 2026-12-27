use std::time::{Duration, Instant};

use team_clock::Clock;
use team_harness::harness::Harness;
use team_harness::listing::{Activity, RunningCall, SessionListing, StallLimit};
use team_model::error::Error;
use team_model::session::{SessionActivity, SessionLife, SessionRef, TaskSession};

pub const DEFAULT: u64 = 3000;
pub const GATE: u64 = 10_800;
pub const CI_WAIT: u64 = 6600;
pub const CI_RUN: u64 = 12_300;
pub const INTERVIEW: Option<u64> = None;

pub const POLL_EVERY: Duration = Duration::from_secs(10);
const OBSERVE_LIMIT: Duration = Duration::from_secs(20);

pub const COORDINATOR: &str = "coordinator";
pub const ASSISTANT: &str = "assistant";

const WORKING: &str = "working";
const BLOCKED: &str = "blocked";
const BUSY: &str = "busy";

#[must_use]
pub fn call_limit(limit: Option<StallLimit>) -> Option<u64> {
    match limit {
        None => Some(DEFAULT),
        Some(StallLimit::Gate) => Some(GATE),
        Some(StallLimit::CiWait) => Some(CI_WAIT),
        Some(StallLimit::CiRun) => Some(CI_RUN),
        Some(StallLimit::Interview) => INTERVIEW,
    }
}

#[must_use]
pub fn stall_limit(running: Option<&[RunningCall]>) -> Option<u64> {
    match running {
        None | Some([]) => Some(DEFAULT),
        Some(calls) => calls
            .iter()
            .map(|call| call_limit(call.limit))
            .try_fold(0, |longest, limit| limit.map(|limit| longest.max(limit))),
    }
}

fn running(transcript: Option<&Activity>) -> Option<&[RunningCall]> {
    transcript
        .and_then(|transcript| transcript.running.as_deref())
        .filter(|calls| !calls.is_empty())
}

#[must_use]
pub fn activity(
    listing: Option<&SessionListing>,
    transcript: Option<&Activity>,
) -> SessionActivity {
    let Some(listing) = listing.filter(|listing| listing.is_live()) else {
        return SessionActivity::Gone;
    };
    if listing.state.as_deref() == Some(BLOCKED) {
        return SessionActivity::WaitingOnPermission;
    }
    let calls = running(transcript);
    let busy = listing.state.as_deref() == Some(WORKING)
        || listing.status.as_deref() == Some(BUSY)
        || calls.is_some();
    if !busy {
        return SessionActivity::Idle;
    }
    let stalled = transcript
        .is_some_and(|transcript| stall_limit(calls).is_some_and(|limit| transcript.quiet > limit));
    if stalled {
        SessionActivity::Stalled
    } else {
        SessionActivity::Busy
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Listed {
    pub listing: SessionListing,
    pub transcript: Option<Activity>,
}

impl Listed {
    fn is_session(&self, session: &str) -> bool {
        listing_is(&self.listing, session)
    }

    fn is_named(&self, name: &str) -> bool {
        self.listing.name.as_deref() == Some(name)
    }
}

#[must_use]
pub fn listing_is(listing: &SessionListing, session: &str) -> bool {
    let session = SessionRef::new(session);
    !session.as_str().is_empty()
        && (listing.id.as_deref() == Some(session.as_str())
            || listing
                .session_id
                .as_deref()
                .is_some_and(|long| session.names(long)))
}

pub fn observe(harness: &dyn Harness, clock: &dyn Clock) -> Result<Vec<Listed>, Error> {
    let started = clock.monotonic();
    let listings = harness.list(false, OBSERVE_LIMIT)?;
    let left =
        || OBSERVE_LIMIT.saturating_sub(clock.monotonic().saturating_duration_since(started));
    Ok(listings
        .into_iter()
        .map(|listing| {
            let transcript = harness
                .read_transcript(&listing, Duration::ZERO, left())
                .unwrap_or_else(|error| {
                    tracing::warn!(session = listing.named(), %error, "its transcript is unread");
                    None
                });
            Listed {
                listing,
                transcript,
            }
        })
        .collect())
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Read {
    started: Instant,
    ended: Instant,
    listed: Result<Vec<Listed>, Error>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Need {
    Recent,
    Fresh,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Poll {
    last: Option<Read>,
}

impl Default for Poll {
    fn default() -> Poll {
        Poll::new()
    }
}

impl Poll {
    #[must_use]
    pub fn new() -> Poll {
        Poll { last: None }
    }

    pub fn store(&mut self, started: Instant, ended: Instant, listed: Result<Vec<Listed>, Error>) {
        self.last = Some(Read {
            started,
            ended,
            listed,
        });
    }

    #[must_use]
    pub fn serving(&self, asked: Instant, need: Need) -> Option<&Result<Vec<Listed>, Error>> {
        self.last
            .as_ref()
            .filter(|read| match need {
                Need::Recent => asked.saturating_duration_since(read.ended) < POLL_EVERY,
                Need::Fresh => read.started >= asked,
            })
            .map(|read| &read.listed)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionView {
    pub task: String,
    pub name: String,
    pub session: String,
    pub role: String,
    pub ticket: Option<String>,
    pub worktree: String,
    pub life: SessionLife,
    pub activity: SessionActivity,
    pub quiet: Option<u64>,
    pub running: Option<Vec<RunningCall>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NamedView {
    pub name: String,
    pub session: Option<String>,
    pub activity: SessionActivity,
    pub quiet: Option<u64>,
    pub running: Option<Vec<RunningCall>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct View {
    pub sessions: Vec<SessionView>,
    pub coordinator: NamedView,
    pub assistant: NamedView,
}

struct Seen {
    activity: SessionActivity,
    quiet: Option<u64>,
    running: Option<Vec<RunningCall>>,
}

fn seen(listed: Option<&Listed>) -> Seen {
    let transcript = listed.and_then(|listed| listed.transcript.as_ref());
    Seen {
        activity: activity(listed.map(|listed| &listed.listing), transcript),
        quiet: transcript.map(|transcript| transcript.quiet),
        running: running(transcript).map(<[RunningCall]>::to_vec),
    }
}

fn live(listed: &[Listed], found: impl Fn(&Listed) -> bool) -> Option<&Listed> {
    listed
        .iter()
        .filter(|listed| listed.listing.is_live())
        .find(|listed| found(listed))
}

fn named(name: &str, listed: &[Listed]) -> NamedView {
    let found = live(listed, |listed| listed.is_named(name));
    let Seen {
        activity,
        quiet,
        running,
    } = seen(found);
    NamedView {
        name: name.to_owned(),
        session: found.and_then(|listed| listed.listing.id.clone()),
        activity,
        quiet,
        running,
    }
}

#[must_use]
pub fn view<'session>(
    standing: impl IntoIterator<Item = &'session TaskSession>,
    listed: &[Listed],
) -> View {
    let sessions = standing
        .into_iter()
        .map(|session| {
            let Seen {
                activity,
                quiet,
                running,
            } = seen(live(listed, |listed| listed.is_session(&session.session)));
            SessionView {
                task: session.task.to_string(),
                name: session.name(),
                session: session.session.clone(),
                role: session.role.word().to_owned(),
                ticket: session.ticket.clone(),
                worktree: session.worktree.clone(),
                life: session.life,
                activity,
                quiet,
                running,
            }
        })
        .collect();
    View {
        sessions,
        coordinator: named(COORDINATOR, listed),
        assistant: named(ASSISTANT, listed),
    }
}
