#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use std::path::Path;

use serde_json::{Value, json};
use team_core::items::owes::{self, Adding, End, Ending, Kind, List, Owes, Places};
use team_core::replay::{self, Replay};
use team_model::chain::sha256_hex;
use team_model::error::Error;
use team_model::event::NewEvent;
use team_model::ids::{DoorRef, TaskId, Ts};
use team_platform::fake::{FakePlatform, Operation};

struct Ledger {
    lines: Vec<String>,
    second: u32,
}

impl Ledger {
    fn new() -> Ledger {
        Ledger {
            lines: Vec::new(),
            second: 0,
        }
    }

    fn at(&mut self) -> Ts {
        self.second += 1;
        Ts::new(format!(
            "2026-12-08T10:{:02}:{:02}Z",
            self.second / 60,
            self.second % 60
        ))
        .expect("a time")
    }

    fn log(&mut self, mut event: Value) -> Ts {
        let at = self.at();
        if let Some(fields) = event.as_object_mut() {
            fields.insert("ts".to_owned(), json!(at.as_str()));
        }
        self.lines.push(event.to_string());
        at
    }

    fn opened(&mut self, task: &str) -> Ts {
        self.log(
            json!({"task": task, "event": "opened", "project": "agent-team", "path": "feature",
            "type": "feat", "title": task, "branch": format!("feat/{task}"), "base": "dev",
            "base_sha": "0123456", "worktree": format!("/w/{task}")}),
        )
    }

    fn asked(&mut self, task: &str, id: &str) -> Ts {
        self.log(json!({"task": task, "event": "asked", "id": id, "text": format!("{id}?")}))
    }

    fn append(&mut self, events: &[NewEvent]) {
        self.lines
            .extend(events.iter().map(|event| value(event).to_string()));
        let bad = self.replay().report.bad;
        assert!(bad.is_empty(), "{bad:?}");
    }

    fn replay(&self) -> Replay {
        let mut bytes = self.lines.join("\n");
        bytes.push('\n');
        replay::replay(bytes.as_bytes()).expect("the ledger replays")
    }

    fn owes(&self) -> Owes {
        self.replay().owes
    }
}

fn platform(home: &Path) -> FakePlatform {
    FakePlatform::new(home).expect("the fake platform")
}

fn places<'a>(platform: &'a FakePlatform, home: &Path) -> Places<'a> {
    Places::new(platform, home, Path::new("/home/someone"), None)
}

fn owe(list: List, by: List, task: &str, text: &str, ending: Ending) -> Adding {
    Adding {
        kind: Kind::Owe,
        list,
        by,
        task: TaskId::new(task).expect("a task"),
        text: text.to_owned(),
        place: "https://github.com/o/r/pull/9".to_owned(),
        ending,
        key: None,
    }
}

fn value(event: &NewEvent) -> Value {
    Value::Object(event.object().expect("an event"))
}

fn long_id(number: u64) -> String {
    format!("1{number:016}")
}

fn why(result: Result<impl std::fmt::Debug, Error>) -> String {
    result.expect_err("refused").to_string()
}

#[test]
fn an_added_owe_is_a_request_owed_to_daniel_whose_id_is_the_lines_hash() {
    let mut ledger = Ledger::new();
    ledger.opened("T5");
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    let opened = ledger
        .owes()
        .add(
            &owe(
                List::Coordinator,
                List::Coordinator,
                "T5",
                "the retro",
                Ending::Until("task T5 merged".to_owned()),
            ),
            &places(&platform(home.path()), home.path()),
            &at,
        )
        .expect("added");
    let line = format!(
        "owe T5 the retro | https://github.com/o/r/pull/9 | until task T5 merged | added {at}"
    );
    let hex: String = sha256_hex(line.as_bytes()).chars().take(6).collect();
    assert_eq!(opened.owe.line(), line);
    assert_eq!(opened.owe.hex(), hex);
    assert_eq!(
        value(&opened.event),
        json!({"ts": at.as_str(), "task": "team", "event": "item-opened", "item": format!("request/T5/{hex}"),
            "kind": "request", "owes": "coordinator", "waits": "daniel", "text": "the retro",
            "where": "https://github.com/o/r/pull/9", "since": at.as_str(), "close": "task T5 merged"})
    );
    ledger.append(&[opened.event]);
    let owes = ledger.owes();
    let open = owes.owed();
    assert_eq!(open.len(), 1);
    assert_eq!(open[0].line(), line);
    assert_eq!(
        open[0].owed(),
        "T5 the retro <https://github.com/o/r/pull/9>"
    );
}

#[test]
fn a_team_owe_is_dashed_in_its_line_and_the_assistants_owe_says_so() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    let opened = ledger
        .owes()
        .add(
            &owe(
                List::Assistant,
                List::Assistant,
                "team",
                "the walk notes",
                Ending::Review,
            ),
            &places(&platform(home.path()), home.path()),
            &at,
        )
        .expect("added");
    assert_eq!(
        opened.owe.line(),
        format!(
            "owe - the walk notes | https://github.com/o/r/pull/9 | review 2026-12-11 | added {at}"
        )
    );
    assert_eq!(value(&opened.event)["owes"], "assistant");
    assert_eq!(value(&opened.event)["review"], "2026-12-11");
    assert!(
        value(&opened.event)["item"]
            .as_str()
            .is_some_and(|item| item.starts_with("request/team/"))
    );
    ledger.append(&[opened.event]);
    assert_eq!(
        ledger.owes().owed()[0].owed(),
        "Assistant: the walk notes <https://github.com/o/r/pull/9>"
    );
}

#[test]
fn each_list_is_kept_only_by_its_owner() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    let owes = ledger.owes();
    let refused = why(owes.add(
        &owe(
            List::Coordinator,
            List::Assistant,
            "T5",
            "x",
            Ending::Review,
        ),
        &places(&platform(home.path()), home.path()),
        &at,
    ));
    assert!(
        refused.contains("tasks/current.md's owes are the coordinator's"),
        "{refused}"
    );
    let refused = why(owes.add(
        &owe(
            List::Assistant,
            List::Coordinator,
            "T5",
            "x",
            Ending::Review,
        ),
        &places(&platform(home.path()), home.path()),
        &at,
    ));
    assert!(
        refused.contains("which only the assistant keeps"),
        "{refused}"
    );
}

#[test]
fn the_close_conditions_review_dates_and_wheres_keep_team_currents_grammar() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    std::fs::write(home.path().join("notes.md"), "notes\n").expect("a file");
    let owes = ledger.owes();
    let add = |ending: Ending, place: &str| {
        let mut adding = owe(List::Coordinator, List::Coordinator, "T5", "x", ending);
        place.clone_into(&mut adding.place);
        owes.add(&adding, &places(&platform(home.path()), home.path()), &at)
    };
    for (condition, words) in [
        ("task T5 shipped", "is not one of: handoff H<n> answered"),
        ("ledger T5 no-such-kind", "is not a ledger kind"),
        ("file ../secrets", "holds '..'"),
        ("file /etc/passwd", "is not relative to the team home"),
        ("pr https://example.com/o/r/pull/9 merged", "is not one of"),
    ] {
        let refused = why(add(
            Ending::Until(condition.to_owned()),
            "https://x.example",
        ));
        assert!(refused.contains(words), "{condition}: {refused}");
    }
    for condition in [
        "handoff H3 answered",
        "task T5 closed",
        "ledger T5 asked",
        "pr https://github.com/o/r/pull/9 merged",
        "file tasks/T5/done.md",
    ] {
        add(Ending::Until(condition.to_owned()), "https://x.example").expect(condition);
    }
    for (date, words) in [
        ("2026-12-16", "more than 7 days out (at most 2026-12-15)"),
        ("2026-12-07", "is before today (2026-12-08)"),
        ("2026-12-8", "is not a YYYY-MM-DD date"),
    ] {
        let refused = why(add(Ending::ReviewBy(date.to_owned()), "https://x.example"));
        assert!(refused.contains(words), "{date}: {refused}");
    }
    add(
        Ending::ReviewBy("2026-12-15".to_owned()),
        "https://x.example",
    )
    .expect("a week out");
    for (place, words) in [
        ("/tmp/notes.md", "is a temp path"),
        ("missing.md", "is not a file in the team home"),
        ("a | b", "the where holds ' | '"),
    ] {
        let refused = why(add(Ending::Review, place));
        assert!(refused.contains(words), "{place}: {refused}");
    }
    let id = long_id(1);
    for place in [
        "notes.md",
        &format!("Discord {id}"),
        &id,
        "ledger 2026-12-08T10:00:00Z",
    ] {
        add(Ending::Review, place).expect(place);
    }
    let refused = why(add(Ending::Review, &"w".repeat(300)));
    assert!(refused.contains("characters, over 300"), "{refused}");
}

#[test]
fn an_open_owe_is_refused_twice_on_one_list_and_done_closes_it() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    let adding = owe(
        List::Coordinator,
        List::Coordinator,
        "T5",
        "the retro",
        Ending::Review,
    );
    let opened = ledger
        .owes()
        .add(&adding, &places(&platform(home.path()), home.path()), &at)
        .expect("added");
    ledger.append(&[opened.event]);
    let later = ledger.at();
    let refused = why(ledger.owes().add(
        &adding,
        &places(&platform(home.path()), home.path()),
        &later,
    ));
    assert!(
        refused.contains("already open on coordinator's list"),
        "{refused}"
    );
    let prefix = &opened.owe.hex()[..4];
    let refused = why(ledger.owes().done(prefix, List::Assistant, &later));
    assert!(refused.contains("the coordinator's"), "{refused}");
    let refused = why(ledger.owes().done("abc", List::Coordinator, &later));
    assert!(refused.contains("4 to 6 hex digits"), "{refused}");
    let (done, event) = ledger
        .owes()
        .done(prefix, List::Coordinator, &later)
        .expect("done");
    assert_eq!(done.id, opened.owe.id);
    let closed = value(&event);
    assert_eq!(closed["event"], "item-closed");
    assert_eq!(closed["reason"], "done");
    ledger.append(&[event]);
    assert!(ledger.owes().open().is_empty());
    let refused = why(ledger.owes().done(prefix, List::Coordinator, &later));
    assert!(refused.contains("matches no open owe or ask"), "{refused}");
}

#[test]
fn renew_supersedes_a_review_item_with_a_new_date_and_refuses_a_conditioned_one() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    let reviewed = ledger
        .owes()
        .add(
            &owe(
                List::Coordinator,
                List::Coordinator,
                "T5",
                "the retro",
                Ending::Review,
            ),
            &places(&platform(home.path()), home.path()),
            &at,
        )
        .expect("added");
    let conditioned = ledger
        .owes()
        .add(
            &owe(
                List::Coordinator,
                List::Coordinator,
                "T5",
                "the merge",
                Ending::Until("task T5 merged".to_owned()),
            ),
            &places(&platform(home.path()), home.path()),
            &at,
        )
        .expect("added");
    ledger.append(&[reviewed.event, conditioned.event]);
    let later = ledger.at();
    let refused = why(ledger.owes().renew(
        conditioned.owe.hex(),
        List::Coordinator,
        &Ending::Review,
        "still",
        &later,
    ));
    assert!(refused.contains("closes on its condition"), "{refused}");
    let refused = why(ledger.owes().renew(
        reviewed.owe.hex(),
        List::Coordinator,
        &Ending::Review,
        " ",
        &later,
    ));
    assert!(refused.contains("the reason is empty"), "{refused}");
    let renewed = ledger
        .owes()
        .renew(
            reviewed.owe.hex(),
            List::Coordinator,
            &Ending::ReviewBy("2026-12-14".to_owned()),
            "Daniel is away",
            &later,
        )
        .expect("renewed");
    assert_eq!(renewed.owe.end, Some(End::Review("2026-12-14".to_owned())));
    assert_eq!(value(&renewed.events[0])["reason"], "superseded");
    assert_eq!(
        value(&renewed.events[0])["note"],
        format!(
            "renewed as {} to 2026-12-14: Daniel is away",
            renewed.owe.hex()
        )
    );
    ledger.append(&renewed.events);
    let open: Vec<String> = ledger
        .owes()
        .open()
        .iter()
        .map(|owe| owe.hex().to_owned())
        .collect();
    assert_eq!(
        open,
        vec![
            conditioned.owe.hex().to_owned(),
            renewed.owe.hex().to_owned()
        ]
    );
}

#[test]
fn an_imported_line_keeps_its_id_and_a_rerun_moves_nothing() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let line = "- ask T5 merge the docs? | https://github.com/o/r/pull/9 | review 2026-12-10 | added 2026-12-07T09:00:00Z";
    let replayed = ledger.replay();
    let imported = replayed
        .owes
        .import(List::Assistant, line, &replayed.items, &at)
        .expect("imported")
        .expect("moved");
    assert_eq!(imported.owe.kind, Kind::Ask);
    assert_eq!(imported.owe.hex(), owes::hex(&line[2..]));
    assert_eq!(value(&imported.event)["owes"], "daniel");
    assert_eq!(value(&imported.event)["waits"], "assistant");
    assert_eq!(value(&imported.event)["since"], "2026-12-07T09:00:00Z");
    assert_eq!(value(&imported.event)["review"], "2026-12-10");
    ledger.append(&[imported.event]);
    let replayed = ledger.replay();
    assert!(
        replayed
            .owes
            .import(List::Assistant, line, &replayed.items, &at)
            .expect("a rerun")
            .is_none()
    );
    let asks = replayed.owes.asks();
    assert_eq!(asks.len(), 1);
    assert_eq!(asks[0].key, format!("note {}", imported.owe.hex()));
    assert_eq!(asks[0].text, "Assistant: T5 merge the docs?");
    assert_eq!(
        asks[0].link.as_deref(),
        Some("https://github.com/o/r/pull/9")
    );
    assert_eq!(
        asks[0].name,
        Some(format!("note T5 {} assistant", imported.owe.hex()))
    );
    assert_eq!(asks[0].rule, "note");
    let old = format!("- owe - the walk notes | Discord {}", long_id(1));
    let imported = replayed
        .owes
        .import(List::Coordinator, &old, &replayed.items, &at)
        .expect("imported")
        .expect("moved");
    assert!(
        value(&imported.event)["item"]
            .as_str()
            .is_some_and(|item| item.starts_with("request/team/"))
    );
    assert_eq!(value(&imported.event)["review"], "2026-12-11");
    let refused = why(replayed.owes.import(
        List::Coordinator,
        "- next T5 merge | x",
        &replayed.items,
        &at,
    ));
    assert!(refused.contains("is not ask or owe"), "{refused}");
}

#[test]
fn met_conditions_are_read_from_the_ledger_the_handoffs_and_the_home() {
    let mut ledger = Ledger::new();
    ledger.opened("T5");
    ledger.asked("T5", "q1");
    let at = ledger.at();
    let home = tempfile::tempdir().expect("a home");
    let platform = platform(home.path());
    let places = places(&platform, home.path());
    let mut events = Vec::new();
    let mut hexes = Vec::new();
    for condition in [
        "task T5 opened",
        "task T9 opened",
        "ledger T5 asked",
        "handoff H2 answered",
        "file tasks/T5/done.md",
        "pr https://github.com/o/r/pull/9 merged",
    ] {
        let adding = owe(
            List::Coordinator,
            List::Coordinator,
            "T5",
            condition,
            Ending::Until(condition.to_owned()),
        );
        let opened = ledger.owes().add(&adding, &places, &at).expect(condition);
        hexes.push(opened.owe.hex().to_owned());
        events.push(opened.event);
    }
    ledger.append(&events);
    let met: Vec<String> = ledger
        .owes()
        .met(&platform, home.path())
        .into_iter()
        .map(|(_, condition)| condition)
        .collect();
    assert_eq!(met, vec!["task T5 opened"]);
    ledger.opened("T9");
    ledger.asked("T5", "q2");
    std::fs::create_dir_all(home.path().join("tasks/T5")).expect("a dir");
    std::fs::write(home.path().join("tasks/T5/done.md"), "done\n").expect("a file");
    std::fs::create_dir_all(home.path().join("assistant")).expect("a dir");
    std::fs::write(
        home.path().join("assistant/handoffs.jsonl"),
        "{\"event\":\"answered\",\"id\":\"H2\"}\n",
    )
    .expect("handoffs");
    let met: Vec<String> = ledger
        .owes()
        .met(&platform, home.path())
        .into_iter()
        .map(|(_, condition)| condition)
        .collect();
    assert_eq!(
        met,
        vec![
            "task T5 opened",
            "task T9 opened",
            "ledger T5 asked",
            "handoff H2 answered",
            "file tasks/T5/done.md"
        ]
    );
    let operations = platform.operations();
    for wanted in [
        Operation::Read {
            path: home.path().join("assistant/handoffs.jsonl"),
        },
        Operation::FileState {
            path: home.path().join("tasks/T5/done.md"),
        },
        Operation::RealPath {
            path: home.path().to_path_buf(),
        },
    ] {
        assert!(operations.contains(&wanted), "{wanted:?}");
    }
    let prs = ledger.owes().prs();
    assert_eq!(prs.len(), 1);
    assert_eq!(prs[0].1, "https://github.com/o/r/pull/9");
    assert_eq!(prs[0].0.hex(), hexes[5]);
}

#[test]
fn a_team_ask_is_keyed_and_listed_as_an_ask() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let opened = ledger
        .owes()
        .ask(
            &TaskId::team(),
            "ask q1",
            "which runner?",
            &format!("Discord {}", long_id(1)),
            &at,
        )
        .expect("asked");
    assert_eq!(value(&opened.event)["owes"], "daniel");
    assert_eq!(value(&opened.event)["waits"], "coordinator");
    assert_eq!(value(&opened.event)["key"], "ask q1");
    ledger.append(&[opened.event]);
    let owes = ledger.owes();
    assert!(owes.keyed(&TaskId::team(), "ask q1").is_some());
    assert_eq!(owes.asks()[0].text, "which runner?");
    assert_eq!(
        owes.asks()[0].name,
        Some(format!("note team {}", opened.owe.hex()))
    );
    let long = "w".repeat(160);
    let opened = owes
        .ask(
            &TaskId::team(),
            "ask q2",
            &long,
            &format!("Discord {}", long_id(2)),
            &at,
        )
        .expect("asked");
    assert_eq!(opened.owe.shown(), format!("{}...", "w".repeat(147)));
    assert!(owes.owed().is_empty());
}

#[test]
fn a_team_ask_is_found_by_the_hex_its_note_is_named_by_and_closes_with_the_answer_text() {
    let mut ledger = Ledger::new();
    let at = ledger.at();
    let opened = ledger
        .owes()
        .ask(
            &TaskId::team(),
            "ask q1",
            "which runner?",
            &format!("Discord {}", long_id(1)),
            &at,
        )
        .expect("asked");
    let hex = opened.owe.hex().to_owned();
    ledger.append(&[opened.event]);
    let owes = ledger.owes();
    assert_eq!(
        owes.team_ask_of_note(&hex).map(|owe| owe.key.as_deref()),
        Some(Some("ask q1"))
    );
    assert!(owes.team_ask_of_note("000000").is_none());
    let message = DoorRef::discord(long_id(3)).expect("a message");
    let (_, closing) = owes
        .answered("q1", &message, "Five a minute.\n", &at)
        .expect("open");
    let closing = value(&closing);
    assert_eq!(closing["answer"], "Five a minute.\n");
    assert_eq!(closing["reason"], "answered");
    assert!(owes.answered("other", &message, "x", &at).is_none());
}

#[test]
fn an_open_to_do_is_no_owe_and_no_ask() {
    let mut ledger = Ledger::new();
    ledger.log(
        json!({"ts": "2026-12-08T09:00:00Z", "task": "team", "event": "item-opened",
        "item": "todo/20261208T090000Z-a1b2c3", "kind": "todo", "owes": "daniel", "waits": "daniel",
        "text": "pay the bill", "where": "https://discord.com/channels/1/2/3",
        "since": "2026-12-08"}),
    );
    let replayed = ledger.replay();
    assert!(
        replayed
            .items
            .get(&team_model::ids::ItemId::new("todo/20261208T090000Z-a1b2c3").expect("an id"))
            .is_some()
    );
    assert!(replayed.owes.open().is_empty());
}
