#![cfg(test)]

use std::collections::{BTreeMap, BTreeSet};

use team_model::check::{Problem, Tree, problems};
use team_model::guide::{self, Edition, Element, File, Listed, Node, Tally, Versions};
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

fn index_of(page: &str, nodes: Vec<Node>) -> Edition {
    Edition {
        date: "2026-01-05".to_owned(),
        files: vec![File {
            name: guide::INDEX.to_owned(),
            bytes: page.as_bytes().to_vec(),
            page: Some(Ok(nodes)),
        }],
        irregular: Vec::new(),
    }
}

fn home_lines_in_plain_text(text: &str) -> BTreeSet<usize> {
    guide::private(text)
        .iter()
        .filter(|hit| hit.thing == guide::Private::HomePath)
        .map(|hit| hit.line)
        .collect()
}

fn home_lines_on_a_page(page: &str) -> BTreeSet<usize> {
    index_of(page, Vec::new())
        .check(None)
        .findings
        .iter()
        .filter(|finding| finding.what == "a path under a home directory")
        .map(|finding| finding.line)
        .collect()
}

#[test]
fn a_directory_named_home_or_users_inside_a_path_is_no_private_thing() {
    for path in [
        "crates/teamd/tests/home/",
        "see crates/teamd/tests/home/mod.rs",
        "`crates/teamd/tests/home/`",
        "<cite>crates/teamd/tests/home/mod.rs:1</cite>",
        "https://github.com/o/r/tree/main/crates/teamd/tests/home/",
        "./home/x and ../Users/x",
        "a-dir/home/x, a.d/Users/x, a_1/home/x",
        "tests//home/x",
        "var/home/x and mnt/c/Users/x",
        "https://example.org/var/home/x",
        "http://example.org:8080/mnt/c/Users/x",
        "HTTPS://user@example.org/a%20b/home/x",
        "[x](https://example.org/a/home/x)",
        "<a href=\"https://example.org/a/Users/x\">x</a>",
        "http://[::1]:8080/a/home/x",
        "http://user@[::1]/a/Users/x",
    ] {
        assert_eq!(home_lines_in_plain_text(path), BTreeSet::new(), "{path}");
        assert_eq!(home_lines_on_a_page(path), BTreeSet::new(), "{path}");
    }
}

#[test]
fn a_row_of_the_parts_table_for_a_directory_named_home_is_no_private_thing() {
    let page = "<table id=\"parts\">\n</table>\n";
    let table = Node::Element(Element {
        name: "table".to_owned(),
        attributes: vec![("id".to_owned(), "parts".to_owned())],
        line: 1,
        span: 0..page.len() - 1,
        children: Vec::new(),
    });
    let layout = "## Layout\n- `crates/teamd/tests/home/`: the test home\n";
    let filled = index_of(page, vec![table])
        .filled_index(layout)
        .expect("a parts table");
    assert!(
        filled.contains("<code>crates/teamd/tests/home/</code>"),
        "{filled}"
    );
    assert_eq!(home_lines_on_a_page(&filled), BTreeSet::new(), "{filled}");
}

#[test]
fn an_absolute_path_into_a_home_directory_is_found_however_it_is_written() {
    let second = BTreeSet::from([2]);
    let found = |written: &str| {
        let text = format!("x\n{written}");
        assert_eq!(home_lines_in_plain_text(&text), second, "{written}");
        assert_eq!(home_lines_on_a_page(&text), second, "{written}");
    };
    for root in ["home", "Users"] {
        found(&format!("see https://example.org:8080/{root}/someone"));
        for above in ["", "/var", "/mnt/c", "/System/Volumes/Data"] {
            let path = format!("{above}/{root}/someone");
            for written in [
                path.clone(),
                format!("see {path}"),
                format!("\"{path}\""),
                format!("'{path}'"),
                format!("({path})"),
                format!("[{path}]"),
                format!("{{{path}}}"),
                format!("<code>{path}</code>"),
                format!("`{path}`"),
                format!("DIR={path}"),
                format!("host:{path}"),
                format!("a,{path}"),
                format!("~{path}"),
                format!("\u{e9}{path}"),
                format!("/{path}"),
                format!("\\n{path}"),
                format!("-I{path}"),
                format!("\\n-I{path}"),
                format!("${{DIR:-{path}}}"),
                format!("<!--{path}-->"),
                format!("[https://example.org]{path}"),
                format!("file://{path}"),
                format!("file:///{path}"),
                format!("file://localhost{path}"),
                format!("sftp://example.org{path}"),
                format!("see https://example.org/?dir={path}"),
                format!("see https://example.org/a,{path}"),
            ] {
                found(&written);
            }
        }
    }
}

const OLD_COMMIT: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const NEW_COMMIT: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

fn cite(page: &str, attributes: &[(&str, &str)]) -> Node {
    let start = page.find("<cite").expect("a cite");
    let end = page.find("</cite>").expect("its end") + "</cite>".len();
    let text = page
        .get(start..end)
        .and_then(|element| element.split_once('>'))
        .and_then(|(_, rest)| rest.split_once('<'))
        .expect("its text")
        .0;
    Node::Element(Element {
        name: "cite".to_owned(),
        attributes: attributes
            .iter()
            .map(|(key, value)| ((*key).to_owned(), (*value).to_owned()))
            .collect(),
        line: 1,
        span: start..end,
        children: vec![Node::Text {
            text: text.to_owned(),
            line: 1,
        }],
    })
}

fn carry(
    page: &str,
    attributes: &[(&str, &str)],
    old: Option<&[u8]>,
    new: Option<&[u8]>,
) -> (String, Tally) {
    let meta = Node::Element(Element {
        name: "meta".to_owned(),
        attributes: vec![
            ("name".to_owned(), "guide-base".to_owned()),
            ("content".to_owned(), OLD_COMMIT.to_owned()),
        ],
        line: 1,
        span: 0..0,
        children: Vec::new(),
    });
    let edition = Edition {
        date: "2026-01-05".to_owned(),
        files: vec![File {
            name: "index.html".to_owned(),
            bytes: page.as_bytes().to_vec(),
            page: Some(Ok(vec![meta, cite(page, attributes)])),
        }],
        irregular: Vec::new(),
    };
    let versions = Versions {
        old: old.map(<[u8]>::to_vec),
        new: new.map(<[u8]>::to_vec),
    };
    let carried = edition.carried(
        "2026-01-12",
        NEW_COMMIT,
        &BTreeMap::from([("a".to_owned(), versions)]),
    );
    let [page] = carried.as_slice() else {
        panic!("one file: {carried:?}");
    };
    (
        String::from_utf8(page.bytes.clone()).expect("text"),
        page.tally.expect("a page's tally"),
    )
}

#[test]
fn a_cite_is_kept_moved_or_marked_changed_by_where_its_lines_stand() {
    let kept = Tally {
        kept: 1,
        ..Tally::default()
    };
    let moved = Tally {
        moved: 1,
        ..Tally::default()
    };
    let changed = Tally {
        changed: 1,
        ..Tally::default()
    };
    let old: &[u8] = b"x\ny\nz\n";
    let marked = format!("<cite data-changed=\"{OLD_COMMIT}\">");
    let rows: [(&str, &str, &[u8], &str, Tally); 11] = [
        ("the same place", "a:2", b"x\ny\nz\nw\n", "a:2", kept),
        ("there and elsewhere", "a:2", b"x\ny\ny\n", "a:2", kept),
        ("one other place", "a:2-3", b"w\nx\ny\nz\n", "a:3-4", moved),
        ("one line, up", "a:2", b"y\n", "a:1", moved),
        ("a span as written", "a:2-2", b"y\n", "a:1-1", moved),
        ("leading zeros", "a:02", b"y\n", "a:1", moved),
        ("other lines", "a:2", b"x\nY\nz\n", "", changed),
        ("two other places", "a:2", b"y\nx\ny\n", "", changed),
        ("a carriage return", "a:2", b"x\ny\r\nz\n", "", changed),
        ("past the end", "a:3-4", old, "", changed),
        (
            "numbers again in a comment",
            "a:2<!-- :2 -->",
            b"y\n",
            "",
            changed,
        ),
    ];
    for (row, cited, new, becomes, tally) in rows {
        let page = format!("<cite>{cited}</cite>");
        let expected = if becomes.is_empty() {
            format!("{marked}{cited}</cite>")
        } else {
            format!("<cite>{becomes}</cite>")
        };
        assert_eq!(
            carry(&page, &[], Some(old), Some(new)),
            (expected, tally),
            "{row}"
        );
    }
    for (row, before, after) in [
        ("no new file", Some(old), None),
        ("no old file", None, Some(old)),
        ("not text", Some(old), Some(b"x\ny\nz\n\0".as_slice())),
        ("not UTF-8", Some(old), Some(b"x\ny\nz\n\xff\n".as_slice())),
    ] {
        assert_eq!(
            carry("<cite>a:2</cite>", &[], before, after),
            (format!("{marked}a:2</cite>"), changed),
            "{row}"
        );
    }
    let already = "<cite data-changed=\"old\">a:2</cite>";
    assert_eq!(
        carry(already, &[("data-changed", "old")], Some(old), Some(old)),
        (already.to_owned(), changed)
    );
}
