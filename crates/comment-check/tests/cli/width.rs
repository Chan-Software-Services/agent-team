use std::os::unix::fs::symlink;

use crate::support::{Repository, assert_cannot_run, broken, passed};

const TABLE: &str = "include = [\"crates/\"]\n\n[width]\ninclude = [\"bin/\", \"tests/\"]\nexclude = [\"tests/skipped/\"]\n";

const HAND: &str = "; rewrap it by hand, as comment-check width --fix rewraps no indented, directive, code-shaped, heading or docstring line";

fn repository(files: &[(&str, &str)]) -> Repository {
    let repository = Repository::empty();
    repository.write("comment-check.toml", TABLE);
    for (path, contents) in files {
        repository.write(path, contents);
    }
    repository
}

fn line_of(prefix: &str, width: usize) -> String {
    let mut line = String::from(prefix);
    while line.chars().count() < width {
        line.push_str("word ");
    }
    line.truncate(width);
    if line.ends_with(' ') {
        line.pop();
        line.push('x');
    }
    line
}

fn fill(file: &str) -> String {
    format!("; comment-check width --fix {file} rewraps it")
}

fn wide(width: usize) -> String {
    format!("{width} characters, over the 100 a comment line may hold")
}

fn cut_short(word: &str) -> String {
    format!("cut short mid-sentence: \"{word}\" from the next line fits on it")
}

#[test]
fn a_wide_prose_line_and_a_ragged_line_are_named_with_the_rewrap() {
    let repository = repository(&[(
        "bin/a.sh",
        &format!(
            "#!/usr/bin/env bash\n{}\n# tail.\ntrue\n{}\n# abcdefghijklm\n",
            line_of("# ", 101),
            line_of("# ", 80)
        ),
    )]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[
            &format!("bin/a.sh:2: {}{}", wide(101), fill("bin/a.sh")),
            &format!(
                "bin/a.sh:5: {}{}",
                cut_short("abcdefghijklm"),
                fill("bin/a.sh")
            ),
        ])
    );
}

#[test]
fn a_line_is_a_hundred_characters_not_bytes_and_a_hundred_and_one_is_wide() {
    let half = |letters: usize| format!("{} {}", "é".repeat(letters), "é".repeat(letters));
    let repository = repository(&[
        ("bin/ok.sh", &format!("# {}\n", half(48))),
        ("bin/over.sh", &format!("# {}\n", half(49))),
    ]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[&format!(
            "bin/over.sh:1: {}{}",
            wide(101),
            fill("bin/over.sh")
        )])
    );
}

#[test]
fn a_line_whose_next_word_reaches_94_is_named_and_95_is_not() {
    let repository = repository(&[
        (
            "bin/reaches.sh",
            &format!("{}\n# abcdefghijklm\n", line_of("# ", 80)),
        ),
        (
            "bin/over.sh",
            &format!("{}\n# abcdefghijklmn\n", line_of("# ", 80)),
        ),
    ]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[&format!(
            "bin/reaches.sh:1: {}{}",
            cut_short("abcdefghijklm"),
            fill("bin/reaches.sh")
        )])
    );
}

#[test]
fn a_line_that_cannot_be_rewrapped_is_named_to_be_rewrapped_by_hand() {
    let repository = repository(&[(
        "bin/b.sh",
        &format!(
            "#!/usr/bin/env bash\n{}\ntrue\n{}\ntrue\n{}\ntrue\n{}\ntrue\n{}\n# more\n",
            line_of("#     ", 101),
            line_of("# shellcheck disable=SC2034 ", 101),
            line_of("# run $(date) ", 101),
            line_of("# ---- ", 101),
            line_of("# - ", 101),
        ),
    )]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[
            &format!("bin/b.sh:2: {}{HAND}", wide(101)),
            &format!("bin/b.sh:4: {}{HAND}", wide(101)),
            &format!("bin/b.sh:6: {}{HAND}", wide(101)),
            &format!("bin/b.sh:8: {}{HAND}", wide(101)),
            &format!("bin/b.sh:10: {}{HAND}", wide(101)),
        ])
    );
}

#[test]
fn a_usage_block_a_list_and_a_new_sentence_after_a_short_line_are_not_named() {
    let repository = repository(&[(
        "bin/c.sh",
        "#!/usr/bin/env bash\n# Usage: tool [options]\n#   tool --a\n#   tool --b\ntrue\n# - one\n# - two\ntrue\n# a short line that ends here\n# Next sentence starts uppercase.\n",
    )]);

    assert_eq!(repository.run(&["width"]), passed());
}

#[test]
fn a_short_line_ending_in_an_open_word_before_an_uppercase_line_is_cut_short() {
    let repository = repository(&[
        ("bin/open.sh", "# the build fails or\n# Daniel reads it.\n"),
        (
            "bin/full.sh",
            &format!("{}\n# Daniel reads it.\n", line_of("# ", 95)),
        ),
    ]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[&format!(
            "bin/open.sh:1: {}{}",
            cut_short("Daniel"),
            fill("bin/open.sh")
        )])
    );
}

#[test]
fn one_long_word_is_not_wide_and_a_prose_line_starting_with_a_word_and_a_colon_is_prose() {
    let repository = repository(&[
        (
            "bin/word.sh",
            &format!("# https://example.invalid/{}\n", "a".repeat(100)),
        ),
        (
            "bin/null.sh",
            "# null: the field is missing when the build is cut and the\n# wording runs on\n",
        ),
    ]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[&format!(
            "bin/null.sh:1: {}{}",
            cut_short("wording"),
            fill("bin/null.sh")
        )])
    );
}

#[test]
fn the_shebang_and_a_hash_include_line_are_no_comment_lines() {
    let long_shebang = format!("#!/usr/bin/env bash {}", "-e ".repeat(40));
    let repository = repository(&[
        ("bin/shebang.sh", &format!("{long_shebang}\ntrue\n")),
        (
            "bin/include.sh",
            &format!("#include {}\n#!{}\n", "x ".repeat(60), "y ".repeat(60)),
        ),
    ]);

    assert_eq!(repository.run(&["width"]), passed());
}

#[test]
fn a_module_docstring_is_judged_by_hand_and_a_trailing_comment_or_a_string_line_is_not() {
    let source = format!(
        "\"\"\"Module doc.\n{}\nA short docstring line that is cut\nbefore the next one.\n\"\"\"\nimport os  {}\n{}\nTEXT = \"\"\"\n{}\n\"\"\"\n",
        line_of("", 105),
        line_of("# ", 105),
        line_of("# ", 105),
        line_of("# ", 105),
    );
    let repository = repository(&[("bin/lib/m.py", &source)]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[
            &format!("bin/lib/m.py:2: {}{HAND}", wide(105)),
            &format!("bin/lib/m.py:3: {}{HAND}", cut_short("before")),
            &format!("bin/lib/m.py:7: {}{}", wide(105), fill("bin/lib/m.py")),
        ])
    );
}

#[test]
fn a_python_usage_block_in_the_docstring_and_its_quotes_are_not_cut_short() {
    let repository = repository(&[(
        "bin/tool.py",
        "#!/usr/bin/env python3\n\"\"\"\nUsage:\n    tool --a\n    tool --b\n\"\"\"\n",
    )]);

    assert_eq!(repository.run(&["width"]), passed());
}

#[test]
fn an_indented_prose_paragraph_of_the_docstring_is_cut_short_and_its_deeper_usage_block_is_not() {
    let repository = repository(&[(
        "bin/tool.py",
        "#!/usr/bin/env python3\n\"\"\"Tool.\n    A prose line that is cut\n    before the next one.\n\n    Usage:\n        tool --a\n        tool --b\n\"\"\"\n",
    )]);

    assert_eq!(
        repository.run(&["width"]),
        broken(&[&format!("bin/tool.py:3: {}{HAND}", cut_short("before"))])
    );
}

#[test]
fn a_heredoc_body_is_skipped_in_each_form_and_a_comment_shaped_line_beside_it_is_not() {
    let wide_line = line_of("# ", 105);
    let source = format!(
        "#!/usr/bin/env bash\ncat <<EOF\n{wide_line}\nEOF\ncat <<'EOF'\n{wide_line}\nEOF\ncat <<\"EOF\"\n{wide_line}\nEOF\ncat <<\\EOF\n{wide_line}\nEOF\nif true; then\n\tcat <<-EOF\n\t{wide_line}\n\tEOF\nfi\ncat <<A; cat <<B\n{wide_line}\nA\n{wide_line}\nB\n{wide_line}\n"
    );
    let repository = repository(&[("bin/h.sh", &source)]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[&format!("bin/h.sh:24: {}{}", wide(105), fill("bin/h.sh"))])
    );
}

#[test]
fn an_opener_that_never_closes_and_a_here_string_skip_nothing() {
    let wide_line = line_of("# ", 105);
    let repository = repository(&[
        (
            "bin/open.sh",
            &format!("echo \"<<EOF\"\n{wide_line}\nx=$((1<<3))\n{wide_line}\n"),
        ),
        (
            "bin/string.sh",
            &format!("cat <<<EOF\n{wide_line}\nEOF\ny=$((1<<n))\n{wide_line}\n"),
        ),
    ]);

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&[
            &format!("bin/open.sh:2: {}{}", wide(105), fill("bin/open.sh")),
            &format!("bin/open.sh:4: {}{}", wide(105), fill("bin/open.sh")),
            &format!("bin/string.sh:2: {}{}", wide(105), fill("bin/string.sh")),
            &format!("bin/string.sh:5: {}{}", wide(105), fill("bin/string.sh")),
        ])
    );
}

#[test]
fn a_comment_shaped_line_in_a_multi_line_quoted_string_is_judged() {
    let repository = repository(&[(
        "bin/q.sh",
        &format!("jq '\n{}\n.a' <in\n", line_of("# ", 105)),
    )]);

    assert_eq!(
        repository.run(&["width"]),
        broken(&[&format!("bin/q.sh:2: {}{}", wide(105), fill("bin/q.sh"))])
    );
}

#[test]
fn only_shell_python_jq_and_awk_files_are_read_and_a_symlink_is_not() {
    let line = line_of("# ", 105);
    let repository = repository(&[
        ("bin/by-name.bats", &format!("{line}\n")),
        ("bin/by-shebang", &format!("#!/bin/sh\n{line}\n")),
        (
            "bin/py-shebang",
            &format!("#!/usr/bin/env python3\n{line}\n"),
        ),
        ("bin/a.py", &format!("{line}\n")),
        ("bin/a.jq", &format!("{line}\n")),
        ("bin/a.awk", &format!("{line}\n")),
        ("bin/notes.txt", &format!("{line}\n")),
        ("bin/data", &format!("{line}\n")),
        ("bin/node-tool", &format!("#!/usr/bin/env node\n{line}\n")),
        ("tests/real.txt", &format!("{line}\n")),
    ]);
    symlink("../tests/real.txt", repository.path("bin/link.sh")).expect("make a link");

    let run = repository.run(&["width"]);

    let named: Vec<String> = [
        "bin/a.awk",
        "bin/a.jq",
        "bin/a.py",
        "bin/by-name.bats",
        "bin/by-shebang",
        "bin/py-shebang",
    ]
    .iter()
    .map(|file| {
        let number = if file.ends_with("shebang") { 2 } else { 1 };
        format!("{file}:{number}: {}{}", wide(105), fill(file))
    })
    .collect();
    let named: Vec<&str> = named.iter().map(String::as_str).collect();
    assert_eq!(run, broken(&named));
}

#[test]
fn a_file_that_is_not_utf8_is_named() {
    let repository = repository(&[]);
    std::fs::create_dir_all(repository.path("bin")).expect("create bin");
    std::fs::write(repository.path("bin/bad.sh"), b"# caf\xe9\n").expect("write a file");
    std::fs::write(repository.path("bin/blob"), b"\xff\xfe\n").expect("write a file");

    let run = repository.run(&["width"]);

    assert_eq!(
        run,
        broken(&["bin/bad.sh: not UTF-8, so its comment lines cannot be judged"])
    );
}

#[test]
fn paths_name_the_files_judged_and_a_path_outside_the_table_is_skipped() {
    let line = line_of("# ", 105);
    let repository = repository(&[
        ("bin/a.sh", &format!("{line}\n")),
        ("bin/b.sh", &format!("{line}\n")),
        ("crates/x.sh", &format!("{line}\n")),
        ("tests/skipped/y.sh", &format!("{line}\n")),
    ]);

    assert_eq!(
        repository.run(&["width", "bin/a.sh"]),
        broken(&[&format!("bin/a.sh:1: {}{}", wide(105), fill("bin/a.sh"))])
    );
    assert_eq!(
        repository.run(&["width", "crates/x.sh", "tests/skipped"]),
        passed()
    );
    assert_eq!(repository.run(&["width", "bin"]).stdout.lines().count(), 2);
    assert_cannot_run(
        &repository.run(&["width", "nowhere.sh"]),
        "`nowhere.sh` is no file or directory of the repository",
    );
}

#[test]
fn staged_judges_the_index_copy_whatever_the_working_tree_holds() {
    let line = line_of("# ", 105);
    let repository = repository(&[
        ("bin/a.sh", "# clean.\n"),
        ("bin/b.sh", "# clean.\n"),
        ("bin/gone.sh", &format!("{line}\n")),
    ]);
    repository.commit();
    assert_eq!(repository.run(&["width", "--staged"]), passed());

    repository.write("bin/a.sh", &format!("true\n{line}\n"));
    repository.git(&["add", "bin/a.sh"]);
    repository.write("bin/a.sh", "# clean again.\n");
    repository.write("bin/b.sh", &format!("{line}\n"));
    repository.git(&["rm", "--quiet", "bin/gone.sh"]);
    repository.write("crates/new.sh", &format!("{line}\n"));
    repository.git(&["add", "crates/new.sh"]);

    let run = repository.run(&["width", "--staged"]);

    assert_eq!(
        run,
        broken(&[&format!("bin/a.sh:2: {}{}", wide(105), fill("bin/a.sh"))])
    );
}

#[test]
fn staged_takes_no_path() {
    let repository = repository(&[("bin/a.sh", "# clean.\n")]);

    let run = repository.run(&["width", "--staged", "bin/a.sh"]);

    assert_eq!(run.code, 2, "{run:?}");
}

fn repository_with_a_base() -> Repository {
    let repository = repository(&[
        ("bin/a.sh", "# clean.\n"),
        ("tests/b.sh", "# clean.\n"),
        ("bin/vendor/old.sh", "# clean.\n"),
    ]);
    repository.commit();
    repository.git(&["tag", "base"]);
    repository
}

#[test]
fn an_include_removed_and_an_exclude_added_over_an_existing_file_are_refused() {
    let repository = repository_with_a_base();
    let refused = |file: &str| {
        format!(
            "{file}: the [width] table at base covers it and this one does not; a file the base held stays held"
        )
    };

    repository.write(
        "comment-check.toml",
        "include = [\"crates/\"]\n\n[width]\ninclude = [\"bin/\"]\n",
    );
    assert_eq!(repository.run(&["width"]), passed());
    assert_eq!(
        repository.run(&["width", "--base", "base"]),
        broken(&[&refused("tests/b.sh")])
    );

    repository.write(
        "comment-check.toml",
        "include = [\"crates/\"]\n\n[width]\ninclude = [\"bin/\", \"tests/\"]\nexclude = [\"bin/vendor/\", \"tests/skipped/\"]\n",
    );
    assert_eq!(
        repository.run(&["width", "--base", "base"]),
        broken(&[&refused("bin/vendor/old.sh")])
    );
}

#[test]
fn a_new_file_under_a_new_exclude_a_deleted_file_and_a_base_without_a_table_pass() {
    let repository = repository_with_a_base();
    repository.write(
        "comment-check.toml",
        "include = [\"crates/\"]\n\n[width]\ninclude = [\"bin/\"]\nexclude = [\"bin/vendor/\", \"bin/fresh/\"]\n",
    );
    repository.write("bin/fresh/new.sh", &format!("{}\n", line_of("# ", 105)));
    std::fs::remove_file(repository.path("tests/b.sh")).expect("delete a file");
    repository.git(&["rm", "--quiet", "--cached", "bin/vendor/old.sh"]);
    std::fs::remove_file(repository.path("bin/vendor/old.sh")).expect("delete a file");

    assert_eq!(repository.run(&["width", "--base", "base"]), passed());

    let bare = Repository::empty();
    bare.write("comment-check.toml", "include = [\"crates/\"]\n");
    bare.write("bin/a.sh", "# clean.\n");
    bare.commit();
    bare.git(&["tag", "base"]);
    bare.write("comment-check.toml", TABLE);
    assert_eq!(bare.run(&["width", "--base", "base"]), passed());
}

#[test]
fn an_unknown_base_is_an_error_that_says_to_fetch_it() {
    let repository = repository_with_a_base();

    let run = repository.run(&["width", "--base", "nowhere"]);

    assert_cannot_run(&run, "cannot resolve the base `nowhere`; fetch it");
}

#[test]
fn no_width_table_is_an_error() {
    let repository = Repository::empty();
    repository.write("comment-check.toml", "include = [\"crates/\"]\n");

    let run = repository.run(&["width"]);

    assert_cannot_run(
        &run,
        "comment-check.toml has no [width] table; add one naming the paths to hold to the width",
    );
}

#[test]
fn a_width_table_that_cannot_be_obeyed_is_refused_with_the_reason() {
    for (table, why) in [
        ("include = [\"bin/\"]\nskip = []\n", "unknown field `skip`"),
        ("exclude = [\"bin/\"]\n", "missing field `include`"),
        (
            "include = [\"bin/*.sh\"]\n",
            "[width] include: `bin/*.sh` is a glob",
        ),
        (
            "include = [\"bin/\"]\nexclude = [\"bin/x?\"]\n",
            "[width] exclude: `bin/x?` is a glob",
        ),
        (
            "include = [\"bin\"]\n",
            "[width] include: `bin` is a directory; end it with `/`",
        ),
        (
            "include = [\"../bin/\"]\n",
            "[width] include: `../bin/` holds a `..` segment",
        ),
    ] {
        let repository = repository(&[("bin/a.sh", "# clean.\n")]);
        repository.write(
            "comment-check.toml",
            &format!("include = [\"crates/\"]\n\n[width]\n{table}"),
        );

        let run = repository.run(&["width"]);

        assert_cannot_run(&run, why);
    }
}

#[test]
fn the_other_commands_ignore_the_width_table() {
    let repository = Repository::empty();
    repository.write(
        "comment-check.toml",
        "include = [\"src/\"]\n\n[width]\ninclude = [\"src/\"]\n",
    );
    repository.write("src/lib.rs", "fn a() {}\n");
    repository.write(
        "comment-check-baseline.json",
        &crate::support::baseline_of(&[]),
    );

    assert_eq!(repository.run(&["check"]), passed());
    assert_eq!(repository.run(&["list"]).stdout, "");
    assert_eq!(repository.run(&["baseline"]), passed());
}

#[test]
fn the_help_gives_the_rule_in_one_place() {
    let repository = repository(&[]);

    let run = repository.run(&["width", "--help"]);

    assert_eq!(run.code, 0, "{run:?}");
    for part in [
        "100 characters",
        "94 characters",
        "[width]",
        "heredoc",
        "stands alone",
        "--fix",
        "docstring",
    ] {
        assert!(run.stdout.contains(part), "no {part:?} in {}", run.stdout);
    }
}

#[test]
fn the_check_help_says_what_a_shell_file_is_and_what_is_exempt_there() {
    let repository = repository(&[]);

    let run = repository.run(&["check", "--help"]);

    assert_eq!(run.code, 0, "{run:?}");
    for part in [
        "A shell file is one named .sh or .bash, or one with no extension whose #! line names sh or bash.",
        "A .bats file is not one.",
        "never a # in a\nstring, a word or an expansion.\nNone is counted in a here-document's body, not one in a $( ) or backticks there, which bash runs.",
        "Exempt there are the #! line, the license header (the file's first comment, with no code before it,\nnaming an SPDX license or starting with Copyright)",
        "ShellCheck directive",
        "disable=, enable=, source=, source-path=, shell=, external-sources= or extended-analysis=",
        "any\nwords after the directive on its line included",
        "a shell file with a quote, a parenthesis, a\nhere-document or a case left open among them.",
        "Some bash is refused too: a ${ command; }, a here-document's word with an unquoted $( or backtick,\na ${ } that holds a blank or an operator or a $' ' that holds a backslash, a here-document whose\nsubstitution, a $( ), a <( ), a >( ) or backticks, closes before its body, and an esac after a | in\na case pattern with no ( before it.\nSo are backticks that hold a backslash, and those whose first closing backtick is in a quote or a\nhere-document's body: write $( ) in place of the backticks.\nSo is a substitution between single quotes, or a $' ' escape that can write one, in arithmetic, a\nsubscript or a ${ } that takes no pattern, where bash may run it.\nRewrite the line it names, or name the file in exclude.",
    ] {
        assert!(run.stdout.contains(part), "no {part:?} in {}", run.stdout);
    }
    for command in ["list", "baseline"] {
        let run = repository.run(&[command, "--help"]);

        assert_eq!(run.code, 0, "{run:?}");
        assert!(run.stdout.contains("comment-check check --help"), "{run:?}");
    }
}
