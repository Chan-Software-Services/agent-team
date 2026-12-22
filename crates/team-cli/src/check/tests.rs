use std::ffi::OsString;

use team_model::check::Tree;

use super::*;

fn checkout(files: &[(&str, &str)]) -> (tempfile::TempDir, Checkout) {
    let dir = tempfile::tempdir().expect("a directory");
    for (path, text) in files {
        let at = dir.path().join(path);
        std::fs::create_dir_all(at.parent().expect("a parent")).expect("directories");
        std::fs::write(at, text).expect("a file");
    }
    let checkout = Checkout {
        root: dir.path().to_path_buf(),
        files: files.iter().map(|(path, _)| (*path).to_owned()).collect(),
    };
    (dir, checkout)
}

fn words(line: &[&str]) -> Vec<String> {
    line.iter().map(|word| (*word).to_owned()).collect()
}

#[test]
fn a_rust_symbol_is_found_by_the_comment_checks_resolver() {
    let (_dir, tree) = checkout(&[(
        "src/a.rs",
        "pub fn holds() {}\nstruct Shape;\nimpl Shape {\n    fn inside(&self) {}\n}\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn it_holds() {}\n}\n",
    )]);
    for symbol in ["holds", "Shape", "inside", "it_holds"] {
        assert!(tree.has_symbol("src/a.rs", symbol), "{symbol}");
    }
    assert!(!tree.has_symbol("src/a.rs", "missing"));
    assert!(!tree.has_symbol("src/gone.rs", "holds"));
}

#[test]
fn a_python_symbol_is_found_by_the_comment_checks_resolver() {
    let (_dir, tree) = checkout(&[(
        "bin/lib/a.py",
        "def holds():\n    pass\n\nclass Rules:\n    def inside(self):\n        pass\n",
    )]);
    for symbol in ["holds", "Rules", "inside", "Rules.inside"] {
        assert!(tree.has_symbol("bin/lib/a.py", symbol), "{symbol}");
    }
    assert!(!tree.has_symbol("bin/lib/a.py", "missing"));
}

#[test]
fn a_bash_function_is_found_by_its_parentheses_with_or_without_the_function_word() {
    let (_dir, tree) = checkout(&[
        (
            "bin/lib/a.sh",
            "# holds() is not a definition\nholds() {\n  :\n}\n  spaced () {\n  :\n}\nfunction keyword {\n  :\n}\nfunction both() {\n  :\n}\ncalled=$(holds)\nholds_not() { :; }\n",
        ),
        ("bin/team-thing", "#!/usr/bin/env bash\nrun_it() { :; }\n"),
    ]);
    for symbol in ["holds", "spaced", "both"] {
        assert!(tree.has_symbol("bin/lib/a.sh", symbol), "{symbol}");
    }
    assert!(!tree.has_symbol("bin/lib/a.sh", "keyword"));
    assert!(!tree.has_symbol("bin/lib/a.sh", "hold"));
    assert!(!tree.has_symbol("bin/lib/a.sh", "missing"));
    assert!(tree.has_symbol("bin/team-thing", "run_it"));
}

#[test]
fn a_jq_def_is_found_by_its_line_with_or_without_arguments() {
    let (_dir, tree) = checkout(&[(
        "bin/lib/a.jq",
        "def holds: 1;\ndef with_args(a; $b): a;\n  . as $x | def inner: 2; inner\n# def commented: 3\ndef holds_not: 4;\n  xdef glued: 5;\n",
    )]);
    for symbol in ["holds", "with_args", "inner", "holds_not"] {
        assert!(tree.has_symbol("bin/lib/a.jq", symbol), "{symbol}");
    }
    assert!(!tree.has_symbol("bin/lib/a.jq", "hold"));
    assert!(!tree.has_symbol("bin/lib/a.jq", "other"));
    assert!(!tree.has_symbol("bin/lib/a.jq", "glued"));
}

#[test]
fn a_bats_test_is_found_by_its_name_in_either_quote() {
    let (_dir, tree) = checkout(&[(
        "tests/a.bats",
        "@test \"a case that holds\" {\n  :\n}\n  @test 'another case' {\n  :\n}\n# @test \"commented\" {\n",
    )]);
    assert!(tree.has_symbol("tests/a.bats", "a case that holds"));
    assert!(tree.has_symbol("tests/a.bats", "another case"));
    assert!(!tree.has_symbol("tests/a.bats", "a case"));
    assert!(!tree.has_symbol("tests/a.bats", "commented"));
}

#[test]
fn a_file_of_no_known_form_defines_no_symbol_and_a_text_reads_only_a_file_there() {
    let (_dir, tree) = checkout(&[
        ("docs/a.md", "run_it() {\n"),
        ("bin/notes", "run_it() {\n"),
        ("bin/tool", "#!/usr/bin/env python3\nrun_it() {\n"),
        ("bin/plain", "#!/bin/sh\nrun_it() {\n"),
        ("lib/a.bash", "run_it() {\n"),
    ]);
    for path in ["docs/a.md", "bin/notes", "bin/tool", "bin/gone"] {
        assert!(!tree.has_symbol(path, "run_it"), "{path}");
    }
    for path in ["bin/plain", "lib/a.bash"] {
        assert!(tree.has_symbol(path, "run_it"), "{path}");
    }
    assert_eq!(tree.text("docs/a.md").as_deref(), Some("run_it() {\n"));
    assert_eq!(tree.text("docs/gone.md"), None);
}

#[test]
fn the_command_line_takes_each_of_root_and_rule_once_in_either_order() {
    let parsed = |line: &[&str]| asked(&words(line)).map(|asked| (asked.root, asked.rule));
    assert_eq!(parsed(&[]), Some((None, None)));
    assert_eq!(
        parsed(&["--root", "/r", "--rule", "a.b"]),
        Some((Some(PathBuf::from("/r")), Some("a.b".to_owned())))
    );
    assert_eq!(
        parsed(&["--rule", "a.b", "--root", "/r"]),
        Some((Some(PathBuf::from("/r")), Some("a.b".to_owned())))
    );
    let written = |line: &[&str]| asked(&words(line)).map(|asked| asked.write);
    assert_eq!(written(&["--write"]), Some(true));
    assert_eq!(written(&["--root", "/r", "--write"]), Some(true));
    assert_eq!(written(&["--write", "--root", "/r"]), Some(true));
    assert_eq!(written(&["--root", "/r"]), Some(false));
    for line in [
        &["--write", "--write"][..],
        &["--write", "--rule", "a.b"],
        &["--rule", "a.b", "--write"],
        &["--write", "extra"],
    ] {
        assert!(written(line).is_none(), "{line:?}");
    }
    for line in [
        &["--root"][..],
        &["--root", "/a", "--root", "/b"],
        &["--rule", "a.b", "--rule", "c.d"],
        &["--rule", ""],
        &["--list"],
        &["a.b"],
        &["--root", "/r", "extra"],
    ] {
        assert!(parsed(line).is_none(), "{line:?}");
    }
}

#[test]
fn a_command_line_that_is_malformed_prints_the_usage_and_exits_2() {
    let mut stdout = Vec::new();
    let mut stderr = Vec::new();
    let code = run(
        &Settings::default(),
        || panic!("no platform for a malformed line"),
        &[OsString::from("--bad")],
        &mut Out {
            stdout: &mut stdout,
            stderr: &mut stderr,
        },
    );
    assert_eq!(code, 2);
    assert!(stdout.is_empty());
    assert_eq!(
        String::from_utf8_lossy(&stderr),
        "team check: usage: team check [--root <dir>] [--rule <id> | --write]\n"
    );
}
