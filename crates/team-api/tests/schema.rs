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
            "hello": {"method": "GET", "path": "/v1/hello", "answer": {"$ref": "#/$defs/Hello"}},
            "say": {
                "method": "POST",
                "path": "/v1/say",
                "request": {"$ref": "#/$defs/Say"},
                "answer": {"$ref": "#/$defs/Said"}
            },
            "bye": {"method": "POST", "path": "/v1/bye"}
        },
        "error": {"$ref": "#/$defs/Kind"},
        "$defs": {
            "Hello": {
                "type": "object",
                "properties": {
                    "pid": {"type": "integer"},
                    "machine": {"type": "string"},
                    "mood": {"$ref": "#/$defs/Mood"}
                },
                "required": ["pid", "machine"]
            },
            "Kind": {"type": "string", "enum": ["refused", "bug"]},
            "Mood": {"type": "string", "enum": ["calm", "busy"]},
            "Say": {
                "type": "object",
                "properties": {
                    "text": {"type": "string"},
                    "tone": {"$ref": "#/$defs/Tone"},
                    "to": {"$ref": "#/$defs/To"},
                    "place": {"$ref": "#/$defs/Place"}
                },
                "required": ["text"]
            },
            "Tone": {"type": "string", "enum": ["plain", "loud"]},
            "To": {"anyOf": [{"type": "string"}, {"type": "integer"}]},
            "Place": {
                "type": "object",
                "properties": {"channel": {"type": "string"}, "thread": {"type": "string"}},
                "required": ["channel"]
            },
            "Said": {
                "type": "object",
                "properties": {"at": {"type": "string"}, "place": {"$ref": "#/$defs/Place"}},
                "required": ["at"],
                "oneOf": [
                    {
                        "type": "object",
                        "properties": {"kind": {"type": "string", "const": "posted"}, "id": {"type": "string"}},
                        "required": ["kind", "id"]
                    },
                    {
                        "type": "object",
                        "properties": {"kind": {"type": "string", "const": "held"}, "why": {"type": "string"}},
                        "required": ["kind"]
                    }
                ]
            }
        }
    })
}

fn changed(edit: impl FnOnce(&mut Value)) -> Value {
    let mut schema = small();
    edit(&mut schema);
    schema
}

#[test]
fn an_unchanged_schema_or_one_that_only_adds_what_no_client_misses_has_no_breaking_change() {
    assert_eq!(breaking_changes(&small(), &small()), Vec::<String>::new());
    let added = changed(|schema| {
        schema["$defs"]["Say"]["properties"]["volume"] = json!({"type": "integer"});
        schema["$defs"]["Hello"]["properties"]["user"] = json!({"type": "string"});
        schema["$defs"]["Hello"]["required"] = json!(["pid", "machine", "user"]);
        schema["$defs"]["Tone"]["enum"] = json!(["plain", "loud", "soft"]);
        schema["$defs"]["To"]["anyOf"] =
            json!([{"type": "string"}, {"type": "integer"}, {"type": "boolean"}]);
        schema["$defs"]["Added"] = json!({"type": "object", "properties": {}});
        schema["verbs"]["status"] = json!({"method": "GET", "path": "/v1/status"});
        schema["verbs"]["bye"]["answer"] = json!({"$ref": "#/$defs/Hello"});
    });
    assert_eq!(breaking_changes(&small(), &added), Vec::<String>::new());
}

#[test]
fn a_request_property_that_became_required_new_or_old_is_breaking_and_named() {
    let required = changed(|schema| {
        schema["$defs"]["Say"]["properties"]["volume"] = json!({"type": "integer"});
        schema["$defs"]["Say"]["required"] = json!(["text", "tone", "volume"]);
    });
    assert_eq!(
        breaking_changes(&small(), &required),
        [
            "Say.tone became required in a request",
            "Say.volume became required in a request",
        ]
    );
}

#[test]
fn an_answer_property_no_longer_required_is_breaking_and_named() {
    let optional = changed(|schema| schema["$defs"]["Hello"]["required"] = json!(["pid"]));
    assert_eq!(
        breaking_changes(&small(), &optional),
        ["Hello.machine is no longer required in an answer"]
    );
}

#[test]
fn an_enum_an_answer_or_the_error_reaches_that_gained_a_value_is_breaking_and_named() {
    let gained = changed(|schema| {
        schema["$defs"]["Kind"]["enum"] = json!(["refused", "bug", "conflict"]);
        schema["$defs"]["Mood"]["enum"] = json!(["calm", "busy", "sleepy"]);
    });
    assert_eq!(
        breaking_changes(&small(), &gained),
        [
            r#"Kind gained the value "conflict" in an answer"#,
            r#"Mood gained the value "sleepy" in an answer"#,
        ]
    );
}

const LOST_BRANCH: &str = r#"{"type":"object","properties":{"kind":{"type":"string","const":"lost"}},"required":["kind"]}"#;

#[test]
fn a_one_of_in_an_answer_that_gained_a_branch_is_breaking_and_named_beside_properties() {
    let gained = changed(|schema| {
        if let Some(branches) = schema["$defs"]["Said"]["oneOf"].as_array_mut() {
            branches.push(parse(LOST_BRANCH));
        }
    });
    assert_eq!(
        breaking_changes(&small(), &gained),
        [format!(
            "Said gained the oneOf branch {LOST_BRANCH} in an answer"
        )]
    );
}

#[test]
fn a_lost_branch_is_breaking_in_a_request_too_and_a_kept_one_is_compared_with_its_tags() {
    let lost = changed(|schema| {
        schema["$defs"]["To"]["anyOf"] = json!([{"type": "string"}]);
        if let Some(branches) = schema["$defs"]["Said"]["oneOf"].as_array_mut() {
            branches.pop();
        }
        schema["$defs"]["Said"]["oneOf"][0]["properties"]["id"] = json!({"type": "integer"});
        schema["$defs"]["Said"]["oneOf"][0]["required"] = json!(["kind"]);
    });
    assert_eq!(
        breaking_changes(&small(), &lost),
        [
            r#"To lost the anyOf branch {"type":"integer"}"#,
            r#"Said[kind="posted"].id was retyped from {"type":"string"} to {"type":"integer"}"#,
            r#"Said[kind="posted"].id is no longer required in an answer"#,
            r#"Said lost the oneOf branch {"type":"object","properties":{"kind":{"type":"string","const":"held"},"why":{"type":"string"}},"required":["kind"]}"#,
        ]
    );
}

#[test]
fn a_verb_that_gained_a_request_is_breaking_and_named() {
    let gained = changed(|schema| {
        schema["verbs"]["bye"]["request"] = json!({"$ref": "#/$defs/Tone"});
    });
    assert_eq!(
        breaking_changes(&small(), &gained),
        [r##"the verb bye gained a request {"$ref":"#/$defs/Tone"}"##]
    );
}

#[test]
fn a_type_both_directions_reach_or_neither_does_is_held_to_both() {
    let required = changed(|schema| {
        schema["$defs"]["Place"]["properties"]["server"] = json!({"type": "string"});
        schema["$defs"]["Place"]["required"] = json!(["channel", "server"]);
    });
    assert_eq!(
        breaking_changes(&small(), &required),
        ["Place.server became required in a request"]
    );
    let optional = changed(|schema| schema["$defs"]["Place"]["required"] = json!([]));
    assert_eq!(
        breaking_changes(&small(), &optional),
        ["Place.channel is no longer required in an answer"]
    );
    let spare = changed(|schema| schema["$defs"]["Spare"] = json!({"enum": ["a"]}));
    let gained = changed(|schema| schema["$defs"]["Spare"] = json!({"enum": ["a", "b"]}));
    assert_eq!(
        breaking_changes(&spare, &gained),
        [r#"Spare gained the value "b" in an answer"#]
    );
    let spare = changed(|schema| {
        schema["$defs"]["Spare2"] =
            json!({"type": "object", "properties": {"size": {"type": "integer"}}});
    });
    let required = changed(|schema| {
        schema["$defs"]["Spare2"] = json!({
            "type": "object",
            "properties": {"size": {"type": "integer"}},
            "required": ["size"]
        });
    });
    assert_eq!(
        breaking_changes(&spare, &required),
        ["Spare2.size became required in a request"]
    );
}

#[test]
fn a_type_is_held_by_where_it_is_reached_in_the_old_schema_or_the_new() {
    let moved = changed(|schema| {
        schema["$defs"]["Hello"]["properties"]["tone"] = json!({"$ref": "#/$defs/Tone"});
        schema["$defs"]["Tone"]["enum"] = json!(["plain", "loud", "soft"]);
    });
    assert_eq!(
        breaking_changes(&small(), &moved),
        [r#"Tone gained the value "soft" in an answer"#]
    );
    let moved_out = changed(|schema| {
        if let Some(hello) = schema["$defs"]["Hello"]["properties"].as_object_mut() {
            hello.remove("mood");
        }
        schema["$defs"]["Say"]["properties"]["mood"] = json!({"$ref": "#/$defs/Mood"});
        schema["$defs"]["Mood"]["enum"] = json!(["calm", "busy", "sleepy"]);
    });
    assert_eq!(
        breaking_changes(&small(), &moved_out),
        [
            "Hello.mood was removed",
            r#"Mood gained the value "sleepy" in an answer"#,
        ]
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
    let lost_in_a_request = changed(|schema| schema["$defs"]["Tone"]["enum"] = json!(["plain"]));
    assert_eq!(
        breaking_changes(&small(), &lost_in_a_request),
        [r#"Tone lost the value "loud""#]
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
    let gone = changed(|schema| {
        if let Some(verbs) = schema["verbs"].as_object_mut() {
            verbs.remove("hello");
        }
    });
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

fn read_found(schema: &mut Value) -> &mut Value {
    let branches = schema["$defs"]["SourceAnswer"]["oneOf"]
        .as_array_mut()
        .unwrap_or_else(|| panic!("the schema holds no read answer"));
    branches
        .iter_mut()
        .find(|branch| branch["properties"]["read"]["const"] == json!("found"))
        .unwrap_or_else(|| panic!("the read answer has no found branch"))
}

#[test]
fn a_door_answers_property_retyped_is_a_named_break() {
    let schema = api_schema();
    let mut retyped = schema.clone();
    read_found(&mut retyped)["properties"]["from_owner"] = json!({"type": "string"});
    assert_eq!(
        breaking_changes(&schema, &retyped),
        [
            r#"SourceAnswer[read="found"].from_owner was retyped from {"type":"boolean"} to {"type":"string"}"#
        ]
    );
}

#[test]
fn door_results_request_is_any_of_the_answers_and_each_job_kind_has_its_fields() {
    let schema = api_schema();
    assert_eq!(
        schema["verbs"]["door_result"]["request"],
        json!({"$ref": "#/$defs/DoorJobResult"})
    );
    let answers: Vec<&str> = schema["$defs"]["DoorJobResult"]["anyOf"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|branch| branch["$ref"].as_str())
        .collect();
    assert_eq!(
        answers,
        [
            "#/$defs/SourceAnswer",
            "#/$defs/DoorPostAnswer",
            "#/$defs/DoneAnswer",
            "#/$defs/DoorConversationOpenAnswer",
            "#/$defs/DoorConversationArchiveAnswer"
        ]
    );
    let text = api_schema_json();
    for kind in [
        "read-source",
        "post",
        "edit",
        "retract",
        "conversation-open",
        "conversation-archive",
    ] {
        assert!(
            text.contains(&format!("\"const\": \"{kind}\"")),
            "no job of kind {kind}"
        );
    }
}

const GIT_LOCATION_VARIABLES: [&str; 4] = [
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_COMMON_DIR",
];

fn git_command(dir: &Path, args: &[&str]) -> Command {
    let mut command = Command::new("git");
    command.arg("-C").arg(dir).args(args);
    for variable in GIT_LOCATION_VARIABLES {
        command.env_remove(variable);
    }
    command
}

fn git(dir: &Path, args: &[&str]) -> Option<String> {
    let output = git_command(dir, args).output().ok()?;
    output
        .status
        .success()
        .then(|| String::from_utf8_lossy(&output.stdout).into_owned())
}

struct Published {
    versions: Vec<(String, String)>,
    shared_history: bool,
}

fn published_versions(repo: &Path) -> Published {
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
        return Published {
            versions: Vec::new(),
            shared_history: true,
        };
    };
    let mut shas: Vec<&str> = log.lines().collect();
    let bases = git(repo, &["merge-base", "--all", "HEAD", published]);
    let shared_history = bases
        .as_deref()
        .is_some_and(|bases| !bases.trim().is_empty());
    if let Some(bases) = &bases {
        let held =
            git(repo, &["rev-list", "HEAD"]).unwrap_or_else(|| panic!("git rev-list HEAD failed"));
        let held: HashSet<&str> = held.lines().collect();
        shas.retain(|sha| held.contains(sha));
        shas.extend(bases.lines());
    }
    let versions = shas
        .into_iter()
        .map(|sha| {
            let text = git(repo, &["show", &format!("{sha}:{SCHEMA_FILE}")])
                .unwrap_or_else(|| panic!("git show {sha}:{SCHEMA_FILE} failed"));
            (sha.to_owned(), text)
        })
        .collect();
    Published {
        versions,
        shared_history,
    }
}

const NO_SHARED_HISTORY: &str =
    "no history shared with origin/dev was found, so every version dev published is compared";

fn broken_by_the_generator(version: &str, problems: &[String], shared_history: bool) -> String {
    let history = if shared_history {
        String::new()
    } else {
        format!(" ({NO_SHARED_HISTORY})")
    };
    format!(
        "{SCHEMA_FILE} as of {version}{history} is broken by the generator's output, and only a version dev published that this checkout is built on binds it, the working tree's being the next one; an intended break goes on INTENDED_BREAKS in crates/team-api/tests/schema.rs, its exact line with why it is safe, which is usually that teamd, team and the door are built and restarted together: {}",
        problems.join("; ")
    )
}

struct IntendedBreak {
    line: &'static str,
    why_it_is_safe: &'static str,
}

const TYPED_JOBS: &str = "the door's jobs became typed, one branch per kind with kind as its tag, and the JSON on the wire is the same; teamd and the door are built and restarted together";

const TYPED_ANSWERS: &str = "door_result's request became any of the door's answers, each of which the door already sent, and the JSON on the wire is the same; teamd and the door are built and restarted together";

const UPTAKE_GONE: &str = "the uptake count and its verb went with the tool it counted, only team called it, and teamd and team are built and restarted together";

const REASON_GONE: &str = "no code gives this reason any more, and a client that meets an id it does not know keeps its class and message";

const INTENDED_BREAKS: &[IntendedBreak] = &[
    IntendedBreak {
        line: "the type UptakeQuery was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakeTool was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakeAnswer was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakeGroup was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakePeriod was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakeArm was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakeSpread was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the type UptakeStopRule was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: "the verb uptake was removed",
        why_it_is_safe: UPTAKE_GONE,
    },
    IntendedBreak {
        line: r#"ErrorBody.reason lost the value "split_outside_window""#,
        why_it_is_safe: REASON_GONE,
    },
    IntendedBreak {
        line: r#"ErrorBody.reason lost the value "worktree_not_a_directory""#,
        why_it_is_safe: REASON_GONE,
    },
    IntendedBreak {
        line: r##"DoorJob gained the oneOf branch {"$ref":"#/$defs/ReadSourceJob","type":"object","properties":{"kind":{"type":"string","const":"read-source"}},"required":["kind"]} in an answer"##,
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: r##"DoorJob gained the oneOf branch {"$ref":"#/$defs/PostJob","type":"object","properties":{"kind":{"type":"string","const":"post"}},"required":["kind"]} in an answer"##,
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: r##"DoorJob gained the oneOf branch {"$ref":"#/$defs/EditJob","type":"object","properties":{"kind":{"type":"string","const":"edit"}},"required":["kind"]} in an answer"##,
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: r##"DoorJob gained the oneOf branch {"$ref":"#/$defs/RetractJob","type":"object","properties":{"kind":{"type":"string","const":"retract"}},"required":["kind"]} in an answer"##,
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: r##"DoorJob gained the oneOf branch {"$ref":"#/$defs/ConversationOpenJob","type":"object","properties":{"kind":{"type":"string","const":"conversation-open"}},"required":["kind"]} in an answer"##,
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: r##"DoorJob gained the oneOf branch {"$ref":"#/$defs/ConversationArchiveJob","type":"object","properties":{"kind":{"type":"string","const":"conversation-archive"}},"required":["kind"]} in an answer"##,
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: "DoorJob.kind was removed",
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: "the type DoorJobKind was removed",
        why_it_is_safe: TYPED_JOBS,
    },
    IntendedBreak {
        line: r##"the verb door_result's request was changed from {"type":"object","additionalProperties":true} to {"$ref":"#/$defs/DoorJobResult"}"##,
        why_it_is_safe: TYPED_ANSWERS,
    },
    IntendedBreak {
        line: r#"ErrorBody.reason lost the value "word_logged_already""#,
        why_it_is_safe: "a voided word logged again is refused as word_voided_already, which the schema already holds, and no client reads word_logged_already",
    },
    IntendedBreak {
        line: "FindingsRecordAnswer.proposal was removed",
        why_it_is_safe: "a review's notes may now go to two proposals, listed in proposals; only team findings record reads this answer, and it prints lines alone; teamd and team are built and restarted together",
    },
];

fn unintended(problems: Vec<String>, intended: &[IntendedBreak]) -> Vec<String> {
    problems
        .into_iter()
        .filter(|problem| {
            !intended
                .iter()
                .any(|known| known.line == problem && !known.why_it_is_safe.is_empty())
        })
        .collect()
}

#[test]
fn a_line_on_the_list_of_intended_breaks_with_its_reason_hides_that_line_alone() {
    let both = changed(|schema| {
        if let Some(properties) = schema["$defs"]["Hello"]["properties"].as_object_mut() {
            properties.remove("machine");
        }
        schema["$defs"]["Hello"]["properties"]["pid"] = json!({"type": "string"});
    });
    let problems = || breaking_changes(&small(), &both);
    assert_eq!(
        unintended(
            problems(),
            &[IntendedBreak {
                line: PID_RETYPED,
                why_it_is_safe: "a test"
            }]
        ),
        ["Hello.machine was removed"]
    );
    assert_eq!(
        unintended(
            problems(),
            &[IntendedBreak {
                line: "Hello.machine",
                why_it_is_safe: "a test"
            }]
        ),
        [PID_RETYPED, "Hello.machine was removed"]
    );
    assert_eq!(
        unintended(
            problems(),
            &[IntendedBreak {
                line: PID_RETYPED,
                why_it_is_safe: ""
            }]
        ),
        [PID_RETYPED, "Hello.machine was removed"]
    );
}

#[test]
fn no_committed_version_of_the_schema_is_broken_by_what_the_generator_now_gives() {
    let generated = api_schema();
    let published = published_versions(&crate_dir());
    let mut versions = vec![("the working tree".to_owned(), committed())];
    versions.extend(published.versions);
    for (version, text) in versions {
        let problems = unintended(breaking_changes(&parse(&text), &generated), INTENDED_BREAKS);
        assert!(
            problems.is_empty(),
            "{}",
            broken_by_the_generator(&version, &problems, published.shared_history)
        );
    }
}

#[test]
fn the_failure_says_when_no_history_is_shared_with_origin_dev() {
    let problems = ["Hello.machine was removed".to_owned()];
    let shared = broken_by_the_generator("abc123", &problems, true);
    let alone = broken_by_the_generator("abc123", &problems, false);
    assert!(!shared.contains("no history shared"), "{shared}");
    assert!(
        alone.contains(
            "(no history shared with origin/dev was found, so every version dev published is compared)"
        ),
        "{alone}"
    );
    for text in [&shared, &alone] {
        assert!(text.ends_with("Hello.machine was removed"), "{text}");
    }
}

#[test]
fn a_checkout_with_no_history_shared_with_origin_dev_says_so() {
    let scratch = scratch_dev();
    let repo = scratch.path();
    git_in_scratch(repo, &["switch", "--quiet", "--orphan", "alone"]);
    std::fs::write(repo.join("unrelated"), "")
        .unwrap_or_else(|error| panic!("cannot write unrelated: {error}"));
    commit_schema(repo, &small());
    git_in_scratch(repo, &["update-ref", "refs/remotes/origin/dev", "dev"]);
    let published = published_versions(repo);
    assert!(!published.shared_history);
    assert_eq!(published.versions.len(), 1, "dev's one version is compared");
    let shared = branch_behind_a_dev_that_added_a_field();
    assert!(published_versions(shared.path()).shared_history);
}

#[test]
fn every_git_command_of_the_schema_test_forgets_the_callers_repository_variables() {
    let dir = Path::new("/somewhere");
    let command = git_command(dir, &["status"]);
    let forgotten: Vec<_> = command
        .get_envs()
        .filter(|(_, value)| value.is_none())
        .map(|(name, _)| name.to_string_lossy().into_owned())
        .collect();
    for variable in GIT_LOCATION_VARIABLES {
        assert!(forgotten.contains(&variable.to_owned()), "{variable}");
    }
    assert_eq!(
        GIT_LOCATION_VARIABLES,
        [
            "GIT_DIR",
            "GIT_WORK_TREE",
            "GIT_INDEX_FILE",
            "GIT_COMMON_DIR"
        ]
    );
}

fn git_in_scratch(repo: &Path, args: &[&str]) {
    let output = git_command(repo, args)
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
        .versions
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

#[test]
fn a_value_added_to_an_enum_type_an_answer_reaches_is_breaking_and_named() {
    let added = changed(|schema| {
        schema["$defs"]["Kind"]["enum"] = json!(["refused", "bug", "conflict"]);
    });
    assert_eq!(
        breaking_changes(&small(), &added),
        ["Kind gained the value \"conflict\" in an answer"]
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
        ["State gained the value \"deferred\" in an answer"]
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
