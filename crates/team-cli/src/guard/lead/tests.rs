use std::path::Path;
use std::time::Duration;

use serde_json::json;
use team_platform::Platform;
use team_platform::fake::FakePlatform;
use tempfile::TempDir;

use super::{LOCK, LOCK_WAIT, Options, lead};
use crate::guard::Settings;

fn start(dir: &Path, lock_wait: Duration) -> (u8, String) {
    let options = Options {
        dir: dir.to_path_buf(),
        prompt: Some(dir.join("prompt.md")),
        lock_wait,
    };
    let input = json!({
        "hook_event_name": "SubagentStart",
        "agent_id": "a1",
        "agent_type": "lead:helper",
    })
    .to_string();
    let settings = Settings {
        lib: None,
        report: None,
    };
    let (mut stdout, mut stderr) = (Vec::new(), Vec::new());
    let code = lead(
        &options,
        Ok(Box::new(FakePlatform::new(dir).expect("a fake platform"))),
        &settings,
        &mut input.as_bytes(),
        &mut stdout,
        &mut stderr,
    );
    (code, String::from_utf8(stderr).expect("text"))
}

#[test]
fn a_lock_that_stays_taken_refuses_the_call() {
    assert_eq!(LOCK_WAIT, Duration::from_secs(10));
    let home = TempDir::new().expect("a directory");
    let session = json!({"calls": true, "session": "0a1b2c"}).to_string();
    std::fs::write(home.path().join("session.json"), session).expect("the session file");
    let holder = FakePlatform::new(home.path()).expect("a fake platform");
    let held = holder
        .lock_exclusive(&home.path().join(LOCK), None)
        .expect("the lock");
    let (code, said) = start(home.path(), Duration::from_millis(50));
    assert_eq!(code, 2, "{said}");
    assert!(
        said.contains("lead.lock was not free within"),
        "the reason in {said}"
    );
    drop(held);
    assert_eq!(start(home.path(), Duration::from_millis(50)).0, 0);
}
