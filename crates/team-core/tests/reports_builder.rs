#![cfg(test)]
#![cfg(target_os = "linux")]

mod common;

use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};
use team_core::reports::{Context, Logged, Sender, events};
use team_model::ids::TaskId;
use team_model::report::Body;
use team_platform::paths::Environment;
use team_platform_linux::LinuxPlatform;
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, Pr, PrState, RateLimit};

const HEAD: &str = "0123456789abcdef0123456789abcdef01234567";
const URL: &str = "https://github.com/owner/proj/pull/12";

fn task() -> TaskId {
    TaskId::new("T7").unwrap()
}

fn builder() -> Sender {
    Sender {
        role: "builder".to_owned(),
        session: "b0000001".to_owned(),
    }
}

fn reviewer() -> Sender {
    Sender {
        role: "reviewer".to_owned(),
        session: "r0000001".to_owned(),
    }
}

fn body(kind: &str, fields: &Value) -> Body {
    serde_json::from_value(json!({"kind": kind, "fields": fields})).unwrap()
}

fn logged(sender: &Sender, kind: &str, fields: Value) -> Vec<Value> {
    common::with_context(|context| events(context, &task(), sender, &body(kind, &fields)))
        .unwrap()
        .events
}

fn refused(sender: &Sender, kind: &str, fields: Value) -> Vec<String> {
    common::with_context(|context| events(context, &task(), sender, &body(kind, &fields)))
        .unwrap_err()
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

    fn rust(&self, sender: &Sender, body: &Body, github: &Value) -> Result<Logged, Vec<String>> {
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
        let platform = LinuxPlatform::new(Environment::inside(&self.root));
        let home = self.home();
        let code = code();
        events(
            &Context {
                platform: &platform,
                home: &home,
                code: &code,
                vcs: &vcs,
            },
            &task(),
            sender,
            body,
        )
    }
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
            assert_eq!(rust, Err(expected), "{name}");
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
            assert_eq!(
                rust,
                Ok(Logged {
                    events: expected,
                    problems: Vec::new()
                }),
                "{name}"
            );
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
fn the_builders_kinds_refuse_any_other_sender() {
    for (kind, fields) in [
        (
            "ticket-done",
            json!({"ticket": "03", "commits": ["abc1234"]}),
        ),
        ("review-ready", json!({"sha": "abc1234"})),
        (
            "merged-base",
            json!({"base": "dev", "sha": "abc1234", "conflicts": []}),
        ),
    ] {
        assert_eq!(
            refused(&reviewer(), kind, fields),
            [format!(
                "the {kind} report is a builder's, but its sender is a reviewer (r0000001)"
            )]
        );
    }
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
fn a_pr_github_cannot_be_reached_for_is_refused_as_unavailable_and_logs_nothing() {
    let world = World::new();
    let before = fs::read_to_string(world.home().join("ledger.jsonl")).unwrap();
    let problems = world
        .rust(
            &builder(),
            &body("pr", &json!({"url": URL})),
            &json!("unreachable"),
        )
        .unwrap_err();
    assert_eq!(problems.len(), 1);
    assert!(
        problems[0].starts_with("GitHub is out of reach (")
            && problems[0].ends_with(&format!(
                "so the pr report of {URL} logged nothing; report it again"
            )),
        "{problems:?}"
    );
    assert_eq!(
        fs::read_to_string(world.home().join("ledger.jsonl")).unwrap(),
        before
    );
}

#[test]
fn a_pr_carries_no_ticket_when_team_tickets_cannot_read_them() {
    let world = World::new();
    fs::write(
        world.root.join("w/proj/.scratch/task/tickets/1-bad.md"),
        "no number\n",
    )
    .unwrap();
    let logged = world
        .rust(
            &builder(),
            &body("pr", &json!({"url": URL})),
            &json!({"head": HEAD, "branch": "feat/T7-x"}),
        )
        .unwrap();
    assert_eq!(
        logged.events,
        [json!({"task": "T7", "event": "pr", "url": URL, "head": HEAD})]
    );
    assert_eq!(logged.problems.len(), 1, "{:?}", logged.problems);
    assert!(
        logged.problems[0].starts_with("teamd cannot read T7's tickets (team-tickets: ")
            && logged.problems[0].ends_with("), so its PR carries no ticket"),
        "{:?}",
        logged.problems
    );
}
