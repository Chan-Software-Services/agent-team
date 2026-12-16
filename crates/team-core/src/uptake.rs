use std::collections::BTreeMap;
use std::path::Path;
use std::time::Duration;

use serde_json::Value;
use team_harness::harness::{Harness, SessionCalls, ToolCall};
use team_model::chain;
use team_model::codegraph::{Channel, query_call, tree_searches};
use team_model::error::{ClockReason, Error};
use team_model::event::EventKind;
use team_model::ids::{TaskId, Ts};
use team_model::role::Role;
use team_model::upcast;
use team_platform::Platform;

use crate::ledger::{ledger_path, read_ledger};

pub const ROLES: &[Role] = &[Role::Planner, Role::Builder, Role::Reviewer];
pub const TOOL: &str = "codegraph";
pub const LOOK_BACK: usize = 3;
const READ_LIMIT: Duration = Duration::from_secs(60);

const BASH: &str = "Bash";
const READ: &str = "Read";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Launch {
    pub ts: Ts,
    pub task: TaskId,
    pub role: Role,
    pub session: String,
    pub project: Option<String>,
    pub toolkits: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Query {
    pub project: Option<String>,
    pub since: Option<Ts>,
    pub until: Option<Ts>,
    pub split: Option<Ts>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Period {
    Before,
    After,
    All,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Arm {
    Without,
    Codegraph,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Spread {
    pub median: u64,
    pub min: u64,
    pub max: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    pub role: String,
    pub period: Period,
    pub arm: Arm,
    pub sessions: u64,
    pub read: u64,
    pub missing: u64,
    pub using: u64,
    pub calls: u64,
    pub mcp: u64,
    pub cli: u64,
    pub first: Option<Spread>,
    pub after_search: u64,
    pub searches: u64,
    pub reads: u64,
    pub end_context: Option<u64>,
    pub subagent_calls: u64,
}

impl Group {
    #[must_use]
    pub fn share(&self) -> Option<String> {
        percent(self.using, self.read)
    }

    #[must_use]
    pub fn calls_per_session(&self) -> Option<String> {
        per(self.calls, self.read)
    }

    #[must_use]
    pub fn calls_per_using(&self) -> Option<String> {
        per(self.calls, self.using)
    }

    #[must_use]
    pub fn searches_per_session(&self) -> Option<String> {
        per(self.searches, self.read)
    }

    #[must_use]
    pub fn reads_per_session(&self) -> Option<String> {
        per(self.reads, self.read)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StopRule {
    pub read: u64,
    pub using: u64,
    pub split: bool,
}

impl StopRule {
    #[must_use]
    pub fn share(&self) -> Option<String> {
        percent(self.using, self.read)
    }

    #[must_use]
    pub fn under_a_third(&self) -> bool {
        self.using * 3 < self.read
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Uptake {
    pub groups: Vec<Group>,
    pub stop_rule: StopRule,
}

#[must_use]
pub fn percent(part: u64, whole: u64) -> Option<String> {
    scaled(part, whole, 1000).map(|tenths| format!("{}.{}", tenths / 10, tenths % 10))
}

#[must_use]
pub fn per(part: u64, whole: u64) -> Option<String> {
    scaled(part, whole, 100)
        .map(|hundredths| format!("{}.{:02}", hundredths / 100, hundredths % 100))
}

fn scaled(part: u64, whole: u64, scale: u64) -> Option<u64> {
    (whole > 0).then(|| (part * scale + whole / 2) / whole)
}

#[must_use]
pub fn launches(ledger: &[u8]) -> Vec<Launch> {
    chain::lines(ledger)
        .enumerate()
        .filter_map(|(index, line)| {
            let value = serde_json::from_slice::<Value>(line).ok()?;
            let event = upcast::upcast(index + 1, &value).ok()?;
            let EventKind::Launch(launch) = event.kind else {
                return None;
            };
            ROLES.contains(&launch.role).then(|| Launch {
                ts: event.ts,
                task: event.task,
                role: launch.role,
                session: launch.session,
                project: launch.project,
                toolkits: launch
                    .toolkits
                    .iter()
                    .filter_map(Value::as_str)
                    .map(str::to_owned)
                    .collect(),
            })
        })
        .collect()
}

struct Read {
    calls: u64,
    mcp: u64,
    cli: u64,
    first: Option<u64>,
    after_search: u64,
    searches: u64,
    reads: u64,
    end_context: Option<u64>,
    subagent_calls: u64,
}

impl Read {
    fn of(session: &SessionCalls) -> Read {
        let main: Vec<&ToolCall> = session.calls.iter().filter(|call| !call.subagent).collect();
        let searched: Vec<bool> = main.iter().map(|call| is_search(call)).collect();
        let mut read = Read {
            calls: 0,
            mcp: 0,
            cli: 0,
            first: None,
            after_search: 0,
            searches: searched.iter().filter(|searched| **searched).count() as u64,
            reads: main.iter().filter(|call| call.tool == READ).count() as u64,
            end_context: session.end_context,
            subagent_calls: session
                .calls
                .iter()
                .filter(|call| call.subagent && channel(call).is_some())
                .count() as u64,
        };
        for (index, call) in main.iter().enumerate() {
            let Some(channel) = channel(call) else {
                continue;
            };
            read.calls += 1;
            match channel {
                Channel::Mcp => read.mcp += 1,
                Channel::Cli => read.cli += 1,
            }
            read.first.get_or_insert(index as u64 + 1);
            if searched
                .iter()
                .take(index)
                .skip(index.saturating_sub(LOOK_BACK))
                .any(|searched| *searched)
            {
                read.after_search += 1;
            }
        }
        read
    }
}

fn channel(call: &ToolCall) -> Option<Channel> {
    query_call(&call.tool, call.command.as_deref().unwrap_or_default())
}

fn is_search(call: &ToolCall) -> bool {
    call.tool == BASH
        && call
            .command
            .as_deref()
            .is_some_and(|command| !tree_searches(command).is_empty())
}

fn median(mut values: Vec<u64>) -> Option<u64> {
    values.sort_unstable();
    let (lower, upper) = values.split_at_checked(values.len() / 2)?;
    let upper = *upper.first()?;
    if values.len() % 2 == 1 {
        Some(upper)
    } else {
        lower.last().map(|lower| lower.midpoint(upper))
    }
}

fn spread(values: Vec<u64>) -> Option<Spread> {
    Some(Spread {
        min: *values.iter().min()?,
        max: *values.iter().max()?,
        median: median(values)?,
    })
}

fn check(query: &Query, until: &Ts) -> Result<(), Error> {
    let Some(split) = &query.split else {
        return Ok(());
    };
    let after_since = query.since.as_ref().is_none_or(|since| since < split);
    if after_since && split < until {
        return Ok(());
    }
    Err(Error::from(ClockReason::SplitOutsideWindow {
        split: split.as_str().to_owned(),
        since: query.since.as_ref().map(|since| since.as_str().to_owned()),
        until: until.as_str().to_owned(),
    }))
}

fn counts(launch: &Launch, query: &Query, until: &Ts) -> bool {
    query.since.as_ref().is_none_or(|since| *since <= launch.ts)
        && launch.ts < *until
        && query
            .project
            .as_ref()
            .is_none_or(|project| launch.project.as_ref() == Some(project))
}

fn period(launch: &Launch, split: Option<&Ts>) -> Period {
    match split {
        None => Period::All,
        Some(split) if launch.ts < *split => Period::Before,
        Some(_) => Period::After,
    }
}

fn arm(launch: &Launch) -> Arm {
    if launch.toolkits.iter().any(|toolkit| toolkit == TOOL) {
        Arm::Codegraph
    } else {
        Arm::Without
    }
}

fn group(role: &str, period: Period, arm: Arm, sessions: &[Option<Read>]) -> Group {
    let read: Vec<&Read> = sessions.iter().flatten().collect();
    let sum = |measure: fn(&Read) -> u64| read.iter().map(|read| measure(read)).sum();
    Group {
        role: role.to_owned(),
        period,
        arm,
        sessions: sessions.len() as u64,
        read: read.len() as u64,
        missing: (sessions.len() - read.len()) as u64,
        using: read.iter().filter(|read| read.calls > 0).count() as u64,
        calls: sum(|read| read.calls),
        mcp: sum(|read| read.mcp),
        cli: sum(|read| read.cli),
        first: spread(read.iter().filter_map(|read| read.first).collect()),
        after_search: sum(|read| read.after_search),
        searches: sum(|read| read.searches),
        reads: sum(|read| read.reads),
        end_context: median(read.iter().filter_map(|read| read.end_context).collect()),
        subagent_calls: sum(|read| read.subagent_calls),
    }
}

pub fn count(
    launches: &[Launch],
    query: &Query,
    now: &Ts,
    harness: &dyn Harness,
) -> Result<Uptake, Error> {
    let until = query.until.as_ref().unwrap_or(now);
    check(query, until)?;
    let split = query.split.as_ref();
    let mut keyed: BTreeMap<(usize, Role, Period, Arm), Vec<Option<Read>>> = BTreeMap::new();
    for launch in launches
        .iter()
        .filter(|launch| counts(launch, query, until))
    {
        let Some(order) = ROLES.iter().position(|role| *role == launch.role) else {
            continue;
        };
        let calls = harness
            .tool_calls(&launch.session, READ_LIMIT)
            .unwrap_or_else(|error| {
                tracing::warn!(
                    session = launch.session,
                    %error,
                    "its transcript is unread, so it counts as missing"
                );
                None
            });
        keyed
            .entry((order, launch.role, period(launch, split), arm(launch)))
            .or_default()
            .push(calls.as_ref().map(Read::of));
    }
    let groups: Vec<Group> = keyed
        .iter()
        .map(|((_, role, period, arm), sessions)| group(role.word(), *period, *arm, sessions))
        .collect();
    let counted = groups.iter().filter(|group| group.period != Period::Before);
    let stop_rule = StopRule {
        read: counted.clone().map(|group| group.read).sum(),
        using: counted.map(|group| group.using).sum(),
        split: split.is_some(),
    };
    Ok(Uptake { groups, stop_rule })
}

pub fn view(
    platform: &dyn Platform,
    home: &Path,
    query: &Query,
    now: &Ts,
    harness: &dyn Harness,
) -> Result<Uptake, Error> {
    let ledger = read_ledger(platform, &ledger_path(home))?;
    count(&launches(&ledger), query, now, harness)
}
