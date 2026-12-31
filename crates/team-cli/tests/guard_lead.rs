#![cfg(test)]
#![cfg(unix)]

use std::fs::File;
use std::io::Write;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::time::{Duration, Instant};

use serde_json::{Value, json};

const HELPER: &str = "lead:helper";
const LEAD_WRITES: &str = "Blocked: the lead writes no code; give this change to a helper (Agent, subagent_type lead:helper)";

struct Fixture {
    _root: tempfile::TempDir,
    at: PathBuf,
}

impl Fixture {
    fn new() -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        let at = root.path().canonicalize().expect("a real path");
        let fixture = Self { _root: root, at };
        for dir in [
            "user/.local/state/agent-team",
            "records",
            "tmp",
            "repo",
            "confine",
        ] {
            std::fs::create_dir_all(fixture.path(dir)).expect("dir");
        }
        fixture.git("repo", &["init", "--quiet", "--initial-branch=dev"]);
        fixture.write("repo/kept.txt", "kept\n");
        fixture.write("repo/shared.txt", "shared\n");
        fixture.write("repo/gone.txt", "gone\n");
        fixture.write("repo/.gitignore", "/target/\n/.scratch/\n*.log\n");
        fixture.git("repo", &["add", "."]);
        fixture.commit("repo");
        let work = fixture.path("work");
        fixture.git(
            "repo",
            &["worktree", "add", "--quiet", work.to_str().expect("utf-8")],
        );
        for dir in ["work/.scratch", "work/target", "work/src"] {
            std::fs::create_dir_all(fixture.path(dir)).expect("dir");
        }
        fixture.write("work/target/built", "built\n");
        fixture.write("work/run.log", "a line\n");
        std::fs::create_dir(fixture.path("confine/calls")).expect("calls");
        std::fs::set_permissions(
            fixture.path("confine/calls"),
            std::fs::Permissions::from_mode(0o700),
        )
        .expect("private");
        fixture.write("confine/session.json", &fixture.session().to_string());
        fixture
    }

    fn session(&self) -> Value {
        json!({
            "version": 1,
            "task": "T1",
            "home": self.path("user"),
            "kept": [self.path("records")],
            "worktree": self.path("work"),
            "git_dir": self.path("repo/.git"),
            "session_tmp": self.path("tmp"),
            "shell": "/bin/bash",
            "role": "lead",
            "writes": self.leads_writes(),
            "env": {"GH_CONFIG_DIR": "/x/gh", "GH_TOKEN": "not-a-token", "KEPT": "1"},
            "calls": true,
            "session": "0a1b2c",
        })
    }

    fn leads_writes(&self) -> Vec<Value> {
        vec![dir(&self.path("work/.scratch")), dir(&self.path("tmp"))]
    }

    fn path(&self, name: &str) -> PathBuf {
        self.at.join(name)
    }

    fn name(&self, name: &str) -> String {
        self.path(name).to_str().expect("utf-8").to_owned()
    }

    fn write(&self, name: &str, text: &str) {
        std::fs::write(self.path(name), text).expect("written");
    }

    fn git(&self, directory: &str, words: &[&str]) {
        let ended = Command::new("git")
            .arg("-C")
            .arg(self.path(directory))
            .args(["-c", "user.name=t", "-c", "user.email=t@example.invalid"])
            .args(words)
            .env("HOME", self.path("user"))
            .status()
            .expect("git runs");
        assert!(ended.success(), "git {words:?}");
    }

    fn commit(&self, directory: &str) {
        self.git(directory, &["commit", "--quiet", "-m", "a commit"]);
    }

    fn start(&self, input: &str) -> Child {
        let mut child = Command::new(env!("CARGO_BIN_EXE_team"))
            .args(["guard", "lead", "--dir"])
            .arg(self.path("confine"))
            .args(["--prompt", "/launch/prompt.md"])
            .env("HOME", self.path("user"))
            .env("TEAM_HOME", self.path("records"))
            .env("TMPDIR", self.path("tmp"))
            .env("TEAM_GUARD_REPORT", self.path("report.jsonl"))
            .env_remove("XDG_RUNTIME_DIR")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .expect("team runs");
        let written = child
            .stdin
            .take()
            .expect("stdin")
            .write_all(input.as_bytes());
        if let Err(error) = written {
            assert_eq!(
                error.kind(),
                std::io::ErrorKind::BrokenPipe,
                "input written"
            );
        }
        child
    }

    fn run(&self, input: &str) -> Answer {
        Answer::of(self.start(input).wait_with_output().expect("team ends"))
    }

    fn hook(&self, event: &str, who: Who<'_>, id: &str, tool: &str, input: &Value) -> Answer {
        self.run(&self.input(event, who, id, tool, input))
    }

    fn input(&self, event: &str, who: Who<'_>, id: &str, tool: &str, input: &Value) -> String {
        let mut value = json!({
            "session_id": "s",
            "hook_event_name": event,
            "cwd": self.path("work"),
            "tool_name": tool,
            "tool_input": input,
            "tool_use_id": id,
        });
        who.name_in(&mut value);
        value.to_string()
    }

    fn before(&self, who: Who<'_>, tool: &str, input: &Value) -> Answer {
        self.hook("PreToolUse", who, "toolu_1", tool, input)
    }

    fn edit(&self, who: Who<'_>, name: &str) -> Answer {
        self.before(who, "Edit", &json!({"file_path": self.path(name)}))
    }

    fn subagent(&self, event: &str, who: Who<'_>) -> Answer {
        let mut value = json!({"hook_event_name": event, "cwd": self.path("work")});
        who.name_in(&mut value);
        self.run(&value.to_string())
    }

    fn begin(&self, id: &str) {
        let answer = self.subagent("SubagentStart", Who::Helper(id));
        assert_eq!(answer.code, Some(0), "{answer:?}");
    }

    fn stop(&self, id: &str) {
        self.subagent("SubagentStop", Who::Helper(id)).passes();
    }

    fn task_stop(&self, id: &str) {
        self.hook(
            "PostToolUse",
            Who::Lead,
            "toolu_stop",
            "TaskStop",
            &json!({"task_id": id}),
        )
        .passes();
    }

    fn shell(&self, id: &str, call: &str, input: &Value) -> Answer {
        self.hook("PreToolUse", Who::Helper(id), call, "Bash", input)
    }

    #[track_caller]
    fn granted(&self, id: &str, call: &str) {
        let answer = self.shell(id, call, &json!({"command": "true"}));
        assert_eq!(answer.code, Some(0), "{answer:?}");
    }

    fn returned(&self, id: &str, call: &str) {
        self.hook(
            "PostToolUse",
            Who::Helper(id),
            call,
            "Bash",
            &json!({"command": "true"}),
        )
        .passes();
    }

    fn lock(&self, call: &str) -> File {
        let lock = File::open(self.path(&format!("confine/calls/{call}.lock"))).expect("a lock");
        lock.lock_shared().expect("held");
        lock
    }

    fn call_file(&self, call: &str) -> Value {
        let text = std::fs::read(self.path(&format!("confine/calls/{call}.json"))).expect("a call");
        serde_json::from_slice(&text).expect("json")
    }

    fn calls(&self) -> Vec<String> {
        let mut names: Vec<String> = std::fs::read_dir(self.path("confine/calls"))
            .expect("calls")
            .map(|entry| entry.expect("an entry").file_name())
            .map(|name| name.into_string().expect("utf-8"))
            .collect();
        names.sort();
        names
    }

    fn holds(&self, id: &str, name: &str) -> String {
        let path = self.name(name);
        format!(
            "Blocked: helper {id} holds {path} until it ends; work on another file, or tell the lead. The lead frees it with TaskStop {id}, or, if {id} has ended, with a message to it, so that it ends again"
        )
    }
}

const WHOLE_A1: &str = "Blocked: helper a1 holds the whole tree until its shell call ends; wait for it, or tell the lead. The lead frees it with TaskStop a1, or, if a1 has ended, with a message to it, so that it ends again";
const LEFT_A1: &str =
    "Blocked: a process that helper a1 left running still has the whole tree; have it ended";
const A1: Who<'static> = Who::Helper("a1");
const A2: Who<'static> = Who::Helper("a2");

fn a_clock_tick() {
    std::thread::sleep(Duration::from_millis(20));
}

fn dir(path: &Path) -> Value {
    json!({"kind": "dir", "path": path})
}

#[derive(Clone, Copy)]
enum Who<'a> {
    Lead,
    Helper(&'a str),
    Subagent(&'a str, Option<&'a str>),
}

impl Who<'_> {
    fn name_in(self, value: &mut Value) {
        let (id, kind) = match self {
            Who::Lead => return,
            Who::Helper(id) => (id, Some(HELPER)),
            Who::Subagent(id, kind) => (id, kind),
        };
        value["agent_id"] = json!(id);
        if let Some(kind) = kind {
            value["agent_type"] = json!(kind);
        }
    }
}

#[derive(Debug)]
struct Answer {
    code: Option<i32>,
    stdout: String,
    stderr: String,
}

impl Answer {
    fn of(output: Output) -> Self {
        Self {
            code: output.status.code(),
            stdout: String::from_utf8(output.stdout).expect("utf-8"),
            stderr: String::from_utf8(output.stderr).expect("utf-8"),
        }
    }

    #[track_caller]
    fn changed(&self) -> Value {
        assert_eq!((self.code, self.stderr.as_str()), (Some(0), ""), "{self:?}");
        let answer: Value = serde_json::from_str(&self.stdout).expect("json");
        assert_eq!(answer["hookSpecificOutput"]["hookEventName"], "PreToolUse");
        answer["hookSpecificOutput"]["updatedInput"].clone()
    }

    #[track_caller]
    fn passes(&self) {
        assert_eq!(
            (self.code, self.stdout.as_str(), self.stderr.as_str()),
            (Some(0), "", "")
        );
    }

    #[track_caller]
    fn refuses(&self, said: &str) {
        assert_eq!(self.code, Some(2), "{self:?}");
        assert_eq!(self.stdout, "");
        assert_eq!(self.stderr.lines().next(), Some(said), "{self:?}");
    }

    #[track_caller]
    fn refuses_holding(&self, part: &str) {
        assert_eq!(self.code, Some(2), "{self:?}");
        assert_eq!(self.stdout, "");
        assert!(self.stderr.starts_with("Blocked: "), "{self:?}");
        assert!(self.stderr.contains(part), "{part} in {self:?}");
    }
}

#[test]
fn the_lead_writes_only_under_scratch_with_links_resolved() {
    let fixture = Fixture::new();
    symlink(fixture.path("work/src"), fixture.path("work/.scratch/out")).expect("link");
    symlink(
        fixture.path("work/none"),
        fixture.path("work/.scratch/dangling"),
    )
    .expect("link");
    for name in [
        "work/.scratch/plan.md",
        "work/.scratch/new/deep/plan.md",
        "work/src/../.scratch/plan.md",
    ] {
        fixture.edit(Who::Lead, name).passes();
    }
    for name in [
        "work/kept.txt",
        "work/src/new.rs",
        "work/.scratch/out/new.rs",
        "work/.scratch/../kept.txt",
        "work/.scratch",
        "repo/kept.txt",
        "confine/session.json",
    ] {
        fixture.edit(Who::Lead, name).refuses(LEAD_WRITES);
    }
    fixture
        .edit(Who::Lead, "work/.scratch/dangling")
        .refuses_holding("work/.scratch/dangling");
    for (tool, input) in [
        ("Write", json!({"file_path": "src/new.rs", "content": ""})),
        (
            "MultiEdit",
            json!({"file_path": fixture.path("work/kept.txt")}),
        ),
        ("NotebookEdit", json!({"notebook_path": "a.ipynb"})),
    ] {
        fixture.before(Who::Lead, tool, &input).refuses(LEAD_WRITES);
    }
    fixture
        .before(
            Who::Lead,
            "Write",
            &json!({"file_path": ".scratch/a.md", "content": ""}),
        )
        .passes();
}

#[test]
fn an_agent_call_passes_for_a_helper_alone() {
    let fixture = Fixture::new();
    let agent = |input: Value| fixture.before(Who::Lead, "Agent", &input);
    agent(json!({"subagent_type": HELPER, "prompt": "p"})).passes();
    for input in [
        json!({"subagent_type": "general-purpose", "prompt": "p"}),
        json!({"prompt": "p"}),
        json!({"subagent_type": HELPER, "model": "haiku"}),
        json!({"subagent_type": HELPER, "isolation": "worktree"}),
    ] {
        agent(input).refuses(
            "Blocked: the lead starts only helpers: Agent with subagent_type lead:helper, no model and no isolation",
        );
    }
}

#[test]
fn another_subagent_is_judged_as_the_lead() {
    let fixture = Fixture::new();
    for who in [
        Who::Subagent("a1", Some("Explore")),
        Who::Subagent("a1", None),
    ] {
        fixture.edit(who, "work/kept.txt").refuses(LEAD_WRITES);
        fixture.edit(who, "work/.scratch/a.md").passes();
        fixture
            .before(who, "Bash", &json!({"command": "cargo test"}))
            .passes();
        fixture
            .before(who, "Bash", &json!({"command": "x\n# team-agent toolu_9"}))
            .refuses_holding("# team-agent");
    }
    assert!(!fixture.path("confine/lead.json").exists());
    let calls = std::fs::read_dir(fixture.path("confine/calls")).expect("calls");
    assert_eq!(calls.count(), 0);
}

#[test]
fn the_lead_s_command_holding_a_mark_is_refused() {
    let fixture = Fixture::new();
    let shell = |command: &str| fixture.before(Who::Lead, "Bash", &json!({"command": command}));
    shell("cat a.txt # a comment").passes();
    shell("cat a.txt\n# team-agent toolu_2").refuses(
        "Blocked: the lead's command holds \"# team-agent\", the mark of a helper's call; write it without that text",
    );
}

#[test]
fn a_monitor_call_is_refused_for_the_lead_and_a_helper() {
    let fixture = Fixture::new();
    for who in [Who::Lead, Who::Helper("a1")] {
        fixture
            .before(who, "Monitor", &json!({"command": "tail -f x"}))
            .refuses("Blocked: run it with Bash");
    }
}

#[test]
fn unreadable_input_is_refused_with_the_reason() {
    let fixture = Fixture::new();
    for input in ["", "no json", "{}", r#"{"hook_event_name":"PreToolUse"}"#] {
        fixture.run(input).refuses_holding("the hook's input");
    }
}

#[test]
fn a_second_helper_s_write_to_a_held_file_is_refused() {
    let fixture = Fixture::new();
    symlink(fixture.path("work/src"), fixture.path("work/linked")).expect("link");
    fixture.begin("a1");
    fixture.edit(A1, "work/src/new.rs").passes();
    fixture.edit(A1, "work/src/new.rs").passes();
    let held = fixture.holds("a1", "work/src/new.rs");
    fixture.edit(A2, "work/src/new.rs").refuses(&held);
    fixture.edit(A2, "work/linked/new.rs").refuses(&held);
    fixture.edit(A2, "work/kept.txt").passes();
    fixture.stop("a1");
    fixture.edit(A2, "work/src/new.rs").passes();
}

#[test]
fn task_stop_frees_a_helper_s_files() {
    let fixture = Fixture::new();
    fixture.edit(A1, "work/kept.txt").passes();
    let held = fixture.holds("a1", "work/kept.txt");
    fixture
        .hook(
            "PostToolUse",
            A2,
            "toolu_stop",
            "TaskStop",
            &json!({"task_id": "a1"}),
        )
        .passes();
    fixture.edit(A2, "work/kept.txt").refuses(&held);
    fixture
        .hook(
            "PostToolUseFailure",
            Who::Lead,
            "toolu_stop",
            "TaskStop",
            &json!({"task_id": "a1"}),
        )
        .passes();
    fixture.edit(A2, "work/kept.txt").refuses(&held);
    fixture.task_stop("a1");
    fixture.edit(A2, "work/kept.txt").passes();
}

#[test]
fn two_processes_that_ask_for_one_file_give_one_pass_and_one_refusal() {
    let fixture = Fixture::new();
    for round in 0..8 {
        let name = format!("work/src/{round}.rs");
        let input = json!({"file_path": fixture.path(&name)});
        let asked: Vec<Child> = [A1, A2]
            .into_iter()
            .map(|who| fixture.start(&fixture.input("PreToolUse", who, "toolu_1", "Edit", &input)))
            .collect();
        let mut codes: Vec<Option<i32>> = asked
            .into_iter()
            .map(|child| Answer::of(child.wait_with_output().expect("ends")).code)
            .collect();
        codes.sort();
        assert_eq!(codes, [Some(0), Some(2)], "{name}");
    }
}

#[test]
fn a_helper_alone_gets_the_worktree_and_its_git_directory() {
    let fixture = Fixture::new();
    fixture.begin("a1");
    fixture.granted("a1", "toolu_a");
    let mut session = fixture.session();
    let mut writes = fixture.leads_writes();
    writes.push(dir(&fixture.path("work")));
    writes.push(dir(&fixture.path("repo/.git")));
    session["writes"] = json!(writes);
    let keys = session.as_object_mut().expect("an object");
    keys.remove("calls");
    keys["env"] = json!({"KEPT": "1"});
    assert_eq!(fixture.call_file("toolu_a"), session);
    for name in ["toolu_a.json", "toolu_a.lock"] {
        let path = fixture.path(&format!("confine/calls/{name}"));
        let mode = std::fs::metadata(path)
            .expect("a file")
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o600, "{name}");
    }
    let lock = std::fs::read(fixture.path("confine/calls/toolu_a.lock")).expect("a lock");
    assert!(lock.is_empty());
    fixture.returned("a1", "toolu_a");
    assert!(fixture.calls().is_empty(), "{:?}", fixture.calls());
}

#[test]
fn a_helper_beside_another_or_in_the_background_gets_its_files_and_the_ignored_directories() {
    let fixture = Fixture::new();
    fixture.edit(A1, "work/kept.txt").passes();
    fixture.edit(A1, "work/src/not-made-yet.rs").passes();
    symlink(fixture.path("user"), fixture.path("work/linked.log")).expect("link");
    std::fs::create_dir_all(fixture.path("work/src/logs")).expect("a directory");
    fixture.write("work/src/logs/only.log", "ignored\n");
    std::fs::create_dir_all(fixture.path("work/:(cache")).expect("a directory");
    fixture.write("work/:(cache/.gitignore", "*\n");
    let mut beside = fixture.leads_writes();
    beside.push(json!({"kind": "file", "path": fixture.path("work/kept.txt")}));
    beside.push(dir(&fixture.path("work/:(cache")));
    beside.push(dir(&fixture.path("work/target")));
    fixture
        .shell(
            "a1",
            "toolu_back",
            &json!({"command": "true", "run_in_background": true}),
        )
        .changed();
    assert_eq!(fixture.call_file("toolu_back")["writes"], json!(beside));
    fixture.begin("a2");
    fixture.granted("a1", "toolu_beside");
    assert_eq!(fixture.call_file("toolu_beside")["writes"], json!(beside));
    fixture.edit(A2, "work/shared.txt").passes();
}

#[test]
fn no_helper_writes_while_another_has_the_whole_tree() {
    let fixture = Fixture::new();
    fixture.granted("a1", "toolu_a");
    fixture.edit(A2, "work/shared.txt").refuses(WHOLE_A1);
    fixture.granted("a2", "toolu_b");
    assert_eq!(
        fixture.call_file("toolu_b")["writes"],
        json!(fixture.leads_writes())
    );
    fixture.returned("a2", "toolu_b");
    fixture.returned("a1", "toolu_a");
    fixture.edit(A2, "work/shared.txt").passes();
}

#[test]
fn a_process_left_running_keeps_its_helper_s_hold() {
    let fixture = Fixture::new();
    fixture.granted("a1", "toolu_a");
    let lock = fixture.lock("toolu_a");
    fixture.returned("a1", "toolu_a");
    fixture.edit(A2, "work/shared.txt").refuses(LEFT_A1);
    fixture.stop("a1");
    fixture.edit(A2, "work/shared.txt").refuses(LEFT_A1);
    fixture.granted("a2", "toolu_b");
    assert_eq!(
        fixture.call_file("toolu_b")["writes"],
        json!(fixture.leads_writes())
    );
    fixture.returned("a2", "toolu_b");
    drop(lock);
    fixture.edit(A2, "work/shared.txt").passes();
    assert!(fixture.calls().is_empty(), "{:?}", fixture.calls());
}

#[test]
fn a_process_left_running_beside_another_helper_keeps_its_files() {
    let fixture = Fixture::new();
    fixture.edit(A1, "work/kept.txt").passes();
    fixture.begin("a2");
    fixture.granted("a1", "toolu_a");
    let lock = fixture.lock("toolu_a");
    fixture.returned("a1", "toolu_a");
    fixture.stop("a1");
    let kept = fixture.name("work/kept.txt");
    fixture.edit(A2, "work/kept.txt").refuses(&format!(
        "Blocked: a process that helper a1 left running still has {kept}; have it ended"
    ));
    fixture.edit(A2, "work/shared.txt").passes();
    drop(lock);
    fixture.edit(A2, "work/kept.txt").passes();
}

#[test]
fn a_refusal_names_the_process_left_running() {
    let fixture = Fixture::new();
    let call_no_other_test_uses = format!("toolu_{}", std::process::id());
    fixture.granted("a1", &call_no_other_test_uses);
    let _lock = fixture.lock(&call_no_other_test_uses);
    fixture.returned("a1", &call_no_other_test_uses);
    fixture.write("confine/confine.py", "sleep 60 &\necho $! >\"$1\"\nwait\n");
    let named = fixture.path("tmp/child");
    let mut keeper = Command::new("sh")
        .arg(fixture.path("confine/confine.py"))
        .arg(&named)
        .arg(format!("true\n# team-agent {call_no_other_test_uses}"))
        .spawn()
        .expect("sh runs");
    let deadline = Instant::now() + Duration::from_secs(10);
    let child = loop {
        assert!(Instant::now() < deadline, "no child was named");
        let text = std::fs::read_to_string(&named).unwrap_or_default();
        if text.ends_with('\n') {
            break text.trim().to_owned();
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    let answer = fixture.edit(A2, "work/shared.txt");
    let ended = Command::new("kill").arg(&child).status().expect("kill");
    assert!(ended.success());
    keeper.wait().expect("the keeper ends");
    answer.refuses(&format!("{LEFT_A1} (process {child})"));
}

#[test]
fn a_file_changed_by_a_whole_tree_call_is_held() {
    let fixture = Fixture::new();
    fixture.write("work/loose.txt", "loose\n");
    a_clock_tick();
    fixture.granted("a1", "toolu_a");
    fixture.write("work/shared.txt", "changed\n");
    fixture.git("work", &["add", "shared.txt"]);
    fixture.commit("work");
    fixture.write("work/src/new.rs", "new\n");
    fixture.write("work/target/built", "again\n");
    std::fs::remove_file(fixture.path("work/gone.txt")).expect("removed");
    fixture.returned("a1", "toolu_a");
    for name in ["work/shared.txt", "work/src/new.rs", "work/gone.txt"] {
        fixture.edit(A2, name).refuses(&fixture.holds("a1", name));
    }
    for name in ["work/kept.txt", "work/loose.txt", "work/target/built"] {
        fixture.edit(A2, name).passes();
    }
}

#[test]
fn a_call_whose_end_could_not_be_saved_settles_the_next_time() {
    let fixture = Fixture::new();
    fixture.granted("a1", "toolu_a");
    a_clock_tick();
    fixture.write("work/shared.txt", "changed\n");
    let mode = |mode| {
        std::fs::set_permissions(
            fixture.path("confine"),
            std::fs::Permissions::from_mode(mode),
        )
        .expect("the directory's mode");
    };
    mode(0o500);
    let unsaved = fixture.hook(
        "PostToolUse",
        A1,
        "toolu_a",
        "Bash",
        &json!({"command": "true"}),
    );
    mode(0o700);
    unsaved.refuses_holding("lead.json");
    fixture.returned("a1", "toolu_a");
    fixture
        .edit(A2, "work/shared.txt")
        .refuses(&fixture.holds("a1", "work/shared.txt"));
    assert!(fixture.calls().is_empty(), "{:?}", fixture.calls());
}

#[test]
fn a_call_that_never_ran_frees_with_its_helper() {
    let fixture = Fixture::new();
    fixture.granted("a1", "toolu_a");
    fixture.edit(A2, "work/shared.txt").refuses(WHOLE_A1);
    fixture.task_stop("a1");
    fixture.edit(A2, "work/shared.txt").passes();
    assert!(fixture.calls().is_empty(), "{:?}", fixture.calls());
}

#[test]
fn a_helper_s_command_ends_in_the_mark_and_keeps_every_other_field() {
    let fixture = Fixture::new();
    let heredoc = "cat >a.txt <<'EOF'\nIt's text\nEOF";
    let answer = fixture.shell(
        "a1",
        "toolu_a",
        &json!({"command": heredoc, "description": "write", "timeout": 5000, "new_field": {"a": [1]}}),
    );
    let changed = answer.changed();
    assert_eq!(
        changed,
        json!({
            "command": format!("{heredoc}\n# team-agent toolu_a"),
            "description": "write",
            "timeout": 5000,
            "new_field": {"a": [1]},
        })
    );
    let ran = Command::new("bash")
        .args(["-c", changed["command"].as_str().expect("a command")])
        .current_dir(fixture.path("tmp"))
        .output()
        .expect("bash runs");
    assert!(ran.status.success());
    assert!(ran.stderr.is_empty(), "{ran:?}");
    let written = std::fs::read_to_string(fixture.path("tmp/a.txt")).expect("written");
    assert_eq!(written, "It's text\n");
}

#[test]
fn a_guard_that_cannot_start_lets_a_helper_stop() {
    let fixture = Fixture::new();
    let run = |event: &str, words: &[&str], home: bool| {
        let input = fixture.path("tmp/input.json");
        let said = json!({
            "hook_event_name": event,
            "agent_id": "a1",
            "agent_type": "lead:helper",
        });
        std::fs::write(&input, said.to_string()).expect("input");
        let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
        command
            .args(["guard", "lead"])
            .args(words)
            .env("TEAM_HOME", fixture.path("records"))
            .env_remove("TEAM_GUARD_REPORT")
            .stdin(File::open(&input).expect("input"));
        if home {
            command.env("HOME", fixture.path("user"));
        } else {
            command.env_remove("HOME");
        }
        Answer::of(command.output().expect("team runs"))
    };
    let confine = fixture.name("confine");
    let whole = ["--dir", confine.as_str(), "--prompt", "/launch/prompt.md"];
    for (words, home) in [(&whole[..], false), (&whole[..1], true)] {
        let stopped = run("SubagentStop", words, home);
        assert_eq!(stopped.code, Some(1), "{stopped:?}");
        let started = run("SubagentStart", words, home);
        assert_eq!(started.code, Some(2), "{started:?}");
        assert!(
            started.stderr.contains("team guard lead checks: arguments"),
            "{started:?}"
        );
    }
}

#[test]
fn an_unreadable_state_refuses_the_call() {
    let fixture = Fixture::new();
    fixture.write("confine/lead.json", "no json");
    fixture
        .edit(A1, "work/kept.txt")
        .refuses_holding("lead.json");
    fixture
        .shell("a1", "toolu_a", &json!({"command": "true"}))
        .refuses_holding("lead.json");
    assert!(fixture.calls().is_empty(), "{:?}", fixture.calls());
    fixture.edit(Who::Lead, "work/.scratch/a.md").passes();
    let stopped = fixture.subagent("SubagentStop", A1);
    assert_eq!(stopped.code, Some(1), "{stopped:?}");
}

#[test]
fn a_session_the_guard_cannot_read_refuses_the_call() {
    let fixture = Fixture::new();
    let mut without_calls = fixture.session();
    without_calls["calls"] = json!(false);
    let mut without_writes = fixture.session();
    without_writes["writes"] = Value::Null;
    for text in [
        "no json".to_owned(),
        without_calls.to_string(),
        without_writes.to_string(),
    ] {
        fixture.write("confine/session.json", &text);
        fixture
            .shell("a1", "toolu_a", &json!({"command": "true"}))
            .refuses_holding("session.json");
        assert!(fixture.calls().is_empty(), "{:?}", fixture.calls());
    }
}

#[test]
fn a_helper_does_not_write_the_confinement_directory() {
    let fixture = Fixture::new();
    fixture
        .edit(A1, "confine/lead.json")
        .refuses_holding("confinement directory");
}

#[test]
fn a_helper_that_starts_is_told_the_prompt_file() {
    let fixture = Fixture::new();
    let answer = fixture.subagent("SubagentStart", A1);
    assert_eq!((answer.code, answer.stderr.as_str()), (Some(0), ""));
    let said: Value = serde_json::from_str(&answer.stdout).expect("json");
    assert_eq!(
        said,
        json!({"hookSpecificOutput": {
            "hookEventName": "SubagentStart",
            "additionalContext": "Read /launch/prompt.md before your first change: it holds your project's instructions",
        }})
    );
    fixture
        .subagent("SubagentStart", Who::Subagent("a3", Some("Explore")))
        .passes();
}
