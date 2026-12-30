#![cfg(test)]

mod home;

use std::fs;
use std::path::PathBuf;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use home::{Engine, Home, executable, now};
use serde_json::{Value, json};
use team_api::client::{Client, Events, Next};
use team_api::wire::{AppendRequest, DoorJob, DoorJobResult, PostInboxRequest, StreamFrame};
use team_model::lease::RECORD;
use teamd::background::Background;
use teamd::merge_list::Spacing;

const HOUR: Duration = Duration::from_secs(2);
const RETRY: Duration = Duration::from_secs(1);
const WAIT: Duration = Duration::from_secs(15);
const QUIET: Duration = Duration::from_millis(1500);
const URL: &str = "https://github.com/o/r/pull/9";
const RAN: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":0}"#;
const EPOCH_MS: u64 = 1_420_070_400_000;

fn candidate(head: &str) -> Value {
    json!({"key": format!("pr {URL}"), "rule": "merge-ready", "item": format!("request/pr/{URL}"),
        "task": "T9", "text": format!("T9 Nine: ready to merge at {head}"), "link": URL,
        "since": "2026-12-08T08:00:00Z", "unblocks": {"tasks": 1, "tickets": 0, "prs": 1},
        "name": format!("pr T9 {URL} at {head}")})
}

fn id_at(ms: u64) -> String {
    ((ms - EPOCH_MS) << 22).to_string()
}

fn now_ms() -> u64 {
    u64::try_from(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .expect("after the epoch")
            .as_millis(),
    )
    .expect("a time in range")
}

struct Setup {
    jobs: &'static [Background],
    held_elsewhere: Option<&'static str>,
    ledger: Vec<String>,
    spacing: Spacing,
}

impl Default for Setup {
    fn default() -> Setup {
        Setup {
            jobs: &[Background::Inbox, Background::MergeList],
            held_elsewhere: None,
            ledger: Vec::new(),
            spacing: Spacing {
                hour: HOUR,
                retry: RETRY,
            },
        }
    }
}

struct World {
    served: Engine,
    door: Client,
    jobs: Events,
    answer: PathBuf,
    started: Instant,
    home: Home,
}

fn world(setup: Setup, candidates: &Value) -> World {
    let home = Home::new();
    if let Some(holder) = setup.held_elsewhere {
        home.probe(None);
        let at = now();
        fs::write(
            home.state().join(RECORD),
            json!({"commit": "c0ffee", "holder": holder, "epoch": 1, "state": "held",
                "taken_at": at, "written_at": at})
            .to_string(),
        )
        .expect("the lease record");
    }
    let rules = home.code().join("bin/lib");
    fs::create_dir_all(&rules).expect("the rules' directory");
    let answer = home.root().join("answer.json");
    fs::write(&answer, candidates.to_string()).expect("the answer");
    executable(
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
    home.platform()
        .script_exit(&home.code().join("bin/lib/content-scan"), 0);
    for event in &setup.ledger {
        home.append_outside(event);
    }
    let served = home.serve_with(setup.jobs, |parts| parts.merge_list = setup.spacing);
    let (door, jobs) = served.door();
    World {
        served,
        door,
        jobs,
        answer,
        started: Instant::now(),
        home,
    }
}

impl World {
    fn job_within(&mut self, wait: Duration) -> Option<DoorJob> {
        let until = Instant::now() + wait;
        loop {
            let left = until.saturating_duration_since(Instant::now());
            match self
                .door
                .next_within(&mut self.jobs, left)
                .expect("a frame")
            {
                Next::Frame(StreamFrame::Job { data }) => return Some(data),
                Next::Frame(_) => {}
                Next::Quiet => return None,
                Next::Ended | Next::UnreadJob(_) => panic!("the door's stream ended"),
            }
        }
    }

    fn answer_with(&self, job: &DoorJob, result: &Value) {
        self.door
            .door_result(
                &job.id,
                &DoorJobResult(result.as_object().expect("an object").clone()),
            )
            .expect("the result is taken");
    }

    fn went(&self, job: &DoorJob, id: &str) {
        self.answer_with(job, &json!({"messages": [{"door": "discord", "id": id}]}));
    }

    fn failed(&self, job: &DoorJob) {
        self.answer_with(
            job,
            &json!({"messages": [], "failure": {"class": "unavailable", "reason": "Discord is down"}}),
        );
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
        self.home
            .text()
            .lines()
            .filter_map(|line| serde_json::from_str::<Value>(line).ok())
            .filter(|event| event["event"] == kind)
            .collect()
    }

    fn posted(&self) -> Vec<Value> {
        self.logged("inbox-posted")
    }

    fn until_closed(&self) -> Value {
        let until = Instant::now() + WAIT;
        loop {
            if let Some(closed) = self.logged("item-closed").pop() {
                return closed;
            }
            assert!(Instant::now() < until, "no item closed in the ledger");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    fn until_posted(&self, count: usize) {
        let until = Instant::now() + WAIT;
        while self.posted().len() < count {
            assert!(Instant::now() < until, "no post {count} in the ledger");
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

fn fields(job: &DoorJob) -> serde_json::Map<String, Value> {
    job.work.fields().expect("its fields")
}

fn post_at(ms: u64) -> String {
    json!({"ts": "2026-12-01T00:00:00Z", "task": "team", "event": "inbox-posted",
        "place": "coordinator", "messages": [{"door": "discord", "id": id_at(ms)}],
        "items": []})
    .to_string()
}

fn old_post() -> String {
    post_at(now_ms())
}

fn noted_at(ms: u64) -> String {
    json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "asked",
        "message": {"door": "discord", "id": id_at(ms)}})
    .to_string()
}

#[test]
fn a_serve_with_the_inbox_off_posts_no_list() {
    let mut world = world(
        Setup {
            jobs: &[],
            ..Setup::default()
        },
        &json!([candidate("abc1234")]),
    );
    assert!(world.job_within(QUIET).is_none());
    assert_eq!(world.posted(), Vec::<Value>::new());
}

#[test]
fn a_new_merge_item_is_posted_once_with_the_ping_and_the_coordinators_own_post_has_none() {
    let mut world = world(Setup::default(), &json!([candidate("abc1234")]));
    let job = world.job_within(WAIT).expect("the keeper posts");
    let sent = fields(&job);
    assert_eq!(sent["place"], json!("coordinator"));
    assert_eq!(sent["mention_owner"], json!(true));
    assert!(
        sent["text"]
            .as_str()
            .expect("text")
            .contains("T9 Nine: ready to merge at abc1234"),
        "{sent:?}"
    );
    world.went(&job, "7001");
    world.until_posted(1);
    let posted = world.posted();
    assert_eq!(posted[0]["place"], json!("coordinator"));
    assert_eq!(
        posted[0]["messages"],
        json!([{"door": "discord", "id": "7001"}])
    );

    assert!(
        world.job_within(HOUR + QUIET).is_none(),
        "nothing new joined, so no second list"
    );
    assert_eq!(world.posted().len(), 1);

    let client = world.served.client();
    let asked = std::thread::spawn(move || client.post_inbox(&PostInboxRequest::default()));
    let Some(own) = world.job_within(WAIT) else {
        panic!(
            "no job: {:?}\n{}",
            asked.is_finished().then(|| asked.join()),
            world.served.log.text()
        );
    };
    assert!(
        fields(&own)
            .get("mention_owner")
            .is_none_or(|ping| ping == &json!(false)),
        "{:?}",
        fields(&own)
    );
    world.went(&own, "7002");
    asked.join().expect("the caller ends").expect("the post");
}

#[test]
fn a_head_new_since_a_recent_post_is_posted_at_the_hour_after_it_and_not_before() {
    let mut world = world(
        Setup {
            ledger: vec![old_post()],
            ..Setup::default()
        },
        &json!([candidate("abc1234")]),
    );
    assert!(
        world
            .job_within(HOUR - Duration::from_millis(600))
            .is_none(),
        "the post was just made"
    );
    let job = world
        .job_within(WAIT)
        .expect("the keeper posts at the hour");
    assert!(
        world.started.elapsed() >= HOUR,
        "posted after {:?}",
        world.started.elapsed()
    );
    world.went(&job, "7003");
}

#[test]
fn a_new_head_of_a_listed_pr_is_posted_again_and_the_same_head_is_not() {
    let mut world = world(Setup::default(), &json!([candidate("abc1234")]));
    let job = world.job_within(WAIT).expect("the first list");
    world.went(&job, "7004");
    world.until_posted(1);
    assert!(world.job_within(HOUR + QUIET).is_none());

    world.rules(&json!([candidate("def5678")]));
    let Some(again) = world.job_within(WAIT) else {
        panic!("no job\n{}", world.served.log.text());
    };
    assert!(
        fields(&again)["text"]
            .as_str()
            .expect("text")
            .contains("at def5678")
    );
    world.went(&again, "7005");
    world.until_posted(2);
}

#[test]
fn a_held_pr_item_the_rules_no_longer_give_closes_at_the_next_read_and_no_list_is_posted_for_it() {
    let mut world = world(
        Setup {
            ledger: vec![old_post()],
            spacing: Spacing {
                hour: HOUR * 3,
                retry: RETRY,
            },
            ..Setup::default()
        },
        &json!([candidate("abc1234")]),
    );
    let until = Instant::now() + WAIT;
    while world.logged("item-opened").is_empty() {
        assert!(Instant::now() < until, "the item is never held");
        std::thread::sleep(Duration::from_millis(20));
    }

    world.rules(&json!([]));
    let closed = world.until_closed();
    assert_eq!(closed["item"], json!(format!("request/pr/{URL}")));
    assert_eq!(closed["reason"], json!("settled"));
    assert!(
        world.job_within(HOUR * 3 + QUIET).is_none(),
        "the hour passed with no PR to name"
    );
    assert_eq!(world.posted().len(), 1);
}

#[test]
fn a_machine_that_does_not_hold_the_lease_posts_nothing() {
    let mut world = world(
        Setup {
            held_elsewhere: Some("box-2"),
            ..Setup::default()
        },
        &json!([candidate("abc1234")]),
    );
    assert!(world.job_within(RETRY * 2 + QUIET).is_none());
    assert_eq!(world.posted(), Vec::<Value>::new());
}

#[test]
fn a_failed_post_is_tried_again_after_the_retry_while_the_item_is_still_new() {
    let mut world = world(Setup::default(), &json!([candidate("abc1234")]));
    let first = world.job_within(WAIT).expect("the first try");
    let failed_at = Instant::now();
    world.failed(&first);
    let second = world.job_within(WAIT).expect("the second try");
    assert!(
        failed_at.elapsed() >= RETRY - Duration::from_millis(200),
        "tried again after {:?}",
        failed_at.elapsed()
    );
    assert_eq!(fields(&second)["mention_owner"], json!(true));
    world.went(&second, "7006");
    world.until_posted(1);
}

#[test]
fn a_keeper_started_after_a_post_counts_the_discord_time_since_it_and_waits_only_the_rest() {
    let before = now_ms() - 10_000;
    let mut world = world(
        Setup {
            ledger: vec![post_at(before), noted_at(before + 1_000)],
            ..Setup::default()
        },
        &json!([candidate("abc1234")]),
    );
    assert!(
        world.job_within(Duration::from_millis(700)).is_none(),
        "the post was a second of Discord time before the newest message"
    );
    let job = world
        .job_within(HOUR - Duration::from_millis(500))
        .expect("the keeper posts before a whole hour passes");
    assert!(world.started.elapsed() >= Duration::from_millis(900));
    world.went(&job, "7007");
}
