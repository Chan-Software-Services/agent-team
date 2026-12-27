#![cfg(test)]
#![cfg(target_os = "linux")]

use std::process::{Command, Output};

fn inside(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_fetch-inside"))
        .args(args)
        .output()
        .unwrap()
}

#[test]
fn it_answers_as_the_tool_did() {
    let ran = inside(&["/bin/sh", "-c", "echo out; echo err >&2; exit 7"]);
    assert_eq!(ran.status.code(), Some(7));
    assert_eq!(ran.stdout, b"out\n");
    assert_eq!(ran.stderr, b"err\n");
}

#[test]
fn a_signal_that_ended_the_tool_is_its_number_over_128() {
    let ran = inside(&["/bin/sh", "-c", "kill -KILL $$"]);
    assert_eq!(ran.status.code(), Some(137));
}

#[test]
fn a_tool_that_is_not_there_is_127_and_said() {
    for args in [&["/nowhere/tool"][..], &[]] {
        let ran = inside(args);
        assert_eq!(ran.status.code(), Some(127), "{args:?}");
        assert!(ran.stderr.starts_with(b"fetch-inside: "), "{args:?}");
    }
}

#[test]
fn the_tool_has_no_core_dump_and_bounded_files_and_data() {
    let ran = inside(&[
        "/usr/bin/bash",
        "-c",
        "ulimit -Sc; ulimit -Hc; ulimit -Sf; ulimit -Hf; ulimit -Sd; ulimit -Hd",
    ]);
    assert_eq!(
        String::from_utf8(ran.stdout).unwrap(),
        "0\n0\n524288\n524288\n4194304\n4194304\n"
    );
}
