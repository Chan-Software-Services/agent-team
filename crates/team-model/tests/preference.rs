#![cfg(test)]

use std::collections::BTreeSet;

use team_model::event::PreferenceTopic;
use team_model::preference::{self, Content, Listed, PreferenceId, Proposal, Unreadable, Verdict};

fn answered(message: &str) -> Result<(Vec<u32>, Vec<u32>), Unreadable> {
    let listed: BTreeSet<u32> = (1..=5).collect();
    let reading =
        preference::read_answer(message, &listed, &BTreeSet::new()).map_err(|unread| unread.why)?;
    let of = |wanted: Verdict| {
        reading
            .verdicts
            .iter()
            .filter(|(_, verdict)| **verdict == wanted)
            .map(|(number, _)| *number)
            .collect()
    };
    Ok((of(Verdict::In), of(Verdict::Out)))
}

#[test]
fn every_form_of_a_clause_puts_its_numbers_in_or_out() {
    let cases: &[(&str, &[u32], &[u32])] = &[
        ("1-4 yes", &[1, 2, 3, 4], &[]),
        ("yes 1-4", &[1, 2, 3, 4], &[]),
        ("2 yes", &[2], &[]),
        ("1 and 3 yes", &[1, 3], &[]),
        ("1-2 and 4 YES", &[1, 2, 4], &[]),
        ("2 no", &[], &[2]),
        ("no 2", &[], &[2]),
        ("2 drop", &[], &[2]),
        ("Drop 2", &[], &[2]),
        ("all", &[1, 2, 3, 4, 5], &[]),
        ("yes", &[1, 2, 3, 4, 5], &[]),
        ("All Yes", &[1, 2, 3, 4, 5], &[]),
        ("yes to all", &[1, 2, 3, 4, 5], &[]),
        ("all but 4", &[1, 2, 3, 5], &[4]),
        ("all except 4", &[1, 2, 3, 5], &[4]),
        ("yes but 4", &[1, 2, 3, 5], &[4]),
        ("all yes except 1 and 2", &[3, 4, 5], &[1, 2]),
        ("yes to all but 2-3", &[1, 4, 5], &[2, 3]),
        ("none", &[], &[1, 2, 3, 4, 5]),
        ("no", &[], &[1, 2, 3, 4, 5]),
        ("no to all", &[], &[1, 2, 3, 4, 5]),
        ("the rest yes", &[1, 2, 3, 4, 5], &[]),
        ("others yes", &[1, 2, 3, 4, 5], &[]),
        ("the rest no", &[], &[1, 2, 3, 4, 5]),
        ("others  no", &[], &[1, 2, 3, 4, 5]),
    ];
    for (message, entered, dropped) in cases {
        assert_eq!(
            answered(message),
            Ok((entered.to_vec(), dropped.to_vec())),
            "{message}"
        );
    }
}

#[test]
fn clauses_are_cut_apart_and_a_clause_of_numbers_alone_joins_its_neighbour() {
    let cases: &[(&str, &[u32], &[u32])] = &[
        ("1-2 yes, 3 no", &[1, 2], &[3]),
        ("1 yes; 2 no. 3 yes\n4 no.", &[1, 3], &[2, 4]),
        ("1 yes, the rest no", &[1], &[2, 3, 4, 5]),
        ("2 no, others yes", &[1, 3, 4, 5], &[2]),
        ("1, 2, 3 yes", &[1, 2, 3], &[]),
        ("1 yes, 2, 3 no", &[1], &[2, 3]),
        ("no 4, 5", &[], &[4, 5]),
        ("All but 4, 5", &[1, 2, 3], &[4, 5]),
        ("yes, 4 no", &[1, 2, 3, 5], &[4]),
        ("all, drop 1, 2", &[3, 4, 5], &[1, 2]),
        ("none, 4 no", &[], &[1, 2, 3, 4, 5]),
    ];
    for (message, entered, dropped) in cases {
        assert_eq!(
            answered(message),
            Ok((entered.to_vec(), dropped.to_vec())),
            "{message}"
        );
    }
}

#[test]
fn an_answer_that_could_be_read_two_ways_or_not_at_all_is_refused_whole() {
    let cases: &[(&str, &str, Unreadable)] = &[
        ("yes 1, 2, 3 no", "2", Unreadable::NumbersAlone),
        ("yes, 4", "4", Unreadable::NumbersAlone),
        ("yes, 4, 5 no", "4", Unreadable::NumbersAlone),
        ("no, 4", "4", Unreadable::NumbersAlone),
        ("3", "3", Unreadable::NumbersAlone),
        ("4, the rest yes", "4", Unreadable::NumbersAlone),
        ("none of these", "none of these", Unreadable::NoForm),
        ("let me think", "let me think", Unreadable::NoForm),
        ("5 drop it", "5 drop it", Unreadable::NoForm),
        ("1 yes, that's all", "that's all", Unreadable::NoForm),
        ("4-1 yes", "4-1 yes", Unreadable::NoForm),
        ("all but", "all but", Unreadable::NoForm),
        ("all but 4, 5 yes", "5 yes", Unreadable::CoversEvery),
        ("yes except 4, 5 yes", "5 yes", Unreadable::CoversEvery),
        (
            "all but 4, the rest no",
            "the rest no",
            Unreadable::CoversEvery,
        ),
        ("1 yes, none", "1 yes", Unreadable::CoversEvery),
        ("all, none", "none", Unreadable::CoversEvery),
        ("6 yes", "6 yes", Unreadable::NotListed(6)),
        (
            "1-4000000000 yes",
            "1-4000000000 yes",
            Unreadable::NotListed(6),
        ),
        ("0 no", "0 no", Unreadable::NotListed(0)),
        ("1-3 yes, 2 no", "2 no", Unreadable::InAndOut(2)),
        (" . ", "", Unreadable::NoForm),
    ];
    let listed: BTreeSet<u32> = (1..=5).collect();
    for (message, clause, why) in cases {
        let unread =
            preference::read_answer(message, &listed, &BTreeSet::new()).expect_err(message);
        assert_eq!(
            (unread.clause.as_str(), &unread.why),
            (*clause, why),
            "{message}"
        );
    }
}

#[test]
fn a_rest_clause_passes_over_a_settled_entry_and_a_clause_for_every_entry_does_not() {
    let listed: BTreeSet<u32> = (1..=3).collect();
    let settled = BTreeSet::from([1]);
    let cases: &[(&str, &[(u32, Verdict)])] = &[
        ("the rest yes", &[(2, Verdict::In), (3, Verdict::In)]),
        ("others no", &[(2, Verdict::Out), (3, Verdict::Out)]),
        (
            "1 yes, the rest no",
            &[(1, Verdict::In), (2, Verdict::Out), (3, Verdict::Out)],
        ),
        (
            "none",
            &[(1, Verdict::Out), (2, Verdict::Out), (3, Verdict::Out)],
        ),
        (
            "all but 3",
            &[(1, Verdict::In), (2, Verdict::In), (3, Verdict::Out)],
        ),
    ];
    for (message, verdicts) in cases {
        let reading = preference::read_answer(message, &listed, &settled).expect(message);
        assert_eq!(
            reading.verdicts.into_iter().collect::<Vec<_>>(),
            verdicts.to_vec(),
            "{message}"
        );
    }
}

#[test]
fn a_yes_or_a_no_and_nothing_more_is_marked_bare() {
    let listed: BTreeSet<u32> = (1..=2).collect();
    let bare = |message: &str| {
        preference::read_answer(message, &listed, &BTreeSet::new())
            .expect(message)
            .bare
    };
    for message in ["yes", "No.", " YES\n"] {
        assert!(bare(message), "{message}");
    }
    for message in ["all yes", "none", "yes to all", "yes, 1 no", "1 yes"] {
        assert!(!bare(message), "{message}");
    }
}

const PROJECTS: &[&str] = &["agent-team", "shop"];

#[test]
fn a_file_of_valid_tables_reads_as_its_entries_and_retirements() {
    let file = r#"
[[preference]]
topic = "writing"
projects = ["all"]
text = "Plain words in every report"
words = "say it plainly"
said = "2026-12-01"
source = "message 1001"

[[preference]]
topic = "tools-and-cost"
projects = ["agent-team", "shop"]
text = "Count the cost before a new service"
words = ""
said = 2026-12-02
source = "docs/notes.md"
replaces = "P2"

[[preference]]
retires = "P3"
"#;
    let read = preference::read_proposals(file, PROJECTS).expect("valid");
    let entry =
        |topic, projects: &[&str], text: &str, words: &str, said: &str, source: &str| Content {
            topic,
            projects: projects.iter().map(ToString::to_string).collect(),
            text: text.to_owned(),
            words: words.to_owned(),
            said: said.to_owned(),
            source: source.to_owned(),
            replaces: None,
            permanent: false,
        };
    let mut second = entry(
        PreferenceTopic::ToolsAndCost,
        &["agent-team", "shop"],
        "Count the cost before a new service",
        "",
        "2026-12-02",
        "docs/notes.md",
    );
    second.replaces = PreferenceId::parse("P2");
    assert_eq!(
        read,
        vec![
            Proposal::Enter(entry(
                PreferenceTopic::Writing,
                &["all"],
                "Plain words in every report",
                "say it plainly",
                "2026-12-01",
                "message 1001",
            )),
            Proposal::Enter(second),
            Proposal::Retire(PreferenceId::parse("P3").expect("an id")),
        ]
    );
}

fn problems(file: &str) -> Vec<String> {
    preference::read_proposals(file, PROJECTS)
        .expect_err(file)
        .iter()
        .map(ToString::to_string)
        .collect()
}

fn table(changed: &str, value: Option<&str>) -> String {
    let mut lines = vec!["[[preference]]".to_owned()];
    for (key, ordinary) in [
        ("topic", r#""code""#),
        ("projects", r#"["all"]"#),
        ("text", r#""Small modules""#),
        ("words", r#""""#),
        ("said", r#""2026-12-01""#),
        ("source", r#""message 1001""#),
    ] {
        if key != changed {
            lines.push(format!("{key} = {ordinary}"));
        }
    }
    if let Some(value) = value {
        lines.push(format!("{changed} = {value}"));
    }
    lines.join("\n")
}

#[test]
fn each_problem_of_a_table_is_named_with_its_key() {
    let long = |count: usize| format!("\"{}\"", "a".repeat(count));
    let cases: Vec<(&str, Option<String>, &str)> = vec![
        ("topic", None, "table 1: topic is missing"),
        (
            "topic",
            Some(r#""cooking""#.into()),
            "table 1: topic \"cooking\" is none of design, code, testing, writing, ui, process, asking, tools-and-cost, safety",
        ),
        ("projects", None, "table 1: projects is missing"),
        (
            "projects",
            Some("[]".into()),
            "table 1: projects is not a list of registry names, or [\"all\"]",
        ),
        (
            "projects",
            Some(r#""shop""#.into()),
            "table 1: projects is not a list of registry names, or [\"all\"]",
        ),
        (
            "projects",
            Some(r#"["shop", "nowhere"]"#.into()),
            "table 1: projects names \"nowhere\", which the registry does not hold",
        ),
        (
            "projects",
            Some(r#"["all", "shop"]"#.into()),
            "table 1: projects holds \"all\" beside other names",
        ),
        ("text", None, "table 1: text is missing"),
        ("text", Some("4".into()), "table 1: text is not a string"),
        ("text", Some(r#""  ""#.into()), "table 1: text is empty"),
        (
            "text",
            Some(r#""one\ntwo""#.into()),
            "table 1: text is on more than one line",
        ),
        (
            "text",
            Some(long(201)),
            "table 1: text is over 200 characters",
        ),
        ("words", None, "table 1: words is missing"),
        (
            "words",
            Some(r#""one\rtwo""#.into()),
            "table 1: words is on more than one line",
        ),
        (
            "words",
            Some(long(301)),
            "table 1: words is over 300 characters",
        ),
        ("said", None, "table 1: said is missing"),
        (
            "said",
            Some(r#""last week""#.into()),
            "table 1: said is not a date such as 2026-12-01",
        ),
        (
            "said",
            Some(r#""2026-02-30""#.into()),
            "table 1: said is not a date such as 2026-12-01",
        ),
        ("source", None, "table 1: source is missing"),
        ("source", Some(r#""""#.into()), "table 1: source is empty"),
        (
            "source",
            Some(long(201)),
            "table 1: source is over 200 characters",
        ),
        (
            "source",
            Some(r#""docs/notes.md (2026-11-05, draft)""#.into()),
            "table 1: source starts with \"(\", or holds \" (\", before a date and \", \", which reads as the day the entry was said",
        ),
        (
            "source",
            Some(r#""(2026-11-05, draft)""#.into()),
            "table 1: source starts with \"(\", or holds \" (\", before a date and \", \", which reads as the day the entry was said",
        ),
        (
            "replaces",
            Some(r#""3""#.into()),
            "table 1: replaces is not an entry's id such as P3",
        ),
        (
            "text",
            Some(r#""permanent: Small modules""#.into()),
            "table 1: text starts with \"permanent:\", the mark that permanent = true writes",
        ),
        (
            "permanent",
            Some(r#""yes""#.into()),
            "table 1: permanent is not true or false",
        ),
        (
            "permanent",
            Some("true".into()),
            "table 1: permanent is true, and words is empty: a permanent entry takes Daniel's words",
        ),
        (
            "note",
            Some(r#""x""#.into()),
            "table 1: note is no key of a preference",
        ),
    ];
    for (key, value, problem) in cases {
        assert_eq!(problems(&table(key, value.as_deref())), vec![problem]);
    }
    for (key, count) in [("text", 200), ("words", 300), ("source", 200)] {
        let value = long(count);
        assert!(preference::read_proposals(&table(key, Some(&value)), PROJECTS).is_ok());
    }
}

#[test]
fn a_table_marked_permanent_reads_as_a_permanent_entry() {
    let marked = |value| {
        let table = table("words", Some(r#""never a second database""#));
        preference::read_proposals(&format!("{table}\npermanent = {value}"), PROJECTS)
            .expect("valid")
    };
    let mut entry = content(
        PreferenceTopic::Code,
        &["all"],
        "Small modules",
        "never a second database",
    );
    entry.source = "message 1001".to_owned();
    assert_eq!(marked(false), vec![Proposal::Enter(entry.clone())]);
    entry.permanent = true;
    assert_eq!(marked(true), vec![Proposal::Enter(entry)]);
}

#[test]
fn every_problem_of_every_table_is_named_at_once() {
    let file = format!(
        "{}\n{}\n[[preference]]\nretires = \"P0\"\ntext = \"x\"\n",
        table("topic", None),
        table("said", Some("\"soon\"")),
    );
    assert_eq!(
        problems(&file),
        vec![
            "table 1: topic is missing",
            "table 2: said is not a date such as 2026-12-01",
            "table 3: retires stands alone, so text is not taken with it",
            "table 3: retires is not an entry's id such as P3",
        ]
    );
}

#[test]
fn a_file_that_holds_no_table_of_preferences_is_refused() {
    for file in ["", "preference = []", "preference = 4"] {
        assert_eq!(
            problems(file),
            vec!["the file holds no [[preference]] table"],
            "{file}"
        );
    }
    assert_eq!(
        problems("[[preferences]]\nretires = \"P1\""),
        vec![
            "preferences is no key of the file, which holds [[preference]] tables",
            "the file holds no [[preference]] table",
        ]
    );
    assert!(problems("[[preference")[0].starts_with("the file is not TOML: "));
}

fn content(topic: PreferenceTopic, projects: &[&str], text: &str, words: &str) -> Content {
    Content {
        topic,
        projects: projects.iter().map(|name| (*name).to_owned()).collect(),
        text: text.to_owned(),
        words: words.to_owned(),
        said: "2026-12-01".to_owned(),
        source: "7001".to_owned(),
        replaces: None,
        permanent: false,
    }
}

fn id(text: &str) -> PreferenceId {
    PreferenceId::parse(text).expect("an entry's id")
}

#[test]
fn the_file_holds_each_set_entry_under_its_topic_in_the_tables_order() {
    let ui = content(
        PreferenceTopic::Ui,
        &["all"],
        "Buttons are square.",
        "square",
    );
    let design = content(PreferenceTopic::Design, &["shop"], "One page per task.", "");
    let later = content(
        PreferenceTopic::Ui,
        &["agent-team", "shop"],
        "No modal dialogs.",
        "",
    );
    let file = preference::record_file(&[(id("P2"), &ui), (id("P3"), &design), (id("P7"), &later)]);
    assert_eq!(
        file,
        "`teamd` writes this file from the ledger, and a hand edit is overwritten.\n\
         \n## design\n\n- P3 [shop] One page per task. (2026-12-01, 7001)\n\
         \n## ui\n\n- P2 [all] Buttons are square. (2026-12-01, 7001)\n\
         - P7 [agent-team, shop] No modal dialogs. (2026-12-01, 7001)\n"
    );
    let mut kept = content(PreferenceTopic::Ui, &["all"], "No splash screens.", "never");
    kept.permanent = true;
    assert_eq!(
        preference::record_line(id("P9"), &kept),
        "- P9 [all] permanent: No splash screens. (2026-12-01, 7001)"
    );
    assert_eq!(
        preference::record_file(&[]),
        "`teamd` writes this file from the ledger, and a hand edit is overwritten.\n"
    );
}

#[test]
fn the_files_lines_are_listed_by_project_and_topic() {
    let every = content(PreferenceTopic::Ui, &["all"], "Buttons are [square].", "");
    let shop = content(PreferenceTopic::Design, &["shop"], "One page per task.", "");
    let team = content(
        PreferenceTopic::Ui,
        &["agent-team"],
        "No modal dialogs.",
        "",
    );
    let file = preference::record_file(&[(id("P1"), &every), (id("P2"), &shop), (id("P3"), &team)]);
    let shown = |project, topic| -> Vec<String> {
        preference::listed_lines(&file, project, topic)
            .iter()
            .map(|line| line.chars().take(4).collect())
            .collect()
    };
    assert_eq!(shown(None, None), ["- P2", "- P1", "- P3"]);
    assert_eq!(shown(Some("shop"), None), ["- P2", "- P1"]);
    assert_eq!(shown(Some("agent-team"), None), ["- P1", "- P3"]);
    assert_eq!(shown(Some("other"), None), ["- P1"]);
    assert_eq!(shown(None, Some(PreferenceTopic::Ui)), ["- P1", "- P3"]);
    assert_eq!(shown(Some("shop"), Some(PreferenceTopic::Ui)), ["- P1"]);
}

#[test]
fn the_question_counts_names_the_forms_and_lists_each_entry() {
    let said = content(
        PreferenceTopic::Ui,
        &["all"],
        "Buttons are square.",
        "square ones",
    );
    let mut noted = content(
        PreferenceTopic::Code,
        &["agent-team", "shop"],
        "No globals.",
        "",
    );
    noted.replaces = Some(id("P2"));
    let old = content(PreferenceTopic::Code, &["all"], "Few globals.", "few");
    let retired = content(
        PreferenceTopic::Testing,
        &["shop"],
        "Mock the clock.",
        "mock",
    );
    let enter_said = Proposal::Enter(said);
    let enter_noted = Proposal::Enter(noted);
    let retire = Proposal::Retire(id("P1"));
    let question = preference::question(&[
        Listed {
            id: id("P4"),
            proposal: &enter_said,
            old: None,
        },
        Listed {
            id: id("P5"),
            proposal: &enter_noted,
            old: Some(&old),
        },
        Listed {
            id: id("P6"),
            proposal: &retire,
            old: Some(&retired),
        },
    ]);
    let (first, rest) = question.split_once('\n').expect("a first line");
    assert_eq!(first, "3 preferences for you to say yes or no to.");
    let (forms, entries) = rest.split_once("\n\n").expect("a forms line");
    for form in [
        "1-3 yes",
        "no 4",
        "drop 2",
        "all yes",
        "all but 4",
        "none",
        "the rest no",
    ] {
        assert!(forms.contains(&format!("\"{form}\"")), "{form} in {forms}");
    }
    assert_eq!(
        entries,
        "4. [all] Buttons are square.\n   \
         Your words: \"square ones\" (2026-12-01)\n\
         5. [agent-team, shop] No globals.\n   \
         It replaces P2: Few globals.\n   \
         I have no words of yours for this, only a note of 2026-12-01.\n\
         6. [shop] Retire P1: Mock the clock.\n"
    );
}

#[test]
fn the_question_marks_a_permanent_entry_wherever_it_names_one() {
    let mut old = content(PreferenceTopic::Code, &["all"], "One database.", "one");
    old.permanent = true;
    let mut new = content(PreferenceTopic::Code, &["shop"], "One store.", "one store");
    new.permanent = true;
    new.replaces = Some(id("P1"));
    let enter = Proposal::Enter(new);
    let retire = Proposal::Retire(id("P2"));
    let question = preference::question(&[
        Listed {
            id: id("P3"),
            proposal: &enter,
            old: Some(&old),
        },
        Listed {
            id: id("P4"),
            proposal: &retire,
            old: Some(&old),
        },
    ]);
    let (_, entries) = question.split_once("\n\n").expect("a forms line");
    assert_eq!(
        entries,
        "3. [shop] permanent: One store.\n   \
         It replaces P1: permanent: One database.\n   \
         Your words: \"one store\" (2026-12-01)\n\
         4. [all] Retire P2: permanent: One database.\n"
    );
}

#[test]
fn a_list_of_one_entry_is_counted_as_one() {
    let one = Proposal::Enter(content(PreferenceTopic::Ui, &["all"], "Dark mode.", ""));
    let question = preference::question(&[Listed {
        id: id("P1"),
        proposal: &one,
        old: None,
    }]);
    assert!(question.starts_with("1 preference for you to say yes or no to.\n"));
}
