use std::io::Write as _;
use std::path::Path;
use std::process::{Command, Stdio};

use team_model::lease::Lease;

pub fn isolated_git() -> Command {
    let mut git = Command::new("git");
    git.env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE");
    git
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
        .expect("git starts");
    let mut stdin = child.stdin.take().expect("git's input");
    stdin
        .write_all(input.unwrap_or_default())
        .expect("git reads its input");
    drop(stdin);
    let ran = child.wait_with_output().expect("git ends");
    assert!(
        ran.status.success(),
        "git {arguments:?}: {}",
        String::from_utf8_lossy(&ran.stderr)
    );
    String::from_utf8(ran.stdout)
        .expect("git says text")
        .trim()
        .to_owned()
}

pub fn lease_on_origin(root: &Path, records: &Path, lease: &Lease) -> String {
    let origin = root.join("origin.git");
    std::fs::create_dir_all(&origin).expect("the origin's directory");
    git(&origin, &["init", "-q", "--bare"], None);
    git(records, &["init", "-q", "-b", "dev"], None);
    git(records, &["config", "user.name", "test"], None);
    git(
        records,
        &["config", "user.email", "test@example.invalid"],
        None,
    );
    let origin = origin.to_str().expect("a path of text");
    git(records, &["remote", "add", "origin", origin], None);
    push_lease(records, lease)
}

pub fn push_lease(records: &Path, lease: &Lease) -> String {
    let held = git(records, &["ls-remote", "origin", "refs/heads/lease"], None);
    let parent = held.split_whitespace().next();
    let record = serde_json::to_vec_pretty(lease).expect("the lease's bytes");
    let blob = git(records, &["hash-object", "-w", "--stdin"], Some(&record));
    let entry = format!("100644 blob {blob}\tlease.json\n");
    let tree = git(records, &["mktree"], Some(entry.as_bytes()));
    let mut arguments = vec!["commit-tree", &tree, "-m", "lease"];
    arguments.extend(parent.iter().flat_map(|parent| ["-p", *parent]));
    let commit = git(records, &arguments, None);
    let spec = format!("{commit}:refs/heads/lease");
    git(records, &["push", "-q", "origin", &spec], None);
    commit
}
