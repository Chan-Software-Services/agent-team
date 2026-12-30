#![cfg(test)]
#![cfg(unix)]

use std::path::PathBuf;
use std::process::{Command, Output};

const REGISTRY: &str = r#"[alpha]
repo = "owner/alpha"
path = "projects/alpha"
base = "main"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
local_checks = ["make check"]
changed_tests = "run the tests"
branch_ci = "ci.yml"
kept_pictures = "docs/pictures"
task_dir = ".scratch/task"
docs = ["AGENTS.md"]
toolkits = ["browser"]
visibility = "private"
confine = "on"
design_watch = true

[alpha.pool]
provider = "treehouse"
lease = "scripts/lease.sh"
return = "scripts/return.sh"
slots = [".treehouse/alpha/1/alpha", ".treehouse/alpha/2/alpha"]

[alpha.stack]
compose = "scripts/compose.sh"
seed = "scripts/seed.sh"
log_services = ["backend"]
images = ["alpha/backend"]
legacy_images = ["nm-[0-9]+-(backend|frontend)"]
legacy_gate = "nm-[0-9]+"

[[alpha.uptime]]
name = "site"
url = "https://alpha.example.com/"
expect = "Alpha"

[[alpha.uptime]]
name = "local"
url = "http://127.0.0.1:8080/health"
expect = "ok"

[beta]
repo = "owner/beta"
path = "beta"
base = "dev"
delivery = "no-mistakes"
merge_method = "merge"
required_checks = []
task_dir = ".scratch/task"
docs = []
toolkits = []

[beta.pool]
provider = "git"
slots = ["beta/.claude/worktrees/1"]
"#;

struct Fixture {
    root: tempfile::TempDir,
}

impl Fixture {
    fn new(registry: Option<&str>) -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        std::fs::create_dir_all(root.path().join("records")).expect("dir");
        std::fs::create_dir_all(root.path().join("user")).expect("dir");
        if let Some(text) = registry {
            std::fs::write(root.path().join("records/projects.toml"), text).expect("registry");
        }
        Self { root }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    fn run(&self, words: &[&str]) -> Output {
        Command::new(env!("CARGO_BIN_EXE_team"))
            .arg("project")
            .args(words)
            .env("HOME", self.path("user"))
            .env("TEAM_HOME", self.path("records"))
            .env_remove("XDG_RUNTIME_DIR")
            .output()
            .expect("team runs")
    }
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

#[test]
fn list_prints_the_names_in_file_order() {
    let fixture = Fixture::new(Some(REGISTRY));
    assert_eq!(
        said(&fixture.run(&["--list"])),
        (Some(0), "alpha\nbeta\n".into(), String::new())
    );
}

#[test]
fn a_project_prints_as_json_with_its_rooted_paths_and_a_key_prints_bare_or_as_json() {
    let fixture = Fixture::new(Some(REGISTRY));
    let home = fixture.path("user");
    let (code, out, _) = said(&fixture.run(&["beta"]));
    assert_eq!(code, Some(0));
    assert!(
        out.starts_with("{\n  \"repo\": \"owner/beta\",\n  \"path\": \""),
        "{out}"
    );
    assert!(
        out.contains(&format!("\"path\": \"{}/beta\"", home.display())),
        "{out}"
    );
    assert!(out.ends_with("}\n"));
    assert_eq!(
        said(&fixture.run(&["alpha", "pool.provider"])),
        (Some(0), "treehouse\n".into(), String::new())
    );
    assert_eq!(
        said(&fixture.run(&["alpha", "design_watch"])),
        (Some(0), "true\n".into(), String::new())
    );
    assert_eq!(
        said(&fixture.run(&["alpha", "required_checks"])),
        (Some(0), "[\n  \"test\"\n]\n".into(), String::new())
    );
}

#[test]
fn kept_pictures_prints_the_directory_or_an_empty_line_and_check_refuses_a_bad_one() {
    let fixture = Fixture::new(Some(REGISTRY));
    assert_eq!(
        said(&fixture.run(&["alpha", "kept_pictures"])),
        (Some(0), "docs/pictures\n".into(), String::new())
    );
    assert_eq!(
        said(&fixture.run(&["beta", "kept_pictures"])),
        (Some(0), "\n".into(), String::new())
    );
    let (_, whole, _) = said(&fixture.run(&["beta"]));
    assert!(
        whole.contains("  \"branch_ci\": \"\",\n  \"kept_pictures\": \"\",\n"),
        "{whole}"
    );
    let bad = Fixture::new(Some(
        &REGISTRY.replace("\"docs/pictures\"", "\"docs/pictures/\""),
    ));
    let line = "alpha.kept_pictures: must be a directory's path from the repository's root, with no / at its end and no empty or . part";
    for words in [&["--check"][..], &["beta", "base"]] {
        let (code, _, refusal) = said(&bad.run(words));
        assert_eq!(code, Some(1), "{words:?}");
        assert!(refusal.contains(line), "{words:?}: {refusal}");
    }
    let (_, help, _) = said(&fixture.run(&["--help=full"]));
    let at = |key: &str| {
        help.find(&format!("\n  {key} "))
            .unwrap_or_else(|| panic!("the help lists no {key}"))
    };
    assert!(at("branch_ci") < at("kept_pictures") && at("kept_pictures") < at("uptime"));
}

#[test]
fn find_prints_each_project_that_holds_the_value_and_refuses_a_key_no_project_has() {
    let fixture = Fixture::new(Some(REGISTRY));
    assert_eq!(
        said(&fixture.run(&["--find", "repo", "OWNER/BETA"])),
        (Some(0), "beta\n".into(), String::new())
    );
    assert_eq!(
        said(&fixture.run(&["--find", "delivery", "merge"])),
        (Some(0), String::new(), String::new())
    );
    assert_eq!(
        said(&fixture.run(&["--find", "nothing", "x"])),
        (
            Some(1),
            String::new(),
            "team project: no project has a key 'nothing'\n".into()
        )
    );
}

#[test]
fn check_is_silent_on_a_valid_registry_and_names_every_problem_otherwise() {
    let fixture = Fixture::new(Some(REGISTRY));
    let file = fixture.path("records/projects.toml");
    assert_eq!(
        said(&fixture.run(&["--check"])),
        (
            Some(0),
            format!("{}: 2 projects ok\n", file.display()),
            String::new()
        )
    );
    let broken = REGISTRY
        .replace("base = \"main\"", "base = 1")
        .replace("confine = \"on\"", "confine = \"x\"");
    std::fs::write(fixture.path("records/projects.toml"), broken).expect("registry");
    let file = file.display();
    assert_eq!(
        said(&fixture.run(&["--check"])),
        (
            Some(1),
            String::new(),
            format!(
                "team project: {file}: alpha.base: must be a string\nteam project: {file}: alpha.confine: must be one of off, on\nteam project: {file}: 2 problems\n"
            )
        )
    );
}

#[test]
fn an_unknown_key_is_read_by_a_project_and_refused_by_check_alone() {
    let text = REGISTRY.replace(
        "design_watch = true\n",
        "design_watch = true\nflavour = \"mint\"\n",
    );
    let fixture = Fixture::new(Some(&text));
    let (code, out, _) = said(&fixture.run(&["alpha"]));
    assert_eq!(code, Some(0));
    assert!(out.contains("\"flavour\": \"mint\""), "{out}");
    assert_eq!(
        said(&fixture.run(&["alpha", "flavour"])),
        (Some(0), "mint\n".into(), String::new())
    );
    assert_eq!(said(&fixture.run(&["--list"])).0, Some(0));
    let (code, _, err) = said(&fixture.run(&["--check"]));
    assert_eq!(code, Some(1));
    assert!(err.contains("alpha: unknown key 'flavour'"), "{err}");
    let retired = REGISTRY.replace(
        "design_watch = true\n",
        "design_watch = true\nmerge_with_plan = true\n",
    );
    std::fs::write(fixture.path("records/projects.toml"), retired).expect("registry");
    assert_eq!(said(&fixture.run(&["alpha", "base"])).0, Some(0));
    let (code, _, err) = said(&fixture.run(&["--check"]));
    assert_eq!(code, Some(1));
    assert!(
        err.contains("alpha.merge_with_plan: retired by T276"),
        "{err}"
    );
}

const DEFAULT_TEST_COMMANDS: [&str; 22] = [
    "cargo test",
    "cargo nextest",
    "cargo build",
    "cargo check",
    "cargo clippy",
    "bats",
    "shellcheck",
    "pytest",
    "go test",
    "npm test",
    "npm run test",
    "node --test",
    "vitest",
    "jest",
    "tsc",
    "make test",
    "npx vitest",
    "npx jest",
    "npx tsc",
    "python -m pytest",
    "python3 -m pytest",
    "uv run pytest",
];

#[test]
fn test_commands_prints_the_list_in_force_a_string_a_line_and_nothing_for_an_empty_one() {
    let listed = REGISTRY.replace(
        "design_watch = true\n",
        "design_watch = true\ntest_commands = [\"cargo nextest\", \"pytest\"]\n",
    );
    let fixture = Fixture::new(Some(&listed));
    assert_eq!(said(&fixture.run(&["--check"])).0, Some(0));
    assert_eq!(
        said(&fixture.run(&["alpha", "test_commands"])),
        (Some(0), "cargo nextest\npytest\n".into(), String::new())
    );
    let default: String = DEFAULT_TEST_COMMANDS
        .iter()
        .map(|command| format!("{command}\n"))
        .collect();
    assert_eq!(
        said(&fixture.run(&["beta", "test_commands"])),
        (Some(0), default, String::new())
    );
    let (code, out, _) = said(&fixture.run(&["alpha"]));
    assert_eq!(code, Some(0));
    assert!(
        out.contains("\"test_commands\": [\n    \"cargo nextest\",\n    \"pytest\"\n  ]"),
        "{out}"
    );
    let (code, out, _) = said(&fixture.run(&["beta"]));
    assert_eq!(code, Some(0));
    let json = DEFAULT_TEST_COMMANDS
        .map(|command| format!("\n    \"{command}\""))
        .join(",");
    assert!(
        out.contains(&format!("\"test_commands\": [{json}\n  ]")),
        "{out}"
    );
    let empty = REGISTRY.replace(
        "design_watch = true\n",
        "design_watch = true\ntest_commands = []\n",
    );
    std::fs::write(fixture.path("records/projects.toml"), empty).expect("registry");
    assert_eq!(said(&fixture.run(&["--check"])).0, Some(0));
    assert_eq!(
        said(&fixture.run(&["alpha", "test_commands"])),
        (Some(0), String::new(), String::new())
    );
}

#[test]
fn check_refuses_a_test_command_that_is_not_one_to_four_plain_words() {
    let text = REGISTRY.replace(
        "design_watch = true\n",
        "design_watch = true\ntest_commands = [\"bats\", \"npm  test\"]\n",
    );
    let fixture = Fixture::new(Some(&text));
    let file = fixture.path("records/projects.toml");
    let file = file.display();
    assert_eq!(
        said(&fixture.run(&["--check"])),
        (
            Some(1),
            String::new(),
            format!(
                "team project: {file}: alpha.test_commands: \"npm  test\" must be one to four words separated by single spaces, each of A-Z a-z 0-9 _ . / : = @ % + -\nteam project: {file}: 1 problem\n"
            )
        )
    );
}

#[test]
fn help_documents_the_test_commands_key() {
    let fixture = Fixture::new(None);
    let (code, out, _) = said(&fixture.run(&["--help=full"]));
    assert_eq!(code, Some(0));
    let words = out.split_whitespace().collect::<Vec<_>>().join(" ");
    assert!(
        words.contains("test_commands optional: the words that start the project's test commands, one string each (\"cargo nextest\", \"pytest\"); a worker's shell sends a call that starts with one through team-heavy test, which starts it once the machine has memory for it"),
        "{out}"
    );
    let default = DEFAULT_TEST_COMMANDS
        .map(|command| format!("\"{command}\""))
        .join(", ");
    assert!(
        words.contains(&format!(
            "Without the key the team's default list is in force: {default}."
        )),
        "{out}"
    );
    assert!(
        words.contains("A key replaces the default, so it names every command the project wants routed; an empty list leaves the project unrouted, its spikes admitted only when a command asks for itself"),
        "{out}"
    );
}

#[test]
fn a_project_or_key_that_is_not_there_is_refused_with_what_is() {
    let fixture = Fixture::new(Some(REGISTRY));
    assert_eq!(
        said(&fixture.run(&["nope"])),
        (
            Some(1),
            String::new(),
            "team project: unknown project 'nope'; known: alpha, beta\n".into()
        )
    );
    assert_eq!(
        said(&fixture.run(&["alpha", "pool.size"])),
        (
            Some(1),
            String::new(),
            "team project: alpha has no key 'pool.size'; pool has: provider, lease, return, slots\n".into()
        )
    );
    assert_eq!(
        said(&fixture.run(&["alpha", "base.x"])),
        (
            Some(1),
            String::new(),
            "team project: alpha has no key 'base.x'; base is not a table\n".into()
        )
    );
}

#[test]
fn a_missing_registry_and_a_file_that_is_not_toml_are_refused_by_every_form() {
    let fixture = Fixture::new(None);
    let file = fixture.path("records/projects.toml");
    for words in [
        &["--list"][..],
        &["--check"],
        &["alpha"],
        &["--find", "repo", "x"],
    ] {
        assert_eq!(
            said(&fixture.run(words)),
            (
                Some(1),
                String::new(),
                format!("team project: no registry at {}\n", file.display())
            ),
            "{words:?}"
        );
    }
    std::fs::write(&file, "[alpha]\nrepo = \n").expect("registry");
    let (code, out, err) = said(&fixture.run(&["--list"]));
    assert_eq!((code, out.as_str()), (Some(1), ""));
    assert!(
        err.starts_with(&format!(
            "team project: {}: not valid TOML at line 2, column 8: ",
            file.display()
        )),
        "{err}"
    );
}

#[test]
fn a_command_line_that_is_no_form_prints_the_usage_and_exits_2() {
    let fixture = Fixture::new(Some(REGISTRY));
    for words in [
        &[][..],
        &["--list", "extra"],
        &["--find", "repo"],
        &["a", "b", "c"],
        &["--bogus"],
    ] {
        let (code, out, err) = said(&fixture.run(words));
        assert_eq!(code, Some(2), "{words:?}");
        assert_eq!(out, "");
        assert!(
            err.starts_with(
                "team project: usage: team project <name> [<key>] | --list | --find <key> <value> | --check"
            ),
            "{words:?}: {err}"
        );
    }
}

#[test]
fn help_names_every_form() {
    let fixture = Fixture::new(None);
    let (code, out, _) = said(&fixture.run(&["--help=full"]));
    assert_eq!(code, Some(0));
    for form in ["--list", "--find <key> <value>", "--check", "<name> <key>"] {
        assert!(out.contains(form), "{form}");
    }
}

#[test]
fn a_team_home_that_is_no_directory_is_named_by_every_form() {
    let fixture = Fixture::new(Some(REGISTRY));
    let home = fixture.path("records");
    std::fs::remove_dir_all(&home).expect("removed");
    let refused = (
        Some(1),
        String::new(),
        format!(
            "team project: the team home {} is not a directory\n",
            home.display()
        ),
    );
    let forms: [&[&str]; 5] = [
        &["--check"],
        &["--list"],
        &["--find", "repo", "owner/alpha"],
        &["alpha"],
        &["alpha", "repo"],
    ];
    for form in forms {
        assert_eq!(
            said(&fixture.run(form)),
            refused,
            "a missing path: {form:?}"
        );
    }
    std::fs::write(&home, "").expect("a file");
    for form in forms {
        assert_eq!(said(&fixture.run(form)), refused, "a file: {form:?}");
    }
}

fn run_under_lib(fixture: &Fixture, words: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_team"))
        .arg("project")
        .args(words)
        .env("HOME", fixture.path("user"))
        .env("TEAM_HOME", fixture.path("records"))
        .env("TEAM_LIB", fixture.path("lib"))
        .env_remove("XDG_RUNTIME_DIR")
        .output()
        .expect("team runs")
}

#[test]
fn a_repository_moves_file_that_cannot_be_read_is_refused_by_name_where_it_is_read() {
    let fixture = Fixture::new(Some(REGISTRY));
    let moves = fixture.path("lib/repo-moves.json");
    std::fs::create_dir(fixture.path("lib")).expect("lib");
    let refused = |words: &[&str], case: &str| {
        let (code, out, err) = said(&run_under_lib(&fixture, words));
        assert_eq!((code, out.as_str()), (Some(1), ""), "{case}: {err}");
        let begins = format!(
            "team project: cannot read the repository moves {}: ",
            moves.display()
        );
        assert!(err.starts_with(&begins), "{case}: {err}");
    };
    let unread: [&[&str]; 2] = [&["--check"], &["--find", "repo", "owner/alpha"]];
    for text in ["{\"moves\": [", "{\"moves\": 1}"] {
        std::fs::write(&moves, text).expect("moves");
        for words in unread {
            refused(words, text);
        }
        for words in [
            &["--list"][..],
            &["alpha"],
            &["--find", "delivery", "merge"],
        ] {
            assert_eq!(
                said(&run_under_lib(&fixture, words)).0,
                Some(0),
                "{words:?}"
            );
        }
    }
    std::fs::remove_file(&moves).expect("removed");
    std::fs::create_dir(&moves).expect("a directory");
    for words in unread {
        refused(words, "a directory");
    }
}

#[test]
fn an_absent_repository_moves_file_falls_back_to_the_built_in_table() {
    let registry = REGISTRY.replace("owner/alpha", "Chan-Software-Services/agent-team");
    let fixture = Fixture::new(Some(&registry));
    assert_eq!(
        said(&run_under_lib(
            &fixture,
            &["--find", "repo", "chanjdaniel/agent-team"]
        )),
        (Some(0), "alpha\n".into(), String::new())
    );
}

#[test]
fn a_repository_moves_file_that_is_a_link_to_nothing_falls_back_to_the_built_in_table() {
    let registry = REGISTRY.replace("owner/alpha", "Chan-Software-Services/agent-team");
    let fixture = Fixture::new(Some(&registry));
    std::fs::create_dir(fixture.path("lib")).expect("lib");
    std::os::unix::fs::symlink(fixture.path("nothing"), fixture.path("lib/repo-moves.json"))
        .expect("a link");
    assert_eq!(
        said(&run_under_lib(
            &fixture,
            &["--find", "repo", "chanjdaniel/agent-team"]
        )),
        (Some(0), "alpha\n".into(), String::new())
    );
}

#[test]
fn a_delete_character_is_printed_escaped() {
    let registry = REGISTRY.replace(
        "required_checks = [\"test\"]",
        "required_checks = [\"a\\u007Fb\"]",
    );
    let fixture = Fixture::new(Some(&registry));
    assert_eq!(
        said(&fixture.run(&["alpha", "required_checks"])),
        (Some(0), "[\n  \"a\\u007fb\"\n]\n".into(), String::new())
    );
}
