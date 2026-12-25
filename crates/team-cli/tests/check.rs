#![cfg(test)]
#![cfg(unix)]

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const SENTENCE: &str = "A rule's home, the table or the symbol it names, exists.";

struct Checkout {
    dir: tempfile::TempDir,
}

impl Checkout {
    fn new(files: &[(&str, &str)]) -> Self {
        let dir = tempfile::tempdir().expect("a directory");
        let checkout = Self { dir };
        let status = Command::new("git")
            .arg("-C")
            .arg(checkout.path())
            .args(["init", "-q", "."])
            .status()
            .expect("git runs");
        assert!(status.success());
        for (path, text) in files {
            checkout.write(path, text);
        }
        checkout
    }

    fn path(&self) -> &Path {
        self.dir.path()
    }

    fn write(&self, path: &str, text: &str) {
        let at = self.path().join(path);
        std::fs::create_dir_all(at.parent().expect("a parent")).expect("directories");
        std::fs::write(at, text).expect("a file");
    }

    fn run(&self, words: &[&str]) -> Output {
        self.run_with_path(words, None)
    }

    fn run_with_path(&self, words: &[&str], path: Option<&Path>) -> Output {
        let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
        command
            .arg("check")
            .args(words)
            .env("HOME", self.path())
            .env("TEAM_LIB", self.path().join("bin/lib"))
            .env_remove("TEAM_HOME")
            .env_remove("XDG_RUNTIME_DIR");
        if let Some(path) = path {
            command.env("PATH", path);
        }
        command.output().expect("team runs")
    }
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn numbered(text: &str) -> String {
    text.lines()
        .map(|line| match line.split_once(".toml:") {
            Some((path, rest)) if rest.starts_with(|digit: char| digit.is_ascii_digit()) => {
                let after = rest.trim_start_matches(|digit: char| digit.is_ascii_digit());
                format!("{path}.toml:LINE{after}\n")
            }
            _ => format!("{line}\n"),
        })
        .collect()
}

fn lines_about(stdout: &str, id: &str) -> Vec<String> {
    numbered(stdout)
        .lines()
        .filter(|line| line.contains(&format!(": {id}: ")))
        .map(str::to_owned)
        .collect()
}

#[test]
fn a_checkout_with_none_of_the_registrys_files_is_refused_for_each_rules_home_and_test() {
    let checkout = Checkout::new(&[("README.md", "nothing here\n")]);
    let (code, out, err) = said(&checkout.run(&[]));
    assert_eq!((code, err.as_str()), (Some(1), ""));
    assert_eq!(
        lines_about(&out, "registry.home-exists"),
        [
            "crates/team-model/rules/registry.toml:LINE: registry.home-exists: its home's file crates/team-model/src/check.rs is not in the tree",
            "crates/team-model/rules/registry.toml:LINE: registry.home-exists: its test's file crates/team-model/tests/check.rs is not in the tree",
        ]
    );
    for line in out.lines() {
        let mut parts = line.splitn(4, ':');
        assert!(
            parts.next().is_some_and(|path| path.ends_with(".toml")),
            "{line}"
        );
        assert!(
            parts.next().is_some_and(|row| row.parse::<usize>().is_ok()),
            "{line}"
        );
    }
}

#[test]
fn a_file_that_holds_each_homes_symbol_is_not_refused_and_one_that_lacks_it_is() {
    let checkout = Checkout::new(&[
        (
            "crates/team-model/src/check.rs",
            "pub fn home_problem() {}\n",
        ),
        (
            "crates/team-model/tests/check.rs",
            "fn nothing_of_that_name() {}\n",
        ),
    ]);
    let (code, out, _) = said(&checkout.run(&["--rule", "registry.home-exists"]));
    assert_eq!(code, Some(1));
    assert_eq!(
        numbered(&out),
        format!(
            "registry.home-exists: {SENTENCE}\n  home: home_problem of crates/team-model/src/check.rs\n  test: a_rule_whose_home_table_file_or_symbol_is_missing_is_refused of crates/team-model/tests/check.rs\ncrates/team-model/rules/registry.toml:LINE: registry.home-exists: its test, crates/team-model/tests/check.rs, defines no a_rule_whose_home_table_file_or_symbol_is_missing_is_refused\n"
        )
    );
}

#[test]
fn two_toolkits_shipping_one_name_and_one_that_does_not_read_are_named_by_file_and_line() {
    let skill = "---\nname: same\n---\n";
    let checkout = Checkout::new(&[
        ("toolkits/a/skills/x/SKILL.md", skill),
        ("toolkits/b/skills/y/SKILL.md", skill),
        (
            "toolkits/b/.mcp.json",
            "{\n  \"mcpServers\": {\n    \"team\": {}\n  }\n}\n",
        ),
        ("toolkits/c/.mcp.json", "{ not json"),
    ]);
    let (code, out, err) = said(&checkout.run(&[]));
    assert_eq!((code, err.as_str()), (Some(1), ""));
    let found: Vec<String> = lines_about(&out, "toolkits.one-owner")
        .into_iter()
        .filter(|line| line.starts_with("toolkits/"))
        .collect();
    assert_eq!(found.len(), 3, "{found:?}");
    assert!(found[0].starts_with(
        "toolkits/c/.mcp.json:1: toolkits.one-owner: toolkit c's .mcp.json does not read: "
    ));
    assert_eq!(
        found[1],
        "toolkits/b/.mcp.json:3: toolkits.one-owner: toolkit b ships a server named team, which the launch adds itself, so the launch's would replace it"
    );
    assert_eq!(
        found[2],
        "toolkits/b/skills/y/SKILL.md:2: toolkits.one-owner: toolkit b ships the skill name same, which toolkit a ships too (toolkits/a/skills/x/SKILL.md:2), so one would replace the other"
    );
}

#[test]
fn a_citation_of_no_rule_and_a_line_in_other_words_are_named_by_file_and_line() {
    let checkout = Checkout::new(&[(
        "docs/a.md",
        &format!(
            "Intro\n[R:registry.nope] words\n[R:registry.home-exists] {SENTENCE}\n- [R:registry.home-exists] Other words.\nProse of [R:registry.home-exists] mid line.\n"
        ),
    )]);
    let (_, out, _) = said(&checkout.run(&["--root", &checkout.path().to_string_lossy()]));
    let cited: Vec<&str> = out
        .lines()
        .filter(|line| line.starts_with("docs/a.md:"))
        .collect();
    assert_eq!(
        cited,
        [
            "docs/a.md:2: registry.nope: a citation names no rule of the registry",
            &format!(
                "docs/a.md:4: registry.home-exists: a line stating the rule is not its sentence, \"{SENTENCE}\""
            ),
        ]
    );
}

#[test]
fn a_citation_in_a_code_span_or_a_fence_is_an_example_and_is_left_alone() {
    let checkout = Checkout::new(&[(
        "docs/a.md",
        "An example `[R:registry.nope]` here.\n\n```md\n[R:registry.nope] words\n```\n",
    )]);
    let (_, out, _) = said(&checkout.run(&[]));
    assert_eq!(
        out.lines().filter(|line| line.starts_with("docs/")).count(),
        0,
        "{out}"
    );
}

#[test]
fn an_ignored_markdown_file_is_not_read_and_an_untracked_one_is() {
    let checkout = Checkout::new(&[
        (".gitignore", "ignored.md\n"),
        ("ignored.md", "[R:registry.nope]\n"),
        ("untracked.md", "[R:registry.nope]\n"),
    ]);
    let (_, out, _) = said(&checkout.run(&[]));
    assert!(out.contains("untracked.md:1: registry.nope: "), "{out}");
    assert!(!out.contains("ignored.md:"), "{out}");
}

#[test]
fn a_rule_that_is_not_in_the_registry_and_a_malformed_line_exit_2() {
    let checkout = Checkout::new(&[]);
    assert_eq!(
        said(&checkout.run(&["--rule", "registry.nope"])),
        (
            Some(2),
            String::new(),
            "team check: no rule registry.nope\n".to_owned()
        )
    );
    assert_eq!(
        said(&checkout.run(&["--rule"])),
        (
            Some(2),
            String::new(),
            "team check: usage: team check [--root <dir>] [--rule <id> | --write]\n".to_owned()
        )
    );
}

#[test]
fn a_checked_root_is_read_for_its_problems_and_never_for_the_checks_settings() {
    let code = Checkout::new(&[]);
    let checked = Checkout::new(&[("bin/lib/worker-login/x", "")]);
    let (status, out, err) = said(&code.run(&["--root", &checked.path().to_string_lossy()]));
    assert_eq!((status, err.as_str()), (Some(1), ""));
    assert!(out.contains(": registry.home-exists: "), "{out}");
}

#[test]
fn a_root_that_is_no_directory_or_no_repository_is_refused_with_exit_1() {
    let checkout = Checkout::new(&[]);
    let missing: PathBuf = checkout.path().join("missing");
    let (code, out, err) = said(&checkout.run(&["--root", &missing.to_string_lossy()]));
    assert_eq!((code, out.as_str()), (Some(1), ""));
    assert_eq!(
        err,
        format!("team check: {} is not a directory\n", missing.display())
    );
    let loose = tempfile::tempdir().expect("a directory");
    let (code, out, err) = said(&checkout.run(&["--root", &loose.path().to_string_lossy()]));
    assert_eq!((code, out.as_str()), (Some(1), ""));
    assert!(err.starts_with("team check: git -C "), "{err}");
}

#[test]
fn git_that_does_not_answer_exits_75_naming_git() {
    let checkout = Checkout::new(&[]);
    let empty = tempfile::tempdir().expect("a directory");
    let (code, out, err) = said(&checkout.run_with_path(&[], Some(empty.path())));
    assert_eq!((code, out.as_str()), (Some(75), ""));
    assert!(err.starts_with("team check: could not start git"), "{err}");
}

#[test]
fn write_rewrites_the_generated_cells_of_the_doc_alone_and_a_second_run_leaves_its_bytes() {
    let doc = "# Doc\n\n<!-- data: machines -->\n\n| Machine | States | Today |\n| - | - | - |\n| Plan | Drafted, approved | `plan-approved` |\n| Ticket | Blocked | `bin/team-tickets` |\n\n<!-- /data: machines -->\n";
    let checkout = Checkout::new(&[("docs/rust-core.md", doc)]);
    let (code, out, err) = said(&checkout.run(&["--write"]));
    assert_eq!(code, Some(1));
    assert_eq!(err, "team check: wrote docs/rust-core.md\n");
    assert!(
        out.contains("docs/rust-core.md:0: doc.generated-columns: no table sits between markers named port-map-kinds\n"),
        "{out}"
    );
    let written = std::fs::read_to_string(checkout.path().join("docs/rust-core.md")).expect("doc");
    assert!(
        written.contains("| Plan | plan `drafted`, `approved`, `withdrawn`; version `approved`, `replaced`, `withdrawn` | `plan-approved` |\n"),
        "{written}"
    );
    assert!(written.contains("| Ticket | Blocked | `bin/team-tickets` |\n"));
    assert!(!out.contains("the States cell of Plan"), "{out}");
    let (_, again, quiet) = said(&checkout.run(&["--write"]));
    assert_eq!(quiet, "");
    assert_eq!(again, out);
    let after = std::fs::read_to_string(checkout.path().join("docs/rust-core.md")).expect("doc");
    assert_eq!(after, written);
}

#[test]
fn a_cell_that_differs_is_named_without_write_and_the_doc_is_not_touched() {
    let doc = "# Doc\n\n<!-- data: machines -->\n\n| Machine | States |\n| - | - |\n| Word | Logged |\n\n<!-- /data: machines -->\n";
    let checkout = Checkout::new(&[("docs/rust-core.md", doc)]);
    let (code, out, err) = said(&checkout.run(&[]));
    assert_eq!((code, err.as_str()), (Some(1), ""));
    assert!(
        out.contains("docs/rust-core.md:7: doc.generated-columns: the States cell of Word is Logged, and its table says `logged`, `deferred`, `voided`: run team check --write\n"),
        "{out}"
    );
    let after = std::fs::read_to_string(checkout.path().join("docs/rust-core.md")).expect("doc");
    assert_eq!(after, doc);
}

#[test]
fn a_doc_line_naming_the_task_that_added_a_thing_is_refused_by_file_and_line() {
    let doc = "# Doc\n\n## Ports\n\n- **The contract tests**: every operation.\n  T1's add: a path's state names a file.\n  A path's state names a directory.\n";
    let checkout = Checkout::new(&[("docs/rust-core.md", doc)]);
    let (code, out, err) = said(&checkout.run(&["--rule", "doc.no-attribution"]));
    assert_eq!((code, err.as_str()), (Some(1), ""));
    assert_eq!(
        out.lines()
            .filter(|line| line.starts_with("docs/"))
            .collect::<Vec<_>>(),
        [
            "docs/rust-core.md:6: doc.no-attribution: T1's add names the task or the done step that added a thing"
        ]
    );
}

#[test]
fn write_with_a_rule_is_a_malformed_command_line() {
    let checkout = Checkout::new(&[("README.md", "x\n")]);
    let (code, out, err) = said(&checkout.run(&["--write", "--rule", "doc.steps"]));
    assert_eq!((code, out.as_str()), (Some(2), ""));
    assert_eq!(
        err,
        "team check: usage: team check [--root <dir>] [--rule <id> | --write]\n"
    );
}
