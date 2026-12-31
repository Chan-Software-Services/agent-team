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
task_dir = ".scratch/task"
docs = ["AGENTS.md"]
toolkits = []

[alpha.pool]
provider = "git"
slots = []
"#;

const MODELS: &str = r#"# the file
"default" = { model = "opus", effort = "high" }
"reviewer.rereview" = { model = "sonnet" }
"builder path=small" = { model = "sonnet", effort = "high" }
"planner" = { subagent_model = "haiku" }
"builder project=alpha" = { effort = "max" }
"#;

struct Fixture {
    root: tempfile::TempDir,
}

impl Fixture {
    fn new(models: Option<&str>, registry: Option<&str>) -> Self {
        let root = tempfile::tempdir().expect("tempdir");
        std::fs::create_dir_all(root.path().join("records")).expect("dir");
        std::fs::create_dir_all(root.path().join("user")).expect("dir");
        for (name, text) in [("models.toml", models), ("projects.toml", registry)] {
            if let Some(text) = text {
                std::fs::write(root.path().join("records").join(name), text).expect("file");
            }
        }
        Self { root }
    }

    fn path(&self, name: &str) -> PathBuf {
        self.root.path().join(name)
    }

    fn run(&self, words: &[&str]) -> (Option<i32>, String, String) {
        let output: Output = Command::new(env!("CARGO_BIN_EXE_team"))
            .arg("models")
            .args(words)
            .env("HOME", self.path("user"))
            .env("TEAM_HOME", self.path("records"))
            .env_remove("XDG_RUNTIME_DIR")
            .output()
            .expect("team runs");
        (
            output.status.code(),
            String::from_utf8_lossy(&output.stdout).into_owned(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        )
    }
}

fn good() -> Fixture {
    Fixture::new(Some(MODELS), Some(REGISTRY))
}

#[test]
fn check_passes_a_good_file_with_no_output_and_names_a_project_from_the_registry() {
    assert_eq!(
        good().run(&["--check"]),
        (Some(0), String::new(), String::new())
    );
    let fixture = Fixture::new(
        Some("\"builder project=nowhere\" = { model = \"opus\" }\n"),
        Some(REGISTRY),
    );
    assert_eq!(
        fixture.run(&["--check"]),
        (
            Some(1),
            String::new(),
            "models.toml: \"builder project=nowhere\": project 'nowhere' is not in the registry; known: alpha\n"
                .to_owned()
        )
    );
}

#[test]
fn check_of_a_missing_file_names_the_team_home_or_the_file() {
    let fixture = Fixture::new(None, Some(REGISTRY));
    let home = fixture.path("records");
    assert_eq!(
        fixture.run(&["--check"]),
        (
            Some(1),
            String::new(),
            format!("team models: no models.toml in {}\n", home.display())
        )
    );
    let staged = fixture.path("staged.toml");
    assert_eq!(
        fixture.run(&["--check", "--file", staged.to_str().expect("utf-8")]),
        (
            Some(1),
            String::new(),
            format!("team models: no file {}\n", staged.display())
        )
    );
}

#[test]
fn a_team_home_that_is_no_directory_is_named_by_each_form_that_reads_it() {
    let fixture = good();
    let home = fixture.path("records");
    std::fs::remove_dir_all(&home).expect("removed");
    let refused = (
        Some(1),
        String::new(),
        format!(
            "team models: the team home {} is not a directory\n",
            home.display()
        ),
    );
    let forms: [&[&str]; 4] = [
        &["--check"],
        &["resolve", "--role", "builder"],
        &["list"],
        &["list", "--json"],
    ];
    for form in forms {
        assert_eq!(fixture.run(form), refused, "a missing path: {form:?}");
    }
    std::fs::write(&home, "").expect("a file");
    for form in forms {
        assert_eq!(fixture.run(form), refused, "a file: {form:?}");
    }
    let staged = fixture.path("staged.toml");
    std::fs::write(&staged, MODELS).expect("file");
    let (code, stdout, stderr) =
        fixture.run(&["--check", "--file", staged.to_str().expect("utf-8")]);
    assert_eq!((code, stdout), (Some(1), String::new()));
    assert!(
        stderr.contains(&format!(
            "the team home {} is not a directory",
            home.display()
        )),
        "{stderr}"
    );
    assert_eq!(fixture.run(&["templates"]).0, Some(0));
}

#[test]
fn a_syntax_error_is_named_with_its_line_and_column() {
    let fixture = Fixture::new(
        Some("\"default\" = { model = \"opus\" }\n\"reviewer\" = { model = }\n"),
        None,
    );
    assert_eq!(
        fixture.run(&["--check"]),
        (
            Some(1),
            String::new(),
            "models.toml: line 2, column 24: not valid TOML: invalid literal string, expected `'`\n"
                .to_owned()
        )
    );
    assert_eq!(fixture.run(&["list"]).0, Some(1));
}

#[test]
fn resolve_prints_one_json_object_in_python_s_form() {
    let (code, out, err) = good().run(&[
        "resolve",
        "--role",
        "builder",
        "--template",
        "builder-ticket",
        "--project",
        "alpha",
        "--path",
        "small",
    ]);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert_eq!(
        out,
        "{\"category\": \"builder.ticket\", \"present\": true, \"model\": \"sonnet\", \"model_line\": \"builder path=small\", \"effort\": \"max\", \"effort_line\": \"builder project=alpha\", \"subagent_model\": null, \"subagent_line\": null, \"subagent_effort\": null, \"subagent_effort_line\": null}\n"
    );
}

#[test]
fn resolve_of_a_missing_file_is_present_false_and_list_says_so_on_stderr() {
    let fixture = Fixture::new(None, None);
    let (code, out, err) = fixture.run(&["resolve", "--category", "ops"]);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert!(out.contains("\"present\": false, \"model\": null"), "{out}");
    let (code, out, err) = fixture.run(&["list"]);
    assert_eq!(code, Some(0));
    assert_eq!(
        err,
        format!(
            "team models: no models.toml at {}: every category on the user settings' model and effort\n",
            fixture.path("records/models.toml").display()
        )
    );
    assert_eq!(
        out.lines().nth(1),
        Some("default                       -      -     -       -")
    );
}

#[test]
fn list_json_is_the_array_of_resolve_s_objects() {
    let fixture = good();
    let (code, out, err) = fixture.run(&["list", "--json", "--project", "alpha"]);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    let rows: serde_json::Value = serde_json::from_str(&out).expect("one JSON array");
    assert_eq!(rows.as_array().map(Vec::len), Some(32));
    for row in rows.as_array().expect("array") {
        let category = row["category"].as_str().expect("category");
        let (_, one, _) = fixture.run(&["resolve", "--category", category, "--project", "alpha"]);
        let one: serde_json::Value = serde_json::from_str(&one).expect("one object");
        assert_eq!(&one, row, "{category}");
    }
}

#[test]
fn an_unknown_field_is_refused_by_check_alone() {
    let fixture = Fixture::new(
        Some(
            "\"default\" = { model = \"opus\" }\n\"planner\" = { modle = \"x\", effort = \"low\" }\n",
        ),
        None,
    );
    assert_eq!(
        fixture.run(&["--check"]),
        (
            Some(1),
            String::new(),
            "models.toml: \"planner\": unknown field 'modle'; one of model, effort, subagent_model, subagent_effort\n"
                .to_owned()
        )
    );
    let (code, out, err) = fixture.run(&["resolve", "--category", "planner"]);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert!(
        out.contains("\"effort\": \"low\", \"effort_line\": \"planner\""),
        "{out}"
    );
    assert_eq!(fixture.run(&["list"]).0, Some(0));
}

#[test]
fn templates_prints_each_template_and_its_category() {
    let (code, out, err) = Fixture::new(None, None).run(&["templates"]);
    assert_eq!((code, err.as_str()), (Some(0), ""));
    assert_eq!(out.lines().count(), 21);
    assert!(out.lines().any(|line| line == "memory-review planner"));
    assert!(out.lines().any(|line| line == "guide builder"));
    assert_eq!(out.lines().next(), Some("planner-feature planner.feature"));
    assert_eq!(out.lines().last(), Some("topic topic"));
}

#[test]
fn a_malformed_command_line_is_exit_2_with_the_usage_after_the_reason() {
    let fixture = good();
    for (words, why) in [
        (vec![], "no command"),
        (vec!["frobnicate"], "unknown command 'frobnicate'"),
        (
            vec!["--check", "--project", "alpha"],
            "--check takes only --file",
        ),
        (
            vec!["resolve", "--role", "builder", "--file"],
            "--file needs a value",
        ),
        (vec!["resolve"], "give --category or --role, not both"),
        (
            vec!["resolve", "--role", "builder", "--template", "resume"],
            "the template resume takes the category of the brief it resumes: give that brief's template",
        ),
        (
            vec!["resolve", "--role", "builder", "--template", "rereview"],
            "the template rereview is a reviewer's, not a builder's",
        ),
        (
            vec!["resolve", "--role", "coordinator", "--load-check"],
            "the role coordinator has no load-check category",
        ),
        (vec!["templates", "--json"], "templates takes no options"),
        (vec!["list", "--json", "--json"], "--json given twice"),
        (
            vec!["list", "--project", "Bad"],
            "--project 'Bad' is not a registry name",
        ),
    ] {
        let (code, out, err) = fixture.run(&words);
        assert_eq!((code, out.as_str()), (Some(2), ""), "{words:?}");
        let mut lines = err.lines();
        assert_eq!(
            lines.next(),
            Some(format!("team models: {why}").as_str()),
            "{words:?}"
        );
        assert!(
            lines
                .next()
                .is_some_and(|line| line.starts_with("usage: team models --check")),
            "{words:?}: {err}"
        );
    }
}
