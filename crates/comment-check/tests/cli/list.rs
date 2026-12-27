use serde_json::{Value, json};

use crate::support::{Repository, Run, checker, passed};

const LIB: &str = "src/lib.rs:1-1: comment: // First.\nsrc/lib.rs:2-2: comment: // Second.\n";
const OTHER: &str = "src/other.rs:1-1: comment: // Third.\n";

fn printed(stdout: &str) -> Run {
    Run {
        code: 0,
        stdout: stdout.to_owned(),
        stderr: String::new(),
    }
}

fn object(run: &Run) -> Value {
    assert_eq!((run.code, run.stderr.as_str()), (0, ""), "{run:?}");
    assert!(run.stdout.ends_with('\n'), "{run:?}");
    serde_json::from_str(&run.stdout).expect("one JSON object")
}

#[test]
fn every_counted_comment_has_a_line_with_its_place_and_its_first_line() {
    let repository = Repository::from_fixture("baseline");
    repository.write(
        "src/block.rs",
        "// SPDX-License-Identifier: MIT\nfn a() {}\n/* A block\n   over two lines. */\n/// A doc line.\nfn b() {}\n",
    );

    let run = repository.run(&["list"]);

    assert_eq!(
        run,
        printed(&format!(
            "src/block.rs:3-4: comment: /* A block\nsrc/block.rs:5-5: comment: /// A doc line.\n{LIB}{OTHER}"
        ))
    );
}

#[test]
fn paths_narrow_the_list_to_the_files_under_them() {
    let repository = Repository::from_fixture("baseline");
    repository.write("src/lib/inner.rs", "// Inner.\n");
    let inner = "src/lib/inner.rs:1-1: comment: // Inner.\n";
    let all = format!("{LIB}{inner}{OTHER}");

    for (paths, expected) in [
        (&["src/lib.rs"][..], LIB.to_owned()),
        (&["./src/lib.rs"], LIB.to_owned()),
        (&["src/lib"], inner.to_owned()),
        (&["src/lib/"], inner.to_owned()),
        (&["src/other.rs", "src/lib.rs"], format!("{LIB}{OTHER}")),
        (&["src", "src/lib.rs"], all.clone()),
        (&["."], all.clone()),
    ] {
        let arguments: Vec<&str> = std::iter::once("list")
            .chain(paths.iter().copied())
            .collect();

        assert_eq!(repository.run(&arguments), printed(&expected), "{paths:?}");
    }
}

#[test]
fn paths_are_read_from_the_repository_root_wherever_the_command_runs() {
    let repository = Repository::from_fixture("baseline");

    let run = checker(&repository.path("src"), &["list", "src/lib.rs"]);

    assert_eq!(run, printed(LIB));
}

#[test]
fn a_path_with_no_checked_file_lists_nothing() {
    let repository = Repository::from_fixture("baseline");

    assert_eq!(repository.run(&["list", "comment-check.toml"]), passed());
    assert_eq!(repository.run(&["list", "src/clean.rs"]), passed());
}

#[test]
fn a_path_that_is_not_in_the_repository_is_a_usage_error() {
    let repository = Repository::from_fixture("baseline");

    for path in ["src/missing.rs", "../src", "/src", "src/../src", ""] {
        let run = repository.run(&["list", path]);

        assert_eq!(
            run,
            Run {
                code: 2,
                stdout: String::new(),
                stderr: format!(
                    "comment-check: `{path}` is no file or directory of the repository, named from its root\n"
                ),
            }
        );
    }
}

#[test]
fn json_gives_each_checked_file_its_counts_and_whole_comments() {
    let repository = Repository::from_fixture("baseline");
    repository.write(
        "src/other.rs",
        "fn other() {} // Third.\n/* A block\n   over two lines. */\n",
    );

    let run = repository.run(&["list", "--json"]);

    assert_eq!(
        object(&run),
        json!({"files": [
            {"path": "src/clean.rs", "language": "rust", "lines": 0, "baseline": 0, "comments": []},
            {"path": "src/lib.rs", "language": "rust", "lines": 2, "baseline": 2, "comments": [
                {"start_line": 1, "end_line": 1, "kind": "comment", "text": "// First."},
                {"start_line": 2, "end_line": 2, "kind": "comment", "text": "// Second."},
            ]},
            {"path": "src/other.rs", "language": "rust", "lines": 3, "baseline": 1, "comments": [
                {"start_line": 1, "end_line": 1, "kind": "comment", "text": "// Third."},
                {"start_line": 2, "end_line": 3, "kind": "comment", "text": "/* A block\n   over two lines. */"},
            ]},
        ]})
    );
}

#[test]
fn json_takes_paths_and_a_repository_without_a_baseline_allows_nothing() {
    let repository = Repository::from_fixture("baseline");
    std::fs::remove_file(repository.path("comment-check-baseline.json"))
        .expect("remove the baseline");

    let run = repository.run(&["list", "src/other.rs", "--json"]);

    assert_eq!(
        object(&run),
        json!({"files": [
            {"path": "src/other.rs", "language": "rust", "lines": 1, "baseline": 0, "comments": [
                {"start_line": 1, "end_line": 1, "kind": "comment", "text": "// Third."},
            ]},
        ]})
    );
}

#[test]
fn a_file_that_cannot_be_read_is_named_beside_the_rest_of_the_list() {
    let repository = Repository::from_fixture("baseline");
    std::fs::write(repository.path("src/clean.rs"), [0xff, 0xfe]).expect("write bytes");

    let run = repository.run(&["list"]);

    assert_eq!((run.code, run.stdout), (1, format!("{LIB}{OTHER}")));
    assert!(
        run.stderr.starts_with("src/clean.rs: cannot read it: "),
        "{}",
        run.stderr
    );
}
