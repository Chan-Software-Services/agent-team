#![cfg(test)]

use jiff::civil::Date;
use team_model::error::Class;
use team_model::event::ProposalKind;
use team_model::ids::{BodyHash, ProposalId, TaskId};
use team_model::memory::due::{
    self, Call, Counts, End, Found, Judged, Project, Reason, Review, Rule, Stage, State,
};
use team_model::memory::revise::{Act, Against, Candidate, Changes, Plan, RuleRow, RuleVerb, Step};
use team_model::memory::{self, Checked, Checker, Directory, Keys, Map, Memory, Place};
use team_model::proposal::ProposalState;

const TWO: &str = "---
name: drain-at-the-claim
description: count effects from claim to settle
metadata:
  type: project
---

A handler cut before its claim has done nothing.

**Why:** a longer stop breaks callers.

---
name: \"api-schema-binds\"
description: 'the schema test binds every version'
type: feedback
---
The test compares every published version.
";

fn task() -> TaskId {
    TaskId::new("T7").expect("a task")
}

#[test]
fn a_memory_file_splits_into_its_memories_each_with_its_front_matter_and_body() {
    let split = memory::split(TWO);
    assert_eq!(split.unread, Vec::<String>::new());
    let names: Vec<&str> = split.memories.iter().map(|one| one.name.as_str()).collect();
    assert_eq!(names, ["drain-at-the-claim", "api-schema-binds"]);
    let first = &split.memories[0];
    assert_eq!(first.description, "count effects from claim to settle");
    assert_eq!(first.kind(), ProposalKind::Fact);
    assert_eq!(
        first.text,
        "---\nname: drain-at-the-claim\ndescription: count effects from claim to settle\nmetadata:\n  type: project\n---\n\nA handler cut before its claim has done nothing.\n\n**Why:** a longer stop breaks callers.\n"
    );
    let second = &split.memories[1];
    assert_eq!(second.description, "the schema test binds every version");
    assert_eq!(second.kind(), ProposalKind::Rule);
    assert!(second.text.ends_with("every published version.\n"));
}

#[test]
fn a_memory_with_no_type_is_a_fact_and_only_feedback_is_a_rule() {
    for (kind, wanted) in [
        ("", ProposalKind::Fact),
        ("  type: user\n", ProposalKind::Fact),
        ("  type: reference\n", ProposalKind::Fact),
        ("  type: feedback\n", ProposalKind::Rule),
    ] {
        let text = format!("---\nname: one\ndescription: d\n{kind}---\nbody\n");
        let read = memory::read(&text).expect("a memory");
        assert_eq!(read.kind(), wanted, "{text}");
    }
}

#[test]
fn what_is_not_a_memory_is_named_and_the_rest_still_read() {
    let text = format!(
        "Some notes first.\n\n{TWO}---\nname: Bad/Name\ndescription: d\n---\nb\n---\nname: no-description\n---\nb\n"
    );
    let split = memory::split(&text);
    assert_eq!(split.memories.len(), 2);
    assert_eq!(
        split.unread,
        [
            "the text before the first memory is no memory: Some notes first.",
            "a memory's name is letters, digits, dots, dashes and underscores, not \"Bad/Name\"",
            "the memory no-description has no description",
        ]
    );
    assert_eq!(memory::split("").memories.len(), 0);
    assert_eq!(memory::split("\n\n").unread, Vec::<String>::new());
    assert_eq!(
        memory::split("just a line\n").unread,
        ["the text before the first memory is no memory: just a line"]
    );
}

#[test]
fn a_whole_body_reads_as_one_memory_and_refuses_two_or_none() {
    let split = memory::split(TWO);
    let one = memory::read(&split.memories[0].text).expect("one memory");
    assert_eq!(one, split.memories[0]);
    let two = memory::read(TWO).expect_err("two memories");
    assert_eq!(two.class, Class::Refused);
    assert_eq!(two.to_string(), "the body holds 2 memories, not one");
    let none = memory::read("no front matter\n").expect_err("none");
    assert_eq!(
        none.to_string(),
        "the text before the first memory is no memory: no front matter"
    );
}

#[test]
fn the_proposal_id_names_the_project_the_task_and_the_memory() {
    let id = memory::proposal("agent-team", &task(), "drain-at-the-claim").expect("an id");
    assert_eq!(id.as_str(), "agent-team-t7-memory-drain-at-the-claim");
}

#[test]
fn the_index_line_is_the_description_the_file_and_the_bodys_first_line_cut_at_200() {
    let split = memory::split(TWO);
    assert_eq!(
        memory::index_line(&split.memories[0]),
        "- [count effects from claim to settle](drain-at-the-claim.md) - A handler cut before its claim has done nothing."
    );
    let long = Memory {
        description: "d".repeat(150),
        ..split.memories[1].clone()
    };
    let line = memory::index_line(&long);
    assert_eq!(line.chars().count(), 200);
    assert!(line.ends_with("..."), "{line}");
    let empty = memory::read("---\nname: bare\ndescription: d\n---\n").expect("no body");
    assert_eq!(memory::index_line(&empty), "- [d](bare.md)");
}

#[test]
fn a_description_past_the_cap_is_cut_in_its_text_and_the_link_stays_whole() {
    let split = memory::split(TWO);
    let name = &split.memories[1].name;
    for length in [190, 195, 200, 400] {
        let long = Memory {
            description: "d".repeat(length),
            ..split.memories[1].clone()
        };
        let line = memory::index_line(&long);
        assert!(line.chars().count() <= 200, "{length}: {line}");
        assert!(line.starts_with("- [d"), "{line}");
        assert!(
            line.ends_with(&format!("...]({name}.md)")),
            "{length}: {line}"
        );
        let once = memory::indexed(None, &long);
        assert_eq!(once.lines().count(), 1, "{length}");
        assert_eq!(memory::indexed(Some(&once), &long), once, "{length}");
    }
    let accented = Memory {
        description: "é".repeat(300),
        ..split.memories[1].clone()
    };
    let line = memory::index_line(&accented);
    assert_eq!(line, format!("- [{}...]({name}.md)", "é".repeat(172)));
    assert_eq!(line.chars().count(), 200);
}

#[test]
fn an_empty_description_with_a_name_past_the_cap_still_gives_the_link() {
    let split = memory::split(TWO);
    let huge = Memory {
        name: "n".repeat(300),
        description: String::new(),
        first: Some("A first line.".to_owned()),
        ..split.memories[1].clone()
    };
    assert_eq!(
        memory::index_line(&huge),
        format!("- []({}.md)", "n".repeat(300))
    );
}

#[test]
fn a_name_too_long_for_the_cap_still_keeps_its_link() {
    let split = memory::split(TWO);
    let huge = Memory {
        name: "n".repeat(250),
        description: "d".repeat(50),
        ..split.memories[1].clone()
    };
    let line = memory::index_line(&huge);
    assert_eq!(line, format!("- [...]({}.md)", "n".repeat(250)));
    assert_eq!(memory::indexed(Some(&line), &huge), line);
}

#[test]
fn the_index_gains_a_line_once_and_loses_it_by_the_memorys_file() {
    let split = memory::split(TWO);
    let first = &split.memories[0];
    let line = memory::index_line(first);
    let index = memory::indexed(None, first);
    assert_eq!(index, format!("{line}\n"));
    let kept = "- [other](other.md) - x\n";
    let added = memory::indexed(Some(kept), first);
    assert_eq!(added, format!("{kept}{line}\n"));
    assert_eq!(memory::indexed(Some(&added), first), added);
    assert_eq!(
        memory::indexed(Some("- [other](other.md) - x"), first),
        format!("{kept}{line}\n")
    );
    assert_eq!(memory::unindexed(&added, &first.name), kept);
    assert_eq!(memory::unindexed(kept, &first.name), kept);
    let mentions = format!("- [other](other.md) - instead of [it]({}.md)\n", first.name);
    assert_eq!(memory::unindexed(&mentions, &first.name), mentions);
    assert_eq!(
        memory::indexed(Some(&mentions), first),
        format!("{mentions}{line}\n")
    );
}

#[test]
fn a_memorys_file_is_under_its_projects_memory_directory() {
    assert_eq!(
        memory::file("agent-team", "drain-at-the-claim").ok(),
        Some(std::path::PathBuf::from(
            "memory/agent-team/drain-at-the-claim.md"
        ))
    );
    assert_eq!(
        memory::index("agent-team").ok(),
        Some(std::path::PathBuf::from("memory/agent-team/MEMORY.md"))
    );
}

#[test]
fn a_memorys_file_and_index_refuse_a_project_that_is_no_name() {
    for project in ["../outside", "a/b", ".hidden", ""] {
        let refusals = [
            memory::file(project, "drain-at-the-claim").map(|_| ()),
            memory::index(project).map(|_| ()),
        ];
        for refusal in refusals {
            let error = refusal.expect_err("refused");
            assert_eq!(error.class, Class::Refused);
            assert_eq!(
                error.to_string(),
                format!(
                    "the project {project:?} is no directory name: letters, digits, dots, dashes and underscores"
                )
            );
        }
    }
}

#[test]
fn a_memory_named_as_the_index_is_refused_in_any_case() {
    for name in ["MEMORY", "memory", "Memory"] {
        let text = format!("---\nname: {name}\ndescription: d\n---\nx\n");
        assert_eq!(
            memory::read(&text).map_err(|error| error.to_string()),
            Err(format!(
                "a memory may not be named {name}, which is its directory's index"
            ))
        );
    }
}

#[test]
fn an_index_past_200_lines_or_25000_characters_is_named_with_both_counts() {
    let path = std::path::Path::new("memory/proj/MEMORY.md");
    let lines = "- [a](a.md)\n".repeat(200);
    assert_eq!(memory::past_cap(path, &lines), None);
    let more = format!("{lines}- [b](b.md)\n");
    assert_eq!(
        memory::past_cap(path, &more),
        Some("memory/proj/MEMORY.md holds 201 lines and 2411 characters, past the 200 lines or 25000 characters a session loads: merge or move lines out of it".to_owned())
    );
    let long = format!("- [a](a.md) - {}\n", "x".repeat(25_000));
    assert!(memory::past_cap(path, &long).is_some());
    let wide = format!("- [a](a.md) - {}\n", "\u{1f600}".repeat(12_500));
    assert!(memory::past_cap(path, &wide).is_some());
}

fn rows(width: usize, count: usize) -> String {
    let line = "x".repeat(width);
    vec![line; count].join("\n")
}

#[test]
fn the_load_rule_keeps_the_lines_within_200_lines_and_25000_characters_as_the_doctor_cut() {
    let load = |text: &str| memory::load(text);
    assert_eq!(
        (load("").lines, load("").characters, load("").kept),
        (0, 0, 0)
    );
    assert_eq!(load("\n\n  \n").lines, 0);

    let lines = load(&rows(10, 201));
    assert_eq!(
        (lines.lines, lines.characters, lines.kept),
        (201, 2210, 200)
    );
    assert!(lines.past_cap());

    let wide = format!("{}\ny\n", rows(249, 100));
    let cut = load(&wide);
    assert_eq!((cut.lines, cut.characters, cut.kept), (101, 25_001, 100));
    assert!(cut.past_cap());
    let wider = format!("{}\ny\n", rows(250, 100));
    assert_eq!(load(&wider).kept, 99);

    let edge = format!("{}\n{}\ny", rows(249, 99), "x".repeat(250));
    let at = load(&edge);
    assert_eq!((at.lines, at.characters, at.kept), (101, 25_002, 100));
    let inside = format!("{}\n{}\ny", rows(249, 99), "x".repeat(251));
    assert_eq!(load(&inside).kept, 99);

    let whole = load(&"x".repeat(25_000));
    assert_eq!((whole.characters, whole.kept), (25_000, 1));
    assert!(!whole.past_cap());
    let over = load(&"x".repeat(25_001));
    assert_eq!((over.lines, over.characters, over.kept), (1, 25_001, 0));
    assert!(over.past_cap());

    let emoji = load(&format!("{}\n\u{1f600}\n", "x".repeat(24_999)));
    assert_eq!((emoji.lines, emoji.characters, emoji.kept), (2, 25_002, 1));
    assert!(emoji.past_cap());
}

#[test]
fn the_headroom_is_150_lines_and_18750_characters() {
    assert!(!memory::past_headroom(&rows(10, 150)));
    assert!(memory::past_headroom(&rows(10, 151)));
    assert!(!memory::past_headroom(&"x".repeat(18_750)));
    assert!(memory::past_headroom(&"x".repeat(18_751)));
    let two = format!("{}\n{}", "x".repeat(9_374), "x".repeat(9_375));
    assert!(!memory::past_headroom(&two));
    assert!(memory::past_headroom(&format!("{two}x")));
    assert!(memory::load(&rows(10, 151)).past_headroom());
    assert!(!memory::load(&rows(10, 151)).past_cap());
}

fn described(name: &str, description: &str) -> String {
    format!("---\nname: {name}\ndescription: {description}\n---\n\nThe body of {name}.\n")
}

#[test]
fn a_topic_line_is_the_description_and_the_link_cut_to_150_characters() {
    let split = memory::split(TWO);
    let first = &split.memories[0];
    assert_eq!(
        memory::topic_line(first),
        "- [count effects from claim to settle](drain-at-the-claim.md)"
    );
    for length in [60, 100, 150, 400] {
        let long = Memory {
            description: "d".repeat(length),
            ..first.clone()
        };
        let line = memory::topic_line(&long);
        assert!(line.chars().count() <= 150, "{length}: {line}");
        assert!(line.ends_with("](drain-at-the-claim.md)"), "{line}");
        assert_eq!(line.contains("..."), length > 100, "{length}: {line}");
    }
    let line = memory::topic_line(&Memory {
        description: "d".repeat(400),
        ..first.clone()
    });
    assert_eq!(line.chars().count(), 150);
    assert!(line.ends_with("...](drain-at-the-claim.md)"));
}

#[test]
fn a_topics_line_in_the_index_is_cut_to_200_characters_and_links_its_note() {
    assert_eq!(
        memory::topic_index_line("guards", "Guard hooks: command-guard rows"),
        "- [Guard hooks: command-guard rows](topic-guards.md)"
    );
    let line = memory::topic_index_line("guards", &"d".repeat(400));
    assert_eq!(line.chars().count(), 200);
    assert!(line.ends_with("...](topic-guards.md)"));
    assert_eq!(memory::topic_file("guards"), "topic-guards.md");
}

#[test]
fn a_topic_notes_text_is_its_front_matter_then_its_lines() {
    let lines = vec!["- [one](one.md)".to_owned(), "- [two](two.md)".to_owned()];
    assert_eq!(
        memory::topic_note("guards", "Guard hooks: command-guard rows", &lines),
        Ok("---\nname: topic-guards\ndescription: \"Guard hooks: command-guard rows\"\nmetadata:\n  type: reference\n---\n\n- [one](one.md)\n- [two](two.md)\n".to_owned())
    );
    assert_eq!(
        memory::topic_note("empty", "Nothing yet", &[]),
        Ok("---\nname: topic-empty\ndescription: \"Nothing yet\"\nmetadata:\n  type: reference\n---\n".to_owned())
    );
}

#[test]
fn a_topic_description_that_cannot_be_double_quoted_is_refused() {
    for bad in ["say \"hi\"", "a\\b", "a\tb", "a\nb", ""] {
        assert!(
            memory::topic_note("guards", bad, &[]).is_err(),
            "{bad:?} was accepted"
        );
    }
    assert!(memory::topic_note("bad name", "d", &[]).is_err());
}

#[test]
fn a_topic_note_reads_back_its_name_description_lines_and_broken_lines() {
    let lines = vec![
        "- [one](one.md)".to_owned(),
        "- [two](two.md) - x".to_owned(),
    ];
    let text = memory::topic_note("guards", "Guard hooks: rows", &lines).expect("a note");
    let read = memory::read_topic("topic-guards.md", &text).expect("read");
    assert_eq!(read.name, "guards");
    assert_eq!(read.description, "Guard hooks: rows");
    let names: Vec<&str> = read.entries.iter().map(|one| one.memory.as_str()).collect();
    assert_eq!(names, ["one", "two"]);
    assert_eq!(read.entries[1].line, "- [two](two.md) - x");
    assert_eq!(read.broken, Vec::<usize>::new());

    let cut = format!("{text}- [three](three-is-aga...\n- [four](four.md)\n");
    let read = memory::read_topic("topic-guards.md", &cut).expect("read");
    assert_eq!(read.broken, [10]);
    assert_eq!(read.entries.len(), 3);

    let empty = memory::topic_note("empty", "Nothing", &[]).expect("a note");
    assert_eq!(
        memory::read_topic("topic-empty.md", &empty)
            .expect("read")
            .entries,
        Vec::new()
    );
}

#[test]
fn a_topic_note_with_prose_or_without_front_matter_is_refused_naming_the_line() {
    let text = memory::topic_note("guards", "d", &["- [one](one.md)".to_owned()]).expect("a note");
    let prose = format!("{text}Some notes of mine.\n");
    assert_eq!(
        memory::read_topic("topic-guards.md", &prose),
        Err("topic-guards.md line 9 is prose, not a line starting \"- [\"".to_owned())
    );
    for bad in [
        "- [one](one.md)\n",
        "---\nname: topic-x\ndescription: d\n",
        "---\nname: other\ndescription: d\n---\n",
        "---\nname: topic-x\n---\n",
    ] {
        assert!(memory::read_topic("topic-x.md", bad).is_err(), "{bad}");
    }
}

fn parse(text: &str) -> Result<Map, Vec<String>> {
    Map::parse(text)
}

#[test]
fn a_map_parses_its_topics_and_rows_in_order_skipping_comments_and_blanks() {
    let map = parse(
        "# a comment\n\ntopic\tguards\tGuard hooks: rows\ntopic\tempty\tNothing yet\none\tguards\ntwo\tindex\nthree\tretire\tended\n",
    )
    .expect("a map");
    let topics: Vec<(&str, &str)> = map
        .topics
        .iter()
        .map(|topic| (topic.name.as_str(), topic.description.as_str()))
        .collect();
    assert_eq!(
        topics,
        [("guards", "Guard hooks: rows"), ("empty", "Nothing yet")]
    );
    let places: Vec<(&str, &Place)> = map
        .rows
        .iter()
        .map(|row| (row.memory.as_str(), &row.place))
        .collect();
    assert_eq!(
        places,
        [
            ("one", &Place::Topic("guards".to_owned())),
            ("two", &Place::Index),
            ("three", &Place::Retire("ended".to_owned())),
        ]
    );
}

#[test]
fn regroup_refuses_a_memory_whose_front_matter_names_another_file() {
    let home = Home::new();
    write(&home, "memory/proj/x.md", &described("y", "a fact"));
    write(&home, "memory/proj/MEMORY.md", "");
    let problems = memory::regroup(
        &directory(&home),
        &parse("topic\tt\tT\nx\tt\n").expect("a map"),
    )
    .expect_err("a refusal");
    assert_eq!(
        problems,
        ["memory/proj/x.md's front matter names it y, whose file is y.md"]
    );
}

#[test]
fn regroup_refuses_to_retire_a_memory_of_daniels_word_whose_front_matter_does_not_read() {
    for text in [
        "---\nname: said\ndescription: d\nmetadata:\n  word: H2\n\nBody.\n",
        "\u{feff}---\nname: said\ndescription: d\nmetadata:\n  asked: T4\n---\n\nBody.\n",
    ] {
        let home = Home::new();
        write(&home, "memory/proj/said.md", text);
        write(&home, "memory/proj/MEMORY.md", "");
        let problems = memory::regroup(
            &directory(&home),
            &parse("said\tretire\tended\n").expect("a map"),
        )
        .expect_err("a refusal");
        assert_eq!(problems.len(), 1, "{problems:#?}");
        assert!(
            problems[0].contains("memory/proj/said.md is a memory of Daniel's word"),
            "{problems:#?}"
        );
    }
}

#[test]
fn a_topic_note_whose_front_matter_names_another_file_is_refused() {
    for file in ["topic-a.md", "Topic-b.md"] {
        let home = Home::new();
        write(
            &home,
            &format!("memory/proj/{file}"),
            &memory::topic_note("b", "B", &[]).expect("a note"),
        );
        write(&home, "memory/proj/MEMORY.md", "");
        let refusal = format!("{file}'s front matter names it topic-b, whose file is topic-b.md");
        let map = parse("topic\tb\tB\n").expect("a map");
        let problems = memory::regroup(&directory(&home), &map).expect_err("a refusal");
        assert_eq!(problems, [refusal.as_str()]);
        let problems = memory::printed_map(&directory(&home)).expect_err("a refusal");
        assert_eq!(problems, [refusal.as_str()]);
    }
}

#[test]
fn a_map_is_refused_with_every_problem_named_by_line() {
    let text = "topic\tguards\tGuard\n\
one\tguards\textra\n\
two\t\n\
bad name\tguards\n\
topic-x\tguards\n\
topic\tguards\tAgain\n\
three\tguards\n\
three\tindex\n\
four\tnowhere\n\
topic\tonly\n\
topic\tindex\tx\n";
    let problems = parse(text).expect_err("refused");
    assert_eq!(problems.len(), 9, "{problems:#?}");
    let named = |number: usize, part: &str| {
        problems.iter().any(|problem| {
            problem.starts_with(&format!("line {number}: ")) && problem.contains(part)
        })
    };
    assert!(named(
        2,
        "the second field of a 3-field memory row must be retire, not guards"
    ));
    assert!(named(3, "field 2 is empty"));
    assert!(named(4, "no memory name"));
    assert!(named(5, "starts with topic-"));
    assert!(named(6, "defined twice, first at line 1"));
    assert!(named(8, "two rows, the first at line 7"));
    assert!(named(9, "topic nowhere, which no row defines"));
    assert!(named(10, "3 fields"));
    assert!(named(11, "no topic name"));
    let lines: Vec<usize> = problems
        .iter()
        .map(|problem| {
            problem
                .strip_prefix("line ")
                .and_then(|rest| rest.split(':').next())
                .and_then(|number| number.parse().ok())
                .unwrap_or(0)
        })
        .collect();
    assert!(lines.is_sorted());
}

#[test]
fn a_topic_no_row_names_parses_and_a_row_may_name_a_topic_defined_later() {
    let map = parse("one\tlater\ntopic\tlater\tL\ntopic\tnone\tN\n").expect("a map");
    assert_eq!(map.topics.len(), 2);
    assert_eq!(map.rows.len(), 1);
}

struct Home {
    files: std::cell::RefCell<std::collections::BTreeMap<String, String>>,
}

impl Home {
    fn new() -> Home {
        Home {
            files: std::cell::RefCell::default(),
        }
    }
}

fn write(home: &Home, path: &str, text: &str) {
    let name = path
        .strip_prefix("memory/proj/")
        .expect("a file of the project");
    home.files
        .borrow_mut()
        .insert(name.to_owned(), text.to_owned());
}

fn directory(home: &Home) -> Directory {
    Directory::new(
        "proj",
        home.files
            .borrow()
            .iter()
            .map(|(name, text)| (name.clone(), Some(text.clone()))),
    )
}

fn files(home: &Home) -> std::collections::BTreeMap<String, String> {
    directory(home).files
}

const MAP: &str = "topic\tguards\tGuard hooks: rows\n\
topic\tempty\tNothing yet\n\
one\tguards\n\
two\tguards\n\
three\tindex\n\
four\tretire\tended\n";

fn seeded() -> Home {
    let home = Home::new();
    for (name, description) in [
        ("one", "the first fact"),
        ("two", "the second fact"),
        ("three", "the third fact"),
        ("four", "the fourth fact"),
    ] {
        write(
            &home,
            &format!("memory/proj/{name}.md"),
            &described(name, description),
        );
    }
    write(
        &home,
        "memory/proj/MEMORY.md",
        "- [old one](one.md) - x\n- [old three](three.md) - hand-condensed hook\n- [four](four.md)\n",
    );
    home
}

fn apply(home: &Home, plan: &memory::Plan) {
    for (file, text) in &plan.notes {
        write(home, &format!("memory/proj/{file}"), text);
    }
    write(home, "memory/proj/MEMORY.md", &plan.index);
    for file in &plan.remove {
        home.files.borrow_mut().remove(file);
    }
    for retired in &plan.retire {
        home.files
            .borrow_mut()
            .remove(&format!("{}.md", retired.name));
    }
}

#[test]
fn regroup_plans_the_notes_then_the_topic_lines_then_the_standalone_lines() {
    let home = seeded();
    let map = parse(MAP).expect("a map");
    let plan = memory::regroup(&directory(&home), &map).expect("a plan");
    let names: Vec<&str> = plan.notes.iter().map(|(file, _)| file.as_str()).collect();
    assert_eq!(names, ["topic-guards.md", "topic-empty.md"]);
    assert_eq!(
        plan.notes[0].1,
        "---\nname: topic-guards\ndescription: \"Guard hooks: rows\"\nmetadata:\n  type: reference\n---\n\n- [the first fact](one.md)\n- [the second fact](two.md)\n"
    );
    assert_eq!(
        plan.index,
        "- [Guard hooks: rows](topic-guards.md)\n- [Nothing yet](topic-empty.md)\n- [old three](three.md) - hand-condensed hook\n"
    );
    assert_eq!(
        plan.lines,
        [
            "topic-guards.md: 2 memories, 144 bytes",
            "topic-empty.md: 0 memories, 81 bytes",
            "MEMORY.md: 3 lines, 116 characters",
            "retired four: ended",
        ]
    );
    assert_eq!(plan.warnings, Vec::<String>::new());
    assert_eq!(plan.remove, Vec::<String>::new());
    assert_eq!(plan.retire.len(), 1);
    assert!(plan.retire[0].present);
}

#[test]
fn regroup_of_a_standalone_memory_with_no_line_writes_the_index_line() {
    let home = seeded();
    write(&home, "memory/proj/MEMORY.md", "");
    let map =
        parse("three\tindex\none\tretire\tr\ntwo\tretire\tr\nfour\tretire\tr\n").expect("a map");
    let plan = memory::regroup(&directory(&home), &map).expect("a plan");
    assert_eq!(
        plan.index,
        "- [the third fact](three.md) - The body of three.\n"
    );
}

#[test]
fn regroup_applied_twice_gives_the_same_files_and_a_plan_from_them_the_same_plan() {
    let home = seeded();
    let map = parse(MAP).expect("a map");
    let first = memory::regroup(&directory(&home), &map).expect("a plan");
    apply(&home, &first);
    let after = files(&home);
    let second = memory::regroup(&directory(&home), &map).expect("a plan");
    assert_eq!(second.notes, first.notes);
    assert_eq!(second.index, first.index);
    apply(&home, &second);
    assert_eq!(files(&home), after);
    assert!(!after.contains_key("four.md"));
    assert!(!second.retire[0].present);
    assert!(
        second
            .lines
            .contains(&"retired four: already gone".to_owned())
    );
}

#[test]
fn regroup_refuses_all_at_once_a_file_with_no_row_a_row_with_no_file_and_prose() {
    let home = seeded();
    write(
        &home,
        "memory/proj/five.md",
        &described("five", "the fifth"),
    );
    write(&home, "memory/proj/six.md", &described("six", "the sixth"));
    write(
        &home,
        "memory/proj/topic-old.md",
        "---\nname: topic-old\ndescription: \"o\"\n---\n\nMy own notes.\n",
    );
    write(&home, "memory/proj/MEMORY.md", "# Index\n- [one](one.md)\n");
    let map = parse(&format!("{MAP}ghost\tguards\nspook\tindex\n")).expect("a map");
    let problems = memory::regroup(&directory(&home), &map).expect_err("refused");
    let has = |part: &str| problems.iter().any(|problem| problem.contains(part));
    assert!(has("memory/proj/five.md has no row"), "{problems:#?}");
    assert!(has("memory/proj/six.md has no row"), "{problems:#?}");
    assert!(has(
        "the map files ghost but memory/proj/ghost.md is not there"
    ));
    assert!(has(
        "the map files spook but memory/proj/spook.md is not there"
    ));
    assert!(has("topic-old.md line 6 is prose"), "{problems:#?}");
    assert!(has("MEMORY.md line 1 is prose"), "{problems:#?}");
    assert_eq!(problems.len(), 6, "{problems:#?}");
}

#[test]
fn regroup_refuses_a_map_that_would_fill_the_index_past_its_headroom() {
    let home = Home::new();
    let mut map = String::new();
    for number in 0..151 {
        write(
            &home,
            &format!("memory/proj/m{number}.md"),
            &described(&format!("m{number}"), "d"),
        );
        map.push_str(&format!("m{number}\tindex\n"));
    }
    let problems =
        memory::regroup(&directory(&home), &parse(&map).expect("a map")).expect_err("refused");
    assert_eq!(problems.len(), 1);
    assert!(
        problems[0].starts_with("MEMORY.md would hold 151 lines and "),
        "{problems:?}"
    );
    assert!(problems[0].contains("past the headroom of 150 lines or 18750 characters"));
    let fits = map.lines().take(150).collect::<Vec<_>>().join("\n");
    let mut kept = fits.clone();
    kept.push_str("\nm150\tretire\tr\n");
    memory::regroup(&directory(&home), &parse(&kept).expect("a map")).expect("150 lines fit");
}

#[test]
fn regroup_replaces_a_cut_index_line_and_names_it() {
    let home = seeded();
    write(
        &home,
        "memory/proj/MEMORY.md",
        "- [one](one.md)\n- [three](three-is-aga...\n",
    );
    write(
        &home,
        "memory/proj/topic-guards.md",
        &format!(
            "{}- [two](two.md\n",
            memory::topic_note(
                "guards",
                "Guard hooks: rows",
                &["- [one](one.md)".to_owned()]
            )
            .expect("a note")
        ),
    );
    let plan = memory::regroup(&directory(&home), &parse(MAP).expect("a map")).expect("a plan");
    assert_eq!(
        &plan.lines[..2],
        [
            "replaced a broken line of MEMORY.md: line 2",
            "replaced a broken line of topic-guards.md: line 9",
        ]
    );
    assert!(!plan.index.contains("three-is-aga"));
}

#[test]
fn regroup_drops_the_notes_the_map_does_not_define_and_warns_of_a_large_note() {
    let home = seeded();
    write(
        &home,
        "memory/proj/topic-old.md",
        &memory::topic_note("old", "Old", &["- [one](one.md)".to_owned()]).expect("a note"),
    );
    let long = "d".repeat(100);
    for number in 0..40 {
        write(
            &home,
            &format!("memory/proj/big{number}.md"),
            &described(&format!("big{number}"), &long),
        );
    }
    let mut map = String::from(MAP);
    for number in 0..40 {
        map.push_str(&format!("big{number}\tguards\n"));
    }
    let plan = memory::regroup(&directory(&home), &parse(&map).expect("a map")).expect("a plan");
    assert_eq!(plan.remove, ["topic-old.md"]);
    assert!(plan.lines.contains(&"removed topic-old.md".to_owned()));
    assert_eq!(plan.warnings.len(), 1);
    assert!(
        plan.warnings[0].starts_with("topic-guards.md is 4"),
        "{:?}",
        plan.warnings
    );
    assert!(
        plan.warnings[0].ends_with("bytes recall shows: split it with team memory regroup proj")
    );
}

#[test]
fn regroup_refuses_a_memory_file_it_cannot_describe_and_a_topic_description_it_cannot_quote() {
    let home = seeded();
    write(&home, "memory/proj/one.md", "no front matter\n");
    let map = parse(&MAP.replace("Guard hooks: rows", "say \"hi\"")).expect("a map");
    let problems = memory::regroup(&directory(&home), &map).expect_err("refused");
    assert_eq!(problems.len(), 2, "{problems:#?}");
}

#[test]
fn the_printed_map_applied_changes_nothing_but_to_reach_each_unreachable_memory() {
    let home = seeded();
    let plan = memory::regroup(&directory(&home), &parse(MAP).expect("a map")).expect("a plan");
    apply(&home, &plan);
    write(
        &home,
        "memory/proj/five.md",
        &described("five", "the fifth"),
    );
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    assert_eq!(
        printed,
        "topic\tguards\tGuard hooks: rows\ntopic\tempty\tNothing yet\none\tguards\ntwo\tguards\nthree\tindex\n# reached by no index line:\nfive\tindex\n"
    );
    let before = files(&home);
    let again =
        memory::regroup(&directory(&home), &parse(&printed).expect("a map")).expect("a plan");
    apply(&home, &again);
    let after = files(&home);
    let mut changed: Vec<&String> = after
        .iter()
        .filter(|(file, text)| before.get(*file) != Some(*text))
        .map(|(file, _)| file)
        .collect();
    changed.sort();
    assert_eq!(changed, ["MEMORY.md"]);
    assert!(after["MEMORY.md"].contains("](five.md)"));
    let reprinted = memory::printed_map(&directory(&home)).expect("a map");
    assert!(reprinted.contains("five\tindex\n"));
    assert!(
        !reprinted
            .split("# reached")
            .nth(1)
            .unwrap_or("")
            .contains("five")
    );
}

#[test]
fn the_printed_map_keeps_every_topic_note_however_often_the_index_links_it() {
    let home = clean();
    write(
        &home,
        "memory/proj/five.md",
        &described("five", "the fifth"),
    );
    write(
        &home,
        "memory/proj/topic-loose.md",
        "---\nname: topic-loose\ndescription: \" Loose \"\nmetadata:\n  type: reference\n  originSessionId: 5e1f\n---\n\n- [what the fifth is, by hand](five.md)\n\n- [the fifth again](five.md)\n",
    );
    let index = files(&home)["MEMORY.md"].clone();
    write(
        &home,
        "memory/proj/MEMORY.md",
        &format!("{index}- [again](topic-guards.md)\n"),
    );
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    assert_eq!(
        printed,
        "topic\tguards\tGuard hooks: rows\ntopic\tempty\tNothing yet\ntopic\tloose\t Loose \none\tguards\ntwo\tguards\nfive\tloose\nthree\tindex\n# reached by no index line:\n"
    );
    let before = files(&home);
    let plan =
        memory::regroup(&directory(&home), &parse(&printed).expect("a map")).expect("a plan");
    assert_eq!(plan.remove, Vec::<String>::new());
    apply(&home, &plan);
    let after = files(&home);
    let changed: Vec<&String> = after
        .iter()
        .filter(|(file, text)| before.get(*file) != Some(*text))
        .map(|(file, _)| file)
        .collect();
    assert_eq!(changed, ["MEMORY.md"]);
    assert!(memory::check(&directory(&home)).clean());
}

#[test]
fn the_printed_map_names_the_second_note_that_loses_a_memory_two_notes_list() {
    let home = clean();
    write(
        &home,
        "memory/proj/topic-loose.md",
        &memory::topic_note("loose", "Loose", &["- [the first fact](one.md)".to_owned()])
            .expect("a note"),
    );
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    assert!(printed.contains("\none\tguards\n"), "{printed}");
    assert!(!printed.contains("one\tloose"), "{printed}");
    assert!(
        printed.contains("\n# topic-loose.md lists one, which topic-guards.md lists already: applying this map drops it from topic-loose.md\n"),
        "{printed}"
    );
}

#[test]
fn the_printed_map_reads_a_topics_description_from_its_note_not_its_cut_index_line() {
    let home = seeded();
    let long = format!("Guard hooks: {}", "long ".repeat(60));
    let long = long.trim();
    let map = parse(&format!(
        "topic\tguards\t{long}\none\tguards\ntwo\tretire\tr\nthree\tretire\tr\nfour\tretire\tr\n"
    ))
    .expect("a map");
    apply(
        &home,
        &memory::regroup(&directory(&home), &map).expect("a plan"),
    );
    let index = files(&home)["MEMORY.md"].clone();
    assert!(index.contains("...](topic-guards.md)"), "{index}");
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    assert!(
        printed.starts_with(&format!("topic\tguards\t{long}\n")),
        "{printed}"
    );
}

#[test]
fn the_printed_map_names_what_it_skips_and_refuses_a_note_with_prose() {
    let home = seeded();
    write(
        &home,
        "memory/proj/MEMORY.md",
        "- [g](topic-gone.md)\n- [ghost](ghost.md)\n- [one](one.md)\n",
    );
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    assert!(printed.contains("# MEMORY.md links topic-gone.md, which is missing\n"));
    assert!(printed.contains("# MEMORY.md links ghost.md, which is missing\n"));
    assert!(printed.contains("one\tindex\n"));
    write(
        &home,
        "memory/proj/topic-p.md",
        "---\nname: topic-p\ndescription: \"d\"\n---\nprose\n",
    );
    write(&home, "memory/proj/MEMORY.md", "- [p](topic-p.md)\n");
    assert!(memory::printed_map(&directory(&home)).is_err());
    write(&home, "memory/proj/MEMORY.md", "- [one](one.md)\n");
    assert_eq!(
        memory::printed_map(&directory(&home)).expect_err("unlinked"),
        ["topic-p.md line 5 is prose, not a line starting \"- [\""]
    );
}

#[test]
fn the_printed_map_refuses_a_directory_with_a_file_that_cannot_be_read() {
    let unread = Directory::new(
        "proj",
        [("one.md".to_owned(), None), ("topic-p.md".to_owned(), None)],
    );
    assert_eq!(
        memory::printed_map(&unread).expect_err("unread"),
        ["one.md cannot be read", "topic-p.md cannot be read"]
    );
}

#[test]
fn the_printed_map_says_a_line_to_a_missing_memory_is_dropped_and_regroup_drops_it() {
    let home = clean();
    let note = files(&home)["topic-guards.md"].clone();
    write(
        &home,
        "memory/proj/topic-guards.md",
        &format!("{note}- [gone](ghost.md)\n"),
    );
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    assert!(
        printed.contains("\n# topic-guards.md lists ghost, which has no file: applying this map drops it from topic-guards.md\n"),
        "{printed}"
    );
    let plan =
        memory::regroup(&directory(&home), &parse(&printed).expect("a map")).expect("a plan");
    apply(&home, &plan);
    assert_eq!(files(&home)["topic-guards.md"], note);
}

#[test]
fn regroup_names_each_line_of_a_kept_note_that_is_not_its_memorys_description() {
    let home = clean();
    let note = files(&home)["topic-guards.md"].clone();
    write(
        &home,
        "memory/proj/one.md",
        &described("one", "the first fact, corrected"),
    );
    let printed = memory::printed_map(&directory(&home)).expect("a map");
    let plan =
        memory::regroup(&directory(&home), &parse(&printed).expect("a map")).expect("a plan");
    assert_eq!(
        plan.warnings,
        [
            "topic-guards.md keeps \"- [the first fact](one.md)\", but the description of one gives \"- [the first fact, corrected](one.md)\""
        ]
    );
    apply(&home, &plan);
    assert_eq!(files(&home)["topic-guards.md"], note);
}

fn clean() -> Home {
    let home = seeded();
    let plan = memory::regroup(&directory(&home), &parse(MAP).expect("a map")).expect("a plan");
    apply(&home, &plan);
    home
}

#[test]
fn a_checked_directory_reaches_a_memory_through_a_linked_note() {
    let home = clean();
    let report = memory::check(&directory(&home));
    assert!(report.clean(), "{report:?}");
    let load = report.load.expect("a load");
    assert_eq!((load.lines, load.kept), (3, 3));
}

#[test]
fn check_names_an_unreachable_memory_and_a_note_the_index_does_not_link() {
    let home = clean();
    write(
        &home,
        "memory/proj/five.md",
        &described("five", "the fifth"),
    );
    write(
        &home,
        "memory/proj/topic-loose.md",
        &memory::topic_note("loose", "Loose", &["- [five](five.md)".to_owned()]).expect("a note"),
    );
    let report = memory::check(&directory(&home));
    assert_eq!(report.unreachable, ["five.md", "topic-loose.md"]);
    assert!(!report.clean());
}

#[test]
fn check_names_a_missing_link_a_broken_line_a_large_note_and_an_unread_file() {
    let home = clean();
    write(
        &home,
        "memory/proj/MEMORY.md",
        "- [g](topic-guards.md)\n- [e](topic-empty.md)\n- [three](three.md)\n- [gone](gone.md)\n- [cut](cut-is-aga...\n",
    );
    let mut note = files(&home)["topic-guards.md"].clone();
    note.push_str("- [lost](lost.md)\n- [cut](cut-is-aga...\n");
    note.push_str(&format!("- [{}](two.md)\n", "x".repeat(4_100)));
    write(&home, "memory/proj/topic-guards.md", &note);
    let report = memory::check(&directory(&home));
    let missing: Vec<(&str, &str)> = report
        .missing
        .iter()
        .map(|one| (one.file.as_str(), one.link.as_str()))
        .collect();
    assert_eq!(
        missing,
        [("MEMORY.md", "gone.md"), ("topic-guards.md", "lost.md")]
    );
    let broken: Vec<(&str, usize)> = report
        .broken
        .iter()
        .map(|one| (one.file.as_str(), one.line))
        .collect();
    assert_eq!(broken, [("MEMORY.md", 5), ("topic-guards.md", 11)]);
    assert_eq!(report.large.len(), 1);
    assert_eq!(report.large[0].file, "topic-guards.md");
    assert!(report.large[0].bytes > 4_096);
    assert_eq!(
        report.unreachable,
        ["four.md"]
            .map(String::from)
            .into_iter()
            .filter(|_| false)
            .collect::<Vec<_>>()
    );
}

#[test]
fn check_reports_a_file_it_cannot_read_as_unread() {
    let home = clean();
    let mut directory = directory(&home);
    directory.files.remove("two.md");
    directory.unread.push("two.md".to_owned());
    let report = memory::check(&directory);
    assert_eq!(report.unread, ["two.md"]);
    assert!(report.missing.is_empty(), "{report:?}");
    assert!(!report.clean());
}

#[test]
fn check_of_a_directory_with_no_index_finds_each_file_unreachable_and_no_load() {
    let home = seeded();
    home.files.borrow_mut().remove("MEMORY.md");
    let report = memory::check(&directory(&home));
    assert_eq!(report.load, None);
    assert_eq!(
        report.unreachable,
        ["four.md", "one.md", "three.md", "two.md"]
    );
}

#[test]
fn the_reader_refuses_a_memory_named_as_a_topic_note() {
    for name in ["topic-x", "Topic-x", "TOPIC-guards"] {
        let text = format!("---\nname: {name}\ndescription: d\n---\nx\n");
        let refused = memory::read(&text).expect_err("refused");
        assert_eq!(refused.class, Class::Refused);
        assert!(refused.to_string().contains("topic note"), "{refused}");
        let split = memory::split(&text);
        assert!(split.memories.is_empty(), "{name}");
        assert_eq!(split.unread.len(), 1);
    }
    memory::read("---\nname: topics-x\ndescription: d\n---\nx\n").expect("not a topic name");
}

#[test]
fn a_note_past_4096_bytes_and_an_index_past_its_headroom_are_worded_with_the_regroup_to_run() {
    assert_eq!(memory::note_warning("proj", "topic-ci.md", 4_096), None);
    assert_eq!(
        memory::note_warning("proj", "topic-ci.md", 4_097).as_deref(),
        Some(
            "memory/proj/topic-ci.md is 4097 bytes, past the 4096 bytes recall shows: split it with team memory regroup proj"
        )
    );
    assert_eq!(memory::headroom_warning("proj", &rows(10, 150)), None);
    let warning = memory::headroom_warning("proj", &rows(10, 151)).expect("past");
    assert_eq!(
        warning,
        "memory/proj/MEMORY.md holds 151 lines and 1660 characters, past the headroom of 150 lines or 18750 characters: move lines into topic notes with team memory regroup proj"
    );
}

#[test]
fn a_clean_report_prints_its_summary_line_and_no_finding() {
    let home = clean();
    let report = memory::check(&directory(&home));
    assert_eq!(report.lines("proj").len(), 1);
    assert!(
        report.lines("proj")[0].starts_with("proj: MEMORY.md 3 lines, "),
        "{:?}",
        report.lines("proj")
    );
}

#[test]
fn each_finding_is_one_line_naming_the_project_and_the_file() {
    let home = clean();
    write(&home, "memory/proj/five.md", &described("five", "fifth"));
    write(
        &home,
        "memory/proj/MEMORY.md",
        "- [g](topic-guards.md)\n- [e](topic-empty.md)\n- [three](three.md)\n- [gone](gone.md)\n- [cut](cut-is-aga...\n",
    );
    let mut note = files(&home)["topic-guards.md"].clone();
    note.push_str(&format!("- [{}](two.md)\n", "x".repeat(4_100)));
    write(&home, "memory/proj/topic-guards.md", &note);
    let mut directory = directory(&home);
    directory.unread.push("six.md".to_owned());
    let lines = memory::check(&directory).lines("proj");
    assert_eq!(lines[0], "proj: MEMORY.md 5 lines, 104 characters");
    assert_eq!(
        lines[1..],
        [
            "proj: unreachable five.md",
            "proj: unreachable six.md",
            "proj: MEMORY.md links gone.md, which is missing",
            "proj: MEMORY.md line 5 is an index line with no whole link",
            "proj: topic-guards.md is 4,257 bytes, past the 4,096 bytes recall shows",
            "proj: six.md cannot be read",
        ]
    );
}

#[test]
fn an_index_past_its_cap_or_its_headroom_says_so_once() {
    let home = clean();
    write(&home, "memory/proj/MEMORY.md", &rows(10, 151));
    let lines = memory::check(&directory(&home)).lines("proj");
    assert!(
        lines
            .iter()
            .any(|line| line
                == "proj: MEMORY.md is past the headroom of 150 lines or 18,750 characters"),
        "{lines:?}"
    );
    write(&home, "memory/proj/MEMORY.md", &rows(10, 201));
    let lines = memory::check(&directory(&home)).lines("proj");
    assert!(
        lines.iter().any(|line| line
            == "proj: MEMORY.md is past the load cap of 200 lines or 25,000 characters, so a session loads its first 200 lines"),
        "{lines:?}"
    );
    assert!(
        !lines.iter().any(|line| line.contains("headroom")),
        "{lines:?}"
    );
}

#[test]
fn the_json_of_a_report_carries_its_index_and_each_finding_and_the_limits() {
    let home = clean();
    let report = memory::check(&directory(&home));
    let json = report.json("proj");
    assert_eq!(json["project"], "proj");
    assert_eq!(
        json["index"],
        serde_json::json!({"lines": 3, "characters": 116, "kept": 3, "past_cap": false, "past_headroom": false})
    );
    for key in ["unreachable", "missing", "broken", "large", "unread"] {
        assert_eq!(json[key], serde_json::json!([]), "{key}");
    }
    let mut directory = directory(&home);
    directory.files.remove("MEMORY.md");
    let json = memory::check(&directory).json("proj");
    assert_eq!(json["index"], serde_json::Value::Null);
    assert_eq!(
        memory::limits(),
        serde_json::json!({"lines": 200, "characters": 25000, "headroom_lines": 150, "headroom_characters": 18750, "note_bytes": 4096})
    );
}

const WRITTEN: &str = "---\nname: deny-by-id\ndescription: deny a tool by its id\nmetadata:\n  node_type: memory\n  type: feedback\n  checked: 2026-12-23 3fa9c1d2e4b6 T1034\n  until: T77 merged\n  word: H402\n  asked: T1034\n---\n\nThe id is stable.\n";

fn day(text: &str) -> Date {
    text.parse().expect("a day")
}

fn a_proposal(text: &str) -> ProposalId {
    ProposalId::new(text).expect("a proposal")
}

fn a_task(text: &str) -> TaskId {
    TaskId::new(text).expect("a task")
}

#[test]
fn the_four_keys_are_read_as_the_type_line_is() {
    let keys = Keys::of(WRITTEN);
    assert_eq!(
        keys.checked,
        Some(Checked {
            day: day("2026-12-23"),
            mark: "3fa9c1d2e4b6".to_owned(),
            by: Checker::Task(a_task("T1034")),
        })
    );
    assert_eq!(keys.until.as_deref(), Some("T77 merged"));
    assert_eq!(keys.word.as_deref(), Some("H402"));
    assert_eq!(keys.asked, Some(a_task("T1034")));

    let quoted = Keys::of(
        "---\nname: \"a\"\ndescription: 'b'\nmetadata:\n  checked: \"2026-12-23 3fa9c1d2e4b6 approve\"\n  until: '2027-01-02'\n  word: \" T737 Q1 \"\n  asked: 'T9'\n---\nbody\n",
    );
    assert_eq!(
        quoted.checked.map(|checked| checked.by),
        Some(Checker::Approve)
    );
    assert_eq!(quoted.until.as_deref(), Some("2027-01-02"));
    assert_eq!(quoted.word.as_deref(), Some("T737 Q1"));
    assert_eq!(quoted.asked, Some(a_task("T9")));
}

#[test]
fn a_key_that_is_missing_empty_or_outside_the_front_matter_is_absent() {
    for text in [
        "---\nname: a\ndescription: b\nmetadata:\n  type: project\n---\nuntil: T1 merged\nword: H1\n",
        "---\nname: a\ndescription: b\nmetadata:\n  checked:\n  until: \"\"\n  word: ' '\n  asked: team\n---\nbody\n",
        "until: T1 merged\nword: H1\nasked: T1\n",
        "---\nname: a\nuntil: T1 merged\n",
        "",
    ] {
        assert_eq!(Keys::of(text), Keys::default(), "{text}");
    }
    for asked in ["H4", "T", "T4 T5", "nothing"] {
        let text = format!("---\nname: a\ndescription: b\nmetadata:\n  asked: {asked}\n---\n");
        assert_eq!(Keys::of(&text).asked, None, "{asked}");
    }
}

const PLAIN: &str = "---\nname: a\ndescription: b\nmetadata:\n  type: project\n---\n\nBody.\n";
const BLOCKLESS: &str = "---\nname: a\ndescription: b\n---\n\nBody.\n";

fn stamped(text: &str, on: &str, by: &str) -> String {
    let by = if by == "approve" {
        Checker::Approve
    } else {
        Checker::Task(a_task(by))
    };
    memory::stamp(text, day(on), &by).expect("a stamp")
}

fn asked(text: &str, by: &str) -> String {
    memory::ask(text, &a_task(by)).expect("an asked line")
}

#[test]
fn a_mark_is_the_hash_of_the_bytes_without_the_lines_teamd_writes() {
    assert_eq!(memory::mark(Some(PLAIN)), "061e78acd6ed");
    assert_eq!(memory::mark(Some(BLOCKLESS)), "f9bb785ecc9c");
    assert_eq!(
        memory::mark(Some("checked: x\nplain\n")),
        "d786e5fddc49",
        "a file with no front matter is hashed whole"
    );
    assert_eq!(memory::mark(None), "-");
    for text in [PLAIN, BLOCKLESS] {
        let mark = memory::mark(Some(text));
        let both = asked(&stamped(text, "2026-12-23", "T1034"), "T1034");
        assert_eq!(
            memory::mark(Some(&stamped(text, "2026-12-23", "approve"))),
            mark
        );
        assert_eq!(memory::mark(Some(&asked(text, "T1034"))), mark);
        assert_eq!(memory::mark(Some(&both)), mark);
    }
}

#[test]
fn a_mark_changes_with_any_other_byte() {
    let text = stamped(PLAIN, "2026-12-23", "T1034");
    let mark = memory::mark(Some(&text));
    for (from, to) in [
        ("Body.", "body."),
        ("name: a", "name: c"),
        ("type: project", "type: feedback"),
        ("  type: project\n", "  type: project\n  word: H1\n"),
        ("Body.\n", "Body."),
        ("Body.\n", "Body.\nchecked: 2026-12-23 3fa9c1d2e4b6 T1034\n"),
        ("Body.\n", "Body.\nmetadata:\n"),
        ("\n\nBody", "\nBody"),
    ] {
        let edited = text.replacen(from, to, 1);
        assert_ne!(edited, text);
        assert_ne!(memory::mark(Some(&edited)), mark, "{from:?} to {to:?}");
    }
}

#[test]
fn a_stamp_adds_one_checked_line_after_the_metadata_line_and_changes_nothing_else() {
    let first = stamped(PLAIN, "2026-12-23", "T1034");
    assert_eq!(
        first,
        "---\nname: a\ndescription: b\nmetadata:\n  checked: 2026-12-23 061e78acd6ed T1034\n  type: project\n---\n\nBody.\n"
    );
    assert_eq!(stamped(&first, "2026-12-23", "T1034"), first);
    assert_eq!(
        stamped(&first, "2027-01-06", "T1034"),
        first.replace("2026-12-23", "2027-01-06")
    );
    let twice = PLAIN.replace(
        "  type: project\n",
        "  type: project\n  checked: once\nchecked: twice\n",
    );
    assert_eq!(stamped(&twice, "2026-12-23", "T1034"), first);
    let body = format!("{PLAIN}checked: a line of the body\nmetadata:\n");
    assert!(
        stamped(&body, "2026-12-23", "approve")
            .ends_with("---\n\nBody.\nchecked: a line of the body\nmetadata:\n")
    );
    let dos = PLAIN.replace('\n', "\r\n");
    let line = format!(
        "metadata:\r\n  checked: 2026-12-23 {} approve\r\n",
        memory::mark(Some(&dos))
    );
    assert_eq!(
        stamped(&dos, "2026-12-23", "approve"),
        dos.replace("metadata:\r\n", &line)
    );
}

#[test]
fn a_front_matter_with_no_metadata_line_gains_it_with_the_stamp() {
    let text = stamped(BLOCKLESS, "2026-12-23", "approve");
    assert_eq!(
        text,
        "---\nname: a\ndescription: b\nmetadata:\n  checked: 2026-12-23 f9bb785ecc9c approve\n---\n\nBody.\n"
    );
    let (before, after) = (
        memory::read(BLOCKLESS).expect("a memory"),
        memory::read(&text).expect("a memory"),
    );
    assert_eq!(after.name, before.name);
    assert_eq!(after.description, before.description);
    assert_eq!(after.kind(), before.kind());
    assert_eq!(after.first, before.first);
}

#[test]
fn a_text_with_no_front_matter_takes_no_line_of_teamds() {
    for text in ["Body.\n", "", "---\nname: a\ndescription: b\n"] {
        let refused = memory::stamp(text, day("2026-12-23"), &Checker::Approve).unwrap_err();
        assert_eq!(refused.class, Class::Refused, "{text}");
        assert!(refused.to_string().contains("no front matter"), "{refused}");
        assert!(memory::ask(text, &a_task("T1034")).is_err());
    }
}

#[test]
fn the_asked_line_names_the_latest_review_and_a_stamp_leaves_it() {
    let once = asked(PLAIN, "T1034");
    assert_eq!(
        once,
        "---\nname: a\ndescription: b\nmetadata:\n  asked: T1034\n  type: project\n---\n\nBody.\n"
    );
    assert_eq!(asked(&once, "T1050"), once.replace("T1034", "T1050"));
    assert_eq!(
        stamped(&once, "2026-12-23", "T1050"),
        "---\nname: a\ndescription: b\nmetadata:\n  checked: 2026-12-23 061e78acd6ed T1050\n  asked: T1034\n  type: project\n---\n\nBody.\n"
    );
}

#[test]
fn a_replacement_loses_its_own_teamd_lines_and_takes_the_old_asked_line() {
    let written = asked(&stamped(PLAIN, "2026-12-01", "T9"), "T9");
    assert_eq!(memory::without_own_lines(&written), PLAIN);
    assert_eq!(memory::without_own_lines("checked: x\n"), "checked: x\n");

    let old = asked(&stamped(BLOCKLESS, "2026-12-23", "T1034"), "T1034");
    assert_eq!(
        memory::keep_asked(&old, PLAIN).expect("carried over"),
        asked(PLAIN, "T1034")
    );
    assert_eq!(
        memory::keep_asked(BLOCKLESS, PLAIN).expect("nothing to carry"),
        PLAIN
    );
}

const TODAY: &str = "2026-12-23";

fn judged(text: Option<&str>, end: End, asked_open: bool) -> Judged {
    due::judge(
        &Found {
            directory: "proj",
            name: "a",
            text,
            end,
            asked_open,
        },
        day(TODAY),
    )
}

fn reason(text: &str, end: End) -> String {
    match judged(Some(text), end, false).state {
        State::Due(reason) => reason.to_string(),
        State::NotDue => "not due".to_owned(),
        State::Asked => "asked".to_owned(),
    }
}

#[test]
fn a_memory_is_due_fourteen_days_after_its_check_and_not_thirteen() {
    assert_eq!(
        reason(&stamped(PLAIN, "2026-12-09", "T1034"), End::None),
        "checked 2026-12-09 by T1034"
    );
    assert_eq!(
        reason(&stamped(PLAIN, "2026-12-09", "approve"), End::NotYet),
        "checked 2026-12-09 by approve"
    );
    for on in ["2026-12-10", TODAY] {
        assert_eq!(reason(&stamped(PLAIN, on, "T1034"), End::NotYet), "not due");
    }
}

#[test]
fn a_check_that_is_no_check_leaves_the_memory_never_checked() {
    assert_eq!(reason(PLAIN, End::None), "never-checked");
    for checked in [
        "2026-13-40 061e78acd6ed T1034",
        "20261223 061e78acd6ed T1034",
        "yesterday 061e78acd6ed T1034",
        "2026-12-24 061e78acd6ed T1034",
        "2026-12-23 T1034",
        "2026-12-23 061e78acd6ed",
        "2026-12-23 061e78acd6e T1034",
        "2026-12-23 061e78acd6ed team",
        "2026-12-23 061e78acd6ed someone",
        "2026-12-23 061e78acd6ed T1034 T1035",
        "2026-12-23",
        "",
    ] {
        let text = PLAIN.replace(
            "  type: project\n",
            &format!("  type: project\n  checked: {checked}\n"),
        );
        assert_eq!(reason(&text, End::None), "never-checked", "{checked}");
    }
}

#[test]
fn a_memory_edited_since_its_check_is_due_and_one_with_only_its_date_changed_is_due_by_it() {
    let text = stamped(PLAIN, TODAY, "T1034");
    assert_eq!(reason(&text.replace("Body.", "Body!"), End::None), "edited");
    assert_eq!(
        reason(&text.replace(TODAY, "2026-11-01"), End::None),
        "checked 2026-11-01 by T1034"
    );
}

#[test]
fn an_end_or_a_file_the_script_cannot_read_makes_a_memory_due() {
    let fresh = stamped(PLAIN, TODAY, "T1034");
    assert_eq!(reason(&fresh, End::Met), "ended");
    assert_eq!(reason(&fresh, End::Unreadable), "until-unreadable");
    let gone = judged(None, End::None, false);
    assert_eq!(gone.state, State::Due(Reason::Unreadable));
    assert_eq!(gone.mark, "-");
    for text in [
        "Body.\n".to_owned(),
        fresh.replace("name: a", "name: another"),
        fresh.replace("description: b\n", ""),
        format!("{fresh}{fresh}"),
    ] {
        assert_eq!(reason(&text, End::None), "unreadable", "{text}");
    }
}

#[test]
fn a_memory_asked_of_an_open_task_is_not_due_and_of_a_closed_one_is_judged_as_any() {
    let old = asked(&stamped(PLAIN, "2026-11-01", "T1034"), "T1034");
    let never = asked(PLAIN, "T1034");
    let misnamed = never.replace("name: a", "name: another");
    for (text, end, closed) in [
        (&old, End::Met, "ended"),
        (&old, End::None, "checked 2026-11-01 by T1034"),
        (&never, End::None, "never-checked"),
        (&misnamed, End::None, "unreadable"),
    ] {
        let open = judged(Some(text), end, true);
        assert_eq!(open.state, State::Asked, "{text}");
        assert_eq!(open.asked, Some(a_task("T1034")));
        assert_eq!(reason(text, end), closed);
    }
    assert_eq!(
        judged(Some(PLAIN), End::None, true).state,
        State::Due(Reason::NeverChecked),
        "a memory that asks nothing waits on no task"
    );
}

fn found(name: &str, text: &str, end: End, asked_open: bool) -> Judged {
    due::judge(
        &Found {
            directory: "proj",
            name,
            text: Some(text),
            end,
            asked_open,
        },
        day(TODAY),
    )
}

fn named(name: &str) -> String {
    PLAIN.replace("name: a", &format!("name: {name}"))
}

fn aged(name: &str, on: &str) -> Judged {
    found(name, &stamped(&named(name), on, "T1"), End::None, false)
}

fn unchecked(count: usize) -> Vec<Judged> {
    (0..count)
        .map(|at| {
            let name = format!("n{at:03}");
            found(&name, &named(&name), End::None, false)
        })
        .collect()
}

fn rule(id: &str, days: i64) -> Rule {
    Rule {
        id: ProposalId::new(id).expect("a proposal"),
        summary: format!("the rule {id}"),
        days,
        body: BodyHash::of(id.as_bytes()),
    }
}

fn review(task: &str, opened: &str, stage: Stage) -> Review {
    Review {
        task: a_task(task),
        opened: day(opened),
        stage,
    }
}

fn project(memories: Vec<Judged>, rules: Vec<Rule>, reviews: Vec<Review>) -> Project {
    Project {
        name: "proj".to_owned(),
        own: false,
        memories,
        rules,
        reviews,
    }
}

fn call(project: &Project) -> String {
    match project.answer(day(TODAY)).call {
        Call::Due(why) => why.to_string(),
        Call::Open(task) => format!("open {task}"),
        Call::NotDue => "not due".to_owned(),
    }
}

#[test]
fn an_answer_counts_what_is_due_by_its_kind_and_what_waits_on_daniel() {
    let text = |name: &str| stamped(&named(name), TODAY, "T1");
    let memories = vec![
        found("ended", &text("ended"), End::Met, false),
        found("vague", &text("vague"), End::Unreadable, false),
        found("misnamed", &text("other"), End::None, false),
        found("never", &named("never"), End::None, false),
        found(
            "edited",
            &text("edited").replace("Body.", "Body!"),
            End::None,
            false,
        ),
        found(
            "wrong",
            &text("wrong").replace("Body.", "Body!"),
            End::None,
            false,
        ),
        aged("old", "2026-12-01"),
        aged("fresh", "2026-12-20"),
        found("theirs", &asked(&named("theirs"), "T9"), End::Met, true),
    ];
    let rules = vec![rule("six", 6), rule("seven", 7), rule("eight", 8)];
    let answer = project(memories, rules, Vec::new()).answer(day(TODAY));
    assert_eq!(
        answer.due,
        Counts {
            ended: 1,
            unreadable: 2,
            unchecked: 3,
            aged: 1,
            rules: 2,
        }
    );
    assert_eq!(answer.due.total(), 9);
    assert_eq!(answer.asked, 1);
}

#[test]
fn a_review_is_due_at_once_for_a_memory_with_an_end_met_or_unreadable() {
    let yesterday = || vec![review("T5", "2026-12-22", Stage::Closed)];
    let text = stamped(PLAIN, TODAY, "T1");
    for end in [End::Met, End::Unreadable] {
        let ended = vec![found("a", &text, end, false)];
        assert_eq!(
            call(&project(ended, Vec::new(), yesterday())),
            "a memory has ended"
        );
    }
    let misnamed = vec![found("b", &text, End::None, false)];
    assert_eq!(
        call(&project(misnamed, Vec::new(), yesterday())),
        "not due",
        "a file that cannot be read waits as any other due memory"
    );
}

#[test]
fn a_review_is_due_for_more_than_a_hundred_and_twenty_and_for_one_after_three_days() {
    let yesterday = || vec![review("T5", "2026-12-22", Stage::Closed)];
    assert_eq!(
        call(&project(unchecked(121), Vec::new(), yesterday())),
        "more than 120 are due"
    );
    assert_eq!(
        call(&project(unchecked(120), vec![rule("r", 7)], yesterday())),
        "more than 120 are due"
    );
    assert_eq!(
        call(&project(unchecked(120), vec![rule("r", 6)], yesterday())),
        "not due"
    );
    let since = |opened| {
        let reviews = vec![
            review("T5", opened, Stage::Closed),
            review("T4", "2026-11-01", Stage::Closed),
        ];
        call(&project(unchecked(1), Vec::new(), reviews))
    };
    assert_eq!(since("2026-12-20"), "1 due and no review for 3 days");
    assert_eq!(since("2026-12-21"), "not due");
    assert_eq!(
        call(&project(unchecked(2), vec![rule("r", 7)], Vec::new())),
        "3 due and no review for 3 days"
    );
    assert_eq!(
        call(&project(Vec::new(), vec![rule("r", 6)], Vec::new())),
        "not due"
    );
}

#[test]
fn no_review_is_due_while_one_is_open_unless_it_waits_on_daniel() {
    let ended = || vec![found("a", &stamped(PLAIN, TODAY, "T1"), End::Met, false)];
    let open = review("T5", "2026-11-01", Stage::Open);
    let parked = review("T6", "2026-11-02", Stage::WaitsOnDaniel);
    assert_eq!(
        call(&project(ended(), Vec::new(), vec![open.clone()])),
        "open T5"
    );
    assert_eq!(
        call(&project(ended(), Vec::new(), vec![parked.clone()])),
        "a memory has ended"
    );
    assert_eq!(
        call(&project(ended(), Vec::new(), vec![open, parked.clone()])),
        "open T5"
    );
    assert_eq!(
        call(&project(Vec::new(), Vec::new(), vec![parked])),
        "open T6"
    );
}

#[test]
fn the_days_late_are_the_oldest_checks_past_its_fourteen_days() {
    let long_ago = || vec![review("T1", "2026-01-01", Stage::Closed)];
    let late = |memories, reviews| {
        project(memories, vec![rule("r", 29)], reviews)
            .answer(day(TODAY))
            .late_days
    };
    assert_eq!(
        late(
            vec![
                aged("b", "2026-12-05"),
                aged("a", "2026-12-01"),
                aged("c", TODAY)
            ],
            long_ago()
        ),
        8
    );
    assert_eq!(late(vec![aged("a", "2026-12-09")], long_ago()), 0);
    let old = stamped(PLAIN, "2026-11-01", "T1");
    let uncounted = vec![
        found("n000", &named("n000"), End::None, false),
        found("a", &old.replace("Body.", "Body!"), End::None, false),
        found("a", &asked(&old, "T9"), End::None, false),
        found("a", &old, End::Met, false),
    ];
    assert_eq!(late(uncounted, long_ago()), 0);
}

#[test]
fn the_days_late_begin_fourteen_days_after_the_first_review_was_opened() {
    let late = |checked, first| {
        let reviews = vec![
            review("T9", TODAY, Stage::Open),
            review("T1", first, Stage::Closed),
        ];
        project(vec![aged("a", checked)], Vec::new(), reviews)
            .answer(day(TODAY))
            .late_days
    };
    assert_eq!(
        project(vec![aged("a", "2026-01-01")], Vec::new(), Vec::new())
            .answer(day(TODAY))
            .late_days,
        0
    );
    assert_eq!(late("2026-01-01", "2026-12-10"), 0);
    assert_eq!(late("2026-01-01", "2026-12-09"), 0);
    assert_eq!(late("2026-01-01", "2026-12-08"), 1);
    assert_eq!(late("2026-01-01", "2026-12-01"), 8);
    assert_eq!(late("2026-12-04", "2026-12-01"), 5);
}

fn third_line(own: bool, reviews: Vec<Review>, today: &str) -> String {
    let mut project = project(Vec::new(), Vec::new(), reviews);
    project.own = own;
    let list = project.list(day(today), due::ROWS_A_REVIEW);
    list.lines().nth(2).expect("a third line").to_owned()
}

#[test]
fn the_standing_text_is_due_for_the_first_review_and_fourteen_days_after_its_last_read() {
    let due = "# standing text due: CLAUDE.md, AGENTS.md";
    let read = "# standing text read by T1, opened 2026-12-01";
    let first = |stage| review("T1", "2026-12-01", stage);
    assert_eq!(third_line(false, Vec::new(), TODAY), due);
    assert_eq!(
        third_line(true, Vec::new(), TODAY),
        "# standing text due: CLAUDE.md, AGENTS.md, roles/, team home CLAUDE.md"
    );
    assert_eq!(
        third_line(false, vec![first(Stage::Open)], "2026-12-03"),
        due
    );
    let with = |second, stage| {
        let reviews = vec![review("T2", second, Stage::Open), first(stage)];
        third_line(false, reviews, TODAY)
    };
    assert_eq!(with("2026-12-14", Stage::Closed), read);
    assert_eq!(with("2026-12-15", Stage::Closed), due);
    assert_eq!(with("2026-12-15", Stage::WaitsOnDaniel), due);
    let closed = |today| third_line(false, vec![first(Stage::Closed)], today);
    assert_eq!(closed("2026-12-14"), read);
    assert_eq!(closed("2026-12-15"), due);
}

#[test]
fn a_standing_read_is_counted_from_the_last_one_and_not_from_the_last_review() {
    let reviews = |stage| {
        vec![
            review("T1", "2026-11-01", Stage::Closed),
            review("T2", "2026-11-10", Stage::Closed),
            review("T3", "2026-11-15", Stage::Closed),
            review("T4", "2026-11-28", stage),
        ]
    };
    let read = "# standing text read by T3, opened 2026-11-15";
    let due = "# standing text due: CLAUDE.md, AGENTS.md";
    assert_eq!(third_line(false, reviews(Stage::Open), TODAY), read);
    assert_eq!(
        third_line(false, reviews(Stage::Closed), "2026-11-28"),
        read
    );
    assert_eq!(third_line(false, reviews(Stage::Closed), "2026-11-29"), due);
    let project = project(Vec::new(), Vec::new(), reviews(Stage::Closed));
    assert_eq!(
        project.last_standing_read().map(|review| &review.task),
        Some(&a_task("T3"))
    );
}

#[test]
fn the_lists_second_line_names_the_latest_closed_review() {
    let second = |reviews| {
        project(Vec::new(), Vec::new(), reviews)
            .list(day(TODAY), 120)
            .lines()
            .nth(1)
            .map(str::to_owned)
    };
    let closed = [
        review("T3", "2026-12-04", Stage::Closed),
        review("T2", "2026-12-01", Stage::Closed),
    ];
    let mut reviews = closed.to_vec();
    reviews.push(review("T5", "2026-12-20", Stage::Open));
    assert_eq!(second(reviews).as_deref(), Some("# previous review T3"));
    for stage in [Stage::Open, Stage::WaitsOnDaniel] {
        assert_eq!(
            second(vec![review("T5", "2026-12-20", stage)]).as_deref(),
            Some("# previous review none")
        );
    }
    assert_eq!(
        second(Vec::new()).as_deref(),
        Some("# previous review none")
    );
}

fn elsewhere(directory: &str, mut memory: Judged) -> Judged {
    directory.clone_into(&mut memory.directory);
    memory
}

fn full() -> Project {
    let text = |name: &str| stamped(&named(name), TODAY, "T1");
    let gone = due::judge(
        &Found {
            directory: "proj",
            name: "gone",
            text: None,
            end: End::None,
            asked_open: false,
        },
        day(TODAY),
    );
    let answered = asked(&stamped(&named("answered"), "2026-12-02", "T1"), "T1");
    let memories = vec![
        aged("older", "2026-12-01"),
        found("answered", &answered, End::None, false),
        aged("apple", "2026-12-02"),
        elsewhere("coordinator", aged("zebra", "2026-12-02")),
        aged("fresh", TODAY),
        found("waiting", &asked(&named("waiting"), "T9"), End::Met, true),
        found("zed", &named("zed"), End::None, false),
        found(
            "edited",
            &text("edited").replace("Body.", "Body!"),
            End::None,
            false,
        ),
        elsewhere("coordinator", found("yes", &named("yes"), End::None, false)),
        found("over", &text("over"), End::Met, false),
        found("vague", &text("vague"), End::Unreadable, false),
        gone,
    ];
    project(
        memories,
        vec![rule("six", 6), rule("nine", 9), rule("seven", 7)],
        vec![review("T1", "2026-12-20", Stage::Closed)],
    )
}

fn hashed(name: &str) -> String {
    memory::mark(Some(&named(name)))
}

#[test]
fn the_list_is_in_the_specs_order_with_its_rows_whole() {
    let list = full().list(day(TODAY), 120);
    let body = |id: &str| format!("proposals/{}.md", BodyHash::of(id.as_bytes()));
    let edited = memory::mark(Some(&named("edited").replace("Body.", "Body!")));
    let expected = [
        "# project proj".to_owned(),
        "# previous review T1".to_owned(),
        "# standing text read by T1, opened 2026-12-20".to_owned(),
        "memory\tproj\tgone\t-\tunreadable".to_owned(),
        format!("memory\tproj\tover\t{}\tended", hashed("over")),
        format!("memory\tproj\tvague\t{}\tuntil-unreadable", hashed("vague")),
        format!("rule\tnine\t9d\t{}\tthe rule nine", body("nine")),
        format!("rule\tseven\t7d\t{}\tthe rule seven", body("seven")),
        format!("rule\tsix\t6d\t{}\tthe rule six", body("six")),
        format!("memory\tcoordinator\tyes\t{}\tnever-checked", hashed("yes")),
        format!("memory\tproj\tedited\t{edited}\tedited"),
        format!("memory\tproj\tzed\t{}\tnever-checked", hashed("zed")),
        format!(
            "memory\tproj\tolder\t{}\tchecked 2026-12-01 by T1",
            hashed("older")
        ),
        format!(
            "memory\tcoordinator\tzebra\t{}\tchecked 2026-12-02 by T1",
            hashed("zebra")
        ),
        format!(
            "memory\tproj\tanswered\t{}\tchecked 2026-12-02 by T1; asked in T1",
            hashed("answered")
        ),
        format!(
            "memory\tproj\tapple\t{}\tchecked 2026-12-02 by T1",
            hashed("apple")
        ),
    ];
    assert_eq!(list.lines().collect::<Vec<&str>>(), expected);
    assert!(list.ends_with('\n'));
}

#[test]
fn a_limit_cuts_the_list_between_rows_and_changes_no_count() {
    let project = full();
    let whole = project.list(day(TODAY), 120);
    for limit in [0, 1, 4, 13, 14] {
        let cut = project.list(day(TODAY), limit);
        assert!(whole.starts_with(&cut));
        assert!(cut.ends_with('\n'));
        assert_eq!(cut.lines().count(), 3 + limit.min(13));
    }
    assert!(!project.list(day(TODAY), 9).contains("\tolder\t"));
    let mut late = project;
    late.reviews = vec![review("T1", "2026-11-01", Stage::Closed)];
    assert_eq!(late.answer(day(TODAY)).late_days, 8);
}

#[test]
fn a_rule_row_stays_one_row_whatever_its_summary_holds() {
    let mut odd = rule("odd", 7);
    odd.summary = "one\ttwo\nthree".to_owned();
    let list = project(Vec::new(), vec![odd], Vec::new()).list(day(TODAY), 120);
    assert_eq!(list.lines().count(), 4);
    assert!(list.ends_with(".md\tone two three\n"));
}

struct Revision {
    texts: Vec<(String, Option<String>)>,
    replacements: std::collections::BTreeMap<String, String>,
    findings: std::collections::BTreeMap<String, String>,
    candidates: std::collections::BTreeMap<String, Candidate>,
    answered: bool,
    dry_run: bool,
}

fn revision(texts: &[(&str, &str)]) -> Revision {
    Revision {
        texts: texts
            .iter()
            .map(|(file, text)| ((*file).to_owned(), Some((*text).to_owned())))
            .collect(),
        replacements: std::collections::BTreeMap::new(),
        findings: std::collections::BTreeMap::new(),
        candidates: std::collections::BTreeMap::new(),
        answered: false,
        dry_run: false,
    }
}

impl Revision {
    fn with(mut self, name: &str, text: &str) -> Self {
        self.replacements
            .insert(format!("proj/{name}"), text.to_owned());
        self
    }

    fn proposal(mut self, id: &str, candidate: Candidate) -> Self {
        self.candidates.insert(id.to_owned(), candidate);
        self
    }

    fn rule(self, id: &str, name: &str) -> Self {
        self.proposal(id, rule_named(name))
    }

    fn unread(mut self, file: &str) -> Self {
        self.texts.push((file.to_owned(), None));
        self
    }

    fn answered(mut self) -> Self {
        self.answered = true;
        self
    }

    fn dry(mut self) -> Self {
        self.dry_run = true;
        self
    }

    fn plan(&self, changes: &str) -> Result<Plan, Vec<String>> {
        let ends = |text: &str| match text {
            "2026-12-01" => End::Met,
            "2027-12-01" => End::NotYet,
            _ => End::Unreadable,
        };
        Changes::parse(changes).plan(&Against {
            task: &a_task("T7"),
            project: "proj",
            directories: &[
                Directory::new("proj", self.texts.clone()),
                Directory::new("proj-extra", Vec::new()),
            ],
            replacements: &self.replacements,
            findings: &self.findings,
            candidates: &self.candidates,
            until: &ends,
            answered: self.answered,
            dry_run: self.dry_run,
        })
    }

    fn planned(&self, changes: &str) -> Plan {
        self.plan(changes).expect("a plan")
    }

    fn refusals(&self, changes: &str) -> Vec<String> {
        self.plan(changes).expect_err("refused")
    }

    fn refusal(&self, changes: &str) -> String {
        let mut problems = self.refusals(changes);
        assert_eq!(problems.len(), 1, "{problems:#?}");
        problems.remove(0)
    }
}

fn change(verb: &str, name: &str, text: &str) -> String {
    let mark = memory::mark(Some(text));
    match verb {
        "keep" => format!("keep\tproj\t{name}\t{mark}\n"),
        verb => format!("{verb}\tproj\t{name}\t{mark}\tthe reason\n"),
    }
}

fn rule_named(name: &str) -> Candidate {
    Candidate {
        kind: ProposalKind::Rule,
        ticketed: false,
        state: ProposalState::Proposed,
        project: "proj".to_owned(),
        name: Some(name.to_owned()),
        unfiled: false,
        barred: None,
    }
}

fn rule_step(line: usize, verb: RuleVerb, proposal: &str, argument: &str) -> Step {
    Step::Rule(RuleRow {
        line,
        verb,
        proposal: a_proposal(proposal),
        argument: argument.to_owned(),
    })
}

fn step(name: &str, held: Option<&str>, act: Act) -> Step {
    Step::Memory {
        directory: "proj".to_owned(),
        memory: name.to_owned(),
        mark: memory::mark(held),
        act,
    }
}

#[test]
fn a_changes_file_is_planned_as_replaces_then_keeps_and_asks_then_retires() {
    let texts = ["gone", "kept", "asked", "old"].map(|name| described(name, "the fact"));
    let [gone, kept, open, old] = &texts;
    let index = "- [g](gone.md)\n- [k](kept.md)\n- [a](asked.md)\n- [o](old.md)\n";
    let new = described("old", "the fact, corrected");
    let changes = [
        "# a review\n\n".to_owned(),
        change("retire", "gone", gone),
        change("keep", "kept", kept),
        change("ask", "asked", open),
        change("replace", "old", old),
    ]
    .concat();
    let revision = revision(&[
        ("MEMORY.md", index),
        ("gone.md", gone),
        ("kept.md", kept),
        ("asked.md", open),
        ("old.md", old),
    ])
    .with("old", &new);
    let plan = revision.planned(&changes);
    assert_eq!(
        plan.steps,
        [
            step("old", Some(old), Act::Replace(new.clone())),
            step("kept", Some(kept), Act::Stamp),
            step("asked", Some(open), Act::Ask),
            step("gone", Some(gone), Act::Retire),
        ]
    );
    let lines = [
        "replaced proj/old",
        "asked proj/asked",
        "retired proj/gone: the reason",
        "proj: 1 kept, 1 replaced, 1 retired, 1 asked",
    ];
    assert_eq!(plan.lines, lines);
    assert!(plan.warnings.is_empty(), "{:?}", plan.warnings);

    let dry = revision.dry().planned(&changes);
    assert_eq!(dry.lines[0], "dry run: nothing written");
    assert_eq!(dry.lines[1..], lines);
    assert!(dry.steps.is_empty(), "{:?}", dry.steps);
}

#[test]
fn each_malformed_row_of_a_changes_file_is_refused_with_its_line_and_all_together() {
    let one = described("one", "the first");
    let mark = memory::mark(Some(&one));
    let rows = [
        "keep\tproj\tone".to_owned(),
        format!("retire\tproj\tone\t{mark}"),
        "delete\tproj-t7-memory-x\tindex".to_owned(),
        format!("keep\tproj\t \t{mark}"),
        format!("keep\tother\tone\t{mark}"),
        format!("retire\tproj\tMemory\t{mark}\tr"),
        format!("retire\tproj\tTopic-x\t{mark}\tr"),
        format!("retire\tproj\t../one\t{mark}\tr"),
        format!("keep\tproj\tone\t{mark}\r"),
        format!("retire\tproj\tone\t{mark}\tr"),
        format!("keep\tproj\tghost\t{mark}"),
        format!("ask\tproj\tspook\t{mark}\tq"),
        format!("replace\tproj\tspectre\t{mark}\tr"),
    ];
    let problems = revision(&[("one.md", &one)])
        .with("spectre", &described("spectre", "d"))
        .refusals(&rows.join("\n"));
    assert_eq!(
        problems,
        [
            "line 1: a keep row has 4 fields (keep, directory, memory, mark), not 3",
            "line 2: a retire row has 5 fields (retire, directory, memory, mark, reason), not 4",
            "line 3: \"delete\" is no verb of a changes file: keep, replace, retire, ask, file, ticket or drop",
            "line 4: field 3 is empty",
            "line 5: \"other\" is not one of proj's memory directories: proj, proj-extra",
            "line 6: Memory is the directory's index, not a memory",
            "line 7: Topic-x starts with topic-, which names a topic note, not a memory",
            "line 8: \"../one\" is no memory name: letters, digits, dots, dashes and underscores",
            "line 10: proj/one has two rows, the first at line 9",
            "line 11: proj/ghost is not there",
            "line 12: proj/spook is not there",
            "line 13: proj/spectre is not there",
        ]
    );
}

#[test]
fn a_row_lands_only_on_the_text_its_mark_was_taken_of() {
    let text = described("one", "the first");
    let edited = text.replace("body", "corrected body");
    let on = |now: &str| revision(&[("one.md", now)]).with("one", &described("one", "new"));
    for verb in ["keep", "ask", "replace", "retire"] {
        let row = change(verb, "one", &text);
        on(&stamped(&text, "2026-12-01", "T3")).planned(&row);
        assert_eq!(
            on(&edited).refusal(&row),
            "line 1: proj/one changed since it was read"
        );
    }
}

#[test]
fn a_replacement_must_be_there_be_the_rows_memory_and_carry_a_readable_end() {
    let old = described("one", "the first");
    let row = change("replace", "one", &old);
    let home = || revision(&[("one.md", &old)]);
    assert_eq!(
        home().refusal(&row),
        "line 1: its replacement proj/one.md is missing"
    );
    assert_eq!(
        home().with("one", "no memory\n").refusal(&row),
        "line 1: its replacement is not one memory: the text before the first memory is no memory: no memory"
    );
    assert_eq!(
        home().with("one", &described("two", "d")).refusal(&row),
        "line 1: its replacement names two, not one"
    );
    let until = |end: &str| format!("---\nname: one\ndescription: d\nuntil: {end}\n---\nB.\n");
    assert_eq!(
        home().with("one", &until("next spring")).refusal(&row),
        "line 1: its replacement's until is no condition: next spring"
    );
    home().with("one", &until("2026-12-01")).planned(&row);
    let mut found = home().with("one", &described("one", "a secret"));
    found
        .findings
        .insert("proj/one".to_owned(), "refused at secrets:x".to_owned());
    assert_eq!(
        found.refusal(&row),
        "line 1: the content scan refuses proj/one: refused at secrets:x"
    );
    assert_eq!(
        found.dry().refusal(&row),
        "line 1: the content scan refuses proj/one: refused at secrets:x"
    );
}

#[test]
fn a_keep_of_a_memory_whose_end_is_met_or_unreadable_is_refused_and_an_ask_is_not() {
    let ending = |until: &str| {
        format!("---\nname: one\ndescription: d\nmetadata:\n  until: {until}\n---\nB.\n")
    };
    for (until, why) in [
        (
            "2026-12-01",
            "line 1: proj/one's until is met (2026-12-01): replace it with another until, retire it or ask",
        ),
        (
            "someday",
            "line 1: proj/one's until is no condition (someday): replace it with another until, retire it or ask",
        ),
    ] {
        let text = ending(until);
        let home = revision(&[("one.md", &text)]);
        assert_eq!(home.refusal(&change("keep", "one", &text)), why);
        assert_eq!(
            home.planned(&change("ask", "one", &text)).steps,
            [step("one", Some(&text), Act::Ask)]
        );
    }
    let text = ending("2027-12-01");
    revision(&[("one.md", &text)]).planned(&change("keep", "one", &text));
}

const NO_ANSWER: &str =
    "line 1: proj/one is Daniel's (word or asked): T7 holds no answer of theirs to the ask memory";

fn carrying(lines: &str) -> String {
    format!(
        "---\nname: one\ndescription: the fact\nmetadata:\n{lines}  type: project\n---\n\nThe body.\n"
    )
}

#[test]
fn a_memory_of_daniels_takes_a_replace_or_a_retire_only_with_their_answer() {
    let new = carrying("").replace("body", "new body");
    for held in ["  word: \"always\"\n", "  asked: T3\n", "  asked: old\n"] {
        let old = carrying(held);
        for (verb, done) in [
            ("replace", "replaced proj/one"),
            ("retire", "retired proj/one: the reason"),
        ] {
            let row = change(verb, "one", &old);
            let home = || revision(&[("one.md", &old)]).with("one", &new);
            assert_eq!(home().refusal(&row), NO_ANSWER, "{verb} {held}");
            assert_eq!(home().answered().planned(&row).lines[0], done);
            let dry = home().dry().planned(&row);
            assert_eq!(
                dry.lines[..3],
                [
                    "dry run: nothing written",
                    done,
                    "waits for Daniel's answer: proj/one"
                ]
            );
            assert_eq!(
                home().answered().dry().planned(&row).lines[1..],
                home().answered().planned(&row).lines
            );
        }
        revision(&[("one.md", &old)]).planned(&change("keep", "one", &old));
        revision(&[("one.md", &old)]).planned(&change("ask", "one", &old));
    }
}

#[test]
fn a_retire_of_daniels_word_whose_end_is_met_needs_no_answer_and_a_replace_does() {
    let old = carrying("  word: \"until then\"\n  until: 2026-12-01\n");
    let home = revision(&[("one.md", &old)]).with("one", &carrying(""));
    assert_eq!(
        home.planned(&change("retire", "one", &old)).steps,
        [step("one", Some(&old), Act::Retire)]
    );
    assert_eq!(home.refusal(&change("replace", "one", &old)), NO_ANSWER);
    let not_yet = carrying("  word: \"until then\"\n  until: 2027-12-01\n");
    assert_eq!(
        revision(&[("one.md", &not_yet)]).refusal(&change("retire", "one", &not_yet)),
        NO_ANSWER
    );
}

#[test]
fn a_label_adds_a_word_or_an_until_and_changes_no_other_line() {
    let bare = "---\nname: one\ndescription: the fact\n---\n\nThe body.\n";
    let labelled =
        "---\nname: one\ndescription: the fact\nmetadata:\n  word: \"w\"\n---\n\nThe body.\n";
    let word = "  word: \"w\"\n";
    let both = "  word: \"w\"\n  until: 2027-12-01\n";
    let marked = asked(&stamped(&carrying(""), "2026-12-01", "T3"), "T3");
    for (old, new) in [
        (carrying(""), carrying(word)),
        (carrying(""), carrying(both)),
        (carrying(word), carrying(both)),
        (marked, carrying(word)),
        (bare.to_owned(), labelled.to_owned()),
    ] {
        let plan = revision(&[("one.md", &old)])
            .with("one", &new)
            .planned(&change("replace", "one", &old));
        assert_eq!(plan.steps, [step("one", Some(&old), Act::Replace(new))]);
    }
}

#[test]
fn a_replace_that_labels_and_changes_more_needs_daniels_answer() {
    let word = "  word: \"w\"\n";
    let ending = "  word: \"w\"\n  until: 2027-12-01\n";
    let adds = "line 1: it adds word to proj/one and is no label, which changes no other line: T7 holds no answer of Daniel's to the ask memory";
    for (old, new, why) in [
        (
            carrying(""),
            carrying(word).replace("the fact", "a fact"),
            adds,
        ),
        (carrying(""), carrying(word).replace("body", "text"), adds),
        (carrying(""), carrying(&word.repeat(2)), adds),
        (carrying(word), carrying("  word: \"x\"\n"), NO_ANSWER),
        (
            carrying(ending),
            carrying("  word: \"w\"\n  until: 2027-12-01 \n"),
            NO_ANSWER,
        ),
        (carrying(ending), carrying(word), NO_ANSWER),
    ] {
        let home = || revision(&[("one.md", &old)]).with("one", &new);
        let row = change("replace", "one", &old);
        assert_eq!(home().refusal(&row), why, "{new}");
        home().answered().planned(&row);
        assert_eq!(
            home().dry().planned(&row).lines[2],
            "waits for Daniel's answer: proj/one"
        );
    }
    let plain = carrying("  until: 2027-12-01\n").replace("body", "text");
    revision(&[("one.md", &carrying(""))])
        .with("one", &plain)
        .planned(&change("replace", "one", &carrying("")));
}

#[test]
fn a_file_that_is_no_readable_memory_is_no_ones_and_takes_a_replace_or_a_retire() {
    let new = carrying("  word: \"w\"\n");
    let broken = "---\nname: one\nword: \"w\"\n---\nB.\n";
    let misnamed = carrying("  word: \"w\"\n").replace("name: one", "name: two");
    let named = "unguarded: proj/one was no readable memory";
    for text in [Some(broken), Some(misnamed.as_str()), None] {
        let home = || {
            text.map_or_else(
                || revision(&[]).unread("one.md"),
                |text| revision(&[("one.md", text)]),
            )
            .with("one", &new)
        };
        let row = |verb: &str| {
            let rest = if verb == "keep" { "" } else { "\tthe reason" };
            format!("{verb}\tproj\tone\t{}{rest}\n", memory::mark(text))
        };
        assert_eq!(
            home().planned(&row("replace")).lines[..2],
            ["replaced proj/one", named]
        );
        assert_eq!(
            home().planned(&row("retire")).lines[..2],
            ["retired proj/one: the reason", named]
        );
        assert_eq!(home().dry().planned(&row("retire")).lines[2], named);
        for verb in ["keep", "ask"] {
            let why = home().refusal(&row(verb));
            assert!(
                why.starts_with("line 1: proj/one ")
                    && why.ends_with(", so it takes only a replace or a retire"),
                "{why}"
            );
        }
        let other = change("retire", "one", "another text");
        assert_eq!(
            home().refusal(&other),
            "line 1: proj/one changed since it was read"
        );
    }
}

#[test]
fn a_rerun_finds_its_rows_already_done_and_names_no_file_unguarded_again() {
    let new = carrying("  word: \"w\"\n  until: 2026-12-01\n").replace("body", "new body");
    let written = asked(&stamped(&new, "2026-12-23", "T7"), "T3");
    let rows = "replace\tproj\tone\t-\tr\nretire\tproj\ttwo\t-\tr\n";
    let mut home =
        revision(&[("MEMORY.md", "- [f](one.md)\n"), ("one.md", &written)]).with("one", &new);
    home.findings
        .insert("proj/one".to_owned(), "a finding".to_owned());
    let plan = home.planned(rows);
    assert_eq!(
        plan.lines,
        [
            "replaced proj/one: already replaced",
            "retired proj/two: already gone",
            "proj: 0 kept, 1 replaced, 1 retired, 0 asked",
        ]
    );
    assert_eq!(
        plan.steps,
        [
            step("one", Some(&written), Act::Replace(written.clone())),
            step("two", None, Act::Unlist)
        ]
    );
}

#[test]
fn a_replaced_memory_no_listing_line_reaches_is_named_in_a_warning() {
    let texts = [described("one", "d"), described("two", "d")];
    let rows = [
        change("replace", "one", &texts[0]),
        change("replace", "two", &texts[1]),
    ]
    .concat();
    let note = "---\nname: topic-x\ndescription: x\n---\n\n- [d](two.md)\n";
    let plan = revision(&[
        ("one.md", &texts[0]),
        ("two.md", &texts[1]),
        ("topic-x.md", note),
    ])
    .with("one", &described("one", "e"))
    .with("two", &described("two", "e"))
    .planned(&rows);
    assert_eq!(
        plan.warnings,
        [
            "no line of MEMORY.md or a topic note links proj/one, so its new description is in no listing"
        ]
    );
}

#[test]
fn rule_rows_are_planned_between_the_keeps_and_the_retires() {
    let texts = ["gone", "kept"].map(|name| described(name, "the fact"));
    let [gone, kept] = &texts;
    let changes = [
        change("retire", "gone", gone),
        "drop\tr-3\twe dropped it\n".to_owned(),
        "file\tr-1\tci\n".to_owned(),
        "ticket\tr-2\tcheck it in the gate\n".to_owned(),
        change("keep", "kept", kept),
    ]
    .concat();
    let revision = revision(&[("gone.md", gone), ("kept.md", kept)])
        .rule("r-1", "one")
        .rule("r-2", "two")
        .rule("r-3", "three");
    let plan = revision.planned(&changes);
    assert_eq!(
        plan.steps,
        [
            step("kept", Some(kept), Act::Stamp),
            rule_step(2, RuleVerb::Drop, "r-3", "we dropped it"),
            rule_step(3, RuleVerb::File, "r-1", "ci"),
            rule_step(4, RuleVerb::Ticket, "r-2", "check it in the gate"),
            step("gone", Some(gone), Act::Retire),
        ]
    );
    let lines = [
        "dropped r-3",
        "filed r-1 as memory/proj/one.md",
        "ticketed r-2",
        "retired proj/gone: the reason",
        "proj: 1 kept, 0 replaced, 1 retired, 0 asked",
        "rules: 1 filed, 1 ticketed, 1 dropped",
    ];
    assert_eq!(plan.lines, lines);

    let dry = revision.dry().planned(&changes);
    assert_eq!(dry.lines[0], "dry run: nothing written");
    assert_eq!(dry.lines[1..], lines);
    assert!(dry.steps.is_empty(), "{:?}", dry.steps);
}

#[test]
fn each_malformed_rule_row_is_refused_with_its_line_and_all_together() {
    let rows = [
        "file\tr-1",
        "ticket\tr-1\t ",
        "drop\tproj/one\tr",
        "drop\tr-1\ta\rb",
        "file\tr-2\tindex",
        "drop\tr-2\tr",
        "file\tr-9\tindex",
    ];
    assert_eq!(
        revision(&[]).rule("r-2", "two").refusals(&rows.join("\n")),
        [
            "line 1: a file row has 3 fields (file, proposal, topic or index), not 2",
            "line 2: field 3 is empty",
            "line 3: \"proj/one\" is no proposal id",
            "line 4: field 3 is one line of text",
            "line 6: r-2 has two rows, the first at line 5",
            "line 7: r-9 was never proposed",
        ]
    );
}

#[test]
fn a_rule_row_takes_only_a_proposed_rule_of_the_tasks_project() {
    let fact = Candidate {
        kind: ProposalKind::Fact,
        ..rule_named("one")
    };
    let other = Candidate {
        project: "other".to_owned(),
        ..rule_named("one")
    };
    for (verb, argument) in [("file", "index"), ("ticket", "s"), ("drop", "r")] {
        let row = format!("{verb}\tr-1\t{argument}");
        let refusal = |candidate: &Candidate| {
            revision(&[])
                .proposal("r-1", candidate.clone())
                .refusal(&row)
        };
        assert_eq!(
            refusal(&fact),
            "line 1: r-1 is a fact proposal, not a rule",
            "{verb}"
        );
        assert_eq!(
            refusal(&other),
            "line 1: r-1 is a rule of other, not of proj",
            "{verb}"
        );
    }
}

#[test]
fn a_rule_already_as_its_row_asks_is_skipped_and_one_decided_otherwise_refuses_the_file() {
    let decided = |state, ticketed| Candidate {
        kind: if ticketed {
            ProposalKind::Work
        } else {
            ProposalKind::Rule
        },
        ticketed,
        state,
        ..rule_named("one")
    };
    let filed = decided(ProposalState::Approved, false);
    let ticketed = decided(ProposalState::Proposed, true);
    let building = decided(ProposalState::Opened, true);
    let dropped = decided(ProposalState::Dropped, false);
    let ticket_dropped = decided(ProposalState::Dropped, true);
    let expired = decided(ProposalState::Expired, false);
    let held = described("one", "the rule");
    let run = |row: &str, candidate: &Candidate| {
        revision(&[("one.md", &held)])
            .proposal("r-1", candidate.clone())
            .plan(row)
    };
    let (file, ticket, drop) = ("file\tr-1\tindex", "ticket\tr-1\ts", "drop\tr-1\tr");
    for (row, candidate, line, count) in [
        (
            file,
            &filed,
            "filed r-1 as memory/proj/one.md: already done",
            "rules: 1 filed, 0 ticketed, 0 dropped",
        ),
        (
            ticket,
            &ticketed,
            "ticketed r-1: already done",
            "rules: 0 filed, 1 ticketed, 0 dropped",
        ),
        (
            ticket,
            &building,
            "ticketed r-1: already done",
            "rules: 0 filed, 1 ticketed, 0 dropped",
        ),
        (
            drop,
            &dropped,
            "dropped r-1: already done",
            "rules: 0 filed, 0 ticketed, 1 dropped",
        ),
    ] {
        let plan = run(row, candidate).expect("a plan");
        assert_eq!(plan.lines, [line, count], "{row}");
        assert!(plan.steps.is_empty(), "{row}: {:?}", plan.steps);
    }
    for (row, candidate, why) in [
        (
            file,
            &ticketed,
            "a proposed work proposal: only a proposed rule is filed",
        ),
        (
            file,
            &dropped,
            "a dropped rule proposal: only a proposed rule is filed",
        ),
        (
            ticket,
            &filed,
            "an approved rule proposal: only a proposed rule is made work",
        ),
        (
            ticket,
            &ticket_dropped,
            "a dropped work proposal: only a proposed rule is made work",
        ),
        (
            drop,
            &filed,
            "an approved rule proposal: only a proposed rule is dropped",
        ),
        (
            drop,
            &building,
            "an opened work proposal: only a proposed rule is dropped",
        ),
        (
            drop,
            &expired,
            "an expired rule proposal: only a proposed rule is dropped",
        ),
    ] {
        assert_eq!(
            run(row, candidate).expect_err("refused"),
            [format!("line 1: r-1 is {why}")]
        );
    }
}

#[test]
fn a_file_row_is_refused_for_a_name_the_directory_holds_and_for_one_two_rows_share() {
    let held = described("one", "the old fact");
    let taken = "line 1: memory/proj/one.md is there already: replace that memory with the right text and drop the rule";
    let row = "file\tr-1\tindex\n";
    let with_held = revision(&[("one.md", &held)]).rule("r-1", "one");
    assert_eq!(with_held.refusal(row), taken);
    assert_eq!(
        with_held.refusal(&format!("{row}{}", change("retire", "one", &held))),
        taken
    );
    assert_eq!(
        revision(&[])
            .unread("one.md")
            .rule("r-1", "one")
            .refusal(row),
        taken
    );

    let twins = revision(&[])
        .rule("r-1", "one")
        .rule("r-2", "one")
        .rule("r-3", "one");
    assert_eq!(
        twins.refusals("file\tr-1\tindex\n\nfile\tr-2\tci\n"),
        [
            "line 1: r-1 and the rule at line 3 are both named one",
            "line 3: r-2 and the rule at line 1 are both named one",
        ]
    );
    let plan = twins.planned("file\tr-1\tindex\ndrop\tr-3\tr\n");
    assert_eq!(plan.steps.len(), 2);
}

#[test]
fn a_file_row_is_refused_for_what_bars_its_filing_and_for_what_the_scan_found() {
    let mut barred = revision(&[]).proposal(
        "r-1",
        Candidate {
            barred: Some("memory/proj/topic-x.md is no topic note".to_owned()),
            ..rule_named("one")
        },
    );
    assert_eq!(
        barred.refusal("file\tr-1\tx\n"),
        "line 1: memory/proj/topic-x.md is no topic note"
    );
    barred
        .candidates
        .insert("r-1".to_owned(), rule_named("one"));
    barred
        .findings
        .insert("r-1".to_owned(), "a secret".to_owned());
    assert_eq!(
        barred.refusal("file\tr-1\tx\n"),
        "line 1: the content scan refuses r-1: a secret"
    );
}

#[test]
fn an_approved_rule_left_unfiled_is_filed_by_a_rerun_and_takes_no_other_row() {
    let left = |barred: Option<&str>| Candidate {
        state: ProposalState::Approved,
        unfiled: true,
        barred: barred.map(str::to_owned),
        ..rule_named("one")
    };
    let row = "file\tr-1\tci\n";
    let home = revision(&[]).proposal("r-1", left(None));
    let plan = home.planned(row);
    assert_eq!(plan.steps, [rule_step(1, RuleVerb::File, "r-1", "ci")]);
    assert_eq!(plan.lines[0], "filed r-1 as memory/proj/one.md");
    for (row, becomes) in [
        ("ticket\tr-1\ts\n", "made work"),
        ("drop\tr-1\tr\n", "dropped"),
    ] {
        assert_eq!(
            home.refusal(row),
            format!("line 1: r-1 is an approved rule proposal: only a proposed rule is {becomes}")
        );
    }
    let taken = "memory/proj/one.md is taken";
    assert_eq!(
        revision(&[])
            .proposal("r-1", left(Some(taken)))
            .refusal(row),
        format!("line 1: {taken}")
    );
}
