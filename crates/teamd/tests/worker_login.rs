#![cfg(test)]

mod home;

use std::fs;
use std::os::unix::fs::symlink;
use std::path::{Path, PathBuf};

use serde_json::{Value, json};
use team_api::client::REPORT_WAIT;
use team_model::error::Class;
use team_model::report::Report;

use home::Home;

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

fn served_checkout(root: &Path) -> PathBuf {
    let built = built_checkout().join("bin");
    let served = root.join("served");
    mirror(&built, &served.join("bin"), "lib");
    mirror(&built.join("lib"), &served.join("bin/lib"), "worker-login");
    served
}

fn stub_gh(home: &Home, calls: &Path, down: &Path) {
    let answer = json!({
        "html_url": PR_URL,
        "number": 12,
        "state": "open",
        "merged_at": null,
        "head": {"sha": PR_HEAD, "ref": "feat/T1-x"},
        "base": {"ref": "dev", "repo": {"full_name": "owner/proj"}},
    });
    home.stub(
        "gh",
        &format!(
            "#!/bin/sh\nprintf '%s\\n' \"${{GH_CONFIG_DIR-{NO_LOGIN}}}\" >> '{}'\nif [ -e '{}' ]; then\n  echo 'error connecting to api.github.com' >&2\n  exit 1\nfi\nprintf '%s\\n' '{answer}'\n",
            calls.display(),
            down.display()
        ),
    );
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

fn given(calls: &Path) -> Vec<String> {
    fs::read_to_string(calls)
        .unwrap_or_default()
        .lines()
        .map(str::to_owned)
        .collect()
}

#[test]
fn a_pr_report_reaches_gh_with_the_worker_login_of_the_checkout_teamd_serves() {
    let home = Home::new();
    let root = home.root();
    let records = home.records();
    let worktree = root.join("work/T1");
    fs::create_dir_all(worktree.join(".scratch/task/tickets")).expect("the task's tickets");
    fs::write(records.join("projects.toml"), PROJECTS).expect("the registry");
    home.write_ledger(&ledger(&worktree));
    let served = served_checkout(root);
    let worker_login = served.join("bin/lib/worker-login");
    fs::write(&worker_login, "login=served-agents\n").expect("the served worker login");

    let listed = json!([
        {"id": "aaaa1111", "name": "T1-builder-01", "state": "working", "sessionId": MINE, "pid": std::process::id()},
    ]);
    home.stub("claude", &format!("#!/bin/sh\nprintf '%s\\n' '{listed}'\n"));
    let (calls, down) = (root.join("gh-calls"), root.join("github-down"));
    fs::write(&down, "").expect("GitHub is down");
    stub_gh(&home, &calls, &down);

    let program = home.program();
    let service = program.serve_with(&[
        "--no-lease-watch",
        "--no-inbox",
        "--no-heartbeat",
        "--idle-exit",
        "60",
        "--code",
        served.to_str().expect("the served checkout's path"),
    ]);
    let client = program.client();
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
        .report(&report, REPORT_WAIT)
        .expect_err("a pr report GitHub cannot be reached for");
    assert_eq!(later.class(), Class::Unavailable, "{later}");
    let worker_config = root.join("home/.config/agent-team/gh-worker");
    assert_eq!(given(&calls), [worker_config.display().to_string()]);

    fs::remove_file(&worker_login).expect("the served checkout's worker login is off");
    fs::remove_file(&down).expect("GitHub is back");
    let answered = client.report(&report, REPORT_WAIT).expect("the verdict");
    assert_eq!(
        serde_json::to_value(&answered).expect("the verdict")["outcome"],
        Value::from("recorded"),
        "{answered:?}"
    );
    assert_eq!(
        given(&calls),
        [worker_config.display().to_string(), NO_LOGIN.to_owned()]
    );

    assert_eq!(service.stop().code(), Some(0));
}
