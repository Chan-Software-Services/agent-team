#![cfg(test)]

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{Map, Value, json};
use team_api::schema::{GENERATED, SCHEMA_FILE, api_schema, api_schema_json, breaking_changes};
use team_api::verbs::{Method, route};
use team_model::authority::Verb;
use team_model::error::TABLES;

fn crate_dir() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
}

fn committed() -> String {
    let path = crate_dir().join("api-v1.schema.json");
    std::fs::read_to_string(&path)
        .unwrap_or_else(|error| panic!("cannot read {}: {error}", path.display()))
}

fn parse(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or_else(|error| panic!("not JSON: {error}"))
}

fn keys(value: &Value) -> Vec<&str> {
    value
        .as_object()
        .map(Map::keys)
        .into_iter()
        .flatten()
        .map(String::as_str)
        .collect()
}

#[test]
fn the_committed_schema_is_the_generators_output() {
    assert!(
        committed() == api_schema_json(),
        "crates/team-api/api-v1.schema.json differs from team-api's wire types: run teamd generate api-schema > crates/team-api/api-v1.schema.json"
    );
}

#[test]
fn the_schema_is_pretty_json_with_its_marker_first_and_a_final_newline() {
    let text = api_schema_json();
    assert!(text.starts_with(&format!("{{\n  \"generated\": \"{GENERATED}\",\n")));
    assert!(text.ends_with("}\n"));
    assert!(!text.ends_with("\n\n"));
    assert_eq!(
        keys(&parse(&text)),
        ["generated", "$schema", "api", "verbs", "error", "$defs"]
    );
    assert_eq!(SCHEMA_FILE, "crates/team-api/api-v1.schema.json");
}

#[test]
fn every_verb_is_in_the_schema_with_its_route() {
    let schema = api_schema();
    let names: Vec<&str> = Verb::ALL.iter().map(|verb| verb.name()).collect();
    assert_eq!(keys(&schema["verbs"]), names);
    for verb in Verb::ALL {
        let (method, path) = route(*verb);
        let entry = &schema["verbs"][verb.name()];
        assert_eq!(entry["method"], json!(method.as_str()), "{verb}");
        assert_eq!(entry["path"], json!(path), "{verb}");
    }
    assert_eq!(route(Verb::Append), (Method::Post, "/v1/ledger/append"));
    assert_eq!(
        route(Verb::ReportShow),
        (Method::Get, "/v1/reports/{task}/{id}")
    );
    assert_eq!(route(Verb::LeaseStatus), (Method::Get, "/v1/lease/status"));
    assert_eq!(route(Verb::LeaseTake), (Method::Post, "/v1/lease/take"));
    assert_eq!(route(Verb::Uptake), (Method::Post, "/v1/uptake"));
}

#[test]
fn each_request_and_answer_names_its_type_and_every_named_type_is_defined() {
    let schema = api_schema();
    let verbs = &schema["verbs"];
    assert_eq!(verbs["hello"]["answer"], json!({"$ref": "#/$defs/Hello"}));
    assert_eq!(
        verbs["append"]["request"],
        json!({"$ref": "#/$defs/AppendRequest"})
    );
    assert_eq!(
        verbs["append"]["answer"],
        json!({"$ref": "#/$defs/AppendAnswer"})
    );
    assert_eq!(verbs["status"]["answer"], json!({"$ref": "#/$defs/Status"}));
    assert_eq!(
        verbs["sessions"]["answer"],
        json!({"$ref": "#/$defs/SessionsAnswer"})
    );
    assert_eq!(
        verbs["report_show"]["answer"],
        json!({"$ref": "#/$defs/ReportShowAnswer"})
    );
    for (verb, request, answer) in [
        ("uptake", Some("UptakeQuery"), "UptakeAnswer"),
        ("lease_status", None, "LeaseStatusAnswer"),
        ("lease_check", None, "LeaseCheckAnswer"),
        ("lease_take", Some("LeaseTakeRequest"), "LeaseAnswer"),
        ("lease_renew", None, "LeaseAnswer"),
        ("lease_release", Some("LeaseReleaseRequest"), "LeaseAnswer"),
        ("lease_anchor", Some("LeaseAnchorRequest"), "LeaseAnswer"),
    ] {
        let expected = request.map(|name| json!({"$ref": format!("#/$defs/{name}")}));
        assert_eq!(verbs[verb].get("request"), expected.as_ref(), "{verb}");
        assert_eq!(
            verbs[verb]["answer"],
            json!({"$ref": format!("#/$defs/{answer}")}),
            "{verb}"
        );
    }
    assert_eq!(
        schema["$defs"]["LeaseTakeRequest"]["properties"]
            .as_object()
            .map(|properties| properties.keys().cloned().collect::<Vec<_>>()),
        Some(vec!["steal".to_owned(), "accept_ledger".to_owned()])
    );
    assert_eq!(
        keys(&schema["$defs"]["LeaseAccept"]["properties"]),
        ["lines"]
    );
    assert_eq!(schema["$defs"]["LeaseAccept"].get("required"), None);
    assert_eq!(
        schema["$defs"]["LeaseAnswer"]["properties"]["warnings"]["type"],
        json!("array")
    );
    assert_eq!(schema["error"], json!({"$ref": "#/$defs/ErrorEnvelope"}));
    let text = api_schema_json();
    for name in keys(&schema["$defs"]) {
        assert!(
            text.contains(&format!("\"#/$defs/{name}\"")),
            "{name} is never named"
        );
    }
    let mut named: Vec<&str> = text
        .split("\"#/$defs/")
        .skip(1)
        .filter_map(|rest| rest.split('"').next())
        .collect();
    named.sort_unstable();
    named.dedup();
    for name in named {
        assert!(schema["$defs"].get(name).is_some(), "{name} is not defined");
    }
    assert_eq!(
        schema["$defs"]["ErrorClass"]["enum"],
        json!(["refused", "conflict", "unavailable", "bug"])
    );
    assert_eq!(
        schema["$defs"]["Activity"]["enum"],
        json!(["busy", "idle", "stalled", "waiting-on-permission", "gone"])
    );
    assert_eq!(schema["$defs"]["UptakeTool"]["enum"], json!(["codegraph"]));
    assert_eq!(
        schema["$defs"]["UptakePeriod"]["enum"],
        json!(["before", "after", "all"])
    );
    assert_eq!(
        schema["$defs"]["UptakeArm"]["enum"],
        json!(["-", "codegraph"])
    );
    assert_eq!(
        keys(&schema["$defs"]["UptakeGroup"]["properties"]),
        [
            "role",
            "period",
            "arm",
            "sessions",
            "read",
            "missing",
            "using",
            "share",
            "calls",
            "mcp",
            "cli",
            "calls_per_session",
            "calls_per_using",
            "first",
            "after_search",
            "searches_per_session",
            "reads_per_session",
            "end_context",
            "subagent_calls"
        ]
    );
    assert_eq!(
        keys(&schema["$defs"]["UptakeStopRule"]["properties"]),
        ["read", "using", "share", "under_a_third"]
    );
    assert_eq!(
        schema["$defs"]["Life"]["enum"],
        json!(["launched", "resumed", "stowed", "ended"])
    );
}

#[test]
fn an_errors_reason_is_a_string_listing_every_id_of_the_reason_tables() {
    let mut ids: Vec<&str> = TABLES
        .iter()
        .flat_map(|(_owner, rows)| rows.iter().map(|(id, _class)| *id))
        .collect();
    let owned = ids.len();
    ids.sort_unstable();
    ids.dedup();
    assert_eq!(ids.len(), owned, "an id is in two tables");
    let reason = &api_schema()["$defs"]["ErrorBody"]["properties"]["reason"];
    assert_eq!(reason["type"], json!("string"));
    assert_eq!(reason["enum"], json!(ids));
}

fn small() -> Value {
    json!({
        "generated": GENERATED,
        "api": 1,
        "verbs": {
            "hello": {"method": "GET", "path": "/v1/hello", "answer": {"$ref": "#/$defs/Hello"}}
        },
        "error": {"$ref": "#/$defs/Kind"},
        "$defs": {
            "Hello": {
                "type": "object",
                "properties": {"pid": {"type": "integer"}, "machine": {"type": "string"}},
                "required": ["pid", "machine"]
            },
            "Kind": {"type": "string", "enum": ["refused", "bug"]}
        }
    })
}

fn changed(edit: impl FnOnce(&mut Value)) -> Value {
    let mut schema = small();
    edit(&mut schema);
    schema
}

#[test]
fn an_unchanged_schema_or_one_that_only_adds_has_no_breaking_change() {
    assert_eq!(breaking_changes(&small(), &small()), Vec::<String>::new());
    let added = changed(|schema| {
        schema["$defs"]["Hello"]["properties"]["user"] = json!({"type": "string"});
        schema["$defs"]["Added"] = json!({"type": "object", "properties": {}});
        schema["verbs"]["status"] = json!({"method": "GET", "path": "/v1/status"});
        schema["verbs"]["hello"]["request"] = json!({"$ref": "#/$defs/Added"});
    });
    assert_eq!(breaking_changes(&small(), &added), Vec::<String>::new());
}

#[test]
fn a_value_added_to_an_enum_type_an_answer_reaches_is_breaking_and_named() {
    let added = changed(|schema| {
        schema["$defs"]["Kind"]["enum"] = json!(["refused", "bug", "conflict"]);
    });
    assert_eq!(
        breaking_changes(&small(), &added),
        ["Kind gained the value \"conflict\""]
    );
    let nested = |edit: fn(&mut Value)| {
        let mut schema = small();
        schema["$defs"]["Hello"]["properties"]["state"] = json!({"$ref": "#/$defs/State"});
        schema["$defs"]["State"] = json!({"type": "string", "enum": ["held", "released"]});
        edit(&mut schema);
        schema
    };
    let before = nested(|_| {});
    let after = nested(|schema| {
        schema["$defs"]["State"]["enum"] = json!(["held", "released", "deferred"]);
    });
    assert_eq!(
        breaking_changes(&before, &after),
        ["State gained the value \"deferred\""]
    );
    assert_eq!(breaking_changes(&after, &before).len(), 1);
}

#[test]
fn a_value_added_to_an_enum_type_only_a_request_reaches_is_not_breaking() {
    let before = changed(|schema| {
        schema["verbs"]["hello"]["request"] = json!({"$ref": "#/$defs/Tool"});
        schema["$defs"]["Tool"] = json!({"type": "string", "enum": ["a"]});
    });
    let mut after = before.clone();
    after["$defs"]["Tool"]["enum"] = json!(["a", "b"]);
    assert_eq!(breaking_changes(&before, &after), Vec::<String>::new());
}

fn with_a_reason_that_answers() -> Value {
    changed(|schema| {
        schema["verbs"]["hello"]["request"] = json!({"$ref": "#/$defs/Ask"});
        schema["$defs"]["Hello"]["properties"]["reason"] = json!({"type": "string"});
        schema["$defs"]["Ask"] = json!({
            "type": "object",
            "properties": {"reason": {"type": "string"}},
            "required": ["reason"]
        });
    })
}

fn reasons(schema: &mut Value, def: &str, values: &[&str]) {
    schema["$defs"][def]["properties"]["reason"] = json!({"type": "string", "enum": values});
}

#[test]
fn an_enum_added_to_an_answers_string_and_a_value_added_to_it_are_not_breaking() {
    let before = with_a_reason_that_answers();
    let mut listed = before.clone();
    reasons(&mut listed, "Hello", &["a", "b"]);
    assert_eq!(breaking_changes(&before, &listed), Vec::<String>::new());
    let mut more = before.clone();
    reasons(&mut more, "Hello", &["a", "b", "c"]);
    assert_eq!(breaking_changes(&listed, &more), Vec::<String>::new());
    assert_eq!(breaking_changes(&more, &listed).len(), 1);
}

#[test]
fn a_value_removed_from_a_strings_enum_is_breaking_and_named() {
    let mut two = with_a_reason_that_answers();
    reasons(&mut two, "Hello", &["a", "b"]);
    let mut one = with_a_reason_that_answers();
    reasons(&mut one, "Hello", &["a"]);
    assert_eq!(
        breaking_changes(&two, &one),
        ["Hello.reason lost the value \"b\""]
    );
}

#[test]
fn an_enum_added_to_a_requests_string_is_breaking_and_one_removed_is_not() {
    let plain = with_a_reason_that_answers();
    let mut narrowed = plain.clone();
    reasons(&mut narrowed, "Ask", &["a"]);
    assert_eq!(
        breaking_changes(&plain, &narrowed),
        [r#"Ask.reason was narrowed from {"type":"string"} to {"type":"string","enum":["a"]}"#]
    );
    assert_eq!(breaking_changes(&narrowed, &plain), Vec::<String>::new());
}

#[test]
fn a_string_retyped_by_more_than_its_enum_is_still_retyped() {
    let plain = with_a_reason_that_answers();
    let mut retyped = plain.clone();
    retyped["$defs"]["Hello"]["properties"]["reason"] = json!({"type": "integer"});
    assert_eq!(
        breaking_changes(&plain, &retyped),
        [r#"Hello.reason was retyped from {"type":"string"} to {"type":"integer"}"#]
    );
}

fn without_machine() -> Value {
    changed(|schema| {
        if let Some(properties) = schema["$defs"]["Hello"]["properties"].as_object_mut() {
            properties.remove("machine");
        }
    })
}

fn with_pid_as_a_string() -> Value {
    changed(|schema| {
        schema["$defs"]["Hello"]["properties"]["pid"] = json!({"type": "string"});
    })
}

const PID_RETYPED: &str = r#"Hello.pid was retyped from {"type":"integer"} to {"type":"string"}"#;

#[test]
fn a_removed_or_retyped_property_is_breaking_and_named() {
    assert_eq!(
        breaking_changes(&small(), &without_machine()),
        ["Hello.machine was removed"]
    );
    assert_eq!(
        breaking_changes(&small(), &with_pid_as_a_string()),
        [PID_RETYPED]
    );
}

#[test]
fn a_removed_type_value_or_verb_and_a_moved_route_are_breaking_and_named() {
    let broken = changed(|schema| {
        if let Some(defs) = schema["$defs"].as_object_mut() {
            defs.remove("Hello");
        }
        schema["$defs"]["Kind"]["enum"] = json!(["refused"]);
        schema["error"] = json!({"$ref": "#/$defs/Other"});
    });
    assert_eq!(
        breaking_changes(&small(), &broken),
        [
            "the type Hello was removed",
            "Kind lost the value \"bug\"",
            r##"the error was retyped from {"$ref":"#/$defs/Kind"} to {"$ref":"#/$defs/Other"}"##,
        ]
    );
    let moved = changed(|schema| {
        schema["verbs"]["hello"]["path"] = json!("/v1/hi");
        schema["verbs"]["hello"]["answer"] = json!({"$ref": "#/$defs/Kind"});
    });
    assert_eq!(
        breaking_changes(&small(), &moved),
        [
            r#"the verb hello's path was changed from "/v1/hello" to "/v1/hi""#,
            r##"the verb hello's answer was changed from {"$ref":"#/$defs/Hello"} to {"$ref":"#/$defs/Kind"}"##,
        ]
    );
    let gone = changed(|schema| schema["verbs"] = json!({}));
    assert_eq!(
        breaking_changes(&small(), &gone),
        ["the verb hello was removed"]
    );
    let retyped_def = changed(|schema| schema["$defs"]["Kind"] = json!({"type": "integer"}));
    assert_eq!(
        breaking_changes(&small(), &retyped_def),
        [
            r#"the type Kind was retyped from {"type":"string","enum":["refused","bug"]} to {"type":"integer"}"#
        ]
    );
}

fn git(dir: &Path, args: &[&str]) -> Option<String> {
    let output = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args(args)
        .output()
        .ok()?;
    output
        .status
        .success()
        .then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

fn published_versions(repo: &Path) -> Vec<(String, String)> {
    let published = if git(repo, &["rev-parse", "--verify", "--quiet", "origin/dev"]).is_some() {
        "origin/dev"
    } else {
        "HEAD"
    };
    let schema_from_the_root = format!(":/{SCHEMA_FILE}");
    let Some(log) = git(
        repo,
        &[
            "log",
            "--first-parent",
            "--format=%H",
            published,
            "--",
            &schema_from_the_root,
        ],
    ) else {
        eprintln!("not a git checkout: only the working tree's schema is compared");
        return Vec::new();
    };
    let mut shas: Vec<&str> = log.lines().collect();
    let bases = git(repo, &["merge-base", "--all", "HEAD", published]);
    if let Some(bases) = &bases {
        let held =
            git(repo, &["rev-list", "HEAD"]).unwrap_or_else(|| panic!("git rev-list HEAD failed"));
        let held: HashSet<&str> = held.lines().collect();
        shas.retain(|sha| held.contains(sha));
        shas.extend(bases.lines());
    }
    shas.into_iter()
        .map(|sha| {
            let text = git(repo, &["show", &format!("{sha}:{SCHEMA_FILE}")])
                .unwrap_or_else(|| panic!("git show {sha}:{SCHEMA_FILE} failed"));
            (sha.to_owned(), text)
        })
        .collect()
}

#[test]
fn no_committed_version_of_the_schema_loses_or_retypes_what_the_generator_now_gives() {
    let generated = api_schema();
    let mut versions = vec![("the working tree".to_owned(), committed())];
    versions.extend(published_versions(&crate_dir()));
    for (version, text) in versions {
        let problems = breaking_changes(&parse(&text), &generated);
        assert!(
            problems.is_empty(),
            "{SCHEMA_FILE} as of {version} is broken by the generator's output, and only a version dev published that this checkout is built on binds it, the working tree's being the next one: {}",
            problems.join("; ")
        );
    }
}

fn git_in_scratch(repo: &Path, args: &[&str]) {
    let output = Command::new("git")
        .arg("-C")
        .arg(repo)
        .args(args)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_AUTHOR_NAME", "test")
        .env("GIT_AUTHOR_EMAIL", "test@example.invalid")
        .env("GIT_COMMITTER_NAME", "test")
        .env("GIT_COMMITTER_EMAIL", "test@example.invalid")
        .output()
        .unwrap_or_else(|error| panic!("cannot run git: {error}"));
    assert!(
        output.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
}

fn commit_schema(repo: &Path, schema: &Value) {
    let path = repo.join(SCHEMA_FILE);
    std::fs::create_dir_all(path.parent().unwrap_or(repo))
        .and_then(|()| std::fs::write(&path, format!("{schema:#}\n")))
        .unwrap_or_else(|error| panic!("cannot write {}: {error}", path.display()));
    git_in_scratch(repo, &["add", "--all"]);
    git_in_scratch(repo, &["commit", "--quiet", "--message", "schema"]);
}

fn with_user() -> Value {
    changed(|schema| {
        schema["$defs"]["Hello"]["properties"]["user"] = json!({"type": "string"});
    })
}

fn scratch_dev() -> tempfile::TempDir {
    let scratch = tempfile::tempdir().unwrap_or_else(|error| panic!("no temp dir: {error}"));
    git_in_scratch(scratch.path(), &["init", "--quiet", "--initial-branch=dev"]);
    commit_schema(scratch.path(), &small());
    scratch
}

fn branch_behind_a_dev_that_added_a_field() -> tempfile::TempDir {
    let scratch = scratch_dev();
    let repo = scratch.path();
    git_in_scratch(repo, &["switch", "--quiet", "--create", "work"]);
    git_in_scratch(
        repo,
        &["commit", "--quiet", "--allow-empty", "--message", "work"],
    );
    git_in_scratch(repo, &["switch", "--quiet", "dev"]);
    commit_schema(repo, &with_user());
    git_in_scratch(repo, &["update-ref", "refs/remotes/origin/dev", "dev"]);
    git_in_scratch(repo, &["switch", "--quiet", "work"]);
    scratch
}

fn broken_in(repo: &Path, generated: &Value) -> Vec<String> {
    let mut problems: Vec<String> = published_versions(repo)
        .iter()
        .flat_map(|(_, text)| breaking_changes(&parse(text), generated))
        .collect();
    problems.sort_unstable();
    problems.dedup();
    problems
}

#[test]
fn a_branch_behind_a_dev_that_added_a_field_breaks_nothing() {
    let scratch = branch_behind_a_dev_that_added_a_field();
    assert_eq!(broken_in(scratch.path(), &small()), Vec::<String>::new());
}

#[test]
fn a_field_published_at_the_branchs_base_may_not_be_removed_or_retyped() {
    let scratch = branch_behind_a_dev_that_added_a_field();
    assert_eq!(
        broken_in(scratch.path(), &without_machine()),
        ["Hello.machine was removed"]
    );
    assert_eq!(
        broken_in(scratch.path(), &with_pid_as_a_string()),
        [PID_RETYPED]
    );
    git_in_scratch(
        scratch.path(),
        &["merge", "--quiet", "--no-edit", "origin/dev"],
    );
    assert_eq!(
        broken_in(scratch.path(), &small()),
        ["Hello.user was removed"]
    );
}

#[test]
fn a_field_of_a_commit_the_branch_is_stacked_on_binds_it_once_dev_merged_that_commit() {
    let scratch = scratch_dev();
    let repo = scratch.path();
    git_in_scratch(repo, &["switch", "--quiet", "--create", "feature"]);
    commit_schema(repo, &with_user());
    git_in_scratch(repo, &["switch", "--quiet", "--create", "stacked"]);
    git_in_scratch(repo, &["switch", "--quiet", "dev"]);
    git_in_scratch(
        repo,
        &["merge", "--quiet", "--no-ff", "--no-edit", "feature"],
    );
    git_in_scratch(repo, &["update-ref", "refs/remotes/origin/dev", "dev"]);
    git_in_scratch(repo, &["switch", "--quiet", "stacked"]);
    assert_eq!(broken_in(repo, &small()), ["Hello.user was removed"]);
}

#[test]
fn with_no_history_shared_with_dev_every_version_dev_published_is_compared() {
    let scratch = branch_behind_a_dev_that_added_a_field();
    let repo = scratch.path();
    git_in_scratch(repo, &["switch", "--quiet", "--orphan", "unrelated"]);
    std::fs::write(repo.join("unrelated"), "")
        .unwrap_or_else(|error| panic!("cannot write unrelated: {error}"));
    commit_schema(repo, &small());
    assert_eq!(broken_in(repo, &small()), ["Hello.user was removed"]);
}
