#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

mod common;
mod logged_values;

use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::Duration;

use logged_values::values;
use serde_json::{Value, json};
use team_core::held::Held;
use team_core::ledger::ledger_path;
use team_core::reports::intake::{Caller, Handling, handle};
use team_core::reports::{Context, Sender, Unlogged, events};
use team_model::error::Class;
use team_model::ids::TaskId;
use team_model::report::{Body, Report};
use team_model::role::Role;
use team_model::session::{SessionLife, TaskSession};
use team_platform::fake::FakePlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, Pr, PrState, RateLimit};

const HEAD: &str = "0123456789abcdef0123456789abcdef01234567";
const URL: &str = "https://github.com/owner/proj/pull/12";

fn task() -> TaskId {
    TaskId::new("T7").unwrap()
}

fn builder() -> Sender {
    Sender {
        role: Role::Builder,
        session: "b0000001".to_owned(),
    }
}

fn reviewer() -> Sender {
    Sender {
        role: Role::Reviewer,
        session: "r0000001".to_owned(),
    }
}

fn body(kind: &str, fields: &Value) -> Body {
    serde_json::from_value(json!({"kind": kind, "fields": fields})).unwrap()
}

fn logged(sender: &Sender, kind: &str, fields: Value) -> Vec<Value> {
    let reported =
        common::with_context(|context| events(context, &task(), sender, &body(kind, &fields)));
    values("T7", &reported.unwrap())
}

fn refused(sender: &Sender, kind: &str, fields: Value) -> Vec<String> {
    match common::with_context(|context| events(context, &task(), sender, &body(kind, &fields)))
        .unwrap_err()
    {
        Unlogged::Refused(problems) => problems,
        Unlogged::Later(error) => panic!("answered later: {error}"),
    }
}

fn keys(event: &Value) -> Vec<&str> {
    event
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect()
}

fn vcs(prs: Vec<Pr>, reachable: bool) -> FakeVcs {
    FakeVcs::new(ScriptedGithub {
        capabilities: Default::default(),
        prs,
        reachable,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 5000,
            used: 0,
            reset: 0,
        },
        login: Login {
            name: "some-worker".to_owned(),
            kind: LoginKind::Worker,
        },
    })
}

fn pr_on_github(head: &str, branch: &str) -> Pr {
    Pr {
        url: URL.to_owned(),
        number: 12,
        state: PrState::Open,
        head_sha: head.to_owned(),
        head_branch: branch.to_owned(),
        base_branch: "dev".to_owned(),
        repo: "owner/proj".to_owned(),
    }
}

fn code() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .unwrap()
}

struct World {
    _dir: tempfile::TempDir,
    root: PathBuf,
}

impl World {
    fn new() -> World {
        let base = std::env::temp_dir().canonicalize().unwrap();
        let under_home = base.starts_with("/home") || base.starts_with("/Users");
        let base = if under_home {
            Path::new("/tmp").canonicalize().unwrap()
        } else {
            base
        };
        let dir = tempfile::tempdir_in(base).unwrap();
        let root = dir.path().to_path_buf();
        for made in ["team", "home", "run", "tmp", "w/proj/.scratch/task/tickets"] {
            fs::create_dir_all(root.join(made)).unwrap();
        }
        fs::write(
            root.join("team/projects.toml"),
            concat!(
                "[proj]\n",
                "repo = \"owner/proj\"\n",
                "path = \"projects/proj\"\n",
                "base = \"dev\"\n",
                "delivery = \"direct-pr\"\n",
                "merge_method = \"merge\"\n",
                "required_checks = []\n",
                "task_dir = \".scratch/task\"\n",
                "docs = []\n",
                "toolkits = []\n",
                "pool = { provider = \"git\", slots = [\"slots/proj/1\"] }\n",
            ),
        )
        .unwrap();
        let world = World { _dir: dir, root };
        let worktree = world.worktree();
        world.append(&[
            json!({"task": "T7", "event": "opened", "project": "proj", "path": "feature", "type": "feat",
                "title": "X", "branch": "feat/T7-x", "base": "dev", "base_sha": "0123456", "worktree": worktree}),
            json!({"task": "T7", "event": "launch", "role": "builder", "session": "b0000001",
                "worktree": worktree, "toolkits": [], "project": "proj", "branch": "feat/T7-x", "machine": "m"}),
            json!({"task": "T7", "event": "launch", "role": "reviewer", "session": "r0000001",
                "worktree": worktree, "toolkits": [], "project": "proj", "branch": "feat/T7-x", "machine": "m"}),
        ]);
        world
    }

    fn worktree(&self) -> String {
        self.root.join("w/proj").to_string_lossy().into_owned()
    }

    fn home(&self) -> PathBuf {
        self.root.join("team")
    }

    fn launched(&self, session: &str, brief: &str, template: &str) {
        self.append(&[
            json!({"task": "T7", "event": "launch", "role": "builder", "session": session,
            "worktree": self.worktree(), "toolkits": [], "project": "proj", "branch": "feat/T7-x",
            "machine": "m", "brief": brief, "template": template}),
        ]);
    }

    fn resume_record(&self, brief: &str, resumed: &str) {
        let tasks = self.home().join("tasks/T7");
        fs::create_dir_all(&tasks).unwrap();
        let record = json!({"template": "resume", "project": "proj", "values": {"brief": resumed}});
        fs::write(tasks.join(format!("{brief}.json")), record.to_string()).unwrap();
    }

    fn ticket_done(&self) -> Result<Vec<Value>, Unlogged> {
        let fields = json!({"ticket": "01", "commits": ["abc1234"]});
        self.rust(&builder(), &body("ticket-done", &fields), &Value::Null)
    }

    fn append(&self, events: &[Value]) {
        let mut ledger = fs::read_to_string(self.home().join("ledger.jsonl")).unwrap_or_default();
        for event in events {
            let mut stamped = json!({"ts": "2026-12-01T00:00:00Z"});
            stamped
                .as_object_mut()
                .unwrap()
                .extend(event.as_object().unwrap().clone());
            ledger.push_str(&stamped.to_string());
            ledger.push('\n');
        }
        fs::write(self.home().join("ledger.jsonl"), ledger).unwrap();
    }

    fn ticket(&self, name: &str, lines: &[&str]) {
        let number = &name[..2];
        let slug = &name[3..];
        let mut text = format!("# {number}: {slug}\n\nBlocked by: None\n");
        for line in lines {
            text.push_str(line);
            text.push('\n');
        }
        fs::write(
            self.root
                .join("w/proj/.scratch/task/tickets")
                .join(format!("{name}.md")),
            text,
        )
        .unwrap();
    }

    fn rust(&self, sender: &Sender, body: &Body, github: &Value) -> Result<Vec<Value>, Unlogged> {
        self.rust_from(&code(), sender, body, github)
    }

    fn rust_from(
        &self,
        code: &Path,
        sender: &Sender,
        body: &Body,
        github: &Value,
    ) -> Result<Vec<Value>, Unlogged> {
        let prs = github
            .as_object()
            .map(|pr| {
                vec![pr_on_github(
                    pr["head"].as_str().unwrap(),
                    pr["branch"].as_str().unwrap(),
                )]
            })
            .unwrap_or_default();
        let vcs = vcs(prs, github.as_str() != Some("unreachable"));
        let platform = FakePlatform::new(&self.root).unwrap();
        let home = self.home();
        let held = Held::new(ledger_path(&home));
        let context = Context {
            platform: &platform,
            held: &held,
            home: &home,
            code,
            vcs: &vcs,
        };
        let launch = TaskSession {
            task: task(),
            session: sender.session.clone(),
            role: sender.role,
            ticket: None,
            worktree: self.worktree(),
            project: None,
            brief: None,
            life: SessionLife::Launched,
        };
        let mut report = serde_json::to_value(body).unwrap();
        report["id"] = json!("20261202T213300Z-0a1b2c");
        report["task"] = json!("T7");
        report["session"] = json!(launch.name());
        report["at"] = json!("2026-12-02T21:33:00Z");
        let report: Report = serde_json::from_value(report).unwrap();
        let caller = Caller {
            launch: &launch,
            session_id: None,
        };
        match handle(&context, &report, &caller, std::slice::from_ref(&launch)) {
            Ok(Handling::Append(events)) => Ok(values("T7", &events)),
            Ok(Handling::Refused(verdict)) => Err(Unlogged::Refused(verdict.problems)),
            Ok(Handling::Review(_)) => panic!("held for review"),
            Err(error) => Err(Unlogged::Later(error)),
        }
    }

    fn pr(&self, code: &Path) -> Result<Vec<Value>, Unlogged> {
        self.rust_from(
            code,
            &builder(),
            &body("pr", &json!({"url": URL})),
            &json!({"head": HEAD, "branch": "feat/T7-x"}),
        )
    }

    fn code_listing(&self, tickets: &Value) -> PathBuf {
        let code = self.root.join("code");
        fs::create_dir_all(code.join("bin")).unwrap();
        stub(
            &code.join("bin/team-tickets"),
            &format!("cat <<'LIST'\n{tickets}\nLIST\n"),
        );
        code
    }

    fn listed(&self, number: &str, state: &str) -> Value {
        let file = self
            .root
            .join("w/proj/.scratch/task/tickets")
            .join(format!("{number}-slug.md"));
        json!({"ticket": number, "project": "proj", "file": file, "phase": 1, "state": state})
    }

    fn ledger(&self) -> String {
        fs::read_to_string(self.home().join("ledger.jsonl")).unwrap()
    }
}

fn stub(path: &Path, script: &str) {
    fs::write(
        path,
        format!("#!/bin/sh\n[ \"$1\" = probe ] && exit 0\n{script}"),
    )
    .unwrap();
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).unwrap();
    for _ in 0..500 {
        match Command::new(path).arg("probe").status() {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(status.unwrap().success(), "the stub probes");
                return;
            }
        }
    }
    panic!("{} stayed open for writing", path.display());
}

fn only_refusal(answer: Result<Vec<Value>, Unlogged>) -> String {
    let Err(Unlogged::Refused(mut problems)) = answer else {
        panic!("{answer:?}");
    };
    assert_eq!(problems.len(), 1, "{problems:?}");
    problems.remove(0)
}

fn refuses_the_ticket_list(why: &str) -> bool {
    why.starts_with("teamd cannot read T7's tickets (")
        && why.ends_with(
            "), so it cannot say which tickets the PR carries; fix them, or report blocked with this",
        )
}

fn fixtures() -> Vec<(String, Value)> {
    let dir = code().join("tests/fixtures/reports/builder");
    let mut found: Vec<(String, Value)> = fs::read_dir(dir)
        .unwrap()
        .map(|entry| entry.unwrap().path())
        .filter(|path| {
            path.extension()
                .is_some_and(|extension| extension == "json")
        })
        .map(|path| {
            let name = path.file_stem().unwrap().to_string_lossy().into_owned();
            let fixture = serde_json::from_str(&fs::read_to_string(&path).unwrap()).unwrap();
            (name, fixture)
        })
        .collect();
    found.sort_by(|one, other| one.0.cmp(&other.0));
    found
}

#[test]
fn each_builder_kind_gives_the_fixtures_events_or_its_refusals() {
    let fixtures = fixtures();
    assert!(fixtures.len() >= 10, "{} fixtures", fixtures.len());
    for (name, fixture) in fixtures {
        let world = World::new();
        let kind = fixture["kind"].as_str().unwrap();
        let fields = &fixture["fields"];
        let sender = match fixture["role"].as_str() {
            Some("reviewer") => reviewer(),
            Some(_) | None => builder(),
        };
        let github = fixture.get("github").cloned().unwrap_or(Value::Null);
        if let Some(tickets) = fixture["tickets"].as_object() {
            for (ticket, lines) in tickets {
                let lines: Vec<&str> = lines
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|line| line.as_str().unwrap())
                    .collect();
                world.ticket(ticket, &lines);
            }
        }
        if let Some(extra) = fixture["ledger"].as_array() {
            world.append(extra);
        }
        let rust = world.rust(&sender, &body(kind, fields), &github);
        if let Some(expected) = fixture.get("refused") {
            let expected: Vec<String> = serde_json::from_value(expected.clone()).unwrap();
            assert_eq!(rust, Err(Unlogged::Refused(expected)), "{name}");
        } else {
            let expected: Vec<Value> = serde_json::from_value(fixture["events"].clone()).unwrap();
            let carried: Vec<&str> = expected
                .iter()
                .filter(|event| event["event"] == "ticket-done" && event.get("pr").is_some())
                .map(|event| event["ticket"].as_str().unwrap())
                .collect();
            assert_eq!(
                json!(carried),
                fixture.get("carried").cloned().unwrap_or(json!([])),
                "{name}: the tickets the PR carried"
            );
            assert_eq!(rust, Ok(expected), "{name}");
        }
    }
}

#[test]
fn a_ticket_done_logs_its_commits_and_line_then_the_builders_done() {
    let events = logged(
        &builder(),
        "ticket-done",
        json!({"ticket": "03", "commits": [" abc1234 ", "def5678"], "line": "  the parser lands "}),
    );
    assert_eq!(
        events,
        [
            json!({"task": "T7", "event": "ticket-done", "ticket": "03", "commits": ["abc1234", "def5678"], "note": "the parser lands"}),
            json!({"task": "T7", "event": "done", "role": "builder", "session": "b0000001"}),
        ]
    );
    assert_eq!(
        keys(&events[0]),
        ["task", "event", "ticket", "commits", "note"]
    );
}

const WHOLE_TASK: &str = "you were launched on the whole task, so nobody else builds its other \
    tickets and no ticket-done is taken from you: go on with the next ticket, and once all are \
    built, deliver and report as your brief's delivery section says";

#[test]
fn a_whole_task_builders_ticket_done_is_refused() {
    let world = World::new();
    world.launched("b0000001", "brief", "builder-fix");
    assert_eq!(only_refusal(world.ticket_done()), WHOLE_TASK);
}

#[test]
fn a_resumed_whole_task_builders_ticket_done_is_refused_too() {
    for template in ["resume", "resume-crash"] {
        let world = World::new();
        world.launched("b0000009", "brief", "builder-fix");
        world.launched("b0000001", "brief-resume-builder", template);
        world.resume_record("brief-resume-builder", "~/records/tasks/T7/brief.md");
        assert_eq!(only_refusal(world.ticket_done()), WHOLE_TASK, "{template}");
    }
}

#[test]
fn a_ticket_builders_ticket_done_is_taken_fresh_or_resumed() {
    for brief in ["brief-build-01", "brief-build-02-2"] {
        let world = World::new();
        world.launched("b0000001", brief, "builder-ticket");
        assert_eq!(world.ticket_done().unwrap().len(), 2, "{brief}");
    }
    let world = World::new();
    world.launched("b0000008", "brief", "builder-fix");
    world.launched("b0000009", "brief-build-01", "builder-ticket");
    world.launched("b0000001", "brief-resume-build-01", "resume");
    world.resume_record(
        "brief-resume-build-01",
        "/records/tasks/T7/brief-build-01.md",
    );
    assert_eq!(world.ticket_done().unwrap().len(), 2);
}

#[test]
fn a_ticket_done_is_taken_where_nothing_says_the_launch_is_on_the_whole_task() {
    let world = World::new();
    assert_eq!(world.ticket_done().unwrap().len(), 2, "no template");
    world.launched("b0000001", "brief-resume-builder", "resume");
    assert_eq!(world.ticket_done().unwrap().len(), 2, "no record");
}

#[test]
fn a_ticket_done_with_no_line_logs_no_note() {
    let events = logged(
        &builder(),
        "ticket-done",
        json!({"ticket": "03", "commits": ["abc1234"], "line": "  "}),
    );
    assert_eq!(
        events[0],
        json!({"task": "T7", "event": "ticket-done", "ticket": "03", "commits": ["abc1234"]})
    );
}

#[test]
fn a_ticket_done_refuses_a_ticket_that_is_not_two_digits_and_each_commit_that_is_no_sha() {
    assert_eq!(
        refused(
            &builder(),
            "ticket-done",
            json!({"ticket": "3", "commits": ["abc1234", "zzz", "abc"]})
        ),
        [
            "the ticket-done report's ticket is the ticket's two digits; got '3'",
            "the ticket-done report's commit 'zzz' is not a sha of 7 to 40 hex digits",
            "the ticket-done report's commit 'abc' is not a sha of 7 to 40 hex digits",
        ]
    );
}

#[test]
fn a_ticket_done_refuses_no_commits_and_a_line_of_many_lines() {
    assert_eq!(
        refused(
            &builder(),
            "ticket-done",
            json!({"ticket": "03", "commits": [], "line": "one\ntwo"})
        ),
        [
            "the ticket-done report's commits are empty; give one or more shas of 7 to 40 hex digits",
            "the ticket-done report's line has 2 lines, and a report's text is one line, but for an ops session's question or done; send it on one line",
        ]
    );
}

#[test]
fn a_review_ready_logs_the_builders_done_with_its_report() {
    assert_eq!(
        logged(&builder(), "review-ready", json!({"sha": "abc1234"})),
        [
            json!({"task": "T7", "event": "done", "role": "builder", "session": "b0000001", "report": "review-ready abc1234"})
        ]
    );
    assert_eq!(
        refused(&builder(), "review-ready", json!({"sha": "HEAD"})),
        ["the review-ready report's sha is a sha of 7 to 40 hex digits; got 'HEAD'"]
    );
}

#[test]
fn a_merged_base_logs_the_builders_done_naming_its_conflicts_or_none() {
    assert_eq!(
        logged(
            &builder(),
            "merged-base",
            json!({"base": "dev", "sha": "abc1234", "conflicts": []})
        ),
        [
            json!({"task": "T7", "event": "done", "role": "builder", "session": "b0000001", "report": "merged dev abc1234 conflicts: none"})
        ]
    );
    assert_eq!(
        logged(
            &builder(),
            "merged-base",
            json!({"base": "dev", "sha": "abc1234", "conflicts": ["a.rs", "b.rs"]})
        )[0]["report"],
        "merged dev abc1234 conflicts: a.rs, b.rs"
    );
    assert_eq!(
        refused(
            &builder(),
            "merged-base",
            json!({"base": "the dev", "sha": "abc1234", "conflicts": []})
        ),
        ["the merged-base report's base is one word, the base branch it merged; got 'the dev'"]
    );
}

#[test]
fn a_pr_refuses_a_url_that_is_no_prs() {
    assert_eq!(
        refused(
            &builder(),
            "pr",
            json!({"url": "https://github.com/owner/proj/issues/12"})
        ),
        [
            "the pr report's url is a PR's full url, https://github.com/<owner>/<repo>/pull/<number>; got 'https://github.com/owner/proj/issues/12'"
        ]
    );
}

#[test]
fn a_pr_github_cannot_be_reached_for_is_answered_later_as_unavailable_and_logs_nothing() {
    let world = World::new();
    let before = fs::read_to_string(world.home().join("ledger.jsonl")).unwrap();
    let answer = world.rust(
        &builder(),
        &body("pr", &json!({"url": URL})),
        &json!("unreachable"),
    );
    let Err(Unlogged::Later(error)) = answer else {
        panic!("{answer:?}");
    };
    assert_eq!(error.class, Class::Unavailable, "{error}");
    assert_eq!(
        fs::read_to_string(world.home().join("ledger.jsonl")).unwrap(),
        before
    );
}

#[test]
fn a_pr_whose_tickets_team_tickets_cannot_read_is_refused() {
    let world = World::new();
    fs::write(
        world.root.join("w/proj/.scratch/task/tickets/1-bad.md"),
        "no number\n",
    )
    .unwrap();
    let answer = world.rust(
        &builder(),
        &body("pr", &json!({"url": URL})),
        &json!({"head": HEAD, "branch": "feat/T7-x"}),
    );
    let Err(Unlogged::Refused(problems)) = answer else {
        panic!("{answer:?}");
    };
    assert_eq!(problems.len(), 1, "{problems:?}");
    assert!(
        problems[0].starts_with("teamd cannot read T7's tickets (team-tickets: ")
            && problems[0].ends_with(
                "), so it cannot say which tickets the PR carries; fix them, or report blocked with this"
            ),
        "{problems:?}"
    );
}

#[test]
fn a_small_tasks_pr_with_its_own_touches_note_and_no_scope_file_is_taken() {
    let world = World::new();
    let ledger = world
        .ledger()
        .replacen("\"path\":\"feature\"", "\"path\":\"small\"", 1);
    fs::write(world.home().join("ledger.jsonl"), ledger).unwrap();
    world.ticket(
        "01-remove-the-old-readers",
        &["Touches: bin/team-next", "- [x] done"],
    );
    let events = world
        .pr(&code())
        .unwrap_or_else(|refusal| panic!("a small task's own notes refused its pr: {refusal:?}"));
    assert!(
        events.iter().any(|event| event["event"] == "pr"),
        "{events:?}"
    );
}

#[test]
fn a_small_tasks_pr_with_its_planners_approved_ticket_plan_still_has_its_tickets_read() {
    let world = World::new();
    let ledger = world
        .ledger()
        .replacen("\"path\":\"feature\"", "\"path\":\"small\"", 1);
    fs::write(world.home().join("ledger.jsonl"), ledger).unwrap();
    world.append(&[
        json!({"task": "T7", "event": "launch", "role": "planner", "session": "p0000001"}),
        json!({"task": "T7", "event": "plan-approved", "by": "Daniel",
        "plan": {"plan.md": "aa11", "spec.md": "bb22"}}),
    ]);
    world.ticket("01-slug", &["Touches: bin/team-next", "- [x] done"]);
    let why = only_refusal(world.pr(&code()));
    assert!(
        why.contains("a Touches: line splits the task directory's scope.txt, and there is none")
            && why.starts_with("teamd cannot read T7's tickets ("),
        "{why}"
    );
}

#[test]
fn a_pr_whose_registry_is_missing_or_not_valid_is_refused_naming_the_registry() {
    let world = World::new();
    let file = world.root.join("team/projects.toml");
    let text = fs::read_to_string(&file).unwrap();
    fs::remove_file(&file).unwrap();
    let why = only_refusal(world.pr(&world.code_listing(&json!([]))));
    assert_eq!(
        why,
        format!(
            "cannot read the project registry (no registry at {}), so the pr report logged nothing",
            file.display()
        )
    );
    fs::write(&file, text.replace("[proj]", "[proj")).unwrap();
    let why = only_refusal(world.pr(&world.code_listing(&json!([]))));
    assert!(
        why.starts_with(&format!(
            "cannot read the project registry ({}: not valid TOML at line 1, column ",
            file.display()
        )) && why.ends_with("), so the pr report logged nothing"),
        "{why}"
    );
}

#[test]
fn a_pr_of_a_task_whose_project_the_registry_lacks_is_refused_naming_the_known_ones() {
    let world = World::new();
    let file = world.root.join("team/projects.toml");
    let text = fs::read_to_string(&file).unwrap();
    fs::write(&file, text.replace("[proj]", "[other]")).unwrap();
    let why = only_refusal(world.pr(&world.code_listing(&json!([]))));
    assert_eq!(
        why,
        "cannot read proj's repo (unknown project 'proj'; known: other), so the pr report logged nothing"
    );
}

#[test]
fn a_pr_in_a_repo_the_registry_gives_another_project_is_refused_naming_each_repo() {
    let world = World::new();
    let file = world.root.join("team/projects.toml");
    let text = fs::read_to_string(&file).unwrap();
    fs::write(&file, text.replace("owner/proj", "owner/elsewhere")).unwrap();
    let why = only_refusal(world.pr(&world.code_listing(&json!([]))));
    assert!(
        why.contains("is in no repo of T7's projects: proj (owner/elsewhere)"),
        "{why}"
    );
}

#[test]
fn a_pr_with_a_ticket_whose_file_is_missing_is_refused() {
    let world = World::new();
    let ticket = world.listed("03", "ready");
    let file = ticket["file"].as_str().unwrap().to_owned();
    let why = only_refusal(world.pr(&world.code_listing(&json!([ticket]))));
    assert!(
        why.starts_with(&format!("teamd cannot read ticket 03's file {file} ("))
            && why.ends_with(
                "), so it cannot say whether its boxes are ticked; fix it, or report blocked with this"
            ),
        "{why}"
    );
}

#[test]
fn a_pr_with_a_ticket_whose_file_cannot_be_read_is_refused() {
    let world = World::new();
    let ticket = world.listed("03", "blocked");
    fs::create_dir(ticket["file"].as_str().unwrap()).unwrap();
    let why = only_refusal(world.pr(&world.code_listing(&json!([ticket]))));
    assert!(
        why.starts_with("teamd cannot read ticket 03's file "),
        "{why}"
    );
}

#[test]
fn a_pr_whose_ticket_list_renames_the_state_key_is_refused() {
    let world = World::new();
    world.ticket("01-slug", &["- [x] done"]);
    let mut ticket = world.listed("01", "done");
    let fields = ticket.as_object_mut().unwrap();
    let state = fields.remove("state").unwrap();
    fields.insert("status".to_owned(), state);
    let why = only_refusal(world.pr(&world.code_listing(&json!([ticket]))));
    assert!(
        refuses_the_ticket_list(&why) && why.contains("state"),
        "{why}"
    );
}

#[test]
fn a_pr_whose_ticket_list_has_an_unknown_state_is_refused() {
    let world = World::new();
    world.ticket("01-slug", &["- [x] done"]);
    let list = json!([world.listed("01", "merged")]);
    let why = only_refusal(world.pr(&world.code_listing(&list)));
    assert!(
        refuses_the_ticket_list(&why) && why.contains("merged"),
        "{why}"
    );
}

#[test]
fn a_pr_reads_no_file_of_a_ticket_it_would_not_carry() {
    let world = World::new();
    world.ticket("01-slug", &["- [x] done"]);
    let mut later_phase = world.listed("05", "ready");
    later_phase["phase"] = json!(2);
    let mut other_project = world.listed("06", "ready");
    other_project["project"] = json!("other");
    let list = json!([
        world.listed("01", "waiting"),
        world.listed("02", "done"),
        world.listed("03", "built"),
        world.listed("04", "running"),
        later_phase,
        other_project,
    ]);
    let events = world.pr(&world.code_listing(&list)).unwrap();
    let carried: Vec<&str> = events
        .iter()
        .filter(|event| event["event"] == "ticket-done")
        .map(|event| event["ticket"].as_str().unwrap())
        .collect();
    assert_eq!(carried, ["01"]);
}

#[test]
fn a_pr_carries_a_ticket_whose_only_open_box_is_inside_a_code_fence_and_none_with_one_outside() {
    let world = World::new();
    world.ticket("01-slug", &["- [x] done", "```", "- [ ] quoted", "```"]);
    world.ticket("02-slug", &["~~~", "- [ ] quoted", "~~~", "- [ ] not done"]);
    world.ticket("03-slug", &["```one line```", "- [ ] not done"]);
    world.ticket("04-slug", &["````", "```", "- [ ] quoted", "```", "````"]);
    world.ticket("05-slug", &["```", "```bash", "- [ ] quoted", "```"]);
    let list = json!([
        world.listed("01", "ready"),
        world.listed("02", "ready"),
        world.listed("03", "ready"),
        world.listed("04", "ready"),
        world.listed("05", "ready"),
    ]);
    let events = world.pr(&world.code_listing(&list)).unwrap();
    let carried: Vec<&str> = events
        .iter()
        .filter(|event| event["event"] == "ticket-done")
        .map(|event| event["ticket"].as_str().unwrap())
        .collect();
    assert_eq!(carried, ["01", "04", "05"]);
}

#[test]
fn a_pr_with_no_script_to_start_is_answered_later_as_unavailable_and_logs_nothing() {
    let world = World::new();
    let before = world.ledger();
    let answer = world.pr(&world.root.join("no-code"));
    let Err(Unlogged::Later(error)) = answer else {
        panic!("{answer:?}");
    };
    assert_eq!(error.class, Class::Unavailable, "{error}");
    assert_eq!(world.ledger(), before);
}

#[test]
fn a_pr_whose_ledger_cannot_be_read_is_answered_later_as_unavailable() {
    let world = World::new();
    let ledger = world.home().join("ledger.jsonl");
    fs::remove_file(&ledger).unwrap();
    fs::create_dir(&ledger).unwrap();
    let answer = world.pr(&code());
    let Err(Unlogged::Later(error)) = answer else {
        panic!("{answer:?}");
    };
    assert_eq!(error.class, Class::Unavailable, "{error}");
}
