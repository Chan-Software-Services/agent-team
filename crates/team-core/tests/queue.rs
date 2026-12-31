#![cfg(test)]

use std::collections::{BTreeMap, HashSet};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use team_core::bodies::{Changed, Store};
use team_core::queue::health::{FindingKind, Health, Owner, health};
use team_core::queue::steps::step_state;
use team_core::queue::{self, Item, OFF_TEAM, Outside, View, cited, listed, open_tasks};
use team_core::replay::{Machine, Replay};
use team_model::check::doc::StepRow;
use team_model::ids::{BodyHash, ProposalId, TaskId};
use team_model::memory::due::Stage;
use team_model::proposal::Readiness;
use team_model::registry::Triage;

const START: &str = "2026-01-01T00:00:00Z";
const HEADER: &str = "# Queued work

Written by `teamd` from the ledger, after each proposal event and at each heartbeat mark; change a proposal with `team queue`, never this file.
";

fn id(text: &str) -> ProposalId {
    ProposalId::new(text).expect("a proposal id")
}

fn task(text: &str) -> TaskId {
    TaskId::new(text).expect("a task id")
}

fn at(ts: &str) -> SystemTime {
    let ts: jiff::Timestamp = ts.parse().expect("a time");
    UNIX_EPOCH + Duration::from_secs(u64::try_from(ts.as_second()).expect("after the epoch"))
}

fn body_of(proposal: &str) -> BodyHash {
    BodyHash::of(proposal.as_bytes())
}

struct Ledger {
    replay: Replay,
    outside: Outside,
}

impl Ledger {
    fn new() -> Ledger {
        Ledger {
            replay: Replay::empty(),
            outside: Outside {
                projects: Ok(BTreeMap::from([
                    ("proj".to_owned(), Triage::Architecture),
                    ("other".to_owned(), Triage::Nobody),
                ])),
                cites: Vec::new(),
                listed: HashSet::new(),
                store: Store::default(),
                steps: Vec::new(),
                now: at("2026-11-13T12:00:00Z"),
            },
        }
    }

    fn line(&mut self, line: &Value) {
        self.replay
            .fold_line(line.to_string().as_bytes())
            .expect("the line folds");
    }

    fn event(&mut self, task: &str, event: &str, ts: &str, fields: &Value) {
        let mut line = json!({"ts": ts, "task": task, "event": event});
        let object = line.as_object_mut().expect("an object");
        object.extend(fields.as_object().expect("the fields").clone());
        self.line(&line);
    }

    fn task_of(&mut self, task: &str, path: &str) {
        self.event(
            task,
            "opened",
            START,
            &json!({
                "project": "proj", "path": path, "type": "feat", "title": "X",
                "branch": format!("feat/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
                "worktree": format!("/w/{task}"),
            }),
        );
    }

    fn opened(&mut self, tasks: &[&str]) {
        for task in tasks {
            self.task_of(task, "feature");
        }
    }

    fn merged(&mut self, task: &str, ts: &str, left: &Value) {
        let mut fields = json!({"url": "https://github.com/owner/proj/pull/1"});
        if !left.is_null() {
            fields["phases_left"] = left.clone();
        }
        self.event(task, "merged", ts, &fields);
    }

    fn closed(&mut self, task: &str, ts: &str) {
        self.event(task, "closed", ts, &json!({}));
    }

    fn propose(&mut self, proposal: &str, fields: &Value) {
        let mut whole = json!({
            "proposal": proposal, "kind": "work", "project": "proj",
            "summary": proposal, "priority": 2, "size": "S", "body": body_of(proposal),
        });
        whole
            .as_object_mut()
            .expect("an object")
            .extend(fields.as_object().expect("the fields").clone());
        self.event("team", "proposal-proposed", START, &whole);
        self.outside.store.whole.insert(body_of(proposal));
    }

    fn approve(&mut self, proposal: &str) {
        self.event(
            "team",
            "proposal-approved",
            START,
            &json!({"proposal": proposal, "by": "rule"}),
        );
    }

    fn queued(&mut self, proposal: &str, fields: &Value) {
        self.propose(proposal, fields);
        self.approve(proposal);
    }

    fn ready(&mut self, proposal: &str, priority: u64, size: &str, after: &[&str]) {
        self.queued(
            proposal,
            &json!({"priority": priority, "size": size, "after": after}),
        );
    }

    fn amend(&mut self, proposal: &str, ts: &str, fields: &Value) {
        let mut fields = fields.clone();
        fields["proposal"] = json!(proposal);
        self.event("team", "proposal-amended", ts, &fields);
    }

    fn open(&mut self, proposal: &str, task: &str) {
        self.event(
            task,
            "proposal-opened",
            START,
            &json!({"proposal": proposal}),
        );
    }

    fn cites(&mut self, task_id: &str, proposals: &[&str]) {
        self.outside.cites.extend(
            proposals
                .iter()
                .map(|proposal| (task(task_id), id(proposal))),
        );
    }

    fn refused(&self) -> usize {
        let bad = &self.replay.report.bad;
        bad.iter()
            .filter(|bad| bad.machine == Machine::Proposal)
            .count()
    }

    fn view(&self) -> View {
        assert_eq!(self.refused(), 0, "the table refuses no line");
        let unreadable = &self.replay.report.unreadable;
        assert!(
            !unreadable
                .iter()
                .any(|bad| bad.problem.contains("proposal")),
            "every proposal's line is read: {unreadable:?}"
        );
        queue::view(&self.replay, &self.outside)
    }

    fn sections(&self) -> String {
        self.view()
            .text()
            .strip_prefix(HEADER)
            .expect("the header")
            .to_owned()
    }

    fn item(&self, proposal: &str) -> Item {
        self.view()
            .items()
            .find(|item| item.id == id(proposal))
            .expect("the proposal is queued")
            .clone()
    }

    fn problems(&self) -> Vec<String> {
        self.view()
            .problems
            .iter()
            .map(|found| match &found.proposal {
                Some(proposal) => format!("{proposal}: {}", found.problem),
                None => found.problem.clone(),
            })
            .collect()
    }
}

fn names(items: &[Item]) -> Vec<&str> {
    items.iter().map(|item| item.id.as_str()).collect()
}

#[test]
fn the_ready_ones_are_ranked_and_the_waiting_opened_unranked_and_taken_ones_shown() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T7"]);
    ledger.queued("a-three", &json!({"priority": 3, "summary": "the third"}));
    ledger.queued(
        "b-one",
        &json!({"priority": 1, "size": "M", "summary": "the first", "takes": ["c-taken"]}),
    );
    ledger.queued("c-taken", &json!({"summary": "carried with the first"}));
    ledger.queued(
        "d-two",
        &json!({"size": "L", "summary": "the second", "guarded": "ci, deploy"}),
    );
    ledger.queued(
        "e-wait",
        &json!({
            "priority": 1, "summary": "a later one", "after": ["T7 merged"],
            "waits": "Daniel's word on baselines", "alone": true,
        }),
    );
    ledger.queued("f-opened", &json!({"summary": "in the building"}));
    ledger.open("f-opened", "T5");
    ledger.queued("g-bad", &json!({"priority": 5, "summary": "a bad one"}));

    let view = ledger.view();
    assert_eq!(
        view.text(),
        format!(
            "{HEADER}
## Ready, ranked

1. b-one (proj, priority 1, M): the first
   - takes c-taken: carried with the first
2. d-two (proj, priority 2, L, guarded: ci, deploy): the second
3. a-three (proj, priority 3, S): the third

## Waiting

- e-wait (proj, priority 1, S, alone): a later one; waits for Daniel's word on baselines, T7 merged

## Opened

- f-opened (proj, T5): in the building

## Unranked

- g-bad: priority 5 is not 1, 2, 3 or 4
"
        )
    );
    assert_eq!(names(&view.taken), ["c-taken"]);
    assert_eq!(
        listed(&view.text()),
        [
            "a-three", "b-one", "c-taken", "d-two", "e-wait", "f-opened", "g-bad"
        ]
        .map(id)
        .into()
    );
}

#[test]
fn the_latest_queue_review_is_kept_with_its_time_and_hand_off() {
    let mut ledger = Ledger::new();
    assert_eq!(ledger.replay.queue.reviewed(), None);
    ledger.event(
        "team",
        "queue-reviewed",
        "2026-11-01T10:00:00Z",
        &json!({"handoff": "H7"}),
    );
    ledger.event("team", "queue-reviewed", "2026-11-08T10:00:00Z", &json!({}));
    let reviewed = ledger.replay.queue.reviewed().expect("a review");
    assert_eq!(reviewed.ts, "2026-11-08T10:00:00Z");
    assert_eq!(reviewed.handoff, None);
    ledger.event(
        "team",
        "queue-reviewed",
        "2026-11-09T10:00:00Z",
        &json!({"handoff": "H9"}),
    );
    let reviewed = ledger.replay.queue.reviewed().expect("a review");
    assert_eq!(reviewed.ts, "2026-11-09T10:00:00Z");
    assert_eq!(reviewed.handoff.as_deref(), Some("H9"));
}

#[test]
fn an_empty_queue_is_its_header_alone() {
    assert_eq!(Ledger::new().view().text(), HEADER);
}

#[test]
fn approved_at_once_one_priority_ranks_by_how_many_wait_on_it_then_size_then_id() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T9"]);
    ledger.ready("x-small", 2, "S", &[]);
    ledger.ready("y-medium", 2, "M", &[]);
    ledger.ready("w-small", 2, "S", &[]);
    ledger.ready("z-large", 2, "L", &[]);
    ledger.ready("v-later", 3, "S", &["z-large"]);
    ledger.ready("u-later", 3, "S", &["z-large", "T9 merged"]);
    ledger.ready("t-later", 3, "M", &["T9 merged"]);
    ledger.ready("s-first", 1, "L", &[]);
    let view = ledger.view();
    assert_eq!(
        names(&view.ready),
        ["s-first", "z-large", "w-small", "x-small", "y-medium"]
    );
    assert_eq!(names(&view.waiting), ["u-later", "v-later", "t-later"]);
    assert_eq!(view.ready[1].unblocks, 2);
    assert_eq!(view.waiting[0].reasons, ["z-large", "T9 merged"]);
}

#[test]
fn equals_rank_by_their_first_approval_which_a_later_one_never_moves() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T9"]);
    for (proposal, approved, after) in [
        ("d-ready", "2026-02-01T00:00:00Z", json!([])),
        ("a-ready", "2026-03-01T00:00:00Z", json!([])),
        ("c-waits", "2026-02-01T00:00:00Z", json!(["T9 merged"])),
        ("b-waits", "2026-03-01T00:00:00Z", json!(["T9 merged"])),
    ] {
        ledger.propose(proposal, &json!({"after": after}));
        ledger.approve_at(proposal, approved);
    }
    ledger.approve_at("d-ready", "2026-04-01T00:00:00Z");
    ledger.approve_at("c-waits", "2026-04-01T00:00:00Z");
    assert_eq!(ledger.refused(), 2, "a proposal is approved once");
    let view = queue::view(&ledger.replay, &ledger.outside);
    assert_eq!(names(&view.ready), ["d-ready", "a-ready"]);
    assert_eq!(names(&view.waiting), ["c-waits", "b-waits"]);
}

#[test]
fn each_after_condition_is_met_and_unmet() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1", "T2", "T3", "T4"]);
    ledger.ready("gone", 2, "S", &[]);
    ledger.open("gone", "T1");
    ledger.merged("T1", START, &json!([]));
    ledger.merged("T2", START, &json!([2, 3]));
    ledger.closed("T4", START);
    ledger.task_of("T6", "research");
    ledger.closed("T6", START);
    let launched = json!({"role": "planner", "session": "aaaa0007"});
    ledger.event("T7", "launch", START, &launched);
    ledger.closed("T7", START);
    ledger.ready("a-merged", 2, "S", &["T1 merged"]);
    ledger.ready("b-unmerged", 2, "S", &["T3 merged"]);
    ledger.ready("c-part-merged", 2, "S", &["T2 merged"]);
    ledger.ready("d-phase-met", 2, "S", &["T2 phase 1 merged"]);
    ledger.ready("e-phase-unmet", 2, "S", &["T2 phase 2 merged"]);
    ledger.ready("f-phase-whole", 2, "S", &["T1 phase 4 merged"]);
    ledger.ready("g-closed", 2, "S", &["T4 closed"]);
    ledger.ready("h-open", 2, "S", &["T3 closed"]);
    ledger.ready("i-today", 2, "S", &["2026-11-13"]);
    ledger.ready("j-tomorrow", 2, "S", &["2026-11-14"]);
    ledger.ready("k-left", 2, "S", &["gone"]);
    ledger.ready("l-still", 2, "S", &["a-merged"]);
    ledger.ready(
        "m-all",
        2,
        "S",
        &["T1 merged", "T4 closed", "2026-11-12", "gone"],
    );
    ledger.ready("n-merges-none", 2, "S", &["T6 merged"]);
    ledger.ready("o-no-path", 2, "S", &["T7 merged"]);
    let view = ledger.view();
    assert_eq!(
        names(&view.ready),
        [
            "a-merged",
            "d-phase-met",
            "f-phase-whole",
            "g-closed",
            "i-today",
            "k-left",
            "m-all",
            "n-merges-none"
        ]
    );
    let waiting: Vec<(&str, String)> = view
        .waiting
        .iter()
        .map(|item| (item.id.as_str(), item.reasons.join(", ")))
        .collect();
    assert_eq!(
        waiting,
        [
            ("b-unmerged", "T3 merged"),
            ("c-part-merged", "T2 merged"),
            ("e-phase-unmet", "T2 phase 2 merged"),
            ("h-open", "T3 closed"),
            ("j-tomorrow", "2026-11-14"),
            ("l-still", "a-merged"),
            ("o-no-path", "T7 merged"),
        ]
        .map(|(proposal, reason)| (proposal, reason.to_owned()))
    );
    assert_eq!(view.problems, []);

    ledger.outside.now = at("2026-11-14T00:00:00Z");
    assert_eq!(ledger.item("j-tomorrow").readiness, Readiness::Ready);
}

#[test]
fn after_a_merge_later_than_a_time_holds_with_a_later_merge_or_a_closed_task() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1", "T2", "T3", "T4"]);
    ledger.merged("T1", "2026-11-01T00:00:00Z", &json!([2]));
    ledger.merged("T2", "2026-11-05T00:00:00Z", &json!([2]));
    ledger.merged("T3", "2026-11-01T00:00:00Z", &json!([2]));
    ledger.merged("T3", "2026-11-10T00:00:00Z", &json!([]));
    ledger.closed("T4", START);
    for (proposal, task) in [("a-before", "T1"), ("b-at", "T2"), ("c-later", "T3")] {
        let after = format!("{task} merged after 2026-11-05T00:00:00Z");
        ledger.ready(proposal, 2, "S", &[&after]);
    }
    ledger.ready(
        "d-closed",
        2,
        "S",
        &["T4 merged after 2026-11-05T00:00:00Z"],
    );
    let view = ledger.view();
    assert_eq!(names(&view.ready), ["c-later", "d-closed"]);
    assert_eq!(names(&view.waiting), ["a-before", "b-at"]);
    assert_eq!(
        view.waiting[0].reasons,
        ["T1 merged after 2026-11-05T00:00:00Z"]
    );
    assert_eq!(view.problems, []);

    for (proposal, task) in [("e-own-phase", "T1"), ("f-two-later", "T3")] {
        let after = format!("{task} merged after 2026-10-31T00:00:00Z");
        ledger.ready(proposal, 2, "S", &[&after]);
    }
    for proposal in ["e-own-phase", "f-two-later"] {
        let item = ledger.item(proposal);
        assert_eq!(item.readiness, Readiness::Ready, "{proposal}");
        assert_eq!(item.free_since, "2026-11-01T00:00:00Z", "{proposal}");
    }
}

#[test]
fn a_taken_proposal_leaves_the_queue_with_its_taker() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1"]);
    ledger.ready("carried", 2, "S", &[]);
    ledger.queued("taker", &json!({"takes": ["carried"]}));
    ledger.ready("later", 2, "S", &["carried"]);
    ledger.open("taker", "T1");
    assert_eq!(ledger.item("carried").readiness, Readiness::Taken);
    assert_eq!(ledger.item("later").readiness, Readiness::Waiting);

    ledger.merged("T1", START, &json!([]));
    let view = ledger.view();
    assert_eq!(names(&view.ready), ["later"]);
    assert_eq!(view.items().count(), 1);
    let left: Vec<&str> = view.left.keys().map(ProposalId::as_str).collect();
    assert_eq!(left, ["carried", "taker"]);
}

#[test]
fn a_taken_proposal_stays_while_another_standing_proposal_takes_it_or_another_task_opened_it() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T6", "T7"]);
    for proposal in ["a", "b", "c"] {
        ledger.ready(proposal, 2, "S", &[]);
    }
    ledger.open("c", "T7");
    ledger.queued("bundle", &json!({"takes": ["a", "b", "c"]}));
    ledger.queued("second", &json!({"takes": ["b"]}));
    ledger.open("bundle", "T5");
    ledger.open("second", "T6");

    ledger.merged("T5", START, &json!([]));
    let view = ledger.view();
    let left: Vec<&str> = view.left.keys().map(ProposalId::as_str).collect();
    assert_eq!(left, ["a", "bundle"]);
    assert_eq!(names(&view.taken), ["b"]);
    let mut opened = names(&view.opened);
    opened.sort_unstable();
    assert_eq!(opened, ["c", "second"]);
}

#[test]
fn a_phase_of_two_repositories_is_merged_once_no_pr_of_the_task_is_open() {
    let (other, own) = (
        "https://github.com/owner/other/pull/2",
        "https://github.com/owner/proj/pull/3",
    );
    let mut ledger = Ledger::new();
    ledger.opened(&["T5"]);
    ledger.event("T5", "pr", START, &json!({"url": other, "head": "aaa1111"}));
    ledger.event("T5", "pr", START, &json!({"url": own, "head": "bbb2222"}));
    ledger.ready("a-phase", 2, "S", &["T5 phase 1 merged"]);
    ledger.event(
        "T5",
        "merged",
        START,
        &json!({"project": "other", "url": other, "phases_left": [2]}),
    );
    assert_eq!(ledger.item("a-phase").readiness, Readiness::Waiting);
    ledger.event(
        "T5",
        "merged",
        START,
        &json!({"project": "proj", "url": own, "phases_left": [2]}),
    );
    assert_eq!(ledger.item("a-phase").readiness, Readiness::Ready);
}

#[test]
fn a_merge_with_no_phases_left_that_a_launch_or_a_merged_part_follows_is_not_whole() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1", "T2", "T3"]);
    ledger.merged("T1", START, &Value::Null);
    ledger.merged("T2", START, &Value::Null);
    ledger.event(
        "T2",
        "launch",
        START,
        &json!({"role": "builder", "session": "b2"}),
    );
    ledger.merged("T3", START, &Value::Null);
    ledger.merged("T3", START, &json!([3]));
    for (proposal, task) in [("a-done", "T1"), ("b-going", "T2"), ("c-part", "T3")] {
        ledger.ready(proposal, 2, "S", &[]);
        ledger.open(proposal, task);
    }
    ledger.ready("d-whole", 2, "S", &["T1 merged"]);
    ledger.ready("e-going", 2, "S", &["T2 merged"]);
    ledger.ready("f-part", 2, "S", &["T3 merged"]);
    ledger.ready("g-phase-met", 2, "S", &["T3 phase 2 merged"]);
    ledger.ready("h-phase-left", 2, "S", &["T3 phase 3 merged"]);
    ledger.ready("i-phase-unknown", 2, "S", &["T2 phase 2 merged"]);
    ledger.ready("j-phase-whole", 2, "S", &["T1 phase 2 merged"]);
    let view = ledger.view();
    assert_eq!(
        names(&view.ready),
        ["d-whole", "g-phase-met", "j-phase-whole"]
    );
    assert_eq!(
        names(&view.waiting),
        ["e-going", "f-part", "h-phase-left", "i-phase-unknown"]
    );
    assert_eq!(names(&view.opened), ["b-going", "c-part"]);
    assert!(view.left.contains_key(&id("a-done")));
}

#[test]
fn a_task_closed_after_a_whole_merge_is_merged_and_one_closed_after_a_part_is_not() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1", "T2", "T3"]);
    ledger.merged("T1", START, &json!([]));
    ledger.event(
        "T1",
        "pr",
        "2026-01-01T00:01:00Z",
        &json!({"url": "https://github.com/owner/proj/pull/2"}),
    );
    ledger.merged("T2", START, &json!([]));
    ledger.event(
        "T2",
        "launch",
        "2026-01-01T00:01:00Z",
        &json!({"role": "builder", "session": "b2"}),
    );
    ledger.merged("T3", START, &json!([2]));
    for closed in ["T1", "T2", "T3"] {
        ledger.closed(closed, "2026-01-01T00:02:00Z");
    }
    ledger.ready("a-after-pr", 2, "S", &["T1 merged"]);
    ledger.ready("b-after-launch", 2, "S", &["T2 merged"]);
    ledger.ready("c-after-part", 2, "S", &["T3 merged"]);
    let view = ledger.view();
    assert_eq!(names(&view.ready), ["a-after-pr", "b-after-launch"]);
    assert_eq!(names(&view.waiting), ["c-after-part"]);
}

#[test]
fn each_malformed_field_is_a_problem_and_its_proposal_unranked() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5"]);
    ledger.ready("node-pin", 2, "S", &[]);
    ledger.queued("d-values", &json!({"project": "nope", "priority": 5}));
    ledger.ready(
        "e-after",
        2,
        "S",
        &[
            "T99 merged",
            "T5 phase 0 merged",
            "T5 merged soon",
            "T5 merged after 2026-11-05",
            "2026-02-30",
            "nowhere",
        ],
    );
    ledger.queued("f-links", &json!({"from": ["T98"]}));
    ledger.open("f-links", "T97");
    ledger.queued(
        "g-takes",
        &json!({"takes": ["nowhere", "g-takes", "h-taker", "i-built"]}),
    );
    ledger.queued("h-taker", &json!({"takes": ["node-pin"]}));
    ledger.ready("i-built", 2, "S", &[]);
    ledger.open("i-built", "T5");
    ledger.queued("j-empty", &json!({"summary": ""}));
    ledger.queued(
        "k-lines",
        &json!({"summary": "a\nb", "waits": "c\nd", "guarded": "e\nf"}),
    );
    let malformed = "is not T<n> merged, T<n> merged after <ts>, T<n> phase <k> merged, T<n> closed, a YYYY-MM-DD date or a proposal's id";
    assert_eq!(
        ledger.problems(),
        [
            "d-values: project \"nope\" is not in projects.toml".to_owned(),
            "d-values: priority 5 is not 1, 2, 3 or 4".to_owned(),
            "e-after: after names T99, which the ledger does not hold".to_owned(),
            format!("e-after: after \"T5 phase 0 merged\" {malformed}"),
            format!("e-after: after \"T5 merged soon\" {malformed}"),
            format!("e-after: after \"T5 merged after 2026-11-05\" {malformed}"),
            format!("e-after: after \"2026-02-30\" {malformed}"),
            "e-after: after names nowhere, which was never proposed".to_owned(),
            "f-links: from names T98, which the ledger does not hold".to_owned(),
            "f-links: opened names T97, which was never opened".to_owned(),
            "g-takes: takes nowhere, which is not queued".to_owned(),
            "g-takes: takes itself".to_owned(),
            "g-takes: takes h-taker, which takes others".to_owned(),
            "g-takes: takes i-built, which T5 opened".to_owned(),
            "j-empty: its summary is empty".to_owned(),
            "k-lines: its summary is more than one line".to_owned(),
            "k-lines: its waits is more than one line".to_owned(),
            "k-lines: its guarded is more than one line".to_owned(),
        ]
    );
    assert_eq!(
        names(&ledger.view().unranked),
        [
            "d-values", "e-after", "f-links", "g-takes", "j-empty", "k-lines"
        ]
    );
}

#[test]
fn after_a_proposal_that_was_dropped_or_expired_is_a_problem() {
    let mut ledger = Ledger::new();
    ledger.propose("dropped", &json!({}));
    ledger.propose("expired", &json!({}));
    ledger.event(
        "team",
        "proposal-dropped",
        START,
        &json!({"proposal": "dropped", "reason": "no need"}),
    );
    ledger.event(
        "team",
        "proposal-expired",
        START,
        &json!({"proposal": "expired"}),
    );
    ledger.ready("later", 2, "S", &["dropped", "expired"]);
    assert_eq!(
        ledger.problems(),
        [
            "later: after names dropped, which was dropped",
            "later: after names expired, which has expired"
        ]
    );
    assert_eq!(ledger.view().items().count(), 1);
}

#[test]
fn a_finished_one_the_view_still_lists_after_900_seconds_is_a_problem_and_in_its_grace_is_none() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T7", "T8"]);
    ledger.task_of("T6", "research");
    for (proposal, task) in [
        ("a-merged", "T5"),
        ("b-closed", "T6"),
        ("c-part", "T7"),
        ("d-grace", "T8"),
    ] {
        ledger.ready(proposal, 2, "S", &[]);
        ledger.open(proposal, task);
    }
    ledger.outside.listed = listed(&ledger.view().text());
    ledger.merged("T5", START, &json!([]));
    ledger.closed("T6", "2026-01-02T03:04:05Z");
    ledger.merged("T7", START, &json!([2]));
    ledger.merged("T8", "2026-11-13T11:45:00Z", &json!([]));
    let stale = [
        "a-merged: T5 merged at 2026-01-01T00:00:00Z but tasks/queue.md still lists it; teamd rewrites it at each heartbeat mark",
        "b-closed: T6 closed at 2026-01-02T03:04:05Z but tasks/queue.md still lists it; teamd rewrites it at each heartbeat mark",
    ];
    assert_eq!(ledger.problems(), stale);
    assert_eq!(names(&ledger.view().opened), ["c-part"]);

    ledger.outside.now = at("2026-11-13T12:00:01Z");
    assert_eq!(ledger.problems().len(), 3);
    ledger.outside.listed = listed(&ledger.view().text());
    assert_eq!(ledger.problems(), Vec::<String>::new());
}

#[test]
fn an_opened_one_whose_task_closed_with_no_whole_merge_stays_a_problem() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5"]);
    ledger.ready("a-part", 2, "S", &[]);
    ledger.open("a-part", "T5");
    ledger.merged("T5", START, &json!([2]));
    ledger.closed("T5", "2026-01-02T00:00:00Z");
    assert_eq!(
        ledger.problems(),
        [
            "a-part: opened names T5, which closed at 2026-01-02T00:00:00Z with no whole merge: drop it with team queue drop a-part --reason <text>, then propose its work again under a new id"
        ]
    );
    assert_eq!(names(&ledger.view().unranked), ["a-part"]);
}

#[test]
fn a_proposal_two_open_tasks_plans_cite_is_a_problem() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T2", "T5", "T10"]);
    ledger.ready("drill", 2, "S", &[]);
    ledger.cites("T5", &["drill"]);
    assert_eq!(ledger.problems(), Vec::<String>::new());
    ledger.cites("T2", &["drill"]);
    let said = |plans: &str| {
        format!(
            "drill: cited by {plans} plans: link it to one with team queue take and give the other --part"
        )
    };
    assert_eq!(ledger.problems(), [said("T2's and T5's")]);
    assert_eq!(names(&ledger.view().unranked), ["drill"]);
    ledger.cites("T10", &["drill", "drill"]);
    assert_eq!(ledger.problems(), [said("T2's, T5's and T10's")]);
    assert_eq!(ledger.item("drill").citing, ["T2", "T5", "T10"].map(task));
}

#[test]
fn a_cite_counts_only_from_an_open_task_of_its_project_that_its_from_does_not_name() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T2", "T5", "T6"]);
    ledger.closed("T6", START);
    ledger.queued("notes", &json!({"from": ["T2"]}));
    ledger.queued("elsewhere", &json!({"project": "other"}));
    for task in ["T2", "T5", "T6", "T7"] {
        ledger.cites(task, &["notes", "elsewhere"]);
    }
    assert_eq!(ledger.problems(), Vec::<String>::new());
    assert_eq!(ledger.item("notes").citing, [task("T5")]);
    assert_eq!(ledger.item("elsewhere").citing, []);

    ledger.event(
        "T2",
        "worktree-added",
        START,
        &json!({"project": "other", "worktree": "/w/other", "branch": "feat/T2-x", "base": "dev", "base_sha": "0".repeat(40)}),
    );
    assert_eq!(ledger.item("elsewhere").citing, [task("T2")]);
}

#[test]
fn two_plans_citing_one_that_waits_is_taken_or_opened_is_no_problem() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T2", "T5"]);
    ledger.queued("ideas", &json!({"waits": "each idea's own incident"}));
    ledger.ready("later", 2, "S", &["T5 merged"]);
    ledger.ready("carried", 2, "S", &[]);
    ledger.queued("bundle", &json!({"takes": ["carried"]}));
    ledger.ready("built", 2, "S", &[]);
    ledger.open("built", "T5");
    for task in ["T2", "T5"] {
        ledger.cites(task, &["ideas", "later", "carried", "built"]);
    }
    assert_eq!(ledger.problems(), Vec::<String>::new());
}

#[test]
fn a_plan_cites_by_its_from_the_queue_line_alone_in_its_new_and_its_old_form() {
    let plan = "# T5 plan

## Why

From the queue: `cache-plans`: read each plan once
From the queue: `tasks/queued/bootstrap-drill.md`: drill the bootstrap

## Scope

- It lands before tasks/queued/node-pin.md and `node-pin`.
- The queue's line, From the queue: `node-pin`, quoted mid-line.
 From the queue: `node-pin`: indented
- From the queue: `node-pin`: a list item
From the queue: node-pin: no code span
From the queue: `tasks/queued/node-pin`: a file with no ending
From the queue: `Not An Id`: no id
From the queue: `node-pin

## Not in scope

- `tasks/queued/node-pin.md`, which a later task builds.
";
    assert_eq!(cited(plan), ["cache-plans", "bootstrap-drill"].map(id));
}

#[test]
fn the_registry_unread_is_one_problem_of_no_proposal_and_no_project_is_checked() {
    let mut ledger = Ledger::new();
    ledger.queued("a-one", &json!({"project": "nope"}));
    ledger.outside.projects = Err("projects.toml is not there".to_owned());
    assert_eq!(
        ledger.problems(),
        ["projects not checked: projects.toml is not there"]
    );
    assert_eq!(names(&ledger.view().ready), ["a-one"]);
}

#[test]
fn a_proposed_one_waits_on_what_approves_it_and_is_never_ready() {
    let mut ledger = Ledger::new();
    let kinds = ["review-notes", "rule", "work", "redesign"];
    for kind in kinds {
        ledger.propose(&format!("a-{kind}"), &json!({"kind": kind}));
    }
    let view = ledger.view();
    assert_eq!(names(&view.ready), Vec::<&str>::new());
    let reasons = kinds.map(|kind| ledger.item(&format!("a-{kind}")).reasons.join(", "));
    assert_eq!(
        reasons,
        [
            "the next architecture review's triage",
            "the next memory review",
            "its approval",
            "its approval"
        ]
    );
    ledger.approve("a-review-notes");
    assert_eq!(names(&ledger.view().ready), ["a-review-notes"]);
}

#[test]
fn a_held_note_says_who_triages_its_projects_notes() {
    let mut ledger = Ledger::new();
    if let Ok(projects) = &mut ledger.outside.projects {
        projects.insert("looked".to_owned(), Triage::Notes);
    }
    let projects = ["proj", "looked", "other"];
    for project in projects {
        ledger.propose(
            &format!("a-{project}"),
            &json!({"kind": "review-notes", "project": project}),
        );
    }
    let reasons = projects.map(|project| ledger.item(&format!("a-{project}")).reasons.join(", "));
    assert_eq!(
        reasons,
        [
            "the next architecture review's triage",
            "the next notes look",
            "a triage: other sets neither notes_look nor design_watch",
        ]
    );
    ledger.outside.projects = Err("projects.toml is not there".to_owned());
    assert_eq!(ledger.item("a-looked").reasons, ["its triage"]);
}

#[test]
fn a_notes_look_projects_held_notes_are_left_to_the_look_and_anothers_are_still_named() {
    let mut ledger = Ledger::new();
    if let Ok(projects) = &mut ledger.outside.projects {
        projects.insert("looked".to_owned(), Triage::Notes);
    }
    ledger.propose(
        "a-looked",
        &json!({"kind": "review-notes", "project": "looked"}),
    );
    assert_eq!(ledger.found(), Vec::<String>::new());

    ledger.propose("b-designed", &json!({"kind": "review-notes"}));
    ledger.propose(
        "c-redesign",
        &json!({"kind": "redesign", "project": "looked"}),
    );
    assert_eq!(
        ledger.found(),
        [
            "triage-unowned:review-notes",
            "triage-unowned:redesign",
            "approvals-waiting"
        ]
    );
    let text = ledger.text_of("triage-unowned:review-notes");
    assert!(text.contains("b-designed"), "{text}");
    assert!(!text.contains("a-looked"), "{text}");
}

#[test]
fn a_waits_age_is_from_the_event_that_set_it_and_never_in_the_view() {
    let mut ledger = Ledger::new();
    ledger.queued("a-kept", &json!({"waits": "Daniel's word"}));
    ledger.queued("b-changed", &json!({"waits": "the vendor's reply"}));
    ledger.queued("c-cleared", &json!({"waits": "the vendor's reply"}));
    ledger.amend(
        "a-kept",
        "2026-11-10T12:00:00Z",
        &json!({"summary": "reworded", "waits": "Daniel's word"}),
    );
    ledger.amend(
        "b-changed",
        "2026-11-10T12:00:01Z",
        &json!({"waits": "the vendor's second reply"}),
    );
    ledger.amend("c-cleared", "2026-11-10T12:00:00Z", &json!({"waits": ""}));
    let days = |ledger: &Ledger, proposal: &str| {
        ledger.item(proposal).waits.map(|wait| {
            (
                wait.since.as_str().to_owned(),
                wait.days(ledger.outside.now),
            )
        })
    };
    assert_eq!(days(&ledger, "a-kept"), Some((START.to_owned(), 316)));
    assert_eq!(
        days(&ledger, "b-changed"),
        Some(("2026-11-10T12:00:01Z".to_owned(), 2))
    );
    assert_eq!(days(&ledger, "c-cleared"), None);
    let text = ledger.view().text();
    ledger.outside.now = at("2026-12-25T00:00:00Z");
    assert_eq!(ledger.view().text(), text);
}

#[test]
fn an_amendment_changes_only_the_fields_it_names_and_an_empty_one_clears() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T7"]);
    ledger.queued(
        "a-one",
        &json!({"after": ["T7 merged"], "from": ["T7"], "guarded": "ci", "alone": true}),
    );
    ledger.amend("a-one", START, &json!({"priority": 1, "size": "L"}));
    assert_eq!(
        ledger.sections(),
        "\n## Waiting\n\n- a-one (proj, priority 1, L, guarded: ci, alone): a-one; waits for T7 merged\n"
    );
    ledger.amend(
        "a-one",
        START,
        &json!({"after": [], "from": [], "guarded": "", "alone": false, "project": "other", "summary": "new"}),
    );
    assert_eq!(
        ledger.sections(),
        "\n## Ready, ranked\n\n1. a-one (other, priority 1, L): new\n"
    );
    assert_eq!(ledger.item("a-one").from, []);
    ledger.amend("a-one", START, &json!({"waits": "Daniel's word"}));
    assert_eq!(ledger.item("a-one").readiness, Readiness::Waiting);
    ledger.amend("a-one", START, &json!({"waits": ""}));
    assert_eq!(ledger.item("a-one").readiness, Readiness::Ready);
    ledger.queued("b-two", &json!({"waits": ""}));
    assert_eq!(ledger.item("b-two").readiness, Readiness::Ready);
}

#[test]
fn a_proposals_path_is_carried_shown_amended_and_cleared_by_an_empty_one() {
    let mut ledger = Ledger::new();
    ledger.queued("a-one", &json!({"path": "research", "guarded": "ci"}));
    assert_eq!(ledger.item("a-one").path.as_deref(), Some("research"));
    assert_eq!(
        ledger.sections(),
        "\n## Ready, ranked\n\n1. a-one (proj, priority 2, S, path: research, guarded: ci): a-one\n"
    );
    ledger.amend("a-one", START, &json!({"priority": 1}));
    assert_eq!(ledger.item("a-one").path.as_deref(), Some("research"));
    ledger.amend("a-one", START, &json!({"path": "feature"}));
    assert_eq!(ledger.item("a-one").path.as_deref(), Some("feature"));
    ledger.amend("a-one", START, &json!({"path": ""}));
    assert_eq!(ledger.item("a-one").path, None);
    ledger.queued("b-two", &json!({}));
    assert_eq!(ledger.item("b-two").path, None);
}

#[test]
fn a_body_changed_by_hand_or_gone_is_a_problem_of_its_proposal_and_any_other_of_none() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5"]);
    for proposal in ["a-changed", "b-gone", "c-built", "d-amended"] {
        ledger.ready(proposal, 2, "S", &[]);
    }
    ledger.open("c-built", "T5");
    let newer = BodyHash::of(b"newer");
    ledger.amend("d-amended", START, &json!({"body": newer}));
    let holds = BodyHash::of(b"other");
    let changed = |proposal: &str| Changed {
        named: body_of(proposal),
        holds: holds.clone(),
    };
    ledger.outside.store = Store {
        whole: HashSet::from([newer]),
        changed: vec![changed("a-changed"), changed("d-amended")],
    };
    let said = |proposal: &str| {
        format!(
            "proposals/{}.md was changed by hand: its bytes hash to {holds}",
            body_of(proposal)
        )
    };
    assert_eq!(
        ledger.problems(),
        [
            said("d-amended"),
            format!("a-changed: {}", said("a-changed")),
            format!("b-gone: proposals/{}.md is missing", body_of("b-gone")),
        ]
    );
    let view = ledger.view();
    assert_eq!(names(&view.unranked), ["a-changed", "b-gone"]);
    assert_eq!(names(&view.ready), ["d-amended"]);
    assert_eq!(names(&view.opened), ["c-built"]);
}

#[test]
fn a_line_the_table_refuses_changes_no_proposal_yet_its_body_stays_named() {
    let mut ledger = Ledger::new();
    ledger.propose("a-one", &json!({}));
    let refused = BodyHash::of(b"refused");
    ledger.event(
        "team",
        "proposal-proposed",
        START,
        &json!({
            "proposal": "a-one", "kind": "work", "project": "other", "summary": "again",
            "priority": 1, "size": "L", "body": refused,
        }),
    );
    assert_eq!(ledger.refused(), 1);
    assert!(ledger.replay.queue.named().contains(&refused));
    let view = queue::view(&ledger.replay, &ledger.outside);
    assert_eq!(view.waiting[0].project, "proj");
    assert_eq!(view.waiting[0].body, body_of("a-one"));
}

#[test]
fn the_open_tasks_are_those_whose_plans_may_cite() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T2", "T5"]);
    ledger.closed("T5", START);
    ledger.propose("a-one", &json!({}));
    assert_eq!(open_tasks(&ledger.replay), [task("T2")]);
}

#[test]
fn the_causes_that_free_the_room_are_each_wait_on_daniel_in_the_lifecycle_table_and_outside() {
    let table: Value =
        serde_json::from_str(&team_model::lifecycle::lifecycle_json()).expect("the table's JSON");
    let mut waits: Vec<String> = table["causes"]
        .as_object()
        .expect("the causes")
        .iter()
        .filter(|(cause, row)| row["class"] == "wait:daniel" || *cause == "outside")
        .map(|(cause, _)| cause.clone())
        .collect();
    waits.sort();
    let mut freeing: Vec<String> = OFF_TEAM
        .iter()
        .map(|cause| cause.name().to_owned())
        .collect();
    freeing.sort();
    assert_eq!(freeing, waits);
}

#[test]
fn an_approved_fact_or_rule_is_filed_and_leaves_the_queue_while_a_proposed_one_waits() {
    let mut ledger = Ledger::new();
    for kind in ["fact", "rule"] {
        ledger.propose(&format!("a-{kind}"), &json!({"kind": kind}));
        ledger.propose(&format!("filed-{kind}"), &json!({"kind": kind}));
        ledger.approve(&format!("filed-{kind}"));
    }
    ledger.ready("later", 2, "S", &["filed-fact"]);
    let view = ledger.view();
    let mut listed: Vec<&str> = view.items().map(|item| item.id.as_str()).collect();
    listed.sort_unstable();
    assert_eq!(listed, ["a-fact", "a-rule", "later"]);
    assert_eq!(
        ledger.problems(),
        ["later: after names filed-fact, which was filed as a memory"]
    );
    assert_eq!(ledger.item("a-fact").reasons, ["its approval"]);
}

#[test]
fn the_queue_tells_a_proposals_project_and_from_and_a_tasks_opened_project() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T7"]);
    ledger.event(
        "T7",
        "worktree-added",
        START,
        &json!({"project": "other", "worktree": "/w/T7-other", "branch": "feat/T7-x"}),
    );
    ledger.propose(
        "a-fact",
        &json!({"kind": "fact", "project": "other", "from": ["T7"]}),
    );
    let queue = &ledger.replay.queue;
    assert_eq!(queue.project(&id("a-fact")), Some("other"));
    assert_eq!(queue.summary(&id("a-fact")), Some("a-fact"));
    assert_eq!(queue.summary(&id("none")), None);
    assert_eq!(queue.from(&id("a-fact")), [task("T7")]);
    assert_eq!(queue.project(&id("none")), None);
    assert_eq!(queue.from(&id("none")), Vec::<TaskId>::new());
    assert_eq!(queue.opened_project("T7"), Some("proj"));
    assert_eq!(queue.opened_project("T8"), None);
}

#[test]
fn a_tasks_archive_folders_are_named_by_its_worktrees_projects_and_tickets() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T7"]);
    for (project, ticket) in [
        ("proj", "03"),
        ("other", ""),
        ("other", "04"),
        ("proj", "03"),
    ] {
        let mut fields = json!({"project": project, "worktree": "/w/x", "branch": "feat/T7-x"});
        if !ticket.is_empty() {
            fields["ticket"] = json!(ticket);
        }
        ledger.event("T7", "worktree-added", START, &fields);
    }
    assert_eq!(
        ledger.replay.queue.archives("T7"),
        [
            ("scratch".to_owned(), "proj".to_owned()),
            ("scratch--03".to_owned(), "proj".to_owned()),
            ("scratch-other".to_owned(), "other".to_owned()),
            ("scratch-other--04".to_owned(), "other".to_owned()),
        ]
    );
    assert_eq!(ledger.replay.queue.archives("T8"), Vec::new());
}

#[test]
fn a_closed_task_of_a_merging_path_with_no_whole_merge_is_unbuilt_and_any_other_path_never() {
    let mut ledger = Ledger::new();
    for (task, path) in [
        ("T1", "feature"),
        ("T2", "bug"),
        ("T3", "small"),
        ("T4", "research"),
        ("T5", "retro"),
        ("T6", "architecture"),
        ("T7", "topic"),
        ("T8", "memory-review"),
        ("T9", "queue-audit"),
    ] {
        ledger.task_of(task, path);
        ledger.closed(task, "2026-01-02T00:00:00Z");
    }
    let unbuilt = |task: &str| queue::unbuilt(&ledger.replay, task);
    for merging in ["T1", "T2", "T3"] {
        assert_eq!(unbuilt(merging), Some("2026-01-02T00:00:00Z"), "{merging}");
    }
    for other in ["T4", "T5", "T6", "T7", "T8", "T9"] {
        assert_eq!(unbuilt(other), None, "{other}");
    }
}

fn never(item: &Item) -> Vec<(String, bool, bool)> {
    item.after
        .iter()
        .map(|after| (after.condition.clone(), after.met, after.never))
        .collect()
}

fn named(item: &Item) -> Vec<(String, &'static str, Option<&'static str>)> {
    item.named
        .iter()
        .map(|named| (named.text.clone(), named.kind, named.state))
        .collect()
}

fn entry(
    text: &str,
    kind: &'static str,
    state: Option<&'static str>,
) -> (String, &'static str, Option<&'static str>) {
    (text.to_owned(), kind, state)
}

#[test]
fn an_after_on_a_task_closed_with_no_whole_merge_or_on_a_dropped_proposal_can_never_be_met() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1", "T2", "T4"]);
    ledger.task_of("T3", "research");
    ledger.closed("T1", "2026-02-01T00:00:00Z");
    ledger.closed("T3", "2026-02-01T00:00:00Z");
    ledger.merged("T2", "2026-02-02T00:00:00Z", &Value::Null);
    ledger.propose("gone-one", &json!({}));
    ledger.event(
        "team",
        "proposal-dropped",
        START,
        &json!({"proposal": "gone-one", "reason": "no need"}),
    );
    ledger.propose("lapsed-one", &json!({}));
    ledger.event(
        "team",
        "proposal-expired",
        START,
        &json!({"proposal": "lapsed-one"}),
    );
    ledger.propose("live-one", &json!({}));
    ledger.ready(
        "later",
        2,
        "S",
        &[
            "T1 merged",
            "T1 phase 2 merged",
            "T1 closed",
            "T2 merged",
            "T3 merged",
            "T4 merged",
            "gone-one",
            "lapsed-one",
            "live-one",
            "2026-01-01",
            "nonsense",
        ],
    );
    assert_eq!(
        never(&ledger.item("later")),
        [
            ("T1 merged".to_owned(), false, true),
            ("T1 phase 2 merged".to_owned(), false, true),
            ("T1 closed".to_owned(), true, false),
            ("T2 merged".to_owned(), true, false),
            ("T3 merged".to_owned(), true, false),
            ("T4 merged".to_owned(), false, false),
            ("gone-one".to_owned(), false, true),
            ("lapsed-one".to_owned(), false, true),
            ("live-one".to_owned(), false, false),
            ("2026-01-01".to_owned(), true, false),
            ("nonsense".to_owned(), false, false),
        ]
    );
}

#[test]
fn a_met_phase_condition_is_never_never_when_its_task_later_closes_with_phases_left() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1"]);
    ledger.merged("T1", "2026-02-02T00:00:00Z", &json!([2]));
    ledger.closed("T1", "2026-02-03T00:00:00Z");
    ledger.ready("later", 2, "S", &["T1 phase 1 merged", "T1 phase 2 merged"]);
    assert_eq!(
        never(&ledger.item("later")),
        [
            ("T1 phase 1 merged".to_owned(), true, false),
            ("T1 phase 2 merged".to_owned(), false, true),
        ]
    );
}

#[test]
fn a_named_task_says_whether_its_path_builds_by_merging() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1"]);
    ledger.task_of("T3", "research");
    ledger.queued("own-id", &json!({"waits": "T1 and T3 and T99999"}));
    let merges: Vec<(String, bool)> = ledger
        .item("own-id")
        .named
        .iter()
        .map(|named| (named.text.clone(), named.merges))
        .collect();
    assert_eq!(
        merges,
        [
            ("T1".to_owned(), true),
            ("T3".to_owned(), false),
            ("T99999".to_owned(), true),
        ]
    );
}

#[test]
fn the_waits_text_names_tasks_dates_steps_and_daniel_in_text_order_each_once() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T1", "T2", "T4"]);
    ledger.task_of("T3", "research");
    ledger.closed("T3", "2026-02-01T00:00:00Z");
    ledger.closed("T4", "2026-02-01T00:00:00Z");
    ledger.merged("T2", "2026-02-02T00:00:00Z", &Value::Null);
    ledger.queued(
        "own-id",
        &json!({"waits": "T1 then T2's and T3, T4, T99999 and T1 again; 2026-11-13, 2026-12-01 and 2026-02-30; well-known, own-id; Step 5b but steps 6 and 8, step 7c, team; Daniel's word, Daniel"}),
    );
    assert_eq!(
        named(&ledger.item("own-id")),
        [
            entry("T1", "task", Some("open")),
            entry("T2", "task", Some("merged")),
            entry("T3", "task", Some("closed")),
            entry("T4", "task", Some("unbuilt")),
            entry("T99999", "task", Some("unknown")),
            entry("2026-11-13", "date", Some("past")),
            entry("2026-12-01", "date", Some("ahead")),
            entry("Step 5b", "step", None),
            entry("step 7c", "step", None),
            entry("Daniel", "daniel", None),
        ]
    );
}

#[test]
fn a_waits_text_naming_a_proposal_gives_its_state_and_never_the_items_own_id() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T6"]);
    ledger.merged("T6", "2026-02-02T00:00:00Z", &Value::Null);
    ledger.propose("prop-one", &json!({}));
    ledger.queued("appr-one", &json!({}));
    ledger.queued("open-one", &json!({}));
    ledger.open("open-one", "T5");
    ledger.queued("left-one", &json!({}));
    ledger.open("left-one", "T6");
    ledger.propose("gone-one", &json!({}));
    ledger.event(
        "team",
        "proposal-dropped",
        START,
        &json!({"proposal": "gone-one", "reason": "no need"}),
    );
    ledger.propose("lapsed-one", &json!({}));
    ledger.event(
        "team",
        "proposal-expired",
        START,
        &json!({"proposal": "lapsed-one"}),
    );
    ledger.queued(
        "own-id",
        &json!({"waits": "prop-one, appr-one and open-one, left-one.md; gone-one then lapsed-one, own-id, prop-one, unheld-id"}),
    );
    assert_eq!(
        named(&ledger.item("own-id")),
        [
            entry("prop-one", "proposal", Some("proposed")),
            entry("appr-one", "proposal", Some("approved")),
            entry("open-one", "proposal", Some("opened")),
            entry("left-one", "proposal", Some("left")),
            entry("gone-one", "proposal", Some("dropped")),
            entry("lapsed-one", "proposal", Some("expired")),
        ]
    );
}

#[test]
fn an_item_with_no_waits_text_names_nothing() {
    let mut ledger = Ledger::new();
    ledger.ready("plain-one", 2, "S", &["2026-01-01"]);
    assert_eq!(named(&ledger.item("plain-one")), []);
}

#[test]
fn a_proposed_proposal_expires_30_days_after_it_was_proposed_and_an_approved_one_never() {
    let mut ledger = Ledger::new();
    ledger.propose("prop-one", &json!({}));
    ledger.queued("appr-one", &json!({}));
    assert_eq!(
        ledger.item("prop-one").expires.as_deref(),
        Some("2026-01-31T00:00:00Z")
    );
    assert_eq!(ledger.item("appr-one").expires, None);
}

fn recorded(ledger: &mut Ledger, task: &str, review: &str, number: u64, proposal: &str) {
    ledger.event(
        task,
        "finding-recorded",
        "2026-11-10T00:00:00Z",
        &json!({
            "finding": format!("{task}/{review}/{number}"), "proposal": proposal,
            "note": "before", "design": false,
        }),
    );
}

#[test]
fn pending_findings_are_counted_with_the_first_expiry_by_the_proposal_holding_them() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T7", "T8"]);
    ledger.queued("notes-one", &json!({}));
    ledger.queued("notes-two", &json!({}));
    ledger.queued("notes-none", &json!({}));
    recorded(&mut ledger, "T7", "2026-11-05T10:00:00Z", 1, "notes-one");
    recorded(&mut ledger, "T7", "2026-11-05T10:00:00Z", 2, "notes-one");
    recorded(&mut ledger, "T8", "2026-11-02T08:00:00Z", 1, "notes-one");
    recorded(&mut ledger, "T8", "2026-11-09T08:00:00Z", 3, "notes-two");
    recorded(&mut ledger, "T8", "2026-11-09T08:00:00Z", 4, "notes-two");
    ledger.event(
        "T8",
        "finding-triaged",
        "2026-11-11T00:00:00Z",
        &json!({"finding": "T8/2026-11-09T08:00:00Z/4", "fate": "drop"}),
    );
    ledger.event(
        "T8",
        "finding-triaged",
        "2026-11-11T00:00:00Z",
        &json!({"finding": "T8/2026-11-09T08:00:00Z/3", "fate": "patch", "proposal": "notes-two"}),
    );
    let one = ledger.item("notes-one").findings.expect("findings pending");
    assert_eq!(one.pending, 3);
    assert_eq!(one.first, "2026-11-16T08:00:00Z");
    assert_eq!(ledger.item("notes-two").findings, None);
    assert_eq!(ledger.item("notes-none").findings, None);
}

fn step_row(step: &str, done_by: &str) -> StepRow {
    StepRow {
        step: step.to_owned(),
        done_by: done_by.to_owned(),
    }
}

impl Ledger {
    fn approve_at(&mut self, proposal: &str, ts: &str) {
        self.event(
            "team",
            "proposal-approved",
            ts,
            &json!({"proposal": proposal, "by": "rule"}),
        );
    }

    fn health(&self) -> Health {
        health(&self.view(), self.outside.now)
    }

    fn roots(&self) -> Vec<String> {
        self.health()
            .roots
            .iter()
            .map(|root| {
                let since = root.since.as_ref().map_or("-", |since| since.as_str());
                format!("{}: {} since {since}", root.target, root.proposals.len())
            })
            .collect()
    }

    fn found(&self) -> Vec<String> {
        self.health()
            .findings
            .iter()
            .map(|found| found.name())
            .collect()
    }

    fn text_of(&self, name: &str) -> String {
        self.health()
            .findings
            .iter()
            .find(|found| found.name() == name)
            .expect("the finding")
            .text
            .clone()
    }
}

#[test]
fn a_root_is_the_end_of_a_chain_of_waits_and_counts_the_approved_proposals_behind_it() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5"]);
    ledger.queued("first", &json!({"after": ["T5 merged"]}));
    ledger.queued("second", &json!({"after": ["first"]}));
    ledger.queued("by-words", &json!({"waits": "until T5 lands"}));
    ledger.propose("not-approved", &json!({"after": ["T5 merged"]}));
    ledger.queued("on-a-step", &json!({"waits": "Step 5b lands"}));
    ledger.queued("on-words", &json!({"waits": "the vendor answers"}));
    ledger.queued("on-a-day", &json!({"after": ["2026-12-24"]}));
    ledger.ready("free", 1, "S", &[]);
    assert_eq!(
        ledger.roots(),
        [
            format!("T5: 3 since {START}"),
            format!("step 5b: 1 since {START}"),
            format!("2026-12-24: 1 since {START}"),
            format!("\"the vendor answers\": 1 since {START}"),
        ]
    );
}

#[test]
fn a_landed_step_is_no_root_and_an_undone_one_raises_no_unowned_blocker() {
    let mut ledger = Ledger::new();
    ledger.queued("on-a-step", &json!({"waits": "step 5b"}));
    ledger.outside.steps = vec![step_row("5b", "-")];
    assert_eq!(ledger.roots(), [format!("step 5b: 1 since {START}")]);
    assert_eq!(ledger.found(), Vec::<String>::new());
    ledger.outside.steps = vec![step_row("5b", "T9")];
    assert_eq!(ledger.roots(), [format!("\"step 5b\": 1 since {START}")]);
}

#[test]
fn a_circle_of_waits_is_one_root() {
    let mut ledger = Ledger::new();
    ledger.queued("ring-a", &json!({"after": ["ring-b"]}));
    ledger.queued("ring-b", &json!({"after": ["ring-a"]}));
    ledger.queued("outside", &json!({"after": ["ring-b"]}));
    assert_eq!(ledger.roots(), [format!("ring-a: 3 since {START}")]);
    ledger.opened(&["T5"]);
    ledger.amend("ring-a", START, &json!({"after": ["ring-b", "T5 merged"]}));
    assert_eq!(
        ledger.roots(),
        ["T5", "ring-a"].map(|root| format!("{root}: 3 since {START}"))
    );
}

#[test]
fn an_opened_or_taken_blocker_gives_its_place_to_the_task_or_the_taker() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5"]);
    ledger.queued("opened", &json!({}));
    ledger.open("opened", "T5");
    ledger.queued("behind-opened", &json!({"after": ["opened"]}));
    ledger.queued("taken", &json!({}));
    ledger.queued("taker", &json!({"takes": ["taken"]}));
    ledger.queued("behind-taken", &json!({"after": ["taken"]}));
    assert_eq!(
        ledger.roots(),
        [
            format!("T5: 1 since {START}"),
            format!("taker: 1 since {START}"),
        ]
    );
}

#[test]
fn a_root_is_dated_from_the_earliest_wait_on_the_present_target() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T6"]);
    ledger.propose("early", &json!({"after": ["T5 merged"]}));
    ledger.approve_at("early", "2026-02-01T00:00:00Z");
    ledger.propose("late", &json!({"after": ["T5 merged"]}));
    ledger.approve_at("late", "2026-03-01T00:00:00Z");
    assert_eq!(ledger.roots(), ["T5: 2 since 2026-02-01T00:00:00Z"]);

    ledger.amend(
        "early",
        "2026-04-01T00:00:00Z",
        &json!({"after": ["T6 merged"]}),
    );
    assert_eq!(
        ledger.roots(),
        [
            "T5: 1 since 2026-03-01T00:00:00Z",
            "T6: 1 since 2026-04-01T00:00:00Z"
        ]
    );

    ledger.amend(
        "late",
        "2026-05-01T00:00:00Z",
        &json!({"after": [], "waits": "T5's second part, then we look"}),
    );
    assert_eq!(
        ledger.roots(),
        [
            "T5: 1 since 2026-03-01T00:00:00Z",
            "T6: 1 since 2026-04-01T00:00:00Z"
        ]
    );
}

#[test]
fn a_step_is_landed_when_its_done_by_cell_names_a_task() {
    let rows = vec![
        step_row("5a", "T768"),
        step_row("5b", "-"),
        step_row("7a", "T716, T800"),
    ];
    assert_eq!(step_state(&rows, "step 5b"), "not landed");
    assert_eq!(step_state(&rows, "Step 5A"), "landed");
    assert_eq!(step_state(&rows, "step 7a"), "landed");
    assert_eq!(step_state(&rows, "step 9"), "unknown");
    let words = vec![step_row("8a", "PT8"), step_row("8b", "(T8)")];
    assert_eq!(step_state(&words, "step 8a"), "not landed");
    assert_eq!(step_state(&words, "step 8b"), "landed");
}

#[test]
fn a_bare_step_is_landed_when_every_lettered_row_is() {
    let some = vec![
        step_row("5a", "T768"),
        step_row("5b", "-"),
        step_row("6", "-"),
    ];
    assert_eq!(step_state(&some, "step 5"), "not landed");
    let all = vec![
        step_row("5a", "T768"),
        step_row("5b", "T770"),
        step_row("6", "-"),
    ];
    assert_eq!(step_state(&all, "step 5"), "landed");
    assert_eq!(step_state(&all, "step 6"), "not landed");
}

#[test]
fn a_bare_step_with_no_lettered_row_reads_its_own_row() {
    let rows = vec![step_row("4", "T400"), step_row("5a", "T768")];
    assert_eq!(step_state(&rows, "step 4"), "landed");
    assert_eq!(step_state(&rows, "step 5"), "landed");
    assert_eq!(step_state(&[], "step 4"), "unknown");
}

#[test]
fn a_wait_the_queue_can_never_see_met_is_one_broken_wait_for_each_target() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T6", "T7"]);
    ledger.closed("T5", "2026-11-12T00:00:00Z");
    ledger.event(
        "T6",
        "pr",
        "2026-11-11T00:00:00Z",
        &json!({"url": "https://github.com/owner/proj/pull/1"}),
    );
    ledger.merged("T6", "2026-11-12T00:00:00Z", &json!([2]));
    ledger.closed("T6", "2026-11-12T01:00:00Z");
    ledger.merged("T7", "2026-11-12T00:00:00Z", &Value::Null);
    ledger.closed("T7", "2026-11-12T01:00:00Z");
    ledger.propose("gone", &json!({}));
    ledger.event(
        "team",
        "proposal-dropped",
        START,
        &json!({"proposal": "gone", "reason": "not wanted"}),
    );
    ledger.queued("on-unbuilt", &json!({"after": ["T5 merged"]}));
    ledger.queued("by-words", &json!({"waits": "until T5 lands"}));
    ledger.queued("on-parts-left", &json!({"after": ["T6 merged"]}));
    ledger.queued("on-the-whole", &json!({"after": ["T7 merged"]}));
    ledger.queued("on-dropped", &json!({"after": ["gone"]}));
    assert_eq!(
        ledger.found(),
        ["wait-broken:T5", "wait-broken:T6", "wait-broken:gone"]
    );
    assert_eq!(
        ledger.text_of("wait-broken:T5"),
        "queue: the queue cannot see the wait on T5 met: T5 closed and its whole plan never merged; \
         2 proposals wait on it: by-words, on-unbuilt; \
         next: change the wait with team queue amend or team queue ready"
    );
    assert_eq!(
        ledger.text_of("wait-broken:T6"),
        "queue: the queue cannot see the wait on T6 met: T6 closed and its whole plan never merged \
         (its pull request: https://github.com/owner/proj/pull/1); \
         1 proposal waits on it: on-parts-left; \
         next: change the wait with team queue amend or team queue ready"
    );
    assert_eq!(
        ledger.text_of("wait-broken:gone"),
        "queue: the queue cannot see the wait on gone met: gone was dropped or expired; \
         1 proposal waits on it: on-dropped; \
         next: change the wait with team queue amend or team queue ready"
    );
}

#[test]
fn a_blocker_is_unowned_48_hours_after_it_could_start() {
    for (approved, met, found) in [
        ("2026-11-11T12:00:00Z", None, true),
        ("2026-11-11T12:00:01Z", None, false),
        (START, Some("2026-11-11T12:00:00Z"), true),
        (START, Some("2026-11-11T12:00:01Z"), false),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened(&["T5"]);
        let after = if met.is_some() {
            json!(["T5 merged"])
        } else {
            json!([])
        };
        ledger.propose("root", &json!({"after": after}));
        ledger.approve_at("root", approved);
        if let Some(met) = met {
            ledger.merged("T5", met, &Value::Null);
        }
        ledger.queued("behind", &json!({"after": ["root"]}));
        ledger.queued("alone", &json!({}));
        let wanted: &[&str] = if found {
            &["blocker-unowned:root"]
        } else {
            &[]
        };
        assert_eq!(ledger.found(), wanted, "{approved} {met:?}");
    }
    let mut ledger = Ledger::new();
    ledger.queued("root", &json!({}));
    ledger.propose("behind", &json!({"after": ["root"]}));
    let amended = json!({"after": [], "waits": "", "priority": 1});
    ledger.amend("root", "2026-01-10T00:00:00Z", &amended);
    ledger.outside.now = at("2026-01-11T00:00:00Z");
    assert_eq!(
        ledger.text_of("blocker-unowned:root"),
        "queue: root could have started 10 days ago and has no task; \
         1 proposal waits on it: behind; next: team-open --queued root"
    );
}

#[test]
fn the_48_hours_start_again_when_a_blocker_is_let_go_mended_or_its_task_closes() {
    let early = "2026-11-11T12:00:00Z";
    let late = "2026-11-11T12:00:01Z";
    for (ts, wanted) in [(early, &["blocker-unowned:root"][..]), (late, &[])] {
        let behind = |ledger: &mut Ledger| ledger.queued("behind", &json!({"after": ["root"]}));

        for (kind, event, fields) in [
            ("work", "proposal-dropped", json!({"reason": "not wanted"})),
            ("work", "proposal-expired", json!({})),
            ("work", "proposal-amended", json!({"takes": []})),
            ("fact", "proposal-approved", json!({"by": "coordinator"})),
        ] {
            let mut ledger = Ledger::new();
            ledger.queued("root", &json!({}));
            ledger.propose("taker", &json!({"kind": kind, "takes": ["root"]}));
            if event == "proposal-amended" {
                ledger.approve("taker");
            }
            behind(&mut ledger);
            let mut fields = fields;
            fields["proposal"] = json!("taker");
            ledger.event("team", event, ts, &fields);
            assert_eq!(ledger.found(), wanted, "{event} of its taker at {ts}");
        }

        let mut ledger = Ledger::new();
        ledger.queued("root", &json!({"priority": 5}));
        behind(&mut ledger);
        ledger.amend("root", ts, &json!({"priority": 2}));
        assert_eq!(ledger.found(), wanted, "its priority mended at {ts}");

        let mut ledger = Ledger::new();
        ledger.task_of("T5", "research");
        ledger.merged("T5", START, &json!([2]));
        ledger.closed("T5", ts);
        ledger.queued("root", &json!({"after": ["T5 merged"]}));
        behind(&mut ledger);
        assert_eq!(ledger.found(), wanted, "its task closed at {ts}");
    }
}

#[test]
fn an_amend_that_mends_what_a_proposal_names_leaves_the_48_hours_as_they_were() {
    let late = "2026-11-11T12:00:01Z";
    for (broken, mended, wanted) in [
        (
            json!({"from": ["T404"]}),
            json!({"from": []}),
            &["blocker-unowned:root"][..],
        ),
        (
            json!({"takes": ["gone"]}),
            json!({"takes": []}),
            &["blocker-unowned:root"],
        ),
        (
            json!({"project": "nowhere"}),
            json!({"project": "proj"}),
            &["blocker-unowned:root"],
        ),
        (
            json!({"summary": "two\nlines"}),
            json!({"summary": "one line"}),
            &[],
        ),
        (
            json!({"guarded": "two\nlines"}),
            json!({"guarded": "one line"}),
            &[],
        ),
    ] {
        let mut ledger = Ledger::new();
        ledger.queued("root", &broken);
        ledger.queued("behind", &json!({"after": ["root"]}));
        ledger.amend("root", late, &mended);
        assert_eq!(ledger.found(), wanted, "{broken}");
    }
}

#[test]
fn a_blocker_is_idle_after_72_hours_with_no_event_of_its_own() {
    for (last, found) in [
        ("2026-11-10T12:00:00Z", true),
        ("2026-11-10T12:00:01Z", false),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened(&["T5", "T6"]);
        ledger.event("T5", "note", last, &json!({"text": "went on"}));
        ledger.queued("behind", &json!({"after": ["T5 merged"]}));
        let wanted: &[&str] = if found { &["blocker-idle:T5"] } else { &[] };
        assert_eq!(ledger.found(), wanted, "{last}");
        if found {
            assert_eq!(
                ledger.text_of("blocker-idle:T5"),
                "queue: T5 has had no event for 3 days; 1 proposal waits on it: behind; \
                 next: look at T5 and move it on"
            );
        }
    }
}

#[test]
fn an_idle_blocker_parked_on_daniel_is_exempt_and_a_stowed_one_is_looked_at_every_7_days() {
    for (cause, found) in [("daniel", false), ("outside", true)] {
        let mut ledger = Ledger::new();
        ledger.opened(&["T5"]);
        ledger.event(
            "T5",
            "waiting",
            "2026-09-01T00:00:00Z",
            &json!({"cause": cause, "on": "an answer"}),
        );
        ledger.queued("behind", &json!({"after": ["T5 merged"]}));
        assert_eq!(!ledger.found().is_empty(), found, "{cause}");
    }
    for (stowed, approved, found) in [
        ("2026-11-06T12:00:00Z", true, true),
        ("2026-11-06T12:00:01Z", true, false),
        ("2026-11-06T12:00:00Z", false, false),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened(&["T5"]);
        ledger.event(
            "T5",
            "stowed",
            stowed,
            &json!({"cause": "daniel", "roles": []}),
        );
        ledger.propose("behind", &json!({"after": ["T5 merged"]}));
        if approved {
            ledger.approve("behind");
        }
        assert_eq!(!ledger.found().is_empty(), found, "{stowed} {approved}");
        if found {
            assert_eq!(
                ledger.text_of("blocker-idle:T5"),
                "queue: T5 is stowed and has had no event for 7 days; \
                 1 proposal waits on it: behind; next: look at whether to resume T5"
            );
        }
    }
}

#[test]
fn a_kind_that_waits_on_a_triage_is_unowned_until_an_architecture_task_is_open() {
    let mut ledger = Ledger::new();
    ledger.propose("notes-one", &json!({"kind": "review-notes"}));
    ledger.propose("notes-two", &json!({"kind": "review-notes"}));
    ledger.propose("rule-one", &json!({"kind": "rule"}));
    ledger.propose("design-one", &json!({"kind": "redesign"}));
    ledger.queued("approved-rule", &json!({"kind": "rule"}));
    assert_eq!(
        ledger.found(),
        [
            "triage-unowned:review-notes",
            "triage-unowned:redesign",
            "approvals-waiting",
        ]
    );
    assert_eq!(
        ledger.text_of("triage-unowned:review-notes"),
        "queue: no triage task is open for the review-notes proposals; \
         2 proposals wait on one: notes-one, notes-two; \
         next: run the architecture-review skill"
    );
    ledger.task_of("T5", "architecture");
    assert_eq!(ledger.found(), ["approvals-waiting"]);
    ledger.closed("T5", "2026-02-01T00:00:00Z");
    assert_eq!(ledger.found().len(), 3);
}

#[test]
fn approvals_waiting_says_daniels_and_the_coordinators_apart() {
    let mut ledger = Ledger::new();
    ledger.task_of("T5", "architecture");
    ledger.propose("work-one", &json!({}));
    ledger.propose("design-one", &json!({"kind": "redesign"}));
    ledger.propose("fact-one", &json!({"kind": "fact"}));
    ledger.propose("notes-one", &json!({"kind": "review-notes"}));
    ledger.propose("held-too", &json!({"after": ["T5 closed"]}));
    ledger.propose("bad-one", &json!({"priority": 5}));
    ledger.queued("approved-one", &json!({}));
    let found: Vec<(Owner, String)> = ledger
        .health()
        .findings
        .into_iter()
        .filter(|found| found.kind == FindingKind::ApprovalsWaiting)
        .map(|found| (found.owner, found.text))
        .collect();
    assert_eq!(
        found,
        [
            (
                Owner::Daniel,
                "queue: 2 proposals wait on Daniel's approval: design-one, work-one; \
                 next: ask Daniel about each"
                    .to_owned()
            ),
            (
                Owner::Coordinator,
                "queue: 1 proposal waits on the coordinator's approval: fact-one; \
                 next: team queue approve or team queue drop"
                    .to_owned()
            ),
        ]
    );
}

#[test]
fn the_check_over_217_proposals_takes_under_50_ms() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T5", "T6"]);
    ledger.merged("T6", "2026-11-01T00:00:00Z", &json!(["the rest"]));
    for number in 0..217_u32 {
        let name = format!("item-{number}");
        let task = if number % 2 == 0 {
            "T5 closed"
        } else {
            "T6 merged"
        };
        let after = match number.checked_sub(1) {
            Some(before) => json!([format!("item-{before}"), task]),
            None => json!([task]),
        };
        if number % 7 == 0 {
            ledger.propose(&name, &json!({"after": after}));
        } else {
            ledger.queued(&name, &json!({"after": after}));
        }
    }
    let view = ledger.view();
    assert_eq!(view.items().count(), 217);
    let now = ledger.outside.now;
    let took = [(); 5].map(|()| {
        let started = Instant::now();
        let health = health(&view, now);
        let took = started.elapsed();
        let roots: Vec<String> = health
            .roots
            .iter()
            .map(|root| root.target.to_string())
            .collect();
        assert_eq!(roots, ["T5", "T6"]);
        took
    });
    assert!(
        took.iter().any(|took| *took < Duration::from_millis(50)),
        "the check took {took:?}"
    );
}

fn audit(ledger: &mut Ledger, task: &str, ts: &str) {
    ledger.event(
        task,
        "opened",
        ts,
        &json!({
            "project": "proj", "path": "queue-audit", "type": "docs", "title": "X",
            "branch": format!("docs/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
            "worktree": format!("/w/{task}"),
        }),
    );
}

fn planner_done(ledger: &mut Ledger, task: &str) {
    ledger.event(task, "done", START, &json!({"role": "planner"}));
}

fn waits_on_daniel(ledger: &mut Ledger, task: &str) {
    ledger.event(
        task,
        "asked",
        "2026-12-20T00:00:00Z",
        &json!({"id": format!("{task}-q"), "text": "which?"}),
    );
}

fn audits(ledger: &Ledger) -> Vec<(String, Stage, bool)> {
    queue::audits(&ledger.replay)
        .into_iter()
        .map(|audit| (audit.task.to_string(), audit.stage, audit.done))
        .collect()
}

#[test]
fn the_audits_are_the_newest_one_done_and_closed_or_waiting_and_each_open_one() {
    let of = |task: &str, stage: Stage, done: bool| (task.to_owned(), stage, done);
    let mut ledger = Ledger::new();
    ledger.opened(&["T1"]);
    planner_done(&mut ledger, "T1");
    assert_eq!(audits(&ledger), []);

    audit(&mut ledger, "T2", "2026-01-02T00:00:00Z");
    assert_eq!(audits(&ledger), [of("T2", Stage::Open, false)]);
    ledger.event("T2", "done", START, &json!({"role": "builder"}));
    assert_eq!(audits(&ledger), [of("T2", Stage::Open, false)]);
    planner_done(&mut ledger, "T2");
    assert_eq!(audits(&ledger), [of("T2", Stage::Open, true)]);
    ledger.closed("T2", "2026-01-03T00:00:00Z");
    assert_eq!(audits(&ledger), [of("T2", Stage::Closed, true)]);

    audit(&mut ledger, "T3", "2026-01-09T00:00:00Z");
    ledger.closed("T3", "2026-01-10T00:00:00Z");
    assert_eq!(audits(&ledger), [of("T2", Stage::Closed, true)]);

    audit(&mut ledger, "T4", "2026-01-16T00:00:00Z");
    assert_eq!(
        audits(&ledger),
        [of("T2", Stage::Closed, true), of("T4", Stage::Open, false)]
    );
    planner_done(&mut ledger, "T4");
    assert_eq!(
        audits(&ledger),
        [of("T2", Stage::Closed, true), of("T4", Stage::Open, true)]
    );
    waits_on_daniel(&mut ledger, "T4");
    assert_eq!(audits(&ledger), [of("T4", Stage::WaitsOnDaniel, true)]);

    audit(&mut ledger, "T5", "2026-01-23T00:00:00Z");
    assert_eq!(
        audits(&ledger),
        [
            of("T4", Stage::WaitsOnDaniel, true),
            of("T5", Stage::Open, false)
        ]
    );
}

#[test]
fn an_audit_has_its_opening_and_the_worktree_it_has_now() {
    let mut ledger = Ledger::new();
    audit(&mut ledger, "T2", "2026-01-02T03:04:05Z");
    let now = |ledger: &Ledger| {
        let audits = queue::audits(&ledger.replay);
        let [audit] = audits.as_slice() else {
            panic!("one audit: {audits:?}");
        };
        (audit.opened.clone(), audit.worktree.clone())
    };
    let opened = "2026-01-02T03:04:05Z".to_owned();
    assert_eq!(now(&ledger), (opened.clone(), Some("/w/T2".to_owned())));
    ledger.event(
        "T2",
        "worktree-added",
        START,
        &json!({"project": "other", "branch": "b", "worktree": "/w/other"}),
    );
    ledger.event(
        "T2",
        "worktree-moved",
        START,
        &json!({"project": "other", "worktree": "/w/other-2", "from": "/w/other"}),
    );
    assert_eq!(now(&ledger), (opened.clone(), Some("/w/T2".to_owned())));
    ledger.event(
        "T2",
        "worktree-moved",
        START,
        &json!({"project": "proj", "worktree": "/w/moved", "from": "/w/T2"}),
    );
    assert_eq!(now(&ledger), (opened.clone(), Some("/w/moved".to_owned())));
    ledger.event(
        "T2",
        "worktree-returned",
        START,
        &json!({"project": "proj", "worktree": "/w/moved"}),
    );
    assert_eq!(now(&ledger), (opened, None));
}

#[test]
fn an_item_moved_at_the_last_line_on_it_or_on_the_task_that_opened_it() {
    let mut ledger = Ledger::new();
    ledger.queued("item", &json!({}));
    ledger.queued("beside", &json!({}));
    let moved = |ledger: &Ledger, item: &str| ledger.item(item).moved;
    assert_eq!(moved(&ledger, "item"), START);

    ledger.amend("item", "2026-01-02T00:00:00Z", &json!({"size": "L"}));
    assert_eq!(moved(&ledger, "item"), "2026-01-02T00:00:00Z");
    assert_eq!(moved(&ledger, "beside"), START);

    ledger.opened(&["T5"]);
    ledger.open("item", "T5");
    assert_eq!(moved(&ledger, "item"), START);
    ledger.event(
        "T5",
        "held",
        "2026-01-04T00:00:00Z",
        &json!({"reason": "the machine is full"}),
    );
    assert_eq!(moved(&ledger, "item"), "2026-01-04T00:00:00Z");
    assert_eq!(moved(&ledger, "beside"), START);
}

#[test]
fn an_items_findings_move_it() {
    let mut ledger = Ledger::new();
    ledger.queued("notes", &json!({"kind": "review-notes"}));
    ledger.event(
        "team",
        "finding-recorded",
        "2026-01-02T00:00:00Z",
        &json!({"finding": "one", "proposal": "notes", "note": "a note", "design": false}),
    );
    assert_eq!(ledger.item("notes").moved, "2026-01-02T00:00:00Z");
}

#[test]
fn a_task_closed_with_a_phase_left_breaks_the_waits_on_it_whatever_its_note_says() {
    for note in ["dropped: not worth its cost", "done"] {
        let mut ledger = Ledger::new();
        ledger.opened(&["T5"]);
        ledger.event(
            "T5",
            "pr",
            START,
            &json!({"url": "https://github.com/owner/proj/pull/1"}),
        );
        ledger.merged("T5", START, &json!([1]));
        ledger.event("T5", "closed", START, &json!({"note": note}));
        ledger.queued("next", &json!({"after": ["T5 merged"]}));
        assert_eq!(ledger.found(), ["wait-broken:T5"], "{note}");
        assert_eq!(
            ledger.text_of("wait-broken:T5"),
            "queue: the queue cannot see the wait on T5 met: T5 closed and its whole plan never \
             merged (its pull request: https://github.com/owner/proj/pull/1); \
             1 proposal waits on it: next; \
             next: change the wait with team queue amend or team queue ready",
            "{note}"
        );
    }
}

fn waiting(ledger: &Ledger, project: &str) -> (usize, Option<String>) {
    let look = queue::look(&ledger.replay, project);
    (
        look.waiting,
        look.oldest.map(|review| review.as_str().to_owned()),
    )
}

#[test]
fn a_held_note_waits_for_the_look_once_its_task_has_merged_after_its_review_or_closed() {
    let of = |notes: usize, oldest: &str| (notes, Some(oldest.to_owned()));
    let mut ledger = Ledger::new();
    ledger.opened(&["T7", "T8"]);
    ledger.propose("notes", &json!({"kind": "review-notes"}));
    recorded(&mut ledger, "T7", "2026-11-05T10:00:00Z", 1, "notes");
    recorded(&mut ledger, "T8", "2026-11-03T10:00:00Z", 1, "notes");
    assert_eq!(waiting(&ledger, "proj"), (0, None));

    ledger.merged("T7", "2026-11-05T09:00:00Z", &Value::Null);
    assert_eq!(waiting(&ledger, "proj"), (0, None));

    ledger.merged("T7", "2026-11-06T09:00:00Z", &Value::Null);
    assert_eq!(waiting(&ledger, "proj"), of(1, "2026-11-05T10:00:00Z"));

    ledger.closed("T8", "2026-11-07T09:00:00Z");
    assert_eq!(waiting(&ledger, "proj"), of(2, "2026-11-03T10:00:00Z"));
    assert_eq!(waiting(&ledger, "other"), (0, None));
}

#[test]
fn a_note_triaged_or_in_an_approved_or_another_projects_proposal_does_not_wait_for_the_look() {
    let mut ledger = Ledger::new();
    ledger.opened(&["T7"]);
    ledger.propose("notes", &json!({"kind": "review-notes"}));
    ledger.queued("user-notes", &json!({"kind": "review-notes"}));
    ledger.propose(
        "elsewhere",
        &json!({"kind": "review-notes", "project": "other"}),
    );
    recorded(&mut ledger, "T7", "2026-11-05T10:00:00Z", 1, "notes");
    recorded(&mut ledger, "T7", "2026-11-05T10:00:00Z", 2, "user-notes");
    recorded(&mut ledger, "T7", "2026-11-05T10:00:00Z", 3, "elsewhere");
    ledger.closed("T7", "2026-11-07T09:00:00Z");
    assert_eq!(waiting(&ledger, "proj").0, 1);
    assert_eq!(waiting(&ledger, "other").0, 1);

    ledger.event(
        "T7",
        "finding-triaged",
        "2026-11-11T00:00:00Z",
        &json!({"finding": "T7/2026-11-05T10:00:00Z/1", "fate": "drop"}),
    );
    assert_eq!(waiting(&ledger, "proj"), (0, None));
}

fn looks(ledger: &Ledger, project: &str) -> Vec<(String, Stage, bool)> {
    queue::look(&ledger.replay, project)
        .looks
        .into_iter()
        .map(|look| (look.task.to_string(), look.stage, look.done))
        .collect()
}

fn look_of(ledger: &mut Ledger, task: &str, project: &str, ts: &str) {
    ledger.event(
        task,
        "opened",
        ts,
        &json!({
            "project": project, "path": "notes-look", "type": "research", "title": "X",
            "branch": format!("research/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
            "worktree": format!("/w/{task}"),
        }),
    );
}

#[test]
fn a_projects_looks_are_folded_as_the_audits_are_and_apart_from_anothers() {
    let of = |task: &str, stage: Stage, done: bool| (task.to_owned(), stage, done);
    let mut ledger = Ledger::new();
    audit(&mut ledger, "T1", "2026-01-01T00:00:00Z");
    look_of(&mut ledger, "T2", "proj", "2026-01-02T00:00:00Z");
    planner_done(&mut ledger, "T2");
    ledger.closed("T2", "2026-01-03T00:00:00Z");
    look_of(&mut ledger, "T3", "other", "2026-01-09T00:00:00Z");
    planner_done(&mut ledger, "T3");
    ledger.closed("T3", "2026-01-10T00:00:00Z");
    look_of(&mut ledger, "T4", "proj", "2026-01-16T00:00:00Z");
    ledger.closed("T4", "2026-01-17T00:00:00Z");

    assert_eq!(looks(&ledger, "proj"), [of("T2", Stage::Closed, true)]);
    assert_eq!(looks(&ledger, "other"), [of("T3", Stage::Closed, true)]);
    assert_eq!(audits(&ledger), [of("T1", Stage::Open, false)]);
}
