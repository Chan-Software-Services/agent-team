#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

mod common;

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde_json::{Value, json};
use team_api::wire::{
    ConsultCheckAnswer, ConsultCheckRequest, ConsultListAnswer, ConsultListQuery,
    ConsultRecordAnswer, ConsultRecordRequest,
};
use team_clock::{FakeClock, Timestamp};
use team_core::bodies::STORE;
use team_core::ledger::ledger_path;
use team_core::writer::Writer;
use team_model::authority::{Principal, SessionKind, Verb, authorize};
use team_model::error::{GuardReason, Reason};
use team_model::lifecycle::TABLE;
use team_model::role::Role;
use team_platform::fake::FakePlatform;
use team_platform::{Environment, Platform};
use teamd::consults::{self, Change, Changed};
use tempfile::TempDir;

const CHOOSE: &str = "Mode: choose\nTask: T830\nQuestion: Which store holds the records?\nOptions:\nA. The team home\nB. The code checkout\n\nEvidence:\nE1. \"records live in the team home\" - CLAUDE.md\n";
const AUDIT: &str =
    "Mode: audit\nClaim: The ledger is append only\nNegation: The ledger is rewritten\n";
const CHOOSE_VERDICT: &str = "```verdict\nranking: A, B\nmargin: clear\nreason: the first is simpler\nweakest: one quote\n```\n";
const AUDIT_VERDICT: &str =
    "```verdict\nstronger: claim\nreason: the quote supports it\nweakest: one source\n```\n";
const SESSION: &str = "0a1b2c3d-4e5f-6789-abcd-ef0123456789";

fn opened(task: &str) -> Value {
    json!({
        "ts": "2026-11-01T00:00:00Z", "task": task, "event": "opened", "project": "agent-team",
        "path": "feature", "type": "feat", "title": "X", "branch": format!("feat/{task}-x"),
        "base": "dev", "base_sha": "0".repeat(40), "worktree": format!("/w/{task}"),
    })
}

fn closed(task: &str) -> Value {
    json!({"ts": "2026-11-02T00:00:00Z", "task": task, "event": "closed", "reason": "merged"})
}

fn lines(path: &Path) -> Vec<Value> {
    fs::read_to_string(path)
        .unwrap_or_default()
        .lines()
        .map(|line| serde_json::from_str(line).expect("a JSON line"))
        .collect()
}

fn good(packet: &str, verdict: &str, task: Option<&str>) -> ConsultRecordRequest {
    ConsultRecordRequest {
        packet: Some(packet.to_owned()),
        verdict: Some(verdict.to_owned()),
        tools: Some(0),
        prompts: Some(1),
        model: Some("claude-opus-5-5".to_owned()),
        agent: Some("a1b2c3".to_owned()),
        session: SESSION.to_owned(),
        role: Some("coordinator".to_owned()),
        task: task.map(str::to_owned),
    }
}

struct Local {
    _root: TempDir,
    platform: Arc<FakePlatform>,
    home: PathBuf,
    at: Timestamp,
}

impl Local {
    fn new(events: &[Value]) -> Local {
        let root = TempDir::new().expect("a temporary directory");
        let home = root.path().join("records");
        let mut environment = Environment::inside(root.path());
        environment.team_home = Some(home.clone().into_os_string());
        let platform =
            FakePlatform::with_environment(root.path(), environment).expect("the fake platform");
        fs::create_dir_all(home.join(STORE)).expect("the store");
        let text: String = events.iter().map(|event| format!("{event}\n")).collect();
        fs::write(ledger_path(&home), text).expect("the ledger");
        let config = platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), "m1\n").expect("the machine");
        let state = platform.state_dir();
        fs::create_dir_all(&state).expect("the state directory");
        let now = Timestamp::now();
        let at = format!("{now:.0}");
        for (name, record) in [
            (
                "lease.json",
                json!({"commit": "c0ffee", "holder": "m1", "epoch": 1, "state": "held",
                    "taken_at": at, "written_at": at}),
            ),
            (
                "probe.json",
                json!({"checked_at": at, "reachable": true, "tip": null, "lease": null}),
            ),
        ] {
            fs::write(state.join(name), record.to_string()).expect("the state file");
        }
        Local {
            _root: root,
            platform: Arc::new(platform),
            home,
            at: now,
        }
    }

    fn clock(&self) -> FakeClock {
        FakeClock::new(self.at)
    }

    fn writer(&self) -> Writer {
        Writer::open(
            self.platform.as_ref(),
            &self.home,
            TABLE.lifecycle_from.map(str::to_owned),
        )
        .expect("the writer")
    }

    fn ledger(&self) -> Vec<Value> {
        lines(&ledger_path(&self.home))
    }
}

fn take(local: &Local, writer: &mut Writer, request: ConsultRecordRequest) -> ConsultRecordAnswer {
    let clock = local.clock();
    match consults::changed(
        local.platform.as_ref(),
        writer,
        Change::Record(Box::new(request)),
        &clock,
    )
    .expect("taken")
    {
        Changed::Recorded(answer) => answer,
        Changed::Listed(_) | Changed::Evidence(_) | Changed::Checked(_) => panic!("another answer"),
    }
}

fn list(
    local: &Local,
    writer: &mut Writer,
    query: ConsultListQuery,
) -> Result<ConsultListAnswer, String> {
    let clock = local.clock();
    match consults::changed(local.platform.as_ref(), writer, Change::List(query), &clock) {
        Ok(Changed::Listed(listing)) => Ok(listing.read(local.platform.as_ref())),
        Ok(Changed::Recorded(_) | Changed::Evidence(_) | Changed::Checked(_)) => {
            panic!("another answer")
        }
        Err(error) => Err(error.to_string()),
    }
}

fn files(dir: &Path) -> Vec<PathBuf> {
    let mut found: Vec<PathBuf> = fs::read_dir(dir)
        .map(|entries| {
            entries
                .map(|entry| entry.expect("an entry").path())
                .collect()
        })
        .unwrap_or_default();
    found.sort();
    found
}

fn consulted(local: &Local) -> Vec<Value> {
    local
        .ledger()
        .into_iter()
        .filter(|line| line["event"] == "consulted")
        .collect()
}

#[test]
fn a_good_consult_on_an_open_task_is_filed_under_the_task_and_logged_once() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let answer = take(
        &local,
        &mut writer,
        good(CHOOSE, CHOOSE_VERDICT, Some("T830")),
    );
    assert_eq!(answer.outcome, "recorded", "{answer:?}");
    assert_eq!(answer.task, "T830");
    let filed = files(&local.home.join("tasks/T830/consults"));
    assert_eq!(filed.len(), 1);
    let name = filed[0]
        .file_name()
        .expect("a name")
        .to_string_lossy()
        .into_owned();
    let hash = name
        .strip_suffix(".md")
        .expect("a markdown file")
        .to_owned();
    assert_eq!(hash.len(), 64);
    assert_eq!(answer.reference.as_deref(), Some(&hash[..12]));
    let lines = consulted(&local);
    assert_eq!(lines.len(), 1);
    let line = &lines[0];
    assert_eq!(line["task"], "T830");
    assert_eq!(line["outcome"], "recorded");
    assert_eq!(line["mode"], "choose");
    assert_eq!(line["session"], "0a1b2c3d");
    assert_eq!(line["role"], "coordinator");
    assert_eq!(line["model"], "claude-opus-5-5");
    assert_eq!(line["agent"], "a1b2c3");
    assert_eq!(line["record"], hash.as_str());
    assert_eq!(line["first"], "A");
    assert_eq!(line["margin"], "clear");
    assert!(line.get("stronger").is_none() && line.get("why").is_none());
    let text = fs::read_to_string(&filed[0]).expect("the record");
    assert!(text.contains("Session: 0a1b2c3d"), "{text}");
}

#[test]
fn an_audit_logs_which_side_is_stronger() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    take(
        &local,
        &mut writer,
        good(AUDIT, AUDIT_VERDICT, Some("T830")),
    );
    let lines = consulted(&local);
    assert_eq!(lines[0]["mode"], "audit");
    assert_eq!(lines[0]["stronger"], "claim");
    assert!(lines[0].get("first").is_none() && lines[0].get("margin").is_none());
}

#[test]
fn a_consult_on_no_task_a_closed_task_an_unknown_task_or_t0_is_filed_under_the_team_home() {
    let local = Local::new(&[opened("T830"), closed("T830")]);
    let mut writer = local.writer();
    for (index, task) in [None, Some("T830"), Some("T9"), Some("T0")]
        .into_iter()
        .enumerate()
    {
        let packet = format!("{AUDIT}Evidence:\nE{}. \"x\" - y\n", index + 1);
        let answer = take(&local, &mut writer, good(&packet, AUDIT_VERDICT, task));
        assert_eq!(answer.outcome, "recorded");
        assert_eq!(answer.task, "team");
    }
    assert_eq!(files(&local.home.join("consults")).len(), 4);
    assert!(!local.home.join("tasks/T830/consults").exists());
    assert!(consulted(&local).iter().all(|line| line["task"] == "team"));
}

fn refused_one(local: &Local, request: ConsultRecordRequest, why: &str) {
    let mut writer = local.writer();
    let before = consulted(local).len();
    let answer = take(local, &mut writer, request);
    assert_eq!(answer.outcome, "refused");
    assert_eq!(answer.why.as_deref(), Some(why));
    assert_eq!(answer.reference, None);
    let lines = consulted(local);
    assert_eq!(lines.len(), before + 1);
    let line = lines.last().expect("a line");
    assert_eq!(line["outcome"], "refused");
    assert_eq!(line["why"], why);
    assert!(line.get("record").is_none());
    let ledger = fs::read_to_string(ledger_path(&local.home)).expect("the ledger");
    assert!(
        !ledger.contains("records live in the team home"),
        "packet text in the ledger"
    );
    assert!(
        !ledger.contains("the first is simpler"),
        "verdict text in the ledger"
    );
    assert!(files(&local.home.join("tasks/T830/consults")).is_empty());
    assert!(files(&local.home.join("consults")).is_empty());
}

#[test]
fn a_consultant_that_used_tools_is_refused_with_no_file() {
    let local = Local::new(&[opened("T830")]);
    let mut request = good(CHOOSE, CHOOSE_VERDICT, Some("T830"));
    request.tools = Some(3);
    refused_one(&local, request, "the consultant used 3 tools");
}

#[test]
fn a_continued_consultant_is_refused() {
    let local = Local::new(&[opened("T830")]);
    let mut request = good(CHOOSE, CHOOSE_VERDICT, Some("T830"));
    request.prompts = Some(2);
    refused_one(
        &local,
        request,
        "a consult is one packet and one verdict: a continued consultant is not recorded",
    );
}

#[test]
fn a_consult_with_no_transcript_is_refused() {
    let local = Local::new(&[opened("T830")]);
    let mut request = good(CHOOSE, CHOOSE_VERDICT, Some("T830"));
    request.tools = None;
    request.prompts = None;
    request.packet = None;
    request.verdict = None;
    refused_one(&local, request, "no transcript of the consultant");
}

#[test]
fn an_unreadable_verdict_or_packet_is_refused_and_logged_with_what_could_be_read() {
    let local = Local::new(&[opened("T830")]);
    let mut request = good(CHOOSE, "I prefer A.", Some("T830"));
    let mut writer = local.writer();
    let answer = take(&local, &mut writer, request.clone());
    assert_eq!(answer.outcome, "refused");
    assert!(
        answer
            .why
            .as_deref()
            .is_some_and(|why| why.starts_with("no readable verdict: ")),
        "{answer:?}"
    );
    assert_eq!(consulted(&local)[0]["mode"], "choose");
    request.packet = Some("Mode: review\nQuestion: Which?\n".to_owned());
    let answer = take(&local, &mut writer, request);
    assert_eq!(
        answer.why.as_deref(),
        Some(
            "not a consult packet: the first line is not Mode: choose, Mode: audit or Mode: classify"
        )
    );
    assert_eq!(consulted(&local)[1]["mode"], "unknown");
    assert!(files(&local.home.join("tasks/T830/consults")).is_empty());
}

#[test]
fn the_same_consult_twice_writes_one_file_and_two_lines() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let request = good(CHOOSE, CHOOSE_VERDICT, Some("T830"));
    let first = take(&local, &mut writer, request.clone());
    let second = take(&local, &mut writer, request);
    assert_eq!(first.reference, second.reference);
    assert_eq!(files(&local.home.join("tasks/T830/consults")).len(), 1);
    assert_eq!(consulted(&local).len(), 2);
}

#[test]
fn a_file_of_other_bytes_under_the_name_is_refused_as_a_fault() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let request = good(CHOOSE, CHOOSE_VERDICT, Some("T830"));
    take(&local, &mut writer, request.clone());
    let filed = files(&local.home.join("tasks/T830/consults"));
    fs::write(&filed[0], "changed").expect("the change");
    let clock = local.clock();
    let error = consults::changed(
        local.platform.as_ref(),
        &mut writer,
        Change::Record(Box::new(request)),
        &clock,
    )
    .expect_err("a fault");
    assert!(!error.to_string().is_empty());
    assert_eq!(consulted(&local).len(), 1);
}

fn query(task: Option<&str>, session: Option<&str>, reference: Option<&str>) -> ConsultListQuery {
    ConsultListQuery {
        task: task.map(str::to_owned),
        session: session.map(str::to_owned),
        reference: reference.map(str::to_owned),
    }
}

#[test]
fn the_list_is_newest_first_and_filters_by_task_and_session() {
    let local = Local::new(&[opened("T830"), opened("T831")]);
    let mut writer = local.writer();
    take(
        &local,
        &mut writer,
        good(CHOOSE, CHOOSE_VERDICT, Some("T830")),
    );
    let mut other = good(AUDIT, AUDIT_VERDICT, Some("T831"));
    other.session = "ffffffff-0000".to_owned();
    take(&local, &mut writer, other);
    let mut bad = good(CHOOSE, CHOOSE_VERDICT, Some("T830"));
    bad.tools = Some(1);
    take(&local, &mut writer, bad);

    let all = list(&local, &mut writer, query(None, None, None))
        .expect("listed")
        .consults;
    assert_eq!(all.len(), 3);
    assert_eq!(all[0].outcome, "refused");
    assert_eq!(all[0].summary, "the consultant used 1 tools");
    assert_eq!(all[1].task, "T831");
    assert_eq!(all[1].summary, "The ledger is append only");
    assert_eq!(all[2].task, "T830");
    assert_eq!(all[2].summary, "Which store holds the records?");
    assert_eq!(all[2].reference.as_ref().map(String::len), Some(12));

    let on = list(&local, &mut writer, query(Some("T831"), None, None))
        .expect("listed")
        .consults;
    assert_eq!(on.len(), 1);
    let mine = list(&local, &mut writer, query(None, Some(SESSION), None))
        .expect("listed")
        .consults;
    assert_eq!(mine.len(), 2);
    assert!(mine.iter().all(|found| found.session == "0a1b2c3d"));
}

#[test]
fn the_list_finds_a_team_filed_consult_by_the_task_its_packet_names() {
    let local = Local::new(&[opened("T830"), closed("T830")]);
    let mut writer = local.writer();
    take(
        &local,
        &mut writer,
        good(CHOOSE, CHOOSE_VERDICT, Some("T830")),
    );
    let on = list(&local, &mut writer, query(Some("T830"), None, None))
        .expect("listed")
        .consults;
    assert_eq!(on.len(), 1);
    assert_eq!(on[0].task, "team");
}

#[test]
fn a_ref_shows_the_record_and_a_short_or_unknown_one_is_refused() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let answer = take(
        &local,
        &mut writer,
        good(CHOOSE, CHOOSE_VERDICT, Some("T830")),
    );
    let reference = answer.reference.expect("a ref");
    let shown = list(&local, &mut writer, query(None, None, Some(&reference)))
        .expect("shown")
        .consults;
    assert_eq!(shown.len(), 1);
    let text = shown[0].text.as_deref().expect("the file's text");
    assert!(text.starts_with("# Consult\n"), "{text}");
    let error =
        list(&local, &mut writer, query(None, None, Some("000000000000"))).expect_err("unknown");
    assert!(error.contains("000000000000"), "{error}");
}

#[test]
fn a_ref_that_two_records_share_is_refused_with_decision_elevens_words() {
    let sha = |tail: char| format!("0123456789ab{}", tail.to_string().repeat(52));
    let line = |tail: char, ts: &str| {
        json!({"ts": ts, "task": "team", "event": "consulted", "outcome": "recorded",
            "mode": "audit", "session": "0a1b2c3d", "record": sha(tail), "stronger": "claim"})
    };
    let local = Local::new(&[
        line('a', "2026-12-01T00:00:00Z"),
        line('b', "2026-12-02T00:00:00Z"),
    ]);
    let mut writer = local.writer();
    let error =
        list(&local, &mut writer, query(None, None, Some("0123456789ab"))).expect_err("ambiguous");
    assert!(
        error.contains("ref 0123456789ab names two consults: give more of it"),
        "{error}"
    );
}

#[test]
fn the_evidence_lists_each_recorded_consult_with_its_task_and_each_citation() {
    let record = "ab".repeat(32);
    let local = Local::new(&[
        opened("T830"),
        json!({"ts": "2026-11-03T00:00:00Z", "task": "T830", "event": "consult-cited",
            "record": record, "recommends": "A", "by": "ask q1"}),
    ]);
    let mut writer = local.writer();
    let answer = take(
        &local,
        &mut writer,
        good(CHOOSE, CHOOSE_VERDICT, Some("T830")),
    );
    assert_eq!(answer.outcome, "recorded", "{answer:?}");
    let clock = local.clock();
    let Changed::Evidence(evidence) = consults::changed(
        local.platform.as_ref(),
        &mut writer,
        Change::Evidence,
        &clock,
    )
    .expect("read") else {
        panic!("another answer");
    };
    assert_eq!(evidence.consulted.len(), 1);
    assert_eq!(
        evidence.consulted[0].task.as_ref().map(ToString::to_string),
        Some("T830".to_owned())
    );
    assert_eq!(evidence.cited.len(), 1);
    assert_eq!(evidence.cited[0].recommends, "A");
}

fn check(
    local: &Local,
    writer: &mut Writer,
    request: ConsultCheckRequest,
) -> Result<ConsultCheckAnswer, String> {
    let clock = local.clock();
    match consults::changed(
        local.platform.as_ref(),
        writer,
        Change::Check(Box::new(request), Vec::new()),
        &clock,
    ) {
        Ok(Changed::Checked(answer)) => Ok(answer),
        Ok(Changed::Recorded(_) | Changed::Listed(_) | Changed::Evidence(_)) => {
            panic!("another answer")
        }
        Err(error) => Err(error.to_string()),
    }
}

fn handoff(kind: &str, text: String) -> ConsultCheckRequest {
    ConsultCheckRequest {
        purpose: "handoff".to_owned(),
        of: kind.to_owned(),
        text,
        report: None,
        task: Some("T830".to_owned()),
    }
}

fn cited(local: &Local) -> Vec<Value> {
    local
        .ledger()
        .into_iter()
        .filter(|line| line["event"] == "consult-cited")
        .collect()
}

#[test]
fn a_research_hand_off_that_cites_a_consult_is_rendered_and_each_citation_logged() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let answer = take(
        &local,
        &mut writer,
        good(CHOOSE, CHOOSE_VERDICT, Some("T830")),
    );
    let reference = answer.reference.expect("a reference");
    let before = local.ledger().len();
    let text = format!("Which store?\nRecommended: A\nConsult: {reference} recommends A\n");
    let checked = check(&local, &mut writer, handoff("research", text)).expect("a pass");
    assert!(
        checked.text.contains("Consulted (choose): holds;"),
        "{}",
        checked.text
    );
    assert!(!checked.text.contains("Consult: "), "{}", checked.text);
    let lines = cited(&local);
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_eq!(lines[0]["task"], "T830");
    assert_eq!(lines[0]["recommends"], "A");
    assert_eq!(lines[0]["by"], "handoff research");
    assert_eq!(lines[0]["record"].as_str().map(str::len), Some(64));
    assert_eq!(local.ledger().len(), before + 1);
}

#[test]
fn a_hand_off_with_a_problem_is_refused_with_every_problem_and_appends_nothing() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let before = local.ledger().len();
    let text = "Which store?\nRecommended: A\nRecommended: B\n".to_owned();
    let why = check(&local, &mut writer, handoff("decision", text)).expect_err("refused");
    assert!(
        why.contains("line 2: Recommended: has no Consult: line"),
        "{why}"
    );
    assert!(
        why.contains("line 3: Recommended: has no Consult: line"),
        "{why}"
    );
    assert_eq!(local.ledger().len(), before);
    assert!(cited(&local).is_empty());
}

#[test]
fn a_research_hand_off_with_no_consult_line_is_refused() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let why = check(
        &local,
        &mut writer,
        handoff("research", "Findings.\n".to_owned()),
    )
    .expect_err("refused");
    assert!(
        why.contains("a research hand-off needs at least one Consult: line"),
        "{why}"
    );
    assert!(cited(&local).is_empty());
}

#[test]
fn a_decision_hand_off_with_no_recommendation_passes_unchanged_and_logs_nothing() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let checked = check(
        &local,
        &mut writer,
        handoff("decision", "Which store?\n".to_owned()),
    )
    .expect("a pass");
    assert_eq!(checked.text, "Which store?\n");
    assert!(cited(&local).is_empty());
}

#[test]
fn a_purpose_that_is_neither_ask_nor_handoff_is_refused() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let request = ConsultCheckRequest {
        purpose: "post".to_owned(),
        ..handoff("research", "x\n".to_owned())
    };
    let why = check(&local, &mut writer, request).expect_err("refused");
    assert!(why.contains("post"), "{why}");
}

#[test]
fn a_work_session_is_refused_the_check_and_a_conversation_session_is_granted_it() {
    let work = Principal::Session {
        kind: SessionKind::Work,
        role: Role::Builder,
        task: None,
    };
    let refused = authorize(&work, Verb::ConsultCheck).expect_err("a work session");
    assert_eq!(
        refused.reason,
        Reason::from(GuardReason::VerbNotGranted {
            principal: work,
            verb: Verb::ConsultCheck
        })
    );
    for kind in [SessionKind::Conversation, SessionKind::Judgment] {
        let session = Principal::Session {
            kind,
            role: Role::Assistant,
            task: None,
        };
        assert!(authorize(&session, Verb::ConsultCheck).is_ok(), "{kind:?}");
    }
    assert!(authorize(&Principal::DanielAtCommandLine, Verb::ConsultCheck).is_ok());
}

const CLASSIFY: &str = "Mode: classify\nTask: T830\nProject: shop\nQuestion id: question-1\n\n--- question 2d437c474182 ---\nWhich way?\n--- end of question 2d437c474182 ---\n\n--- judge's packet 140bedbf9c3f ---\nnone\n--- end of judge's packet 140bedbf9c3f ---\n";

fn classify_verdict(route: &str) -> String {
    format!(
        "```verdict\nroute: {route}\nkind: none\nundo: task\ndoubt: none\ncost: a rerun\nreason: how it is built\nversion: 9f8e7d6c5b4a\n```\n"
    )
}

#[test]
fn a_classifiers_record_is_mode_classify_with_its_route_and_what_made_it() {
    let local = Local::new(&[opened("T830")]);
    let mut writer = local.writer();
    let answer = take(
        &local,
        &mut writer,
        good(CLASSIFY, &classify_verdict("judge"), Some("T830")),
    );
    assert_eq!(answer.outcome, "recorded", "{answer:?}");
    assert_eq!(files(&local.home.join("tasks/T830/consults")).len(), 1);
    let lines = consulted(&local);
    assert_eq!(lines.len(), 1);
    let line = &lines[0];
    assert_eq!(line["mode"], "classify");
    assert_eq!(line["route"], "judge");
    assert_eq!(line["version"], "9f8e7d6c5b4a");
    assert_eq!(line["model"], "claude-opus-5-5");
    assert_eq!(line["agent"], "a1b2c3");
    assert_eq!(line["role"], "coordinator");
    assert!(line.get("first").is_none() && line.get("stronger").is_none());
    let listed = list(&local, &mut writer, query(Some("T830"), None, None)).expect("listed");
    assert_eq!(listed.consults[0].route.as_deref(), Some("judge"));
}

#[test]
fn a_classifiers_missing_or_malformed_verdict_is_recorded_as_daniels_with_its_fault() {
    let faults = [
        (
            "Take it.".to_owned(),
            "no fenced block with the info string verdict",
        ),
        (
            classify_verdict("judge").replace("kind: none\n", ""),
            "no kind: line",
        ),
        (
            classify_verdict("team"),
            "route: team is not daniel or judge",
        ),
    ];
    for (verdict, fault) in faults {
        let local = Local::new(&[opened("T830")]);
        let mut writer = local.writer();
        let answer = take(&local, &mut writer, good(CLASSIFY, &verdict, Some("T830")));
        assert_eq!(answer.outcome, "recorded", "{answer:?}");
        assert_eq!(consulted(&local)[0]["route"], "daniel");
        let filed = files(&local.home.join("tasks/T830/consults"));
        let record = fs::read_to_string(&filed[0]).expect("the record");
        let record = team_model::consult::Record::parse(&record).expect("a record");
        assert_eq!(record.verdict.reason(), fault);
        let answer = take(
            &local,
            &mut writer,
            good(CLASSIFY, &classify_verdict("judge"), Some("T830")),
        );
        assert_eq!(answer.outcome, "recorded", "{answer:?}");
        assert_eq!(consulted(&local)[0]["route"], "daniel");
        assert_eq!(consulted(&local)[1]["route"], "judge");
        assert_eq!(files(&local.home.join("tasks/T830/consults")).len(), 2);
    }
}

#[test]
fn a_classifier_given_a_second_prompt_or_using_a_tool_is_refused() {
    let local = Local::new(&[opened("T830")]);
    let mut request = good(CLASSIFY, &classify_verdict("judge"), Some("T830"));
    request.tools = Some(2);
    refused_one(&local, request, "the classifier used 2 tools");
    let mut request = good(CLASSIFY, &classify_verdict("judge"), Some("T830"));
    request.prompts = Some(2);
    refused_one(
        &local,
        request,
        "a consult is one packet and one verdict: a continued classifier is not recorded",
    );
}
