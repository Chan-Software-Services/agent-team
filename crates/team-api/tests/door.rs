#![cfg(test)]

use serde_json::json;
use team_api::door::{PostJob, name_fault};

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
