use std::collections::{BTreeMap, BTreeSet};
use std::sync::LazyLock;

use regex::Regex;

use super::{
    AtBase, Edition, Element, File, Finding, INDEX, Kind, LAYOUT, Node, Private, REPOSITORY,
    Report, SCRIPT, STYLE, found, is_page, layout_parts, line_of, pattern, read_private,
};

const SPAN_LINES: usize = 30;
const LIST_FROM_AN_EDITION: &str = "../index.html";
const STYLED: [&str; 11] = [
    "style",
    "fill",
    "stroke",
    "filter",
    "mask",
    "clip-path",
    "marker",
    "marker-start",
    "marker-mid",
    "marker-end",
    "cursor",
];

static STYLE_LOAD: LazyLock<Option<Regex>> = LazyLock::new(|| {
    pattern(
        r#"(?i)@import|url\(\s*["']?\s*(?:https?:|//|data:)|image-set\([^;{}]*["']\s*(?:https?:|//|data:)"#,
    )
});
static SCRIPT_LOAD: LazyLock<Option<Regex>> =
    LazyLock::new(|| pattern(r#"\bfetch\(|XMLHttpRequest|["'`]data:"#));
static SCRIPT_ADDRESS: LazyLock<Option<Regex>> =
    LazyLock::new(|| pattern(r#"(?i)(?:(?:https?|wss?)://|["'`]//[A-Za-z0-9])[^\s"'`]*"#));
static ADDRESS_WITHIN: LazyLock<Option<Regex>> = LazyLock::new(|| pattern(r"(?i)https?:|data:|//"));

pub(super) struct Page<'e> {
    pub(super) file: &'e File,
    pub(super) nodes: &'e [Node],
}

pub(super) fn pages(edition: &Edition) -> Vec<Page<'_>> {
    let mut pages: Vec<Page<'_>> = edition
        .files
        .iter()
        .filter_map(|file| match &file.page {
            Some(Ok(nodes)) => Some(Page { file, nodes }),
            Some(Err(_)) | None => None,
        })
        .collect();
    pages.sort_by_key(|page| (page.file.name != INDEX, page.file.name.as_str()));
    pages
}

fn walk<'a>(
    nodes: &'a [Node],
    above: &mut Vec<&'a Element>,
    visit: &mut impl FnMut(&'a Node, &[&'a Element]),
) {
    for node in nodes {
        visit(node, above);
        if let Node::Element(element) = node {
            above.push(element);
            walk(&element.children, above, visit);
            above.pop();
        }
    }
}

pub(super) fn elements(nodes: &[Node]) -> Vec<(&Element, Vec<&Element>)> {
    let mut all = Vec::new();
    walk(nodes, &mut Vec::new(), &mut |node, above| {
        if let Node::Element(element) = node {
            all.push((element, above.to_vec()));
        }
    });
    all
}

pub(super) fn attribute<'a>(element: &'a Element, name: &str) -> Option<&'a str> {
    element
        .attributes
        .iter()
        .find(|(key, _)| key == name)
        .map(|(_, value)| value.as_str())
}

pub(super) fn words(element: &Element) -> String {
    let mut text = String::new();
    walk(&element.children, &mut Vec::new(), &mut |node, _| {
        if let Node::Text { text: piece, .. } = node {
            text.push_str(piece);
        }
    });
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn is_parts(element: &Element) -> bool {
    element.name == "table" && attribute(element, "id") == Some("parts")
}

pub(super) fn in_parts(page: &Page<'_>, element: &Element, above: &[&Element]) -> bool {
    page.file.name == INDEX && (is_parts(element) || above.iter().any(|up| is_parts(up)))
}

fn is_name(name: &str) -> bool {
    matches!(
        name,
        "h1" | "h2" | "h3" | "h4" | "summary" | "dt" | "th" | "caption"
    )
}

fn holds_statements(element: &Element) -> bool {
    match element.name.as_str() {
        "p" | "li" | "dd" | "figcaption" => true,
        "tr" => element
            .children
            .iter()
            .any(|child| matches!(child, Node::Element(cell) if cell.name == "td")),
        _ => false,
    }
}

fn is_lead(element: &Element) -> bool {
    element.name == "p"
        && attribute(element, "class")
            .is_some_and(|class| class.split_whitespace().any(|one| one == "lead"))
}

fn has_own_text(element: &Element) -> bool {
    element.children.iter().any(|child| match child {
        Node::Text { text, .. } => !text.trim().is_empty(),
        Node::Element(inner) => {
            !holds_statements(inner)
                && !is_name(&inner.name)
                && !matches!(inner.name.as_str(), "figure" | "nav")
                && has_own_text(inner)
        }
    })
}

fn wraps_a_statement(element: &Element) -> bool {
    element.children.iter().any(|child| match child {
        Node::Element(inner) => {
            inner.name != "nav" && (holds_statements(inner) || wraps_a_statement(inner))
        }
        Node::Text { .. } => false,
    })
}

fn has_own_cite(element: &Element) -> bool {
    element.children.iter().any(|child| match child {
        Node::Element(inner) => {
            inner.name == "cite"
                || (!holds_statements(inner) && inner.name != "nav" && has_own_cite(inner))
        }
        Node::Text { .. } => false,
    })
}

pub(super) fn under(above: &[&Element], name: &str) -> bool {
    above.iter().any(|up| up.name == name)
}

fn in_statement(above: &[&Element]) -> bool {
    under(above, "main")
        && !under(above, "nav")
        && above.iter().any(|up| holds_statements(up) && !is_lead(up))
}

pub(super) fn cite_parts(text: &str) -> Option<(&str, usize, usize)> {
    let (path, lines) = text.rsplit_once(':')?;
    let number = |digits: &str| {
        digits
            .bytes()
            .all(|byte| byte.is_ascii_digit())
            .then(|| digits.parse::<usize>().ok())
            .flatten()
    };
    let (first, last) = match lines.split_once('-') {
        Some((first, last)) => (number(first)?, number(last)?),
        None => (number(lines)?, number(lines)?),
    };
    (!path.is_empty() && first >= 1 && first <= last).then_some((path, first, last))
}

fn cited_path(text: &str) -> &str {
    cite_parts(text).map_or(text, |(path, _, _)| path)
}

pub fn is_commit(text: &str) -> bool {
    text.len() == 40 && text.bytes().all(|byte| byte.is_ascii_hexdigit())
}

pub(super) fn guide_base(nodes: &[Node]) -> Option<&str> {
    elements(nodes)
        .into_iter()
        .find(|(element, _)| {
            element.name == "meta" && attribute(element, "name") == Some("guide-base")
        })
        .and_then(|(element, _)| attribute(element, "content"))
}

pub(super) fn base(edition: &Edition) -> Option<String> {
    let bases: BTreeSet<&str> = pages(edition)
        .iter()
        .filter_map(|page| guide_base(page.nodes))
        .collect();
    let mut bases = bases.into_iter();
    let one = bases.next().filter(|base| is_commit(base))?;
    bases.next().is_none().then(|| one.to_owned())
}

pub(super) fn cited(edition: &Edition) -> BTreeSet<String> {
    let mut cited = BTreeSet::new();
    for page in pages(edition) {
        for (element, above) in elements(page.nodes) {
            if element.name == "cite" && !in_parts(&page, element, &above) {
                cited.insert(cited_path(&words(element)).to_owned());
            }
        }
    }
    cited
}

pub(super) fn parts_table(edition: &Edition) -> Option<(&Element, &str)> {
    let index = pages(edition)
        .into_iter()
        .find(|page| page.file.name == INDEX)?;
    let text = std::str::from_utf8(&index.file.bytes).ok()?;
    let (table, _) = elements(index.nodes)
        .into_iter()
        .find(|(element, _)| is_parts(element))?;
    Some((table, text))
}

fn section_target(page: &Page<'_>, above: &[&Element]) -> (String, String) {
    let name = &page.file.name;
    let heading = |nodes: &[Node], wanted: &[&str]| {
        elements(nodes)
            .into_iter()
            .find(|(element, _)| wanted.contains(&element.name.as_str()))
            .map(|(element, _)| words(element))
    };
    let page_title = || heading(page.nodes, &["h1"]).unwrap_or_else(|| name.clone());
    let section = above.iter().rev().find_map(|up| {
        let id = attribute(up, "id").filter(|_| up.name == "section")?;
        Some((up, id))
    });
    match section {
        Some((section, id)) => (
            format!("{name}#{id}"),
            heading(&section.children, &["h1", "h2", "h3", "h4"]).unwrap_or_else(page_title),
        ),
        None => (name.clone(), page_title()),
    }
}

pub(super) fn citing_sections(edition: &Edition) -> Vec<(String, (String, String))> {
    let mut sections = Vec::new();
    for page in pages(edition) {
        for (element, above) in elements(page.nodes) {
            if element.name == "cite" && in_statement(&above) && !in_parts(&page, element, &above) {
                sections.push((
                    cited_path(&words(element)).to_owned(),
                    section_target(&page, &above),
                ));
            }
        }
    }
    sections
}

struct Findings<'e> {
    edition: &'e Edition,
    all: BTreeSet<Finding>,
}

impl Findings<'_> {
    fn add(&mut self, name: &str, line: usize, kind: Kind, what: impl Into<String>) {
        self.add_at(self.edition.path(name), line, kind, what);
    }

    fn add_at(&mut self, path: String, line: usize, kind: Kind, what: impl Into<String>) {
        self.all.insert(Finding {
            path,
            line,
            kind,
            what: what.into(),
        });
    }
}

pub(super) fn check(edition: &Edition, at: Option<&AtBase>) -> Report {
    let mut findings = Findings {
        edition,
        all: BTreeSet::new(),
    };
    let pages = pages(edition);
    let ids: BTreeMap<&str, BTreeSet<&str>> = pages
        .iter()
        .map(|page| {
            let ids = elements(page.nodes)
                .into_iter()
                .filter_map(|(element, _)| attribute(element, "id"))
                .collect();
            (page.file.name.as_str(), ids)
        })
        .collect();
    files(&mut findings);
    let base = base(edition);
    if base.is_some() && at.is_none() {
        findings.add(INDEX, 1, Kind::Form, "guide-base names no commit");
    }
    let new = base.as_deref().unwrap_or("<new>");
    let reference = pages.iter().find_map(|page| guide_base(page.nodes));
    let mut statements = 0;
    let mut sources = 0;
    for page in &pages {
        head(&mut findings, page, reference);
        for (element, above) in elements(page.nodes) {
            loads(&mut findings, page, element);
            links(&mut findings, page, element, &ids);
            if in_parts(page, element, &above) {
                continue;
            }
            if element.name == "cite" {
                sources += 1;
                source(&mut findings, page, element, at, new);
            }
        }
        statements += prose(&mut findings, page);
    }
    private_things(&mut findings);
    let unread = edition
        .files
        .iter()
        .any(|file| matches!(file.page, Some(Err(_))));
    if let Some(at) = at {
        parts(&mut findings, at, unread);
    }
    Report {
        findings: findings.all.into_iter().collect(),
        pages: pages.len(),
        statements,
        sources,
    }
}

fn files(findings: &mut Findings<'_>) {
    let edition = findings.edition;
    if !edition.files.iter().any(|file| file.name == INDEX) {
        findings.add(INDEX, 1, Kind::Form, "the edition has no index.html");
    }
    for name in &edition.irregular {
        findings.add(name, 1, Kind::Form, "it is not a regular file");
    }
    for file in &edition.files {
        let name = file.name.as_str();
        if !is_page(name) && name != STYLE && name != SCRIPT {
            findings.add(
                name,
                1,
                Kind::Form,
                "an edition holds only index.html, NN-<slug>.html chapters, guide.css and guide.js",
            );
        } else if let Some(Err(broken)) = &file.page {
            findings.add(name, broken.line, Kind::Form, broken.what.clone());
        } else if std::str::from_utf8(&file.bytes).is_err() {
            findings.add(name, 1, Kind::Form, "the file is not UTF-8");
        }
        let text = String::from_utf8_lossy(&file.bytes);
        if name == STYLE {
            for load in found(&STYLE_LOAD, &text) {
                let line = line_of(&text, load.start());
                findings.add(
                    name,
                    line,
                    Kind::Outside,
                    "the style sheet loads from outside",
                );
            }
        }
        if name == SCRIPT {
            let loads = found(&SCRIPT_LOAD, &text);
            let addresses = found(&SCRIPT_ADDRESS, &text).filter(|address| {
                let address = address.as_str().trim_start_matches(['"', '\'', '`']);
                !is_repository(address) && !address.starts_with("http://www.w3.org/")
            });
            for load in loads.chain(addresses) {
                let line = line_of(&text, load.start());
                findings.add(name, line, Kind::Outside, "the script loads from outside");
            }
        }
    }
}

fn head(findings: &mut Findings<'_>, page: &Page<'_>, reference: Option<&str>) {
    let name = page.file.name.as_str();
    if !elements(page.nodes)
        .iter()
        .any(|(element, _)| element.name == "main")
    {
        findings.add(name, 1, Kind::Form, "the page has no <main>");
    }
    match guide_base(page.nodes) {
        None => findings.add(name, 1, Kind::Form, "the page has no guide-base"),
        Some(base) if !is_commit(base) => {
            findings.add(name, 1, Kind::Form, "guide-base is not a full commit sha");
        }
        Some(base) if reference != Some(base) => findings.add(
            name,
            1,
            Kind::Form,
            "guide-base differs from another page's",
        ),
        Some(_) => {}
    }
}

fn as_a_browser_reads(address: &str) -> String {
    address
        .trim_matches(|character| character <= ' ')
        .chars()
        .filter(|character| !matches!(character, '\t' | '\n' | '\r'))
        .map(|character| if character == '\\' { '/' } else { character })
        .collect()
}

fn is_remote(address: &str) -> bool {
    let address = as_a_browser_reads(address).to_ascii_lowercase();
    ["http:", "https:", "//", "data:"]
        .iter()
        .any(|start| address.starts_with(start))
}

fn climbs(rest: &str) -> bool {
    let path = rest.split(['?', '#']).next().unwrap_or_default();
    path.split('/')
        .any(|step| step.to_ascii_lowercase().replace("%2e", ".") == "..")
}

fn is_repository(address: &str) -> bool {
    as_a_browser_reads(address)
        .strip_prefix(REPOSITORY)
        .is_some_and(|rest| (rest.is_empty() || rest.starts_with(['/', '#', '?'])) && !climbs(rest))
}

fn loads(findings: &mut Findings<'_>, page: &Page<'_>, element: &Element) {
    let name = page.file.name.as_str();
    let line = element.line;
    let tag = element.name.as_str();
    let stylesheet = tag == "link"
        && attribute(element, "rel").is_some_and(|rel| {
            rel.split_ascii_whitespace()
                .any(|kind| kind.eq_ignore_ascii_case("stylesheet"))
        });
    if tag == "style" || (stylesheet && attribute(element, "href") != Some(STYLE)) {
        findings.add(name, line, Kind::Form, "a style sheet but guide.css");
    }
    if tag == "script" && attribute(element, "src") != Some(SCRIPT) {
        findings.add(name, line, Kind::Form, "a script but guide.js");
    }
    if tag == "meta"
        && attribute(element, "http-equiv").is_some_and(|it| it.eq_ignore_ascii_case("refresh"))
    {
        findings.add(name, line, Kind::Outside, "the page sends its reader on");
    }
    for (key, value) in &element.attributes {
        if key.starts_with("on") {
            findings.add(name, line, Kind::Form, format!("an inline `{key}` handler"));
        }
        let loaded: Vec<&str> = match key.as_str() {
            "src" | "poster" | "background" | "action" | "formaction" => vec![value],
            "srcset" => value.split(',').collect(),
            "ping" => value.split_ascii_whitespace().collect(),
            "data" if tag == "object" => vec![value],
            "href" if matches!(tag, "link" | "base" | "image" | "use" | "feimage") => vec![value],
            "xlink:href" if matches!(tag, "image" | "use" | "feimage") => vec![value],
            _ => Vec::new(),
        };
        let framed = key == "srcdoc" && found(&ADDRESS_WITHIN, value).next().is_some();
        if framed || loaded.iter().any(|address| is_remote(address)) {
            findings.add(
                name,
                line,
                Kind::Outside,
                format!("`{key}` of <{tag}> loads from outside"),
            );
        }
        if STYLED.contains(&key.as_str()) && found(&STYLE_LOAD, value).next().is_some() {
            findings.add(name, line, Kind::Outside, "a style loads from outside");
        }
    }
}

fn links(
    findings: &mut Findings<'_>,
    page: &Page<'_>,
    element: &Element,
    ids: &BTreeMap<&str, BTreeSet<&str>>,
) {
    let name = page.file.name.as_str();
    let line = element.line;
    if let Some(id) = attribute(element, "id") {
        let first = elements(page.nodes)
            .into_iter()
            .find(|(one, _)| attribute(one, "id") == Some(id));
        if first.is_some_and(|(one, _)| one.span != element.span) {
            findings.add(
                name,
                line,
                Kind::Link,
                format!("the id `{id}` is used twice"),
            );
        }
    } else if element.name == "section" {
        findings.add(name, line, Kind::Link, "a <section> with no id");
    }
    if !matches!(element.name.as_str(), "a" | "area") {
        return;
    }
    let Some(written) = attribute(element, "href").or_else(|| attribute(element, "xlink:href"))
    else {
        return;
    };
    let href = as_a_browser_reads(written);
    if href.to_ascii_lowercase().starts_with("data:") {
        findings.add(name, line, Kind::Outside, "a data: address");
        return;
    }
    let (path, fragment) = href.split_once('#').unwrap_or((&href, ""));
    let path = path.strip_prefix("./").unwrap_or(path);
    let scheme = path
        .split('/')
        .next()
        .is_some_and(|head| head.contains(':'));
    if scheme || path.starts_with("//") {
        if !is_repository(&href) {
            findings.add(
                name,
                line,
                Kind::Link,
                format!("`{written}` is an address other than this repository's on GitHub"),
            );
        }
        return;
    }
    let target = if path.is_empty() { name } else { path };
    if target == LIST_FROM_AN_EDITION {
        return;
    }
    if !findings
        .edition
        .files
        .iter()
        .any(|file| file.name == target)
    {
        findings.add(
            name,
            line,
            Kind::Link,
            format!("`{written}` names no page of the edition"),
        );
    } else if !fragment.is_empty()
        && ids
            .get(target)
            .is_some_and(|there| !there.contains(fragment))
    {
        findings.add(
            name,
            line,
            Kind::Link,
            format!("`{written}` names no id there"),
        );
    }
}

fn source(
    findings: &mut Findings<'_>,
    page: &Page<'_>,
    cite: &Element,
    at: Option<&AtBase>,
    new: &str,
) {
    let name = page.file.name.as_str();
    let line = cite.line;
    let text = words(cite);
    if let Some(old) = attribute(cite, "data-changed") {
        let path = cited_path(&text);
        findings.add(
            name,
            line,
            Kind::Changed,
            format!("`{text}` changed: git diff {old} {new} -- {path}"),
        );
        return;
    }
    let Some((path, first, last)) = cite_parts(&text) else {
        let what = format!("`{text}` is not path:line or path:first-last");
        findings.add(name, line, Kind::Source, what);
        return;
    };
    if last - first >= SPAN_LINES {
        let what = format!("`{text}` spans more than {SPAN_LINES} lines");
        findings.add(name, line, Kind::Source, what);
        return;
    }
    let Some(at) = at else {
        return;
    };
    match at.lines.get(path) {
        None => {
            let what = format!("`{path}` is not a file at the commit");
            findings.add(name, line, Kind::Source, what);
        }
        Some(&count) if last > count => {
            let what = format!("`{text}`: the file has {count} lines at the commit");
            findings.add(name, line, Kind::Source, what);
        }
        Some(_) => {}
    }
}

fn prose(findings: &mut Findings<'_>, page: &Page<'_>) -> usize {
    let name = page.file.name.as_str();
    let date = findings.edition.date.as_str();
    let base = guide_base(page.nodes);
    let has_main = elements(page.nodes)
        .iter()
        .any(|(element, _)| element.name == "main");
    let mut statements = 0;
    let mut leads = BTreeSet::new();
    walk(page.nodes, &mut Vec::new(), &mut |node, above| {
        if above.iter().any(|up| is_parts(up)) && name == INDEX {
            return;
        }
        match node {
            Node::Text { text, line } => {
                if text.trim().is_empty() {
                    return;
                }
                let placed = if under(above, "main") {
                    above.iter().any(|up| {
                        holds_statements(up)
                            || is_name(&up.name)
                            || matches!(up.name.as_str(), "figure" | "nav")
                    })
                } else {
                    !has_main
                        || above.iter().any(|up| match up.name.as_str() {
                            "title" | "h1" => true,
                            "a" => under(above, "nav"),
                            "time" => words(up) == date,
                            "code" => Some(words(up).as_str()) == base,
                            _ => false,
                        })
                };
                if !placed {
                    let what = if under(above, "main") {
                        "text in no statement, name, figure, lead or nav"
                    } else {
                        "text outside <main> that is not the title, the date, the commit or the menu"
                    };
                    findings.add(name, *line, Kind::Unsourced, what);
                }
            }
            Node::Element(element) => {
                if !under(above, "main") || under(above, "nav") {
                    return;
                }
                if element.name == "figure"
                    && !element.children.iter().any(
                        |child| matches!(child, Node::Element(one) if one.name == "figcaption"),
                    )
                {
                    let what = "a figure with no figcaption";
                    findings.add(name, element.line, Kind::Unsourced, what);
                }
                if is_lead(element) {
                    let section = above
                        .iter()
                        .rev()
                        .find(|up| matches!(up.name.as_str(), "section" | "main"))
                        .map(|up| up.span.start);
                    if !leads.insert(section) {
                        let what = "a second lead in one section";
                        findings.add(name, element.line, Kind::Unsourced, what);
                    }
                } else if holds_statements(element)
                    && (has_own_text(element) || !wraps_a_statement(element))
                {
                    statements += 1;
                    if !has_own_cite(element) {
                        let what = format!("a <{}> with no cite", element.name);
                        findings.add(name, element.line, Kind::Unsourced, what);
                    }
                }
            }
        }
    });
    statements
}

fn private_things(findings: &mut Findings<'_>) {
    let edition = findings.edition;
    let table = parts_table(edition)
        .map(|(table, text)| line_of(text, table.span.start)..=line_of(text, table.span.end));
    for file in &edition.files {
        if matches!(file.page, Some(Err(_))) {
            continue;
        }
        let text = String::from_utf8_lossy(&file.bytes);
        for hit in read_private(&text, is_page(&file.name)) {
            let in_table = file.name == INDEX
                && table
                    .as_ref()
                    .is_some_and(|lines| lines.contains(&hit.line));
            let excused = match hit.thing {
                Private::Task => in_table,
                Private::Email | Private::Digits | Private::HomePath => false,
            };
            if !excused {
                findings.add(&file.name, hit.line, Kind::Private, hit.thing.what());
            }
        }
    }
}

fn parts(findings: &mut Findings<'_>, at: &AtBase, unread: bool) {
    let edition = findings.edition;
    let Some(layout) = &at.layout else {
        let what = format!("{LAYOUT} is not a file at the commit");
        findings.add(INDEX, 1, Kind::Parts, what);
        return;
    };
    let (parts, unknown) = layout_parts(layout);
    for line in unknown {
        let what = "a bullet that is not \"`path`: words\", with several paths joined by \", \"";
        findings.add_at(LAYOUT.to_owned(), line, Kind::Parts, what);
    }
    if unread {
        return;
    }
    match parts_table(edition) {
        None => {
            let what = "the page has no <table id=\"parts\">";
            findings.add(INDEX, 1, Kind::Parts, what);
        }
        Some((table, text)) => {
            if text.get(table.span.clone()) != Some(edition.table(&parts).as_str()) {
                let line = table.line;
                let what = format!(
                    "the parts table is not what `team guide check {} --write` would make",
                    edition.date
                );
                findings.add(INDEX, line, Kind::Parts, what);
            }
        }
    }
    let cited: Vec<String> = citing_sections(edition)
        .into_iter()
        .map(|(path, _)| path)
        .collect();
    for part in parts {
        if !cited.iter().any(|path| super::covers(path, &part.path)) {
            findings.add_at(LAYOUT.to_owned(), part.line, Kind::Uncovered, part.path);
        }
    }
}
