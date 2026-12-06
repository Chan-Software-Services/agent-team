#![cfg(test)]

use std::process::Command;

const UPCAST_JQ: &str = include_str!("../../../bin/lib/upcast.jq");

#[test]
fn generate_upcast_jq_prints_the_committed_module_exactly() {
    let output = Command::new(env!("CARGO_BIN_EXE_teamd"))
        .args(["generate", "upcast-jq"])
        .env_clear()
        .output()
        .expect("teamd runs");
    assert_eq!(
        (
            output.status.code(),
            String::from_utf8_lossy(&output.stdout).into_owned(),
            String::from_utf8_lossy(&output.stderr).into_owned(),
        ),
        (Some(0), UPCAST_JQ.to_owned(), String::new()),
        "bin/lib/upcast.jq differs from team-model's rename table: run teamd generate upcast-jq > bin/lib/upcast.jq"
    );
}
