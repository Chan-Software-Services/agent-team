use std::os::unix::fs::PermissionsExt;

use crate::support::{Repository, assert_cannot_run, passed};

const TABLE: &str = "include = [\"crates/\"]\n\n[width]\ninclude = [\"bin/\", \"tests/\"]\n";

const HAND: &str = "; rewrap it by hand, as comment-check width --fix rewraps no indented, directive, code-shaped, heading or docstring line";

fn repository(files: &[(&str, &str)]) -> Repository {
    let repository = Repository::empty();
    repository.write("comment-check.toml", TABLE);
    for (path, contents) in files {
        repository.write(path, contents);
    }
    repository
}

fn word(number: usize) -> String {
    format!("w{number:08}")
}

fn words(first: usize, count: usize) -> String {
    (first..first + count)
        .map(word)
        .collect::<Vec<_>>()
        .join(" ")
}

fn stream(text: &str) -> Vec<&str> {
    text.split_whitespace()
        .filter(|found| *found != "#" && *found != "//")
        .collect()
}

fn code_lines(text: &str) -> Vec<&str> {
    text.split_inclusive('\n')
        .filter(|line| !line.trim_start().starts_with('#'))
        .collect()
}

fn widest(text: &str) -> usize {
    text.lines()
        .map(|line| line.chars().count())
        .max()
        .unwrap_or(0)
}

fn rewrapped(path: &str, before: &str) -> String {
    let repository = repository(&[(path, before)]);

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run, passed(), "--fix left something for {path}");
    let after = repository.read(path);
    assert_eq!(stream(before), stream(&after), "a word moved in {path}");
    assert_eq!(
        code_lines(before),
        code_lines(&after),
        "a code line changed"
    );
    assert!(widest(&after) <= 100, "{after}");
    assert_eq!(repository.run(&["width"]), passed());
    let again = repository.run(&["width", "--fix"]);
    assert_eq!(again, passed());
    assert_eq!(
        repository.read(path),
        after,
        "a second --fix changed {path}"
    );
    after
}

#[test]
fn a_wide_line_is_filled_greedily_to_a_hundred_and_what_follows_is_untouched() {
    let before = format!(
        "#!/usr/bin/env bash\nset -e\n# {}\ntrue\n# kept\n",
        words(1, 11)
    );

    let after = rewrapped("bin/a.sh", &before);

    assert_eq!(
        after,
        format!(
            "#!/usr/bin/env bash\nset -e\n# {}\n# {}\ntrue\n# kept\n",
            words(1, 9),
            words(10, 2)
        )
    );
}

#[test]
fn a_ragged_block_is_filled_to_a_hundred() {
    let mut before = String::from("#!/usr/bin/env bash\n");
    for first in (0..60).step_by(3) {
        before.push_str(&format!("# {}\n", words(first, 3)));
    }
    before.push_str("true\n");

    let after = rewrapped("bin/b.sh", &before);

    let lines: Vec<&str> = after.lines().collect();
    assert_eq!(lines.first(), Some(&"#!/usr/bin/env bash"));
    assert_eq!(lines.last(), Some(&"true"));
    assert_eq!(lines.len(), 2 + 7);
    assert!(
        lines
            .iter()
            .skip(1)
            .take(5)
            .all(|line| line.chars().count() > 90)
    );
}

#[test]
fn a_run_is_joined_across_an_uppercase_line_after_a_full_line_and_after_an_open_word() {
    let full = format!("# {}", words(1, 9));
    let before = format!(
        "{full} more\n# Daniel reads it\n# and so on {}\n#\n# {} the\n# CI runs it\n# {}\n",
        words(20, 1),
        words(30, 3),
        words(50, 11)
    );

    let after = rewrapped("bin/c.sh", &before);

    assert!(after.contains("Daniel"), "{after}");
    assert!(
        !after.lines().any(|line| line == "# Daniel reads it"),
        "{after}"
    );
    assert!(!after.lines().any(|line| line == "# CI runs it"), "{after}");
}

#[test]
fn a_word_too_long_for_a_line_stands_alone_on_its_own() {
    let long = "x".repeat(120);
    let before = format!("# {} {} {}\n# tail of it\n", words(1, 3), long, words(4, 3));
    let repository = repository(&[("bin/d.sh", &before)]);

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run, passed());
    assert_eq!(
        repository.read("bin/d.sh"),
        format!(
            "# {}\n# {}\n# {} tail of it\n",
            words(1, 3),
            long,
            words(4, 3)
        )
    );
    let again = repository.run(&["width", "--fix"]);
    assert_eq!(again, passed());
}

#[test]
fn each_kind_of_file_with_a_comment_line_is_rewrapped_and_a_python_docstring_is_not() {
    let wide = format!("# {}\n", words(1, 12));
    let python = format!(
        "\"\"\"{}\n{}\n\"\"\"\n{wide}x = 1\n",
        words(100, 12),
        words(120, 3)
    );
    let repository = repository(&[
        ("bin/a.sh", &wide),
        ("bin/a.py", &python),
        ("bin/a.jq", &wide),
        ("bin/a.awk", &wide),
        ("bin/by-shebang", &format!("#!/bin/bash\n{wide}")),
        ("tests/a.bats", &wide),
    ]);

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run.code, 1, "{run:?}");
    assert_eq!(
        run.stdout,
        format!("bin/a.py:1: 122 characters, over the 100 a comment line may hold{HAND}\n")
    );
    let snapshot: Vec<String> = [
        "bin/a.sh",
        "bin/a.py",
        "bin/a.jq",
        "bin/a.awk",
        "bin/by-shebang",
        "tests/a.bats",
    ]
    .iter()
    .map(|path| repository.read(path))
    .collect();
    assert_eq!(repository.run(&["width", "--fix"]), run);
    let again: Vec<String> = [
        "bin/a.sh",
        "bin/a.py",
        "bin/a.jq",
        "bin/a.awk",
        "bin/by-shebang",
        "tests/a.bats",
    ]
    .iter()
    .map(|path| repository.read(path))
    .collect();
    assert_eq!(snapshot, again, "a second --fix changed a file");
    let docstring_kept = repository
        .read("bin/a.py")
        .starts_with(&format!("\"\"\"{}\n", words(100, 12)));
    assert!(docstring_kept);
    for path in ["bin/a.sh", "bin/a.jq", "bin/a.awk", "tests/a.bats"] {
        assert_eq!(
            repository.read(path),
            format!("# {}\n# {}\n", words(1, 9), words(10, 3)),
            "{path}"
        );
    }
    assert!(repository.read("bin/a.py").contains(&format!(
        "# {}\n# {}\nx = 1\n",
        words(1, 9),
        words(10, 3)
    )));
}

#[test]
fn every_run_left_for_hand_is_untouched_and_printed_and_the_exit_is_one() {
    let long = |prefix: &str| format!("{prefix}{}\n", words(1, 11));
    let before = format!(
        "#!/usr/bin/env bash\n{}true\n{}true\n{}true\n{}true\n{}true\n",
        long("#     "),
        long("# shellcheck disable=SC2034 "),
        long("# run $(date) "),
        long("# ---- "),
        long("# - "),
    );
    let repository = repository(&[("bin/hand.sh", &before)]);

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run.code, 1, "{run:?}");
    assert_eq!(repository.read("bin/hand.sh"), before);
    let lines: Vec<&str> = run.stdout.lines().collect();
    assert_eq!(lines.len(), 5, "{run:?}");
    for (line, number) in lines.iter().zip([2, 4, 6, 8, 10]) {
        assert!(
            line.starts_with(&format!("bin/hand.sh:{number}: ")) && line.ends_with(HAND),
            "{line}"
        );
    }
}

#[test]
fn a_run_whose_rewrap_would_start_a_line_that_stands_alone_is_left_for_hand() {
    let head = words(1, 9);
    let line = format!("# {head} abcdefg - {}\n", words(20, 2));
    let repository = repository(&[("bin/e.sh", &line)]);

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run.code, 1, "{run:?}");
    assert_eq!(repository.read("bin/e.sh"), line);
    assert!(run.stdout.contains("bin/e.sh:1: "));
}

#[test]
fn a_run_whose_rewrap_would_stop_mid_sentence_before_a_line_that_stands_alone_is_left_for_hand() {
    let wide = format!("# {}\n", words(1, 11));
    let ragged = format!("# {}\n# {}\n", words(1, 2), words(3, 1));
    let files = [
        ("bin/code.sh", format!("{wide}# run $(date)\n")),
        (
            "bin/directive.sh",
            format!("{wide}# shellcheck shell=bash\n"),
        ),
        ("bin/heading.sh", format!("{wide}# ---- Setup\n")),
        ("bin/ragged.sh", format!("{ragged}# a=b\n")),
    ];
    let repository = repository(
        &files
            .iter()
            .map(|(path, before)| (*path, before.as_str()))
            .collect::<Vec<_>>(),
    );

    let run = repository.run(&["width", "--fix"]);

    let over = "111 characters, over the 100 a comment line may hold";
    let short = "cut short mid-sentence: \"w00000003\" from the next line fits on it";
    assert_eq!(run.code, 1, "{run:?}");
    assert_eq!(
        run.stdout,
        format!(
            "bin/code.sh:1: {over}{HAND}\n\
             bin/directive.sh:1: {over}{HAND}\n\
             bin/heading.sh:1: {over}{HAND}\n\
             bin/ragged.sh:1: {short}{HAND}\n"
        )
    );
    for (path, before) in &files {
        assert_eq!(repository.read(path), *before, "{path}");
    }
    assert_eq!(repository.run(&["width"]), run);
}

#[test]
fn a_run_before_a_line_that_stands_alone_is_rewrapped_when_no_line_is_left_cut_short() {
    let wide = format!("# {}", words(1, 11));
    let filled = format!("# {}\n# {}", words(1, 9), words(10, 2));
    let long_rule = "-".repeat(80);
    for (path, after_it) in [
        ("bin/code-below.sh", "true\n".to_owned()),
        ("bin/blank-between.sh", "\n# a=b\n".to_owned()),
        ("bin/other-indent.sh", "  # a=b\n".to_owned()),
        ("bin/no-room-for-its-word.sh", format!("# {long_rule}\n")),
    ] {
        let after = rewrapped(path, &format!("{wide}\n{after_it}"));

        assert_eq!(after, format!("{filled}\n{after_it}"), "{path}");
    }

    let after = rewrapped("bin/sentence.sh", &format!("{wide}.\n# a=b\n"));

    assert_eq!(after, format!("{filled}.\n# a=b\n"));
}

#[test]
fn the_files_mode_its_line_endings_and_its_missing_last_newline_are_kept() {
    let before = format!(
        "#!/usr/bin/env bash\r\n# {}\r\ntrue\r\n# {} end",
        words(1, 11),
        words(30, 10)
    );
    let repository = repository(&[("bin/f.sh", &before)]);
    let path = repository.path("bin/f.sh");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o751)).expect("chmod");

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run, passed());
    assert_eq!(
        repository.read("bin/f.sh"),
        format!(
            "#!/usr/bin/env bash\r\n# {}\r\n# {}\r\ntrue\r\n# {}\r\n# {} end",
            words(1, 9),
            words(10, 2),
            words(30, 9),
            words(39, 1)
        )
    );
    let mode = std::fs::metadata(&path)
        .expect("metadata")
        .permissions()
        .mode();
    assert_eq!(mode & 0o777, 0o751);
    let entries: Vec<String> = std::fs::read_dir(repository.path("bin"))
        .expect("read bin")
        .map(|entry| {
            entry
                .expect("entry")
                .file_name()
                .to_string_lossy()
                .into_owned()
        })
        .collect();
    assert_eq!(entries, ["f.sh"], "a draft was left");
}

#[test]
fn a_file_with_no_finding_is_not_written() {
    let before = format!("# {}\ntrue\n", words(1, 9));
    let repository = repository(&[("bin/g.sh", &before)]);
    let path = repository.path("bin/g.sh");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o444)).expect("chmod");
    let modified = std::fs::metadata(&path)
        .expect("metadata")
        .modified()
        .expect("mtime");

    let run = repository.run(&["width", "--fix"]);

    assert_eq!(run, passed());
    let after = std::fs::metadata(&path)
        .expect("metadata")
        .modified()
        .expect("mtime");
    assert_eq!(modified, after);
    assert_eq!(repository.read("bin/g.sh"), before);
}

#[test]
fn paths_limit_what_is_rewrapped() {
    let wide = format!("# {}\n", words(1, 11));
    let repository = repository(&[
        ("bin/in/a.sh", &wide),
        ("bin/out/b.sh", &wide),
        ("elsewhere/c.sh", &wide),
    ]);

    let run = repository.run(&["width", "--fix", "bin/in"]);

    assert_eq!(run, passed());
    assert_ne!(repository.read("bin/in/a.sh"), wide);
    assert_eq!(repository.read("bin/out/b.sh"), wide);
    assert_eq!(repository.read("elsewhere/c.sh"), wide);
    let rest = repository.run(&["width"]);
    assert_eq!(rest.code, 1, "{rest:?}");
    assert!(rest.stdout.starts_with("bin/out/b.sh:1: "), "{rest:?}");
}

#[test]
fn fix_takes_neither_staged_nor_base() {
    let repository = repository(&[("bin/a.sh", "# a\n")]);
    repository.commit();

    for arguments in [
        &["width", "--fix", "--staged"][..],
        &["width", "--fix", "--base", "HEAD"],
    ] {
        let run = repository.run(arguments);

        assert_eq!((run.code, run.stdout.as_str()), (2, ""), "{run:?}");
        assert!(run.stderr.contains("cannot be used with"), "{run:?}");
    }
}

#[test]
fn fix_without_a_width_table_is_an_error() {
    let repository = Repository::empty();
    repository.write("comment-check.toml", "include = [\"crates/\"]\n");

    let run = repository.run(&["width", "--fix"]);

    assert_cannot_run(&run, "has no [width] table");
}

#[test]
fn a_clean_tree_is_left_alone() {
    let before = format!("# {}\n", words(1, 9));
    let repository = repository(&[("bin/ok.sh", &before)]);

    assert_eq!(repository.run(&["width", "--fix"]), passed());
    assert_eq!(repository.read("bin/ok.sh"), before);
}
