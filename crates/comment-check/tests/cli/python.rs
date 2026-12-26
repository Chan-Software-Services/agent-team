use serde_json::{Value, json};

use crate::support::{Repository, broken};

#[test]
fn python_comments_and_docstrings_are_counted_by_the_lines_they_span() {
    let repository = Repository::from_fixture("python");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        broken(&[
            "src/after_a_comment.py: 4 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/after_a_comment.py)",
            "src/comments.py: 3 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/comments.py)",
            "src/docstrings.py: 10 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/docstrings.py)",
            "src/stub.pyi: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/stub.pyi)",
        ])
    );
}

#[test]
fn the_list_names_a_docstring_apart_from_a_comment() {
    let repository = Repository::from_fixture("python");

    let run = repository.run(&["list", "src/after_a_comment.py", "--json"]);

    assert_eq!((run.code, run.stderr.as_str()), (0, ""), "{run:?}");
    assert_eq!(
        serde_json::from_str::<Value>(&run.stdout).expect("one JSON object"),
        json!({"files": [
            {"path": "src/after_a_comment.py", "language": "python", "lines": 4, "baseline": 0, "comments": [
                {"start_line": 1, "end_line": 1, "kind": "comment", "text": "# A comment before the module docstring."},
                {"start_line": 2, "end_line": 2, "kind": "docstring", "text": "\"\"\"The module docstring.\"\"\""},
                {"start_line": 6, "end_line": 6, "kind": "comment", "text": "# A comment before the function docstring."},
                {"start_line": 7, "end_line": 7, "kind": "docstring", "text": "\"\"\"The function docstring.\"\"\""},
            ]},
        ]})
    );
    assert_eq!(
        repository
            .run(&["list", "src/after_a_comment.py"])
            .stdout
            .lines()
            .nth(1),
        Some("src/after_a_comment.py:2-2: docstring: \"\"\"The module docstring.\"\"\"")
    );
}
