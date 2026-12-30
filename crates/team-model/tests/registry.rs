#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use std::path::{Path, PathBuf};

use serde_json::{Value, json};
use team_model::canonical::RepoMoves;
use team_model::error::{ConfigReason, Reason};
use team_model::registry::{
    CodeCheckout, Confine, Delivery, MergeMethod, Provider, Registry, Triage, Visibility, normpath,
    python_json,
};

const BASE: &str = r#"[alpha]
repo = "owner/alpha"
path = "projects/alpha"
base = "main"
delivery = "direct-pr"
merge_method = "squash"
required_checks = ["test"]
local_checks = ["make check"]
changed_tests = "run the tests"
docs_check = "check the docs"
branch_ci = "ci.yml"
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

fn file() -> PathBuf {
    Path::new("/team/projects.toml").to_path_buf()
}

fn changed(from: &str, to: &str) -> String {
    assert!(BASE.contains(from), "the base holds no {from:?}");
    BASE.replacen(from, to, 1)
}

fn checked(text: &str) -> Result<Registry, Vec<String>> {
    match Registry::check(&file(), text, RepoMoves::embedded()) {
        Ok(registry) => Ok(registry),
        Err(ConfigReason::RegistryProblems { problems, .. }) => Err(problems),
        Err(other) => Err(vec![format!("{other}")]),
    }
}

fn parsed(text: &str) -> Result<Registry, Vec<String>> {
    match Registry::parse(&file(), text) {
        Ok(registry) => Ok(registry),
        Err(ConfigReason::RegistryProblems { problems, .. }) => Err(problems),
        Err(other) => Err(vec![format!("{other}")]),
    }
}

fn refused_with(text: &str, problems: &[&str]) {
    let expected: Vec<String> = problems
        .iter()
        .map(|problem| (*problem).to_owned())
        .collect();
    assert_eq!(checked(text).unwrap_err(), expected);
    assert_eq!(parsed(text).unwrap_err(), expected, "every form refuses it");
}

#[test]
fn the_base_registry_is_valid_and_reads_into_typed_projects_in_file_order() {
    let registry = checked(BASE).expect("valid");
    assert_eq!(registry.names(), ["alpha", "beta"]);
    let alpha = registry.get("alpha").expect("alpha");
    assert_eq!(alpha.repo, "owner/alpha");
    assert_eq!(alpha.delivery, Delivery::DirectPr);
    assert_eq!(alpha.merge_method, MergeMethod::Squash);
    assert_eq!(alpha.local_checks, ["make check"]);
    assert_eq!(alpha.changed_tests.as_deref(), Some("run the tests"));
    assert_eq!(alpha.docs_check.as_deref(), Some("check the docs"));
    assert_eq!(alpha.branch_ci.as_deref(), Some("ci.yml"));
    assert_eq!(alpha.visibility, Visibility::Private);
    assert_eq!(alpha.confine, Confine::On);
    assert!(alpha.design_watch);
    assert_eq!(alpha.pool.provider, Provider::Treehouse);
    assert_eq!(alpha.pool.lease.as_deref(), Some("scripts/lease.sh"));
    assert_eq!(alpha.pool.give_back.as_deref(), Some("scripts/return.sh"));
    assert_eq!(alpha.uptime.len(), 2);
    assert_eq!(alpha.uptime[1].url, "http://127.0.0.1:8080/health");
    let stack = alpha.stack.as_ref().expect("a stack");
    assert_eq!(stack.legacy_gate.as_deref(), Some("nm-[0-9]+"));
    let beta = registry.get("beta").expect("beta");
    assert_eq!(beta.visibility, Visibility::Public);
    assert_eq!(beta.confine, Confine::Off);
    assert!(!beta.design_watch);
    assert_eq!(beta.changed_tests, None);
    assert_eq!(beta.docs_check, None);
    assert_eq!(beta.stack, None);
    assert_eq!(beta.pool.provider, Provider::Git);
}

#[test]
fn a_project_is_looked_up_by_its_name_and_an_unknown_one_is_refused_naming_the_known_ones() {
    let registry = checked(BASE).expect("valid");
    let beta = registry.project("beta").expect("beta");
    assert_eq!(beta.repo, "owner/beta");
    assert_eq!(
        registry.project("nope"),
        Err(ConfigReason::ProjectUnknown {
            name: "nope".to_owned(),
            known: vec!["alpha".to_owned(), "beta".to_owned()],
        })
    );
}

#[test]
fn a_project_resolves_its_rooted_paths_and_the_defaults_a_project_without_a_key_has() {
    let registry = checked(BASE).expect("valid");
    let home = Path::new("/h");
    let beta = registry.get("beta").expect("beta").resolved(home);
    assert_eq!(
        beta,
        json!({
            "repo": "owner/beta",
            "path": "/h/beta",
            "base": "dev",
            "delivery": "no-mistakes",
            "merge_method": "merge",
            "required_checks": [],
            "task_dir": ".scratch/task",
            "docs": [],
            "toolkits": [],
            "pool": {"provider": "git", "slots": ["/h/beta/.claude/worktrees/1"]},
            "local_checks": [],
            "changed_tests": "",
            "docs_check": "",
            "branch_ci": "",
            "kept_pictures": "",
            "uptime": [],
            "visibility": "public",
            "confine": "off",
            "design_watch": false,
            "notes_look": false,
            "test_commands": DEFAULT_TEST_COMMANDS
        })
    );
    let keys: Vec<String> = beta.as_object().expect("a table").keys().cloned().collect();
    assert_eq!(
        keys.join(" "),
        "repo path base delivery merge_method required_checks task_dir docs toolkits pool local_checks changed_tests docs_check branch_ci kept_pictures uptime visibility confine design_watch notes_look test_commands",
        "the written keys keep the file's order, the defaults follow"
    );
    let alpha = registry.get("alpha").expect("alpha").resolved(home);
    assert_eq!(alpha["pool"]["lease"], "/h/projects/alpha/scripts/lease.sh");
    assert_eq!(
        alpha["pool"]["return"],
        "/h/projects/alpha/scripts/return.sh"
    );
    assert_eq!(alpha["pool"]["slots"][1], "/h/.treehouse/alpha/2/alpha");
    assert_eq!(
        alpha["stack"]["legacy_images"][0],
        "nm-[0-9]+-(backend|frontend)"
    );
    assert_eq!(alpha["uptime"][0]["name"], "site");
}

#[test]
fn a_lookup_names_the_keys_that_exist_where_it_stopped() {
    let registry = checked(BASE).expect("valid");
    let alpha = registry.get("alpha").expect("alpha");
    let home = Path::new("/h");
    assert_eq!(alpha.lookup(home, "pool.provider"), Ok(json!("treehouse")));
    let missing = alpha.lookup(home, "pool.size").unwrap_err();
    assert_eq!(missing.at, "pool");
    assert_eq!(
        missing.has,
        Some(vec![
            "provider".into(),
            "lease".into(),
            "return".into(),
            "slots".into()
        ])
    );
    let scalar = alpha.lookup(home, "base.name").unwrap_err();
    assert_eq!((scalar.at.as_str(), scalar.has), ("base", None));
}

#[test]
fn find_compares_repo_across_a_move_and_in_any_case_and_a_list_by_what_it_holds() {
    let registry = checked(BASE).expect("valid");
    let home = Path::new("/h");
    let same_path =
        |held: &str, wanted: &str| held.trim_end_matches('/') == wanted.trim_end_matches('/');
    let find =
        |key: &str, value: &str| registry.find(home, key, value, RepoMoves::embedded(), &same_path);
    assert_eq!(find("repo", "OWNER/Beta"), Ok(vec!["beta"]));
    assert_eq!(find("required_checks", "test"), Ok(vec!["alpha"]));
    assert_eq!(find("design_watch", "true"), Ok(vec!["alpha"]));
    assert_eq!(find("design_watch", "false"), Ok(vec!["beta"]));
    assert_eq!(find("path", "/h/beta/"), Ok(vec!["beta"]));
    assert_eq!(
        find("pool.slots", "/h/beta/.claude/worktrees/1"),
        Ok(vec!["beta"])
    );
    assert_eq!(find("delivery", "merge"), Ok(vec![]));
    assert_eq!(find("pool.color", "red"), Err("pool.color".to_owned()));
}

#[test]
fn a_file_that_is_not_toml_is_named_with_its_line_column_and_the_parsers_words() {
    let Err(ConfigReason::RegistryNotToml {
        line, column, why, ..
    }) = Registry::parse(&file(), "[alpha]\nrepo = \n")
    else {
        panic!("not named");
    };
    assert_eq!((line, column), (2, 8));
    assert!(!why.is_empty());
    let said = Reason::from(Registry::parse(&file(), "[alpha\n").unwrap_err()).to_string();
    assert!(
        said.starts_with("/team/projects.toml: not valid TOML at line 1, column "),
        "{said}"
    );
}

#[test]
fn a_registry_with_no_project_is_refused() {
    refused_with("", &["defines no projects"]);
    refused_with("# nothing\n", &["defines no projects"]);
}

#[test]
fn a_project_name_that_is_not_lowercase_letters_digits_and_dashes_is_refused() {
    let own = changed("[alpha", "[Alpha").replace("[alpha.", "[Alpha.");
    refused_with(
        &own,
        &["Alpha: a project name is lowercase letters, digits and dashes"],
    );
    let dashed = changed("[alpha", "[-alpha").replace("[alpha.", "[-alpha.");
    refused_with(
        &dashed,
        &["-alpha: a project name is lowercase letters, digits and dashes"],
    );
}

#[test]
fn a_reserved_project_name_is_refused() {
    for (name, why) in [
        (
            "coordinator",
            "the team home's auto memory, memory/coordinator/",
        ),
        (
            "task",
            "the stops of merges, whose scope=task is the task they are logged under",
        ),
        (
            "all",
            "the stops of merges, whose scope=all is every project",
        ),
        (
            "own",
            "the team's own project in bin/lib/guarded's @own lines",
        ),
    ] {
        let renamed =
            changed("[alpha", &format!("[{name}")).replace("[alpha.", &format!("[{name}."));
        refused_with(
            &renamed,
            &[&format!("{name}: the name is reserved for {why}")],
        );
    }
}

#[test]
fn a_project_that_is_not_a_table_is_refused() {
    refused_with("alpha = 3\n", &["alpha: must be a table"]);
}

#[test]
fn a_missing_required_key_is_refused_for_each_key() {
    for key in [
        "repo = \"owner/beta\"\n",
        "path = \"beta\"\n",
        "base = \"dev\"\n",
        "delivery = \"no-mistakes\"\n",
        "merge_method = \"merge\"\n",
        "required_checks = []\n",
        "task_dir = \".scratch/task\"\n",
        "docs = []\n",
        "toolkits = []\n",
    ] {
        let name = key.split(' ').next().expect("a key");
        let from_beta = BASE.find("[beta]").expect("beta");
        let text = format!(
            "{}{}",
            &BASE[..from_beta],
            BASE[from_beta..].replacen(key, "", 1)
        );
        refused_with(&text, &[&format!("beta: missing required key '{name}'")]);
    }
    let without_pool = BASE.replace(
        "\n[beta.pool]\nprovider = \"git\"\nslots = [\"beta/.claude/worktrees/1\"]\n",
        "",
    );
    refused_with(&without_pool, &["beta: missing required key 'pool'"]);
}

#[test]
fn an_unknown_key_and_a_retired_key_are_refused_by_check_alone() {
    let unknown = changed(
        "design_watch = true\n",
        "design_watch = true\nflavour = \"mint\"\n",
    );
    assert_eq!(
        checked(&unknown).unwrap_err(),
        ["alpha: unknown key 'flavour'"]
    );
    let registry = parsed(&unknown).expect("every other form reads it");
    assert_eq!(registry.names(), ["alpha", "beta"]);
    let kept = registry
        .get("alpha")
        .expect("alpha")
        .resolved(Path::new("/h"));
    assert_eq!(
        kept["flavour"], "mint",
        "the project prints with the key it holds"
    );

    let retired = changed(
        "design_watch = true\n",
        "design_watch = true\nmerge_with_plan = true\nmodels = {}\n",
    );
    assert_eq!(
        checked(&retired).unwrap_err(),
        [
            "alpha.merge_with_plan: retired by T276, since a PR merges once its gates pass: remove the key",
            "alpha.models: moved to the team home's models.toml (sops/models.md)",
        ]
    );
    assert!(parsed(&retired).is_ok());

    for (from, to, said) in [
        (
            "provider = \"treehouse\"\n",
            "provider = \"treehouse\"\nsize = 3\n",
            "alpha.pool: unknown key 'size'",
        ),
        (
            "legacy_gate = \"nm-[0-9]+\"\n",
            "legacy_gate = \"nm-[0-9]+\"\nsize = 3\n",
            "alpha.stack: unknown key 'size'",
        ),
        (
            "expect = \"Alpha\"\n",
            "expect = \"Alpha\"\nsize = 3\n",
            "alpha.uptime[0]: unknown key 'size'",
        ),
    ] {
        let text = changed(from, to);
        assert_eq!(checked(&text).unwrap_err(), [said]);
        assert!(parsed(&text).is_ok(), "{said}");
    }

    let both = changed(
        "design_watch = true\n",
        "design_watch = true\nflavour = \"mint\"\nrepo2 = 1\n",
    )
    .replace("base = \"main\"\n", "base = 3\n");
    assert_eq!(
        parsed(&both).unwrap_err(),
        ["alpha.base: must be a string"],
        "a problem every form refuses stays, and the unknown keys are left out of its count"
    );
}

#[test]
fn each_string_key_must_be_a_string_and_the_enums_paths_and_repo_are_held() {
    for key in [
        "repo",
        "path",
        "base",
        "delivery",
        "merge_method",
        "task_dir",
        "lease",
    ] {
        let line = BASE
            .lines()
            .find(|line| line.starts_with(&format!("{key} = ")))
            .expect("a line");
        let text = BASE.replacen(line, &format!("{key} = 3"), 1);
        let place = if key == "lease" {
            "alpha.pool"
        } else {
            "alpha"
        };
        if key == "delivery" {
            refused_with(
                &text,
                &[
                    "alpha.delivery: must be a string",
                    "alpha.branch_ci: needs delivery = \"direct-pr\", not 3",
                ],
            );
        } else {
            refused_with(&text, &[&format!("{place}.{key}: must be a string")]);
        }
    }
    refused_with(
        &changed("delivery = \"direct-pr\"", "delivery = \"pr\""),
        &[
            "alpha.delivery: 'pr' is not one of no-mistakes, direct-pr",
            "alpha.branch_ci: needs delivery = \"direct-pr\", not \"pr\"",
        ],
    );
    refused_with(
        &changed("merge_method = \"squash\"", "merge_method = \"fast\""),
        &["alpha.merge_method: 'fast' is not one of merge, squash, rebase"],
    );
    for bad in ["/abs", "~/x", "a/../b", ""] {
        refused_with(
            &changed("path = \"projects/alpha\"", &format!("path = \"{bad}\"")),
            &[&format!("alpha.path: '{bad}' must be a relative path")],
        );
        refused_with(
            &changed(
                "task_dir = \".scratch/task\"",
                &format!("task_dir = \"{bad}\""),
            ),
            &[&format!("alpha.task_dir: '{bad}' must be a relative path")],
        );
    }
    for bad in ["alpha", "a/b/c", "/b", "a/", "a b/c d"] {
        let said = if bad == "a b/c d" {
            "alpha.repo: 'a b/c d' is not owner/name".to_owned()
        } else {
            format!("alpha.repo: '{bad}' is not owner/name")
        };
        refused_with(
            &changed("repo = \"owner/alpha\"", &format!("repo = \"{bad}\"")),
            &[&said],
        );
    }
}

#[test]
fn each_list_key_must_be_a_list_of_strings() {
    for key in ["required_checks", "docs", "toolkits"] {
        for bad in ["\"one\"", "[1]", "[\"a\", 2]"] {
            let line = BASE
                .lines()
                .find(|line| line.starts_with(&format!("{key} = ")))
                .expect("a line");
            refused_with(
                &BASE.replacen(line, &format!("{key} = {bad}"), 1),
                &[&format!("alpha.{key}: must be a list of strings")],
            );
        }
    }
    refused_with(
        &changed("docs = [\"AGENTS.md\"]", "docs = [\"/x\", \"ok\"]"),
        &["alpha.docs: '/x' must be a relative path"],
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
fn a_project_without_test_commands_has_the_default_list_and_a_written_key_replaces_it() {
    let registry = checked(BASE).expect("valid");
    let beta = registry.get("beta").expect("beta");
    assert_eq!(beta.test_commands, DEFAULT_TEST_COMMANDS);
    assert_eq!(
        beta.resolved(Path::new("/h"))["test_commands"],
        json!(DEFAULT_TEST_COMMANDS)
    );
    for (written, listed) in [
        (
            "[\"cargo nextest\", \"pytest\"]",
            &["cargo nextest", "pytest"][..],
        ),
        ("[]", &[]),
    ] {
        let registry = checked(&with_test_commands(written)).expect("valid");
        let alpha = registry.get("alpha").expect("alpha");
        assert_eq!(alpha.test_commands, listed);
        assert_eq!(
            alpha.resolved(Path::new("/h"))["test_commands"],
            json!(listed)
        );
    }
}

#[test]
fn every_command_of_the_default_list_passes_the_keys_own_check() {
    let registry = checked(BASE).expect("valid");
    let default = &registry.get("beta").expect("beta").test_commands;
    assert!(!default.is_empty());
    assert!(checked(&with_test_commands(&format!("{default:?}"))).is_ok());
}

fn with_test_commands(value: &str) -> String {
    changed(
        "local_checks = [\"make check\"]",
        &format!("test_commands = {value}"),
    )
}

#[test]
fn test_commands_takes_at_most_32_strings_of_one_to_four_plain_words() {
    for bad in ["\"bats\"", "3", "[1]", "[\"bats\", 2]"] {
        refused_with(
            &with_test_commands(bad),
            &["alpha.test_commands: must be a list of strings"],
        );
    }
    let many = |count: usize| format!("[{}]", vec!["\"bats\""; count].join(", "));
    assert!(checked(&with_test_commands(&many(32))).is_ok());
    refused_with(
        &with_test_commands(&many(33)),
        &["alpha.test_commands: must list at most 32 commands"],
    );
    for good in ["[]", "[\"uv run python3 -m\"]", "[\"AZaz09_./:=@%+-\"]"] {
        assert!(checked(&with_test_commands(good)).is_ok(), "{good}");
    }
    for bad in [
        "",
        "a b c d e",
        " bats",
        "bats ",
        "cargo  test",
        "cargo\ttest",
        "bats\n",
        "a;b",
        "a|b",
        "a&b",
        "$x",
        "a*",
        "a'b",
        "a\"b",
        "a\\b",
        "(a)",
        "a>b",
        "a,b",
        "~a",
        "caf\u{e9}",
    ] {
        let written = toml::Value::String(bad.to_owned()).to_string();
        refused_with(
            &with_test_commands(&format!("[\"bats\", {written}]")),
            &[&format!(
                "alpha.test_commands: {bad:?} must be one to four words separated by single spaces, each of A-Z a-z 0-9 _ . / : = @ % + -"
            )],
        );
    }
}

#[test]
fn local_checks_changed_tests_and_docs_check_hold_commands_of_one_line_each() {
    refused_with(
        &changed("local_checks = [\"make check\"]", "local_checks = \"make\""),
        &["alpha.local_checks: must be a list of strings"],
    );
    for bad in ["\"  \"", "\"a\\nb\""] {
        refused_with(
            &changed(
                "local_checks = [\"make check\"]",
                &format!("local_checks = [{bad}]"),
            ),
            &["alpha.local_checks: each command must be one line, not empty"],
        );
    }
    for bad in ["3", "\"  \"", "\"a\\nb\""] {
        refused_with(
            &changed(
                "changed_tests = \"run the tests\"",
                &format!("changed_tests = {bad}"),
            ),
            &["alpha.changed_tests: must be one line of text, not empty"],
        );
    }
    for bad in ["3", "[\"check the docs\"]", "\"  \"", "\"a\\nb\""] {
        refused_with(
            &changed(
                "docs_check = \"check the docs\"",
                &format!("docs_check = {bad}"),
            ),
            &["alpha.docs_check: must be one line of text, not empty"],
        );
    }
}

#[test]
fn a_branch_ci_is_a_workflows_file_name_and_needs_changed_tests_and_direct_pr() {
    for bad in ["\"ci\"", "\".yml\"", "\"a/b.yml\"", "3"] {
        refused_with(
            &changed("branch_ci = \"ci.yml\"", &format!("branch_ci = {bad}")),
            &[
                "alpha.branch_ci: must be a workflow's file name under .github/workflows/, such as \"ci.yml\"",
            ],
        );
    }
    assert!(
        checked(&changed(
            "branch_ci = \"ci.yml\"",
            "branch_ci = \"Release_1.yaml\""
        ))
        .is_ok()
    );
    refused_with(
        &changed("changed_tests = \"run the tests\"\n", ""),
        &["alpha.branch_ci: needs changed_tests, the tests a builder still runs on the machine"],
    );
    refused_with(
        &changed("delivery = \"direct-pr\"", "delivery = \"no-mistakes\""),
        &["alpha.branch_ci: needs delivery = \"direct-pr\", not \"no-mistakes\""],
    );
}

#[test]
fn a_kept_pictures_is_a_directorys_relative_path_with_no_slash_at_its_end() {
    let with = |value: &str| {
        changed(
            "branch_ci = \"ci.yml\"",
            &format!("branch_ci = \"ci.yml\"\nkept_pictures = {value}"),
        )
    };
    for bad in [
        "3",
        "[\"docs/pictures\"]",
        "\"\"",
        "\"/docs/pictures\"",
        "\"~/pictures\"",
        "\"docs/../pictures\"",
        "\"docs/pictures/\"",
        "\"./docs/pictures\"",
        "\"docs//pictures\"",
        "\"docs/./pictures\"",
        "\".\"",
    ] {
        refused_with(
            &with(bad),
            &[
                "alpha.kept_pictures: must be a directory's path from the repository's root, with no / at its end and no empty or . part",
            ],
        );
    }
    let registry = checked(&with("\"docs/pictures\"")).expect("valid");
    let kept = |name: &str| {
        registry
            .get(name)
            .expect("a project")
            .kept_pictures
            .as_deref()
    };
    assert_eq!((kept("alpha"), kept("beta")), (Some("docs/pictures"), None));
}

#[test]
fn visibility_confine_design_watch_and_notes_look_hold_their_words() {
    refused_with(
        &changed("visibility = \"private\"", "visibility = \"secret\""),
        &["alpha.visibility: must be one of public, private"],
    );
    refused_with(
        &changed("confine = \"on\"", "confine = true"),
        &["alpha.confine: must be one of off, on"],
    );
    refused_with(
        &changed("design_watch = true", "design_watch = \"yes\""),
        &["alpha.design_watch: must be true or false"],
    );
    refused_with(
        &changed("design_watch = true", "notes_look = \"yes\""),
        &["alpha.notes_look: must be true or false"],
    );
    let both = changed(
        "design_watch = true",
        "design_watch = true\nnotes_look = true",
    );
    assert_eq!(
        checked(&both).unwrap_err(),
        [
            "alpha: design_watch and notes_look are both true: a project's notes are triaged by one of them, so set one to false"
        ]
    );
    assert!(parsed(&both).is_ok(), "a read still answers");
    for one in [
        "notes_look = true",
        "design_watch = true\nnotes_look = false",
    ] {
        assert!(
            checked(&changed("design_watch = true", one)).is_ok(),
            "{one}"
        );
    }
}

#[test]
fn a_projects_notes_are_triaged_by_the_review_the_look_or_nobody() {
    for (keys, triage) in [
        ("design_watch = true", Triage::Architecture),
        ("notes_look = true", Triage::Notes),
        ("design_watch = false", Triage::Nobody),
        (
            "design_watch = true\nnotes_look = true",
            Triage::Architecture,
        ),
    ] {
        let text = changed("design_watch = true", keys);
        let registry = Registry::parse(Path::new("projects.toml"), &text).expect("read");
        assert_eq!(
            registry.get("alpha").expect("alpha").triage(),
            triage,
            "{keys}"
        );
    }
}

#[test]
fn a_pool_slot_is_listed_once_and_belongs_to_one_project() {
    refused_with(
        &changed(
            "slots = [\"beta/.claude/worktrees/1\"]",
            "slots = [\"b/1\", \"b/./1\"]",
        ),
        &["beta.pool.slots: 'b/./1' is listed twice"],
    );
    refused_with(
        &changed(
            "slots = [\"beta/.claude/worktrees/1\"]",
            "slots = [\".treehouse//alpha/1/alpha\"]",
        ),
        &["beta.pool.slots: '.treehouse//alpha/1/alpha' is already a slot of alpha"],
    );
}

#[test]
fn a_pool_is_held_to_its_provider() {
    refused_with(
        &changed(
            "[alpha.pool]\nprovider = \"treehouse\"\n",
            "[alpha.pool]\nprovider = \"zfs\"\n",
        ),
        &["alpha.pool.provider: 'zfs' is not one of treehouse, git"],
    );
    refused_with(
        &changed("lease = \"scripts/lease.sh\"\n", ""),
        &["alpha.pool: a treehouse pool needs 'lease'"],
    );
    refused_with(
        &changed("return = \"scripts/return.sh\"\n", ""),
        &["alpha.pool: a treehouse pool needs 'return'"],
    );
    refused_with(
        &changed(
            "slots = [\".treehouse/alpha/1/alpha\", \".treehouse/alpha/2/alpha\"]\n",
            "",
        ),
        &["alpha.pool: a treehouse pool needs 'slots'"],
    );
    refused_with(
        &changed(
            "slots = [\"beta/.claude/worktrees/1\"]\n",
            "return = \"x\"\n",
        ),
        &["beta.pool: 'return' is for treehouse pools only"],
    );
    assert!(
        checked(&changed("slots = [\"beta/.claude/worktrees/1\"]\n", "")).is_ok(),
        "a git pool's slots may be left out"
    );
    refused_with(
        &changed("slots = [\"beta/.claude/worktrees/1\"]", "slots = \"x\""),
        &["beta.pool.slots: must be a list of strings"],
    );
    refused_with(
        &changed("slots = [\"beta/.claude/worktrees/1\"]", "slots = [\"/x\"]"),
        &["beta.pool.slots: '/x' must be a relative path"],
    );
    refused_with(
        &changed("lease = \"scripts/lease.sh\"", "lease = 3"),
        &["alpha.pool.lease: must be a string"],
    );
    refused_with(
        &changed("[alpha.pool]\n", "[alpha.pool]\nprovider = \"git\"\n")
            .replace("provider = \"treehouse\"\n", ""),
        &[
            "alpha.pool: 'lease' is for treehouse pools only",
            "alpha.pool: 'return' is for treehouse pools only",
        ],
    );
    let no_provider = changed("[beta.pool]\nprovider = \"git\"\n", "[beta.pool]\n");
    refused_with(
        &no_provider,
        &["beta.pool: missing required key 'provider'"],
    );
    let text = format!(
        "{}\n[gamma]\nrepo = \"o/g\"\npath = \"g\"\nbase = \"d\"\ndelivery = \"direct-pr\"\nmerge_method = \"merge\"\nrequired_checks = []\ntask_dir = \"t\"\ndocs = []\ntoolkits = []\npool = 3\n",
        BASE
    );
    refused_with(&text, &["gamma.pool: must be a table"]);
}

#[test]
fn a_stack_is_held_to_its_keys_and_patterns() {
    refused_with(
        &changed(
            "toolkits = []\n\n[beta.pool]",
            "toolkits = []\nstack = 3\n\n[beta.pool]",
        ),
        &["beta.stack: must be a table"],
    );
    refused_with(
        &changed("compose = \"scripts/compose.sh\"\n", ""),
        &["alpha.stack: missing required key 'compose'"],
    );
    refused_with(
        &changed("compose = \"scripts/compose.sh\"", "compose = 3"),
        &["alpha.stack.compose: must be a string"],
    );
    refused_with(
        &changed("seed = \"scripts/seed.sh\"", "seed = \"/seed\""),
        &["alpha.stack.seed: '/seed' must be a relative path"],
    );
    for key in ["log_services", "images", "legacy_images"] {
        let line = BASE
            .lines()
            .find(|line| line.starts_with(&format!("{key} = ")))
            .expect("a line");
        refused_with(
            &BASE.replacen(line, &format!("{key} = \"x\""), 1),
            &[&format!("alpha.stack.{key}: must be a list of strings")],
        );
    }
    refused_with(
        &changed("legacy_gate = \"nm-[0-9]+\"", "legacy_gate = 3"),
        &["alpha.stack.legacy_gate: must be a string"],
    );
    refused_with(
        &changed("legacy_gate = \"nm-[0-9]+\"", "legacy_gate = \"nm-\\\\d+\""),
        &[
            "alpha.stack.legacy_gate: 'nm-\\d+' uses a backslash class, which Bash and jq read differently; use a bracket expression such as [0-9]",
        ],
    );
    refused_with(
        &changed("legacy_gate = \"nm-[0-9]+\"", "legacy_gate = \"(?i)nm\""),
        &[
            "alpha.stack.legacy_gate: '(?i)nm' uses a (?...) group, a lookaround or another extension Bash does not read",
        ],
    );
    let broken = checked(&changed(
        "legacy_gate = \"nm-[0-9]+\"",
        "legacy_gate = \"nm-(\"",
    ))
    .unwrap_err();
    assert_eq!(broken.len(), 1);
    assert!(
        broken[0].starts_with("alpha.stack.legacy_gate: 'nm-(' is not a valid pattern: "),
        "{broken:?}"
    );
    assert!(!broken[0].contains('\n'), "one line: {broken:?}");
    let in_list = checked(&changed(
        "legacy_images = [\"nm-[0-9]+-(backend|frontend)\"]",
        "legacy_images = [\"ok\", \"[\"]",
    ))
    .unwrap_err();
    assert!(
        in_list[0].starts_with("alpha.stack.legacy_images: '[' is not a valid pattern: "),
        "{in_list:?}"
    );
    let not_table = changed("[alpha.stack]\ncompose", "[alpha.not]\ncompose")
        .replace("[alpha.not]", "[alpha.stack]");
    assert!(checked(&not_table).is_ok());
}

#[test]
fn a_production_check_is_held_to_its_keys_name_url_and_expected_text() {
    refused_with(
        &changed(
            "toolkits = []\n\n[beta.pool]",
            "toolkits = []\nuptime = 3\n\n[beta.pool]",
        ),
        &["beta.uptime: must be a list of tables"],
    );
    refused_with(
        &changed("expect = \"Alpha\"\n", ""),
        &["alpha.uptime[0]: missing required key 'expect'"],
    );
    refused_with(
        &changed("expect = \"Alpha\"", "expect = 3"),
        &["alpha.uptime[0].expect: must be a string"],
    );
    for bad in ["Site", "-x", "a_b", ""] {
        refused_with(
            &changed("name = \"site\"", &format!("name = \"{bad}\"")),
            &[&format!(
                "alpha.uptime[0].name: '{bad}' is lowercase letters, digits and dashes"
            )],
        );
    }
    refused_with(
        &changed("name = \"local\"", "name = \"site\""),
        &["alpha.uptime[1].name: 'site' is listed twice"],
    );
    for (url, said) in [
        (
            "http://alpha.example.com/",
            "'http://alpha.example.com/' must be https://, or http:// to this machine's loopback",
        ),
        (
            "ftp://127.0.0.1/",
            "'ftp://127.0.0.1/' must be https://, or http:// to this machine's loopback",
        ),
        (
            "https:///x",
            "'https:///x' must be https://, or http:// to this machine's loopback",
        ),
        (
            "alpha.example.com",
            "'alpha.example.com' must be https://, or http:// to this machine's loopback",
        ),
        (
            "https://[::1/",
            "'https://[::1/' must be https://, or http:// to this machine's loopback",
        ),
        (
            "https://u:p@alpha.example.com/",
            "must carry no user name or password",
        ),
        (
            "https://@alpha.example.com/",
            "must carry no user name or password",
        ),
        (
            "https://alpha.example.com/a b",
            "must be one line with no spaces",
        ),
    ] {
        refused_with(
            &changed(
                "url = \"https://alpha.example.com/\"",
                &format!("url = \"{url}\""),
            ),
            &[&format!("alpha.uptime[0].url: {said}")],
        );
    }
    for url in [
        "http://localhost:3000/",
        "http://[::1]:3000/",
        "https://ALPHA.example.com:8443/x?y#z",
    ] {
        assert!(
            checked(&changed(
                "url = \"https://alpha.example.com/\"",
                &format!("url = \"{url}\"")
            ))
            .is_ok(),
            "{url}"
        );
    }
    for bad in ["\"\"", "\"a\\nb\"", &format!("\"{}\"", "x".repeat(201))] {
        refused_with(
            &changed("expect = \"Alpha\"", &format!("expect = {bad}")),
            &["alpha.uptime[0].expect: must be one line, 1 to 200 characters"],
        );
    }
    assert!(
        checked(&changed(
            "expect = \"Alpha\"",
            &format!("expect = \"{}\"", "x".repeat(200))
        ))
        .is_ok()
    );
}

#[test]
fn the_production_checks_of_all_projects_are_at_most_the_limit() {
    let eleven: String = (0..9)
        .map(|index| {
            format!(
                "[[alpha.uptime]]\nname = \"c{index}\"\nurl = \"https://e.com/\"\nexpect = \"x\"\n"
            )
        })
        .collect();
    let text = format!("{BASE}{eleven}");
    refused_with(
        &text,
        &["uptime: 11 checks in all; at most 10 fit one round of teamd's production checks"],
    );
}

#[test]
fn a_repo_that_moved_is_refused_by_check_alone_with_the_repo_to_set() {
    let moves = RepoMoves::embedded();
    let from = moves.moves.first().expect("a move").from.clone();
    let to = moves.canonical_repo(&from);
    let text = changed(
        "repo = \"owner/alpha\"",
        &format!("repo = \"{}\"", from.to_uppercase()),
    );
    let said = checked(&text).unwrap_err();
    assert_eq!(
        said,
        [format!(
            "alpha: repo {} moved to {to} (bin/lib/repo-moves.json): set repo = \"{to}\"",
            from.to_uppercase()
        )]
    );
    assert!(
        parsed(&text).is_ok(),
        "every other command still reads the registry until it is edited"
    );
}

#[test]
fn problems_come_in_the_order_the_script_listed_them_and_count_in_the_refusal() {
    let text =
        changed("base = \"main\"", "base = 1").replace("confine = \"on\"", "confine = \"x\"");
    let Err(error) = Registry::check(&file(), &text, RepoMoves::embedded()) else {
        panic!("valid");
    };
    assert_eq!(
        error.to_string(),
        "/team/projects.toml: alpha.base: must be a string\n/team/projects.toml: alpha.confine: must be one of off, on\n/team/projects.toml: 2 problems"
    );
    let one = changed("base = \"main\"", "base = 1");
    let Err(error) = Registry::check(&file(), &one, RepoMoves::embedded()) else {
        panic!("valid");
    };
    assert!(
        error
            .to_string()
            .ends_with("/team/projects.toml: 1 problem"),
        "{error}"
    );
}

#[test]
fn json_is_printed_as_pythons_dumps_does_with_an_indent_of_two() {
    let value = json!({"a": [], "b": {}, "c": ["é", "😀", "\u{7f}", "q\"\\\n\t\u{1}"], "d": [1, true, null, {"e": 2}]});
    assert_eq!(
        python_json(&value, true),
        "{\n  \"a\": [],\n  \"b\": {},\n  \"c\": [\n    \"\\u00e9\",\n    \"\\ud83d\\ude00\",\n    \"\\u007f\",\n    \"q\\\"\\\\\\n\\t\\u0001\"\n  ],\n  \"d\": [\n    1,\n    true,\n    null,\n    {\n      \"e\": 2\n    }\n  ]\n}"
    );
    assert_eq!(
        python_json(&json!(["a", {"b": 1}]), false),
        "[\"a\", {\"b\": 1}]"
    );
    assert_eq!(python_json(&Value::Bool(false), true), "false");
}

#[test]
fn a_path_is_normalised_as_posix_normpath_does() {
    for (path, normal) in [
        ("/h/a//b/./c/", "/h/a/b/c"),
        ("/h/a/../b", "/h/b"),
        ("//h/x", "//h/x"),
        ("///h/x", "/h/x"),
        ("a/./b", "a/b"),
        ("a/..", "."),
        ("../a", "../a"),
        ("/..", "/"),
        ("", "."),
    ] {
        assert_eq!(normpath(path), normal, "{path}");
    }
}

#[test]
fn a_bracketed_host_must_be_an_ipv6_address_as_urlsplit_holds_it() {
    let url = |host: &str| {
        changed(
            "url = \"https://alpha.example.com/\"",
            &format!("url = \"https://[{host}]/\""),
        )
    };
    for good in [
        "::1",
        "::",
        "1::",
        "1:2:3:4:5:6:7:8",
        "1:2:3:4:5:6:1.2.3.4",
        "::1.2.3.4",
        "1:2:3:4:5:6:7::",
        "::1:2:3:4:5:6:7",
        "FE80::ABCD",
    ] {
        assert!(checked(&url(good)).is_ok(), "{good}");
    }
    for bad in [
        "1::2::3",
        "12345::",
        "::ffff:1.2.3.04",
        "1:2:3:4:5:6:7:8:9",
        "1:2:3",
        "g::1",
        "1.2.3.4",
        ":1::2",
        "1:::2",
    ] {
        let said = checked(&url(bad)).unwrap_err();
        assert!(
            said[0].starts_with("alpha.uptime[0].url: "),
            "{bad}: {said:?}"
        );
    }
}

const HOME: &str = "/team";

fn checkout(dir: &str, main_worktree: Option<&str>, origin: Option<&str>) -> CodeCheckout {
    CodeCheckout {
        dir: dir.to_owned(),
        main_worktree: main_worktree.map(str::to_owned),
        origin: origin.map(str::to_owned),
    }
}

fn is_own(name: &str, code: &CodeCheckout) -> bool {
    let registry = checked(BASE).expect("valid");
    let same = |held: &str, wanted: &str| held == wanted;
    registry.own(name, Path::new(HOME), code, RepoMoves::embedded(), &same)
}

#[test]
fn the_project_named_agent_team_is_the_teams_own_registered_or_not() {
    assert!(is_own("agent-team", &checkout("/elsewhere", None, None)));
}

#[test]
fn a_project_whose_primary_checkout_is_the_code_checkout_is_the_teams_own() {
    assert!(is_own(
        "alpha",
        &checkout("/team/projects/alpha", None, None)
    ));
    assert!(!is_own(
        "beta",
        &checkout("/team/projects/alpha", None, None)
    ));
}

#[test]
fn a_project_whose_primary_checkout_is_the_code_checkouts_main_worktree_is_the_teams_own() {
    let linked = checkout("/work/linked", Some("/team/beta"), None);
    assert!(is_own("beta", &linked));
    assert!(!is_own("alpha", &linked));
}

#[test]
fn a_project_whose_repo_is_the_code_checkouts_origin_is_the_teams_own_in_any_case() {
    let origin = checkout("/work/code", None, Some("Owner/Beta"));
    assert!(is_own("beta", &origin));
    assert!(!is_own("alpha", &origin));
}

#[test]
fn an_origin_and_a_repo_naming_a_moved_repository_under_either_owner_agree() {
    let moves = RepoMoves::embedded();
    let moved = moves.moves.first().expect("the embedded moves name one");
    let registry = checked(&changed("owner/beta", &moved.to)).expect("valid");
    let same = |held: &str, wanted: &str| held == wanted;
    for origin in [&moved.from, &moved.to] {
        let code = checkout("/work/code", None, Some(origin));
        assert!(
            registry.own("beta", Path::new(HOME), &code, moves, &same),
            "{origin}"
        );
    }
    let registry = parsed(&changed("owner/beta", &moved.from)).expect("valid");
    let code = checkout("/work/code", None, Some(&moved.to));
    assert!(registry.own("beta", Path::new(HOME), &code, moves, &same));
}

#[test]
fn a_project_with_no_such_link_and_an_unregistered_one_are_not_the_teams_own() {
    let code = checkout("/work/code", Some("/work/main"), Some("owner/other"));
    assert!(!is_own("alpha", &code));
    assert!(!is_own("beta", &code));
    assert!(!is_own("nowhere", &code));
    assert!(!is_own("alpha", &checkout("/work/code", None, None)));
}
