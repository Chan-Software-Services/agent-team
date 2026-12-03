#![cfg(test)]
#![cfg(unix)]

use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

use serde_json::json;
use team_model::canonical::RepoMoves;
use team_model::error::{Class, Error};
use team_platform::Environment;
use team_platform_linux::LinuxPlatform;
use team_vcs::contract::{Repos, Subject, sample_pr, scripted};
use team_vcs::fake::ScriptedGithub;
use team_vcs::types::{LoginKind, PrState};
use team_vcs::vcs::Vcs;
use tempfile::TempDir;
use vcs_github::gh::{GitHub, LIMIT, Settings};
use vcs_github::login::worker_config_dir;

const SERVING_GH: &str = r#"here=$(dirname "$0")
printf 'GH_CONFIG_DIR=%s\nGH_TOKEN=%s\nGITHUB_TOKEN=%s\nargs=%s\n' \
  "${GH_CONFIG_DIR-(unset)}" "${GH_TOKEN-(unset)}" "${GITHUB_TOKEN-(unset)}" "$*" >"$here/called"
if [ -f "$here/fail" ]; then
  cat "$here/fail" >&2
  exit 1
fi
answer="$here/answers/$(printf '%s' "$2" | tr / _).json"
if [ -f "$answer" ]; then
  cat "$answer"
  exit 0
fi
echo 'gh: Not Found (HTTP 404)' >&2
exit 1
"#;
const SLEEPING: &str = r#"here=$(dirname "$0")
sleep 30 &
echo $! >"$here/helper.part" && mv "$here/helper.part" "$here/helper"
wait
"#;
const SHORT: Duration = Duration::from_millis(200);
const UNREACHABLE: &str = "error connecting to api.github.com";
const MERGED_AT: &str = "2026-12-01T00:00:00Z";

fn stub(path: &Path, body: &str) {
    fs::write(
        path,
        format!("#!/bin/sh\n[ \"$1\" = probe ] && exit 0\n{body}"),
    )
    .expect("the stub is written");
    fs::set_permissions(path, fs::Permissions::from_mode(0o755)).expect("the stub runs");
    for _ in 0..500 {
        match Command::new(path).arg("probe").status() {
            Err(error) if error.kind() == ErrorKind::ExecutableFileBusy => {
                thread::sleep(Duration::from_millis(10));
            }
            status => {
                assert!(
                    status.expect("the stub starts").success(),
                    "the stub probes"
                );
                return;
            }
        }
    }
    panic!("{} stayed open for writing", path.display());
}

fn answer(root: &Path, endpoint: &str, body: &serde_json::Value) {
    let answers = root.join("answers");
    fs::create_dir_all(&answers).expect("the answers directory");
    fs::write(
        answers.join(format!("{}.json", endpoint.replace('/', "_"))),
        body.to_string(),
    )
    .expect("the answer is written");
}

fn settings(root: &Path) -> Settings {
    Settings {
        gh: root.join("gh"),
        git: PathBuf::from("git"),
        home: root.to_path_buf(),
        worker_login_file: root.join("worker-login"),
        limit: LIMIT,
    }
}

fn connect(settings: &Settings) -> Result<GitHub, Error> {
    let platform = LinuxPlatform::new(Environment::inside(&settings.home));
    GitHub::new(settings, Arc::new(platform))
}

fn serve(root: &Path, github: &ScriptedGithub) {
    stub(&root.join("gh"), SERVING_GH);
    if !github.reachable {
        fs::write(root.join("fail"), format!("{UNREACHABLE}\n")).expect("the failure is set");
    }
    for pr in &github.prs {
        let (state, merged_at) = match pr.state {
            PrState::Open => ("open", None),
            PrState::Closed => ("closed", None),
            PrState::Merged => ("closed", Some(MERGED_AT)),
        };
        answer(
            root,
            &format!("repos/{}/pulls/{}", pr.repo, pr.number),
            &json!({
                "html_url": pr.url,
                "number": pr.number,
                "state": state,
                "merged_at": merged_at,
                "head": {"sha": pr.head_sha, "ref": pr.head_branch},
                "base": {"ref": pr.base_branch, "repo": {"full_name": pr.repo}},
            }),
        );
    }
    answer(
        root,
        "rate_limit",
        &json!({"resources": {"core": github.rate_limit}, "rate": github.rate_limit}),
    );
    match github.login.kind {
        LoginKind::Worker => fs::write(
            root.join("worker-login"),
            format!("login={}\n", github.login.name),
        )
        .expect("the worker login is written"),
        LoginKind::Owner => answer(root, "user", &json!({"login": github.login.name})),
    }
}

struct Adapter;

impl Subject for Adapter {
    type Vcs = GitHub;

    fn vcs(root: &Path, github: &ScriptedGithub) -> GitHub {
        serve(root, github);
        connect(&settings(root)).expect("the adapter is made")
    }
}

team_vcs::contract_suite!(Adapter);

fn served(kind: LoginKind) -> (TempDir, GitHub) {
    let root = TempDir::new().expect("a temporary directory");
    let pr = sample_pr("some-owner/a-repo", 7, PrState::Open, &"a".repeat(40));
    let vcs = Adapter::vcs(root.path(), &scripted(vec![pr], kind));
    (root, vcs)
}

fn called(root: &Path) -> String {
    fs::read_to_string(root.join("called")).expect("gh was called")
}

fn helper_is_gone(root: &Path) {
    let helper = fs::read_to_string(root.join("helper")).expect("the helper started");
    let pid = helper.trim();
    let deadline = Instant::now() + Duration::from_secs(10);
    while Command::new("kill")
        .args(["-0", pid])
        .stderr(std::process::Stdio::null())
        .status()
        .expect("kill -0 runs")
        .success()
    {
        assert!(
            Instant::now() < deadline,
            "the helper {pid} outlived the command it served"
        );
        thread::sleep(Duration::from_millis(10));
    }
}

fn words(error: &Error) -> (Class, String) {
    (error.class, error.to_string())
}

#[test]
fn the_worker_runs_gh_on_its_own_config_with_empty_tokens() {
    let (root, vcs) = served(LoginKind::Worker);
    assert!(vcs.rate_limit().is_ok());
    assert_eq!(
        called(root.path()),
        format!(
            "GH_CONFIG_DIR={}\nGH_TOKEN=\nGITHUB_TOKEN=\nargs=api rate_limit\n",
            worker_config_dir(root.path()).display()
        )
    );
}

#[test]
fn the_owner_runs_gh_with_no_login_variable() {
    let (root, vcs) = served(LoginKind::Owner);
    assert!(vcs.login().is_ok());
    assert_eq!(
        called(root.path()),
        "GH_CONFIG_DIR=(unset)\nGH_TOKEN=(unset)\nGITHUB_TOKEN=(unset)\nargs=api user\n"
    );
}

#[test]
fn a_moved_repositorys_answer_reads_under_its_canonical_name() {
    let moves = RepoMoves::embedded();
    let moved = moves.moves.first().expect("the embedded moves name one");
    let canonical = moves.canonical_repo(&moved.from);
    let (root, vcs) = served(LoginKind::Worker);
    let endpoint = format!("repos/{canonical}/pulls/3");
    answer(
        root.path(),
        &endpoint,
        &json!({
            "html_url": format!("https://github.com/{}/pull/3", moved.from),
            "number": 3,
            "state": "open",
            "merged_at": null,
            "head": {"sha": "e".repeat(40), "ref": "feat/moved"},
            "base": {"ref": "dev", "repo": {"full_name": moved.from}},
        }),
    );
    let pr = vcs
        .pr(&format!("https://github.com/{}/pull/3", moved.from))
        .expect("the PR is read");
    assert_eq!(
        (pr.url, pr.repo),
        (format!("https://github.com/{canonical}/pull/3"), canonical)
    );
    assert!(called(root.path()).ends_with(&format!("args=api {endpoint}\n")));
}

#[test]
fn a_server_error_is_unavailable_in_gh_words() {
    let (root, vcs) = served(LoginKind::Worker);
    fs::write(root.path().join("fail"), "\ngh: Server Error (HTTP 502)\n").expect("the failure");
    let error = vcs
        .pr("https://github.com/some-owner/a-repo/pull/7")
        .expect_err("the server fails");
    assert_eq!(
        words(&error),
        (
            Class::Unavailable,
            "gh api repos/some-owner/a-repo/pulls/7 failed: gh: Server Error (HTTP 502)".to_owned()
        )
    );
}

#[test]
fn an_unreadable_answer_is_unavailable() {
    let (root, vcs) = served(LoginKind::Worker);
    fs::write(root.path().join("answers/rate_limit.json"), "<html>").expect("the answer");
    let error = vcs.rate_limit().expect_err("the answer is not JSON");
    assert_eq!(error.class, Class::Unavailable);
    assert!(
        error
            .to_string()
            .starts_with("gh api rate_limit answered what cannot be read: "),
        "{error}"
    );
}

#[test]
fn a_gh_that_outlives_its_limit_is_unavailable() {
    let root = TempDir::new().expect("a temporary directory");
    stub(&root.path().join("gh"), SLEEPING);
    let vcs = connect(&Settings {
        limit: SHORT,
        ..settings(root.path())
    })
    .expect("the adapter is made");
    let started = Instant::now();
    let error = vcs.rate_limit().expect_err("gh outlives its limit");
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "gh is stopped at its limit"
    );
    assert_eq!(
        words(&error),
        (
            Class::Unavailable,
            "gh api rate_limit did not end within 200ms".to_owned()
        )
    );
    helper_is_gone(root.path());
}

#[test]
fn a_git_that_outlives_its_limit_is_unavailable() {
    let root = TempDir::new().expect("a temporary directory");
    let git = root.path().join("git");
    stub(&git, SLEEPING);
    let vcs = connect(&Settings {
        git,
        limit: SHORT,
        ..settings(root.path())
    })
    .expect("the adapter is made");
    let repos = Repos::new();
    let head = repos.git(&["rev-parse", "HEAD"]);
    let started = Instant::now();
    let error = vcs
        .is_ancestor(&repos.bare, &head, &head)
        .expect_err("git outlives its limit");
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "git is stopped at its limit"
    );
    assert_eq!(
        words(&error),
        (
            Class::Unavailable,
            format!(
                "git -C {} merge-base --is-ancestor --end-of-options {head} {head} did not end within 200ms",
                repos.bare.display()
            )
        )
    );
    helper_is_gone(root.path());
}

#[test]
fn a_gh_that_cannot_start_is_unavailable() {
    let root = TempDir::new().expect("a temporary directory");
    let vcs = connect(&settings(root.path())).expect("the adapter is made");
    assert_eq!(
        vcs.rate_limit().expect_err("there is no gh").class,
        Class::Unavailable
    );
}

#[test]
fn a_worker_login_file_that_names_no_login_is_refused() {
    let root = TempDir::new().expect("a temporary directory");
    let file = root.path().join("worker-login");
    fs::write(&file, "login=two words\n").expect("the file is written");
    let refused = |file: &Path| {
        words(&connect(&settings(root.path())).expect_err("no login is named"))
            == (
                Class::Refused,
                format!("{} is not one login=<a GitHub login> line", file.display()),
            )
    };
    assert!(refused(&file));
    fs::remove_file(&file).expect("the file is removed");
    fs::create_dir(&file).expect("a directory in its place");
    assert!(refused(&file));
}
