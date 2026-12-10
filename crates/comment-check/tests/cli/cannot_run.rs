use crate::support::{Repository, assert_cannot_run, checker, checker_command, finished, passed};

fn repository_with_config(config: &str) -> Repository {
    let repository = Repository::from_fixture("selection");
    repository.write("comment-check.toml", config);
    repository
}

#[test]
fn a_repository_with_no_config_cannot_be_checked() {
    let repository = Repository::from_fixture("selection");
    std::fs::remove_file(repository.path("comment-check.toml")).expect("remove the config");

    let run = repository.run(&["check"]);

    assert_cannot_run(&run, "cannot read comment-check.toml: ");
}

#[test]
fn a_config_that_cannot_be_obeyed_is_refused_with_the_reason() {
    for (config, why) in [
        ("include = [\"src/\"]\nskip = []\n", "unknown field `skip`"),
        ("exclude = []\n", "missing field `include`"),
        (
            "include = [\"src/*.rs\"]\n",
            "include: `src/*.rs` is a glob",
        ),
        (
            "include = [\"src/\"]\nexclude = [\"src/fil?.rs\"]\n",
            "exclude: `src/fil?.rs` is a glob",
        ),
        (
            "include = [\"src/[ab].rs\"]\n",
            "include: `src/[ab].rs` is a glob",
        ),
        (
            "include = [\"src/../lib/\"]\n",
            "include: `src/../lib/` holds a `..` segment",
        ),
        (
            "include = [\"/src/\"]\n",
            "include: `/src/` starts with `/`",
        ),
        (
            "include = [\"./src/\"]\n",
            "include: `./src/` holds an empty or `.` segment",
        ),
        (
            "include = [\"src\"]\n",
            "include: `src` is a directory; end it with `/`",
        ),
        (
            "include = [\"src/\"]\nadr_dir = \"docs/adr\"\n",
            "adr_dir: `docs/adr` names a directory; end it with `/`",
        ),
        (
            "include = [\"src/\"]\nadr_dir = \"../adr/\"\n",
            "adr_dir: `../adr/` holds a `..` segment",
        ),
        (
            "include = [\"src/\"]\nadr_dir = \"docs/adrs/\"\n",
            "adr_dir: `docs/adrs/` is no directory",
        ),
        (
            "include = [\"src/\"]\nadr_dir = \"outside.rs/\"\n",
            "adr_dir: `outside.rs/` is no directory",
        ),
    ] {
        let repository = repository_with_config(config);

        let run = repository.run(&["check"]);

        assert_cannot_run(&run, why);
    }
}

#[test]
fn a_path_with_brackets_that_names_a_file_is_not_a_glob() {
    let repository =
        repository_with_config("include = [\"app/[id]/page.rs\"]\nadr_dir = \"docs/adr/\"\n");
    repository.write("app/[id]/page.rs", "fn page() {}\n");
    repository.write("docs/adr/README.md", "# Decisions\n");

    let run = repository.run(&["check"]);

    assert_eq!(run, passed());
}

#[test]
fn a_directory_outside_any_git_repository_cannot_be_checked() {
    let directory = tempfile::tempdir().expect("tempdir");

    let run = checker(directory.path(), &["check"]);

    assert_cannot_run(&run, "git rev-parse --show-toplevel failed: ");
}

#[test]
fn a_repository_cannot_be_checked_without_git() {
    let repository = Repository::from_fixture("selection");
    let no_programs = tempfile::tempdir().expect("tempdir");
    let mut command = checker_command(&repository.path(""), &["check"]);
    command.env("PATH", no_programs.path());

    let run = finished(command);

    assert_cannot_run(&run, "cannot run git: ");
}

#[test]
fn a_baseline_that_is_not_the_baseline_format_cannot_be_checked_against() {
    for baseline in [
        "{",
        "{\"files\": {\"src/kept.rs\": -1}}",
        "{\"files\": {}, \"version\": 1}",
    ] {
        let repository = Repository::from_fixture("selection");
        repository.write("comment-check-baseline.json", baseline);

        let run = repository.run(&["check"]);

        assert_cannot_run(&run, "comment-check-baseline.json: ");
    }
}

#[test]
fn a_check_with_no_baseline_says_how_to_write_the_first_one() {
    let repository = Repository::from_fixture("selection");
    std::fs::remove_file(repository.path("comment-check-baseline.json"))
        .expect("remove the baseline");

    let run = repository.run(&["check"]);

    assert_cannot_run(
        &run,
        "no comment-check-baseline.json; write the first one with comment-check baseline --init",
    );
}
