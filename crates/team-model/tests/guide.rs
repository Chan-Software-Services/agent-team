#![cfg(test)]

use std::collections::{BTreeMap, BTreeSet};

use team_model::check::{Problem, Tree, problems};
use team_model::guide::{self, Listed};
use team_model::rules::{self, Rule};

#[derive(Default)]
struct Memory {
    files: BTreeMap<String, String>,
}

impl Memory {
    fn file(mut self, path: &str, text: &str) -> Self {
        self.files.insert(path.to_owned(), text.to_owned());
        self
    }
}

impl Tree for Memory {
    fn files(&self) -> Vec<String> {
        self.files.keys().cloned().collect()
    }

    fn text(&self, path: &str) -> Option<String> {
        self.files.get(path).cloned()
    }

    fn has_symbol(&self, _: &str, _: &str) -> bool {
        true
    }
}

fn kept_rule() -> Vec<Rule> {
    rules::all()
        .expect("the registry reads")
        .iter()
        .filter(|rule| rule.id == guide::KEPT)
        .cloned()
        .collect()
}

fn paths(layout: &str) -> Vec<String> {
    guide::layout_parts(layout)
        .0
        .into_iter()
        .map(|part| part.path)
        .collect()
}

#[test]
fn a_bullet_of_the_layout_gives_each_path_it_names_and_a_name_is_joined_onto_its_directory() {
    let layout = concat!(
        "# Layout\n",
        "- `outside/`: not in the section\n",
        "## Layout\n",
        "\n",
        "One path per bullet.\n",
        "- `bin/`: the scripts\n",
        "  - `team-a`, `team-b`: two of them\n",
        "  - `lib/`: the library\n",
        "    - `bin/lib/team.sh`: named whole\n",
        "  - `team-c`: one file\n",
        "    - `a-part-of-it`: under a file\n",
        "      - `deeper`: under it too\n",
        "- `docs/`: the documents\n",
        "  - `<name>.md`: one each\n",
        "- `tests/`: the tests\n",
        "  - `run`: the runner\n",
        "## The team home\n",
        "- `records/`: not in the section\n",
    );
    let (parts, bad) = guide::layout_parts(layout);
    assert_eq!(bad, Vec::<usize>::new());
    let found: Vec<(&str, &str, usize)> = parts
        .iter()
        .map(|part| (part.path.as_str(), part.words.as_str(), part.line))
        .collect();
    assert_eq!(
        found,
        vec![
            ("bin/", "the scripts", 6),
            ("bin/team-a", "two of them", 7),
            ("bin/team-b", "two of them", 7),
            ("bin/lib/", "the library", 8),
            ("bin/lib/team.sh", "named whole", 9),
            ("bin/team-c", "one file", 10),
            ("docs/", "the documents", 13),
        ]
    );
}

#[test]
fn a_bullet_in_an_unknown_form_is_named_by_its_line() {
    let layout = "## Layout\n- `a` and `b`: two\n- c: no backticks\n- `d`:no space\n- `e`: fine\n";
    let (parts, bad) = guide::layout_parts(layout);
    assert_eq!(bad, vec![2, 3, 4]);
    assert_eq!(parts.len(), 1);
    assert_eq!(paths(layout), vec!["e"]);
}

#[test]
fn the_digest_takes_each_files_name_length_and_bytes_in_name_order() {
    let two: [(&str, &[u8]); 2] = [("b", b"2"), ("a", b"1")];
    assert_eq!(
        guide::digest(&two),
        team_model::chain::sha256_hex(b"a\x001\x001b\x001\x002")
    );
    assert_ne!(
        guide::digest(&[("ab", b"c")]),
        guide::digest(&[("a", b"bc")])
    );
}

#[test]
fn a_line_of_the_list_is_written_first_and_renewed_in_place() {
    let empty = "<ul id=\"editions\">\n</ul>\n";
    let first = guide::with_listed(empty, "2026-01-01", "aaa", "111").expect("a place");
    let second = guide::with_listed(&first, "2026-02-02", "bbb", "222").expect("a place");
    let listed: Vec<(String, String, usize)> = guide::listed(&second)
        .into_iter()
        .map(
            |Listed {
                 date, digest, line, ..
             }| (date, digest, line),
        )
        .collect();
    assert_eq!(
        listed,
        vec![
            ("2026-02-02".to_owned(), "222".to_owned(), 2),
            ("2026-01-01".to_owned(), "111".to_owned(), 3),
        ]
    );
    assert!(second.contains("<a href=\"2026-02-02/\">"));
    let renewed = guide::with_listed(&second, "2026-02-02", "bbb", "333").expect("a place");
    assert_eq!(renewed, second.replace("222", "333"));
    assert_eq!(guide::with_listed("<p>no list</p>", "d", "b", "g"), None);
}

fn kept(tree: &Memory) -> Vec<String> {
    problems(&kept_rule(), &[], tree)
        .iter()
        .filter(|problem| problem.rule == guide::KEPT)
        .map(Problem::to_string)
        .collect()
}

fn repository() -> Memory {
    Memory::default()
        .file("crates/team-model/src/guide.rs", "")
        .file("crates/team-model/tests/guide.rs", "")
}

fn edition(tree: Memory) -> Memory {
    tree.file("docs/guide/2026-01-01/index.html", "one\n")
        .file("docs/guide/2026-01-01/guide.css", "two\n")
}

fn list_of(digest: &str) -> String {
    guide::with_listed(
        "<ul id=\"editions\">\n</ul>\n",
        "2026-01-01",
        "base",
        digest,
    )
    .expect("a place")
}

#[test]
fn each_edition_is_listed_with_the_digest_of_its_files_and_each_listed_one_is_there() {
    let rule = kept_rule();
    assert_eq!(rule.len(), 1);
    let right = guide::digest(&[("index.html", b"one\n"), ("guide.css", b"two\n")]);
    assert_eq!(kept(&repository()), Vec::<String>::new());
    assert_eq!(
        kept(&edition(repository()).file(guide::LIST, &list_of(&right))),
        Vec::<String>::new()
    );
    let changed = "docs/guide/index.html:2: guide.editions-kept: docs/guide/2026-01-01/ \
                   differs from the digest the list holds";
    let trees = [
        edition(repository())
            .file("docs/guide/2026-01-01/guide.css", "two!\n")
            .file(guide::LIST, &list_of(&right)),
        edition(repository())
            .file("docs/guide/2026-01-01/more.html", "more\n")
            .file(guide::LIST, &list_of(&right)),
    ];
    for tree in trees {
        assert_eq!(kept(&tree), vec![changed.to_owned()]);
    }
    assert_eq!(
        kept(&repository().file(guide::LIST, &list_of(&right))),
        vec![
            "docs/guide/index.html:2: guide.editions-kept: the edition 2026-01-01 it lists is \
             not there"
                .to_owned()
        ]
    );
    let unlisted = "docs/guide/2026-01-01/index.html:1: guide.editions-kept: the edition \
                    2026-01-01 is not in docs/guide/index.html";
    assert_eq!(kept(&edition(repository())), vec![unlisted.to_owned()]);
    assert_eq!(
        kept(&edition(repository()).file(guide::LIST, "<ul id=\"editions\">\n</ul>\n")),
        vec![unlisted.to_owned()]
    );
}

#[test]
fn the_private_things_are_found_by_line_and_a_commit_or_digest_is_none_of_them() {
    let long = format!("{}{}", "1234567890", "1234567");
    let commit = format!("{long}{}", "a".repeat(23));
    let texts = [
        format!("x\nid {long}"),
        "x\nwho@example.org".to_owned(),
        "x\nsee /home/someone".to_owned(),
        "x\nsee /Users/someone".to_owned(),
        "x\nsince T123, we".to_owned(),
    ];
    for text in &texts {
        let lines: BTreeSet<usize> = guide::private(text).iter().map(|hit| hit.line).collect();
        assert_eq!(lines, BTreeSet::from([2]), "{text}");
    }
    for text in [
        commit.as_str(),
        "the T0 check, TOML, HTML5 and 1234567890123456",
        "@media (min-width: 40em) {} uses: checkout@v4",
    ] {
        assert!(guide::private(text).is_empty(), "{text}");
    }
}
