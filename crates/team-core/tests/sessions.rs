#![cfg(test)]

use std::cell::RefCell;
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use team_core::sessions::{
    self, ASSISTANT, COORDINATOR, Listed, NamedView, POLL_EVERY, Poll, SessionView, View,
};
use team_harness::fake::{FakeHarness, ScriptedCall, ScriptedTranscript};
use team_harness::harness::{Harness, HarnessCapabilities, LaunchSpec, Launched, SessionCalls};
use team_harness::listing::{Activity, RunningCall, SessionListing, StallLimit};
use team_model::error::{Error, Reason};
use team_model::event::{Event, EventKind};
use team_model::ids::{TaskId, Ts};
use team_model::session::{SessionActivity, SessionLife, Sessions};

const HOUR: Duration = Duration::from_secs(3600);

fn event(task: &str, kind: &str, fields: &Value) -> Event {
    Event {
        ts: Ts::new("2026-12-04T10:00:00Z").expect("a ts"),
        task: TaskId::new(task).expect("a task id"),
        kind: EventKind::read(kind, fields).expect("the event's fields"),
    }
}

fn launch(task: &str, session: &str, role: &str, ticket: Option<&str>, brief: &str) -> Event {
    let mut fields = json!({
        "role": role,
        "session": session,
        "worktree": format!("/w/{session}"),
        "toolkits": [],
        "project": "agent-team",
        "brief": brief,
    });
    if let (Some(ticket), Some(object)) = (ticket, fields.as_object_mut()) {
        object.insert("ticket".to_owned(), json!(ticket));
    }
    event(task, "launch", &fields)
}

fn milliseconds(time: SystemTime) -> u64 {
    time.duration_since(UNIX_EPOCH).map_or(0, |since| {
        u64::try_from(since.as_millis()).unwrap_or(u64::MAX)
    })
}

fn listing(id: &str, name: &str, state: &str, status: &str) -> SessionListing {
    SessionListing {
        id: Some(id.to_owned()),
        name: Some(name.to_owned()),
        state: Some(state.to_owned()),
        session_id: Some(format!("{id}-0000-4000-8000-000000000000")),
        started_at: Some(milliseconds(SystemTime::now() - 3 * HOUR)),
        pid: Some(4242),
        cwd: Some(format!("/w/{id}")),
        kind: Some("bg".to_owned()),
        status: Some(status.to_owned()),
    }
}

fn call(tool: &str, command: Option<&str>, ago: Duration) -> ScriptedCall {
    ScriptedCall {
        id: format!("toolu_{tool}"),
        tool: tool.to_owned(),
        command: command.map(str::to_owned),
        at: SystemTime::now() - ago,
        since: "2026-12-04T09:00:00Z".to_owned(),
        ended: false,
        background: false,
        subagent: false,
    }
}

fn script(harness: &FakeHarness, id: &str, quiet: Duration, calls: Vec<ScriptedCall>) {
    harness.script_transcript(
        &format!("{id}-0000-4000-8000-000000000000"),
        ScriptedTranscript {
            written: SystemTime::now() - quiet,
            calls,
        },
    );
}

fn view_of(events: &[Event], harness: &FakeHarness) -> View {
    let sessions = Sessions::fold(events);
    let listed = sessions::observe(harness).expect("the fake's list");
    sessions::view(sessions.standing(), &listed)
}

fn row<'view>(view: &'view View, session: &str) -> &'view SessionView {
    view.sessions
        .iter()
        .find(|row| row.session == session)
        .expect("the session's row")
}

fn rows(view: &View) -> Vec<(&str, SessionLife, SessionActivity)> {
    view.sessions
        .iter()
        .map(|row| (row.session.as_str(), row.life, row.activity))
        .collect()
}

#[test]
fn a_later_launch_of_the_same_ticket_leaves_only_itself_in_the_view() {
    let harness = FakeHarness::with_sessions(vec![
        listing("aaaa1111", "T7-builder-01", "running", "busy"),
        listing("bbbb2222", "T7-builder-01", "running", "idle"),
    ]);
    harness.stop("aaaa1111", None).expect("a stop");
    let view = view_of(
        &[
            launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
            launch(
                "T7",
                "bbbb2222",
                "builder",
                Some("01"),
                "brief-resume-build-01",
            ),
        ],
        &harness,
    );
    assert_eq!(
        rows(&view),
        [("bbbb2222", SessionLife::Resumed, SessionActivity::Idle)]
    );
    assert_eq!(
        row(&view, "bbbb2222"),
        &SessionView {
            task: "T7".to_owned(),
            name: "T7-builder-01".to_owned(),
            session: "bbbb2222".to_owned(),
            role: "builder".to_owned(),
            ticket: Some("01".to_owned()),
            worktree: "/w/bbbb2222".to_owned(),
            life: SessionLife::Resumed,
            activity: SessionActivity::Idle,
            quiet: None,
            running: None,
        }
    );
}

#[test]
fn a_stowed_task_s_sessions_stay_with_their_listing_gone_and_a_closed_one_leaves() {
    let harness =
        FakeHarness::with_sessions(vec![listing("dddd4444", "T8-reviewer", "running", "busy")]);
    let view = view_of(
        &[
            launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
            launch("T7", "cccc3333", "planner", None, "brief-plan"),
            event(
                "T7",
                "stowed",
                &json!({"machine": "m", "worktrees": [], "roles": []}),
            ),
            launch("T8", "dddd4444", "reviewer", None, "brief-review"),
            launch("T9", "eeee5555", "builder", None, "brief-build"),
            event("T9", "closed", &json!({})),
        ],
        &harness,
    );
    assert_eq!(
        rows(&view),
        [
            ("aaaa1111", SessionLife::Stowed, SessionActivity::Gone),
            ("cccc3333", SessionLife::Stowed, SessionActivity::Gone),
            ("dddd4444", SessionLife::Launched, SessionActivity::Busy),
        ]
    );
}

#[test]
fn a_session_gone_from_the_list_is_gone_and_one_listed_by_its_long_id_is_found() {
    let harness = FakeHarness::with_sessions(vec![
        listing("aaaa1111", "T7-builder-01", "running", "busy"),
        listing("bbbb2222", "T7-builder-02", "running", "busy"),
    ]);
    harness.stop("aaaa1111", None).expect("a stop");
    harness.remove("bbbb2222", None).expect("a removal");
    let mut long = listing("cccc3333", "T7-reviewer", "running", "idle");
    long.id = Some("ffffffff".to_owned());
    let harness_with_long = FakeHarness::with_sessions(vec![long]);
    let events = [
        launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
        launch("T7", "bbbb2222", "builder", Some("02"), "brief-build-02"),
        launch("T7", "cccc3333", "reviewer", None, "brief-review"),
    ];
    assert_eq!(
        rows(&view_of(&events, &harness)),
        [
            ("aaaa1111", SessionLife::Launched, SessionActivity::Gone),
            ("bbbb2222", SessionLife::Launched, SessionActivity::Gone),
            ("cccc3333", SessionLife::Launched, SessionActivity::Gone),
        ]
    );
    assert_eq!(
        rows(&view_of(&events, &harness_with_long))[2],
        ("cccc3333", SessionLife::Launched, SessionActivity::Idle)
    );
}

#[test]
fn a_busy_session_quiet_past_its_stall_limit_is_stalled_and_a_longer_call_s_limit_holds() {
    let harness = FakeHarness::with_sessions(vec![
        listing("aaaa1111", "T7-builder-01", "running", "busy"),
        listing("bbbb2222", "T7-builder-02", "running", "busy"),
        listing("cccc3333", "T7-builder-03", "running", "busy"),
        listing("dddd4444", "T7-builder-04", "running", "busy"),
        listing("eeee5555", "T7-builder-05", "running", "busy"),
        listing("ffff6666", "T7-builder-06", "running", "idle"),
    ]);
    let quiet = Duration::from_secs(4000);
    script(&harness, "aaaa1111", quiet, Vec::new());
    script(
        &harness,
        "bbbb2222",
        quiet,
        vec![call("Bash", Some("tests/run rust"), HOUR)],
    );
    script(
        &harness,
        "cccc3333",
        quiet,
        vec![call("Bash", Some("no-mistakes axi run"), HOUR)],
    );
    script(
        &harness,
        "dddd4444",
        Duration::from_secs(20_000),
        vec![call("Bash", Some("team-thread wait T7"), 2 * HOUR)],
    );
    script(&harness, "eeee5555", Duration::from_secs(60), Vec::new());
    script(&harness, "ffff6666", quiet, Vec::new());
    let events: Vec<Event> = ["01", "02", "03", "04", "05", "06"]
        .iter()
        .zip([
            "aaaa1111", "bbbb2222", "cccc3333", "dddd4444", "eeee5555", "ffff6666",
        ])
        .map(|(ticket, session)| launch("T7", session, "builder", Some(ticket), "brief-build"))
        .collect();
    let view = view_of(&events, &harness);
    assert_eq!(
        view.sessions
            .iter()
            .map(|row| row.activity)
            .collect::<Vec<_>>(),
        [
            SessionActivity::Stalled,
            SessionActivity::Stalled,
            SessionActivity::Busy,
            SessionActivity::Busy,
            SessionActivity::Busy,
            SessionActivity::Idle,
        ]
    );
    let stalled = row(&view, "bbbb2222");
    assert!(
        stalled
            .quiet
            .is_some_and(|quiet| (4000..4010).contains(&quiet))
    );
    let running = stalled.running.as_deref().expect("the running calls");
    assert_eq!(running.len(), 1);
    assert_eq!(running[0].command.as_deref(), Some("tests/run rust"));
    assert_eq!(running[0].limit, None);
    assert_eq!(
        row(&view, "cccc3333")
            .running
            .as_deref()
            .map(|calls| calls[0].limit),
        Some(Some(StallLimit::Gate))
    );
}

#[test]
fn a_blocked_session_waits_on_permission_and_a_running_call_makes_an_idle_listing_busy() {
    let harness = FakeHarness::with_sessions(vec![
        listing("aaaa1111", "T7-builder-01", "blocked", "busy"),
        listing("bbbb2222", "T7-builder-02", "running", "idle"),
        listing("cccc3333", "T7-builder-03", "working", "idle"),
    ]);
    script(
        &harness,
        "bbbb2222",
        Duration::from_secs(5),
        vec![call("Agent", None, Duration::from_secs(30))],
    );
    let view = view_of(
        &[
            launch("T7", "aaaa1111", "builder", Some("01"), "brief-build-01"),
            launch("T7", "bbbb2222", "builder", Some("02"), "brief-build-02"),
            launch("T7", "cccc3333", "builder", Some("03"), "brief-build-03"),
        ],
        &harness,
    );
    assert_eq!(
        view.sessions
            .iter()
            .map(|row| row.activity)
            .collect::<Vec<_>>(),
        [
            SessionActivity::WaitingOnPermission,
            SessionActivity::Busy,
            SessionActivity::Busy,
        ]
    );
}

#[test]
fn the_coordinator_and_the_assistant_are_listed_by_name_with_no_life() {
    let harness = FakeHarness::with_sessions(vec![
        listing("c0c0c0c0", COORDINATOR, "running", "idle"),
        listing("a0a0a0a0", "T0-assistant", "running", "busy"),
    ]);
    script(&harness, "c0c0c0c0", Duration::from_secs(90), Vec::new());
    let view = view_of(&[], &harness);
    assert_eq!(
        view.coordinator,
        NamedView {
            name: COORDINATOR.to_owned(),
            session: Some("c0c0c0c0".to_owned()),
            activity: SessionActivity::Idle,
            quiet: view.coordinator.quiet,
            running: None,
        }
    );
    assert!(
        view.coordinator
            .quiet
            .is_some_and(|quiet| (90..100).contains(&quiet))
    );
    assert_eq!(
        view.assistant,
        NamedView {
            name: ASSISTANT.to_owned(),
            session: None,
            activity: SessionActivity::Gone,
            quiet: None,
            running: None,
        }
    );
    assert!(view.sessions.is_empty());
    harness
        .launch(
            &team_harness::harness::LaunchSpec {
                name: Some(ASSISTANT.to_owned()),
                ..team_harness::harness::LaunchSpec::default()
            },
            None,
        )
        .expect("a launch");
    let view = view_of(&[], &harness);
    assert_eq!(view.assistant.session.as_deref(), Some("4d5e6f70"));
    assert_eq!(view.assistant.activity, SessionActivity::Busy);
}

struct ListOnly {
    limits: RefCell<Vec<Option<Duration>>>,
}

impl Harness for ListOnly {
    fn launch(&self, _: &LaunchSpec, _: Option<Duration>) -> Result<Launched, Error> {
        unreachable!("observe launches nothing")
    }

    fn list(&self, _: bool, limit: Option<Duration>) -> Result<Vec<SessionListing>, Error> {
        self.limits.borrow_mut().push(limit);
        Ok(Vec::new())
    }

    fn stop(&self, _: &str, _: Option<Duration>) -> Result<(), Error> {
        unreachable!("observe stops nothing")
    }

    fn remove(&self, _: &str, _: Option<Duration>) -> Result<(), Error> {
        unreachable!("observe removes nothing")
    }

    fn logs(&self, _: &str, _: Option<Duration>) -> Result<String, Error> {
        unreachable!("observe reads no logs")
    }

    fn send(&self, _: &str, _: &str, _: Option<Duration>) -> Result<(), Error> {
        unreachable!("observe sends nothing")
    }

    fn read_transcript(
        &self,
        _: &SessionListing,
        _: Duration,
        _: Option<Duration>,
    ) -> Result<Option<Activity>, Error> {
        unreachable!("an empty list has no transcript")
    }

    fn tool_calls(&self, _: &str, _: Option<Duration>) -> Result<Option<SessionCalls>, Error> {
        unreachable!("observe reads no calls")
    }

    fn capabilities(&self) -> HarnessCapabilities {
        unreachable!("observe asks no capabilities")
    }
}

#[test]
fn the_session_list_is_asked_for_with_a_30_second_limit() {
    let harness = ListOnly {
        limits: RefCell::new(Vec::new()),
    };
    sessions::observe(&harness).expect("an empty list");
    assert_eq!(harness.limits.into_inner(), [Some(Duration::from_secs(30))]);
}

#[test]
fn a_transcript_that_cannot_be_read_leaves_the_listing_s_activity() {
    let mut unstarted = listing("aaaa1111", "T7-builder-01", "running", "busy");
    unstarted.started_at = None;
    let harness = FakeHarness::with_sessions(vec![unstarted]);
    script(&harness, "aaaa1111", Duration::from_secs(9000), Vec::new());
    let listed = sessions::observe(&harness).expect("the fake's list");
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].transcript, None);
    let view = view_of(
        &[launch(
            "T7",
            "aaaa1111",
            "builder",
            Some("01"),
            "brief-build-01",
        )],
        &harness,
    );
    assert_eq!(rows(&view)[0].2, SessionActivity::Busy);
}

#[test]
fn the_activity_rule_for_each_listing() {
    let now = |status: &str, state: &str| listing("aaaa1111", "T7-builder", state, status);
    let quiet = |seconds: u64, running: Option<Vec<RunningCall>>| Activity {
        quiet: seconds,
        running,
    };
    let running = |limit: Option<StallLimit>| RunningCall {
        tool: "Bash".to_owned(),
        command: Some("x".to_owned()),
        limit,
        background: false,
        since: "2026-12-04T09:00:00Z".to_owned(),
        seconds: 10,
        subagent: false,
    };
    let stopped = now("idle", "stopped");
    let cases = [
        (None, None, SessionActivity::Gone),
        (Some(stopped), None, SessionActivity::Gone),
        (
            Some(now("busy", "blocked")),
            Some(quiet(9000, None)),
            SessionActivity::WaitingOnPermission,
        ),
        (Some(now("busy", "running")), None, SessionActivity::Busy),
        (
            Some(now("busy", "running")),
            Some(quiet(3000, None)),
            SessionActivity::Busy,
        ),
        (
            Some(now("busy", "running")),
            Some(quiet(3001, None)),
            SessionActivity::Stalled,
        ),
        (
            Some(now("idle", "running")),
            Some(quiet(9000, None)),
            SessionActivity::Idle,
        ),
        (
            Some(now("idle", "running")),
            Some(quiet(9000, Some(Vec::new()))),
            SessionActivity::Idle,
        ),
        (
            Some(now("idle", "running")),
            Some(quiet(9000, Some(vec![running(None)]))),
            SessionActivity::Stalled,
        ),
        (
            Some(now("busy", "running")),
            Some(quiet(9000, Some(vec![running(Some(StallLimit::Gate))]))),
            SessionActivity::Busy,
        ),
        (
            Some(now("busy", "running")),
            Some(quiet(10_801, Some(vec![running(Some(StallLimit::Gate))]))),
            SessionActivity::Stalled,
        ),
        (
            Some(now("busy", "running")),
            Some(quiet(
                99_999,
                Some(vec![
                    running(Some(StallLimit::Gate)),
                    running(Some(StallLimit::Interview)),
                ]),
            )),
            SessionActivity::Busy,
        ),
    ];
    for (listing, transcript, activity) in cases {
        assert_eq!(
            sessions::activity(listing.as_ref(), transcript.as_ref()),
            activity,
            "{listing:?} {transcript:?}"
        );
    }
}

#[test]
fn the_stall_limits_are_bin_lib_ledger_jq_s() {
    let lib = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib");
    let output = Command::new("jq")
        .arg("-n")
        .arg("-c")
        .arg("-L")
        .arg(&lib)
        .arg(r#"include "ledger"; stall_limits"#)
        .output()
        .expect("jq runs");
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let jq: Value = serde_json::from_slice(&output.stdout).expect("jq's JSON");
    let ported = json!({
        "default": sessions::DEFAULT,
        "gate": sessions::GATE,
        "ci_wait": sessions::CI_WAIT,
        "ci_run": sessions::CI_RUN,
        "interview": sessions::INTERVIEW,
    });
    assert_eq!(jq, ported);
    let limits = [
        (None, Some(sessions::DEFAULT)),
        (Some(StallLimit::Gate), Some(sessions::GATE)),
        (Some(StallLimit::CiWait), Some(sessions::CI_WAIT)),
        (Some(StallLimit::CiRun), Some(sessions::CI_RUN)),
        (Some(StallLimit::Interview), sessions::INTERVIEW),
    ];
    for (limit, seconds) in limits {
        assert_eq!(sessions::call_limit(limit), seconds, "{limit:?}");
        let name = limit.map_or_else(
            || "default".to_owned(),
            |limit| {
                serde_json::to_value(limit)
                    .ok()
                    .and_then(|value| value.as_str().map(str::to_owned))
                    .unwrap_or_default()
            },
        );
        assert_eq!(jq.get(&name), Some(&json!(seconds)), "{name}");
    }
}

#[test]
fn a_session_s_stall_limit_is_its_longest_call_s_none_when_one_has_none_and_the_default_when_none_runs()
 {
    let call = |limit: Option<StallLimit>| RunningCall {
        tool: "Bash".to_owned(),
        command: Some("x".to_owned()),
        limit,
        background: false,
        since: "2026-12-04T09:00:00Z".to_owned(),
        seconds: 10,
        subagent: false,
    };
    assert_eq!(sessions::stall_limit(None), Some(sessions::DEFAULT));
    assert_eq!(sessions::stall_limit(Some(&[])), Some(sessions::DEFAULT));
    assert_eq!(
        sessions::stall_limit(Some(&[call(None), call(Some(StallLimit::CiWait))])),
        Some(sessions::CI_WAIT)
    );
    assert_eq!(
        sessions::stall_limit(Some(&[
            call(Some(StallLimit::CiRun)),
            call(Some(StallLimit::Gate))
        ])),
        Some(sessions::CI_RUN)
    );
    assert_eq!(
        sessions::stall_limit(Some(&[
            call(Some(StallLimit::Gate)),
            call(Some(StallLimit::Interview))
        ])),
        None
    );
}

#[test]
fn the_list_is_polled_at_most_once_every_ten_seconds_failures_included() {
    assert_eq!(POLL_EVERY, Duration::from_secs(10));
    let start = Instant::now();
    let mut poll = Poll::new();
    assert!(poll.due(start));
    assert!(poll.last().is_none());
    let failed = Error::unavailable(Reason::NoPlatformAdapter("plan9".to_owned()));
    poll.store(start, Err(failed.clone()));
    assert!(!poll.due(start + Duration::from_secs(9)));
    assert_eq!(poll.last(), Some(&Err(failed)));
    assert!(poll.due(start + POLL_EVERY));
    let listed = vec![Listed {
        listing: listing("aaaa1111", "T7-builder", "running", "busy"),
        transcript: None,
    }];
    poll.store(start + POLL_EVERY, Ok(listed.clone()));
    assert!(!poll.due(start + POLL_EVERY + Duration::from_secs(9)));
    assert!(poll.due(start + 2 * POLL_EVERY));
    assert_eq!(poll.last(), Some(&Ok(listed)));
}
