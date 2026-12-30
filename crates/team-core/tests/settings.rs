#![cfg(test)]

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::sync::LazyLock;

use jiff::{SignedDuration, Timestamp};
use serde_json::{Value, json};
use team_core::replay::{self, Replay};
use team_core::settings::{self, Act, Answer, Judged, Kept, LastAnswer, Seen, Standing, Text};
use team_model::chain::sha256_hex;
use team_model::event::Setting as SettingLine;
use team_model::ids::{ItemId, Ts};
use team_model::setting::MachineSetting;

#[test]
fn a_plain_yes_to_whether_a_change_was_meant_is_read_as_one() {
    for answer in [
        "yes",
        "Yes, it was meant",
        "yes, that was me",
        "3. yes",
        "yes keep it",
        "- Yes. I did, on purpose.",
        "yes\nthanks, leave it",
    ] {
        assert!(settings::meant(answer), "{answer}");
    }
}

#[test]
fn nothing_that_can_mean_the_way_back_is_a_plain_yes() {
    for answer in [
        "run it",
        "do it",
        "go ahead",
        "ok, fix it",
        "ok",
        "yes, go back",
        "yes but only the cores",
        "yes, change it back",
        "yes?",
        "yes \u{1F44E}",
        "yes \u{274C}",
        "yes \u{2753}",
        "yes\u{FF1F}",
        "no",
        "it was me, yes",
        "yesterday",
        "",
    ] {
        assert!(!settings::meant(answer), "{answer}");
    }
}

const FIRST: &str = "2026-12-01T10:00:00Z";
const CHANGED: &str = "2026-12-01T11:00:00Z";
const LATER: &str = "2026-12-01T11:05:00Z";
const LATEST: &str = "2026-12-01T11:10:00Z";
const QUESTION_ON_THE_CHANGE: &str = "setting-capacity-9295719f";

#[derive(Default)]
struct Ledger {
    lines: Vec<Value>,
}

impl Ledger {
    fn line(&mut self, at: &str, kind: &str, mut fields: Value) {
        fields["ts"] = json!(at);
        fields["task"] = json!("team");
        fields["event"] = json!(kind);
        self.lines.push(fields);
    }

    fn setting(&mut self, at: &str, state: &str, sha: &str, mut fields: Value) {
        fields["name"] = json!("capacity");
        fields["machine"] = json!("box-1");
        fields["state"] = json!(state);
        fields["sha"] = json!(sha);
        self.line(at, "setting", fields);
    }

    fn opened(&mut self, at: &str, item: &str, key: &str) {
        self.line(
            at,
            "item-opened",
            json!({"item": item, "kind": "request", "owes": "coordinator",
                   "waits": "daniel", "text": "was it meant?", "key": key}),
        );
    }

    fn numbered(&mut self, at: &str, item: &str, number: u32) {
        self.line(at, "item-numbered", json!({"item": item, "number": number}));
    }

    fn closed(&mut self, at: &str, item: &str, reason: &str, answer: &str) {
        self.line(
            at,
            "item-closed",
            json!({"item": item, "reason": reason, "answer": answer}),
        );
    }

    fn replay(&self) -> Replay {
        let text: String = self.lines.iter().map(|line| format!("{line}\n")).collect();
        let replayed = replay::replay(text.as_bytes()).expect("the ledger replays");
        assert!(
            replayed.report.unreadable.is_empty(),
            "{:?}",
            replayed.report
        );
        replayed
    }

    fn standing(&self) -> Standing {
        self.replay()
            .settings
            .get("box-1", MachineSetting::Capacity)
            .expect("a line of the setting")
            .clone()
    }
}

fn ts(text: &str) -> Ts {
    Ts::new(text).expect("a ts")
}

fn kept(sha: &str, since: &str) -> Kept {
    Kept {
        sha: sha.to_owned(),
        since: ts(since),
    }
}

fn a_question_on_a_change() -> Ledger {
    let mut ledger = Ledger::default();
    ledger.setting(FIRST, "good", "aaa", json!({"settled": "first"}));
    ledger.setting(CHANGED, "good", "bbb", json!({"was": "aaa"}));
    ledger
}

#[test]
fn the_fold_holds_the_good_copy_the_settled_text_and_the_line_that_asks() {
    let ledger = a_question_on_a_change();
    let standing = ledger.standing();

    assert_eq!(standing.good, Some(kept("bbb", CHANGED)));
    assert_eq!(standing.settled, Some(kept("aaa", FIRST)));
    assert_eq!(standing.last.ts, ts(CHANGED));
    assert_eq!(standing.last.said.sha, "bbb");
    let asking = standing.asking.expect("a line that asks");
    assert_eq!(asking.id, QUESTION_ON_THE_CHANGE);
    assert_eq!(asking.line.said.sha, "bbb");
    assert_eq!(asking.item, None);
    assert_eq!(asking.answer, None);
    assert_eq!(standing.last_answer, None);
    assert!(
        ledger
            .replay()
            .settings
            .get("box-2", MachineSetting::Capacity)
            .is_none()
    );
    assert!(
        ledger
            .replay()
            .settings
            .get("box-1", MachineSetting::Stack)
            .is_none()
    );
}

#[test]
fn an_answer_is_read_from_the_questions_own_item_lines() {
    let item = "request/team/0a0a0a";
    let mut ledger = a_question_on_a_change();
    ledger.opened(CHANGED, item, &format!("ask {QUESTION_ON_THE_CHANGE}"));
    ledger.opened(CHANGED, "request/team/0b0b0b", "ask another");
    ledger.numbered(CHANGED, item, 3);
    ledger.closed(LATER, "request/team/0b0b0b", "answered", "yes");

    let asking = ledger.standing().asking.expect("a line that asks");
    assert_eq!(asking.item.as_ref().map(ItemId::as_str), Some(item));
    assert_eq!(asking.number, Some(3));
    assert_eq!(asking.answer, None);

    ledger.closed(LATER, item, "answered", "3. no, 4. yes");
    let standing = ledger.standing();
    let answer = standing.asking.and_then(|asking| asking.answer);
    assert_eq!(
        answer,
        Some(Answer {
            at: ts(LATER),
            plain_yes: false
        })
    );
    assert_eq!(
        standing.last_answer,
        Some(LastAnswer {
            at: ts(LATER),
            plain_yes_to_a_change: false
        })
    );
    assert_eq!(standing.doubts.len(), 1);
    assert_eq!(standing.doubts[0].sha, "bbb");
}

#[test]
fn a_numbered_answer_is_read_on_the_part_with_the_questions_number() {
    let item = "request/team/0a0a0a";
    for (answer, plain_yes) in [
        ("3. yes, 4. no", true),
        ("3. yes 4. no", false),
        ("2. no\n3. yes, keep it", true),
        ("yes", true),
        ("4. yes", false),
        ("3. yes, 3. no", false),
    ] {
        let mut ledger = a_question_on_a_change();
        ledger.opened(CHANGED, item, &format!("ask {QUESTION_ON_THE_CHANGE}"));
        ledger.numbered(CHANGED, item, 3);
        ledger.closed(LATER, item, "answered", answer);
        let standing = ledger.standing();
        assert_eq!(
            standing
                .asking
                .and_then(|asking| asking.answer)
                .map(|answer| answer.plain_yes),
            Some(plain_yes),
            "{answer}"
        );
        assert_eq!(standing.doubts.is_empty(), plain_yes, "{answer}");
    }
}

#[test]
fn a_question_closed_without_an_answer_is_not_answered() {
    let item = "request/team/0a0a0a";
    let mut ledger = a_question_on_a_change();
    ledger.opened(CHANGED, item, &format!("ask {QUESTION_ON_THE_CHANGE}"));
    ledger.closed(LATER, item, "done", "");
    let standing = ledger.standing();
    assert_eq!(standing.asking.and_then(|asking| asking.answer), None);
    assert_eq!(standing.last_answer, None);
}

#[test]
fn a_settled_line_ends_the_line_that_asks_and_a_newer_one_replaces_it() {
    let mut ledger = a_question_on_a_change();
    ledger.setting(LATER, "good", "ccc", json!({"was": "bbb"}));
    let standing = ledger.standing();
    assert_eq!(
        standing
            .asking
            .as_ref()
            .map(|asking| asking.line.ts.clone()),
        Some(ts(LATER))
    );
    assert_eq!(standing.earlier.len(), 1);
    assert_eq!(standing.earlier[0].id, QUESTION_ON_THE_CHANGE);

    ledger.setting(
        LATEST,
        "good",
        "aaa",
        json!({"was": "ccc", "settled": "back"}),
    );
    let standing = ledger.standing();
    assert_eq!(standing.asking, None);
    assert_eq!(standing.earlier.len(), 2);
    assert_eq!(standing.settled, Some(kept("aaa", FIRST)));
    assert_eq!(standing.good, Some(kept("aaa", LATEST)));
}

#[test]
fn an_earlier_questions_answer_still_counts() {
    let item = "request/team/0a0a0a";
    let mut ledger = a_question_on_a_change();
    ledger.opened(CHANGED, item, &format!("ask {QUESTION_ON_THE_CHANGE}"));
    ledger.setting(LATER, "good", "ccc", json!({"was": "bbb"}));
    ledger.closed(LATEST, item, "answered", "no");
    let standing = ledger.standing();
    assert_eq!(standing.doubts.len(), 1);
    assert_eq!(standing.doubts[0].sha, "bbb");
    assert_eq!(
        standing.last_answer.map(|answer| answer.at),
        Some(ts(LATEST))
    );
    assert_eq!(standing.asking.and_then(|asking| asking.answer), None);
}

#[test]
fn the_fold_holds_the_repairs_and_the_lines_to_tell() {
    let mut ledger = Ledger::default();
    ledger.setting(FIRST, "good", "aaa", json!({"settled": "first"}));
    ledger.setting(
        CHANGED,
        "broken",
        "bad",
        json!({"was": "aaa", "problem": "first break"}),
    );
    ledger.setting(CHANGED, "repaired", "aaa", json!({"was": "bad"}));
    ledger.setting(
        LATER,
        "good",
        "bbb",
        json!({"was": "aaa", "settled": "answer"}),
    );
    ledger.setting(
        LATEST,
        "broken",
        "bad",
        json!({"was": "aaa", "problem": "second break"}),
    );
    ledger.setting(LATEST, "repaired", "aaa", json!({"was": "bad"}));

    let standing = ledger.standing();
    assert_eq!(standing.repairs, [ts(CHANGED), ts(LATEST)]);
    assert_eq!(standing.good, Some(kept("aaa", LATEST)));
    assert_eq!(standing.settled, Some(kept("bbb", LATER)));
    let told: Vec<(&str, Option<Ts>)> = standing
        .to_tell
        .iter()
        .map(|told| (told.line.said.sha.as_str(), told.was_good_since.clone()))
        .collect();
    assert_eq!(
        told,
        [("aaa", Some(ts(FIRST))), ("bbb", None), ("aaa", None)]
    );
    let broke: Vec<Option<&str>> = standing
        .to_tell
        .iter()
        .map(|told| told.problem.as_deref())
        .collect();
    assert_eq!(broke, [Some("first break"), None, Some("second break")]);
    assert_eq!(standing.asking, None);

    ledger.setting(
        LATEST,
        "broken",
        "bad",
        json!({"was": "aaa", "problem": "no", "why": "twice"}),
    );
    let standing = ledger.standing();
    assert_eq!(standing.repairs.len(), 2);
    assert!(standing.asking.is_some());
}

const A: &str = r#"{"cores": 2}"#;
const B: &str = r#"{"cores": 4}"#;
const C: &str = r#"{"cores": 6}"#;
const A_SPACED: &str = r#"{ "cores" : 2 }"#;
const B_SPACED: &str = r#"{ "cores" : 4 }"#;
const EMPTY: &str = "{}";
const BAD: &str = "{";
const WORSE: &str = "{{";
const NAMED: [(&str, &str); 8] = [
    ("A", A),
    ("B", B),
    ("C", C),
    ("A spaced", A_SPACED),
    ("B spaced", B_SPACED),
    ("empty", EMPTY),
    ("BAD", BAD),
    ("WORSE", WORSE),
];

const NOW: &str = "2026-12-01T12:00:00Z";
const MINUTE: i64 = 60;
const HOUR: i64 = 60 * MINUTE;
const DAY: i64 = 24 * HOUR;

fn now() -> Timestamp {
    NOW.parse().expect("a time")
}

fn ago(seconds: i64) -> String {
    (now() - SignedDuration::from_secs(seconds)).to_string()
}

fn sha(text: &str) -> String {
    sha256_hex(text.as_bytes())
}

static BY_SHA: LazyLock<BTreeMap<String, (&str, &str)>> = LazyLock::new(|| {
    NAMED
        .iter()
        .map(|(name, text)| (sha(text), (*name, *text)))
        .collect()
});

fn named(said: &str) -> String {
    BY_SHA.get(said).map_or(said, |(name, _)| name).to_owned()
}

fn seen_as(file: Text) -> Seen {
    let judged = match &file {
        Text::Held(bytes) if bytes == BAD.as_bytes() || bytes == WORSE.as_bytes() => {
            Judged::Broken("it does not parse".to_owned())
        }
        Text::Held(_) | Text::Absent | Text::Unread => Judged::Valid,
    };
    let copies: BTreeMap<String, Vec<u8>> = BY_SHA
        .iter()
        .filter(|(_, (_, text))| *text != BAD && *text != WORSE)
        .map(|(sha, (_, text))| (sha.clone(), text.as_bytes().to_vec()))
        .collect();
    Seen {
        machine: "box-1".to_owned(),
        name: MachineSetting::Capacity,
        file,
        judged,
        written: Some(now() - SignedDuration::from_hours(3)),
        copies,
        target: Some(Judged::Valid),
    }
}

fn holding(text: &str) -> Seen {
    seen_as(Text::Held(text.as_bytes().to_vec()))
}

fn decided(ledger: &Ledger, seen: &Seen) -> Act {
    let replayed = ledger.replay();
    let standing = replayed.settings.get("box-1", MachineSetting::Capacity);
    settings::decide(standing, seen, now())
}

fn word<T: serde::Serialize>(value: T) -> String {
    json!(value).as_str().expect("a word").to_owned()
}

fn act(ledger: &Ledger, seen: &Seen) -> String {
    match decided(ledger, seen) {
        Act::Nothing => "nothing".to_owned(),
        Act::Log(line) => {
            let mut said = format!("{} {}", word(line.state), named(&line.sha));
            if let Some(settled) = line.settled {
                said = format!("{said} settled {}", word(settled));
            }
            if let Some(why) = line.why {
                said = format!("{said} why {}", word(why));
            }
            said
        }
        Act::Repair { starts, target } => {
            format!("repair {} to {}", named(&starts.sha), named(&target))
        }
    }
}

impl Ledger {
    fn first(mut self, at: &str, text: &str) -> Ledger {
        let sha = if text == "absent" {
            text.to_owned()
        } else {
            sha(text)
        };
        self.setting(at, "good", &sha, json!({"settled": "first"}));
        self
    }
}

#[test]
fn what_cannot_be_judged_is_left_alone() {
    let ledger = Ledger::default().first(&ago(DAY), A);
    let mut seen = holding(B);
    seen.judged = Judged::Unclear;
    assert_eq!(act(&ledger, &seen), "nothing");

    let mut seen = holding(BAD);
    seen.target = Some(Judged::Unclear);
    assert_eq!(act(&ledger, &seen), "nothing");
    seen.target = None;
    assert_eq!(act(&ledger, &seen), "nothing");

    let mut seen = seen_as(Text::Unread);
    seen.judged = Judged::Unclear;
    assert_eq!(act(&ledger, &seen), "broken unread why unread");
}

#[test]
fn a_file_written_under_a_minute_ago_is_left_alone() {
    let ledger = Ledger::default();
    let mut seen = holding(A);
    for (before, said) in [
        (59, "nothing"),
        (60, "good A settled first"),
        (-30, "good A settled first"),
    ] {
        seen.written = Some(now() - SignedDuration::from_secs(before));
        assert_eq!(act(&ledger, &seen), said, "{before}");
    }
    seen.written = None;
    assert_eq!(act(&ledger, &seen), "good A settled first");

    let mut seen = holding(BAD);
    seen.written = Some(now() - SignedDuration::from_secs(59));
    assert_eq!(act(&Ledger::default(), &seen), "nothing");
}

#[test]
fn the_first_valid_text_seen_is_settled() {
    let ledger = Ledger::default();
    assert_eq!(act(&ledger, &holding(A)), "good A settled first");
    assert_eq!(
        act(&ledger, &seen_as(Text::Absent)),
        "good absent settled first"
    );
}

#[test]
fn the_good_copy_still_in_place_is_nothing_to_log() {
    let ledger = Ledger::default().first(&ago(DAY), A);
    assert_eq!(act(&ledger, &holding(A)), "nothing");
}

impl Ledger {
    fn changed(mut self, at: &str, text: &str, was: &str) -> Ledger {
        self.setting(at, "good", &sha(text), json!({"was": sha(was)}));
        self
    }

    fn good(mut self, at: &str, text: &str, settled: &str) -> Ledger {
        self.setting(at, "good", &sha(text), json!({"settled": settled}));
        self
    }

    fn broke(mut self, at: &str, text: &str, why: &str) -> Ledger {
        self.setting(
            at,
            "broken",
            &sha(text),
            json!({"problem": "it does not parse", "why": why}),
        );
        self
    }

    fn repairing(mut self, at: &str, text: &str, target: &str) -> Ledger {
        self.setting(
            at,
            "broken",
            &sha(text),
            json!({"problem": "it does not parse", "was": sha(target)}),
        );
        self
    }

    fn repaired(mut self, at: &str, text: &str, was: &str) -> Ledger {
        self.setting(at, "repaired", &sha(text), json!({"was": sha(was)}));
        self
    }

    fn answered(mut self, asked_at: &str, at: &str, answer: &str) -> Ledger {
        let id = settings::question_id("box-1", MachineSetting::Capacity, &ts(asked_at));
        let item = format!("request/team/{:06x}", self.lines.len());
        self.opened(asked_at, &item, &format!("ask {id}"));
        self.closed(at, &item, "answered", answer);
        self
    }
}

fn a_change_answered(answer: &str, seconds_ago: i64) -> Ledger {
    let asked_at = ago(2 * DAY);
    Ledger::default()
        .first(&ago(3 * DAY), A)
        .changed(&asked_at, B, A)
        .answered(&asked_at, &ago(seconds_ago), answer)
}

fn a_broken_file_answered(seconds_ago: i64) -> Ledger {
    let asked_at = ago(2 * DAY);
    Ledger::default()
        .first(&ago(3 * DAY), A)
        .broke(&asked_at, BAD, "twice")
        .answered(&asked_at, &ago(seconds_ago), "yes")
}

#[test]
fn a_repair_found_in_place_is_logged_as_done() {
    let ledger = Ledger::default()
        .first(&ago(DAY), A)
        .repairing(&ago(HOUR), BAD, A);
    let Act::Log(line) = decided(&ledger, &holding(A)) else {
        panic!("a line");
    };
    assert_eq!(word(line.state), "repaired");
    assert_eq!(line.sha, sha(A));
    assert_eq!(line.was, Some(sha(BAD)));

    let failed = Ledger::default()
        .first(&ago(DAY), A)
        .broke(&ago(HOUR), BAD, "failed");
    assert_eq!(act(&failed, &holding(A)), "good A settled back");
}

#[test]
fn a_plain_yes_settles_the_text_it_was_asked_about_whatever_the_file_holds() {
    for seconds_ago in [MINUTE, 59 * MINUTE, 61 * MINUTE] {
        let ledger = a_change_answered("yes", seconds_ago);
        for text in [B, C, A, BAD] {
            assert_eq!(
                act(&ledger, &holding(text)),
                "good B settled answer",
                "{seconds_ago} {text}"
            );
        }
    }
    let settled = a_change_answered("yes", MINUTE).good(&ago(MINUTE), B, "answer");
    assert_eq!(act(&settled, &holding(B)), "nothing");
}

#[test]
fn after_another_answer_the_same_settings_wait_out_the_hour() {
    for (seconds_ago, said) in [(59 * MINUTE, "nothing"), (61 * MINUTE, "good B")] {
        let ledger = a_change_answered("no", seconds_ago);
        assert_eq!(act(&ledger, &holding(B)), said, "{seconds_ago}");
    }
    let ledger = a_change_answered("no", 59 * MINUTE);
    assert_eq!(act(&ledger, &holding(B_SPACED)), "nothing");

    let repaired = a_change_answered("no", 59 * MINUTE)
        .repairing(&ago(30 * MINUTE), BAD, A)
        .repaired(&ago(30 * MINUTE), A, BAD);
    assert_eq!(act(&repaired, &holding(A)), "nothing");
}

#[test]
fn a_file_changed_within_the_hour_after_an_answer_is_what_daniel_answered_for() {
    for (seconds_ago, said) in [
        (59 * MINUTE, "good C settled answer"),
        (61 * MINUTE, "good C"),
    ] {
        let ledger = a_change_answered("no", seconds_ago);
        assert_eq!(act(&ledger, &holding(C)), said, "{seconds_ago}");
    }
    for (seconds_ago, said) in [
        (59 * MINUTE, "good C settled answer"),
        (61 * MINUTE, "good C"),
    ] {
        let ledger = a_broken_file_answered(seconds_ago);
        assert_eq!(act(&ledger, &holding(C)), said, "{seconds_ago}");
    }
}

#[test]
fn an_answer_within_the_hour_counts_when_its_question_no_longer_stands() {
    for (seconds_ago, said) in [
        (59 * MINUTE, "good C settled answer"),
        (61 * MINUTE, "good C"),
    ] {
        let ledger = a_change_answered("no", seconds_ago).good(&ago(30 * MINUTE), A, "back");
        assert_eq!(act(&ledger, &holding(C)), said, "{seconds_ago}");
        assert_eq!(act(&ledger, &holding(B)), "good B", "{seconds_ago}");
    }
    let meant = a_change_answered("yes", 30 * MINUTE).good(&ago(29 * MINUTE), B, "answer");
    assert_eq!(act(&meant, &holding(C)), "good C");
}

#[test]
fn the_settled_settings_coming_back_settle_the_change() {
    let asked_at = ago(2 * DAY);
    let changed = Ledger::default()
        .first(&ago(3 * DAY), A)
        .changed(&asked_at, B, A);
    assert_eq!(act(&changed, &holding(A)), "good A settled back");
    assert_eq!(
        act(&changed, &holding(A_SPACED)),
        "good A spaced settled back"
    );

    let laid_out_anew = Ledger::default().first(&ago(DAY), A);
    assert_eq!(
        act(&laid_out_anew, &holding(A_SPACED)),
        "good A spaced settled back"
    );

    let asked_again = Ledger::default()
        .first(&ago(3 * DAY), A)
        .changed(&asked_at, A_SPACED, A);
    assert_eq!(
        act(&asked_again, &holding(A_SPACED)),
        "good A spaced settled back"
    );

    let no_file = Ledger::default()
        .first(&ago(3 * DAY), "absent")
        .changed(&asked_at, B, A);
    assert_eq!(act(&no_file, &holding(EMPTY)), "good empty settled back");
}

#[test]
fn any_other_valid_text_is_logged_unsettled() {
    let ledger = Ledger::default().first(&ago(DAY), A);
    assert_eq!(act(&ledger, &holding(B)), "good B");

    let asked_at = ago(2 * DAY);
    let unanswered = ledger.changed(&asked_at, B, A);
    for (text, said) in [(C, "good C"), (B_SPACED, "good B spaced"), (B, "nothing")] {
        assert_eq!(act(&unanswered, &holding(text)), said, "{text}");
    }

    for (seconds_ago, said) in [(HOUR - 1, "nothing"), (HOUR, "good B")] {
        let ledger = a_change_answered("no", seconds_ago);
        assert_eq!(act(&ledger, &holding(B)), said, "{seconds_ago}");
    }
}

#[test]
fn a_good_copy_back_after_a_question_on_a_broken_file_is_logged() {
    let ledger = Ledger::default()
        .first(&ago(3 * DAY), A)
        .changed(&ago(2 * DAY), B, A)
        .broke(&ago(DAY), BAD, "twice");
    assert_eq!(act(&ledger, &holding(B)), "good B");
}

#[test]
fn a_question_on_a_broken_file_stands_whatever_the_text_is() {
    let ledger = Ledger::default()
        .first(&ago(2 * DAY), A)
        .broke(&ago(DAY), BAD, "twice");
    for text in [BAD, WORSE] {
        assert_eq!(act(&ledger, &holding(text)), "nothing", "{text}");
    }
}

#[test]
fn a_broken_file_still_there_after_an_answer_is_asked_about_again() {
    for (seconds_ago, text, said) in [
        (59 * MINUTE, BAD, "nothing"),
        (61 * MINUTE, BAD, "broken BAD why still"),
        (MINUTE, WORSE, "broken WORSE why still"),
    ] {
        let ledger = a_broken_file_answered(seconds_ago);
        assert_eq!(act(&ledger, &holding(text)), said, "{seconds_ago} {text}");
    }
}

#[test]
fn a_file_that_cannot_be_read_is_asked_about() {
    let ledger = Ledger::default().first(&ago(DAY), A);
    let mut seen = seen_as(Text::Unread);
    seen.judged = Judged::Broken("it cannot be read".to_owned());
    let Act::Log(line) = decided(&ledger, &seen) else {
        panic!("a line");
    };
    assert_eq!(line.sha, "unread");
    assert_eq!(word(line.why), "unread");
    assert_eq!(line.problem.as_deref(), Some("it cannot be read"));
    assert_eq!(line.was, Some(sha(A)));
}

#[test]
fn a_broken_file_with_nothing_to_put_back_is_asked_about() {
    assert_eq!(
        act(&Ledger::default(), &holding(BAD)),
        "broken BAD why no-good"
    );

    let asked_at = ago(2 * DAY);
    let mut unsettled = Ledger::default();
    unsettled.setting(&ago(3 * DAY), "good", &sha(B), json!({}));
    let ledger = unsettled.answered(&ago(3 * DAY), &asked_at, "no");
    assert_eq!(act(&ledger, &holding(BAD)), "broken BAD why no-good");
}

#[test]
fn a_broken_file_whose_copy_is_missing_is_asked_about() {
    let ledger = Ledger::default().first(&ago(DAY), A);
    let mut seen = holding(BAD);
    seen.copies.remove(&sha(A));
    seen.target = None;
    assert_eq!(act(&ledger, &seen), "broken BAD why copy-lost");
}

#[test]
fn a_broken_file_is_not_written_over_with_a_refused_text() {
    let ledger = Ledger::default().first(&ago(DAY), A);
    let mut seen = holding(BAD);
    seen.target = Some(Judged::Broken("cores is not a setting".to_owned()));
    assert_eq!(act(&ledger, &seen), "broken BAD why refused");

    let mut seen = holding(A);
    seen.judged = Judged::Broken("cores is not a setting".to_owned());
    seen.target = seen.judged.clone().into();
    assert_eq!(act(&ledger, &seen), "broken A why refused");
    seen.target = Some(Judged::Valid);
    assert_eq!(act(&ledger, &seen), "broken A why refused");
}

fn two_repairs(first: i64, second: i64) -> Ledger {
    Ledger::default()
        .first(&ago(3 * DAY), A)
        .repairing(&ago(first), BAD, A)
        .repaired(&ago(first), A, BAD)
        .repairing(&ago(second), BAD, A)
        .repaired(&ago(second), A, BAD)
}

#[test]
fn a_third_repair_within_a_day_is_asked_about() {
    for (first, said) in [
        (DAY - 1, "broken BAD why twice"),
        (DAY, "repair BAD to A"),
        (DAY + 1, "repair BAD to A"),
    ] {
        let ledger = two_repairs(first, HOUR);
        assert_eq!(act(&ledger, &holding(BAD)), said, "{first}");
    }
    let cut_short = Ledger::default()
        .first(&ago(3 * DAY), A)
        .repairing(&ago(2 * HOUR), BAD, A)
        .repaired(&ago(2 * HOUR), A, BAD)
        .repairing(&ago(HOUR), BAD, A);
    assert_eq!(act(&cut_short, &holding(BAD)), "broken BAD why twice");
}

#[test]
fn a_broken_file_is_put_back_to_the_good_copy() {
    let ledger = Ledger::default()
        .first(&ago(2 * DAY), A)
        .good(&ago(DAY), B, "answer");
    let seen = holding(BAD);
    let Act::Repair { starts, target } = decided(&ledger, &seen) else {
        panic!("a repair");
    };
    assert_eq!(target, sha(B));
    assert_eq!(starts.name, MachineSetting::Capacity);
    assert_eq!(starts.machine, "box-1");
    assert_eq!(word(starts.state), "broken");
    assert_eq!(starts.sha, sha(BAD));
    assert_eq!(starts.was, Some(sha(B)));
    assert_eq!(starts.problem.as_deref(), Some("it does not parse"));
    assert_eq!(starts.why, None);
    assert_eq!(starts.settled, None);

    let done = settings::repaired(&starts).expect("the line of a done repair");
    assert_eq!(word(done.state), "repaired");
    assert_eq!(done.sha, sha(B));
    assert_eq!(done.was, Some(sha(BAD)));
    assert_eq!(done.problem, None);

    let cut_short = ledger.repairing(&ago(HOUR), BAD, B);
    assert_eq!(act(&cut_short, &holding(BAD)), "repair BAD to B");

    let no_file = Ledger::default().first(&ago(DAY), "absent");
    let mut seen = holding(BAD);
    seen.target = None;
    assert_eq!(act(&no_file, &seen), "repair BAD to absent");
}

#[test]
fn after_another_answer_a_broken_file_goes_back_to_the_settled_text() {
    for seconds_ago in [10 * MINUTE, 2 * HOUR] {
        let ledger = a_change_answered("no", seconds_ago);
        assert_eq!(
            act(&ledger, &holding(BAD)),
            "repair BAD to A",
            "{seconds_ago}"
        );
    }
    let asked_at = ago(2 * DAY);
    let after_a_broken_question = a_change_answered("no", 2 * DAY - HOUR)
        .broke(&asked_at, BAD, "twice")
        .changed(&ago(HOUR), B, B);
    assert_eq!(
        act(&after_a_broken_question, &holding(BAD)),
        "repair BAD to A"
    );

    let meant = a_change_answered("yes", HOUR).good(&ago(HOUR), B, "answer");
    assert_eq!(act(&meant, &holding(BAD)), "repair BAD to B");
}

#[test]
fn settings_daniel_did_not_confirm_are_not_taken_as_theirs_in_another_text() {
    let answered = a_change_answered("no", 30 * MINUTE);
    assert_eq!(act(&answered, &holding(B_SPACED)), "nothing");

    let undone = answered.good(&ago(20 * MINUTE), A, "back");
    assert_eq!(act(&undone, &holding(B)), "good B");
    assert_eq!(act(&undone, &holding(B_SPACED)), "good B spaced");

    let meant_later = undone.good(&ago(10 * MINUTE), B_SPACED, "answer");
    assert_eq!(act(&meant_later, &holding(BAD)), "repair BAD to B spaced");
}

const BEATS_THAT_MUST_END_IT: usize = 4;

#[derive(Clone, Copy)]
enum Cut {
    Never,
    BeforeTheWrite,
    BeforeTheLine,
}

struct World {
    ledger: Ledger,
    replayed: Replay,
    file: Text,
    written: Option<Timestamp>,
    now: Timestamp,
    refused: BTreeSet<u8>,
    repair_writes: Vec<(usize, String)>,
}

fn file_holding(text: &str) -> Text {
    if text == "absent" {
        Text::Absent
    } else {
        Text::Held(text.as_bytes().to_vec())
    }
}

fn settings_of(sha: &str) -> Option<u8> {
    match named(sha).as_str() {
        "absent" | "empty" => Some(0),
        "A" | "A spaced" => Some(1),
        "B" | "B spaced" => Some(2),
        "C" => Some(3),
        _ => None,
    }
}

impl World {
    fn new(text: &str) -> World {
        World {
            ledger: Ledger::default(),
            replayed: Replay::empty(),
            file: file_holding(text),
            written: None,
            now: now(),
            refused: BTreeSet::new(),
            repair_writes: Vec::new(),
        }
    }

    fn seen(&self) -> Seen {
        let mut seen = seen_as(self.file.clone());
        seen.written = self.written;
        seen
    }

    fn standing(&self) -> Option<Standing> {
        self.replayed
            .settings
            .get("box-1", MachineSetting::Capacity)
            .cloned()
    }

    fn fold_since(&mut self, before: usize) {
        for line in self.ledger.lines.iter().skip(before) {
            self.replayed
                .fold_line(line.to_string().as_bytes())
                .expect("a line that folds");
        }
        let report = &self.replayed.report;
        assert!(report.unreadable.is_empty(), "{report:?}");
    }

    fn say(&mut self, line: &SettingLine) {
        let fields = serde_json::to_value(line).expect("a line's fields");
        let before = self.ledger.lines.len();
        self.ledger.line(&self.now.to_string(), "setting", fields);
        self.fold_since(before);
    }

    fn write(&mut self, text: &str) {
        self.file = file_holding(text);
        self.written = Some(self.now);
    }

    fn answer(&mut self, answer: &str) {
        let Some(asking) = self.standing().and_then(|standing| standing.asking) else {
            return;
        };
        if asking.answer.is_some() {
            return;
        }
        let at = self.now.to_string();
        let before = self.ledger.lines.len();
        let item = format!("request/team/{before:06x}");
        self.ledger
            .opened(&at, &item, &format!("ask {}", asking.id));
        self.ledger.closed(&at, &item, "answered", answer);
        self.fold_since(before);
        let asked = &asking.line.said;
        if let Some(settings) = settings_of(&asked.sha).filter(|_| word(asked.state) == "good") {
            if answer == "yes" {
                self.refused.remove(&settings);
            } else {
                self.refused.insert(settings);
            }
        }
    }

    fn beat(&mut self, cut: Cut) {
        for _ in 0..BEATS_THAT_MUST_END_IT {
            let standing = self.standing();
            match settings::decide(standing.as_ref(), &self.seen(), self.now) {
                Act::Nothing => return,
                Act::Log(line) => self.say(&line),
                Act::Repair { starts, target } => {
                    self.say(&starts);
                    self.repair_writes
                        .push((self.ledger.lines.len(), target.clone()));
                    if let Cut::BeforeTheWrite = cut {
                        return;
                    }
                    self.write(BY_SHA.get(&target).map_or("absent", |(_, text)| text));
                    if let Cut::BeforeTheLine = cut {
                        return;
                    }
                    self.say(&settings::repaired(&starts).expect("the line of a done repair"));
                }
            }
        }
        panic!("a beat that never comes to rest");
    }

    fn pass(&mut self, minutes: i64) {
        self.now += SignedDuration::from_mins(minutes);
        self.beat(Cut::Never);
    }

    fn asked(&self) -> (String, String) {
        let standing = self.standing().expect("a standing");
        let asking = standing.asking.expect("a question");
        assert_eq!(asking.answer, None);
        let settled = standing.settled.expect("a settled text");
        (named(&asking.line.said.sha), named(&settled.sha))
    }

    fn open_question(&self) -> Option<String> {
        let asking = self.standing()?.asking?;
        asking
            .answer
            .is_none()
            .then(|| named(&asking.line.said.sha))
    }
}

fn pair(asked: &str, settled: &str) -> (String, String) {
    (asked.to_owned(), settled.to_owned())
}

#[test]
fn an_unanswered_change_keeps_a_question_that_goes_back_to_the_settled_text() {
    let mut world = World::new(A);
    world.pass(5);
    for (text, asked) in [
        (B, "B"),
        (C, "C"),
        (B, "B"),
        (B_SPACED, "B spaced"),
        (C, "C"),
        (B_SPACED, "B spaced"),
        (BAD, "B spaced"),
    ] {
        world.write(text);
        world.pass(5);
        assert_eq!(world.asked(), pair(asked, "A"), "after {text}");
    }
    assert_eq!(world.file, file_holding(B_SPACED));
}

#[test]
fn a_refused_value_corrected_within_the_hour_leaves_no_question_open() {
    for answer in ["yes", "no, put it back"] {
        let mut world = World::new(BAD);
        world.pass(5);
        assert_eq!(world.open_question().as_deref(), Some("BAD"));
        world.answer(answer);

        world.write(WORSE);
        world.pass(5);
        assert_eq!(world.open_question().as_deref(), Some("WORSE"), "{answer}");

        world.write(C);
        world.pass(5);
        assert_eq!(world.open_question(), None, "{answer}");
        let standing = world.standing().expect("a standing");
        assert_eq!(
            standing.settled.map(|kept| named(&kept.sha)),
            Some("C".to_owned())
        );
    }
}

struct Dice(u64);

impl Dice {
    fn seeded(seed: u64) -> Dice {
        Dice(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }

    fn pick<T: Copy>(&mut self, from: &[T]) -> T {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        let sides = u64::try_from(from.len()).expect("a small list");
        let side = usize::try_from(self.0 % sides).expect("a small number");
        from[side]
    }
}

const ORDERS_TRIED: u64 = 600;
const STEPS_IN_AN_ORDER: usize = 14;
const TEXTS: [&str; 9] = [A, A_SPACED, B, B_SPACED, C, EMPTY, BAD, WORSE, "absent"];

#[derive(Clone, Copy)]
enum Step {
    Write,
    Yes,
    No,
    Wait,
}

fn over_any_order(mut check: impl FnMut(&World, &Standing, usize, &str)) {
    for seed in 0..ORDERS_TRIED {
        let mut dice = Dice::seeded(seed);
        let mut world = World::new(dice.pick(&[A, BAD, "absent"]));
        let mut order = format!("seed {seed}");
        for _ in 0..STEPS_IN_AN_ORDER {
            match dice.pick(&[Step::Write, Step::Yes, Step::No, Step::Wait, Step::Wait]) {
                Step::Write => world.write(dice.pick(&TEXTS)),
                Step::Yes => world.answer("yes"),
                Step::No => world.answer("no, put it back"),
                Step::Wait => {}
            }
            world.now += SignedDuration::from_mins(dice.pick(&[5, 5, 30, 61, 800]));
            let before = world.ledger.lines.len();
            world.beat(dice.pick(&[
                Cut::Never,
                Cut::Never,
                Cut::Never,
                Cut::Never,
                Cut::BeforeTheWrite,
                Cut::BeforeTheLine,
            ]));
            let in_force = named(&world.file.sha());
            write!(order, ", {in_force} at {}", world.now).expect("a step's words");
            if let Some(standing) = world.standing() {
                check(&world, &standing, before, &order);
            }
        }
    }
}

fn settings_lines(lines: &[Value]) -> impl Iterator<Item = &Value> {
    lines.iter().filter(|line| line["event"] == "setting")
}

fn repairs_since(world: &World, before: usize) -> impl Iterator<Item = &(usize, String)> {
    world
        .repair_writes
        .iter()
        .filter(move |(at, _)| *at > before)
}

#[test]
fn in_any_order_a_repair_writes_only_a_text_a_good_line_names() {
    let mut repairs = 0;
    over_any_order(|world, _, before, order| {
        for (at, target) in repairs_since(world, before) {
            repairs += 1;
            assert!(
                settings_lines(&world.ledger.lines[..*at])
                    .any(|line| line["state"] == "good" && line["sha"] == target.as_str()),
                "{order}"
            );
        }
    });
    assert!(repairs > 0);
}

#[test]
fn in_any_order_refused_settings_are_neither_written_back_nor_settled_without_a_yes() {
    let mut repairs_with_settings_refused = 0;
    over_any_order(|world, _, before, order| {
        for (_, target) in repairs_since(world, before) {
            let settings = settings_of(target).expect("a repair writes settings");
            assert!(!world.refused.contains(&settings), "{order}");
            repairs_with_settings_refused += usize::from(!world.refused.is_empty());
        }
        for line in settings_lines(&world.ledger.lines[before..]) {
            if line.get("settled").is_some() {
                let sha = line["sha"].as_str().expect("a sha");
                let settings = settings_of(sha).expect("settled settings");
                assert!(!world.refused.contains(&settings), "{order}");
            }
        }
    });
    assert!(repairs_with_settings_refused > 0);
}

#[test]
fn in_any_order_a_change_from_the_settled_text_is_asked_about() {
    let mut changes = 0;
    over_any_order(|world, standing, _, order| {
        let Some(in_force) = settings_of(&world.file.sha()) else {
            return;
        };
        let settled = standing
            .settled
            .as_ref()
            .and_then(|kept| settings_of(&kept.sha));
        if settled == Some(in_force) {
            return;
        }
        changes += 1;
        let asking = standing.asking.as_ref().expect(order);
        match &asking.answer {
            None => assert_eq!(
                settings_of(&asking.line.said.sha),
                Some(in_force),
                "{order}"
            ),
            Some(answer) => {
                let at: Timestamp = answer.at.as_str().parse().expect("a time");
                assert!(
                    world.now.duration_since(at) < SignedDuration::from_hours(1),
                    "{order}"
                );
            }
        }
    });
    assert!(changes > 0);
}

#[test]
fn in_any_order_the_settled_text_in_force_leaves_no_question_open() {
    let mut rests = 0;
    over_any_order(|world, standing, _, order| {
        let settled = standing
            .settled
            .as_ref()
            .and_then(|kept| settings_of(&kept.sha));
        let last_is_good = word(standing.last.said.state) == "good";
        if settled.is_none() || settings_of(&world.file.sha()) != settled || !last_is_good {
            return;
        }
        rests += 1;
        let open = standing
            .asking
            .as_ref()
            .is_some_and(|asking| asking.answer.is_none());
        assert!(!open, "{order}");
    });
    assert!(rests > 0);
}
