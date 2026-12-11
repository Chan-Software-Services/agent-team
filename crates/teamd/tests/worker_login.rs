#![cfg(test)]

mod common;

use std::fs;
use std::os::unix::fs::{PermissionsExt, symlink};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::thread;
use std::time::{Duration, Instant};

use serde_json::{Value, json};
use team_api::client::Client;
use team_model::error::Class;
use team_model::report::Report;

const START_WAIT: Duration = Duration::from_secs(20);
const END_WAIT: Duration = Duration::from_secs(20);
const REPORT_ID: &str = "20261202T213300Z-0a1b2c";
const MINE: &str = "aaaa1111-0000-4000-8000-000000000000";
const PR_URL: &str = "https://github.com/owner/proj/pull/12";
const PR_HEAD: &str = "0123456789abcdef0123456789abcdef01234567";
const NO_LOGIN: &str = "no login config";

fn built_checkout() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../..")
        .canonicalize()
        .expect("the checkout teamd was built in")
}

fn mirror(from: &Path, to: &Path, kept: &str) {
    fs::create_dir_all(to).expect("the mirrored directory");
    for entry in fs::read_dir(from).expect("the built directory") {
        let name = entry.expect("an entry").file_name();
        if name != kept {
            symlink(from.join(&name), to.join(&name)).expect("a mirrored entry");
        }
    }
}

/// A checkout of its own beside the one teamd was built in: its scripts are the built
/// checkout's, its `bin/lib/worker-login` is the test's to write or take away.
fn served_checkout(root: &Path) -> PathBuf {
    let built = built_checkout().join("bin");
    let served = root.join("served");
    mirror(&built, &served.join("bin"), "lib");
    mirror(&built.join("lib"), &served.join("bin/lib"), "worker-login");
    served
}

fn stub(bin: &Path, name: &str, script: &str) {
    let path = bin.join(name);
    fs::write(
        &path,
        format!("#!/bin/sh\n[ \"$1\" = probe ] && exit 0\n{script}"),
    )
    .expect("the stub");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o755)).expect("its mode");
    for _ in 0..500 {
        match Command::new(&path).arg("probe").status() {
            Err(error) if error.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(status.expect("the stub starts").success(), "{name} probes");
                return;
            }
        }
    }
    panic!("{} stayed open for writing", path.display());
}

/// A `gh` that writes the login config each call was given, then fails while `down` is
/// there and answers the PR once it is gone.
fn stub_gh(bin: &Path, calls: &Path, down: &Path) {
    let answer = json!({
        "html_url": PR_URL,
        "number": 12,
        "state": "open",
        "merged_at": null,
        "head": {"sha": PR_HEAD, "ref": "feat/T1-x"},
        "base": {"ref": "dev", "repo": {"full_name": "owner/proj"}},
    });
    stub(
        bin,
        "gh",
        &format!(
            "printf '%s\\n' \"${{GH_CONFIG_DIR-{NO_LOGIN}}}\" >> '{}'\nif [ -e '{}' ]; then\n  echo 'error connecting to api.github.com' >&2\n  exit 1\nfi\nprintf '%s\\n' '{answer}'\n",
            calls.display(),
            down.display()
        ),
    );
}

fn link_tool(bin: &Path, name: &str) {
    let tool = std::env::split_paths(&std::env::var_os("PATH").expect("the tests' PATH"))
        .map(|directory| directory.join(name))
        .find(|tool| tool.is_file())
        .expect("the tool on the tests' PATH");
    symlink(tool, bin.join(name)).expect("the tool beside the stubs");
}

fn ledger(worktree: &Path) -> String {
    let worktree = worktree.to_string_lossy();
    format!(
        "{}\n{}\n",
        json!({
            "ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "opened", "project": "proj",
            "path": "feature", "type": "feat", "title": "X", "branch": "feat/T1-x", "base": "dev",
            "base_sha": "0123456", "worktree": worktree,
        }),
        json!({
            "ts": "2026-12-01T00:00:00Z", "task": "T1", "event": "launch", "role": "builder",
            "session": "aaaa1111", "toolkits": [], "worktree": worktree, "ticket": "01",
            "brief": "brief-build-01",
        }),
    )
}

const PROJECTS: &str = concat!(
    "[proj]\n",
    "repo = \"owner/proj\"\n",
    "path = \"projects/proj\"\n",
    "base = \"dev\"\n",
    "delivery = \"direct-pr\"\n",
    "merge_method = \"merge\"\n",
    "required_checks = []\n",
    "task_dir = \".scratch/task\"\n",
    "docs = []\n",
    "toolkits = []\n",
    "pool = { provider = \"git\", slots = [\"slots/proj/1\"] }\n",
);

fn connect(root: &Path, records: &Path, service: &mut Child) -> Client {
    let started = Instant::now();
    loop {
        match Client::connect(&common::runtime_dir(root), records) {
            Ok(client) => return client,
            Err(error) => {
                assert!(
                    service.try_wait().expect("the service's state").is_none(),
                    "teamd serve ended before answering"
                );
                assert!(
                    started.elapsed() < START_WAIT,
                    "teamd serve did not answer: {error}"
                );
                thread::sleep(Duration::from_millis(20));
            }
        }
    }
}

fn terminate(service: &mut Child) -> Option<i32> {
    let status = Command::new("kill")
        .args(["-TERM", &service.id().to_string()])
        .status()
        .expect("kill runs");
    assert!(status.success());
    let started = Instant::now();
    loop {
        if let Some(status) = service.try_wait().expect("the service's state") {
            return status.code();
        }
        assert!(started.elapsed() < END_WAIT, "teamd serve did not end");
        thread::sleep(Duration::from_millis(20));
    }
}

fn given(calls: &Path) -> Vec<String> {
    fs::read_to_string(calls)
        .unwrap_or_default()
        .lines()
        .map(str::to_owned)
        .collect()
}

#[test]
fn a_pr_report_reaches_gh_with_the_worker_login_of_the_checkout_teamd_serves() {
    let directory = common::home();
    let root = directory.path();
    let records = root.join("records");
    fs::create_dir_all(&records).expect("the team home");
    fs::create_dir_all(common::xdg_runtime_dir(root)).expect("the runtime directory");
    let worktree = root.join("work/T1");
    fs::create_dir_all(worktree.join(".scratch/task/tickets")).expect("the task's tickets");
    fs::write(records.join("projects.toml"), PROJECTS).expect("the registry");
    fs::write(records.join("ledger.jsonl"), ledger(&worktree)).expect("the ledger");
    let served = served_checkout(root);
    let worker_login = served.join("bin/lib/worker-login");
    fs::write(&worker_login, "login=served-agents\n").expect("the served worker login");

    let bin = root.join("bin");
    fs::create_dir_all(&bin).expect("the stub directory");
    let listed = json!([
        {"id": "aaaa1111", "name": "T1-builder-01", "state": "working", "sessionId": MINE, "pid": std::process::id()},
    ]);
    stub(&bin, "claude", &format!("printf '%s\\n' '{listed}'\n"));
    let (calls, down) = (root.join("gh-calls"), root.join("github-down"));
    fs::write(&down, "").expect("GitHub is down");
    stub_gh(&bin, &calls, &down);
    for tool in ["bash", "jq", "python3"] {
        link_tool(&bin, tool);
    }

    let mut service = Command::new(env!("CARGO_BIN_EXE_teamd"))
        .args(["serve", "--no-inbox", "--idle-exit", "60", "--code"])
        .arg(&served)
        .env_clear()
        .env("HOME", root)
        .env("TEAM_HOME", &records)
        .env("XDG_RUNTIME_DIR", common::xdg_runtime_dir(root))
        .env("TMPDIR", common::xdg_runtime_dir(root))
        .env("PATH", format!("{}:/usr/bin:/bin", bin.display()))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .expect("teamd serve starts");
    let client = connect(root, &records, &mut service);
    let report: Report = serde_json::from_value(json!({
        "id": REPORT_ID,
        "task": "T1",
        "session": "T1-builder-01",
        "session_id": MINE,
        "kind": "pr",
        "fields": {"url": PR_URL},
        "at": "2026-12-02T21:33:00Z",
    }))
    .expect("a pr report");

    let later = client
        .report(&report)
        .expect_err("a pr report GitHub cannot be reached for");
    assert_eq!(later.class, Class::Unavailable, "{later}");
    let worker_config = root.join(".config/agent-team/gh-worker");
    assert_eq!(given(&calls), [worker_config.display().to_string()]);

    fs::remove_file(&worker_login).expect("the served checkout's worker login is off");
    fs::remove_file(&down).expect("GitHub is back");
    let answered = client.report(&report).expect("the verdict");
    assert_eq!(
        serde_json::to_value(&answered).expect("the verdict")["outcome"],
        Value::from("recorded"),
        "{answered:?}"
    );
    assert_eq!(
        given(&calls),
        [worker_config.display().to_string(), NO_LOGIN.to_owned()]
    );

    assert_eq!(terminate(&mut service), Some(0));
}
