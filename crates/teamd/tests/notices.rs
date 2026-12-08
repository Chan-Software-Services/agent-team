#![cfg(test)]
#![cfg(target_os = "linux")]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use team_api::client::Client;
use team_api::wire::{NoticeJudgeAnswer, NoticeJudgeRequest, NoticeProblem};
use team_model::error::Class;
use team_model::lease::Time;

const START_WAIT: Duration = Duration::from_secs(20);
const MOVE_WAIT: Duration = Duration::from_secs(20);
const FIRST: &str = "m1";
const SECOND: &str = "m2";

static HOMES: AtomicUsize = AtomicUsize::new(0);

struct Home {
    root: PathBuf,
    runtime: PathBuf,
}

impl Drop for Home {
    fn drop(&mut self) {
        let _ignored = fs::remove_dir_all(&self.root);
        let _ignored = fs::remove_dir_all(&self.runtime);
    }
}

fn now() -> String {
    let seconds = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .expect("a clock after 1970")
        .as_secs();
    Time::from_seconds(i64::try_from(seconds).expect("seconds in range")).iso()
}

impl Home {
    fn new() -> Home {
        let number = HOMES.fetch_add(1, Ordering::SeqCst);
        let name = format!("teamd-notices-{}-{number}", std::process::id());
        let root = Path::new(env!("CARGO_TARGET_TMPDIR")).join(&name);
        let runtime = std::env::temp_dir().join(&name);
        let _ignored = fs::remove_dir_all(&root);
        let _ignored = fs::remove_dir_all(&runtime);
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/bin/lib")).expect("the code checkout");
        fs::create_dir_all(&runtime).expect("the runtime directory");
        fs::write(
            root.join("code/bin/lib/discord-channels"),
            "coordinator=1\nassistant=2\n",
        )
        .expect("the channels");
        let bin = root.join("bin");
        fs::create_dir_all(&bin).expect("the stub directory");
        let claude = bin.join("claude");
        fs::write(&claude, "#!/bin/sh\necho '[]'\n").expect("the stub claude");
        fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).expect("its mode");
        let home = Home { root, runtime };
        home.machine(FIRST);
        home
    }

    fn records(&self) -> PathBuf {
        self.root.join("records")
    }

    fn state(&self) -> PathBuf {
        self.root.join(".local/state/agent-team")
    }

    fn machine(&self, name: &str) {
        let config = self.root.join(".config/agent-team");
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), format!("{name}\n")).expect("the machine is named");
    }

    fn hold(&self, holder: &str, taken_at: &str) {
        fs::create_dir_all(self.state()).expect("the state directory");
        fs::write(
            self.state().join("lease.json"),
            json!({"commit": "c0ffee", "holder": holder, "epoch": 1, "state": "held",
                "taken_at": taken_at, "written_at": taken_at})
            .to_string(),
        )
        .expect("the lease record");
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
            .collect()
    }

    fn serve(&self) -> Child {
        Command::new(env!("CARGO_BIN_EXE_teamd"))
            .args([
                "serve",
                "--idle-exit",
                "60",
                "--no-heartbeat",
                "--no-lease-watch",
                "--no-inbox",
            ])
            .arg("--code")
            .arg(self.root.join("code"))
            .env_clear()
            .env("HOME", &self.root)
            .env("TEAM_HOME", self.records())
            .env("XDG_RUNTIME_DIR", &self.runtime)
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
            .stderr(Stdio::null())
            .spawn()
            .expect("teamd serve starts")
    }

    fn connect(&self, service: &mut Child) -> Client {
        let started = Instant::now();
        loop {
            match Client::connect(&self.runtime.join("agent-team"), &self.records()) {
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
}

fn stop(service: &mut Child) {
    let _ignored = service.kill();
    let _ignored = service.wait();
}

fn problem(key: &str, text: &str) -> NoticeProblem {
    NoticeProblem {
        key: key.to_owned(),
        since: None,
        text: Some(text.to_owned()),
        detail: None,
    }
}

fn judge(client: &Client, source: &str, problems: Vec<NoticeProblem>) -> NoticeJudgeAnswer {
    client
        .notice_judge(&NoticeJudgeRequest {
            source: source.to_owned(),
            problems,
            ends: std::collections::BTreeMap::new(),
            close: Vec::new(),
            remind: None,
        })
        .expect("the judging")
}

fn listed(client: &Client) -> Vec<(String, String, bool)> {
    client
        .notice_list()
        .expect("the notices")
        .notices
        .into_iter()
        .map(|notice| (notice.id, notice.state, notice.digest))
        .collect()
}

fn notice_events(home: &Home) -> Vec<Value> {
    home.events()
        .into_iter()
        .filter(|event| {
            event["item"]
                .as_str()
                .is_some_and(|item| item.starts_with("notice/"))
        })
        .map(|mut event| {
            if let Some(fields) = event.as_object_mut() {
                fields.remove("opened");
            }
            event
        })
        .collect()
}

const WEEK: &str = "seven_day/90/2099-01-01T00:00:00Z";
const HOUR: &str = "five_hour/70/2099-01-01T00:00:00Z";

#[test]
fn a_digest_source_keeps_its_notices_in_the_ledger_unposted_and_closes_one_whose_problem_ended() {
    let home = Home::new();
    let mut service = home.serve();
    let client = home.connect(&mut service);

    let answer = judge(
        &client,
        "quota",
        vec![
            problem(WEEK, "the week is at 91%"),
            problem(HOUR, "the 5-hour window is at 72%"),
        ],
    );
    let week = format!("notice/quota/{WEEK}");
    let hour = format!("notice/quota/{HOUR}");
    assert_eq!(answer.opened, [week.clone(), hour.clone()]);
    assert_eq!((answer.actions.len(), answer.closed.len()), (0, 0));
    assert_eq!(
        listed(&client),
        [
            (week.clone(), "open".to_owned(), true),
            (hour.clone(), "open".to_owned(), true)
        ]
    );

    let answer = judge(&client, "quota", vec![problem(WEEK, "the week is at 91%")]);
    assert_eq!(
        answer
            .closed
            .iter()
            .map(|closed| (closed.id.as_str(), closed.why.as_str()))
            .collect::<Vec<_>>(),
        [(hour.as_str(), "unposted")]
    );
    assert_eq!(listed(&client), [(week.clone(), "open".to_owned(), true)]);
    let events = notice_events(&home);
    assert_eq!(
        events.first(),
        Some(
            &json!({"task": "team", "event": "item-opened", "item": week, "kind": "notice",
                "owes": "coordinator", "waits": "team", "text": "the week is at 91%",
                "source": "quota", "key": WEEK})
        )
    );
    assert_eq!(
        events.last(),
        Some(
            &json!({"task": "team", "event": "item-closed", "item": hour,
            "reason": "ended", "note": "unposted"})
        )
    );
    stop(&mut service);
}

#[test]
fn judge_refuses_teamds_own_sources_an_unknown_one_a_post_with_no_text_and_a_key_twice() {
    let home = Home::new();
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let refused = |source: &str, problems: Vec<NoticeProblem>| {
        let error = client
            .notice_judge(&NoticeJudgeRequest {
                source: source.to_owned(),
                problems,
                ends: std::collections::BTreeMap::new(),
                close: Vec::new(),
                remind: None,
            })
            .expect_err("refused");
        assert_eq!(error.class, Class::Refused, "{error}");
        error.to_string()
    };
    assert!(refused("door", Vec::new()).contains("teamd judges the door notices itself"));
    assert!(refused("disk", Vec::new()).contains("'disk' is no notice source"));
    let mut untold = problem("checkpoint", "");
    untold.text = None;
    assert!(refused("health", vec![untold]).contains(
        "problem checkpoint of health has no text, which its post to #coordinator needs"
    ));
    assert!(
        refused("tmp", vec![problem("tmp", "a"), problem("tmp", "b")])
            .contains("the problems name tmp twice")
    );
    assert_eq!(notice_events(&home), Vec::<Value>::new());
    stop(&mut service);
}

#[test]
fn a_takeover_reads_the_last_holders_notices_from_the_ledger_and_closes_them_as_an_earlier_holdings()
 {
    let home = Home::new();
    home.hold(FIRST, "2026-12-01T00:00:00Z");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let first = judge(&client, "tmp", vec![problem("tmp", "/tmp is 60% full")]);
    assert_eq!(first.opened, ["notice/tmp"]);
    stop(&mut service);

    thread::sleep(Duration::from_millis(1100));
    home.machine(SECOND);
    home.hold(SECOND, &now());
    let mut service = home.serve();
    let client = home.connect(&mut service);
    assert_eq!(
        listed(&client),
        [("notice/tmp".to_owned(), "open".to_owned(), true)]
    );
    let second = judge(&client, "tmp", vec![problem("tmp", "/tmp is 61% full")]);
    assert_eq!(
        second
            .closed
            .iter()
            .map(|closed| (closed.id.as_str(), closed.why.as_str()))
            .collect::<Vec<_>>(),
        [("notice/tmp", "earlier-holding")]
    );
    assert_eq!(second.opened.len(), 1);
    assert!(
        second.opened[0].starts_with("notice/tmp/tmp@"),
        "{second:?}"
    );
    assert_eq!(
        listed(&client),
        [(second.opened[0].clone(), "open".to_owned(), true)]
    );
    let closing = notice_events(&home)
        .into_iter()
        .find(|event| event["event"] == "item-closed")
        .expect("a close");
    assert_eq!(
        closing,
        json!({"task": "team", "event": "item-closed", "item": "notice/tmp",
            "reason": "superseded", "note": "earlier-holding"})
    );
    stop(&mut service);
}

#[test]
fn the_first_start_opens_a_left_notices_json_once_and_keeps_team_uptimes_notices_in_it() {
    let home = Home::new();
    home.hold(FIRST, "2026-12-01T00:00:00Z");
    let record = json!({"schema": "team-notices/1", "written": "2026-12-02T00:00:00Z",
    "upgraded": ["uptime"],
    "notices": {
        "health/checkpoint": {"source": "health", "key": "checkpoint", "state": "posted",
            "since": "2026-12-02T00:00:00Z", "text": "checkpoint fails", "detail": null,
            "holding": "2026-12-01T00:00:00Z", "opened": "2026-12-02T00:00:00Z",
            "posted": "2026-12-02T00:01:00Z", "message": "1561000000000001001"},
        "quota/seven_day/90/2099-01-01T00:00:00Z": {"source": "quota",
            "key": "seven_day/90/2099-01-01T00:00:00Z", "state": "open", "since": null,
            "text": "the week is at 91%", "detail": null, "holding": null,
            "opened": "2026-12-02T00:00:00Z"},
        "uptime/site": {"source": "uptime", "key": "site", "state": "posted",
            "since": "2026-12-02T00:00:00Z", "text": "site is down", "detail": null,
            "holding": "2026-12-01T00:00:00Z", "opened": "2026-12-02T00:00:00Z",
            "posted": "2026-12-02T00:01:00Z", "message": "1561000000000001002"}
    }});
    fs::write(home.state().join("notices.json"), record.to_string()).expect("the left record");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    let started = Instant::now();
    while !home.state().join("notices.json.moved").exists() {
        assert!(started.elapsed() < MOVE_WAIT, "notices.json was not moved");
        thread::sleep(Duration::from_millis(20));
    }
    let mut ids: Vec<(String, String, bool)> = listed(&client);
    ids.sort();
    assert_eq!(
        ids,
        [
            (
                "notice/health/checkpoint".to_owned(),
                "posted".to_owned(),
                false
            ),
            (format!("notice/quota/{WEEK}"), "open".to_owned(), true),
        ]
    );
    let kept: Value = serde_json::from_slice(
        &fs::read(home.state().join("notices.json")).expect("team-uptime's record"),
    )
    .expect("JSON");
    assert_eq!(
        (
            kept["notices"]
                .as_object()
                .map(|notices| notices.keys().cloned().collect::<Vec<_>>()),
            kept["upgraded"].clone()
        ),
        (
            Some(vec!["uptime/site".to_owned()]),
            json!(["uptime", "health", "offline", "login-refused"])
        )
    );
    stop(&mut service);

    let opened = notice_events(&home).len();
    let mut service = home.serve();
    let client = home.connect(&mut service);
    assert_eq!(listed(&client).len(), 2);
    assert_eq!(notice_events(&home).len(), opened);
    stop(&mut service);
}

#[test]
fn a_withheld_post_names_the_scans_check_only_from_its_own_last_line() {
    use teamd::notices::scan_why;
    assert_eq!(
        scan_why(
            "one\ncontent-scan checks: arguments, input, secrets; refused at secrets:aws-key.\n"
        )
        .as_deref(),
        Some("refused at secrets:aws-key")
    );
    assert_eq!(
        scan_why("content-scan checks: arguments, input; could not decide at input.").as_deref(),
        Some("could not decide at input")
    );
    for said in [
        "",
        "content-scan checks: arguments; refused at secrets:AKIA0123.",
        "content-scan checks: arguments; refused at elsewhere.",
        "content-scan checks: arguments; refused at secrets",
        "content-scan checks: arguments; refused at secrets.\nanother line",
    ] {
        assert_eq!(scan_why(said), None, "{said:?}");
    }
}

#[test]
fn a_door_notice_key_is_its_target_and_effect_key_with_no_whitespace() {
    use team_model::effect::EffectKey;
    assert_eq!(
        teamd::notices::door_key(&EffectKey {
            effect: "door-post".to_owned(),
            target: "coordinator".to_owned(),
            key: "notice/health/a b\tc/post".to_owned(),
        }),
        "coordinator/notice/health/a-b-c/post"
    );
}

fn replayed(lines: &[Value]) -> team_core::replay::Replay {
    let bytes: String = lines.iter().map(|line| format!("{line}\n")).collect();
    let replay = team_core::replay::replay(bytes.as_bytes()).expect("the ledger replays");
    assert!(replay.report.bad.is_empty(), "{:?}", replay.report.bad);
    replay
}

fn door_post(at: &str, event: &str, outcome: Option<&str>) -> Value {
    let mut line = json!({"ts": at, "task": "T5", "event": event, "effect": "door-post",
        "target": "coordinator", "key": "ask/T5/a1"});
    if let (Some(fields), Some(outcome)) = (line.as_object_mut(), outcome) {
        fields.insert("outcome".to_owned(), json!(outcome));
    }
    line
}

#[test]
fn an_interrupted_door_post_wants_a_door_notice_until_the_post_is_made_again() {
    use team_core::effects::Claim;
    use team_model::effect::EffectKey;
    let key = EffectKey {
        effect: "door-post".to_owned(),
        target: "coordinator".to_owned(),
        key: "ask/T5/a1".to_owned(),
    };
    let claim = Claim {
        task: "T5".to_owned(),
        key: key.clone(),
    };
    let mut lines = vec![
        json!({"ts": "2026-12-09T09:00:00Z", "task": "T5", "event": "opened", "path": "small",
            "project": "p", "type": "feature", "title": "t", "branch": "b", "base": "dev",
            "base_sha": "s", "worktree": "w"}),
        door_post("2026-12-09T10:00:00Z", "effect-claimed", None),
        door_post("2026-12-09T10:05:00Z", "effect-settled", Some("failed")),
    ];
    let replay = replayed(&lines);
    let wanted = teamd::notices::door_wanted(
        &replay.notices,
        &replay.effects,
        std::slice::from_ref(&claim),
    );
    assert_eq!(wanted.len(), 1);
    assert_eq!(wanted[0].key, format!("{}/{}", key.target, key.key));
    assert!(
        wanted[0]
            .text
            .starts_with("teamd stopped during a post to coordinator (ask/T5/a1)")
    );
    assert_eq!(
        wanted[0].detail,
        Some(
            json!({"task": "T5", "effect": "door-post", "target": "coordinator", "key": "ask/T5/a1"})
        )
    );

    let notice = team_core::items::notices::Notice {
        id: team_model::ids::ItemId::new("notice/door/coordinator/ask/T5/a1").expect("an item id"),
        source: "door".to_owned(),
        key: wanted[0].key.clone(),
        state: team_core::items::notices::State::Posted,
        since: None,
        text: wanted[0].text.clone(),
        detail: wanted[0].detail.clone(),
        opened: "2026-12-09T10:06:00Z".to_owned(),
        tried: None,
        posted: Some("2026-12-09T10:06:00Z".to_owned()),
        message: None,
        reminded: None,
        ended: None,
        holding: None,
    };
    lines.push(team_core::items::notices::opened_line(&notice));
    let replay = replayed(&lines);
    assert_eq!(
        teamd::notices::door_wanted(&replay.notices, &replay.effects, &[]).len(),
        1,
        "a standing door notice stays wanted while its post stays failed"
    );
    lines.push(door_post("2026-12-09T11:00:00Z", "effect-claimed", None));
    lines.push(door_post(
        "2026-12-09T11:00:01Z",
        "effect-settled",
        Some("done"),
    ));
    let replay = replayed(&lines);
    assert_eq!(
        teamd::notices::door_wanted(&replay.notices, &replay.effects, &[claim]).len(),
        0,
        "the post made again ends the door notice's cause"
    );
}

#[test]
fn a_deferred_word_wants_a_word_notice_until_it_is_confirmed() {
    let opened = json!({"ts": "2026-12-07T09:00:00Z", "task": "T3", "event": "opened", "path": "small",
        "project": "p", "type": "feature", "title": "t", "branch": "b", "base": "dev", "base_sha": "s",
        "worktree": "w"});
    let approved = json!({"ts": "2026-12-07T10:00:00Z", "task": "T3", "event": "merge-approved",
        "url": "https://github.com/o/r/pull/12", "head": "abcdef1", "message": "201"});
    let deferred = json!({"ts": "2026-12-07T10:01:00Z", "task": "T3", "event": "word-deferred",
        "word": "merge-approved/T3/201", "reason": "down"});
    let standing = |lines: &[Value]| {
        let replay = replayed(lines);
        let words: Vec<_> = replay
            .words
            .all()
            .iter()
            .filter(|word| word.state == team_model::word::WordState::Deferred)
            .cloned()
            .collect();
        teamd::notices::word_wanted(&words)
    };
    let wanted = standing(&[opened.clone(), approved.clone(), deferred.clone()]);
    assert_eq!(wanted.len(), 1);
    assert_eq!(wanted[0].key, "merge-approved/T3/201");
    assert_eq!(
        wanted[0].text,
        "Daniel's merge-approved word on T3 (message 201) is deferred: teamd reads it again at each heartbeat and acts on it once it holds."
    );
    let confirmed = json!({"ts": "2026-12-07T11:00:00Z", "task": "T3", "event": "word-confirmed",
        "word": "merge-approved/T3/201"});
    assert!(
        standing(&[opened, approved, deferred, confirmed]).is_empty(),
        "the confirmed word ends the word notice's cause"
    );
}
