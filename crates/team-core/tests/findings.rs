#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use std::collections::HashMap;

use jiff::Timestamp;
use serde_json::{Value, json};
use team_core::findings::{self, DROPPED, Recorded, Recording, Shown};
use team_core::replay::{Machine, Replay};
use team_model::error::Class;
use team_model::event::{FindingFate, NewEvent};
use team_model::finding::FindingState;
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId, Ts};
use team_model::proposal::ProposalState;
use team_model::registry::Triage;

const HEAD: &str = "abcdef1234567890abcdef1234567890abcdef12";
const SECOND: &str = "1234abcd5678ef901234abcd5678ef901234abcd";
const AT: &str = "2026-11-15T10:00:00Z";
const LATER: &str = "2026-11-15T11:00:00Z";
const NOW: &str = "2026-11-15T12:00:00Z";
const REVIEW: &str = "# Review of T7

3. **note**, scope `change`: `bin/a:1`, the first line of three.
It goes on here.

   An indented line after a blank one.

### 5. `note`, scope `change`: the heading's note.
- a bullet of it

7. `path:1` - **note**, scope `before`: the note on old code.
";
const BUILDER: &str = "When the base lacks the code a note is about while T7 is open, its pull request has not merged yet: report a `question`, and do not take the fault for gone.";
const FILE: &str = "/home/u/wt/.scratch/task/review.md";

fn ts(text: &str) -> Ts {
    Ts::new(text).expect("a time")
}

fn task(text: &str) -> TaskId {
    TaskId::new(text).expect("a task id")
}

fn proposal(text: &str) -> ProposalId {
    ProposalId::new(text).expect("a proposal id")
}

fn finding(text: &str) -> FindingId {
    FindingId::new(text).expect("a finding id")
}

fn at(text: &str) -> Timestamp {
    text.parse().expect("a time")
}

struct Ledger {
    replay: Replay,
    bodies: HashMap<BodyHash, Vec<u8>>,
}

impl Ledger {
    fn new() -> Ledger {
        let mut ledger = Ledger {
            replay: Replay::empty(),
            bodies: HashMap::new(),
        };
        ledger.opened("T7", "proj");
        ledger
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

    fn merged(&mut self, at: &str, fields: &Value) {
        let mut all = json!({"project": "proj", "url": "https://github.com/o/proj/pull/1"});
        let object = all.as_object_mut().expect("an object");
        object.extend(fields.as_object().expect("the fields").clone());
        self.event("T7", "merged", at, &all);
    }

    fn opened(&mut self, task: &str, project: &str) {
        self.event(
            task,
            "opened",
            "2026-11-01T00:00:00Z",
            &json!({
                "project": project, "path": "/w", "type": "feat", "title": "X",
                "branch": format!("feat/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
                "worktree": format!("/w/{task}"),
            }),
        );
    }

    fn reviewed(&mut self, at: &str, verdict: &str, head: &str, fields: &Value) {
        let mut all = json!({"verdict": verdict, "head": head});
        let object = all.as_object_mut().expect("an object");
        object.extend(fields.as_object().expect("the fields").clone());
        self.event("T7", "review", at, &all);
    }

    fn recording(review: &str, text: Option<&str>, triage: Triage) -> Recording {
        Recording {
            task: task("T7"),
            project: "proj".to_owned(),
            review: ts(review),
            file: Shown {
                path: Some(FILE.to_owned()),
                text: text.map(str::to_owned),
                home: Some("/home/u".to_owned()),
            },
            task_dir: ".scratch/task".to_owned(),
            triage,
        }
    }

    fn try_record(&self, recording: &Recording) -> Result<Recorded, team_model::error::Error> {
        let bodies = &self.bodies;
        findings::record(
            &self.replay,
            recording,
            &|hash| bodies.get(hash).cloned(),
            &ts(NOW),
        )
    }

    fn record(&mut self, recording: &Recording) -> Recorded {
        let recorded = self.try_record(recording).expect("the notes are recorded");
        if let Recorded::Record { bodies, events, .. } = &recorded {
            for body in bodies {
                self.bodies.insert(BodyHash::of(body), body.clone());
            }
            for event in events {
                self.line(&value(event));
            }
        }
        recorded
    }

    fn body(&self, id: &str) -> String {
        let hash = &self
            .replay
            .queue
            .proposals()
            .get(&proposal(id))
            .expect("the proposal")
            .body;
        String::from_utf8(self.bodies[hash].clone()).expect("text")
    }

    fn proposal_state(&self, id: &str) -> Option<ProposalState> {
        self.replay.queue.proposals().state(&proposal(id))
    }

    fn finding_state(&self, id: &str) -> Option<FindingState> {
        self.replay.findings.state(&finding(id))
    }

    fn bad(&self) -> Vec<String> {
        self.replay
            .report
            .bad
            .iter()
            .filter(|bad| matches!(bad.machine, Machine::Finding | Machine::Proposal))
            .flat_map(|bad| bad.problems.clone())
            .collect()
    }
}

fn lines(recorded: &Recorded) -> Vec<String> {
    match recorded {
        Recorded::Nothing(line) | Recorded::Already(line) => vec![line.clone()],
        Recorded::Record { lines, .. } => lines.clone(),
    }
}

fn value(event: &NewEvent) -> Value {
    Value::Object(event.object().expect("an event"))
}

fn values(events: &[NewEvent]) -> Vec<Value> {
    events.iter().map(value).collect()
}

fn kinds(recorded: &Recorded) -> Vec<String> {
    let Recorded::Record { events, .. } = recorded else {
        return Vec::new();
    };
    events
        .iter()
        .map(|event| event.kind().kind().to_owned())
        .collect()
}

fn section_of(body: &str, head: &str) -> String {
    let heading = format!("## The review of {},", &head[..8]);
    let mut inside = false;
    let mut kept = Vec::new();
    for line in body.lines() {
        if line.starts_with("## ") {
            inside = line.starts_with(&heading);
        }
        if inside {
            kept.push(line);
        }
    }
    kept[4..].join("\n")
}

#[test]
fn a_design_watch_projects_notes_are_proposed_waiting_on_the_triage_each_copied_from_the_findings_file()
 {
    let mut ledger = Ledger::new();
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3, 5], "before": [7]}));
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    assert_eq!(
        lines(&recorded),
        ["recorded notes 3, 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes"]
    );
    assert_eq!(
        kinds(&recorded),
        [
            "proposal-proposed",
            "finding-recorded",
            "finding-recorded",
            "finding-recorded"
        ]
    );
    let Recorded::Record { events, .. } = &recorded else {
        panic!("a record")
    };
    let mut proposed = value(&events[0]);
    let object = proposed.as_object_mut().expect("an object");
    object.remove("body");
    assert_eq!(
        proposed,
        json!({
            "ts": NOW, "task": "team", "event": "proposal-proposed",
            "proposal": "proj-t7-review-notes", "kind": "review-notes", "project": "proj",
            "summary": "proj: T7's review notes, the plain notes its PR merged with, for a follow-up",
            "priority": 3, "size": "S", "after": ["T7 merged"], "from": ["T7"],
        })
    );
    assert_eq!(
        value(&events[3]),
        json!({
            "ts": NOW, "task": "T7", "event": "finding-recorded",
            "finding": "T7/2026-11-15T10:00:00Z/7", "proposal": "proj-t7-review-notes",
            "note": "before", "design": false,
        })
    );
    assert_eq!(
        ledger.body("proj-t7-review-notes"),
        format!(
            "# T7's review notes

## The review of abcdef12, pass

Review: {AT}, head {HEAD}, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch/review.md)

- Note 3 (change): **note**, scope `change`: `bin/a:1`, the first line of three.
    It goes on here.

       An indented line after a blank one.
- Note 5 (change): `note`, scope `change`: the heading's note.
    - a bullet of it
- Note 7 (before): `path:1` - **note**, scope `before`: the note on old code.
"
        )
    );
    assert_eq!(
        ledger.proposal_state("proj-t7-review-notes"),
        Some(ProposalState::Proposed)
    );
    for n in [3, 5, 7] {
        assert_eq!(
            ledger.finding_state(&format!("T7/{AT}/{n}")),
            Some(FindingState::Pending)
        );
    }
    assert_eq!(ledger.bad(), Vec::<String>::new());
}

#[test]
fn a_notes_look_projects_user_note_opens_at_once_and_its_other_notes_wait() {
    let mut ledger = Ledger::new();
    ledger.reviewed(
        AT,
        "pass",
        HEAD,
        &json!({"change": [3, 5], "before": [7], "design": [5], "user": [3, 9]}),
    );
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Notes));
    assert_eq!(
        lines(&recorded),
        [
            "recorded notes 3 of T7's review of abcdef12 in proposal proj-t7-user-notes",
            "recorded notes 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes",
        ]
    );
    assert_eq!(
        kinds(&recorded),
        [
            "proposal-proposed",
            "proposal-approved",
            "finding-recorded",
            "finding-triaged",
            "proposal-proposed",
            "finding-recorded",
            "finding-recorded",
        ]
    );
    let Recorded::Record { events, .. } = &recorded else {
        panic!("a record")
    };
    let mut proposed = value(&events[0]);
    let object = proposed.as_object_mut().expect("an object");
    object.remove("body");
    assert_eq!(
        proposed,
        json!({
            "ts": NOW, "task": "team", "event": "proposal-proposed",
            "proposal": "proj-t7-user-notes", "kind": "review-notes", "project": "proj",
            "summary": "proj: T7's user notes, faults a user would hit that its reviews left",
            "priority": 2, "size": "S", "after": [format!("T7 merged after {AT}")], "from": ["T7"],
        })
    );
    assert_eq!(
        value(&events[2]),
        json!({
            "ts": NOW, "task": "T7", "event": "finding-recorded",
            "finding": "T7/2026-11-15T10:00:00Z/3", "proposal": "proj-t7-user-notes",
            "note": "change", "design": false, "user": true,
        })
    );
    assert_eq!(
        value(&events[5]),
        json!({
            "ts": NOW, "task": "T7", "event": "finding-recorded",
            "finding": "T7/2026-11-15T10:00:00Z/5", "proposal": "proj-t7-review-notes",
            "note": "change", "design": true,
        })
    );
    let user_notes = ledger.body("proj-t7-user-notes");
    assert!(
        user_notes.starts_with(&format!(
            "{BUILDER}\n\n## The review of abcdef12, pass\n\nReview: {AT}, head {HEAD}, "
        )),
        "{user_notes}"
    );
    assert!(user_notes.contains("- Note 3 (change): "), "{user_notes}");
    assert!(!user_notes.contains("- Note 5 "), "{user_notes}");
    assert!(!ledger.body("proj-t7-review-notes").contains("- Note 3 "));
    assert_eq!(
        ledger.proposal_state("proj-t7-user-notes"),
        Some(ProposalState::Approved)
    );
    assert_eq!(
        ledger.proposal_state("proj-t7-review-notes"),
        Some(ProposalState::Proposed)
    );
    assert_eq!(
        ledger.finding_state("T7/2026-11-15T10:00:00Z/7"),
        Some(FindingState::Pending)
    );
    assert_eq!(ledger.bad(), Vec::<String>::new());
    let again = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Notes));
    assert_eq!(
        again,
        Recorded::Already(
            "already recorded T7's review of abcdef12 in proposals proj-t7-user-notes and proj-t7-review-notes"
                .to_owned()
        )
    );
}

#[test]
fn user_notes_join_the_proposal_that_still_waits_for_its_merge_and_no_other() {
    let mut ledger = Ledger::new();
    let user = json!({"change": [3], "user": [3]});
    ledger.reviewed(AT, "pass", HEAD, &user);
    let first = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Notes));
    assert_eq!(
        kinds(&first),
        [
            "proposal-proposed",
            "proposal-approved",
            "finding-recorded",
            "finding-triaged"
        ]
    );
    ledger.reviewed(LATER, "pass", SECOND, &user);
    let second = ledger.record(&Ledger::recording(LATER, Some(REVIEW), Triage::Notes));
    assert_eq!(
        kinds(&second),
        ["proposal-amended", "finding-recorded", "finding-triaged"]
    );
    let Recorded::Record { events, .. } = &second else {
        panic!("a record")
    };
    assert_eq!(value(&events[0])["proposal"], "proj-t7-user-notes");
    assert_eq!(
        value(&events[0])["after"],
        json!([format!("T7 merged after {LATER}")])
    );
    assert_eq!(
        ledger.body("proj-t7-user-notes").matches(BUILDER).count(),
        1
    );
    ledger.merged("2026-11-15T11:30:00Z", &json!({"phases_left": [2]}));
    let after_merge = "2026-11-15T11:45:00Z";
    ledger.reviewed(after_merge, "pass", HEAD, &user);
    let third = ledger.record(&Ledger::recording(after_merge, Some(REVIEW), Triage::Notes));
    assert_eq!(
        lines(&third),
        ["recorded notes 3 of T7's review of abcdef12 in proposal proj-t7-user-notes-2"]
    );
    let Recorded::Record { events, .. } = &third else {
        panic!("a record")
    };
    assert_eq!(
        value(&events[0])["after"],
        json!([format!("T7 merged after {after_merge}")])
    );
    assert_eq!(ledger.bad(), Vec::<String>::new());
}

#[test]
fn a_held_note_takes_the_next_name_beside_an_approved_proposal_and_joins_a_proposed_one() {
    let mut ledger = Ledger::new();
    let plain = json!({"change": [3]});
    ledger.reviewed(AT, "pass", HEAD, &plain);
    ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Nobody));
    ledger.reviewed(LATER, "pass", SECOND, &plain);
    let held = ledger.record(&Ledger::recording(LATER, Some(REVIEW), Triage::Notes));
    assert_eq!(
        lines(&held),
        ["recorded notes 3 of T7's review of 1234abcd in proposal proj-t7-review-notes-2"]
    );
    assert_eq!(kinds(&held), ["proposal-proposed", "finding-recorded"]);
    let third = "2026-11-15T11:45:00Z";
    ledger.reviewed(third, "pass", HEAD, &plain);
    let joined = ledger.record(&Ledger::recording(third, Some(REVIEW), Triage::Notes));
    assert_eq!(kinds(&joined), ["proposal-amended", "finding-recorded"]);
    let Recorded::Record { events, .. } = &joined else {
        panic!("a record")
    };
    assert_eq!(value(&events[0])["proposal"], "proj-t7-review-notes-2");
    assert_eq!(value(&events[0]).get("after"), None);
    assert_eq!(ledger.bad(), Vec::<String>::new());
}

#[test]
fn another_projects_notes_are_approved_by_rule_and_kept_at_once_t713() {
    let mut ledger = Ledger::new();
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3]}));
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Nobody));
    assert_eq!(
        kinds(&recorded),
        [
            "proposal-proposed",
            "proposal-approved",
            "finding-recorded",
            "finding-triaged"
        ]
    );
    let Recorded::Record { events, .. } = &recorded else {
        panic!("a record")
    };
    assert_eq!(value(&events[1])["by"], json!("rule"));
    assert_eq!(value(&events[3])["fate"], json!("patch"));
    assert_eq!(value(&events[3])["proposal"], json!("proj-t7-review-notes"));
    assert_eq!(
        ledger.proposal_state("proj-t7-review-notes"),
        Some(ProposalState::Approved)
    );
    assert_eq!(
        ledger.finding_state(&format!("T7/{AT}/3")),
        Some(FindingState::Kept)
    );
    ledger.reviewed(LATER, "pass", SECOND, &json!({"before": [7]}));
    let recorded = ledger.record(&Ledger::recording(LATER, Some(REVIEW), Triage::Nobody));
    assert_eq!(
        kinds(&recorded),
        ["proposal-amended", "finding-recorded", "finding-triaged"]
    );
    assert_eq!(ledger.bad(), Vec::<String>::new());
}

#[test]
fn a_second_reviews_section_is_appended_once_and_a_review_recorded_already_writes_nothing() {
    let mut ledger = Ledger::new();
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3]}));
    ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    let before = ledger.body("proj-t7-review-notes");
    ledger.reviewed(LATER, "pass", SECOND, &json!({"change": [9]}));
    let mut later = Ledger::recording(LATER, Some("9. note: a later one.\n"), Triage::Architecture);
    later.file.path = Some("/home/u/wt/.scratch/task/rereview.md".to_owned());
    let recorded = ledger.record(&later);
    assert_eq!(
        lines(&recorded),
        ["recorded notes 9 of T7's review of 1234abcd in proposal proj-t7-review-notes"]
    );
    assert_eq!(kinds(&recorded), ["proposal-amended", "finding-recorded"]);
    assert_eq!(
        ledger.body("proj-t7-review-notes"),
        format!(
            "{before}
## The review of 1234abcd, pass

Review: {LATER}, head {SECOND}, .scratch/task/rereview.md (archived at T7's close as tasks/T7/scratch/rereview.md)

- Note 9 (change): note: a later one.
"
        )
    );
    for (review, head) in [(AT, "abcdef12"), (LATER, "1234abcd")] {
        let again = ledger.record(&Ledger::recording(review, None, Triage::Architecture));
        assert_eq!(
            again,
            Recorded::Already(format!(
                "already recorded T7's review of {head} in proposal proj-t7-review-notes"
            ))
        );
    }
}

#[test]
fn a_design_note_is_marked_found_or_not_and_a_note_not_found_says_so() {
    let mut ledger = Ledger::new();
    ledger.reviewed(
        AT,
        "findings",
        HEAD,
        &json!({"change": [3, 5, 4], "before": [7], "sent_back": [3], "design": [5, 7, 4]}),
    );
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    assert_eq!(
        lines(&recorded),
        [
            "recorded notes 5, 4 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes",
            "note 4 of T7's review of abcdef12 was not found in .scratch/task/review.md: its entry says so",
        ]
    );
    assert_eq!(
        section_of(&ledger.body("proj-t7-review-notes"), HEAD),
        "- Note 5 (change, design): `note`, scope `change`: the heading's note.
    - a bullet of it
- Note 4 (change, design): not found in .scratch/task/review.md; read it in the review there
- Note 7 (before, design): `path:1` - **note**, scope `before`: the note on old code."
    );
    let listed = ledger.replay.findings.listed();
    assert_eq!(
        listed
            .iter()
            .map(|found| (found.number, found.design))
            .collect::<Vec<_>>(),
        [(5, true), (4, true), (7, true)]
    );
    assert_eq!(
        ledger.finding_state(&format!("T7/{AT}/3")),
        Some(FindingState::SentBack)
    );
}

#[test]
fn a_notes_number_is_matched_whole_with_the_word_note_and_its_block_ends_at_a_heading_or_item_cut_at_40_lines()
 {
    let mut text = String::from(
        "13. **note**: not note 3.
3. Fixed: footnotes are not it.
####### 3. note: seven hashes are no heading.
   3. note: indented, so no item.
## 3. NOTE: the third.
its line
   12. an indented number is part of it
## A heading ends it
not of note 3
4. note: ends at a numbered item.
its line

13. **note**: the thirteenth.
with a carriage return\r
#a line starting with a hash ends it
6. note: forty lines.
",
    );
    let forty: Vec<String> = (2..=40).map(|n| format!("line {n}")).collect();
    text.push_str(&forty.join("\n"));
    text.push_str("\n\n8. note: forty-one lines.\n");
    text.push_str(&forty.join("\n"));
    text.push_str("\nline 41\n");
    let mut ledger = Ledger::new();
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3, 4, 13, 6, 8]}));
    ledger.record(&Ledger::recording(AT, Some(&text), Triage::Architecture));
    let indented: Vec<String> = forty.iter().map(|line| format!("    {line}")).collect();
    let indented = indented.join("\n");
    assert_eq!(
        section_of(&ledger.body("proj-t7-review-notes"), HEAD),
        format!(
            "- Note 3 (change): NOTE: the third.
    its line
       12. an indented number is part of it
- Note 4 (change): note: ends at a numbered item.
    its line
- Note 13 (change): **note**: not note 3.
- Note 6 (change): note: forty lines.
{indented}
- Note 8 (change): note: forty-one lines.
{indented}
    (cut at 40 lines; read the rest in the review)"
        )
    );
}

#[test]
fn a_notes_number_may_be_bold_after_a_heading_marker_too_and_each_such_item_ends_the_block_before_it()
 {
    let text = "**3.** `bin/a:1`: **note**, the dot inside the bold.
its line
**4**. **note**: the dot after the bold.
its line
**5. `note`, the bold runs on.** The rest.
its line
### **6.** note: under a heading.
## **7. note: a bold heading**
9. note: ends at each bold form.
**10.** not of note 9.
11. note: the next.
**12**. not of note 11.
13. note: and the third.
**14. not of note 13.**
- **15.** note: a list item starts nothing.
**15** note: no dot, no item.
**15.**note: no space, no item.
**115.** note: another number.
15. note: the fifteenth.
**bold** and **2026.**, in a line of its own, are part of it
. a dot with no number is part of it
**. and a bold one
";
    let mut ledger = Ledger::new();
    ledger.reviewed(
        AT,
        "pass",
        HEAD,
        &json!({"change": [3, 4, 5, 6, 7, 9, 11, 13, 15]}),
    );
    ledger.record(&Ledger::recording(AT, Some(text), Triage::Architecture));
    assert_eq!(
        section_of(&ledger.body("proj-t7-review-notes"), HEAD),
        "- Note 3 (change): `bin/a:1`: **note**, the dot inside the bold.
    its line
- Note 4 (change): **note**: the dot after the bold.
    its line
- Note 5 (change): **`note`, the bold runs on.** The rest.
    its line
- Note 6 (change): note: under a heading.
- Note 7 (change): **note: a bold heading**
- Note 9 (change): note: ends at each bold form.
- Note 11 (change): note: the next.
- Note 13 (change): note: and the third.
- Note 15 (change): note: the fifteenth.
    **bold** and **2026.**, in a line of its own, are part of it
    . a dot with no number is part of it
    **. and a bold one"
    );
}

#[test]
fn a_file_of_dash_one_unread_and_one_outside_the_task_directory_are_named_so() {
    let mut ledger = Ledger::new();
    for (n, (path, home, shown)) in [
        (None, None, "-"),
        (
            Some("/home/u/notes/review.md"),
            Some("/home/u/"),
            "~/notes/review.md",
        ),
        (Some("/srv/review.md"), Some("/home/u"), "/srv/review.md"),
        (Some("/srv/review.md"), Some("/"), "/srv/review.md"),
    ]
    .into_iter()
    .enumerate()
    {
        let review = format!("2026-11-15T11:0{n}:00Z");
        let head = format!("{n}{SECOND}");
        ledger.reviewed(&review, "pass", &head, &json!({"change": [3]}));
        let mut recording = Ledger::recording(&review, None, Triage::Architecture);
        recording.file = Shown {
            path: path.map(str::to_owned),
            text: None,
            home: home.map(str::to_owned),
        };
        let recorded = ledger.record(&recording);
        let named = format!("T7's review of {}", &head[..8]);
        assert_eq!(
            lines(&recorded)[1],
            format!("note 3 of {named} was not found in {shown}: its entry says so")
        );
        let body = ledger.body("proj-t7-review-notes");
        assert!(
            body.contains(&format!("Review: {review}, head {head}, {shown}\n\n- Note 3 (change): not found in {shown}; read it in the review there\n")),
            "{body}"
        );
    }
}

#[test]
fn a_findings_review_queues_the_plain_notes_it_did_not_send_back_and_one_with_none_records_nothing()
{
    let mut ledger = Ledger::new();
    ledger.reviewed(
        AT,
        "findings",
        HEAD,
        &json!({"change": [3, 5], "before": [7, 9], "sent_back": [3, 9]}),
    );
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    assert_eq!(
        lines(&recorded),
        ["recorded notes 5 and 7 of T7's review of abcdef12 in proposal proj-t7-review-notes"]
    );
    assert!(
        ledger
            .body("proj-t7-review-notes")
            .contains("## The review of abcdef12, findings")
    );
    for (review, fields) in [
        (
            "2026-11-15T11:00:00Z",
            json!({"change": [3], "sent_back": [3], "before": []}),
        ),
        ("2026-11-15T12:00:00Z", json!({"change": [], "before": []})),
        ("2026-11-15T13:00:00Z", json!({})),
    ] {
        ledger.reviewed(review, "pass", SECOND, &fields);
        assert_eq!(
            ledger.record(&Ledger::recording(
                review,
                Some(REVIEW),
                Triage::Architecture
            )),
            Recorded::Nothing("T7's review of 1234abcd queues no note".to_owned())
        );
    }
}

#[test]
fn a_proposal_of_the_name_opened_or_gone_gives_the_next_free_name_and_one_still_open_is_amended() {
    let mut ledger = Ledger::new();
    for (id, ts) in [
        ("proj-t7-review-notes", "2026-11-02T00:00:00Z"),
        ("proj-t7-review-notes-2", "2026-11-02T00:00:01Z"),
    ] {
        ledger.event(
            "team",
            "proposal-proposed",
            ts,
            &json!({
                "proposal": id, "kind": "review-notes", "project": "proj", "summary": "x",
                "priority": 3, "size": "S", "body": BodyHash::of(b"x"),
            }),
        );
    }
    ledger.event(
        "team",
        "proposal-approved",
        "2026-11-02T00:00:02Z",
        &json!({"proposal": "proj-t7-review-notes", "by": "rule"}),
    );
    ledger.opened("T8", "proj");
    ledger.event(
        "T8",
        "proposal-opened",
        "2026-11-02T00:00:03Z",
        &json!({"proposal": "proj-t7-review-notes"}),
    );
    ledger.event(
        "team",
        "proposal-dropped",
        "2026-11-02T00:00:04Z",
        &json!({"proposal": "proj-t7-review-notes-2", "reason": "not wanted"}),
    );
    assert_eq!(ledger.bad(), Vec::<String>::new());
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3]}));
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    assert_eq!(
        lines(&recorded),
        ["recorded notes 3 of T7's review of abcdef12 in proposal proj-t7-review-notes-3"]
    );
    ledger.reviewed(LATER, "pass", SECOND, &json!({"change": [5]}));
    let recorded = ledger.record(&Ledger::recording(
        LATER,
        Some(REVIEW),
        Triage::Architecture,
    ));
    assert_eq!(
        lines(&recorded),
        ["recorded notes 5 of T7's review of 1234abcd in proposal proj-t7-review-notes-3"]
    );
    assert_eq!(kinds(&recorded), ["proposal-amended", "finding-recorded"]);
}

#[test]
fn reviews_of_one_task_in_two_projects_each_go_to_their_own_proposal_with_their_own_archive_folder()
{
    let mut ledger = Ledger::new();
    for line in [
        json!({"ts": AT, "task": "T7", "event": "launch", "role": "reviewer", "session": "a0000001", "project": "proj", "worktree": "/w/T7", "toolkits": []}),
        json!({"ts": AT, "task": "T7", "event": "launch", "role": "reviewer", "session": "a0000002", "project": "other", "worktree": "/w/T7", "toolkits": []}),
        json!({"ts": AT, "task": "T7", "event": "review", "verdict": "pass", "head": HEAD, "change": [3]}),
        json!({"ts": AT, "task": "T7", "event": "done", "role": "reviewer", "session": "a0000001"}),
        json!({"ts": AT, "task": "T7", "event": "review", "verdict": "pass", "head": SECOND, "change": [5]}),
        json!({"ts": AT, "task": "T7", "event": "done", "role": "reviewer", "session": "a0000002"}),
    ] {
        ledger.line(&line);
    }
    let recorded = ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    assert_eq!(
        lines(&recorded),
        ["recorded notes 3 of T7's review of abcdef12 in proposal proj-t7-review-notes"]
    );
    let mut other = Ledger::recording(AT, Some(REVIEW), Triage::Nobody);
    other.project = "other".to_owned();
    let recorded = ledger.record(&other);
    assert_eq!(
        lines(&recorded),
        ["recorded notes 5 of T7's review of 1234abcd in proposal other-t7-review-notes"]
    );
    assert!(ledger.body("other-t7-review-notes").contains(&format!(
        "Review: {AT}, head {SECOND}, .scratch/task/review.md (archived at T7's close as tasks/T7/scratch-other/review.md)"
    )));
    assert_eq!(
        ledger.proposal_state("proj-t7-review-notes"),
        Some(ProposalState::Proposed)
    );
    assert_eq!(
        ledger.proposal_state("other-t7-review-notes"),
        Some(ProposalState::Approved)
    );
}

#[test]
fn a_second_projects_review_at_the_same_second_whose_note_numbers_clash_is_refused_by_name() {
    let mut ledger = Ledger::new();
    for line in [
        json!({"ts": AT, "task": "T7", "event": "launch", "role": "reviewer", "session": "a0000001", "project": "proj", "worktree": "/w/T7", "toolkits": []}),
        json!({"ts": AT, "task": "T7", "event": "launch", "role": "reviewer", "session": "a0000002", "project": "other", "worktree": "/w/T7", "toolkits": []}),
        json!({"ts": AT, "task": "T7", "event": "review", "verdict": "pass", "head": HEAD, "change": [3]}),
        json!({"ts": AT, "task": "T7", "event": "done", "role": "reviewer", "session": "a0000001"}),
        json!({"ts": AT, "task": "T7", "event": "review", "verdict": "pass", "head": SECOND, "change": [3]}),
        json!({"ts": AT, "task": "T7", "event": "done", "role": "reviewer", "session": "a0000002"}),
    ] {
        ledger.line(&line);
    }
    ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
    let mut other = Ledger::recording(AT, Some(REVIEW), Triage::Nobody);
    other.project = "other".to_owned();
    let refused = ledger.try_record(&other).expect_err("refused");
    assert_eq!(refused.class, Class::Refused);
    assert_eq!(
        refused.to_string(),
        format!(
            "T7's review of 1234abcd in project other was logged at {AT}, as was a review of project proj whose notes hold the same finding ids in proposal proj-t7-review-notes; a finding's id names no project, so its notes are not recorded: keep them by hand with team queue propose"
        )
    );
    assert_eq!(ledger.proposal_state("other-t7-review-notes"), None);
}

#[test]
fn record_refuses_a_review_the_ledger_does_not_hold_and_a_task_never_opened() {
    let mut ledger = Ledger::new();
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3]}));
    ledger.event(
        "T8",
        "review",
        AT,
        &json!({"verdict": "pass", "head": HEAD, "change": [3]}),
    );
    let refused = |recording: &Recording| {
        ledger
            .try_record(recording)
            .expect_err("refused")
            .to_string()
    };
    assert_eq!(
        refused(&Ledger::recording(
            "2026-11-15T09:00:00Z",
            None,
            Triage::Architecture
        )),
        "T7 has no review logged at 2026-11-15T09:00:00Z"
    );
    let mut never = Ledger::recording(AT, None, Triage::Architecture);
    never.task = task("T8");
    assert_eq!(refused(&never), "T8 has no opened in the ledger");
}

fn recorded_pending(ledger: &mut Ledger) {
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3, 5]}));
    ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Architecture));
}

#[test]
fn triage_keeps_a_finding_in_a_proposal_or_lets_it_go_once() {
    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    let three = finding(&format!("T7/{AT}/3"));
    let five = finding(&format!("T7/{AT}/5"));
    let notes = proposal("proj-t7-review-notes");
    let kept = value(
        &findings::triage(
            &ledger.replay,
            &three,
            FindingFate::Design,
            Some(&notes),
            None,
            &ts(NOW),
        )
        .expect("kept"),
    );
    assert_eq!(
        kept,
        json!({"ts": NOW, "task": "T7", "event": "finding-triaged", "finding": three,
            "fate": "design", "proposal": "proj-t7-review-notes"})
    );
    ledger.line(&kept);
    let dropped = value(
        &findings::triage(
            &ledger.replay,
            &five,
            FindingFate::Drop,
            None,
            None,
            &ts(NOW),
        )
        .expect("let go"),
    );
    assert_eq!(
        dropped,
        json!({"ts": NOW, "task": "T7", "event": "finding-triaged", "finding": five, "fate": "drop"})
    );
    ledger.line(&dropped);
    assert_eq!(
        ledger.finding_state(three.as_str()),
        Some(FindingState::Kept)
    );
    assert_eq!(
        ledger.finding_state(five.as_str()),
        Some(FindingState::LetGo)
    );
    assert_eq!(ledger.bad(), Vec::<String>::new());
    let refused = |finding: &FindingId, fate, proposal: Option<&ProposalId>| {
        findings::triage(&ledger.replay, finding, fate, proposal, None, &ts(NOW))
            .expect_err("refused")
            .to_string()
    };
    assert_eq!(
        refused(&three, FindingFate::Drop, None),
        format!("finding {three} has its fate already")
    );
    assert_eq!(
        refused(&finding(&format!("T7/{AT}/9")), FindingFate::Drop, None),
        format!("finding T7/{AT}/9 was never recorded")
    );
}

#[test]
fn a_patch_may_name_a_pattern_and_no_other_fate_may() {
    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    let three = finding(&format!("T7/{AT}/3"));
    let notes = proposal("proj-t7-review-notes");
    let refused = |fate, proposal: Option<&ProposalId>, pattern: &str| {
        findings::triage(
            &ledger.replay,
            &three,
            fate,
            proposal,
            Some(pattern),
            &ts(NOW),
        )
        .expect_err("refused")
        .to_string()
    };
    for (fate, proposal) in [
        (FindingFate::Design, Some(&notes)),
        (FindingFate::Drop, None),
    ] {
        assert_eq!(
            refused(fate, proposal, "lost-wake"),
            "only a finding kept as patch has a pattern"
        );
    }
    for slug in ["", "Lost-wake", "lost wake", "lost_wake", "-lost", "a/b"] {
        assert_eq!(
            refused(FindingFate::Patch, Some(&notes), slug),
            format!("a pattern is a slug of lower-case letters, digits and hyphens, not '{slug}'")
        );
    }
    let kept = value(
        &findings::triage(
            &ledger.replay,
            &three,
            FindingFate::Patch,
            Some(&notes),
            Some("lost-wake"),
            &ts(NOW),
        )
        .expect("kept"),
    );
    assert_eq!(
        kept,
        json!({"ts": NOW, "task": "T7", "event": "finding-triaged", "finding": three,
            "fate": "patch", "proposal": "proj-t7-review-notes", "pattern": "lost-wake"})
    );
    ledger.line(&kept);
    assert_eq!(ledger.bad(), Vec::<String>::new());
    let listed = ledger.replay.findings.listed();
    assert_eq!(
        listed
            .iter()
            .map(|found| found.pattern.as_deref())
            .collect::<Vec<_>>(),
        [Some("lost-wake"), None]
    );
}

#[test]
fn triage_refuses_a_fate_without_its_proposal_and_a_proposal_that_holds_no_finding() {
    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    let three = finding(&format!("T7/{AT}/3"));
    let notes = proposal("proj-t7-review-notes");
    let refused = |ledger: &Ledger, fate, proposal: Option<&ProposalId>| {
        findings::triage(&ledger.replay, &three, fate, proposal, None, &ts(NOW))
            .expect_err("refused")
            .to_string()
    };
    assert_eq!(
        refused(&ledger, FindingFate::Patch, None),
        "a finding kept as patch goes into a proposal: name it"
    );
    assert_eq!(
        refused(&ledger, FindingFate::Drop, Some(&notes)),
        format!("a finding let go goes into no proposal, so {three} cannot be dropped into one")
    );
    assert_eq!(
        refused(&ledger, FindingFate::Patch, Some(&proposal("nowhere"))),
        "proposal nowhere was never proposed"
    );
    ledger.event(
        "team",
        "proposal-dropped",
        NOW,
        &json!({"proposal": "proj-t7-review-notes", "reason": "gone"}),
    );
    assert_eq!(
        refused(&ledger, FindingFate::Patch, Some(&notes)),
        "proposal proj-t7-review-notes is dropped: a finding is kept only in a proposed or approved one"
    );
}

#[test]
fn a_pending_finding_expires_14_days_after_its_review_and_its_proposal_left_with_none_is_dropped() {
    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    assert_eq!(
        findings::expiries(&ledger.replay, at("2026-11-29T09:59:59Z")).expect("expiries"),
        Vec::<NewEvent>::new()
    );
    let due =
        values(&findings::expiries(&ledger.replay, at("2026-11-29T10:00:00Z")).expect("expiries"));
    assert_eq!(
        due,
        [
            json!({"ts": "2026-11-29T10:00:00Z", "task": "T7", "event": "finding-expired",
                "finding": format!("T7/{AT}/3")}),
            json!({"ts": "2026-11-29T10:00:00Z", "task": "T7", "event": "finding-expired",
                "finding": format!("T7/{AT}/5")}),
            json!({"ts": "2026-11-29T10:00:00Z", "task": "team", "event": "proposal-dropped",
                "proposal": "proj-t7-review-notes", "reason": DROPPED}),
        ]
    );
    assert_eq!(DROPPED, "its findings were all let go or expired");
    for event in &due {
        ledger.line(event);
    }
    assert_eq!(ledger.bad(), Vec::<String>::new());
    assert_eq!(
        ledger.proposal_state("proj-t7-review-notes"),
        Some(ProposalState::Dropped)
    );
    let listed = ledger.replay.findings.listed();
    assert_eq!(listed[0].state, FindingState::Expired);
    assert_eq!(listed[0].ended, Some(ts("2026-11-29T10:00:00Z")));
    assert_eq!(
        findings::expiries(&ledger.replay, at("2026-12-29T10:00:00Z")).expect("expiries"),
        Vec::<NewEvent>::new()
    );
}

#[test]
fn a_kept_finding_holds_its_proposal_and_one_let_go_with_the_rest_expired_drops_it() {
    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    let three = finding(&format!("T7/{AT}/3"));
    let kept = value(
        &findings::triage(
            &ledger.replay,
            &three,
            FindingFate::Patch,
            Some(&proposal("proj-t7-review-notes")),
            None,
            &ts(NOW),
        )
        .expect("kept"),
    );
    ledger.line(&kept);
    let due =
        values(&findings::expiries(&ledger.replay, at("2026-12-01T00:00:00Z")).expect("expiries"));
    assert_eq!(due.len(), 1);
    assert_eq!(due[0]["finding"], json!(format!("T7/{AT}/5")));

    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    let gone = value(
        &findings::triage(
            &ledger.replay,
            &three,
            FindingFate::Drop,
            None,
            None,
            &ts(NOW),
        )
        .expect("let go"),
    );
    ledger.line(&gone);
    let due =
        values(&findings::expiries(&ledger.replay, at("2026-12-01T00:00:00Z")).expect("expiries"));
    assert_eq!(
        due.iter()
            .map(|event| event["event"].as_str().unwrap_or_default())
            .collect::<Vec<_>>(),
        ["finding-expired", "proposal-dropped"]
    );
}

#[test]
fn an_approved_review_notes_proposal_is_never_dropped_by_expiry() {
    let mut ledger = Ledger::new();
    ledger.reviewed(AT, "pass", HEAD, &json!({"change": [3]}));
    ledger.record(&Ledger::recording(AT, Some(REVIEW), Triage::Nobody));
    assert_eq!(
        findings::expiries(&ledger.replay, at("2026-12-29T10:00:00Z")).expect("expiries"),
        Vec::<NewEvent>::new()
    );
}

#[test]
fn a_findings_text_is_read_from_its_proposals_body() {
    let mut ledger = Ledger::new();
    recorded_pending(&mut ledger);
    let body = ledger.body("proj-t7-review-notes");
    let noted = findings::noted(&body, &ts(AT), 5).expect("the note");
    assert_eq!(noted.head.as_deref(), Some("abcdef12"));
    assert_eq!(noted.text, "`note`, scope `change`: the heading's note.");
    assert_eq!(findings::noted(&body, &ts(LATER), 5), None);
    assert_eq!(findings::noted(&body, &ts(AT), 9), None);
}
