#![cfg(test)]
#![allow(
    clippy::indexing_slicing,
    reason = "a failed expectation is the test's report"
)]

use std::collections::{BTreeMap, HashMap};

use serde_json::{Value, json};
use team_core::findings::triage;
use team_core::proposing::{self, Approver};
use team_core::queue::{
    ApplyError, ApplyStep, Applying, LookFiles, LookProblem, apply, check, list,
};
use team_core::replay::Replay;
use team_model::event::{ProposalKind, ProposalSize};
use team_model::finding::FindingState;
use team_model::ids::{BodyHash, FindingId, ProposalId, TaskId, Ts};
use team_model::proposal::ProposalState;

const NOW: &str = "2026-11-30T12:00:00Z";
const REVIEW: &str = "2026-11-20T10:00:00Z";
const MERGE: &str = "2026-11-21T10:00:00Z";
const LONG_AGO: &str = "2026-11-01T10:00:00Z";

struct Ledger {
    replay: Replay,
    bodies: HashMap<BodyHash, String>,
    proposals: usize,
}

impl Ledger {
    fn new() -> Ledger {
        Ledger {
            replay: Replay::empty(),
            bodies: HashMap::new(),
            proposals: 0,
        }
    }

    fn event(&mut self, task: &str, event: &str, ts: &str, fields: &Value) {
        let mut line = json!({"ts": ts, "task": task, "event": event});
        let object = line.as_object_mut().expect("an object");
        object.extend(fields.as_object().expect("the fields").clone());
        self.replay
            .fold_line(line.to_string().as_bytes())
            .expect("the line folds");
    }

    fn opened(&mut self, task: &str, project: &str, path: &str, at: &str) {
        self.event(
            task,
            "opened",
            at,
            &json!({
                "project": project, "path": path, "type": "feat", "title": "X",
                "branch": format!("feat/{task}-x"), "base": "dev", "base_sha": "0".repeat(40),
                "worktree": format!("/w/{task}"),
            }),
        );
    }

    fn merged(&mut self, task: &str, at: &str) {
        self.event(
            task,
            "merged",
            at,
            &json!({"pr": 1, "merge": "squash", "head": "0".repeat(40), "by": "coordinator"}),
        );
    }

    fn closed(&mut self, task: &str, at: &str) {
        self.event(
            task,
            "closed",
            at,
            &json!({"worktree": format!("/w/{task}")}),
        );
    }

    fn planned(&mut self, task: &str, at: &str) {
        self.event(
            task,
            "done",
            at,
            &json!({"role": "planner", "session": "planner"}),
        );
    }

    fn propose(&mut self, proposal: &str, kind: &str, project: &str, priority: u64, body: &str) {
        self.proposals += 1;
        let hash = BodyHash::new(format!("{:064x}", self.proposals)).expect("a body hash");
        self.event(
            "team",
            "proposal-proposed",
            LONG_AGO,
            &json!({
                "proposal": proposal, "kind": kind, "project": project, "summary": "s",
                "priority": priority, "size": "S", "body": hash,
            }),
        );
        self.bodies.insert(hash, body.to_owned());
    }

    fn proposal_event(&mut self, event: &str, proposal: &str, at: &str, fields: &Value) {
        let mut all = json!({"proposal": proposal});
        let object = all.as_object_mut().expect("an object");
        object.extend(fields.as_object().expect("the fields").clone());
        self.event("team", event, at, &all);
    }

    fn approve(&mut self, proposal: &str, at: &str) {
        self.proposal_event("proposal-approved", proposal, at, &json!({"by": "daniel"}));
    }

    fn drop_proposal(&mut self, proposal: &str, at: &str) {
        self.proposal_event("proposal-dropped", proposal, at, &json!({"reason": "no"}));
    }

    fn merged_in_part(&mut self, task: &str, at: &str) {
        self.event(
            task,
            "merged",
            at,
            &json!({
                "pr": 1, "merge": "squash", "head": "0".repeat(40), "by": "coordinator",
                "phases_left": [2],
            }),
        );
    }

    fn take(&mut self, proposal: &str, task: &str, at: &str) {
        self.event(task, "proposal-opened", at, &json!({"proposal": proposal}));
    }

    fn notes(&mut self, project: &str, task: &str, review: &str, texts: &[&str]) -> Vec<String> {
        let proposal = format!("{project}-{}-review-notes", task.to_lowercase());
        let mut body = format!("## The review of 0, {review}\n\nReview: {review}, head 0\n");
        for (at, text) in texts.iter().enumerate() {
            body.push_str(&format!("- Note {} (change): {text}\n", at + 1));
        }
        self.propose(&proposal, "review-notes", project, 4, &body);
        (1..=texts.len())
            .map(|number| {
                let finding = format!("{task}/{review}/{number}");
                self.event(
                    task,
                    "finding-recorded",
                    review,
                    &json!({
                        "finding": finding, "proposal": proposal, "note": "change",
                        "design": false,
                    }),
                );
                finding
            })
            .collect()
    }

    fn held(&mut self, task: &str, review: &str, texts: &[&str]) -> Vec<String> {
        self.opened(task, "proj", "feature", LONG_AGO);
        let found = self.notes("proj", task, review, texts);
        self.merged(task, MERGE);
        found
    }

    fn triaged(&mut self, finding: &str, fate: &str, proposal: &str, pattern: Option<&str>) {
        let task = finding.split('/').next().expect("a task").to_owned();
        let mut fields = json!({"finding": finding, "fate": fate, "proposal": proposal});
        if let Some(pattern) = pattern {
            fields["pattern"] = json!(pattern);
        }
        self.event(&task, "finding-triaged", MERGE, &fields);
    }

    fn patched(&mut self, task: &str, review: &str, pattern: &str) {
        let found = self.held(task, review, &["a note of the pattern"]);
        let fix = format!("proj-fix-{}", task.to_lowercase());
        self.propose(&fix, "work", "proj", 3, "fix");
        self.triaged(&found[0], "patch", &fix, Some(pattern));
    }

    fn listed(&self) -> String {
        list(
            &self.replay,
            "proj",
            &Ts::new(NOW).expect("a time"),
            &|hash| self.bodies.get(hash).cloned(),
        )
    }
}

fn line<'list>(list: &'list str, start: &str) -> &'list str {
    list.lines()
        .find(|line| line.starts_with(start))
        .unwrap_or_else(|| panic!("no line starts '{start}' in:\n{list}"))
}

fn lines<'list>(list: &'list str, start: &str) -> Vec<&'list str> {
    list.lines()
        .filter(|line| line.starts_with(start))
        .collect()
}

fn rows(list: &str) -> Vec<Vec<&str>> {
    list.lines()
        .filter(|line| !line.starts_with('#'))
        .map(|line| line.split('\t').collect())
        .collect()
}

#[test]
fn a_note_is_a_row_only_once_its_task_merged_after_its_review_or_closed() {
    let mut ledger = Ledger::new();
    for task in ["T1", "T2", "T3", "T4"] {
        ledger.opened(task, "proj", "feature", LONG_AGO);
    }
    ledger.merged("T2", "2026-11-19T10:00:00Z");
    for task in ["T1", "T2", "T3", "T4"] {
        ledger.notes("proj", task, REVIEW, &["a note"]);
    }
    ledger.merged("T3", MERGE);
    ledger.closed("T4", MERGE);
    let list = ledger.listed();
    let listed: Vec<&str> = rows(&list).iter().map(|row| row[0]).collect();
    assert_eq!(
        listed,
        [format!("T3/{REVIEW}/1"), format!("T4/{REVIEW}/1")],
        "{list}"
    );
    assert_eq!(
        line(&list, "# not merged yet"),
        format!("# not merged yet: T1/{REVIEW}/1, T2/{REVIEW}/1")
    );
    assert_eq!(line(&list, "# still open"), "# still open: none");
}

#[test]
fn the_list_holds_the_projects_notes_in_order_under_its_comment_lines() {
    let mut ledger = Ledger::new();
    ledger.opened("T10", "proj", "feature", LONG_AGO);
    ledger.notes("proj", "T10", REVIEW, &["ten"]);
    ledger.merged_in_part("T10", MERGE);
    ledger.held("T9", "2026-11-20T11:00:00Z", &["nine, later"]);
    ledger.opened("T5", "other", "feature", LONG_AGO);
    ledger.notes("other", "T5", REVIEW, &["another project's"]);
    ledger.merged("T5", MERGE);
    let many: Vec<&str> = std::iter::repeat_n("one of many\twith a tab", 24).collect();
    ledger.held("T3", REVIEW, &many);
    let list = ledger.listed();
    let head: Vec<&str> = list.lines().take(8).collect();
    assert_eq!(
        head,
        [
            "# notes look list 2026-11-30T12:00:00Z",
            "# project proj",
            "# first look none",
            "# earlier look none",
            "# notes 26, shards 2",
            "# expired unread since then: none",
            "# not merged yet: none",
            "# still open: T10",
        ]
    );
    assert_eq!(
        line(&list, "# columns"),
        "# columns\tfinding\tshard\tscope\tdesign\tbody\ttext"
    );
    let rows = rows(&list);
    assert_eq!(rows.len(), 26, "{list}");
    assert_eq!(rows[0][0], format!("T3/{REVIEW}/1"));
    assert_eq!(rows[23][0], format!("T3/{REVIEW}/24"));
    assert_eq!(rows[24][0], "T9/2026-11-20T11:00:00Z/1");
    assert_eq!(rows[25][0], format!("T10/{REVIEW}/1"));
    assert_eq!([rows[0][1], rows[24][1], rows[25][1]], ["1", "1", "2"]);
    assert_eq!(rows[0][2..4], ["change", "-"]);
    assert_eq!(rows[0][4], format!("proposals/{:064x}.md", 4));
    assert_eq!(rows[0][5], "one of many with a tab");

    ledger.bodies.clear();
    let unread = ledger.listed();
    assert!(
        self::rows(&unread).iter().all(|row| row[5] == "-"),
        "{unread}"
    );
    assert_eq!(self::rows(&unread).len(), 26);
}

#[test]
fn expired_notes_are_named_since_the_earlier_look_or_within_fourteen_days() {
    let mut ledger = Ledger::new();
    let found = ledger.held("T1", LONG_AGO, &["old", "recent"]);
    ledger.event(
        "T1",
        "finding-expired",
        "2026-11-15T10:00:00Z",
        &json!({"finding": found[0]}),
    );
    ledger.event(
        "T1",
        "finding-expired",
        "2026-11-17T10:00:00Z",
        &json!({"finding": found[1]}),
    );
    let list = ledger.listed();
    assert_eq!(
        line(&list, "# expired"),
        format!("# expired unread since then: {}", found[1])
    );

    ledger.opened("T20", "proj", "notes-look", "2026-11-02T10:00:00Z");
    ledger.planned("T20", "2026-11-02T11:00:00Z");
    ledger.closed("T20", "2026-11-02T12:00:00Z");
    ledger.opened("T21", "proj", "notes-look", "2026-11-16T10:00:00Z");
    ledger.planned("T21", "2026-11-16T11:00:00Z");
    ledger.closed("T21", "2026-11-16T12:00:00Z");
    ledger.opened("T22", "proj", "notes-look", "2026-11-30T10:00:00Z");
    ledger.planned("T22", "2026-11-30T11:00:00Z");
    let list = ledger.listed();
    assert_eq!(
        line(&list, "# first look"),
        "# first look T20, opened 2026-11-02T10:00:00Z"
    );
    assert_eq!(
        line(&list, "# earlier look"),
        "# earlier look T21, opened 2026-11-16T10:00:00Z"
    );
    assert_eq!(
        line(&list, "# expired"),
        format!("# expired unread since then: {}", found[1])
    );
}

fn counted(ledger: &Ledger) -> (String, String) {
    let list = ledger.listed();
    let cells: Vec<&str> = line(&list, "# pattern\tslow\t").split('\t').collect();
    (cells[2].to_owned(), cells[3].to_owned())
}

#[test]
fn a_patterns_tasks_are_counted_once_within_28_days_and_from_its_last_search() {
    let mut ledger = Ledger::new();
    let found = ledger.held("T1", REVIEW, &["one", "two"]);
    ledger.propose("proj-fix-t1", "work", "proj", 3, "fix");
    for finding in &found {
        ledger.triaged(finding, "patch", "proj-fix-t1", Some("slow"));
    }
    ledger.patched("T2", "2026-11-25T10:00:00Z", "slow");
    ledger.patched("T3", "2026-11-01T12:00:00Z", "slow");
    ledger.patched("T4", "2026-11-02T12:00:00Z", "slow");
    let (tasks, search) = counted(&ledger);
    assert_eq!((tasks.as_str(), search.as_str()), ("T1,T2,T4", "-"));
    let list = ledger.listed();
    assert_eq!(
        line(&list, "# pattern"),
        "# pattern\tslow\tT1,T2,T4\t-\tT2/2026-11-25T10:00:00Z/1\ta note of the pattern"
    );

    ledger.propose("proj-search-slow-t20", "work", "proj", 3, "search");
    assert_eq!(counted(&ledger).1, "-");
    ledger.drop_proposal("proj-search-slow-t20", "2026-11-22T10:00:00Z");
    assert_eq!(
        counted(&ledger),
        ("T1,T2,T4".to_owned(), "-".to_owned()),
        "dropped before it was approved"
    );

    ledger.propose("proj-search-slow-t21", "work", "proj", 3, "search");
    ledger.approve("proj-search-slow-t21", "2026-11-22T10:00:00Z");
    assert_eq!(
        counted(&ledger),
        ("-".to_owned(), "proj-search-slow-t21 standing".to_owned())
    );
    ledger.drop_proposal("proj-search-slow-t21", "2026-11-22T11:00:00Z");
    assert_eq!(
        counted(&ledger),
        (
            "T2".to_owned(),
            "proj-search-slow-t21 ended 2026-11-22T11:00:00Z".to_owned()
        )
    );

    for (search, task, at, end) in [
        (
            "proj-search-slow-t22",
            "T30",
            "2026-11-23T10:00:00Z",
            "merged",
        ),
        (
            "proj-search-slow-t23",
            "T31",
            "2026-11-26T10:00:00Z",
            "closed",
        ),
    ] {
        ledger.propose(search, "work", "proj", 3, "search");
        ledger.approve(search, "2026-11-22T12:00:00Z");
        ledger.opened(task, "proj", "feature", "2026-11-22T13:00:00Z");
        ledger.take(search, task, "2026-11-22T13:00:00Z");
        assert_eq!(
            counted(&ledger),
            ("-".to_owned(), format!("{search} standing {task}"))
        );
        if end == "merged" {
            ledger.merged(task, at);
        } else {
            ledger.closed(task, at);
        }
        assert_eq!(counted(&ledger).1, format!("{search} ended {at} {task}"));
    }
    assert_eq!(counted(&ledger).0, "-");
}

#[test]
fn the_list_shows_each_note_kept_for_a_task_still_to_finish() {
    let mut ledger = Ledger::new();
    for (task, priority) in [("T1", 2), ("T2", 3), ("T3", 3), ("T4", 4)] {
        let found = ledger.held(task, REVIEW, &["kept"]);
        let fix = format!("proj-fix-{}", task.to_lowercase());
        ledger.propose(&fix, "work", "proj", priority, "fix");
        ledger.triaged(&found[0], "patch", &fix, None);
    }
    for fix in ["proj-fix-t2", "proj-fix-t3"] {
        ledger.approve(fix, MERGE);
    }
    ledger.opened("T12", "proj", "feature", MERGE);
    ledger.take("proj-fix-t2", "T12", MERGE);
    ledger.opened("T13", "proj", "feature", MERGE);
    ledger.take("proj-fix-t3", "T13", MERGE);
    ledger.merged("T13", NOW);
    ledger.drop_proposal("proj-fix-t4", MERGE);
    let list = ledger.listed();
    assert_eq!(
        lines(&list, "# kept"),
        [
            format!("# kept\tT1/{REVIEW}/1\tproj-fix-t1\t2\tkept"),
            format!("# kept\tT2/{REVIEW}/1\tproj-fix-t2\t3\tkept"),
        ]
    );
}

const LIST: &str = "# notes look list 2026-11-30T12:00:00Z
# project proj
# first look none
# earlier look none
# notes 4, shards 1
# expired unread since then: none
# not merged yet: none
# still open: T4
# pattern\tdouble\tT8,T9\t-\tT9/2026-11-20T10:00:00Z/1\ttwice
# pattern\tlate\t-\tproj-search-late-t5 standing\tT9/2026-11-20T10:00:00Z/2\tlate
# kept\tT6/2026-11-20T10:00:00Z/1\tproj-fix\t2\tkept
# columns\tfinding\tshard\tscope\tdesign\tbody\ttext
T1/2026-11-20T10:00:00Z/1\t1\tchange\t-\tproposals/a.md\tone
T2/2026-11-20T10:00:00Z/1\t1\tchange\t-\tproposals/b.md\ttwo
T3/2026-11-20T10:00:00Z/1\t1\tchange\t-\tproposals/c.md\tthree
T4/2026-11-20T10:00:00Z/1\t1\tchange\t-\tproposals/d.md\tfour
";

const FIRST: &str = "T1/2026-11-20T10:00:00Z/1";
const SECOND: &str = "T2/2026-11-20T10:00:00Z/1";
const THIRD: &str = "T3/2026-11-20T10:00:00Z/1";
const FOURTH: &str = "T4/2026-11-20T10:00:00Z/1";

fn patch(finding: &str, cause: &str, pattern: &str, ground: &str) -> String {
    format!("{finding}\tpatch\t{cause}\t{pattern}\t{ground}\tbin/a:1 does it\n")
}

fn dropped(finding: &str, ground: &str, reason: &str) -> String {
    format!("{finding}\tdrop\t-\t-\t{ground}\t{reason}\n")
}

fn clean() -> [String; 4] {
    [
        patch(FIRST, "one", "-", "-"),
        patch(SECOND, "one", "other", "-"),
        dropped(THIRD, "gone", "bin/a:2 no longer has it"),
        dropped(FOURTH, "repeat", &format!("{SECOND} says it")),
    ]
}

const CAUSE: &str = "one\tS\tsmall\t3\t-\tmend it\n";

fn problems(list: &str, rows: &str, causes: &str) -> Vec<String> {
    check("proj", list, rows, causes, &|cause| cause != "bodiless")
        .err()
        .unwrap_or_default()
        .iter()
        .map(LookProblem::to_string)
        .collect()
}

fn with(row: usize, text: &str) -> String {
    let mut rows = clean();
    rows[row] = text.to_owned();
    rows.concat()
}

#[test]
fn a_clean_look_prints_its_counts() {
    let text = check("proj", LIST, &clean().concat(), CAUSE, &|_| true)
        .unwrap_or_else(|problems| panic!("{problems:?}"));
    assert_eq!(
        text,
        "4 notes: 2 into 1 causes, 2 dropped\n\
         dropped: 1 gone, 0 no effect now, 1 repeats, 0 harmless wording\n\
         0 faults a user would hit that no reviewer had marked\n\
         search: none\n"
    );
}

#[test]
fn each_fault_of_a_looks_files_is_one_problem_line() {
    let row = |fields: &str| format!("{FIRST}\t{fields}\n");
    let cases: Vec<(String, &str)> = vec![
        (
            row("patch\tone\t-\t-"),
            "rows.tsv:1: not six tab-separated fields",
        ),
        (
            row("mend\t-\t-\t-\tbin/a:1"),
            "rows.tsv:1: the fate is patch or drop, not 'mend'",
        ),
        (
            row("patch\tOne\t-\t-\tbin/a:1"),
            "rows.tsv:1: a patch names its cause's slug and a drop '-', not 'One'",
        ),
        (
            row("patch\tone\tA b\t-\tbin/a:1"),
            "rows.tsv:1: a patch names a pattern's slug or '-' and a drop '-', not 'A b'",
        ),
        (
            row("patch\tone\t-\tgone\tbin/a:1"),
            "rows.tsv:1: the ground is gone, no-effect, repeat or harmless for a drop, user or '-' \
             for a patch, not 'gone'",
        ),
        (row("patch\tone\t-\t-\t "), "rows.tsv:1: no reason"),
        (
            row("drop\t-\t-\tgone\tit is gone"),
            "rows.tsv:1: the reason names nothing a reader can open",
        ),
        (
            row("patch\ttwo\t-\t-\tbin/a:1"),
            "rows.tsv:1: no row for the cause two in causes.tsv",
        ),
        (
            dropped(FIRST, "repeat", &format!("bin/a:1, as {SECOND} says")),
            "",
        ),
        (
            dropped(FIRST, "repeat", "bin/a:1 says it"),
            "rows.tsv:1: a repeat names the finding that stays",
        ),
        (
            dropped(FIRST, "repeat", &format!("{THIRD} says it")),
            "rows.tsv:1: a repeat names the finding that stays",
        ),
        (
            dropped(FIRST, "repeat", &format!("{THIRD}, not {SECOND}")),
            "rows.tsv:1: a repeat names the finding that stays",
        ),
        (
            dropped(FIRST, "repeat", "T6/2026-11-20T10:00:00Z/1 is kept"),
            "",
        ),
    ];
    for (first, expected) in cases {
        let found = problems(LIST, &with(0, &first), CAUSE);
        let expected: Vec<&str> = Some(expected)
            .filter(|text| !text.is_empty())
            .into_iter()
            .collect();
        assert_eq!(found, expected, "{first}");
    }

    let rows = clean().concat();
    assert_eq!(
        problems(
            LIST,
            &format!("{rows}{}", patch(FIRST, "one", "-", "-")),
            CAUSE
        ),
        [format!("rows.tsv:5: a second row for {FIRST}")]
    );
    let stranger = "T5/2026-11-20T10:00:00Z/1";
    assert_eq!(
        problems(
            LIST,
            &format!("{rows}{}", patch(stranger, "one", "-", "-")),
            CAUSE
        ),
        [format!("rows.tsv:5: {stranger} is not on the list")]
    );
    assert_eq!(
        problems(LIST, &with(3, ""), CAUSE),
        [format!("{FOURTH}: on the list, with no row")]
    );
    let cut: String = LIST
        .lines()
        .filter(|line| !line.starts_with(FOURTH))
        .map(|line| format!("{line}\n"))
        .collect();
    assert_eq!(
        problems(&cut, &with(3, ""), CAUSE),
        ["list.tsv: 3 rows, and its first lines say 4"]
    );
    assert_eq!(
        problems("# nothing\n", &rows, CAUSE),
        ["list.tsv: not the list of a notes look"]
    );
    assert_eq!(
        problems("nothing\n", &rows, CAUSE),
        ["list.tsv:1: not a line of the list"]
    );
    assert_eq!(
        problems(
            &LIST.replace("# project proj", "# project far"),
            &rows,
            CAUSE
        ),
        ["list.tsv: the list of far, not of proj"]
    );
}

#[test]
fn each_fault_of_a_cause_is_one_problem_line() {
    let cases = [
        (
            "one\tS\tsmall\t3\t-",
            "causes.tsv:1: not six tab-separated fields",
        ),
        (
            "one\tL\tsmall\t3\t-\tm",
            "causes.tsv:1: the size is S or M, and M for a search, not 'L'",
        ),
        (
            "one\tS\tfeature\t3\t-\tm",
            "causes.tsv:1: this cause's path is small, not 'feature'",
        ),
        (
            "one\tM\tsmall\t3\t-\tm",
            "causes.tsv:1: this cause's path is feature, not 'small'",
        ),
        (
            "one\tS\tsmall\t2\t-\tm",
            "causes.tsv:1: the priority is 3, or 2 with a user's fault, not '2'",
        ),
        (
            "one\tS\tsmall\t3\tT4 closed\tm",
            "causes.tsv:1: after is '-', 'T<n> merged' or 'T<n> phase <k> merged', not 'T4 closed'",
        ),
        (
            "one\tS\tsmall\t3\tT1 merged\tm",
            "causes.tsv:1: T1 is not on the list's '# still open' line",
        ),
        ("one\tS\tsmall\t3\tT4 merged\tm", ""),
        ("one\tS\tsmall\t3\tT4 phase 2 merged\tm", ""),
        ("one\tS\tsmall\t3\t-\t ", "causes.tsv:1: no summary"),
    ];
    for (cause, expected) in cases {
        let found = problems(LIST, &clean().concat(), &format!("{cause}\n"));
        let expected: Vec<&str> = Some(expected)
            .filter(|text| !text.is_empty())
            .into_iter()
            .collect();
        assert_eq!(found, expected, "{cause}");
    }

    let rows = clean().concat();
    assert_eq!(
        problems(LIST, &rows, &format!("{CAUSE}{CAUSE}")),
        ["causes.tsv:2: a second row for the cause one"]
    );
    assert_eq!(
        problems(LIST, &rows, &format!("{CAUSE}two\tS\tsmall\t3\t-\tm\n")),
        ["causes.tsv:2: no note's cause is two"]
    );
    assert_eq!(
        problems(
            LIST,
            &with(0, &patch(FIRST, "bodiless", "-", "-")),
            &format!("{CAUSE}bodiless\tS\tsmall\t3\t-\tm\n")
        ),
        ["causes.tsv:2: no file causes/bodiless.md"]
    );
    assert_eq!(
        problems(
            LIST,
            &with(0, &patch(FIRST, "No", "-", "-")),
            &format!("{CAUSE}No\tS\tsmall\t3\t-\tm\n")
        ),
        [
            "rows.tsv:1: a patch names its cause's slug and a drop '-', not 'No'",
            "causes.tsv:2: a cause is a slug of lower-case letters, digits and hyphens, not 'No'",
        ]
    );
}

#[test]
fn a_row_with_a_fault_still_stands_for_its_note() {
    let rows = [
        patch(FIRST, "one", "-", "-").replace("bin/a:1 does it", " "),
        dropped(SECOND, "repeat", &format!("{FIRST} says it")),
        dropped(THIRD, "gone", "bin/a:2"),
        dropped(FOURTH, "gone", "bin/a:2"),
    ]
    .concat();
    assert_eq!(problems(LIST, &rows, CAUSE), ["rows.tsv:1: no reason"]);
}

#[test]
fn a_cause_of_size_s_holds_ten_notes_and_no_more() {
    let findings: Vec<String> = (1..=11).map(|task| format!("T{task}/{REVIEW}/1")).collect();
    let mut list = LIST
        .lines()
        .take_while(|line| !line.starts_with('T'))
        .map(|line| format!("{}\n", line.replace("# notes 4", "# notes 11")))
        .collect::<String>();
    let mut rows = String::new();
    for finding in &findings {
        list.push_str(&format!("{finding}\t1\tchange\t-\t-\tx\n"));
        rows.push_str(&patch(finding, "one", "-", "-"));
    }
    assert_eq!(
        problems(&list, &rows, CAUSE),
        ["causes.tsv:1: size S holds up to 10 notes, not 11"]
    );
    assert_eq!(
        problems(&list, &rows, "one\tM\tfeature\t3\t-\tm\n"),
        Vec::<String>::new()
    );
}

#[test]
fn a_users_fault_takes_priority_2_the_path_bug_and_no_pattern_or_search() {
    let user = with(0, &patch(FIRST, "one", "-", "user"));
    let cause = "one\tS\tbug\t2\t-\tm\n";
    assert_eq!(problems(LIST, &user, cause), Vec::<String>::new());
    assert_eq!(
        problems(LIST, &user, "one\tS\tbug\t3\t-\tm\n"),
        ["rows.tsv:1: one holds a user fault, so its priority is 2"]
    );
    let refused = "rows.tsv:1: a user fault has no pattern and does not wait for a search";
    assert_eq!(
        problems(LIST, &with(0, &patch(FIRST, "one", "new", "user")), cause),
        [refused]
    );
    let found = problems(
        LIST,
        &with(0, &patch(FIRST, "search-double", "-", "user")),
        &format!("{CAUSE}search-double\tM\tbug\t2\t-\tm\n"),
    );
    assert!(found.contains(&refused.to_owned()), "{found:?}");
    let repeat = with(3, &dropped(FOURTH, "repeat", &format!("{FIRST} says it")));
    let repeat = repeat.replace(
        &patch(FIRST, "one", "-", "-"),
        &patch(FIRST, "one", "-", "user"),
    );
    assert_eq!(problems(LIST, &repeat, cause), Vec::<String>::new());
}

#[test]
fn two_tasks_of_the_list_and_a_third_in_the_rows_make_a_search_due() {
    let rows = with(0, &patch(FIRST, "one", "double", "-"));
    assert_eq!(
        problems(LIST, &rows, CAUSE),
        [
            "pattern double is in the notes of 3 tasks (T1, T8, T9): its notes go into the cause \
          search-double"
        ]
    );
    let rows = with(0, &patch(FIRST, "search-double", "double", "-"));
    let causes = format!("{CAUSE}search-double\tM\tfeature\t3\t-\tm\n");
    let text = check("proj", LIST, &rows, &causes, &|_| true)
        .unwrap_or_else(|problems| panic!("{problems:?}"));
    assert!(text.ends_with("search: double (T1, T8, T9)\n"), "{text}");

    let small = format!("{CAUSE}search-double\tS\tsmall\t3\t-\tm\n");
    assert_eq!(
        problems(LIST, &rows, &small),
        [
            "causes.tsv:2: the size is S or M, and M for a search, not 'S'",
            "causes.tsv:2: this cause's path is feature, not 'small'",
        ]
    );

    let ended = LIST.replace(
        "T8,T9\t-",
        "T8,T9\tproj-search-double-t5 ended 2026-11-20T10:00:00Z",
    );
    assert_eq!(
        problems(&ended, &rows, &causes),
        ["search-double: this search is not due"],
        "a row whose review is not after the last search does not count"
    );
}

#[test]
fn a_search_that_stands_or_has_too_few_tasks_is_not_due() {
    for pattern in ["late", "new"] {
        let cause = format!("search-{pattern}");
        let rows = with(0, &patch(FIRST, &cause, pattern, "-"));
        let causes = format!("{CAUSE}{cause}\tM\tfeature\t3\t-\tm\n");
        assert_eq!(
            problems(LIST, &rows, &causes),
            [format!("{cause}: this search is not due")]
        );
    }
}

#[test]
fn of_the_due_patterns_with_a_patch_on_the_list_the_most_tasks_go_first() {
    let list = LIST.replace(
        "# pattern\tlate\t-\tproj-search-late-t5 standing",
        "# pattern\tlate\tT7,T8,T9\t-",
    );
    let both = [
        patch(FIRST, "one", "double", "-"),
        patch(SECOND, "search-late", "late", "-"),
        dropped(THIRD, "gone", "bin/a:2"),
        dropped(FOURTH, "gone", "bin/a:2"),
    ]
    .concat();
    let causes = format!("{CAUSE}search-late\tM\tfeature\t3\t-\tm\n");
    let text = check("proj", &list, &both, &causes, &|_| true)
        .unwrap_or_else(|problems| panic!("{problems:?}"));
    assert!(
        text.ends_with("search: late (T2, T7, T8, T9)\nalso due: double\n"),
        "{text}"
    );

    let other = both
        .replace("\tone\tdouble", "\tsearch-double\tdouble")
        .replace("\tsearch-late\tlate", "\tone\tlate");
    assert_eq!(
        problems(
            &list,
            &other,
            &format!("{CAUSE}search-double\tM\tfeature\t3\t-\tm\n")
        ),
        [
            "pattern late is in the notes of 4 tasks (T2, T7, T8, T9): its notes go into the \
             cause search-late",
            "search-double: a second search: this look's is search-late",
        ]
    );

    let tied = list.replace("T7,T8,T9\t-", "T8,T9\t-");
    let text = check(
        "proj",
        &tied,
        &[
            patch(FIRST, "search-double", "double", "-"),
            patch(SECOND, "one", "late", "-"),
            dropped(THIRD, "gone", "bin/a:2"),
            dropped(FOURTH, "gone", "bin/a:2"),
        ]
        .concat(),
        &format!("{CAUSE}search-double\tM\tfeature\t3\t-\tm\n"),
        &|_| true,
    )
    .unwrap_or_else(|problems| panic!("{problems:?}"));
    assert!(
        text.ends_with("search: double (T1, T8, T9)\nalso due: late\n"),
        "{text}"
    );

    let passed = [
        patch(FIRST, "search-double", "double", "-"),
        patch(SECOND, "one", "-", "-"),
        dropped(THIRD, "gone", "bin/a:2"),
        dropped(FOURTH, "gone", "bin/a:2"),
    ]
    .concat();
    let text = check(
        "proj",
        &list,
        &passed,
        &format!("{CAUSE}search-double\tM\tfeature\t3\t-\tm\n"),
        &|_| true,
    )
    .unwrap_or_else(|problems| panic!("{problems:?}"));
    assert!(text.ends_with("search: double (T1, T8, T9)\n"), "{text}");
}

#[test]
fn the_check_reads_the_list_the_command_writes() {
    let mut ledger = Ledger::new();
    ledger.patched("T1", REVIEW, "slow");
    ledger.patched("T2", REVIEW, "slow");
    let kept = ledger.held("T3", REVIEW, &["kept"]);
    ledger.propose("proj-fix-t3", "work", "proj", 2, "fix");
    ledger.triaged(&kept[0], "patch", "proj-fix-t3", None);
    ledger.opened("T4", "proj", "feature", LONG_AGO);
    let found = ledger.notes("proj", "T4", REVIEW, &["a third", "said before"]);
    ledger.merged_in_part("T4", MERGE);
    let list = ledger.listed();
    let rows = [
        patch(&found[0], "search-slow", "slow", "-"),
        dropped(&found[1], "repeat", &format!("{} says it", kept[0])),
    ]
    .concat();
    let text = check(
        "proj",
        &list,
        &rows,
        "search-slow\tM\tfeature\t3\tT4 merged\tm\n",
        &|_| true,
    );
    let text = text.unwrap_or_else(|problems| panic!("{problems:?}\n{list}"));
    assert_eq!(
        text,
        "2 notes: 1 into 1 causes, 1 dropped\n\
         dropped: 0 gone, 0 no effect now, 1 repeats, 0 harmless wording\n\
         0 faults a user would hit that no reviewer had marked\n\
         search: slow (T1, T2, T4)\n"
    );
}

const LOOK: &str = "T9";
const CAUSE_ONE: &str = "proj-notes-one-t9";
const CAUSE_TWO: &str = "proj-notes-two-t9";
const TWO_CAUSES: &str = "one\tS\tsmall\t3\tT8 merged\tmend one\ntwo\tS\tbug\t2\t-\tmend two\n";

struct Looked {
    ledger: Ledger,
    list: String,
    rows: String,
    causes: String,
    said: BTreeMap<String, String>,
}

impl Ledger {
    fn found(&mut self, task: &str, text: &str) -> String {
        self.held(task, REVIEW, &[text]).remove(0)
    }

    fn found_open(&mut self, task: &str, text: &str) -> String {
        self.opened(task, "proj", "feature", LONG_AGO);
        let found = self.notes("proj", task, REVIEW, &[text]).remove(0);
        self.merged_in_part(task, MERGE);
        found
    }

    fn expire(&mut self, finding: &str) {
        let task = finding.split('/').next().expect("a task").to_owned();
        self.event(&task, "finding-expired", NOW, &json!({"finding": finding}));
    }

    fn folded(&mut self, event: &Value) {
        self.replay
            .fold_line(event.to_string().as_bytes())
            .expect("the line folds");
    }

    fn perform(&mut self, step: ApplyStep) {
        let at = Ts::new(NOW).expect("a time");
        let unchecked = Err(String::new());
        let event = match step {
            ApplyStep::Propose {
                proposal,
                fields,
                body,
            } => {
                let hash = BodyHash::of(body.as_bytes());
                self.bodies.insert(hash.clone(), body);
                proposing::propose(&self.replay, &proposal, &fields, &hash, &unchecked, &at)
            }
            ApplyStep::Amend {
                proposal,
                fields,
                body,
            } => {
                let hash = BodyHash::of(body.as_bytes());
                self.bodies.insert(hash.clone(), body);
                proposing::amend(
                    &self.replay,
                    &proposal,
                    &fields,
                    Some(&hash),
                    &unchecked,
                    &at,
                )
                .map(|event| event.expect("the body changes"))
            }
            ApplyStep::Triage {
                finding,
                fate,
                proposal,
                pattern,
            } => triage(
                &self.replay,
                &finding,
                fate,
                proposal.as_ref(),
                pattern.as_deref(),
                &at,
            ),
            ApplyStep::Approve { proposal, reason } => {
                proposing::approve(&self.replay, &proposal, &Approver::Coordinator(reason), &at)
            }
            ApplyStep::Drop { proposal, reason } => {
                proposing::drop(&self.replay, &proposal, &reason, &at)
            }
        }
        .expect("the step is one the ledger takes");
        self.folded(&Value::Object(event.object().expect("an event")));
    }

    fn state_of(&self, proposal: &str) -> Option<ProposalState> {
        self.replay
            .queue
            .proposals()
            .state(&ProposalId::new(proposal).expect("a proposal"))
    }

    fn finding(&self, finding: &str) -> FindingState {
        self.replay
            .findings
            .state(&FindingId::new(finding).expect("a finding"))
            .expect("recorded")
    }

    fn body_of(&self, proposal: &str) -> &str {
        let id = ProposalId::new(proposal).expect("a proposal");
        let held = self.replay.queue.proposals().get(&id).expect("proposed");
        &self.bodies[&held.body]
    }
}

impl Looked {
    fn new(ledger: Ledger, rows: &[String], causes: &str) -> Looked {
        let list = ledger.listed();
        let said = BTreeMap::from([
            ("one".to_owned(), "Make one right.\n".to_owned()),
            ("two".to_owned(), "Make two right.\n".to_owned()),
        ]);
        Looked {
            ledger,
            list,
            rows: rows.concat(),
            causes: causes.to_owned(),
            said,
        }
    }

    fn plan_for(&self, task: &str) -> Result<Applying, ApplyError> {
        let files = LookFiles {
            list: &self.list,
            rows: &self.rows,
            causes: &self.causes,
            bodies: &self.said,
        };
        apply(
            &self.ledger.replay,
            "proj",
            &TaskId::new(task).expect("a task"),
            &files,
            &|hash| self.ledger.bodies.get(hash).cloned(),
        )
    }

    fn plan(&self) -> Applying {
        self.plan_for(LOOK)
            .unwrap_or_else(|refused| panic!("{refused}"))
    }

    fn write(&mut self, writes: usize) -> usize {
        let mut written = 0;
        for _ in 0..4 {
            for step in self.plan().steps {
                if written == writes {
                    return written;
                }
                self.ledger.perform(step);
                written += 1;
            }
        }
        written
    }

    fn run(&mut self) -> Applying {
        self.write(usize::MAX);
        let plan = self.plan();
        assert_eq!(plan.steps, [], "the run ends");
        plan
    }
}

fn left(applying: &Applying) -> Vec<String> {
    applying.left.iter().map(ToString::to_string).collect()
}

fn two_causes() -> (Looked, [String; 5]) {
    let mut ledger = Ledger::new();
    let found = [
        ledger.found("T1", "first line\n    second line\n\n    fourth line"),
        ledger.found("T2", "two"),
        ledger.found("T3", &"é".repeat(130)),
        ledger.found("T4", "four"),
        ledger.found_open("T8", "five"),
    ];
    ledger.opened(LOOK, "proj", "notes-look", LONG_AGO);
    let [first, second, third, fourth, fifth] = &found;
    let rows = [
        patch(first, "one", "shape", "-"),
        patch(second, "two", "-", "user"),
        dropped(third, "gone", "bin/a:2 no longer has it"),
        dropped(fourth, "repeat", &format!("{second} says it")),
        dropped(fifth, "harmless", "bin/a:3 reads well"),
    ];
    (Looked::new(ledger, &rows, TWO_CAUSES), found)
}

#[test]
fn applying_a_look_approves_one_proposal_for_each_cause_and_gives_each_note_its_fate() {
    let (mut look, [first, second, third, fourth, fifth]) = two_causes();
    let end = look.run();
    let ledger = &look.ledger;
    let queue = &ledger.replay.queue;

    assert_eq!(left(&end), Vec::<String>::new());
    assert_eq!(
        end.report,
        format!(
            "5 notes: 2 into 2 causes, 3 dropped\n\
             dropped: 1 gone, 0 no effect now, 1 repeats, 1 harmless wording\n\
             1 faults a user would hit that no reviewer had marked\n\
             search: none\n\
             ## Dropped\n\
             {fifth} (harmless): five: bin/a:3 reads well\n\
             {third} (gone): {}: bin/a:2 no longer has it\n\
             {fourth} (repeat): four: {second} says it\n",
            "é".repeat(120)
        )
    );
    for (cause, task) in [(CAUSE_ONE, "T1"), (CAUSE_TWO, "T2")] {
        let id = ProposalId::new(cause).expect("a proposal");
        assert_eq!(ledger.state_of(cause), Some(ProposalState::Approved));
        assert_eq!(queue.project(&id), Some("proj"));
        assert_eq!(
            queue.from(&id),
            [task, LOOK].map(|task| TaskId::new(task).expect("a task"))
        );
        let held = queue.proposals().get(&id).expect("proposed");
        assert_eq!(held.kind, ProposalKind::Work);
    }
    assert_eq!(
        ledger.body_of(CAUSE_ONE),
        format!(
            "Make one right.\n\n## Notes\n\n### {first}\n\n\
             - Note 1 (change): first line\n    second line\n\n    fourth line\n"
        )
    );
    for found in [&first, &second] {
        assert_eq!(ledger.finding(found), FindingState::Kept);
    }
    for found in [&third, &fourth, &fifth] {
        assert_eq!(ledger.finding(found), FindingState::LetGo);
    }
    let listed = ledger.replay.findings.listed();
    let pattern = |found: &str| {
        listed
            .iter()
            .find(|listed| listed.finding.as_str() == found)
            .and_then(|listed| listed.pattern.as_deref())
    };
    assert_eq!(pattern(&first), Some("shape"));
    assert_eq!(pattern(&second), None);
}

#[test]
fn each_cause_keeps_the_fields_of_its_row() {
    let (mut look, _) = two_causes();
    let steps = look.plan().steps;
    let [
        ApplyStep::Propose { fields: one, .. },
        ApplyStep::Propose { fields: two, .. },
    ] = steps.as_slice()
    else {
        panic!("{steps:?}");
    };
    assert_eq!(one.summary.as_deref(), Some("mend one"));
    assert_eq!(one.priority, Some(3));
    assert_eq!(one.size, Some(ProposalSize::Small));
    assert_eq!(one.path.as_deref(), Some("small"));
    assert_eq!(one.after, Some(vec!["T8 merged".to_owned()]));
    assert_eq!(two.priority, Some(2));
    assert_eq!(two.path.as_deref(), Some("bug"));
    assert_eq!(two.after, None);
    look.run();
}

fn ended(look: &Looked, found: &[String]) -> Vec<String> {
    let ledger = &look.ledger;
    [CAUSE_ONE, CAUSE_TWO]
        .iter()
        .map(|cause| format!("{:?}: {}", ledger.state_of(cause), ledger.body_of(cause)))
        .chain(
            found
                .iter()
                .map(|found| format!("{:?}", ledger.finding(found))),
        )
        .collect()
}

#[test]
fn an_apply_stopped_anywhere_runs_on_to_the_end_of_an_unbroken_one() {
    let (mut whole, found) = two_causes();
    let writes = whole.write(usize::MAX);
    assert_eq!(writes, 9);
    for stop in 0..writes {
        let (mut look, _) = two_causes();
        look.write(stop);
        let fated = found
            .iter()
            .all(|found| look.ledger.finding(found) != FindingState::Pending);
        for cause in [CAUSE_ONE, CAUSE_TWO] {
            assert!(
                fated || look.ledger.state_of(cause) != Some(ProposalState::Approved),
                "{cause} is approved with a note pending after {stop} writes"
            );
        }
        look.run();
        assert_eq!(ended(&look, &found), ended(&whole, &found), "{stop}");
    }
}

fn pair() -> (Looked, [String; 3]) {
    let mut ledger = Ledger::new();
    let found = [
        ledger.found("T1", "kept in"),
        ledger.found("T2", "gone meanwhile"),
        ledger.found_open("T8", "alone"),
    ];
    ledger.opened(LOOK, "proj", "notes-look", LONG_AGO);
    let [first, second, third] = &found;
    let rows = [
        patch(first, "one", "-", "-"),
        patch(second, "one", "-", "-"),
        patch(third, "two", "-", "user"),
    ];
    (Looked::new(ledger, &rows, TWO_CAUSES), found)
}

#[test]
fn a_note_that_expired_is_in_no_approved_body_and_an_emptied_cause_is_not_approved() {
    for stop in [0, 2] {
        let (mut look, [first, second, third]) = pair();
        look.write(stop);
        look.ledger.expire(&second);
        look.ledger.expire(&third);
        let emptied = ApplyStep::Drop {
            proposal: ProposalId::new(CAUSE_TWO).expect("a proposal"),
            reason: "its notes were all left".to_owned(),
        };
        assert_eq!(look.plan().steps.contains(&emptied), stop == 2, "{stop}");
        let end = look.run();
        let ledger = &look.ledger;

        assert_eq!(
            left(&end),
            [
                format!("left: {second}: expired"),
                format!("left: {third}: expired"),
            ],
            "{stop}"
        );
        assert_eq!(ledger.state_of(CAUSE_ONE), Some(ProposalState::Approved));
        assert!(ledger.body_of(CAUSE_ONE).contains(&first), "{stop}");
        assert!(!ledger.body_of(CAUSE_ONE).contains(&second), "{stop}");
        assert_eq!(
            ledger.state_of(CAUSE_TWO),
            (stop == 2).then_some(ProposalState::Dropped),
            "{stop}"
        );
    }
}

#[test]
fn a_note_given_another_fate_is_named_with_it() {
    let (mut look, [_, second, _]) = pair();
    look.ledger
        .propose("proj-other", "work", "proj", 3, "other");
    look.ledger.triaged(&second, "patch", "proj-other", None);
    let end = look.run();
    assert_eq!(left(&end), [format!("left: {second}: patch proj-other")]);
    assert!(!look.ledger.body_of(CAUSE_ONE).contains(&second));
}

#[test]
fn a_repeat_of_a_note_that_was_left_stays_pending() {
    let (mut look, [_, second, _, fourth, _]) = two_causes();
    look.ledger.expire(&second);
    let end = look.run();
    assert_eq!(
        left(&end),
        [
            format!("left: {second}: expired"),
            format!("left: {fourth}: pending"),
        ]
    );
    assert_eq!(look.ledger.finding(&fourth), FindingState::Pending);
    assert!(!end.report.contains(&format!("{fourth} (repeat)")));
}

fn kept_repeat() -> (Looked, String) {
    let mut ledger = Ledger::new();
    let kept = ledger.found("T6", "kept before");
    ledger.propose("proj-fix", "work", "proj", 3, "fix");
    ledger.triaged(&kept, "patch", "proj-fix", None);
    let again = ledger.found("T7", "said again");
    ledger.opened(LOOK, "proj", "notes-look", LONG_AGO);
    let rows = [dropped(&again, "repeat", &format!("{kept} says it"))];
    (Looked::new(ledger, &rows, ""), again)
}

#[test]
fn a_repeat_of_a_kept_note_is_dropped_only_while_its_fault_is_in_hand() {
    let (mut held, again) = kept_repeat();
    assert_eq!(left(&held.run()), Vec::<String>::new());
    assert_eq!(held.ledger.finding(&again), FindingState::LetGo);

    let (mut let_go, again) = kept_repeat();
    let_go.ledger.drop_proposal("proj-fix", NOW);
    assert_eq!(left(&let_go.run()), [format!("left: {again}: pending")]);
    assert_eq!(let_go.ledger.finding(&again), FindingState::Pending);

    let (mut fixed, again) = kept_repeat();
    fixed.ledger.approve("proj-fix", NOW);
    fixed.ledger.opened("T20", "proj", "small", NOW);
    fixed.ledger.take("proj-fix", "T20", NOW);
    fixed.ledger.merged("T20", NOW);
    assert_eq!(left(&fixed.run()), Vec::<String>::new());
    assert_eq!(fixed.ledger.finding(&again), FindingState::LetGo);

    let (mut unmet, again) = kept_repeat();
    unmet.ledger.approve("proj-fix", NOW);
    unmet.ledger.opened("T20", "proj", "small", NOW);
    unmet.ledger.take("proj-fix", "T20", NOW);
    unmet.ledger.closed("T20", NOW);
    assert_eq!(left(&unmet.run()), [format!("left: {again}: pending")]);
}

#[test]
fn a_cause_dropped_before_its_approval_is_named_while_it_holds_notes() {
    let (mut early, _) = two_causes();
    early.write(7);
    early.ledger.drop_proposal(CAUSE_TWO, NOW);
    assert_eq!(left(&early.run()), [format!("left: {CAUSE_TWO}: dropped")]);
    assert_eq!(
        early.ledger.state_of(CAUSE_ONE),
        Some(ProposalState::Approved)
    );

    let (mut done, _) = two_causes();
    done.run();
    done.ledger.drop_proposal(CAUSE_TWO, NOW);
    assert_eq!(left(&done.run()), Vec::<String>::new());
}

#[test]
fn a_note_added_to_a_cause_before_its_approval_is_written_into_its_body() {
    let (mut look, [_, second, _]) = pair();
    let rows = look.rows.clone();
    look.rows = rows.replace(
        &patch(&second, "one", "-", "-"),
        &dropped(&second, "gone", "bin/a:2 no longer has it"),
    );
    assert_eq!(look.write(2), 2);
    look.rows = rows;
    look.run();
    assert!(look.ledger.body_of(CAUSE_ONE).contains(&second));
    assert_eq!(look.ledger.finding(&second), FindingState::Kept);
}

#[test]
fn a_note_that_an_approved_body_does_not_hold_is_left_pending() {
    let (mut look, [_, second, _, fourth, _]) = two_causes();
    look.said
        .insert("one".to_owned(), a_cause_quoting_heading(&fourth));
    look.ledger.expire(&second);
    look.run();
    look.rows = look.rows.replace(
        &dropped(&fourth, "repeat", &format!("{second} says it")),
        &patch(&fourth, "one", "-", "-"),
    );
    let end = look.plan();
    assert_eq!(end.steps, []);
    assert_eq!(
        left(&end),
        [
            format!("left: {second}: expired"),
            format!("left: {fourth}: pending"),
        ]
    );
}

fn a_cause_quoting_heading(finding: &str) -> String {
    format!("Make one right.\n\n### {finding}\n\nSee it there.\n")
}

#[test]
fn a_note_heading_in_a_causes_own_text_counts_as_no_note_of_its_body() {
    let (mut look, [first, second, third]) = pair();
    look.said
        .insert("one".to_owned(), a_cause_quoting_heading(&third));
    assert_eq!(left(&look.run()), Vec::<String>::new());
    for cause in [CAUSE_ONE, CAUSE_TWO] {
        assert_eq!(look.ledger.state_of(cause), Some(ProposalState::Approved));
    }
    for found in [&first, &second, &third] {
        assert_eq!(look.ledger.finding(found), FindingState::Kept);
    }

    let (mut expired, [_, second, _]) = pair();
    expired
        .said
        .insert("one".to_owned(), a_cause_quoting_heading(&second));
    expired.ledger.expire(&second);
    assert_eq!(left(&expired.run()), [format!("left: {second}: expired")]);
    for cause in [CAUSE_ONE, CAUSE_TWO] {
        assert_eq!(
            expired.ledger.state_of(cause),
            Some(ProposalState::Approved)
        );
    }
}

#[test]
fn a_note_left_after_the_proposals_takes_its_task_out_of_from() {
    let (mut look, [_, second, _]) = pair();
    assert_eq!(look.write(2), 2);
    look.ledger.expire(&second);
    look.run();
    let id = ProposalId::new(CAUSE_ONE).expect("a proposal");
    assert_eq!(
        look.ledger.replay.queue.from(&id),
        ["T1", LOOK].map(|task| TaskId::new(task).expect("a task"))
    );
}

#[test]
fn apply_refuses_before_it_writes() {
    let (look, _) = two_causes();
    assert!(matches!(
        look.plan_for("T77"),
        Err(ApplyError::NoTask(task)) if task.as_str() == "T77"
    ));

    let (mut taken, _) = two_causes();
    taken.ledger.propose(CAUSE_TWO, "work", "proj", 3, "other");
    let refused = taken.plan_for(LOOK).expect_err("the id is taken");
    assert!(
        refused.to_string().starts_with(&format!("{CAUSE_TWO}: ")),
        "{refused}"
    );

    let (mut wrong, _) = two_causes();
    wrong.causes = String::new();
    assert!(matches!(
        wrong.plan_for(LOOK),
        Err(ApplyError::Problems(problems)) if !problems.is_empty()
    ));
}
