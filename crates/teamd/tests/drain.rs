#![cfg(test)]

mod common;

use std::fs;
use std::io::Read;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::{Client, ClientError, Events};
use team_api::wire::{
    AppendRequest, AskAnswer, AskRequest, DoorJob, DoorJobKind, DoorJobResult, PostAnswer,
    PostRequest, PostTo, StreamFrame,
};
use team_clock::{Clock, SystemClock};
use team_model::chain;
use team_model::error::Class;
use team_model::lease::{PROBE, Probe};
use team_model::upcast::CURRENT_VERSION;
use tempfile::TempDir;

const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);
const DOOR_LATE: Duration = Duration::from_secs(1);
const CUT_WITHIN: Duration = Duration::from_secs(2);
const AS_FAST_AS_TODAY: Duration = Duration::from_secs(2);
const SETTLED_WAIT: Duration = Duration::from_secs(10);
const INTERRUPTED: &str = "interrupted at teamd's start: the post may have gone";
const CONVERSATION: &str = r#"{"ts":"2026-12-07T10:00:00Z","task":"T1","event":"conversation","conversation":{"door":"discord","id":"500"}}"#;
const OPENED: &str = r#"{"ts":"2026-12-07T10:00:01Z","task":"T1","event":"opened","project":"proj","path":"feature","type":"feat","title":"X","branch":"feat/T1-x","base":"dev","base_sha":"0123456","worktree":"/work/T1"}"#;
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;

struct Home {
    root: PathBuf,
    token: String,
    _removed_on_drop: TempDir,
}

impl Home {
    fn new() -> Home {
        let directory = common::home();
        let root = directory.path().to_path_buf();
        for made in [
            root.join("records/projects/proj"),
            root.join(".config/agent-team"),
            root.join(".claude/channels/discord"),
            root.join(".local/state/agent-team"),
            root.join("bin"),
            common::xdg_runtime_dir(&root),
        ] {
            fs::create_dir_all(made).expect("a directory of the home");
        }
        let mut home = Home {
            root,
            token: String::new(),
            _removed_on_drop: directory,
        };
        home.write_config();
        home.append_outside(CONVERSATION);
        home.append_outside(OPENED);
        let made = home
            .command(&["door", "token", "--door", "discord"])
            .output()
            .expect("teamd door token runs");
        assert!(
            made.status.success(),
            "{}",
            String::from_utf8_lossy(&made.stderr)
        );
        home.token = fs::read_to_string(
            home.root
                .join(".local/state/agent-team/doors/discord.token"),
        )
        .expect("the token")
        .trim()
        .to_owned();
        home
    }

    fn write_config(&self) {
        let details = self.root.join(".config/agent-team/owner-details.json");
        fs::write(
            &details,
            r#"{"schema": "team-owner-details/1", "details": []}"#,
        )
        .expect("the owner's details");
        fs::set_permissions(&details, fs::Permissions::from_mode(0o600)).expect("their mode");
        fs::write(self.root.join(".config/agent-team/machine"), "box-1\n").expect("the machine");
        fs::write(
            self.records().join("projects.toml"),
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
        .expect("the registry");
        fs::write(
            self.records().join("projects/proj/real-data-markers.json"),
            r#"{"schema": "team-real-data-markers/1", "markers": []}"#,
        )
        .expect("its markers");
        fs::write(
            self.root.join(".claude/channels/discord/access.json"),
            r#"{"dmPolicy": "allowlist", "allowFrom": ["111", "222"]}"#,
        )
        .expect("the Discord access file");
        fs::write(
            self.root.join(".local/state/agent-team").join(PROBE),
            serde_json::to_vec(&Probe {
                checked_at: format!("{:.0}", SystemClock.now()),
                reachable: true,
                tip: None,
                lease: None,
                unchanged_seconds: 0,
            })
            .expect("the probe's bytes"),
        )
        .expect("the probe");
        let claude = self.root.join("bin/claude");
        fs::write(&claude, "#!/bin/sh\nprintf '[]\\n'\n").expect("the stub claude");
        fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn ledger(&self) -> PathBuf {
        self.records().join("ledger.jsonl")
    }

    fn text(&self) -> String {
        fs::read_to_string(self.ledger()).unwrap_or_default()
    }

    fn lines(&self) -> Vec<Value> {
        self.text()
            .lines()
            .map(|line| serde_json::from_str(line).expect("a ledger line"))
            .collect()
    }

    fn effects(&self) -> Vec<Value> {
        self.lines()
            .into_iter()
            .filter(|line| {
                line["event"]
                    .as_str()
                    .is_some_and(|event| event.starts_with("effect-"))
            })
            .collect()
    }

    fn log(&self) -> String {
        let directory = self.root.join(".local/state/agent-team/teamd");
        let mut text = String::new();
        for entry in fs::read_dir(&directory).expect("the log directory") {
            let path = entry.expect("a log file").path();
            text.push_str(&fs::read_to_string(&path).expect("the log reads"));
        }
        text
    }

    fn append_outside(&self, event: &str) {
        let mut object: serde_json::Map<String, Value> =
            serde_json::from_str(event).expect("an event");
        object.insert("v".to_owned(), Value::from(CURRENT_VERSION));
        object.insert(
            "prev".to_owned(),
            Value::from(chain::prev(self.text().as_bytes())),
        );
        let mut text = self.text();
        text.push_str(&Value::Object(object).to_string());
        text.push('\n');
        fs::write(self.ledger(), text).expect("the outside line is written");
    }

    fn agent_runtime(&self) -> PathBuf {
        common::runtime_dir(&self.root)
    }

    fn command(&self, arguments: &[&str]) -> Command {
        let bin = self.root.join("bin");
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args(arguments)
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env("TMPDIR", common::xdg_runtime_dir(&self.root))
            .envs(common::team_cli_env())
            .env("TEAM_PATH_FIRST", &bin)
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    bin.display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        command
    }

    fn serve(&self) -> Service {
        let child = self
            .command(&[
                "serve",
                "--no-inbox",
                "--no-lease-watch",
                "--idle-exit",
                "60",
            ])
            .spawn()
            .expect("teamd serve starts");
        let mut service = Service(Some(child));
        let started = Instant::now();
        loop {
            if Client::connect(&self.agent_runtime(), &self.records()).is_ok() {
                return service;
            }
            if let Some(status) = service.child().try_wait().expect("the service's state") {
                panic!(
                    "teamd serve ended with {status} before answering: {}",
                    service.stderr()
                );
            }
            assert!(started.elapsed() < START_WAIT, "teamd serve did not answer");
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn client(&self) -> Client {
        Client::connect(&self.agent_runtime(), &self.records()).expect("teamd answers")
    }

    fn door(&self) -> (Client, Events) {
        let door = Client::connect_as_door(&self.agent_runtime(), &self.records(), &self.token)
            .expect("the door");
        let events = door.events(None).expect("the door's stream");
        (door, events)
    }

    fn post_request(&self) -> PostRequest {
        let file = self.root.join("post.txt");
        fs::write(&file, "the text").expect("the post's text");
        PostRequest {
            to: PostTo::Task,
            task: Some("T1".to_owned()),
            file: Some(file),
            attach: Vec::new(),
            retract: None,
        }
    }

    fn post(&self) -> thread::JoinHandle<Result<PostAnswer, ClientError>> {
        let (runtime, records, request) =
            (self.agent_runtime(), self.records(), self.post_request());
        thread::spawn(move || Client::connect(&runtime, &records)?.post(&request))
    }

    fn ask(&self) -> thread::JoinHandle<Result<AskAnswer, ClientError>> {
        let file = self.root.join("question.md");
        fs::write(&file, "Which name?\n").expect("the question");
        let request = AskRequest {
            task: "T1".to_owned(),
            id: "q1".to_owned(),
            file,
            from: None,
            script: None,
            tickets: Vec::new(),
            attach: Vec::new(),
        };
        let (runtime, records) = (self.agent_runtime(), self.records());
        thread::spawn(move || Client::connect(&runtime, &records)?.ask(&request))
    }
}

struct Service(Option<Child>);

impl Service {
    fn child(&mut self) -> &mut Child {
        self.0.as_mut().expect("the service")
    }

    fn signal(&mut self, name: &str) {
        let status = Command::new("kill")
            .args([&format!("-{name}"), &self.child().id().to_string()])
            .status()
            .expect("kill runs");
        assert!(status.success());
    }

    fn ended(&mut self) -> Option<ExitStatus> {
        self.child().try_wait().expect("the service's state")
    }

    fn wait(&mut self, limit: Duration) -> ExitStatus {
        let started = Instant::now();
        loop {
            if let Some(status) = self.ended() {
                return status;
            }
            assert!(
                started.elapsed() < limit,
                "teamd serve did not end within {limit:?}: {}",
                self.stderr()
            );
            thread::sleep(Duration::from_millis(20));
        }
    }

    fn stderr(&mut self) -> String {
        if self.ended().is_none() {
            return String::from("(still running)");
        }
        let mut text = String::new();
        if let Some(mut stderr) = self.child().stderr.take() {
            let _read = stderr.read_to_string(&mut text);
        }
        text
    }

    fn stop(&mut self) -> ExitStatus {
        self.signal("TERM");
        self.wait(END_WAIT)
    }
}

impl Drop for Service {
    fn drop(&mut self) {
        if let Some(mut child) = self.0.take()
            && matches!(child.try_wait(), Ok(None))
        {
            let _ignored = child.kill();
            let _ignored = child.wait();
        }
    }
}

fn door_job(door: &Client, events: &mut Events) -> DoorJob {
    loop {
        match door
            .next_frame(events, Duration::from_secs(60))
            .expect("a frame")
        {
            Some(StreamFrame::Job { data }) => return data,
            Some(StreamFrame::Ledger { .. }) => {}
            None => panic!("the door's stream ended"),
        }
    }
}

fn posted(id: &str) -> DoorJobResult {
    DoorJobResult(
        json!({"messages": [{"door": "discord", "id": id}]})
            .as_object()
            .expect("an object")
            .clone(),
    )
}

fn until(limit: Duration, done: impl Fn() -> bool) -> bool {
    let started = Instant::now();
    while started.elapsed() < limit {
        if done() {
            return true;
        }
        thread::sleep(Duration::from_millis(20));
    }
    done()
}

fn drained_once(home: &Home) -> bool {
    until(SETTLED_WAIT, || home.log().contains("SIGTERM"))
}

fn claimed_and_settled(home: &Home) -> (Value, Value) {
    let effects = home.effects();
    assert_eq!(effects.len(), 2, "{effects:?}");
    (effects[0].clone(), effects[1].clone())
}

fn started_again_opens_no_notice(home: &Home) {
    let before = home.text();
    let mut again = home.serve();
    assert_eq!(home.text(), before);
    assert!(!home.log().contains(INTERRUPTED), "{}", home.log());
    assert_eq!(again.stop().code(), Some(0));
}

#[test]
fn a_post_the_door_answers_after_a_term_reaches_its_caller_settled_done_and_teamd_exits_0() {
    let home = Home::new();
    let mut service = home.serve();
    let (door, mut jobs) = home.door();
    let caller = home.post();
    let job = door_job(&door, &mut jobs);
    assert_eq!(job.kind, DoorJobKind::Post);

    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.log());
    thread::sleep(DOOR_LATE);
    assert_eq!(service.ended(), None, "{}", service.stderr());
    door.door_result(&job.id, &posted("601"))
        .expect("the result is taken");

    let answer = caller.join().expect("the caller ends").expect("the post");
    assert_eq!(answer.messages, ["601"]);
    let (claimed, settled) = claimed_and_settled(&home);
    assert_eq!(claimed["key"], json!(answer.post));
    assert_eq!(settled["key"], json!(answer.post));
    assert_eq!(settled["outcome"], json!("done"));
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
    started_again_opens_no_notice(&home);
}

fn an_ask_through_a_term(term_at_the_ping: bool) {
    let home = Home::new();
    let mut service = home.serve();
    let (door, mut jobs) = home.door();
    let caller = home.ask();
    let question = door_job(&door, &mut jobs);
    if !term_at_the_ping {
        service.signal("TERM");
        assert!(drained_once(&home), "{}", home.log());
        thread::sleep(DOOR_LATE);
    }
    door.door_result(&question.id, &posted("602"))
        .expect("the question's result is taken");
    let ping = door_job(&door, &mut jobs);
    assert_eq!(ping.fields["place"], json!("coordinator"));
    if term_at_the_ping {
        service.signal("TERM");
        assert!(drained_once(&home), "{}", home.log());
        thread::sleep(DOOR_LATE);
    }
    assert_eq!(service.ended(), None, "{}", service.stderr());
    door.door_result(&ping.id, &posted("603"))
        .expect("the ping's result is taken");

    let answer = caller.join().expect("the caller ends").expect("the ask");
    assert_eq!(
        (answer.question, answer.ping),
        (vec!["602".to_owned()], "603".to_owned())
    );
    let (_claimed, settled) = claimed_and_settled(&home);
    assert_eq!(settled["outcome"], json!("done"));
    assert!(
        home.lines()
            .iter()
            .any(|line| line["event"] == json!("asked")),
        "{}",
        home.text()
    );
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
    started_again_opens_no_notice(&home);
}

#[test]
fn an_asks_question_the_door_answers_after_a_term_is_asked_and_settled_done() {
    an_ask_through_a_term(false);
}

#[test]
fn an_asks_ping_the_door_answers_after_a_term_is_asked_and_settled_done() {
    an_ask_through_a_term(true);
}

#[test]
fn during_a_drain_a_new_post_is_refused_as_teamd_not_running_while_appends_and_status_are_answered()
{
    let home = Home::new();
    let mut service = home.serve();
    let (door, mut jobs) = home.door();
    let caller = home.post();
    let job = door_job(&door, &mut jobs);
    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.log());

    let before = home.text();
    let client = home.client();
    let error = client
        .post(&home.post_request())
        .expect_err("a post during a drain is refused");
    assert_eq!((error.class(), error.exit_code()), (Class::Unavailable, 75));
    assert!(
        error.to_string().starts_with("teamd is not running"),
        "{error}"
    );
    assert_eq!(home.text(), before);

    client
        .append(&AppendRequest {
            writer: "team-run-approved".to_owned(),
            event: serde_json::from_str(RAN).expect("a JSON event"),
            wait_seconds: Some(5),
            key: None,
        })
        .expect("an append during a drain is answered");
    let status = client.status().expect("the status during a drain");
    assert_eq!(status.ledger.lines, 4);
    assert_eq!(
        home.lines().last().expect("the append")["event"],
        json!("ran")
    );
    assert_eq!(service.ended(), None, "{}", service.stderr());

    door.door_result(&job.id, &posted("601"))
        .expect("the result is taken");
    caller.join().expect("the caller ends").expect("the post");
    assert_eq!(service.wait(END_WAIT).code(), Some(0));
}

#[test]
fn a_second_term_ends_the_drain_at_once_and_the_next_start_settles_the_claim_as_interrupted() {
    let home = Home::new();
    let mut service = home.serve();
    let (door, mut jobs) = home.door();
    let caller = home.post();
    let job = door_job(&door, &mut jobs);
    service.signal("TERM");
    assert!(drained_once(&home), "{}", home.log());
    let cut = Instant::now();
    service.signal("TERM");
    service.wait(CUT_WITHIN);
    assert!(cut.elapsed() < CUT_WITHIN, "{:?}", cut.elapsed());
    let error = caller
        .join()
        .expect("the caller ends")
        .expect_err("the caller's post was cut");
    assert_eq!((error.class(), error.exit_code()), (Class::Unavailable, 75));
    let _late = door.door_result(&job.id, &posted("601"));
    let effects = home.effects();
    assert_eq!(effects.len(), 1, "{effects:?}");
    assert_eq!(effects[0]["event"], json!("effect-claimed"));

    let mut again = home.serve();
    let settled = home.effects().pop().expect("the settle");
    assert_eq!(settled["event"], json!("effect-settled"));
    assert_eq!(settled["key"], effects[0]["key"]);
    assert_eq!(settled["detail"], json!(INTERRUPTED));
    assert_eq!(again.stop().code(), Some(0));
}

#[test]
fn with_no_effect_begun_a_term_ends_teamd_at_once() {
    let home = Home::new();
    let mut service = home.serve();
    let (_door, _jobs) = home.door();
    let started = Instant::now();
    assert_eq!(service.stop().code(), Some(0));
    assert!(
        started.elapsed() < AS_FAST_AS_TODAY,
        "{:?}",
        started.elapsed()
    );
}
