use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::ops::Range;
use std::sync::LazyLock;

use regex::Regex;

use crate::chain::sha256_hex;
use crate::check::{Problem, Tree};
use crate::rules::Rule;

mod carry;
mod pages;

pub use carry::{Carried, Tally, Versions};
pub use pages::is_commit;

pub const KEPT: &str = "guide.editions-kept";
pub const EDITIONS: &str = "docs/guide/";
pub const LIST: &str = "docs/guide/index.html";
pub const LAYOUT: &str = "LAYOUT.md";
pub const INDEX: &str = "index.html";
pub const STYLE: &str = "guide.css";
pub const SCRIPT: &str = "guide.js";
pub const REPOSITORY: &str = "https://github.com/Chan-Software-Services/agent-team";
const LIST_OPENS: &str = "<ul id=\"editions\">";

fn pattern(source: &str) -> Option<Regex> {
    Regex::new(source).ok()
}

static PAGE: LazyLock<Option<Regex>> =
    LazyLock::new(|| pattern(r"\A(?:index|[0-9]{2}-[a-z0-9-]+)\.html\z"));
static BULLET: LazyLock<Option<Regex>> =
    LazyLock::new(|| pattern(r"\A( *)- (`[^`]+`(?:, `[^`]+`)*): (\S.*)\z"));
static LISTED: LazyLock<Option<Regex>> = LazyLock::new(|| {
    pattern(r#"<li\s+data-edition="([^"]*)"\s+data-base="([^"]*)"\s+data-digest="([^"]*)""#)
});
static EMAIL: LazyLock<Option<Regex>> =
    LazyLock::new(|| pattern(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"));
static WORD: LazyLock<Option<Regex>> = LazyLock::new(|| pattern(r"[A-Za-z0-9]+"));
static DIGITS: LazyLock<Option<Regex>> = LazyLock::new(|| pattern(r"[0-9]{17,}"));
const BEFORE_AN_ABSOLUTE_PATH: &str = r"(?:(?:\A|[^A-Za-z0-9_./-])(?:-[A-Za-z]+)?|\\[A-Za-z0-9])";
static HOME_PATH: LazyLock<Option<Regex>> = LazyLock::new(|| {
    let after_a_host = r#"[A-Za-z][A-Za-z0-9+.-]*://[^/\s"'<>]*"#;
    pattern(&format!(
        "(?:{BEFORE_AN_ABSOLUTE_PATH}|{after_a_host})/+(?:home|Users)/"
    ))
});
static HTTP_URL: LazyLock<Option<Regex>> = LazyLock::new(|| {
    pattern(
        r"(?i)\bhttps?://(?:(?:[A-Za-z0-9_.~%:-]*@)?\[[0-9A-Fa-f:.]+\](?::[0-9]+)?|[A-Za-z0-9_.~%@:-]*)(?:/[A-Za-z0-9_.~%+@!$&*-]*)*",
    )
});
static HOME_BELOW: LazyLock<Option<Regex>> = LazyLock::new(|| {
    let directories_above = r#"(?:[^/\s"'<>]+/+)+"#;
    pattern(&format!(
        "{BEFORE_AN_ABSOLUTE_PATH}/+{directories_above}(?:home|Users)/"
    ))
});
static TASK: LazyLock<Option<Regex>> = LazyLock::new(|| pattern(r"\bT[0-9]+\b"));
static OTHER_BULLET: LazyLock<Option<Regex>> =
    LazyLock::new(|| pattern(r"\A\s*(?:[*+]\s|-`|`[^`]+`(?:, `[^`]+`)*:)"));
static PATH_DATA: LazyLock<Option<Regex>> = LazyLock::new(|| {
    pattern(
        r#"(<path\b[^<>]*?\sd\s*=\s*["'])(\s*[Mm]\s*[+.-]?[0-9][MmZzLlHhVvCcSsQqTtAaEe0-9\s,.+-]*)(["'])"#,
    )
});

fn found<'t>(
    pattern: &'static LazyLock<Option<Regex>>,
    text: &'t str,
) -> impl Iterator<Item = regex::Match<'t>> {
    pattern.iter().flat_map(move |regex| regex.find_iter(text))
}

fn line_of(text: &str, at: usize) -> usize {
    1 + text.bytes().take(at).filter(|byte| *byte == b'\n').count()
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Node {
    Element(Element),
    Text { text: String, line: usize },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Element {
    pub name: String,
    pub attributes: Vec<(String, String)>,
    pub line: usize,
    pub span: Range<usize>,
    pub children: Vec<Node>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Broken {
    pub line: usize,
    pub what: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct File {
    pub name: String,
    pub bytes: Vec<u8>,
    pub page: Option<Result<Vec<Node>, Broken>>,
}

#[must_use]
pub fn is_page(name: &str) -> bool {
    PAGE.as_ref().is_some_and(|regex| regex.is_match(name))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Kind {
    Form,
    Source,
    Unsourced,
    Changed,
    Uncovered,
    Parts,
    Link,
    Outside,
    Private,
}

impl Kind {
    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            Self::Form => "form",
            Self::Source => "source",
            Self::Unsourced => "unsourced",
            Self::Changed => "changed",
            Self::Uncovered => "uncovered",
            Self::Parts => "parts",
            Self::Link => "link",
            Self::Outside => "outside",
            Self::Private => "private",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Finding {
    pub path: String,
    pub line: usize,
    pub kind: Kind,
    pub what: String,
}

impl std::fmt::Display for Finding {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "{}:{}: {}: {}",
            self.path,
            self.line,
            self.kind.word(),
            self.what
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Part {
    pub path: String,
    pub words: String,
    pub line: usize,
}

#[must_use]
pub fn layout_parts(layout: &str) -> (Vec<Part>, Vec<usize>) {
    let mut parts = Vec::new();
    let mut unknown = Vec::new();
    let mut under: Vec<(usize, Option<String>)> = Vec::new();
    let mut in_section = false;
    for (index, line) in layout.lines().enumerate() {
        let number = index + 1;
        if line.starts_with("## ") {
            in_section = line == "## Layout";
            continue;
        }
        let bulleted =
            line.trim_start().starts_with("- ") || found(&OTHER_BULLET, line).next().is_some();
        if !in_section || !bulleted {
            continue;
        }
        let indent = line.len() - line.trim_start().len();
        under.retain(|(above, _)| *above < indent);
        let above = under.last().map(|(_, directory)| directory.clone());
        let Some(bullet) = BULLET.as_ref().and_then(|regex| regex.captures(line)) else {
            unknown.push(number);
            under.push((indent, None));
            continue;
        };
        let names = bullet.get(2).map_or("", |names| names.as_str());
        let words = bullet.get(3).map_or("", |words| words.as_str());
        let mut directory = None;
        for name in names.split(", ").map(|name| name.trim_matches('`')) {
            let path = match &above {
                None => name.to_owned(),
                Some(None) => continue,
                Some(Some(parent)) if name.starts_with(parent.as_str()) => name.to_owned(),
                Some(Some(parent)) => format!("{parent}{name}"),
            };
            if directory.is_none() && path.ends_with('/') {
                directory = Some(path.clone());
            }
            if !path.contains('<') && !path.starts_with("tests/") {
                parts.push(Part {
                    path,
                    words: words.to_owned(),
                    line: number,
                });
            }
        }
        under.push((indent, directory));
    }
    (parts, unknown)
}

#[must_use]
pub fn digest(files: &[(&str, &[u8])]) -> String {
    let mut sorted: Vec<&(&str, &[u8])> = files.iter().collect();
    sorted.sort_by_key(|(name, _)| *name);
    let mut all = Vec::new();
    for (name, bytes) in sorted {
        all.extend_from_slice(name.as_bytes());
        all.push(0);
        all.extend_from_slice(bytes.len().to_string().as_bytes());
        all.push(0);
        all.extend_from_slice(bytes);
    }
    sha256_hex(&all)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Listed {
    pub date: String,
    pub base: String,
    pub digest: String,
    pub line: usize,
}

#[must_use]
pub fn listed(list: &str) -> Vec<Listed> {
    LISTED
        .iter()
        .flat_map(|regex| regex.captures_iter(list))
        .map(|captures| {
            let group = |at| {
                captures
                    .get(at)
                    .map_or_else(String::new, |group| group.as_str().to_owned())
            };
            Listed {
                date: group(1),
                base: group(2),
                digest: group(3),
                line: line_of(list, captures.get(0).map_or(0, |all| all.start())),
            }
        })
        .collect()
}

#[must_use]
pub fn with_listed(list: &str, date: &str, base: &str, digest: &str) -> Option<String> {
    let entry = format!(
        "<li data-edition=\"{date}\" data-base=\"{base}\" data-digest=\"{digest}\">\
         <a href=\"{date}/\">{date}</a></li>"
    );
    let held = LISTED
        .iter()
        .flat_map(|regex| regex.captures_iter(list))
        .find(|captures| captures.get(1).is_some_and(|held| held.as_str() == date))
        .and_then(|captures| captures.get(0));
    let mut new = list.to_owned();
    if let Some(start) = held.map(|held| held.start()) {
        let end = list.get(start..)?.find("</li>")? + start + "</li>".len();
        new.replace_range(start..end, &entry);
    } else {
        let after = list.find(LIST_OPENS)? + LIST_OPENS.len();
        new.insert_str(after, &format!("\n{entry}"));
    }
    Some(new)
}

#[must_use]
pub fn kept_problems(rules: &[Rule], tree: &dyn Tree) -> Vec<Problem> {
    if !rules.iter().any(|rule| rule.id == KEPT) {
        return Vec::new();
    }
    let problem = |path: String, line, text: String| Problem {
        path,
        line,
        rule: KEPT.to_owned(),
        problem: text,
    };
    let mut editions: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut problems = Vec::new();
    for path in tree.files() {
        let within = path
            .strip_prefix(EDITIONS)
            .and_then(|rest| rest.split_once('/'));
        let Some((date, name)) = within else {
            continue;
        };
        if tree.irregular(&path) {
            problems.push(problem(path, 1, "it is not a regular file".to_owned()));
        } else if tree.bytes(&path).is_some() {
            editions
                .entry(date.to_owned())
                .or_default()
                .push(name.to_owned());
        }
    }
    let list = tree.text(LIST).map_or_else(Vec::new, |text| listed(&text));
    for entry in &list {
        let date = &entry.date;
        let Some(names) = editions.get(date) else {
            problems.push(problem(
                LIST.to_owned(),
                entry.line,
                format!("the edition {date} it lists is not there"),
            ));
            continue;
        };
        let held: Vec<(&str, Vec<u8>)> = names
            .iter()
            .filter_map(|name| {
                let bytes = tree.bytes(&format!("{EDITIONS}{date}/{name}"))?;
                Some((name.as_str(), bytes))
            })
            .collect();
        let files: Vec<(&str, &[u8])> = held
            .iter()
            .map(|(name, bytes)| (*name, bytes.as_slice()))
            .collect();
        if digest(&files) != entry.digest {
            problems.push(problem(
                LIST.to_owned(),
                entry.line,
                format!("{EDITIONS}{date}/ differs from the digest the list holds"),
            ));
        }
    }
    for (date, names) in &editions {
        if list.iter().any(|entry| entry.date == *date) {
            continue;
        }
        let name = names
            .iter()
            .find(|name| *name == INDEX)
            .or_else(|| names.first());
        if let Some(name) = name {
            problems.push(problem(
                format!("{EDITIONS}{date}/{name}"),
                1,
                format!("the edition {date} is not in {LIST}"),
            ));
        }
    }
    problems
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Private {
    Email,
    Digits,
    HomePath,
    Task,
}

impl Private {
    fn what(self) -> &'static str {
        match self {
            Self::Email => "an e-mail address",
            Self::Digits => "a run of 17 or more digits",
            Self::HomePath => "a path under a home directory",
            Self::Task => "a task number",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Hit {
    pub line: usize,
    pub thing: Private,
}

fn is_hash(word: &str) -> bool {
    matches!(word.len(), 40 | 64) && word.bytes().all(|byte| byte.is_ascii_hexdigit())
}

#[must_use]
pub fn private(text: &str) -> BTreeSet<Hit> {
    let mut hits = BTreeSet::new();
    let mut hit = |at: usize, thing| {
        hits.insert(Hit {
            line: line_of(text, at),
            thing,
        });
    };
    for at in found(&EMAIL, text) {
        hit(at.start(), Private::Email);
    }
    for word in found(&WORD, text).filter(|word| !is_hash(word.as_str())) {
        if found(&DIGITS, word.as_str()).next().is_some() {
            hit(word.start(), Private::Digits);
        }
    }
    for at in found(&HOME_PATH, text) {
        hit(at.end(), Private::HomePath);
    }
    for at in found(&TASK, text).filter(|at| at.as_str() != "T0") {
        hit(at.start(), Private::Task);
    }
    let outside_urls = without_http_urls(text);
    hits.extend(found(&HOME_BELOW, &outside_urls).map(|at| Hit {
        line: line_of(&outside_urls, at.end()),
        thing: Private::HomePath,
    }));
    hits
}

fn without_http_urls(text: &str) -> Cow<'_, str> {
    HTTP_URL
        .as_ref()
        .map_or(Cow::Borrowed(text), |regex| regex.replace_all(text, "URL"))
}

fn read_private(text: &str, page: bool) -> BTreeSet<Hit> {
    if !page {
        return private(text);
    }
    let shown = |text: &str| -> BTreeSet<Hit> {
        text.split('\n')
            .enumerate()
            .flat_map(|(index, line)| {
                private(&decoded(line)).into_iter().map(move |hit| Hit {
                    line: index + 1,
                    ..hit
                })
            })
            .collect()
    };
    let mut hits = shown(text);
    hits.retain(|hit| hit.thing != Private::Task);
    let outside_drawings = shown(&without_path_data(text));
    hits.extend(
        outside_drawings
            .into_iter()
            .filter(|hit| hit.thing == Private::Task),
    );
    hits
}

fn without_path_data(text: &str) -> String {
    let Some(regex) = PATH_DATA.as_ref() else {
        return text.to_owned();
    };
    regex
        .replace_all(text, |held: &regex::Captures<'_>| {
            let part = |at| held.get(at).map_or("", |part| part.as_str());
            let lines = "\n".repeat(part(2).matches('\n').count());
            format!("{}{lines}{}", part(1), part(3))
        })
        .into_owned()
}

#[must_use]
pub fn decoded(raw: &str) -> String {
    let mut pieces = raw.split('&');
    let mut decoded = pieces.next().unwrap_or_default().to_owned();
    for piece in pieces {
        if let Some((character, rest)) = reference(piece) {
            decoded.push(character);
            decoded.push_str(rest);
        } else {
            decoded.push('&');
            decoded.push_str(piece);
        }
    }
    decoded
}

fn reference(piece: &str) -> Option<(char, &str)> {
    let Some(number) = piece.strip_prefix('#') else {
        let (name, rest) = piece.split_once(';')?;
        return Some((named(name)?, rest));
    };
    let (radix, digits) = match number.strip_prefix(['x', 'X']) {
        Some(hex) => (16, hex),
        None => (10, number),
    };
    let end = digits
        .find(|digit: char| !digit.is_digit(radix))
        .unwrap_or(digits.len());
    let code = u32::from_str_radix(digits.get(..end)?, radix).ok()?;
    let rest = digits.get(end..)?;
    Some((
        char::from_u32(code)?,
        rest.strip_prefix(';').unwrap_or(rest),
    ))
}

fn named(name: &str) -> Option<char> {
    Some(match name {
        "Tab" => '\t',
        "NewLine" => '\n',
        "excl" => '!',
        "quot" | "QUOT" => '"',
        "num" => '#',
        "dollar" => '$',
        "percnt" => '%',
        "amp" | "AMP" => '&',
        "apos" => '\'',
        "lpar" => '(',
        "rpar" => ')',
        "ast" | "midast" => '*',
        "plus" => '+',
        "comma" => ',',
        "period" => '.',
        "sol" => '/',
        "colon" => ':',
        "semi" => ';',
        "lt" | "LT" => '<',
        "equals" => '=',
        "gt" | "GT" => '>',
        "quest" => '?',
        "commat" => '@',
        "lsqb" | "lbrack" => '[',
        "bsol" => '\\',
        "rsqb" | "rbrack" => ']',
        "Hat" => '^',
        "lowbar" | "UnderBar" => '_',
        "grave" => '`',
        "lbrace" | "lcub" => '{',
        "verbar" | "vert" | "VerticalLine" => '|',
        "rbrace" | "rcub" => '}',
        "nbsp" => '\u{a0}',
        _ => return None,
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AtBase {
    pub layout: Option<String>,
    pub lines: BTreeMap<String, usize>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Report {
    pub findings: Vec<Finding>,
    pub pages: usize,
    pub statements: usize,
    pub sources: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Edition {
    pub date: String,
    pub files: Vec<File>,
    pub irregular: Vec<String>,
}

impl Edition {
    #[must_use]
    pub fn path(&self, name: &str) -> String {
        format!("{EDITIONS}{}/{name}", self.date)
    }

    #[must_use]
    pub fn digest(&self) -> String {
        let files: Vec<(&str, &[u8])> = self
            .files
            .iter()
            .map(|file| (file.name.as_str(), file.bytes.as_slice()))
            .collect();
        digest(&files)
    }

    #[must_use]
    pub fn base(&self) -> Option<String> {
        pages::base(self)
    }

    #[must_use]
    pub fn cited(&self) -> BTreeSet<String> {
        pages::cited(self)
    }

    #[must_use]
    pub fn filled_index(&self, layout: &str) -> Option<String> {
        let (table, text) = pages::parts_table(self)?;
        let mut filled = text.to_owned();
        filled.replace_range(table.span.clone(), &self.table(&layout_parts(layout).0));
        Some(filled)
    }

    #[must_use]
    pub fn carried(
        &self,
        date: &str,
        commit: &str,
        sources: &BTreeMap<String, Versions>,
    ) -> Vec<Carried> {
        carry::carried(self, date, commit, sources)
    }

    #[must_use]
    pub fn check(&self, at: Option<&AtBase>) -> Report {
        pages::check(self, at)
    }

    fn table(&self, parts: &[Part]) -> String {
        let sections = pages::citing_sections(self);
        let mut table = String::from(
            "<table id=\"parts\">\n\
             <caption>Every part of the repository, from LAYOUT.md</caption>\n\
             <thead><tr><th>Part</th><th>What it is</th><th>Source</th><th>Explained in</th></tr>\
             </thead>\n<tbody>\n",
        );
        for part in parts {
            let mut links: Vec<String> = Vec::new();
            for (_, at) in sections.iter().filter(|(path, _)| covers(path, &part.path)) {
                let link = format!("<a href=\"{}\">{}</a>", escaped(&at.0), escaped(&at.1));
                if !links.contains(&link) {
                    links.push(link);
                }
            }
            let words: String = part
                .words
                .split('`')
                .enumerate()
                .map(|(index, piece)| match index % 2 {
                    0 => escaped(piece),
                    _ => format!("<code>{}</code>", escaped(piece)),
                })
                .collect();
            let _ = writeln!(
                table,
                "<tr><td><code>{}</code></td><td>{words}</td><td><cite>{LAYOUT}:{}</cite></td>\
                 <td>{}</td></tr>",
                escaped(&part.path),
                part.line,
                links.join(", ")
            );
        }
        table.push_str("</tbody>\n</table>");
        table
    }
}

fn covers(cited: &str, part: &str) -> bool {
    cited == part
        || cited
            .strip_prefix(part.trim_end_matches('/'))
            .is_some_and(|rest| rest.starts_with('/'))
}

fn escaped(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
}
