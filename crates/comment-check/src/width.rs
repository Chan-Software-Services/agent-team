use std::collections::BTreeSet;
use std::fmt;
use std::path::Path;

use tree_sitter::Node;

use crate::config::{CONFIG_FILE, Config};
use crate::error::Error;
use crate::language::{Language, is_python_docstring};
use crate::project::{Project, git, lossy, nul_separated, text};
use crate::source;

const LIMIT: usize = 100;
const BOUND: usize = 94;

const DIRECTIVES: &[&str] = &[
    "shellcheck ",
    "bats ",
    "zizmor: ",
    "type: ignore",
    "pylint: ",
    "fmt: ",
    "vim: ",
    "pragma: ",
    "noqa",
];

const CODE_MARKS: &[&str] = &["$(", "${", "`", " && ", " || ", " | "];

const RULE_CHARACTERS: &str = "-=#*~_";

const OPEN_WORDS: &[&str] = &[
    "a", "an", "the", "and", "or", "nor", "but", "of", "to", "from", "by", "with", "on", "in",
    "into", "onto", "for", "at", "as", "under", "over", "its", "their", "whose", "which", "that",
    "than", "when", "where", "while", "if", "per", "via",
];

#[derive(Debug, PartialEq, Eq)]
pub struct Finding {
    file: String,
    line: usize,
    message: String,
}

impl Finding {
    fn of_file(file: &str, message: impl Into<String>) -> Self {
        Self {
            file: file.to_owned(),
            line: 0,
            message: message.into(),
        }
    }
}

impl fmt::Display for Finding {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.line == 0 {
            write!(formatter, "{}: {}", self.file, self.message)
        } else {
            write!(formatter, "{}:{}: {}", self.file, self.line, self.message)
        }
    }
}

#[derive(Clone, Copy)]
enum Kind {
    Shell,
    Python,
    Jq,
    Awk,
}

struct Line {
    number: usize,
    prefix: String,
    text: String,
    width: usize,
    docstring: bool,
}

pub(crate) fn judge(
    project: &Project,
    wanted: impl Fn(&str) -> bool,
    staged: bool,
    base: Option<&str>,
) -> Result<Vec<Finding>, Error> {
    let config = project.config();
    if !config.has_width() {
        return Err(Error::new(format!(
            "{CONFIG_FILE} has no [width] table; add one naming the paths to hold to the width"
        )));
    }
    let mut findings = match base {
        Some(rev) => narrowed(project, rev)?,
        None => Vec::new(),
    };
    let files = if staged {
        staged_files(project)?
    } else {
        tree_files(project, &wanted)?
    };
    for file in files {
        match file {
            Candidate::Unnamed(name) => findings.push(Finding::of_file(
                &name,
                "its name is not UTF-8, so its comment lines cannot be judged",
            )),
            Candidate::Read(path, bytes) => findings.extend(of_file(&path, &bytes)),
        }
    }
    findings.sort_by(|one, other| (&one.file, one.line).cmp(&(&other.file, other.line)));
    Ok(findings)
}

enum Candidate {
    Unnamed(String),
    Read(String, Vec<u8>),
}

fn tree_files(project: &Project, wanted: &impl Fn(&str) -> bool) -> Result<Vec<Candidate>, Error> {
    let mut files = Vec::new();
    for name in project.listed_files()? {
        let Some(path) = name.to_str() else {
            let lossy = name.to_string_lossy().into_owned();
            if project.config().width_covers(&lossy) {
                files.push(Candidate::Unnamed(lossy));
            }
            continue;
        };
        if !project.config().width_covers(path) || !wanted(path) {
            continue;
        }
        let file = project.root().join(&name);
        match file.symlink_metadata() {
            Ok(found) if found.is_file() => {}
            Ok(_) => continue,
            Err(why) if matches!(why.kind(), std::io::ErrorKind::NotFound) => continue,
            Err(why) if matches!(why.kind(), std::io::ErrorKind::NotADirectory) => continue,
            Err(why) => return Err(Error::new(format!("cannot read {path}: {why}"))),
        }
        let bytes =
            std::fs::read(&file).map_err(|why| Error::new(format!("cannot read {path}: {why}")))?;
        files.push(Candidate::Read(path.to_owned(), bytes));
    }
    Ok(files)
}

fn staged_files(project: &Project) -> Result<Vec<Candidate>, Error> {
    let raw = git(
        project.root(),
        &[
            "diff",
            "--cached",
            "--raw",
            "-z",
            "--no-renames",
            "--diff-filter=d",
        ],
    )?;
    let fields: Vec<&[u8]> = nul_separated(&raw).collect();
    let (entries, _) = fields.as_chunks::<2>();
    let mut files = Vec::new();
    for [meta, name] in entries {
        let meta = lossy(meta);
        let regular = meta
            .split_whitespace()
            .nth(1)
            .is_some_and(|mode| !matches!(mode, "120000" | "160000"));
        let path = lossy(name);
        if !regular || !project.config().width_covers(&path) {
            continue;
        }
        let bytes = git(project.root(), &["cat-file", "blob", &format!(":{path}")])?;
        files.push(Candidate::Read(path, bytes));
    }
    Ok(files)
}

fn narrowed(project: &Project, rev: &str) -> Result<Vec<Finding>, Error> {
    let commit = project.resolve(rev)?;
    let tree = git(
        project.root(),
        &["ls-tree", "-r", "-z", "--name-only", "--full-tree", &commit],
    )?;
    let paths: BTreeSet<String> = nul_separated(&tree).map(lossy).collect();
    if !paths.contains(CONFIG_FILE) {
        return Ok(Vec::new());
    }
    let shown = text(git(
        project.root(),
        &["show", &format!("{commit}:{CONFIG_FILE}")],
    )?)?;
    let committed = Config::parse(&shown).map_err(|why| Error::new(format!("at {rev}, {why}")))?;
    let mut refused = Vec::new();
    for name in project.listed_files()? {
        let path = name.to_string_lossy().into_owned();
        if paths.contains(&path)
            && committed.width_covers(&path)
            && !project.config().width_covers(&path)
            && project.root().join(&name).symlink_metadata().is_ok()
        {
            refused.push(Finding::of_file(
                &path,
                format!(
                    "the [width] table at {rev} covers it and this one does not; a file the base held stays held"
                ),
            ));
        }
    }
    Ok(refused)
}

fn of_file(path: &str, bytes: &[u8]) -> Vec<Finding> {
    let first_line = bytes
        .split(|byte| *byte == b'\n')
        .next()
        .unwrap_or_default();
    let Some(kind) = kind_of(path, &String::from_utf8_lossy(first_line)) else {
        return Vec::new();
    };
    let Ok(text) = std::str::from_utf8(bytes) else {
        return vec![Finding::of_file(
            path,
            "not UTF-8, so its comment lines cannot be judged",
        )];
    };
    let lines = match kind {
        Kind::Shell => text_lines(text, true),
        Kind::Jq | Kind::Awk => text_lines(text, false),
        Kind::Python => match python_lines(text) {
            Ok(lines) => lines,
            Err(why) => {
                return vec![Finding::of_file(path, format!("cannot be judged: {why}"))];
            }
        },
    };
    runs(lines)
        .iter()
        .flat_map(|run| findings_of(path, run))
        .collect()
}

fn kind_of(path: &str, first_line: &str) -> Option<Kind> {
    let by_name = match Path::new(path).extension().and_then(|found| found.to_str()) {
        Some("sh" | "bash" | "bats") => Some(Kind::Shell),
        Some("py") => Some(Kind::Python),
        Some("jq") => Some(Kind::Jq),
        Some("awk") => Some(Kind::Awk),
        Some(_) | None => None,
    };
    by_name.or_else(|| {
        first_line
            .strip_prefix("#!")?
            .split(|character: char| !(character.is_ascii_alphanumeric() || character == '_'))
            .find_map(|word| match word {
                "python" | "python3" => Some(Kind::Python),
                "sh" | "bash" => Some(Kind::Shell),
                _ => None,
            })
    })
}

fn is_blank(character: char) -> bool {
    character == ' ' || character == '\t'
}

fn parse_comment_line(line: &str) -> Option<(String, String)> {
    let indent: String = line.chars().take_while(|found| is_blank(*found)).collect();
    let after = line.strip_prefix(indent.as_str())?.strip_prefix('#')?;
    if after.is_empty() {
        return Some((format!("{indent}#"), String::new()));
    }
    let mut rest = after.chars();
    let blank = rest.next().filter(|found| is_blank(*found))?;
    Some((format!("{indent}#{blank}"), rest.as_str().to_owned()))
}

fn text_lines(text: &str, shell: bool) -> Vec<Line> {
    let lines: Vec<&str> = text.lines().collect();
    let skipped = if shell {
        heredoc_bodies(&lines)
    } else {
        vec![false; lines.len()]
    };
    lines
        .iter()
        .zip(skipped)
        .enumerate()
        .filter_map(|(index, (line, skipped))| {
            if skipped {
                return None;
            }
            let (prefix, text) = parse_comment_line(line)?;
            Some(Line {
                number: index + 1,
                prefix,
                text,
                width: line.chars().count(),
                docstring: false,
            })
        })
        .collect()
}

fn heredoc_bodies(lines: &[&str]) -> Vec<bool> {
    let mut skipped = vec![false; lines.len()];
    let mut index = 0;
    while let Some(line) = lines.get(index) {
        index += 1;
        if parse_comment_line(line).is_some() {
            continue;
        }
        for (word, dash) in heredoc_openers(line) {
            let closes = |found: &&str| {
                if dash {
                    found.trim_start_matches('\t') == word
                } else {
                    **found == word
                }
            };
            let Some(offset) = lines.iter().skip(index).position(closes) else {
                continue;
            };
            for body in skipped.iter_mut().skip(index).take(offset + 1) {
                *body = true;
            }
            index += offset + 1;
        }
    }
    skipped
}

fn heredoc_openers(line: &str) -> Vec<(String, bool)> {
    let characters: Vec<char> = line.chars().collect();
    let mut openers = Vec::new();
    let mut at = 0;
    while let Some(found) = characters.get(at) {
        if *found != '<' {
            at += 1;
            continue;
        }
        let run = characters
            .iter()
            .skip(at)
            .take_while(|next| **next == '<')
            .count();
        let after = at + run;
        at = after;
        if run != 2 {
            continue;
        }
        if let Some(opener) = heredoc_word(characters.iter().skip(after).copied()) {
            openers.push(opener);
        }
    }
    openers
}

fn heredoc_word(mut rest: impl Iterator<Item = char> + Clone) -> Option<(String, bool)> {
    let mut next = rest.next();
    let dash = next == Some('-');
    if dash {
        next = rest.next();
    }
    while next.is_some_and(is_blank) {
        next = rest.next();
    }
    let quote = next.filter(|found| matches!(found, '\'' | '"' | '\\'));
    if quote.is_some() {
        next = rest.next();
    }
    let first = next.filter(|found| found.is_ascii_alphabetic() || *found == '_')?;
    let mut word = String::from(first);
    let mut after = rest.next();
    while let Some(found) = after.filter(|found| found.is_ascii_alphanumeric() || *found == '_') {
        word.push(found);
        after = rest.next();
    }
    match quote {
        Some(mark @ ('\'' | '"')) if after != Some(mark) => None,
        Some(_) | None => Some((word, dash)),
    }
}

fn python_lines(text: &str) -> Result<Vec<Line>, String> {
    let language = Language::for_path("module.py").ok_or("no Python grammar")?;
    let trees = source::trees(language, text)?;
    let physical: Vec<&str> = text.lines().collect();
    let root = trees.file.root_node();
    let mut lines = Vec::new();
    let mut cursor = root.walk();
    loop {
        let node = cursor.node();
        if node.kind() == "comment" {
            let start = node.start_position();
            let line = physical.get(start.row).copied().unwrap_or_default();
            let starts_its_line = line
                .get(..start.column)
                .is_some_and(|before| before.chars().all(is_blank));
            if starts_its_line && let Some((prefix, text)) = parse_comment_line(line) {
                lines.push(Line {
                    number: start.row + 1,
                    prefix,
                    text,
                    width: line.chars().count(),
                    docstring: false,
                });
            }
        }
        if cursor.goto_first_child() {
            continue;
        }
        while !cursor.goto_next_sibling() {
            if !cursor.goto_parent() {
                lines.extend(module_docstring(root, &physical));
                lines.sort_by_key(|line| line.number);
                return Ok(lines);
            }
        }
    }
}

fn module_docstring(root: Node<'_>, physical: &[&str]) -> Vec<Line> {
    let mut cursor = root.walk();
    let Some(statement) = root
        .children(&mut cursor)
        .find(|child| !child.is_extra())
        .filter(|child| is_python_docstring(*child))
    else {
        return Vec::new();
    };
    let start = statement.start_position();
    let end = statement.end_position();
    let last_row = if end.column == 0 && end.row > start.row {
        end.row - 1
    } else {
        end.row
    };
    let mut quotes = String::new();
    let mut lines = Vec::new();
    for row in start.row..=last_row {
        let line = physical.get(row).copied().unwrap_or_default();
        let (prefix, mut text) = if row == start.row {
            let (prefix, opening, rest) = opening_of(line, start.column);
            quotes = opening;
            (prefix, rest)
        } else {
            (String::new(), line.to_owned())
        };
        if row == last_row {
            text = text
                .strip_suffix(quotes.as_str())
                .unwrap_or(&text)
                .to_owned();
        }
        if text.trim().is_empty() {
            text.clear();
        }
        lines.push(Line {
            number: row + 1,
            prefix,
            text,
            width: line.chars().count(),
            docstring: true,
        });
    }
    lines
}

fn opening_of(line: &str, column: usize) -> (String, String, String) {
    let indent = line.get(..column).unwrap_or_default();
    let from_string = line.get(column..).unwrap_or_default();
    let letters: String = from_string
        .chars()
        .take_while(char::is_ascii_alphabetic)
        .collect();
    let after_letters = from_string
        .strip_prefix(letters.as_str())
        .unwrap_or(from_string);
    let quote = after_letters.chars().next().unwrap_or('"');
    let triple = quote.to_string().repeat(3);
    let quotes = if after_letters.starts_with(&triple) {
        triple
    } else {
        quote.to_string()
    };
    let rest = after_letters
        .strip_prefix(quotes.as_str())
        .unwrap_or(after_letters);
    (
        format!("{indent}{letters}{quotes}"),
        quotes,
        rest.to_owned(),
    )
}

fn runs(lines: Vec<Line>) -> Vec<Vec<Line>> {
    let mut found = Vec::new();
    let mut current: Vec<Line> = Vec::new();
    for line in lines {
        let continues = current
            .last()
            .is_some_and(|previous| continues_after(previous, &line));
        if !continues && !current.is_empty() {
            found.push(std::mem::take(&mut current));
        }
        current.push(line);
    }
    if !current.is_empty() {
        found.push(current);
    }
    found
}

fn continues_after(previous: &Line, line: &Line) -> bool {
    line.number == previous.number + 1
        && line.docstring == previous.docstring
        && line.prefix == previous.prefix
        && !breaks_between(previous, line)
}

fn breaks_between(previous: &Line, line: &Line) -> bool {
    if !is_prose(&line.text)
        || previous.text.is_empty()
        || ends_a_sentence(&previous.text)
        || stands_alone(&previous.text)
    {
        return true;
    }
    line.text.chars().next().is_some_and(char::is_uppercase)
        && fits_before(previous.width, &line.text)
        && !ends_in_an_open_word(&previous.text)
}

fn is_prose(text: &str) -> bool {
    !text.is_empty()
        && !text.starts_with(char::is_whitespace)
        && !is_list_item(text)
        && !stands_alone(text)
}

fn is_list_item(text: &str) -> bool {
    let marker = text.chars().take_while(|found| !found.is_whitespace());
    let marker: String = marker.collect();
    let follows_marker = text
        .strip_prefix(marker.as_str())
        .is_some_and(|rest| rest.starts_with(is_blank));
    let numbered = marker.strip_suffix(['.', ')']).is_some_and(|digits| {
        !digits.is_empty() && digits.chars().all(|found| found.is_ascii_digit())
    });
    follows_marker && (matches!(marker.as_str(), "-" | "*" | "+") || numbered)
}

fn stands_alone(text: &str) -> bool {
    DIRECTIVES
        .iter()
        .any(|directive| text.starts_with(directive))
        || CODE_MARKS.iter().any(|mark| text.contains(mark))
        || text.ends_with('\\')
        || has_equals_after_a_word(text)
        || is_rule_edge(text.chars())
        || is_rule_edge(text.chars().rev())
}

fn has_equals_after_a_word(text: &str) -> bool {
    let characters: Vec<char> = text.chars().collect();
    characters
        .windows(2)
        .any(|pair| matches!(pair, [word, '='] if word.is_alphanumeric() || *word == '_'))
}

fn is_rule_edge(characters: impl Iterator<Item = char>) -> bool {
    let edge: Vec<char> = characters.take(3).collect();
    matches!(edge.as_slice(), [one, two, three] if one == two && two == three && RULE_CHARACTERS.contains(*one))
}

fn ends_a_sentence(text: &str) -> bool {
    text.ends_with(['.', ':', ';', '?', '!'])
}

fn ends_in_an_open_word(text: &str) -> bool {
    text.split_whitespace()
        .next_back()
        .is_some_and(|word| OPEN_WORDS.contains(&word.to_lowercase().as_str()))
}

fn fits_before(width: usize, next: &str) -> bool {
    next.split_whitespace()
        .next()
        .is_some_and(|word| width + 1 + word.chars().count() <= BOUND)
}

fn fills(run: &[Line]) -> bool {
    run.iter().all(|line| {
        !line.docstring
            && !stands_alone(&line.text)
            && !line.text.starts_with(char::is_whitespace)
            && !is_list_item(&line.text)
    })
}

fn findings_of(file: &str, run: &[Line]) -> Vec<Finding> {
    let ending = if fills(run) {
        format!("; comment-check width --fix {file} rewraps it")
    } else {
        "; rewrap it by hand, as comment-check width --fix rewraps no indented, directive, code-shaped, heading or docstring line".to_owned()
    };
    run.iter()
        .enumerate()
        .filter_map(|(index, line)| {
            let message = if line.width > LIMIT && line.text.split_whitespace().nth(1).is_some() {
                format!(
                    "{} characters, over the {LIMIT} a comment line may hold",
                    line.width
                )
            } else {
                let word = run
                    .get(index + 1)?
                    .text
                    .split_whitespace()
                    .next()
                    .filter(|word| line.width + 1 + word.chars().count() <= BOUND)?;
                format!("cut short mid-sentence: \"{word}\" from the next line fits on it")
            };
            Some(Finding {
                file: file.to_owned(),
                line: line.number,
                message: format!("{message}{ending}"),
            })
        })
        .collect()
}
