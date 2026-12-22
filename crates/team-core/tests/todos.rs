#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use serde_json::{Value, json};
use team_core::items::todos::{self, Plan, Todos};
use team_core::{door_act, replay};
use team_model::ids::{DoorRef, ItemId};
use team_model::lease::Time;
use team_model::zone::Shown;

const MON: &str = "2026-12-14";
const TUE: &str = "2026-12-15";
const WED: &str = "2026-12-16";
const THU: &str = "2026-12-17";
const FRI: &str = "2026-12-18";
const SAT: &str = "2026-12-19";
const SUN: &str = "2026-12-20";

fn at(date: &str, clock: &str) -> String {
    format!("{date}T{clock}Z")
}

fn time(date: &str, clock: &str) -> Time {
    Time::parse(&at(date, clock)).expect("an instant")
}

fn utc() -> Shown {
    Shown::utc()
}

fn zone(name: &str) -> Shown {
    Shown::named(name).expect("a zone")
}

fn door(id: &str) -> DoorRef {
    DoorRef::discord(id).expect("a door reference")
}

struct Ledger {
    lines: Vec<Value>,
    made: u32,
    posts: u32,
    last: String,
}

impl Ledger {
    fn new() -> Ledger {
        Ledger {
            lines: Vec::new(),
            made: 0,
            posts: 0,
            last: String::new(),
        }
    }

    fn todos(&self) -> Todos {
        let mut bytes = String::new();
        for line in &self.lines {
            bytes.push_str(&line.to_string());
            bytes.push('\n');
        }
        replay::replay(bytes.as_bytes())
            .expect("the ledger replays")
            .todos
    }

    fn plan(&self, now: Time, zone: &Shown) -> Plan {
        self.todos().plan(now, zone)
    }

    fn id(&mut self, ts: &str) -> ItemId {
        self.made += 1;
        let stamp: String = ts.chars().filter(|c| !matches!(c, '-' | ':')).collect();
        ItemId::new(format!("todo/{stamp}-{:06x}", self.made)).expect("a to-do id")
    }

    fn push(&mut self, line: Value) {
        self.lines.push(line);
    }

    fn open(&mut self, ts: &str, text: &str, since: &str) -> ItemId {
        let item = self.id(ts);
        self.opens(&item, ts, text, since);
        item
    }

    fn opens(&mut self, item: &ItemId, ts: &str, text: &str, since: &str) {
        self.push(
            json!({"ts": ts, "task": "team", "event": "item-opened", "item": item.as_str(),
            "kind": "todo", "owes": "daniel", "waits": "daniel", "text": text,
            "where": "https://discord.com/channels/1/2/3", "since": since}),
        );
    }

    fn number(&mut self, ts: &str, item: &ItemId, number: u64, message: &str) {
        self.push(
            json!({"ts": ts, "task": "team", "event": "item-surfaced", "item": item.as_str(),
            "place": "assistant", "messages": [message], "number": number}),
        );
    }

    fn remind(&mut self, ts: &str, item: &ItemId, message: &str) {
        self.push(
            json!({"ts": ts, "task": "team", "event": "item-reminded", "item": item.as_str(),
            "message": message}),
        );
    }

    fn close(&mut self, ts: &str, item: &ItemId, reason: &str) {
        self.push(
            json!({"ts": ts, "task": "team", "event": "item-closed", "item": item.as_str(),
            "reason": reason}),
        );
    }

    fn claim(&mut self, ts: &str, effect: &str, key: &str) {
        self.push(
            json!({"ts": ts, "task": "team", "event": "effect-claimed", "effect": effect,
            "target": "assistant", "key": key}),
        );
    }

    fn settle(&mut self, ts: &str, effect: &str, key: &str, outcome: &str, detail: Option<&str>) {
        let mut line = json!({"ts": ts, "task": "team", "event": "effect-settled", "effect": effect,
            "target": "assistant", "key": key, "outcome": outcome});
        if let Some(detail) = detail {
            line["detail"] = json!(detail);
        }
        self.push(line);
    }

    fn post_id(&mut self) -> String {
        self.posts += 1;
        format!("{}", 9000 + self.posts)
    }

    fn head(&mut self, ts: &str, date: &str) -> String {
        let message = self.post_id();
        let key = format!("day-post/{date}");
        self.claim(ts, "door-post", &key);
        self.push(
            json!({"ts": ts, "task": "team", "event": "effect-settled", "effect": "door-post",
            "target": "assistant", "key": key, "outcome": "done", "messages": [message]}),
        );
        self.last.clone_from(&message);
        message
    }

    fn failed(&mut self, ts: &str, effect: &str, prefix: &str, date: &str, detail: &str) {
        let key = format!("{prefix}/{date}");
        self.claim(ts, effect, &key);
        self.settle(ts, effect, &key, "failed", Some(detail));
    }

    fn done(&mut self, ts: &str, effect: &str, prefix: &str, date: &str) {
        let key = format!("{prefix}/{date}");
        self.claim(ts, effect, &key);
        self.settle(ts, effect, &key, "done", None);
    }

    fn keep(&mut self, ts: &str, item: &ItemId, since: &str, number: u64) -> ItemId {
        let text = self.text_of(item);
        self.close(ts, item, "superseded");
        let kept = self.id(ts);
        self.opens(&kept, ts, &text, since);
        let message = self.last.clone();
        self.number(ts, &kept, number, &message);
        kept
    }

    fn put_off(&mut self, ts: &str, item: &ItemId, date: &str) -> ItemId {
        let text = self.text_of(item);
        self.close(ts, item, "superseded");
        let later = self.id(ts);
        self.opens(&later, ts, &text, date);
        later
    }

    fn text_of(&self, item: &ItemId) -> String {
        self.lines
            .iter()
            .find(|line| line["event"] == "item-opened" && line["item"] == item.as_str())
            .and_then(|line| line["text"].as_str())
            .expect("an opened to-do")
            .to_owned()
    }

    fn roll(&mut self, now: &str, zone: &Shown) -> Plan {
        let when = Time::parse(now).expect("an instant");
        let plan = self.plan(when, zone);
        for archive in &plan.archives {
            self.done(now, "conversation-archive", "day-archive", &archive.day);
        }
        if let Some(head) = &plan.head {
            let posted = self.head(now, &head.day);
            for row in &head.rows {
                self.number(now, &row.item, row.number, &posted);
                if row.asking {
                    self.remind(now, &row.item, &posted);
                }
            }
        }
        if let Some(open) = &plan.open {
            self.done(now, "conversation-open", "day-thread", &open.day);
        }
        plan
    }
}

fn numbers(plan: &Plan) -> Vec<(u64, String, i64)> {
    plan.head
        .as_ref()
        .map(|head| {
            head.rows
                .iter()
                .map(|row| (row.number, row.text.clone(), row.count))
                .collect()
        })
        .unwrap_or_default()
}

fn asking(plan: &Plan) -> Vec<u64> {
    plan.head
        .as_ref()
        .map(|head| {
            head.rows
                .iter()
                .filter(|row| row.asking)
                .map(|row| row.number)
                .collect()
        })
        .unwrap_or_default()
}

fn row(number: u64, text: &str, count: i64) -> (u64, String, i64) {
    (number, text.to_owned(), count)
}

fn archived(plan: &Plan) -> Vec<String> {
    plan.archives
        .iter()
        .map(|archive| archive.day.clone())
        .collect()
}

#[test]
fn a_roll_drops_a_done_to_do_and_carries_an_open_one_with_its_next_number_and_count() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    let beta = ledger.open(&at(MON, "09:00:00"), "beta", MON);
    ledger.open(&at(MON, "10:00:00"), "gamma", MON);
    let first = ledger.roll(&at(MON, "12:00:00"), &utc());
    assert_eq!(
        numbers(&first),
        vec![row(1, "alpha", 1), row(2, "beta", 1), row(3, "gamma", 1)]
    );
    assert!(first.open.is_some(), "the thread opens from the head");
    let todos = ledger.todos();
    assert_eq!(todos.number_on(&beta, MON), Some(2));
    assert_eq!(todos.number_on(&beta, TUE), None);
    ledger.close(&at(MON, "13:00:00"), &beta, "done");
    let second = ledger.roll(&at(TUE, "00:05:00"), &utc());
    assert_eq!(archived(&second), vec![MON.to_owned()]);
    assert_eq!(
        numbers(&second),
        vec![row(1, "alpha", 2), row(2, "gamma", 2)]
    );
    assert!(asking(&second).is_empty());
    let head = second.head.expect("a head");
    assert_eq!(
        head.text,
        "**Day: Tue 2026-12-15**\n1. alpha (day 2)\n2. gamma (day 2)"
    );
    assert!(ledger.plan(time(TUE, "00:06:00"), &utc()).is_empty());
}

#[test]
fn the_3_day_question_is_planned_once_at_the_roll_into_a_to_dos_4th_calendar_day() {
    let mut ledger = Ledger::new();
    let back = ledger.open(&at("2026-12-13", "22:00:00"), "back", "2026-12-13");
    ledger.put_off(&at("2026-12-13", "23:00:00"), &back, MON);
    ledger.open(&at(MON, "00:00:00"), "early", MON);
    ledger.open(&at(MON, "23:00:00"), "late", MON);
    ledger.roll(&at(MON, "23:30:00"), &utc());
    for (date, clock) in [(TUE, "00:01:00"), (WED, "00:01:00")] {
        let plan = ledger.roll(&at(date, clock), &utc());
        assert!(asking(&plan).is_empty(), "no question on {date}");
    }
    let thursday = ledger.roll(&at(THU, "00:00:00"), &utc());
    let head = thursday.head.expect("a head");
    assert_eq!(
        head.text,
        "**Day: Thu 2026-12-17**\n1. back (day 4)\n2. early (day 4)\n3. late (day 4)\n-# Open 3 days: 1, 2, 3. Keep, drop or a date?"
    );
    let friday = ledger.roll(&at(FRI, "00:01:00"), &utc());
    assert!(asking(&friday).is_empty(), "asked once");
    assert_eq!(
        friday.head.expect("a head").text,
        "**Day: Fri 2026-12-18**\n1. back (day 5, asked)\n2. early (day 5, asked)\n3. late (day 5, asked)"
    );
}

#[test]
fn a_kept_to_do_counts_again_from_its_keep_day_as_day_1() {
    let mut ledger = Ledger::new();
    let old = ledger.open(&at(MON, "08:00:00"), "old", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.roll(&at(TUE, "00:01:00"), &utc());
    let wednesday = ledger.roll(&at(WED, "00:01:00"), &utc());
    assert_eq!(numbers(&wednesday), vec![row(1, "old", 3)]);
    let kept = ledger.keep(&at(WED, "10:00:00"), &old, WED, 1);
    let thursday = ledger.roll(&at(THU, "00:01:00"), &utc());
    assert_eq!(numbers(&thursday), vec![row(1, "old", 2)]);
    assert!(asking(&thursday).is_empty());
    let friday = ledger.roll(&at(FRI, "00:01:00"), &utc());
    assert_eq!(numbers(&friday), vec![row(1, "old", 3)]);
    let saturday = ledger.roll(&at(SAT, "00:01:00"), &utc());
    assert_eq!(numbers(&saturday), vec![row(1, "old", 4)]);
    assert_eq!(asking(&saturday), vec![1]);
    assert!(ledger.todos().get(&kept).is_some());
}

#[test]
fn a_dated_to_do_is_off_the_list_until_its_date_and_a_dropped_one_is_gone() {
    let mut ledger = Ledger::new();
    let later = ledger.open(&at(MON, "08:00:00"), "later", MON);
    let dropped = ledger.open(&at(MON, "08:01:00"), "dropped", MON);
    ledger.open(&at(MON, "08:02:00"), "stays", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.put_off(&at(MON, "13:00:00"), &later, THU);
    ledger.close(&at(MON, "13:01:00"), &dropped, "dropped");
    let tuesday = ledger.roll(&at(TUE, "00:01:00"), &utc());
    assert_eq!(numbers(&tuesday), vec![row(1, "stays", 2)]);
    let wednesday = ledger.roll(&at(WED, "00:01:00"), &utc());
    assert_eq!(numbers(&wednesday), vec![row(1, "stays", 3)]);
    let thursday = ledger.roll(&at(THU, "00:01:00"), &utc());
    assert_eq!(
        numbers(&thursday),
        vec![row(1, "stays", 4), row(2, "later", 1)]
    );
    assert_eq!(asking(&thursday), vec![1]);
}

#[test]
fn a_day_with_nothing_open_plans_no_post_and_no_thread() {
    let mut ledger = Ledger::new();
    let only = ledger.open(&at(MON, "08:00:00"), "only", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.close(&at(MON, "13:00:00"), &only, "done");
    let tuesday = ledger.roll(&at(TUE, "00:01:00"), &utc());
    assert_eq!(archived(&tuesday), vec![MON.to_owned()]);
    assert!(tuesday.head.is_none());
    assert!(tuesday.open.is_none());
    assert!(ledger.plan(time(TUE, "00:02:00"), &utc()).is_empty());
    let nothing = Ledger::new();
    assert!(nothing.plan(time(TUE, "00:02:00"), &utc()).is_empty());
}

#[test]
fn a_holder_off_two_days_rolls_once() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    let late = ledger.roll(&at(WED, "08:00:00"), &utc());
    assert_eq!(archived(&late), vec![MON.to_owned()]);
    assert_eq!(numbers(&late), vec![row(1, "alpha", 3)]);
    let todos = ledger.todos();
    assert_eq!(todos.list_day(), Some(WED));
    assert!(todos.day(TUE).is_none_or(|day| !day.post.done()));
    assert!(ledger.plan(time(WED, "09:00:00"), &utc()).is_empty());
}

#[test]
fn a_zone_change_that_moves_the_date_back_rolls_nothing_and_one_forward_rolls_once() {
    let taipei = zone("Asia/Taipei");
    let los_angeles = zone("America/Los_Angeles");
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.open(&at(MON, "08:01:00"), "beta", MON);
    ledger.roll(&at(MON, "12:00:00"), &taipei);
    ledger.roll(&at("2026-12-14", "17:00:00"), &taipei);
    ledger.roll(&at("2026-12-15", "16:05:00"), &taipei);
    let todos = ledger.todos();
    assert_eq!(todos.list_day(), Some(WED));
    let change = time("2026-12-15", "18:00:00");
    assert_eq!(todos.today(change, &los_angeles), WED);
    assert!(ledger.plan(change, &los_angeles).is_empty());
    assert_eq!(todos.next_number(WED), 3);
    let sent = time("2026-12-15", "16:30:00");
    let resolved = todos.resolve(2, Some(sent)).expect("2 on the list");
    assert_eq!(resolved.text, "beta");
    assert_eq!(resolved.day, WED);
    let next = time("2026-12-16", "08:00:00");
    assert!(
        ledger.plan(next, &los_angeles).is_empty(),
        "LA is still on Tuesday"
    );
    let forward = time("2026-12-17", "08:00:00");
    let rolled = ledger.plan(forward, &los_angeles);
    assert_eq!(rolled.head.map(|head| head.day), Some(THU.to_owned()));
    let mut ahead = Ledger::new();
    ahead.open(&at(MON, "08:00:00"), "alpha", MON);
    ahead.roll(&at(MON, "12:00:00"), &los_angeles);
    let now = at("2026-12-14", "17:00:00");
    let rolled = ahead.roll(&now, &taipei);
    assert_eq!(archived(&rolled), vec![MON.to_owned()]);
    assert_eq!(numbers(&rolled), vec![row(1, "alpha", 2)]);
    assert!(
        ahead
            .plan(time("2026-12-14", "17:30:00"), &taipei)
            .is_empty()
    );
}

#[test]
fn a_zone_change_keeps_today_at_the_list_day_for_an_add_and_a_number_sent_before_it() {
    let taipei = zone("Asia/Taipei");
    let los_angeles = zone("America/Los_Angeles");
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &taipei);
    ledger.roll(&at(TUE, "01:00:00"), &taipei);
    ledger.roll(&at("2026-12-15", "16:05:00"), &taipei);
    let after = time("2026-12-15", "20:00:00");
    let todos = ledger.todos();
    assert_eq!(todos.list_day(), Some(WED));
    assert_eq!(todos.today(after, &los_angeles), WED);
    assert_eq!(todos.next_number(WED), 2);
    let sent = time("2026-12-15", "16:30:00");
    assert_eq!(
        todos.resolve(1, Some(sent)).expect("1 on D+2").day,
        WED.to_owned()
    );
}

#[test]
fn a_to_do_done_after_a_zone_change_moved_the_date_back_is_done_today() {
    let taipei = zone("Asia/Taipei");
    let los_angeles = zone("America/Los_Angeles");
    let mut ledger = Ledger::new();
    let alpha = ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &taipei);
    ledger.roll(&at(TUE, "01:00:00"), &taipei);
    ledger.roll(&at("2026-12-15", "16:05:00"), &taipei);
    ledger.close(&at("2026-12-15", "20:00:00"), &alpha, "done");
    let listing = ledger
        .todos()
        .listing(time("2026-12-15", "20:01:00"), &los_angeles);
    assert_eq!(listing.day, WED);
    assert_eq!(listing.done, vec!["alpha".to_owned()]);
}

#[test]
fn a_late_roll_asks_a_to_do_once_at_its_count_of_5_and_not_again_at_6() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.roll(&at(TUE, "00:01:00"), &utc());
    let wednesday = ledger.roll(&at(WED, "00:01:00"), &utc());
    assert!(asking(&wednesday).is_empty());
    let friday = ledger.roll(&at(FRI, "08:00:00"), &utc());
    assert_eq!(numbers(&friday), vec![row(1, "alpha", 5)]);
    assert_eq!(asking(&friday), vec![1]);
    let saturday = ledger.roll(&at(SAT, "00:01:00"), &utc());
    assert_eq!(numbers(&saturday), vec![row(1, "alpha", 6)]);
    assert!(asking(&saturday).is_empty());
}

#[test]
fn a_to_do_asked_before_a_gap_is_not_asked_again_after_it() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.roll(&at(TUE, "00:01:00"), &utc());
    ledger.roll(&at(WED, "00:01:00"), &utc());
    let thursday = ledger.roll(&at(THU, "00:01:00"), &utc());
    assert_eq!(asking(&thursday), vec![1]);
    let sunday = ledger.roll(&at(SUN, "08:00:00"), &utc());
    assert_eq!(numbers(&sunday), vec![row(1, "alpha", 7)]);
    assert!(asking(&sunday).is_empty());
}

#[test]
fn a_failed_archive_is_planned_again_an_hour_after_its_failed_settle_and_not_before() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.failed(
        &at(TUE, "00:00:10"),
        "conversation-archive",
        "day-archive",
        MON,
        "discord is down",
    );
    let held = ledger.plan(time(TUE, "00:30:00"), &utc());
    assert!(held.archives.is_empty());
    assert!(
        held.head.is_some(),
        "the head is not held back by the archive"
    );
    let early = ledger.plan(time(TUE, "01:00:09"), &utc());
    assert!(early.archives.is_empty(), "one second short of the hour");
    let due = ledger.plan(time(TUE, "01:00:10"), &utc());
    assert_eq!(archived(&due), vec![MON.to_owned()]);
}

#[test]
fn a_failed_thread_open_is_planned_again_an_hour_after_its_failed_settle() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.head(&at(MON, "12:00:00"), MON);
    ledger.failed(
        &at(MON, "12:00:01"),
        "conversation-open",
        "day-thread",
        MON,
        "discord is down",
    );
    assert!(ledger.plan(time(MON, "12:59:00"), &utc()).open.is_none());
    let due = ledger.plan(time(MON, "13:00:01"), &utc());
    let open = due.open.expect("the open is planned again");
    assert_eq!(open.day, MON);
    assert_eq!(open.from, Some(door("9001")));
}

#[test]
fn a_thread_open_the_reconciler_settled_as_interrupted_is_planned_again_at_once() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.head(&at(MON, "12:00:00"), MON);
    ledger.failed(
        &at(MON, "12:00:01"),
        "conversation-open",
        "day-thread",
        MON,
        door_act::OPEN_INTERRUPTED,
    );
    let due = ledger.plan(time(MON, "12:00:02"), &utc());
    let open = due.open.expect("the open is planned again");
    assert_eq!(open.from, Some(door("9001")));
}

#[test]
fn an_open_settled_failed_with_post_gone_is_final_and_the_day_has_no_thread() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.head(&at(MON, "12:00:00"), MON);
    ledger.failed(
        &at(MON, "12:00:01"),
        "conversation-open",
        "day-thread",
        MON,
        todos::POST_GONE,
    );
    assert_eq!(
        todos::POST_GONE,
        "the day's post is gone, so the day has no thread"
    );
    for later in [
        time(MON, "12:00:02"),
        time(MON, "23:00:00"),
        time(TUE, "00:05:00"),
    ] {
        let plan = ledger.plan(later, &utc());
        assert!(
            plan.open.as_ref().is_none_or(|open| open.day != MON),
            "never planned again at {later:?}"
        );
        assert!(
            plan.archives.is_empty(),
            "a day with no thread has nothing to archive"
        );
    }
    let todos = ledger.todos();
    let day = todos.day(MON).expect("the day");
    assert!(day.thread.gone());
    assert!(day.thread().is_none());
    let tuesday = ledger.plan(time(TUE, "00:05:00"), &utc());
    assert!(tuesday.head.is_some(), "the next day still posts");
}

#[test]
fn an_archive_settled_done_after_not_found_plans_nothing_more() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "12:00:00"), &utc());
    ledger.failed(
        &at(TUE, "00:00:10"),
        "conversation-archive",
        "day-archive",
        MON,
        "Discord has no such thing for the thread (404)",
    );
    ledger.claim(
        &at(TUE, "02:00:00"),
        "conversation-archive",
        "day-archive/2026-12-14",
    );
    ledger.settle(
        &at(TUE, "02:00:01"),
        "conversation-archive",
        "day-archive/2026-12-14",
        "done",
        Some("not-found"),
    );
    ledger.roll(&at(TUE, "02:00:02"), &utc());
    assert!(ledger.plan(time(TUE, "09:00:00"), &utc()).is_empty());
    assert!(
        ledger
            .plan(time(WED, "09:00:00"), &utc())
            .archives
            .iter()
            .all(|a| a.day != MON)
    );
}

#[test]
fn a_head_past_2000_characters_keeps_every_to_do_its_question_names() {
    let mut ledger = Ledger::new();
    let filler = "x".repeat(150);
    for index in 0..30 {
        ledger.open(&at(THU, "00:00:00"), &format!("{filler}{index:02}"), THU);
    }
    let first = ledger.open(&at(THU, "00:00:01"), "named first", MON);
    let second = ledger.open(&at(THU, "00:00:02"), "named second", MON);
    let plan = ledger.plan(time(THU, "00:01:00"), &utc());
    let head = plan.head.expect("a head");
    assert!(
        head.text.chars().count() <= todos::LIMIT,
        "{}",
        head.text.len()
    );
    let named: Vec<&todos::Row> = head.rows.iter().filter(|row| row.asking).collect();
    assert_eq!(named.len(), 2);
    assert_eq!(named[0].item, first);
    assert_eq!(named[1].item, second);
    assert_eq!(named[0].number, 31);
    assert_eq!(named[1].number, 32);
    for row in named {
        assert!(
            head.text
                .contains(&format!("{}. {} (day 4)", row.number, row.text)),
            "{} is kept",
            row.number
        );
    }
    let lines: Vec<&str> = head.text.lines().collect();
    let last = lines.len() - 1;
    assert_eq!(lines[last], "-# Open 3 days: 31, 32. Keep, drop or a date?");
    assert!(
        lines[last - 1].starts_with("- and ") && lines[last - 1].ends_with(" more"),
        "{}",
        lines[last - 1]
    );
    let count: usize = lines[last - 1]
        .trim_start_matches("- and ")
        .trim_end_matches(" more")
        .parse()
        .expect("a count");
    let shown = lines.iter().filter(|line| line.contains(" (day ")).count();
    assert_eq!(shown + count, 32);
}

#[test]
fn a_head_that_fits_in_2000_characters_is_whole() {
    let mut ledger = Ledger::new();
    for index in 0..5 {
        ledger.open(&at(THU, "00:00:00"), &format!("item {index}"), THU);
    }
    let head = ledger
        .plan(time(THU, "00:01:00"), &utc())
        .head
        .expect("a head");
    assert!(!head.text.contains("more"));
    assert_eq!(head.text.lines().count(), 6);
}

#[test]
fn after_a_keep_the_number_names_the_kept_item_whether_sent_before_or_after_it() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    let beta = ledger.open(&at(MON, "08:01:00"), "beta", MON);
    let gamma = ledger.open(&at(MON, "08:02:00"), "gamma", MON);
    let head = ledger.roll(&at(MON, "09:00:00"), &utc());
    assert_eq!(head.head.expect("a head").rows.len(), 3);
    let kept = ledger.keep(&at(MON, "11:00:00"), &beta, MON, 2);
    let todos = ledger.todos();
    for sent in [time(MON, "10:00:00"), time(MON, "12:00:00")] {
        let resolved = todos.resolve(2, Some(sent)).expect("2 resolves");
        assert_eq!(resolved.item, kept, "sent at {sent:?}");
    }
    assert_eq!(todos.resolve(2, None).expect("2 today").item, kept);
    ledger.put_off(&at(MON, "13:00:00"), &gamma, THU);
    let refusal = ledger
        .todos()
        .resolve(3, Some(time(MON, "14:00:00")))
        .expect_err("3 is put off");
    assert_eq!(
        refusal,
        "3 on Mon 2026-12-14's list, \"gamma\", is already put off to 2026-12-17"
    );
}

#[test]
fn a_head_numbers_the_previous_list_first_then_those_whose_date_came_then_todays_adds() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.open(&at(MON, "08:01:00"), "beta", MON);
    let gamma = ledger.open(&at(MON, "08:02:00"), "gamma", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    ledger.put_off(&at(MON, "10:00:00"), &gamma, TUE);
    let later = ledger.open(&at(MON, "10:30:00"), "later", MON);
    ledger.put_off(&at(MON, "10:31:00"), &later, TUE);
    ledger.open(&at(TUE, "00:00:30"), "fresh", TUE);
    let tuesday = ledger.roll(&at(TUE, "00:01:00"), &utc());
    assert_eq!(
        numbers(&tuesday),
        vec![
            row(1, "alpha", 2),
            row(2, "beta", 2),
            row(3, "gamma", 1),
            row(4, "later", 1),
            row(5, "fresh", 1),
        ]
    );
}

#[test]
fn a_mid_day_add_takes_the_highest_number_plus_one_and_a_done_number_is_not_given_again() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    let beta = ledger.open(&at(MON, "08:01:00"), "beta", MON);
    ledger.open(&at(MON, "08:02:00"), "gamma", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    ledger.close(&at(MON, "10:00:00"), &beta, "done");
    let todos = ledger.todos();
    assert_eq!(todos.next_number(MON), 4);
    let delta = ledger.open(&at(MON, "11:00:00"), "delta", MON);
    ledger.number(&at(MON, "11:00:00"), &delta, 4, "8001");
    let todos = ledger.todos();
    assert_eq!(todos.next_number(MON), 5);
    let refusal = todos
        .resolve(2, Some(time(MON, "12:00:00")))
        .expect_err("2 is done");
    assert_eq!(
        refusal,
        "2 on Mon 2026-12-14's list, \"beta\", is already done"
    );
}

#[test]
fn a_number_resolves_on_the_latest_list_posted_at_or_before_its_message() {
    let mut ledger = Ledger::new();
    let alpha = ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.open(&at(MON, "08:01:00"), "beta", MON);
    ledger.open(&at(MON, "08:02:00"), "gamma", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    ledger.close(&at(MON, "20:00:00"), &alpha, "done");
    ledger.roll(&at(TUE, "00:01:00"), &utc());
    let todos = ledger.todos();
    let yesterday = todos
        .resolve(2, Some(time(MON, "23:59:00")))
        .expect("2 on Monday");
    assert_eq!(yesterday.text, "beta");
    assert_eq!(yesterday.day, MON);
    let after = todos
        .resolve(2, Some(time(TUE, "00:30:00")))
        .expect("2 on Tuesday");
    assert_eq!(after.text, "gamma");
    assert_eq!(after.day, TUE);
    assert_eq!(todos.resolve(2, None).expect("today's 2").text, "gamma");
    assert_eq!(
        todos
            .resolve(1, Some(time(MON, "23:59:00")))
            .expect_err("1 is done"),
        "1 on Mon 2026-12-14's list, \"alpha\", is already done"
    );
    assert_eq!(
        todos
            .resolve(9, Some(time(MON, "23:59:00")))
            .expect_err("no 9"),
        "Mon 2026-12-14's list has no 9"
    );
}

#[test]
fn a_number_given_after_the_message_was_sent_is_not_on_the_list_it_read() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    let beta = ledger.open(&at(MON, "15:00:00"), "beta", MON);
    ledger.number(&at(MON, "15:00:00"), &beta, 2, "8001");
    let todos = ledger.todos();
    assert_eq!(
        todos
            .resolve(2, Some(time(MON, "14:00:00")))
            .expect_err("2 came later"),
        "Mon 2026-12-14's list has no 2"
    );
    assert_eq!(
        todos
            .resolve(2, Some(time(MON, "15:00:00")))
            .expect("2 at its instant")
            .text,
        "beta"
    );
}

#[test]
fn a_dropped_number_is_refused_as_dropped() {
    let mut ledger = Ledger::new();
    let alpha = ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    ledger.close(&at(MON, "10:00:00"), &alpha, "dropped");
    assert_eq!(
        ledger.todos().resolve(1, None).expect_err("1 is dropped"),
        "1 on Mon 2026-12-14's list, \"alpha\", is already dropped"
    );
}

#[test]
fn the_listing_shows_the_posted_days_open_rows_and_what_was_done_today() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    let beta = ledger.open(&at(MON, "08:01:00"), "beta", MON);
    let gamma = ledger.open(&at(MON, "08:02:00"), "gamma", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    ledger.close(&at(MON, "10:00:00"), &beta, "done");
    ledger.close(&at(MON, "10:30:00"), &gamma, "dropped");
    let delta = ledger.open(&at(MON, "11:00:00"), "delta", MON);
    ledger.number(&at(MON, "11:00:00"), &delta, 4, "8001");
    let listing = ledger.todos().listing(time(MON, "12:00:00"), &utc());
    assert_eq!(listing.day, MON);
    let rows: Vec<(u64, &str, i64)> = listing
        .rows
        .iter()
        .map(|row| (row.number, row.text.as_str(), row.count))
        .collect();
    assert_eq!(rows, vec![(1, "alpha", 1), (4, "delta", 1)]);
    assert_eq!(listing.done, vec!["beta".to_owned()]);
}

#[test]
fn the_listing_before_the_head_is_posted_is_the_rows_the_head_will_carry() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    ledger.open(&at(MON, "08:01:00"), "beta", MON);
    let listing = ledger.todos().listing(time(MON, "08:30:00"), &utc());
    assert_eq!(listing.day, MON);
    let rows: Vec<(u64, &str)> = listing
        .rows
        .iter()
        .map(|row| (row.number, row.text.as_str()))
        .collect();
    assert_eq!(rows, vec![(1, "alpha"), (2, "beta")]);
    assert!(listing.thread.is_none());
}

#[test]
fn a_kept_to_do_leaves_the_listing_and_a_dated_one_stays_out_until_its_day() {
    let mut ledger = Ledger::new();
    let alpha = ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    let beta = ledger.open(&at(MON, "08:01:00"), "beta", MON);
    ledger.roll(&at(MON, "09:00:00"), &utc());
    ledger.put_off(&at(MON, "10:00:00"), &alpha, WED);
    ledger.keep(&at(MON, "10:01:00"), &beta, TUE, 2);
    let listing = ledger.todos().listing(time(MON, "12:00:00"), &utc());
    assert!(listing.rows.is_empty());
    assert!(listing.done.is_empty());
}

#[test]
fn the_unsettled_steps_name_each_failed_one_with_its_reason() {
    let mut ledger = Ledger::new();
    ledger.open(&at(MON, "08:00:00"), "alpha", MON);
    assert!(
        ledger
            .todos()
            .unsettled(time(MON, "08:30:00"), &utc())
            .iter()
            .any(|step| step.step == format!("thread {MON}")),
        "a list that will carry rows has its thread to open"
    );
    ledger.head(&at(MON, "12:00:00"), MON);
    ledger.failed(
        &at(MON, "12:00:01"),
        "conversation-open",
        "day-thread",
        MON,
        "discord is down",
    );
    let steps = ledger.todos().unsettled(time(MON, "13:00:00"), &utc());
    let thread = steps
        .iter()
        .find(|step| step.step == format!("thread {MON}"))
        .expect("the thread step is unsettled");
    assert!(
        thread.reason.contains("discord is down"),
        "{}",
        thread.reason
    );
    assert!(steps.iter().all(|step| step.step != format!("post {MON}")));
}
