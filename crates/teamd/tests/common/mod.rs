#![allow(dead_code, reason = "each test file uses its own part of this module")]

use std::fs::{self, File};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use team_model::lease::{LOCK, Lease, PROBE, Probe};
use team_platform::paths::Environment;
use tempfile::TempDir;

pub fn home() -> TempDir {
    tempfile::Builder::new()
        .prefix("teamd-")
        .tempdir_in(fs::canonicalize("/tmp").expect("/tmp resolves"))
        .expect("a temporary home")
}

pub fn team_cli_env() -> impl Iterator<Item = (&'static str, std::ffi::OsString)> {
    std::env::var_os("TEAM_CLI")
        .map(|cli| ("TEAM_CLI", cli))
        .into_iter()
}

pub fn xdg_runtime_dir(home: &Path) -> PathBuf {
    home.join("run")
}

pub fn runtime_dir(home: &Path) -> PathBuf {
    Environment {
        home: home.to_path_buf(),
        team_home: None,
        runtime: cfg!(target_os = "linux").then(|| xdg_runtime_dir(home)),
        temp: None,
        search_path: None,
    }
    .runtime_dir()
}

pub fn lock_lease(state: &Path) -> File {
    fs::create_dir_all(state).expect("the state directory");
    let lease_lock = File::options()
        .write(true)
        .create(true)
        .truncate(false)
        .open(state.join(LOCK))
        .expect("the lease's lock opens");
    lease_lock.lock().expect("the lease's lock");
    lease_lock
}

pub fn write_probe(state: &Path, probe: &Probe) {
    let _lease_lock = lock_lease(state);
    fs::write(
        state.join(PROBE),
        serde_json::to_vec(probe).expect("the probe's bytes"),
    )
    .expect("the probe");
}

pub fn write_registry(records: &Path, projects: &[(&str, &str)]) {
    let text: String = projects
        .iter()
        .map(|(name, more)| {
            format!(
                "[{name}]\nrepo = \"owner/{name}\"\npath = \"projects/{name}\"\nbase = \"dev\"\ndelivery = \"direct-pr\"\nmerge_method = \"merge\"\nrequired_checks = []\ntask_dir = \".scratch/task\"\ndocs = []\ntoolkits = []\n{more}\n[{name}.pool]\nprovider = \"git\"\n\n"
            )
        })
        .collect();
    fs::create_dir_all(records).expect("the records directory");
    fs::write(records.join("projects.toml"), text).expect("the registry");
}

pub fn wait_until_runnable(stub: &Path) {
    for _ in 0..500 {
        match Command::new(stub).arg("probe").status() {
            Err(error) if error.kind() == std::io::ErrorKind::ExecutableFileBusy => {
                std::thread::sleep(std::time::Duration::from_millis(10));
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
    panic!("{} stayed open for writing", stub.display());
}

pub fn isolated_git() -> Command {
    let mut command = Command::new("git");
    command
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE");
    command
}

pub fn git(directory: &Path, arguments: &[&str], input: Option<&[u8]>) -> String {
    let mut child = isolated_git()
        .arg("-C")
        .arg(directory)
        .args(arguments)
        .env("GIT_AUTHOR_NAME", "test")
        .env("GIT_AUTHOR_EMAIL", "test@example.invalid")
        .env("GIT_COMMITTER_NAME", "test")
        .env("GIT_COMMITTER_EMAIL", "test@example.invalid")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("git runs");
    let mut stdin = child.stdin.take().expect("git's stdin");
    if let Some(input) = input {
        stdin.write_all(input).expect("git's input is written");
    }
    drop(stdin);
    let output = child.wait_with_output().expect("git ends");
    assert!(
        output.status.success(),
        "git {arguments:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout)
        .expect("git says text")
        .trim()
        .to_owned()
}

pub fn lease_on_origin(root: &Path, records: &Path, lease: &Lease) -> String {
    let origin = root.join("origin.git");
    fs::create_dir_all(&origin).expect("the origin directory");
    git(&origin, &["init", "-q", "--bare"], None);
    git(records, &["init", "-q", "-b", "dev"], None);
    git(records, &["config", "user.name", "test"], None);
    git(
        records,
        &["config", "user.email", "test@example.invalid"],
        None,
    );
    git(
        records,
        &["remote", "add", "origin", &origin.to_string_lossy()],
        None,
    );
    push_lease(records, lease)
}

pub fn push_lease(records: &Path, lease: &Lease) -> String {
    let listed = git(records, &["ls-remote", "origin", "refs/heads/lease"], None);
    let parent = listed.split_whitespace().next();
    let bytes = serde_json::to_vec_pretty(lease).expect("the lease encodes");
    let blob = git(records, &["hash-object", "-w", "--stdin"], Some(&bytes));
    let tree = git(
        records,
        &["mktree"],
        Some(format!("100644 blob {blob}\tlease.json\n").as_bytes()),
    );
    let mut commit_tree = vec!["commit-tree", tree.as_str(), "-m", "lease"];
    if let Some(parent) = parent {
        commit_tree.extend(["-p", parent]);
    }
    let commit = git(records, &commit_tree, None);
    git(
        records,
        &[
            "push",
            "-q",
            "origin",
            &format!("{commit}:refs/heads/lease"),
        ],
        None,
    );
    commit
}
