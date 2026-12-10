use crate::support::checker;

#[test]
fn version_names_the_tool_and_its_version() {
    let directory = tempfile::tempdir().expect("tempdir");

    let run = checker(directory.path(), &["--version"]);

    assert_eq!(run.code, 0);
    assert_eq!(
        run.stdout,
        format!("comment-check {}\n", env!("CARGO_PKG_VERSION"))
    );
}

#[test]
fn a_command_line_that_cannot_be_parsed_is_a_usage_error() {
    let directory = tempfile::tempdir().expect("tempdir");

    for arguments in [
        &[][..],
        &["unknown"],
        &["check", "--unknown"],
        &["baseline", "--init", "--base", "HEAD"],
    ] {
        let run = checker(directory.path(), arguments);

        assert_eq!((run.code, run.stdout.as_str()), (2, ""), "{run:?}");
        assert!(run.stderr.contains("Usage: comment-check"), "{run:?}");
    }
}
