use crate::support::{
    BASELINE, Repository, THREE_LINES, assert_cannot_run, baseline_of, broken, passed,
};

fn repository_with_a_base() -> Repository {
    let repository = Repository::from_fixture("baseline");
    repository.git(&["tag", "base"]);
    repository
}

#[test]
fn an_entry_raised_over_the_base_fails_though_it_matches_the_count() {
    let repository = repository_with_a_base();
    repository.write("src/lib.rs", THREE_LINES);
    repository.write("src/clean.rs", "fn clean() {} // New.\n");
    repository.write(
        BASELINE,
        &baseline_of(&[("src/clean.rs", 1), ("src/lib.rs", 3), ("src/other.rs", 1)]),
    );
    repository.commit();

    assert_eq!(repository.run(&["check"]), passed());
    assert_eq!(
        repository.run(&["check", "--base", "base"]),
        broken(&[
            "comment-check-baseline.json: src/clean.rs allows 1 where base allowed 0; the baseline only goes down",
            "comment-check-baseline.json: src/lib.rs allows 3 where base allowed 2; the baseline only goes down",
        ])
    );
}

#[test]
fn an_entry_added_for_a_file_the_base_did_not_hold_fails() {
    let repository = repository_with_a_base();
    repository.write("src/new.rs", "fn new() {} // New.\n");
    repository.write(
        BASELINE,
        &baseline_of(&[("src/lib.rs", 2), ("src/new.rs", 1), ("src/other.rs", 1)]),
    );
    repository.commit();

    assert_eq!(repository.run(&["check"]), passed());
    assert_eq!(
        repository.run(&["check", "--base", "base"]),
        broken(&[
            "comment-check-baseline.json: src/new.rs allows 1 where base held no such file; the baseline only goes down",
        ])
    );
}

#[test]
fn a_base_without_a_baseline_bounds_nothing() {
    let repository = Repository::from_fixture("baseline");
    repository.git(&["rm", "--quiet", BASELINE]);
    repository.commit();
    repository.git(&["tag", "base"]);
    repository.write(
        BASELINE,
        &baseline_of(&[("src/lib.rs", 2), ("src/other.rs", 1)]),
    );
    repository.commit();

    assert_eq!(repository.run(&["check", "--base", "base"]), passed());

    repository.write("src/lib.rs", THREE_LINES);
    assert_eq!(
        repository.run(&["baseline", "--base", "base"]),
        broken(&[
            "src/lib.rs: 3 comment lines, above the 2 the baseline allows; delete the new ones (/delete-comment src/lib.rs)",
        ])
    );
}

#[test]
fn a_base_that_cannot_be_resolved_is_an_error_that_says_to_fetch_it() {
    let repository = repository_with_a_base();
    let committed = repository.read(BASELINE);

    for command in ["check", "baseline"] {
        let run = repository.run(&[command, "--base", "origin/nowhere"]);

        assert_cannot_run(&run, "`origin/nowhere`");
        assert_cannot_run(&run, "fetch-depth: 0");
    }
    assert_eq!(repository.read(BASELINE), committed);
}

#[test]
fn a_baseline_the_base_holds_but_cannot_be_read_is_named_as_the_bases() {
    let repository = Repository::from_fixture("baseline");
    let committed = repository.read(BASELINE);
    repository.write(BASELINE, "not json\n");
    repository.commit();
    repository.git(&["tag", "base"]);
    repository.write(BASELINE, &committed);

    let run = repository.run(&["check", "--base", "base"]);

    assert_cannot_run(&run, "at base, comment-check-baseline.json: ");
}

#[test]
fn a_renamed_file_takes_its_entry_with_it_only_against_the_base() {
    let repository = repository_with_a_base();
    repository.git(&["mv", "src/lib.rs", "src/moved.rs"]);
    let committed = repository.read(BASELINE);

    assert_eq!(
        repository.run(&["baseline"]),
        broken(&[
            "src/moved.rs: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/moved.rs)",
        ])
    );
    assert_eq!(repository.read(BASELINE), committed);
    assert_eq!(
        repository.run(&["check", "--base", "base"]),
        broken(&[
            "comment-check-baseline.json: src/lib.rs is not checked (moved, deleted or excluded); lower it with comment-check baseline --base base",
            "src/moved.rs: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/moved.rs)",
        ])
    );

    assert_eq!(repository.run(&["baseline", "--base", "base"]), passed());
    repository.commit();

    assert_eq!(
        repository.read(BASELINE),
        baseline_of(&[("src/moved.rs", 2), ("src/other.rs", 1)])
    );
    assert_eq!(repository.run(&["check", "--base", "base"]), passed());
}

#[test]
fn under_a_base_the_line_that_says_to_lower_names_the_base_with_the_command() {
    let repository = repository_with_a_base();
    repository.write("src/lib.rs", "// First.\nfn run() {}\n");

    assert_eq!(
        repository.run(&["check", "--base", "base"]),
        broken(&[
            "src/lib.rs: 1 comment lines, below its baseline of 2; lower it with comment-check baseline --base base",
        ])
    );
}

#[test]
fn an_edited_rename_is_followed_whatever_gits_rename_limit_says() {
    let repository = repository_with_a_base();
    repository.git(&["config", "diff.renameLimit", "1"]);
    for (from, to) in [
        ("src/lib.rs", "src/moved.rs"),
        ("src/other.rs", "src/moved_too.rs"),
    ] {
        repository.git(&["mv", from, to]);
        let edited = format!("{}fn added() {{}}\n", repository.read(to));
        repository.write(to, &edited);
    }
    repository.git(&["add", "--all"]);

    assert_eq!(repository.run(&["baseline", "--base", "base"]), passed());
}

#[test]
fn a_file_put_back_at_its_old_path_keeps_the_entry_to_itself() {
    let repository = repository_with_a_base();
    let original = repository.read("src/lib.rs");
    repository.git(&["mv", "src/lib.rs", "src/copy.rs"]);
    repository.write("src/lib.rs", &original);

    assert_eq!(
        repository.run(&["baseline", "--base", "base"]),
        broken(&[
            "src/copy.rs: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/copy.rs)",
        ])
    );
}

#[test]
fn a_renamed_file_is_allowed_no_more_than_its_old_path_was() {
    let repository = repository_with_a_base();
    repository.git(&["mv", "src/lib.rs", "src/moved.rs"]);
    repository.write("src/moved.rs", THREE_LINES);
    repository.write(
        BASELINE,
        &baseline_of(&[("src/moved.rs", 3), ("src/other.rs", 1)]),
    );
    repository.commit();

    assert_eq!(
        repository.run(&["check", "--base", "base"]),
        broken(&[
            "comment-check-baseline.json: src/moved.rs allows 3 where base allowed 2; the baseline only goes down",
        ])
    );
    assert_eq!(
        repository.run(&["baseline", "--base", "base"]),
        broken(&[
            "src/moved.rs: 3 comment lines, above the 2 the baseline allows; delete the new ones (/delete-comment src/moved.rs)",
        ])
    );
}

fn repository_behind_its_base() -> Repository {
    let repository = Repository::from_fixture("baseline");
    repository.git(&["checkout", "--quiet", "-b", "work"]);
    repository.git(&["checkout", "--quiet", "-b", "ahead"]);
    repository.write("src/lib.rs", "// First.\nfn run() {}\n");
    repository.git(&["rm", "--quiet", "src/other.rs"]);
    repository.write(BASELINE, &baseline_of(&[("src/lib.rs", 1)]));
    repository.commit();
    repository.git(&["tag", "base"]);
    repository.git(&["checkout", "--quiet", "work"]);
    repository
}

#[test]
fn a_branch_that_only_lacks_the_bases_newer_commits_is_told_to_merge_the_base() {
    let repository = repository_behind_its_base();
    let committed = repository.read(BASELINE);
    let behind = broken(&[
        "src/lib.rs: this branch is behind base, which allows it 1 comment lines; merge base",
        "src/other.rs: this branch is behind base, which holds no such file; merge base",
    ]);

    assert_eq!(repository.run(&["check", "--base", "base"]), behind);
    assert_eq!(repository.run(&["baseline", "--base", "base"]), behind);
    assert_eq!(repository.read(BASELINE), committed);

    repository.git(&["merge", "--quiet", "--no-edit", "base"]);

    assert_eq!(repository.run(&["check", "--base", "base"]), passed());
}

#[test]
fn a_branch_behind_its_base_is_still_told_of_the_comments_it_added() {
    let repository = repository_behind_its_base();
    repository.write("src/lib.rs", THREE_LINES);
    repository.write(
        BASELINE,
        &baseline_of(&[("src/lib.rs", 3), ("src/other.rs", 1)]),
    );
    repository.commit();
    let other = "src/other.rs: this branch is behind base, which holds no such file; merge base";

    assert_eq!(
        repository.run(&["check", "--base", "base"]),
        broken(&[
            "comment-check-baseline.json: src/lib.rs allows 3 where base allowed 1; the baseline only goes down",
            other,
        ])
    );
    assert_eq!(
        repository.run(&["baseline", "--base", "base"]),
        broken(&[
            "src/lib.rs: 3 comment lines, above the 1 the baseline allows; delete the new ones (/delete-comment src/lib.rs)",
            other,
        ])
    );
}
