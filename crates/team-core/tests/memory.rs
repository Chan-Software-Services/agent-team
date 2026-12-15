#![cfg(test)]

use team_core::memory::{self, Memory};
use team_model::error::Class;
use team_model::event::ProposalKind;
use team_model::ids::TaskId;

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
        Some("memory/proj/MEMORY.md holds 201 lines and 2412 characters, past the 200 lines or 25000 characters a session loads: merge or move lines out of it".to_owned())
    );
    let long = format!("- [a](a.md) - {}\n", "x".repeat(25_000));
    assert!(memory::past_cap(path, &long).is_some());
    let wide = format!("- [a](a.md) - {}\n", "\u{1f600}".repeat(12_500));
    assert!(memory::past_cap(path, &wide).is_some());
}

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
    filing.stage(&proposal, &first).expect("staged");
    assert_eq!(
        filing.left().expect("left"),
        std::slice::from_ref(&proposal)
    );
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
    assert_eq!(filing.left().expect("left"), Vec::new());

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
    filing.stage(&proposal, &first).expect("staged");
    filing.finish(&proposal, "proj").expect("finished");
    filing
        .stage(&proposal, &first)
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
    filing.stage(&proposal, &first).expect("staged");
    filing.finish(&proposal, "proj").expect("finished");
    let taken = filing
        .taken(&proposal, "proj", &first.name)
        .expect_err("taken");
    assert_eq!(taken.class, Class::Refused);
    assert_eq!(
        taken.to_string(),
        "memory/proj/drain-at-the-claim.md is there already: to update it, drop this one with team memory drop proj-t7-memory-drain-at-the-claim --reason <text> and edit memory/proj/drain-at-the-claim.md by hand; to file it as a new memory, give it another name with team queue amend proj-t7-memory-drain-at-the-claim --body <file> and approve it again"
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
    filing.stage(&proposal, &first).expect("staged");
    let refused = filing.finish(&proposal, "proj").expect_err("refused");
    assert!(
        refused
            .to_string()
            .starts_with("memory/proj/drain-at-the-claim.md is there already: "),
        "{refused}"
    );
    assert_eq!(
        home.text("memory/proj/drain-at-the-claim.md").as_deref(),
        Some("another memory's text\n")
    );
    assert_eq!(home.text("memory/proj/MEMORY.md"), None);
    assert_eq!(
        filing.left().expect("left"),
        std::slice::from_ref(&proposal)
    );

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
fn unstaging_removes_a_staged_memory_and_passes_over_none() {
    let home = Home::new();
    let first = memory::split(TWO).memories.remove(0);
    let proposal = id("proj-t7-memory-drain-at-the-claim");
    let filing = home.filing();
    filing.unstage(&proposal).expect("nothing staged");
    filing.stage(&proposal, &first).expect("staged");
    filing.unstage(&proposal).expect("unstaged");
    assert_eq!(filing.left().expect("left"), Vec::new());
    assert_eq!(home.text("memory/proj/MEMORY.md"), None);
}
