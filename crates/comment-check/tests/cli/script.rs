use serde_json::Value;

use crate::support::{Repository, broken, passed};

#[test]
fn script_line_block_and_jsdoc_comments_are_counted_by_the_lines_they_span() {
    let repository = Repository::from_fixture("script");

    let run = repository.run(&["check"]);

    assert_eq!(
        run,
        broken(&[
            "src/common.cjs: 4 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/common.cjs)",
            "src/common.cts: 2 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/common.cts)",
            "src/lines.ts: 7 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/lines.ts)",
            "src/module.mjs: 4 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/module.mjs)",
            "src/module.mts: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/module.mts)",
            "src/plain.js: 5 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/plain.js)",
            "src/view.jsx: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/view.jsx)",
            "src/view.tsx: 6 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/view.tsx)",
        ])
    );
}

#[test]
fn each_script_extension_is_read_as_its_language() {
    let repository = Repository::from_fixture("script");

    let run = repository.run(&["list", "--json"]);

    assert_eq!((run.code, run.stderr.as_str()), (0, ""), "{run:?}");
    let listed = serde_json::from_str::<Value>(&run.stdout).expect("one JSON object");
    let languages: Vec<(&str, &str)> = listed["files"]
        .as_array()
        .expect("the files")
        .iter()
        .map(|file| {
            (
                file["path"].as_str().expect("a path"),
                file["language"].as_str().expect("a language"),
            )
        })
        .collect();
    assert_eq!(
        languages,
        [
            ("src/common.cjs", "javascript"),
            ("src/common.cts", "typescript"),
            ("src/lines.ts", "typescript"),
            ("src/module.mjs", "javascript"),
            ("src/module.mts", "typescript"),
            ("src/plain.js", "javascript"),
            ("src/view.jsx", "javascript"),
            ("src/view.tsx", "tsx"),
        ]
    );
}

#[test]
fn a_comment_beside_a_parse_error_is_counted_and_the_error_fails_nothing() {
    let repository = Repository::from_fixture("misparsed");

    let check = repository.run(&["check"]);
    let list = repository.run(&["list"]);

    assert_eq!(check, passed());
    assert_eq!(
        list.stdout,
        "src/mock.test.ts:4-4: comment: // Keep the rest real.\nsrc/mock.test.ts:5-5: comment: // Replace only the clock.\n"
    );
}
