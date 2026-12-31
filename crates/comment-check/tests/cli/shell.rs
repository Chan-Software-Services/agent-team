use std::fs::Permissions;
use std::os::unix::fs::PermissionsExt;

use serde_json::{Value, json};

use crate::support::{BASELINE, Repository, Run, baseline_of, broken};

fn repository(files: &[(&str, &str)]) -> Repository {
    let repository = Repository::empty();
    repository.write("comment-check.toml", "include = [\"scripts/\"]\n");
    repository.write(BASELINE, &baseline_of(&[]));
    for (path, text) in files {
        repository.write(path, text);
    }
    repository
}

fn over(path: &str, lines: usize) -> String {
    format!(
        "{path}: {lines} comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment {path})"
    )
}

fn listed(lines: &[&str]) -> Run {
    Run {
        code: 0,
        stdout: lines.iter().map(|line| format!("{line}\n")).collect(),
        stderr: String::new(),
    }
}

#[test]
fn shell_scripts_and_hooks_have_their_comments_counted_and_listed() {
    let repository = repository(&[
        ("scripts/build.sh", "# Build.\necho build\n"),
        ("scripts/deploy.bash", "echo deploy # Deploy.\n"),
        ("scripts/commit-msg", "#!/bin/sh\n# Hook.\nexit 0\n"),
    ]);

    let hook = over("scripts/commit-msg", 1);
    let build = over("scripts/build.sh", 1);
    let deploy = over("scripts/deploy.bash", 1);
    assert_eq!(
        repository.run(&["check"]),
        broken(&[&build, &hook, &deploy])
    );
    assert_eq!(
        repository.run(&["list"]),
        listed(&[
            "scripts/build.sh:1-1: comment: # Build.",
            "scripts/commit-msg:2-2: comment: # Hook.",
            "scripts/deploy.bash:1-1: comment: # Deploy.",
        ])
    );
}

#[test]
fn list_json_names_the_language_shell_with_each_comment_and_its_lines() {
    let repository = repository(&[(
        "scripts/build.sh",
        "#!/usr/bin/env bash\n# Build.\n\necho build # Now.\n",
    )]);

    let run = repository.run(&["list", "--json"]);

    assert_eq!((run.code, run.stderr.as_str()), (0, ""), "{run:?}");
    let object: Value = serde_json::from_str(&run.stdout).expect("one JSON object");
    assert_eq!(
        object,
        json!({"files": [{
            "path": "scripts/build.sh",
            "language": "shell",
            "lines": 2,
            "baseline": 0,
            "comments": [
                {"start_line": 2, "end_line": 2, "kind": "comment", "text": "# Build."},
                {"start_line": 4, "end_line": 4, "kind": "comment", "text": "# Now."},
            ],
        }]})
    );
}

#[test]
fn a_shebang_a_shellcheck_directive_and_a_license_header_are_not_counted() {
    let repository = repository(&[(
        "scripts/exempt.sh",
        "#!/bin/bash\n# SPDX-License-Identifier: MIT\necho\n# shellcheck disable=SC2086\n# shellcheck enable=require-variable-braces\n# shellcheck source=lib.sh\n# shellcheck source-path=SCRIPTDIR\n# shellcheck shell=bash\n# shellcheck external-sources=true\n# shellcheck extended-analysis=false\n# shellcheck warns here.\n",
    )]);

    assert_eq!(
        repository.run(&["list"]),
        listed(&["scripts/exempt.sh:11-11: comment: # shellcheck warns here."])
    );
}

#[test]
fn a_hash_that_bash_reads_as_text_is_not_counted() {
    let repository = repository(&[(
        "scripts/text.sh",
        "cat <<EOF\n# in a here-document\nEOF\necho '# in quotes' \"\n# over lines\n\"\nname=a\necho ${#name} $# a#b # Counted.\n",
    )]);

    assert_eq!(
        repository.run(&["list"]),
        listed(&["scripts/text.sh:8-8: comment: # Counted."])
    );
}

#[test]
fn a_file_that_is_not_shell_is_left_alone() {
    let repository = repository(&[
        ("scripts/real.sh", "# Counted.\n"),
        ("scripts/notes", "# Notes.\n"),
        ("scripts/tool", "#!/usr/bin/env python3\n# Tool.\n"),
        ("scripts/blob", "\u{0}\u{1}# Blob.\n"),
        ("scripts/build.bats", "#!/usr/bin/env bats\n# Test.\n"),
        ("scripts/readme.txt", "#!/bin/sh\n# Readme.\n"),
    ]);
    std::fs::write(repository.path("scripts/image"), b"\xff\xfe\x00# Image.\n")
        .expect("write a file");

    assert_eq!(
        repository.run(&["list"]),
        listed(&["scripts/real.sh:1-1: comment: # Counted."])
    );
}

#[test]
fn a_script_that_cannot_be_read_is_named_and_the_rest_are_still_listed() {
    let repository = repository(&[
        ("scripts/good.sh", "# Good.\n"),
        ("scripts/open.sh", "# Before.\necho \"never closed\n"),
        ("scripts/locked", "#!/bin/sh\n# Locked.\n"),
    ]);
    std::fs::write(repository.path("scripts/latin.sh"), b"# caf\xe9\n").expect("write a file");
    std::fs::set_permissions(
        repository.path("scripts/locked"),
        Permissions::from_mode(0o000),
    )
    .expect("take the permissions away");

    let unreadable = [
        "scripts/latin.sh: cannot read it: stream did not contain valid UTF-8",
        "scripts/locked: cannot read it: Permission denied (os error 13)",
        "scripts/open.sh: cannot read it: a double quote on line 2 has no end",
    ];
    let good = over("scripts/good.sh", 1);
    let [latin, locked, open] = unreadable;
    assert_eq!(
        repository.run(&["check"]),
        broken(&[&good, latin, locked, open])
    );
    assert_eq!(
        repository.run(&["list"]),
        Run {
            code: 1,
            stdout: "scripts/good.sh:1-1: comment: # Good.\n".to_owned(),
            stderr: unreadable.map(|line| format!("{line}\n")).concat(),
        }
    );
}

#[test]
fn a_script_marked_generated_is_skipped_however_it_ends() {
    let repository = repository(&[
        ("scripts/real.sh", "# Counted.\n"),
        (
            "scripts/made.sh",
            "#!/bin/sh\n# DO NOT EDIT\necho 'never closed\n",
        ),
    ]);

    assert_eq!(
        repository.run(&["list"]),
        listed(&["scripts/real.sh:1-1: comment: # Counted."])
    );
}
