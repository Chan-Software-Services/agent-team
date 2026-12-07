#![cfg(test)]

use std::time::Duration;

use serde_json::{Map, json};
use team_core::door::{DEADLINE, Delivery, Job, JobKind, Jobs};
use team_model::error::{Class, Reason};
use team_model::ids::DoorKind;

fn job(id: &str, kind: JobKind, what: &str) -> Job {
    let mut fields = Map::new();
    fields.insert("message".to_owned(), json!({"door": "discord", "id": "7"}));
    Job {
        id: id.to_owned(),
        door: DoorKind::Discord,
        kind,
        what: what.to_owned(),
        fields,
        deadline: "2026-12-07T10:00:30Z".to_owned(),
        wait: DEADLINE,
    }
}

fn ids(jobs: &[Job]) -> Vec<&str> {
    jobs.iter().map(|job| job.id.as_str()).collect()
}

#[test]
fn the_job_kinds_are_the_specs_six_by_their_wire_names() {
    assert_eq!(
        JobKind::ALL
            .iter()
            .map(|kind| kind.name())
            .collect::<Vec<_>>(),
        [
            "read-source",
            "post",
            "edit",
            "retract",
            "conversation-open",
            "conversation-archive"
        ]
    );
    assert_eq!(DEADLINE, Duration::from_secs(30));
}

#[test]
fn a_job_queued_with_no_door_connected_waits_and_is_sent_when_the_door_connects() {
    let mut jobs = Jobs::new();
    assert_eq!(
        jobs.queue(job("j-1", JobKind::ReadSource, "the read")),
        None
    );
    assert_eq!(jobs.delivery("j-1"), Some(Delivery::Waiting));
    let (connection, sent) = jobs.connect(DoorKind::Discord);
    assert_eq!(ids(&sent), ["j-1"]);
    assert_eq!(jobs.delivery("j-1"), Some(Delivery::Sent { connection }));
    assert_eq!(jobs.connected(DoorKind::Discord), Some(connection));
}

#[test]
fn a_job_queued_while_its_door_is_connected_is_sent_on_that_connection_at_once() {
    let mut jobs = Jobs::new();
    let (connection, sent) = jobs.connect(DoorKind::Discord);
    assert!(sent.is_empty());
    assert_eq!(
        jobs.queue(job("j-1", JobKind::Post, "the post")),
        Some(connection)
    );
    assert_eq!(jobs.delivery("j-1"), Some(Delivery::Sent { connection }));
}

#[test]
fn an_answered_job_is_gone_and_a_second_answer_is_refused_naming_it() {
    let mut jobs = Jobs::new();
    jobs.connect(DoorKind::Discord);
    jobs.queue(job("j-1", JobKind::Edit, "the edit"));
    let answered = jobs
        .answer(Some(DoorKind::Discord), "j-1")
        .expect("answered");
    assert_eq!(answered.what, "the edit");
    assert_eq!(jobs.delivery("j-1"), None);
    let again = jobs
        .answer(Some(DoorKind::Discord), "j-1")
        .expect_err("answered already");
    assert_eq!(again.class, Class::Refused);
    assert_eq!(again.reason, Reason::NoSuchDoorJob("j-1".to_owned()));
    assert!(jobs.pending().is_empty());
}

#[test]
fn a_job_no_door_took_by_its_deadline_answers_unavailable_with_the_specs_words() {
    let mut jobs = Jobs::new();
    jobs.queue(job("j-1", JobKind::ReadSource, "the read of message 7"));
    let error = jobs.expire("j-1").expect("it was waiting");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.to_string(),
        "door-discord is not connected: the read of message 7 was not done; nothing is logged"
    );
    assert_eq!(jobs.expire("j-1"), None);
    assert!(jobs.answer(Some(DoorKind::Discord), "j-1").is_err());
}

#[test]
fn a_job_taken_and_not_answered_by_its_deadline_says_it_may_be_done() {
    let mut jobs = Jobs::new();
    jobs.connect(DoorKind::Discord);
    jobs.queue(job("j-1", JobKind::Post, "the post to T1's conversation"));
    let error = jobs.expire("j-1").expect("it was sent");
    assert_eq!(error.class, Class::Unavailable);
    assert_eq!(
        error.to_string(),
        "door-discord took the post to T1's conversation but did not answer within 30 seconds, so it may or may not be done"
    );
}

#[test]
fn a_job_taken_and_not_answered_is_sent_again_on_reconnect_in_queue_order() {
    let mut jobs = Jobs::new();
    let (first, _) = jobs.connect(DoorKind::Discord);
    jobs.queue(job("j-1", JobKind::Post, "the post"));
    jobs.queue(job("j-2", JobKind::Retract, "the retract"));
    assert!(jobs.disconnect(DoorKind::Discord, first));
    assert_eq!(jobs.connected(DoorKind::Discord), None);
    assert_eq!(
        jobs.delivery("j-1"),
        Some(Delivery::Sent { connection: first })
    );
    assert_eq!(jobs.queue(job("j-3", JobKind::Edit, "the edit")), None);
    jobs.answer(Some(DoorKind::Discord), "j-2")
        .expect("a late answer counts");
    let (second, sent) = jobs.connect(DoorKind::Discord);
    assert_ne!(first, second);
    assert_eq!(ids(&sent), ["j-1", "j-3"]);
    assert_eq!(
        jobs.delivery("j-3"),
        Some(Delivery::Sent { connection: second })
    );
}

#[test]
fn an_answer_naming_a_door_reaches_only_that_doors_job_and_one_naming_none_reaches_any() {
    let mut jobs = Jobs::new();
    jobs.queue(job("j-1", JobKind::Post, "the post"));
    jobs.queue(job("j-2", JobKind::Post, "the second post"));
    assert_eq!(
        jobs.answer(Some(DoorKind::Discord), "j-1")
            .expect("its own door")
            .id,
        "j-1"
    );
    assert_eq!(jobs.answer(None, "j-2").expect("any door").id, "j-2");
    assert_eq!(
        jobs.answer(None, "j-3")
            .expect_err("no such job")
            .to_string(),
        "no door job j-3 waits for its result: it was answered already, its caller stopped waiting, or teamd restarted since"
    );
}

#[test]
fn a_newer_connection_replaces_the_older_and_the_older_ending_leaves_it_connected() {
    let mut jobs = Jobs::new();
    let (first, _) = jobs.connect(DoorKind::Discord);
    jobs.queue(job("j-1", JobKind::ConversationOpen, "the open"));
    let (second, sent) = jobs.connect(DoorKind::Discord);
    assert_eq!(ids(&sent), ["j-1"]);
    assert!(!jobs.disconnect(DoorKind::Discord, first));
    assert_eq!(jobs.connected(DoorKind::Discord), Some(second));
    assert_eq!(
        jobs.queue(job("j-2", JobKind::ConversationArchive, "the archive")),
        Some(second)
    );
}
