#![cfg(test)]

use team_model::error::Class;
use team_model::event::ProposalKind;
use team_model::ids::TaskId;
use team_model::memory::{self, Directory, Map, Memory, Place};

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
