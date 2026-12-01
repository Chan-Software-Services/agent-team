#![cfg(target_os = "linux")]

use std::io::{self, BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::Duration;

use team_model::error::Class;
use team_platform::{Environment, Platform};
use team_platform_linux::LinuxPlatform;

const BASH_TAKES_IT_AT_ONCE: &str = r#"exec 9>>"$1"; flock -x -n 9"#;
const BASH_HOLDS_IT_UNTIL_STDIN_ENDS: &str = r#"exec 9>>"$1"; flock -x 9; echo held; read -r _"#;

fn bash_takes_it_at_once(lock: &Path) -> io::Result<bool> {
    Command::new("bash")
        .args(["-c", BASH_TAKES_IT_AT_ONCE, "bash"])
        .arg(lock)
        .status()
        .map(|status| status.success())
}

#[test]
fn the_adapters_lock_excludes_bash_flock() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = LinuxPlatform::new(Environment::inside(root.path()));
    let lock = root.path().join("ledger.jsonl.lock");
    let held = platform.lock_exclusive(&lock, None).expect("the lock");
    assert!(
        !bash_takes_it_at_once(&lock).expect("bash"),
        "bash's flock is excluded"
    );
    drop(held);
    assert!(
        bash_takes_it_at_once(&lock).expect("bash"),
        "bash's flock takes it once released"
    );
}

#[test]
fn bash_flock_excludes_the_adapters_lock() {
    let root = tempfile::tempdir().expect("a temporary directory");
    let platform = LinuxPlatform::new(Environment::inside(root.path()));
    let lock = root.path().join("ledger.jsonl.lock");
    let mut bash = Command::new("bash")
        .args(["-c", BASH_HOLDS_IT_UNTIL_STDIN_ENDS, "bash"])
        .arg(&lock)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .expect("bash");
    let mut said = String::new();
    BufReader::new(bash.stdout.take().expect("bash's stdout"))
        .read_line(&mut said)
        .expect("bash's word");
    assert_eq!(said, "held\n");
    let refused = platform
        .lock_exclusive(&lock, Some(Duration::from_millis(150)))
        .expect_err("bash holds it");
    assert_eq!(refused.class, Class::Conflict);
    let mut stdin = bash.stdin.take().expect("bash's stdin");
    stdin.write_all(b"done\n").expect("the word to end");
    drop(stdin);
    assert!(bash.wait().expect("bash ends").success());
    platform
        .lock_exclusive(&lock, Some(Duration::from_secs(5)))
        .expect("the lock once bash ends");
}
