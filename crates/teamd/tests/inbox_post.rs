#![cfg(test)]

use serde_json::{Value, json};
use team_core::held::Text;
use teamd::inbox_post::{
    DIGEST_FOOT, cut, digest_lines, digest_waiting, foot, health_read, health_view, link, pack,
    resources_line, sent_before, stowed_awaiting_resume,
};

fn lines(text: &[&str]) -> Vec<String> {
    text.iter().map(|line| (*line).to_owned()).collect()
}

fn event(task: &str, kind: &str, fields: &Value) -> Value {
    let mut event = json!({"ts": "2026-12-01T00:00:00Z", "task": task, "event": kind});
    if let (Some(object), Some(more)) = (event.as_object_mut(), fields.as_object()) {
        object.extend(more.clone());
    }
    event
}

fn stowed(task: &str, roles: &Value) -> Vec<Value> {
    vec![
        event(task, "opened", &json!({"title": "a task", "kind": "build"})),
        event(
            task,
            "stowed",
            &json!({"machine": "m", "worktrees": [], "roles": roles}),
        ),
    ]
}

#[test]
fn the_post_packs_whole_lines_into_messages_of_at_most_the_limit() {
    let long = "x".repeat(8);
    let packed = pack(&lines(&[&long, &long, &long, "y"]), 17);
    assert_eq!(
        packed,
        vec![format!("{long}\n{long}"), format!("{long}\ny")]
    );
    assert!(packed.iter().all(|message| message.chars().count() <= 17));
    assert_eq!(pack(&lines(&["a", "b"]), 2000), vec!["a\nb".to_owned()]);
    assert_eq!(pack(&[], 2000), Vec::<String>::new());
}

#[test]
fn a_line_longer_than_the_limit_goes_as_a_message_of_its_own() {
    let long = "z".repeat(30);
    assert_eq!(
        pack(&lines(&["a", &long, "b"]), 10),
        vec!["a".to_owned(), long, "b".to_owned()]
    );
}

#[test]
fn the_foot_asks_for_answers_only_while_something_waits() {
    assert_eq!(
        foot(true, 1_765_000_000),
        "-# Answer by number, as \"1 yes, 2 no\"; posted <t:1765000000:R>"
    );
    assert_eq!(foot(false, 1_765_000_000), "-# Posted <t:1765000000:R>");
}

#[test]
fn the_resources_line_names_each_stowed_task_waiting_to_resume() {
    assert_eq!(resources_line("plenty", &[]), "Resources: plenty");
    assert_eq!(
        resources_line("tight", &["T3".to_owned()]),
        "Resources: tight; T3 stowed, waiting to resume"
    );
    assert_eq!(
        resources_line(
            "tight",
            &["T3".to_owned(), "T12".to_owned(), "T40".to_owned()]
        ),
        "Resources: tight; T3, T12 and T40 stowed, waiting to resume"
    );
}

#[test]
fn only_open_tasks_stowed_with_roles_wait_to_resume_in_task_number_order() {
    let mut closed = stowed("T5", &json!(["builder"]));
    closed.push(event("T5", "closed", &json!({})));
    let events = [
        stowed("T12", &json!(["builder"])),
        stowed("T3", &json!(["planner"])),
        stowed("T4", &json!([])),
        closed,
        vec![event(
            "T6",
            "opened",
            &json!({"title": "t", "kind": "build"}),
        )],
    ]
    .concat();
    let ledger: String = events.iter().map(|event| format!("{event}\n")).collect();
    assert_eq!(
        stowed_awaiting_resume(&Text::of(ledger.as_bytes())).unwrap(),
        vec!["T3".to_owned(), "T12".to_owned()]
    );
}

#[test]
fn the_health_view_gives_its_line_none_or_unreadable() {
    assert_eq!(
        health_view(r#"{"schema":"team-health/1","line":"**Health**: ok"}"#),
        Some(Some("**Health**: ok".to_owned()))
    );
    assert_eq!(
        health_view(r#"{"schema":"team-health/1","line":null}"#),
        Some(None)
    );
    assert_eq!(
        health_view(r#"{"schema":"team-health/2","line":"x"}"#),
        None
    );
    assert_eq!(health_view(r#"{"schema":"team-health/1","line":3}"#), None);
    assert_eq!(health_view(r#"{"schema":"team-health/1"}"#), None);
    assert_eq!(health_view("not json"), None);
    assert_eq!(health_view(""), None);
}

#[test]
fn a_health_view_printed_with_a_failing_exit_is_shown_as_it_is() {
    let view = r#"{"schema":"team-health/1","ok":false,"line":"**Health**: the heartbeat last ran <t:1:R>"}"#;
    assert_eq!(
        health_read(Some(1), view, ""),
        Ok(Some(
            "**Health**: the heartbeat last ran <t:1:R>".to_owned()
        ))
    );
    assert_eq!(
        health_read(Some(1), r#"{"schema":"team-health/1","line":null}"#, "said"),
        Ok(None)
    );
}

#[test]
fn with_no_view_the_health_reason_is_the_last_line_said_else_the_exit() {
    assert_eq!(
        health_read(
            Some(1),
            "not a view",
            "team-timers: first\nteam-timers: last\n\n"
        ),
        Err("team-timers: last".to_owned())
    );
    assert_eq!(
        health_read(Some(3), "", ""),
        Err("team-timers health exited 3 with no view".to_owned())
    );
    assert_eq!(
        health_read(Some(0), "", " \n"),
        Err("team-timers health exited 0 with no view".to_owned())
    );
    assert_eq!(
        health_read(None, "", ""),
        Err("team-timers health was ended by a signal with no view".to_owned())
    );
}

#[test]
fn a_failed_message_names_the_messages_that_went_before_it() {
    assert_eq!(
        sent_before("refused; nothing was posted", &[], 1, 3),
        "refused; nothing was posted"
    );
    assert_eq!(
        sent_before("refused; nothing was posted", &["1".to_owned()], 2, 4),
        "refused; message 2 of 4 was not posted, and the 1 before it went: 1"
    );
    assert_eq!(
        sent_before("refused", &["1".to_owned(), "2".to_owned()], 3, 3),
        "refused; message 3 of 3 was not posted, and the 2 before it went: 1, 2"
    );
    assert_eq!(
        sent_before(
            "nothing was posted; nothing was posted",
            &["1".to_owned()],
            2,
            2
        ),
        "nothing was posted; message 2 of 2 was not posted, and the 1 before it went: 1"
    );
}

#[test]
fn an_unknown_health_reason_is_cut_at_the_limit_with_dots() {
    assert_eq!(cut("short", 150), "short");
    let long = "w".repeat(200);
    let cut_text = cut(&long, 150);
    assert_eq!(cut_text.chars().count(), 150);
    assert!(cut_text.ends_with("..."));
}

#[test]
fn the_digest_drops_each_items_unblocks_and_says_where_answers_count() {
    let list = lines(&[
        "**Waiting on you**",
        "- **1** T5's plan - unblocks 2 (T6, T7)",
        "- **2** T8's PR - unblocks 0",
        "- **3** T9's ask",
        "Not an item - unblocks 4",
    ]);
    assert_eq!(
        digest_waiting(&list, false),
        lines(&[
            "**Waiting on you**",
            "- **1** T5's plan",
            "- **2** T8's PR",
            "- **3** T9's ask",
            "Not an item - unblocks 4",
            DIGEST_FOOT,
        ])
    );
    assert_eq!(
        digest_waiting(&list, true),
        lines(&[
            "**Waiting on you**",
            "- **1** T5's plan - unblocks 2 (T6, T7)",
            "- **2** T8's PR",
            "- **3** T9's ask",
            "Not an item - unblocks 4",
            DIGEST_FOOT,
        ])
    );
}

#[test]
fn a_digest_with_nothing_waiting_has_no_answer_line() {
    let list = lines(&["Nothing waits on you."]);
    assert_eq!(digest_waiting(&list, false), list);
}

#[test]
fn the_digest_joins_head_list_and_tail_with_blank_lines_dropping_empty_parts() {
    assert_eq!(
        digest_lines("Head", &lines(&["- **1** a"]), "Tail\nmore"),
        lines(&["Head", "", "- **1** a", "", "Tail", "more"])
    );
    assert_eq!(
        digest_lines("", &lines(&["- **1** a"]), ""),
        lines(&["- **1** a"])
    );
}

#[test]
fn a_link_needs_the_guild_and_the_channel_else_names_the_message_and_place() {
    assert_eq!(
        link(Some("1"), Some("2"), "coordinator", "3"),
        "https://discord.com/channels/1/2/3"
    );
    assert_eq!(
        link(None, Some("2"), "assistant", "3"),
        "message 3 in #assistant"
    );
    assert_eq!(
        link(Some("1"), None, "coordinator", "3"),
        "message 3 in #coordinator"
    );
}
