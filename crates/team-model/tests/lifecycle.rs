#![cfg(test)]
#![allow(
    clippy::string_slice,
    clippy::unreachable,
    reason = "a failed expectation is the test's report"
)]

use std::path::PathBuf;

use proptest::prelude::*;
use serde_json::{Map, Value, json};
use team_model::canonical::RepoMoves;
use team_model::contract::{CONTRACT, FieldType};
use team_model::lease::Time;
use team_model::lifecycle::{
    Approval, Cause, CauseRow, DefaultRow, Effect, GENERATED, KindRow, LaunchRule, LifecycleState,
    Phase, ResumeRule, Status, Stow, StowState, TABLE, TEAM_ABOUT, Table, legacy_cause,
    lifecycle_json, park_cause,
};
use team_model::rename::KINDS as RENAMED_KINDS;

fn repo_file(path: &str) -> String {
    let full = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join(path);
    std::fs::read_to_string(&full)
        .unwrap_or_else(|error| panic!("cannot read {}: {error}", full.display()))
}

fn parse(text: &str) -> Value {
    serde_json::from_str(text).unwrap_or_else(|error| panic!("not JSON: {error}: {text}"))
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

fn keys(value: &Value) -> Vec<String> {
    value
        .as_object()
        .map(|object| object.keys().cloned().collect())
        .unwrap_or_default()
}

fn epoch(ts: &str) -> i64 {
    Time::parse(ts)
        .unwrap_or_else(|| panic!("{ts} is no UTC time"))
        .seconds()
}

fn stamp(seconds: i64) -> String {
    Time::from_seconds(seconds).iso()
}

fn merged(mut event: Value, fields: Value) -> Value {
    if let (Value::Object(event), Value::Object(fields)) = (&mut event, fields) {
        event.extend(fields);
    }
    event
}

fn problems_after<'event>(
    table: &Table,
    events: impl IntoIterator<Item = &'event Value>,
    event: &Value,
) -> Vec<String> {
    table.problems(
        &table.fold(events),
        &RepoMoves::embedded().canonical_event(event),
    )
}

struct Ledger {
    events: Vec<Value>,
    from: i64,
}

impl Ledger {
    fn new() -> Ledger {
        Ledger::from("2026-11-01T00:00:00Z")
    }

    fn from(ts: &str) -> Ledger {
        Ledger {
            events: Vec::new(),
            from: epoch(ts),
        }
    }

    fn on(&mut self, kind: &str, fields: Value) {
        let n = i64::try_from(self.events.len()).unwrap_or_default();
        let event = json!({"ts": stamp(self.from + n * 60), "task": "T1", "event": kind});
        self.events.push(merged(event, fields));
    }

    fn opened(&mut self, path: &str) {
        self.on(
            "opened",
            json!({"project": "proj", "path": path, "type": "feat", "title": "The tooling",
                "branch": "feat/T1-tooling", "base": "dev", "base_sha": "0123456", "worktree": "/w/1"}),
        );
    }

    fn builder_launch(&mut self, session: &str) {
        self.on(
            "launch",
            json!({"role": "builder", "session": session, "worktree": "/w/1", "toolkits": []}),
        );
    }

    fn state(&self) -> LifecycleState {
        TABLE.fold(&self.events)
    }

    fn json(&self) -> Value {
        self.state().to_json()
    }

    fn phase(&self) -> String {
        lifecycle_phase(&self.state())
    }

    fn status_phase(&self) -> String {
        let state = self.state();
        format!("{} {}", state.status.name(), lifecycle_phase(&state))
    }

    fn next_ts(&self) -> String {
        stamp(
            self.events
                .last()
                .and_then(|event| event["ts"].as_str())
                .map_or_else(|| epoch("2026-11-01T00:00:00Z"), epoch)
                + 60,
        )
    }

    fn problems(&self, kind: &str, fields: Value) -> Vec<String> {
        self.problems_in(&TABLE, kind, fields)
    }

    fn problems_in(&self, table: &Table, kind: &str, fields: Value) -> Vec<String> {
        let event = merged(
            json!({"ts": self.next_ts(), "task": "T1", "event": kind}),
            fields,
        );
        problems_after(table, &self.events, &event)
    }

    fn refusal(&self, role: &str, past: &[&str]) -> Vec<String> {
        let past: Vec<String> = past.iter().map(|id| (*id).to_owned()).collect();
        self.state().launch_refusal("T1", role, &past, true, None)
    }

    fn parks(&self, fields: &[&str]) -> Value {
        pick(&self.json()["parks"], fields)
    }

    fn park_ids(&self) -> Vec<String> {
        self.state()
            .parks
            .iter()
            .map(|park| park.id.clone())
            .collect()
    }
}

fn lifecycle_phase(state: &LifecycleState) -> String {
    if state.status == Status::Closed {
        "closed".to_owned()
    } else if state.parks.iter().any(|park| park.kind == "held") {
        "held".to_owned()
    } else if state.parks.iter().any(|park| park.kind == "blocked") {
        "blocked".to_owned()
    } else {
        state.phase.name().to_owned()
    }
}

fn pick(items: &Value, fields: &[&str]) -> Value {
    Value::Array(
        items
            .as_array()
            .into_iter()
            .flatten()
            .map(|item| Value::Array(fields.iter().map(|field| item[*field].clone()).collect()))
            .collect(),
    )
}

fn strings(items: &[&str]) -> Vec<String> {
    items.iter().map(|item| (*item).to_owned()).collect()
}

#[test]
fn the_committed_lifecycle_table_is_the_generators_output() {
    let committed = repo_file("../../bin/lib/lifecycle.json");
    assert!(
        committed == lifecycle_json(),
        "bin/lib/lifecycle.json differs from team-model's table: run teamd generate lifecycle > bin/lib/lifecycle.json"
    );
}

#[test]
fn the_generated_table_is_pretty_json_with_its_marker_first_and_a_final_newline() {
    let text = lifecycle_json();
    assert!(text.starts_with(&format!(
        "{{\n  \"generated\": \"{GENERATED}\",\n  \"about\": [\n    \""
    )));
    assert!(text.ends_with("}\n"));
    assert!(!text.ends_with("\n\n"));
    assert!(GENERATED.contains("teamd generate lifecycle > bin/lib/lifecycle.json"));
    let parsed = parse(&text);
    assert_eq!(
        keys(&parsed),
        [
            "generated",
            "about",
            "asked_parks_from",
            "lifecycle_from",
            "refusing_writers",
            "paths",
            "phases",
            "default",
            "kinds",
            "causes"
        ]
    );
    assert_eq!(
        keys(&parsed["kinds"]),
        TABLE
            .kinds
            .iter()
            .map(|row| row.kind.to_owned())
            .collect::<Vec<_>>()
    );
}

#[test]
fn the_table_transcribes_origin_devs_lifecycle_json_but_who_logs_a_workers_park_and_version_2s_names()
 {
    let origin = parse(&repo_file("tests/fixtures/lifecycle-origin.json"));
    let mut generated = parse(&lifecycle_json());
    let Some(object) = generated.as_object_mut() else {
        unreachable!("the table is an object");
    };
    assert_eq!(object.shift_remove("generated"), Some(json!(GENERATED)));
    if let Some(Value::Object(kinds)) = object.get_mut("kinds") {
        let named: Vec<(String, Value)> = std::mem::take(kinds).into_iter().collect();
        for (kind, row) in named {
            assert!(
                RENAMED_KINDS.iter().all(|rename| rename.old != kind),
                "{kind}"
            );
            let old = RENAMED_KINDS
                .iter()
                .find(|rename| rename.new == kind)
                .map_or(kind.as_str(), |rename| rename.old)
                .to_owned();
            kinds.insert(old, row);
        }
    }
    if let Some(Value::Array(about)) = object.get_mut("about") {
        let causes = about.iter().position(|line| {
            line.as_str()
                .is_some_and(|text| text.starts_with("causes gives"))
        });
        let Some(at) = causes else {
            unreachable!("the table says what each cause is");
        };
        let now = about[at].as_str().unwrap_or_default().to_owned();
        assert!(
            now.contains("daniel, only with message, Daniel's word"),
            "{now}"
        );
        let week = "or a launch refused for room or for the week, of brief-build-NN or a \
                    relaunch's brief-resume-build-NN, while ticket NN's worktree is open)";
        assert!(now.contains(week), "{now}");
        about[at] = Value::from(
            now.replace(
                week,
                "or a room refusal of brief-build-NN or a relaunch's brief-resume-build-NN while \
                 ticket NN's worktree is open)",
            )
            .replace("only with message", "only with discord_message"),
        );
    }
    let limit = &mut object["causes"]["limit"]["launch"];
    assert_eq!(limit, "role");
    *limit = json!("any");
    let kept: Vec<(String, Value)> = std::mem::take(object).into_iter().collect();
    for (key, value) in kept {
        if key == "paths" {
            let start: serde_json::Map<String, Value> = value
                .as_object()
                .into_iter()
                .flatten()
                .map(|(path, row)| (path.clone(), row["start"].clone()))
                .collect();
            object.insert("start".to_owned(), Value::Object(start));
        } else {
            object.insert(key, value);
        }
    }
    if let Some(Value::Array(about)) = object.get_mut("about") {
        let at = about
            .iter()
            .position(|line| {
                line.as_str()
                    .is_some_and(|text| text.starts_with("phases is every work phase"))
            })
            .unwrap_or_default();
        about[at] = Value::from(
            "phases is every work phase in order; start gives the phase an opened sets by its path, planning for a path it does not list.",
        );
    }
    assert_eq!(
        object.get("refusing_writers"),
        Some(&json!(["team-log", "team-ui"]))
    );
    object.insert(
        "refusing_writers".to_owned(),
        json!(["team-answer", "team-log", "team-ui"]),
    );
    if let Some(Value::Object(kinds)) = object.get_mut("kinds") {
        assert_eq!(kinds.shift_remove("trial"), Some(json!({})));
        for kind in [
            "merge-delegated",
            "merge-delegation-withdrawn",
            "merge-breaker-tripped",
            "merge-word-refused",
        ] {
            assert_eq!(
                kinds.shift_remove(kind),
                Some(json!({"status": ["open", "closed"]})),
                "{kind}"
            );
        }
    }
    if let Some(Value::Array(about)) = object.get_mut("about") {
        let before = about.len();
        about.retain(|line| line.as_str() != Some(TEAM_ABOUT));
        assert_eq!(about.len(), before - 1);
    }
    let who = |table: &Value| {
        table["about"].as_array().and_then(|lines| {
            lines.iter().position(|line| {
                line.as_str()
                    .is_some_and(|text| text.starts_with("Who logs each: "))
            })
        })
    };
    let (Some(at), Some(was)) = (who(&generated), who(&origin)) else {
        unreachable!("both say who logs each cause");
    };
    let now = generated["about"][at].as_str().unwrap_or_default();
    assert!(
        now.contains("worker a worker's blocked, need-toolkit or other paused report (teamd)"),
        "{now}"
    );
    assert!(
        now.contains("offline a worker's paused report, its why stowed, held or offline"),
        "{now}"
    );
    generated["about"][at] = origin["about"][was].clone();
    assert_eq!(
        serde_json::to_string(&sorted(&generated)).unwrap_or_default(),
        serde_json::to_string(&sorted(&origin)).unwrap_or_default()
    );
    assert_eq!(keys(&generated), keys(&origin));
    assert_eq!(keys(&generated["kinds"]), keys(&origin["kinds"]));
    assert_eq!(keys(&generated["causes"]), keys(&origin["causes"]));
    for (kind, row) in origin["kinds"].as_object().into_iter().flatten() {
        assert_eq!(keys(&generated["kinds"][kind]), keys(row), "{kind}");
    }
    for (cause, row) in origin["causes"].as_object().into_iter().flatten() {
        assert_eq!(keys(&generated["causes"][cause]), keys(row), "{cause}");
    }
}

fn names_in(values: impl IntoIterator<Item = Value>) -> Vec<String> {
    let mut names: Vec<String> = values
        .into_iter()
        .flat_map(|value| match value {
            Value::Array(items) => items,
            Value::Null => Vec::new(),
            Value::Bool(_) | Value::Number(_) | Value::String(_) | Value::Object(_) => {
                vec![value]
            }
        })
        .filter_map(|value| value.as_str().map(str::to_owned))
        .collect();
    names.sort();
    names.dedup();
    names
}

fn variant_names(all: &[&str]) -> Vec<String> {
    let mut names = strings(all);
    names.sort();
    names
}

#[test]
fn every_name_in_the_table_is_a_variant_and_every_variant_is_in_the_table() {
    let origin = parse(&repo_file("tests/fixtures/lifecycle-origin.json"));
    let rows = |section: &str, field: &str| -> Vec<Value> {
        origin[section]
            .as_object()
            .into_iter()
            .flatten()
            .map(|(_, row)| row[field].clone())
            .collect()
    };
    let mut statuses = rows("kinds", "status");
    statuses.push(origin["default"]["status"].clone());
    let named = |all: &[&str]| variant_names(all);
    assert_eq!(
        names_in(statuses),
        named(&Status::ALL.iter().map(|one| one.name()).collect::<Vec<_>>())
    );
    let mut phases = vec![origin["phases"].clone()];
    phases.extend(
        origin["start"]
            .as_object()
            .into_iter()
            .flatten()
            .map(|(_, phase)| phase.clone()),
    );
    assert_eq!(
        names_in(phases),
        named(&Phase::ALL.iter().map(|one| one.name()).collect::<Vec<_>>())
    );
    assert_eq!(
        names_in(rows("kinds", "effect")),
        named(&Effect::ALL.iter().map(|one| one.name()).collect::<Vec<_>>())
    );
    assert_eq!(
        names_in(keys(&origin["causes"]).into_iter().map(Value::from)),
        named(&Cause::ALL.iter().map(|one| one.name()).collect::<Vec<_>>())
    );
    assert_eq!(
        names_in(rows("causes", "launch")),
        named(
            &LaunchRule::ALL
                .iter()
                .map(|one| one.name())
                .collect::<Vec<_>>()
        )
    );
    assert_eq!(
        names_in(rows("causes", "resume")),
        named(
            &ResumeRule::ALL
                .iter()
                .map(|one| one.name())
                .collect::<Vec<_>>()
        )
    );
    for status in Status::ALL {
        assert_eq!(Status::from_name(status.name()), Some(*status));
    }
    for phase in Phase::ALL {
        assert_eq!(Phase::from_name(phase.name()), Some(*phase));
    }
    for effect in Effect::ALL {
        assert_eq!(Effect::from_name(effect.name()), Some(*effect));
    }
    for cause in Cause::ALL {
        assert_eq!(Cause::from_name(cause.name()), Some(*cause));
    }
    assert_eq!(Status::from_name("paused"), None);
}

#[test]
fn the_table_names_only_contract_kinds_known_start_phases_and_refusing_writers_that_write() {
    for row in TABLE.kinds {
        assert!(
            CONTRACT.kind(row.kind).is_some(),
            "kind {} is no contract kind",
            row.kind
        );
    }
    for row in TABLE.paths {
        assert!(TABLE.phases.contains(&row.start));
    }
    for writer in TABLE.refusing_writers {
        assert!(
            CONTRACT
                .kinds
                .iter()
                .any(|kind| kind.writer.names().contains(writer)),
            "refusing writer {writer} writes no kind"
        );
    }
}

#[test]
fn the_tables_causes_name_park_kinds_and_team_time_classes_and_the_contract_types_each_kinds_causes()
 {
    let time = repo_file("../../bin/lib/time.jq");
    let parks: Vec<&str> = TABLE
        .kinds
        .iter()
        .filter(|row| row.effect == Some(Effect::Park))
        .map(|row| row.kind)
        .collect();
    assert_eq!(parks, ["held", "blocked", "waiting", "paused"]);
    for row in TABLE.causes {
        assert!(
            !row.kinds.is_empty(),
            "cause {} names no kind",
            row.cause.name()
        );
        for kind in row.kinds {
            assert!(
                parks.contains(kind),
                "cause {} names {kind}",
                row.cause.name()
            );
        }
        assert!(
            time.contains(&format!("[\"{}\", ", row.class)),
            "cause {} has class {}, no team-time phase",
            row.cause.name(),
            row.class
        );
    }
    for kind in &parks {
        let mut causes: Vec<&str> = TABLE.causes_of(kind).into_iter().map(Cause::name).collect();
        causes.sort_unstable();
        let mut typed: Vec<&str> = CONTRACT
            .kind(kind)
            .into_iter()
            .flat_map(|spec| spec.optional.iter())
            .filter(|(name, _)| *name == "cause")
            .flat_map(|(_, field)| match field {
                FieldType::OneOf(choices) => choices.to_vec(),
                FieldType::String
                | FieldType::Number
                | FieldType::Array
                | FieldType::Numbers
                | FieldType::Object
                | FieldType::Boolean
                | FieldType::Id
                | FieldType::Digits => Vec::new(),
            })
            .collect();
        typed.sort_unstable();
        assert_eq!(causes, typed, "{kind}");
    }
    let rows: Vec<String> = TABLE
        .causes
        .iter()
        .map(|row| {
            format!(
                "{} {} {} {} {} {}",
                row.cause.name(),
                row.kinds.join(","),
                row.launch.name(),
                row.resume.name(),
                row.all,
                row.class
            )
        })
        .collect();
    assert_eq!(
        rows,
        [
            "daniel-hold held never daniel false wait:daniel",
            "ask waiting never never false wait:daniel",
            "daniel waiting any id true wait:daniel",
            "outside waiting any id true wait:external",
            "task blocked any id true wait:task",
            "worker blocked,paused role id true wait:other",
            "denial blocked any id true wait:denial",
            "room paused role id true wait:machine",
            "stow paused role id true wait:off",
            "coordinator-hold paused role id true wait:off",
            "offline paused role id true wait:external",
            "limit paused role id true wait:limit",
            "machine paused any id true wait:machine",
            "shutdown paused any id true wait:off"
        ]
    );
}

#[test]
fn a_feature_task_plans_builds_is_in_review_and_awaits_merge_once_every_open_prs_head_passed() {
    let mut ledger = Ledger::new();
    assert_eq!(ledger.status_phase(), "unknown planning");
    ledger.on(
        "conversation",
        json!({"conversation": {"door": "discord", "id": "1563"}}),
    );
    assert_eq!(ledger.status_phase(), "legacy planning");
    ledger.opened("feature");
    assert_eq!(ledger.status_phase(), "open planning");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    assert_eq!(ledger.phase(), "building");
    assert_eq!(ledger.json()["since"], "2026-11-01T00:02:00Z");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
    );
    assert_eq!(ledger.phase(), "in-review");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/conv/pull/3", "head": "2222222"}),
    );
    ledger.on("review", json!({"verdict": "pass", "head": "1111111"}));
    assert_eq!(ledger.phase(), "in-review");
    ledger.on("review", json!({"verdict": "pass", "head": "2222222aaaa"}));
    assert_eq!(ledger.phase(), "awaiting-merge");
    assert_eq!(
        pick(&ledger.json()["prs"], &["number", "verdict", "merged"]),
        parse(r#"[[5,"pass",false],[3,"pass",false]]"#)
    );
    ledger.on(
        "history-rewritten",
        json!({"project": "proj", "branch": "feat/T1-tooling", "old_head": "1111111", "head": "3333333"}),
    );
    assert_eq!(ledger.phase(), "in-review");
    assert_eq!(
        pick(&ledger.json()["prs"], &["head", "verdict"]),
        parse(r#"[["3333333",null],["2222222","pass"]]"#)
    );
    ledger.on("review", json!({"verdict": "pass", "head": "3333333"}));
    assert_eq!(ledger.phase(), "awaiting-merge");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/6", "head": "4444444"}),
    );
    assert_eq!(ledger.phase(), "in-review");
    assert_eq!(
        pick(&ledger.json()["prs"], &["url", "head", "number"]),
        parse(
            r#"[["https://github.com/owner/conv/pull/3","2222222",3],["https://github.com/owner/proj/pull/6","4444444",6]]"#
        )
    );
    ledger.on("closed", json!({"archive": [], "returned": [], "kept": []}));
    assert_eq!(ledger.status_phase(), "closed closed");
}

#[test]
fn a_queued_and_a_dequeued_are_taken_by_an_open_task_and_leave_it_awaiting_merge() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    let pr = json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"});
    ledger.on("pr", pr.clone());
    ledger.on("review", json!({"verdict": "pass", "head": "1111111"}));
    assert_eq!(ledger.phase(), "awaiting-merge");
    assert!(ledger.problems("queued", pr.clone()).is_empty());
    ledger.on("queued", pr);
    let state = ledger.json();
    assert_eq!(
        (ledger.phase(), state["since"].clone()),
        ("awaiting-merge".to_owned(), json!("2026-11-01T00:02:00Z"))
    );
    let dequeued = json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "reason": "checks failed"});
    assert!(ledger.problems("dequeued", dequeued.clone()).is_empty());
    ledger.on("dequeued", dequeued);
    assert_eq!(ledger.json()["since"], "2026-11-01T00:02:00Z");
    assert_eq!(
        pick(&ledger.json()["prs"], &["number", "verdict", "merged"]),
        parse(r#"[[5,"pass",false]]"#)
    );
    ledger.on(
        "merged",
        json!({"pr": 5, "merge": "9f8e7d6", "head": "1111111", "by": "Daniel", "url": "https://github.com/owner/proj/pull/5"}),
    );
    assert_eq!(ledger.phase(), "merged");
    let table = parse(&lifecycle_json());
    assert_eq!(
        json!([table["kinds"]["queued"], table["kinds"]["dequeued"]]),
        json!([{}, {}])
    );
}

#[test]
fn a_pass_on_a_fixs_head_counts_for_the_pr_logged_at_that_head_after_it_as_for_a_rewrite_to_it() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
    );
    ledger.on("review", json!({"verdict": "findings", "head": "1111111"}));
    ledger.on("review", json!({"verdict": "pass", "head": "2222222"}));
    assert_eq!(ledger.phase(), "in-review");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "2222222"}),
    );
    assert_eq!(ledger.phase(), "awaiting-merge");
    ledger.on(
        "history-rewritten",
        json!({"project": "proj", "branch": "feat/T1-tooling", "old_head": "2222222", "head": "1111111"}),
    );
    assert_eq!(
        format!("{} {}", ledger.phase(), ledger.json()["prs"][0]["verdict"]),
        "in-review \"findings\""
    );
}

#[test]
fn a_pass_logged_before_a_prs_first_pr_event_is_no_review_of_that_pr_at_its_pr_or_at_a_rewrite_to_it()
 {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("review", json!({"verdict": "pass", "head": "1111111"}));
    ledger.on("review", json!({"verdict": "pass", "head": "2222222"}));
    ledger.on(
        "gate-run",
        json!({"run": "gate-1", "head": "1111111", "outcome": "pushed"}),
    );
    let pr = |url: &str, head: &str| json!({"url": url, "head": head});
    let url = "https://github.com/owner/proj/pull/5";
    let phase_verdict =
        |ledger: &Ledger| format!("{} {}", ledger.phase(), ledger.json()["prs"][0]["verdict"]);
    ledger.on("pr", pr(url, "1111111"));
    assert_eq!(phase_verdict(&ledger), "in-review null");
    ledger.on(
        "history-rewritten",
        json!({"project": "proj", "branch": "feat/T1-tooling", "old_head": "1111111", "head": "2222222"}),
    );
    assert_eq!(phase_verdict(&ledger), "in-review null");
    ledger.on("review", json!({"verdict": "pass", "head": "2222222"}));
    assert_eq!(ledger.phase(), "awaiting-merge");

    ledger.on("review", json!({"verdict": "pass", "head": "3333333"}));
    ledger.on("pr", pr(&format!("{url}/"), "3333333"));
    assert_eq!(phase_verdict(&ledger), "awaiting-merge \"pass\"");

    ledger.on("pr", pr("https://github.com/owner/proj/pull/9", "3333333"));
    assert_eq!(phase_verdict(&ledger), "in-review null");

    ledger.on("pr", pr(url, "3333333"));
    assert_eq!(phase_verdict(&ledger), "awaiting-merge \"pass\"");
}

#[test]
fn a_rewrite_with_no_pr_logged_moves_no_phase_while_a_review_puts_a_building_task_in_review() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on(
        "history-rewritten",
        json!({"project": "proj", "branch": "feat/T1-tooling", "old_head": "1111111", "head": "2222222"}),
    );
    assert_eq!(ledger.phase(), "building");
    ledger.on("review", json!({"verdict": "findings", "head": "2222222"}));
    assert_eq!(ledger.phase(), "in-review");
}

#[test]
fn a_small_or_bug_task_builds_from_its_open_and_a_task_of_any_other_path_plans_one_the_table_lacks_included()
 {
    for (path, want) in [
        ("small", "building"),
        ("bug", "building"),
        ("research", "planning"),
        ("retro", "planning"),
        ("architecture", "planning"),
        ("memory-review", "planning"),
        ("queue-audit", "planning"),
        ("notes-look", "planning"),
        ("feature", "planning"),
        ("other", "planning"),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened(path);
        let state = ledger.json();
        assert_eq!(
            (
                ledger.phase(),
                state["path"].clone(),
                state["since"].clone()
            ),
            (want.to_owned(), json!(path), json!("2026-11-01T00:00:00Z")),
            "{path}"
        );
        assert_eq!(
            TABLE.path(path).is_some(),
            path != "other",
            "{path} is a start of the table's"
        );
    }
}

#[test]
fn a_builders_report_of_review_ready_or_merged_puts_the_task_in_review_and_no_other_done_does() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b1", "report": "05"}),
    );
    ledger.on(
        "done",
        json!({"role": "reviewer", "session": "r1", "report": "review-ready https://x"}),
    );
    assert_eq!(ledger.phase(), "building");
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b1", "report": "review-ready https://github.com/owner/proj/pull/5"}),
    );
    assert_eq!(ledger.phase(), "in-review");
}

#[test]
fn a_merged_naming_phases_left_is_a_merged_part_and_one_naming_none_or_an_empty_list_is_merged() {
    for (left, want) in [
        (Some(json!([2])), "merged-part"),
        (Some(json!([])), "merged"),
        (None, "merged"),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened("feature");
        ledger.on("plan-approved", json!({"by": "Daniel"}));
        ledger.on(
            "pr",
            json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
        );
        ledger.on("review", json!({"verdict": "pass", "head": "1111111"}));
        let mut fields = json!({"pr": 5, "merge": "fedcba9", "head": "1111111", "by": "Daniel",
            "url": "https://github.com/owner/proj/pull/5"});
        if let (Some(left), Value::Object(fields)) = (left.clone(), &mut fields) {
            fields.insert("phases_left".to_owned(), left);
        }
        ledger.on("merged", fields);
        assert_eq!(ledger.phase(), want, "{left:?}");
    }
}

#[test]
fn after_a_merge_a_builder_launch_or_a_ticket_done_builds_again_and_a_pr_is_in_review() {
    for (after, want) in [
        ("launch", "building"),
        ("ticket-done", "building"),
        ("pr", "in-review"),
        ("review", "merged-part"),
        ("other-launch", "merged-part"),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened("feature");
        ledger.on("plan-approved", json!({"by": "Daniel"}));
        ledger.on(
            "pr",
            json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
        );
        ledger.on(
            "merged",
            json!({"pr": 5, "merge": "fedcba9", "head": "1111111", "by": "Daniel", "phases_left": [2]}),
        );
        match after {
            "launch" => ledger.builder_launch("b2"),
            "other-launch" => ledger.on(
                "launch",
                json!({"role": "reviewer", "session": "r2", "worktree": "/w/1", "toolkits": []}),
            ),
            "ticket-done" => ledger.on(
                "ticket-done",
                json!({"ticket": "05", "commits": ["bbbbbbb"]}),
            ),
            "pr" => ledger.on(
                "pr",
                json!({"url": "https://github.com/owner/proj/pull/6", "head": "2222222"}),
            ),
            "review" => ledger.on("review", json!({"verdict": "pass", "head": "1111111"})),
            other => unreachable!("no case {other}"),
        }
        assert_eq!(ledger.phase(), want, "{after}");
    }
}

#[test]
fn t278_a1_a_part_merged_then_a_builders_ticket_reads_building() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "conversation",
        json!({"conversation": {"door": "discord", "id": "1"}}),
    );
    ledger.on("plan-approved", json!({"by": "coordinator"}));
    ledger.on(
        "pr",
        json!({"url": "https://github.com/o/r/pull/1", "head": "aaaaaaa1"}),
    );
    ledger.on("review", json!({"verdict": "pass", "head": "aaaaaaa1"}));
    ledger.on(
        "merged",
        json!({"pr": 1, "merge": "fedcba9", "url": "https://github.com/o/r/pull/1", "head": "aaaaaaa1", "by": "Daniel"}),
    );
    assert_eq!(ledger.phase(), "merged");
    ledger.builder_launch("b2");
    ledger.on(
        "ticket-done",
        json!({"ticket": "05", "commits": ["bbbbbbb2"]}),
    );
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b2", "report": "05"}),
    );
    assert_eq!(ledger.phase(), "building");
}

#[test]
fn a_trials_event_is_taken_on_an_open_research_task_in_every_phase_and_moves_no_phase_and_no_park()
{
    let started = json!({"act": "started", "message": {"door": "discord", "id": "1564"}});
    let mut ledger = Ledger::new();
    ledger.opened("research");
    for (kind, fields, want) in [
        ("held", json!({"reason": "OS update"}), "planning"),
        ("plan-approved", json!({"by": "Daniel"}), "building"),
        (
            "pr",
            json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
            "in-review",
        ),
        (
            "review",
            json!({"verdict": "pass", "head": "1111111"}),
            "awaiting-merge",
        ),
    ] {
        ledger.on(kind, fields);
        let before = (
            ledger.json()["since"].clone(),
            ledger.json()["parks"].clone(),
        );
        assert_eq!(ledger.problems("trial", started.clone()), strings(&[]));
        ledger.on("trial", started.clone());
        assert_eq!(ledger.state().phase.name(), want);
        assert_eq!(ledger.park_ids(), strings(&["held-1"]), "{want}");
        assert_eq!(
            (
                ledger.json()["since"].clone(),
                ledger.json()["parks"].clone()
            ),
            before,
            "{want}"
        );
    }
}

#[test]
fn a_held_or_a_blocked_shows_over_the_work_phase_while_it_stands_and_closed_over_every_one() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("held", json!({"reason": "OS update"}));
    ledger.on(
        "merged",
        json!({"pr": 5, "merge": "fedcba9", "head": "a1b2c3d", "by": "1563"}),
    );
    assert_eq!(ledger.phase(), "held");
    ledger.on("blocked", json!({"reason": "a denied push"}));
    assert_eq!(ledger.phase(), "held");
    ledger.builder_launch("b2");
    assert_eq!(
        (ledger.phase(), ledger.park_ids()),
        ("held".to_owned(), strings(&["held-1"]))
    );
    ledger.on("resumed", json!({}));
    assert_eq!(ledger.phase(), "building");
    ledger.on("blocked", json!({"reason": "the second half waits on T31"}));
    assert_eq!(
        (ledger.phase(), ledger.park_ids()),
        ("blocked".to_owned(), strings(&["blocked-2"]))
    );
    ledger.on("closed", json!({"archive": [], "returned": [], "kept": []}));
    assert_eq!(ledger.phase(), "closed");
}

#[test]
fn the_fold_keeps_each_standing_park_with_its_id_the_asks_no_event_settles_and_the_stow_until_a_launch()
 {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "reason": "an interview", "since": "2026-10-31T00:00:00Z"}),
    );
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    ledger.on(
        "asked",
        json!({"id": "merge", "text": "merge https://github.com/owner/proj/pull/5 at 1111111?"}),
    );
    ledger.on("paused", json!({"reason": "stowed, handoff written"}));
    ledger.on(
        "stowed",
        json!({"machine": "m1", "worktrees": [], "roles": ["builder"], "cause": "handoff"}),
    );
    assert_eq!(
        ledger.parks(&["id", "kind", "cause", "typed", "on", "since", "i", "passed"]),
        parse(
            r#"[["waiting-1","waiting","daniel",false,"Daniel","2026-10-31T00:00:00Z",1,false],["paused-1","paused","stow",false,null,"2026-11-01T00:04:00Z",4,false]]"#
        )
    );
    assert_eq!(
        pick(&ledger.json()["asks"], &["id"]),
        parse(r#"[["door-data"],["merge"]]"#)
    );
    assert_eq!(
        ledger.json()["stow"],
        parse(
            r#"{"state":"stowed","cause":"handoff","roles":["builder"],"since":"2026-11-01T00:05:00Z","i":5}"#
        )
    );
    ledger.on(
        "answered",
        json!({"id": "door-data", "text": "the old data"}),
    );
    ledger.on(
        "merge-approved",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "message": {"door": "discord", "id": "1"}}),
    );
    assert_eq!(ledger.json()["asks"], json!([]));
    assert_eq!(ledger.park_ids(), strings(&["paused-1"]));
    ledger.on("resumed", json!({"brief": "brief-merge-base"}));
    assert_eq!(ledger.park_ids(), strings(&["paused-1"]));
    ledger.builder_launch("b2");
    ledger.on("waiting", json!({"on": "T31", "reason": "its PR"}));
    let state = ledger.json();
    assert_eq!(
        json!([ledger.park_ids(), state["stow"], state["counts"]]),
        parse(r#"[["waiting-2"],null,{"waiting":2,"paused":1}]"#)
    );
}

#[test]
fn a_merge_approved_leaves_a_script_ask_naming_its_pr_which_only_an_answered_settles() {
    let mut ledger = Ledger::from("2026-12-05T00:00:00Z");
    ledger.opened("feature");
    ledger.on(
        "asked",
        json!({"id": "startup", "text": "run it before https://github.com/owner/proj/pull/5 merges?",
            "script": "/w/1/fix.sh", "sha256": "a".repeat(64)}),
    );
    ledger.on(
        "asked",
        json!({"id": "merge", "text": "merge https://github.com/owner/proj/pull/5?"}),
    );
    ledger.on(
        "merge-approved",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "message": {"door": "discord", "id": "1"}}),
    );
    assert_eq!(
        pick(&ledger.json()["asks"], &["id", "script"]),
        parse(r#"[["startup","/w/1/fix.sh"]]"#)
    );
    assert_eq!(ledger.park_ids(), strings(&["asked-1"]));
    ledger.on("answered", json!({"id": "startup", "answer": "yes"}));
    assert_eq!(ledger.json()["asks"], json!([]));
    assert_eq!(ledger.park_ids(), strings(&[]));
}

#[test]
fn a_merge_approved_settles_an_ask_naming_its_pr_and_not_one_naming_a_longer_number() {
    let mut ledger = Ledger::from("2026-12-05T00:00:00Z");
    ledger.opened("feature");
    ledger.on(
        "asked",
        json!({"id": "fifty", "text": "merge https://github.com/owner/proj/pull/50?"}),
    );
    ledger.on(
        "asked",
        json!({"id": "both", "text": "merge https://github.com/owner/proj/pull/50 and é https://github.com/owner/proj/pull/5?"}),
    );
    ledger.on(
        "merge-approved",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "message": {"door": "discord", "id": "1"}}),
    );
    assert_eq!(
        pick(&ledger.json()["asks"], &["id"]),
        parse(r#"[["fifty"]]"#)
    );
}

#[test]
fn t278_a4_a_room_refusal_is_a_standing_park_of_cause_room_its_role_read_from_its_reason() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on(
        "launch",
        json!({"role": "planner", "session": "p1", "worktree": "/w/1", "toolkits": []}),
    );
    ledger.on(
        "paused",
        json!({"reason": "no room for session:builder at full (90%)"}),
    );
    assert_eq!(
        ledger.parks(&["id", "cause", "role"]),
        parse(r#"[["paused-1","room","builder"]]"#)
    );
    ledger.on("resumed", json!({}));
    assert_eq!(ledger.json()["parks"], json!([]));
    ledger.on(
        "paused",
        json!({"reason": "no room at full (90%): 17.9 GiB of 17.2"}),
    );
    assert_eq!(
        ledger.parks(&["cause", "role"]),
        parse(r#"[["room",null]]"#)
    );
}

#[test]
fn a_merge_approved_ends_an_old_wait_on_daniel_and_no_other_park() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "reason": "the merge of PR 5"}),
    );
    ledger.on("waiting", json!({"on": "daniel", "reason": "ask merge"}));
    ledger.on("waiting", json!({"reason": "a word on the plan"}));
    ledger.on(
        "waiting",
        json!({"on": "restart", "reason": "machine shutdown; resume from the handoff"}),
    );
    ledger.on(
        "blocked",
        json!({"reason": "Daniel to apply the settings change"}),
    );
    ledger.on("paused", json!({"reason": "machine load"}));
    ledger.on("held", json!({"reason": "on hold by Daniel"}));
    ledger.on(
        "merge-approved",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "message": {"door": "discord", "id": "1"}}),
    );
    assert_eq!(
        ledger.park_ids(),
        strings(&["waiting-4", "blocked-1", "paused-1", "held-1"])
    );
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "cause": "daniel", "reason": "an interview"}),
    );
    ledger.on(
        "merge-approved",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "message": {"door": "discord", "id": "2"}}),
    );
    assert_eq!(
        ledger.parks(&["id", "typed"]),
        parse(
            r#"[["waiting-4",false],["blocked-1",false],["paused-1",false],["held-1",false],["waiting-5",true]]"#
        )
    );
}

#[test]
fn legacy_cause_gives_every_park_line_of_an_old_ledger_a_cause_first_match_winning() {
    let mut counts: Vec<(String, usize)> = Vec::new();
    let mut total = 0;
    for line in repo_file("../../tests/fixtures/ledger-2026-10-23.jsonl").lines() {
        let event = parse(line);
        if !["held", "blocked", "waiting", "paused"]
            .iter()
            .any(|kind| event["event"] == *kind)
        {
            continue;
        }
        total += 1;
        let cause = legacy_cause(&event).name().to_owned();
        match counts.iter_mut().find(|(name, _)| *name == cause) {
            Some(entry) => entry.1 += 1,
            None => counts.push((cause, 1)),
        }
    }
    counts.sort();
    assert_eq!(total, 30);
    assert_eq!(
        counts,
        [
            ("daniel".to_owned(), 8),
            ("denial".to_owned(), 9),
            ("shutdown".to_owned(), 6),
            ("stow".to_owned(), 3),
            ("worker".to_owned(), 4)
        ]
    );
    let lines = [
        json!({"event": "paused", "reason": "Stowed ad6520fc for shutdown"}),
        json!({"event": "paused", "reason": "team-worker: no room for session:reviewer at minor (30%)"}),
        json!({"event": "waiting", "on": "the weekly limit", "reason": "until Monday"}),
        json!({"event": "paused", "reason": "the usage limit, stowed after it"}),
        json!({"event": "waiting", "on": "restart", "reason": "machine shutdown 2026-10-22"}),
        json!({"event": "held", "reason": "OS update"}),
        json!({"event": "held", "reason": "on hold by Daniel"}),
        json!({"event": "waiting", "on": "Daniel", "reason": "ask door-data"}),
        json!({"event": "waiting", "on": "daniel", "reason": "walkthrough section B"}),
        json!({"event": "waiting", "reason": "a word on the plan"}),
        json!({"event": "waiting", "on": "GitHub Support", "reason": "ticket 4412"}),
        json!({"event": "blocked", "on": "T31", "reason": "its PR"}),
        json!({"event": "blocked", "reason": "auto mode denied git rm"}),
        json!({"event": "blocked", "reason": "the fixture server is down"}),
        json!({"event": "paused", "reason": "docker daemons need a restart"}),
        json!({"event": "paused", "reason": "holding gate runs for the sudo fix"}),
        json!({"event": "paused", "cause": "limit", "reason": "stowed"}),
    ];
    let causes: Vec<String> = lines
        .iter()
        .map(|line| serde_json::to_value(park_cause(line)).unwrap_or_default())
        .map(|cause| cause.as_str().unwrap_or_default().to_owned())
        .collect();
    assert_eq!(
        causes.join(" "),
        "stow room limit limit shutdown shutdown daniel-hold ask daniel daniel outside task denial worker machine worker limit"
    );
}

fn first_cause(kind: &str) -> Option<Cause> {
    TABLE.causes_of(kind).first().copied()
}

fn table_state(status: Status, phase: Phase, kind: &str) -> LifecycleState {
    let mut state = LifecycleState::new();
    state.status = if status == Status::ClosedOwnRetro {
        Status::Closed
    } else {
        status
    };
    state.phase = phase;
    state.since = json!("2026-11-01T00:00:00Z");
    state.opened_at = json!("2026-11-01T00:00:00Z");
    if kind == "stowed" || kind == "stow-failed" {
        state.stow = Some(Stow {
            state: StowState::Stowing,
            cause: json!("level"),
            roles: json!([]),
            since: json!("2026-11-01T00:00:00Z"),
            i: 0,
            reason: None,
        });
    }
    state
}

fn table_event(status: Status, kind: &str) -> Value {
    let mut event = json!({"ts": "2026-11-01T00:01:00Z", "task": "T1", "event": kind,
        "retro": if status == Status::ClosedOwnRetro { "T1" } else { "T2" }});
    if let (Some(cause), Value::Object(fields)) = (first_cause(kind), &mut event) {
        fields.insert("cause".to_owned(), json!(cause.name()));
    }
    event
}

fn table_takes(table: &Table, status: Status, phase: Phase, kind: &str) -> bool {
    let statuses = table.statuses(kind);
    let by_status = statuses.contains(&status)
        || (status == Status::ClosedOwnRetro && statuses.contains(&Status::Closed));
    by_status
        && table
            .phases_taken(kind)
            .is_none_or(|phases| phases.contains(&phase))
}

#[test]
fn the_table_test_every_contract_kind_in_every_status_and_phase_is_refused_exactly_where_the_table_does_not_take_it()
 {
    let mut cases = 0;
    let mut taken = 0;
    let mut wrong = Vec::new();
    for spec in CONTRACT.kinds {
        for status in Status::ALL {
            for phase in TABLE.phases {
                cases += 1;
                let takes = table_takes(&TABLE, *status, *phase, spec.name);
                let problems = TABLE.problems(
                    &table_state(*status, *phase, spec.name),
                    &table_event(*status, spec.name),
                );
                if takes {
                    taken += 1;
                }
                if takes != problems.is_empty() {
                    wrong.push(format!(
                        "{} {} {}: taken {takes}, problems {problems:?}",
                        spec.name,
                        status.name(),
                        phase.name()
                    ));
                }
            }
        }
    }
    assert_eq!(wrong, Vec::<String>::new());
    assert!(taken > 0);
    assert!(taken < cases);
    assert_eq!(
        cases,
        CONTRACT.kinds.len() * Status::ALL.len() * TABLE.phases.len()
    );
}

#[test]
fn a_closed_task_takes_no_event_but_a_team_wide_word_and_a_closed_retros_own_retro_change() {
    let mut ledger = Ledger::new();
    ledger.opened("retro");
    ledger.on("closed", json!({"archive": [], "returned": [], "kept": []}));
    assert!(
        ledger
            .problems("retro-change", json!({"retro": "T1", "proposals": "1, 2"}))
            .is_empty()
    );
    assert_eq!(
        ledger.problems("retro-change", json!({"retro": "T5", "proposals": "1"})),
        ["T1 is closed, and a closed task takes no retro-change"]
    );
    assert!(
        ledger
            .problems(
                "merge-standing",
                json!({"project": "proj", "message": {"door": "discord", "id": "1"}, "channel": {"door": "discord", "id": "2"}})
            )
            .is_empty()
    );
    assert!(
        ledger
            .problems(
                "merge-default-withdrawn",
                json!({"scope": "all", "message": {"door": "discord", "id": "1"}, "channel": {"door": "discord", "id": "2"}})
            )
            .is_empty()
    );
    assert!(
        ledger
            .problems(
                "merge-default-restored",
                json!({"scope": "proj", "message": {"door": "discord", "id": "1"}, "channel": {"door": "discord", "id": "2"}})
            )
            .is_empty()
    );
    for (kind, line) in [
        (
            "merge-delegated",
            json!({"message": {"door": "discord", "id": "1"}, "channel": {"door": "discord", "id": "2"}}),
        ),
        (
            "merge-delegation-withdrawn",
            json!({"message": {"door": "discord", "id": "1"}, "channel": {"door": "discord", "id": "2"}}),
        ),
        (
            "merge-breaker-tripped",
            json!({"scope": "proj", "url": "u", "merge": "a", "merged_at": "t", "revert": "b", "reverted_at": "t"}),
        ),
        (
            "merge-word-refused",
            json!({"url": "u", "head": "a", "word": "default", "reasons": []}),
        ),
    ] {
        assert!(ledger.problems(kind, line).is_empty(), "{kind}");
    }
    for kind in ["retro-schedule", "architecture-schedule"] {
        assert!(
            ledger
                .problems(
                    kind,
                    json!({"every_hours": 168, "message": {"door": "discord", "id": "1"}})
                )
                .is_empty(),
            "{kind}"
        );
    }
    assert_eq!(
        ledger.problems("asked", json!({"id": "a1", "text": "which?"})),
        ["T1 is closed, and a closed task takes no asked"]
    );
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("closed", json!({"archive": [], "returned": [], "kept": []}));
    assert_eq!(
        ledger.problems("retro-change", json!({"retro": "T7", "proposals": "3"})),
        ["T1 is closed, and a closed task takes no retro-change"]
    );
}

#[test]
fn a_new_task_takes_a_thread_and_then_its_opened_and_an_opened_task_no_second_opened() {
    let mut ledger = Ledger::new();
    assert!(
        ledger
            .problems(
                "conversation",
                json!({"conversation": {"door": "discord", "id": "1563"}})
            )
            .is_empty()
    );
    ledger.on(
        "conversation",
        json!({"conversation": {"door": "discord", "id": "1563"}}),
    );
    assert!(
        ledger
            .problems("opened", json!({"path": "feature"}))
            .is_empty()
    );
    ledger.opened("feature");
    assert_eq!(
        ledger.problems("opened", json!({"path": "feature"})),
        ["T1 is opened already, at 2026-11-01T00:01:00Z"]
    );
    assert!(
        ledger
            .problems(
                "conversation",
                json!({"conversation": {"door": "discord", "id": "1564"}})
            )
            .is_empty()
    );
}

#[test]
fn an_event_of_a_task_not_opened_is_refused_naming_what_its_status_takes() {
    let none: Vec<Value> = Vec::new();
    assert_eq!(
        problems_after(
            &TABLE,
            &none,
            &json!({"ts": "2026-11-01T00:00:00Z", "task": "T99", "event": "review", "verdict": "pass", "head": "a1b2c3d"})
        ),
        [
            "T99 is not opened (no opened event), and it takes only conversation and opened before its opened, not review"
        ]
    );
    let mut ledger = Ledger::new();
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    assert_eq!(
        ledger.problems("review", json!({"verdict": "pass", "head": "a1b2c3d"})),
        [
            "T1 is not opened (no opened event), and it takes only conversation, opened and closed before its opened, not review"
        ]
    );
    assert!(ledger.problems("closed", json!({})).is_empty());
    assert_eq!(
        ledger.problems("attachment-posted", json!({})),
        [
            "T1 is not opened (no opened event), and it takes only conversation, opened and closed before its opened, not attachment-posted"
        ]
    );
}

static PLANNING_PHASES: &[Phase] = &[
    Phase::Planning,
    Phase::Building,
    Phase::MergedPart,
    Phase::Merged,
];

fn table_with_phased_plan_approved() -> Table {
    let kinds: Vec<KindRow> = TABLE
        .kinds
        .iter()
        .map(|row| {
            if row.kind == "plan-approved" {
                KindRow {
                    phases: Some(PLANNING_PHASES),
                    ..*row
                }
            } else {
                *row
            }
        })
        .collect();
    Table {
        kinds: Vec::leak(kinds),
        ..TABLE
    }
}

#[test]
fn a_kind_the_table_takes_only_in_some_phases_is_refused_in_the_others_naming_them() {
    let phased = table_with_phased_plan_approved();
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "a1b2c3d"}),
    );
    assert!(ledger.problems("plan-approved", json!({})).is_empty());
    assert_eq!(
        ledger.problems_in(&phased, "plan-approved", json!({})),
        [
            "T1 is in-review since 2026-11-01T00:01:00Z, and plan-approved is taken only while it is planning, building, merged-part or merged"
        ]
    );
    ledger.on("review", json!({"verdict": "pass", "head": "a1b2c3d"}));
    assert_eq!(
        ledger.problems_in(&phased, "plan-approved", json!({})),
        [
            "T1 is awaiting-merge since 2026-11-01T00:02:00Z, and plan-approved is taken only while it is planning, building, merged-part or merged"
        ]
    );
    ledger.on(
        "merged",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "a1b2c3d", "phases_left": [2]}),
    );
    assert!(
        ledger
            .problems_in(&phased, "plan-approved", json!({}))
            .is_empty()
    );
    ledger.on("held", json!({"reason": "on hold by Daniel"}));
    assert!(
        ledger
            .problems_in(&phased, "plan-approved", json!({}))
            .is_empty()
    );
}

#[test]
fn a_park_with_no_cause_breaks_the_table_naming_its_kinds_causes_and_a_typed_one_does_not() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    assert_eq!(
        ledger.problems("paused", json!({"reason": "the usage limit"})),
        [
            "a paused needs a cause, one of coordinator-hold, limit, machine, offline, room, shutdown, stow, worker"
        ]
    );
    assert_eq!(
        ledger.problems("held", json!({"reason": "Daniel holds it"})),
        ["a held needs a cause, one of daniel-hold"]
    );
    assert_eq!(
        ledger.problems("waiting", json!({"on": "Daniel", "reason": "an interview"})),
        ["a waiting needs a cause, one of ask, daniel, outside"]
    );
    assert_eq!(
        ledger.problems("blocked", json!({"reason": "a denial"})),
        ["a blocked needs a cause, one of denial, task, worker"]
    );
    assert!(
        ledger
            .problems(
                "paused",
                json!({"reason": "the usage limit", "cause": "limit"})
            )
            .is_empty()
    );
    ledger.on("closed", json!({"archive": [], "returned": [], "kept": []}));
    assert_eq!(
        ledger.problems("paused", json!({"reason": "the usage limit"})),
        ["T1 is closed, and a closed task takes no paused"]
    );
}

#[test]
fn check_lifecycle_replays_raw_lines_in_one_pass_each_tasks_event_against_the_state_before_it() {
    let ledger = concat!(
        r#"{"ts":"2026-11-01T00:00:00Z","task":"T2","event":"conversation","conversation":{"door":"discord","id":"1"}}"#,
        "\n",
        r#"{"ts":"2026-11-01T00:01:00Z","task":"T2","event":"opened","path":"small"}"#,
        "\nnot JSON\n\n",
        r#"{"ts":"2026-11-01T00:02:00Z","task":"T3","event":"asked","id":"a1","text":"which?"}"#,
        "\n",
        r#"{"ts":"2026-11-01T00:03:00Z","event":"asked"}"#,
        "\n",
        r#"{"ts":"2026-11-01T00:04:00Z","task":"T2","event":"closed"}"#,
        "\n",
        r#"{"ts":"2026-11-01T00:05:00Z","task":"T2","event":"answered","id":"a1","by":"Daniel"}"#,
        "\n"
    );
    let report = TABLE.check_lifecycle(ledger, TABLE.lifecycle_from);
    assert_eq!(
        serde_json::to_value(&report).unwrap_or_default(),
        parse(
            r#"{"total":8,"from":"2026-11-15T11:58:29Z","bad":[{"line":5,"task":"T3","event":"asked","ts":"2026-11-01T00:02:00Z","problems":["T3 is not opened (no opened event), and it takes only conversation and opened before its opened, not asked"]},{"line":8,"task":"T2","event":"answered","ts":"2026-11-01T00:05:00Z","problems":["T2 is closed, and a closed task takes no answered"]}]}"#
        )
    );
    let unset = TABLE.check_lifecycle(ledger, None);
    assert_eq!(
        serde_json::to_value(&unset).unwrap_or_default()["from"],
        Value::Null
    );
    assert_eq!(
        serde_json::to_value(TABLE.check_lifecycle("", None)).unwrap_or_default(),
        json!({"total": 0, "from": null, "bad": []})
    );
}

#[test]
fn check_lifecycle_gives_jqs_report_on_a_ledger_of_several_tasks_and_lines_no_task_reads() {
    let ledger = repo_file("tests/fixtures/lifecycle-check.jsonl");
    let want = parse(&repo_file("tests/fixtures/lifecycle-check-report.json"));
    let report = TABLE.check_lifecycle(&ledger, TABLE.lifecycle_from);
    assert_eq!(serde_json::to_value(&report).unwrap_or_default(), want);
}

#[test]
fn the_team_tasks_lines_are_no_tasks_and_the_table_neither_checks_nor_folds_them() {
    let accepted = json!({"ts": "2026-11-01T00:00:00Z", "task": "team", "event": "ledger-accepted", "machine": "m", "epoch": 2, "anchor": {"lines": 3, "head": "a"}, "ledger": {"lines": 4, "head": "b"}});
    let mut state = LifecycleState::default();
    assert_eq!(TABLE.problems(&state, &accepted), Vec::<String>::new());
    TABLE.step(&mut state, &accepted);
    assert_eq!(state, LifecycleState::default());
    assert_eq!(
        problems_after(&TABLE, [&accepted], &accepted),
        Vec::<String>::new()
    );
    let as_task = json!({"ts": "2026-11-01T00:00:00Z", "task": "T9", "event": "ledger-accepted"});
    assert_eq!(
        TABLE.problems(&LifecycleState::default(), &as_task),
        [
            "T9 is not opened (no opened event), and it takes only conversation and opened before its opened, not ledger-accepted"
        ]
    );
    let ledger = concat!(
        r#"{"ts":"2026-11-01T00:00:00Z","task":"team","event":"ledger-accepted","machine":"m","epoch":2,"anchor":{"lines":3,"head":"a"},"ledger":{"lines":4,"head":"b"}}"#,
        "\n",
        r#"{"ts":"2026-11-01T00:01:00Z","task":"team","event":"closed"}"#,
        "\n",
        r#"{"ts":"2026-11-01T00:02:00Z","task":"T2","event":"asked","id":"a1","text":"which?"}"#,
        "\n"
    );
    assert_eq!(
        serde_json::to_value(TABLE.check_lifecycle(ledger, None)).unwrap_or_default(),
        parse(
            r#"{"total":3,"from":null,"bad":[{"line":3,"task":"T2","event":"asked","ts":"2026-11-01T00:02:00Z","problems":["T2 is not opened (no opened event), and it takes only conversation and opened before its opened, not asked"]}]}"#
        )
    );
}

const CASES: &[&str] = &[
    "launch of its role",
    "launch of another role",
    "resumed id= of it",
    "resumed id= of it with message",
    "resumed id= of another park",
    "resumed all=true",
    "resumed brief= alone",
    "its ask answered",
    "another ask answered",
];

fn closing_event(case: &str, kind: &str) -> Value {
    let id = format!("{kind}-1");
    let fields = match case {
        "launch of its role" => json!({"event": "launch", "role": "builder", "session": "b9"}),
        "launch of another role" => json!({"event": "launch", "role": "reviewer", "session": "r9"}),
        "resumed id= of it" => json!({"event": "resumed", "id": id}),
        "resumed id= of it with message" => {
            json!({"event": "resumed", "id": id, "message": {"door": "discord", "id": "1"}})
        }
        "resumed id= of another park" => json!({"event": "resumed", "id": "paused-9"}),
        "resumed all=true" => json!({"event": "resumed", "all": true}),
        "resumed brief= alone" => json!({"event": "resumed", "brief": "brief-merge-base"}),
        "its ask answered" => json!({"event": "answered", "id": "a1"}),
        "another ask answered" => json!({"event": "answered", "id": "a2"}),
        other => unreachable!("no case {other}"),
    };
    merged(json!({"ts": "2026-11-01T00:03:00Z", "task": "T1"}), fields)
}

fn row_ends(row: &CauseRow, case: &str) -> bool {
    match case {
        "launch of its role" => matches!(row.launch, LaunchRule::Any | LaunchRule::Role),
        "launch of another role" => row.launch == LaunchRule::Any,
        "resumed id= of it" => row.resume == ResumeRule::Id,
        "resumed id= of it with message" => {
            matches!(row.resume, ResumeRule::Id | ResumeRule::Daniel)
        }
        "resumed all=true" => row.all,
        "its ask answered" => row.cause == Cause::Ask,
        "resumed id= of another park" | "resumed brief= alone" | "another ask answered" => false,
        other => unreachable!("no case {other}"),
    }
}

fn typed_park(row: &CauseRow) -> Value {
    let kind = row.kinds.first().copied().unwrap_or("paused");
    let mut fields = json!({"ts": "2026-11-01T00:02:00Z", "task": "T1", "event": kind,
        "reason": "r", "cause": row.cause.name()});
    if let Value::Object(map) = &mut fields {
        if kind == "blocked" || kind == "paused" {
            map.insert("role".to_owned(), json!("builder"));
            map.insert("session".to_owned(), json!("b1"));
        }
        if kind == "waiting" {
            map.insert("on".to_owned(), json!("Daniel"));
        }
        if kind == "held" {
            map.insert("message".to_owned(), json!({"door": "discord", "id": "1"}));
        }
        if row.cause == Cause::Ask {
            map.insert("ask".to_owned(), json!("a1"));
        }
    }
    fields
}

#[test]
fn each_typed_park_is_ended_by_exactly_the_events_its_causes_row_names_and_by_nothing_else() {
    let base = [
        json!({"ts": "2026-11-01T00:00:00Z", "task": "T1", "event": "opened", "path": "feature"}),
        json!({"ts": "2026-11-01T00:01:00Z", "task": "T1", "event": "asked", "id": "a1", "text": "Which?"}),
    ];
    let mut wrong = Vec::new();
    for row in TABLE.causes {
        let kind = row.kinds.first().copied().unwrap_or("paused");
        for case in CASES {
            let mut events = base.to_vec();
            events.push(typed_park(row));
            events.push(closing_event(case, kind));
            let ended = TABLE.fold(&events).parks.is_empty();
            if ended != row_ends(row, case) {
                wrong.push(format!(
                    "{}: {case} {} it",
                    row.cause.name(),
                    if ended { "ends" } else { "leaves" }
                ));
            }
        }
    }
    assert_eq!(wrong, Vec::<String>::new());
}

#[test]
fn a_typed_park_of_role_cause_that_names_no_role_is_ended_by_any_launch() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "paused",
        json!({"reason": "waiting for the gate", "cause": "worker"}),
    );
    ledger.on(
        "launch",
        json!({"role": "reviewer", "session": "r1", "worktree": "/w/1", "toolkits": []}),
    );
    assert_eq!(ledger.json()["parks"], json!([]));
}

#[test]
fn t278_a2_a_resumed_id_of_a_workers_block_leaves_daniels_held_standing() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on(
        "held",
        json!({"reason": "Daniel: hold until I say", "cause": "daniel-hold", "message": {"door": "discord", "id": "1"}}),
    );
    ledger.on(
        "blocked",
        json!({"reason": "builder: npm registry down", "cause": "worker"}),
    );
    ledger.on("resumed", json!({"id": "blocked-1"}));
    assert_eq!(
        (ledger.phase(), ledger.park_ids()),
        ("held".to_owned(), strings(&["held-1"]))
    );
    ledger.on("resumed", json!({"all": true}));
    assert_eq!(
        (ledger.phase(), ledger.park_ids()),
        ("held".to_owned(), strings(&["held-1"]))
    );
    ledger.on(
        "resumed",
        json!({"id": "held-1", "message": {"door": "discord", "id": "2"}}),
    );
    assert_eq!(
        (ledger.phase(), ledger.park_ids()),
        ("building".to_owned(), Vec::new())
    );
}

#[test]
fn t278_a3_a_typed_wait_on_an_ask_stands_through_a_launch_until_the_ask_is_answered() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "cause": "ask", "ask": "door-data", "reason": "ask door-data"}),
    );
    ledger.builder_launch("b3");
    assert_eq!(
        ledger.parks(&["id", "reason"]),
        parse(r#"[["waiting-1","ask door-data"]]"#)
    );
    assert_eq!(
        pick(&ledger.json()["asks"], &["id"]),
        parse(r#"[["door-data"]]"#)
    );
    ledger.on(
        "answered",
        json!({"id": "door-data", "answer": "the old data"}),
    );
    let state = ledger.json();
    assert_eq!(
        (state["parks"].clone(), state["asks"].clone()),
        (json!([]), json!([]))
    );
}

#[test]
fn an_asked_parks_by_itself_from_asked_parks_from_until_the_ask_is_answered() {
    assert_eq!(TABLE.asked_parks_from, "2026-11-12T12:00:00Z");
    let mut ledger = Ledger::from("2026-11-12T12:00:00Z");
    ledger.opened("feature");
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    assert_eq!(
        ledger.parks(&["id", "kind", "cause", "ask", "on", "since", "reason"]),
        parse(
            r#"[["asked-1","waiting","ask","door-data","Daniel","2026-11-12T12:01:00Z","ask door-data"]]"#
        )
    );
    assert_eq!(
        ledger.problems("resumed", json!({"id": "asked-1"})),
        [
            "asked-1 is the wait on ask door-data, which ends when the ask is answered (team answer), not with a resumed"
        ]
    );
    ledger.builder_launch("b3");
    assert_eq!(ledger.park_ids(), strings(&["asked-1"]));
    ledger.on(
        "waiting",
        json!({"on": "CI", "cause": "outside", "reason": "the runner"}),
    );
    assert_eq!(ledger.park_ids(), strings(&["asked-1", "waiting-1"]));
    ledger.on(
        "answered",
        json!({"id": "door-data", "answer": "the old data"}),
    );
    assert_eq!(
        (ledger.park_ids(), ledger.json()["asks"].clone()),
        (strings(&["waiting-1"]), json!([]))
    );
    ledger.on("asked", json!({"id": "port", "text": "Which port?"}));
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b4", "worktree": "/w/1", "toolkits": [], "past_ask": ["port"]}),
    );
    assert_eq!(
        ledger.parks(&["id", "passed"]),
        parse(r#"[["asked-2",true]]"#)
    );
    let park = &ledger.json()["parks"][0];
    assert_eq!(keys(park).last().map(String::as_str), Some("tickets"));
    assert_eq!(park["asked"], true);
    assert!(park.get("builds").is_none());
}

#[test]
fn an_old_lines_wait_on_an_ask_its_asked_parks_already_takes_that_waits_place() {
    let mut ledger = Ledger::from("2026-11-12T12:00:00Z");
    ledger.opened("feature");
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "cause": "ask", "ask": "door-data", "reason": "ask door-data"}),
    );
    ledger.on(
        "waiting",
        json!({"on": "CI", "cause": "outside", "reason": "the runner"}),
    );
    assert_eq!(
        ledger.parks(&["id", "ask", "since"]),
        parse(
            r#"[["waiting-1","door-data","2026-11-12T12:02:00Z"],["waiting-2",null,"2026-11-12T12:03:00Z"]]"#
        )
    );
    let park = &ledger.json()["parks"][0];
    assert_eq!(keys(park).last().map(String::as_str), Some("builds"));
    assert!(park.get("asked").is_none());
    ledger.on(
        "answered",
        json!({"id": "door-data", "answer": "the old data"}),
    );
    assert_eq!(ledger.park_ids(), strings(&["waiting-2"]));
}

#[test]
fn old_untyped_parks_read_as_phase_1_did_and_a_resumed_id_or_all_true_ends_them_too() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("held", json!({"reason": "on hold by Daniel"}));
    ledger.on("blocked", json!({"reason": "a denied push"}));
    ledger.on("resumed", json!({}));
    assert_eq!(
        (ledger.phase(), ledger.json()["parks"].clone()),
        ("planning".to_owned(), json!([]))
    );
    ledger.on("held", json!({"reason": "on hold by Daniel"}));
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "reason": "ask door-data"}),
    );
    ledger.on("waiting", json!({"on": "CI", "reason": "the runner"}));
    ledger.on("resumed", json!({"id": "waiting-1"}));
    assert_eq!(ledger.park_ids(), strings(&["held-2", "waiting-2"]));
    ledger.on("resumed", json!({"all": true}));
    assert_eq!(ledger.park_ids(), strings(&["held-2"]));
    ledger.on("resumed", json!({"id": "held-2"}));
    assert_eq!(ledger.json()["parks"], json!([]));
}

#[test]
fn a_second_held_while_daniels_hold_stands_and_a_resumed_id_the_fold_would_not_end_break_the_table()
{
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "cause": "ask", "ask": "door-data", "reason": "ask door-data"}),
    );
    assert_eq!(
        ledger.problems("resumed", json!({"id": "held-1"})),
        ["T1 has no standing park held-1; its standing parks: waiting-1"]
    );
    assert_eq!(
        ledger.problems("resumed", json!({"id": "waiting-1"})),
        [
            "waiting-1 is the wait on ask door-data, which ends when the ask is answered (team answer), not with a resumed"
        ]
    );
    ledger.on(
        "held",
        json!({"reason": "Daniel: hold", "cause": "daniel-hold", "message": {"door": "discord", "id": "1"}}),
    );
    assert_eq!(
        ledger.problems(
            "held",
            json!({"reason": "again", "cause": "daniel-hold", "message": {"door": "discord", "id": "2"}})
        ),
        ["T1 is on Daniel's hold already: held-1 since 2026-11-01T00:03:00Z"]
    );
    assert_eq!(
        ledger.problems("resumed", json!({"id": "held-1"})),
        ["held-1 is Daniel's hold, which only a resumed with message, Daniel's word, lifts"]
    );
    assert!(
        ledger
            .problems(
                "resumed",
                json!({"id": "held-1", "message": {"door": "discord", "id": "3"}})
            )
            .is_empty()
    );
    assert!(ledger.problems("resumed", json!({"all": true})).is_empty());
    ledger.on(
        "answered",
        json!({"id": "door-data", "answer": "the old data"}),
    );
    ledger.on(
        "resumed",
        json!({"id": "held-1", "message": {"door": "discord", "id": "3"}}),
    );
    assert_eq!(
        ledger.problems("resumed", json!({"id": "held-1"})),
        ["T1 has no standing park held-1; its standing parks: none"]
    );
}

#[test]
fn the_paths_table_has_a_row_per_path_with_its_four_columns_in_the_listing_order() {
    let rows: Vec<String> = TABLE
        .paths
        .iter()
        .map(|row| {
            format!(
                "{} {} {} {} {}",
                row.path,
                row.start.name(),
                row.plan.name(),
                row.deliverable.name(),
                row.proposal
            )
        })
        .collect();
    assert_eq!(
        rows,
        [
            "feature planning any pr true",
            "bug building none pr true",
            "small building none pr true",
            "research planning none report true",
            "retro planning none report false",
            "architecture planning none report false",
            "memory-review planning none report false",
            "queue-audit planning none report false",
            "notes-look planning none report false",
            "topic planning none answer false",
            "optimize planning daniel pr-with-proof false",
        ]
    );
    let generated = TABLE.to_json();
    assert_eq!(generated["paths"]["bug"]["start"], "building");
    assert_eq!(generated["paths"]["research"]["deliverable"], "report");
    assert!(generated.get("start").is_none());
    let order: Vec<&str> = generated["paths"]
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    assert_eq!(order, TABLE.path_names());
}

#[test]
fn a_path_waits_for_a_plan_when_its_plan_column_is_any_or_daniel() {
    use team_model::lifecycle::{Deliverable, PathRow, PlanRule};
    for (plan, waits) in [
        (PlanRule::None, false),
        (PlanRule::Any, true),
        (PlanRule::Daniel, true),
    ] {
        let row = PathRow {
            path: "x",
            start: Phase::Planning,
            plan,
            deliverable: Deliverable::Pr,
            proposal: false,
        };
        assert_eq!(row.waits_for_a_plan(), waits, "{}", plan.name());
    }
    for row in TABLE.paths {
        assert_eq!(
            row.waits_for_a_plan(),
            row.path == "feature" || row.path == "optimize",
            "{}",
            row.path
        );
    }
}

#[test]
fn a_task_of_a_path_with_no_plan_approval_takes_a_builder_whatever_its_phase() {
    for path in [
        "bug",
        "small",
        "research",
        "retro",
        "architecture",
        "memory-review",
        "queue-audit",
        "notes-look",
        "topic",
    ] {
        let mut ledger = Ledger::new();
        ledger.opened(path);
        assert!(ledger.refusal("builder", &[]).is_empty(), "{path}");
        assert!(ledger.refusal("reviewer", &[]).is_empty(), "{path}");
    }
    let mut ledger = Ledger::new();
    ledger.opened("research");
    assert_eq!(ledger.phase(), "planning");
    assert!(ledger.refusal("builder", &[]).is_empty());
}

#[test]
fn launch_refusal_refuses_a_closed_or_unopened_task_daniels_hold_an_open_ask_and_a_feature_tasks_build_before_its_plan()
 {
    let mut ledger = Ledger::new();
    ledger.on(
        "conversation",
        json!({"conversation": {"door": "discord", "id": "1"}}),
    );
    let not_open = ["T1 is not open: the ledger has no opened event for it"];
    assert_eq!(ledger.refusal("builder", &[]), not_open);
    assert_eq!(ledger.refusal("ops", &[]), not_open);
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    assert_eq!(
        ledger.refusal("builder", &[]),
        [
            "T1 is a feature task with no approved plan (no plan-approved), so it takes no builder yet"
        ]
    );
    assert_eq!(
        ledger.refusal("reviewer", &[]),
        [
            "T1 is a feature task with no approved plan (no plan-approved), so it takes no reviewer yet"
        ]
    );
    for role in ["planner", "ops", ""] {
        assert!(ledger.refusal(role, &[]).is_empty(), "{role}");
    }
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    assert!(ledger.refusal("builder", &[]).is_empty());
    ledger.on(
        "held",
        json!({"reason": "Daniel: not before the release", "cause": "daniel-hold", "message": {"door": "discord", "id": "1"}}),
    );
    assert_eq!(
        ledger.refusal("builder", &[]),
        [
            "T1 is on Daniel's hold since 2026-11-01T00:02:00Z (held-1): Daniel: not before the release; only Daniel's word lifts it: team-log T1 resumed id=held-1 message=<their message id>"
        ]
    );
    assert_eq!(ledger.refusal("", &[]), ledger.refusal("reviewer", &[]));
    assert!(ledger.refusal("ops", &[]).is_empty());
    ledger.on(
        "resumed",
        json!({"id": "held-1", "message": {"door": "discord", "id": "2"}}),
    );
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    assert_eq!(
        ledger.refusal("builder", &[]),
        [
            "T1 has an unanswered ask, door-data, since 2026-11-01T00:04:00Z; launch past it with --past-ask door-data"
        ]
    );
    assert_eq!(
        ledger.state().launch_refusal("T1", "", &[], false, None),
        ["T1 has an unanswered ask, door-data, since 2026-11-01T00:04:00Z"]
    );
    assert!(ledger.refusal("builder", &["door-data"]).is_empty());
    assert_eq!(
        ledger.refusal("builder", &["door-data", "nope"]),
        ["--past-ask nope names no unanswered ask of T1"]
    );
    assert!(ledger.refusal("ops", &[]).is_empty());
    ledger.on("closed", json!({"archive": [], "returned": [], "kept": []}));
    assert_eq!(ledger.refusal("builder", &[]), ["T1 is closed"]);
}

#[test]
fn a_withdrawn_plan_approval_refuses_a_builder_and_a_reviewer_on_every_path_and_in_every_phase() {
    let withdrawn = |at: &str, role: &str| {
        vec![format!(
            "T1's plan approval was withdrawn at 2026-11-01T00:0{at}Z in Discord message 9, so it takes no {role} until Daniel approves the plan again (plan-approved by=Daniel)"
        )]
    };
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
    );
    ledger.on("review", json!({"verdict": "pass", "head": "1111111"}));
    ledger.on(
        "merged",
        json!({"pr": 5, "merge": "fedcba9", "head": "1111111", "by": "Daniel",
            "url": "https://github.com/owner/proj/pull/5", "phases_left": [2]}),
    );
    ledger.on(
        "plan-approval-withdrawn",
        json!({"message": {"door": "discord", "id": "9"}}),
    );
    assert_eq!(ledger.phase(), "merged-part");
    assert_eq!(ledger.state().approval, Some(Approval::Withdrawn));
    assert_eq!(ledger.refusal("builder", &[]), withdrawn("5:00", "builder"));
    assert_eq!(
        ledger.refusal("reviewer", &[]),
        withdrawn("5:00", "reviewer")
    );
    for role in ["planner", "ops", ""] {
        assert!(ledger.refusal(role, &[]).is_empty(), "{role}");
    }
    ledger.on("plan-approved", json!({"by": "Daniel", "plan": {}}));
    assert!(ledger.refusal("builder", &[]).is_empty());
    assert!(ledger.refusal("reviewer", &[]).is_empty());
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on("ticket-done", json!({"ticket": "01"}));
    ledger.on(
        "plan-approval-withdrawn",
        json!({"message": {"door": "discord", "id": "9"}}),
    );
    assert_eq!(ledger.phase(), "planning");
    assert_eq!(ledger.refusal("builder", &[]), withdrawn("4:00", "builder"));
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("plan-approved", json!({"by": "coordinator"}));
    ledger.on("ticket-done", json!({"ticket": "01"}));
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b1", "report": "05"}),
    );
    ledger.on(
        "plan-approval-withdrawn",
        json!({"message": {"door": "discord", "id": "9"}}),
    );
    assert_eq!(ledger.refusal("builder", &[]), withdrawn("4:00", "builder"));
    assert_eq!(
        ledger.refusal("reviewer", &[]),
        withdrawn("4:00", "reviewer")
    );
}

#[test]
fn a_research_or_small_tasks_builder_and_reviewer_go_from_its_open() {
    for path in ["research", "small"] {
        let mut ledger = Ledger::new();
        ledger.opened(path);
        let state = ledger.state();
        assert!(
            state
                .launch_refusal("T1", "builder", &[], false, None)
                .is_empty()
        );
        assert!(
            state
                .launch_refusal("T1", "reviewer", &[], false, None)
                .is_empty()
        );
    }
}

#[test]
fn the_tables_launch_rule_is_launch_refusals_by_the_launchs_role_and_past_ask() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    let launch = json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": []});
    assert_eq!(
        ledger.problems("launch", launch.clone()),
        [
            "T1 is a feature task with no approved plan (no plan-approved), so it takes no builder yet"
        ]
    );
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on(
        "asked",
        json!({"id": "door-data", "text": "Which door data?"}),
    );
    assert_eq!(
        ledger.problems("launch", launch.clone()),
        ["T1 has an unanswered ask, door-data, since 2026-11-01T00:02:00Z"]
    );
    assert!(
        ledger
            .problems("launch", merged(launch, json!({"past_ask": ["door-data"]})))
            .is_empty()
    );
    assert!(
        ledger
            .problems(
                "launch",
                json!({"role": "ops", "session": "o1", "worktree": "/w/1", "toolkits": []})
            )
            .is_empty()
    );
}

#[test]
fn t278_b5_a_launch_past_an_open_ask_marks_it_and_its_wait_passed_and_later_launches_go() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on("asked", json!({"id": "q1", "text": "which import?"}));
    ledger.on(
        "waiting",
        json!({"on": "Daniel", "cause": "ask", "ask": "q1", "reason": "ask q1"}),
    );
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b2", "worktree": "/w/1", "toolkits": [],
            "brief": "brief-build-13", "past_ask": ["q1"]}),
    );
    assert_eq!(
        ledger.parks(&["id", "passed"]),
        parse(r#"[["waiting-1",true]]"#)
    );
    assert_eq!(
        pick(&ledger.json()["asks"], &["id", "passed"]),
        parse(r#"[["q1",true]]"#)
    );
    assert!(ledger.refusal("reviewer", &[]).is_empty());
    ledger.on("answered", json!({"id": "q1", "answer": "the new one"}));
    let state = ledger.json();
    assert_eq!(
        (state["asks"].clone(), state["parks"].clone()),
        (json!([]), json!([]))
    );
}

#[test]
fn an_ask_that_names_tickets_refuses_only_a_launch_of_one_of_them() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on(
        "asked",
        json!({"id": "prune", "text": "Prune phase 2?", "tickets": ["03"]}),
    );
    let state = ledger.state();
    let refused = ["T1 has an unanswered ask, prune, since 2026-11-01T00:02:00Z"];
    assert_eq!(
        state.launch_refusal("T1", "builder", &[], false, Some("03")),
        refused
    );
    assert!(
        state
            .launch_refusal("T1", "builder", &[], false, Some("05"))
            .is_empty()
    );
    assert!(
        state
            .launch_refusal("T1", "builder", &[], false, None)
            .is_empty()
    );
    assert_eq!(
        ledger.problems(
            "launch",
            json!({"role": "builder", "session": "b3", "brief": "brief-resume-build-03"})
        ),
        refused
    );
}

#[test]
fn a_stowing_stands_until_its_stowed_or_stow_failed_which_reads_as_stowed_with_the_stowings_roles()
{
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on(
        "stowing",
        json!({"machine": "m1", "cause": "level", "roles": ["builder"]}),
    );
    assert_eq!(
        ledger.json()["stow"],
        parse(
            r#"{"state":"stowing","cause":"level","roles":["builder"],"since":"2026-11-01T00:03:00Z","i":3}"#
        )
    );
    ledger.on(
        "stowed",
        json!({"machine": "m1", "worktrees": [], "roles": ["builder"], "cause": "level"}),
    );
    assert_eq!(ledger.json()["stow"]["state"], "stowed");
    assert_eq!(
        pick(&ledger.json()["running"], &["session", "stowed"]),
        parse(r#"[["b1",true]]"#)
    );
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on(
        "stowing",
        json!({"machine": "m1", "cause": "handoff", "roles": ["builder"]}),
    );
    ledger.on(
        "stow-failed",
        json!({"machine": "m1", "reason": "the run stopped: checkpoint: failed"}),
    );
    assert_eq!(
        ledger.json()["stow"],
        parse(
            r#"{"state":"failed","cause":"handoff","roles":["builder"],"since":"2026-11-01T00:04:00Z","i":4,"reason":"the run stopped: checkpoint: failed"}"#
        )
    );
    ledger.builder_launch("b2");
    assert_eq!(ledger.json()["stow"], Value::Null);
}

#[test]
fn a_stowing_while_one_stands_and_a_stowed_or_stow_failed_with_none_standing_break_the_table() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    let stowed = json!({"machine": "m1", "worktrees": [], "roles": []});
    let failed = json!({"machine": "m1", "reason": "x"});
    let stowing = json!({"machine": "m1", "cause": "level", "roles": []});
    assert_eq!(
        ledger.problems("stowed", stowed.clone()),
        ["stowed with no stowing of T1 standing"]
    );
    assert_eq!(
        ledger.problems("stow-failed", failed.clone()),
        ["stow-failed with no stowing of T1 standing"]
    );
    assert!(ledger.problems("stowing", stowing.clone()).is_empty());
    ledger.on("stowing", stowing.clone());
    assert_eq!(
        ledger.problems("stowing", stowing),
        ["T1 is stowing already, since 2026-11-01T00:01:00Z"]
    );
    assert!(ledger.problems("stowed", stowed).is_empty());
    assert!(ledger.problems("stow-failed", failed.clone()).is_empty());
    ledger.on("stow-failed", failed.clone());
    assert_eq!(
        ledger.problems("stow-failed", failed),
        ["stow-failed with no stowing of T1 standing"]
    );
}

#[test]
fn t287_a_ticket_builders_park_ends_only_at_a_launch_of_its_ticket() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel", "parallel": "2"}));
    let ticket_launch = |ledger: &mut Ledger, session: &str, ticket: &str, brief: &str| {
        ledger.on(
            "launch",
            json!({"role": "builder", "session": session, "worktree": format!("/w/{}", &ticket[1..]),
                "toolkits": [], "brief": brief, "ticket": ticket}),
        );
    };
    let worktree = |ledger: &mut Ledger, kind: &str, ticket: &str| {
        ledger.on(
            kind,
            json!({"project": "proj", "branch": format!("feat/T1-tooling--{ticket}"),
                "worktree": format!("/w/{}", &ticket[1..]), "ticket": ticket}),
        );
    };
    worktree(&mut ledger, "worktree-added", "02");
    ticket_launch(&mut ledger, "b2", "02", "brief-build-02");
    worktree(&mut ledger, "worktree-added", "03");
    ticket_launch(&mut ledger, "b3", "03", "brief-build-03");
    ledger.on(
        "paused",
        json!({"reason": "waiting on the gate", "cause": "worker", "role": "builder", "session": "b3"}),
    );
    assert_eq!(
        ledger.parks(&["id", "ticket"]),
        parse(r#"[["paused-1","03"]]"#)
    );
    ticket_launch(&mut ledger, "b2b", "02", "brief-resume-build-02");
    assert_eq!(ledger.park_ids(), strings(&["paused-1"]));
    ledger.on(
        "ticket-done",
        json!({"ticket": "02", "commits": ["abc1234"], "head": "abc1234"}),
    );
    ticket_launch(&mut ledger, "b3b", "03", "brief-resume-build-03");
    assert_eq!(ledger.json()["parks"], json!([]));
    worktree(&mut ledger, "worktree-added", "04");
    ledger.on(
        "paused",
        json!({"reason": "no room for session:builder at minor (30%)", "cause": "room",
            "role": "builder", "brief": "brief-build-04"}),
    );
    assert_eq!(
        ledger.parks(&["id", "ticket", "builds"]),
        parse(r#"[["paused-2","04","04"]]"#)
    );
    ticket_launch(&mut ledger, "b3c", "03", "brief-resume-build-03");
    assert_eq!(ledger.park_ids(), strings(&["paused-2"]));
    ticket_launch(&mut ledger, "b4", "04", "brief-build-04");
    assert_eq!(ledger.json()["parks"], json!([]));
    ledger.on(
        "worktree-returned",
        json!({"project": "proj", "worktree": "/w/4", "ticket": "04"}),
    );
    ledger.on(
        "paused",
        json!({"reason": "no room for session:builder", "cause": "room", "role": "builder", "brief": "brief-build-04"}),
    );
    ledger.on(
        "blocked",
        json!({"reason": "the push was refused", "cause": "worker", "role": "builder", "session": "t1"}),
    );
    assert_eq!(
        ledger.parks(&["id", "ticket"]),
        parse(r#"[["paused-3",null],["blocked-1",null]]"#)
    );
    ticket_launch(&mut ledger, "b3d", "03", "brief-resume-build-03");
    assert_eq!(ledger.json()["parks"], json!([]));
    assert_eq!(ledger.json()["ticket_worktrees"], json!(["02", "03"]));
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on(
        "paused",
        json!({"reason": "no room for session:builder", "cause": "room", "role": "builder", "brief": "brief-build-05"}),
    );
    assert_eq!(ledger.parks(&["ticket"]), parse("[[null]]"));
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b6", "worktree": "/w/1", "toolkits": [], "brief": "brief-build-06"}),
    );
    assert_eq!(ledger.json()["parks"], json!([]));
}

#[test]
fn a_launch_refused_for_the_week_ends_only_at_a_launch_of_its_role_or_ticket() {
    let week = "the week is at 96%, at its 95% reserve; it resets Thu 09:00";
    let refusal = |role: &str| json!({"reason": format!("no room for session:{role}: {week}"), "cause": "limit", "role": role});
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on("paused", refusal("builder"));
    ledger.on("paused", refusal("reviewer"));
    ledger.on(
        "paused",
        json!({"reason": "the week's usage ran out", "cause": "limit"}),
    );
    ledger.builder_launch("b1");
    assert_eq!(
        ledger.parks(&["id", "cause", "role"]),
        parse(r#"[["paused-2","limit","reviewer"]]"#)
    );
    ledger.on(
        "paused",
        json!({"reason": "the week's usage ran out", "cause": "limit"}),
    );
    ledger.on(
        "launch",
        json!({"role": "planner", "session": "p1", "worktree": "/w/1", "toolkits": []}),
    );
    assert_eq!(
        ledger.parks(&["id", "cause", "role"]),
        parse(r#"[["paused-2","limit","reviewer"]]"#)
    );

    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel", "parallel": "2"}));
    for ticket in ["02", "03"] {
        ledger.on(
            "worktree-added",
            json!({"project": "proj", "branch": format!("feat/T1-tooling--{ticket}"),
                "worktree": format!("/w/{}", &ticket[1..]), "ticket": ticket}),
        );
    }
    let mut refused = refusal("builder");
    refused["brief"] = json!("brief-build-02");
    ledger.on("paused", refused);
    assert_eq!(
        ledger.parks(&["id", "ticket", "builds"]),
        parse(r#"[["paused-1","02","02"]]"#)
    );
    for (session, ticket) in [("b3", "03"), ("b2", "02")] {
        assert_eq!(ledger.park_ids(), strings(&["paused-1"]));
        ledger.on(
            "launch",
            json!({"role": "builder", "session": session, "worktree": format!("/w/{}", &ticket[1..]),
                "toolkits": [], "brief": format!("brief-build-{ticket}"), "ticket": ticket}),
        );
    }
    assert_eq!(ledger.json()["parks"], json!([]));
}

#[test]
fn the_running_launches_are_the_latest_of_each_role_and_ticket_that_no_later_event_ends() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on(
        "launch",
        json!({"role": "reviewer", "session": "r1", "worktree": "/w/1", "toolkits": []}),
    );
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "t2", "ticket": "02", "worktree": "/w/2", "toolkits": []}),
    );
    ledger.on(
        "launch",
        json!({"role": "ops", "session": "o1", "worktree": "/w/1", "toolkits": []}),
    );
    assert_eq!(
        pick(
            &ledger.json()["running"],
            &["role", "ticket", "session", "builds", "stowed"]
        ),
        parse(
            r#"[["builder",null,"b1",null,false],["reviewer",null,"r1",null,false],["builder","02","t2","02",false]]"#
        )
    );
    assert_eq!(ledger.json()["tickets"], json!({"t2": "02"}));
    ledger.on("review", json!({"verdict": "pass", "head": "1111111"}));
    assert_eq!(
        pick(&ledger.json()["running"], &["session"]),
        parse(r#"[["b1"],["t2"]]"#)
    );
    ledger.on("ticket-done", json!({"ticket": "03", "commits": []}));
    assert_eq!(
        pick(&ledger.json()["running"], &["session"]),
        parse(r#"[["t2"]]"#)
    );
    ledger.on(
        "done",
        json!({"role": "builder", "session": "t2", "report": "02"}),
    );
    assert_eq!(ledger.json()["running"], json!([]));
}

#[test]
fn a_round_handed_to_the_builder_whose_launch_ended_runs_it_again_until_an_event_ends_it() {
    let running = |ledger: &Ledger| pick(&ledger.json()["running"], &["session", "builds"]);
    let sent_back = || json!({"verdict": "findings", "head": "1111111", "sent_back": [1]});
    let pr = || json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"});
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([]));
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b1", "brief": "brief-build-01"}),
    );
    ledger.on("pr", pr());
    assert_eq!(running(&ledger), json!([]));
    for nothing in [
        json!({"verdict": "findings", "head": "1111111"}),
        json!({"verdict": "pass", "head": "1111111", "sent_back": []}),
    ] {
        ledger.on("review", nothing);
        assert_eq!(running(&ledger), json!([]));
    }
    ledger.on("resumed", json!({"all": true}));
    assert_eq!(running(&ledger), json!([]));
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([["b1", "01"]]));
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([["b1", "01"]]));
    ledger.on("pr", pr());
    assert_eq!(running(&ledger), json!([]));
    ledger.on("resumed", json!({"brief": "brief-merge-base-1"}));
    assert_eq!(running(&ledger), json!([["b1", "01"]]));
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b1", "report": "merged dev 2222222"}),
    );
    assert_eq!(running(&ledger), json!([]));
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "t2", "ticket": "02"}),
    );
    ledger.on("ticket-done", json!({"ticket": "02", "commits": []}));
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([["b1", "01"]]));
    ledger.on("launch", json!({"role": "builder", "session": "b2"}));
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([["b2", null]]));
}

#[test]
fn a_pr_logged_on_a_passs_behalf_moves_the_prs_head_and_ends_no_builders_launch() {
    let url = "https://github.com/owner/proj/pull/5";
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    ledger.on(
        "pr",
        json!({"url": url, "head": "2222222", "on_pass": true}),
    );
    assert_eq!(
        pick(&ledger.json()["running"], &["session"]),
        json!([["b1"]])
    );
    assert_eq!(ledger.json()["prs"][0]["head"], "2222222");
}

#[test]
fn a_stow_marks_a_builder_in_a_round_and_one_that_ended_before_it_takes_a_later_round() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    let sent_back = || json!({"verdict": "findings", "head": "1111111", "sent_back": [1]});
    let pr = || json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"});
    let stowed = || json!({"machine": "m", "worktrees": [], "roles": []});
    let running = |ledger: &Ledger| pick(&ledger.json()["running"], &["session", "stowed"]);
    ledger.on("pr", pr());
    ledger.on("review", sent_back());
    ledger.on("stowed", stowed());
    assert_eq!(running(&ledger), json!([["b1", true]]));
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([["b1", true]]));
    ledger.on("pr", pr());
    assert_eq!(running(&ledger), json!([]));
    ledger.on("stowed", stowed());
    ledger.on("review", sent_back());
    assert_eq!(running(&ledger), json!([["b1", false]]));
}

fn stow_answer(role: &str, session: &str) -> Value {
    json!({"cause": "stow", "role": role, "session": session, "reason": "stow: half done"})
}

fn running_workers(ledger: &Ledger) -> Value {
    pick(
        &ledger.json()["running"],
        &["role", "session", "builds", "stowed", "round"],
    )
}

#[test]
fn an_answer_to_a_stow_runs_the_worker_whose_launch_ended_again_once() {
    let pr = || json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"});
    for (role, end, fields) in [
        (
            "planner",
            "done",
            json!({"role": "planner", "session": "w1", "report": "planned"}),
        ),
        (
            "reviewer",
            "done",
            json!({"role": "reviewer", "session": "w1", "report": "read"}),
        ),
        (
            "reviewer",
            "review",
            json!({"verdict": "pass", "head": "1111111"}),
        ),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened("small");
        ledger.on("launch", json!({"role": role, "session": "w1"}));
        ledger.on(end, fields);
        assert_eq!(running_workers(&ledger), json!([]));
        for _ in 0..2 {
            ledger.on("paused", stow_answer(role, "w1"));
            assert_eq!(
                running_workers(&ledger),
                json!([[role, "w1", null, false, false]])
            );
        }
        ledger.on(
            "done",
            json!({"role": role, "session": "w1", "report": "finished"}),
        );
        assert_eq!(running_workers(&ledger), json!([]));
    }

    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b1", "brief": "brief-build-01"}),
    );
    ledger.on("pr", pr());
    for _ in 0..2 {
        ledger.on("paused", stow_answer("builder", "b1"));
        assert_eq!(
            running_workers(&ledger),
            json!([["builder", "b1", "01", false, true]])
        );
    }
}

#[test]
fn an_answer_to_a_stow_brings_back_only_its_own_tickets_builder() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    for (session, ticket) in [("t3", "03"), ("t4", "04")] {
        ledger.on(
            "launch",
            json!({"role": "builder", "session": session, "ticket": ticket}),
        );
        ledger.on("ticket-done", json!({"ticket": ticket, "commits": []}));
    }
    assert_eq!(running_workers(&ledger), json!([]));
    ledger.on("paused", stow_answer("builder", "t3"));
    let kept = json!([["builder", "t3", "03", false, false]]);
    assert_eq!(running_workers(&ledger), kept);
    ledger.on("ticket-done", json!({"ticket": "04", "commits": []}));
    assert_eq!(running_workers(&ledger), kept);
    ledger.on("ticket-done", json!({"ticket": "03", "commits": []}));
    assert_eq!(running_workers(&ledger), json!([]));
}

#[test]
fn an_answer_to_a_stow_that_names_no_ended_worker_adds_none() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    let no_role = json!({"cause": "stow", "session": "b1", "reason": "stow: half done"});
    for nothing in [
        stow_answer("builder", "b1"),
        stow_answer("ops", "o1"),
        no_role.clone(),
    ] {
        ledger.on("paused", nothing);
        assert_eq!(running_workers(&ledger), json!([]));
    }
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    let launched = json!([["builder", "b1", null, false, false]]);
    ledger.on("paused", stow_answer("builder", "b1"));
    assert_eq!(running_workers(&ledger), launched);
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b1", "report": "built"}),
    );
    for nothing in [
        no_role,
        json!({"cause": "limit", "role": "builder", "session": "b1", "reason": "usage limit"}),
    ] {
        ledger.on("paused", nothing);
        assert_eq!(running_workers(&ledger), json!([]));
    }
}

#[test]
fn an_event_that_ends_a_round_ends_a_builder_that_answered_its_stow() {
    let pr = || json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"});
    let answered = || {
        let mut ledger = Ledger::new();
        ledger.opened("small");
        ledger.on("launch", json!({"role": "builder", "session": "b1"}));
        ledger.on("pr", pr());
        ledger.on("paused", stow_answer("builder", "b1"));
        assert_eq!(
            running_workers(&ledger),
            json!([["builder", "b1", null, false, true]])
        );
        ledger
    };
    for (end, fields) in [
        ("pr", pr()),
        (
            "done",
            json!({"role": "builder", "session": "b1", "report": "built"}),
        ),
        ("ticket-done", json!({"ticket": "01", "commits": []})),
        (
            "merged",
            json!({"url": "https://github.com/owner/proj/pull/5"}),
        ),
    ] {
        let mut ledger = answered();
        ledger.on(end, fields);
        assert_eq!(running_workers(&ledger), json!([]), "{end}");
    }
    let mut ledger = answered();
    ledger.on("launch", json!({"role": "planner", "session": "p1"}));
    assert_eq!(
        running_workers(&ledger),
        json!([["planner", "p1", null, false, false]])
    );
    let mut ledger = answered();
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "on_pass": true}),
    );
    assert_eq!(
        running_workers(&ledger),
        json!([["builder", "b1", null, false, true]])
    );
}

#[test]
fn a_stow_under_way_holds_an_answers_role_while_a_worker_of_it_runs() {
    let stow = || json!({"machine": "m", "cause": "handoff", "roles": []});
    let roles = |ledger: &Ledger| ledger.json()["stow"]["roles"].clone();
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    ledger.on(
        "done",
        json!({"role": "builder", "session": "b1", "report": "built"}),
    );
    ledger.on("stowing", stow());
    ledger.on("paused", stow_answer("reviewer", "r1"));
    assert_eq!(roles(&ledger), json!(["reviewer"]));
    for _ in 0..2 {
        ledger.on("paused", stow_answer("builder", "b1"));
        assert_eq!(roles(&ledger), json!(["reviewer", "builder"]));
    }
    ledger.on("stow-failed", json!({"machine": "m", "reason": "no push"}));
    assert_eq!(roles(&ledger), json!(["reviewer", "builder"]));

    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on(
        "stowing",
        json!({"machine": "m", "cause": "handoff", "roles": ["planner", "builder"]}),
    );
    ledger.on("paused", stow_answer("builder", "b1"));
    assert_eq!(roles(&ledger), json!(["planner"]));

    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("launch", json!({"role": "planner", "session": "p1"}));
    ledger.on(
        "stowed",
        json!({"machine": "m", "worktrees": [], "roles": []}),
    );
    ledger.on("paused", nothing_left("reviewer", "r1"));
    assert_eq!(roles(&ledger), json!([]));
    for _ in 0..2 {
        ledger.on("paused", stow_answer("planner", "p1"));
        assert_eq!(roles(&ledger), json!(["planner"]));
    }
    ledger.on("paused", nothing_left("planner", "p1"));
    assert_eq!(roles(&ledger), json!(["planner"]));
}

#[test]
fn an_answer_with_work_left_after_a_stowed_has_its_task_wait_to_resume_until_a_launch() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
    );
    ledger.on(
        "stowed",
        json!({"machine": "m", "worktrees": [], "roles": []}),
    );
    ledger.on("paused", stow_answer("builder", "b1"));
    assert_eq!(ledger.json()["stow"]["state"], json!("stowed"));
    assert_eq!(ledger.json()["stow"]["roles"], json!(["builder"]));
    ledger.on("launch", json!({"role": "builder", "session": "b2"}));
    assert_eq!(ledger.json()["stow"], Value::Null);
}

fn nothing_left(role: &str, session: &str) -> Value {
    json!({"cause": "stow", "role": role, "session": session, "reason": "stow: nothing left", "work_left": false})
}

#[test]
fn an_answer_with_nothing_left_ends_its_workers_launch_or_earlier_answer() {
    for role in ["builder", "planner", "reviewer"] {
        let mut ledger = Ledger::new();
        ledger.opened("small");
        ledger.on("launch", json!({"role": role, "session": "w1"}));
        ledger.on("paused", nothing_left(role, "w1"));
        assert_eq!(running_workers(&ledger), json!([]), "{role} launched");
        ledger.on("paused", stow_answer(role, "w1"));
        assert_eq!(
            running_workers(&ledger),
            json!([[role, "w1", null, false, role == "builder"]])
        );
        ledger.on("paused", nothing_left(role, "w1"));
        assert_eq!(running_workers(&ledger), json!([]), "{role} answered");
        ledger.on("paused", nothing_left(role, "w1"));
        assert_eq!(running_workers(&ledger), json!([]), "{role} twice");
    }
}

#[test]
fn a_round_handed_to_the_builder_outlasts_its_answer_with_nothing_left_until_it_is_over() {
    let pr = || {
        (
            "pr",
            json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
        )
    };
    let on_pass = || {
        (
            "pr",
            json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111", "on_pass": true}),
        )
    };
    let launch = |role: &str| ("launch", json!({"role": role, "session": "b1"}));
    let answer = || ("paused", stow_answer("builder", "b1"));
    let nothing = || ("paused", nothing_left("builder", "b1"));
    let builders = |events: Vec<(&str, Value)>| {
        let mut ledger = Ledger::new();
        ledger.opened("small");
        for (kind, fields) in events {
            ledger.on(kind, fields);
        }
        let running = running_workers(&ledger);
        running
            .as_array()
            .unwrap()
            .iter()
            .filter(|worker| worker[0] == json!("builder"))
            .count()
    };
    let sent_back = || {
        (
            "review",
            json!({"verdict": "findings", "head": "1111111", "sent_back": [1]}),
        )
    };
    let merge_base = || ("resumed", json!({"brief": "brief-merge"}));
    for round in [sent_back, merge_base] {
        let builder = || launch("builder");
        let kind = round().0;
        for (found, events) in [
            (
                "ended",
                vec![builder(), pr(), round(), nothing(), nothing()],
            ),
            ("launched", vec![builder(), round(), nothing()]),
            (
                "ended, then a pr logged on a pass's behalf",
                vec![builder(), pr(), round(), on_pass(), nothing()],
            ),
            (
                "answered",
                vec![builder(), pr(), answer(), round(), nothing()],
            ),
            (
                "answering",
                vec![builder(), pr(), round(), answer(), nothing()],
            ),
        ] {
            assert_eq!(builders(events), 1, "{kind} {found}");
        }
        for end in [
            pr(),
            builder(),
            launch("planner"),
            (
                "merged",
                json!({"url": "https://github.com/owner/proj/pull/5"}),
            ),
        ] {
            let ended = vec![builder(), pr(), round(), end.clone(), answer(), nothing()];
            assert_eq!(builders(ended), 0, "{kind} {end:?}");
            let launched = vec![pr(), builder(), round(), end.clone(), nothing()];
            assert_eq!(builders(launched), 0, "{kind} {end:?} launched");
        }
    }
}

#[test]
fn an_answer_with_nothing_left_ends_no_launch_of_another_session() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    ledger.on(
        "pr",
        json!({"url": "https://github.com/owner/proj/pull/5", "head": "1111111"}),
    );
    ledger.on("launch", json!({"role": "builder", "session": "b2"}));
    ledger.on(
        "stowing",
        json!({"machine": "m", "cause": "handoff", "roles": ["builder"]}),
    );
    ledger.on("paused", nothing_left("builder", "b1"));
    assert_eq!(
        running_workers(&ledger),
        json!([["builder", "b2", null, false, false]])
    );
    assert_eq!(ledger.json()["stow"]["roles"], json!(["builder"]));
    ledger.on("paused", nothing_left("builder", "b2"));
    assert_eq!(running_workers(&ledger), json!([]));
    assert_eq!(ledger.json()["stow"]["roles"], json!([]));
}

#[test]
fn an_answer_with_nothing_left_ends_only_its_own_tickets_builder() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    for (session, ticket) in [("t3", "03"), ("t4", "04")] {
        ledger.on(
            "launch",
            json!({"role": "builder", "session": session, "ticket": ticket}),
        );
    }
    ledger.on(
        "stowing",
        json!({"machine": "m", "cause": "handoff", "roles": ["builder"]}),
    );
    ledger.on("paused", nothing_left("builder", "t3"));
    assert_eq!(
        running_workers(&ledger),
        json!([["builder", "t4", "04", false, false]])
    );
    assert_eq!(ledger.json()["stow"]["roles"], json!(["builder"]));
    ledger.on("paused", nothing_left("builder", "t4"));
    assert_eq!(running_workers(&ledger), json!([]));
    assert_eq!(ledger.json()["stow"]["roles"], json!([]));
    ledger.on("stow-failed", json!({"machine": "m", "reason": "no push"}));
    assert_eq!(ledger.json()["stow"]["roles"], json!([]));
}

#[test]
fn only_a_stow_answer_whose_work_left_is_false_says_nothing_is_left() {
    let with = |key: &str, value: Value| {
        let mut answer = nothing_left("builder", "b1");
        answer[key] = value;
        answer
    };
    for (left, answer) in [
        ("true", with("work_left", json!(true))),
        ("null", with("work_left", Value::Null)),
        ("a limit's", with("cause", json!("limit"))),
        ("a planner's", with("role", json!("planner"))),
    ] {
        let mut ledger = Ledger::new();
        ledger.opened("small");
        ledger.on("launch", json!({"role": "builder", "session": "b1"}));
        ledger.on("paused", answer);
        assert_eq!(
            running_workers(&ledger),
            json!([["builder", "b1", null, false, false]]),
            "{left}"
        );
    }
}

#[test]
fn a_round_is_over_once_a_merge_leaves_no_open_pr_or_a_planner_is_launched() {
    let pr = |repo: &str| json!({"url": format!("https://github.com/owner/{repo}/pull/5"), "head": "1111111"});
    let merged = |repo: &str| json!({"url": format!("https://github.com/owner/{repo}/pull/5")});
    let sent_back = || json!({"verdict": "findings", "head": "1111111", "sent_back": [1]});
    let running = |ledger: &Ledger| pick(&ledger.json()["running"], &["role", "session", "round"]);
    let in_round = |repos: &[&str]| {
        let mut ledger = Ledger::new();
        ledger.opened("small");
        ledger.on("launch", json!({"role": "builder", "session": "b1"}));
        for repo in repos {
            ledger.on("pr", pr(repo));
        }
        ledger.on("review", sent_back());
        assert_eq!(running(&ledger), json!([["builder", "b1", true]]));
        ledger
    };
    let mut phases_left = merged("proj");
    phases_left["phases_left"] = json!([2]);
    for merge in [merged("proj"), phases_left] {
        let mut ledger = in_round(&["proj"]);
        ledger.on("merged", merge);
        assert_eq!(running(&ledger), json!([]));
    }
    let mut ledger = in_round(&["other", "proj"]);
    ledger.on("merged", merged("proj"));
    assert_eq!(running(&ledger), json!([["builder", "b1", true]]));
    ledger.on("merged", merged("other"));
    assert_eq!(running(&ledger), json!([]));

    let mut ledger = in_round(&["proj"]);
    ledger.on("launch", json!({"role": "builder", "session": "b2"}));
    ledger.on("merged", merged("proj"));
    assert_eq!(running(&ledger), json!([["builder", "b2", false]]));

    for stowed in [false, true] {
        let mut ledger = in_round(&["proj"]);
        if stowed {
            ledger.on(
                "stowed",
                json!({"machine": "m", "worktrees": [], "roles": ["builder"]}),
            );
        }
        ledger.on("launch", json!({"role": "planner", "session": "p1"}));
        assert_eq!(running(&ledger), json!([["planner", "p1", false]]));
        ledger.on("review", sent_back());
        assert_eq!(
            running(&ledger),
            json!([["planner", "p1", false], ["builder", "b1", true]])
        );
        ledger.on("pr", pr("proj"));
        ledger.on("review", sent_back());
        assert_eq!(
            running(&ledger),
            json!([["planner", "p1", false], ["builder", "b1", true]])
        );
    }
}

#[derive(serde::Deserialize)]
struct FoldCase {
    name: String,
    events: Vec<Value>,
    state: Value,
    problems: Vec<Vec<String>>,
    refusals: Map<String, Value>,
}

#[test]
fn the_fold_gives_jqs_state_problems_and_refusals_on_every_case_of_the_fixture() {
    let mut cases = 0;
    for line in repo_file("tests/fixtures/lifecycle-folds.jsonl").lines() {
        let case: FoldCase =
            serde_json::from_str(line).unwrap_or_else(|error| panic!("not a fold case: {error}"));
        cases += 1;
        let state = TABLE.fold(&case.events);
        assert_eq!(
            serde_json::to_string(&state.to_json()).unwrap_or_default(),
            serde_json::to_string(&case.state).unwrap_or_default(),
            "{}: the state",
            case.name
        );
        for (i, want) in case.problems.iter().enumerate() {
            assert_eq!(
                &problems_after(&TABLE, &case.events[..i], &case.events[i]),
                want,
                "{}: event {i}",
                case.name
            );
        }
        let refusal = |role: &str, past: &[&str], hint: bool, ticket: Option<&str>| {
            let past: Vec<String> = past.iter().map(|id| (*id).to_owned()).collect();
            json!(state.launch_refusal("T1", role, &past, hint, ticket))
        };
        let got = json!({
            "builder": refusal("builder", &[], true, None),
            "reviewer": refusal("reviewer", &["a1"], false, None),
            "ops": refusal("ops", &[], true, None),
            "ticket": refusal("builder", &[], true, Some("03")),
        });
        assert_eq!(
            got,
            Value::Object(case.refusals.clone()),
            "{}: refusals",
            case.name
        );
    }
    assert_eq!(cases, 65);
}

#[test]
fn a_moved_repos_pr_is_one_pr_under_either_owner() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/chanjdaniel/agent-team/pull/7", "head": "1111111"}),
    );
    ledger.on(
        "pr",
        json!({"url": "https://github.com/Chan-Software-Services/agent-team/pull/7", "head": "2222222"}),
    );
    assert_eq!(
        pick(&ledger.json()["prs"], &["url", "repo", "head", "number"]),
        parse(
            r#"[["https://github.com/Chan-Software-Services/agent-team/pull/7","chan-software-services/agent-team","2222222",7]]"#
        )
    );
    ledger.on(
        "merged",
        json!({"pr": 7, "merge": "fedcba9", "head": "2222222", "url": "https://github.com/chanjdaniel/agent-team/pull/7"}),
    );
    assert_eq!(ledger.phase(), "merged");
}

fn table_with_closed_only_when_merged() -> Table {
    let kinds: Vec<KindRow> = TABLE
        .kinds
        .iter()
        .map(|row| {
            if row.kind == "closed" {
                KindRow {
                    phases: Some(&[Phase::Merged]),
                    ..*row
                }
            } else {
                *row
            }
        })
        .collect();
    Table {
        kinds: Vec::leak(kinds),
        ..TABLE
    }
}

#[test]
fn check_lifecycle_reads_a_moved_repos_pr_as_its_new_owners_as_the_fold_does() {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.on(
        "pr",
        json!({"url": "https://github.com/chanjdaniel/agent-team/pull/7", "head": "1111111"}),
    );
    ledger.on(
        "merged",
        json!({"pr": 7, "merge": "fedcba9", "head": "1111111", "url": "https://github.com/Chan-Software-Services/agent-team/pull/7"}),
    );
    ledger.on("closed", json!({}));
    let table = table_with_closed_only_when_merged();
    let jsonl: String = ledger
        .events
        .iter()
        .map(|event| format!("{event}\n"))
        .collect();
    assert_eq!(
        serde_json::to_value(table.check_lifecycle(&jsonl, None)).unwrap_or_default(),
        json!({"total": 4, "from": null, "bad": []})
    );
    assert_eq!(
        serde_json::to_value(TABLE.check_lifecycle(&jsonl, TABLE.lifecycle_from))
            .unwrap_or_default(),
        json!({"total": 4, "from": TABLE.lifecycle_from, "bad": []})
    );
}

const KINDS: &[&str] = &[
    "opened",
    "conversation",
    "closed",
    "plan-approved",
    "plan-approval-withdrawn",
    "launch",
    "launch",
    "ticket-done",
    "done",
    "pr",
    "review",
    "history-rewritten",
    "merged",
    "queued",
    "asked",
    "answered",
    "merge-approved",
    "merge-preapproved",
    "held",
    "blocked",
    "waiting",
    "paused",
    "resumed",
    "resumed",
    "stowing",
    "stowed",
    "stow-failed",
    "worktree-added",
    "worktree-returned",
    "retro-change",
    "merge-standing",
    "attachment-posted",
];

const ODD: &[&str] = &[
    "null",
    "false",
    "true",
    "0",
    "7",
    "[]",
    "{}",
    "[\"a1\"]",
    "{\"x\":1}",
    "\"\"",
];

fn choose<'pool>(pool: &[&'pool str], byte: u8) -> &'pool str {
    pool[usize::from(byte) % pool.len()]
}

fn value(pool: &[&str], byte: u8, odd: u8) -> Value {
    if odd.is_multiple_of(11) {
        parse(choose(ODD, byte))
    } else {
        Value::from(choose(pool, byte))
    }
}

fn generated_event(kind_index: usize, bytes: &[u8; 16], n: usize) -> Value {
    let kind = KINDS[kind_index % KINDS.len()];
    let start = if bytes[15].is_multiple_of(2) {
        "2026-11-01T00:00:00Z"
    } else {
        "2026-11-12T11:55:00Z"
    };
    let ts = stamp(epoch(start) + i64::try_from(n).unwrap_or_default() * 60);
    let mut event = Map::new();
    event.insert("ts".to_owned(), Value::from(ts));
    event.insert("task".to_owned(), Value::from("T1"));
    event.insert("event".to_owned(), Value::from(kind));
    let mut put = |key: &str, present: u8, pool: &[&str], byte: u8| {
        if !present.is_multiple_of(3) {
            event.insert(key.to_owned(), value(pool, byte, bytes[14] ^ present));
        }
    };
    put(
        "path",
        bytes[0],
        &["feature", "small", "research", "other"],
        bytes[1],
    );
    put(
        "role",
        bytes[2],
        &["builder", "reviewer", "planner", "ops"],
        bytes[3],
    );
    put("session", bytes[4], &["b1", "b2", "r1", "t1"], bytes[5]);
    put("ticket", bytes[6] / 2, &["02", "03", "04"], bytes[7]);
    put(
        "brief",
        bytes[8] / 2,
        &[
            "brief-build-02",
            "brief-resume-build-03-2",
            "brief-merge-base",
            "brief-build-4",
        ],
        bytes[9],
    );
    put(
        "url",
        bytes[10],
        &[
            "https://github.com/owner/proj/pull/5",
            "https://github.com/chanjdaniel/agent-team/pull/7/",
            "https://github.com/owner/proj/pull/07",
            "not a url",
        ],
        bytes[11],
    );
    put(
        "head",
        bytes[12],
        &["1111111", "2222222aa", "333", "AAAAAAA"],
        bytes[13],
    );
    put(
        "cause",
        bytes[0] / 3,
        &[
            "worker",
            "room",
            "daniel-hold",
            "ask",
            "daniel",
            "outside",
            "limit",
            "level",
        ],
        bytes[1] / 3,
    );
    put(
        "reason",
        bytes[2] / 3,
        &[
            "stowed",
            "no room for session:builder",
            "the weekly limit",
            "OS update",
            "ask a1",
            "denied",
            "docker",
        ],
        bytes[3] / 3,
    );
    put(
        "on",
        bytes[4] / 3,
        &["Daniel", "T31", "CI", ""],
        bytes[5] / 3,
    );
    put(
        "id",
        bytes[6] / 5,
        &["a1", "a2", "held-1", "paused-1", "waiting-1", "asked-1"],
        bytes[7] / 5,
    );
    put("ask", bytes[8] / 5, &["a1", "a2"], bytes[9] / 5);
    put(
        "text",
        bytes[10] / 5,
        &["Which?", "merge https://github.com/owner/proj/pull/5?"],
        bytes[11] / 5,
    );
    put(
        "verdict",
        bytes[12] / 5,
        &["pass", "findings"],
        bytes[13] / 5,
    );
    put(
        "old_head",
        bytes[0] / 7,
        &["1111111", "2222222"],
        bytes[1] / 7,
    );
    put("message", bytes[2] / 7, &["1", "2"], bytes[3] / 7);
    put("retro", bytes[4] / 7, &["T1", "T2"], bytes[5] / 7);
    put(
        "report",
        bytes[6] / 7,
        &["review-ready x", "05"],
        bytes[7] / 7,
    );
    if bytes[8].is_multiple_of(5) {
        event.insert("all".to_owned(), Value::Bool(bytes[9].is_multiple_of(2)));
    }
    if bytes[10].is_multiple_of(5) {
        event.insert("past_ask".to_owned(), json!(["a1"]));
    }
    if bytes[12].is_multiple_of(5) {
        event.insert("phases_left".to_owned(), json!([2]));
    }
    if bytes[13].is_multiple_of(7) {
        event.insert("tickets".to_owned(), json!(["03"]));
    }
    if bytes[14].is_multiple_of(7) {
        event.insert("roles".to_owned(), json!(["builder"]));
    }
    if bytes[15].is_multiple_of(9) {
        event.insert("pr".to_owned(), json!(5));
    }
    Value::Object(event)
}

fn events_strategy(most: usize) -> impl Strategy<Value = Vec<Value>> {
    prop::collection::vec((0..KINDS.len(), any::<[u8; 16]>()), 0..most).prop_map(|seeds| {
        seeds
            .iter()
            .enumerate()
            .map(|(n, (kind, bytes))| generated_event(*kind, bytes, n))
            .collect()
    })
}

fn status_or_phase_problem(problems: &[String], kind: &str) -> bool {
    problems.iter().any(|problem| {
        problem.ends_with(&format!("a closed task takes no {kind}"))
            || problem.ends_with(&format!("before its opened, not {kind}"))
            || problem.starts_with("T1 is opened already, at ")
            || problem.ends_with(&format!(" task takes no {kind}"))
            || problem.contains(&format!(", and {kind} is taken only while it is "))
    })
}

fn takes(table: &Table, state: &LifecycleState, event: &Value) -> bool {
    let kind = event["event"].as_str().unwrap_or_default();
    let statuses = table.statuses(kind);
    let by_status = statuses.contains(&state.status)
        || (state.status == Status::Closed
            && event["retro"] == event["task"]
            && statuses.contains(&Status::ClosedOwnRetro));
    by_status
        && table
            .phases_taken(kind)
            .is_none_or(|phases| phases.contains(&state.phase))
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(400))]

    #[test]
    fn the_fold_never_fails_and_its_state_serializes(events in events_strategy(40)) {
        let state = TABLE.fold(&events);
        prop_assert_eq!(state.seen, u64::try_from(events.len()).unwrap_or_default());
        let json = state.to_json();
        prop_assert_eq!(keys(&json), [
            "status", "path", "opened_at", "phase", "since", "approval", "withdrawal", "prs",
            "reviews", "reviews_before", "parks", "asks", "stow", "tickets", "running", "ended_builder",
            "ticket_worktrees", "counts", "seen"
        ]);
        let ledger: String = events
            .iter()
            .map(|event| format!("{event}\n"))
            .collect();
        let report = TABLE.check_lifecycle(&ledger, None);
        prop_assert_eq!(report.total, u64::try_from(events.len()).unwrap_or_default());
    }

    #[test]
    fn a_status_or_phase_problem_is_named_exactly_where_the_table_does_not_take_the_kind(
        events in events_strategy(30),
        phased in any::<bool>(),
    ) {
        let table = if phased { table_with_phased_plan_approved() } else { TABLE };
        let mut state = LifecycleState::new();
        for event in &events {
            let kind = event["event"].as_str().unwrap_or_default();
            let problems = table.problems(&state, event);
            let taken = takes(&table, &state, event);
            prop_assert_eq!(
                !taken,
                status_or_phase_problem(&problems, kind),
                "{} in {:?} {:?}: {:?}",
                kind,
                state.status,
                state.phase,
                problems
            );
            table.step(&mut state, event);
        }
    }

    #[test]
    fn each_typed_park_is_ended_by_exactly_the_events_its_causes_row_names(
        cause in 0..Cause::ALL.len(),
        case in 0..CASES.len(),
        noise in prop::collection::vec(
            prop::sample::select(vec!["conversation", "plan-approved", "pr", "review", "queued", "attachment-posted", "stowing"]),
            0..6,
        ),
    ) {
        let row = TABLE.causes[cause];
        let kind = row.kinds.first().copied().unwrap_or("paused");
        let mut events = vec![
            json!({"ts": "2026-11-01T00:00:00Z", "task": "T1", "event": "opened", "path": "feature"}),
            json!({"ts": "2026-11-01T00:01:00Z", "task": "T1", "event": "asked", "id": "a1", "text": "Which?"}),
        ];
        events.extend(noise.iter().map(|kind| {
            json!({"ts": "2026-11-01T00:01:30Z", "task": "T1", "event": kind,
                "url": "https://github.com/owner/proj/pull/5", "head": "1111111", "verdict": "pass"})
        }));
        events.push(typed_park(&row));
        let id = TABLE.fold(&events).parks.last().map(|park| park.id.clone());
        let want = format!("{kind}-1");
        prop_assert_eq!(id.as_deref(), Some(want.as_str()));
        events.push(closing_event(CASES[case], kind));
        let standing = TABLE.fold(&events).parks.iter().any(|park| Some(&park.id) == id.as_ref());
        prop_assert_eq!(!standing, row_ends(&row, CASES[case]), "{} {}", row.cause.name(), CASES[case]);
    }
}

#[test]
fn a_default_row_of_the_tests_own_names_the_kinds_its_status_takes() {
    let table = Table {
        default: DefaultRow {
            status: &[Status::Open, Status::Legacy],
            phases: None,
        },
        ..TABLE
    };
    let mut ledger = Ledger::new();
    ledger.on("launch", json!({"role": "builder", "session": "b1"}));
    assert!(ledger.problems_in(&table, "review", json!({})).is_empty());
    assert_eq!(
        ledger.problems_in(&table, "opened", json!({})),
        Vec::<String>::new()
    );
    let mut fresh = Ledger::new();
    fresh.on("conversation", json!({}));
    let mut unknown = LifecycleState::new();
    unknown.status = Status::Unknown;
    assert_eq!(
        table.problems(
            &unknown,
            &json!({"ts": "2026-11-01T00:00:00Z", "task": "T5", "event": "review"})
        ),
        [
            "T5 is not opened (no opened event), and it takes only conversation and opened before its opened, not review"
        ]
    );
}

#[test]
fn t278_a4b_a_typed_room_refusal_parks_with_its_own_role_whatever_its_reasons_words_until_a_launch_of_that_role()
 {
    let mut ledger = Ledger::new();
    ledger.opened("small");
    ledger.builder_launch("b1");
    ledger.on(
        "paused",
        json!({"reason": "the level is full", "cause": "room", "role": "reviewer", "brief": "brief-review"}),
    );
    assert_eq!(
        ledger.parks(&["id", "cause", "typed", "role", "builds"]),
        parse(r#"[["paused-1","room",true,"reviewer",null]]"#)
    );
    ledger.on(
        "launch",
        json!({"role": "reviewer", "session": "r1", "worktree": "/w/1", "toolkits": []}),
    );
    assert_eq!(ledger.json()["parks"], json!([]));
}

#[test]
fn a_stowed_keeps_daniels_hold_an_outside_wait_and_its_roles_launches_marked_stowed() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.builder_launch("b1");
    ledger.on(
        "held",
        json!({"reason": "Daniel: hold", "cause": "daniel-hold", "message": {"door": "discord", "id": "1"}}),
    );
    ledger.on(
        "waiting",
        json!({"on": "CI", "cause": "outside", "reason": "the runner"}),
    );
    ledger.on(
        "stowed",
        json!({"machine": "m", "cause": "level", "roles": ["builder"], "worktrees": []}),
    );
    assert_eq!(ledger.park_ids(), strings(&["held-1", "waiting-1"]));
    assert_eq!(
        json!([ledger.json()["stow"]["state"], ledger.json()["stow"]["i"]]),
        json!(["stowed", 5])
    );
    assert_eq!(
        pick(&ledger.json()["running"], &["session", "stowed"]),
        parse(r#"[["b1",true]]"#)
    );
    ledger.on(
        "resumed",
        json!({"id": "held-1", "message": {"door": "discord", "id": "2"}}),
    );
    assert_eq!(ledger.park_ids(), strings(&["waiting-1"]));
}

#[test]
fn a_launchs_ticket_is_its_ticket_else_its_build_briefs_and_an_asks_tickets_stand_with_it() {
    let builds = |launch: Value| {
        let mut ledger = Ledger::new();
        ledger.opened("feature");
        ledger.on("plan-approved", json!({"by": "Daniel"}));
        ledger.on(
            "asked",
            json!({"id": "prune", "text": "Prune phase 2?", "tickets": ["03"]}),
        );
        ledger.on("launch", launch);
        let state = ledger.json();
        (
            pick(&state["running"], &["session", "ticket", "builds"]),
            pick(&state["asks"], &["id", "tickets"]),
        )
    };
    let asks = parse(r#"[["prune",["03"]]]"#);
    assert_eq!(
        builds(
            json!({"role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03", "toolkits": []})
        ),
        (parse(r#"[["b3","03","03"]]"#), asks.clone())
    );
    assert_eq!(
        builds(
            json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": [], "brief": "brief-resume-build-03"})
        ),
        (parse(r#"[["b1",null,"03"]]"#), asks.clone())
    );
    assert_eq!(
        builds(
            json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": [], "brief": "brief-build-05-2"})
        ),
        (parse(r#"[["b1",null,"05"]]"#), asks.clone())
    );
    assert_eq!(
        builds(
            json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": [], "brief": "brief-deliver"})
        ),
        (parse(r#"[["b1",null,null]]"#), asks.clone())
    );
    assert_eq!(
        builds(
            json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": [], "brief": "brief-build-5"})
        ),
        (parse(r#"[["b1",null,null]]"#), asks)
    );
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b5", "worktree": "/w/1--05", "ticket": "05", "toolkits": []}),
    );
    ledger.on("ticket-done", json!({"ticket": "05", "commits": []}));
    ledger.on(
        "launch",
        json!({"role": "builder", "session": "b3", "worktree": "/w/1--03", "ticket": "03", "toolkits": []}),
    );
    assert_eq!(
        pick(&ledger.json()["running"], &["session"]),
        parse(r#"[["b3"]]"#)
    );
    ledger.on(
        "paused",
        json!({"reason": "no room for session:builder", "cause": "room", "role": "builder", "brief": "brief-build-03"}),
    );
    assert_eq!(
        ledger.parks(&["id", "ticket", "builds"]),
        parse(r#"[["paused-1",null,"03"]]"#)
    );
}

#[test]
fn an_optimize_task_leaves_planning_only_on_daniels_plan_approved() {
    let launch = json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": []});
    let wording = |what: &str| {
        format!(
            "T1 is an optimize task with no approved plan (no plan-approved), so it takes no {what} yet"
        )
    };
    let mut ledger = Ledger::new();
    ledger.opened("optimize");
    assert_eq!(ledger.phase(), "planning");
    assert_eq!(ledger.refusal("builder", &[]), [wording("builder")]);
    assert_eq!(ledger.refusal("reviewer", &[]), [wording("reviewer")]);
    assert_eq!(
        ledger.problems("launch", launch.clone()),
        [wording("builder")]
    );
    assert_eq!(
        ledger.problems("plan-approved", json!({"by": "coordinator"})),
        [
            "T1 is an optimize task, whose plan only Daniel approves: ask them with team ask T1 plan --file <question>, then team-log T1 plan-approved by=Daniel ask=<id> message=<id>"
        ]
    );
    ledger.on("launch", launch.clone());
    assert_eq!(ledger.phase(), "planning");
    ledger.on(
        "ticket-done",
        json!({"ticket": "01", "commits": ["abcdef1"]}),
    );
    assert_eq!(ledger.phase(), "planning");
    ledger.on(
        "pr",
        json!({"pr": 5, "head": "1111111", "url": "https://github.com/owner/proj/pull/5"}),
    );
    assert_eq!(ledger.phase(), "planning");
    ledger.on("plan-approved", json!({"by": "coordinator"}));
    assert_eq!(ledger.phase(), "building");

    let mut ledger = Ledger::new();
    ledger.opened("optimize");
    assert!(
        ledger
            .problems("plan-approved", json!({"by": "Daniel"}))
            .is_empty()
    );
    ledger.on("plan-approved", json!({"by": "Daniel"}));
    assert_eq!(ledger.phase(), "building");
    assert!(ledger.refusal("builder", &[]).is_empty());
    assert!(ledger.problems("launch", launch).is_empty());
}

#[test]
fn a_merged_line_does_not_take_an_optimize_task_out_of_planning() {
    let launch = json!({"role": "builder", "session": "b1", "worktree": "/w/1", "toolkits": []});
    let mut ledger = Ledger::new();
    ledger.opened("optimize");
    ledger.on(
        "merged",
        json!({"pr": 5, "merge": "9f8e7d6", "head": "1111111", "by": "Daniel"}),
    );
    assert_eq!(ledger.phase(), "planning");
    assert_eq!(
        ledger.refusal("builder", &[]),
        [
            "T1 is an optimize task with no approved plan (no plan-approved), so it takes no builder yet"
        ]
    );
    assert_eq!(
        ledger.problems("launch", launch),
        [
            "T1 is an optimize task with no approved plan (no plan-approved), so it takes no builder yet"
        ]
    );
}

#[test]
fn a_feature_task_takes_a_coordinators_plan_approved() {
    let mut ledger = Ledger::new();
    ledger.opened("feature");
    assert!(
        ledger
            .problems("plan-approved", json!({"by": "coordinator"}))
            .is_empty()
    );
}
