#![cfg(test)]

use team_core::replay;
use team_model::ids::DoorRef;

const LEDGER: &str = concat!(
    r#"{"ts":"2026-12-07T10:00:00Z","task":"T7","event":"thread","discord_thread":"100"}"#,
    "\n",
    r#"{"ts":"2026-12-07T10:01:00Z","task":"T7","event":"interview-thread","discord_thread":"200"}"#,
    "\n",
    r#"{"ts":"2026-12-07T10:02:00Z","task":"T7","event":"image-posted","thread":"interview","discord_thread":"200","discord_message":"201","file":"a.png"}"#,
    "\n",
    r#"{"ts":"2026-12-07T10:03:00Z","task":"T7","event":"image-posted","thread":"task","discord_thread":"100","discord_message":"101","file":"b.png"}"#,
    "\n",
    r#"{"v":2,"ts":"2026-12-07T10:04:00Z","task":"T7","event":"conversation","conversation":{"door":"discord","id":"300"}}"#,
    "\n",
    r#"{"v":2,"ts":"2026-12-07T10:05:00Z","task":"T7","event":"attachment-posted","conversation_kind":"interview","conversation":{"door":"discord","id":"200"},"message":{"door":"discord","id":"202"},"file":"c.png"}"#,
    "\n",
    r#"{"v":2,"ts":"2026-12-07T10:06:00Z","task":"T7","event":"attachment-retracted","conversation_kind":"interview","conversation":{"door":"discord","id":"200"},"message":{"door":"discord","id":"201"}}"#,
    "\n",
    r#"{"ts":"2026-12-07T10:07:00Z","task":"T8","event":"note","text":"no conversation"}"#,
    "\n",
);

fn discord(id: &str) -> DoorRef {
    DoorRef::discord(id).unwrap_or_else(|error| panic!("{error}"))
}

#[test]
fn the_replay_holds_each_tasks_latest_conversations_and_its_interview_images() {
    let replayed = replay::replay(LEDGER.as_bytes()).unwrap_or_else(|error| panic!("{error}"));
    let seven = replayed
        .conversations
        .of("T7")
        .unwrap_or_else(|| panic!("T7 has conversations"));
    assert_eq!(seven.conversation, Some(discord("300")));
    assert_eq!(seven.interview, Some(discord("200")));
    assert_eq!(seven.interview_image("201"), Some(&discord("200")));
    assert_eq!(seven.interview_image("202"), Some(&discord("200")));
    assert_eq!(seven.interview_image("101"), None);
    assert!(seven.retracted("201"));
    assert!(!seven.retracted("202"));
    assert!(replayed.conversations.of("T8").is_none());
}
