#![cfg(test)]

use serde_json::json;
use team_api::door::{PostJob, ReadSourceJob, SourceAnswer, name_fault};

#[test]
fn an_attachments_name_is_not_empty_and_holds_no_slash_or_control_character() {
    let cases = [
        ("shot.png", None),
        ("a shot \u{e9}.png", None),
        ("", Some("its name is empty")),
        ("a/shot.png", Some("its name holds a slash")),
        ("a\nshot.png", Some("its name holds a control character")),
        ("a\u{7f}.png", Some("its name holds a control character")),
    ];
    for (name, fault) in cases {
        assert_eq!(name_fault(name), fault, "{name:?}");
    }
}

#[test]
fn a_post_job_mentions_the_owner_only_when_asked_and_says_so_only_then() {
    let post = json!({"place": "coordinator", "text": "hello", "attachments": [], "mentions": "users", "flags": 0});
    let job: PostJob = serde_json::from_value(post.clone()).expect("a post job");
    assert!(!job.mention_owner);
    assert_eq!(serde_json::to_value(&job).expect("its JSON"), post);
    let asked = PostJob {
        mention_owner: true,
        ..job
    };
    let mut expected = post;
    expected["mention_owner"] = json!(true);
    assert_eq!(serde_json::to_value(&asked).expect("its JSON"), expected);
}

#[test]
fn a_read_and_its_found_answer_carry_since_only_when_there_is_a_bound() {
    let read = json!({"message": {"door": "discord", "id": "7"}, "places": ["coordinator"]});
    let job: ReadSourceJob = serde_json::from_value(read.clone()).expect("a read job");
    assert_eq!(job.since, None);
    assert_eq!(serde_json::to_value(&job).expect("its JSON"), read);
    let mut bounded = read;
    bounded["since"] = json!({"door": "discord", "id": "5"});
    let job: ReadSourceJob = serde_json::from_value(bounded.clone()).expect("a bounded read");
    assert_eq!(serde_json::to_value(&job).expect("its JSON"), bounded);

    let found = json!({
        "read": "found", "from_owner": true, "author": "daniel (1)",
        "place": {"conversation": {"door": "discord", "id": "9"}, "role": "coordinator"},
        "created": "2026-12-07T10:05:00Z", "edited": false, "content": "yes",
    });
    let answer: SourceAnswer = serde_json::from_value(found.clone()).expect("a found answer");
    assert!(matches!(answer, SourceAnswer::Found { since: None, .. }));
    assert_eq!(serde_json::to_value(&answer).expect("its JSON"), found);
    let mut timed = found;
    timed["since"] = json!("2026-12-07T10:04:00Z");
    let answer: SourceAnswer = serde_json::from_value(timed.clone()).expect("a timed answer");
    assert_eq!(serde_json::to_value(&answer).expect("its JSON"), timed);
}
