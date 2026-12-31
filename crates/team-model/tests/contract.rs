#![cfg(test)]
#![allow(
    clippy::unreachable,
    reason = "a failed expectation is the test's report"
)]

use std::collections::BTreeSet;
use std::path::PathBuf;

use serde_json::{Map, Value, json};
use team_model::contract::{
    ACT_KEY_ABOUT, ACT_KEY_FIELD, ACT_KEY_KINDS, CHAIN_ABOUT, CONTRACT, Contract, DOOR_KINDS,
    FieldType, GENERATED, KindSpec, NOTE_FIELD, READ_BY, REPORT_FIELDS, REPORT_ID_ABOUT,
    REPORT_ID_FIELD, REPORT_KINDS, REQUEST_KINDS, TEAM_ABOUT, TEAM_KINDS, TEAM_OR_TASK_KINDS,
    TEAMD_KINDS, WIRE_ABOUT, WORD_LOG_KINDS, Writers, contract_json, line_problems,
};
use team_model::event::{AttachmentPosted, EventKind, KINDS, LEGACY_GAPS};
use team_model::rename::{FIELDS, KINDS as RENAMED_KINDS, On, wire_upcast};
use team_model::role::Role;
use team_model::setting::MachineSetting;
use team_model::upcast::{CURRENT_VERSION, upcast};

fn repo_file(path: &str) -> String {
    let full = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(path);
    std::fs::read_to_string(&full)
        .unwrap_or_else(|error| panic!("cannot read {}: {error}", full.display()))
}

fn parse(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or_else(|error| panic!("not JSON: {error}"))
}

fn sorted(value: &Value) -> Value {
    match value {
        Value::Object(object) => {
            let mut keys: Vec<&String> = object.keys().collect();
            keys.sort();
            Value::Object(
                keys.into_iter()
                    .map(|key| (key.clone(), sorted(&object[key])))
                    .collect(),
            )
        }
        Value::Array(items) => Value::Array(items.iter().map(sorted).collect()),
        Value::Null | Value::Bool(_) | Value::Number(_) | Value::String(_) => value.clone(),
    }
}

#[test]
fn the_committed_contract_is_the_generators_output() {
    let committed = repo_file("../../bin/lib/ledger-contract.json");
    assert!(
        committed == contract_json(),
        "bin/lib/ledger-contract.json differs from team-model's table: run teamd generate contract > bin/lib/ledger-contract.json"
    );
}

#[test]
fn the_generated_contract_is_pretty_json_with_its_marker_first_and_a_final_newline() {
    let text = contract_json();
    assert!(text.starts_with(&format!(
        "{{\n  \"generated\": \"{GENERATED}\",\n  \"about\": [\n    \""
    )));
    assert!(text.ends_with("}\n"));
    assert!(!text.ends_with("\n\n"));
    let parsed = parse(&text);
    let keys: Vec<&String> = parsed
        .as_object()
        .map(Map::keys)
        .into_iter()
        .flatten()
        .collect();
    assert_eq!(keys, ["generated", "about", "strict_from", "kinds"]);
    let kinds: Vec<&String> = parsed["kinds"]
        .as_object()
        .map(Map::keys)
        .into_iter()
        .flatten()
        .collect();
    let table: Vec<&str> = CONTRACT.kinds.iter().map(|kind| kind.name).collect();
    assert_eq!(kinds, table);
}

const KINDS_AFTER_THE_ORIGIN: &[&str] = &["trial", "ruling", "stow-step-failed"];

const ORIGIN_DEVS_READ_BY_BEFORE_TEAMD: &str = "Read by ledger_append in bin/lib/team.sh (through bin/lib/ledger.jq) and printed by team-log --help.";

#[test]
fn the_table_transcribes_origin_devs_contract_and_adds_only_the_effect_kinds_the_report_id_the_act_key_the_chain_line_rewording_who_applies_it_the_reviews_report_the_round_in_stoweds_roles_the_waiting_roles_of_a_second_stow_version_2s_names_branch_renameds_replaces_a_tasks_setup_and_prs_on_pass()
 {
    let mut origin = parse(&repo_file("tests/fixtures/ledger-contract-origin.json"));
    let mut generated = parse(&contract_json());
    without_report_id(&mut origin);
    without_report_id(&mut generated);
    without_act_key(&mut generated);
    as_before_the_week_stop(&mut generated);
    as_before_the_gates(&mut generated, &origin);
    as_before_the_standing_word(&mut generated, &origin);
    as_before_reports(&mut generated, &origin);
    as_before_rounds(&mut generated, &origin);
    as_before_work_left(&mut generated, &origin);
    as_before_word_log(&mut generated, &origin);
    as_before_replaces(&mut generated, &origin);
    as_before_on_pass(&mut generated);
    as_before_setups(&mut generated, &origin);
    as_before_version_2(&mut generated, &origin);
    as_before_the_door(&mut generated, &origin);
    as_before_requests(&mut generated, &origin);
    as_before_the_launch_role(&mut generated, &origin);
    as_before_optimize(&mut generated, &origin);
    let Some(object) = generated.as_object_mut() else {
        unreachable!("the contract is an object");
    };
    assert_eq!(object.shift_remove("generated"), Some(json!(GENERATED)));
    if let Some(Value::Array(about)) = object.get_mut("about") {
        let before = about.len();
        about.retain(|line| {
            line.as_str() != Some(CHAIN_ABOUT)
                && line.as_str() != Some(REPORT_ID_ABOUT)
                && line.as_str() != Some(ACT_KEY_ABOUT)
                && line.as_str() != Some(TEAM_ABOUT)
                && line.as_str() != Some(WIRE_ABOUT)
        });
        assert_eq!(about.len(), before - 5);
        let read_by = about.iter().position(|line| line.as_str() == Some(READ_BY));
        assert!(
            read_by.is_some(),
            "the about names who applies the contract"
        );
        if let Some(at) = read_by {
            about[at] = json!(ORIGIN_DEVS_READ_BY_BEFORE_TEAMD);
        }
    }
    if let Some(Value::Object(kinds)) = object.get_mut("kinds") {
        for kind in TEAMD_KINDS.iter().filter(|kind| !DOOR_KINDS.contains(kind)) {
            assert!(
                kinds.shift_remove(*kind).is_some(),
                "{kind} is in the table"
            );
        }
        for kind in KINDS_AFTER_THE_ORIGIN {
            assert!(
                kinds.shift_remove(*kind).is_some(),
                "{kind} is in the table"
            );
        }
    }
    assert_eq!(
        serde_json::to_string(&sorted(&generated)).unwrap_or_default(),
        serde_json::to_string(&sorted(&origin)).unwrap_or_default()
    );
}

fn version_1_name(kind: &str, field: &str) -> String {
    let old_kind = RENAMED_KINDS
        .iter()
        .find(|rename| rename.new == kind)
        .map_or(kind, |rename| rename.old);
    FIELDS
        .iter()
        .find(|rename| {
            rename.new == field
                && match rename.on {
                    On::Every => true,
                    On::Kinds(kinds) => kinds.contains(&old_kind),
                }
        })
        .map_or(field, |rename| rename.old)
        .to_owned()
}

fn names_version_1(text: &str) -> bool {
    [
        "discord_",
        "Discord id",
        "Discord message",
        "Discord threads",
        "thread",
        "image-posted",
    ]
    .iter()
    .any(|name| text.contains(name))
}

fn as_before_the_gates(generated: &mut Value, origin: &Value) {
    for (kind, field) in [
        ("merge-preapproved", "retired"),
        ("merge-preapproval-withdrawn", "retired"),
        ("merge-standing", "retired"),
        ("merge-standing-withdrawn", "retired"),
        ("pre-merge-check", "about"),
        ("merge-default-withdrawn", "about"),
    ] {
        let text = &mut generated["kinds"][kind][field];
        assert_ne!(*text, origin["kinds"][kind][field], "{kind}'s {field}");
        *text = origin["kinds"][kind][field].clone();
    }
    let inbox = |about: &Value| {
        about.as_array().into_iter().flatten().position(|line| {
            line.as_str()
                .is_some_and(|text| text.starts_with("A kind marked inbox"))
        })
    };
    let (Some(now), Some(before)) = (inbox(&generated["about"]), inbox(&origin["about"])) else {
        unreachable!("the about says what marks a kind inbox");
    };
    generated["about"][now] = origin["about"][before].clone();
}

fn as_before_the_standing_word(generated: &mut Value, origin: &Value) {
    let Some(Value::Object(kinds)) = generated.get_mut("kinds") else {
        unreachable!("the contract has kinds");
    };
    for kind in [
        "merge-delegated",
        "merge-delegation-withdrawn",
        "merge-breaker-tripped",
        "merge-word-refused",
    ] {
        assert!(kinds.shift_remove(kind).is_some(), "{kind} is in the table");
        assert!(origin["kinds"].get(kind).is_none(), "{kind} is new");
    }
    assert!(
        kinds
            .get_mut("merge-approved")
            .and_then(Value::as_object_mut)
            .and_then(|spec| spec.shift_remove("retired"))
            .is_some(),
        "merge-approved is retired"
    );
    for (kind, field) in [
        ("merged", "carried"),
        ("merged", "delegation"),
        ("merge-approved", "item"),
    ] {
        let Some(Value::Object(optional)) = kinds
            .get_mut(kind)
            .and_then(|spec| spec.get_mut("optional"))
        else {
            unreachable!("{kind} has optional fields");
        };
        assert!(optional.shift_remove(field).is_some(), "{kind}'s {field}");
    }
    for kind in ["merged", "merge-approved"] {
        generated["kinds"][kind]["about"] = origin["kinds"][kind]["about"].clone();
    }
}

fn as_before_the_door(generated: &mut Value, origin: &Value) {
    for kind in DOOR_KINDS {
        let old_kind = RENAMED_KINDS
            .iter()
            .find(|rename| rename.new == *kind)
            .map_or(*kind, |rename| rename.old);
        let spec = &mut generated["kinds"][old_kind];
        assert_eq!(spec["writer"], json!("teamd"), "{kind}");
        spec["writer"] = origin["kinds"][old_kind]["writer"].clone();
        if let Some(about) = spec.get_mut("about") {
            *about = origin["kinds"][old_kind]["about"].clone();
        }
    }
}

fn as_before_replaces(generated: &mut Value, origin: &Value) {
    let spec = &mut generated["kinds"]["branch-renamed"];
    assert_eq!(spec["optional"]["replaces"], json!("string"));
    if let Some(Value::Object(optional)) = spec.get_mut("optional") {
        optional.shift_remove("replaces");
        if optional.is_empty() {
            spec.as_object_mut()
                .map(|kind| kind.shift_remove("optional"));
        }
    }
    spec["about"] = origin["kinds"]["branch-renamed"]["about"].clone();
}

fn as_before_on_pass(generated: &mut Value) {
    let Some(spec) = generated["kinds"]["pr"].as_object_mut() else {
        unreachable!("pr is in the table");
    };
    assert_eq!(
        spec.shift_remove("optional"),
        Some(json!({"on_pass": "boolean"}))
    );
    assert_eq!(
        spec.shift_remove("field_writers"),
        Some(json!({"on_pass": "team-log"}))
    );
    assert!(spec.shift_remove("about").is_some());
}

fn as_before_setups(generated: &mut Value, origin: &Value) {
    let builder = json!({"role": ["builder"]});
    for (kind, field, typed, when) in [
        (
            "opened",
            "builder_setup",
            json!(["sonnet", "opus", "lead"]),
            None,
        ),
        ("opened", "caused_by", json!("string"), None),
        ("launch", "rescue", json!("boolean"), Some(&builder)),
        ("launch", "tickets", json!("number"), Some(&builder)),
    ] {
        let spec = &mut generated["kinds"][kind];
        for (part, want) in [("optional", Some(&typed)), ("field_when", when)] {
            let had = spec
                .get_mut(part)
                .and_then(Value::as_object_mut)
                .and_then(|fields| fields.shift_remove(field));
            assert_eq!(had.as_ref(), want, "{kind}'s {field} in {part}");
        }
        let about = spec["about"].as_str().unwrap_or_default();
        assert!(about.contains(&format!("; {field} is ")), "{about}");
    }
    for kind in ["opened", "launch"] {
        generated["kinds"][kind]["about"] = origin["kinds"][kind]["about"].clone();
    }
}

fn as_before_the_launch_role(generated: &mut Value, origin: &Value) {
    let role = &mut generated["kinds"]["launch"]["required"]["role"];
    assert_eq!(*role, json!(Role::CHOICES));
    *role = origin["kinds"]["launch"]["required"]["role"].clone();
}

fn as_before_optimize(generated: &mut Value, origin: &Value) {
    let spec = &mut generated["kinds"]["opened"]["field_when"];
    for field in ["discord_message", "discord_channel"] {
        assert_eq!(spec[field]["path"], json!(["topic", "optimize"]), "{field}");
        spec[field] = origin["kinds"]["opened"]["field_when"][field].clone();
    }
}

fn as_before_requests(generated: &mut Value, origin: &Value) {
    for kind in REQUEST_KINDS.iter().chain(&["question"]) {
        let spec = &mut generated["kinds"][*kind];
        let writers = spec["writer"].as_array().cloned().unwrap_or_default();
        assert!(
            *kind == "question" || writers.last() == Some(&json!("teamd")),
            "{kind}"
        );
        assert!(
            !writers.contains(&json!("team-ask")) && !writers.contains(&json!("team-answer")),
            "{kind}"
        );
        for field in ["writer", "about", "field_writers"] {
            match origin["kinds"][*kind].get(field) {
                Some(before) => spec[field] = before.clone(),
                None => {
                    if let Some(object) = spec.as_object_mut() {
                        object.shift_remove(field);
                    }
                }
            }
        }
    }
}

const RETIRED_WORD_LOG_KINDS: &[&str] = &["merge-approved", "merge-delegated"];

fn as_before_word_log(generated: &mut Value, origin: &Value) {
    for kind in WORD_LOG_KINDS
        .iter()
        .chain(RETIRED_WORD_LOG_KINDS)
        .filter(|kind| !REQUEST_KINDS.contains(kind) && **kind != "merge-delegated")
    {
        let spec = &mut generated["kinds"][*kind];
        let writer = &spec["writer"];
        assert!(
            *writer == json!("teamd")
                || writer.as_array().and_then(|writers| writers.last()) == Some(&json!("teamd")),
            "{kind}"
        );
        for field in ["writer", "about", "field_writers"] {
            match origin["kinds"][*kind].get(field) {
                Some(before) => spec[field] = before.clone(),
                None => {
                    if let Some(object) = spec.as_object_mut() {
                        object.shift_remove(field);
                    }
                }
            }
        }
    }
}

fn as_before_version_2(generated: &mut Value, origin: &Value) {
    let Some(Value::Object(kinds)) = generated.get_mut("kinds") else {
        unreachable!("the contract has kinds");
    };
    let named: Vec<(String, Value)> = std::mem::take(kinds).into_iter().collect();
    for (kind, mut spec) in named {
        let old_kind = RENAMED_KINDS
            .iter()
            .find(|rename| rename.new == kind)
            .map_or(kind.as_str(), |rename| rename.old)
            .to_owned();
        for part in ["required", "optional", "field_writers", "field_when"] {
            if let Some(Value::Object(fields)) = spec.get_mut(part) {
                let renamed: Map<String, Value> = std::mem::take(fields)
                    .into_iter()
                    .map(|(field, value)| (version_1_name(&kind, &field), value))
                    .collect();
                *fields = renamed;
            }
        }
        let before = &origin["kinds"][&old_kind]["about"];
        if let Some(about) = spec.get_mut("about")
            && !before.is_null()
            && about != before
        {
            let now = about.as_str().unwrap_or_default();
            assert!(
                before.as_str().is_some_and(names_version_1),
                "{kind}'s about changed but named no version 1 name: {about}"
            );
            assert!(!now.contains("discord_"), "{kind}: {now}");
            *about = before.clone();
        }
        kinds.insert(old_kind, spec);
    }
    let Some(Value::Array(about)) = generated.get_mut("about") else {
        unreachable!("the contract has its about");
    };
    let before: Vec<&str> = origin["about"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    for line in about.iter_mut() {
        let Some(now) = line.as_str() else {
            continue;
        };
        if now == WIRE_ABOUT
            || before.contains(&now)
            || !now.contains("door's reference")
                && !now.contains("\"message\"")
                && !now.contains("interview conversation")
        {
            continue;
        }
        let Some(was) = before
            .iter()
            .find(|was| names_version_1(was) && was.split(' ').take(4).eq(now.split(' ').take(4)))
        else {
            panic!(
                "no about line of origin's names a version 1 name where this one does not: {now}"
            );
        };
        assert!(!now.contains("discord_"), "{now}");
        *line = Value::from(*was);
    }
}

fn as_before_the_week_stop(generated: &mut Value) {
    for (kind, clause) in [
        (
            "paused",
            "team-timers logs one with cause limit and no role, its since the reading's time, on each open task with unfinished work when the account's week of usage runs out; ",
        ),
        (
            "resumed",
            "; team-timers appends one with id for each park it logged for the week's usage running out that still stands on an open task, once the week is back, with week_back true, which marks the line as the heartbeat's own, no one attending",
        ),
    ] {
        let spec = &mut generated["kinds"][kind];
        let Some(Value::Array(writers)) = spec.get_mut("writer") else {
            unreachable!("{kind} has several writers");
        };
        let before = writers.len();
        writers.retain(|writer| writer.as_str() != Some("team-timers"));
        assert_eq!(writers.len(), before - 1, "{kind}: {writers:?}");
        let about = &mut spec["about"];
        let now = about.as_str().unwrap_or_default();
        assert!(now.contains(clause), "{kind}: {now}");
        *about = Value::from(now.replacen(clause, "", 1));
    }
    let launch = "refusal of a launch (cause room, or limit for one refused for the week, its role the launch's)";
    let about = &mut generated["kinds"]["paused"]["about"];
    let now = about.as_str().unwrap_or_default();
    assert!(now.contains(launch), "paused: {now}");
    *about = Value::from(now.replacen(
        launch,
        "room refusal (cause room, its role the launch's)",
        1,
    ));
    let resumed = &mut generated["kinds"]["resumed"];
    let Some(Value::Object(optional)) = resumed.get_mut("optional") else {
        unreachable!("resumed has optional fields");
    };
    assert_eq!(optional.shift_remove("week_back"), Some(json!("boolean")));
    let Some(Value::Object(writers)) = resumed.get_mut("field_writers") else {
        unreachable!("resumed has field writers");
    };
    assert_eq!(
        writers.shift_remove("week_back"),
        Some(json!("team-timers"))
    );
}

fn as_before_reports(generated: &mut Value, origin: &Value) {
    let review = &mut generated["kinds"]["review"];
    let Some(Value::Object(optional)) = review.get_mut("optional") else {
        unreachable!("review has optional fields");
    };
    assert_eq!(optional.shift_remove("report"), Some(json!("string")));
    assert_eq!(optional.shift_remove("confirmed"), Some(json!("array")));
    let Some(Value::Object(done)) = generated["kinds"].get_mut("done") else {
        unreachable!("done is a kind");
    };
    for (field, review, target) in [
        ("optional", json!("object"), json!("string")),
        ("field_writers", json!("teamd"), json!("teamd")),
        (
            "field_when",
            json!({"role": ["reviewer"]}),
            json!({"role": ["reviewer"]}),
        ),
    ] {
        let Some(Value::Object(fields)) = done.get_mut(field) else {
            unreachable!("done has {field}");
        };
        assert_eq!(
            fields.shift_remove("review"),
            Some(review),
            "done's {field}"
        );
        assert_eq!(
            fields.shift_remove("target"),
            Some(target),
            "done's {field}"
        );
        if fields.is_empty() {
            done.shift_remove(field);
        }
    }
    for (kind, now) in [
        (
            "done",
            "a reviewer's that teamd appends from a verdict report carries review, the review it reports",
        ),
        (
            "review",
            "report: the id of the reviewer's verdict report the review was handed on from (team-next --report)",
        ),
        (
            "ticket-done",
            "logged by teamd from the builder's pr report before that pr",
        ),
    ] {
        let about = &mut generated["kinds"][kind]["about"];
        assert!(
            about.as_str().is_some_and(|text| text.contains(now)),
            "{kind}: {about}"
        );
        *about = origin["kinds"][kind]["about"].clone();
    }
}

fn as_before_rounds(generated: &mut Value, origin: &Value) {
    let answered = "a worker that answered its STOW with work left after its launch ended";
    let waiting = "then, while no launch but an ops one has followed its latest stowed, each role of that stowed that nothing has ended since";
    for (kind, now) in [
        (
            "stowed",
            "the builder a standing round brought back after its launch ended",
        ),
        ("stowed", answered),
        ("stowing", answered),
        ("stowed", waiting),
        ("stowing", waiting),
    ] {
        let about = &generated["kinds"][kind]["about"];
        assert!(
            about.as_str().is_some_and(|text| text.contains(now)),
            "{kind}: {about}"
        );
    }
    for kind in ["stowed", "stowing"] {
        generated["kinds"][kind]["about"] = origin["kinds"][kind]["about"].clone();
    }
}

fn as_before_work_left(generated: &mut Value, origin: &Value) {
    let paused = &mut generated["kinds"]["paused"];
    let now = "work_left: on a worker's answer to its STOW (cause stow), false when nothing of its work was left; absent, or on a line below version 7, the worker had work left";
    assert!(
        paused["about"]
            .as_str()
            .is_some_and(|text| text.contains(now)),
        "{}",
        paused["about"]
    );
    paused["about"] = origin["kinds"]["paused"]["about"].clone();
    for table in ["optional", "field_writers", "field_when"] {
        let Some(Value::Object(fields)) = paused.get_mut(table) else {
            unreachable!("paused has {table}");
        };
        assert!(
            fields.shift_remove("work_left").is_some(),
            "paused's {table} names work_left"
        );
        if fields.is_empty()
            && let Some(object) = paused.as_object_mut()
        {
            object.shift_remove(table);
        }
    }
}

fn without_act_key(contract: &mut Value) {
    let Some(Value::Object(kinds)) = contract.get_mut("kinds") else {
        unreachable!("the contract has kinds");
    };
    for name in ACT_KEY_KINDS {
        let Some(Value::Object(kind)) = kinds.get_mut(*name) else {
            unreachable!("{name} is a kind");
        };
        for field in ["optional", "field_writers"] {
            if let Some(Value::Object(fields)) = kind.get_mut(field) {
                assert!(
                    fields.shift_remove(ACT_KEY_FIELD.0).is_some(),
                    "{name}'s {field} names act_key"
                );
                if fields.is_empty() {
                    kind.shift_remove(field);
                }
            }
        }
    }
}

fn without_report_id(contract: &mut Value) {
    let Some(Value::Object(kinds)) = contract.get_mut("kinds") else {
        unreachable!("the contract has kinds");
    };
    for name in REPORT_KINDS {
        let Some(Value::Object(kind)) = kinds.get_mut(*name) else {
            unreachable!("{name} is a kind");
        };
        let writers: Vec<Value> = match kind.get("writer") {
            Some(Value::Array(names)) => names
                .iter()
                .filter(|writer| writer.as_str() != Some("teamd"))
                .cloned()
                .collect(),
            Some(one) => vec![one.clone()],
            None => Vec::new(),
        };
        kind.insert("writer".to_owned(), Value::Array(writers));
        for field in ["optional", "field_writers"] {
            if let Some(Value::Object(fields)) = kind.get_mut(field) {
                for (name, _) in REPORT_FIELDS {
                    fields.shift_remove(name);
                }
                if fields.is_empty() {
                    kind.shift_remove(field);
                }
            }
        }
    }
}

#[test]
fn every_kind_a_report_appends_takes_teamd_last_and_the_report_id_written_by_teamd_alone() {
    assert_eq!(
        REPORT_KINDS,
        [
            "question",
            "blocked",
            "denied",
            "paused",
            "failed",
            "injection",
            "ticket-done",
            "done",
            "pr",
            "branch-renamed",
            "gate-run"
        ]
    );
    assert_eq!(REPORT_ID_FIELD, ("report_id", FieldType::String));
    for spec in CONTRACT.kinds {
        let report = REPORT_KINDS.contains(&spec.name);
        let teamd = TEAMD_KINDS.contains(&spec.name)
            || REQUEST_KINDS.contains(&spec.name)
            || WORD_LOG_KINDS.contains(&spec.name)
            || RETIRED_WORD_LOG_KINDS.contains(&spec.name);
        assert_eq!(
            spec.writers().last() == Some(&"teamd"),
            report || teamd,
            "{}",
            spec.name
        );
        assert_eq!(
            spec.optional.ends_with(&REPORT_FIELDS),
            report,
            "{}",
            spec.name
        );
        assert_eq!(
            REPORT_FIELDS
                .iter()
                .all(|(name, _)| spec.field_writers.contains(&(*name, "teamd"))),
            report,
            "{}",
            spec.name
        );
        assert!(
            !spec
                .required
                .iter()
                .any(|(name, _)| REPORT_FIELDS.iter().any(|(field, _)| field == name)),
            "{}",
            spec.name
        );
    }
    let line = json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "failed", "reason": "the build broke", "report_id": "20261201T000000Z-abc123"});
    assert_eq!(
        CONTRACT.append_problems(&line, "teamd"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&line, "team-log"),
        ["a failed's report_id is written by teamd, not team-log"]
    );
}

#[test]
fn a_reports_lines_carry_its_kind_and_session_beside_its_id_all_three_teamds_alone() {
    assert_eq!(
        REPORT_FIELDS,
        [
            ("report_id", FieldType::String),
            ("report_kind", FieldType::OneOf(&team_model::report::KINDS)),
            ("report_session", FieldType::String),
        ]
    );
    let line = json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "failed", "reason": "the build broke", "report_id": "20261201T000000Z-abc123", "report_kind": "failed", "report_session": "0a1b2c3d"});
    assert_eq!(
        CONTRACT.append_problems(&line, "teamd"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&line, "team-log"),
        [
            "a failed's report_id is written by teamd, not team-log",
            "a failed's report_kind is written by teamd, not team-log",
            "a failed's report_session is written by teamd, not team-log",
        ]
    );
    let mut merged = line.clone();
    merged["report_kind"] = json!("merged");
    assert_eq!(
        CONTRACT.append_problems(&merged, "teamd"),
        [format!(
            "report_kind must be one of {}",
            team_model::report::KINDS.join(", ")
        )]
    );
    for kind in team_model::report::KINDS {
        let mut sent = line.clone();
        sent["report_kind"] = json!(kind);
        assert_eq!(
            CONTRACT.append_problems(&sent, "teamd"),
            Vec::<String>::new(),
            "{kind}"
        );
    }
}

#[test]
fn a_reviewers_done_from_a_verdict_carries_its_review_and_target_and_no_other_done_does() {
    let done = json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "done", "role": "reviewer", "session": "0a1b2c3d", "review": {"verdict": "pass", "head": "0123456789abcdef0123456789abcdef01234567", "findings": {"blocking": 0}, "guarded": ["none"]}, "target": "https://github.com/o/r/pull/1", "report_id": "20261201T000000Z-abc123", "report_kind": "verdict", "report_session": "0a1b2c3d"});
    assert_eq!(
        CONTRACT.append_problems(&done, "teamd"),
        Vec::<String>::new()
    );
    let mut by_hand = done.clone();
    for name in ["report_id", "report_kind", "report_session"] {
        by_hand.as_object_mut().map(|fields| fields.remove(name));
    }
    assert_eq!(
        CONTRACT.append_problems(&by_hand, "team-log"),
        [
            "a done's review is written by teamd, not team-log",
            "a done's target is written by teamd, not team-log",
        ]
    );
    let mut builders = done.clone();
    builders["role"] = json!("builder");
    assert_eq!(
        CONTRACT.append_problems(&builders, "teamd"),
        [
            "a done's review is only for role reviewer, not \"builder\"",
            "a done's target is only for role reviewer, not \"builder\"",
        ]
    );
    let mut wrong = done.clone();
    wrong["review"] = json!("pass");
    wrong["target"] = json!(1);
    assert_eq!(
        CONTRACT.append_problems(&wrong, "teamd").len(),
        2,
        "{:?}",
        CONTRACT.append_problems(&wrong, "teamd")
    );
}

#[test]
fn the_teamd_kinds_are_written_by_teamd_alone_with_the_specs_fields() {
    let claimed = CONTRACT.kind("effect-claimed").map(KindSpec::to_json);
    assert_eq!(
        claimed,
        Some(json!({
            "writer": "teamd",
            "about": "an outside effect about to be tried, by its effect key (effect, target, key); written by teamd alone, from step 3",
            "required": {"effect": "string", "target": "string", "key": "string"}
        }))
    );
    let settled = CONTRACT.kind("effect-settled").map(KindSpec::to_json);
    assert_eq!(
        settled,
        Some(json!({
            "writer": "teamd",
            "about": "how the claimed effect of that key ended; messages, on a done door post, the door's references ({door, id}) of every message it posted, in order, by which teamd answers a retry of the post; written by teamd alone, from step 3",
            "required": {"effect": "string", "target": "string", "key": "string", "outcome": ["done", "failed"]},
            "optional": {"detail": "string", "messages": "array"},
            "field_when": {"messages": {"outcome": ["done"], "effect": ["door-post"]}}
        }))
    );
    let accepted = CONTRACT.kind("ledger-accepted").map(KindSpec::to_json);
    assert_eq!(
        accepted,
        Some(json!({
            "writer": "teamd",
            "about": "a take that passed with team lease take --accept-ledger on Daniel's terminal: the lease's anchor it passed over and the ledger it accepted, each {lines, head}; written by teamd alone, from step 7",
            "required": {"machine": "string", "epoch": "number", "anchor": "object", "ledger": "object"}
        }))
    );
    let bash_writers: BTreeSet<&str> = CONTRACT
        .kinds
        .iter()
        .filter(|kind| {
            !TEAMD_KINDS.contains(&kind.name)
                && !REPORT_KINDS.contains(&kind.name)
                && !REQUEST_KINDS.contains(&kind.name)
                && !WORD_LOG_KINDS.contains(&kind.name)
                && !RETIRED_WORD_LOG_KINDS.contains(&kind.name)
        })
        .flat_map(KindSpec::writers)
        .copied()
        .collect();
    assert!(!bash_writers.contains("teamd"));
}

fn fields_of(kind: &str) -> Value {
    let mut spec = CONTRACT
        .kind(kind)
        .map(KindSpec::to_json)
        .unwrap_or_default();
    if let Some(object) = spec.as_object_mut() {
        object.shift_remove("about");
    }
    spec
}

#[test]
fn the_proposal_and_finding_kinds_have_the_specs_fields() {
    let kind = json!(["work", "review-notes", "redesign", "fact", "rule"]);
    let size = json!(["S", "M", "L"]);
    for (name, want) in [
        (
            "proposal-proposed",
            json!({"writer": "teamd",
                   "required": {"proposal": "string", "kind": kind, "project": "string",
                                "summary": "string", "priority": "number", "size": size,
                                "body": "string"},
                   "optional": {"path": "string", "after": "array", "waits": "string",
                                "from": "array", "guarded": "string", "alone": "boolean",
                                "takes": "array"}}),
        ),
        (
            "proposal-amended",
            json!({"writer": "teamd",
                   "required": {"proposal": "string"},
                   "optional": {"kind": kind, "project": "string", "summary": "string",
                                "priority": "number", "size": size, "path": "string",
                                "body": "string", "after": "array", "waits": "string", "from": "array",
                                "guarded": "string", "alone": "boolean", "takes": "array"}}),
        ),
        (
            "proposal-approved",
            json!({"writer": "teamd", "push": true,
                   "required": {"proposal": "string",
                                "by": ["daniel", "coordinator", "rule", "import"]},
                   "optional": {"message": "id"},
                   "field_when": {"message": {"by": ["daniel"]}}}),
        ),
        (
            "proposal-opened",
            json!({"writer": "teamd", "required": {"proposal": "string"}}),
        ),
        (
            "proposal-dropped",
            json!({"writer": "teamd", "required": {"proposal": "string", "reason": "string"}}),
        ),
        (
            "proposal-expired",
            json!({"writer": "teamd", "required": {"proposal": "string"}}),
        ),
        (
            "finding-recorded",
            json!({"writer": "teamd",
                   "required": {"finding": "string", "proposal": "string",
                                "note": ["change", "before"], "design": "boolean"},
                   "optional": {"user": "boolean"}}),
        ),
        (
            "finding-triaged",
            json!({"writer": "teamd",
                   "required": {"finding": "string", "fate": ["patch", "design", "drop"]},
                   "optional": {"proposal": "string", "pattern": "string"},
                   "field_when": {"proposal": {"fate": ["patch", "design"]},
                                  "pattern": {"fate": ["patch"]}}}),
        ),
        (
            "finding-expired",
            json!({"writer": "teamd", "required": {"finding": "string"}}),
        ),
    ] {
        assert_eq!(fields_of(name), want, "{name}");
    }
}

#[test]
fn the_consulted_kind_has_the_specs_fields_and_takes_team_or_a_task() {
    assert_eq!(
        fields_of("consulted"),
        json!({"writer": "teamd",
               "required": {"outcome": ["recorded", "refused"],
                            "mode": ["choose", "audit", "unknown"], "session": "string"},
               "optional": {"role": "string", "model": "string", "agent": "string",
                            "record": "string", "first": "string",
                            "margin": ["clear", "close"],
                            "stronger": ["claim", "negation", "neither"], "why": "string"},
               "field_when": {"record": {"outcome": ["recorded"]},
                              "first": {"outcome": ["recorded"], "mode": ["choose"]},
                              "margin": {"outcome": ["recorded"], "mode": ["choose"]},
                              "stronger": {"outcome": ["recorded"], "mode": ["audit"]},
                              "why": {"outcome": ["refused"]}}})
    );
    assert!(TEAM_OR_TASK_KINDS.contains(&"consulted"));
}

#[test]
fn the_consult_cited_kind_has_the_specs_fields_and_takes_team_or_a_task() {
    assert_eq!(
        fields_of("consult-cited"),
        json!({"writer": "teamd",
               "required": {"record": "string", "recommends": "string", "by": "string"}})
    );
    assert!(TEAM_OR_TASK_KINDS.contains(&"consult-cited"));
}

#[test]
fn the_ruling_kind_has_the_specs_fields_and_takes_only_a_task() {
    assert_eq!(
        fields_of("ruling"),
        json!({"writer": "team-log",
               "required": {"on": ["question", "plan", "past-ask", "other"],
                            "what": "string", "why": "string", "cost": "string",
                            "level": ["trivial", "minor", "major"]},
               "optional": {"ref": "string"},
               "field_when": {"ref": {"on": ["question", "past-ask"]}}})
    );
    assert!(!TEAM_OR_TASK_KINDS.contains(&"ruling"));
    let about = CONTRACT
        .kind("ruling")
        .and_then(|kind| kind.about)
        .unwrap_or("");
    for level in ["trivial:", "minor:", "major:"] {
        assert!(about.contains(level), "{level}");
    }
}

#[test]
fn the_pre_merge_check_kind_is_team_merges_line_of_one_checks_run() {
    let spec = CONTRACT
        .kind("pre-merge-check")
        .expect("the pre-merge-check kind");
    assert!(!spec.push);
    assert!(!spec.inbox);
    assert_eq!(
        fields_of("pre-merge-check"),
        json!({"writer": "team-merge",
               "required": {"url": "string", "head": "string", "command": "string",
                            "exit": "number"}})
    );
    let line = json!({"ts": "2026-12-21T00:00:00Z", "task": "T1", "event": "pre-merge-check",
                      "url": "https://github.com/o/r/pull/1",
                      "head": "0123456789abcdef0123456789abcdef01234567",
                      "command": "bin/check --all", "exit": 124});
    assert_eq!(
        CONTRACT.append_problems(&line, "team-merge"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&line, "team-log"),
        ["pre-merge-check events are written by team-merge, not team-log"]
    );
}

#[test]
fn a_review_may_list_the_checks_it_passed() {
    assert_eq!(fields_of("review")["optional"]["checks"], json!("array"));
    assert_eq!(fields_of("review")["optional"]["confirmed"], json!("array"));
}

#[test]
fn a_finding_recorded_by_its_list_takes_no_free_note_and_one_with_design_false_is_whole() {
    let line = |note: &str| {
        json!({"ts": "2026-12-11T00:00:00Z", "task": "T680", "event": "finding-recorded",
               "finding": "T680/2026-12-10T09:30:00Z/3", "proposal": "agent-team-t680-review-notes",
               "note": note, "design": false})
    };
    assert_eq!(
        CONTRACT.append_problems(&line("before"), "teamd"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&line("a free text"), "teamd"),
        ["note must be one of change, before"]
    );
}

#[test]
fn the_eight_word_kinds_and_the_two_item_lines_a_day_verb_writes_take_an_act_key_that_teamd_alone_writes()
 {
    assert_eq!(
        ACT_KEY_KINDS,
        [
            "answered",
            "merge-approved",
            "plan-approved",
            "merge-default-restored",
            "merge-delegated",
            "resumed",
            "retro-schedule",
            "architecture-schedule",
            "item-opened",
            "item-closed",
        ]
    );
    for spec in CONTRACT.kinds {
        let takes = ACT_KEY_KINDS.contains(&spec.name);
        assert_eq!(
            spec.optional.contains(&ACT_KEY_FIELD),
            takes,
            "{} takes act_key",
            spec.name
        );
        assert_eq!(
            spec.field_writers.contains(&(ACT_KEY_FIELD.0, "teamd")),
            takes,
            "{}'s act_key is teamd's",
            spec.name
        );
    }
    let contract = parse(&contract_json());
    assert!(
        contract["about"]
            .as_array()
            .is_some_and(|about| about.contains(&json!(ACT_KEY_ABOUT)))
    );
    let line = |by: &str, extra: Value| {
        let mut line = json!({
            "ts": "2026-12-14T10:00:00Z", "task": "T12", "event": "plan-approved", "by": by,
        });
        if let (Some(line), Value::Object(extra)) = (line.as_object_mut(), extra) {
            line.extend(extra);
        }
        line
    };
    let keyed = json!({"act_key": "plan-approved/T12/1001/0123456789ab"});
    assert_eq!(
        CONTRACT.append_problems(&line("coordinator", keyed.clone()), "team-log"),
        ["a plan-approved's act_key is written by teamd, not team-log"]
    );
    assert_eq!(
        CONTRACT.append_problems(
            &line(
                "Daniel",
                json!({
                    "ask": "plan",
                    "message": {"door": "discord", "id": "1001"},
                    "act_key": "plan-approved/T12/1001/0123456789ab",
                })
            ),
            "teamd"
        ),
        Vec::<String>::new()
    );
    let pr = json!({
        "ts": "2026-12-14T10:00:00Z", "task": "T12", "event": "pr", "by": "builder",
        "url": "https://github.com/owner/proj/pull/5", "act_key": "forged",
    });
    for writer in ["team-log", "teamd"] {
        assert_eq!(
            CONTRACT.append_problems(&pr, writer),
            [
                "pr takes no act_key: teamd writes it on a word's kind and on an item's open and close alone"
            ],
            "{writer}"
        );
    }
}

#[test]
fn the_architecture_schedule_is_daniels_cadence_pushed_as_the_retro_schedule_is() {
    let schedule = CONTRACT
        .kind("architecture-schedule")
        .map(KindSpec::to_json);
    assert_eq!(
        schedule,
        Some(json!({
            "writer": "teamd",
            "push": true,
            "about": "Daniel's word on how often an architecture review runs, appended by teamd for team word log once its verifier read message back, read by bin/lib/architecture from the latest across the ledger; every_hours 0 stops the architecture reviews, the Rust steps' included",
            "required": {"every_hours": "number", "message": "id"},
            "optional": {"act_key": "string"},
            "field_writers": {"act_key": "teamd"}
        }))
    );
    let retro = CONTRACT.kind("retro-schedule").map(KindSpec::to_json);
    let without_about = |spec: Option<Value>| {
        spec.map(|mut spec| {
            if let Some(object) = spec.as_object_mut() {
                object.shift_remove("about");
            }
            spec
        })
    };
    assert_eq!(without_about(schedule), without_about(retro));
}

#[test]
fn the_queue_reviewed_kind_is_the_teams_line_pushed_at_once_with_an_optional_handoff() {
    let spec = CONTRACT.kind("queue-reviewed").map(KindSpec::to_json);
    assert_eq!(
        spec,
        Some(json!({
            "writer": "team",
            "push": true,
            "about": "A queue review was done, logged by team queue review --done; the latest across the ledger is when the queue was last reviewed, which team queue list's queue-review-due line reads; handoff, when given, is the H<n> of the hand-off the review wrote",
            "required": {},
            "optional": {"handoff": "string"}
        }))
    );
    assert!(TEAM_KINDS.contains(&"queue-reviewed"));
    let line = |task: &str| {
        json!({"ts": "2026-12-15T00:00:00Z", "task": task, "event": "queue-reviewed",
               "handoff": "H7"})
    };
    assert_eq!(
        CONTRACT.append_problems(&line("team"), "team"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&line("team"), "teamd"),
        ["queue-reviewed events are written by team, not teamd"]
    );
    assert!(!CONTRACT.append_problems(&line("T1"), "team").is_empty());
}

#[test]
fn a_kinds_writer_keeps_its_wire_form_one_name_or_a_list() {
    let writer = |name: &str| CONTRACT.kind(name).map(|kind| kind.writer);
    assert_eq!(writer("opened"), Some(Writers::One("team-open")));
    assert_eq!(
        writer("failed"),
        Some(Writers::List(&["team-log", "teamd"]))
    );
    assert_eq!(writer("waiting"), Some(Writers::List(&["team-log"])));
    assert_eq!(
        writer("denied"),
        Some(Writers::List(&[
            "team-log",
            "denial-log",
            "content-scan",
            "reply-scan",
            "teamd"
        ]))
    );
    assert_eq!(
        CONTRACT.kind("waiting").map(KindSpec::writers),
        Some(&["team-log"][..])
    );
}

fn camel(kind: &str) -> String {
    kind.split('-')
        .map(|part| {
            let mut chars = part.chars();
            chars.next().map_or_else(String::new, |first| {
                first.to_uppercase().chain(chars).collect()
            })
        })
        .collect()
}

#[test]
fn every_kind_has_exactly_one_variant_and_every_variant_one_kind() {
    let table: Vec<&str> = CONTRACT.kinds.iter().map(|kind| kind.name).collect();
    let variants: Vec<&str> = KINDS.iter().map(|(kind, _, _)| *kind).collect();
    assert_eq!(variants, table);
    assert_eq!(table.iter().collect::<BTreeSet<_>>().len(), table.len());
    assert_eq!(table.len(), 93);
    for (kind, variant, _) in KINDS {
        assert_eq!(*variant, camel(kind), "{kind}");
    }
    for rename in RENAMED_KINDS {
        assert!(CONTRACT.kind(rename.new).is_some(), "{}", rename.new);
        assert!(CONTRACT.kind(rename.old).is_none(), "{}", rename.old);
    }
}

#[test]
fn each_structs_fields_are_its_kinds_fields_and_note_optional_exactly_where_the_spec_says() {
    for (kind, _, fields) in KINDS {
        let Some(spec) = CONTRACT.kind(kind) else {
            unreachable!("every variant has a kind");
        };
        let mut expected: Vec<(&str, FieldType, bool)> = spec
            .required
            .iter()
            .map(|(name, want)| (*name, *want, LEGACY_GAPS.contains(&(kind, name))))
            .collect();
        expected.extend(
            spec.optional
                .iter()
                .map(|(name, want)| (*name, *want, true)),
        );
        if !expected.iter().any(|(name, _, _)| *name == NOTE_FIELD.0) {
            expected.push((NOTE_FIELD.0, NOTE_FIELD.1, true));
        }
        assert_eq!(fields.to_vec(), expected, "{kind}");
    }
}

#[test]
fn the_legacy_gaps_are_required_fields_of_their_kinds() {
    assert_eq!(LEGACY_GAPS.len(), 6);
    for (kind, field) in LEGACY_GAPS {
        let required = CONTRACT
            .kind(kind)
            .is_some_and(|spec| spec.required.iter().any(|(name, _)| name == field));
        assert!(required, "{kind}'s {field}");
    }
}

fn sample(want: FieldType) -> Value {
    match want {
        FieldType::String => json!("text"),
        FieldType::Number => json!(7),
        FieldType::Array => json!(["item", 1]),
        FieldType::Numbers => json!([1, 2]),
        FieldType::Object => json!({"key": 1}),
        FieldType::Boolean => json!(true),
        FieldType::Id => json!({"door": "discord", "id": "1001"}),
        FieldType::Digits => json!("46591402419"),
        FieldType::OneOf(choices) => json!(choices.last().copied().unwrap_or_default()),
    }
}

fn narrow_sample(name: &str, want: FieldType) -> Option<Value> {
    match (name, want) {
        ("item", FieldType::String) => Some(json!("notice/ci/run-7")),
        ("word", FieldType::String) => Some(json!("merge-approved/T1/1001")),
        ("proposal", FieldType::String) => Some(json!("agent-team-t680-review-notes")),
        ("finding", FieldType::String) => Some(json!("T680/2026-12-01T00:00:00Z/3")),
        ("body", FieldType::String) => Some(json!(
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )),
        ("record", FieldType::String) => Some(json!(
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )),
        ("after", FieldType::Array) => Some(json!(["T7 merged", "2026-12-19"])),
        ("from", FieldType::Array) => Some(json!(["T7"])),
        ("projects", FieldType::Array) => Some(json!(["all"])),
        ("takes", FieldType::Array) => Some(json!(["agent-team-t681-review-notes"])),
        ("messages", FieldType::Array) => Some(json!([{"door": "discord", "id": "1001"}])),
        ("items", FieldType::Array) => Some(json!([
            {"number": 3, "item": "request/T1/plan/2026-12-01T00:00:00Z", "line": "- **3** T1 plan: Approve? - unblocks 1 (1 task)"},
            {"number": 4, "line": "- **4** T2 Two: interview under way <#22> - unblocks 1 (1 task)"}
        ])),
        _ => None,
    }
}

fn ordinary(name: &str, want: FieldType) -> Value {
    narrow_sample(name, want).unwrap_or_else(|| sample(want))
}

const EDGE_VALUES: &str = r#"[
    null, "", "text", "text\n", "5", "5\n", "T1", "T1\n", "team",
    "2026-12-01T00:00:00Z", "2026-12-01T00:00:00Z\n", "2026-99-99T99:99:99Z",
    0, 7, -1, 1.5, 2.0, 1e3, U64_MAX, PAST_U64_MAX, true, false,
    [], [1, 2], [-1], [2.0], [1e3], [PAST_U64_MAX], [null], ["1"], ["1\n"], [""], ["text"], [{}],
    {}, {"key": 1},
    {"door": "discord", "id": "12"}, {"door": "discord", "id": "12\n"}, {"door": "discord", "id": ""},
    {"door": "nowhere", "id": "12"}, {"door": "discord"}, [{"door": "discord", "id": "12"}],
    "NINETEEN_DIGITS", ["NINETEEN_DIGITS"], NINETEEN_DIGITS
]"#;

fn edge_values() -> Value {
    parse(
        &EDGE_VALUES
            .replace("PAST_U64_MAX", &(u128::from(u64::MAX) + 1).to_string())
            .replace("U64_MAX", &u64::MAX.to_string())
            .replace("NINETEEN_DIGITS", &"1".repeat(19)),
    )
}

fn taken(spec: &KindSpec, line: &Map<String, Value>) -> Option<Value> {
    let line = wire_upcast(&Value::Object(line.clone()));
    spec.writers()
        .iter()
        .any(|writer| CONTRACT.append_problems(&line, writer).is_empty())
        .then_some(line)
}

fn unread(mut line: Value) -> Option<String> {
    line["v"] = json!(CURRENT_VERSION);
    line["writer"] = json!("team-log");
    upcast(1, &line)
        .err()
        .map(|error| format!("{line}: {error}"))
}

#[test]
fn every_line_the_contract_takes_reads_at_the_current_version() {
    let edges = edge_values();
    let edges = edges.as_array().map(Vec::as_slice).unwrap_or_default();
    let mut failures = Vec::new();
    for spec in CONTRACT.kinds {
        let types = spec.field_types();
        let task = if TEAM_KINDS.contains(&spec.name) {
            "team"
        } else {
            "T1"
        };
        let mut base = Map::new();
        base.insert("ts".to_owned(), json!("2026-12-01T00:00:00Z"));
        base.insert("task".to_owned(), json!(task));
        base.insert("event".to_owned(), json!(spec.name));
        for (name, want) in &types {
            let required = spec.required.iter().any(|(held, _)| held == name);
            let chosen = spec.one_of.iter().any(|set| set.first() == Some(name));
            if required || chosen {
                base.insert((*name).to_owned(), ordinary(name, *want));
            }
        }
        let fields = types.iter().map(|(name, want)| (*name, Some(*want)));
        for (name, want) in fields.chain([("ts", None), ("task", None)]) {
            let mut line = base.clone();
            for set in spec.one_of.iter().filter(|set| set.contains(&name)) {
                for other in *set {
                    line.remove(*other);
                }
            }
            for (_, rules) in spec.field_when.iter().filter(|(held, _)| *held == name) {
                for (on, values) in *rules {
                    line.insert((*on).to_owned(), json!(values.first()));
                }
            }
            if let Some(want) = want {
                line.insert(name.to_owned(), ordinary(name, want));
            }
            assert!(
                taken(spec, &line).is_some(),
                "the contract refuses the ordinary {} line with {name}: {line:?}",
                spec.name
            );
            let values = match want {
                Some(want) if narrow_sample(name, want).is_some() => vec![ordinary(name, want)],
                Some(FieldType::OneOf(choices)) => edges
                    .iter()
                    .cloned()
                    .chain(choices.iter().map(|choice| json!(choice)))
                    .collect(),
                _ => edges.to_vec(),
            };
            let mut absent = line.clone();
            absent.remove(name);
            let lines = values.into_iter().map(|value| {
                let mut line = line.clone();
                line.insert(name.to_owned(), value);
                line
            });
            failures.extend(
                lines
                    .chain([absent])
                    .filter_map(|line| taken(spec, &line))
                    .filter_map(unread),
            );
        }
    }
    let first: Vec<&String> = failures.iter().take(20).collect();
    assert!(
        failures.is_empty(),
        "the contract takes {} lines the reader cannot read, among them: {first:#?}",
        failures.len()
    );
}

#[test]
fn a_full_line_of_each_kind_reads_as_its_variant_with_every_field() {
    for spec in CONTRACT.kinds {
        let fields: Map<String, Value> = spec
            .field_types()
            .into_iter()
            .map(|(name, want)| (name.to_owned(), ordinary(name, want)))
            .collect();
        let mut line = Map::new();
        line.insert("ts".to_owned(), json!("2026-12-01T00:00:00Z"));
        line.insert("task".to_owned(), json!("T1"));
        line.insert("event".to_owned(), json!(spec.name));
        line.insert("v".to_owned(), json!(CURRENT_VERSION));
        line.insert("unknown_field".to_owned(), json!("ignored"));
        line.extend(fields.clone());
        let read = EventKind::read(spec.name, &Value::Object(line));
        let Ok(kind) = read else {
            unreachable!("{} does not read: {read:?}", spec.name);
        };
        assert_eq!(kind.kind(), spec.name);
        assert_eq!(
            kind.fields().ok(),
            Some(Value::Object(fields)),
            "{}",
            spec.name
        );
    }
}

#[test]
fn the_door_neutral_variants_read_the_wire_names_and_door_references_of_version_2() {
    let line = json!({
        "conversation_kind": "task", "conversation": {"door": "discord", "id": "11"},
        "message": {"door": "discord", "id": "22"}, "file": "a.png"
    });
    let read = EventKind::read("attachment-posted", &line);
    let Ok(EventKind::AttachmentPosted(boxed)) = read else {
        unreachable!("attachment-posted reads as AttachmentPosted: {read:?}");
    };
    let AttachmentPosted {
        conversation,
        message,
        file,
        ..
    } = *boxed;
    assert_eq!(
        (conversation.id(), message.id(), file.as_str()),
        ("11", "22", "a.png")
    );
    let read = EventKind::read(
        "conversation",
        &json!({"conversation": {"door": "discord", "id": "33"}}),
    );
    assert!(
        matches!(read, Ok(EventKind::Conversation(ref read)) if read.conversation.id() == "33")
    );
    assert!(EventKind::read("thread", &json!({"discord_thread": "33"})).is_err());
    let read = EventKind::read(
        "opened",
        &json!({"project": "p", "path": "topic", "type": "t", "title": "t", "branch": "b", "base": "d",
                "base_sha": "s", "worktree": "w", "message": {"door": "discord", "id": "44"},
                "channel": {"door": "discord", "id": "55"}}),
    );
    assert!(matches!(read, Ok(EventKind::Opened(ref read))
        if read.message.as_ref().map(|id| id.id()) == Some("44") && read.channel.as_ref().map(|id| id.id()) == Some("55")));
}

#[test]
fn a_kind_the_contract_lacks_is_refused_by_name_a_historical_one_too() {
    for kind in ["plan-ready", "no-such-kind"] {
        let read = EventKind::read(kind, &json!({"anything": 1}));
        assert_eq!(
            read.map_err(|error| error.to_string()),
            Err(format!("unknown event kind '{kind}'"))
        );
    }
}

fn cases() -> Vec<Value> {
    repo_file("tests/fixtures/contract-problems.jsonl")
        .lines()
        .map(parse)
        .collect()
}

fn problems_of(case: &Value) -> Vec<String> {
    let line = &case["line"];
    match case["check"].as_str() {
        Some("append") => {
            CONTRACT.append_problems(line, case["writer"].as_str().unwrap_or_default())
        }
        Some("check") => CONTRACT.check_problems(line),
        other => panic!("a case's check is append or check, not {other:?}"),
    }
}

fn assert_cases(name: &str) {
    let cases: Vec<Value> = cases()
        .into_iter()
        .filter(|case| case["name"] == name)
        .collect();
    assert!(!cases.is_empty(), "no case is named {name}");
    for case in cases {
        let expected: Vec<String> = case["problems"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|problem| problem.as_str().unwrap_or_default().to_owned())
            .collect();
        assert_eq!(problems_of(&case), expected, "{case}");
    }
}

macro_rules! message_tests {
    ($($name:ident),+ $(,)?) => {
        $(
            #[test]
            fn $name() {
                assert_cases(stringify!($name));
            }
        )+

        #[test]
        fn every_case_of_the_fixture_has_its_test() {
            let tested: BTreeSet<&str> = [$(stringify!($name)),+].into_iter().collect();
            let named: BTreeSet<String> = cases()
                .iter()
                .map(|case| case["name"].as_str().unwrap_or_default().to_owned())
                .collect();
            assert_eq!(named.iter().map(String::as_str).collect::<BTreeSet<_>>(), tested);
        }
    };
}

message_tests!(
    not_a_json_object,
    missing_key,
    ts_shape,
    task_shape,
    team_task,
    event_name,
    line_problems_together,
    writer,
    field_writer,
    needs,
    one_of_none,
    one_of_both,
    type_string,
    type_number,
    type_array,
    type_object,
    type_boolean,
    type_choice,
    numbers_not_a_list,
    numbers_items,
    id_string,
    id_number,
    id_other,
    digits_string,
    digits_other,
    empty_optional_untyped,
    field_when,
    unknown_kind,
    legacy_before_strict_from,
    first_failing_step,
    problems_in_order,
    appended_fields,
    passes,
);

static THREE_WAY: Contract = Contract {
    about: &[],
    strict_from: "2026-10-23T00:00:00Z",
    kinds: &[KindSpec {
        name: "estimate",
        writer: Writers::One("team-log"),
        inbox: false,
        push: false,
        retired: None,
        about: None,
        required: &[],
        optional: &[
            ("hours", FieldType::Number),
            ("days", FieldType::Number),
            ("weeks", FieldType::Number),
        ],
        field_writers: &[],
        field_when: &[],
        one_of: &[&["hours", "days", "weeks"]],
    }],
};

#[test]
fn one_of_more_than_two_takes_only_one() {
    let line = json!({"ts": "2026-11-01T00:00:00Z", "task": "T1", "event": "estimate", "hours": 1, "weeks": 2});
    assert_eq!(
        THREE_WAY.append_problems(&line, "team-log"),
        ["an estimate takes hours or days or weeks, only one"]
    );
    let line = json!({"ts": "2026-11-01T00:00:00Z", "task": "T1", "event": "estimate"});
    assert_eq!(
        THREE_WAY.kind_problems(&line, false),
        ["an estimate needs hours or days or weeks"]
    );
}

#[test]
fn only_teamd_writes_work_left_and_only_on_a_pause_with_cause_stow() {
    let paused = |cause: &str, left: Value| json!({"ts": "2026-12-29T01:00:00Z", "task": "T1", "event": "paused", "reason": "stowed", "cause": cause, "role": "builder", "session": "a1a1a1a1", "work_left": left});
    for left in [true, false] {
        assert_eq!(
            CONTRACT.append_problems(&paused("stow", json!(left)), "teamd"),
            Vec::<String>::new()
        );
        assert_eq!(
            CONTRACT.append_problems(&paused("stow", json!(left)), "team-log"),
            ["a paused's work_left is written by teamd, not team-log"]
        );
        assert_eq!(
            CONTRACT.append_problems(&paused("worker", json!(left)), "teamd"),
            ["a paused's work_left is only for cause stow, not \"worker\""]
        );
    }
    assert_eq!(
        CONTRACT
            .append_problems(&paused("stow", json!("false")), "teamd")
            .len(),
        1
    );
}

#[test]
fn only_a_done_door_posts_settle_carries_its_messages() {
    let done = json!({"ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "effect-settled", "effect": "door-post", "target": "1500", "key": "post-0123456789abcdef0123456789abcdef", "outcome": "done", "messages": [{"door": "discord", "id": "1501"}, {"door": "discord", "id": "1502"}]});
    assert_eq!(
        CONTRACT.append_problems(&done, "teamd"),
        Vec::<String>::new()
    );
    let mut failed = done.clone();
    failed["outcome"] = json!("failed");
    assert_eq!(
        CONTRACT.append_problems(&failed, "teamd"),
        ["an effect-settled's messages is only for outcome done, not \"failed\""]
    );
    let mut opened = done.clone();
    opened["effect"] = json!("conversation-open");
    assert_eq!(
        CONTRACT.append_problems(&opened, "teamd"),
        ["an effect-settled's messages is only for effect door-post, not \"conversation-open\""]
    );
    let mut text = done;
    text["messages"] = json!("1501");
    assert_eq!(CONTRACT.append_problems(&text, "teamd").len(), 1);
}

#[test]
fn ts_is_a_time_a_utc_clock_shows() {
    let line = |ts: &str| json!({"ts": ts, "task": "T1", "event": "started"});
    for bad in [
        "2026-13-01T00:00:00Z",
        "2026-10-00T00:00:00Z",
        "2026-02-31T00:00:00Z",
        "2026-02-29T00:00:00Z",
        "2026-10-22T24:00:00Z",
        "2026-10-22T01:60:00Z",
        "2026-10-22T01:00:60Z",
        "2026-10-22T01:00:00.5Z",
        "-000001-01-01T00:00:00Z",
    ] {
        assert_eq!(
            line_problems(&line(bad)),
            ["ts must be a UTC time like 2026-10-22T01:00:00Z"],
            "{bad}"
        );
    }
    assert!(line_problems(&line("2028-02-29T00:00:00Z")).is_empty());
}

fn standing_word_line(event: &str, fields: Value) -> Value {
    let mut line = json!({"ts": "2026-12-18T00:00:00Z", "task": "T1", "event": event});
    if let (Some(line), Some(fields)) = (line.as_object_mut(), fields.as_object()) {
        for (name, value) in fields {
            line.insert(name.clone(), value.clone());
        }
    }
    line
}

#[test]
fn the_standing_word_and_the_breakers_kinds_have_their_writers_fields_and_inbox_and_push_flags() {
    for (kind, writers, inbox, push) in [
        ("merge-approved", vec!["teamd"], true, true),
        ("merge-delegated", vec!["teamd"], true, true),
        (
            "merge-delegation-withdrawn",
            vec!["team-log", "team-merge"],
            true,
            true,
        ),
        ("merge-breaker-tripped", vec!["team-merge"], true, true),
        ("merge-word-refused", vec!["team-merge"], true, false),
    ] {
        let Some(spec) = CONTRACT.kind(kind) else {
            unreachable!("{kind} is a kind");
        };
        assert_eq!(spec.writers(), writers, "{kind}");
        assert_eq!((spec.inbox, spec.push), (inbox, push), "{kind}");
        let retired = matches!(
            kind,
            "merge-approved" | "merge-delegated" | "merge-delegation-withdrawn"
        );
        assert_eq!(
            spec.retired,
            retired.then_some("T1093, since a PR merges once its gates pass (sops/merging.md)"),
            "{kind}"
        );
    }
    let id = json!({"door": "discord", "id": "1001"});
    let delegated = standing_word_line(
        "merge-delegated",
        json!({"message": id, "channel": id, "act_key": "merge-delegated/T1/1001/0123456789ab"}),
    );
    assert_eq!(
        CONTRACT.append_problems(&delegated, "teamd"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&delegated, "team-log"),
        ["merge-delegated events are written by teamd, not team-log"]
    );
    let withdrawn = standing_word_line(
        "merge-delegation-withdrawn",
        json!({"message": id, "channel": id}),
    );
    for writer in ["team-log", "team-merge"] {
        assert_eq!(
            CONTRACT.append_problems(&withdrawn, writer),
            Vec::<String>::new(),
            "{writer}"
        );
    }
    let with_reason = standing_word_line(
        "merge-delegation-withdrawn",
        json!({"message": id, "channel": id, "reason": "it does not read back"}),
    );
    assert_eq!(
        CONTRACT.append_problems(&with_reason, "team-merge"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&with_reason, "team-log"),
        ["a merge-delegation-withdrawn's reason is written by team-merge, not team-log"]
    );
}

#[test]
fn a_refused_word_is_default_or_carried_and_only_a_carried_one_names_the_word_it_carried() {
    let refused = |fields: Value| standing_word_line("merge-word-refused", fields);
    let default = refused(
        json!({"url": "https://github.com/o/r/pull/1", "head": "a".repeat(40), "word": "default", "reasons": ["the short list"]}),
    );
    assert_eq!(
        CONTRACT.append_problems(&default, "team-merge"),
        Vec::<String>::new()
    );
    let carried = refused(
        json!({"url": "https://github.com/o/r/pull/1", "head": "a".repeat(40), "word": "carried", "carried": "b".repeat(40), "reasons": []}),
    );
    assert_eq!(
        CONTRACT.append_problems(&carried, "team-merge"),
        Vec::<String>::new()
    );
    let mut stray = default.clone();
    stray["carried"] = json!("b".repeat(40));
    assert_eq!(
        CONTRACT.append_problems(&stray, "team-merge"),
        ["a merge-word-refused's carried is only for word carried, not \"default\""]
    );
    let mut other = default.clone();
    other["word"] = json!("standing");
    assert!(
        !CONTRACT.append_problems(&other, "team-merge").is_empty(),
        "word is a choice of default and carried"
    );
    let mut bare = default;
    bare.as_object_mut().map(|line| line.remove("reasons"));
    assert_eq!(
        CONTRACT.append_problems(&bare, "team-merge"),
        ["merge-word-refused needs reasons"]
    );
}

#[test]
fn a_merged_may_carry_the_word_it_carried_and_the_delegation_and_a_merge_approved_the_items_number()
{
    let merged = |fields: Value| {
        let mut base =
            json!({"pr": 7, "merge": "c".repeat(40), "head": "a".repeat(40), "by": "the plan"});
        if let (Some(base), Some(fields)) = (base.as_object_mut(), fields.as_object()) {
            base.extend(fields.clone());
        }
        standing_word_line("merged", base)
    };
    let with = merged(json!({"approval": "head", "carried": "b".repeat(40)}));
    assert_eq!(
        CONTRACT.append_problems(&with, "team-merge"),
        Vec::<String>::new()
    );
    let delegated =
        merged(json!({"approval": "default", "delegation": {"door": "discord", "id": "1001"}}));
    assert_eq!(
        CONTRACT.append_problems(&delegated, "team-merge"),
        Vec::<String>::new()
    );
    let approved = |item: Value| {
        standing_word_line(
            "merge-approved",
            json!({"url": "https://github.com/o/r/pull/1", "message": {"door": "discord", "id": "1001"}, "head": "a".repeat(40), "item": item}),
        )
    };
    assert_eq!(
        CONTRACT.append_problems(&approved(json!(3)), "teamd"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&approved(json!("3")), "teamd"),
        ["item must be a number, got a string"]
    );
}

#[test]
fn a_todo_opens_and_a_dropped_closes_as_teamd_alone_writes_them_with_the_day_verbs_act_key() {
    let opened = json!({
        "ts": "2026-12-09T09:30:00Z", "task": "team", "event": "item-opened",
        "item": "todo/20261209T093000Z-a0f3c9", "kind": "todo", "owes": "daniel",
        "waits": "daniel", "text": "renew the passport", "since": "2026-12-09",
        "act_key": "day/1001/add/8a90f2b60908",
    });
    assert_eq!(
        CONTRACT.append_problems(&opened, "teamd"),
        Vec::<String>::new()
    );
    assert_eq!(
        CONTRACT.append_problems(&opened, "team-log"),
        ["item-opened events are written by teamd, not team-log"]
    );
    let closed = json!({
        "ts": "2026-12-10T09:30:00Z", "task": "team", "event": "item-closed",
        "item": "todo/20261209T093000Z-a0f3c9", "reason": "dropped",
        "act_key": "day/1002/drop/8a90f2b60908",
    });
    assert_eq!(
        CONTRACT.append_problems(&closed, "teamd"),
        Vec::<String>::new()
    );
    let mut other = closed.clone();
    other["reason"] = json!("forgotten");
    assert_eq!(
        CONTRACT.append_problems(&other, "teamd"),
        ["reason must be one of answered, settled, done, ended, expired, superseded, dropped"]
    );
}

#[test]
fn the_preference_kind_is_the_teams_line_written_by_teamd_with_the_specs_fields() {
    let proposed = json!({"state": ["proposed"]});
    let answered = json!({"state": ["set", "dropped", "retired"]});
    assert_eq!(
        CONTRACT.kind("preference").map(KindSpec::to_json),
        Some(json!({
            "writer": "teamd",
            "about": "a line of an entry of Daniel's preferences record, the team's: a proposed line carries the entry, or retires alone for a proposal to retire one, and the ask that lists it; a later line carries what became of it on Daniel's answer, with that answer's message; written by teamd alone",
            "required": {"id": "string", "state": ["proposed", "set", "dropped", "retired"]},
            "optional": {
                "topic": ["design", "code", "testing", "writing", "ui", "process", "asking", "tools-and-cost", "safety"],
                "projects": "array",
                "text": "string",
                "words": "string",
                "said": "string",
                "source": "string",
                "ask": "string",
                "replaces": "string",
                "retires": "string",
                "message": "id"
            },
            "field_when": {
                "topic": proposed, "projects": proposed, "text": proposed, "words": proposed,
                "said": proposed, "source": proposed, "ask": proposed, "replaces": proposed,
                "retires": proposed, "message": answered
            }
        }))
    );
    assert!(TEAM_KINDS.contains(&"preference"));
    assert!(TEAMD_KINDS.contains(&"preference"));
}

#[test]
fn the_setting_kind_is_the_teams_line_written_by_teamd_with_the_specs_fields() {
    let broken = json!({"state": ["broken"]});
    assert_eq!(
        CONTRACT.kind("setting").map(KindSpec::to_json),
        Some(json!({
            "writer": "teamd",
            "about": "a line of what teamd saw of one of a machine's settings, the team's: good is the text in force, now the good copy; broken is a text that is not valid, with why it is not repaired, or without why as its repair starts; repaired is the text the repair wrote; written by teamd alone",
            "required": {
                "name": ["capacity", "stack"],
                "machine": "string",
                "state": ["good", "broken", "repaired"],
                "sha": "string"
            },
            "optional": {
                "was": "string",
                "settled": ["first", "answer", "back"],
                "problem": "string",
                "why": ["no-good", "refused", "twice", "failed", "copy-lost", "unread", "still"]
            },
            "field_when": {"settled": {"state": ["good"]}, "problem": broken, "why": broken}
        }))
    );
    assert!(TEAM_KINDS.contains(&"setting"));
    assert!(TEAMD_KINDS.contains(&"setting"));
    assert_eq!(
        MachineSetting::ALL.map(|setting| (setting.as_str(), setting.file())),
        [("capacity", "capacity.json"), ("stack", "stack.json")]
    );
}

#[test]
fn a_setting_line_takes_each_field_only_on_its_state_and_only_the_task_team() {
    let line = |state: &str, field: &str, value: &str| {
        let mut line = json!({"ts": "2026-12-01T00:00:00Z", "task": "team", "event": "setting", "name": "stack", "machine": "one", "state": state, "sha": "absent"});
        line[field] = json!(value);
        line
    };
    for (state, field, value) in [
        ("good", "settled", "back"),
        ("good", "was", "absent"),
        ("broken", "problem", "it holds no object"),
        ("broken", "why", "twice"),
        ("repaired", "was", "unread"),
    ] {
        assert_eq!(
            CONTRACT.append_problems(&line(state, field, value), "teamd"),
            Vec::<String>::new(),
            "{state} {field}"
        );
    }
    for (state, field, value, only) in [
        ("good", "problem", "x", "broken"),
        ("repaired", "why", "still", "broken"),
        ("broken", "settled", "answer", "good"),
    ] {
        assert_eq!(
            CONTRACT.append_problems(&line(state, field, value), "teamd"),
            [format!(
                "a setting's {field} is only for state {only}, not \"{state}\""
            )]
        );
    }
    let mut of_a_task = line("good", "was", "absent");
    of_a_task["task"] = json!("T1");
    assert_eq!(CONTRACT.append_problems(&of_a_task, "teamd").len(), 1);
    assert_eq!(
        CONTRACT
            .append_problems(&line("good", "was", "absent"), "coordinator")
            .len(),
        1
    );
}
