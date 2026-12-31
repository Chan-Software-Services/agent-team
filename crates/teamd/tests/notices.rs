#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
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

struct Home {
    root: PathBuf,
    _removed_on_drop: tempfile::TempDir,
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
        let directory = common::home();
        let root = directory.path().to_path_buf();
        fs::create_dir_all(root.join("records")).expect("the team home");
        fs::create_dir_all(root.join("code/bin/lib")).expect("the code checkout");
        fs::create_dir_all(common::xdg_runtime_dir(&root)).expect("the runtime directory");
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
        let home = Home {
            root,
            _removed_on_drop: directory,
        };
        home.machine(FIRST);
        home.watched();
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

    fn watched(&self) {
        fs::create_dir_all(self.state()).expect("the state directory");
        fs::write(
            self.state().join("probe.json"),
            json!({"checked_at": now(), "reachable": true, "tip": null, "lease": null}).to_string(),
        )
        .expect("the lease watch's probe");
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
            .stderr(Stdio::null())
            .spawn()
            .expect("teamd serve starts")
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
        assert_eq!(error.class(), Class::Refused, "{error}");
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

fn left_record() -> Value {
    json!({"schema": "team-notices/1", "written": "2026-12-02T00:00:00Z",
    "upgraded": ["uptime"],
    "notices": {
        "health/checkpoint": {"source": "health", "key": "checkpoint", "state": "posted",
            "since": "2026-12-02T00:00:00Z", "text": "checkpoint fails", "detail": null,
            "holding": "2026-12-01T00:00:00Z", "opened": "2026-12-02T00:00:00Z",
            "posted": "2026-12-02T00:01:00Z", "message": "1001"},
        "quota/seven_day/90/2099-01-01T00:00:00Z": {"source": "quota",
            "key": "seven_day/90/2099-01-01T00:00:00Z", "state": "open", "since": null,
            "text": "the week is at 91%", "detail": null, "holding": null,
            "opened": "2026-12-02T00:00:00Z"},
        "uptime/site": {"source": "uptime", "key": "site", "state": "posted",
            "since": "2026-12-02T00:00:00Z", "text": "site is down", "detail": null,
            "holding": "2026-12-01T00:00:00Z", "opened": "2026-12-02T00:00:00Z",
            "posted": "2026-12-02T00:01:00Z", "message": "1002"}
    }})
}

#[test]
fn a_left_notices_json_kept_at_a_start_that_cannot_read_the_lease_moves_before_the_next_judging() {
    let home = Home::new();
    home.hold(FIRST, "2026-12-01T00:00:00Z");
    fs::write(home.state().join("notices.json"), left_record().to_string())
        .expect("the left record");
    fs::remove_file(home.state().join("probe.json")).expect("the probe goes");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    assert!(listed(&client).is_empty());
    assert!(home.events().is_empty(), "{:?}", home.events());
    assert!(home.state().join("notices.json").exists());

    home.watched();
    let kept = judge(
        &client,
        "health",
        vec![problem("checkpoint", "checkpoint fails")],
    );
    assert_eq!(
        (kept.opened, kept.closed.len()),
        (Vec::<String>::new(), 0),
        "the notice the last posts opened stands"
    );
    assert_eq!(listed(&client).len(), 3);
    assert!(home.state().join("notices.json.moved").exists());
    stop(&mut service);
}

#[test]
fn the_holders_first_start_opens_a_left_notices_json_once_its_uptime_outages_too_and_leaves_no_record()
 {
    let home = Home::new();
    home.hold(FIRST, "2026-12-01T00:00:00Z");
    fs::write(home.state().join("notices.json"), left_record().to_string())
        .expect("the left record");

    home.hold(SECOND, "2026-12-02T00:00:00Z");
    let mut service = home.serve();
    let client = home.connect(&mut service);
    assert!(listed(&client).is_empty());
    assert!(home.events().is_empty(), "{:?}", home.events());
    assert!(home.state().join("notices.json").exists());
    stop(&mut service);

    home.hold(FIRST, "2026-12-01T00:00:00Z");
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
            ("notice/uptime/site".to_owned(), "posted".to_owned(), false),
        ]
    );
    assert!(!home.state().join("notices.json").exists());
    stop(&mut service);

    let opened = notice_events(&home).len();
    let mut service = home.serve();
    let client = home.connect(&mut service);
    assert_eq!(listed(&client).len(), 3);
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
    use team_model::effect::{EffectKey, EffectKind};
    assert_eq!(
        teamd::notices::door_key(&EffectKey {
            effect: EffectKind::DoorPost.into(),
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

fn door_post(at: &str, (target, key): (&str, &str), outcome: Option<&str>) -> Value {
    let event = if outcome.is_some() {
        "effect-settled"
    } else {
        "effect-claimed"
    };
    let mut line = json!({"ts": at, "task": "T5", "event": event, "effect": "door-post",
        "target": target, "key": key});
    if let (Some(fields), Some(outcome)) = (line.as_object_mut(), outcome) {
        fields.insert("outcome".to_owned(), json!(outcome));
    }
    line
}

fn went(at: &str, post: (&str, &str), outcome: &str) -> [Value; 2] {
    [
        door_post(at, post, None),
        door_post(at, post, Some(outcome)),
    ]
}

fn value(event: &team_model::event::NewEvent) -> Value {
    Value::Object(event.object().expect("an event"))
}

fn door_notice(wanted: &team_core::items::notices::Wanted) -> Value {
    let opened = team_core::items::notices::opened_line(&team_core::items::notices::Notice {
        id: team_model::ids::ItemId::new(format!("notice/door/{}", wanted.key))
            .expect("an item id"),
        source: "door".to_owned(),
        key: wanted.key.clone(),
        state: team_core::items::notices::State::Posted,
        since: None,
        text: wanted.text.clone(),
        detail: wanted.detail.clone(),
        opened: "2026-12-09T10:06:00Z".to_owned(),
        tried: None,
        posted: Some("2026-12-09T10:06:00Z".to_owned()),
        message: None,
        reminded: None,
        ended: None,
        holding: None,
    })
    .expect("the notice opens");
    value(&opened)
}

fn opened_t5() -> Value {
    json!({"ts": "2026-12-09T09:00:00Z", "task": "T5", "event": "opened", "path": "small",
        "project": "p", "type": "feature", "title": "t", "branch": "b", "base": "dev",
        "base_sha": "s", "worktree": "w"})
}

#[test]
fn only_a_post_claimed_after_the_interruption_was_recorded_ends_its_door_notice() {
    use team_core::effects::Claim;
    use team_model::effect::{EffectKey, EffectKind};
    let at = "2026-12-09T10:00:00Z";
    let first = ("coordinator", "ask-0a1b");
    let second = ("coordinator", "ask-3e4f");
    let claim = Claim {
        task: "T5".to_owned(),
        key: EffectKey {
            effect: EffectKind::DoorPost.into(),
            target: first.0.to_owned(),
            key: first.1.to_owned(),
        },
    };
    let claimed = |post| door_post(at, post, None);
    let done = |post| door_post(at, post, Some("done"));
    let failed = |post| door_post(at, post, Some("failed"));
    let wanted = |posts: &[Value]| {
        let mut lines = vec![opened_t5()];
        lines.extend_from_slice(posts);
        let replay = replayed(&lines);
        teamd::notices::door_wanted(
            &replay.notices,
            &replay.effects,
            &replay.over(),
            std::slice::from_ref(&claim),
        )
        .len()
    };
    let overtaken = [claimed(first), claimed(second), done(second), failed(first)];
    assert_eq!(wanted(&overtaken), 1, "the second went out before the stop");
    let settled_after = [claimed(first), claimed(second), failed(first), done(second)];
    assert_eq!(
        wanted(&settled_after),
        1,
        "the second was claimed before the stop"
    );
    let claimed_after = [claimed(first), failed(first), claimed(second), done(second)];
    assert_eq!(wanted(&claimed_after), 0, "the second made the first again");
    let unsent = [
        claimed(first),
        failed(first),
        claimed(second),
        failed(second),
    ];
    assert_eq!(wanted(&unsent), 1, "the second never went out");
}

#[test]
fn an_interrupted_door_post_handed_on_wants_a_door_notice_only_while_its_task_is_open() {
    use team_core::effects::Claim;
    use team_model::effect::{EffectKey, EffectKind};
    let post = ("coordinator", "ask-0a1b");
    let claim = Claim {
        task: "T5".to_owned(),
        key: EffectKey {
            effect: EffectKind::DoorPost.into(),
            target: post.0.to_owned(),
            key: post.1.to_owned(),
        },
    };
    let wanted = |lines: &[Value]| {
        let replay = replayed(lines);
        teamd::notices::door_wanted(
            &replay.notices,
            &replay.effects,
            &replay.over(),
            std::slice::from_ref(&claim),
        )
        .len()
    };
    let mut lines = vec![opened_t5()];
    lines.extend(went("2026-12-09T10:00:00Z", post, "failed"));
    assert_eq!(wanted(&lines), 1, "its task is open");
    lines.push(
        json!({"ts": "2026-12-09T11:00:00Z", "task": "T5", "event": "closed",
        "archive": [], "returned": [], "kept": []}),
    );
    assert_eq!(wanted(&lines), 0, "its task is over");
}

#[test]
fn an_interrupted_door_post_wants_a_door_notice_until_a_later_one_of_its_kind_goes_out_there() {
    use team_core::effects::Claim;
    use team_model::effect::{EffectKey, EffectKind};
    let opened = opened_t5();
    for (interrupted, others, again) in [
        (
            ("coordinator", "inbox-0a1b"),
            vec![
                ("assistant", "inbox-1c2d"),
                ("coordinator", "post-1c2d"),
                ("coordinator", "ask-1c2d"),
            ],
            ("coordinator", "inbox-3e4f"),
        ),
        (
            ("1563", "ask-0a1b"),
            vec![("1563", "post-1c2d"), ("1564", "ask-1c2d")],
            ("1563", "ask-3e4f"),
        ),
        (
            ("1563", "post-0a1b"),
            vec![("1564", "post-1c2d")],
            ("1563", "post-3e4f"),
        ),
        (
            ("coordinator", "notice/health/push/post"),
            vec![("coordinator", "notice/health/level/post")],
            ("coordinator", "notice/health/push/post"),
        ),
        (
            (
                "coordinator",
                "notice/health/push/remind@2026-12-09T10:00:00Z",
            ),
            vec![("coordinator", "notice/health/level/end")],
            ("coordinator", "notice/health/push/end"),
        ),
    ] {
        let claim = Claim {
            task: "T5".to_owned(),
            key: EffectKey {
                effect: EffectKind::DoorPost.into(),
                target: interrupted.0.to_owned(),
                key: interrupted.1.to_owned(),
            },
        };
        let mut lines = vec![opened.clone()];
        if again != interrupted {
            lines.extend(went(
                "2026-12-09T09:30:00Z",
                (again.0, &format!("{}00", again.1)),
                "done",
            ));
        }
        lines.extend(went("2026-12-09T10:00:00Z", interrupted, "failed"));
        let replay = replayed(&lines);
        let wanted = teamd::notices::door_wanted(
            &replay.notices,
            &replay.effects,
            &replay.over(),
            std::slice::from_ref(&claim),
        );
        assert_eq!(wanted.len(), 1, "{interrupted:?}");
        assert_eq!(
            wanted[0].key,
            format!("{}/{}", interrupted.0, interrupted.1)
        );
        assert_eq!(
            wanted[0].text,
            format!(
                "teamd stopped during a post to {} ({}), so it may not have gone out: check there, and make it again if it did not. This notice closes once a later one of its kind goes out there, claimed after the interruption was recorded, or once its task closes.",
                interrupted.0, interrupted.1
            )
        );
        assert_eq!(
            wanted[0].detail,
            Some(
                json!({"task": "T5", "effect": "door-post", "target": interrupted.0,
                "key": interrupted.1})
            )
        );

        lines.push(door_notice(&wanted[0]));
        for other in others {
            lines.extend(went("2026-12-09T10:10:00Z", other, "done"));
        }
        if again != interrupted {
            lines.extend(went(
                "2026-12-09T10:20:00Z",
                (again.0, &format!("{}11", again.1)),
                "failed",
            ));
        }
        let stands = |lines: &[Value]| {
            let replay = replayed(lines);
            teamd::notices::door_wanted(&replay.notices, &replay.effects, &replay.over(), &[]).len()
        };
        assert_eq!(stands(&lines), 1, "{interrupted:?} has no later post yet");
        let mut closed = lines.clone();
        closed.push(
            json!({"ts": "2026-12-09T11:00:00Z", "task": "T5", "event": "closed",
            "archive": [], "returned": [], "kept": []}),
        );
        lines.extend(went("2026-12-09T11:00:00Z", again, "done"));
        assert_eq!(stands(&lines), 0, "{interrupted:?} ends with {again:?}");
        assert_eq!(stands(&closed), 0, "{interrupted:?} ends with its task");
    }
}

fn opening(at: &str, task: &str, (target, key): (&str, &str), outcome: Option<&str>) -> Value {
    let mut line = door_post(at, (target, key), outcome);
    line["task"] = json!(task);
    line["effect"] = json!("conversation-open");
    line
}

#[test]
fn an_interrupted_opening_wants_a_door_notice_of_its_own_until_an_opening_of_its_kind_is_made_there()
 {
    use team_core::effects::Claim;
    use team_model::effect::{EffectKey, EffectKind};
    for (task, interrupted, others, again, text) in [
        (
            "T5",
            ("coordinator", "open-T5-task"),
            vec![
                ("interview", "open-T5-interview"),
                ("coordinator", "open-T6-task"),
            ],
            ("coordinator", "open-T5-task"),
            "teamd stopped during the opening of a thread for T5 under #coordinator (open-T5-task), so it may have opened a thread no line names: look under #coordinator for it, and archive it if it is there. This notice closes once a later opening of its kind is made there, claimed after the interruption was recorded, or once its task closes.",
        ),
        (
            "team",
            ("assistant", "open-assistant-0a1b2c3d"),
            vec![("coordinator", "open-T5-task")],
            ("assistant", "open-assistant-3e4f5a6b"),
            "teamd stopped during the opening of a thread under #assistant (open-assistant-0a1b2c3d), so it may have opened a thread no line names: look under #assistant for it, and archive it if it is there. This notice closes once a later opening of its kind is made there, claimed after the interruption was recorded.",
        ),
    ] {
        let claim = Claim {
            task: task.to_owned(),
            key: EffectKey {
                effect: EffectKind::ConversationOpen.into(),
                target: interrupted.0.to_owned(),
                key: interrupted.1.to_owned(),
            },
        };
        let at = "2026-12-09T10:00:00Z";
        let mut lines = vec![
            opened_t5(),
            opening(at, task, interrupted, None),
            opening(at, task, interrupted, Some("failed")),
        ];
        let replay = replayed(&lines);
        let wanted = teamd::notices::door_wanted(
            &replay.notices,
            &replay.effects,
            &replay.over(),
            std::slice::from_ref(&claim),
        );
        assert_eq!(wanted.len(), 1, "{interrupted:?}");
        assert_eq!(
            wanted[0].key,
            format!("{}/{}", interrupted.0, interrupted.1)
        );
        assert_eq!(wanted[0].text, text);

        lines.push(door_notice(&wanted[0]));
        for other in others {
            let later = "2026-12-09T10:10:00Z";
            lines.extend([
                opening(later, "T5", other, None),
                opening(later, "T5", other, Some("done")),
            ]);
        }
        let stands = |lines: &[Value]| {
            let replay = replayed(lines);
            teamd::notices::door_wanted(&replay.notices, &replay.effects, &replay.over(), &[]).len()
        };
        assert_eq!(stands(&lines), 1, "{interrupted:?} is not opened yet");
        let mut refused = lines.clone();
        refused.extend([
            opening(at, task, again, None),
            opening(at, task, again, Some("failed")),
        ]);
        assert_eq!(stands(&refused), 1, "{interrupted:?} was refused again");
        lines.extend([
            opening(at, task, again, None),
            opening(at, task, again, Some("done")),
        ]);
        assert_eq!(stands(&lines), 0, "{interrupted:?} ends with {again:?}");
    }
}

#[test]
fn an_interrupted_archiving_or_retract_wants_no_notice() {
    use team_core::effects::Claim;
    use team_model::effect::{EffectKey, EffectName};
    for (effect, key) in [
        ("conversation-archive", "archive-0a1b2c3d"),
        ("attachment-retract", "retract-901"),
    ] {
        let at = "2026-12-09T10:00:00Z";
        let mut claimed = door_post(at, ("800", key), None);
        let mut failed = door_post(at, ("800", key), Some("failed"));
        claimed["effect"] = json!(effect);
        failed["effect"] = json!(effect);
        let replay = replayed(&[opened_t5(), claimed, failed]);
        let claim = Claim {
            task: "T5".to_owned(),
            key: EffectKey {
                effect: EffectName::from_word(effect),
                target: "800".to_owned(),
                key: key.to_owned(),
            },
        };
        assert!(
            teamd::notices::door_wanted(
                &replay.notices,
                &replay.effects,
                &replay.over(),
                std::slice::from_ref(&claim),
            )
            .is_empty(),
            "{effect}"
        );
    }
}

const WORD_NOW: &str = "2026-12-07T12:00:00Z";
const TEAMD_UP_AN_HOUR: &str = "2026-12-07T11:00:00Z";

fn deferred_word(deferred_at: &str) -> Vec<Value> {
    vec![
        json!({"ts": "2026-12-07T09:00:00Z", "task": "T3", "event": "opened", "path": "small",
            "project": "p", "type": "feature", "title": "t", "branch": "b", "base": "dev",
            "base_sha": "s", "worktree": "w"}),
        json!({"ts": "2026-12-07T09:30:00Z", "task": "T3", "event": "plan-approved",
            "by": "Daniel", "ask": "plan", "plan": {"plan.md": "0"}, "message": "201"}),
        json!({"ts": deferred_at, "task": "T3", "event": "word-deferred",
            "word": "plan-approved/T3/201", "reason": "down"}),
    ]
}

fn confirmed_word(deferred_at: &str) -> Vec<Value> {
    let mut lines = deferred_word(deferred_at);
    lines.push(
        json!({"ts": deferred_at, "task": "T3", "event": "word-confirmed",
        "word": "plan-approved/T3/201"}),
    );
    lines
}

fn posted_notice(source: &str, key: &str) -> [Value; 2] {
    let notice = team_core::items::notices::Notice {
        id: team_model::ids::ItemId::new(format!("notice/{source}/{key}")).expect("an item id"),
        source: source.to_owned(),
        key: key.to_owned(),
        state: team_core::items::notices::State::Open,
        since: None,
        text: "the deferral".to_owned(),
        detail: None,
        opened: "2026-12-07T10:11:00Z".to_owned(),
        tried: None,
        posted: None,
        message: None,
        reminded: None,
        ended: None,
        holding: None,
    };
    [
        value(&team_core::items::notices::opened_line(&notice).expect("the notice opens")),
        value(&team_core::items::notices::surfaced_line(
            &notice,
            &[],
            &notice.text,
            &team_model::ids::Ts::new("2026-12-07T10:11:00Z").expect("a time"),
        )),
    ]
}

fn words_wanted(lines: &[Value], started: &str) -> Vec<team_core::items::notices::Wanted> {
    let replay = replayed(lines);
    let now = Time::parse(WORD_NOW).expect("a time");
    teamd::notices::word_wanted(&replay.notices, &replay.words, started, now)
}

#[test]
fn a_deferred_word_wants_a_word_notice_once_its_deferral_has_stood_10_minutes() {
    let young = words_wanted(&deferred_word("2026-12-07T11:50:01Z"), TEAMD_UP_AN_HOUR);
    assert!(young.is_empty(), "9 minutes 59 seconds: {young:?}");
    let wanted = words_wanted(&deferred_word("2026-12-07T11:50:00Z"), TEAMD_UP_AN_HOUR);
    assert_eq!(wanted.len(), 1, "10 minutes");
    assert_eq!(wanted[0].key, "plan-approved/T3/201");
    assert_eq!(
        wanted[0].text,
        "Daniel's plan-approved word on T3 (message 201) is deferred: teamd reads it again at each heartbeat and acts on it once it holds."
    );
}

#[test]
fn a_deferrals_10_minutes_count_from_the_start_of_a_teamd_that_started_after_it() {
    let hour_old = deferred_word("2026-12-07T11:00:00Z");
    let young = words_wanted(&hour_old, "2026-12-07T11:50:01Z");
    assert!(young.is_empty(), "up 9 minutes 59 seconds: {young:?}");
    assert_eq!(
        words_wanted(&hour_old, "2026-12-07T11:50:00Z").len(),
        1,
        "up 10 minutes"
    );
}

#[test]
fn a_standing_word_notice_is_wanted_at_any_age_until_the_word_is_confirmed() {
    let just_started = "2026-12-07T11:59:59Z";
    let key = "plan-approved/T3/201";
    let mut deferred = deferred_word("2026-12-07T11:59:59Z");
    deferred.extend(posted_notice("word", key));
    let states: Vec<_> = replayed(&deferred)
        .notices
        .standing()
        .iter()
        .map(|notice| notice.state)
        .collect();
    assert_eq!(states, [team_core::items::notices::State::Posted]);
    let wanted = words_wanted(&deferred, just_started);
    assert_eq!(wanted.len(), 1, "a posted notice stays wanted");
    assert_eq!(wanted[0].key, key);
    let mut others = deferred_word("2026-12-07T11:59:59Z");
    others.extend(posted_notice("word", "plan-approved/T3/202"));
    others.extend(posted_notice("door", key));
    let wanted = words_wanted(&others, just_started);
    assert!(
        wanted.is_empty(),
        "another word's or source's notice is not this word's: {wanted:?}"
    );
    let mut confirmed = confirmed_word("2026-12-07T10:01:00Z");
    confirmed.extend(posted_notice("word", key));
    let wanted = words_wanted(&confirmed, just_started);
    assert!(
        wanted.is_empty(),
        "the confirmed word ends the word notice's cause: {wanted:?}"
    );
}

#[test]
fn an_old_deferred_merge_word_wants_no_notice_and_ends_the_one_that_stands() {
    let mut lines = deferred_word("2026-12-07T10:00:00Z");
    lines.extend([
        json!({"ts": "2026-12-07T09:31:00Z", "task": "T3", "event": "merge-approved",
            "url": "https://github.com/o/r/pull/3", "message": "202"}),
        json!({"ts": "2026-12-07T10:00:00Z", "task": "T3", "event": "word-deferred",
            "word": "merge-approved/T3/202", "reason": "down"}),
    ]);
    lines.extend(posted_notice("word", "merge-approved/T3/202"));
    let wanted: Vec<_> = words_wanted(&lines, TEAMD_UP_AN_HOUR)
        .into_iter()
        .map(|wanted| wanted.key)
        .collect();
    assert_eq!(wanted, ["plan-approved/T3/201"]);
}

#[test]
fn a_time_that_cannot_be_counted_from_never_hides_a_deferral() {
    let ahead = deferred_word("2026-12-07T13:00:00Z");
    assert_eq!(words_wanted(&ahead, WORD_NOW).len(), 1, "stamped ahead");
    for started in ["no time", "2026-12-07T13:00:00Z"] {
        let old = words_wanted(&deferred_word("2026-12-07T11:50:00Z"), started);
        assert_eq!(old.len(), 1, "{started}: the deferral stood 10 minutes");
        let young = words_wanted(&deferred_word("2026-12-07T11:50:01Z"), started);
        assert!(young.is_empty(), "{started}: {young:?}");
    }
    for deferred_at in ["2026-12-07T09:31:00Z", "2026-12-07T13:00:00Z"] {
        let wanted = words_wanted(&confirmed_word(deferred_at), TEAMD_UP_AN_HOUR);
        assert!(wanted.is_empty(), "a confirmed word: {wanted:?}");
    }
}

mod resolved_at {
    use team_model::zone::Shown;
    use teamd::notices::local_clock;

    #[test]
    fn a_resolved_time_is_the_zones_wall_time_at_that_instant_and_utc_marked_when_the_zone_is_unread()
     {
        let at = "2026-12-09T12:30:00Z";
        let kiritimati = Shown::named("Pacific/Kiritimati").expect("a zone");
        assert_eq!(local_clock(at, &kiritimati), "02:30");
        assert_eq!(local_clock(at, &Shown::utc()), "12:30");
        assert_eq!(local_clock(at, &Shown::fallback()), "12:30 UTC");
        assert_eq!(local_clock("no time", &kiritimati), "an unknown time");
    }

    #[test]
    fn a_resolved_time_across_a_daylight_saving_change_uses_the_offset_at_its_instant() {
        let paris = Shown::named("Europe/Paris").expect("a zone");
        assert_eq!(local_clock("2026-03-29T00:59:00Z", &paris), "01:59");
        assert_eq!(local_clock("2026-03-29T01:00:00Z", &paris), "03:00");
    }
}
