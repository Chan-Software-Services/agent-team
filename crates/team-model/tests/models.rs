#![cfg(test)]

use serde_json::json;
use team_model::error::ConfigReason;
use team_model::models::{
    self, Axis, CATEGORIES, Mode, Models, TEMPLATES, is_category, is_project_name, roles,
    template_category,
};
use team_model::registry::python_json;

fn names() -> Result<Vec<String>, String> {
    Ok(vec!["alpha".to_owned(), "beta".to_owned()])
}

fn read(text: &str) -> Models {
    Models::parse(text, Mode::Read, &mut names).expect("a good file")
}

fn problems(text: &str, mode: Mode) -> Vec<String> {
    match Models::parse(text, mode, &mut names) {
        Err(ConfigReason::ModelsProblems(problems)) => problems,
        other => panic!("expected problems, got {other:?}"),
    }
}

fn chose(models: &Models, category: &str, project: Option<&str>, path: Option<&str>) -> String {
    let resolved = models.resolve(category, project, path);
    python_json(&resolved.json(), false)
}

#[test]
fn the_table_has_thirty_two_categories_and_seven_roles_in_order() {
    assert_eq!(CATEGORIES.len(), 32);
    assert_eq!(CATEGORIES[31], "consultant");
    assert_eq!(CATEGORIES[0], "default");
    assert_eq!(
        roles().collect::<Vec<_>>(),
        [
            "coordinator",
            "assistant",
            "planner",
            "builder",
            "reviewer",
            "ops",
            "topic"
        ]
    );
    assert!(TEMPLATES.iter().all(|(_, category)| is_category(category)));
    assert_eq!(template_category("retro"), Some("planner.retro"));
    assert_eq!(template_category("notes-look"), Some("planner.notes-look"));
    assert_eq!(
        CATEGORIES
            .iter()
            .skip_while(|c| **c != "planner.queue-audit")
            .nth(1),
        Some(&"planner.notes-look")
    );
    assert_eq!(template_category("guide"), Some("builder"));
    assert_eq!(template_category("resume"), None);
}

#[test]
fn a_project_name_has_a_registry_names_form() {
    for good in ["a", "agent-team", "0x", "a-1"] {
        assert!(is_project_name(good), "{good}");
    }
    for bad in ["", "-a", "A", "a_b", "a b", "é"] {
        assert!(!is_project_name(bad), "{bad:?}");
    }
}

#[test]
fn resolve_prints_the_axes_in_the_specs_order_with_the_line_of_each() {
    let models = read(
        "\"default\" = { model = \"opus\", effort = \"high\" }\n\"planner\" = { subagent_model = \"haiku\", subagent_effort = \"low\" }\n\"planner.research\" = { model = \"sonnet\", subagent_effort = \"medium\" }\n",
    );
    assert_eq!(
        chose(&models, "planner.research", None, None),
        "{\"category\": \"planner.research\", \"present\": true, \"model\": \"sonnet\", \"model_line\": \"planner.research\", \"effort\": \"high\", \"effort_line\": \"default\", \"subagent_model\": \"haiku\", \"subagent_line\": \"planner\", \"subagent_effort\": \"medium\", \"subagent_effort_line\": \"planner.research\"}"
    );
}

#[test]
fn a_missing_file_resolves_to_present_false_and_every_axis_null() {
    assert_eq!(
        chose(
            &Models::absent(),
            "builder.ticket",
            Some("alpha"),
            Some("small")
        ),
        "{\"category\": \"builder.ticket\", \"present\": false, \"model\": null, \"model_line\": null, \"effort\": null, \"effort_line\": null, \"subagent_model\": null, \"subagent_line\": null, \"subagent_effort\": null, \"subagent_effort_line\": null}"
    );
}

#[test]
fn the_deeper_category_wins_over_a_project_and_a_project_over_a_path() {
    let models = read(
        "\"default project=alpha\" = { model = \"sonnet\", effort = \"low\" }\n\"builder\" = { model = \"opus\" }\n\"builder path=small\" = { model = \"haiku\", effort = \"medium\" }\n\"builder project=alpha\" = { effort = \"max\" }\n",
    );
    let builder = models.resolve("builder.ticket", Some("alpha"), Some("small"));
    let model = builder.pick(Axis::Model).expect("a model");
    assert_eq!(
        (model.value.as_str(), model.line.as_str()),
        ("haiku", "builder path=small")
    );
    let effort = builder.pick(Axis::Effort).expect("an effort");
    assert_eq!(
        (effort.value.as_str(), effort.line.as_str()),
        ("max", "builder project=alpha")
    );
    let reviewer = models.resolve("reviewer", Some("alpha"), Some("small"));
    assert_eq!(
        reviewer.pick(Axis::Model).map(|pick| pick.line.as_str()),
        Some("default project=alpha")
    );
}

#[test]
fn a_launch_with_no_project_or_path_matches_only_lines_without_that_qualifier() {
    let models = read(
        "\"builder\" = { model = \"opus\" }\n\"builder project=alpha\" = { model = \"sonnet\" }\n\"builder path=small\" = { effort = \"low\" }\n",
    );
    let bare = models.resolve("builder", None, None);
    assert_eq!(
        bare.pick(Axis::Model).map(|pick| pick.value.as_str()),
        Some("opus")
    );
    assert!(bare.pick(Axis::Effort).is_none());
    let other = models.resolve("builder", Some("beta"), None);
    assert_eq!(
        other.pick(Axis::Model).map(|pick| pick.value.as_str()),
        Some("opus")
    );
}

#[test]
fn list_is_every_category_in_order_and_its_table_aligns_the_columns() {
    let models = read(
        "\"default\" = { model = \"opus\", effort = \"high\" }\n\"reviewer.rereview\" = { model = \"sonnet\" }\n\"planner\" = { subagent_model = \"haiku\" }\n",
    );
    let rows = models.list(None, None);
    assert_eq!(rows.len(), 32);
    assert_eq!(
        rows.iter()
            .map(|row| row.category.as_str())
            .collect::<Vec<_>>(),
        CATEGORIES
    );
    let text = models::table(&rows);
    let lines: Vec<&str> = text.lines().collect();
    assert_eq!(lines.len(), 33);
    assert_eq!(
        lines[0],
        "category                      model   from               effort  from"
    );
    assert_eq!(
        lines[6],
        "planner                       opus    default            high    default  subagent_model haiku from planner"
    );
    assert_eq!(
        lines[25],
        "reviewer.rereview             sonnet  reviewer.rereview  high    default"
    );
    let absent = models::table(&Models::absent().list(None, None));
    assert_eq!(
        absent.lines().nth(1),
        Some("default                       -      -     -       -")
    );
}

#[test]
fn a_model_is_an_alias_or_a_claude_name_optionally_with_1m_or_default() {
    for good in [
        "opus",
        "sonnet",
        "haiku",
        "fable",
        "default",
        "opus[1m]",
        "claude-sonnet-5-5",
        "claude-sonnet-5.5[1m]",
    ] {
        let text = format!("\"default\" = {{ model = \"{good}\" }}");
        assert!(
            Models::parse(&text, Mode::Check, &mut names).is_ok(),
            "{good}"
        );
    }
    for bad in [
        "",
        "gpt",
        "Opus",
        "claude-",
        "claude-A",
        "[1m]",
        "opus[2m]",
        "opus[1m][1m]",
        "default[1m]",
    ] {
        let text = format!("\"default\" = {{ model = \"{bad}\" }}");
        assert_eq!(
            problems(&text, Mode::Read),
            [format!(
                "\"default\": model: '{bad}' is not {}",
                models::MODEL_FORM
            )],
            "{bad:?}"
        );
    }
}

#[test]
fn an_effort_is_one_of_the_levels_or_default() {
    assert!(
        Models::parse(
            "\"default\" = { effort = \"xhigh\", subagent_effort = \"default\" }",
            Mode::Check,
            &mut names
        )
        .is_ok()
    );
    assert_eq!(
        problems("\"default\" = { effort = \"hgh\" }", Mode::Read),
        ["\"default\": effort: 'hgh' is not one of low, medium, high, xhigh, max, default"]
    );
}

#[test]
fn check_names_each_problem_in_the_files_order_with_the_keys_before_the_values() {
    let found = problems(
        "\"default\" = { model = \"opus\" }\n\"reviewr\" = { model = \"sonnet\" }\n\"builder team=x\" = { model = \"sonnet\" }\n\"builder path=small project=alpha\" = { model = \"sonnet\" }\n\"builder project=nowhere\" = { model = \"sonnet\" }\n\"builder path=huge\" = { model = \"sonnet\" }\n\"planner\" = { modle = \"sonnet\" }\n\"ops\" = \"opus\"\n\"ops.load-check\" = { subagent_model = \"claude-\", subagent_effort = 3 }\n\"builder  path=small\" = { model = \"sonnet\" }\n\"coordinator project=alpha\" = { model = \"sonnet\" }\n\"builder.ticket\" = {}\n\" builder\" = { model = \"opus\" }\n\"builder project\" = { model = \"opus\" }\n\"builder path=small path=small\" = { model = \"opus\" }\n",
        Mode::Check,
    );
    let known = CATEGORIES.join(", ");
    assert_eq!(
        found,
        [
            format!("\"reviewr\": unknown category 'reviewr'; known: {known}"),
            "\"builder team=x\": unknown qualifier 'team'; one of project, path".to_owned(),
            "\"builder path=small project=alpha\": the qualifiers go project= first, then path=, each at most once".to_owned(),
            "\"builder project=nowhere\": project 'nowhere' is not in the registry; known: alpha, beta".to_owned(),
            "\"builder path=huge\": unknown path 'huge'; one of feature, bug, small, research, retro, architecture, memory-review, queue-audit, notes-look, topic, optimize".to_owned(),
            "\"planner\": unknown field 'modle'; one of model, effort, subagent_model, subagent_effort".to_owned(),
            "\"ops\": must be an inline table, such as { model = \"opus\", effort = \"high\" }".to_owned(),
            format!("\"ops.load-check\": subagent_model: 'claude-' is not {}", models::MODEL_FORM),
            "\"ops.load-check\": subagent_effort: must be a string".to_owned(),
            "\"builder  path=small\": single spaces between the category and each qualifier, none around them".to_owned(),
            "\"coordinator project=alpha\": a coordinator launch has no project and no path, so this line would never match".to_owned(),
            "\"builder.ticket\": names no field; one of model, effort, subagent_model, subagent_effort".to_owned(),
            "\" builder\": single spaces between the category and each qualifier, none around them".to_owned(),
            "\"builder project\": 'project' is not a qualifier, project=<name> or path=<path>".to_owned(),
            "\"builder path=small path=small\": the qualifiers go project= first, then path=, each at most once".to_owned(),
        ]
    );
    let error = ConfigReason::ModelsProblems(vec!["a".to_owned(), "b".to_owned()]);
    assert_eq!(error.to_string(), "models.toml: a\nmodels.toml: b");
}

#[test]
fn a_bare_dotted_key_is_a_nested_table_and_the_problem_says_to_quote_it() {
    assert_eq!(
        problems(
            "\"default\" = { model = \"opus\" }\nreviewer.rereview = { model = \"sonnet\" }\n",
            Mode::Read
        ),
        ["reviewer.rereview: quote the key: \"reviewer.rereview\""]
    );
}

#[test]
fn an_unknown_field_is_refused_by_check_and_passed_over_by_a_read() {
    let text = "\"default\" = { model = \"opus\" }\n\"planner\" = { modle = \"sonnet\", effort = \"low\" }\n";
    assert_eq!(
        problems(text, Mode::Check),
        [
            "\"planner\": unknown field 'modle'; one of model, effort, subagent_model, subagent_effort"
        ]
    );
    let models = read(text);
    assert_eq!(models.lines().len(), 2);
    let picked = models.resolve("planner.feature", None, None);
    assert_eq!(
        picked.pick(Axis::Effort).map(|pick| pick.value.as_str()),
        Some("low")
    );
    let hard = "\"planner\" = { modle = \"sonnet\", effort = \"hgh\" }\n";
    assert_eq!(problems(hard, Mode::Read).len(), 1);
    assert!(problems(hard, Mode::Read)[0].contains("effort: 'hgh'"));
}

#[test]
fn a_file_that_is_not_toml_is_named_with_its_line_and_column() {
    let Err(error) = Models::parse(
        "\"default\" = { model = \"opus\" }\n\"reviewer\" = { model = }\n",
        Mode::Check,
        &mut names,
    ) else {
        panic!("not TOML");
    };
    assert_eq!(
        error,
        ConfigReason::ModelsNotToml {
            line: 2,
            column: 24,
            why: "invalid literal string, expected `'`".to_owned()
        }
    );
    assert_eq!(
        error.to_string(),
        "models.toml: line 2, column 24: not valid TOML: invalid literal string, expected `'`"
    );
}

#[test]
fn the_registry_is_asked_once_and_only_for_a_project_key() {
    let asked = std::cell::Cell::new(0);
    let mut ask = || {
        asked.set(asked.get() + 1);
        names()
    };
    Models::parse("\"default\" = { model = \"opus\" }", Mode::Check, &mut ask).expect("good");
    assert_eq!(asked.get(), 0);
    Models::parse(
        "\"builder project=alpha\" = { model = \"opus\" }\n\"reviewer project=beta\" = { model = \"opus\" }\n",
        Mode::Check,
        &mut ask,
    )
    .expect("good");
    assert_eq!(asked.get(), 1);
}

#[test]
fn a_registry_that_cannot_be_read_refuses_a_project_key_with_its_reason() {
    let mut broken = || {
        Err("team project --list failed: team project: no registry at /t/projects.toml".to_owned())
    };
    let Err(ConfigReason::ModelsProblems(found)) = Models::parse(
        "\"builder project=alpha\" = { model = \"opus\" }",
        Mode::Read,
        &mut broken,
    ) else {
        panic!("refused");
    };
    assert_eq!(
        found,
        [
            "\"builder project=alpha\": cannot check project 'alpha': team project --list failed: team project: no registry at /t/projects.toml"
        ]
    );
}

#[test]
fn a_key_with_non_ascii_letters_is_quoted_as_python_prints_it() {
    assert_eq!(
        problems("\"é\" = { model = \"opus\" }", Mode::Read),
        [format!(
            "\"\\u00e9\": unknown category 'é'; known: {}",
            CATEGORIES.join(", ")
        )]
    );
}

#[test]
fn a_table_header_is_a_line_too() {
    let models = read("[default]\nmodel = \"opus\"\n");
    assert!(chose(&models, "builder", None, None).contains("\"model_line\": \"default\""));
    assert_eq!(json!(models.lines().len()), json!(1));
}

#[test]
fn the_consultant_resolves_through_default_and_through_its_own_line_and_is_no_launch_role() {
    assert!(is_category("consultant"));
    assert!(!roles().any(|role| role == "consultant"));
    let through_default = read("\"default\" = { model = \"opus\", effort = \"high\" }\n").resolve(
        "consultant",
        None,
        None,
    );
    assert_eq!(
        through_default
            .pick(Axis::Model)
            .map(|pick| pick.line.as_str()),
        Some("default")
    );
    let own = read(
        "\"default\" = { model = \"opus\", effort = \"high\" }\n\"consultant\" = { model = \"sonnet\" }\n",
    )
    .resolve("consultant", None, None);
    assert_eq!(
        own.pick(Axis::Model)
            .map(|pick| (pick.value.as_str(), pick.line.as_str())),
        Some(("sonnet", "consultant"))
    );
    assert_eq!(
        own.pick(Axis::Effort)
            .map(|pick| (pick.value.as_str(), pick.line.as_str())),
        Some(("high", "default"))
    );
}

#[test]
fn a_project_or_a_path_on_the_consultant_is_refused() {
    let found = problems(
        "\"default\" = { model = \"opus\" }\n\"consultant project=alpha\" = { model = \"sonnet\" }\n\"consultant path=small\" = { model = \"sonnet\" }\n",
        Mode::Check,
    );
    assert_eq!(
        found,
        [
            "\"consultant project=alpha\": a consultant launch has no project and no path, so this line would never match",
            "\"consultant path=small\": a consultant launch has no project and no path, so this line would never match",
        ]
    );
}
