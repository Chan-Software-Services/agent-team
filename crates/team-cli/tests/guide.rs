#![cfg(test)]
#![cfg(unix)]

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const DATE: &str = "2026-01-05";

const LAYOUT: &str = "# Layout\n\
\n\
## Layout\n\
\n\
- `src/`: the code.\n\
\x20\x20- `queue`: the queue.\n";

const HEAD: &str = "<!doctype html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<meta name=\"guide-base\" content=\"BASE\">
<title>The team</title>
<link rel=\"stylesheet\" href=\"guide.css\">
<script src=\"guide.js\" defer></script>
</head>
<body>
<header>
<h1>The team</h1>
<time datetime=\"2026-01-05\">2026-01-05</time>
<code>BASE</code>
<nav><a href=\"index.html\">Contents</a></nav>
</header>
<main>
";

const FOOT: &str = "</main>
</body>
</html>
";

const INDEX: &str = "<h2>Parts</h2>
<nav><a href=\"01-team.html\">The team</a></nav>
<table id=\"parts\"></table>
";

const CHAPTER: &str = "<section id=\"queue\">
<h2>The queue</h2>
<p class=\"lead\">Why it is there.</p>
<p>It holds the work. <cite>src/queue:1-3</cite></p>
<h3>Words</h3>
<dl>
<dt>Task</dt>
<dd>A unit of work. <cite>src/queue:1</cite></dd>
</dl>
<table>
<caption>The states</caption>
<tr><th>State</th><th>Meaning</th></tr>
<tr><td>done</td><td>Merged. <cite>src/queue:2</cite></td></tr>
</table>
<details>
<summary>More</summary>
<p>Detail. <cite>src/queue:3</cite></p>
</details>
<figure>
<pre><code>team queue</code></pre>
<figcaption>The command. <cite>src/queue:1</cite></figcaption>
</figure>
<figure>
<svg viewBox=\"0 0 10 10\"><rect width=\"10\" height=\"10\"/><path d=\"M0 0L10 10\"/></svg>
<figcaption>A box &amp; its path. <cite>src/queue:2</cite></figcaption>
</figure>
<ul>
<li>Outer <cite>src/queue:1</cite>
<ul>
<li>Inner <cite>src/queue:2</cite></li>
</ul>
</li>
</ul>
<h4>End</h4>
</section>
";

struct Checkout {
    dir: tempfile::TempDir,
    base: String,
}

impl Checkout {
    fn empty(layout: &str) -> Self {
        let dir = tempfile::tempdir().expect("a directory");
        let mut checkout = Self {
            dir,
            base: String::new(),
        };
        checkout.git(&["init", "-q", "."]);
        checkout.write("LAYOUT.md", layout);
        checkout.write("src/queue", "one\ntwo\nthree\n");
        checkout.commit();
        checkout.base = checkout.git(&["rev-parse", "HEAD"]);
        checkout
    }

    fn new() -> Self {
        Self::with(LAYOUT)
    }

    fn with(layout: &str) -> Self {
        let checkout = Self::empty(layout);
        checkout.write(LIST, "<ul id=\"editions\">\n</ul>\n");
        checkout.page("index.html", INDEX);
        checkout.page("01-team.html", CHAPTER);
        checkout.edition("guide.css", "body { margin: 0; }\n");
        checkout.edition("guide.js", "\"use strict\";\n");
        checkout
    }

    fn written() -> Self {
        let checkout = Self::new();
        let (code, out, err) = checkout.check(&["--write"]);
        assert_eq!((code, out, err), (Some(0), clean(), String::new()));
        checkout
    }

    fn path(&self) -> &Path {
        self.dir.path()
    }

    fn git(&self, words: &[&str]) -> String {
        let output = Command::new("git")
            .arg("-C")
            .arg(self.path())
            .args(words)
            .env("HOME", self.path())
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_AUTHOR_NAME", "a")
            .env("GIT_AUTHOR_EMAIL", "a")
            .env("GIT_COMMITTER_NAME", "a")
            .env("GIT_COMMITTER_EMAIL", "a")
            .output()
            .expect("git runs");
        assert!(output.status.success(), "git {words:?}");
        String::from_utf8_lossy(&output.stdout).trim().to_owned()
    }

    fn commit(&self) {
        self.git(&["add", "-A"]);
        self.git(&["commit", "-q", "-m", "a"]);
    }

    fn write(&self, path: &str, text: &str) {
        let at = self.path().join(path);
        std::fs::create_dir_all(at.parent().expect("a parent")).expect("directories");
        std::fs::write(at, text).expect("a file");
    }

    fn read(&self, path: &str) -> String {
        std::fs::read_to_string(self.path().join(path)).expect("a file")
    }

    fn edition(&self, name: &str, text: &str) {
        self.write(&at(name), text);
    }

    fn page(&self, name: &str, main: &str) {
        let page = format!("{HEAD}{main}{FOOT}").replace("BASE", &self.base);
        self.edition(name, &page);
    }

    fn change(&self, name: &str, from: &str, to: &str) {
        let text = self.read(&at(name));
        assert!(text.contains(from), "{name} holds {from}");
        self.edition(name, &text.replacen(from, to, 1));
    }

    fn check(&self, words: &[&str]) -> (Option<i32>, String, String) {
        said(&self.run(&[&["check", DATE], words].concat(), None))
    }

    fn one(&self, path: &str, needle: &str, kind: &str, says: &str) {
        let line = 1 + self
            .read(path)
            .lines()
            .position(|line| line.contains(needle))
            .expect("the line");
        let (code, out, err) = self.check(&[]);
        assert_eq!((code, err.as_str()), (Some(1), ""), "{out}");
        let start = format!("{path}:{line}: {kind}: ");
        assert!(
            out.lines().count() == 1 && out.starts_with(&start) && out.contains(says),
            "{start}{says} alone, not:\n{out}"
        );
    }

    fn publish(&self) -> String {
        self.git(&["update-ref", "refs/remotes/origin/dev", "HEAD"]);
        self.git(&["rev-parse", "HEAD"])
    }

    fn skeleton(&self) {
        for name in SKELETON {
            let text = std::fs::read_to_string(templates().join(name)).expect("its text");
            self.write(&format!("templates/guide/{name}"), &text);
        }
    }

    fn start(&self, date: &str, at: &str) -> (Option<i32>, String, String) {
        said(&self.run(&["new", date, "--at", at], None))
    }

    fn held(&self) -> BTreeMap<String, Vec<u8>> {
        let mut held = BTreeMap::new();
        let mut directories = vec![self.path().join("docs")];
        while let Some(directory) = directories.pop() {
            for entry in std::fs::read_dir(directory).into_iter().flatten() {
                let path = entry.expect("an entry").path();
                if path.is_dir() {
                    directories.push(path.clone());
                    held.insert(path.display().to_string(), Vec::new());
                } else {
                    held.insert(
                        path.display().to_string(),
                        std::fs::read(&path).expect("its bytes"),
                    );
                }
            }
        }
        held
    }

    fn run(&self, words: &[&str], path: Option<&Path>) -> Output {
        let mut command = Command::new(env!("CARGO_BIN_EXE_team"));
        command
            .arg("guide")
            .args(words)
            .arg("--root")
            .arg(self.path())
            .env("HOME", self.path())
            .env("TEAM_LIB", self.path().join("bin/lib"))
            .env_remove("TEAM_HOME")
            .env_remove("XDG_RUNTIME_DIR");
        if let Some(path) = path {
            command.env("PATH", path);
        }
        command.output().expect("team runs")
    }
}

const LIST: &str = "docs/guide/index.html";

const LATER: &str = "2026-01-12";

const SKELETON: [&str; 5] = [
    "chapter.html",
    "guide.css",
    "guide.js",
    "index.html",
    "list.html",
];

fn at(name: &str) -> String {
    format!("docs/guide/{DATE}/{name}")
}

fn clean() -> String {
    format!("team guide: {DATE} is clean: 2 pages, 8 statements, 8 sources\n")
}

fn said(output: &Output) -> (Option<i32>, String, String) {
    (
        output.status.code(),
        String::from_utf8_lossy(&output.stdout).into_owned(),
        String::from_utf8_lossy(&output.stderr).into_owned(),
    )
}

fn templates() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../templates/guide")
}

#[test]
fn a_clean_edition_with_every_element_is_filled_listed_and_said_to_be_clean() {
    let checkout = Checkout::written();
    let index = checkout.read(&at("index.html"));
    let chapter = "<a href=\"01-team.html#queue\">The queue</a>";
    for (part, words, line) in [("src/", "the code.", 5), ("src/queue", "the queue.", 6)] {
        let row = format!(
            "<tr><td><code>{part}</code></td><td>{words}</td><td><cite>LAYOUT.md:{line}</cite>\
             </td><td>{chapter}</td></tr>\n"
        );
        assert!(index.contains(&row), "{index}");
    }
    let list = checkout.read(LIST);
    let entry = format!(
        "<li data-edition=\"{DATE}\" data-base=\"{}\" data-digest=\"",
        checkout.base
    );
    assert!(list.contains(&entry), "{list}");
    assert_eq!(checkout.check(&[]), (Some(0), clean(), String::new()));
}

const TEAM: &str = "docs/guide/2026-01-05/01-team.html";

fn broken(from: &str, to: &str) -> Checkout {
    let checkout = Checkout::written();
    checkout.change("01-team.html", from, to);
    checkout
}

fn also(statement: &str) -> Checkout {
    broken("<h4>End</h4>", &format!("<h4>End</h4>\n{statement}"))
}

#[test]
fn a_page_with_an_element_that_is_never_closed_is_one_form_finding_that_no_other_check_reads() {
    for (from, to, needle, name) in [
        (
            "<p>Detail. <cite>src/queue:3</cite></p>",
            "<p>Detail.",
            "<p>Detail.",
            "p",
        ),
        (
            "<li>Inner <cite>src/queue:2</cite></li>",
            "<li>Inner",
            "<li>Inner",
            "li",
        ),
        (
            "<h4>End</h4>\n</section>",
            "<h4>End</h4>",
            "<section id=",
            "section",
        ),
        (
            "<cite>src/queue:3</cite></p>",
            "<cite>src/queue:3</p>",
            "<p>Detail.",
            "cite",
        ),
    ] {
        let says = format!("`<{name}>` has no end tag");
        broken(from, to).one(TEAM, needle, "form", &says);
    }
}

#[test]
fn a_page_that_does_not_parse_is_one_form_finding() {
    also("<div <").one(TEAM, "<div <", "form", "`&lt;`");
}

#[test]
fn a_file_an_edition_does_not_hold_and_a_handler_of_its_own_are_form() {
    also("<p onclick=\"go()\">Held. <cite>src/queue:1</cite></p>").one(
        TEAM,
        "onclick",
        "form",
        "`onclick` handler",
    );
    let checkout = Checkout::written();
    checkout.edition("notes.txt", "x\n");
    checkout.one(&at("notes.txt"), "x", "form", "");
}

#[test]
fn a_cite_of_what_is_not_there_is_source() {
    broken("src/queue:1-3", "src/queue:1-4").one(TEAM, "src/queue:1-4", "source", "src/queue");
    also("<p>Held. <cite>src/nothing:1</cite></p>").one(
        TEAM,
        "src/nothing",
        "source",
        "src/nothing",
    );
}

#[test]
fn a_statement_with_no_cite_is_unsourced_and_so_is_its_text_in_a_bare_div() {
    broken("<p>Detail. <cite>src/queue:3</cite></p>", "<p>Detail.</p>").one(
        TEAM,
        "<p>Detail.</p>",
        "unsourced",
        "",
    );
    broken(
        "<p>It holds the work. <cite>src/queue:1-3</cite></p>",
        "<div>It holds the work. <cite>src/queue:1-3</cite></div>",
    )
    .one(TEAM, "<div>", "unsourced", "");
}

#[test]
fn a_cite_marked_changed_is_changed_alone_even_when_its_file_is_gone() {
    for cited in ["src/queue:3", "src/gone:9"] {
        let cite = format!("<cite data-changed=\"0123\">{cited}</cite>");
        broken("<cite>src/queue:3</cite>", &cite).one(TEAM, "data-changed", "changed", "git diff");
    }
}

#[test]
fn a_part_no_statement_cites_is_uncovered() {
    let checkout = Checkout::with(&format!("{LAYOUT}- `zz`: the rest.\n"));
    checkout.check(&["--write"]);
    checkout.one("LAYOUT.md", "`zz`", "uncovered", "zz");
}

#[test]
fn a_table_or_a_bullet_that_is_not_as_write_takes_it_is_parts() {
    let checkout = Checkout::written();
    checkout.change("index.html", "<td>the queue.</td>", "<td>a queue.</td>");
    checkout.one(&at("index.html"), "id=\"parts\"", "parts", "--write");
    let checkout = Checkout::with(&format!("{LAYOUT}- `zz` the rest.\n"));
    checkout.check(&["--write"]);
    checkout.one("LAYOUT.md", "`zz`", "parts", "");
    for bullet in [
        "* `zz`: z.",
        "+ `zz`: z.",
        "-`zz`: z.",
        "`zz`: z.",
        "`yy`, `zz`: z.",
    ] {
        let checkout = Checkout::with(&format!("{LAYOUT}{bullet}\n"));
        checkout.check(&["--write"]);
        checkout.one("LAYOUT.md", "`zz`", "parts", "");
    }
}

#[test]
fn a_link_to_no_section_is_link() {
    also("<p>See <a href=\"#nothing\">that</a>. <cite>src/queue:1</cite></p>")
        .one(TEAM, "#nothing", "link", "#nothing");
    for climb in ["/../../evil/repo", "/%2E%2e/x", "\\..\\x", "/.&#9;./x"] {
        let href = format!("https://github.com/Chan-Software-Services/agent-team{climb}");
        also(&format!(
            "<p>See <a href=\"{href}\">that</a>. <cite>src/queue:1</cite></p>"
        ))
        .one(TEAM, "<p>See", "link", "other than");
    }
}

#[test]
fn what_loads_from_outside_is_outside() {
    also("<img src=\"https://example.com/a.png\" alt=\"\">").one(
        TEAM,
        "example.com",
        "outside",
        "",
    );
    for thing in [
        r#"<img src="https&colon;//evil.example/a.png" alt="">"#,
        r#"<img src="ht&Tab;tps://evil.example/a.png" alt="">"#,
        r#"<img src="\\evil.example\a" alt="">"#,
        r#"<svg><rect fill="url(https://evil.example/a#x)"/></svg>"#,
        r##"<a href="#queue" ping="https://evil.example/p">that</a>"##,
        r#"<iframe srcdoc="&lt;img src=//evil.example&gt;"></iframe>"#,
    ] {
        also(&format!("<p>See {thing} <cite>src/queue:1</cite></p>")).one(
            TEAM,
            "evil.example",
            "outside",
            "",
        );
    }
    for (name, added) in [
        ("guide.css", "a { b: URL(HTTPS://evil.example/a.png); }"),
        (
            "guide.css",
            r#"a { b: image-set("https://evil.example/b.png" 1x); }"#,
        ),
        ("guide.js", r#"new WebSocket("wss://evil.example/s");"#),
        ("guide.js", r#"new Image().src = "HTTPS://evil.example/a";"#),
    ] {
        let checkout = Checkout::written();
        let text = checkout.read(&at(name)) + added + "\n";
        checkout.edition(name, &text);
        checkout.one(&at(name), "evil.example", "outside", "");
    }
}

#[test]
fn a_style_sheet_that_is_only_an_alternate_one_is_form_too() {
    also(r#"<link rel="alternate stylesheet" href="other.css">"#).one(
        TEAM,
        "other.css",
        "form",
        "guide.css",
    );
}

#[test]
fn a_header_or_footer_holds_no_words_but_the_title_date_commit_and_menu() {
    for footer in [
        "<footer><h3>The queue never loses work.</h3></footer>",
        "<footer><nav>The queue never loses work.</nav></footer>",
    ] {
        broken("</main>", &format!("</main>\n{footer}")).one(TEAM, "<footer>", "unsourced", "");
    }
}

#[test]
fn private_things_are_findings_and_the_first_task_number_is_none() {
    let long = "1".repeat(17);
    for thing in [
        "T12",
        "who@example.org",
        "/home/someone",
        long.as_str(),
        "who&#64;example.org",
        "who&commat;example&period;org",
        "&#84;12",
        "&sol;home&sol;someone",
        "<svg><path d=\"see T12\"/></svg>",
        "<svg><path d=\"see /home/someone\"/></svg>",
        "who&#64example.org",
    ] {
        also(&format!("<p>Ask {thing}. <cite>src/queue:1</cite></p>"))
            .one(TEAM, "<p>Ask", "private", "");
    }
    for fine in [
        "<p>Ask T0. <cite>src/queue:1</cite></p>",
        "<svg><path d=\"M0 0 Q5 5 8 8\nT10 10\"/></svg>",
    ] {
        let (code, out, _) = also(fine).check(&[]);
        assert_eq!(code, Some(0), "{out}");
    }
}

#[test]
fn a_second_write_changes_no_byte_and_a_changed_edition_gets_a_new_digest() {
    let checkout = Checkout::written();
    let (list, index) = (checkout.read(LIST), checkout.read(&at("index.html")));
    let again = checkout.check(&["--write"]);
    assert_eq!(again, (Some(0), clean(), String::new()));
    assert_eq!(checkout.read(LIST), list);
    assert_eq!(checkout.read(&at("index.html")), index);
    checkout.change("01-team.html", "Detail.", "Details.");
    checkout.check(&["--write"]);
    let renewed = checkout.read(LIST);
    assert!(renewed != list && renewed.matches("data-edition").count() == 1);
    checkout.write(
        LIST,
        &renewed.replace("<li data-edition", "<li\n  data-edition"),
    );
    checkout.change("01-team.html", "Details.", "Detail.");
    checkout.check(&["--write"]);
    let rewritten = checkout.read(LIST);
    assert!(
        rewritten.matches("data-edition").count() == 1,
        "{rewritten}"
    );
}

#[test]
fn new_makes_the_first_edition_from_the_skeleton_and_it_lacks_only_coverage() {
    let checkout = Checkout::empty(
        "# Layout\n\n## Layout\n\n- `src/`: the code, since T45.\n  - `queue`: the queue.\n",
    );
    checkout.skeleton();
    let mut names: Vec<String> = std::fs::read_dir(templates())
        .expect("the skeleton")
        .map(|entry| {
            entry
                .expect("a file")
                .file_name()
                .into_string()
                .expect("a name")
        })
        .collect();
    names.sort_unstable();
    assert_eq!(names, SKELETON);
    let head = checkout.publish();
    let (code, out, err) = checkout.start(DATE, &head);
    assert_eq!((code, err.as_str()), (Some(0), ""), "{out}");
    assert_eq!(
        out,
        format!(
            "team guide: docs/guide/{DATE}/index.html: 0 kept, 0 moved, 0 changed\n\
             team guide: docs/guide/{DATE}/01-chapter.html: 0 kept, 0 moved, 0 changed\n\
             team guide: next, team guide check {DATE} --write --root {}\n",
            checkout.path().display()
        )
    );
    for name in ["index.html", "01-chapter.html"] {
        let page = checkout.read(&at(name));
        assert!(
            page.contains(&format!("<meta name=\"guide-base\" content=\"{head}\">"))
                && page.contains(&format!(
                    "<time datetime=\"{DATE}\">{DATE}</time> <code>{head}</code>"
                ))
                && !page.contains("EDITION"),
            "{name}:\n{page}"
        );
    }
    for (name, copy) in [
        ("guide.css", at("guide.css")),
        ("guide.js", at("guide.js")),
        ("list.html", LIST.to_owned()),
    ] {
        assert_eq!(
            checkout.read(&copy),
            checkout.read(&format!("templates/guide/{name}")),
            "{copy}"
        );
    }
    assert_eq!(checkout.read("docs/guide/.ignore"), "*\n");
    let (code, out, err) = checkout.check(&["--write"]);
    assert_eq!((code, err.as_str()), (Some(1), ""), "{out}");
    assert!(
        !out.is_empty()
            && out
                .lines()
                .all(|line| line.starts_with("LAYOUT.md:") && line.contains(": uncovered: ")),
        "{out}"
    );
    assert!(
        checkout
            .read(&at("index.html"))
            .contains("<td><code>src/queue</code></td>")
    );
}

const SOURCES: [(&str, &str, &str); 7] = [
    ("same", "a\nb\n", "a\nb\na\nb\n"),
    ("moved", "a\nb\n", "new\nnewer\na\nb\n"),
    ("changed", "a\nb\n", "a\nB\n"),
    ("doubled", "a\nb\n", "new\na\nb\na\nb\n"),
    ("gone", "a\nb\n", ""),
    ("renamed", "a\nb\n", ""),
    ("binary", "a\nb\n", "a\nb\n\0"),
];

const SOURCE_LAYOUT: &str = "## Layout\n\n- `src/`: the code.\n";

fn with_sources() -> Checkout {
    let checkout = Checkout::empty(SOURCE_LAYOUT);
    for (name, before, _) in SOURCES {
        checkout.write(&format!("src/{name}"), before);
    }
    checkout.commit();
    let base = checkout.git(&["rev-parse", "HEAD"]);
    let checkout = Checkout { base, ..checkout };
    checkout.write(LIST, "<ul id=\"editions\">\n</ul>\n");
    checkout.page("index.html", INDEX);
    let statements: String = SOURCES
        .iter()
        .map(|(name, _, _)| format!("<p>The {name} one. <cite>src/{name}:1-2</cite></p>\n"))
        .collect();
    checkout.page(
        "01-team.html",
        &format!(
            "<section id=\"queue\">\n<h2>The queue</h2>\n{statements}\
             <p>A line. <cite>src/moved:2</cite></p>\n</section>\n"
        ),
    );
    checkout.edition("guide.css", "body { margin: 1em; }\n");
    checkout.edition("guide.js", "\"use strict\";\n");
    let (code, out, err) = checkout.check(&["--write"]);
    assert_eq!((code, err.as_str()), (Some(0), ""), "{out}");
    checkout.commit();
    checkout
}

#[test]
fn new_copies_the_newest_edition_and_carries_each_unchanged_source_over() {
    let checkout = with_sources();
    for (name, _, after) in SOURCES {
        let path = checkout.path().join("src").join(name);
        match name {
            "gone" => std::fs::remove_file(path).expect("removed"),
            "renamed" => {
                std::fs::rename(path, checkout.path().join("src/elsewhere")).expect("renamed")
            }
            _ => checkout.write(&format!("src/{name}"), after),
        }
    }
    checkout.write(
        "LAYOUT.md",
        &format!("{SOURCE_LAYOUT}\x20\x20- `elsewhere`: what was renamed.\n"),
    );
    checkout.commit();
    let head = checkout.publish();
    let before = checkout.held();
    let old = checkout.base.clone();
    let (code, out, err) = checkout.start(LATER, &head);
    assert_eq!((code, err.as_str()), (Some(0), ""), "{out}");
    assert_eq!(
        out,
        format!(
            "team guide: docs/guide/{LATER}/index.html: 0 kept, 0 moved, 0 changed\n\
             team guide: docs/guide/{LATER}/01-team.html: 1 kept, 2 moved, 5 changed\n\
             team guide: next, team guide check {LATER} --write --root {}\n",
            checkout.path().display()
        )
    );
    let after = checkout.held();
    for (path, bytes) in &before {
        assert_eq!(after.get(path), Some(bytes), "{path}");
    }
    let page = checkout.read(&format!("docs/guide/{LATER}/01-team.html"));
    for cite in [
        "<cite>src/same:1-2</cite>",
        "<cite>src/moved:3-4</cite>",
        "<cite>src/moved:4</cite>",
    ] {
        assert!(page.contains(cite), "{cite}:\n{page}");
    }
    for name in ["changed", "doubled", "gone", "renamed", "binary"] {
        let cite = format!("<cite data-changed=\"{old}\">src/{name}:1-2</cite>");
        assert!(page.contains(&cite), "{cite}:\n{page}");
    }
    assert!(
        page.contains(&format!("<meta name=\"guide-base\" content=\"{head}\">"))
            && page.contains(&format!(
                "<time datetime=\"{LATER}\">{LATER}</time>\n<code>{head}</code>"
            ))
            && !page.contains(DATE),
        "{page}"
    );
    let index = format!("docs/guide/{LATER}/index.html");
    let table = |text: &str| {
        let start = text.find("<table id=\"parts\">").expect("the table");
        let end = text.find("</table>").expect("its end");
        text.get(start..end).expect("the table").to_owned()
    };
    assert_eq!(
        table(&checkout.read(&index)),
        table(&checkout.read(&at("index.html")))
    );
    let kinds = |words: &[&str]| -> Vec<String> {
        let (code, out, err) = said(&checkout.run(&[&["check", LATER], words].concat(), None));
        assert_eq!((code, err.as_str()), (Some(1), ""), "{out}");
        out.lines()
            .map(|line| line.split(": ").nth(1).expect("a kind").to_owned())
            .collect()
    };
    let unwritten = kinds(&[]);
    assert!(
        unwritten.iter().any(|kind| kind == "parts"),
        "{unwritten:?}"
    );
    let mut written = kinds(&["--write"]);
    written.sort_unstable();
    assert_eq!(
        written,
        [
            "changed",
            "changed",
            "changed",
            "changed",
            "changed",
            "uncovered"
        ]
    );
    let (_, out, _) = said(&checkout.run(&["check", LATER], None));
    assert!(
        out.contains(&format!(
            "`src/gone:1-2` changed: git diff {old} {head} -- src/gone"
        )),
        "{out}"
    );
}

#[test]
fn new_refuses_a_date_a_commit_or_a_newest_edition_it_cannot_start_from() {
    let checkout = with_sources();
    let head = checkout.publish();
    let refused = |date: &str, at: &str, code: i32, says: &str| {
        let before = checkout.held();
        let (exit, out, err) = checkout.start(date, at);
        assert_eq!((exit, out.as_str()), (Some(code), ""), "{date} {at}: {err}");
        assert!(err.contains(says), "{date} {at}: {says}, not {err}");
        assert_eq!(checkout.held(), before, "{date} {at}");
    };
    refused("2026-02-30", &head, 2, "YYYY-MM-DD");
    refused("2026-1-12", &head, 2, "YYYY-MM-DD");
    refused(LATER, head.get(..12).expect("a prefix"), 2, "40 hex digits");
    refused(LATER, "HEAD", 2, "40 hex digits");
    refused(DATE, &head, 1, "already has an edition");
    refused("2026-01-04", &head, 1, "not later than 2026-01-05");
    refused(LATER, &checkout.base, 1, "not the checkout's HEAD");
    refused(LATER, &"0".repeat(40), 1, "not the checkout's HEAD");
    checkout.write("src/queue", "one\ntwo\nthree\nfour\n");
    checkout.commit();
    let unpublished = checkout.git(&["rev-parse", "HEAD"]);
    refused(LATER, &unpublished, 1, "not on origin/dev");
    let head = checkout.publish();
    let list = checkout.read(LIST);
    checkout.change("guide.css", "1em", "2em");
    refused(LATER, &head, 1, "differs from the digest");
    checkout.change("guide.css", "2em", "1em");
    checkout.write(LIST, "<ul id=\"editions\">\n</ul>\n");
    refused(LATER, &head, 1, "team guide check 2026-01-05 --write");
    std::fs::remove_file(checkout.path().join(LIST)).expect("removed");
    refused(LATER, &head, 1, "docs/guide/index.html is not there");
    checkout.write(LIST, &list);
    std::fs::remove_dir_all(checkout.path().join("docs/guide").join(DATE)).expect("removed");
    refused(LATER, &head, 1, "holds no edition");
}

#[test]
fn new_replaces_what_a_run_that_died_left() {
    let checkout = Checkout::empty(LAYOUT);
    checkout.skeleton();
    let head = checkout.publish();
    checkout.write(&format!("docs/guide/.new-{DATE}/left.html"), "left\n");
    let (code, out, err) = checkout.start(DATE, &head);
    assert_eq!((code, err.as_str()), (Some(0), ""), "{out}");
    assert!(
        !checkout
            .path()
            .join(format!("docs/guide/.new-{DATE}"))
            .exists()
    );
    assert!(!checkout.path().join(at("left.html")).exists());
    assert!(checkout.path().join(at("index.html")).exists());
}

#[test]
fn new_writes_nothing_when_git_does_not_answer() {
    let checkout = Checkout::empty(LAYOUT);
    checkout.skeleton();
    let head = checkout.publish();
    let nothing = tempfile::tempdir().expect("a directory");
    let output = checkout.run(&["new", DATE, "--at", &head], Some(nothing.path()));
    let (code, out, err) = said(&output);
    assert_eq!((code, out.as_str()), (Some(75), ""), "{err}");
    assert_eq!(checkout.held(), BTreeMap::new());
}

fn kept(checkout: &Checkout) -> (Option<i32>, String, String) {
    checkout.write(
        "crates/team-model/src/guide.rs",
        "pub fn kept_problems() {}\n",
    );
    checkout.write(
        "crates/team-model/tests/guide.rs",
        "fn each_edition_is_listed_with_the_digest_of_its_files_and_each_listed_one_is_there() {}\n",
    );
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["check", "--rule", "guide.editions-kept", "--root"])
        .arg(checkout.path())
        .env("HOME", checkout.path())
        .env("TEAM_LIB", checkout.path().join("bin/lib"))
        .env_remove("TEAM_HOME")
        .env_remove("XDG_RUNTIME_DIR")
        .output()
        .expect("team runs");
    said(&output)
}

#[test]
fn team_check_fails_on_a_file_added_to_a_listed_edition_that_is_no_text() {
    let checkout = Checkout::written();
    let (code, out, err) = kept(&checkout);
    assert_eq!(code, Some(0), "{out}{err}");
    std::fs::write(checkout.path().join(at("shot.png")), [0x89, 0xff, 0x00]).expect("a file");
    let (code, out, err) = kept(&checkout);
    assert_eq!(code, Some(1), "{out}{err}");
    assert!(out.contains("differs from the digest"), "{out}{err}");
}

#[test]
fn a_link_in_an_edition_fails_the_check_and_team_check() {
    for (name, target) in [
        ("code", "../../../src"),
        ("gone", "../../../nowhere"),
        ("guide.css", "../../../kept.css"),
    ] {
        let checkout = Checkout::written();
        checkout.write("kept.css", &checkout.read(&at("guide.css")));
        let link = checkout.path().join(at(name));
        if link.exists() {
            std::fs::remove_file(&link).expect("removed");
        }
        std::os::unix::fs::symlink(target, &link).expect("a link");

        let (code, out, err) = checkout.check(&[]);
        assert_eq!((code, err.as_str()), (Some(1), ""), "{name}: {out}");
        let start = format!("{}:1: form: ", at(name));
        assert!(
            out.lines().count() == 1 && out.starts_with(&start),
            "{start}... alone, not:\n{out}"
        );

        let (code, out, err) = kept(&checkout);
        assert_eq!(code, Some(1), "{name}: {out}{err}");
        assert!(out.contains(&at(name)), "{name}: {out}{err}");
    }
}

#[test]
fn write_refuses_an_edition_that_is_not_the_newest_or_is_merged_or_has_no_list() {
    let refused = |checkout: &Checkout, says: &str| {
        let index = checkout.read(&at("index.html"));
        let (code, out, err) = checkout.check(&["--write"]);
        assert_eq!((code, out.as_str()), (Some(1), ""), "{err}");
        assert!(
            err.starts_with("team guide: ") && err.contains(says),
            "{err}"
        );
        assert_eq!(checkout.read(&at("index.html")), index);
    };
    let checkout = Checkout::new();
    checkout.write("docs/guide/2026-02-01/index.html", "x");
    refused(&checkout, "2026-02-01");
    let checkout = Checkout::new();
    std::fs::remove_file(checkout.path().join(LIST)).expect("removed");
    refused(&checkout, "templates/guide/list.html");
    let checkout = Checkout::written();
    checkout.commit();
    checkout.git(&["update-ref", "refs/remotes/origin/dev", "HEAD"]);
    refused(&checkout, "origin/dev");
    assert_eq!(checkout.check(&[]), (Some(0), clean(), String::new()));
}

#[test]
fn a_date_with_no_edition_is_refused_and_a_word_that_is_no_date_is_a_bad_command_line() {
    let checkout = Checkout::new();
    let (code, _, err) = said(&checkout.run(&["check", "2026-03-03"], None));
    assert_eq!(code, Some(1));
    assert!(err.contains("holds no edition"), "{err}");
    for word in ["today", "2026-99-99", "2026-02-30"] {
        let (code, _, err) = said(&checkout.run(&["check", word], None));
        assert_eq!(code, Some(2), "{err}");
    }
}

#[test]
fn when_git_does_not_answer_nothing_is_written() {
    let checkout = Checkout::new();
    let nothing = tempfile::tempdir().expect("a directory");
    let index = checkout.read(&at("index.html"));
    let list = checkout.read(LIST);
    let (code, out, err) = said(&checkout.run(&["check", DATE, "--write"], Some(nothing.path())));
    assert_eq!((code, out.as_str()), (Some(75), ""), "{err}");
    assert_eq!(checkout.read(&at("index.html")), index);
    assert_eq!(checkout.read(LIST), list);
}

#[test]
fn the_full_help_lists_the_exit_codes_and_every_finding() {
    let output = Command::new(env!("CARGO_BIN_EXE_team"))
        .args(["guide", "--help=full"])
        .output()
        .expect("team runs");
    let (code, out, err) = said(&output);
    assert_eq!(code, Some(0), "{err}");
    for word in [
        "form ",
        "source ",
        "unsourced ",
        "changed ",
        "uncovered ",
        "parts ",
        "link ",
        "outside ",
        "private ",
        "team guide new <date> --at <sha>",
        "Exit 0",
        "75",
    ] {
        assert!(out.contains(word), "{word}: {out}");
    }
}
