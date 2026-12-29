#![cfg(test)]

use std::time::Duration;

use serde_json::{Value, json};
use team_api::wire::Unblocks;
use team_api::wire::{InboxItem, InboxShownItem};
use team_core::held::Text;
use teamd::merge_list::{Due, HOUR, Latest, MergeItem, due, merge_items, snowflake_ms, start_age};

const EPOCH_MS: u64 = 1_420_070_400_000;
const T0: u64 = 1_800_000_000_000;

fn id_at(ms: u64) -> String {
    ((ms - EPOCH_MS) << 22).to_string()
}

fn minutes(count: u64) -> Duration {
    Duration::from_secs(count * 60)
}

fn item(url: &str, text: &str) -> MergeItem {
    MergeItem {
        item: format!("request/pr/{url}"),
        text: text.to_owned(),
    }
}

fn shown(number: u32, url: &str, line: &str) -> InboxShownItem {
    InboxShownItem {
        number,
        item: Some(format!("request/pr/{url}")),
        line: line.to_owned(),
    }
}

const PR: &str = "https://github.com/o/r/pull/1";
const TEXT: &str = "T9 a fix: ready to merge at abc1234";

fn line(text: &str) -> String {
    format!("- **1** {text} <{PR}> - unblocks 1 (1 PR)")
}

fn latest(shown: &[InboxShownItem], age: Duration) -> Option<Latest<'_>> {
    Some(Latest { shown, age })
}

#[test]
fn nothing_is_due_with_no_merge_item() {
    assert_eq!(due(&[], None, HOUR), Due::No);
    let other = [shown(1, PR, "- **1** x")];
    assert_eq!(due(&[], latest(&other, HOUR * 2), HOUR), Due::No);
}

#[test]
fn nothing_is_due_while_every_merge_item_is_shown_at_its_head() {
    let rows = [shown(1, PR, &line(TEXT))];
    assert_eq!(
        due(&[item(PR, TEXT)], latest(&rows, HOUR * 5), HOUR),
        Due::No
    );
}

#[test]
fn a_new_merge_item_with_no_post_is_due_now() {
    assert_eq!(due(&[item(PR, TEXT)], None, HOUR), Due::Now);
}

#[test]
fn a_new_item_waits_out_the_hour_since_the_latest_post() {
    let rows = [shown(1, "https://github.com/o/r/pull/2", "- **1** other")];
    let items = [item(PR, TEXT)];
    assert_eq!(due(&items, latest(&rows, HOUR), HOUR), Due::Now);
    assert_eq!(due(&items, latest(&rows, HOUR * 3), HOUR), Due::Now);
    assert_eq!(
        due(&items, latest(&rows, minutes(30)), HOUR),
        Due::After(minutes(30))
    );
    assert_eq!(
        due(&items, latest(&rows, Duration::ZERO), HOUR),
        Due::After(HOUR)
    );
}

#[test]
fn a_new_head_of_a_shown_pr_is_new() {
    let rows = [shown(1, PR, &line(TEXT))];
    assert_eq!(
        due(
            &[item(PR, "T9 a fix: ready to merge at def5678")],
            latest(&rows, HOUR),
            HOUR
        ),
        Due::Now
    );
}

#[test]
fn a_head_the_digest_showed_is_not_new() {
    let rows = [shown(4, PR, &line(TEXT))];
    assert_eq!(due(&[item(PR, TEXT)], latest(&rows, HOUR), HOUR), Due::No);
}

#[test]
fn a_title_with_markdown_characters_is_read_as_it_was_posted() {
    let text = "T9 *bold* _x_ `code` [a](b): ready to merge at abc1234";
    let rows = [shown(1, PR, &line(text))];
    assert_eq!(due(&[item(PR, text)], latest(&rows, HOUR), HOUR), Due::No);
    assert_eq!(
        due(
            &[item(
                PR,
                "T9 *bold* _x_ `code` [a](b): ready to merge at 0000000"
            )],
            latest(&rows, HOUR),
            HOUR
        ),
        Due::Now
    );
}

#[test]
fn a_line_of_another_item_does_not_show_a_merge_item() {
    let rows = [shown(1, "https://github.com/o/r/pull/2", &line(TEXT))];
    assert_eq!(due(&[item(PR, TEXT)], latest(&rows, HOUR), HOUR), Due::Now);
}

fn candidate(rule: &str, url: &str, text: &str) -> InboxItem {
    InboxItem {
        number: 1,
        item: format!("request/pr/{url}"),
        key: format!("pr {url}"),
        rule: rule.to_owned(),
        task: "T9".to_owned(),
        text: text.to_owned(),
        link: None,
        since: None,
        unblocks: Unblocks::default(),
        name: format!("pr T9 {url}"),
        line: String::new(),
    }
}

#[test]
fn only_the_items_of_rule_merge_ready_are_merge_items() {
    let items = [
        candidate("merge-ready", PR, TEXT),
        candidate("ask", "x", "a question"),
        candidate("interview", "y", "an interview"),
    ];
    assert_eq!(merge_items(&items), vec![item(PR, TEXT)]);
}

fn post(ts: &str, first: &str) -> String {
    json!({"ts": ts, "task": "team", "event": "inbox-posted", "place": "coordinator",
        "messages": [{"door": "discord", "id": first}], "items": []})
    .to_string()
}

fn note(id: &str) -> String {
    json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "asked",
        "message": {"door": "discord", "id": id}})
    .to_string()
}

fn ledger(lines: &[String]) -> Text {
    let mut text = lines.join("\n");
    text.push('\n');
    Text::of(text.as_bytes())
}

#[test]
fn a_snowflakes_time_is_its_id_shifted_from_the_discord_epoch() {
    assert_eq!(snowflake_ms(&id_at(T0)), Some(T0));
    assert_eq!(snowflake_ms("12x"), None);
    assert_eq!(snowflake_ms(""), None);
}

#[test]
fn the_age_at_a_start_is_the_discord_time_from_the_post_to_the_newest_id_the_ledger_holds() {
    let lines = [
        post("2026-12-01T10:00:00Z", &id_at(T0)),
        note(&id_at(T0 + 30 * 60 * 1000)),
    ];
    assert_eq!(start_age(&ledger(&lines), HOUR), minutes(30));
}

#[test]
fn a_quiet_discord_after_the_post_leaves_the_age_at_nothing_so_the_whole_hour_is_waited() {
    let lines = [post("2026-12-01T10:00:00Z", &id_at(T0))];
    let age = start_age(&ledger(&lines), HOUR);
    assert_eq!(age, Duration::ZERO);
    let rows = [shown(1, "https://github.com/o/r/pull/2", "- **1** other")];
    assert_eq!(
        due(&[item(PR, TEXT)], latest(&rows, age), HOUR),
        Due::After(HOUR)
    );
}

#[test]
fn the_age_at_a_start_is_clamped_to_zero_to_an_hour() {
    let long = [
        post("2026-12-01T10:00:00Z", &id_at(T0)),
        note(&id_at(T0 + 5 * 3600 * 1000)),
    ];
    assert_eq!(start_age(&ledger(&long), HOUR), HOUR);
    let before = [
        post("2026-12-01T10:00:00Z", &id_at(T0 + 1000)),
        note(&id_at(T0)),
    ];
    assert_eq!(start_age(&ledger(&before), HOUR), Duration::ZERO);
}

#[test]
fn the_latest_post_of_any_place_counts() {
    let digest: Value =
        serde_json::from_str(&post("2026-12-01T10:00:00Z", &id_at(T0 + 600_000))).expect("a line");
    let mut digest = digest;
    digest["place"] = json!("assistant");
    let lines = [
        post("2026-12-01T09:00:00Z", &id_at(T0)),
        digest.to_string(),
        note(&id_at(T0 + 1_200_000)),
    ];
    assert_eq!(start_age(&ledger(&lines), HOUR), minutes(10));
}

#[test]
fn neither_the_posts_ts_nor_the_system_clock_enters_the_age() {
    let id = id_at(T0);
    let later = id_at(T0 + 30 * 60 * 1000);
    let sane = [post("2026-12-01T10:00:00Z", &id), note(&later)];
    let ahead = [post("2026-12-01T18:00:00Z", &id), note(&later)];
    assert_eq!(start_age(&ledger(&sane), HOUR), minutes(30));
    assert_eq!(start_age(&ledger(&ahead), HOUR), minutes(30));
}

#[test]
fn a_ledger_with_no_post_or_no_readable_id_gives_no_age() {
    assert_eq!(
        start_age(&ledger(&[note(&id_at(T0))]), HOUR),
        Duration::ZERO
    );
    assert_eq!(start_age(&Text::of(b""), HOUR), Duration::ZERO);
    let lines = [post("2026-12-01T10:00:00Z", "not-an-id"), note(&id_at(T0))];
    assert_eq!(start_age(&ledger(&lines), HOUR), Duration::ZERO);
}
