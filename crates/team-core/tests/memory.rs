#![cfg(test)]

use team_core::memory;
use team_core::memory::Place;
use team_model::error::Class;
use team_platform::fake::Operation;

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

struct Home {
    _root: tempfile::TempDir,
    platform: team_platform::fake::FakePlatform,
    home: std::path::PathBuf,
}

impl Home {
    fn new() -> Home {
        let root = tempfile::TempDir::new().expect("a temporary directory");
        let platform =
            team_platform::fake::FakePlatform::new(root.path()).expect("the fake platform");
        let home = root.path().join("records");
        std::fs::create_dir(&home).expect("the team home");
        Home {
            _root: root,
            platform,
            home,
        }
    }

    fn filing(&self) -> memory::Filing<'_> {
        memory::Filing {
            platform: &self.platform,
            home: &self.home,
        }
    }

    fn text(&self, path: &str) -> Option<String> {
        std::fs::read_to_string(self.home.join(path)).ok()
    }

    fn writes(&self) -> Vec<std::path::PathBuf> {
        self.platform
            .operations()
            .into_iter()
            .filter_map(|operation| {
                if let Operation::ReplaceAtomically { path, .. } = operation {
                    Some(path)
                } else {
                    None
                }
            })
            .collect()
    }
}

fn ci() -> Place {
    Place::Topic {
        topic: "ci".to_owned(),
    }
}

fn staged_proposals(filing: &memory::Filing<'_>) -> Vec<team_model::ids::ProposalId> {
    filing
        .staged_proposals()
        .expect("staged")
        .into_iter()
        .collect()
}

fn id(text: &str) -> team_model::ids::ProposalId {
    team_model::ids::ProposalId::new(text).expect("an id")
}

#[test]
fn a_staged_memory_is_finished_into_its_file_and_one_index_line_then_unstaged() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    filing
        .stage(&proposal, &first, &Place::Index {})
        .expect("staged");
    assert_eq!(staged_proposals(&filing), std::slice::from_ref(&proposal));
    std::fs::create_dir_all(home.home.join("memory/proj")).expect("the directory");
    std::fs::write(
        home.home.join("memory/proj/MEMORY.md"),
        "- [other](other.md) - x",
    )
    .expect("an index");

    let filed = filing.finish(&proposal, "proj").expect("finished");
    assert_eq!(
        filed,
        Some(std::path::PathBuf::from(
            "memory/proj/drain-at-the-claim.md"
        ))
    );
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some(first.text.as_str())
    );
    let index = format!("- [other](other.md) - x\n{}\n", memory::index_line(&first));
    assert_eq!(home.text("memory/proj/MEMORY.md"), Some(index.clone()));
    assert_eq!(staged_proposals(&filing), Vec::new());

    assert_eq!(
        filing.finish(&proposal, "proj").expect("nothing staged"),
        None
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), Some(index));
}

#[test]
fn a_crash_after_the_file_and_before_the_unstage_finishes_once_more_with_one_line() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    filing
        .stage(&proposal, &first, &Place::Index {})
        .expect("staged");
    filing.finish(&proposal, "proj").expect("finished");
    filing
        .stage(&proposal, &first, &Place::Index {})
        .expect("staged again, as a crash before the unstage leaves it");
    filing.finish(&proposal, "proj").expect("finished again");
    let index = home.text("memory/proj/MEMORY.md").expect("the index");
    assert_eq!(index.lines().count(), 1, "{index}");
}

#[test]
fn a_name_the_project_holds_is_taken_and_unfiling_removes_the_file_and_its_line() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    filing.taken(&proposal, "proj", &first.name).expect("free");
    filing
        .stage(&proposal, &first, &Place::Index {})
        .expect("staged");
    filing.finish(&proposal, "proj").expect("finished");
    let taken = filing
        .taken(&proposal, "proj", &first.name)
        .expect_err("taken");
    assert_eq!(taken.class, Class::Refused);
    assert_eq!(
        taken.to_string(),
        "memory/proj/drain-at-the-claim.md is there already: while proj-t7-memory-drain-at-the-claim still waits, to put it in that one's place, read both and, unless the old one records a decision of Daniel's, run team memory approve proj-t7-memory-drain-at-the-claim --replace, with --rule for a rule; to file it as a new memory, give it another name with team queue amend proj-t7-memory-drain-at-the-claim --body <file> and approve it then"
    );
    filing
        .taken(&proposal, "other", &first.name)
        .expect("another project's is free");

    let unfiled = filing.unfile("proj", &first.name).expect("unfiled");
    assert_eq!(
        unfiled,
        Some(std::path::PathBuf::from(
            "memory/proj/drain-at-the-claim.md"
        ))
    );
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(""));
    assert_eq!(
        filing
            .unfile("proj", &first.name)
            .expect("nothing to unfile"),
        None
    );
}

#[test]
fn a_staged_memory_is_not_finished_over_another_memorys_file_and_its_own_file_passes() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    std::fs::create_dir_all(home.home.join("memory/proj")).expect("the directory");
    std::fs::write(
        home.home.join("memory/proj/drain-at-the-claim.md"),
        "another memory's text\n",
    )
    .expect("another memory's file");
    filing
        .stage(&proposal, &first, &Place::Index {})
        .expect("staged");
    let refused = filing.finish(&proposal, "proj").expect_err("refused");
    assert_eq!(
        refused.to_string(),
        "memory/proj/drain-at-the-claim.md is there already: read both, and drop proj-t7-memory-drain-at-the-claim, which removes its staged copy and puts the index right, unless the file there does not read as a memory of that name"
    );
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some("another memory's text\n")
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), None);
    assert_eq!(staged_proposals(&filing), std::slice::from_ref(&proposal));

    std::fs::write(
        home.home.join("memory/proj/drain-at-the-claim.md"),
        &first.text,
    )
    .expect("its own file, as a crash after the write leaves it");
    assert_eq!(
        filing.finish(&proposal, "proj").expect("finished"),
        Some(std::path::PathBuf::from(
            "memory/proj/drain-at-the-claim.md"
        ))
    );
}

#[test]
fn a_memory_staged_as_a_replace_is_finished_over_the_one_of_its_name_and_relisted_in_place() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    let before = note_in(
        &home,
        "ci",
        &[
            "- [an old account](drain-at-the-claim.md)".to_owned(),
            "- [stays](other.md)".to_owned(),
        ],
    );
    let index = "- [ci](topic-ci.md)\n";
    std::fs::write(home.home.join("memory/proj/MEMORY.md"), index).expect("an index");
    std::fs::write(
        home.home.join("memory/proj/drain-at-the-claim.md"),
        "an old text\n",
    )
    .expect("the old memory");

    let judged = memory::mark(Some("an old text\n"));
    for _ in 0..2 {
        filing
            .stage(
                &proposal,
                &first,
                &Place::Replace {
                    judged: Some(judged.clone()),
                },
            )
            .expect("staged");
        assert_eq!(staged_proposals(&filing), std::slice::from_ref(&proposal));
        assert_eq!(
            filing.finish(&proposal, "proj").expect("finished"),
            Some(std::path::PathBuf::from(
                "memory/proj/drain-at-the-claim.md"
            ))
        );
        assert_eq!(
            home.text("memory/proj/drain-at-the-claim.md").as_deref(),
            Some(first.text.as_str())
        );
        assert_eq!(
            home.text("memory/proj/topic-ci.md"),
            Some(before.replace("an old account", "count effects from claim to settle"))
        );
        assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(index));
        assert_eq!(staged_proposals(&filing), Vec::new());
    }
    let directory = home.home.join("memory/proj");
    assert_eq!(
        home.writes()
            .into_iter()
            .filter(|path| path.starts_with(&directory))
            .collect::<Vec<_>>(),
        [
            directory.join("topic-ci.md"),
            directory.join("drain-at-the-claim.md"),
            directory.join("drain-at-the-claim.md"),
        ]
    );
}

#[test]
fn unstaging_removes_a_staged_memory_and_passes_over_none() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    filing.unstage(&proposal).expect("nothing staged");
    filing
        .stage(&proposal, &first, &Place::Index {})
        .expect("staged");
    filing.unstage(&proposal).expect("unstaged");
    assert_eq!(staged_proposals(&filing), Vec::new());
    assert_eq!(home.text("memory/proj/MEMORY.md"), None);
}

fn note_in(home: &Home, topic: &str, lines: &[String]) -> String {
    let text = memory::topic_note(topic, "an area", lines).expect("a note");
    std::fs::create_dir_all(home.home.join("memory/proj")).expect("the directory");
    std::fs::write(
        home.home.join(format!("memory/proj/topic-{topic}.md")),
        &text,
    )
    .expect("a note");
    text
}

const PROPOSAL: &str = "proj-t7-memory-drain-at-the-claim";

fn in_filing(name: &str) -> String {
    format!(".scratch/memory-filing/{name}")
}

fn write_staged(home: &Home, name: &str, text: &str) {
    std::fs::create_dir_all(home.home.join(".scratch/memory-filing")).expect("the directory");
    std::fs::write(home.home.join(in_filing(name)), text).expect("a staged file");
}

fn staged_files(home: &Home) -> Vec<String> {
    let mut files: Vec<String> = std::fs::read_dir(home.home.join(".scratch/memory-filing"))
        .expect("the directory")
        .map(|entry| {
            let name = entry.expect("an entry").file_name();
            name.into_string().expect("a UTF-8 name")
        })
        .collect();
    files.sort();
    files
}

fn changes(home: &Home, from: usize) -> Vec<(&'static str, String)> {
    home.platform
        .operations()
        .into_iter()
        .skip(from)
        .filter_map(|operation| {
            if let Operation::ReplaceAtomically { path, .. } = operation {
                Some(("write", path))
            } else if let Operation::Remove { path } = operation {
                Some(("remove", path))
            } else {
                None
            }
        })
        .map(|(what, path)| {
            let name = path.file_name().and_then(|name| name.to_str());
            (what, name.expect("a name").to_owned())
        })
        .collect()
}

#[test]
fn a_staged_memory_is_its_text_and_one_record_written_first_and_removed_last() {
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id(PROPOSAL);
    for (place, record) in [
        (Place::Index {}, r#"{"place":"index"}"#),
        (ci(), r#"{"place":"topic","topic":"ci"}"#),
        (
            Place::Replace {
                judged: Some("abc".to_owned()),
            },
            r#"{"place":"replace","judged":"abc"}"#,
        ),
        (Place::Replace { judged: None }, r#"{"place":"replace"}"#),
    ] {
        let home = Home::new();
        let filing = home.filing();
        filing.stage(&proposal, &first, &place).expect("staged");
        assert_eq!(
            staged_files(&home),
            [format!("{PROPOSAL}.json"), format!("{PROPOSAL}.md")]
        );
        assert_eq!(
            home.text(&in_filing(&format!("{PROPOSAL}.json")))
                .as_deref(),
            Some(record)
        );
        assert_eq!(
            home.text(&in_filing(&format!("{PROPOSAL}.md"))),
            Some(first.text.clone())
        );
        assert_eq!(
            changes(&home, 0),
            [
                ("write", format!("{PROPOSAL}.json")),
                ("write", format!("{PROPOSAL}.md"))
            ]
        );

        let before = home.platform.operations().len();
        filing.unstage(&proposal).expect("unstaged");
        assert_eq!(
            changes(&home, before),
            [
                ("remove", format!("{PROPOSAL}.md")),
                ("remove", format!("{PROPOSAL}.json"))
            ]
        );
        assert_eq!(staged_proposals(&filing), Vec::new());
    }
}

#[test]
fn a_record_with_an_unknown_key_or_place_or_a_refused_topic_is_an_error_naming_it() {
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id(PROPOSAL);
    for record in [
        r#"{"place":"index","more":1}"#,
        r#"{"place":"topic","topic":"ci","more":1}"#,
        r#"{"place":"replace","more":1}"#,
        r#"{"place":"replace","judged":"abc","more":1}"#,
        r#"{"place":"elsewhere"}"#,
        r#"{"place":"topic"}"#,
        r#"{"place":"topic","topic":"bad topic"}"#,
        "{}",
        "not a record",
    ] {
        let home = Home::new();
        let filing = home.filing();
        write_staged(&home, &format!("{PROPOSAL}.md"), &first.text);
        write_staged(&home, &format!("{PROPOSAL}.json"), record);
        let refused = filing
            .finish(&proposal, "proj")
            .expect_err(record)
            .to_string();
        assert!(
            refused.contains(&in_filing(&format!("{PROPOSAL}.json"))),
            "{record}: {refused}"
        );
        assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
        filing.unstage(&proposal).expect("unstaged");
        assert_eq!(staged_proposals(&filing), Vec::new(), "{record}");
    }
}

#[test]
fn a_record_with_no_text_is_nothing_staged() {
    let home = Home::new();
    let filing = home.filing();
    let proposal = id(PROPOSAL);
    write_staged(&home, &format!("{PROPOSAL}.json"), r#"{"place":"index"}"#);
    assert_eq!(staged_proposals(&filing), std::slice::from_ref(&proposal));
    assert_eq!(filing.finish(&proposal, "proj").expect("nothing"), None);
}

#[test]
fn turning_a_marked_copy_writes_the_record_then_the_text_then_removes_the_copy_and_its_mark_last() {
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id(PROPOSAL);
    for (old, mark, record) in [
        (
            format!("{PROPOSAL}@ci.md"),
            None,
            r#"{"place":"topic","topic":"ci"}"#,
        ),
        (
            format!("{PROPOSAL}=.md"),
            Some("abc"),
            r#"{"place":"replace","judged":"abc"}"#,
        ),
        (format!("{PROPOSAL}=.md"), None, r#"{"place":"replace"}"#),
    ] {
        let home = Home::new();
        let filing = home.filing();
        write_staged(&home, &old, &first.text);
        if let Some(mark) = mark {
            write_staged(&home, &format!("{PROPOSAL}=.mark"), mark);
        }
        assert!(filing.turn(None).expect("turned").is_empty());
        let mut wanted = vec![
            ("write", format!("{PROPOSAL}.json")),
            ("write", format!("{PROPOSAL}.md")),
            ("remove", old),
        ];
        if mark.is_some() {
            wanted.push(("remove", format!("{PROPOSAL}=.mark")));
        }
        assert_eq!(changes(&home, 0), wanted);
        assert_eq!(
            home.text(&in_filing(&format!("{PROPOSAL}.json")))
                .as_deref(),
            Some(record)
        );
        assert_eq!(staged_proposals(&filing), std::slice::from_ref(&proposal));
    }
}

#[test]
fn turning_a_text_with_no_record_writes_the_record_alone_and_removes_nothing() {
    let home = Home::new();
    let filing = home.filing();
    write_staged(&home, &format!("{PROPOSAL}.md"), "one");

    assert!(filing.turn(None).expect("turned").is_empty());

    assert_eq!(changes(&home, 0), [("write", format!("{PROPOSAL}.json"))]);
    assert_eq!(
        home.text(&in_filing(&format!("{PROPOSAL}.json")))
            .as_deref(),
        Some(r#"{"place":"index"}"#)
    );
}

#[test]
fn turning_one_proposal_leaves_another_and_a_name_that_is_no_proposal() {
    let home = Home::new();
    let filing = home.filing();
    let proposal = id(PROPOSAL);
    let other = "proj-t7-memory-other";
    let bad = "proj-t7-memory-bad@bad topic.md";
    write_staged(&home, &format!("{PROPOSAL}@ci.md"), "one");
    write_staged(&home, &format!("{other}@ci.md"), "two");
    write_staged(&home, bad, "three");

    assert!(filing.turn(Some(&proposal)).expect("turned").is_empty());

    assert_eq!(
        staged_files(&home),
        [
            bad.to_owned(),
            format!("{PROPOSAL}.json"),
            format!("{PROPOSAL}.md"),
            format!("{other}@ci.md"),
        ]
    );
}

#[test]
fn a_marked_copy_whose_removal_fails_is_filed_by_nothing_until_a_later_turn() {
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id(PROPOSAL);
    let home = Home::new();
    let filing = home.filing();
    let copy = format!("{PROPOSAL}@ci.md");
    note_in(&home, "ci", &[]);
    write_staged(&home, &copy, &first.text);
    home.platform
        .fail_next_remove(&home.home.join(in_filing(&copy)));

    let unturned = filing.turn(None).expect("turned");
    assert!(unturned.contains_key(&proposal), "{unturned:?}");
    let refused = filing.finish(&proposal, "proj").expect_err("refused");
    assert!(refused.to_string().contains("old name"), "{refused}");
    assert!(!home.home.join("memory/proj/drain-at-the-claim.md").exists());
    assert_eq!(
        staged_files(&home),
        [format!("{PROPOSAL}.json"), format!("{PROPOSAL}.md"), copy]
    );

    assert!(filing.turn(None).expect("turned").is_empty());
    assert_eq!(
        staged_files(&home),
        [format!("{PROPOSAL}.json"), format!("{PROPOSAL}.md")]
    );
    let filed = filing.finish(&proposal, "proj").expect("finished");
    assert_eq!(
        filed,
        Some(std::path::PathBuf::from(
            "memory/proj/drain-at-the-claim.md"
        ))
    );
    assert_eq!(filing.finish(&proposal, "proj").expect("finished"), None);
}

#[test]
fn finishing_into_a_topic_appends_its_line_to_the_note_and_leaves_memory_md_as_it_was() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let second = memory::split(TWO).memories.remove(1);
    let filing = home.filing();
    let empty = note_in(&home, "ci", &[]);
    std::fs::write(
        home.home.join("memory/proj/MEMORY.md"),
        "- [ci](topic-ci.md)\n",
    )
    .expect("an index");

    let one = id("proj-t7-memory-drain-at-the-claim");
    filing.stage(&one, &first, &ci()).expect("staged");
    let filed = filing.finish(&one, "proj").expect("finished");
    assert_eq!(
        filed,
        Some(std::path::PathBuf::from(
            "memory/proj/drain-at-the-claim.md"
        ))
    );
    let first_line = memory::topic_line(&first);
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!("{empty}\n{first_line}\n"))
    );
    let two = id("proj-t7-memory-api-schema-binds");
    filing.stage(&two, &second, &ci()).expect("staged");
    filing.finish(&two, "proj").expect("finished");
    assert_eq!(
        home.text("memory/proj/topic-ci.md"),
        Some(format!(
            "{empty}\n{first_line}\n{}\n",
            memory::topic_line(&second)
        ))
    );
    assert_eq!(
        home.text("memory/proj/MEMORY.md").as_deref(),
        Some("- [ci](topic-ci.md)\n")
    );
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some(first.text.as_str())
    );
    assert_eq!(staged_proposals(&filing), Vec::new());

    filing.stage(&one, &first, &ci()).expect("staged again");
    filing
        .finish(&one, "proj")
        .expect("finished again, as a crash before the unstage leaves it");
    let note = home.text("memory/proj/topic-ci.md").expect("the note");
    assert_eq!(note.matches("drain-at-the-claim.md").count(), 1, "{note}");
}

#[test]
fn a_topic_note_gone_at_finish_leaves_the_copy_staged_and_the_refusal_names_the_note() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    filing.stage(&proposal, &first, &ci()).expect("staged");
    let refused = filing.finish(&proposal, "proj").expect_err("no note");
    assert_eq!(refused.class, Class::Refused);
    assert!(
        refused
            .to_string()
            .starts_with("memory/proj/topic-ci.md is gone: "),
        "{refused}"
    );
    assert!(
        refused.to_string().contains("team memory regroup proj"),
        "{refused}"
    );
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    assert_eq!(staged_proposals(&filing), [proposal]);
}

#[test]
fn a_topic_note_with_prose_is_not_finished_into() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    let note = note_in(&home, "ci", &[]);
    std::fs::write(
        home.home.join("memory/proj/topic-ci.md"),
        format!("{note}\nwritten by hand\n"),
    )
    .expect("prose");
    filing.stage(&proposal, &first, &ci()).expect("staged");
    let refused = filing.finish(&proposal, "proj").expect_err("prose");
    assert_eq!(refused.class, Class::Refused);
    assert!(refused.to_string().contains("is prose"), "{refused}");
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
}

#[test]
fn the_topics_of_a_project_are_its_topic_notes_by_name() {
    let home = Home::new();
    let filing = home.filing();
    assert_eq!(filing.topics("proj").expect("topics"), Vec::<String>::new());
    note_in(&home, "tests", &[]);
    note_in(&home, "ci", &[]);
    std::fs::write(home.home.join("memory/proj/MEMORY.md"), "").expect("an index");
    std::fs::write(home.home.join("memory/proj/other.md"), "x").expect("a memory");
    assert_eq!(filing.topics("proj").expect("topics"), ["ci", "tests"]);
}

#[test]
fn a_topic_note_is_listed_and_finished_into_whatever_the_case_of_its_prefix() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    let note = note_in(&home, "ci", &[]);
    std::fs::rename(
        home.home.join("memory/proj/topic-ci.md"),
        home.home.join("memory/proj/Topic-ci.md"),
    )
    .expect("a capital");
    assert_eq!(filing.topics("proj").expect("topics"), ["ci"]);
    filing.stage(&proposal, &first, &ci()).expect("staged");
    filing.finish(&proposal, "proj").expect("finished");
    assert_eq!(
        home.text("memory/proj/Topic-ci.md"),
        Some(format!("{note}\n{}\n", memory::topic_line(&first)))
    );
    let listed: Vec<String> = std::fs::read_dir(home.home.join("memory/proj"))
        .expect("the project's directory")
        .filter_map(|entry| entry.ok()?.file_name().into_string().ok())
        .filter(|name| name.to_ascii_lowercase().starts_with("topic-"))
        .collect();
    assert_eq!(listed, ["Topic-ci.md"]);
}

#[test]
fn unfiling_removes_the_memorys_line_from_memory_md_and_every_topic_note() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let line = memory::topic_line(&first);
    let keep = "- [kept](kept.md)".to_owned();
    note_in(&home, "ci", &[keep.clone(), line.clone()]);
    note_in(&home, "tests", std::slice::from_ref(&line));
    std::fs::write(
        home.home.join("memory/proj/MEMORY.md"),
        format!("- [ci](topic-ci.md)\n{}\n", memory::index_line(&first)),
    )
    .expect("an index");
    std::fs::write(
        home.home.join("memory/proj/drain-at-the-claim.md"),
        &first.text,
    )
    .expect("the file");

    let unfiled = home.filing().unfile("proj", &first.name).expect("unfiled");
    assert_eq!(
        unfiled,
        Some(std::path::PathBuf::from(
            "memory/proj/drain-at-the-claim.md"
        ))
    );
    assert_eq!(home.text("memory/proj/drain-at-the-claim.md"), None);
    assert_eq!(
        home.text("memory/proj/MEMORY.md").as_deref(),
        Some("- [ci](topic-ci.md)\n")
    );
    let ci = home.text("memory/proj/topic-ci.md").expect("the note");
    assert!(ci.ends_with(&format!("\n\n{keep}\n")), "{ci}");
    let tests = home.text("memory/proj/topic-tests.md").expect("the note");
    assert!(!tests.contains("drain-at-the-claim"), "{tests}");
    assert!(tests.starts_with("---\nname: topic-tests\n"), "{tests}");
}

#[test]
fn the_directory_reader_lists_a_projects_top_level_md_files_with_their_text() {
    let home = Home::new();
    let dir = home.home.join("memory/proj");
    std::fs::create_dir_all(dir.join("sub")).expect("the directory");
    for (name, text) in [
        ("a.md", "A\n"),
        ("MEMORY.md", "- [a](a.md)\n"),
        (".hidden.md", "x\n"),
        ("notes.txt", "x\n"),
        ("sub/b.md", "x\n"),
    ] {
        std::fs::write(dir.join(name), text).expect("a file");
    }
    let directory = memory::read_directory(&home.platform, &home.home, "proj").expect("read");
    let names: Vec<&str> = directory.files.keys().map(String::as_str).collect();
    assert_eq!(names, ["MEMORY.md", "a.md"]);
    assert_eq!(directory.files["a.md"], "A\n");
    assert!(directory.unread.is_empty(), "{:?}", directory.unread);
    assert!(memory::read_directory(&home.platform, &home.home, "bad/name").is_err());
}

#[test]
fn the_indexed_projects_are_the_directories_under_memory_that_hold_an_index() {
    let home = Home::new();
    let indexed = || memory::indexed_projects(&home.platform, &home.home);
    assert_eq!(indexed().expect("no memory/"), Vec::<String>::new());
    for path in [
        "memory/beta/MEMORY.md",
        "memory/alpha/MEMORY.md",
        "memory/loose/a.md",
        "memory/MEMORY.md",
    ] {
        let path = home.home.join(path);
        std::fs::create_dir_all(path.parent().expect("a parent")).expect("the directory");
        std::fs::write(path, "").expect("a file");
    }
    assert_eq!(indexed().expect("the projects"), ["alpha", "beta"]);
    std::fs::remove_dir_all(home.home.join("memory")).expect("removed");
    std::fs::write(home.home.join("memory"), "").expect("a file in its place");
    assert_eq!(
        indexed().expect_err("no directory").class,
        Class::Unavailable
    );
}

fn filed(description: &str, own: &str) -> String {
    format!(
        "---\nname: one\ndescription: {description}\nmetadata:\n{own}  type: project\n---\n\nThe body.\n"
    )
}

fn written(home: &Home, files: &[(&str, &str)]) {
    let directory = home.home.join("memory/proj");
    std::fs::create_dir_all(&directory).expect("the directory");
    for (file, text) in files {
        std::fs::write(directory.join(file), text).expect("a file");
    }
}

fn today() -> jiff::civil::Date {
    "2026-12-23".parse().expect("a day")
}

fn by(task: &str) -> memory::Checker {
    memory::Checker::Task(team_model::ids::TaskId::new(task).expect("a task"))
}

#[test]
fn a_replace_rewrites_the_memorys_lines_in_place_and_stamps_the_new_text() {
    let home = Home::new();
    let index = "# Index\r\n- [Old](one.md) - old\r\n- [X](other.md) - see [one](one.md)";
    let note = "---\nname: topic-x\ndescription: x\n---\n\n- [X](other.md)\n- [Old](one.md)\n- [Y](y.md)\n";
    written(
        &home,
        &[
            ("MEMORY.md", index),
            ("topic-x.md", note),
            (
                "one.md",
                &filed("old", "  checked: 2026-12-01 T3\n  asked: T3\n"),
            ),
        ],
    );
    let new = filed("the new fact", "  checked: 2026-01-01 T1\n  asked: T1\n");
    home.filing()
        .replace(
            "proj",
            "one",
            &memory::mark(Some(&filed("old", ""))),
            &new,
            today(),
            &by("T7"),
        )
        .expect("replaced");
    let memory = memory::read(&new).expect("a memory");
    assert_eq!(
        home.text("memory/proj/MEMORY.md"),
        Some(index.replace("- [Old](one.md) - old", &memory::index_line(&memory)))
    );
    assert_eq!(
        home.text("memory/proj/topic-x.md"),
        Some(note.replace("- [Old](one.md)", &memory::topic_line(&memory)))
    );
    let there = home.text("memory/proj/one.md").expect("the memory");
    assert_eq!(memory::without_own_lines(&there), filed("the new fact", ""));
    let keys = memory::Keys::of(&there);
    assert_eq!(
        keys.asked.map(|task| task.to_string()).as_deref(),
        Some("T3")
    );
    assert_eq!(there.matches("checked:").count(), 1);
    assert!(there.contains("checked: 2026-12-23"), "{there}");
}

#[test]
fn a_replace_stopped_after_its_listing_line_is_finished_by_the_next_with_one_line() {
    let home = Home::new();
    written(
        &home,
        &[
            ("MEMORY.md", "- [Old](one.md)\n"),
            ("one.md", &filed("old", "")),
        ],
    );
    let new = filed("new", "");
    let run = || {
        home.filing().replace(
            "proj",
            "one",
            &memory::mark(Some(&filed("old", ""))),
            &new,
            today(),
            &by("T7"),
        )
    };
    run().expect("the first run");
    let directory = home.home.join("memory/proj");
    assert_eq!(
        home.writes(),
        [directory.join("MEMORY.md"), directory.join("one.md")]
    );
    let line = format!(
        "{}\n",
        memory::index_line(&memory::read(&new).expect("a memory"))
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), Some(line.clone()));
    written(&home, &[("one.md", &filed("old", ""))]);
    run().expect("run again");
    assert_eq!(home.text("memory/proj/MEMORY.md"), Some(line));
    assert_eq!(
        home.text("memory/proj/one.md")
            .map(|text| memory::without_own_lines(&text)),
        Some(new)
    );
}

#[test]
fn a_stamp_and_an_ask_change_their_own_line_alone_and_need_the_file() {
    let home = Home::new();
    let text = filed("a", "  asked: T3\n");
    written(&home, &[("one.md", &text)]);
    let filing = home.filing();
    let task = team_model::ids::TaskId::new("T7").expect("a task");
    let mark = memory::mark(Some(&text));
    filing.ask("proj", "one", &mark, &task).expect("asked");
    let asked = home.text("memory/proj/one.md").expect("the memory");
    assert_eq!(
        memory::without_own_lines(&asked),
        memory::without_own_lines(&text)
    );
    assert_eq!(memory::Keys::of(&asked).asked, Some(task.clone()));
    assert!(!asked.contains("checked:"), "{asked}");

    filing
        .stamp("proj", "one", &mark, today(), &by("T7"))
        .expect("stamped");
    let stamped = home.text("memory/proj/one.md").expect("the memory");
    assert!(stamped.contains("checked: 2026-12-23"), "{stamped}");
    assert_eq!(
        memory::without_own_lines(&stamped),
        memory::without_own_lines(&text)
    );
    assert_eq!(memory::Keys::of(&stamped).asked, Some(task.clone()));

    for refused in [
        filing.ask("proj", "gone", &mark, &task),
        filing.stamp("proj", "gone", &memory::mark(None), today(), &by("T7")),
    ] {
        assert_eq!(
            refused.expect_err("no file").to_string(),
            "proj/gone changed since it was read"
        );
    }
}

#[test]
fn a_replace_of_a_file_that_cannot_be_read_writes_the_new_text_over_it() {
    let home = Home::new();
    written(&home, &[("one.md", &filed("old", ""))]);
    let new = filed("new", "");
    home.platform
        .fail_next_read(&home.home.join("memory/proj/one.md"));
    home.filing()
        .replace("proj", "one", &memory::mark(None), &new, today(), &by("T7"))
        .expect("replaced");
    assert_eq!(
        home.text("memory/proj/one.md")
            .map(|text| memory::without_own_lines(&text)),
        Some(new)
    );
}

#[test]
fn a_write_of_a_review_leaves_a_memory_that_changed_since_its_row_was_judged() {
    let home = Home::new();
    let index = "- [Old](one.md)\n";
    let text = filed("changed by hand", "");
    written(&home, &[("MEMORY.md", index), ("one.md", &text)]);
    let filing = home.filing();
    let task = team_model::ids::TaskId::new("T7").expect("a task");
    let new = filed("new", "");
    for judged in [memory::mark(Some(&filed("old", ""))), memory::mark(None)] {
        for refused in [
            filing.replace("proj", "one", &judged, &new, today(), &by("T7")),
            filing.stamp("proj", "one", &judged, today(), &by("T7")),
            filing.ask("proj", "one", &judged, &task),
            filing.retire("proj", "one", &judged),
        ] {
            assert_eq!(
                refused.expect_err("it changed").to_string(),
                "proj/one changed since it was read"
            );
        }
    }
    assert_eq!(home.text("memory/proj/one.md"), Some(text.clone()));
    assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(index));
    filing
        .retire("proj", "one", &memory::mark(Some(&text)))
        .expect("retired");
    assert_eq!(home.text("memory/proj/one.md"), None);
    assert_eq!(home.text("memory/proj/MEMORY.md").as_deref(), Some(""));
}
