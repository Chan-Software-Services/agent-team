#![cfg(feature = "contract-suite")]
#![allow(
    clippy::expect_used,
    clippy::indexing_slicing,
    clippy::panic,
    reason = "the contract suite is test code, whose failed check panics"
)]

use std::fs;
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use team_model::error::{Class, HarnessReason, PlatformReason, Reason, VcsReason};
use tempfile::TempDir;

use crate::fake::{ScriptedCall, ScriptedTranscript};
use crate::harness::{Harness, HarnessCapabilities, LaunchSpec, SessionCalls, ToolCall};
use crate::listing::{Activity, RunningCall, SessionListing, StallLimit};

const SESSION_ID: &str = "0b5e7a1d-2c3d-4e5f-8a9b-0c1d2e3f4a5b";
const UNKNOWN_ID: &str = "0badc0de";
const SECONDS_SLACK: u64 = 5;
const LIMIT: Duration = Duration::from_secs(30);

pub trait Subject {
    type Harness: Harness;
    type Inbox;
    fn harness(root: &Path) -> Self::Harness;
    fn script_logs(harness: &Self::Harness, root: &Path, id: &str, text: &str);
    fn script_transcript(
        harness: &Self::Harness,
        root: &Path,
        session: &SessionListing,
        transcript: &ScriptedTranscript,
    );
    fn script_calls(harness: &Self::Harness, root: &Path, harness_id: &str, calls: &SessionCalls);
    fn listen(harness: &Self::Harness, root: &Path, session: &SessionListing) -> Self::Inbox;
    fn received(harness: &Self::Harness, inbox: Self::Inbox) -> Vec<String>;
}

#[macro_export]
macro_rules! contract_suite {
    ($subject:ty) => {
        #[test]
        fn a_launched_session_is_listed_until_removed() {
            $crate::contract::a_launched_session_is_listed_until_removed::<$subject>();
        }

        #[test]
        fn a_launch_into_a_missing_directory_is_refused() {
            $crate::contract::a_launch_into_a_missing_directory_is_refused::<$subject>();
        }

        #[test]
        fn a_launch_with_no_prompt_is_promptless() {
            $crate::contract::a_launch_with_no_prompt_is_promptless::<$subject>();
        }

        #[test]
        fn a_verb_on_an_unknown_session_is_unavailable() {
            $crate::contract::a_verb_on_an_unknown_session_is_unavailable::<$subject>();
        }

        #[test]
        fn logs_give_the_session_s_log() {
            $crate::contract::logs_give_the_session_s_log::<$subject>();
        }

        #[test]
        fn send_delivers_the_text() {
            $crate::contract::send_delivers_the_text::<$subject>();
        }

        #[test]
        fn send_to_a_session_with_no_live_process_is_unavailable() {
            $crate::contract::send_to_a_session_with_no_live_process_is_unavailable::<$subject>();
        }

        #[test]
        fn send_to_an_unknown_session_is_refused() {
            $crate::contract::send_to_an_unknown_session_is_refused::<$subject>();
        }

        #[test]
        fn a_session_with_no_transcript_has_no_activity() {
            $crate::contract::a_session_with_no_transcript_has_no_activity::<$subject>();
        }

        #[test]
        fn a_transcript_quieter_than_parse_after_is_not_read() {
            $crate::contract::a_transcript_quieter_than_parse_after_is_not_read::<$subject>();
        }

        #[test]
        fn running_calls_are_those_not_ended_since_the_start_oldest_first() {
            $crate::contract::running_calls_are_those_not_ended_since_the_start_oldest_first::<
                $subject,
            >();
        }

        #[test]
        fn a_transcript_with_no_started_at_is_refused() {
            $crate::contract::a_transcript_with_no_started_at_is_refused::<$subject>();
        }

        #[test]
        fn tool_calls_come_in_transcript_order_with_the_subagents_after_and_flagged() {
            $crate::contract::tool_calls_come_in_transcript_order_with_the_subagents_after_and_flagged::<
                $subject,
            >();
        }

        #[test]
        fn a_session_with_no_transcript_has_no_tool_calls() {
            $crate::contract::a_session_with_no_transcript_has_no_tool_calls::<$subject>();
        }

        #[test]
        fn a_transcript_read_past_its_limit_is_unavailable() {
            $crate::contract::a_transcript_read_past_its_limit_is_unavailable::<$subject>();
        }

        #[test]
        fn the_end_context_is_the_last_usage_s_sum() {
            $crate::contract::the_end_context_is_the_last_usage_s_sum::<$subject>();
        }

        #[test]
        fn the_capabilities_are_the_spec_s() {
            $crate::contract::the_capabilities_are_the_spec_s::<$subject>();
        }
    };
}

#[must_use]
pub fn iso_timestamp(time: SystemTime) -> String {
    let since = time.duration_since(UNIX_EPOCH).expect("a time after 1970");
    let seconds = since.as_secs();
    let days = i64::try_from(seconds / 86_400).expect("a day count that fits");
    let of_day = seconds % 86_400;
    let shifted = days + 719_468;
    let era = shifted.div_euclid(146_097);
    let of_era = shifted.rem_euclid(146_097);
    let year_of_era = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let day_of_year = of_era - (365 * year_of_era + year_of_era / 4 - year_of_era / 100);
    let month_index = (5 * day_of_year + 2) / 153;
    let day = day_of_year - (153 * month_index + 2) / 5 + 1;
    let month = if month_index < 10 {
        month_index + 3
    } else {
        month_index - 9
    };
    let year = year_of_era + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}.{:03}Z",
        of_day / 3600,
        of_day % 3600 / 60,
        of_day % 60,
        since.subsec_millis()
    )
}

fn root() -> TempDir {
    tempfile::tempdir().expect("a temporary directory")
}

fn ago(seconds: u64) -> SystemTime {
    SystemTime::now() - Duration::from_secs(seconds)
}

fn epoch_milliseconds(time: SystemTime) -> u64 {
    u64::try_from(
        time.duration_since(UNIX_EPOCH)
            .expect("a time after 1970")
            .as_millis(),
    )
    .expect("milliseconds that fit")
}

fn launch_spec(root: &Path, name: &str, prompt: Option<&str>) -> LaunchSpec {
    let directory = root.join("work");
    fs::create_dir_all(&directory).expect("the work directory");
    LaunchSpec {
        name: Some(name.to_owned()),
        directory: Some(directory),
        prompt: prompt.map(str::to_owned),
        ..LaunchSpec::default()
    }
}

fn launched<S: Subject>(harness: &S::Harness, root: &Path, name: &str) -> SessionListing {
    let id = harness
        .launch(&launch_spec(root, name, Some("go")), LIMIT)
        .expect("the launch")
        .id
        .expect("the launched session's id");
    harness
        .list(true, LIMIT)
        .expect("the session list")
        .into_iter()
        .find(|session| session.id.as_deref() == Some(id.as_str()))
        .expect("the launched session in the list")
}

fn transcript_session(started: SystemTime) -> SessionListing {
    SessionListing {
        id: Some("0b5e7a1d".to_owned()),
        name: Some("T7-builder".to_owned()),
        state: Some("running".to_owned()),
        session_id: Some(SESSION_ID.to_owned()),
        started_at: Some(epoch_milliseconds(started)),
        pid: Some(4242),
        ..SessionListing::default()
    }
}

fn call(id: &str, tool: &str, command: Option<&str>, at: SystemTime) -> ScriptedCall {
    ScriptedCall {
        id: id.to_owned(),
        tool: tool.to_owned(),
        command: command.map(str::to_owned),
        at,
        since: iso_timestamp(at),
        ended: false,
        background: false,
        subagent: false,
    }
}

fn tool_call(tool: &str, command: Option<&str>, subagent: bool) -> ToolCall {
    ToolCall {
        tool: tool.to_owned(),
        command: command.map(str::to_owned),
        subagent,
    }
}

fn near(seconds: u64, expected: u64) -> bool {
    (expected..=expected + SECONDS_SLACK).contains(&seconds)
}

pub fn a_launched_session_is_listed_until_removed<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let launched = harness
        .launch(&launch_spec(root.path(), "T7-builder", Some("go")), LIMIT)
        .expect("the launch");
    assert!(!launched.promptless && !launched.untrusted, "{launched:?}");
    let id = launched.id.expect("the launched session's id");
    assert!(
        id.len() == 8 && id.bytes().all(|byte| byte.is_ascii_hexdigit()),
        "{id}"
    );
    let live = harness.list(false, LIMIT).expect("the live session list");
    let session = live
        .iter()
        .find(|session| session.id.as_deref() == Some(id.as_str()))
        .expect("the launched session among the live ones");
    assert_eq!(session.name.as_deref(), Some("T7-builder"));
    assert!(session.is_live(), "{session:?}");
    assert!(session.pid.is_some(), "{session:?}");
    assert!(session.session_id.is_some(), "{session:?}");
    assert!(session.started_at.is_some(), "{session:?}");
    harness.stop(&id, LIMIT).expect("the stop");
    let live = harness.list(false, LIMIT).expect("the live session list");
    assert!(
        live.iter()
            .all(|session| session.id.as_deref() != Some(id.as_str())),
        "{live:?}"
    );
    let all = harness.list(true, LIMIT).expect("the whole session list");
    let stopped = all
        .iter()
        .find(|session| session.id.as_deref() == Some(id.as_str()))
        .expect("the stopped session in the whole list");
    assert!(!stopped.is_live(), "{stopped:?}");
    assert_eq!(stopped.pid, None);
    harness.remove(&id, LIMIT).expect("the removal");
    let all = harness.list(true, LIMIT).expect("the whole session list");
    assert!(
        all.iter()
            .all(|session| session.id.as_deref() != Some(id.as_str())),
        "{all:?}"
    );
}

pub fn a_launch_into_a_missing_directory_is_refused<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let missing = root.path().join("missing");
    let spec = LaunchSpec {
        directory: Some(missing.clone()),
        ..launch_spec(root.path(), "T7-builder", Some("go"))
    };
    let refused = harness
        .launch(&spec, LIMIT)
        .expect_err("a missing directory is refused");
    assert_eq!(refused.class, Class::Refused);
    assert_eq!(
        refused.reason,
        Reason::from(HarnessReason::LaunchDirectoryMissing(missing))
    );
    assert!(harness.list(true, LIMIT).expect("the list").is_empty());
}

pub fn a_launch_with_no_prompt_is_promptless<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let launched = harness
        .launch(&launch_spec(root.path(), "T7-builder", None), LIMIT)
        .expect("the launch");
    assert!(launched.promptless, "{launched:?}");
}

pub fn a_verb_on_an_unknown_session_is_unavailable<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let failures = [
        harness.stop(UNKNOWN_ID, LIMIT).expect_err("stop"),
        harness.remove(UNKNOWN_ID, LIMIT).expect_err("remove"),
        harness.logs(UNKNOWN_ID, LIMIT).expect_err("logs"),
    ];
    for failure in failures {
        assert_eq!(failure.class, Class::Unavailable, "{failure}");
        assert!(
            matches!(failure.reason, Reason::Vcs(VcsReason::CommandFailed { .. })),
            "{failure:?}"
        );
    }
}

pub fn logs_give_the_session_s_log<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = launched::<S>(&harness, root.path(), "T7-builder");
    let id = session.id.expect("an id");
    let text = "first line\nsecond: \"quoted\" é\n";
    S::script_logs(&harness, root.path(), &id, text);
    assert_eq!(harness.logs(&id, LIMIT).expect("the logs"), text);
}

pub fn send_delivers_the_text<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = launched::<S>(&harness, root.path(), "T7-builder");
    let id = session.id.clone().expect("an id");
    let inbox = S::listen(&harness, root.path(), &session);
    let text = "Go on with ticket 07.\nIt says \"done\" é \u{1f600}";
    harness.send(&id, text, LIMIT).expect("the send");
    assert_eq!(S::received(&harness, inbox), vec![text.to_owned()]);
}

pub fn send_to_a_session_with_no_live_process_is_unavailable<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = launched::<S>(&harness, root.path(), "T7-builder");
    let id = session.id.expect("an id");
    harness.stop(&id, LIMIT).expect("the stop");
    let failure = harness
        .send(&id, "hello", LIMIT)
        .expect_err("a stopped session has no process");
    assert_eq!(failure.class, Class::Unavailable);
    assert_eq!(
        failure.to_string(),
        "T7-builder has no live process to send to"
    );
}

pub fn send_to_an_unknown_session_is_refused<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let failure = harness
        .send(UNKNOWN_ID, "hello", LIMIT)
        .expect_err("an unknown session");
    assert_eq!(failure.class, Class::Refused);
    assert_eq!(
        failure.reason,
        Reason::from(HarnessReason::NoSuchSession(UNKNOWN_ID.to_owned()))
    );
}

pub fn a_session_with_no_transcript_has_no_activity<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = transcript_session(ago(3600));
    assert_eq!(
        harness
            .read_transcript(&session, Duration::ZERO, LIMIT)
            .expect("the read"),
        None
    );
}

pub fn a_transcript_quieter_than_parse_after_is_not_read<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = transcript_session(ago(3600));
    let transcript = ScriptedTranscript {
        written: ago(5),
        calls: vec![call("toolu_1", "Bash", Some("sleep 9"), ago(30))],
    };
    S::script_transcript(&harness, root.path(), &session, &transcript);
    let activity = harness
        .read_transcript(&session, Duration::from_secs(60), LIMIT)
        .expect("the read")
        .expect("an activity");
    assert!(near(activity.quiet, 5), "{activity:?}");
    assert_eq!(activity.running, None);
}

pub fn running_calls_are_those_not_ended_since_the_start_oldest_first<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = transcript_session(ago(1000));
    let before_start = call("toolu_0", "Bash", Some("make"), ago(2000));
    let ci_run = call(
        "toolu_1",
        "Bash",
        Some("cd /w && team-ci-run agent-team b 1234\nnext line"),
        ago(300),
    );
    let ended = ScriptedCall {
        ended: true,
        ..call("toolu_2", "Read", None, ago(200))
    };
    let background = ScriptedCall {
        background: true,
        ..call("toolu_3", "Bash", Some("team-thread wait T7"), ago(400))
    };
    let subagent = ScriptedCall {
        subagent: true,
        ..call("toolu_4", "Grep", None, ago(150))
    };
    let transcript = ScriptedTranscript {
        written: ago(120),
        calls: vec![
            before_start,
            ci_run.clone(),
            ended,
            background.clone(),
            subagent.clone(),
        ],
    };
    S::script_transcript(&harness, root.path(), &session, &transcript);
    let activity = harness
        .read_transcript(&session, Duration::from_secs(60), LIMIT)
        .expect("the read")
        .expect("an activity");
    assert!(near(activity.quiet, 120), "{activity:?}");
    let running = activity.running.clone().expect("the running calls");
    let seconds: Vec<u64> = running.iter().map(|call| call.seconds).collect();
    assert!(
        seconds.len() == 3
            && near(seconds[0], 400)
            && near(seconds[1], 300)
            && near(seconds[2], 150),
        "{activity:?}"
    );
    let expected = vec![
        RunningCall {
            tool: "Bash".to_owned(),
            command: Some("team-thread wait T7".to_owned()),
            limit: Some(StallLimit::Interview),
            background: true,
            since: background.since,
            seconds: seconds[0],
            subagent: false,
        },
        RunningCall {
            tool: "Bash".to_owned(),
            command: Some("team-ci-run agent-team b 1234".to_owned()),
            limit: Some(StallLimit::CiRun),
            background: false,
            since: ci_run.since,
            seconds: seconds[1],
            subagent: false,
        },
        RunningCall {
            tool: "Grep".to_owned(),
            command: None,
            limit: None,
            background: false,
            since: subagent.since,
            seconds: seconds[2],
            subagent: true,
        },
    ];
    assert_eq!(
        activity,
        Activity {
            quiet: activity.quiet,
            running: Some(expected)
        }
    );
}

pub fn a_transcript_with_no_started_at_is_refused<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = SessionListing {
        started_at: None,
        ..transcript_session(ago(3600))
    };
    let transcript = ScriptedTranscript {
        written: ago(120),
        calls: Vec::new(),
    };
    S::script_transcript(&harness, root.path(), &session, &transcript);
    let failure = harness
        .read_transcript(&session, Duration::ZERO, LIMIT)
        .expect_err("no startedAt");
    assert_eq!(failure.class, Class::Refused);
    assert_eq!(
        failure.reason,
        Reason::from(HarnessReason::NoStartedAt("0b5e7a1d".to_owned()))
    );
}

pub fn tool_calls_come_in_transcript_order_with_the_subagents_after_and_flagged<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let scripted = SessionCalls {
        calls: vec![
            tool_call("Bash", Some("codegraph explore Harness"), false),
            tool_call("Grep", None, true),
            tool_call("Read", None, false),
            tool_call("Bash", Some("rg tool_calls crates"), true),
            tool_call("Bash", Some("cargo test\n-p team-harness"), false),
        ],
        end_context: Some(120_000),
    };
    S::script_calls(&harness, root.path(), "0b5e7a1d", &scripted);
    let read = harness
        .tool_calls("0b5e7a1d", LIMIT)
        .expect("the read")
        .expect("the session's calls");
    assert_eq!(
        read.calls,
        vec![
            tool_call("Bash", Some("codegraph explore Harness"), false),
            tool_call("Read", None, false),
            tool_call("Bash", Some("cargo test\n-p team-harness"), false),
            tool_call("Grep", None, true),
            tool_call("Bash", Some("rg tool_calls crates"), true),
        ]
    );
}

pub fn a_session_with_no_transcript_has_no_tool_calls<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let scripted = SessionCalls {
        calls: vec![tool_call("Read", None, false)],
        end_context: Some(10),
    };
    S::script_calls(&harness, root.path(), "0b5e7a1d", &scripted);
    assert_eq!(
        harness.tool_calls(UNKNOWN_ID, LIMIT).expect("the read"),
        None
    );
}

pub fn a_transcript_read_past_its_limit_is_unavailable<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let session = transcript_session(ago(3600));
    let transcript = ScriptedTranscript {
        written: ago(120),
        calls: vec![call("toolu_1", "Read", None, ago(600))],
    };
    S::script_transcript(&harness, root.path(), &session, &transcript);
    let scripted = SessionCalls {
        calls: vec![tool_call("Read", None, false)],
        end_context: None,
    };
    S::script_calls(&harness, root.path(), "0c0ffee0", &scripted);
    let activity = harness
        .read_transcript(&session, Duration::ZERO, Duration::ZERO)
        .expect_err("the activity's read has no time");
    let calls = harness
        .tool_calls("0c0ffee0", Duration::ZERO)
        .expect_err("the calls' read has no time");
    for (failure, read) in [(activity, SESSION_ID), (calls, "0c0ffee0")] {
        assert_eq!(failure.class, Class::Unavailable);
        assert_eq!(
            failure.reason,
            Reason::from(PlatformReason::CommandTimedOut {
                command: format!("the read of session {read}'s transcript"),
                limit: Duration::ZERO,
            })
        );
    }
}

pub fn the_end_context_is_the_last_usage_s_sum<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    let with_usage = SessionCalls {
        calls: vec![tool_call("Bash", Some("ls"), false)],
        end_context: Some(98_765),
    };
    let without_usage = SessionCalls {
        calls: vec![tool_call("Read", None, false)],
        end_context: None,
    };
    S::script_calls(&harness, root.path(), "0b5e7a1d", &with_usage);
    S::script_calls(&harness, root.path(), "0c0ffee0", &without_usage);
    assert_eq!(
        harness.tool_calls("0b5e7a1d", LIMIT).expect("the read"),
        Some(with_usage)
    );
    assert_eq!(
        harness.tool_calls("0c0ffee0", LIMIT).expect("the read"),
        Some(without_usage)
    );
}

pub fn the_capabilities_are_the_spec_s<S: Subject>() {
    let root = root();
    let harness = S::harness(root.path());
    assert_eq!(
        harness.capabilities(),
        HarnessCapabilities {
            permission_answered_from_outside: false,
            compaction_can_be_held: true,
            pre_tool_hook_covers_every_tool: true,
            session_is_its_own_process: true,
            text_to_idle_session: true,
            toolkit_lazy_load: false,
        }
    );
}
