use crate::support::checker;

#[test]
fn version_names_the_tool_and_its_version() {
    let directory = tempfile::tempdir().expect("tempdir");

    let run = checker(directory.path(), &["--version"]);

    assert_eq!(run.code, 0);
    assert_eq!(run.stdout, "comment-check 0.1.0\n");
}
