#![cfg(test)]
#![cfg(unix)]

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
fn the_skeleton_filled_in_has_no_finding_but_uncovered() {
    let checkout = Checkout::empty(
        "# Layout\n\n## Layout\n\n- `src/`: the code, since T45.\n  - `queue`: the queue.\n",
    );
    let mut names = Vec::new();
    for entry in std::fs::read_dir(templates()).expect("the skeleton") {
        let entry = entry.expect("a file");
        let name = entry.file_name().into_string().expect("a name");
        let text = std::fs::read_to_string(entry.path())
            .expect("its text")
            .replace("EDITION-COMMIT", &checkout.base)
            .replace("EDITION-DATE", DATE);
        match name.as_str() {
            "list.html" => checkout.write(LIST, &text),
            "chapter.html" => checkout.edition("01-chapter.html", &text),
            _ => checkout.edition(&name, &text),
        }
        names.push(name);
    }
    names.sort_unstable();
    assert_eq!(
        names,
        [
            "chapter.html",
            "guide.css",
            "guide.js",
            "index.html",
            "list.html"
        ]
    );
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

#[test]
fn team_check_fails_on_a_file_added_to_a_listed_edition_that_is_no_text() {
    let checkout = Checkout::written();
    checkout.write(
        "crates/team-model/src/guide.rs",
        "pub fn kept_problems() {}\n",
    );
    checkout.write(
        "crates/team-model/tests/guide.rs",
        "fn each_edition_is_listed_with_the_digest_of_its_files_and_each_listed_one_is_there() {}\n",
    );
    let kept = || {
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
    };
    let (code, out, err) = kept();
    assert_eq!(code, Some(0), "{out}{err}");
    std::fs::write(checkout.path().join(at("shot.png")), [0x89, 0xff, 0x00]).expect("a file");
    let (code, out, err) = kept();
    assert_eq!(code, Some(1), "{out}{err}");
    assert!(out.contains("differs from the digest"), "{out}{err}");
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
        "Exit 0",
        "75",
    ] {
        assert!(out.contains(word), "{word}: {out}");
    }
}
