#![cfg(test)]

use std::collections::BTreeSet;
use std::path::Path;

use team_model::rules::{self, AREAS, Home, Rule, parse_area};

const GOOD: &str = r#"
[[rule]]
id = "registry.one"
sentence = "One thing holds."
decisions = []
home = { table = "authority::VERBS" }
test = { file = "crates/team-model/tests/authority.rs", name = "a_test" }

[[rule]]
id = "registry.two.nested"
sentence = "Another thing holds."
decisions = ["T677 c"]
home = { file = "a.rs", symbol = "two" }
test = { file = "b.rs", name = "a_test" }
"#;

fn refused(area: &str, text: &str) -> Vec<String> {
    parse_area(area, text)
        .expect_err("the file is refused")
        .iter()
        .map(ToString::to_string)
        .collect()
}

fn index_ids() -> BTreeSet<String> {
    let doc = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../docs/rust-core.md");
    let text = std::fs::read_to_string(&doc).expect("the doc is read");
    let table = text
        .split("<!-- data: decisions -->")
        .nth(1)
        .and_then(|rest| rest.split("<!-- /data: decisions -->").next())
        .expect("the decisions table");
    table
        .lines()
        .filter_map(|line| line.strip_prefix("| "))
        .filter_map(|line| line.split(" | ").next())
        .filter(|id| *id != "Id" && *id != "-")
        .map(str::to_owned)
        .collect()
}

#[test]
fn a_file_of_rules_parses_with_each_rules_line_and_its_two_home_forms() {
    let rules = parse_area("registry", GOOD).expect("the file parses");
    assert_eq!(rules.len(), 2);
    assert_eq!(rules[0].id, "registry.one");
    assert_eq!(rules[0].line, 2);
    assert_eq!(rules[0].home, Home::Table("authority::VERBS".to_owned()));
    assert_eq!(rules[1].line, 9);
    assert_eq!(rules[1].decisions, ["T677 c"]);
    assert_eq!(
        rules[1].home,
        Home::Symbol {
            file: "a.rs".to_owned(),
            symbol: "two".to_owned()
        }
    );
    assert_eq!(rules[1].path(), "crates/team-model/rules/registry.toml");
}

#[test]
fn every_embedded_file_parses_and_names_its_area() {
    assert_eq!(
        AREAS.iter().map(|(area, _)| *area).collect::<Vec<_>>(),
        [
            "authority",
            "config",
            "doc",
            "effects",
            "guide",
            "registry",
            "toolkits"
        ]
    );
    for (area, text) in AREAS {
        let rules = parse_area(area, text).unwrap_or_else(|problems| {
            panic!(
                "{area}: {:?}",
                problems.iter().map(ToString::to_string).collect::<Vec<_>>()
            )
        });
        assert!(!rules.is_empty(), "{area}");
        assert!(rules.iter().all(|rule| rule.area == *area));
    }
    assert!(rules::all().is_ok());
}

#[test]
fn an_id_that_is_not_its_files_area_and_a_dotted_name_is_refused() {
    for (id, why) in [
        (
            "config.one",
            "its id's area is not this file's name, registry",
        ),
        ("registry", "an id is lowercase words"),
        ("registry.", "an id is lowercase words"),
        ("registry.One", "an id is lowercase words"),
        ("Registry.one", "an id is lowercase words"),
        ("registry.a b", "an id is lowercase words"),
    ] {
        let text = GOOD.replace("registry.one", id);
        let lines = refused("registry", &text);
        assert_eq!(lines.len(), 1, "{id}: {lines:?}");
        assert!(lines[0].contains(why), "{id}: {lines:?}");
        assert!(
            lines[0].starts_with("crates/team-model/rules/registry.toml:2: "),
            "{lines:?}"
        );
    }
}

#[test]
fn a_duplicate_id_is_refused() {
    let text = GOOD.replace("registry.two.nested", "registry.one");
    let lines = refused("registry", &text);
    assert_eq!(
        lines,
        [
            "crates/team-model/rules/registry.toml:9: registry.one: another rule of this file has this id"
        ]
    );
}

#[test]
fn a_sentence_is_one_line_ending_in_a_full_stop_and_a_table_home_is_module_and_table() {
    let text = GOOD.replace("One thing holds.", "One thing holds");
    assert!(
        refused("registry", &text)[0].contains("a sentence is one line that ends in a full stop")
    );
    let text = GOOD.replace("authority::VERBS", "verbs");
    assert!(refused("registry", &text)[0].contains("is not <module>::<TABLE>"));
}

#[test]
fn a_file_that_is_not_a_rules_file_is_named_with_its_line() {
    for (text, line) in [
        ("[[rule]]\nid = \n", 2),
        ("[[rule]]\nid = \"registry.a\"\n", 1),
        ("[[rule]]\nspeed = 1\n", 2),
        ("[[ruls]]\n", 1),
    ] {
        let lines = refused("registry", text);
        assert_eq!(lines.len(), 1, "{text}");
        assert!(
            lines[0].starts_with(&format!(
                "crates/team-model/rules/registry.toml:{line}: not a rules file: "
            )),
            "{lines:?}"
        );
    }
}

#[test]
fn every_decision_a_rule_carries_is_a_row_of_the_docs_decisions_index() {
    let index = index_ids();
    assert!(index.contains("T677 c"), "{index:?}");
    let rules: &[Rule] = rules::all().expect("the registry parses");
    assert_eq!(rules::unindexed(rules, &index), Vec::<(&str, &str)>::new());
}

#[test]
fn a_decision_that_is_no_row_of_the_index_is_refused_with_its_rule() {
    let rules = parse_area("registry", &GOOD.replace("T677 c", "Z999 none")).expect("it parses");
    assert_eq!(
        rules::unindexed(&rules, &index_ids()),
        [("registry.two.nested", "Z999 none")]
    );
}

#[test]
fn each_table_row_carries_one_rule_id_and_the_tables_are_named_module_and_table() {
    let rows = rules::rows();
    let mut seen = BTreeSet::new();
    for row in &rows {
        assert!(seen.insert(row.rule), "{} has two rows", row.rule);
        assert!(rules::table_file(row.table).is_some(), "{}", row.table);
    }
    assert_eq!(
        rows.iter().map(|row| row.table).collect::<BTreeSet<_>>(),
        BTreeSet::from([
            "authority::REPORTS",
            "authority::VALIDITY",
            "authority::VERBS"
        ])
    );
    assert_eq!(
        rules::table_file("authority::VERBS").as_deref(),
        Some("crates/team-model/src/authority.rs")
    );
    assert_eq!(rules::table_file("verbs"), None);
}

#[test]
fn the_ids_of_the_rows_and_of_the_rules_that_name_a_table_agree() {
    let rules = rules::all().expect("the registry parses");
    let rows = rules::rows();
    for rule in rules {
        if let Home::Table(table) = &rule.home {
            assert!(
                rows.iter()
                    .any(|row| row.table == table && row.rule == rule.id),
                "{} has no row of {table}",
                rule.id
            );
        }
    }
    for row in &rows {
        assert!(
            rules.iter().any(|rule| rule.id == row.rule),
            "{} names no rule",
            row.rule
        );
    }
}
