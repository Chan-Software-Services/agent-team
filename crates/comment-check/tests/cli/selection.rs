use crate::support::{Repository, Run, broken, checker};

fn one_line_above_nothing(paths: &[&str]) -> Run {
    let lines: Vec<String> = paths
        .iter()
        .map(|path| {
            format!(
                "{path}: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment {path})"
            )
        })
        .collect();
    broken(&lines.iter().map(String::as_str).collect::<Vec<_>>())
}

#[test]
fn include_and_exclude_choose_the_files_and_only_a_known_extension_is_read() {
    let repository = Repository::from_fixture("selection");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        one_line_above_nothing(&[
            "build.rs",
            "src/deep/nested.rs",
            "src/kept.rs",
            "src/skipped_not.rs",
            "src/vendored.rs",
        ])
    );
}

#[test]
fn an_untracked_file_is_checked_and_an_ignored_one_a_deleted_one_and_a_link_are_not() {
    let repository = Repository::from_fixture("selection");
    repository.write(".gitignore", "src/ignored.rs\n");
    repository.write("src/ignored.rs", "// One comment line.\n");
    repository.write("src/untracked.rs", "// One comment line.\n");
    std::fs::remove_file(repository.path("src/deep/nested.rs")).expect("delete a tracked file");
    std::fs::remove_dir(repository.path("src/deep")).expect("remove its directory");
    repository.write("src/deep", "A file where the directory was.\n");
    std::os::unix::fs::symlink("kept.rs", repository.path("src/link.rs")).expect("make a link");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        one_line_above_nothing(&[
            "build.rs",
            "src/kept.rs",
            "src/skipped_not.rs",
            "src/untracked.rs",
            "src/vendored.rs",
        ])
    );
}

#[test]
fn a_run_from_a_subdirectory_checks_the_whole_repository_by_paths_from_its_root() {
    let repository = Repository::from_fixture("selection");

    let from_below = checker(&repository.path("src/deep"), &["check"]);

    assert_eq!(from_below, repository.run(&["check"]));
}
