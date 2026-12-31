#![cfg(test)]
#![cfg(unix)]
#![allow(
    clippy::expect_used,
    clippy::panic,
    reason = "a failed expectation is the test's report"
)]

use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

use serde_json::{Value, json};

const REEL: &str = "https://www.instagram.com/reel/C0ffee12345/?igsh=tracker";
const NEWER: &str = "2027.01.02";
const NEWER_SHA256: &str = "a8076d3d28d21e02012b20eaf7dbf75409a6277134439025f282e368e3305abf";

struct Machine {
    dir: tempfile::TempDir,
    role: Option<&'static str>,
}

impl Machine {
    fn new() -> Self {
        let dir = tempfile::tempdir().expect("tempdir");
        for sub in ["home", "bin"] {
            fs::create_dir(dir.path().join(sub)).expect("directory");
        }
        Self { dir, role: None }
    }

    fn acting_as(self, role: &'static str) -> Self {
        Self {
            role: Some(role),
            ..self
        }
    }

    fn at(&self, place: &str) -> PathBuf {
        self.dir.path().join(place)
    }

    fn fetches(&self) -> PathBuf {
        self.at("home/.local/state/agent-team/fetches")
    }

    #[cfg(target_os = "linux")]
    fn logged(&self) -> Vec<Value> {
        fs::read_to_string(self.fetches().join("log.jsonl"))
            .unwrap_or_default()
            .lines()
            .map(|line| serde_json::from_str(line).expect("a JSON line"))
            .collect()
    }

    fn updated_yt_dlp(&self, looked_for: &str) {
        let tools = self.at("home/.local/share/agent-team/fetch");
        let state = self.at("home/.local/state/agent-team/fetch");
        for directory in [&tools, &state] {
            fs::create_dir_all(directory).expect("directory");
        }
        let program = tools.join(format!("yt-dlp-{NEWER}"));
        fs::write(&program, "#!/bin/sh\n").expect("program");
        fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).expect("mode");
        fs::write(
            tools.join("yt-dlp.versions"),
            format!("{NEWER} {NEWER_SHA256}\n"),
        )
        .expect("versions");
        fs::write(state.join("yt-dlp.last"), format!("{looked_for}\n")).expect("last look");
    }

    #[cfg(target_os = "linux")]
    fn stub(&self, program: &str, body: &str) {
        let stub = self.at("bin").join(program);
        fs::write(&stub, format!("#!/bin/sh\n{body}\n")).expect("stub");
        fs::set_permissions(&stub, fs::Permissions::from_mode(0o755)).expect("mode");
    }

    fn run(&self, args: &[&str]) -> Output {
        self.run_with_path(args, self.at("bin"))
    }

    fn run_with_path(&self, args: &[&str], path: impl AsRef<std::ffi::OsStr>) -> Output {
        let mut team = Command::new(env!("CARGO_BIN_EXE_team"));
        team.arg("fetch")
            .args(args)
            .env_clear()
            .env("HOME", self.at("home"))
            .env("PATH", path);
        if let Some(temporary) = std::env::var_os("TMPDIR") {
            team.env("TMPDIR", temporary);
        }
        if let Some(role) = self.role {
            team.env("AGENT_TEAM_ROLE", role);
        }
        team.output().expect("team runs")
    }
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8(output.stdout.clone()).expect("utf-8"),
        String::from_utf8(output.stderr.clone()).expect("utf-8"),
    )
}

fn refused(code: i32, words: &str) -> (Option<i32>, String, String) {
    (Some(code), String::new(), format!("{words}\n"))
}

fn entries(directory: &Path) -> Vec<String> {
    let mut names: Vec<String> = fs::read_dir(directory)
        .map(|entries| {
            entries
                .map(|entry| entry.expect("entry").file_name())
                .map(|name| name.into_string().expect("utf-8"))
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

#[test]
fn a_work_session_fetches_no_link_and_the_rest_do() {
    for role in ["planner", "builder", "reviewer", "ops", "topic", "x"] {
        let machine = Machine::new().acting_as(role);
        for line in [
            &[REEL][..],
            &["--capabilities"],
            &["--install"],
            &["--stats"],
        ] {
            assert_eq!(
                said(&machine.run(line)),
                refused(
                    1,
                    &format!("a {role} session fetches no link: send it to the coordinator")
                ),
                "{role} {line:?}"
            );
        }
        assert_eq!(entries(&machine.at("home")), [""; 0], "{role}");
    }
    for machine in [
        Machine::new(),
        Machine::new().acting_as(""),
        Machine::new().acting_as("assistant"),
        Machine::new().acting_as("coordinator"),
    ] {
        let (code, stdout, stderr) = said(&machine.run(&["--stats"]));
        assert_eq!(
            (code, stdout.as_str(), stderr.as_str()),
            (Some(0), "no fetch is logged yet\n", ""),
            "{:?}",
            machine.role
        );
    }
}

#[test]
fn a_link_the_fetcher_never_reads_is_refused_before_anything_starts() {
    for (link, words) in [
        (
            "file:///etc/passwd",
            "this is no web link: give one http or https address",
        ),
        (
            "reel",
            "this is no web link: give one http or https address",
        ),
        (
            "http://127.0.0.1/",
            "127.0.0.1 is an address of this machine or a private network, which the fetcher never reads",
        ),
        (
            "http://192.168.1.1/",
            "192.168.1.1 is an address of this machine or a private network, which the fetcher never reads",
        ),
    ] {
        let machine = Machine::new();
        assert_eq!(said(&machine.run(&[link])), refused(1, words));
        assert_eq!(entries(&machine.fetches()), [""; 0], "{link}");
    }
}

#[test]
fn a_malformed_list_of_times_exits_2_with_the_specs_words() {
    let eleven = (1..=11)
        .map(|second| format!("0:{second:02}"))
        .collect::<Vec<_>>();
    let eleven = eleven.join(",");
    for times in [
        "12",
        "1:60",
        "0:12.5",
        "0:12, 0:47",
        " 0:12",
        "",
        ",",
        eleven.as_str(),
    ] {
        let machine = Machine::new();
        let (code, stdout, stderr) = said(&machine.run(&[REEL, "--at", times]));
        assert_eq!(
            (code, stdout.as_str()),
            (Some(2), ""),
            "{times:?}: {stderr}"
        );
        assert!(
            stderr.contains("give 1 to 10 times, as 0:12,1:04:30"),
            "{times:?}: {stderr}"
        );
        assert_eq!(entries(&machine.at("home")), [""; 0], "{times:?}");
    }
}

#[test]
fn a_look_needs_a_link_and_the_video_needs_a_look() {
    for line in [
        &["--at", "0:12"][..],
        &["--capabilities", "--at", "0:12"],
        &["--install", "--at", "0:12"],
        &["--stats", "--at", "0:12"],
        &[REEL, "--at", "0:12", "--changes"],
        &[REEL, "--video", "2"],
        &["--video", "2"],
        &[REEL, "--at", "0:12", "--video", "0"],
        &[REEL, "--at", "0:12", "--video", "x"],
        &["--changes"],
        &["--capabilities", "--changes"],
        &["--install", "--changes"],
        &["--stats", "--changes"],
        &[REEL, "--changes", "--video", "0"],
        &[REEL, "--changes", "0:12"],
    ] {
        let machine = Machine::new();
        let (code, stdout, stderr) = said(&machine.run(line));
        assert_eq!((code, stdout.as_str()), (Some(2), ""), "{line:?}: {stderr}");
        assert!(stderr.starts_with("error: "), "{line:?}: {stderr}");
        assert_eq!(entries(&machine.at("home")), [""; 0], "{line:?}");
    }
}

#[test]
#[cfg(target_os = "linux")]
fn a_look_at_a_kind_with_no_video_is_refused_before_the_sandbox_starts() {
    for (link, noun) in [
        ("https://arxiv.org/abs/2401.00001", "paper"),
        ("https://github.com/example/kettles", "repository"),
        ("https://example.com/kettles", "web page"),
    ] {
        for look in [&["--at", "0:12"][..], &["--changes"]] {
            let machine = Machine::new();
            assert_eq!(
                said(&machine.run(&[&[link][..], look].concat())),
                refused(
                    1,
                    &format!(
                        "frames come from a reel or a YouTube video, and this link is a {noun}"
                    )
                ),
                "{link} {look:?}"
            );
            let [logged] = &machine.logged()[..] else {
                panic!("{:?}", machine.logged());
            };
            assert_eq!(logged["result"], json!("no_video"), "{link}");
            assert_eq!(entries(&machine.fetches()), ["log.jsonl"], "{link}");
        }
    }
    for line in [
        &[REEL, "--at", "0:12,0:47", "--video", "2"][..],
        &[REEL, "--changes", "--video", "2", "--json"],
        &["https://youtu.be/C0ffee12345", "--changes"],
    ] {
        let machine = Machine::new();
        let (code, _, stderr) = said(&machine.run(line));
        assert_eq!(code, Some(75), "{line:?}: {stderr}");
        assert!(
            stderr.starts_with("the sandbox does not start here"),
            "{line:?}: {stderr}"
        );
    }
}

#[test]
#[cfg(target_os = "linux")]
fn every_kind_of_link_is_read_in_the_sandbox() {
    for (link, kind) in [
        (REEL, "reel"),
        ("https://www.youtube.com/watch?v=C0ffee12345", "video"),
        ("https://arxiv.org/abs/2401.00001", "paper"),
        ("https://github.com/example/kettles", "repository"),
        ("https://example.com/kettles", "web"),
    ] {
        let machine = Machine::new();
        let (code, _, stderr) = said(&machine.run(&[link]));
        assert_eq!(code, Some(75), "{link}: {stderr}");
        assert!(
            stderr.starts_with("the sandbox does not start here"),
            "{link}: {stderr}"
        );
        let [logged] = &machine.logged()[..] else {
            panic!("{:?}", machine.logged());
        };
        assert_eq!(logged["kind"], json!(kind));
        assert_eq!(logged["result"], json!("sandbox_not_started"), "{link}");
    }
}

#[test]
#[cfg(target_os = "linux")]
fn a_fetch_that_fails_leaves_one_log_line_and_nothing_else() {
    let machine = Machine::new();
    assert_eq!(
        said(&machine.run(&[REEL, "--json"])),
        refused(
            75,
            "the sandbox does not start here, so nothing was fetched: bubblewrap (bwrap) is not on PATH"
        )
    );
    assert_eq!(entries(&machine.fetches()), ["log.jsonl"]);
    let [logged] = &machine.logged()[..] else {
        panic!("{:?}", machine.logged());
    };
    let mut logged = logged.clone();
    assert!(logged["fetched_at"].take().is_string());
    assert!(logged["milliseconds"].take().is_u64());
    assert_eq!(
        logged,
        json!({
            "fetched_at": null,
            "kind": "reel",
            "host": "www.instagram.com",
            "way": null,
            "result": "sandbox_not_started",
            "milliseconds": null,
            "yt_dlp": fetch_sites::pins::YT_DLP.version,
        })
    );
    let mode = |path: &Path| fs::metadata(path).expect("there").permissions().mode() & 0o777;
    assert_eq!(mode(&machine.fetches()), 0o700);
}

#[test]
#[cfg(target_os = "linux")]
fn the_sandbox_starts_this_program_as_fetch_inside() {
    let machine = Machine::new();
    let args = machine.at("args");
    machine.stub(
        "bwrap",
        &format!("printf '%s\\n' \"$@\" >>'{}'", args.display()),
    );
    std::os::unix::fs::symlink("/bin/bash", machine.at("bin/bash")).expect("bash");
    let (code, _, stderr) = said(&machine.run(&[REEL]));
    assert_eq!(code, Some(75), "{stderr}");
    assert!(stderr.contains("run team fetch --install"), "{stderr}");
    let args = fs::read_to_string(args).expect("bwrap started");
    let words: Vec<&str> = args.lines().collect();
    let bound = words
        .windows(2)
        .find(|pair| pair.last() == Some(&"/inside/fetch"))
        .expect("the program is bound");
    assert_eq!(
        fs::canonicalize(bound.first().expect("from")).expect("there"),
        fs::canonicalize(env!("CARGO_BIN_EXE_team")).expect("there")
    );
    assert!(
        words
            .windows(4)
            .any(|four| four == ["--", "/inside/fetch", "fetch-inside", "--"]),
        "{words:?}"
    );
    let work = words
        .windows(2)
        .find(|pair| pair.last() == Some(&"/work"))
        .and_then(|pair| pair.first())
        .expect("the work folder is bound");
    assert!(Path::new(work).starts_with(std::env::temp_dir()), "{work}");
}

#[test]
fn fetch_inside_starts_no_program_outside_the_sandbox() {
    let machine = Machine::new();
    let ran = machine.at("ran");
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args([
            "fetch-inside",
            "--",
            "/bin/sh",
            "-c",
            "echo ran >\"$1\"",
            "sh",
        ])
        .arg(&ran)
        .env("AGENT_TEAM_ROLE", "assistant")
        .output()
        .expect("team runs");
    assert_eq!(
        said(&output),
        refused(
            1,
            "fetch-inside runs only inside the sandbox that team fetch starts"
        )
    );
    assert!(!ran.exists());
}

#[test]
#[cfg(target_os = "linux")]
fn the_sandbox_starts_with_this_program_in_it() {
    let starts = Command::new("bwrap")
        .args(["--ro-bind", "/", "/", "--unshare-all", "/usr/bin/true"])
        .output()
        .is_ok_and(|output| output.status.success());
    if !starts {
        assert!(std::env::var_os("CI").is_none(), "bubblewrap starts in CI");
        println!("skipped: bubblewrap does not start here");
        return;
    }
    let machine = Machine::new();
    let path = std::env::var_os("PATH").expect("PATH");
    let (code, stdout, stderr) = said(&machine.run_with_path(&["--capabilities"], path));
    assert_eq!((code, stderr.as_str()), (Some(0), ""));
    assert!(!stdout.contains("sandbox"), "{stdout}");
    assert!(stdout.contains("yt-dlp"), "{stdout}");
}

#[test]
fn the_capabilities_name_what_each_kind_lacks() {
    let machine = Machine::new();
    let (code, stdout, stderr) = said(&machine.run(&["--capabilities"]));
    assert_eq!((code, stderr.as_str()), (Some(0), ""));
    let lines: Vec<&str> = stdout.lines().collect();
    let [reel, video, paper, repository, web, yt_dlp, installable] = &lines[..] else {
        panic!("{lines:?}");
    };
    for (line, kind) in [
        (reel, "reel"),
        (video, "video"),
        (paper, "paper"),
        (repository, "repository"),
        (web, "web"),
    ] {
        let start = format!("{kind}: cannot be fetched, for lack of bubblewrap");
        assert!(line.starts_with(&start), "{line}");
    }
    assert_eq!(
        *yt_dlp,
        "yt-dlp: not installed, newest release never looked for"
    );
    assert_eq!(
        *installable,
        "team fetch --install puts in place: yt-dlp, whisper-cli, the speech model, the voice detection model"
    );
    let (code, stdout, _) = said(&machine.run(&["--capabilities", "--json"]));
    assert_eq!(code, Some(0));
    let answer: Value = serde_json::from_str(&stdout).expect("JSON");
    assert_eq!(
        answer["yt_dlp"],
        json!({"version": null, "looked_for": null})
    );
    let kinds = answer["kinds"].as_array().expect("kinds");
    assert_eq!(
        kinds.iter().map(|can| &can["kind"]).collect::<Vec<_>>(),
        ["reel", "video", "paper", "repository", "web"]
    );
    for can in kinds {
        assert_eq!(can["extent"], json!("none"));
        assert_eq!(
            can["missing"][0],
            json!({"name": "bubblewrap", "installable": false})
        );
    }
}

#[test]
fn the_capabilities_say_yt_dlps_version_and_when_it_was_last_looked_for() {
    let machine = Machine::new();
    machine.updated_yt_dlp("2027-01-03T08:30:00Z");
    let (code, stdout, stderr) = said(&machine.run(&["--capabilities"]));
    assert_eq!((code, stderr.as_str()), (Some(0), ""));
    let line = "yt-dlp: 2027.01.02, newest release last looked for at 2027-01-03T08:30:00Z";
    assert!(stdout.lines().any(|said| said == line), "{stdout}");

    let (_, stdout, _) = said(&machine.run(&["--capabilities", "--json"]));
    let answer: Value = serde_json::from_str(&stdout).expect("JSON");
    assert_eq!(
        answer["yt_dlp"],
        json!({"version": "2027.01.02", "looked_for": "2027-01-03T08:30:00Z"})
    );
}

#[test]
#[cfg(target_os = "linux")]
fn the_log_names_the_yt_dlp_in_use() {
    let machine = Machine::new();
    machine.updated_yt_dlp("2027-01-03T08:30:00Z");
    said(&machine.run(&[REEL]));
    let [logged] = &machine.logged()[..] else {
        panic!("{:?}", machine.logged());
    };
    assert_eq!(logged["yt_dlp"], json!("2027.01.02"));
}

#[test]
#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
fn the_install_says_what_stopped_it() {
    let machine = Machine::new();
    machine.stub(
        "curl",
        "echo 'curl: (6) Could not resolve host' >&2; exit 6",
    );
    let (code, stdout, stderr) = said(&machine.run(&["--install"]));
    assert_eq!((code, stdout.as_str()), (Some(75), ""));
    assert!(stderr.contains("Could not resolve host"), "{stderr}");
}

#[test]
fn the_stats_count_by_week_kind_and_way() {
    let machine = Machine::new();
    fs::create_dir_all(machine.fetches()).expect("directory");
    let line = |at: &str, kind: &str, way: Option<&str>, result: &str| {
        let way = json!(way);
        format!(
            "{}\n",
            json!({"fetched_at": at, "kind": kind, "host": "example.com", "way": way, "result": result, "milliseconds": 5, "yt_dlp": "1"})
        )
    };
    let log = [
        line(
            "2026-12-06T23:59:59Z",
            "reel",
            Some("yt-dlp audio"),
            "whole",
        ),
        line(
            "2026-12-07T00:00:00Z",
            "reel",
            Some("yt-dlp audio"),
            "whole",
        ),
        line(
            "2026-12-08T00:00:00Z",
            "reel",
            Some("yt-dlp caption"),
            "partial",
        ),
        line(
            "2026-12-09T00:00:00Z",
            "reel",
            Some("yt-dlp audio"),
            "whole",
        ),
        line("2026-12-09T00:00:01Z", "reel", None, "login_wall"),
        line("2026-12-09T00:00:02Z", "reel", None, "login_wall"),
        line("2026-12-09T00:00:03Z", "web", None, "kind_not_read"),
        line("2026-13-09T00:00:03Z", "web", None, "kind_not_read"),
        "{\"fetched_at\":\"2026-12-0".to_owned(),
    ]
    .concat();
    fs::write(machine.fetches().join("log.jsonl"), log).expect("log");
    assert_eq!(
        said(&machine.run(&["--stats"])),
        (
            Some(0),
            "2026-W49 reel: 1 of 1 fetched (yt-dlp audio 1)\n\
             2026-W50 reel: 3 of 5 fetched (yt-dlp audio 2, yt-dlp caption 1), 2 not (login_wall 2)\n\
             2026-W50 web: 0 of 1 fetched, 1 not (kind_not_read 1)\n\
             2 lines of the log could not be read\n"
                .to_owned(),
            String::new()
        )
    );
    let (_, stdout, _) = said(&machine.run(&["--stats", "--json"]));
    let answer: Value = serde_json::from_str(&stdout).expect("JSON");
    assert_eq!(answer["unread_lines"], json!(2));
    assert_eq!(
        answer["weeks"][1],
        json!({
            "week": "2026-W50",
            "kind": "reel",
            "fetches": 5,
            "fetched": 3,
            "ways": {"yt-dlp audio": 2, "yt-dlp caption": 1},
            "failures": {"login_wall": 2},
        })
    );
}
