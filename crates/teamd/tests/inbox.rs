#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{AnswerAskRequest, AppendRequest, InboxAnswer};
use team_model::error::Class;

const START_WAIT: Duration = Duration::from_secs(20);
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const INTERVIEW: &str = "request/interview/T9/9999";
const WALK: &str = "request/walk/T14/2026-12-08T09:00:00Z";
const POSTED: &str = "1001";

struct Home {
    root: PathBuf,
    _removed_on_drop: tempfile::TempDir,
}

impl Home {
    fn new() -> Home {
        let directory = common::home();
        let root = directory.path().to_path_buf();
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/bin/lib")).expect("the code checkout");
        fs::create_dir_all(root.join("bin")).expect("the stub directory");
        fs::create_dir_all(common::xdg_runtime_dir(&root)).expect("the runtime directory");
        let home = Home {
            root,
            _removed_on_drop: directory,
        };
        home.stub(
            &home.root.join("bin/claude"),
            "#!/bin/sh\nprintf '%s\\n' '[]'\n",
        );
        home.stub(
            &home.code().join("bin/lib/inbox-rules"),
            &format!(
                "#!/bin/sh\n# Triggers:\n#   ran\n#\necho run >> '{runs}'\nif [ -e '{fail}' ]; then cat '{fail}' >&2; exit 1; fi\ncat '{answer}'\n",
                runs = home.root.join("runs").display(),
                fail = home.root.join("fail").display(),
                answer = home.root.join("answer.json").display(),
            ),
        );
        fs::write(
            home.code().join("bin/lib/discord-channels"),
            "coordinator=1\nassistant=1005\n",
        )
        .expect("the channels");
        home.rules(&json!([]));
        let config = home.root.join(".config/agent-team");
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), "m1\n").expect("the machine is named");
        home.watched();
        home
    }

    fn watched(&self) {
        let state = self.root.join(".local/state/agent-team");
        fs::create_dir_all(&state).expect("the state directory");
        fs::write(
            state.join("probe.json"),
            json!({"checked_at": format!("{:.0}", team_clock::Timestamp::now()),
                "reachable": true, "tip": null, "lease": null})
            .to_string(),
        )
        .expect("the lease watch's probe");
    }

    fn unwatched(&self) {
        fs::remove_file(self.root.join(".local/state/agent-team/probe.json"))
            .expect("the probe goes");
    }

    fn lease(&self, state: &str) {
        let at = format!("{:.0}", team_clock::Timestamp::now());
        fs::write(
            self.root.join(".local/state/agent-team/lease.json"),
            json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": state,
                "taken_at": at, "written_at": at})
            .to_string(),
        )
        .expect("the machine's record");
    }

    fn stub(&self, path: &Path, script: &str) {
        fs::write(path, script).expect("the stub");
        fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("its mode");
    }

    fn code(&self) -> PathBuf {
        self.root.join("code")
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn runs(&self) -> usize {
        fs::read_to_string(self.root.join("runs"))
            .unwrap_or_default()
            .lines()
            .count()
    }

    fn rules(&self, candidates: &Value) {
        fs::write(self.root.join("answer.json"), candidates.to_string()).expect("the answer");
    }

    fn fail(&self, said: &str) {
        fs::write(self.root.join("fail"), said).expect("the failure");
    }

    fn mend(&self) {
        fs::remove_file(self.root.join("fail")).expect("the failure goes");
    }

    fn events(&self) -> Vec<Value> {
        fs::read_to_string(self.records().join("ledger.jsonl"))
            .unwrap_or_default()
            .lines()
            .map(|line| {
                let mut event: Value = serde_json::from_str(line).expect("a ledger line");
                if let Some(fields) = event.as_object_mut() {
                    for noise in ["ts", "v", "prev", "writer", "machine"] {
                        fields.remove(noise);
                    }
                }
                event
            })
            .filter(|event| event["event"] != "ran")
            .collect()
    }

    fn serve(&self, inbox: bool) -> Child {
        let mut command = Command::new(env!("CARGO_BIN_EXE_teamd"));
        command
            .args([
                "serve",
                "--idle-exit",
                "60",
                "--no-heartbeat",
                "--no-lease-watch",
            ])
            .args(if inbox { &[][..] } else { &["--no-inbox"][..] })
            .arg("--code")
            .arg(self.code())
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(&self.root))
            .env(
                "PATH",
                format!(
                    "{}:{}",
                    self.root.join("bin").display(),
                    std::env::var("PATH").expect("the tests' PATH")
                ),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        command.spawn().expect("teamd serve starts")
    }

    fn connect(&self, service: &mut Child) -> Client {
        let started = Instant::now();
        loop {
            match Client::connect(&common::runtime_dir(&self.root), &self.records()) {
                Ok(client) => return client,
                Err(error) => {
                    assert!(
                        service.try_wait().expect("the service's state").is_none(),
                        "teamd serve ended before answering"
                    );
                    assert!(
                        started.elapsed() < START_WAIT,
                        "teamd serve did not answer: {error}"
                    );
                    thread::sleep(Duration::from_millis(20));
                }
            }
        }
    }

    fn waiting(&self) -> String {
        fs::read_to_string(self.records().join("waiting.md")).unwrap_or_default()
    }
}

fn stop(service: &mut Child) {
    let _ignored = service.kill();
    let _ignored = service.wait();
}

fn ran(client: &Client) {
    client
        .append(&AppendRequest {
            writer: "team-run-approved".to_owned(),
            event: serde_json::from_str(RAN).expect("a JSON event"),
            wait_seconds: Some(5),
            key: None,
        })
        .expect("the append");
}

fn interview() -> Value {
    json!({"key": "interview T9 9999", "rule": "interview", "item": INTERVIEW, "task": "T9",
        "text": "T9 Nine: interview under way", "link": "#9999", "since": "2026-12-08T08:00:00Z",
        "unblocks": {"tasks": 1, "tickets": 2, "prs": 0}, "name": "interview T9 9999"})
}

fn walk() -> Value {
    json!({"key": "walk T14 2026-12-08T09:00:00Z", "rule": "walk", "item": WALK, "task": "T14",
        "text": "T14 Fourteen: walk under way", "link": null, "since": "2026-12-08T09:00:00Z",
        "unblocks": {"tasks": 1, "tickets": 0, "prs": 0}, "name": "walk T14"})
}

fn merge_ready(task: &str, name: &str) -> Value {
    let url = "https://github.com/o/r/pull/9";
    json!({"key": format!("pr {url}"), "rule": "merge-ready", "item": format!("request/pr/{url}"),
        "task": task, "text": format!("{task} Nine: ready to merge"), "link": url,
        "since": "2026-12-08T08:00:00Z", "unblocks": {"tasks": 1, "tickets": 0, "prs": 1},
        "name": name})
}

fn withdrawal() -> Value {
    json!({"key": "withdrawal T4 2026-12-08T07:00:00Z", "rule": "withdrawal", "item": null,
        "task": "T4", "text": "Default merge word withdrawn for project proj since",
        "link": "https://discord.com/channels/1/2/3", "since": "2026-12-08T07:00:00Z",
        "unblocks": {"tasks": 0, "tickets": 0, "prs": 0}, "name": null})
}

fn numbers(answer: &InboxAnswer) -> Vec<(u32, String)> {
    answer
        .items
        .iter()
        .map(|item| (item.number, item.item.clone()))
        .collect()
}

#[test]
fn teamd_opens_numbers_and_closes_the_derived_requests_the_rules_find_and_writes_waiting_md() {
    let home = Home::new();
    home.rules(&json!([interview(), withdrawal()]));
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    assert_eq!(home.runs(), 0);

    let answer = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&answer), [(1, INTERVIEW.to_owned())]);
    assert_eq!(
        (answer.items[0].line.as_str(), answer.items[0].name.as_str()),
        (
            "- **1** T9 Nine: interview under way <#9999> - unblocks 3 (1 task, 2 tickets)",
            "interview T9 9999"
        )
    );
    assert_eq!(
        answer.withdrawals[0].line,
        "-# Default merge word withdrawn for project proj since <https://discord.com/channels/1/2/3>"
    );
    assert_eq!(
        (answer.as_of.as_deref(), answer.failure.as_deref()),
        (None, None)
    );
    let text = format!(
        "**Waiting on you**\n- **1** T9 Nine: interview under way <#9999> - unblocks 3 (1 task, 2 tickets)\n{}\n-# Default merge word withdrawn for project proj since <https://discord.com/channels/1/2/3>\n",
        answer.ranking
    );
    assert_eq!(answer.text, text);
    assert_eq!(home.waiting(), text);
    assert!(!home.records().join("waiting.json").exists());
    assert_eq!(
        home.events(),
        [
            json!({"task": "team", "event": "item-opened", "item": INTERVIEW, "kind": "request",
                "owes": "daniel", "waits": "team", "text": "T9 Nine: interview under way <#9999>",
                "rule": "interview", "key": "interview T9 9999", "since": "2026-12-08T08:00:00Z"}),
            json!({"task": "team", "event": "item-numbered", "item": INTERVIEW, "number": 1}),
        ]
    );

    home.rules(&json!([walk(), interview()]));
    let unchanged = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&unchanged), [(1, INTERVIEW.to_owned())]);
    assert_eq!(home.runs(), 1);

    ran(&client);
    let both = client.list_inbox().expect("the inbox");
    assert_eq!(
        numbers(&both),
        [(2, WALK.to_owned()), (1, INTERVIEW.to_owned())]
    );
    assert_eq!(home.runs(), 2);

    home.rules(&json!([walk()]));
    ran(&client);
    let settled = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&settled), [(2, WALK.to_owned())]);
    assert_eq!(
        home.events()[4..],
        [json!({"task": "team", "event": "item-closed", "item": INTERVIEW, "reason": "settled"}),]
    );
    assert!(
        home.waiting()
            .contains("- **2** T14 Fourteen: walk under way - unblocks 1 (1 task)\n")
    );

    home.rules(&json!([]));
    ran(&client);
    let none = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&none), []);
    assert_eq!(
        home.waiting(),
        "**Waiting on you**\nNothing waits on you.\n"
    );
    stop(&mut service);
}

#[test]
fn a_failing_rules_program_keeps_the_derived_requests_teamd_had_and_says_as_of_when_and_why() {
    let home = Home::new();
    home.fail("inbox-rules: the ledger cannot be read\n");
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let never = client.list_inbox().expect("the inbox");
    assert_eq!(
        (numbers(&never), never.as_of, never.failure.as_deref()),
        (
            Vec::new(),
            None,
            Some(
                "bin/lib/inbox-rules has not answered since teamd started: inbox-rules: the ledger cannot be read"
            )
        )
    );
    assert_eq!(home.waiting(), "");

    home.mend();
    home.rules(&json!([interview()]));
    let first = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&first), [(1, INTERVIEW.to_owned())]);
    let written = home.waiting();

    home.fail("one line\nthe last line says why\n");
    home.rules(&json!([]));
    ran(&client);
    let kept = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&kept), [(1, INTERVIEW.to_owned())]);
    assert_eq!(kept.failure.as_deref(), Some("the last line says why"));
    assert!(kept.as_of.is_some());
    assert_eq!(home.waiting(), written);
    assert!(
        home.events()
            .iter()
            .all(|event| event["event"] != "item-closed")
    );

    let runs = home.runs();
    client.list_inbox().expect("the inbox");
    assert_eq!(home.runs(), runs, "no trigger since, so no run");
    ran(&client);
    client.list_inbox().expect("the inbox");
    assert_eq!(home.runs(), runs + 1, "the next trigger runs it again");

    home.mend();
    ran(&client);
    let mended = client.list_inbox().expect("the inbox");
    assert_eq!((numbers(&mended), mended.failure), (Vec::new(), None));
    assert_eq!(
        home.events().last(),
        Some(
            &json!({"task": "team", "event": "item-closed", "item": INTERVIEW, "reason": "settled"})
        )
    );
    stop(&mut service);
}

#[test]
fn a_service_keeping_the_inbox_runs_the_rules_at_its_start_with_no_request() {
    let home = Home::new();
    home.lease("held");
    home.rules(&json!([interview()]));
    let mut service = home.serve(true);
    home.connect(&mut service);
    let started = Instant::now();
    while home.events().len() < 2 || !home.waiting().contains("- **1** T9 Nine") {
        assert!(started.elapsed() < START_WAIT, "{:?}", home.events());
        thread::sleep(Duration::from_millis(50));
    }
    assert_eq!(
        home.events()[1],
        json!({"task": "team", "event": "item-numbered", "item": INTERVIEW, "number": 1})
    );
    stop(&mut service);
}

#[test]
fn while_the_lease_cannot_be_read_the_inbox_answers_and_writes_nothing_and_says_why() {
    let home = Home::new();
    home.unwatched();
    home.rules(&json!([interview()]));
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let unread = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&unread), [(1, INTERVIEW.to_owned())]);
    assert_eq!(
        (unread.unwritten.as_deref(), unread.failure),
        (
            Some("who holds the lease could not be read (run `team lease status`, which says why)"),
            None
        )
    );
    assert_eq!(home.events(), Vec::<Value>::new());
    assert_eq!(home.waiting(), "");

    home.lease("released");
    home.watched();
    let off = client.list_inbox().expect("the inbox");
    assert_eq!(
        off.unwritten.as_deref(),
        Some("this machine does not hold the lease")
    );
    assert_eq!(home.events(), Vec::<Value>::new());

    home.lease("held");
    let read = client.list_inbox().expect("the inbox");
    assert_eq!(read.unwritten, None);
    assert_eq!(home.waiting(), read.text);
    assert_eq!(home.events().len(), 2);
    stop(&mut service);
}

#[test]
fn a_waiting_md_that_cannot_be_written_is_named_in_the_listing_which_still_answers() {
    let home = Home::new();
    home.lease("held");
    home.rules(&json!([interview()]));
    let place = home.records().join("waiting.md");
    fs::create_dir_all(place.join("in-the-way")).expect("a non-empty directory where it goes");
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let listed = client.list_inbox().expect("the inbox");
    assert_eq!(numbers(&listed), [(1, INTERVIEW.to_owned())]);
    let unwritten = listed
        .unwritten
        .expect("the listing says it was not written");
    assert!(
        unwritten.starts_with("it could not be written: "),
        "{unwritten}"
    );
    assert_eq!(listed.failure, None);
    stop(&mut service);
}

#[test]
fn adopt_numbers_once_from_a_left_waiting_json_keeps_its_post_and_deletes_it() {
    let home = Home::new();
    home.rules(&json!([walk(), interview()]));
    fs::write(
        home.records().join("waiting.json"),
        json!({"schema": "team-waiting/1",
            "items": [{"n": 4, "key": "interview T9 9999", "line": "- **4** T9 Nine"},
                {"n": 1, "key": "ask T3 gone 2026-12-07T10:00:00Z", "line": "- **1** T3 gone"}],
            "posted": {"at": "2026-12-08T09:30:00Z", "channel": "1005",
                "messages": [POSTED],
                "items": [{"n": 4, "key": "interview T9 9999", "line": "- **4** T9 Nine"},
                    {"n": 1, "key": "ask T3 gone 2026-12-07T10:00:00Z", "line": "- **1** T3 gone"}]}})
        .to_string(),
    )
    .expect("the left waiting.json");
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let adopted = client.adopt_inbox().expect("the adoption");
    assert!(adopted.found);
    assert_eq!(
        adopted
            .adopted
            .iter()
            .map(|number| (number.number, number.item.as_str()))
            .collect::<Vec<_>>(),
        [(4, INTERVIEW)]
    );
    let inbox = adopted.inbox.expect("the inbox");
    assert_eq!(
        numbers(&inbox),
        [(2, WALK.to_owned()), (4, INTERVIEW.to_owned())]
    );
    assert!(!home.records().join("waiting.json").exists());
    let events = home.events();
    assert_eq!(
        events[0],
        json!({"task": "team", "event": "inbox-posted", "place": "assistant",
            "messages": [{"door": "discord", "id": POSTED}],
            "items": [{"number": 4, "item": INTERVIEW, "line": "- **4** T9 Nine"},
                {"number": 1, "line": "- **1** T3 gone"}],
            "note": "from waiting.json, posted 2026-12-08T09:30:00Z"})
    );
    assert_eq!(
        events[3..],
        [
            json!({"task": "team", "event": "item-numbered", "item": WALK, "number": 2}),
            json!({"task": "team", "event": "item-numbered", "item": INTERVIEW, "number": 4}),
        ]
    );
    let posted = inbox.posted.expect("the post");
    assert_eq!(
        (posted.place.as_str(), posted.items.len()),
        ("assistant", 2)
    );

    let again = client.adopt_inbox().expect("a rerun");
    assert_eq!(
        (again.found, again.adopted.len(), again.inbox),
        (false, 0, None)
    );
    assert_eq!(home.events().len(), events.len());
    stop(&mut service);
}

#[test]
fn adopt_keeps_a_waiting_json_it_cannot_read_whose_rules_fail_or_that_is_off_the_lease() {
    let home = Home::new();
    let left = home.records().join("waiting.json");
    fs::write(
        &left,
        json!({"schema": "team-waiting/0", "items": []}).to_string(),
    )
    .expect("the left waiting.json");
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let error = client.adopt_inbox().expect_err("refused");
    assert_eq!(
        (error.class(), error.to_string()),
        (
            Class::Refused,
            "waiting.json cannot be read: its schema is not team-waiting/1".to_owned()
        )
    );
    fs::write(
        &left,
        json!({"schema": "team-waiting/1", "items": []}).to_string(),
    )
    .expect("the left waiting.json");
    home.fail("inbox-rules: no ledger\n");
    let error = client.adopt_inbox().expect_err("refused");
    assert_eq!(
        error.to_string(),
        "waiting.json is kept, since bin/lib/inbox-rules failed: inbox-rules: no ledger"
    );
    home.rules(&json!([]));
    home.unwatched();
    let error = client.adopt_inbox().expect_err("refused");
    assert_eq!(
        (error.class(), error.to_string()),
        (
            Class::Refused,
            "waiting.json is kept, since who holds the lease could not be read (run `team lease status`, which says why)".to_owned()
        )
    );
    home.watched();
    home.lease("released");
    let error = client.adopt_inbox().expect_err("refused");
    assert_eq!(
        error.to_string(),
        "waiting.json is kept, since this machine does not hold the lease"
    );
    assert!(left.exists());
    assert_eq!(home.events(), Vec::<Value>::new());
    stop(&mut service);
}

#[test]
fn adopt_keeps_the_waiting_json_when_the_lease_leaves_while_the_rules_run() {
    let home = Home::new();
    home.lease("held");
    home.stub(
        &home.code().join("bin/lib/inbox-rules"),
        &format!(
            "#!/bin/sh\nsed -i 's/\"held\"/\"released\"/' '{lease}'\ncat '{answer}'\n",
            lease = home
                .root
                .join(".local/state/agent-team/lease.json")
                .display(),
            answer = home.root.join("answer.json").display(),
        ),
    );
    home.rules(&json!([interview()]));
    let left = home.records().join("waiting.json");
    fs::write(
        &left,
        json!({"schema": "team-waiting/1",
            "items": [{"n": 4, "key": "interview T9 9999", "line": "- **4** T9 Nine"}]})
        .to_string(),
    )
    .expect("the left waiting.json");
    let mut service = home.serve(false);
    let client = home.connect(&mut service);
    let error = client.adopt_inbox().expect_err("refused");
    assert_eq!(
        (error.class(), error.to_string()),
        (
            Class::Refused,
            "waiting.json is kept, since this machine does not hold the lease".to_owned()
        )
    );
    assert!(left.exists());
    assert_eq!(home.events(), Vec::<Value>::new());
    stop(&mut service);
}

#[test]
fn the_kinds_that_trigger_the_rules_are_read_from_their_header_and_a_header_naming_none_names_none()
{
    let header =
        fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib/inbox-rules"))
            .expect("the rules");
    let kinds = teamd::inbox::triggers(&header).expect("its kinds");
    assert_eq!(
        (
            kinds.first().map(String::as_str),
            kinds.last().map(String::as_str)
        ),
        (Some("asked"), Some("walk-message"))
    );
    assert!(kinds.len() > 30, "{kinds:?}");
    assert!(
        !kinds
            .iter()
            .any(|kind| kind.starts_with("item-") || kind == "inbox-posted")
    );
    assert_eq!(teamd::inbox::triggers("#!/bin/sh\n# Triggers:\n#\n"), None);
    assert_eq!(teamd::inbox::triggers("#!/bin/sh\n# Usage: x\n"), None);
}

#[test]
fn a_number_naming_a_pr_is_refused_with_the_log_line_for_the_head_its_name_shows() {
    let home = Home::new();
    let url = "https://github.com/o/r/pull/9";
    let by_number = |home: &Home, name: &str| {
        home.rules(&json!([merge_ready("T9", name)]));
        let mut service = home.serve(false);
        let client = home.connect(&mut service);
        let error = client
            .answer_ask(&AnswerAskRequest {
                task: None,
                id: None,
                item: Some(1),
                message: "1564000000000000010".to_owned(),
                channel: None,
            })
            .expect_err("a PR's number is refused");
        stop(&mut service);
        (error.class(), error.to_string())
    };
    let log = |head: &str| {
        (
            Class::Refused,
            format!(
                "item 1 is T9's PR {url}, which Daniel's word merges: on a merge word, log team-log T9 merge-approved url={url} message=1564000000000000010 {head}, then run team-merge T9"
            ),
        )
    };
    assert_eq!(
        by_number(&home, &format!("pr T9 {url} at 9999999")),
        log("head=9999999 item=1")
    );
    assert_eq!(
        by_number(&Home::new(), &format!("pr T9 {url}")),
        log("head=<the full sha you asked on>")
    );
}
