use std::os::unix::fs::symlink;

use comment_check::{Unresolved, resolve};

use crate::support::{Repository, broken, passed};

fn adr(front_matter: &str) -> String {
    format!("---\n{front_matter}\n---\n\n# A decision\n")
}

fn repository_with_adr(front_matter: &str) -> Repository {
    let repository = Repository::from_fixture("adr");
    repository.write("docs/adr/0003-another.md", &adr(front_matter));
    repository
}

#[test]
fn adrs_whose_entries_all_resolve_pass_in_both_forms() {
    let repository = Repository::from_fixture("adr");

    assert_eq!(repository.run(&["check"]), passed());
}

#[test]
fn a_missing_path_in_either_form_fails_with_its_adr_and_entry() {
    for front_matter in [
        "describes: [src/store.rs, src/gone.rs, src/gone/, src/app]",
        "describes:\n  - src/store.rs\n  - src/gone.rs\n  - src/gone/\n  - src/app",
    ] {
        let repository = repository_with_adr(front_matter);

        assert_eq!(
            repository.run(&["check"]),
            broken(&[
                "docs/adr/0003-another.md: describes src/gone.rs, which does not exist",
                "docs/adr/0003-another.md: describes src/gone/, which does not exist",
                "docs/adr/0003-another.md: describes src/app, which does not exist",
            ]),
            "{front_matter:?}"
        );
    }
}

#[test]
fn a_missing_symbol_fails_naming_the_file_that_lacks_it() {
    let repository = repository_with_adr(
        "describes:\n  - src/store.rs#Store\n  - src/store.rs#close\n  - src/app/server.py#Server.stop\n  - src/gone.rs#open\n  - src/app/#Server",
    );
    assert_eq!(
        repository.run(&["check"]),
        broken(&[
            "docs/adr/0003-another.md: describes src/store.rs#close, but src/store.rs defines no close",
            "docs/adr/0003-another.md: describes src/app/server.py#Server.stop, but src/app/server.py defines no Server.stop",
            "docs/adr/0003-another.md: describes src/gone.rs#open, which does not exist",
            "docs/adr/0003-another.md: describes src/app/#Server, which does not exist",
        ])
    );
}

#[test]
fn a_shell_file_defines_no_symbol_for_an_adr_to_name() {
    let repository = repository_with_adr("describes: [src/setup.sh#install]");
    repository.write("src/setup.sh", "install() {\n  echo install\n}\n");

    assert_eq!(
        repository.run(&["check"]),
        broken(&[
            "docs/adr/0003-another.md: describes src/setup.sh#install, but src/setup.sh defines no install"
        ])
    );
}

#[test]
fn an_entry_with_a_leading_slash_or_a_parent_segment_is_outside_the_repository() {
    for entry in [
        "/etc/hostname",
        "/src/store.rs",
        "../adr/src/store.rs",
        "src/../src/store.rs",
        "src/app/..",
        "/src/store.rs#Store",
        "../gone.rs#Store",
    ] {
        let repository = repository_with_adr(&format!("describes: [{entry}]"));
        let line = format!("docs/adr/0003-another.md: describes {entry}, outside the repository");
        assert_eq!(repository.run(&["check"]), broken(&[&line]), "{entry:?}");
    }
}

#[test]
fn an_entry_that_a_symbolic_link_takes_out_of_the_repository_is_outside_it() {
    let elsewhere = tempfile::tempdir().expect("tempdir");
    std::fs::write(elsewhere.path().join("store.rs"), "struct Store;\n").expect("write a file");

    for entry in [
        "src/linked/",
        "src/linked/store.rs",
        "src/linked/store.rs#Store",
        "src/linked.rs",
    ] {
        let repository = repository_with_adr(&format!("describes: [{entry}]"));
        symlink(elsewhere.path(), repository.path("src/linked")).expect("link a directory");
        symlink(
            elsewhere.path().join("store.rs"),
            repository.path("src/linked.rs"),
        )
        .expect("link a file");

        let line = format!("docs/adr/0003-another.md: describes {entry}, outside the repository");
        assert_eq!(repository.run(&["check"]), broken(&[&line]), "{entry:?}");
    }
}

#[test]
fn an_entry_through_a_symbolic_link_that_stays_in_the_repository_resolves() {
    let repository = repository_with_adr(
        "describes: [src/linked/, src/linked/server.py#Server, src/linked.rs#Store]",
    );
    symlink("app", repository.path("src/linked")).expect("link a directory");
    symlink("store.rs", repository.path("src/linked.rs")).expect("link a file");

    assert_eq!(repository.run(&["check"]), passed());
}

#[test]
fn a_superseded_adr_and_one_with_no_describes_are_not_checked() {
    for text in [
        adr("describes: [src/gone.rs]\nstatus: superseded by 0001"),
        adr("status: superseded by 0001\ndescribes:\n  - src/gone.rs"),
        adr("status: \"superseded by 0001\"\ndescribes: [src/gone.rs]"),
        adr("status: superseded\ndescribes: src/gone.rs"),
        adr("layer: implementation\nstatus: accepted"),
        adr("notes:\n  describes: [src/gone.rs]"),
        "# A decision\n\ndescribes: [src/gone.rs]\n".to_owned(),
        "# A decision\n\n---\n\ndescribes: [src/gone.rs]\n".to_owned(),
    ] {
        let repository = Repository::from_fixture("adr");
        repository.write("docs/adr/0003-another.md", &text);
        assert_eq!(repository.run(&["check"]), passed(), "{text:?}");
    }
}

#[test]
fn only_a_file_in_the_adr_directory_with_a_numbered_name_is_an_adr() {
    let repository = Repository::from_fixture("adr");
    for path in [
        "docs/adr/003-three-digits.md",
        "docs/adr/00003-five-digits.md",
        "docs/adr/0003.md",
        "docs/adr/0003-.md",
        "docs/adr/000a-letters.md",
        "docs/adr/0003-another.txt",
        "docs/adr/old/0003-another.md",
        "docs/0003-another.md",
    ] {
        repository.write(path, &adr("describes: [src/gone.rs]"));
    }
    assert_eq!(repository.run(&["check"]), passed());
}

#[test]
fn each_way_of_writing_the_two_forms_is_read() {
    for front_matter in [
        "describes: [\"src/gone.rs\", 'src/store.rs']",
        "describes: [src/gone.rs, src/store.rs,] # the store",
        "describes: # the store\n  - src/gone.rs\n\n  # and\n  - src/store.rs\nstatus: accepted",
        "describes:\n- \"src/gone.rs\" # moved\n- 'src/store.rs'",
        "status: accepted\r\ndescribes: [src/gone.rs]\r",
    ] {
        let repository = repository_with_adr(front_matter);
        assert_eq!(
            repository.run(&["check"]),
            broken(&["docs/adr/0003-another.md: describes src/gone.rs, which does not exist"]),
            "{front_matter:?}"
        );
    }
    let repository = repository_with_adr("describes: []");
    assert_eq!(repository.run(&["check"]), passed());
}

#[test]
fn a_describes_that_cannot_be_read_fails_with_the_reason() {
    for (front_matter, why) in [
        ("describes: src/store.rs", "it is not a list"),
        (
            "describes: [src/store.rs,\n  src/app/]",
            "its list does not end its line with ]",
        ),
        (
            "describes: [src/store.rs] src/app/",
            "its list does not end its line with ]",
        ),
        (
            "describes: [\"src/store.rs]",
            "\"src/store.rs has an unmatched quote",
        ),
        (
            "describes:\n  - 'src/store.rs",
            "'src/store.rs has an unmatched quote",
        ),
        ("describes:\nstatus: accepted", "no list follows it"),
        ("describes:", "no list follows it"),
        (
            "describes:\n  src/store.rs",
            "src/store.rs is not a list item",
        ),
        (
            "describes:\n  - src/store.rs\n  src/app/",
            "src/app/ is not a list item",
        ),
    ] {
        let repository = repository_with_adr(front_matter);
        let line = format!("docs/adr/0003-another.md: cannot read describes: {why}");
        assert_eq!(
            repository.run(&["check"]),
            broken(&[&line]),
            "{front_matter:?}"
        );
    }
}

#[test]
fn front_matter_that_is_never_closed_cannot_be_read() {
    let repository = Repository::from_fixture("adr");
    repository.write(
        "docs/adr/0003-another.md",
        "---\ndescribes: [src/store.rs]\n",
    );
    assert_eq!(
        repository.run(&["check"]),
        broken(&[
            "docs/adr/0003-another.md: cannot read describes: its front matter is never closed"
        ])
    );
}

#[test]
fn every_kind_of_definition_is_found_in_each_language() {
    let repository = Repository::from_fixture("definitions");
    assert_eq!(repository.run(&["check"]), passed());
}

#[test]
fn a_dotted_symbol_finds_only_a_definition_nested_directly_in_the_one_before_it() {
    let missing = [
        ("src/kinds.rs", "outer.loose"),
        ("src/kinds.rs", "outer.inner"),
        ("src/kinds.rs", "middle.nested"),
        ("src/kinds.rs", "AStruct.method"),
        ("src/kinds.rs", "local"),
        ("src/kinds.py", "Outer.loose"),
        ("src/kinds.py", "Outer.inner"),
        ("src/kinds.py", "local"),
        ("src/kinds.py", "attribute"),
        ("src/kinds.py", "conditional"),
        ("src/kinds.py", "first"),
        ("src/kinds.py", "outermost.innermost"),
        ("src/kinds.py", "middlemost.innermost"),
        ("src/kinds.ts", "outer.loose"),
        ("src/kinds.ts", "AClass.inner"),
        ("src/kinds.ts", "destructured"),
        ("src/kinds.ts", "member"),
        ("src/Kinds.vue", "Outer.save"),
        ("src/Kinds.vue", "form"),
        ("comment-check.toml", "include"),
    ];
    let repository = Repository::from_fixture("definitions");
    let entries = missing.map(|(file, symbol)| format!("  - {file}#{symbol}"));
    repository.write(
        "docs/adr/0002-missing.md",
        &adr(&format!("describes:\n{}", entries.join("\n"))),
    );
    let lines = missing.map(|(file, symbol)| {
        format!(
            "docs/adr/0002-missing.md: describes {file}#{symbol}, but {file} defines no {symbol}"
        )
    });
    assert_eq!(
        repository.run(&["check"]),
        broken(&lines.each_ref().map(String::as_str))
    );
}

#[test]
fn a_symbol_not_found_beside_a_block_that_cannot_be_read_names_the_block() {
    let repository =
        repository_with_adr("describes: [lib/Page.vue#save, lib/Page.vue#load, lib/Page.vue]");
    repository.write(
        "lib/Page.vue",
        "<script setup>\nfunction load() {}\n</script>\n<script lang=\"coffee\">\nsave = ->\n</script>\n",
    );
    assert_eq!(
        repository.run(&["check"]),
        broken(&[
            "docs/adr/0003-another.md: describes lib/Page.vue#save, but cannot read lib/Page.vue: no grammar for its <script lang=\"coffee\">"
        ])
    );
}

#[test]
fn with_no_adr_dir_no_adr_is_read() {
    let repository = repository_with_adr("describes: [src/gone.rs]");
    repository.write("docs/adr/0004-unreadable.md", &adr("describes: nothing"));
    repository.write("comment-check.toml", "include = [\"src/\"]\n");
    assert_eq!(repository.run(&["check"]), passed());
}

#[test]
fn adr_lines_sit_among_the_checks_lines_in_path_order() {
    let repository = repository_with_adr("describes: [src/gone.rs]");
    repository.write(
        "src/store.rs",
        "// new\npub struct Store;\npub fn open() {}\n",
    );
    repository.write("app.py", "# new\n");
    repository.write(
        "comment-check.toml",
        "include = [\"src/\", \"app.py\"]\nadr_dir = \"docs/adr/\"\n",
    );
    assert_eq!(
        repository.run(&["check"]),
        broken(&[
            "app.py: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment app.py)",
            "docs/adr/0003-another.md: describes src/gone.rs, which does not exist",
            "src/store.rs: 1 comment lines, above the 0 the baseline allows; delete the new ones (/delete-comment src/store.rs)",
        ])
    );
}

#[test]
fn a_broken_adr_does_not_keep_the_baseline_from_being_lowered() {
    let repository = repository_with_adr("describes: [src/gone.rs]");
    repository.write(
        "comment-check-baseline.json",
        "{\"files\": {\"src/store.rs\": 1}}",
    );
    assert_eq!(repository.run(&["baseline"]), passed());
    assert_eq!(
        repository.read("comment-check-baseline.json"),
        "{\n  \"files\": {}\n}\n"
    );
}

#[test]
fn the_library_resolves_an_entry_against_a_root() {
    let repository = Repository::from_fixture("adr");
    let root = repository.path("");
    assert_eq!(resolve(&root, "src/app/"), Ok(()));
    assert_eq!(resolve(&root, "src/store.rs#open"), Ok(()));
    assert_eq!(resolve(&root, "src/gone.rs"), Err(Unresolved::Missing));
    assert_eq!(resolve(&root, "../adr/"), Err(Unresolved::Outside));
    assert_eq!(
        resolve(&root, "src/store.rs#close"),
        Err(Unresolved::NoSymbol {
            file: "src/store.rs".to_owned(),
            symbol: "close".to_owned(),
        })
    );
}
