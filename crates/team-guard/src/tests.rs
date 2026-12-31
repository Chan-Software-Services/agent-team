use std::path::{Path, PathBuf};
use std::process::Command;

use team_model::lease::{Act, Fenced, Offline, Probe, Reading, Role, State, Time};
use team_model::zone::Shown;

use super::{
    CLASSES, Decision, Guard, Outcome, ReaderFailure, Records, UnknownClass, World, acts, fence,
    triggers,
};

const NOW: &str = "2026-12-05T10:00:00Z";
const TIP: &str = "0123456789abcdef0123456789abcdef01234567";

struct Fake {
    classes: Result<String, ReaderFailure>,
    records: Records,
    asked: usize,
}

impl World for Fake {
    fn classes(&mut self, _input: &[u8]) -> Result<String, ReaderFailure> {
        self.asked += 1;
        self.classes.clone()
    }

    fn records(&mut self) -> Records {
        self.records.clone()
    }
}

fn now() -> Time {
    Time::parse(NOW).unwrap()
}

fn probe(checked_at: &str, holder: &str, epoch: u64) -> Reading<Probe> {
    let text = format!(
        r#"{{"checked_at": "{checked_at}", "reachable": true, "tip": "{TIP}", "lease": {{"holder": "{holder}", "epoch": {epoch}, "state": "held", "taken_at": "{NOW}", "renewed_at": "{NOW}", "ttl_minutes": 60, "stolen_from": null}}}}"#
    );
    Reading::of(Some(text.as_bytes()))
}

fn holder(machine: &str) -> Records {
    Records {
        machine: Some(machine.to_owned()),
        homeless: None,
        state_dir: PathBuf::from("/state"),
        fenced: None,
        offline: None,
        record: Reading::Absent,
        probe: probe(NOW, machine, 3),
        now: now(),
        zone: Shown::utc(),
    }
}

fn world(classes: &str, records: Records) -> Fake {
    Fake {
        classes: Ok(classes.to_owned()),
        records,
        asked: 0,
    }
}

fn bash(command: &str) -> Vec<u8> {
    serde_json::json!({"tool_name": "Bash", "tool_input": {"command": command}})
        .to_string()
        .into_bytes()
}

fn reply() -> Vec<u8> {
    br#"{"tool_name": "mcp__plugin_discord_discord__reply", "tool_input": {}}"#.to_vec()
}

fn lines(outcome: &Outcome) -> Vec<String> {
    outcome.stderr().lines().map(str::to_owned).collect()
}

#[test]
fn input_that_is_not_an_object_with_a_string_tool_name_cannot_be_decided() {
    for input in [
        &b"not json"[..],
        b"[]",
        b"\"Bash\"",
        b"{}",
        br#"{"tool_name": 7}"#,
        br#"{"tool_name": "Bash"} {"tool_name": "Read"}"#,
    ] {
        let mut fake = world("", holder("home-pc"));
        let outcome = fence(Role::Worker, input, &mut fake);
        assert_eq!(
            lines(&outcome),
            [
                "Blocked: team guard fence could not read the hook's input (JSON with a tool_name); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
                "team guard fence checks: arguments, input; could not decide at input.",
            ],
            "{}",
            String::from_utf8_lossy(input)
        );
        assert_eq!(outcome.exit_code(), 2);
    }
}

#[test]
fn a_bash_call_with_no_string_command_cannot_be_decided() {
    for input in [
        &br#"{"tool_name": "Bash", "tool_input": {}}"#[..],
        br#"{"tool_name": "Bash", "tool_input": {"command": ["ls"]}}"#,
        br#"{"tool_name": "Bash"}"#,
    ] {
        let outcome = fence(Role::Worker, input, &mut world("", holder("home-pc")));
        assert_eq!(
            lines(&outcome),
            [
                "Blocked: team guard fence could not read the Bash call's command (a string at tool_input.command); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
                "team guard fence checks: arguments, input, command; could not decide at command.",
            ]
        );
    }
}

#[test]
fn a_command_naming_no_trigger_passes_without_asking_for_its_classes() {
    let mut fake = world("push\n", holder("laptop"));
    let outcome = fence(Role::Worker, &bash("ls -la && git status"), &mut fake);
    assert_eq!(outcome.decision, Decision::Pass);
    assert_eq!(
        outcome.checks,
        ["arguments", "input", "command", "triggers"]
    );
    assert_eq!(outcome.stderr(), "");
    assert_eq!(outcome.exit_code(), 0);
    assert_eq!(fake.asked, 0);
}

#[test]
fn the_triggers_see_through_quotes_backslashes_continuations_escapes_and_braces() {
    for command in [
        "gh pr list",
        "git push",
        "team-merge T7",
        "team post T7 --file q.md",
        "team p'o'st --coordinator --file q.md",
        "team conversation archive 1300",
        "team ask T7 sign-in --file q.md",
        "team a's'k T7 sign-in --file q.md",
        "team answer T7 sign-in 1001",
        "team answer --item 3 1001",
        "team inbox --post",
        "team inbox --ad'o'pt",
        "team inbox \"$(cat f)\"",
        "team inbox --json",
        "g''h pr list",
        "pu\\sh",
        "p\"u\"sh",
        "pu\\\nsh",
        "$\"gh\" pr list",
        "$'\\x67h' pr list",
        "{g,x}h",
        "echo {a..c}",
    ] {
        assert!(triggers(command), "{command}");
    }
    for command in [
        "ls",
        "git status",
        "echo {a}",
        "echo a,b}",
        "team status",
        "cat crates/teamd/src/inbox.rs",
        "cat tasks/T7/brief.md",
        "grep -n asks.rs answered.md",
    ] {
        assert!(!triggers(command), "{command}");
    }
}

#[test]
fn the_classes_lines_map_to_acts() {
    assert_eq!(
        acts("post\nanswer\nwait\narchive\npush\nteam_write\nassistant_write\ngh\nci_wait\n"),
        Ok(vec![
            Act::Post,
            Act::Answer,
            Act::Wait,
            Act::Archive,
            Act::Push,
            Act::TeamWrite,
            Act::AssistantWrite,
            Act::Gh,
            Act::CiWait,
        ])
    );
    assert_eq!(acts(""), Ok(Vec::new()));
}

#[test]
fn a_line_that_is_no_class_is_refused_naming_it() {
    for (classes, unknown) in [
        ("force_push\n", "force_push"),
        ("push\nwarning: x\n", "warning: x"),
        ("push\n push\n", " push"),
        ("push \n", "push "),
        ("push\n\ngh\n", ""),
        ("\n", ""),
    ] {
        assert_eq!(
            acts(classes),
            Err(UnknownClass(unknown.to_owned())),
            "{classes:?}"
        );
    }
}

#[test]
fn an_unknown_class_cannot_be_decided_at_classes_even_on_the_holder() {
    let outcome = fence(
        Role::Coordinator,
        &bash("git push"),
        &mut world("push\nforce_push\n", holder("home-pc")),
    );
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: team guard fence could not read the command (fence_rules.py named a class this team does not know, \"force_push\", so the team binary and bin/lib are not of one version); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
            "team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes.",
        ]
    );
    assert_eq!(outcome.exit_code(), 2);
}

fn class_and_next(act: Act) -> (&'static str, Option<Act>) {
    match act {
        Act::Push => ("push", Some(Act::Gh)),
        Act::Gh => ("gh", Some(Act::TeamWrite)),
        Act::TeamWrite => ("team_write", Some(Act::AssistantWrite)),
        Act::AssistantWrite => ("assistant_write", Some(Act::Post)),
        Act::Post => ("post", Some(Act::Answer)),
        Act::Answer => ("answer", Some(Act::Wait)),
        Act::Wait => ("wait", Some(Act::Archive)),
        Act::Archive => ("archive", Some(Act::CiWait)),
        Act::CiWait => ("ci_wait", None),
    }
}

#[test]
fn the_table_is_every_act_and_fence_rules_classes_in_their_order() {
    let every = std::iter::successors(Some(Act::Push), |act| class_and_next(*act).1)
        .map(|act| (class_and_next(act).0, act))
        .collect::<Vec<_>>();
    assert_eq!(every, CLASSES);

    let lib = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../bin/lib");
    let program = "import sys; sys.path.insert(0, sys.argv[1]); import fence_rules as reader; print(*reader.CLASSES, sep=','); print(*reader.NAMED.values(), sep=',')";
    let output = Command::new("python3")
        .args(["-I", "-B", "-c", program])
        .arg(&lib)
        .output()
        .expect("python3 runs");
    assert!(
        output.status.success(),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    let printed = String::from_utf8(output.stdout).expect("text");
    let (classes, named) = printed
        .trim_end()
        .split_once('\n')
        .expect("a line of CLASSES and one of NAMED's values");
    let classes = classes.split(',').collect::<Vec<_>>();
    assert_eq!(classes, CLASSES.map(|(class, _)| class));
    for class in named.split(',') {
        assert!(
            classes.contains(&class),
            "NAMED gives {class:?}, which CLASSES lacks, so classes() drops it"
        );
    }
}

#[test]
fn a_classes_reader_that_fails_cannot_be_decided_with_its_last_line() {
    let mut fake = world("", holder("home-pc"));
    fake.classes = Err(ReaderFailure::Failed("fence_rules.py exited 1".to_owned()));
    let outcome = fence(Role::Worker, &bash("git push"), &mut fake);
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: team guard fence could not read the command (fence_rules.py exited 1); a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
            "team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes.",
        ]
    );
}

#[test]
fn a_classes_reader_that_ran_out_of_time_asks_for_the_call_once_more() {
    let mut fake = world("", holder("home-pc"));
    fake.classes = Err(ReaderFailure::TimedOut(
        "fence_rules.py gave no answer within 45 seconds".to_owned(),
    ));
    let outcome = fence(Role::Worker, &bash("git push"), &mut fake);
    assert_eq!(outcome.decision, Decision::Undecided);
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: team guard fence could not read the command (fence_rules.py gave no answer within 45 seconds); a guard that ran out of time judged nothing, so make the same call once more after your own heavy run ends, report a second timeout as BLOCKED, and do not reach it another way.",
            "team guard fence checks: arguments, input, command, triggers, classes; could not decide at classes.",
        ]
    );
}

#[test]
fn other_tools_pass_on_their_input_check() {
    let outcome = fence(
        Role::Worker,
        br#"{"tool_name": "Read", "tool_input": {"file_path": "/etc/hosts"}}"#,
        &mut world("", holder("laptop")),
    );
    assert_eq!(outcome.decision, Decision::Pass);
    assert_eq!(outcome.checks, ["arguments", "input"]);
}

#[test]
fn each_discord_tool_is_a_post_the_lease_decides() {
    for tool in ["reply", "react", "edit_message"] {
        let input = format!(r#"{{"tool_name": "mcp__plugin_discord_discord__{tool}"}}"#);
        let mut records = holder("laptop");
        records.probe = probe(NOW, "home-pc", 4);
        let outcome = fence(Role::Worker, input.as_bytes(), &mut world("", records));
        assert_eq!(
            lines(&outcome),
            [
                "Blocked: laptop no longer holds the lease: origin names home-pc (held, epoch 4): a machine that lost the lease posts nothing to Discord; the coordinator on the holder answers there.",
                "team guard fence checks: arguments, input, lease; refused at lease:post.",
            ]
        );
    }
}

#[test]
fn the_holder_passes_and_the_assistant_posts_its_own_words() {
    let pass = fence(Role::Worker, &reply(), &mut world("", holder("home-pc")));
    assert_eq!(pass.decision, Decision::Pass);
    assert_eq!(pass.checks, ["arguments", "input", "lease"]);
    let mut records = holder("laptop");
    records.probe = probe(NOW, "home-pc", 4);
    let outcome = fence(Role::Assistant, &reply(), &mut world("", records));
    assert_eq!(
        lines(&outcome)[0],
        "Blocked: laptop no longer holds the lease: origin names home-pc (held, epoch 4): a machine that lost the lease posts nothing to Discord; the assistant on the holder answers #assistant."
    );
}

#[test]
fn the_coordinator_refuses_a_team_write_on_a_machine_that_lost_the_lease() {
    let mut records = holder("laptop");
    records.probe = probe(NOW, "home-pc", 4);
    let outcome = fence(
        Role::Coordinator,
        &bash("team-merge T7"),
        &mut world("team_write\n", records),
    );
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: laptop no longer holds the lease: origin names home-pc (held, epoch 4): a machine that lost the lease pushes, merges, opens and closes nothing; the coordinator on the holder does.",
            "team guard fence checks: arguments, input, command, triggers, classes, lease; refused at lease:push.",
        ]
    );
}

#[test]
fn a_fenced_worker_refuses_a_push_at_fence() {
    let mut records = holder("laptop");
    records.fenced = Some(Fenced::read(
        br#"{"since": "2026-12-05T09:00:00Z", "holder": "home-pc", "epoch": 4}"#,
        now(),
    ));
    let outcome = fence(
        Role::Worker,
        &bash("git push"),
        &mut world("push\n", records),
    );
    let said = lines(&outcome);
    assert!(
        said[0].starts_with("Blocked: laptop is fenced")
            && said[0].ends_with(": a fenced machine pushes nothing; commit locally and stop."),
        "{said:?}"
    );
    assert_eq!(
        said[1],
        "team guard fence checks: arguments, input, command, triggers, classes, fence; refused at fence:push."
    );
}

#[test]
fn an_offline_hold_refuses_a_workers_push_with_its_local_clock() {
    let mut records = holder("home-pc");
    records.offline = Some(Offline::read(
        br#"{"since": "2026-12-05T09:15:00Z"}"#,
        now(),
    ));
    records.zone = Shown::named("Europe/Paris").expect("a zone");
    let outcome = fence(
        Role::Worker,
        &bash("gh pr view"),
        &mut world("gh\n", records),
    );
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: GitHub is unreachable (since 10:15); the team is holding: commit locally, write handoff.md, report paused offline (a topic sends T<n> PAUSED offline), and wait.",
            "team guard fence checks: arguments, input, command, triggers, classes, fence, offline; refused at offline:gh.",
        ]
    );
}

#[test]
fn no_team_home_cannot_be_decided_at_lease() {
    let mut records = holder("home-pc");
    records.homeless = Some("the team home /nowhere is not a directory".to_owned());
    let outcome = fence(Role::Worker, &reply(), &mut world("", records));
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: team guard fence cannot tell whether home-pc holds the lease, since the team home /nowhere is not a directory; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
            "team guard fence checks: arguments, input, lease; could not decide at lease.",
        ]
    );
}

#[test]
fn a_probe_over_180_seconds_old_cannot_be_decided() {
    let mut records = holder("home-pc");
    records.probe = probe("2026-12-05T09:56:59Z", "home-pc", 3);
    let outcome = fence(Role::Worker, &reply(), &mut world("", records));
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: team guard fence cannot read the lease (this machine's lease probe /state/probe.json was last written at 2026-12-05T09:56:59Z, over 180 seconds ago, so teamd's lease watch is not running), so it cannot tell whether home-pc still holds it; a guard that cannot decide refuses, so report it as BLOCKED and do not reach it another way.",
            "team guard fence checks: arguments, input, lease; could not decide at lease.",
        ]
    );
    let mut fresh = holder("home-pc");
    fresh.probe = probe("2026-12-05T09:57:00Z", "home-pc", 3);
    assert_eq!(
        fence(Role::Worker, &reply(), &mut world("", fresh)).decision,
        Decision::Pass
    );
}

#[test]
fn the_report_line_names_the_guard_its_verdict_checks_and_row() {
    let pass = fence(Role::Worker, &bash("ls"), &mut world("", holder("home-pc")));
    assert_eq!(
        pass.report_line().as_deref(),
        Some(
            "{\"guard\": \"team guard fence\", \"verdict\": \"pass\", \"checks\": [\"arguments\", \"input\", \"command\", \"triggers\"], \"at\": null}\n"
        )
    );
    let mut records = holder("laptop");
    records.probe = probe(NOW, "home-pc", 4);
    let refused = fence(Role::Worker, &reply(), &mut world("", records));
    assert_eq!(
        refused.report_line().as_deref(),
        Some(
            "{\"guard\": \"team guard fence\", \"verdict\": \"refused\", \"checks\": [\"arguments\", \"input\", \"lease\"], \"at\": \"lease:post\"}\n"
        )
    );
}

#[test]
fn a_wrong_argument_refuses_at_arguments_with_the_usage() {
    let outcome = Outcome::arguments_refused(Guard::Fence);
    assert_eq!(
        lines(&outcome),
        [
            "team guard fence: usage: team guard fence [--coordinator | --assistant]",
            "team guard fence checks: arguments; could not decide at arguments.",
        ]
    );
    assert_eq!(outcome.exit_code(), 2);
    assert_eq!(
        outcome.report_line().as_deref(),
        Some(
            "{\"guard\": \"team guard fence\", \"verdict\": \"undecided\", \"checks\": [\"arguments\"], \"at\": \"arguments\"}\n"
        )
    );
}

#[test]
fn a_record_written_at_the_probed_tip_needs_no_lease_in_the_probe() {
    let mut records = holder("home-pc");
    records.probe = Reading::of(Some(
        format!(r#"{{"checked_at": "{NOW}", "reachable": true, "tip": "{TIP}"}}"#).as_bytes(),
    ));
    records.record = Reading::of(Some(
        format!(
            r#"{{"commit": "{TIP}", "holder": "home-pc", "epoch": 3, "state": "held", "taken_at": "{NOW}", "written_at": "{NOW}"}}"#
        )
        .as_bytes(),
    ));
    assert!(matches!(records.record, Reading::Read(ref lease) if lease.state == State::Held));
    assert_eq!(
        fence(Role::Worker, &reply(), &mut world("", records)).decision,
        Decision::Pass
    );
}

#[test]
fn a_guard_that_cannot_start_refuses_at_arguments_saying_why() {
    let outcome = Outcome::unable(
        Guard::Fence,
        "team guard fence cannot start (HOME is not set); try later",
    );
    assert_eq!(
        lines(&outcome),
        [
            "Blocked: team guard fence cannot start (HOME is not set); try later",
            "team guard fence checks: arguments; could not decide at arguments.",
        ]
    );
    assert_eq!(outcome.exit_code(), 2);
}
