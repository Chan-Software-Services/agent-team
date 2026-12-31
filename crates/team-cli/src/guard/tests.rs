use std::fs;
use std::path::Path;

use team_guard::{Guard, ReaderFailure, World};
use team_model::error::{Error, PlatformReason};
use team_model::lease::{Reading, Role};
use team_platform::Environment;
use team_platform::fake::FakePlatform;
use tempfile::TempDir;

use super::{Host, Settings, fence, held, named, refuse_arguments};

const GH: &str = r#"{"tool_name":"Bash","tool_input":{"command":"gh pr list"}}"#;

fn platform(home: &Path) -> FakePlatform {
    FakePlatform::with_environment(
        home,
        Environment {
            home: home.to_path_buf(),
            team_home: Some(home.join("records").into_os_string()),
            runtime: None,
            temp: Some(home.join("tmp")),
            search_path: None,
        },
    )
    .expect("a fake platform inside the home")
}

fn home() -> TempDir {
    let home = TempDir::new().expect("a temporary home");
    fs::create_dir_all(home.path().join("records")).expect("the records");
    fs::create_dir_all(home.path().join("tmp")).expect("the temporary directory");
    fs::create_dir_all(home.path().join(".local/state/agent-team")).expect("the state directory");
    home
}

fn reader(home: &Path, body: &str) -> Settings {
    let lib = home.join("lib");
    fs::create_dir_all(&lib).expect("the lib directory");
    fs::write(lib.join("fence_rules.py"), body).expect("the reader");
    Settings {
        lib: Some(lib),
        report: Some(home.join("report.jsonl")),
    }
}

fn run(role: Role, home: &Path, settings: &Settings, input: &str) -> (u8, String) {
    let mut stderr = Vec::new();
    let code = fence(
        role,
        Ok(Box::new(platform(home))),
        settings,
        &mut input.as_bytes(),
        &mut stderr,
    );
    (code, String::from_utf8(stderr).expect("text"))
}

fn report(home: &Path) -> String {
    fs::read_to_string(home.join("report.jsonl")).unwrap_or_default()
}

#[test]
fn a_line_names_the_guard_it_runs() {
    let words = |line: &[&str]| line.iter().map(Into::into).collect::<Vec<_>>();
    for (line, guard) in [
        (&["team", "guard", "fence"][..], Some(Guard::Fence)),
        (
            &["team", "guard", "fence", "--coordinator"],
            Some(Guard::Fence),
        ),
        (&["team", "guard", "lead"], Some(Guard::Lead)),
        (&["team", "guard"], None),
        (&["team", "guard", "other"], None),
        (&["team", "lease", "fence"], None),
    ] {
        assert_eq!(named(&words(line)), guard, "{line:?}");
    }
}

#[test]
fn refused_arguments_print_the_usage_and_refuse_at_arguments() {
    let home = home();
    let settings = Settings {
        lib: None,
        report: Some(home.path().join("report.jsonl")),
    };
    let mut stderr = Vec::new();
    assert_eq!(refuse_arguments(Guard::Fence, &settings, &mut stderr), 2);
    assert_eq!(
        String::from_utf8(stderr).expect("text"),
        "team guard fence: usage: team guard fence [--coordinator | --assistant]\n\
         team guard fence checks: arguments; could not decide at arguments.\n"
    );
    assert_eq!(
        report(home.path()),
        "{\"guard\": \"team guard fence\", \"verdict\": \"undecided\", \"checks\": [\"arguments\"], \"at\": \"arguments\"}\n"
    );
}

#[test]
fn a_held_panic_is_named_by_the_first_line_of_its_message_or_as_having_none() {
    type Bug = fn() -> u8;
    let calls: [(Bug, &str); 4] = [
        (|| panic!("a plain bug"), "a plain bug"),
        (
            || panic!("{} bug\nand more", "a formatted"),
            "a formatted bug",
        ),
        (|| panic!(""), "no message"),
        (|| std::panic::panic_any(7), "no message"),
    ];
    for (call, why) in calls {
        let mut stderr = Vec::new();
        assert_eq!(
            held(
                Guard::Fence,
                &Settings::default(),
                &mut std::io::empty(),
                &mut stderr,
                |_, _| call()
            ),
            2
        );
        let said = String::from_utf8(stderr).expect("text");
        assert!(
            said.starts_with(&format!(
                "Blocked: team guard fence stopped on a bug ({why}); "
            )),
            "{said}"
        );
    }
}

#[test]
fn a_platform_that_cannot_start_refuses_saying_why() {
    let mut stderr = Vec::new();
    let code = fence(
        Role::Worker,
        Err(Error::from(PlatformReason::HomeUnset)),
        &Settings::default(),
        &mut GH.as_bytes(),
        &mut stderr,
    );
    let said = String::from_utf8(stderr).expect("text");
    assert_eq!(code, 2);
    assert!(
        said.starts_with("Blocked: team guard fence cannot start ("),
        "{said}"
    );
    assert!(
        said.ends_with("team guard fence checks: arguments; could not decide at arguments.\n"),
        "{said}"
    );
}

#[test]
fn a_call_outside_the_fence_passes_silently_and_reports_its_checks() {
    let home = home();
    let settings = reader(home.path(), "raise SystemExit(1)\n");
    let (code, said) = run(
        Role::Worker,
        home.path(),
        &settings,
        r#"{"tool_name":"Read","tool_input":{}}"#,
    );
    assert_eq!((code, said.as_str()), (0, ""));
    assert_eq!(
        report(home.path()),
        "{\"guard\": \"team guard fence\", \"verdict\": \"pass\", \"checks\": [\"arguments\", \"input\"], \"at\": null}\n"
    );
}

#[test]
fn no_lib_directory_cannot_decide_at_classes() {
    let home = home();
    let settings = Settings {
        lib: None,
        report: None,
    };
    let (code, said) = run(Role::Worker, home.path(), &settings, GH);
    assert_eq!(code, 2);
    assert!(
        said.starts_with(
            "Blocked: team guard fence could not read the command (TEAM_LIB names no directory to find fence_rules.py in); "
        ),
        "{said}"
    );
    assert!(said.ends_with("could not decide at classes.\n"), "{said}");
}

#[test]
fn a_broken_reader_cannot_decide_naming_its_last_line() {
    let home = home();
    let settings = reader(
        home.path(),
        "import sys\nprint('first')\nprint('the reader broke', file=sys.stderr)\nsys.exit(3)\n",
    );
    let (code, said) = run(Role::Coordinator, home.path(), &settings, GH);
    assert_eq!(code, 2);
    assert!(
        said.starts_with(
            "Blocked: team guard fence could not read the command (the reader broke); "
        ),
        "{said}"
    );
    assert!(said.ends_with("could not decide at classes.\n"), "{said}");
}

#[test]
fn the_reader_reads_the_hook_input_on_stdin_and_its_staged_copy_is_removed() {
    let home = home();
    let settings = reader(
        home.path(),
        "import json, sys\nprint(json.load(sys.stdin)['tool_input']['command'])\nprint('end')\n",
    );
    let platform = platform(home.path());
    let mut host = Host {
        platform: &platform,
        settings: &settings,
    };
    assert_eq!(host.classes(GH.as_bytes()), Ok("gh pr list\n".to_owned()));
    let left = fs::read_dir(home.path().join("tmp"))
        .expect("the temporary directory")
        .count();
    assert_eq!(left, 0);
}

#[test]
fn a_silent_failing_reader_names_its_exit() {
    let home = home();
    let settings = reader(home.path(), "raise SystemExit(4)\n");
    let platform = platform(home.path());
    let mut host = Host {
        platform: &platform,
        settings: &settings,
    };
    let said = match host.classes(GH.as_bytes()) {
        Err(ReaderFailure::Failed(said)) => said,
        other => panic!("not a failed reader: {other:?}"),
    };
    assert!(said.starts_with("fence_rules.py exited "), "{said}");
    assert!(said.contains('4'), "{said}");
}

#[test]
fn an_answer_without_its_end_line_is_refused_and_the_classes_before_it_are_handed_on() {
    let home = home();
    let platform = platform(home.path());
    for (body, expected) in [
        (
            "",
            Err("fence_rules.py ended its answer without its end line"),
        ),
        (
            "print('push')\n",
            Err("fence_rules.py ended its answer without its end line"),
        ),
        (
            "print('push', end='')\nprint('end', end='')\n",
            Err("fence_rules.py ended its answer without its end line"),
        ),
        (
            "print('push')\nprint('ending')\n",
            Err("fence_rules.py ended its answer without its end line"),
        ),
        ("print('end')\n", Ok("")),
        (
            "print('push')\nprint('gh')\nprint('end')\n",
            Ok("push\ngh\n"),
        ),
    ] {
        let settings = reader(home.path(), body);
        let mut host = Host {
            platform: &platform,
            settings: &settings,
        };
        assert_eq!(
            host.classes(GH.as_bytes()),
            expected
                .map(str::to_owned)
                .map_err(|why: &str| ReaderFailure::Failed(why.to_owned())),
            "{body:?}"
        );
    }
}

#[test]
fn records_read_absent_unreadable_and_homeless_states() {
    let home = home();
    let state = home.path().join(".local/state/agent-team");
    fs::write(state.join("probe.json"), "not json").expect("the probe");
    let settings = Settings::default();
    let platform = platform(home.path());
    let mut host = Host {
        platform: &platform,
        settings: &settings,
    };
    let records = host.records();
    assert_eq!(records.record, Reading::Absent);
    assert_eq!(records.probe, Reading::Unreadable);
    assert_eq!(records.fenced, None);
    assert_eq!(records.offline, None);
    assert_eq!(records.homeless, None);
    assert_eq!(records.state_dir, state);

    fs::remove_dir(home.path().join("records")).expect("the records go");
    let records = host.records();
    let homeless = records.homeless.expect("a missing team home");
    assert!(homeless.contains("records"), "{homeless}");
}
