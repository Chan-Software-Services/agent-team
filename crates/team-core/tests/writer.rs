#![cfg(test)]
#![allow(
    clippy::string_slice,
    reason = "a failed expectation is the test's report"
)]

use std::cell::{Cell, RefCell};
use std::fs::{self, File};
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::{Duration, Instant, SystemTime};

use serde_json::{Value, json};
use team_clock::FakeClock;
use team_core::lease::{Leases, Place, Ports};
use team_core::ledger::{self, Appended};
use team_core::replay;
use team_core::writer::{
    Batch, Cause, Fenced, Mark, Replayed, Request, Unextended, Writer, fenced,
};
use team_harness::fake::FakeHarness;
use team_model::chain;
use team_model::error::{
    Class, Error, FileAction, LeaseReason, LedgerReason, PlatformReason, Reason,
};
use team_model::event::NewEvent;
use team_model::lease::{Anchor, Lease, LocalLease, NotHolding, PROBE, Probe, RECORD, State};
use team_model::lifecycle::TABLE;
use team_model::upcast::CURRENT_VERSION;
use team_platform::Platform;
use team_platform::fake::{FakePlatform, Operation};
use team_vcs::fake::{FakeVcs, ScriptedGithub};
use team_vcs::types::{Login, LoginKind, RateLimit};
use tempfile::TempDir;

const RAN: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"ran","id":"a1","exit":1.50}"#;
const QUEUED: &str = r#"{"task":"T2","event":"queued","ts":"2026-12-01T00:00:01Z","url":"https://github.com/o/r/pull/1","head":"abc"}"#;
const REPORTED: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"thread","report_id":"r-1"}"#;
const REPORT_TEXT: &str =
    r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"done","role":"reviewer","report":"r-2"}"#;
const MERGED: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"merged","pr":1,"merge":"abc","head":"def","by":"daniel","message":"22"}"#;
const OPENED: &str = r#"{"ts":"2026-12-01T00:00:00Z","task":"T1","event":"opened","project":"proj","path":"feature","type":"feat","title":"X","branch":"feat/T1-x","base":"dev","base_sha":"0123456","worktree":"/work/T1"}"#;
const CLOSED: &str = r#"{"ts":"2026-12-01T00:00:01Z","task":"T2","event":"closed","archive":[],"returned":[],"kept":[]}"#;

struct Home {
    _root: TempDir,
    platform: FakePlatform,
    home: PathBuf,
}

impl Home {
    fn new() -> Home {
        let root = TempDir::new().expect("a temporary directory");
        let platform = FakePlatform::new(root.path()).expect("the fake platform");
        let home = root.path().join("records");
        fs::create_dir(&home).expect("the team home");
        Home {
            _root: root,
            platform,
            home,
        }
    }

    fn ledger(&self) -> PathBuf {
        ledger::ledger_path(&self.home)
    }

    fn text(&self) -> String {
        fs::read_to_string(self.ledger()).unwrap_or_default()
    }

    fn open(&self) -> Result<Writer, Error> {
        Writer::open(
            &self.platform,
            &self.home,
            TABLE.lifecycle_from.map(str::to_owned),
        )
    }

    fn rewrite_keeping_the_time(&self, text: &str) {
        let modified = fs::metadata(self.ledger())
            .and_then(|metadata| metadata.modified())
            .expect("the ledger's time");
        fs::write(self.ledger(), text).expect("the rewritten ledger");
        File::options()
            .write(true)
            .open(self.ledger())
            .and_then(|file| file.set_modified(modified))
            .expect("the time put back");
    }

    fn name_machine(&self, name: &str) {
        let config = self.platform.config_dir();
        fs::create_dir_all(&config).expect("the config directory");
        fs::write(config.join("machine"), format!("{name}\n")).expect("the machine");
    }

    fn fence(&self, text: &str) -> PathBuf {
        self.state("fenced", text.as_bytes())
    }

    fn probe(&self, lease: &Lease) {
        self.probe_of(Some("c1"), Some(lease.clone()));
    }

    fn probe_of(&self, tip: Option<&str>, lease: Option<Lease>) {
        let probe = Probe {
            checked_at: "2026-12-01T09:30:00Z".to_owned(),
            reachable: true,
            tip: tip.map(str::to_owned),
            lease,
            unchanged_seconds: 0,
        };
        self.state(
            PROBE,
            &serde_json::to_vec(&probe).expect("the probe's bytes"),
        );
    }

    fn record(&self, holder: &str, state: State) {
        let record = LocalLease {
            commit: "c1".to_owned(),
            holder: Some(holder.to_owned()),
            epoch: 3,
            state,
            taken_at: Some("2026-12-01T09:00:00Z".to_owned()),
            written_at: "2026-12-01T09:00:00Z".to_owned(),
        };
        self.state(
            RECORD,
            &serde_json::to_vec(&record).expect("the record's bytes"),
        );
    }

    fn state(&self, name: &str, bytes: &[u8]) -> PathBuf {
        let state = self.platform.state_dir();
        fs::create_dir_all(&state).expect("the state directory");
        let path = state.join(name);
        fs::write(&path, bytes).expect("the state file");
        path
    }

    fn two_lines_then_one(&self) -> (String, String) {
        let mut writer = self.open().expect("the writer");
        writer
            .append(&self.platform, &request("team-run-approved", RAN, None))
            .expect("the first line");
        let one = self.text();
        writer
            .append(&self.platform, &request("team-merge", QUEUED, None))
            .expect("the second line");
        let two = self.text();
        fs::write(self.ledger(), &one).expect("the shorter ledger");
        (one, two)
    }
}

fn held(holder: &str, anchor: Anchor) -> Lease {
    Lease {
        holder: Some(holder.to_owned()),
        epoch: 3,
        state: State::Held,
        anchor: Some(anchor),
        ..Lease::released()
    }
}

fn typed(writer: &str, event: &str) -> NewEvent {
    ledger::read(event, writer).expect("an event the contract takes")
}

fn request(writer: &str, event: &str, key: Option<&str>) -> Request {
    Request {
        writer: writer.to_owned(),
        event: typed(writer, event),
        wait: Some(Duration::from_secs(5)),
        key: key.map(str::to_owned),
    }
}

fn report_done(task: &str, id: &str) -> String {
    format!(
        r#"{{"ts":"2026-12-01T00:00:02Z","task":"{task}","event":"done","role":"builder","session":"s1","report_id":"{id}","report_kind":"review-ready","report_session":"s1","report":"review-ready abcdef1"}}"#
    )
}

fn by_teamd(events: &[String], key: Option<&str>) -> Batch {
    Batch {
        writer: "teamd".to_owned(),
        events: events.iter().map(|event| typed("teamd", event)).collect(),
        wait: Some(Duration::from_secs(5)),
        key: key.map(str::to_owned),
    }
}

fn ledger_reads_since(home: &Home, seen: usize) -> Vec<Option<u64>> {
    home.platform
        .operations()
        .into_iter()
        .skip(seen)
        .filter_map(|operation| {
            if let Operation::ReadFrom { path, from } = operation {
                (path == home.ledger()).then_some(Some(from))
            } else if let Operation::Read { path } = operation {
                (path == home.ledger()).then_some(None)
            } else {
                None
            }
        })
        .collect()
}

fn assert_folded_as_a_full_replay(home: &Home, writer: &Writer) {
    let text = home.text();
    let full = replay::replay(text.as_bytes()).expect("the full replay");
    assert_eq!(writer.replay().report, full.report);
    assert_eq!(writer.replay().prev, chain::prev(text.as_bytes()));
    assert_eq!(
        writer.replay().effects.keys().collect::<Vec<_>>(),
        full.effects.keys().collect::<Vec<_>>()
    );
    assert!(chain::verify(text.as_bytes()).is_empty());
}

#[test]
fn each_append_is_written_once_and_folded_in_as_a_full_replay_would() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    assert_eq!(writer.replay().chain_head(), None);
    let first = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the first append");
    assert!(!first.already);
    assert_eq!(first.appended.task, "T1");
    assert_eq!(first.appended.kind, "ran");
    writer
        .append(&home.platform, &request("team-merge", QUEUED, None))
        .expect("the second append");
    assert_eq!(home.text().lines().count(), 2);
    assert_eq!(writer.replay().report.total, 2);
    assert_eq!(writer.refresh(&home.platform).expect("the refresh"), None);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn a_line_from_bash_and_a_verbs_line_each_name_the_program_that_wrote_them() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-open", OPENED, None))
        .expect("the script's append");
    writer
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(&[report_done("T1", "r-1")], None),
            &|| false,
        )
        .expect("the verb's append");
    let written: Vec<(Value, Value)> = home
        .text()
        .lines()
        .map(|line| {
            let line: Value = serde_json::from_str(line).expect("a line");
            (line["writer"].clone(), line["v"].clone())
        })
        .collect();
    assert_eq!(
        written,
        [
            (json!("team-open"), json!(CURRENT_VERSION)),
            (json!("teamd"), json!(CURRENT_VERSION))
        ]
    );
}

#[test]
fn the_mark_moves_with_an_append_and_stays_through_a_refused_one() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let empty = writer.mark();
    assert_eq!(
        empty,
        Mark {
            lines: 0,
            chain_head: chain::prev(b""),
            unextended: false,
            replays: 1,
        }
    );
    writer
        .append(
            &home.platform,
            &Request {
                writer: "team-run-approved".to_owned(),
                ..request("team-merge", QUEUED, None)
            },
        )
        .expect_err("an event of another writer's");
    assert_eq!(writer.mark(), empty);
    writer
        .append(
            &home.platform,
            &request("team-run-approved", RAN, Some("k-1")),
        )
        .expect("the append");
    let appended = writer.mark();
    assert_eq!(appended.lines, 1);
    assert_eq!(appended.chain_head, chain::prev(home.text().as_bytes()));
    writer
        .append(&home.platform, &request("team-merge", QUEUED, Some("k-1")))
        .expect("the keyed append");
    assert_eq!(writer.mark(), appended);
}

#[test]
fn the_mark_names_a_ledger_that_does_not_extend_the_anchor() {
    let home = Home::new();
    home.name_machine("box-1");
    let (_, two) = home.two_lines_then_one();
    home.record("box-1", State::Held);
    home.probe(&held("box-1", Anchor::of(two.as_bytes())));
    let writer = home.open().expect("the writer");
    assert!(writer.mark().unextended);
}

#[test]
fn an_append_that_changes_no_effect_leaves_the_effects_shared() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let before = writer.replay().clone();
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the append");
    assert!(Arc::ptr_eq(&before.effects, &writer.replay().effects));
    assert!(Arc::ptr_eq(&before.sessions, &writer.replay().sessions));
    assert!(Arc::ptr_eq(&before.notices, &writer.replay().notices));
    assert!(Arc::ptr_eq(&before.words, &writer.replay().words));
}

#[test]
fn an_append_naming_a_message_by_its_bare_id_reads_no_whole_ledger_after_its_write() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-merge", MERGED, None))
        .expect("the append");
    assert!(
        home.text()
            .contains(r#""message":{"door":"discord","id":"22"}"#)
    );
    let operations = home.platform.operations();
    let written = operations
        .iter()
        .position(|operation| matches!(operation, Operation::AppendLines { .. }))
        .expect("the write");
    assert_eq!(
        operations[written..]
            .iter()
            .filter(|operation| matches!(operation, Operation::Read { .. }))
            .collect::<Vec<_>>(),
        Vec::<&Operation>::new()
    );
    assert_eq!(writer.refresh(&home.platform).expect("the refresh"), None);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn a_key_already_held_answers_already_and_writes_nothing() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let first = writer
        .append(
            &home.platform,
            &request("team-run-approved", RAN, Some("k-1")),
        )
        .expect("the first append");
    let written = home.text();
    let again = writer
        .append(&home.platform, &request("team-merge", QUEUED, Some("k-1")))
        .expect("the keyed append");
    assert!(again.already);
    assert_eq!(again.appended, first.appended);
    assert_eq!(home.text(), written);
}

#[test]
fn a_batch_lands_under_its_one_key_and_a_retry_appends_none_of_it_twice() {
    let home = Home::new();
    let opened = ["T2", "T3", "T4"].map(|task| OPENED.replace("T1", task) + "\n");
    fs::write(home.ledger(), opened.concat()).expect("the ledger");
    let mut writer = home.open().expect("the writer");
    let events = [
        QUEUED,
        &QUEUED.replace("T2", "T3"),
        &QUEUED.replace("T2", "T4"),
    ]
    .map(|event| event.replace("\"head\":\"abc\"", "\"head\":\"abc\",\"report_id\":\"r-9\""));
    let batch = Batch {
        writer: "team-merge".to_owned(),
        events: events.map(|event| typed("team-merge", &event)).to_vec(),
        wait: Some(Duration::from_secs(5)),
        key: Some("r-9".to_owned()),
    };
    let first = writer
        .append_all_unless_gone(&home.platform, &batch, &|| false)
        .expect("the batch");
    assert!(!first.already);
    assert_eq!(
        first
            .appended
            .iter()
            .map(|appended| appended.task.as_str())
            .collect::<Vec<_>>(),
        vec!["T2", "T3", "T4"]
    );
    assert_eq!(home.text().lines().count(), 6);
    assert_eq!(writer.refresh(&home.platform).expect("the refresh"), None);
    assert_folded_as_a_full_replay(&home, &writer);
    let again = writer
        .append_all_unless_gone(&home.platform, &batch, &|| false)
        .expect("the retry");
    assert!(again.already);
    assert_eq!(again.appended, vec![first.appended[0].clone()]);
    assert_eq!(home.text().lines().count(), 6);
    let mut restarted = home.open().expect("the writer after a restart");
    let after_restart = restarted
        .append_all_unless_gone(&home.platform, &batch, &|| false)
        .expect("the retry after a restart");
    assert!(after_restart.already);
    assert_eq!(home.text().lines().count(), 6);
}

#[test]
fn a_batch_one_event_of_which_is_refused_appends_nothing_and_holds_no_key() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let batch = Batch {
        writer: "team-merge".to_owned(),
        events: vec![typed("team-merge", QUEUED), typed("team-run-approved", RAN)],
        wait: Some(Duration::from_secs(5)),
        key: Some("r-8".to_owned()),
    };
    let refused = writer
        .append_all_unless_gone(&home.platform, &batch, &|| false)
        .expect_err("the batch is refused");
    assert_eq!(refused.class, Class::Refused);
    assert_eq!(home.text(), "");
    assert!(!writer.replay().keys.contains_key("r-8"));
}

#[test]
fn a_caller_gone_while_the_lock_is_held_elsewhere_appends_nothing() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let held = team_platform::lock::exclusive(&ledger::lock_path(&home.home), None)
        .expect("the ledger's lock");
    let gone = Arc::new(AtomicBool::new(false));
    let hang_up = {
        let gone = Arc::clone(&gone);
        thread::spawn(move || {
            thread::sleep(Duration::from_millis(200));
            gone.store(true, Ordering::SeqCst);
        })
    };
    let started = Instant::now();
    let error = writer
        .append_unless_gone(
            &home.platform,
            &request("team-run-approved", RAN, None),
            &|| gone.load(Ordering::SeqCst),
        )
        .expect_err("a caller gone");
    hang_up.join().expect("the hang-up");
    assert_eq!(error.reason, Reason::from(LedgerReason::CallerGone));
    assert!(started.elapsed() < Duration::from_secs(5));
    drop(held);
    assert_eq!(home.text(), "");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the next append");
    assert_eq!(home.text().lines().count(), 1);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn a_caller_gone_before_the_append_starts_appends_nothing() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let error = writer
        .append_unless_gone(
            &home.platform,
            &request("team-run-approved", RAN, None),
            &|| true,
        )
        .expect_err("a caller gone");
    assert_eq!(error.reason, Reason::from(LedgerReason::CallerGone));
    assert_eq!(home.text(), "");
}

#[test]
fn a_caller_gone_while_the_lock_is_taken_appends_nothing() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let asked = Cell::new(0);
    let gone = || {
        asked.set(asked.get() + 1);
        asked.get() > 1
    };
    let error = writer
        .append_unless_gone(
            &home.platform,
            &request("team-run-approved", RAN, None),
            &gone,
        )
        .expect_err("a caller gone");
    assert_eq!(error.reason, Reason::from(LedgerReason::CallerGone));
    assert_eq!(asked.get(), 2);
    assert_eq!(home.text(), "");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the lock was let go");
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn a_report_whose_event_the_lifecycle_forbids_is_refused_and_appends_nothing() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let refused = writer
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(&[report_done("T1", "r-1")], Some("r-1")),
            &|| false,
        )
        .expect_err("a done on a task never opened");
    assert_eq!(refused.class, Class::Refused);
    assert!(
        refused.to_string().contains("T1 is not opened"),
        "{refused}"
    );
    assert_eq!(home.text(), "");
    assert!(!writer.replay().keys.contains_key("r-1"));
}

#[test]
fn a_report_of_two_lines_one_on_a_closed_task_appends_neither() {
    let home = Home::new();
    let before = format!("{OPENED}\n{CLOSED}\n");
    fs::write(home.ledger(), &before).expect("the ledger");
    let mut writer = home.open().expect("the writer");
    let refused = writer
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(
                &[report_done("T1", "r-1"), report_done("T2", "r-1")],
                Some("r-1"),
            ),
            &|| false,
        )
        .expect_err("a done on a closed task");
    assert_eq!(refused.class, Class::Refused);
    assert!(
        refused
            .to_string()
            .contains("T2 is closed, and a closed task takes no done"),
        "{refused}"
    );
    assert_eq!(home.text(), before);
    writer
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(&[report_done("T1", "r-1")], Some("r-1")),
            &|| false,
        )
        .expect("the open task's report");
    assert_eq!(home.text().lines().count(), 3);
}

#[test]
fn teamds_lines_with_no_report_id_still_append_on_a_closed_task() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{CLOSED}\n")).expect("the ledger");
    let mut writer = home.open().expect("the writer");
    let claimed = r#"{"ts":"2026-12-01T00:00:02Z","task":"T2","event":"effect-claimed","effect":"door-post","target":"500","key":"k-1"}"#;
    let settled = r#"{"ts":"2026-12-01T00:00:03Z","task":"T2","event":"effect-settled","effect":"door-post","target":"500","key":"k-1","outcome":"done"}"#;
    for event in [claimed, settled] {
        let answer = writer
            .append(&home.platform, &request("teamd", event, None))
            .expect("teamd's own line");
        assert_eq!(answer.appended.warnings, Vec::<String>::new());
    }
    assert_eq!(home.text().lines().count(), 3);
}

#[test]
fn a_task_whose_only_line_names_no_event_is_refused_as_one_the_ledger_knows() {
    let home = Home::new();
    let before = "{\"ts\":\"2026-12-01T00:00:00Z\",\"task\":\"T2\"}\n";
    fs::write(home.ledger(), before).expect("the ledger");
    let mut writer = home.open().expect("the writer");
    let done = r#"{"ts":"2026-12-01T00:00:02Z","task":"T2","event":"done","role":"builder","session":"s1"}"#;
    let refused = writer
        .append(&home.platform, &request("team-log", done, None))
        .expect_err("a done on a task never opened");
    assert!(
        refused
            .to_string()
            .contains("it takes only conversation, opened and closed before its opened, not done"),
        "{refused}"
    );
    assert_eq!(home.text(), before);
}

#[test]
fn a_report_id_in_the_ledger_at_start_is_a_key_already_held() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{REPORTED}\n")).expect("the ledger");
    let mut writer = home.open().expect("the writer");
    let answer = writer
        .append(&home.platform, &request("team-merge", QUEUED, Some("r-1")))
        .expect("the keyed append");
    assert!(answer.already);
    assert_eq!(
        answer.appended,
        Appended {
            push: answer.appended.push,
            inbox: answer.appended.inbox,
            task: "T1".to_owned(),
            kind: "conversation".to_owned(),
            warnings: Vec::new(),
        }
    );
    assert_eq!(home.text(), format!("{REPORTED}\n"));
}

#[test]
fn a_word_held_under_its_act_key_answers_already_and_appends_nothing_on_a_fresh_writer_too() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{OPENED}\n")).expect("the ledger");
    let key = "merge-default-restored/T1/1001/0123456789ab";
    let word = format!(
        r#"{{"ts":"2026-12-01T00:00:02Z","task":"T1","event":"merge-default-restored","scope":"task","message":{{"door":"discord","id":"1001"}},"channel":{{"door":"discord","id":"1002"}},"act_key":"{key}"}}"#
    );
    let mut writer = home.open().expect("the writer");
    let first = writer
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(std::slice::from_ref(&word), Some(key)),
            &|| false,
        )
        .expect("the word");
    assert!(!first.already);
    let written = home.text();
    assert_eq!(written.lines().count(), 2);
    let retry = word.replace("00:00:02Z", "00:00:09Z");
    let again = writer
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(std::slice::from_ref(&retry), Some(key)),
            &|| false,
        )
        .expect("the retry");
    assert!(again.already);
    assert_eq!(again.appended, first.appended);
    assert_eq!(home.text(), written);
    let mut fresh = home
        .open()
        .expect("a writer opened fresh on the same ledger");
    let after = fresh
        .append_all_unless_gone(
            &home.platform,
            &by_teamd(std::slice::from_ref(&retry), Some(key)),
            &|| false,
        )
        .expect("the retry on the fresh writer");
    assert!(after.already);
    assert_eq!(after.appended, first.appended);
    assert_eq!(home.text(), written);
}

#[test]
fn a_done_line_s_report_text_is_no_key() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{REPORT_TEXT}\n")).expect("the ledger");
    let mut writer = home.open().expect("the writer");
    let answer = writer
        .append(&home.platform, &request("team-merge", QUEUED, Some("r-2")))
        .expect("the keyed append");
    assert!(!answer.already);
    assert_eq!(home.text().lines().count(), 2);
}

#[test]
fn an_append_from_outside_between_two_of_the_writers_is_replayed_first() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let mut outside = home.open().expect("the outside writer");
    let keyed = request("team-run-approved", RAN, Some("k-1"));
    let first = writer
        .append(&home.platform, &keyed)
        .expect("the writer's first append");
    outside
        .append(&home.platform, &request("team-merge", QUEUED, None))
        .expect("the outside append");
    assert_eq!(
        writer.refresh(&home.platform).expect("the refresh"),
        Some(Replayed {
            lines: 2,
            cause: Cause::Outside
        })
    );
    let retried = writer.append(&home.platform, &keyed).expect("the retry");
    assert!(retried.already);
    assert_eq!(retried.appended, first.appended);
    assert_eq!(writer.refresh(&home.platform).expect("the refresh"), None);
    outside
        .append(&home.platform, &request("team-merge", QUEUED, None))
        .expect("a second outside append");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the writer's second append");
    assert_eq!(home.text().lines().count(), 4);
    assert_eq!(writer.replay().report.total, 4);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn an_append_from_outside_costs_a_reading_of_its_own_bytes_and_not_of_the_ledger() {
    let home = Home::new();
    let others = FakePlatform::new(home._root.path()).expect("another program's platform");
    let mut outside = Writer::open(&others, &home.home, None).expect("the outside writer");
    let queued = request("team-merge", QUEUED, None);
    for _ in 0..40 {
        outside.append(&others, &queued).expect("an early append");
    }
    let mut writer = home.open().expect("the writer");
    let held = writer.held();
    for appended in 1..=20 {
        let before = home.text();
        let last_line = before.trim_end().rfind('\n').map_or(0, |at| at + 1);
        let seen = home.platform.operations().len();
        outside.append(&others, &queued).expect("an outside append");
        assert!(
            writer
                .refresh(&home.platform)
                .expect("the refresh")
                .is_some()
        );
        assert_eq!(ledger_reads_since(&home, seen), [Some(last_line as u64)]);
        let text = held.look(&home.platform).expect("the held ledger");
        let events = ledger::task_events(&text, "T2").expect("the task's events");
        assert_eq!(events.len(), 40 + appended);
        assert_eq!(ledger_reads_since(&home, seen).len(), 1);
    }
    assert_eq!(writer.mark().replays, 1);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn a_line_rewritten_before_an_append_from_outside_is_found_by_comparing_the_held_copy() {
    let home = Home::new();
    let others = FakePlatform::new(home._root.path()).expect("another program's platform");
    let mut outside = Writer::open(&others, &home.home, None).expect("the outside writer");
    let mut writer = home.open().expect("the writer");
    for (by, event) in [("team-run-approved", RAN), ("team-merge", QUEUED)] {
        writer
            .append(&home.platform, &request(by, event, None))
            .expect("an append");
    }
    let held = writer.held();
    let seen = home.platform.operations().len();
    assert!(!held.forget_if_rewritten(&home.platform).expect("compared"));
    assert_eq!(ledger_reads_since(&home, seen), []);

    outside
        .append(&others, &request("team-merge", QUEUED, None))
        .expect("an outside append");
    let grown = writer.refresh(&home.platform).expect("the refresh");
    assert!(grown.is_some());
    assert!(!held.forget_if_rewritten(&home.platform).expect("compared"));
    let seen = home.platform.operations().len();
    assert!(!held.forget_if_rewritten(&home.platform).expect("compared"));
    assert_eq!(ledger_reads_since(&home, seen), []);

    fs::write(home.ledger(), home.text().replace("\"a1\"", "\"b1\"")).expect("the rewrite");
    outside
        .append(&others, &request("team-merge", QUEUED, None))
        .expect("an append after the rewrite");
    writer.refresh(&home.platform).expect("the refresh");
    assert!(held.forget_if_rewritten(&home.platform).expect("compared"));
    writer.refresh(&home.platform).expect("the whole refresh");
    let full = replay::replay(home.text().as_bytes()).expect("the full replay");
    assert_eq!(writer.replay().report, full.report);
    let text = held.look(&home.platform).expect("the held ledger");
    assert!(
        text.all()
            .map(|(_, line)| line)
            .eq(chain::lines(home.text().as_bytes()))
    );
}

#[test]
fn a_last_line_rewritten_at_the_same_length_and_time_is_replayed_before_the_append() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the first append");
    let rewritten = home.text().replace("\"a1\"", "\"b1\"");
    home.rewrite_keeping_the_time(&rewritten);
    assert_eq!(writer.refresh(&home.platform).expect("the refresh"), None);
    writer
        .append(&home.platform, &request("team-merge", QUEUED, None))
        .expect("the append after the rewrite");
    assert!(home.text().starts_with(&rewritten));
    assert_eq!(home.text().lines().count(), 2);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn a_torn_or_newer_last_line_the_file_state_does_not_show_is_refused_from_the_tail() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the first append");
    let written = home.text();
    let torn = format!("{} ", written.trim_end());
    let newer = written.replace(
        &format!("\"v\":{CURRENT_VERSION}"),
        &format!("\"v\":{}", CURRENT_VERSION + 1),
    );
    assert_ne!(newer, written);
    for (rewritten, class) in [(torn, Class::Bug), (newer, Class::Unavailable)] {
        home.rewrite_keeping_the_time(&rewritten);
        assert_eq!(writer.refresh(&home.platform).expect("the refresh"), None);
        let error = writer
            .append(&home.platform, &request("team-merge", QUEUED, None))
            .expect_err("an unreadable last line");
        assert_eq!(error.class, class);
        assert_eq!(home.text(), rewritten);
    }
}

#[test]
fn a_caller_gone_while_the_ledger_is_replayed_appends_nothing() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let mut outside = home.open().expect("the outside writer");
    outside
        .append(&home.platform, &request("team-merge", QUEUED, None))
        .expect("the outside append");
    let before = home.text();
    let seen = home.platform.operations().len();
    let replayed = || !ledger_reads_since(&home, seen).is_empty();
    let error = writer
        .append_unless_gone(
            &home.platform,
            &request("team-run-approved", RAN, None),
            &replayed,
        )
        .expect_err("a caller gone");
    assert_eq!(error.reason, Reason::from(LedgerReason::CallerGone));
    assert_eq!(home.text(), before);
}

#[test]
fn two_writers_appending_at_once_lose_nothing_and_keep_one_chain() {
    let home = Home::new();
    let mut first = home.open().expect("the first writer");
    let mut second = home.open().expect("the second writer");
    let ids = |task: &'static str| (0..25).map(move |turn| format!("{task}-{turn}"));
    thread::scope(|scope| {
        for (task, writer) in [("T1", &mut first), ("T2", &mut second)] {
            let platform = &home.platform;
            scope.spawn(move || {
                for id in ids(task) {
                    let event = format!(
                        r#"{{"ts":"2026-12-01T00:00:00Z","task":"{task}","event":"ran","id":"{id}","exit":0}}"#
                    );
                    writer
                        .append(platform, &request("team-run-approved", &event, None))
                        .expect("an append");
                }
            });
        }
    });
    let text = home.text();
    assert_eq!(text.lines().count(), 50);
    for id in ids("T1").chain(ids("T2")) {
        let field = format!(r#""id":"{id}""#);
        assert_eq!(
            text.lines().filter(|line| line.contains(&field)).count(),
            1,
            "{id}"
        );
    }
    assert!(chain::verify(text.as_bytes()).is_empty());
    for writer in [&mut first, &mut second] {
        writer.refresh(&home.platform).expect("the refresh");
        assert_folded_as_a_full_replay(&home, writer);
    }
}

#[test]
fn a_ledger_replaced_by_one_of_the_same_length_is_replayed() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the append");
    let other = home.home.join("other.jsonl");
    fs::write(&other, home.text().replace("\"a1\"", "\"b1\"")).expect("the other ledger");
    fs::rename(&other, home.ledger()).expect("the replacement");
    assert_eq!(
        writer.refresh(&home.platform).expect("the refresh"),
        Some(Replayed {
            lines: 1,
            cause: Cause::Outside
        })
    );
}

#[test]
fn a_fenced_machine_appends_nothing_with_the_fences_words() {
    let home = Home::new();
    home.name_machine("box-1");
    let mut writer = home.open().expect("the writer");
    home.fence(r#"{"since":"2026-12-01T09:30:00Z","holder":"box-2","epoch":4}"#);
    assert_eq!(
        fenced(&home.platform).expect("the fence"),
        Some(Fenced {
            since: "2026-12-01T09:30:00Z".to_owned()
        })
    );
    let error = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("fenced");
    assert_eq!(error.class, Class::Refused);
    assert_eq!(
        error.to_string(),
        "box-1 is fenced since 2026-12-01T09:30:00Z: teamd appends nothing until a take clears the fence"
    );
    assert_eq!(home.text(), "");
}

#[test]
fn a_fence_with_no_since_is_dated_from_its_modification_time() {
    let home = Home::new();
    let path = home.fence("not json\n");
    let at = SystemTime::UNIX_EPOCH + Duration::from_secs(1_764_581_696);
    File::options()
        .write(true)
        .open(&path)
        .and_then(|file| file.set_modified(at))
        .expect("the fence's time");
    assert_eq!(
        fenced(&home.platform).expect("the fence"),
        Some(Fenced {
            since: "2025-12-01T09:34:56Z".to_owned()
        })
    );
    assert!(
        home.platform
            .operations()
            .contains(&Operation::FileState { path })
    );
    let mut writer = home.open().expect("the writer");
    let error = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("fenced");
    assert_eq!(
        error.reason,
        Reason::from(LeaseReason::MachineFenced {
            machine: "this machine".to_owned(),
            since: "2025-12-01T09:34:56Z".to_owned()
        })
    );
}

#[test]
fn a_fence_whose_state_cannot_be_read_refuses_as_unavailable() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    home.platform.fail_next_file_state();
    let error = fenced(&home.platform).expect_err("the mark's state is unread");
    assert_eq!(
        (error.class, error.reason.id()),
        (Class::Unavailable, "path_unavailable")
    );
    home.platform.fail_next_file_state();
    let error = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("never read as unfenced");
    assert_eq!(
        (error.class, error.reason.id()),
        (Class::Unavailable, "path_unavailable")
    );
    assert_eq!(home.text(), "");
}

fn assert_unread(refused: &Error, expected: &Path) {
    assert_eq!(refused.class, Class::Unavailable);
    assert!(
        matches!(
            &refused.reason,
            Reason::Platform(PlatformReason::PathUnavailable {
                action: FileAction::Read,
                path,
                ..
            }) if path == expected
        ),
        "the refusal names the path: {refused}"
    );
}

#[test]
fn a_fence_mark_that_is_a_link_to_nothing_refuses_as_unavailable() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let state = home.platform.state_dir();
    fs::create_dir_all(&state).expect("the state directory");
    let mark = state.join("fenced");
    symlink(state.join("gone"), &mark).expect("a link to nothing");
    let refused = fenced(&home.platform).expect_err("never read as no fence");
    assert_unread(&refused, &mark);
    let refused = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("never read as unfenced");
    assert_unread(&refused, &mark);
    assert_eq!(home.text(), "");
}

#[test]
fn a_ledger_that_is_a_link_to_nothing_refuses_as_unavailable() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    let gone = home.home.join("gone");
    symlink(&gone, home.ledger()).expect("a link to nothing");
    let refused = home.open().expect_err("never read as an empty ledger");
    assert_unread(&refused, &home.ledger());
    let refused = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("never read as an empty ledger");
    assert_unread(&refused, &home.ledger());
    assert!(!gone.exists(), "nothing is written through the link");
}

#[test]
fn an_unfenced_machine_has_no_fence() {
    let home = Home::new();
    assert_eq!(fenced(&home.platform).expect("no fence"), None);
}

#[test]
fn a_torn_or_newer_ledger_refuses_to_open_with_the_appends_words() {
    let home = Home::new();
    fs::write(home.ledger(), format!("{RAN}\n{{\"ts\":")).expect("a torn ledger");
    let torn = home.open().expect_err("torn");
    assert_eq!(torn.class, Class::Bug);
    assert_eq!(torn.exit_code(), 70);
    let newer = format!(
        "{RAN}\n{{\"ts\":\"2026-12-01T00:00:01Z\",\"task\":\"T1\",\"event\":\"conversation\",\"v\":{}}}\n",
        CURRENT_VERSION + 1
    );
    fs::write(home.ledger(), newer).expect("a newer ledger");
    let newer = home.open().expect_err("newer");
    assert_eq!(newer.class, Class::Unavailable);
    assert_eq!(newer.exit_code(), 75);
}

#[test]
fn a_holder_whose_ledger_does_not_extend_the_anchor_appends_nothing_with_the_takes_words() {
    let home = Home::new();
    home.name_machine("box-1");
    let (one, two) = home.two_lines_then_one();
    let anchor = Anchor::of(two.as_bytes());
    home.record("box-1", State::Held);
    home.probe(&held("box-1", anchor.clone()));
    let mut writer = home.open().expect("the writer");
    let unextended = Unextended {
        anchor: anchor.clone(),
        ledger: Anchor::of(one.as_bytes()),
    };
    assert_eq!(writer.unextended(), Some(&unextended));
    let error = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("not extending");
    assert_eq!(error.class, Class::Refused);
    assert_eq!(
        error.reason,
        Reason::from(LeaseReason::LedgerNotExtending {
            anchor: unextended.anchor.clone(),
            ledger: unextended.ledger.clone(),
            stealing: false,
        })
    );
    assert_eq!(
        error.to_string(),
        format!(
            "the team home's ledger does not extend the lease's anchor (line 2, head {}): it has 1 lines, the last with head {}; pull the team home, or pass it with team lease take --accept-ledger on Daniel's terminal",
            &anchor.head[..12],
            &unextended.ledger.head[..12]
        )
    );
    assert_eq!(home.text(), one);
}

#[test]
fn a_ledger_rewritten_below_the_anchor_after_an_append_refuses_the_next_one() {
    let home = Home::new();
    home.name_machine("box-1");
    let (one, two) = home.two_lines_then_one();
    let anchor = Anchor::of(two.as_bytes());
    fs::write(home.ledger(), &two).expect("the whole ledger");
    home.record("box-1", State::Held);
    home.probe(&held("box-1", anchor.clone()));
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("an append on a ledger that extends the anchor");
    assert_eq!(writer.unextended(), None);

    fs::write(home.ledger(), &one).expect("the ledger cut below the anchor");
    let error = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("not extending");
    let unextended = Unextended {
        anchor: anchor.clone(),
        ledger: Anchor::of(one.as_bytes()),
    };
    assert_eq!(
        error.reason,
        Reason::from(LeaseReason::LedgerNotExtending {
            anchor,
            ledger: unextended.ledger.clone(),
            stealing: false,
        })
    );
    assert_eq!(writer.unextended(), Some(&unextended));
    assert_eq!(home.text(), one);
}

#[test]
fn an_anchor_check_that_could_not_read_the_ledger_is_made_again_on_the_next_append() {
    let home = Home::new();
    home.name_machine("box-1");
    let (one, two) = home.two_lines_then_one();
    let anchor = Anchor::of(two.as_bytes());
    fs::write(home.ledger(), &two).expect("the whole ledger");
    home.record("box-1", State::Held);
    home.probe(&held("box-1", anchor.clone()));
    let mut writer = home.open().expect("the writer");

    fs::write(home.ledger(), &one).expect("the ledger cut below the anchor");
    home.platform.fail_next_read(&home.ledger());
    let unread = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("the ledger cannot be read");
    assert_eq!(unread.class, Class::Unavailable);

    let error = writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("not extending");
    assert_eq!(
        error.reason,
        Reason::from(LeaseReason::LedgerNotExtending {
            anchor,
            ledger: Anchor::of(one.as_bytes()),
            stealing: false,
        })
    );
    assert_eq!(home.text(), one);
}

#[test]
fn a_ledger_pulled_to_extend_the_anchor_lets_appends_pass() {
    let home = Home::new();
    home.name_machine("box-1");
    let (_, two) = home.two_lines_then_one();
    home.record("box-1", State::Held);
    home.probe(&held("box-1", Anchor::of(two.as_bytes())));
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("not extending");
    fs::write(home.ledger(), &two).expect("the pulled ledger");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the append");
    assert_eq!(home.text().lines().count(), 3);
    assert_eq!(writer.unextended(), None);
    assert_folded_as_a_full_replay(&home, &writer);
}

#[test]
fn an_accept_ledger_take_that_re_anchors_lets_appends_pass() {
    let home = Home::new();
    home.name_machine("box-1");
    let (one, two) = home.two_lines_then_one();
    home.record("box-1", State::Held);
    home.probe(&held("box-1", Anchor::of(two.as_bytes())));
    let mut writer = home.open().expect("the writer");
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect_err("not extending");
    home.probe(&held("box-1", Anchor::of(one.as_bytes())));
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .expect("the append");
    assert_eq!(home.text().lines().count(), 2);
    assert_eq!(writer.unextended(), None);
}

fn ran(home: &Home, writer: &mut Writer) -> Result<(), Error> {
    writer
        .append(&home.platform, &request("team-run-approved", RAN, None))
        .map(|_| ())
}

#[test]
fn a_machine_whose_record_does_not_say_it_holds_appends_nothing_and_says_why() {
    type Arrange = fn(&Home);
    let rows: [(Arrange, &str, NotHolding); 6] = [
        (
            |home| home.record("box-2", State::Held),
            "box-1",
            NotHolding::Elsewhere {
                holder: "box-2".to_owned(),
            },
        ),
        (
            |home| home.record("box-1", State::Released),
            "box-1",
            NotHolding::Released,
        ),
        (
            |home| {
                home.state(RECORD, b"not json");
            },
            "box-1",
            NotHolding::Unreadable(PathBuf::from(RECORD)),
        ),
        (
            |home| {
                fs::create_dir_all(home.platform.state_dir().join(RECORD)).expect("a directory");
            },
            "box-1",
            NotHolding::Unreadable(PathBuf::from(RECORD)),
        ),
        (|_| {}, "box-1", NotHolding::NeverTaken),
        (
            |home| {
                home.record("box-1", State::Held);
                fs::remove_file(home.platform.config_dir().join("machine")).expect("no name");
            },
            "this machine",
            NotHolding::Unnamed,
        ),
    ];
    for (arrange, machine, why) in rows {
        let home = Home::new();
        home.name_machine("box-1");
        let (one, _) = home.two_lines_then_one();
        home.probe(&held("box-1", Anchor::of(one.as_bytes())));
        let mut writer = home.open().expect("the writer");
        arrange(&home);
        let why = match why {
            NotHolding::Unreadable(name) => {
                NotHolding::Unreadable(home.platform.state_dir().join(name))
            }
            why @ (NotHolding::Elsewhere { .. }
            | NotHolding::Released
            | NotHolding::Unnamed
            | NotHolding::NeverTaken) => why,
        };
        assert_eq!(
            ran(&home, &mut writer),
            Err(Error::from(LeaseReason::AppendWithoutLease {
                machine: machine.to_owned(),
                why,
            }))
        );
        assert_eq!(home.text(), one);
    }
}

#[test]
fn a_home_where_no_lease_is_known_appends() {
    let home = Home::new();
    let mut writer = home.open().expect("the writer");
    ran(&home, &mut writer).expect("neither record nor probe");
    home.probe_of(None, Some(Lease::released()));
    ran(&home, &mut writer).expect("a probe of an origin with no lease branch");
    assert_eq!(home.text().lines().count(), 2);
}

#[test]
fn a_probe_that_cannot_be_read_refuses_an_append_only_where_there_is_no_record() {
    let home = Home::new();
    home.name_machine("box-1");
    let mut writer = home.open().expect("the writer");
    let probe = home.state(PROBE, b"not json");
    assert_eq!(
        ran(&home, &mut writer),
        Err(Error::from(LeaseReason::AppendWithoutLease {
            machine: "box-1".to_owned(),
            why: NotHolding::Unreadable(probe),
        }))
    );
    home.record("box-1", State::Held);
    ran(&home, &mut writer).expect("the record says it holds");
}

#[test]
fn a_held_record_with_no_probe_appends() {
    let home = Home::new();
    home.name_machine("box-1");
    home.record("box-1", State::Held);
    let mut writer = home.open().expect("the writer");
    ran(&home, &mut writer).expect("the append");
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn a_damaged_lease_record_refuses_an_append_and_a_take_lets_it_pass() {
    let home = Home::new();
    home.name_machine("box-1");
    let mut writer = home.open().expect("the writer");
    let record = home.state(RECORD, b"{\"holder\":");
    let refused = ran(&home, &mut writer).expect_err("a damaged record");
    assert_eq!(
        refused.reason,
        Reason::from(LeaseReason::AppendWithoutLease {
            machine: "box-1".to_owned(),
            why: NotHolding::Unreadable(record),
        })
    );
    assert_eq!(home.text(), "");
    let vcs = FakeVcs::new(ScriptedGithub {
        capabilities: Default::default(),
        prs: Vec::new(),
        reachable: true,
        rate_limit: RateLimit {
            limit: 5000,
            remaining: 5000,
            used: 0,
            reset: 0,
        },
        login: Login {
            name: "worker".to_owned(),
            kind: LoginKind::Worker,
        },
    });
    Leases::new(
        Ports {
            platform: &home.platform,
            vcs: &vcs,
            clock: &FakeClock::new("2026-12-01T10:00:00Z".parse().expect("a time")),
            harness: &FakeHarness::with_sessions(Vec::new()),
        },
        Place {
            home: home.home.clone(),
            machine: "box-1".to_owned(),
            code: home.home.clone(),
        },
    )
    .take()
    .expect("the take");
    ran(&home, &mut writer).expect("the append after the take");
    assert_eq!(home.text().lines().count(), 1);
}

#[test]
fn a_lease_released_while_an_append_waits_for_the_ledgers_lock_refuses_that_append() {
    let home = Home::new();
    home.name_machine("box-1");
    home.record("box-1", State::Held);
    let mut writer = home.open().expect("the writer");
    let lock = team_platform::lock::exclusive(&ledger::lock_path(&home.home), None)
        .expect("the ledger's lock");
    let held = RefCell::new(Some(lock));
    let waited = Cell::new(0);
    let release_once_it_waits = || {
        waited.set(waited.get() + 1);
        if waited.get() == 2 {
            home.record("box-1", State::Released);
            held.borrow_mut().take();
        }
        false
    };
    let refused = writer
        .append_unless_gone(
            &home.platform,
            &request("team-run-approved", RAN, None),
            &release_once_it_waits,
        )
        .expect_err("the lease went while it waited");
    assert!(held.borrow().is_none(), "the append never waited");
    assert_eq!(
        refused.reason,
        Reason::from(LeaseReason::AppendWithoutLease {
            machine: "box-1".to_owned(),
            why: NotHolding::Released,
        })
    );
    assert_eq!(home.text(), "");
}

#[test]
fn a_fenced_machine_that_released_the_lease_is_refused_with_the_fences_words() {
    let home = Home::new();
    home.name_machine("box-1");
    home.record("box-1", State::Released);
    home.fence(r#"{"since":"2026-12-01T09:30:00Z"}"#);
    let mut writer = home.open().expect("the writer");
    let refused = ran(&home, &mut writer).expect_err("fenced");
    assert_eq!(refused.reason.id(), "machine_fenced");
}

#[test]
fn a_keyed_retry_on_a_machine_that_released_the_lease_is_refused_not_answered_already() {
    let home = Home::new();
    home.name_machine("box-1");
    home.record("box-1", State::Held);
    let mut writer = home.open().expect("the writer");
    let keyed = request("team-run-approved", RAN, Some("k-1"));
    writer.append(&home.platform, &keyed).expect("the append");
    let again = writer.append(&home.platform, &keyed).expect("the retry");
    assert!(again.already);
    home.record("box-1", State::Released);
    let refused = writer
        .append(&home.platform, &keyed)
        .expect_err("the machine no longer speaks for the ledger");
    assert_eq!(refused.reason.id(), "append_without_lease");
    assert_eq!(home.text().lines().count(), 1);
}
