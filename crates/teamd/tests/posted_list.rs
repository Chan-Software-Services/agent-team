#![cfg(test)]

mod support;

use std::collections::BTreeSet;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use support::{Layout, Served};
use team_api::client::{Client, Events, Next};
use team_api::wire::{AppendRequest, DoorJob, DoorJobResult, PostInboxRequest, StreamFrame};
use team_clock::{Clock, SystemClock};
use team_core::ledger::ledger_path;
use team_model::ids::DoorKind;
use team_model::lease::{PROBE, Probe, RECORD};
use team_platform::Platform;
use teamd::background::Asked;
use teamd::doors;

const WAIT: Duration = Duration::from_secs(15);
const QUIET: Duration = Duration::from_millis(1500);
const URL: &str = "https://github.com/o/r/pull/9";
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const LINE: &str = "T9 Nine: ready to merge at abc1234";

fn merge_ready() -> Value {
    json!({"key": format!("pr {URL}"), "rule": "merge-ready", "item": format!("request/pr/{URL}"),
        "task": "T9", "text": LINE, "link": URL,
        "since": "2026-12-08T08:00:00Z", "unblocks": {"tasks": 1, "tickets": 0, "prs": 1},
        "name": format!("pr T9 {URL} at abc1234")})
}

struct World {
    served: Served,
    door: Client,
    jobs: Events,
    answer: PathBuf,
}

fn stub(path: &PathBuf, script: &str) {
    fs::write(path, script).expect("the stub");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("its mode");
}

fn world(candidates: &Value) -> World {
    let layout = Layout::new(Some(std::process::id()));
    let platform = Arc::clone(&layout.platform);
    let config = platform.config_dir();
    fs::create_dir_all(&config).expect("the config directory");
    fs::write(config.join("home"), format!("{}\n", layout.home.display()))
        .expect("the team home's name");
    fs::write(config.join("machine"), "box-1\n").expect("the machine");
    let state = platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let at = format!("{:.0}", SystemClock.now());
    fs::write(
        state.join(PROBE),
        serde_json::to_vec(&Probe {
            checked_at: at.clone(),
            reachable: true,
            tip: None,
            lease: None,
            unchanged_seconds: 0,
        })
        .expect("the probe's bytes"),
    )
    .expect("the probe");
    fs::write(
        state.join(RECORD),
        json!({"commit": "c0ffee", "holder": "box-1", "epoch": 1, "state": "held",
            "taken_at": at, "written_at": at})
        .to_string(),
    )
    .expect("the lease record");
    let rules = layout.code.join("bin/lib");
    fs::create_dir_all(&rules).expect("the rules' directory");
    let answer = layout.root.path().join("answer.json");
    fs::write(&answer, candidates.to_string()).expect("the answer");
    stub(
        &rules.join("inbox-rules"),
        &format!(
            "#!/bin/sh\n# Triggers:\n#   ran\n#\ncat '{}'\n",
            answer.display()
        ),
    );
    fs::write(
        rules.join("discord-channels"),
        "coordinator=1\nassistant=1005\n",
    )
    .expect("the channels");
    platform.script_exit(&layout.code.join("bin/lib/content-scan"), 0);
    let mut parts = layout.parts();
    parts.asked = Asked::AllBut(BTreeSet::new());
    parts.code = layout.code.clone();
    let served = layout.serve(parts);
    doors::write_token(platform.as_ref(), DoorKind::Discord, false).expect("the token is written");
    assert!(served.shared.doors.reload(platform.as_ref()).is_empty());
    let token = fs::read_to_string(doors::token_path(platform.as_ref(), DoorKind::Discord))
        .expect("the token");
    let door = Client::connect_as_door(&platform.runtime_dir(), served.home(), token.trim())
        .expect("the door");
    let jobs = door.events(None).expect("the door's stream");
    World {
        served,
        door,
        jobs,
        answer,
    }
}

impl World {
    fn list_within(&mut self, wait: Duration) -> Option<DoorJob> {
        let until = Instant::now() + wait;
        loop {
            let left = until.saturating_duration_since(Instant::now());
            match self
                .door
                .next_within(&mut self.jobs, left)
                .expect("a frame")
            {
                Next::Frame(StreamFrame::Job { data }) if holds_the_item(&data) => {
                    return Some(data);
                }
                Next::Frame(_) => {}
                Next::Quiet => return None,
                Next::Ended | Next::UnreadJob(_) => panic!("the door's stream ended"),
            }
        }
    }

    fn went(&self, job: &DoorJob, id: &str) {
        let result = json!({"messages": [{"door": "discord", "id": id}]});
        self.door
            .door_result(
                &job.id,
                &DoorJobResult(result.as_object().expect("an object").clone()),
            )
            .expect("the result is taken");
    }

    fn rules(&self, candidates: &Value) {
        fs::write(&self.answer, candidates.to_string()).expect("the answer");
        self.served
            .client()
            .append(&AppendRequest {
                writer: "team-run-approved".to_owned(),
                event: serde_json::from_str(RAN).expect("a JSON event"),
                wait_seconds: Some(5),
                key: None,
            })
            .expect("the append");
        self.served.shared.inbox.beat();
    }

    fn logged(&self, kind: &str) -> Vec<Value> {
        fs::read_to_string(ledger_path(self.served.home()))
            .unwrap_or_default()
            .lines()
            .filter_map(|line| serde_json::from_str::<Value>(line).ok())
            .filter(|event| event["event"] == kind)
            .collect()
    }

    fn until_logged(&self, kind: &str) -> Value {
        let until = Instant::now() + WAIT;
        loop {
            if let Some(logged) = self.logged(kind).pop() {
                return logged;
            }
            assert!(Instant::now() < until, "no {kind} in the ledger");
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

fn fields(job: &DoorJob) -> serde_json::Map<String, Value> {
    job.work.fields().expect("its fields")
}

fn holds_the_item(job: &DoorJob) -> bool {
    fields(job)
        .get("text")
        .and_then(Value::as_str)
        .is_some_and(|text| text.contains(LINE))
}

#[test]
fn a_new_merge_item_goes_out_only_in_the_list_the_coordinator_posts_which_pings_nobody() {
    let mut world = world(&json!([merge_ready()]));
    let opened = world.until_logged("item-opened");
    assert_eq!(opened["item"], json!(format!("request/pr/{URL}")));
    assert!(world.list_within(QUIET).is_none(), "teamd posts no list");
    assert_eq!(world.logged("inbox-posted"), Vec::<Value>::new());

    let client = world.served.client();
    let asked = std::thread::spawn(move || client.post_inbox(&PostInboxRequest::default()));
    let Some(list) = world.list_within(WAIT) else {
        panic!("no list: {}", world.served.log.text());
    };
    let sent = fields(&list);
    assert_eq!(sent["place"], json!("coordinator"));
    assert!(
        sent.get("mention_owner")
            .is_none_or(|ping| ping == &json!(false)),
        "{sent:?}"
    );
    world.went(&list, "7001");
    asked.join().expect("the caller ends").expect("the post");
    let posted = world.logged("inbox-posted");
    assert_eq!(posted.len(), 1);
    assert_eq!(posted[0]["place"], json!("coordinator"));
    assert_eq!(
        posted[0]["messages"],
        json!([{"door": "discord", "id": "7001"}])
    );
}

#[test]
fn a_held_merge_item_the_rules_no_longer_give_closes_at_the_next_read() {
    let world = world(&json!([merge_ready()]));
    world.until_logged("item-opened");
    world.rules(&json!([]));
    let closed = world.until_logged("item-closed");
    assert_eq!(closed["item"], json!(format!("request/pr/{URL}")));
    assert_eq!(closed["reason"], json!("settled"));
}
