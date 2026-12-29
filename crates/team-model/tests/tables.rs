#![cfg(test)]

use std::collections::BTreeMap;
use std::path::Path;

use team_model::check::tables::{
    BIN_HAS_ROW, GENERATED_COLUMNS, KindRow, MachineRow, NEW_KINDS, PORT_MAP_PATHS, RECORDS_PATHS,
    Source, bin_problems, generated_problems, new_kind_problems, path_problems, problems_from,
    record_problems, written,
};
use team_model::check::{Problem, Tree};
use team_model::rules::{self, Home, Rule};

#[derive(Default)]
struct Memory {
    files: BTreeMap<String, String>,
}

impl Memory {
    fn file(mut self, path: &str, text: &str) -> Self {
        self.files.insert(path.to_owned(), text.to_owned());
        self
    }
}

impl Tree for Memory {
    fn files(&self) -> Vec<String> {
        self.files.keys().cloned().collect()
    }

    fn text(&self, path: &str) -> Option<String> {
        self.files.get(path).cloned()
    }

    fn has_symbol(&self, _path: &str, _symbol: &str) -> bool {
        false
    }
}

fn text(lines: &[&str]) -> String {
    let mut text = lines.join("\n");
    text.push('\n');
    text
}

fn line_and_reason(found: &[Problem]) -> Vec<String> {
    found
        .iter()
        .map(|problem| format!("{}: {}", problem.line, problem.problem))
        .collect()
}

fn names(paths: &[&str]) -> Vec<String> {
    paths.iter().map(|path| (*path).to_owned()).collect()
}

fn source() -> Source {
    Source {
        kinds: vec![
            KindRow {
                name: "answered".to_owned(),
                written: "`team-log`, `teamd`".to_owned(),
                retired: false,
            },
            KindRow {
                name: "opened".to_owned(),
                written: "`team-open`".to_owned(),
                retired: false,
            },
            KindRow {
                name: "retired-one".to_owned(),
                written: "none: retired".to_owned(),
                retired: true,
            },
        ],
        machines: vec![
            MachineRow {
                name: "Plan".to_owned(),
                states: "`drafted`, `approved`".to_owned(),
            },
            MachineRow {
                name: "Word".to_owned(),
                states: "`logged`".to_owned(),
            },
        ],
    }
}

const KINDS_AND_MACHINES: &[&str] = &[
    "# Doc",
    "",
    "<!-- data: machines -->",
    "",
    "| Machine | States | Stored or derived | Today | Step |",
    "| - | - | - | - | - |",
    "| Plan | Drafted, approved | Stored | `plan-approved` | 2 |",
    "| Word | `logged` | Stored | `team_model::word` | 4 |",
    "| Ticket | Blocked, waiting | Derived | `bin/tool-list` | 5b |",
    "",
    "<!-- /data: machines -->",
    "",
    "<!-- data: port-map-kinds -->",
    "",
    "| Kind | Writers the contract allows | Written in the core by | Seam |",
    "| - | - | - | - |",
    "| `answered` | `teamd` (`team answer`) | `answer_ask` | `api` |",
    "| `opened` | `team-open` | `team-core` | `api` |",
    "| `retired-one` | none: retired, `team-log` refuses a new one | none | `none` |",
    "",
    "<!-- /data: port-map-kinds -->",
    "",
    "tail",
    "",
    "",
    "",
];

fn kinds_and_machines() -> String {
    text(KINDS_AND_MACHINES)
}

fn real_doc() -> String {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../docs/rust-core.md");
    std::fs::read_to_string(path).expect("the doc")
}

#[test]
fn the_real_doc_holds_its_generated_columns_and_write_leaves_its_bytes_as_they_are() {
    let doc = real_doc();
    let real = Source::real();
    assert_eq!(
        line_and_reason(&generated_problems(&real, "docs/rust-core.md", &doc)),
        Vec::<String>::new()
    );
    assert_eq!(written(&real, &doc), doc);
}

#[test]
fn the_real_source_has_every_enum_kind_sorted_and_the_machines_team_model_holds() {
    let real = Source::real();
    let kinds: Vec<&str> = real.kinds.iter().map(|kind| kind.name.as_str()).collect();
    let mut sorted = kinds.clone();
    sorted.sort_unstable();
    sorted.dedup();
    assert_eq!(kinds, sorted);
    assert_eq!(kinds.len(), team_model::event::KINDS.len());
    let retired: Vec<&str> = real
        .kinds
        .iter()
        .filter(|kind| kind.written == "none: retired")
        .map(|kind| kind.name.as_str())
        .collect();
    assert_eq!(
        retired,
        [
            "merge-approved",
            "merge-delegated",
            "merge-delegation-withdrawn",
            "merge-preapproval-withdrawn",
            "merge-preapproved",
            "merge-standing",
            "merge-standing-withdrawn"
        ]
    );
    let machines: Vec<&str> = real
        .machines
        .iter()
        .map(|machine| machine.name.as_str())
        .collect();
    assert_eq!(
        machines,
        [
            "Task lifecycle",
            "Plan",
            "Proposal",
            "Item (request, attention item, notice, hand-off, to-do)",
            "Finding",
            "Effect",
            "Word",
            "Session",
            "Lease and fence"
        ]
    );
    let session = real
        .machines
        .iter()
        .find(|machine| machine.name == "Session")
        .expect("the session machine");
    assert_eq!(
        session.states,
        "life `launched`, `resumed`, `stowed`, `ended`; activity `busy`, `idle`, `stalled`, `waiting-on-permission`, `gone`"
    );
}

#[test]
fn a_generated_cell_that_differs_is_named_and_write_rewrites_those_cells_alone() {
    let doc = kinds_and_machines();
    let found = generated_problems(&source(), "doc.md", &doc);
    assert_eq!(
        line_and_reason(&found),
        [
            "7: the States cell of Plan is Drafted, approved, and its table says `drafted`, `approved`: run team check --write",
            "17: the Writers the contract allows cell of answered is `teamd` (`team answer`), and the contract's writers say `team-log`, `teamd`: run team check --write",
            "19: the Writers the contract allows cell of retired-one is none: retired, `team-log` refuses a new one, and the contract's writers say none: retired: run team check --write",
        ]
    );
    assert!(
        found
            .iter()
            .all(|problem| problem.rule == GENERATED_COLUMNS)
    );
    let once = written(&source(), &doc);
    let changed: Vec<usize> = doc
        .lines()
        .zip(once.lines())
        .enumerate()
        .filter(|(_, (before, after))| before != after)
        .map(|(index, _)| index + 1)
        .collect();
    assert_eq!(changed, [7, 17, 19]);
    assert!(once.contains("| Plan | `drafted`, `approved` | Stored | `plan-approved` | 2 |"));
    assert!(once.contains("| `answered` | `team-log`, `teamd` | `answer_ask` | `api` |"));
    assert!(once.contains("| `retired-one` | none: retired | none | `none` |"));
    assert!(once.contains("| Ticket | Blocked, waiting | Derived | `bin/tool-list` | 5b |"));
    assert_eq!(
        generated_problems(&source(), "doc.md", &once),
        Vec::<Problem>::new()
    );
    assert_eq!(written(&source(), &once), once);
}

#[test]
fn write_keeps_a_last_line_with_no_newline_and_a_doc_that_needs_no_write_is_returned_whole() {
    let doc = kinds_and_machines();
    let clean = written(&source(), &doc);
    assert_eq!(written(&source(), &clean), clean);
    let mut bare = doc.replace("| Word | `logged` |", "| Word | Logged |");
    bare = bare.trim_end_matches('\n').to_owned();
    let once = written(&source(), &bare);
    assert!(!once.ends_with('\n'));
    assert!(once.contains("| Word | `logged` |"));
}

#[test]
fn a_kind_with_no_row_a_row_of_no_kind_a_second_row_and_rows_out_of_order_are_named_and_not_written()
 {
    let doc = text(&[
        "<!-- data: port-map-kinds -->",
        "",
        "| Kind | Writers the contract allows | Written in the core by | Seam |",
        "| - | - | - | - |",
        "| `opened` | `team-open` | x | `api` |",
        "| `answered` | `team-log`, `teamd` | x | `api` |",
        "| `answered` | `team-log`, `teamd` | x | `api` |",
        "| `ghost` | `teamd` | x | `api` |",
        "| answered or opened | `teamd` | x | `api` |",
        "",
        "<!-- /data: port-map-kinds -->",
        "<!-- data: machines -->",
        "",
        "| Machine | States |",
        "| - | - |",
        "| Plan | `drafted`, `approved` |",
        "",
        "<!-- /data: machines -->",
    ]);
    let found = generated_problems(&source(), "doc.md", &doc);
    assert_eq!(
        line_and_reason(&found),
        [
            "1: the event enum's kind retired-one has no row in port-map-kinds",
            "6: the kind answered comes after opened, and the rows are in the order of their Kind",
            "7: the kind answered has a second row",
            "8: the kind ghost is not in the event enum, so the row goes",
            "9: the Kind cell answered or opened is not one kind of the event enum in code quotes",
            "12: the machine Word that team-model holds has no row in machines",
        ]
    );
    assert_eq!(written(&source(), &doc), doc);
}

#[test]
fn a_table_with_no_markers_or_no_column_is_named() {
    let found = generated_problems(&source(), "doc.md", "# Doc\n");
    assert_eq!(
        line_and_reason(&found),
        [
            "0: no table sits between markers named port-map-kinds",
            "0: no table sits between markers named machines"
        ]
    );
    let doc = text(&[
        "<!-- data: port-map-kinds -->",
        "",
        "| Kind | Seam |",
        "| - | - |",
        "",
        "<!-- /data: port-map-kinds -->",
        "<!-- data: machines -->",
        "",
        "| Machine | Step |",
        "| - | - |",
        "",
        "<!-- /data: machines -->",
    ]);
    let found = generated_problems(&source(), "doc.md", &doc);
    assert_eq!(
        line_and_reason(&found),
        [
            "3: the table port-map-kinds has no Writers the contract allows column",
            "9: the table machines has no States column"
        ]
    );
    assert_eq!(written(&source(), &doc), doc);
}

fn path_doc() -> String {
    text(&[
        "<!-- data: port-map-commands -->",
        "",
        "| Script | Crate | Seam | Step | Note |",
        "| - | - | - | - | - |",
        "| `bin/tool` | `team-cli` | `api` | 8 | x |",
        "| `bin/tool-gone` | `team-cli` | `api` | 8 | x |",
        "| nothing | `team-cli` | `api` | 8 | x |",
        "",
        "<!-- /data: port-map-commands -->",
        "<!-- data: port-map-hooks -->",
        "",
        "| Script | Crate | Seam | Step | Note |",
        "| - | - | - | - | - |",
        "| `bin/hooks/a` | `x` | `harness` | 6 | x |",
        "",
        "<!-- /data: port-map-hooks -->",
        "<!-- data: port-map-library -->",
        "",
        "| Path | Crate | Seam | Step | Note |",
        "| - | - | - | - | - |",
        "| `bin/lib/tools/` | `x` | `none` | 5d | x |",
        "| `bin/lib/gone/` | `x` | `none` | 5d | x |",
        "| `bin/lib/*.jq` | `x` | `none` | 5d | x |",
        "| `bin/lib/none/*.jq` | `x` | `none` | 5d | x |",
        "",
        "<!-- /data: port-map-library -->",
    ])
}

#[test]
fn a_port_map_row_whose_path_is_gone_is_named() {
    let files = names(&[
        "bin/tool",
        "bin/hooks/a",
        "bin/lib/tools/one",
        "bin/lib/ledger.jq",
        "bin/lib/deeper/ledger.jq",
    ]);
    let found = path_problems("doc.md", &path_doc(), &files);
    assert_eq!(
        line_and_reason(&found),
        [
            "6: the path bin/tool-gone of port-map-commands is not in the tree",
            "7: the row of port-map-commands names no path in code quotes",
            "22: the path bin/lib/gone/ of port-map-library is not in the tree",
            "24: the path bin/lib/none/*.jq of port-map-library is not in the tree",
        ]
    );
    assert!(found.iter().all(|problem| problem.rule == PORT_MAP_PATHS));
}

#[test]
fn a_star_stands_for_one_path_segment_only() {
    let doc = text(&[
        "<!-- data: port-map-records -->",
        "",
        "| File | Where | Crate |",
        "| - | - | - |",
        "| `settings/*.json` | the code | x |",
        "| `toolkits/*/.mcp.json` | the code | x |",
        "| `deep/*.json` | the code | x |",
        "",
        "<!-- /data: port-map-records -->",
    ]);
    let files = names(&["settings/a.json", "toolkits/one/.mcp.json", "deep/x/a.json"]);
    let found = record_problems("doc.md", &doc, &files);
    assert_eq!(
        line_and_reason(&found),
        ["7: the path deep/*.json of the code is not in the tree"]
    );
}

#[test]
fn a_file_under_bin_with_no_row_and_under_no_directorys_row_is_named() {
    let files = names(&[
        "bin/tool",
        "bin/tool-new",
        "bin/hooks/a",
        "bin/hooks/new",
        "bin/lib/tools/one",
        "bin/lib/ledger.jq",
        "bin/lib/newer.sh",
        "bin/lib/vendor/ignored.sh",
        "tests/not-bin",
        "docs/rust-core.md",
    ]);
    let found = bin_problems("doc.md", &path_doc(), &files);
    assert_eq!(
        line_and_reason(&found),
        [
            "1: the file bin/tool-new has no row in port-map-commands and is under no directory's row",
            "10: the file bin/hooks/new has no row in port-map-hooks and is under no directory's row",
            "17: the file bin/lib/newer.sh has no row in port-map-library and is under no directory's row",
        ]
    );
    assert!(found.iter().all(|problem| problem.rule == BIN_HAS_ROW));
}

#[test]
fn a_records_row_of_the_code_whose_path_is_gone_is_named() {
    let doc = text(&[
        "<!-- data: port-map-records -->",
        "",
        "| File | Where | Crate | Seam |",
        "| - | - | - | - |",
        "| `ledger.jsonl` | the team home | x | `none` |",
        "| `Cargo.toml` | the code | x | `none` |",
        "| `gone.toml`, `Cargo.lock` | the code | x | `none` |",
        "| The rule registry's TOML files | the code | x | `none` |",
        "| `~/.config/agent-team/home` | the machine | x | `none` |",
        "",
        "<!-- /data: port-map-records -->",
    ]);
    let found = record_problems("doc.md", &doc, &names(&["Cargo.toml", "Cargo.lock"]));
    assert_eq!(
        line_and_reason(&found),
        ["7: the path gone.toml of the code is not in the tree"]
    );
    assert!(found.iter().all(|problem| problem.rule == RECORDS_PATHS));
    let no_column = text(&[
        "<!-- data: port-map-records -->",
        "",
        "| File | Crate |",
        "| - | - |",
        "",
        "<!-- /data: port-map-records -->",
    ]);
    assert_eq!(
        line_and_reason(&record_problems("doc.md", &no_column, &[])),
        ["3: the table port-map-records has no Where column"]
    );
}

#[test]
fn a_new_kinds_row_of_a_kind_the_enum_has_is_named_unless_its_step_cell_says_what_is_to_build() {
    let doc = text(&[
        "<!-- data: port-map-new-kinds -->",
        "",
        "| Kinds | For | Step |",
        "| - | - | - |",
        "| `answered`, `new-one` | An answer | 5c |",
        "| `opened` | An opening | 3 (the reconciler), 5c |",
        "| `new-one` | A new one | 5c |",
        "| A session's life beside `opened` | The machine | 5c () |",
        "| A word | The `answered` kinds, in the contract | 4 |",
        "| A word | Nothing in the enum, `-proposed` | after |",
        "",
        "<!-- /data: port-map-new-kinds -->",
    ]);
    let found = new_kind_problems(&source(), "doc.md", &doc);
    assert_eq!(
        line_and_reason(&found),
        [
            "5: the kind answered is in the enum, and the Step cell of its row does not say in parentheses what is still to build",
            "8: the kind opened is in the enum, and the Step cell of its row does not say in parentheses what is still to build",
            "9: the kind answered is in the enum, and the Step cell of its row does not say in parentheses what is still to build",
        ]
    );
    assert!(found.iter().all(|problem| problem.rule == NEW_KINDS));
}

#[test]
fn the_real_registry_holds_the_five_table_rules_and_a_tree_without_the_doc_names_each() {
    let rules: &[Rule] = rules::all().expect("the registry parses");
    let ids: Vec<&str> = rules
        .iter()
        .filter(|rule| {
            matches!(&rule.home, Home::Symbol { file, .. } if file == "crates/team-model/src/check/tables.rs")
        })
        .map(|rule| rule.id.as_str())
        .collect();
    assert_eq!(
        ids,
        [
            GENERATED_COLUMNS,
            PORT_MAP_PATHS,
            BIN_HAS_ROW,
            RECORDS_PATHS,
            NEW_KINDS
        ]
    );
    let found = problems_from(&source(), rules, &Memory::default());
    let named: Vec<&str> = found.iter().map(|problem| problem.rule.as_str()).collect();
    assert_eq!(named, ids);
    assert!(
        found
            .iter()
            .all(|problem| problem.problem == "its doc docs/rust-core.md is not in the tree")
    );
    let tree = Memory::default().file("docs/rust-core.md", &kinds_and_machines());
    let held = problems_from(&Source::real(), rules, &tree);
    assert!(
        held.iter()
            .all(|problem| problem.path == "docs/rust-core.md")
    );
}

#[test]
fn the_retired_kinds_may_share_one_row_that_says_none_retired_and_need_no_row_of_their_own() {
    let rows = |group: &[&str]| {
        let mut lines = vec![
            "<!-- data: port-map-kinds -->",
            "",
            "| Kind | Writers the contract allows | Written in the core by | Seam |",
            "| - | - | - | - |",
            "| `answered` | `team-log`, `teamd` | x | `api` |",
        ];
        lines.extend_from_slice(group);
        lines.extend_from_slice(&[
            "| `opened` | `team-open` | x | `api` |",
            "",
            "<!-- /data: port-map-kinds -->",
            "<!-- data: machines -->",
            "",
            "| Machine | States |",
            "| - | - |",
            "| Plan | `drafted`, `approved` |",
            "| Word | `logged` |",
            "",
            "<!-- /data: machines -->",
        ]);
        text(&lines)
    };
    let group = "| The one retired kind, which a sop names | none: retired | none | `none` |";
    let clean = rows(&[group]);
    assert_eq!(
        line_and_reason(&generated_problems(&source(), "doc.md", &clean)),
        Vec::<String>::new()
    );
    let wrong = rows(&["| The one retired kind, which a sop names | `team-log` | none | `none` |"]);
    assert_eq!(
        line_and_reason(&generated_problems(&source(), "doc.md", &wrong)),
        [
            "6: the Writers the contract allows cell of the retired kinds is `team-log`, and the contract says none: retired: run team check --write"
        ]
    );
    assert_eq!(written(&source(), &wrong), clean);
    let twice = rows(&[group, group]);
    assert_eq!(
        line_and_reason(&generated_problems(&source(), "doc.md", &twice)),
        ["7: the retired kinds have a second row"]
    );
    let neither = rows(&[]);
    assert_eq!(
        line_and_reason(&generated_problems(&source(), "doc.md", &neither)),
        ["1: the event enum's kind retired-one has no row in port-map-kinds"]
    );
    let miscounted = rows(&["| The four retired kinds | none: retired | none | `none` |"]);
    assert_eq!(
        line_and_reason(&generated_problems(&source(), "doc.md", &miscounted)),
        [
            "1: the event enum's kind retired-one has no row in port-map-kinds",
            "6: the Kind cell The four retired kinds is not one kind of the event enum in code quotes"
        ]
    );
}
