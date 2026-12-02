use std::ffi::OsString;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::Path;

use harness_claude_code::verbs::{ClaudeCode, Places};
use team_platform::Environment;
use team_platform::fake::FakePlatform;

pub fn claude_code(root: &Path, stub: &str) -> ClaudeCode {
    let bin = root.join("bin");
    fs::create_dir_all(&bin).expect("the stub's directory");
    let program = bin.join("claude");
    fs::write(&program, stub).expect("the stub");
    fs::set_permissions(&program, fs::Permissions::from_mode(0o755)).expect("the stub's mode");
    let mut places = Places::of(&Environment::inside(root), 1000);
    let mut path = OsString::from(&bin);
    path.push(":/usr/bin:/bin");
    places.environment = vec![(OsString::from("PATH"), path)];
    let platform = FakePlatform::new(root).expect("a fake platform inside the root");
    ClaudeCode::new(Box::new(platform), places)
}
