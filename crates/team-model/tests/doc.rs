#![cfg(test)]

use std::collections::BTreeMap;
use std::path::Path;

use team_model::check::doc::{
    attribution_problems, decision_problems, port_problems, problems as doc_problems,
    retired_name_problems, step_problems, step_rows,
};
use team_model::check::{Problem, Tree};
use team_model::rules::{self, Rule};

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

fn path_line_and_reason(found: &[Problem]) -> Vec<String> {
    found
        .iter()
        .map(|problem| format!("{}:{}: {}", problem.path, problem.line, problem.problem))
        .collect()
}

fn expected(lines: &[&str]) -> Vec<String> {
    lines.iter().map(|line| (*line).to_owned()).collect()
}

fn retired(glossary: &str, doc: &str) -> Vec<Problem> {
    retired_name_problems("CONTEXT.md", Some(glossary), "doc.md", doc)
}

fn decisions(doc: &str) -> Vec<Problem> {
    decision_problems(&Memory::default(), "doc.md", doc)
}

fn root() -> std::path::PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn real_tree() -> Memory {
    let root = root();
    let mut tree = Memory::default();
    for path in ["docs/rust-core.md", "CONTEXT.md"] {
        let text = std::fs::read_to_string(root.join(path)).expect("a real file");
        tree = tree.file(path, &text);
    }
    let adrs = std::fs::read_dir(root.join("docs/adr")).expect("the ADRs");
    for entry in adrs {
        let entry = entry.expect("an entry");
        let name = entry.file_name().to_string_lossy().into_owned();
        let text = std::fs::read_to_string(entry.path()).expect("an ADR");
        tree = tree.file(&format!("docs/adr/{name}"), &text);
    }
    tree
}

fn real_doc() -> String {
    real_tree().text("docs/rust-core.md").expect("the doc")
}

#[test]
fn the_real_doc_and_glossary_hold_no_retired_name_outside_the_decisions_table_and_the_avoid_lines()
{
    let tree = real_tree();
    let found = retired_name_problems(
        "CONTEXT.md",
        tree.text("CONTEXT.md").as_deref(),
        "docs/rust-core.md",
        &real_doc(),
    );
    assert_eq!(path_line_and_reason(&found), Vec::<String>::new());
}

#[test]
fn the_real_doc_cites_each_decision_of_its_index_once_in_the_section_it_lands_in() {
    let found = decision_problems(&real_tree(), "docs/rust-core.md", &real_doc());
    assert_eq!(line_and_reason(&found), Vec::<String>::new());
}

#[test]
fn the_real_doc_gives_each_port_subsection_the_templates_seven_parts_in_order() {
    let found = port_problems("docs/rust-core.md", &real_doc());
    assert_eq!(line_and_reason(&found), Vec::<String>::new());
}

#[test]
fn the_real_docs_steps_rise_each_needs_earlier_steps_only_and_each_is_done_by_a_dash_or_a_task_id()
{
    let found = step_problems("docs/rust-core.md", &real_doc());
    assert_eq!(line_and_reason(&found), Vec::<String>::new());
}

#[test]
fn the_real_doc_names_no_task_or_done_step_that_added_a_thing_outside_its_decisions_index() {
    let found = attribution_problems("docs/rust-core.md", &real_doc());
    assert_eq!(line_and_reason(&found), Vec::<String>::new());
}

#[test]
fn the_real_docs_steps_are_read_with_the_task_each_is_done_by() {
    let rows = step_rows(&real_doc()).expect("the real doc's steps table reads");
    let pairs: Vec<(&str, &str)> = rows
        .iter()
        .map(|row| (row.step.as_str(), row.done_by.as_str()))
        .collect();
    assert!(pairs.len() >= 10, "the table's rows: {pairs:?}");
    assert!(pairs.contains(&("5b", "-")), "{pairs:?}");
    assert!(pairs.contains(&("7a", "T716")), "{pairs:?}");
    assert_eq!(pairs.first().map(|pair| pair.0), Some("0"));
}

#[test]
fn a_doc_with_no_steps_markers_gives_the_reason_the_table_was_not_read() {
    let why = step_rows(&text(&["# a doc", "no table here"])).expect_err("no markers");
    assert_eq!(why, "no table sits between markers named steps");
}

#[test]
fn a_steps_table_without_a_done_by_column_gives_the_reason() {
    let doc = text(&[
        "<!-- data: steps -->",
        "| Step | What | Needs |",
        "| --- | --- | --- |",
        "| 0 | a | - |",
        "<!-- /data: steps -->",
    ]);
    let why = step_rows(&doc).expect_err("no column");
    assert_eq!(why, "the table has no Done by column");
}

#[test]
fn the_real_tree_holds_the_docs_rules_and_the_registry_names_them() {
    let rules: &[Rule] = rules::all().expect("the registry parses");
    let ids: Vec<&str> = rules
        .iter()
        .filter(|rule| rule.area == "doc")
        .map(|rule| rule.id.as_str())
        .collect();
    assert_eq!(
        ids,
        [
            "doc.no-retired-name",
            "doc.decisions-index",
            "doc.port-template",
            "doc.steps",
            "doc.no-attribution",
            "doc.generated-columns",
            "doc.port-map-paths",
            "doc.bin-has-row",
            "doc.records-paths",
            "doc.new-kinds"
        ]
    );
    assert_eq!(doc_problems(rules, &real_tree()), Vec::<Problem>::new());
}

#[test]
fn a_retired_name_read_from_the_glossarys_avoid_lines_is_named_in_the_doc_and_the_glossary() {
    let glossary = text(&[
        "# Team",
        "",
        "## Language",
        "",
        "**Notice**:",
        "An item that tells Daniel of a problem.",
        "_Avoid_: `Notifier`",
        "",
        "**Seam**:",
        "Where the core meets something outside it, unlike two seams.",
        "_Avoid_: two seams, interface seam ,",
        "",
        "## Retired senses",
        "",
        "- A notifier sense.",
    ]);
    let doc = text(&[
        "# Doc",
        "",
        "## Glossary",
        "",
        "<!-- data: retired-names -->",
        "",
        "| Retired | Use |",
        "| - | - |",
        "| `Notifier` | a notice |",
        "",
        "<!-- /data: retired-names -->",
        "",
        "## Ports",
        "",
        "The NOTIFIER posts across the Two Seams.",
        "An `interface seam` here.",
        "",
        "<!-- data: decisions -->",
        "",
        "| Id | Says | Supersedes | Lands in |",
        "| - | - | - | - |",
        "| H1 | Drops the Notifier | H0's two seams | superseded |",
        "",
        "<!-- /data: decisions -->",
        "After it, two seams.",
    ]);
    assert_eq!(
        path_line_and_reason(&retired(&glossary, &doc)),
        expected(&[
            "doc.md:9: Notifier is a retired name",
            "doc.md:15: Notifier is a retired name",
            "doc.md:15: two seams is a retired name",
            "doc.md:16: interface seam is a retired name",
            "doc.md:25: two seams is a retired name",
            "CONTEXT.md:10: two seams is a retired name",
            "CONTEXT.md:15: Notifier is a retired name",
        ])
    );
}

#[test]
fn a_glossary_that_is_missing_or_has_no_avoid_line_is_named_since_it_would_retire_no_name() {
    let glossary = text(&[
        "# Team",
        "",
        "## Language",
        "",
        "**Notice**:",
        "An item. Avoid: Notifier",
    ]);
    let doc = text(&["# Doc", "", "The Notifier."]);
    assert_eq!(
        path_line_and_reason(&retired(&glossary, &doc)),
        expected(&["CONTEXT.md:0: no line begins _Avoid_:, so no name is retired"])
    );
    assert_eq!(
        path_line_and_reason(&retired_name_problems("CONTEXT.md", None, "doc.md", &doc)),
        expected(&["CONTEXT.md:0: no such glossary"])
    );
}

#[test]
fn a_decision_in_two_rows_landing_nowhere_cited_twice_elsewhere_or_nowhere_is_named() {
    let doc = text(&[
        "# Doc",
        "",
        "Opening (H9).",
        "",
        "## What the core is",
        "",
        "The core is (H1 a).",
        "It runs (H2) and again (H2).",
        "It holds (H3).",
        "It reads (H5).",
        "",
        "## Authority",
        "",
        "Daniel grants (H7).",
        "",
        "## Decisions index",
        "",
        "<!-- data: decisions -->",
        "",
        "| Id | Says | Supersedes | Lands in |",
        "| - | - | - | - |",
        "| H1 a | Not read as a citation (H99) | - | [What the core is](#what-the-core-is) |",
        "| H2 | x | H7 | [What the core is](#what-the-core-is) |",
        "| H3, H6 | x | - | [Authority](#authority) |",
        "| H1 a | x | - | [Authority](#authority) |",
        "| H5 | x | - | [Decisions index](#decisions-index) |",
        "| H7 | x | - | superseded |",
        "| H8 | x | - | superseded |",
        "| H10 | x | H8x | [Open](#open) |",
        "| H11 | x | - | Authority |",
        "",
        "<!-- /data: decisions -->",
    ]);
    assert_eq!(
        line_and_reason(&decisions(&doc)),
        expected(&[
            "3: H9 is cited, but no row of the decisions index has it",
            "8: H2 is cited again, first on line 8",
            "9: H3 is cited in What the core is, but lands in Authority",
            "10: H5 is cited, but it lands in the decisions index",
            "14: H7 is cited, but it is superseded",
            "24: H6 is cited nowhere, but lands in Authority",
            "25: H1 a is in two rows, first on line 22",
            "28: H8 is superseded, but no other row supersedes it",
            "29: H10 lands in #open, which is no second-level heading",
            "30: H11 lands in neither a link to a section, an ADR's link nor superseded",
        ])
    );
}

#[test]
fn a_decision_landing_in_a_dated_adr_is_linked_by_its_name_and_a_label_other_than_the_file_is_named()
 {
    let tree = Memory::default().file(
        "docs/adr/2026-12-16-dated-way.md",
        &text(&[
            "---",
            "layer: implementation",
            "kind: adr",
            "describes: [bin/x]",
            "verified: 2026-12-16",
            "sources: [H1, H2, H3]",
            "status: accepted",
            "---",
            "",
            "# A dated way",
        ]),
    );
    let doc = text(&[
        "# Doc",
        "",
        "## Decisions index",
        "",
        "<!-- data: decisions -->",
        "",
        "| Id | Says | Supersedes | Lands in |",
        "| - | - | - | - |",
        "| H1 | x | - | [ADR 2026-12-16-dated-way](adr/2026-12-16-dated-way.md) |",
        "| H2 | x | - | [ADR 2026-12-16](adr/2026-12-16-dated-way.md) |",
        "| H3 | x | - | [ADR 2026-12-17-dated-way](adr/2026-12-16-dated-way.md) |",
        "",
        "<!-- /data: decisions -->",
    ]);
    assert_eq!(
        line_and_reason(&decision_problems(&tree, "docs/doc.md", &doc)),
        expected(&[
            "10: H2 lands in neither a link to a section, an ADR's link nor superseded",
            "11: H3 lands in neither a link to a section, an ADR's link nor superseded",
        ])
    );
}

#[test]
fn a_decision_landing_in_an_adrs_link_whose_file_is_missing_or_whose_sources_do_not_list_it_is_named()
 {
    let tree = Memory::default()
        .file(
            "docs/adr/0001-one.md",
            &text(&[
                "---",
                "layer: implementation",
                "kind: adr",
                "describes: [bin/x]",
                "verified: 2026-12-03",
                "sources: [H1, \"H4\", H6 Q1, T2]",
                "status: accepted",
                "---",
                "",
                "# One",
                "",
                "Not a source here: H3.",
            ]),
        )
        .file(
            "docs/adr/0002-two.md",
            &text(&["# One", "", "No frontmatter: H7."]),
        );
    let doc = text(&[
        "# Doc",
        "",
        "## Authority",
        "",
        "Daniel grants (H4).",
        "",
        "## Decisions index",
        "",
        "<!-- data: decisions -->",
        "",
        "| Id | Says | Supersedes | Lands in |",
        "| - | - | - | - |",
        "| H1 | x | - | [ADR 0001](adr/0001-one.md) |",
        "| H2 | x | - | [ADR 0009](adr/0009-gone.md) |",
        "| H3 | x | - | [ADR 0001](adr/0001-one.md) |",
        "| H4 | x | - | [ADR 0001](adr/0001-one.md) |",
        "| H5 | x | - | [ADR 0003](adr/0001-one.md) |",
        "| H6 Q1 | x | - | [ADR 0001](adr/0001-one.md) |",
        "| H6 | x | - | [ADR 0001](adr/0001-one.md) |",
        "| H7 | x | - | [ADR 0002](adr/0002-two.md) |",
        "| H8 | x | - | [ADR 0001](docs/adr/0001-one.md) |",
        "",
        "<!-- /data: decisions -->",
    ]);
    assert_eq!(
        line_and_reason(&decision_problems(&tree, "docs/doc.md", &doc)),
        expected(&[
            "5: H4 is cited, but it lands in ADR 0001",
            "14: H2 lands in adr/0009-gone.md, which does not exist",
            "15: H3 lands in adr/0001-one.md, whose sources do not list it",
            "17: H5 lands in neither a link to a section, an ADR's link nor superseded",
            "19: H6 lands in adr/0001-one.md, whose sources do not list it",
            "20: H7 lands in adr/0002-two.md, whose sources do not list it",
            "21: H8 lands in neither a link to a section, an ADR's link nor superseded",
        ])
    );
}

#[test]
fn a_port_subsection_missing_a_label_doubling_one_or_holding_two_out_of_order_is_named() {
    let doc = text(&[
        "# Doc",
        "",
        "## Ports and adapters",
        "",
        "### The template",
        "",
        "- **Purpose**: not a port.",
        "",
        "### Platform",
        "",
        "- **Purpose**: p.",
        "- **Operations**: o.",
        "- **Adapters**: a.",
        "- **The fake**: f.",
        "- **The contract tests**: c.",
        "- **The capabilities report**: r.",
        "",
        "### Vcs",
        "",
        "- **Purpose**: p.",
        "- **Adapters**: a.",
        "- **Operations**: o.",
        "- **The fake**: f.",
        "- **The fake**: f again.",
        "- **The contract tests**: c.",
        "- **The capabilities report**: r.",
        "- **Known gaps**: g.",
        "",
        "### The API and its doors",
        "",
        "No labels here.",
        "",
        "## Crates",
        "",
        "### Elsewhere",
        "",
        "- **Purpose**: not a port.",
    ]);
    assert_eq!(
        line_and_reason(&port_problems("doc.md", &doc)),
        expected(&[
            "9: Platform has no Known gaps",
            "22: Vcs has Operations after Adapters",
            "24: Vcs has The fake again, first on line 23",
        ])
    );
    let none = text(&[
        "# Doc",
        "",
        "## Ports and adapters",
        "",
        "### The template",
        "",
        "### The API and its doors",
    ]);
    assert_eq!(
        line_and_reason(&port_problems("doc.md", &none)),
        expected(&["3: Ports and adapters has no port subsection"])
    );
    let no_section = text(&["# Doc", "", "## Crates"]);
    assert_eq!(
        line_and_reason(&port_problems("doc.md", &no_section)),
        expected(&["0: the doc has no Ports and adapters section"])
    );
}

#[test]
fn a_step_that_needs_itself_a_later_step_or_one_not_in_the_table_is_named() {
    let doc = text(&[
        "## The order of work",
        "",
        "<!-- data: steps -->",
        "",
        "| Step | What | Needs | Ends when | Done by |",
        "| - | - | - | - | - |",
        "| 0 | a | - | x | T359 |",
        "| 1 | b | 1 | x | - |",
        "| 3 | c | 4's phase 1 | x | - |",
        "| 2 | d | 0, 9 | x | - |",
        "| 4 | e | 0 and 1 | x | - |",
        "| x | f | - | x | - |",
        "",
        "<!-- /data: steps -->",
    ]);
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &doc)),
        expected(&[
            "8: step 1 needs itself",
            "9: step 3 needs step 4, a later step",
            "10: step 2 comes after step 3",
            "10: step 2 needs step 9, which is no step of the table",
            "11: step 4 needs 0 and 1, which is neither - nor steps joined by a comma",
            "12: step x is not a whole number or a whole number with a lower-case letter",
        ])
    );
}

#[test]
fn a_step_split_in_lettered_parts_rises_by_letter_and_a_part_needs_the_earlier_parts_only() {
    let ok = text(&[
        "<!-- data: steps -->",
        "| Step | What | Needs | Done by |",
        "| - | - | - | - |",
        "| 5 | a | - | - |",
        "| 6 | a2 | 5 | - |",
        "| 7a | b | 5 | T9 |",
        "| 7b | c | 5, 7a | - |",
        "| 8a | d | 5, 7 | - |",
        "| 8b | e | 6, 8a | - |",
        "<!-- /data: steps -->",
    ]);
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &ok)),
        Vec::<String>::new()
    );
    let bad = text(&[
        "<!-- data: steps -->",
        "| Step | What | Needs | Done by |",
        "| - | - | - | - |",
        "| 5 | a | - | - |",
        "| 7a | b | 7b | - |",
        "| 7b | c | 7b | - |",
        "| 8b | d | 8 | - |",
        "| 8a | e | 9a | - |",
        "| 8 | f | - | - |",
        "<!-- /data: steps -->",
    ]);
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &bad)),
        expected(&[
            "5: step 7a needs step 7b, a later step",
            "6: step 7b needs itself",
            "7: step 8b needs itself",
            "8: step 8a comes after step 8b",
            "8: step 8a needs step 9a, which is no step of the table",
            "9: step 8 has rows with and without a letter",
            "9: step 8 comes after step 8a",
        ])
    );
}

#[test]
fn a_done_by_cell_that_is_neither_a_dash_nor_a_task_id_is_named() {
    let doc = text(&[
        "<!-- data: steps -->",
        "| Step | What | Needs | Done by |",
        "| - | - | - | - |",
        "| 0 | a | - | T359 |",
        "| 1 | b | 0 | t370 |",
        "| 2 | c | 1 | T0 |",
        "| 3 | d | 2 | T674, T675 |",
        "| 4 | e | 3 | |",
        "| 5 | f | 4 | done |",
        "| 6 | g | 5 | - |",
        "<!-- /data: steps -->",
    ]);
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &doc)),
        expected(&[
            "5: step 1 is done by t370, which is neither - nor a task id T<n>",
            "6: step 2 is done by T0, which is neither - nor a task id T<n>",
            "7: step 3 is done by T674, T675, which is neither - nor a task id T<n>",
            "8: step 4 is done by , which is neither - nor a task id T<n>",
            "9: step 5 is done by done, which is neither - nor a task id T<n>",
        ])
    );
}

#[test]
fn a_line_naming_the_task_or_the_done_step_that_added_a_thing_is_named_outside_the_decisions_index()
{
    let doc = text(&[
        "# Doc",
        "",
        "- **The contract tests**: every operation.",
        "  T1's add: a path's state names a file.",
        "  T734 built the notices, and T919 adds a stop.",
        "T12 added a read (`pr`); T737 makes it depend on another.",
        "Step 2 built paths; step 3 built the service lifecycle.",
        "Step 5a's add: a file that is malformed is a refusal.",
        "The effect kinds, which step 4 added, are in the contract.",
        "",
        "| Path | Note |",
        "| - | - |",
        "| `bin/x` | T7 built its read |",
        "",
        "Step 5c adds a flag, which step 8 deletes, and step 6 builds the door.",
        "Finding a program is built in both adapters (T737), by T782.",
        "T1's address, T1's additions and what T12 builtin holds are other words.",
        "A step built it, the step it built, and XT1 built nothing.",
        "Step 12ab built and step built are no step's number.",
        "",
        "<!-- data: decisions -->",
        "",
        "| Id | Says | Supersedes | Lands in |",
        "| - | - | - | - |",
        "| T1 | T1 built the thing, and step 2 added it | - | superseded |",
        "",
        "<!-- /data: decisions -->",
        "Step 3's add: after the index.",
    ]);
    assert_eq!(
        line_and_reason(&attribution_problems("doc.md", &doc)),
        expected(&[
            "4: T1's add names the task or the done step that added a thing",
            "5: T734 built names the task or the done step that added a thing",
            "5: T919 adds names the task or the done step that added a thing",
            "6: T12 added names the task or the done step that added a thing",
            "6: T737 makes names the task or the done step that added a thing",
            "7: Step 2 built names the task or the done step that added a thing",
            "7: step 3 built names the task or the done step that added a thing",
            "8: Step 5a's add names the task or the done step that added a thing",
            "9: step 4 added names the task or the done step that added a thing",
            "13: T7 built names the task or the done step that added a thing",
            "28: Step 3's add names the task or the done step that added a thing",
        ])
    );
}

#[test]
fn a_marker_with_no_partner_a_marker_name_used_again_a_missing_table_and_a_missing_column_are_named()
 {
    let doc = text(&[
        "<!-- data: steps -->",
        "",
        "| Step | Needs | Done by |",
        "| - | - | - |",
        "| 0 | - | - |",
        "",
        "<!-- /data: steps -->",
        "<!-- data: steps -->",
        "| Step | Needs |",
        "<!-- /data: steps -->",
        "<!-- /data: steps -->",
        "<!-- data: steps -->",
    ]);
    let marker_lines = [
        "8: the marker name steps is used again, first on line 1",
        "11: the marker <!-- /data: steps --> has no opening marker",
        "12: the marker name steps is used again, first on line 1",
        "12: the marker <!-- data: steps --> has no closing marker",
    ];
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &doc)),
        expected(&marker_lines)
    );
    assert_eq!(
        line_and_reason(&decisions(&doc)),
        expected(&["0: no table sits between markers named decisions"])
    );
    let columns = text(&[
        "<!-- data: steps -->",
        "| Step | What |",
        "| - | - |",
        "| 0 | a |",
        "<!-- /data: steps -->",
    ]);
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &columns)),
        expected(&[
            "2: the table has no Needs column",
            "2: the table has no Done by column",
        ])
    );
}

#[test]
fn a_clean_doc_prints_nothing_under_every_check() {
    let glossary = text(&[
        "# Team",
        "",
        "## Language",
        "",
        "**Notice**:",
        "An item that tells Daniel of a problem.",
        "_Avoid_: `Notifier`",
    ]);
    let doc = text(&[
        "# Doc",
        "",
        "Opening.",
        "",
        "## Glossary",
        "",
        "A notice is an item (H1).",
        "",
        "## Ports and adapters",
        "",
        "### The template",
        "",
        "Seven parts.",
        "",
        "### Platform",
        "",
        "- **Purpose**: p.",
        "- **Operations**: o.",
        "",
        "| Operation | What it does |",
        "| - | - |",
        "| spawn | starts (not a citation) |",
        "",
        "- **Adapters**: a.",
        "- **The fake**: f.",
        "- **The contract tests**: c.",
        "- **The capabilities report**: r.",
        "- **Known gaps**: g.",
        "",
        "#### More",
        "",
        "Still Platform.",
        "",
        "### The API and its doors",
        "",
        "Doors.",
        "",
        "## The order of work",
        "",
        "Steps (H2 q1).",
        "",
        "<!-- data: steps -->",
        "",
        "| Step | What | Needs | Ends when | Done by |",
        "| - | - | - | - | - |",
        "| 0 | a | - | x | T3 |",
        "| 1 | b | 0 | x | T12 |",
        "| 3 | c | 0, 1's phase 2 | x | - |",
        "",
        "<!-- /data: steps -->",
        "",
        "## Decisions index",
        "",
        "<!-- data: decisions -->",
        "",
        "| Id | Says | Supersedes | Lands in |",
        "| - | - | - | - |",
        "| H1 | Drops the Notifier | H0, H3 | [Glossary](#glossary) |",
        "| H2 q1 | x | - | [The order of work](#the-order-of-work) |",
        "| H3, H4 | x | - | superseded |",
        "| H5 | x | H4 | [Decisions index](#decisions-index) |",
        "",
        "<!-- /data: decisions -->",
    ]);
    assert_eq!(
        path_line_and_reason(&retired(&glossary, &doc)),
        Vec::<String>::new()
    );
    assert_eq!(line_and_reason(&decisions(&doc)), Vec::<String>::new());
    assert_eq!(
        line_and_reason(&port_problems("doc.md", &doc)),
        Vec::<String>::new()
    );
    assert_eq!(
        line_and_reason(&step_problems("doc.md", &doc)),
        Vec::<String>::new()
    );
    assert_eq!(
        line_and_reason(&attribution_problems("doc.md", &doc)),
        Vec::<String>::new()
    );
}

#[test]
fn a_tree_without_the_doc_names_each_doc_rule_at_the_rule_and_a_registry_without_them_checks_nothing()
 {
    let rules: &[Rule] = rules::all().expect("the registry parses");
    let found = doc_problems(rules, &Memory::default());
    assert_eq!(
        found
            .iter()
            .map(|problem| (problem.path.as_str(), problem.rule.as_str()))
            .collect::<Vec<_>>(),
        [
            ("crates/team-model/rules/doc.toml", "doc.no-retired-name"),
            ("crates/team-model/rules/doc.toml", "doc.decisions-index"),
            ("crates/team-model/rules/doc.toml", "doc.port-template"),
            ("crates/team-model/rules/doc.toml", "doc.steps"),
            ("crates/team-model/rules/doc.toml", "doc.no-attribution"),
        ]
    );
    assert!(found.iter().all(|problem| {
        problem
            .problem
            .starts_with("its doc docs/rust-core.md is not in the tree")
    }));
    let others: Vec<Rule> = rules
        .iter()
        .filter(|rule| rule.area != "doc")
        .cloned()
        .collect();
    assert_eq!(
        doc_problems(&others, &Memory::default()),
        Vec::<Problem>::new()
    );
}
