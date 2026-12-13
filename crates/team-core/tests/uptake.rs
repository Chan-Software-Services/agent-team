#![cfg(test)]

use std::fs;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use serde_json::{Value, json};
use team_core::ledger;
use team_core::uptake::{self, Arm, Group, Launch, Period, Query, Spread, StopRule, Uptake};
use team_harness::fake::FakeHarness;
use team_harness::harness::{
    Harness, HarnessCapabilities, LaunchSpec, Launched, SessionCalls, ToolCall,
};
use team_harness::listing::{Activity, SessionListing};
use team_model::error::{Class, ClockReason, Error, FileAction, PlatformReason, Reason};
use team_model::ids::{TaskId, Ts};
use team_model::role::Role;
use team_platform::fake::FakePlatform;
use tempfile::TempDir;
use tracing::{Level, Metadata, Subscriber, span};

const NOW: &str = "2026-12-31T00:00:00Z";
const SEARCH: &str = "grep -rn foo src";
const EXPLORE: &str = "mcp__codegraph__codegraph_explore";

fn ts(text: &str) -> Ts {
    Ts::new(text).expect("a ts")
}

fn launch_line(
    at: &str,
    role: &str,
    session: &str,
    project: Option<&str>,
    toolkits: &[&str],
) -> Value {
    let mut line = json!({
        "v": 1, "ts": at, "task": "T7", "event": "launch", "role": role, "session": session,
        "worktree": "/work/T7", "toolkits": toolkits,
    });
    if let Some(project) = project {
        line["project"] = json!(project);
    }
    line
}

fn ledger(lines: &[Value]) -> Vec<u8> {
    let mut bytes = Vec::new();
    for line in lines {
        bytes.extend(line.to_string().into_bytes());
        bytes.push(b'\n');
    }
    bytes
}

fn launch(at: &str, role: &str, session: &str) -> Launch {
    Launch {
        ts: ts(at),
        task: TaskId::new("T7").expect("a task"),
        role: Role::from_word(role).expect("a role"),
        session: session.to_owned(),
        project: Some("agent-team".to_owned()),
        toolkits: Vec::new(),
    }
}

fn with_codegraph(mut launch: Launch) -> Launch {
    launch.toolkits.push("codegraph".to_owned());
    launch
}

fn main_call(tool: &str) -> ToolCall {
    ToolCall {
        tool: tool.to_owned(),
        command: None,
        subagent: false,
    }
}

fn bash(command: &str) -> ToolCall {
    ToolCall {
        tool: "Bash".to_owned(),
        command: Some(command.to_owned()),
        subagent: false,
    }
}

fn in_subagent(mut call: ToolCall) -> ToolCall {
    call.subagent = true;
    call
}

fn script(harness: &FakeHarness, session: &str, calls: Vec<ToolCall>, end_context: Option<u64>) {
    harness.script_calls(session, SessionCalls { calls, end_context });
}

fn all() -> Query {
    Query {
        project: None,
        since: None,
        until: None,
        split: None,
    }
}

fn count(launches: &[Launch], query: &Query, harness: &FakeHarness) -> Uptake {
    uptake::count(launches, query, &ts(NOW), harness).expect("an uptake")
}

fn only(answer: &Uptake) -> &Group {
    assert_eq!(answer.groups.len(), 1, "{:?}", answer.groups);
    &answer.groups[0]
}

fn keys(answer: &Uptake) -> Vec<(String, Period, Arm, u64)> {
    answer
        .groups
        .iter()
        .map(|group| (group.role.clone(), group.period, group.arm, group.sessions))
        .collect()
}

fn using_session(harness: &FakeHarness, session: &str) {
    script(harness, session, vec![main_call(EXPLORE)], None);
}

fn idle_session(harness: &FakeHarness, session: &str) {
    script(harness, session, vec![main_call("Read")], None);
}

#[test]
fn the_launches_are_the_three_roles_launch_events_with_their_project_and_toolkits() {
    let bytes = ledger(&[
        launch_line(
            "2026-12-01T00:00:00Z",
            "planner",
            "p0000001",
            Some("agent-team"),
            &["codegraph"],
        ),
        launch_line(
            "2026-12-01T00:00:01Z",
            "ops",
            "o0000001",
            Some("agent-team"),
            &[],
        ),
        launch_line("2026-12-01T00:00:02Z", "builder", "b0000001", None, &[]),
        launch_line("2026-12-01T00:00:03Z", "topic", "t0000001", None, &[]),
        json!({"v": 1, "ts": "2026-12-01T00:00:04Z", "task": "T7", "event": "stowed"}),
        launch_line(
            "2026-12-01T00:00:05Z",
            "reviewer",
            "r0000001",
            Some("conventioner"),
            &["mongo", "codegraph"],
        ),
    ]);
    let mut with_a_bad_line = bytes.clone();
    with_a_bad_line.extend(b"not json\n");
    let found = uptake::launches(&with_a_bad_line);
    let mut planner = with_codegraph(launch("2026-12-01T00:00:00Z", "planner", "p0000001"));
    planner.project = Some("agent-team".to_owned());
    let mut builder = launch("2026-12-01T00:00:02Z", "builder", "b0000001");
    builder.project = None;
    let mut reviewer = launch("2026-12-01T00:00:05Z", "reviewer", "r0000001");
    reviewer.project = Some("conventioner".to_owned());
    reviewer.toolkits = vec!["mongo".to_owned(), "codegraph".to_owned()];
    assert_eq!(found, vec![planner, builder, reviewer]);
}

#[test]
fn each_measure_matches_a_hand_counted_fixture() {
    let harness = FakeHarness::new();
    script(
        &harness,
        "b0000001",
        vec![
            main_call("Read"),
            bash(SEARCH),
            main_call(EXPLORE),
            bash("codegraph explore Harness"),
            main_call("Read"),
            in_subagent(main_call(EXPLORE)),
        ],
        Some(100),
    );
    script(
        &harness,
        "b0000002",
        vec![bash("ls"), main_call("Read")],
        Some(300),
    );
    let launches = [
        launch("2026-12-01T00:00:00Z", "builder", "b0000001"),
        launch("2026-12-01T00:00:01Z", "builder", "b0000002"),
        launch("2026-12-01T00:00:02Z", "builder", "b0000003"),
    ];
    let answer = count(&launches, &all(), &harness);
    let group = only(&answer);
    assert_eq!(
        group,
        &Group {
            role: "builder".to_owned(),
            period: Period::All,
            arm: Arm::Without,
            sessions: 3,
            read: 2,
            missing: 1,
            using: 1,
            calls: 2,
            mcp: 1,
            cli: 1,
            first: Some(Spread {
                median: 3,
                min: 3,
                max: 3
            }),
            after_search: 2,
            searches: 1,
            reads: 3,
            end_context: Some(200),
            subagent_calls: 1,
        }
    );
    assert_eq!(group.share().as_deref(), Some("50.0"));
    assert_eq!(group.calls_per_session().as_deref(), Some("1.00"));
    assert_eq!(group.calls_per_using().as_deref(), Some("2.00"));
    assert_eq!(group.searches_per_session().as_deref(), Some("0.50"));
    assert_eq!(group.reads_per_session().as_deref(), Some("1.50"));
    assert_eq!(
        answer.stop_rule,
        StopRule {
            read: 2,
            using: 1,
            split: false
        }
    );
    assert_eq!(answer.stop_rule.share().as_deref(), Some("50.0"));
    assert!(!answer.stop_rule.under_a_third());
}

#[test]
fn a_share_and_a_rate_round_half_up() {
    assert_eq!(uptake::percent(1, 3).as_deref(), Some("33.3"));
    assert_eq!(uptake::percent(2, 3).as_deref(), Some("66.7"));
    assert_eq!(uptake::percent(1, 1).as_deref(), Some("100.0"));
    assert_eq!(uptake::percent(0, 4).as_deref(), Some("0.0"));
    assert_eq!(uptake::percent(1, 0), None);
    assert_eq!(uptake::per(2, 3).as_deref(), Some("0.67"));
    assert_eq!(uptake::per(1, 8).as_deref(), Some("0.13"));
    assert_eq!(uptake::per(7, 2).as_deref(), Some("3.50"));
    assert_eq!(uptake::per(3, 0), None);
}

#[test]
fn missing_transcripts_are_counted_and_left_out_of_every_rate() {
    let harness = FakeHarness::new();
    let launches = [
        launch("2026-12-01T00:00:00Z", "reviewer", "r0000001"),
        launch("2026-12-01T00:00:01Z", "reviewer", "r0000002"),
    ];
    let answer = count(&launches, &all(), &harness);
    let group = only(&answer);
    assert_eq!((group.sessions, group.read, group.missing), (2, 0, 2));
    assert_eq!(group.share(), None);
    assert_eq!(group.calls_per_session(), None);
    assert_eq!(group.calls_per_using(), None);
    assert_eq!(group.searches_per_session(), None);
    assert_eq!(group.reads_per_session(), None);
    assert_eq!((group.first, group.end_context), (None, None));
    assert_eq!(
        answer.stop_rule,
        StopRule {
            read: 0,
            using: 0,
            split: false
        }
    );
    assert_eq!(answer.stop_rule.share(), None);
    assert!(!answer.stop_rule.under_a_third());
}

#[test]
fn subagent_calls_count_only_in_their_own_column() {
    let harness = FakeHarness::new();
    script(
        &harness,
        "p0000001",
        vec![
            main_call("Read"),
            in_subagent(main_call(EXPLORE)),
            in_subagent(bash("codegraph callers Harness")),
            in_subagent(bash(SEARCH)),
            in_subagent(main_call("Read")),
        ],
        Some(50),
    );
    let answer = count(
        &[launch("2026-12-01T00:00:00Z", "planner", "p0000001")],
        &all(),
        &harness,
    );
    let group = only(&answer);
    assert_eq!(
        (group.using, group.calls, group.mcp, group.cli),
        (0, 0, 0, 0)
    );
    assert_eq!((group.searches, group.reads, group.after_search), (0, 1, 0));
    assert_eq!((group.first, group.subagent_calls), (None, 2));
    assert_eq!(answer.stop_rule.using, 0);
}

#[test]
fn a_query_call_follows_a_search_within_three_calls_and_not_at_four() {
    let harness = FakeHarness::new();
    script(
        &harness,
        "b0000001",
        vec![
            bash(SEARCH),
            main_call("Read"),
            main_call("Edit"),
            main_call(EXPLORE),
        ],
        None,
    );
    script(
        &harness,
        "b0000002",
        vec![
            bash(SEARCH),
            main_call("Read"),
            main_call("Edit"),
            main_call("Write"),
            main_call(EXPLORE),
        ],
        None,
    );
    script(
        &harness,
        "b0000003",
        vec![
            bash(SEARCH),
            in_subagent(bash(SEARCH)),
            main_call("Read"),
            main_call("Edit"),
            main_call("Write"),
            bash("codegraph explore Harness"),
        ],
        None,
    );
    let follows = |session: &str| {
        let answer = count(
            &[launch("2026-12-01T00:00:00Z", "builder", session)],
            &all(),
            &harness,
        );
        only(&answer).after_search
    };
    assert_eq!(follows("b0000001"), 1);
    assert_eq!(follows("b0000002"), 0);
    assert_eq!(follows("b0000003"), 0);
}

#[test]
fn a_median_of_an_odd_count_is_the_middle_and_of_an_even_count_the_mean_rounded_down() {
    let harness = FakeHarness::new();
    let at = |position: usize| {
        let mut calls = vec![main_call("Read"); position - 1];
        calls.push(main_call(EXPLORE));
        calls
    };
    script(&harness, "b0000001", at(2), Some(100));
    script(&harness, "b0000002", at(5), Some(301));
    script(&harness, "b0000003", at(9), None);
    let two = [
        launch("2026-12-01T00:00:00Z", "builder", "b0000001"),
        launch("2026-12-01T00:00:01Z", "builder", "b0000002"),
    ];
    let even = count(&two, &all(), &harness);
    assert_eq!(
        only(&even).first,
        Some(Spread {
            median: 3,
            min: 2,
            max: 5
        })
    );
    assert_eq!(only(&even).end_context, Some(200));
    let mut three = two.to_vec();
    three.push(launch("2026-12-01T00:00:02Z", "builder", "b0000003"));
    let odd = count(&three, &all(), &harness);
    assert_eq!(
        only(&odd).first,
        Some(Spread {
            median: 5,
            min: 2,
            max: 9
        })
    );
    assert_eq!(only(&odd).end_context, Some(200));
}

#[test]
fn the_groups_go_by_role_then_period_then_arm_each_only_when_it_holds_a_launch() {
    let harness = FakeHarness::new();
    let launches = [
        with_codegraph(launch("2026-12-02T00:00:00Z", "reviewer", "r0000001")),
        launch("2026-12-01T00:00:00Z", "reviewer", "r0000002"),
        launch("2026-12-02T00:00:00Z", "builder", "b0000001"),
        with_codegraph(launch("2026-12-03T00:00:00Z", "builder", "b0000002")),
        launch("2026-12-03T00:00:01Z", "builder", "b0000003"),
        launch("2026-12-01T00:00:00Z", "planner", "p0000001"),
    ];
    let split = Query {
        split: Some(ts("2026-12-02T00:00:00Z")),
        ..all()
    };
    assert_eq!(
        keys(&count(&launches, &split, &harness)),
        vec![
            ("planner".to_owned(), Period::Before, Arm::Without, 1),
            ("builder".to_owned(), Period::After, Arm::Without, 2),
            ("builder".to_owned(), Period::After, Arm::Codegraph, 1),
            ("reviewer".to_owned(), Period::Before, Arm::Without, 1),
            ("reviewer".to_owned(), Period::After, Arm::Codegraph, 1),
        ]
    );
    assert_eq!(
        keys(&count(&launches, &all(), &harness)),
        vec![
            ("planner".to_owned(), Period::All, Arm::Without, 1),
            ("builder".to_owned(), Period::All, Arm::Without, 2),
            ("builder".to_owned(), Period::All, Arm::Codegraph, 1),
            ("reviewer".to_owned(), Period::All, Arm::Without, 1),
            ("reviewer".to_owned(), Period::All, Arm::Codegraph, 1),
        ]
    );
}

#[test]
fn a_launch_counts_from_since_and_before_until_which_is_now_when_unset() {
    let harness = FakeHarness::new();
    let launches = [
        launch("2026-11-30T23:59:59Z", "builder", "b0000001"),
        launch("2026-12-01T00:00:00Z", "builder", "b0000002"),
        launch("2026-12-04T23:59:59Z", "builder", "b0000003"),
        launch("2026-12-05T00:00:00Z", "builder", "b0000004"),
        launch(NOW, "builder", "b0000005"),
    ];
    let window = Query {
        since: Some(ts("2026-12-01T00:00:00Z")),
        until: Some(ts("2026-12-05T00:00:00Z")),
        ..all()
    };
    assert_eq!(only(&count(&launches, &window, &harness)).sessions, 2);
    let from = Query {
        since: Some(ts("2026-12-01T00:00:00Z")),
        ..all()
    };
    assert_eq!(only(&count(&launches, &from, &harness)).sessions, 3);
}

#[test]
fn a_split_strictly_inside_the_window_is_taken_and_one_outside_it_is_refused() {
    let harness = FakeHarness::new();
    let launches = [launch("2026-12-02T00:00:00Z", "builder", "b0000001")];
    let since = "2026-12-01T00:00:00Z";
    let until = "2026-12-05T00:00:00Z";
    let window = |split: &str| Query {
        since: Some(ts(since)),
        until: Some(ts(until)),
        split: Some(ts(split)),
        ..all()
    };
    assert_eq!(
        keys(&count(&launches, &window("2026-12-02T00:00:00Z"), &harness)),
        vec![("builder".to_owned(), Period::After, Arm::Without, 1)]
    );
    assert_eq!(
        keys(&count(&launches, &window("2026-12-02T00:00:01Z"), &harness)),
        vec![("builder".to_owned(), Period::Before, Arm::Without, 1)]
    );
    for split in [since, until, "2026-11-30T00:00:00Z", "2026-12-06T00:00:00Z"] {
        let error = uptake::count(&launches, &window(split), &ts(NOW), &harness)
            .expect_err("a split outside the window");
        assert_eq!(error.class, Class::Refused, "{split}");
        assert_eq!(
            error.reason,
            Reason::from(ClockReason::SplitOutsideWindow {
                split: split.to_owned(),
                since: Some(since.to_owned()),
                until: until.to_owned(),
            })
        );
    }
    let open = Query {
        split: Some(ts(NOW)),
        ..all()
    };
    let error = uptake::count(&launches, &open, &ts(NOW), &harness).expect_err("a split at now");
    assert_eq!(
        error.reason,
        Reason::from(ClockReason::SplitOutsideWindow {
            split: NOW.to_owned(),
            since: None,
            until: NOW.to_owned(),
        })
    );
}

#[test]
fn the_arm_is_codegraph_only_when_the_toolkits_hold_codegraph() {
    let harness = FakeHarness::new();
    let mut other = launch("2026-12-01T00:00:00Z", "builder", "b0000001");
    other.toolkits = vec!["mongo".to_owned(), "codegraph-extra".to_owned()];
    let mut held = launch("2026-12-01T00:00:01Z", "builder", "b0000002");
    held.toolkits = vec!["mongo".to_owned(), "codegraph".to_owned()];
    assert_eq!(
        keys(&count(&[other, held], &all(), &harness)),
        vec![
            ("builder".to_owned(), Period::All, Arm::Without, 1),
            ("builder".to_owned(), Period::All, Arm::Codegraph, 1),
        ]
    );
}

#[test]
fn a_project_keeps_its_own_launches_and_a_launch_with_no_project_counts_only_with_none_given() {
    let harness = FakeHarness::new();
    let mut conventioner = launch("2026-12-01T00:00:00Z", "builder", "b0000001");
    conventioner.project = Some("conventioner".to_owned());
    let agent_team = launch("2026-12-01T00:00:01Z", "builder", "b0000002");
    let mut none = launch("2026-12-01T00:00:02Z", "builder", "b0000003");
    none.project = None;
    let launches = [conventioner, agent_team, none];
    let of = |project: Option<&str>| Query {
        project: project.map(str::to_owned),
        ..all()
    };
    assert_eq!(
        only(&count(&launches, &of(Some("conventioner")), &harness)).sessions,
        1
    );
    assert_eq!(
        only(&count(&launches, &of(Some("agent-team")), &harness)).sessions,
        1
    );
    assert_eq!(only(&count(&launches, &of(None), &harness)).sessions, 3);
    assert!(
        count(&launches, &of(Some("other")), &harness)
            .groups
            .is_empty()
    );
}

#[test]
fn the_stop_rule_reads_the_after_period_and_holds_only_under_a_third() {
    let harness = FakeHarness::new();
    for session in ["b0000001", "r0000001"] {
        using_session(&harness, session);
    }
    for session in ["b0000002", "b0000003", "p0000001", "p0000002"] {
        idle_session(&harness, session);
    }
    let before = launch("2026-12-01T00:00:00Z", "builder", "b0000001");
    let at_a_third = [
        before.clone(),
        launch("2026-12-03T00:00:00Z", "builder", "b0000002"),
        with_codegraph(launch("2026-12-03T00:00:01Z", "reviewer", "r0000001")),
        launch("2026-12-03T00:00:02Z", "planner", "p0000001"),
        launch("2026-12-03T00:00:03Z", "planner", "p0000009"),
    ];
    let split = Query {
        split: Some(ts("2026-12-02T00:00:00Z")),
        ..all()
    };
    let answer = count(&at_a_third, &split, &harness);
    assert_eq!(
        answer.stop_rule,
        StopRule {
            read: 3,
            using: 1,
            split: true
        }
    );
    assert_eq!(answer.stop_rule.share().as_deref(), Some("33.3"));
    assert!(!answer.stop_rule.under_a_third());
    let mut under = at_a_third.to_vec();
    under.push(launch("2026-12-03T00:00:04Z", "planner", "p0000002"));
    let answer = count(&under, &split, &harness);
    assert_eq!(
        answer.stop_rule,
        StopRule {
            read: 4,
            using: 1,
            split: true
        }
    );
    assert_eq!(answer.stop_rule.share().as_deref(), Some("25.0"));
    assert!(answer.stop_rule.under_a_third());
    let answer = count(&under, &all(), &harness);
    assert_eq!(
        answer.stop_rule,
        StopRule {
            read: 5,
            using: 2,
            split: false
        }
    );
    assert!(!answer.stop_rule.under_a_third());
}

#[test]
fn the_view_reads_the_homes_ledger_through_the_platform_and_refuses_a_missing_one() {
    let root = TempDir::new().expect("a temporary directory");
    let platform = FakePlatform::new(root.path()).expect("the fake platform");
    let home = root.path().join("records");
    fs::create_dir(&home).expect("the team home");
    let harness = FakeHarness::new();
    using_session(&harness, "b0000001");
    let missing = uptake::view(&platform, &home, &all(), &ts(NOW), &harness)
        .expect_err("no ledger is no answer");
    assert_eq!(missing.class, Class::Unavailable);
    fs::write(
        ledger::ledger_path(&home),
        ledger(&[with_project_launch("b0000001")]),
    )
    .expect("the ledger is written");
    let answer = uptake::view(&platform, &home, &all(), &ts(NOW), &harness).expect("an uptake");
    assert_eq!(
        keys(&answer),
        vec![("builder".to_owned(), Period::All, Arm::Codegraph, 1)]
    );
    assert_eq!(only(&answer).using, 1);
}

fn with_project_launch(session: &str) -> Value {
    launch_line(
        "2026-12-01T00:00:00Z",
        "builder",
        session,
        Some("agent-team"),
        &["codegraph"],
    )
}

struct Unreadable {
    inner: FakeHarness,
    session: &'static str,
}

impl Harness for Unreadable {
    fn launch(&self, spec: &LaunchSpec, limit: Duration) -> Result<Launched, Error> {
        self.inner.launch(spec, limit)
    }

    fn list(&self, all: bool, limit: Duration) -> Result<Vec<SessionListing>, Error> {
        self.inner.list(all, limit)
    }

    fn stop(&self, id: &str, limit: Duration) -> Result<(), Error> {
        self.inner.stop(id, limit)
    }

    fn remove(&self, id: &str, limit: Duration) -> Result<(), Error> {
        self.inner.remove(id, limit)
    }

    fn logs(&self, id: &str, limit: Duration) -> Result<String, Error> {
        self.inner.logs(id, limit)
    }

    fn send(&self, id: &str, text: &str, limit: Duration) -> Result<(), Error> {
        self.inner.send(id, text, limit)
    }

    fn read_transcript(
        &self,
        session: &SessionListing,
        parse_after: Duration,
        limit: Duration,
    ) -> Result<Option<Activity>, Error> {
        self.inner.read_transcript(session, parse_after, limit)
    }

    fn tool_calls(&self, harness_id: &str, limit: Duration) -> Result<Option<SessionCalls>, Error> {
        if harness_id == self.session {
            return Err(Error::from(PlatformReason::PathUnavailable {
                action: FileAction::Read,
                path: PathBuf::from("/home/w/.claude/projects/-home-w/r0000001.jsonl"),
                cause: "Is a directory (os error 21)".to_owned(),
            }));
        }
        self.inner.tool_calls(harness_id, limit)
    }

    fn capabilities(&self) -> HarnessCapabilities {
        self.inner.capabilities()
    }
}

#[derive(Clone, Default)]
struct Warnings(Arc<AtomicUsize>);

impl Subscriber for Warnings {
    fn enabled(&self, _: &Metadata<'_>) -> bool {
        true
    }

    fn new_span(&self, _: &span::Attributes<'_>) -> span::Id {
        span::Id::from_u64(1)
    }

    fn record(&self, _: &span::Id, _: &span::Record<'_>) {}

    fn record_follows_from(&self, _: &span::Id, _: &span::Id) {}

    fn event(&self, event: &tracing::Event<'_>) {
        if *event.metadata().level() == Level::WARN {
            self.0.fetch_add(1, Ordering::SeqCst);
        }
    }

    fn enter(&self, _: &span::Id) {}

    fn exit(&self, _: &span::Id) {}
}

#[test]
fn a_transcript_that_does_not_read_is_counted_as_missing_with_a_warning() {
    let harness = Unreadable {
        inner: FakeHarness::new(),
        session: "r0000001",
    };
    using_session(&harness.inner, "r0000002");
    let launches = [
        launch("2026-12-01T00:00:00Z", "reviewer", "r0000001"),
        launch("2026-12-01T00:00:01Z", "reviewer", "r0000002"),
    ];
    let warnings = Warnings::default();
    let answer = tracing::subscriber::with_default(warnings.clone(), || {
        uptake::count(&launches, &all(), &ts(NOW), &harness).expect("an uptake")
    });
    let group = only(&answer);
    assert_eq!(
        (group.sessions, group.read, group.missing, group.using),
        (2, 1, 1, 1)
    );
    assert_eq!(warnings.0.load(Ordering::SeqCst), 1);
}
