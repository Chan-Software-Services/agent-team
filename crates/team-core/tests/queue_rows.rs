#![allow(
    clippy::unwrap_used,
    reason = "a failed expectation is the test's report"
)]

use std::collections::BTreeMap;

use team_core::queue::rows::{Earlier, Entry, List, Verdict, check, list, verdicts};

const HEAD: &str = "item\tshard\tproject\treadiness\tstate\tkind\tpriority\tsize\topened\ttakes\tmoved\twaits\tbody\tbefore\tsummary";

fn entry(item: &str) -> Entry {
    Entry {
        item: item.to_owned(),
        project: "proj".to_owned(),
        readiness: "ready".to_owned(),
        state: "approved".to_owned(),
        kind: "work".to_owned(),
        priority: "1".to_owned(),
        size: "S".to_owned(),
        opened: None,
        takes: Vec::new(),
        moved: None,
        waits: Vec::new(),
        body: "proposals/0a.md".to_owned(),
        bytes: 10,
        summary: "an item".to_owned(),
    }
}

fn column(text: &str, at: usize) -> Vec<&str> {
    text.lines()
        .filter(|line| !line.starts_with('#'))
        .map(|line| line.split('\t').nth(at).unwrap())
        .collect()
}

#[test]
fn a_list_opens_with_four_comment_lines_and_gives_each_item_its_columns() {
    let mut carrier = entry("b-carrier");
    carrier.takes = vec!["c-one".to_owned(), "c-two".to_owned()];
    carrier.opened = Some("T7".to_owned());
    carrier.moved = Some("2026-11-12T08:00:00Z".to_owned());
    carrier.waits = vec!["after T3".to_owned(), "a\tdate\nlater".to_owned()];
    carrier.summary = "two\tparts\r\nof it".to_owned();
    let text = list(
        "2026-11-13T12:00:00Z",
        &Earlier::None,
        vec![carrier, entry("a-item")],
    );
    assert_eq!(
        text,
        format!(
            "# queue audit list 2026-11-13T12:00:00Z\n\
             # earlier audit none\n\
             # items 2, shards 1\n\
             # columns\t{HEAD}\n\
             a-item\t1\tproj\tready\tapproved\twork\t1\tS\t-\t-\t-\t-\tproposals/0a.md\t-\tan item\n\
             b-carrier\t1\tproj\tready\tapproved\twork\t1\tS\tT7\tc-one,c-two\t2026-11-12T08:00:00Z\tafter T3; a date later\tproposals/0a.md\t-\ttwo parts of it\n"
        )
    );
}

#[test]
fn a_list_goes_by_project_then_what_an_item_waits_for_then_id() {
    let with = |item: &str, project: &str, waits: &str| {
        let mut made = entry(item);
        made.project = project.to_owned();
        made.waits = vec![waits.to_owned()];
        made
    };
    let text = list(
        "2026-11-13T12:00:00Z",
        &Earlier::None,
        vec![
            with("a", "two", "after T1"),
            with("d", "one", "after T2"),
            with("c", "one", "after T1"),
            with("b", "one", "after T2"),
        ],
    );
    assert_eq!(column(&text, 0), ["c", "b", "d", "a"]);
}

#[test]
fn a_shard_ends_before_the_row_that_would_pass_a_limit() {
    let sized = |sizes: &[u64]| {
        let entries = sizes
            .iter()
            .enumerate()
            .map(|(at, bytes)| {
                let mut made = entry(&format!("item-{at:02}"));
                made.bytes = *bytes;
                made
            })
            .collect();
        list("2026-11-13T12:00:00Z", &Earlier::None, entries)
    };
    let small = sized(&[10; 26]);
    assert!(small.contains("# items 26, shards 2\n"));
    let shards = column(&small, 1);
    assert_eq!(shards.iter().filter(|shard| **shard == "1").count(), 25);
    assert_eq!(shards.last(), Some(&"2"));
    for (sizes, shards) in [
        (&[40_000, 40_000, 1][..], &["1", "1", "2"][..]),
        (&[10, 90_000, 10], &["1", "2", "3"]),
        (&[90_000, 0], &["1", "2"]),
        (&[0, 80_000, 0], &["1", "1", "1"]),
    ] {
        assert_eq!(column(&sized(sizes), 1), shards, "{sizes:?}");
    }
    assert!(sized(&[]).contains("# items 0, shards 0\n"));
}

#[test]
fn a_list_gives_each_item_its_verdict_in_the_earlier_audit() {
    let earlier = Earlier::Read {
        task: "T5".to_owned(),
        opened: "2026-11-06T12:00:00Z".to_owned(),
        verdicts: BTreeMap::from([("a-item".to_owned(), Verdict::Never)]),
    };
    let entries = vec![entry("a-item"), entry("b-item")];
    let text = list("2026-11-13T12:00:00Z", &earlier, entries.clone());
    assert_eq!(
        text.lines().nth(1),
        Some("# earlier audit T5, opened 2026-11-06T12:00:00Z")
    );
    assert_eq!(column(&text, 13), ["NEVER", "-"]);
    let unread = Earlier::Unread {
        task: "T5".to_owned(),
        opened: "2026-11-06T12:00:00Z".to_owned(),
        why: "line 2: a\nbreak".to_owned(),
    };
    let text = list("2026-11-13T12:00:00Z", &unread, entries);
    assert_eq!(
        text.lines().nth(1),
        Some("# earlier audit T5, opened 2026-11-06T12:00:00Z, its rows not read: line 2: a break")
    );
    assert_eq!(column(&text, 13), ["-", "-"]);
}

#[test]
fn an_earlier_audits_rows_are_read_only_when_each_has_the_form() {
    let read = verdicts("# a note\n\na\tOK\t-\tT1\t-\nb\tUNREAD\t-\tno time\t-\n");
    assert_eq!(
        read,
        Ok(BTreeMap::from([
            ("a".to_owned(), Verdict::Ok),
            ("b".to_owned(), Verdict::Unread)
        ]))
    );
    for (text, said) in [
        ("a\tOK\t-\tT1\n", "line 1: 4 columns, not 5"),
        ("\na\tGOOD\t-\tT1\t-\n", "line 2: no verdict is `GOOD`"),
        (
            "a\tDONE\tcoordinator\tT1\tdrop it\n",
            "line 1: DONE takes the who `daniel`, not `coordinator`",
        ),
        (
            "a\tOK\t-\tT1\t-\na\tOK\t-\tT1\t-\n",
            "line 2: a second row for a, after line 1",
        ),
    ] {
        assert_eq!(verdicts(text).unwrap_err().to_string(), said);
    }
    assert_eq!(verdicts("").unwrap_err().to_string(), "it holds no row");
}

fn listed() -> List {
    let with = |item: &str, change: &dyn Fn(&mut Entry)| {
        let mut made = entry(item);
        change(&mut made);
        made
    };
    let taking = |item: &str, takes: &str, state: &str, opened: Option<&str>| {
        with(item, &|made| {
            made.takes = vec![takes.to_owned()];
            made.state = state.to_owned();
            made.opened = opened.map(str::to_owned);
        })
    };
    let text = list(
        "2026-11-13T12:00:00Z",
        &Earlier::None,
        vec![
            entry("a-item"),
            entry("b-item"),
            with("c-proposed", &|made| made.state = "proposed".to_owned()),
            with("d-opened", &|made| made.opened = Some("T7".to_owned())),
            taking("e-carrier", "f-taken", "approved", None),
            entry("f-taken"),
            taking("g-carrier", "h-taken", "proposed", None),
            entry("h-taken"),
            taking("i-carrier", "j-taken", "approved", Some("T8")),
            entry("j-taken"),
        ],
    );
    List::read(&text).unwrap()
}

fn problems(rows: &str) -> Vec<String> {
    match check(&listed(), rows) {
        Ok(_) => Vec::new(),
        Err(problems) => problems
            .iter()
            .map(ToString::to_string)
            .filter(|problem| !problem.ends_with(": on the list, with no row"))
            .collect(),
    }
}

#[test]
fn the_check_refuses_a_row_without_the_form() {
    for (rows, said) in [
        ("a-item\tOK\t-\tT1", "line 1: 4 columns, not 5"),
        ("a-item\tOK\t-\tT1\t-\t-", "line 1: 6 columns, not 5"),
        ("# note\n\na-item\tOK\t-\t\t-", "line 3: a column is empty"),
        ("a-item\tGOOD\t-\tT1\t-", "line 1: no verdict is `GOOD`"),
        (
            "a-item\tOK\tdaniel\tT1\t-",
            "line 1: OK takes the who `-`, not `daniel`",
        ),
        (
            "a-item\tMOOT\tcoordinator\tT1\tdrop it",
            "line 1: MOOT takes the who `daniel`, not `coordinator`",
        ),
        (
            "a-item\tFIX\t-\tT1\tmend it",
            "line 1: FIX takes the who `coordinator` or `daniel`, not `-`",
        ),
        (
            "a-item\tOK\t-\tT1\tmend it",
            "line 1: OK takes the action `-`",
        ),
        (
            "a-item\tUNREAD\t-\tno time\tread it",
            "line 1: UNREAD takes the action `-`",
        ),
        (
            "a-item\tFIX\tcoordinator\tT1\t-",
            "line 1: FIX needs an action",
        ),
        (
            "a-item\tUNREAD\t-\t-\t-",
            "line 1: UNREAD says why in its evidence",
        ),
        ("z-item\tOK\t-\tT1\t-", "line 1: z-item is not on the list"),
        (
            "a-item\tOK\t-\tT1\t-\na-item\tMET\tdaniel\tT1\tmend it",
            "line 2: a second row for a-item, after line 1",
        ),
    ] {
        assert_eq!(problems(rows), [said], "{rows}");
    }
}

#[test]
fn the_check_names_each_listed_item_with_no_row() {
    let rows = "b-item\tOK\t-\tT1\t-\nd-opened\tOK\t-\n";
    let said: Vec<String> = check(&listed(), rows)
        .unwrap_err()
        .iter()
        .map(ToString::to_string)
        .collect();
    assert_eq!(
        said,
        [
            "line 2: 3 columns, not 5",
            "a-item: on the list, with no row",
            "c-proposed: on the list, with no row",
            "e-carrier: on the list, with no row",
            "f-taken: on the list, with no row",
            "g-carrier: on the list, with no row",
            "h-taken: on the list, with no row",
            "i-carrier: on the list, with no row",
            "j-taken: on the list, with no row",
        ]
    );
}

#[test]
fn evidence_names_something_a_reader_can_check() {
    for evidence in [
        "T12",
        "merged by T12, as its line says",
        "(H289)",
        "done at 2026-11-13T12:00:00Z",
        "done at 2026-11-13T12:00Z.",
        "crates/one/src/a.rs:38",
        "see `a.rs:38-40`, which holds it",
        "bin/tool:7",
        "Makefile:12",
        "`team-open:45`",
        "`a.rs`:38",
        ".gitignore:3",
        "a.rs:38:5",
        "https://example.com/a",
        "<http://example.com>",
        "0a1b2c3",
        "in 0a1b2c3d4e5f60718293a4b5c6d7e8f901234567.",
        "commit 1234567",
        "PR 12",
        "PR #12",
        "b-item",
        "the same as `b-item`.",
    ] {
        let rows = format!("a-item\tOK\t-\t{evidence}\t-");
        assert_eq!(problems(&rows), [""; 0], "{evidence}");
    }
    for evidence in [
        "n/a",
        "and/or",
        "crates/one/src/a.rs",
        "a.rs",
        "1234567",
        "commits of 1234567",
        "0a1b2c",
        "0a1b2c3d4e5f60718293a4b5c6d7e8f9012345678",
        "the team",
        "T012",
        "PR",
        "PRs 12",
        "12:30",
        "Makefile",
        "Makefile:",
        "https://",
        "2026-11-13",
        "2026-11-13T12:00:00",
        "2026-11-13T12:30:00",
        "a-item",
        "ab-item",
        "z-item",
    ] {
        let rows = format!("a-item\tOK\t-\t{evidence}\t-");
        assert_eq!(
            problems(&rows),
            ["line 1: the evidence names nothing a reader can check"],
            "{evidence}"
        );
    }
}

#[test]
fn a_dup_names_an_item_it_can_be_folded_into() {
    let dup = |item: &str, who: &str, evidence: &str| {
        format!("{item}\tDUP\t{who}\t{evidence}\tteam queue amend b-item --takes {item}")
    };
    let fold = |item: &str, evidence: &str| dup(item, "coordinator", evidence);
    for (rows, said) in [
        (
            fold("a-item", "T1 says so"),
            "line 1: a DUP names the item it repeats",
        ),
        (
            fold("a-item", "a-item and T1"),
            "line 1: a DUP names the item it repeats",
        ),
        (
            fold("a-item", "d-opened"),
            "line 1: the fold of a-item into d-opened is Daniel's: T7 opened d-opened",
        ),
        (
            fold("a-item", "c-proposed, then b-item"),
            "line 1: the fold of a-item into c-proposed is Daniel's: a-item is approved and c-proposed is proposed",
        ),
        (
            fold("a-item", "h-taken"),
            "line 1: the fold of a-item into g-carrier is Daniel's: a-item is approved and g-carrier is proposed",
        ),
        (
            fold("a-item", "j-taken"),
            "line 1: the fold of a-item into i-carrier is Daniel's: T8 opened i-carrier",
        ),
        (
            fold("e-carrier", "b-item"),
            "line 1: the fold of e-carrier into b-item is Daniel's: e-carrier takes others",
        ),
        (
            fold("e-carrier", "f-taken"),
            "line 1: the fold of e-carrier into f-taken is Daniel's: e-carrier takes others",
        ),
        (
            fold("f-taken", "b-item"),
            "line 1: the fold of f-taken into b-item is Daniel's: e-carrier takes f-taken",
        ),
        (
            "d-opened\tDUP\tcoordinator\tb-item\tfold it".to_owned(),
            "line 1: the fold of d-opened into b-item is Daniel's: T7 opened d-opened",
        ),
        (
            "a-item\tDUP\tcoordinator\tb-item\tDrop it".to_owned(),
            "line 1: a DUP whose action is a drop takes the who `daniel`",
        ),
        (
            "a-item\tDUP\tcoordinator\tb-item\t`drop` it".to_owned(),
            "line 1: a DUP whose action is a drop takes the who `daniel`",
        ),
        (
            "a-item\tDUP\tcoordinator\tb-item\t drop it".to_owned(),
            "line 1: a DUP whose action is a drop takes the who `daniel`",
        ),
        (
            "a-item\tDUP\tcoordinator\tb-item\trun team queue drop a-item".to_owned(),
            "line 1: a DUP whose action is a drop takes the who `daniel`",
        ),
        (
            format!(
                "{}\n{}",
                fold("a-item", "b-item"),
                dup("b-item", "daniel", "a-item")
            ),
            "line 2: b-item and a-item are each a DUP of the other",
        ),
    ] {
        assert_eq!(problems(&rows), [said], "{rows}");
    }
    for rows in [
        fold("a-item", "b-item"),
        fold("a-item", "f-taken, which e-carrier takes"),
        "a-item\tDUP\tdaniel\td-opened\tdrop it".to_owned(),
        "e-carrier\tDUP\tdaniel\tc-proposed\tdrop it".to_owned(),
    ] {
        assert_eq!(problems(&rows), [""; 0], "{rows}");
    }
}

#[test]
fn of_three_copies_two_name_the_third_first_and_each_other_after() {
    let rows = "a-item\tDUP\tcoordinator\te-carrier, as b-item does\tfold it\n\
                b-item\tDUP\tcoordinator\te-carrier, as a-item does\tfold it\n\
                e-carrier\tOK\t-\ta-item and b-item\t-\n";
    assert_eq!(problems(rows), [""; 0]);
}

#[test]
fn an_opened_items_fault_is_never_an_amend() {
    let row = |action: &str| format!("d-opened\tFIX\tcoordinator\tT7\t{action}");
    assert_eq!(
        problems(&row("team queue amend d-opened --size S")),
        ["line 1: T7 opened d-opened, so its fault is a note to that task, never an amend"]
    );
    assert_eq!(problems(&row("a note to T7")), [""; 0]);
}

fn compared(earlier: &Earlier) -> List {
    let moved = |item: &str, at: Option<&str>| {
        let mut made = entry(item);
        made.moved = at.map(str::to_owned);
        made
    };
    let text = list(
        "2026-11-13T12:00:00Z",
        earlier,
        vec![
            moved("a-same", Some("2026-11-06T12:00:00Z")),
            moved("b-moved", Some("2026-11-06T12:00:01Z")),
            moved("c-other", Some("2026-11-01T12:00:00Z")),
            moved("d-unseen", Some("2026-11-01T12:00:00Z")),
            moved("e-undated", None),
            moved("f-fine", None),
            moved("g-unread", None),
        ],
    );
    List::read(&text).unwrap()
}

const COMPARED: &str = "a-same\tFIX\tcoordinator\tT1\tmend it\n\
    b-moved\tFIX\tcoordinator\tT1\tmend it\n\
    c-other\tFIX\tcoordinator\tT1\tmend it\n\
    d-unseen\tDONE\tdaniel\tPR 3\tdrop it\n\
    e-undated\tFIX\tdaniel\tT1\tmend it\n\
    f-fine\tOK\t-\tT1\t-\n\
    g-unread\tUNREAD\t-\tits body is gone\t-\n";

#[test]
fn a_fault_is_left_over_only_when_the_same_and_unmoved_since_the_earlier_audit() {
    let earlier = Earlier::Read {
        task: "T5".to_owned(),
        opened: "2026-11-06T12:00:00Z".to_owned(),
        verdicts: BTreeMap::from([
            ("a-same".to_owned(), Verdict::Fix),
            ("b-moved".to_owned(), Verdict::Fix),
            ("c-other".to_owned(), Verdict::Met),
            ("e-undated".to_owned(), Verdict::Fix),
            ("f-fine".to_owned(), Verdict::Ok),
        ]),
    };
    assert_eq!(
        check(&compared(&earlier), COMPARED).unwrap().to_string(),
        "7 items: 1 OK, 4 FIX, 1 DONE, 1 not read\n\
         5 faults: 4 new since T5, 1 left over\n\
         3 for the coordinator, 2 for Daniel\n\
         not read: g-unread: its body is gone"
    );
}

#[test]
fn with_no_earlier_rows_there_is_nothing_to_compare_with() {
    for earlier in [
        Earlier::None,
        Earlier::Unread {
            task: "T5".to_owned(),
            opened: "2026-11-06T12:00:00Z".to_owned(),
            why: "it holds no row".to_owned(),
        },
    ] {
        assert_eq!(
            check(&compared(&earlier), COMPARED)
                .unwrap()
                .to_string()
                .lines()
                .nth(1),
            Some("5 faults, with no earlier audit to compare with")
        );
    }
}

#[test]
fn a_file_that_is_not_a_whole_list_is_refused() {
    let whole = list(
        "2026-11-13T12:00:00Z",
        &Earlier::None,
        vec![entry("a-item"), entry("b-item")],
    );
    let last = whole.lines().last().unwrap();
    for (text, said) in [
        (
            String::new(),
            "line 1 is not the one `team queue audit --list` prints",
        ),
        (
            whole.replace("audit none", "audit T5"),
            "line 2 is not the one `team queue audit --list` prints",
        ),
        (
            whole.replace("\tsummary", ""),
            "line 4 is not the one `team queue audit --list` prints",
        ),
        (
            whole.replace(&format!("{last}\n"), ""),
            "it says 2 items and holds 1",
        ),
        (format!("{whole}{last}\n"), "line 7: b-item a second time"),
        (format!("{whole}c-item\n"), "line 7: 1 columns, not 15"),
    ] {
        assert_eq!(List::read(&text).unwrap_err().to_string(), said);
    }
}
