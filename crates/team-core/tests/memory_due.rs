#![cfg(test)]

use std::path::Path;

use jiff::civil::Date;
use serde_json::{Value, json};
use team_core::memory::due::{self, Call, End, State};
use team_core::memory::gather::{Facts, Gathered};
use team_core::queue;
use team_core::replay::Replay;
use team_model::error::{Class, Error};
use team_model::ids::BodyHash;
use team_model::registry::Registry;
use team_platform::fake::FakePlatform;

const START: &str = "2026-12-01T09:00:00Z";
const NOW: &str = "2026-12-23T12:00:00Z";

const PROJECTS: &str = r#"[proj]
repo = "owner/proj"
path = "projects/proj"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[proj.pool]
provider = "git"

[agent-team]
repo = "owner/agent-team"
path = "projects/agent-team"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[agent-team.pool]
provider = "git"

[other]
repo = "owner/other"
path = "projects/other"
base = "dev"
delivery = "direct-pr"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[other.pool]
provider = "git"
"#;

struct Ledger(Replay);

impl Ledger {
    fn new() -> Ledger {
        Ledger(Replay::empty())
    }

    fn event(&mut self, task: &str, event: &str, ts: &str, fields: &Value) {
        let mut line = json!({"ts": ts, "task": task, "event": event});
        line.as_object_mut()
            .expect("an object")
            .extend(fields.as_object().expect("the fields").clone());
        self.0
            .fold_line(line.to_string().as_bytes())
            .expect("the line folds");
    }

    fn opened(&mut self, task: &str, project: &str, path: &str, ts: &str) {
        self.event(
            task,
            "opened",
            ts,
            &json!({
                "project": project, "path": path, "type": "feat", "title": "X",
                "branch": format!("feat/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
                "worktree": format!("/w/{task}"),
            }),
        );
    }

    fn merged(&mut self, task: &str, left: &[u64]) {
        self.event(
            task,
            "merged",
            START,
            &json!({"url": "https://github.com/owner/proj/pull/1", "phases_left": left}),
        );
    }

    fn closed(&mut self, task: &str, ts: &str) {
        self.event(task, "closed", ts, &json!({}));
    }

    fn launched(&mut self, task: &str, ts: &str) {
        self.event(
            task,
            "launch",
            ts,
            &json!({
                "role": "planner", "session": "s1", "worktree": format!("/w/{task}"), "toolkits": [],
            }),
        );
    }

    fn done(&mut self, task: &str, role: &str, ts: &str) {
        self.event(task, "done", ts, &json!({"role": role, "session": "s1"}));
    }

    fn asked(&mut self, task: &str, ts: &str) {
        self.event(
            task,
            "asked",
            ts,
            &json!({"id": format!("{task}-q"), "text": "which?"}),
        );
    }

    fn review(&mut self, task: &str, project: &str, ts: &str) {
        self.opened(task, project, "memory-review", ts);
    }

    fn rule(&mut self, proposal: &str, project: &str, ts: &str, body: &str) {
        self.event(
            "team",
            "proposal-proposed",
            ts,
            &json!({
                "proposal": proposal, "kind": "rule", "project": project, "summary": proposal,
                "priority": 3, "size": "S", "body": BodyHash::of(body.as_bytes()),
            }),
        );
    }

    fn until(&self, text: &str) -> End {
        queue::until(&self.0, text, today())
    }
}

fn today() -> Date {
    "2026-12-23".parse().expect("a day")
}

struct Home {
    root: tempfile::TempDir,
    platform: FakePlatform,
}

impl Home {
    fn new() -> Home {
        let root = tempfile::TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        Home { root, platform }
    }

    fn write(&self, path: &str, text: &str) {
        let path = self.root.path().join(path);
        std::fs::create_dir_all(path.parent().expect("a directory")).expect("the directory");
        std::fs::write(path, text).expect("the file");
    }

    fn memory(&self, directory: &str, name: &str, keys: &str) {
        self.write(
            &format!("memory/{directory}/{name}.md"),
            &format!(
                "---\nname: {name}\ndescription: a lesson\nmetadata:\n  type: project\n{keys}---\n\nA body.\n"
            ),
        );
    }

    fn gather(&self, ledger: &Ledger, project: &str) -> Result<Gathered, Error> {
        let registry = Registry::parse(Path::new("projects.toml"), PROJECTS).expect("the registry");
        Facts {
            platform: &self.platform,
            home: self.root.path(),
            registry: &registry,
            replay: &ledger.0,
            now: NOW.parse().expect("a time"),
        }
        .gather(project)
    }
}

fn reasons(gathered: &Gathered) -> Vec<(String, String)> {
    gathered
        .project
        .memories
        .iter()
        .map(|memory| {
            let state = match &memory.state {
                State::Asked => "asked".to_owned(),
                State::NotDue => "not due".to_owned(),
                State::Due(reason) => reason.to_string(),
            };
            (format!("{}/{}", memory.directory, memory.name), state)
        })
        .collect()
}

#[test]
fn an_until_is_judged_as_the_queue_judges_an_after() {
    let mut ledger = Ledger::new();
    for task in ["T1", "T2", "T3", "T4"] {
        ledger.opened(task, "proj", "feature", START);
    }
    ledger.opened("T5", "proj", "research", START);
    ledger.merged("T2", &[]);
    ledger.closed("T2", START);
    ledger.closed("T3", START);
    ledger.merged("T4", &[2]);
    ledger.closed("T5", START);
    for (text, end) in [
        ("2026-12-23", End::Met),
        ("2026-12-24", End::NotYet),
        ("T1 merged", End::NotYet),
        ("T1 closed", End::NotYet),
        ("T1 phase 1 merged", End::NotYet),
        ("T2 merged", End::Met),
        ("T2 closed", End::Met),
        ("T3 closed", End::Met),
        ("T3 merged", End::Unreadable),
        ("T3 phase 1 merged", End::Unreadable),
        ("T4 phase 1 merged", End::Met),
        ("T4 phase 2 merged", End::NotYet),
        ("T5 merged", End::Unreadable),
        ("T9 merged", End::Unreadable),
        ("T9 closed", End::Unreadable),
        ("some-proposal", End::Unreadable),
        ("T2 mergd", End::Unreadable),
        ("2026-02-30", End::Unreadable),
        ("", End::Unreadable),
    ] {
        assert_eq!(ledger.until(text), end, "{text}");
    }
}

#[test]
fn a_project_answers_for_its_own_directory_and_the_team_for_every_one_no_project_owns() {
    let home = Home::new();
    let ledger = Ledger::new();
    for directory in ["agent-team", "assistant", "coordinator", "proj", "stray"] {
        home.memory(directory, "one", "");
    }
    home.write("memory/proj/MEMORY.md", "- [One](one.md)\n");
    home.write("memory/proj/topic-ci.md", "no front matter\n");
    home.write("memory/Not A Name/one.md", "");
    let proj = home.gather(&ledger, "proj").expect("gathered");
    assert_eq!(proj.directories, ["proj"]);
    assert!(!proj.project.own);
    assert_eq!(
        reasons(&proj),
        [("proj/one".to_owned(), "never-checked".to_owned())]
    );
    let own = home.gather(&ledger, "agent-team").expect("gathered");
    assert_eq!(
        own.directories,
        ["agent-team", "assistant", "coordinator", "stray"]
    );
    assert!(own.project.own);
    assert_eq!(own.project.memories.len(), 4);
    let other = home.gather(&ledger, "other").expect("gathered");
    assert_eq!(other.directories, ["other"]);
    assert_eq!(other.project.memories, []);
}

#[test]
fn a_memory_is_due_by_its_until_and_waits_while_the_task_its_asked_names_is_open() {
    let home = Home::new();
    let mut ledger = Ledger::new();
    for task in ["T1", "T2", "T3"] {
        ledger.opened(task, "proj", "feature", START);
    }
    ledger.merged("T2", &[]);
    ledger.closed("T2", START);
    ledger.closed("T3", START);
    for (name, keys) in [
        ("a-past-day", "  until: 2026-12-22\n"),
        ("b-merged", "  until: T2 merged\n"),
        ("c-closed", "  until: T3 closed\n"),
        ("d-future-day", "  until: 2027-01-02\n"),
        ("e-open-task", "  until: T1 merged\n"),
        ("f-typo", "  until: T2 mergd\n"),
        ("g-no-task", "  until: T9 closed\n"),
        ("h-proposal", "  until: some-proposal\n"),
        ("i-unmerged", "  until: T3 merged\n"),
        ("j-asked-open", "  until: T2 merged\n  asked: T1\n"),
        ("k-asked-closed", "  until: T2 merged\n  asked: T3\n"),
    ] {
        home.memory("proj", name, keys);
    }
    let gathered = home.gather(&ledger, "proj").expect("gathered");
    let reasons = reasons(&gathered);
    let shown: Vec<(&str, &str)> = reasons
        .iter()
        .map(|(name, state)| (name.trim_start_matches("proj/"), state.as_str()))
        .collect();
    assert_eq!(
        shown,
        [
            ("a-past-day", "ended"),
            ("b-merged", "ended"),
            ("c-closed", "ended"),
            ("d-future-day", "never-checked"),
            ("e-open-task", "never-checked"),
            ("f-typo", "until-unreadable"),
            ("g-no-task", "until-unreadable"),
            ("h-proposal", "until-unreadable"),
            ("i-unmerged", "until-unreadable"),
            ("j-asked-open", "asked"),
            ("k-asked-closed", "ended"),
        ]
    );
    let list = gathered.project.list(today(), 120);
    assert!(!list.contains("j-asked-open"), "{list}");
    assert!(list.contains("\tended; asked in T3\n"), "{list}");
}

#[test]
fn a_file_that_cannot_be_read_and_one_with_broken_front_matter_are_unreadable() {
    let home = Home::new();
    home.write("memory/proj/broken.md", "---\nname: broken\nno end\n");
    home.memory("proj", "shut", "");
    home.platform
        .fail_next_read(&home.root.path().join("memory/proj/shut.md"));
    let gathered = home.gather(&Ledger::new(), "proj").expect("gathered");
    assert_eq!(
        reasons(&gathered),
        [
            ("proj/broken".to_owned(), "unreadable".to_owned()),
            ("proj/shut".to_owned(), "unreadable".to_owned())
        ]
    );
}

#[test]
fn a_memory_directory_that_leads_nowhere_and_an_unknown_project_are_each_an_error() {
    let home = Home::new();
    let unknown = home
        .gather(&Ledger::new(), "nope")
        .expect_err("not registered");
    assert_eq!(unknown.class, Class::Refused);
    assert_eq!(
        unknown.to_string(),
        "unknown project 'nope'; known: proj, agent-team, other"
    );
    std::os::unix::fs::symlink("nowhere", home.root.path().join("memory")).expect("the link");
    for project in ["proj", "agent-team"] {
        let dead = home
            .gather(&Ledger::new(), project)
            .expect_err("a dead link");
        assert_eq!(dead.class, Class::Unavailable, "{dead}");
    }
    std::fs::remove_file(home.root.path().join("memory")).expect("the link goes");
    home.memory("other", "one", "");
    std::os::unix::fs::symlink("nowhere", home.root.path().join("memory/proj")).expect("the link");
    let dead = home
        .gather(&Ledger::new(), "proj")
        .expect_err("a dead link");
    assert_eq!(dead.class, Class::Unavailable, "{dead}");
}

#[test]
fn a_waiting_rule_is_one_still_proposed_with_its_days_and_its_latest_body() {
    let home = Home::new();
    let mut ledger = Ledger::new();
    ledger.rule("old", "proj", "2026-12-16T12:00:00Z", "first");
    ledger.rule("young", "proj", "2026-12-16T12:00:01Z", "young");
    ledger.rule("dropped", "proj", START, "dropped");
    ledger.rule("elsewhere", "other", START, "elsewhere");
    let team = |event: &str, fields: &Value, ledger: &mut Ledger| {
        ledger.event("team", event, NOW, fields);
    };
    team(
        "proposal-amended",
        &json!({"proposal": "old", "body": BodyHash::of(b"second")}),
        &mut ledger,
    );
    team(
        "proposal-amended",
        &json!({"proposal": "old", "summary": "a rule"}),
        &mut ledger,
    );
    team(
        "proposal-proposed",
        &json!({
            "proposal": "work", "kind": "work", "project": "proj", "summary": "work",
            "priority": 3, "size": "S", "body": BodyHash::of(b"work"),
        }),
        &mut ledger,
    );
    team(
        "proposal-dropped",
        &json!({"proposal": "dropped", "by": "coordinator", "reason": "no"}),
        &mut ledger,
    );
    let rules = home
        .gather(&ledger, "proj")
        .expect("gathered")
        .project
        .rules;
    let shown: Vec<(&str, &str, i64, &BodyHash)> = rules
        .iter()
        .map(|rule| {
            (
                rule.id.as_str(),
                rule.summary.as_str(),
                rule.days,
                &rule.body,
            )
        })
        .collect();
    assert_eq!(
        shown,
        [
            ("old", "a rule", 7, &BodyHash::of(b"second")),
            ("young", "young", 6, &BodyHash::of(b"young")),
        ]
    );
}

#[test]
fn a_review_counts_while_open_or_once_closed_after_its_planners_done() {
    let home = Home::new();
    let mut ledger = Ledger::new();
    let last = |ledger: &Ledger| {
        let project = home.gather(ledger, "proj").expect("gathered").project;
        let task = |review: Option<&due::Review>| review.map(|review| review.task.to_string());
        (
            task(project.last_review()),
            task(project.previous_review()),
            task(project.last_standing_read()),
        )
    };
    let t = |task: &str| Some(task.to_owned());
    ledger.review("T1", "proj", START);
    ledger.closed("T1", START);
    ledger.review("T2", "proj", START);
    ledger.launched("T2", START);
    ledger.done("T2", "builder", START);
    ledger.closed("T2", START);
    ledger.review("T3", "other", START);
    ledger.opened("T4", "proj", "research", START);
    assert_eq!(last(&ledger), (None, None, None));
    ledger.review("T5", "proj", START);
    assert_eq!(last(&ledger), (t("T5"), None, t("T5")));
    ledger.launched("T5", START);
    ledger.done("T5", "planner", START);
    ledger.closed("T5", START);
    assert_eq!(last(&ledger), (t("T5"), t("T5"), t("T5")));
    ledger.review("T6", "proj", START);
    ledger.asked("T6", START);
    assert_eq!(last(&ledger), (t("T6"), t("T5"), t("T5")));
}

#[test]
fn a_review_that_waits_on_no_ask_holds_the_next_one_back_though_a_newer_one_waits() {
    let home = Home::new();
    home.memory("proj", "past", "  until: 2026-12-22\n");
    let mut ledger = Ledger::new();
    let call = |ledger: &Ledger| {
        home.gather(ledger, "proj")
            .expect("gathered")
            .project
            .answer(today())
            .call
    };
    ledger.review("T2", "proj", START);
    ledger.review("T1", "proj", START);
    ledger.asked("T1", START);
    assert_eq!(call(&ledger), Call::Open("T2".parse().expect("a task")));
    ledger.event(
        "T2",
        "held",
        START,
        &json!({"reason": "the machine is full"}),
    );
    assert_eq!(call(&ledger), Call::Open("T2".parse().expect("a task")));
    ledger.asked("T2", START);
    assert!(matches!(call(&ledger), Call::Due(_)));
}

#[test]
fn an_open_review_names_its_project_and_no_other_task_does() {
    let mut ledger = Ledger::new();
    ledger.review("T1", "proj", START);
    ledger.review("T2", "proj", START);
    ledger.opened("T3", "proj", "full", START);
    ledger.asked("T1", START);
    ledger.event("T2", "closed", START, &json!({"outcome": "done"}));
    let project = |task: &str| queue::open_review(&ledger.0, &task.parse().expect("a task"));
    assert_eq!(project("T1"), Some("proj"));
    assert_eq!(project("T2"), None);
    assert_eq!(project("T3"), None);
    assert_eq!(project("T4"), None);
}

#[test]
fn reviews_opened_on_the_same_day_are_in_the_ledgers_order() {
    let home = Home::new();
    let mut ledger = Ledger::new();
    for task in ["T9", "T10", "T8"] {
        ledger.review(task, "proj", START);
    }
    let project = home.gather(&ledger, "proj").expect("gathered").project;
    let tasks: Vec<&str> = project
        .reviews
        .iter()
        .map(|review| review.task.as_str())
        .collect();
    assert_eq!(tasks, ["T9", "T10", "T8"]);
    assert_eq!(
        project.last_review().map(|review| review.task.as_str()),
        Some("T8")
    );
}
