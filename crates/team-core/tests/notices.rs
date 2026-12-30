#![cfg(test)]

use serde_json::{Value, json};
use team_core::items::notices::{
    self, Do, Judging, Notice, Plan, State, Wanted, Why, closed_line, done, ended_line,
    opened_line, reminded_line, surfaced_line,
};
use team_core::replay;
use team_model::event::NewEvent;
use team_model::ids::{DoorRef, ItemId, Ts};
use team_model::item::notice_source;

const NOW: &str = "2026-12-09T12:00:00Z";
const TAKEN: &str = "2026-12-09T08:00:00Z";

fn id(text: &str) -> ItemId {
    ItemId::new(text).expect("an item id")
}

fn at(text: &str) -> Ts {
    Ts::new(text).expect("a stamp")
}

fn value(event: &NewEvent) -> Value {
    Value::Object(event.object().expect("the event's fields"))
}

fn opened_value(notice: &Notice) -> Value {
    value(&opened_line(notice).expect("the opened event"))
}

fn message(text: &str) -> DoorRef {
    DoorRef::discord(text).expect("a message id")
}

fn wanted(key: &str, text: &str) -> Wanted {
    Wanted {
        key: key.to_owned(),
        since: Some("2026-12-09T11:00:00Z".to_owned()),
        text: text.to_owned(),
        detail: None,
    }
}

fn notice(source: &str, key: &str, state: State) -> Notice {
    let item = notices::fresh_id(source, key, NOW, &|_| false).expect("an id");
    let posted = (state != State::Open).then(|| "2026-12-09T10:00:00Z".to_owned());
    Notice {
        id: item,
        source: source.to_owned(),
        key: key.to_owned(),
        state,
        since: Some("2026-12-09T09:00:00Z".to_owned()),
        text: format!("{key} stands"),
        detail: None,
        opened: "2026-12-09T09:30:00Z".to_owned(),
        tried: None,
        message: posted.as_ref().map(|_| message("1001")),
        posted,
        reminded: None,
        ended: (state == State::Ended).then(|| "2026-12-09T11:00:00Z".to_owned()),
        holding: None,
    }
}

fn judge(
    source: &str,
    held: &[Notice],
    wanted: &[Wanted],
    taken_at: Option<&str>,
    remind: Option<u64>,
) -> Plan {
    let row = notice_source(source).expect("a source");
    notices::plan(
        held,
        &Judging {
            row,
            wanted,
            taken_at,
            now: NOW,
            remind_minutes: remind,
            dropped: &[],
        },
        &|_| false,
    )
    .expect("a plan")
}

fn acts(plan: &Plan) -> Vec<(Do, String)> {
    plan.actions
        .iter()
        .map(|action| (action.act, action.notice.id.to_string()))
        .collect()
}

fn closes(plan: &Plan) -> Vec<(String, Why)> {
    plan.closed
        .iter()
        .map(|closed| (closed.notice.id.to_string(), closed.why))
        .collect()
}

#[test]
fn rule_1_a_notice_of_an_earlier_holding_is_closed_and_its_standing_problem_opened_afresh_under_a_new_id()
 {
    let held = vec![notice("health", "checkpoint", State::Posted)];
    let later = "2026-12-09T10:30:00Z";
    let plan = notices::plan(
        &held,
        &Judging {
            row: notice_source("health").expect("health"),
            wanted: &[wanted("checkpoint", "checkpoint fails")],
            taken_at: Some(later),
            now: NOW,
            remind_minutes: None,
            dropped: &[],
        },
        &|item| item.as_str() == "notice/health/checkpoint",
    )
    .expect("a plan");
    assert_eq!(
        closes(&plan),
        vec![("notice/health/checkpoint".to_owned(), Why::EarlierHolding)]
    );
    let fresh = format!("notice/health/checkpoint@{NOW}");
    assert_eq!(acts(&plan), vec![(Do::Post, fresh.clone())]);
    assert_eq!(plan.opened, vec![id(&fresh)]);
}

#[test]
fn rule_1_a_notice_opened_in_this_holding_or_judged_with_no_holding_is_kept() {
    let held = vec![notice("health", "checkpoint", State::Posted)];
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        None,
    );
    assert!(plan.closed.is_empty());
    let quota = vec![notice("quota", "week/70", State::Open)];
    let plan = judge("quota", &quota, &[wanted("week/70", "x")], None, None);
    assert!(plan.closed.is_empty());
}

#[test]
fn rule_1_a_notice_that_names_its_holding_is_of_that_holding_alone_whatever_its_times() {
    let posted_at = "2026-12-09T10:00:00Z";
    let mut earlier = notice("offline", "offline", State::Posted);
    earlier.holding = Some(TAKEN.to_owned());
    let plan = judge("offline", &[earlier], &[], Some(posted_at), None);
    assert_eq!(
        closes(&plan),
        vec![("notice/offline".to_owned(), Why::EarlierHolding)],
        "a holding taken in the very second of the post is still a new one"
    );
    assert!(plan.actions.is_empty());

    let mut this = notice("offline", "offline", State::Posted);
    this.holding = Some(posted_at.to_owned());
    this.posted = Some(TAKEN.to_owned());
    let plan = judge(
        "offline",
        &[this],
        &[wanted("offline", "x")],
        Some(posted_at),
        None,
    );
    assert!(plan.closed.is_empty());
}

#[test]
fn rule_4_a_notice_opens_holding_the_judgings_taken_at_and_its_opened_line_names_it() {
    let plan = judge(
        "health",
        &[],
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        None,
    );
    assert_eq!(plan.notices[0].holding.as_deref(), Some(TAKEN));
    assert_eq!(opened_value(&plan.notices[0])["holding"], json!(TAKEN));
    let replayed = replayed(&[opened_value(&plan.notices[0])]);
    assert_eq!(replayed[0].holding.as_deref(), Some(TAKEN));
    let plan = judge("quota", &[], &[wanted("week/70", "x")], None, None);
    assert_eq!(plan.notices[0].holding, None);
    assert!(opened_value(&plan.notices[0]).get("holding").is_none());
}

#[test]
fn rule_2_an_open_notice_is_posted_again_with_this_judgings_text_when_its_source_retries() {
    let mut held = vec![notice("health", "checkpoint", State::Open)];
    if let Some(first) = held.first_mut() {
        first.tried = Some("2026-12-09T11:50:00Z".to_owned());
    }
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "checkpoint fails again")],
        Some(TAKEN),
        None,
    );
    assert_eq!(
        acts(&plan),
        vec![(Do::Post, "notice/health/checkpoint".to_owned())]
    );
    let posted = plan
        .actions
        .first()
        .map(|action| action.notice.text.clone());
    assert_eq!(posted.as_deref(), Some("checkpoint fails again"));
}

#[test]
fn rule_2_an_open_notice_whose_post_failed_is_not_tried_again_when_its_source_does_not_retry() {
    let mut held = vec![notice("offline", "offline", State::Open)];
    let plan = judge(
        "offline",
        &held,
        &[wanted("offline", "GitHub unreachable")],
        Some(TAKEN),
        None,
    );
    assert_eq!(acts(&plan), vec![(Do::Post, "notice/offline".to_owned())]);
    if let Some(first) = held.first_mut() {
        first.tried = Some("2026-12-09T11:50:00Z".to_owned());
    }
    let plan = judge(
        "offline",
        &held,
        &[wanted("offline", "GitHub unreachable")],
        Some(TAKEN),
        None,
    );
    assert!(plan.actions.is_empty());
    assert!(plan.closed.is_empty());
}

#[test]
fn rule_2_a_posted_notice_keeps_its_text_and_is_reminded_once_the_minutes_passed_since_its_last_reminder()
 {
    let held = vec![notice("health", "checkpoint", State::Posted)];
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "new words")],
        Some(TAKEN),
        Some(120),
    );
    assert_eq!(
        acts(&plan),
        vec![(Do::Remind, "notice/health/checkpoint".to_owned())]
    );
    assert_eq!(
        plan.notices.first().map(|kept| kept.text.as_str()),
        Some("checkpoint stands")
    );
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        Some(121),
    );
    assert!(plan.actions.is_empty());
    let mut reminded = held.clone();
    if let Some(first) = reminded.first_mut() {
        first.reminded = Some("2026-12-09T11:30:00Z".to_owned());
    }
    let plan = judge(
        "health",
        &reminded,
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        Some(60),
    );
    assert!(plan.actions.is_empty());
    let plan = judge(
        "health",
        &reminded,
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        Some(30),
    );
    assert_eq!(plan.actions.len(), 1);
}

#[test]
fn rule_2_a_posted_notice_whose_last_stamp_is_over_60_seconds_ahead_of_the_clock_is_reminded() {
    let mut held = vec![notice("health", "checkpoint", State::Posted)];
    if let Some(first) = held.first_mut() {
        first.reminded = Some("2026-12-09T12:10:00Z".to_owned());
    }
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        Some(120),
    );
    assert_eq!(
        acts(&plan),
        vec![(Do::Remind, "notice/health/checkpoint".to_owned())]
    );
    if let Some(first) = held.first_mut() {
        first.reminded = Some("2026-12-09T12:01:00Z".to_owned());
    }
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "x")],
        Some(TAKEN),
        Some(120),
    );
    assert!(plan.actions.is_empty());
}

#[test]
fn rule_2_an_ended_notice_whose_problem_stands_again_goes_back_to_posted() {
    let held = vec![notice("uptime", "proj/site", State::Ended)];
    let plan = judge(
        "uptime",
        &held,
        &[wanted("proj/site", "down")],
        Some(TAKEN),
        None,
    );
    assert!(plan.actions.is_empty());
    let kept = plan.notices.first().expect("kept");
    assert_eq!((kept.state, kept.ended.clone()), (State::Posted, None));
}

#[test]
fn rule_3_an_unwanted_open_notice_closes_unposted_unless_its_source_ends_an_unposted_one() {
    let held = vec![notice("health", "checkpoint", State::Open)];
    let plan = judge("health", &held, &[], Some(TAKEN), None);
    assert_eq!(
        closes(&plan),
        vec![("notice/health/checkpoint".to_owned(), Why::Unposted)]
    );
    assert!(plan.actions.is_empty() && plan.notices.is_empty());
    let held = vec![notice("offline", "offline", State::Open)];
    let plan = judge("offline", &held, &[], Some(TAKEN), None);
    assert!(plan.closed.is_empty());
    assert_eq!(acts(&plan), vec![(Do::End, "notice/offline".to_owned())]);
    let ended = plan
        .actions
        .first()
        .map(|action| (action.notice.state, action.notice.ended.clone()));
    assert_eq!(ended, Some((State::Ended, Some(NOW.to_owned()))));
}

#[test]
fn rule_3_an_unwanted_posted_notice_closes_by_its_sources_end() {
    let refused = vec![notice("login-refused", "login-refused", State::Posted)];
    let plan = judge("login-refused", &refused, &[], Some(TAKEN), None);
    assert_eq!(
        closes(&plan),
        vec![("notice/login-refused".to_owned(), Why::Ended)]
    );
    let mut silent = vec![notice("health", "checkpoint", State::Posted)];
    if let Some(first) = silent.first_mut() {
        first.message = None;
    }
    let plan = judge("health", &silent, &[], Some(TAKEN), None);
    assert_eq!(
        closes(&plan),
        vec![("notice/health/checkpoint".to_owned(), Why::NoMessage)]
    );
    let held = vec![notice("health", "checkpoint", State::Posted)];
    let plan = judge("health", &held, &[], Some(TAKEN), None);
    assert_eq!(
        acts(&plan),
        vec![(Do::End, "notice/health/checkpoint".to_owned())]
    );
    let held = vec![notice("uptime", "proj/site", State::Ended)];
    let plan = judge("uptime", &held, &[], Some(TAKEN), None);
    let ended = plan
        .actions
        .first()
        .and_then(|action| action.notice.ended.clone());
    assert_eq!(ended.as_deref(), Some("2026-12-09T11:00:00Z"));
}

#[test]
fn rule_4_a_new_wanted_key_opens_with_a_post_and_the_ends_come_after_the_posts() {
    let held = vec![notice("health", "ledger", State::Posted)];
    let plan = judge(
        "health",
        &held,
        &[wanted("checkpoint", "a"), wanted("step-digest", "b")],
        Some(TAKEN),
        None,
    );
    assert_eq!(
        acts(&plan),
        vec![
            (Do::Post, "notice/health/checkpoint".to_owned()),
            (Do::Post, "notice/health/step-digest".to_owned()),
            (Do::End, "notice/health/ledger".to_owned()),
        ]
    );
    let opened = plan
        .notices
        .iter()
        .find(|kept| kept.key == "checkpoint")
        .expect("opened");
    assert_eq!((opened.state, opened.opened.as_str()), (State::Open, NOW));
}

#[test]
fn a_digest_source_takes_no_action_and_a_crossing_replaced_by_a_higher_one_closes_ended() {
    let held = vec![notice("quota", "week/70/2026-12-12T00:00:00Z", State::Open)];
    let plan = judge(
        "quota",
        &held,
        &[wanted("week/90/2026-12-12T00:00:00Z", "past 90%")],
        None,
        Some(1),
    );
    assert!(plan.actions.is_empty());
    assert_eq!(
        closes(&plan),
        vec![(
            "notice/quota/week/70/2026-12-12T00:00:00Z".to_owned(),
            Why::Unposted
        )]
    );
    assert_eq!(
        plan.opened,
        vec![id("notice/quota/week/90/2026-12-12T00:00:00Z")]
    );
}

#[test]
fn another_sources_notices_are_left_as_they_are() {
    let held = vec![
        notice("tmp", "tmp", State::Open),
        notice("health", "ledger", State::Posted),
    ];
    let plan = judge("tmp", &held, &[], None, None);
    assert_eq!(
        closes(&plan),
        vec![("notice/tmp".to_owned(), Why::Unposted)]
    );
    assert_eq!(plan.notices.len(), 1);
}

#[test]
fn notice_done_follows_each_actions_outcome() {
    let mut held = vec![
        notice("health", "checkpoint", State::Open),
        notice("uptime", "proj/site", State::Ended),
        notice("offline", "offline", State::Ended),
    ];
    let checkpoint = id("notice/health/checkpoint");
    done(&mut held, &checkpoint, Do::Post, false, (None, NOW));
    assert_eq!(
        held.first().and_then(|kept| kept.tried.clone()).as_deref(),
        Some(NOW)
    );
    let posted = message("1009");
    done(
        &mut held,
        &checkpoint,
        Do::Post,
        true,
        (Some(posted.clone()), NOW),
    );
    let first = held.first().expect("kept");
    assert_eq!(
        (
            first.state,
            first.message.clone(),
            first.tried.clone(),
            first.posted.as_deref()
        ),
        (State::Posted, Some(posted), None, Some(NOW))
    );
    done(&mut held, &checkpoint, Do::Remind, false, (None, NOW));
    assert_eq!(held.first().and_then(|kept| kept.reminded.clone()), None);
    done(&mut held, &checkpoint, Do::Remind, true, (None, NOW));
    assert_eq!(
        held.first()
            .and_then(|kept| kept.reminded.clone())
            .as_deref(),
        Some(NOW)
    );
    done(
        &mut held,
        &id("notice/uptime/proj/site"),
        Do::End,
        false,
        (None, NOW),
    );
    done(
        &mut held,
        &id("notice/offline"),
        Do::End,
        false,
        (None, NOW),
    );
    let left: Vec<String> = held.iter().map(|kept| kept.id.to_string()).collect();
    assert_eq!(
        left,
        vec!["notice/health/checkpoint", "notice/uptime/proj/site"]
    );
    done(
        &mut held,
        &id("notice/uptime/proj/site"),
        Do::End,
        true,
        (None, NOW),
    );
    done(&mut held, &id("notice/gone"), Do::End, true, (None, NOW));
    assert_eq!(held.len(), 1);
}

fn replayed(lines: &[Value]) -> Vec<Notice> {
    let mut bytes: String = lines.iter().map(|line| format!("{line}\n")).collect();
    if bytes.is_empty() {
        bytes.push('\n');
    }
    let replay = replay::replay(bytes.as_bytes()).expect("the ledger replays");
    assert!(replay.report.bad.is_empty(), "{:?}", replay.report.bad);
    assert!(
        replay.report.unreadable.is_empty(),
        "{:?}",
        replay.report.unreadable
    );
    replay.notices.standing().to_vec()
}

fn settled(key: &str, outcome: &str, at: &str) -> [Value; 2] {
    [
        json!({"ts": at, "task": "team", "event": "effect-claimed", "effect": "door-post",
            "target": "coordinator", "key": key}),
        json!({"ts": at, "task": "team", "event": "effect-settled", "effect": "door-post",
            "target": "coordinator", "key": key, "outcome": outcome}),
    ]
}

#[test]
fn the_ledger_keeps_a_notices_open_tried_posted_reminded_ended_and_closed() {
    let mut opened = notice("health", "checkpoint", State::Open);
    opened.detail = Some(json!({"reason": "403"}));
    let mut lines = vec![opened_value(&opened)];
    lines.extend(settled(
        "notice/health/checkpoint/post",
        "failed",
        "2026-12-09T09:31:00Z",
    ));
    let read = replayed(&lines);
    let first = read.first().expect("open");
    assert_eq!(
        (first.state, first.tried.as_deref(), first.detail.clone()),
        (
            State::Open,
            Some("2026-12-09T09:31:00Z"),
            Some(json!({"reason": "403"}))
        )
    );
    let posted = message("1001");
    lines.push(value(&surfaced_line(
        &opened,
        std::slice::from_ref(&posted),
        "checkpoint posts",
        &at("2026-12-09T09:32:00Z"),
    )));
    lines.push(value(&reminded_line(
        &opened.id,
        &posted,
        &at("2026-12-09T10:32:00Z"),
    )));
    let read = replayed(&lines);
    let first = read.first().expect("posted");
    assert_eq!(
        (
            first.state,
            first.text.as_str(),
            first.message.clone(),
            first.tried.clone()
        ),
        (State::Posted, "checkpoint posts", Some(posted), None)
    );
    assert_eq!(first.reminded.as_deref(), Some("2026-12-09T10:32:00Z"));
    lines.extend(settled(
        "notice/health/checkpoint/end",
        "failed",
        "2026-12-09T11:00:00Z",
    ));
    let read = replayed(&lines);
    let first = read.first().expect("ended");
    assert_eq!(
        (first.state, first.ended.as_deref()),
        (State::Ended, Some("2026-12-09T11:00:00Z"))
    );
    lines.push(value(&ended_line(
        &opened.id,
        &at("2026-12-09T11:00:01Z"),
        true,
    )));
    assert!(replayed(&lines).is_empty());
}

#[test]
fn a_silent_close_and_an_earlier_holdings_close_are_item_closed_lines_naming_why() {
    let opened = notice("tmp", "tmp", State::Open);
    let lines = vec![
        opened_value(&opened),
        value(&closed_line(
            &opened.id,
            Why::Unposted,
            &at("2026-12-09T10:00:00Z"),
        )),
    ];
    assert!(replayed(&lines).is_empty());
    let close = value(&closed_line(&opened.id, Why::EarlierHolding, &at(NOW)));
    assert_eq!(
        (close.get("reason"), close.get("note")),
        (Some(&json!("superseded")), Some(&json!("earlier-holding")))
    );
}

#[test]
fn a_notice_opened_again_after_its_close_takes_a_new_id_the_ledger_accepts() {
    let first = notice("tmp", "tmp", State::Open);
    let mut lines = vec![
        opened_value(&first),
        value(&closed_line(
            &first.id,
            Why::Unposted,
            &at("2026-12-09T10:00:00Z"),
        )),
    ];
    let mut replay_lines: String = lines.iter().map(|line| format!("{line}\n")).collect();
    replay_lines.push('\n');
    let replay = replay::replay(replay_lines.as_bytes()).expect("replays");
    let again =
        notices::fresh_id("tmp", "tmp", NOW, &|item| replay.notices.used(item)).expect("an id");
    assert_eq!(again.as_str(), format!("notice/tmp/tmp@{NOW}"));
    let mut second = notice("tmp", "tmp", State::Open);
    second.id = again;
    second.opened = NOW.to_owned();
    lines.push(opened_value(&second));
    assert_eq!(replayed(&lines).len(), 1);
}

#[test]
fn a_left_notices_json_opens_its_standing_notices_once_uptimes_too_and_skips_an_earlier_holdings() {
    let record = json!({"schema": "team-notices/1", "written": "2026-12-09T07:00:00Z",
        "upgraded": ["health", "uptime"], "notices": {
        "health/checkpoint": {"source": "health", "key": "checkpoint", "state": "posted",
            "since": "2026-12-09T08:10:00Z", "text": "checkpoint fails", "holding": TAKEN,
            "opened": "2026-12-09T08:10:00Z", "tried": null, "posted": "2026-12-09T08:11:00Z",
            "message": "1001", "reminded": null, "ended": null, "detail": null},
        "health/ledger": {"source": "health", "key": "ledger", "state": "posted", "since": null,
            "text": "old", "holding": "2026-12-01T00:00:00Z", "opened": "2026-12-01T01:00:00Z",
            "posted": "2026-12-01T01:00:00Z", "message": "999"},
        "offline": {"source": "offline", "key": "offline", "state": "open",
            "since": "2026-12-09T09:00:00Z", "text": null, "holding": TAKEN,
            "opened": "2026-12-09T09:00:00Z", "tried": "2026-12-09T09:00:00Z"},
        "quota/week/70/x": {"source": "quota", "key": "week/70/x", "state": "open",
            "text": "week past 70%", "holding": null, "opened": "2026-12-08T00:00:00Z",
            "detail": {"window": "week"}},
        "uptime/proj/site": {"source": "uptime", "key": "proj/site", "state": "posted",
            "since": "2026-12-09T08:50:00Z", "holding": TAKEN, "opened": "2026-12-09T09:00:00Z",
            "posted": "2026-12-09T09:00:00Z", "message": "1002"}}});
    let mut effects = team_model::effect::Effects::new();
    let moved = notices::moved(
        &record,
        &notices::Notices::new(),
        &mut effects,
        Some(TAKEN),
        &at(NOW),
    )
    .expect("moved");
    assert_eq!(
        moved.skipped,
        vec![("health/ledger".to_owned(), "earlier-holding")]
    );
    assert_eq!(
        moved.opened,
        vec![
            id("notice/health/checkpoint"),
            id("notice/offline"),
            id("notice/quota/week/70/x"),
            id("notice/uptime/proj/site")
        ]
    );
    let lines: Vec<Value> = moved.lines.iter().map(value).collect();
    let read = replayed(&lines);
    let shown: Vec<(String, State, Option<String>, Option<String>)> = read
        .iter()
        .map(|kept| {
            (
                kept.id.to_string(),
                kept.state,
                kept.message.as_ref().map(|message| message.id().to_owned()),
                kept.tried.clone(),
            )
        })
        .collect();
    assert_eq!(
        shown,
        vec![
            (
                "notice/health/checkpoint".to_owned(),
                State::Posted,
                Some("1001".to_owned()),
                None
            ),
            (
                "notice/offline".to_owned(),
                State::Open,
                None,
                Some(NOW.to_owned())
            ),
            ("notice/quota/week/70/x".to_owned(), State::Open, None, None),
            (
                "notice/uptime/proj/site".to_owned(),
                State::Posted,
                Some("1002".to_owned()),
                None
            ),
        ]
    );
    assert_eq!(
        read.get(2).and_then(|kept| kept.detail.clone()),
        Some(json!({"window": "week"}))
    );
    assert_eq!(
        read.get(3).and_then(|kept| kept.since.clone()),
        Some("2026-12-09T08:50:00Z".to_owned())
    );
    let mut again = notices::Notices::new();
    for line in &lines {
        let event = team_model::upcast::upcast(1, line).expect("an event");
        again.apply(&event);
    }
    let twice =
        notices::moved(&record, &again, &mut effects, Some(TAKEN), &at(NOW)).expect("moved");
    assert!(twice.opened.is_empty());
}

#[test]
fn a_dropped_key_closes_with_no_end_action_and_its_problem_opens_again_under_a_new_id() {
    let held = vec![notice("offline", "offline", State::Posted)];
    let plan = notices::plan(
        &held,
        &Judging {
            row: notice_source("offline").expect("offline"),
            wanted: &[wanted(
                "offline",
                "GitHub unreachable since 10:05 on m1; holding the team",
            )],
            taken_at: None,
            now: NOW,
            remind_minutes: None,
            dropped: &["offline".to_owned()],
        },
        &|item| item.as_str() == "notice/offline",
    )
    .expect("a plan");
    assert_eq!(
        closes(&plan),
        vec![("notice/offline".to_owned(), Why::Dropped)]
    );
    let fresh = format!("notice/offline/offline@{NOW}");
    assert_eq!(acts(&plan), vec![(Do::Post, fresh.clone())]);
    assert_eq!(
        plan.opened
            .iter()
            .map(ToString::to_string)
            .collect::<Vec<_>>(),
        vec![fresh]
    );
}

#[test]
fn a_digest_notice_takes_each_judgings_text_through_an_item_surfaced_in_the_digest_and_stays_open()
{
    let held = vec![notice("tmp", "tmp", State::Open)];
    let plan = judge(
        "tmp",
        &held,
        &[wanted("tmp", "/tmp on m1 is 61% full")],
        None,
        None,
    );
    assert!(plan.actions.is_empty());
    let retexted: Vec<(String, String)> = plan
        .retexted
        .iter()
        .map(|notice| (notice.id.to_string(), notice.text.clone()))
        .collect();
    assert_eq!(
        retexted,
        [("notice/tmp".to_owned(), "/tmp on m1 is 61% full".to_owned())]
    );
    let again = judge(
        "tmp",
        &plan.notices,
        &[wanted("tmp", "/tmp on m1 is 61% full")],
        None,
        None,
    );
    assert!(again.retexted.is_empty());

    let line = value(&notices::digest_line(
        &plan.retexted[0],
        &at("2026-12-09T10:05:00Z"),
    ));
    assert_eq!(
        line,
        json!({"ts": "2026-12-09T10:05:00Z", "task": "team", "event": "item-surfaced",
            "item": "notice/tmp", "place": "digest", "messages": [],
            "text": "/tmp on m1 is 61% full"})
    );
    let read = replayed(&[opened_value(&held[0]), line]);
    let kept = read.first().expect("kept");
    assert_eq!(
        (kept.state, kept.text.as_str(), kept.posted.clone()),
        (State::Open, "/tmp on m1 is 61% full", None)
    );
}

#[test]
fn an_open_to_do_is_not_a_standing_notice() {
    let held = replayed(
        &[json!({"ts": TAKEN, "task": "team", "event": "item-opened",
        "item": "todo/20261209T080000Z-a1b2c3", "kind": "todo", "owes": "daniel", "waits": "daniel",
        "text": "pay the bill", "where": "https://discord.com/channels/1/2/3",
        "since": "2026-12-09"})],
    );
    assert!(held.is_empty(), "{held:?}");
}
