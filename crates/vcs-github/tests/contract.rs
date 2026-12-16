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
use team_platform::fake::FakePlatform;
use team_vcs::contract::{Repos, Subject, sample_pr, scripted};
use team_vcs::fake::ScriptedGithub;
use team_vcs::types::{Capabilities, LoginKind, PrState, ReviewerApp};
use team_vcs::vcs::Vcs;
use tempfile::TempDir;
use vcs_github::gh::{GitHub, LIMIT, RECORD_LIMIT, Settings};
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
        reviewer_app_file: root.join("review-app"),
        reviewer_app_repos_file: root.join("review-app-repos"),
        limit: LIMIT,
        record_limit: RECORD_LIMIT,
    }
}

fn connect(settings: &Settings) -> Result<GitHub, Error> {
    let platform = FakePlatform::new(&settings.home)?;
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
    if let Some(app) = &github.capabilities.reviewer_app {
        fs::write(
            root.join("review-app"),
            format!("id={}\nslug={}\n", app.id, app.name),
        )
        .expect("the reviewer App is written");
        let repos: String = github
            .capabilities
            .reviewer_app_repos
            .iter()
            .map(|repo| format!("{repo}\n"))
            .collect();
        fs::write(
            root.join("review-app-repos"),
            format!("# listed\n\n{repos}"),
        )
        .expect("the reviewer App's repositories are written");
    }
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

mod records {
    use std::fs;
    use std::path::Path;
    use std::process::Command;
    use std::time::{Duration, Instant};

    use team_model::error::Class;
    use team_vcs::contract::{FILE, REF, Repos};
    use team_vcs::types::{Record, RecordRead, RecordWrite};
    use team_vcs::vcs::Vcs;
    use tempfile::TempDir;
    use vcs_github::gh::{GitHub, Settings};

    use super::{SHORT, SLEEPING, connect, helper_is_gone, settings, stub};

    const SECRET: &str = "s3cret-word";
    const SAYS_CREDENTIALS: &str = r#"here=$(dirname "$0")
fatal() {
  printf "fatal: unable to access 'https://worker:s3cret-word@host.invalid/x.git/': refused\n" >&2
  exit 128
}
case "$3" in
  hash-object|mktree) cat >/dev/null; echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ;;
  commit-tree) echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ;;
  push)
    [ -f "$here/reject" ] || fatal
    printf 'To https://worker:s3cret-word@host.invalid/x.git\n'
    printf '!\tbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb:refs/heads/records\t[remote rejected] (https://worker:s3cret-word@host.invalid/x said no)\n'
    printf 'Done\n'
    exit 1 ;;
  *) fatal ;;
esac
"#;

    const FAILING_UPDATE_REF: &str = r#"if [ "$3" = update-ref ]; then
  echo "fatal: cannot lock ref '$4': File exists" >&2
  exit 128
fi
exec git "$@"
"#;

    const REFUSED_BY_HELPER: &str = r#"case "$3" in
  hash-object|mktree) cat >/dev/null; echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; exit 0 ;;
  commit-tree) echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; exit 0 ;;
esac
printf 'error: records login: ~/.config/agent-team/records-token holds no fine-grained token\n' >&2
printf "fatal: credential helper '!f() { :; }; f' told us to quit\n" >&2
exit 128
"#;

    const REFUSED_BY_GITHUB: &str = r#"case "$3" in
  hash-object|mktree) cat >/dev/null; echo aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; exit 0 ;;
  commit-tree) echo bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb; exit 0 ;;
esac
printf "remote: Invalid username or password.\n" >&2
printf "fatal: Authentication failed for 'https://worker:s3cret-word@host.invalid/o/r.git/'\n" >&2
exit 128
"#;

    fn record<'a>(bytes: &'a [u8], parent: Option<&'a str>) -> Record<'a> {
        Record {
            file: FILE,
            bytes,
            parent,
            message: "a record is written",
        }
    }

    fn adapter(root: &Path) -> GitHub {
        connect(&settings(root)).expect("the adapter is made")
    }

    fn written(answer: Result<RecordWrite, team_model::error::Error>) -> String {
        match answer.expect("the write is answered") {
            RecordWrite::Written(tip) => tip,
            other @ (RecordWrite::Rejected(_)
            | RecordWrite::Unreachable(_)
            | RecordWrite::LoginRefused(_)) => {
                panic!("the record is not written: {other:?}")
            }
        }
    }

    fn git_in(dir: &Path, arguments: &[&str]) -> String {
        let output = Command::new("git")
            .arg("-C")
            .arg(dir)
            .args(arguments)
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .output()
            .expect("git starts");
        assert!(
            output.status.success(),
            "git {arguments:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        String::from_utf8_lossy(&output.stdout).into_owned()
    }

    fn checkout(home: &Path) -> Vec<String> {
        [
            &["symbolic-ref", "HEAD"][..],
            &["ls-files", "-s"],
            &["diff", "--cached"],
            &["diff"],
            &["status", "--porcelain", "--untracked-files=all"],
            &[
                "for-each-ref",
                "--format=%(refname) %(objectname)",
                "--exclude=refs/remotes/origin/records",
            ],
        ]
        .iter()
        .map(|arguments| git_in(home, arguments))
        .collect()
    }

    #[test]
    fn a_record_write_leaves_the_checked_out_branch_index_and_working_tree_untouched() {
        let root = TempDir::new().expect("a temporary directory");
        let vcs = adapter(root.path());
        let repos = Repos::new();
        let home = repos.home();
        repos.write("base.txt", "one\nstaged\nthree\n");
        let _ = repos.git(&["add", "base.txt"]);
        repos.write("base.txt", "one\nstaged\nand not\n");
        repos.write("loose.txt", "untracked\n");
        let before = checkout(home);
        let first = written(vcs.write_record(home, "origin", REF, record(b"first\n", None)));
        let tip = written(vcs.write_record(home, "origin", REF, record(b"second\n", Some(&first))));
        assert_eq!(checkout(home), before, "only the tracking ref moved");
        assert_eq!(
            fs::read_to_string(home.join("base.txt")).expect("the file reads"),
            "one\nstaged\nand not\n"
        );
        assert!(!home.join(FILE).exists(), "the record is not checked out");
        assert_eq!(
            git_in(home, &["rev-parse", "refs/remotes/origin/records"]).trim(),
            tip
        );
        assert_eq!(
            git_in(&repos.bare, &["rev-parse", "refs/heads/records"]).trim(),
            tip
        );
    }

    #[test]
    fn a_push_that_landed_is_written_though_its_tracking_ref_cannot_move() {
        let root = TempDir::new().expect("a temporary directory");
        let git = root.path().join("git");
        stub(&git, FAILING_UPDATE_REF);
        let vcs = connect(&Settings {
            git,
            ..settings(root.path())
        })
        .expect("the adapter is made");
        let repos = Repos::new();
        let tip = written(vcs.write_record(repos.home(), "origin", REF, record(b"on\n", None)));
        assert_eq!(
            git_in(&repos.bare, &["rev-parse", "refs/heads/records"]).trim(),
            tip
        );
        assert_eq!(
            adapter(root.path())
                .read_record(repos.home(), "origin", REF, FILE)
                .ok(),
            Some(RecordRead::Found {
                tip: tip.clone(),
                bytes: b"on\n".to_vec()
            })
        );
        assert_eq!(
            git_in(repos.home(), &["rev-parse", "refs/remotes/origin/records"]).trim(),
            tip,
            "the next read moves the tracking ref"
        );
    }

    #[test]
    fn a_read_fetches_a_tip_written_elsewhere_and_moves_only_its_tracking_ref() {
        let root = TempDir::new().expect("a temporary directory");
        let vcs = adapter(root.path());
        let repos = Repos::new();
        let home = repos.home();
        let elsewhere = root.path().join("elsewhere");
        let _ = git_in(
            root.path(),
            &[
                "clone",
                "-q",
                &repos.bare.to_string_lossy(),
                &elsewhere.to_string_lossy(),
            ],
        );
        for (key, value) in [
            ("user.name", "Other"),
            ("user.email", "other@example.invalid"),
        ] {
            let _ = git_in(&elsewhere, &["config", key, value]);
        }
        let tip = written(vcs.write_record(&elsewhere, "origin", REF, record(b"far\n", None)));
        assert!(
            Command::new("git")
                .arg("-C")
                .arg(home)
                .args(["cat-file", "-e", &format!("{tip}^{{commit}}")])
                .status()
                .is_ok_and(|status| !status.success()),
            "the tip is not local before the read"
        );
        let before = checkout(home);
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Found {
                tip: tip.clone(),
                bytes: b"far\n".to_vec()
            })
        );
        assert_eq!(checkout(home), before, "only the tracking ref moved");
        assert_eq!(
            git_in(home, &["rev-parse", "refs/remotes/origin/records"]).trim(),
            tip
        );
        assert!(
            !home.join(".git/FETCH_HEAD").exists(),
            "the fetch writes no FETCH_HEAD"
        );
    }

    #[test]
    fn a_read_stands_on_origins_answer_though_its_tracking_ref_is_locked() {
        let root = TempDir::new().expect("a temporary directory");
        let vcs = adapter(root.path());
        let repos = Repos::new();
        let home = repos.home();
        let tip = written(vcs.write_record(home, "origin", REF, record(b"held\n", None)));
        let lock = home.join(".git/refs/remotes/origin/records.lock");
        fs::write(&lock, "").expect("the stale lock is left");
        let found = || {
            Some(RecordRead::Found {
                tip: tip.clone(),
                bytes: b"held\n".to_vec(),
            })
        };
        assert_eq!(vcs.read_record(home, "origin", REF, FILE).ok(), found());
        let _ = git_in(&repos.bare, &["update-ref", "-d", "refs/heads/records"]);
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Absent),
            "origin has no branch: absent, though the ref cannot be dropped"
        );
        fs::remove_file(&lock).expect("the lock goes");
        let _ = git_in(&repos.bare, &["update-ref", "refs/heads/records", &tip]);
        assert_eq!(vcs.read_record(home, "origin", REF, FILE).ok(), found());
    }

    #[test]
    fn a_read_of_a_tip_not_held_here_stands_on_origins_answer_though_its_tracking_ref_is_locked() {
        let root = TempDir::new().expect("a temporary directory");
        let vcs = adapter(root.path());
        let repos = Repos::new();
        let home = repos.home();
        let held = written(vcs.write_record(home, "origin", REF, record(b"held\n", None)));
        let elsewhere = root.path().join("elsewhere");
        let _ = git_in(
            root.path(),
            &[
                "clone",
                "-q",
                &repos.bare.to_string_lossy(),
                &elsewhere.to_string_lossy(),
            ],
        );
        for (key, value) in [
            ("user.name", "Other"),
            ("user.email", "other@example.invalid"),
        ] {
            let _ = git_in(&elsewhere, &["config", key, value]);
        }
        let tip =
            written(vcs.write_record(&elsewhere, "origin", REF, record(b"far\n", Some(&held))));
        let lock = home.join(".git/refs/remotes/origin/records.lock");
        fs::write(&lock, "").expect("the stale lock is left");
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Found {
                tip: tip.clone(),
                bytes: b"far\n".to_vec()
            }),
            "a tip not held here is read from origin, though the tracking ref cannot move"
        );
        fs::remove_file(&lock).expect("the lock goes");
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Found {
                tip: tip.clone(),
                bytes: b"far\n".to_vec()
            })
        );
        assert_eq!(
            git_in(home, &["rev-parse", "refs/remotes/origin/records"]).trim(),
            tip,
            "the next read moves the tracking ref"
        );
    }

    #[test]
    fn a_refused_records_login_is_told_from_an_unreachable_origin() {
        for (name, body, said) in [
            (
                "the helper's own line",
                REFUSED_BY_HELPER,
                "git ls-remote: records login: ~/.config/agent-team/records-token holds no fine-grained token",
            ),
            (
                "a GitHub refusal",
                REFUSED_BY_GITHUB,
                "git ls-remote: Authentication failed for 'https://host.invalid/o/r.git/'",
            ),
        ] {
            let root = TempDir::new().expect("a temporary directory");
            let git = root.path().join("git");
            stub(&git, body);
            let vcs = connect(&Settings {
                git,
                ..settings(root.path())
            })
            .expect("the adapter is made");
            let home = root.path();
            match vcs.read_record(home, "origin", REF, FILE) {
                Ok(RecordRead::LoginRefused(reason)) => assert_eq!(reason, said, "{name}"),
                other => panic!("{name}: the read is {other:?}"),
            }
            match vcs.write_record(home, "origin", REF, record(b"held\n", None)) {
                Ok(RecordWrite::LoginRefused(reason)) => {
                    assert!(reason.starts_with("git push: "), "{name}: {reason}");
                    assert!(!reason.contains(SECRET), "{name}: {reason}");
                }
                other => panic!("{name}: the write is {other:?}"),
            }
        }
    }

    #[test]
    fn a_ref_gone_from_the_remote_drops_its_tracking_ref() {
        let root = TempDir::new().expect("a temporary directory");
        let vcs = adapter(root.path());
        let repos = Repos::new();
        let home = repos.home();
        let _ = written(vcs.write_record(home, "origin", REF, record(b"held\n", None)));
        let _ = git_in(&repos.bare, &["update-ref", "-d", "refs/heads/records"]);
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::Absent)
        );
        assert_eq!(
            git_in(home, &["for-each-ref", "refs/remotes/origin/records"]),
            ""
        );
    }

    #[test]
    fn a_repository_without_the_remote_has_no_remote() {
        let root = TempDir::new().expect("a temporary directory");
        let vcs = adapter(root.path());
        let repos = Repos::new();
        let home = repos.home();
        let _ = git_in(home, &["remote", "remove", "origin"]);
        assert_eq!(
            vcs.read_record(home, "origin", REF, FILE).ok(),
            Some(RecordRead::NoRemote)
        );
    }

    #[test]
    fn a_reason_never_holds_a_urls_credentials() {
        let root = TempDir::new().expect("a temporary directory");
        let git = root.path().join("git");
        stub(&git, SAYS_CREDENTIALS);
        let vcs = connect(&Settings {
            git,
            ..settings(root.path())
        })
        .expect("the adapter is made");
        let home = root.path();
        let held = |reason: &str| {
            assert!(!reason.contains(SECRET), "{reason}");
            assert!(!reason.contains("worker:"), "{reason}");
        };
        match vcs.read_record(home, "origin", REF, FILE) {
            Ok(RecordRead::Unreachable(reason)) => {
                assert_eq!(
                    reason,
                    "git ls-remote: unable to access 'https://host.invalid/x.git/': refused"
                );
            }
            other => panic!("the read is {other:?}"),
        }
        match vcs.write_record(home, "origin", REF, record(b"held\n", None)) {
            Ok(RecordWrite::Unreachable(reason)) => held(&reason),
            other => panic!("the write is {other:?}"),
        }
        fs::write(root.path().join("reject"), "").expect("the rejection is set");
        match vcs.write_record(home, "origin", REF, record(b"held\n", None)) {
            Ok(RecordWrite::Rejected(reason)) => {
                assert_eq!(reason, "[remote rejected] (https://host.invalid/x said no)")
            }
            other => panic!("the write is {other:?}"),
        }
        let error = vcs
            .file_at(home, &"2".repeat(40), FILE)
            .expect_err("git fails");
        assert_eq!(error.class, Class::Refused);
        held(&error.to_string());
        let remote = format!("https://worker:{SECRET}@host.invalid/x.git");
        let error = vcs.file_at(home, &remote, FILE).expect_err("git fails");
        held(&error.to_string());
    }

    #[test]
    fn a_record_call_that_outlives_its_limit_is_unreachable() {
        let root = TempDir::new().expect("a temporary directory");
        let git = root.path().join("git");
        stub(&git, SLEEPING);
        let vcs = connect(&Settings {
            git,
            record_limit: SHORT,
            ..settings(root.path())
        })
        .expect("the adapter is made");
        let started = Instant::now();
        assert_eq!(
            vcs.read_record(root.path(), "origin", REF, FILE).ok(),
            Some(RecordRead::Unreachable(
                "git ls-remote: no answer in 200ms".to_owned()
            ))
        );
        assert!(
            started.elapsed() < Duration::from_secs(4),
            "git is stopped at its limit"
        );
        helper_is_gone(root.path());
    }
}

#[test]
fn settings_name_the_checkouts_three_config_files() {
    let settings = Settings::new(Path::new("/home"), Path::new("/code"));
    assert_eq!(
        (
            settings.worker_login_file,
            settings.reviewer_app_file,
            settings.reviewer_app_repos_file
        ),
        (
            PathBuf::from("/code/bin/lib/worker-login"),
            PathBuf::from("/code/bin/lib/review-app"),
            PathBuf::from("/code/bin/lib/review-app-repos")
        )
    );
}

fn capabilities_of(app: Option<&str>, repos: Option<&str>) -> Result<Capabilities, Error> {
    let (root, vcs) = served(LoginKind::Worker);
    for (name, text) in [("review-app", app), ("review-app-repos", repos)] {
        if let Some(text) = text {
            fs::write(root.path().join(name), text).expect("the file is written");
        }
    }
    vcs.capabilities()
}

#[test]
fn no_reviewer_app_file_is_the_app_off_and_its_repositories_are_not_read() {
    assert_eq!(
        capabilities_of(None, None).ok(),
        Some(Capabilities::default())
    );
    assert_eq!(
        capabilities_of(None, Some("not a repository\n")).ok(),
        Some(Capabilities::default())
    );
}

#[test]
fn a_reviewer_app_file_that_is_not_an_id_and_a_slug_is_refused_naming_the_file() {
    let (root, vcs) = served(LoginKind::Worker);
    let file = root.path().join("review-app");
    for bad in [
        "id=7\n",
        "id=0\nslug=a\n",
        "id=7\nslug=A\n",
        "id=7\nslug=a\n\n",
    ] {
        fs::write(&file, bad).expect("the file is written");
        let error = vcs.capabilities().expect_err(bad);
        assert_eq!(
            words(&error),
            (
                Class::Refused,
                format!(
                    "{} is not one id=<n> line and one slug=<s> line",
                    file.display()
                )
            ),
            "{bad:?}"
        );
    }
    fs::remove_file(&file).expect("the file goes");
    fs::create_dir(&file).expect("a directory in its place");
    assert_eq!(
        words(&vcs.capabilities().expect_err("a directory")).0,
        Class::Refused
    );
}

#[test]
fn a_repositories_file_that_cannot_be_read_or_is_a_link_to_nothing_is_refused_naming_the_file() {
    let (root, vcs) = served(LoginKind::Worker);
    fs::write(root.path().join("review-app"), "id=7\nslug=a-reviewer\n").expect("the app is on");
    let file = root.path().join("review-app-repos");
    fs::create_dir(&file).expect("a directory in its place");
    let refused = |what: &str| {
        let error = vcs.capabilities().expect_err(what);
        assert_eq!(
            words(&error),
            (
                Class::Refused,
                format!(
                    "{} is not one <owner>/<name> line per repository",
                    file.display()
                )
            ),
            "{what}"
        );
    };
    refused("a directory");
    fs::remove_dir(&file).expect("the directory goes");
    std::os::unix::fs::symlink(root.path().join("gone"), &file).expect("a link to nothing");
    refused("a link to nothing");
    fs::remove_file(&file).expect("the link goes");
    assert_eq!(
        vcs.capabilities().ok().map(|held| held.reviewer_app_repos),
        Some(Vec::new()),
        "no file lists none"
    );
}

#[test]
fn a_repositories_file_that_names_no_owner_and_name_is_refused_while_the_app_is_on() {
    let on = "id=7\nslug=a-reviewer\n";
    let error =
        capabilities_of(Some(on), Some("some-owner/a-repo\nbroken\n")).expect_err("a broken line");
    assert_eq!(error.class, Class::Refused);
    assert!(
        error
            .to_string()
            .ends_with("review-app-repos is not one <owner>/<name> line per repository"),
        "{error}"
    );
    assert_eq!(
        capabilities_of(Some(on), Some("# only a comment\n")).ok(),
        Some(Capabilities {
            reviewer_app: Some(ReviewerApp {
                id: 7,
                name: "a-reviewer".to_owned()
            }),
            reviewer_app_repos: Vec::new(),
        })
    );
    assert_eq!(
        capabilities_of(Some(on), None)
            .ok()
            .map(|held| held.reviewer_app_repos),
        Some(Vec::new()),
        "no repositories file lists none"
    );
}
