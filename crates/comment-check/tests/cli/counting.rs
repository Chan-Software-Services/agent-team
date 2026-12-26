use crate::support::{Repository, broken, passed};

#[test]
fn a_license_header_and_a_generated_file_are_exempt_and_a_mention_of_them_is_counted() {
    let repository = Repository::from_fixture("allowlist");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        broken(&[
            "src/after_code.rs: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/after_code.rs)",
            "src/header_then_prose.rs: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/header_then_prose.rs)",
            "src/lower_case.rs: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/lower_case.rs)",
            "src/mentions_generated.rs: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/mentions_generated.rs)",
            "src/mentions_license.rs: 3 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/mentions_license.rs)",
        ])
    );
    assert_eq!(
        repository.run(&["list", "src/mentions_generated_at_the_top.rs"]),
        passed(),
        "prose that names the marker in the first five lines skips the whole file"
    );
}

#[test]
fn line_block_and_doc_comments_are_counted_by_the_lines_they_span() {
    let repository = Repository::from_fixture("comment-forms");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        broken(&[
            "src/block.rs: 4 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/block.rs)",
            "src/doc.rs: 7 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/doc.rs)",
            "src/line.rs: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/line.rs)",
            "src/trailing.rs: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/trailing.rs)",
        ])
    );
}
