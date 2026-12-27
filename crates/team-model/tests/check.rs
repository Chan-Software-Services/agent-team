#![cfg(test)]

use std::collections::{BTreeMap, BTreeSet};

use team_model::check::{Problem, Tree, citations, problems, problems_of_rule};
use team_model::rules::{Row, Rule, parse_area};

#[derive(Default)]
struct Memory {
    files: BTreeMap<String, String>,
    symbols: BTreeSet<(String, String)>,
}

impl Memory {
    fn file(mut self, path: &str, text: &str) -> Self {
        self.files.insert(path.to_owned(), text.to_owned());
        self
    }

    fn defines(mut self, path: &str, symbol: &str) -> Self {
        self.symbols.insert((path.to_owned(), symbol.to_owned()));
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

    fn has_symbol(&self, path: &str, symbol: &str) -> bool {
        self.symbols.contains(&(path.to_owned(), symbol.to_owned()))
    }
}

const RULES: &str = r#"
[[rule]]
id = "registry.by-symbol"
sentence = "A symbol holds."
decisions = []
home = { file = "src/a.rs", symbol = "holds" }
test = { file = "tests/a.rs", name = "it_holds" }

[[rule]]
id = "registry.by-table"
sentence = "A table holds."
decisions = []
home = { table = "authority::VERBS" }
test = { file = "tests/a.rs", name = "it_holds" }
"#;

fn rules() -> Vec<Rule> {
    parse_area("registry", RULES).expect("the rules parse")
}

fn rows() -> Vec<Row> {
    vec![
        Row {
            table: "authority::VERBS",
            rule: "registry.by-table",
        },
        Row {
            table: "authority::VERBS",
            rule: "registry.other",
        },
    ]
}

fn whole() -> Memory {
    Memory::default()
        .file("src/a.rs", "")
        .file("tests/a.rs", "")
        .file("crates/team-model/src/authority.rs", "")
        .defines("src/a.rs", "holds")
        .defines("tests/a.rs", "it_holds")
}

fn lines(found: &[Problem]) -> Vec<String> {
    found.iter().map(ToString::to_string).collect()
}

#[test]
fn a_tree_that_holds_every_home_and_test_is_clean_but_for_a_row_of_no_rule() {
    let found = problems(&rules(), &rows(), &whole());
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/src/authority.rs:1: registry.other: a row of authority::VERBS names a rule the registry does not hold"
        ]
    );
}

#[test]
fn a_rule_whose_home_table_file_or_symbol_is_missing_is_refused() {
    let no_symbol = Memory::default()
        .file("src/a.rs", "")
        .file("tests/a.rs", "")
        .defines("tests/a.rs", "it_holds");
    let found = problems_of_rule(&rules(), &[], &no_symbol, "registry.by-symbol");
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/rules/registry.toml:2: registry.by-symbol: its home, src/a.rs, defines no holds"
        ]
    );
    let no_file = Memory::default()
        .file("tests/a.rs", "")
        .defines("tests/a.rs", "it_holds");
    let found = problems_of_rule(&rules(), &[], &no_file, "registry.by-symbol");
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/rules/registry.toml:2: registry.by-symbol: its home's file src/a.rs is not in the tree"
        ]
    );
    let found = problems_of_rule(&rules(), &[], &whole(), "registry.by-table");
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/rules/registry.toml:9: registry.by-table: its home names the table authority::VERBS, which no module of team-model holds"
        ]
    );
}

#[test]
fn a_rule_whose_test_file_or_name_is_missing_is_refused() {
    let no_name = Memory::default()
        .file("src/a.rs", "")
        .file("tests/a.rs", "")
        .defines("src/a.rs", "holds");
    let found = problems_of_rule(&rules(), &[], &no_name, "registry.by-symbol");
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/rules/registry.toml:2: registry.by-symbol: its test, tests/a.rs, defines no it_holds"
        ]
    );
    let no_file = Memory::default()
        .file("src/a.rs", "")
        .defines("src/a.rs", "holds");
    let found = problems_of_rule(&rules(), &[], &no_file, "registry.by-symbol");
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/rules/registry.toml:2: registry.by-symbol: its test's file tests/a.rs is not in the tree"
        ]
    );
}

#[test]
fn a_rule_with_no_row_and_a_row_with_no_rule_are_both_refused() {
    let only_other = [Row {
        table: "authority::VERBS",
        rule: "registry.other",
    }];
    let tree = whole().file(
        "crates/team-model/src/authority.rs",
        "const A: &str = \"x\";\nconst B: &str = \"registry.other\";\n",
    );
    let found = problems(&rules(), &only_other, &tree);
    assert_eq!(
        lines(&found),
        [
            "crates/team-model/rules/registry.toml:9: registry.by-table: its home, the table authority::VERBS, holds no row carrying this id",
            "crates/team-model/src/authority.rs:2: registry.other: a row of authority::VERBS names a rule the registry does not hold",
        ]
    );
}

fn with_markdown(text: &str) -> Memory {
    whole().file("docs/a.md", text)
}

fn cited(text: &str) -> Vec<String> {
    let rows = [Row {
        table: "authority::VERBS",
        rule: "registry.by-table",
    }];
    lines(&problems(&rules(), &rows, &with_markdown(text)))
}

#[test]
fn a_citation_of_no_rule_is_refused_and_one_in_a_code_span_or_a_fence_is_left_alone() {
    assert_eq!(
        cited("Prose cites [R:registry.by-symbol] and [R:registry.nope] here.\n"),
        ["docs/a.md:1: registry.nope: a citation names no rule of the registry"]
    );
    assert_eq!(
        cited("An example `[R:registry.nope]` and ``[R:a.b] with ` inside`` stay.\n"),
        Vec::<String>::new()
    );
    assert_eq!(
        cited("```\n[R:registry.nope]\n```\n~~~md\n[R:registry.nope]\n~~~\n[R:registry.gone]\n"),
        ["docs/a.md:7: registry.gone: a citation names no rule of the registry"]
    );
    assert_eq!(
        cited("````\n```\n[R:registry.nope]\n````\n"),
        Vec::<String>::new()
    );
    assert_eq!(
        cited("An unclosed [R:registry.nope\n"),
        Vec::<String>::new()
    );
    assert_eq!(
        cited("[R:] is a citation of no id\n"),
        ["docs/a.md:1: : a citation names no rule of the registry"]
    );
}

#[test]
fn a_line_that_states_a_rule_in_other_words_is_refused() {
    assert_eq!(
        cited("[R:registry.by-symbol] A symbol holds.\n"),
        Vec::<String>::new()
    );
    assert_eq!(
        cited("- [R:registry.by-symbol]   A symbol holds.  \n"),
        Vec::<String>::new()
    );
    assert_eq!(
        cited("2. [R:registry.by-symbol] A symbol holds.\n"),
        Vec::<String>::new()
    );
    assert_eq!(
        cited("[R:registry.by-symbol] A symbol holds, mostly.\n"),
        [
            "docs/a.md:1: registry.by-symbol: a line stating the rule is not its sentence, \"A symbol holds.\""
        ]
    );
    assert_eq!(
        cited("- [R:registry.by-symbol]\n"),
        [
            "docs/a.md:1: registry.by-symbol: a line stating the rule is not its sentence, \"A symbol holds.\""
        ]
    );
    assert_eq!(
        cited("Prose that cites [R:registry.by-symbol] mid line says what it likes.\n"),
        Vec::<String>::new()
    );
}

#[test]
fn a_fence_in_a_list_item_is_a_fence() {
    for text in [
        "- item\n\n    ```\n    [R:registry.nope]\n    ```\n",
        "- item\n    - nested\n\n        ~~~\n        [R:registry.nope]\n\n        [R:registry.nope]\n        ~~~\n",
        "10. item\n\n    ```\n    [R:registry.nope]\n    ```\n",
        "- ```\n  [R:registry.nope]\n  ```\n",
    ] {
        assert_eq!(cited(text), Vec::<String>::new(), "{text}");
    }
}

#[test]
fn a_list_items_fence_closes_or_ends_with_its_item_and_hides_nothing_after_it() {
    for (text, line) in [
        ("- ```\n  a\n  ```\n[R:registry.nope]\n", 4),
        ("- item\n\n  ```\n  never closed\n\n[R:registry.nope]\n", 6),
        ("- item\n\ntext\n\n    ```\n[R:registry.nope]\n", 6),
        ("- item\n\n\u{3000}[R:registry.nope]\n", 3),
    ] {
        assert_eq!(
            cited(text),
            [format!(
                "docs/a.md:{line}: registry.nope: a citation names no rule of the registry"
            )],
            "{text}"
        );
    }
}

#[test]
fn a_code_span_of_three_backticks_at_a_lines_start_opens_no_fence() {
    for (text, line) in [
        ("```x``` is the form.\n[R:registry.nope]\n", 2),
        ("- ```x``` is the form.\n  [R:registry.nope]\n", 2),
        ("- item\n\n    ```x``` is the form.\n[R:registry.nope]\n", 4),
        ("```x``` [R:registry.nope]\n", 1),
    ] {
        assert_eq!(
            cited(text),
            [format!(
                "docs/a.md:{line}: registry.nope: a citation names no rule of the registry"
            )],
            "{text}"
        );
    }
}

#[test]
fn a_fence_after_a_wide_list_marker_or_a_thematic_break_is_read_at_its_own_column() {
    for text in [
        "-   item\n\n  ```\n[R:registry.nope]\n  ```\n",
        "* * *\n\n  ```\n[R:registry.nope]\n  ```\n",
        "- - -\n\n  ```\n[R:registry.nope]\n  ```\n",
        "-   item\n\n       ```\n       [R:registry.nope]\n       ```\n",
    ] {
        assert_eq!(cited(text), Vec::<String>::new(), "{text}");
    }
}

#[test]
fn code_that_commonmark_reads_over_lines_or_inside_blocks_is_left_alone() {
    for text in [
        "A span `over\n[R:registry.nope]` two lines.\n",
        "text\n\n    [R:registry.nope]\n",
        "> ```\n> [R:registry.nope]\n> ```\n",
        "- a\n  - b\n\n    ```\n    [R:registry.nope]\n    ```\n",
    ] {
        assert_eq!(cited(text), Vec::<String>::new(), "{text}");
    }
}

#[test]
fn a_citation_outside_code_is_read_in_any_block() {
    for (text, line) in [
        ("An unclosed ` then [R:registry.nope]\n", 1),
        ("> [R:registry.nope]\n", 1),
        ("| a |\n| - |\n| [R:registry.nope] |\n", 3),
        (
            "| a | b |\n| - | - |\n| ` | x |\n| [R:registry.nope] | ` |\n",
            4,
        ),
        ("# [R:registry.nope]\n", 1),
        ("<p>[R:registry.nope]</p>\n", 1),
    ] {
        assert_eq!(
            cited(text),
            [format!(
                "docs/a.md:{line}: registry.nope: a citation names no rule of the registry"
            )],
            "{text}"
        );
    }
}

#[test]
fn a_citation_right_after_its_items_marker_is_judged_when_it_reads_as_a_link_definition() {
    assert_eq!(
        cited("- [R:registry.by-symbol]: wrong\n\n  10) [R:registry.by-symbol]: wrong\n"),
        [
            "docs/a.md:1: registry.by-symbol: a line stating the rule is not its sentence, \"A symbol holds.\"",
            "docs/a.md:3: registry.by-symbol: a line stating the rule is not its sentence, \"A symbol holds.\"",
        ]
    );
}

#[test]
fn a_citation_right_after_an_indented_items_marker_is_judged() {
    assert_eq!(
        cited("  - [R:registry.by-symbol]: wrong\n"),
        [
            "docs/a.md:1: registry.by-symbol: a line stating the rule is not its sentence, \"A symbol holds.\""
        ]
    );
    assert_eq!(
        cited("- a\n\t- [R:registry.by-symbol] wrong\n"),
        [
            "docs/a.md:2: registry.by-symbol: a line stating the rule is not its sentence, \"A symbol holds.\""
        ]
    );
}

#[test]
fn a_citation_begins_its_line_after_the_indent_and_its_list_marker_alone() {
    for (text, starts_line) in [
        ("[R:a.b] x\n", true),
        ("  [R:a.b] x\n", true),
        ("-   [R:a.b] x\n", true),
        ("- item\n\n  10) [R:a.b] x\n", true),
        ("- [R:a.b] x\r\n", true),
        ("- item\n  [R:a.b] x\n", true),
        ("- - [R:a.b] x\n", false),
        ("> [R:a.b] x\n", false),
        ("> - [R:a.b] x\n", false),
        ("`é` [R:a.b] x\n", false),
        ("- `é` [R:a.b] x\n", false),
        ("# [R:a.b] x\n", false),
    ] {
        let found = citations(text);
        assert_eq!(found.len(), 1, "{text}");
        assert_eq!(found[0].starts_line, starts_line, "{text}");
        assert_eq!(found[0].after, if starts_line { "x" } else { "" }, "{text}");
    }
}

#[test]
fn only_markdown_files_are_read_for_citations() {
    let tree = whole().file("src/notes.txt", "[R:registry.nope]\n");
    assert_eq!(problems(&rules(), &[], &tree).len(), 1);
}

#[test]
fn a_citation_is_found_with_its_line_and_whether_it_begins_the_line() {
    let found = citations("one\n  - [R:a.b] says\ntext [R:c.d]\n");
    assert_eq!(found.len(), 2);
    assert_eq!(
        (
            found[0].id.as_str(),
            found[0].line,
            found[0].starts_line,
            found[0].after.as_str()
        ),
        ("a.b", 2, true, "says")
    );
    assert_eq!(
        (found[1].id.as_str(), found[1].line, found[1].starts_line),
        ("c.d", 3, false)
    );
}
