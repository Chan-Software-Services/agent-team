#![cfg(test)]

use std::collections::HashMap;

use serde_json::{Value, json};
use team_core::items::inbox::{self, Adoption, Candidate, Plan, Unblocks};
use team_core::replay::{self, Replay};
use team_model::event::NewEvent;
use team_model::ids::Ts;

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

    fn asked(&mut self, task: &str, id: &str) -> Candidate {
        let opened = format!("\"task\":\"{task}\",\"event\":\"opened\"");
        if !self.lines.iter().any(|line| line.contains(&opened)) {
            self.log(
                json!({"task": task, "event": "opened", "project": "agent-team", "path": "feature",
                "type": "feat", "title": task, "branch": format!("feat/{task}"), "base": "dev",
                "base_sha": "0123456", "worktree": format!("/w/{task}")}),
            );
        }
        let at =
            self.log(json!({"task": task, "event": "asked", "id": id, "text": format!("{id}?")}));
        ask(task, id, at.as_str())
    }

    fn replay(&self) -> Replay {
        let mut bytes = self.lines.join("\n");
        bytes.push('\n');
        replay::replay(bytes.as_bytes()).expect("the ledger replays")
    }

    fn run(&mut self, candidates: &[Candidate]) -> Plan {
        self.run_adopting(candidates, None)
    }

    fn run_adopting(&mut self, candidates: &[Candidate], adoption: Option<&Adoption>) -> Plan {
        let replayed = self.replay();
        let at = self.at();
        let plan = inbox::plan(
            candidates,
            &replayed.items,
            &replayed.inbox,
            &at,
            adoption,
            &[],
        );
        self.lines
            .extend(plan.events.iter().map(|event| value(event).to_string()));
        let bad = self.replay().report.bad;
        assert!(bad.is_empty(), "{bad:?}");
        plan
    }

    fn posted(&mut self, plan: &Plan, shown: &[u32]) {
        let items: Vec<Value> = plan
            .listed
            .iter()
            .filter(|listed| shown.contains(&listed.number))
            .map(|listed| json!({"number": listed.number, "item": listed.item.as_str(), "line": inbox::line(listed)}))
            .collect();
        self.log(
            json!({"task": "team", "event": "inbox-posted", "place": "coordinator",
            "messages": [{"door": "discord", "id": "1001"}], "items": items}),
        );
    }
}

fn candidate(key: &str, rule: &str, item: &str, task: &str, text: &str) -> Candidate {
    Candidate {
        key: key.to_owned(),
        rule: rule.to_owned(),
        item: Some(item.to_owned()),
        task: task.to_owned(),
        text: text.to_owned(),
        link: None,
        since: None,
        unblocks: Unblocks {
            tasks: 1,
            tickets: 0,
            prs: 0,
        },
        name: None,
    }
}

fn ask(task: &str, id: &str, at: &str) -> Candidate {
    candidate(
        &format!("ask {task} {id} {at}"),
        "ask",
        &format!("request/{task}/{id}/{at}"),
        task,
        &format!("{task} {id}: {id}?"),
    )
}

fn interview(task: &str, thread: &str) -> Candidate {
    let mut interview = candidate(
        &format!("interview {task} {thread}"),
        "interview",
        &format!("request/interview/{task}/{thread}"),
        task,
        &format!("{task} Nine: interview under way"),
    );
    interview.link = Some(format!("#{thread}"));
    interview.since = Some("2026-12-08T09:00:00Z".to_owned());
    interview
}

fn numbers(plan: &Plan) -> Vec<(u32, String)> {
    plan.listed
        .iter()
        .map(|listed| (listed.number, listed.candidate.key.clone()))
        .collect()
}

fn value(event: &NewEvent) -> Value {
    Value::Object(event.object().expect("an event"))
}

fn shown(plan: &Plan) -> Vec<String> {
    plan.listed.iter().map(inbox::line).collect()
}

fn kinds(plan: &Plan) -> Vec<String> {
    plan.events
        .iter()
        .map(value)
        .map(|event| {
            format!(
                "{} {}{}",
                event["event"].as_str().unwrap_or_default(),
                event["item"].as_str().unwrap_or_default(),
                event.get("number").or_else(|| event.get("reason")).map_or(
                    String::new(),
                    |said| format!(
                        " {}",
                        said.as_str()
                            .map_or_else(|| said.to_string(), str::to_owned)
                    )
                )
            )
        })
        .collect()
}

#[test]
fn an_item_keeps_its_number_while_listed_and_a_new_one_takes_the_lowest_no_listed_item_holds() {
    let mut ledger = Ledger::new();
    let a = ledger.asked("T3", "a");
    let b = ledger.asked("T3", "b");
    let c = ledger.asked("T3", "c");
    let first = ledger.run(&[a.clone(), b.clone(), c.clone()]);
    assert_eq!(
        numbers(&first),
        [(1, a.key.clone()), (2, b.key.clone()), (3, c.key.clone())]
    );
    assert_eq!(
        kinds(&first),
        [
            format!("item-numbered {} 1", a.item.clone().unwrap_or_default()),
            format!("item-numbered {} 2", b.item.clone().unwrap_or_default()),
            format!("item-numbered {} 3", c.item.clone().unwrap_or_default()),
        ]
    );
    let again = ledger.run(&[a.clone(), b.clone(), c.clone()]);
    assert_eq!(numbers(&again), numbers(&first));
    assert_eq!(kinds(&again), Vec::<String>::new());

    let settled = ledger.run(&[b.clone(), c.clone()]);
    assert_eq!(numbers(&settled), [(2, b.key.clone()), (3, c.key.clone())]);
    assert_eq!(
        kinds(&settled),
        [format!(
            "item-closed {} settled",
            a.item.clone().unwrap_or_default()
        )]
    );

    let d = ledger.asked("T2", "d");
    let e = ledger.asked("T3", "e");
    let later = ledger.run(&[d.clone(), b.clone(), c.clone(), e.clone()]);
    assert_eq!(
        numbers(&later),
        [(1, d.key), (2, b.key), (3, c.key), (4, e.key)]
    );
}

#[test]
fn new_items_take_numbers_in_rank_order_and_a_number_keeps_its_item_when_the_rank_moves() {
    let mut ledger = Ledger::new();
    let a = ledger.asked("T20", "plan");
    let b = ledger.asked("T21", "a");
    let c = ledger.asked("T25", "c");
    let first = ledger.run(&[a.clone(), b.clone(), c.clone()]);
    assert_eq!(
        numbers(&first),
        [(1, a.key.clone()), (2, b.key.clone()), (3, c.key.clone())]
    );
    let moved = ledger.run(&[c.clone(), a.clone()]);
    assert_eq!(numbers(&moved), [(3, c.key), (1, a.key)]);
}

#[test]
fn a_number_the_latest_post_showed_is_not_given_to_a_new_item_until_the_next_post_frees_it() {
    let mut ledger = Ledger::new();
    let a = ledger.asked("T3", "a");
    let b = ledger.asked("T3", "b");
    let first = ledger.run(&[a.clone(), b.clone()]);
    ledger.posted(&first, &[1, 2]);
    ledger.log(json!({"task": "T3", "event": "answered", "id": "a", "answer": "no"}));
    let reasked = ledger.asked("T3", "a");
    let second = ledger.run(&[b.clone(), reasked.clone()]);
    assert_eq!(
        numbers(&second),
        [(2, b.key.clone()), (3, reasked.key.clone())]
    );
    ledger.posted(&second, &[2, 3]);
    let c = ledger.asked("T3", "c");
    let third = ledger.run(&[b.clone(), reasked.clone(), c.clone()]);
    assert_eq!(numbers(&third), [(2, b.key), (3, reasked.key), (1, c.key)]);
}

#[test]
fn a_derived_item_is_opened_once_while_listed_closed_settled_when_it_is_not_and_opened_again_by_a_new_id()
 {
    let mut ledger = Ledger::new();
    let walk = interview("T9", "9999");
    let first = ledger.run(std::slice::from_ref(&walk));
    assert_eq!(
        kinds(&first),
        [
            "item-opened request/interview/T9/9999".to_owned(),
            "item-numbered request/interview/T9/9999 1".to_owned()
        ]
    );
    assert_eq!(
        value(&first.events[0]),
        json!({"ts": first.events[0].ts(), "task": "team", "event": "item-opened",
            "item": "request/interview/T9/9999", "kind": "request", "owes": "daniel", "waits": "team",
            "text": "T9 Nine: interview under way <#9999>", "rule": "interview",
            "key": "interview T9 9999", "since": "2026-12-08T09:00:00Z"})
    );
    assert_eq!(
        shown(&first),
        ["- **1** T9 Nine: interview under way <#9999> - unblocks 1 (1 task)"]
    );
    assert_eq!(
        kinds(&ledger.run(std::slice::from_ref(&walk))),
        Vec::<String>::new()
    );

    let gone = ledger.run(&[]);
    assert_eq!(
        kinds(&gone),
        ["item-closed request/interview/T9/9999 settled"]
    );
    assert_eq!(kinds(&ledger.run(&[])), Vec::<String>::new());

    let back = ledger.run(std::slice::from_ref(&walk));
    let again = back.listed[0].item.as_str().to_owned();
    assert!(
        again.starts_with("request/interview/T9/9999/2026-12-08T10:"),
        "{again}"
    );
    assert_eq!(
        kinds(&back),
        [
            format!("item-opened {again}"),
            format!("item-numbered {again} 1")
        ]
    );
    assert_eq!(
        kinds(&ledger.run(std::slice::from_ref(&walk))),
        Vec::<String>::new()
    );
    assert_eq!(
        kinds(&ledger.run(&[])),
        [format!("item-closed {again} settled")]
    );
}

#[test]
fn an_ask_never_listed_is_not_closed_and_a_withdrawal_is_shown_after_the_items_with_no_number() {
    let mut ledger = Ledger::new();
    ledger.asked("T3", "old");
    let mut withdrawal = candidate(
        "withdrawal T4 2026-12-08T09:00:00Z",
        "withdrawal",
        "",
        "T4",
        "Default merge word withdrawn for project proj since",
    );
    withdrawal.item = None;
    withdrawal.link = Some("https://discord.com/channels/1/2/3".to_owned());
    withdrawal.unblocks = Unblocks::default();
    let plan = ledger.run(std::slice::from_ref(&withdrawal));
    assert_eq!(kinds(&plan), Vec::<String>::new());
    assert_eq!(
        inbox::text(&plan.listed, &[], &plan.withdrawals),
        "**Waiting on you**\nNothing waits on you.\n-# Default merge word withdrawn for project proj since <https://discord.com/channels/1/2/3>\n"
    );
    let a = ledger.asked("T3", "a");
    let listed = ledger.run(&[a, withdrawal]);
    assert_eq!(
        inbox::text(&listed.listed, &[], &listed.withdrawals),
        format!(
            "**Waiting on you**\n- **1** T3 a: a? - unblocks 1 (1 task)\n{}\n-# Default merge word withdrawn for project proj since <https://discord.com/channels/1/2/3>\n",
            inbox::RANKING
        )
    );
}

#[test]
fn an_item_named_by_no_valid_id_is_left_out_saying_why() {
    let mut ledger = Ledger::new();
    let mut bad = interview("T9", "9999");
    bad.item = Some("request/interview/T9/x".to_owned());
    let plan = ledger.run(&[bad]);
    assert_eq!(numbers(&plan), Vec::new());
    assert_eq!(plan.warnings.len(), 1);
    assert!(
        plan.warnings[0].starts_with("interview T9 9999 is left out: "),
        "{:?}",
        plan.warnings
    );
}

#[test]
fn an_adoption_numbers_each_listed_item_as_waiting_json_did_and_the_latest_claimant_of_a_number_keeps_it()
 {
    let mut ledger = Ledger::new();
    let a = ledger.asked("T3", "a");
    let b = ledger.asked("T3", "b");
    let first = ledger.run(&[a.clone(), b.clone()]);
    assert_eq!(numbers(&first), [(1, a.key.clone()), (2, b.key.clone())]);
    let adoption = Adoption {
        numbers: HashMap::from([
            (b.key.clone(), 1),
            ("ask T3 gone 2026-12-08T09:00:00Z".to_owned(), 5),
        ]),
        shown: vec![1, 5, 6],
    };
    let adopted = ledger.run_adopting(&[a.clone(), b.clone()], Some(&adoption));
    assert_eq!(numbers(&adopted), [(2, a.key.clone()), (1, b.key.clone())]);
    assert_eq!(
        adopted
            .adopted
            .iter()
            .map(|listed| (listed.number, listed.candidate.key.clone()))
            .collect::<Vec<_>>(),
        [(1, b.key.clone())]
    );
    assert_eq!(
        kinds(&adopted),
        [
            format!("item-numbered {} 2", a.item.clone().unwrap_or_default()),
            format!("item-numbered {} 1", b.item.clone().unwrap_or_default()),
        ]
    );
    let after = ledger.run(&[a.clone(), b.clone()]);
    assert_eq!(numbers(&after), [(2, a.key), (1, b.key)]);
    assert_eq!(kinds(&after), Vec::<String>::new());
}

#[test]
fn an_open_to_do_is_not_listed_and_nothing_closes_it() {
    let mut ledger = Ledger::new();
    ledger.log(json!({"task": "team", "event": "item-opened",
        "item": "todo/20261208T090000Z-a1b2c3", "kind": "todo", "owes": "daniel", "waits": "daniel",
        "text": "pay the bill", "where": "https://discord.com/channels/1/2/3",
        "since": "2026-12-08"}));
    let plan = ledger.run(&[]);
    assert!(plan.listed.is_empty(), "{:?}", plan.listed);
    assert!(plan.events.is_empty(), "{:?}", plan.events);
}
