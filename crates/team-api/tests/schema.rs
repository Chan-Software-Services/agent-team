#![cfg(test)]

use std::path::{Path, PathBuf};
use std::process::Command;

use serde_json::{Map, Value, json};
use team_api::schema::{GENERATED, SCHEMA_FILE, api_schema, api_schema_json, breaking_changes};
use team_api::verbs::{Method, route};
use team_model::authority::Verb;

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
        schema["$defs"]["Kind"]["enum"] = json!(["refused", "bug", "conflict"]);
        schema["verbs"]["status"] = json!({"method": "GET", "path": "/v1/status"});
        schema["verbs"]["hello"]["request"] = json!({"$ref": "#/$defs/Added"});
    });
    assert_eq!(breaking_changes(&small(), &added), Vec::<String>::new());
}

#[test]
fn a_removed_or_retyped_property_is_breaking_and_named() {
    let removed = changed(|schema| {
        if let Some(properties) = schema["$defs"]["Hello"]["properties"].as_object_mut() {
            properties.remove("machine");
        }
    });
    assert_eq!(
        breaking_changes(&small(), &removed),
        ["Hello.machine was removed"]
    );
    let retyped = changed(|schema| {
        schema["$defs"]["Hello"]["properties"]["pid"] = json!({"type": "string"});
    });
    assert_eq!(
        breaking_changes(&small(), &retyped),
        [r#"Hello.pid was retyped from {"type":"integer"} to {"type":"string"}"#]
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

#[test]
fn no_committed_version_of_the_schema_loses_or_retypes_what_the_generator_now_gives() {
    let dir = crate_dir();
    let generated = api_schema();
    let mut versions = vec![("the working tree".to_owned(), committed())];
    let published = if git(&dir, &["rev-parse", "--verify", "--quiet", "origin/dev"]).is_some() {
        "origin/dev"
    } else {
        "HEAD"
    };
    if let Some(log) = git(
        &dir,
        &[
            "log",
            "--first-parent",
            "--format=%H",
            published,
            "--",
            "api-v1.schema.json",
        ],
    ) {
        for sha in log.lines() {
            let text = git(&dir, &["show", &format!("{sha}:{SCHEMA_FILE}")])
                .unwrap_or_else(|| panic!("git show {sha}:{SCHEMA_FILE} failed"));
            versions.push((sha.to_owned(), text));
        }
    } else {
        eprintln!("not a git checkout: only the working tree's schema is compared");
    }
    for (version, text) in versions {
        let problems = breaking_changes(&parse(&text), &generated);
        assert!(
            problems.is_empty(),
            "{SCHEMA_FILE} as of {version} is broken by the generator's output, and only a version dev published binds a client, the working tree's being the next one: {}",
            problems.join("; ")
        );
    }
}
