use std::fmt;
use std::path::{Component, Path, PathBuf};
use std::str::FromStr;

use crate::error::{Error, Reason};

pub const INDEX: &str = ".codegraph/codegraph.db";

const PLACEHOLDER: &str = "<symbol names or a question>";

const PATTERN_LIMIT: usize = 60;

const NOT_INDEXED_EXTENSIONS: &[&str] = &[
    "sh", "bash", "bats", "zsh", "md", "markdown", "txt", "json", "jsonl", "toml", "yaml", "yml",
    "lock", "csv", "tsv", "log", "ini", "cfg", "conf", "env", "xml", "html", "css", "svg",
];

const NOT_INDEXED_TYPES: &[&str] = &["sh", "md", "markdown", "json", "toml", "yaml", "txt", "csv"];

const QUERIES: &[&str] = &[
    "explore",
    "node",
    "query",
    "context",
    "callers",
    "callees",
    "impact",
    "implementations",
    "affected",
    "files",
];

const RESERVED: &[&str] = &["!", "if", "then", "elif", "else", "do", "while", "until"];

const GREP_LONG: &[&str] = &[
    "--regexp",
    "--file",
    "--max-count",
    "--after-context",
    "--before-context",
    "--context",
    "--directories",
    "--devices",
    "--include",
    "--exclude",
    "--exclude-dir",
    "--exclude-from",
    "--label",
    "--binary-files",
    "--group-separator",
];

const GIT_GREP_LONG: &[&str] = &[
    "--regexp",
    "--file",
    "--max-count",
    "--after-context",
    "--before-context",
    "--context",
    "--max-depth",
    "--threads",
];

const GIT_VALUED: &[&str] = &[
    "-C",
    "-c",
    "--git-dir",
    "--work-tree",
    "--namespace",
    "--config-env",
    "--super-prefix",
];

const RG_LONG: &[&str] = &[
    "--regexp",
    "--file",
    "--glob",
    "--iglob",
    "--type",
    "--type-not",
    "--type-add",
    "--type-clear",
    "--max-count",
    "--after-context",
    "--before-context",
    "--context",
    "--max-depth",
    "--depth",
    "--max-filesize",
    "--replace",
    "--encoding",
    "--engine",
    "--sort",
    "--sortr",
    "--threads",
    "--color",
    "--colors",
    "--context-separator",
    "--field-match-separator",
    "--field-context-separator",
    "--path-separator",
    "--ignore-file",
    "--pre",
    "--pre-glob",
    "--max-columns",
    "--dfa-size-limit",
    "--regex-size-limit",
    "--hostname-bin",
    "--hyperlink-format",
    "--ignore-dir",
    "--noignore-dir",
    "--file-search-regex",
    "--workers",
    "--pager",
];

const FD_LONG: &[&str] = &[
    "--extension",
    "--exclude",
    "--type",
    "--max-depth",
    "--min-depth",
    "--exact-depth",
    "--color",
    "--threads",
    "--size",
    "--changed-within",
    "--changed-before",
    "--change-newer-than",
    "--change-older-than",
    "--newer",
    "--older",
    "--owner",
    "--base-directory",
    "--path-separator",
    "--search-path",
    "--max-results",
    "--ignore-file",
    "--batch-size",
    "--format",
    "--and",
];

const FD_EXEC: &[&str] = &["-x", "--exec", "-X", "--exec-batch"];

const FIND_TESTS: &[&str] = &["-name", "-iname", "-path", "-ipath", "-regex"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SimpleCommand {
    pub words: Vec<String>,
    pub head: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Filter {
    Glob(String),
    Type(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Search {
    pub program: String,
    pub pattern: Option<String>,
    pub paths: Vec<String>,
    pub filters: Vec<Filter>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Channel {
    Mcp,
    Cli,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum LaunchRole {
    Planner,
    Builder,
    Reviewer,
    Ops,
    Topic,
}

impl LaunchRole {
    pub const ALL: &[LaunchRole] = &[
        LaunchRole::Planner,
        LaunchRole::Builder,
        LaunchRole::Reviewer,
        LaunchRole::Ops,
        LaunchRole::Topic,
    ];

    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            LaunchRole::Planner => "planner",
            LaunchRole::Builder => "builder",
            LaunchRole::Reviewer => "reviewer",
            LaunchRole::Ops => "ops",
            LaunchRole::Topic => "topic",
        }
    }

    fn reads_code(self) -> bool {
        matches!(
            self,
            LaunchRole::Planner | LaunchRole::Builder | LaunchRole::Reviewer
        )
    }
}

impl fmt::Display for LaunchRole {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(self.word())
    }
}

impl FromStr for LaunchRole {
    type Err = Error;

    fn from_str(text: &str) -> Result<Self, Error> {
        LaunchRole::ALL
            .iter()
            .copied()
            .find(|role| role.word() == text)
            .ok_or_else(|| Error::refused(Reason::UnknownLaunchRole(text.to_owned())))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LaunchFacts {
    pub launcher: PathBuf,
    pub task: String,
    pub session: String,
    pub worktree: PathBuf,
    pub indexed: bool,
    pub codegraph: Option<PathBuf>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BuiltinServer {
    Team {
        launcher: PathBuf,
        task: String,
        session: String,
    },
    CodeGraph {
        program: PathBuf,
        worktree: PathBuf,
    },
}

#[must_use]
pub fn builtin_servers(role: LaunchRole, facts: &LaunchFacts) -> Vec<BuiltinServer> {
    let mut servers = Vec::new();
    if role != LaunchRole::Topic {
        servers.push(BuiltinServer::Team {
            launcher: facts.launcher.clone(),
            task: facts.task.clone(),
            session: facts.session.clone(),
        });
    }
    if let (true, true, Some(program)) = (role.reads_code(), facts.indexed, &facts.codegraph) {
        servers.push(BuiltinServer::CodeGraph {
            program: program.clone(),
            worktree: facts.worktree.clone(),
        });
    }
    servers
}

pub fn simple_commands(command: &str) -> Vec<SimpleCommand> {
    let mut reader = Reader {
        chars: command.chars().collect(),
        at: 0,
        commands: Vec::new(),
        words: Vec::new(),
        word: String::new(),
        started: false,
        quoted: false,
        head: true,
        redirect: false,
        heredoc: None,
        heredocs: Vec::new(),
    };
    reader.read();
    reader.commands
}

pub fn tree_searches(command: &str) -> Vec<Search> {
    simple_commands(command)
        .iter()
        .filter(|simple| simple.head)
        .filter_map(|simple| search_of(&simple.words))
        .collect()
}

pub fn reminder_due(command: &str, cwd: &Path, root: &Path, home: &Path) -> Option<Search> {
    let root = normalise(root);
    let mut dir = Some(normalise(cwd));
    for simple in simple_commands(command) {
        if simple.words.first().is_some_and(|word| word == "cd") {
            dir = changed_dir(
                simple.words.get(1..).unwrap_or_default(),
                dir.as_deref(),
                home,
            );
            continue;
        }
        if !simple.head {
            continue;
        }
        let Some(search) = search_of(&simple.words) else {
            continue;
        };
        if search
            .paths
            .iter()
            .any(|path| inside(path, dir.as_deref(), &root, home))
            && !filtered_away(&search.filters)
        {
            return Some(search);
        }
    }
    None
}

pub fn reminder(search: &Search) -> String {
    let cleaned: String = search
        .pattern
        .as_deref()
        .unwrap_or_default()
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '"' | '\\' | '`'))
        .collect();
    let cut: String = cleaned.trim().chars().take(PATTERN_LIMIT).collect();
    let pattern = if cut.is_empty() {
        PLACEHOLDER
    } else {
        cut.as_str()
    };
    format!(
        "CodeGraph: this worktree is indexed, so the codegraph_explore tool, or codegraph explore \"{pattern}\", finds where code is and what calls it in one call; grep stays right for literal text, config and files CodeGraph does not index (bash, Markdown)."
    )
}

pub fn query_call(tool_name: &str, command: &str) -> Option<Channel> {
    if tool_name.starts_with("mcp__codegraph__") {
        return Some(Channel::Mcp);
    }
    if tool_name != "Bash" {
        return None;
    }
    simple_commands(command)
        .iter()
        .any(|simple| {
            simple.words.first().map(|word| program(word)) == Some("codegraph")
                && simple
                    .words
                    .iter()
                    .skip(1)
                    .find(|word| !word.starts_with('-'))
                    .is_some_and(|verb| QUERIES.contains(&verb.as_str()))
        })
        .then_some(Channel::Cli)
}

struct Reader {
    chars: Vec<char>,
    at: usize,
    commands: Vec<SimpleCommand>,
    words: Vec<String>,
    word: String,
    started: bool,
    quoted: bool,
    head: bool,
    redirect: bool,
    heredoc: Option<bool>,
    heredocs: Vec<(String, bool)>,
}

impl Reader {
    fn peek(&self, offset: usize) -> Option<char> {
        self.chars.get(self.at + offset).copied()
    }

    fn push(&mut self, c: char) {
        self.word.push(c);
        self.started = true;
    }

    fn push_raw(&mut self, start: usize, end: usize) {
        let raw: String = self
            .chars
            .get(start..end)
            .unwrap_or_default()
            .iter()
            .collect();
        self.word.push_str(&raw);
        self.started = true;
        self.at = end;
    }

    fn read(&mut self) {
        while let Some(c) = self.peek(0) {
            match c {
                ' ' | '\t' => {
                    self.at += 1;
                    self.finish_word();
                }
                '\n' => {
                    self.at += 1;
                    self.end_command(true);
                    self.skip_heredocs();
                }
                '#' if !self.started => {
                    while self.peek(0).is_some_and(|c| c != '\n') {
                        self.at += 1;
                    }
                }
                '\\' => match self.peek(1) {
                    Some('\n') => self.at += 2,
                    Some(next) => {
                        self.push(next);
                        self.quoted = true;
                        self.at += 2;
                    }
                    None => self.at += 1,
                },
                '\'' => {
                    self.at += 1;
                    self.quoted = true;
                    self.started = true;
                    while let Some(c) = self.peek(0) {
                        self.at += 1;
                        if c == '\'' {
                            break;
                        }
                        self.word.push(c);
                    }
                }
                '"' => {
                    self.at += 1;
                    self.quoted = true;
                    self.started = true;
                    self.double_quoted();
                }
                '$' => self.dollar(),
                '`' => {
                    let end = self.backtick_end(self.at);
                    self.push_raw(self.at, end);
                }
                ';' => {
                    self.at += 1;
                    if self.peek(0) == Some(';') {
                        self.at += 1;
                    }
                    if self.peek(0) == Some('&') {
                        self.at += 1;
                    }
                    self.end_command(true);
                }
                '&' => match self.peek(1) {
                    Some('&') => {
                        self.at += 2;
                        self.end_command(true);
                    }
                    Some('>') => {
                        self.finish_word();
                        self.at += 2;
                        if self.peek(0) == Some('>') {
                            self.at += 1;
                        }
                        self.redirect = true;
                    }
                    _ => {
                        self.at += 1;
                        self.end_command(true);
                    }
                },
                '|' => match self.peek(1) {
                    Some('|') => {
                        self.at += 2;
                        self.end_command(true);
                    }
                    Some('&') => {
                        self.at += 2;
                        self.end_command(false);
                    }
                    _ => {
                        self.at += 1;
                        self.end_command(false);
                    }
                },
                '(' | ')' => {
                    self.finish_word();
                    self.at += 1;
                }
                '<' | '>' => self.redirection(c),
                _ => {
                    self.push(c);
                    self.at += 1;
                }
            }
        }
        self.end_command(true);
    }

    fn double_quoted(&mut self) {
        while let Some(c) = self.peek(0) {
            match c {
                '"' => {
                    self.at += 1;
                    return;
                }
                '\\' => {
                    match self.peek(1) {
                        Some(next @ ('$' | '`' | '"' | '\\')) => self.word.push(next),
                        Some('\n') => {}
                        Some(next) => {
                            self.word.push('\\');
                            self.word.push(next);
                        }
                        None => self.word.push('\\'),
                    }
                    self.at += 2;
                }
                '$' if matches!(self.peek(1), Some('(' | '{')) => {
                    let end = self.substitution_end(self.at);
                    self.push_raw(self.at, end);
                }
                '`' => {
                    let end = self.backtick_end(self.at);
                    self.push_raw(self.at, end);
                }
                _ => {
                    self.word.push(c);
                    self.at += 1;
                }
            }
        }
    }

    fn dollar(&mut self) {
        match self.peek(1) {
            Some('\'') => {
                self.at += 2;
                self.quoted = true;
                self.started = true;
                self.ansi_c();
            }
            Some('"') => self.at += 1,
            Some('(' | '{') => {
                let end = self.substitution_end(self.at);
                self.push_raw(self.at, end);
            }
            _ => {
                self.push('$');
                self.at += 1;
            }
        }
    }

    fn ansi_c(&mut self) {
        while let Some(c) = self.peek(0) {
            self.at += 1;
            match c {
                '\'' => return,
                '\\' => {
                    let Some(next) = self.peek(0) else {
                        self.word.push('\\');
                        return;
                    };
                    self.at += 1;
                    match next {
                        'n' => self.word.push('\n'),
                        't' => self.word.push('\t'),
                        'r' => self.word.push('\r'),
                        'a' => self.word.push('\u{7}'),
                        'b' => self.word.push('\u{8}'),
                        'e' | 'E' => self.word.push('\u{1b}'),
                        'f' => self.word.push('\u{c}'),
                        'v' => self.word.push('\u{b}'),
                        '\\' | '\'' | '"' | '?' => self.word.push(next),
                        'x' => self.code(16, 2),
                        'u' => self.code(16, 4),
                        'U' => self.code(16, 8),
                        '0'..='7' => {
                            self.at -= 1;
                            self.code(8, 3);
                        }
                        _ => {
                            self.word.push('\\');
                            self.word.push(next);
                        }
                    }
                }
                _ => self.word.push(c),
            }
        }
    }

    fn code(&mut self, radix: u32, most: usize) {
        let mut value = 0_u32;
        let mut digits = 0;
        while digits < most {
            let Some(digit) = self.peek(0).and_then(|c| c.to_digit(radix)) else {
                break;
            };
            value = value * radix + digit;
            digits += 1;
            self.at += 1;
        }
        if let Some(c) = char::from_u32(value).filter(|_| digits > 0) {
            self.word.push(c);
        }
    }

    fn substitution_end(&self, start: usize) -> usize {
        let (open, close) = match self.chars.get(start + 1) {
            Some('{') => ('{', '}'),
            _ => ('(', ')'),
        };
        self.balanced_end(start + 1, open, close)
    }

    fn balanced_end(&self, open_at: usize, open: char, close: char) -> usize {
        let mut depth = 0_usize;
        let mut at = open_at;
        while let Some(&c) = self.chars.get(at) {
            at += 1;
            match c {
                '\\' => at += 1,
                '\'' => {
                    while self.chars.get(at).is_some_and(|&c| c != '\'') {
                        at += 1;
                    }
                    at += 1;
                }
                '"' => {
                    while let Some(&c) = self.chars.get(at) {
                        at += if c == '\\' { 2 } else { 1 };
                        if c == '"' {
                            break;
                        }
                    }
                }
                _ if c == open => depth += 1,
                _ if c == close => {
                    depth = depth.saturating_sub(1);
                    if depth == 0 {
                        break;
                    }
                }
                _ => {}
            }
        }
        at.min(self.chars.len())
    }

    fn backtick_end(&self, start: usize) -> usize {
        let mut at = start + 1;
        while let Some(&c) = self.chars.get(at) {
            at += 1;
            match c {
                '\\' => at += 1,
                '`' => break,
                _ => {}
            }
        }
        at.min(self.chars.len())
    }

    fn redirection(&mut self, c: char) {
        if self.started && !self.quoted && self.word.chars().all(|c| c.is_ascii_digit()) {
            self.word.clear();
            self.started = false;
        } else {
            self.finish_word();
        }
        if self.peek(1) == Some('(') {
            let end = self.balanced_end(self.at + 1, '(', ')');
            self.push_raw(self.at, end);
            return;
        }
        if c == '<' && self.peek(1) == Some('<') {
            if self.peek(2) == Some('<') {
                self.at += 3;
                self.redirect = true;
            } else {
                self.at += 2;
                let strip = self.peek(0) == Some('-');
                if strip {
                    self.at += 1;
                }
                self.heredoc = Some(strip);
            }
            return;
        }
        self.at += 1;
        let joined: &[char] = if c == '>' {
            &['>', '&', '|']
        } else {
            &['&', '>']
        };
        if self.peek(0).is_some_and(|next| joined.contains(&next)) {
            self.at += 1;
        }
        self.redirect = true;
    }

    fn finish_word(&mut self) {
        if !self.started {
            return;
        }
        let word = std::mem::take(&mut self.word);
        let quoted = self.quoted;
        self.started = false;
        self.quoted = false;
        if let Some(strip) = self.heredoc.take() {
            self.heredocs.push((word, strip));
        } else if self.redirect {
            self.redirect = false;
        } else if quoted || (word != "{" && word != "}") {
            self.words.push(word);
        }
    }

    fn end_command(&mut self, next_head: bool) {
        self.finish_word();
        let words = command_words(std::mem::take(&mut self.words));
        if !words.is_empty() {
            self.commands.push(SimpleCommand {
                words,
                head: self.head,
            });
        }
        self.head = next_head;
        self.redirect = false;
        self.heredoc = None;
    }

    fn skip_heredocs(&mut self) {
        for (delimiter, strip) in std::mem::take(&mut self.heredocs) {
            while self.at < self.chars.len() {
                let start = self.at;
                while self.peek(0).is_some_and(|c| c != '\n') {
                    self.at += 1;
                }
                let line: String = self
                    .chars
                    .get(start..self.at)
                    .unwrap_or_default()
                    .iter()
                    .collect();
                self.at += 1;
                let line = if strip {
                    line.trim_start_matches('\t')
                } else {
                    line.as_str()
                };
                if line == delimiter {
                    break;
                }
            }
        }
    }
}

fn command_words(mut words: Vec<String>) -> Vec<String> {
    let mut at = 0;
    while let Some(word) = words.get(at) {
        let rest = words.get(at + 1..).unwrap_or_default();
        let skip = if is_assignment(word) || RESERVED.contains(&word.as_str()) {
            1
        } else {
            match word.as_str() {
                "builtin" | "nohup" => 1,
                "command" if describes(rest) => return Vec::new(),
                "command" | "time" => 1 + options(rest, &[]),
                "exec" => 1 + options(rest, &["-a"]),
                "nice" => 1 + options(rest, &["-n", "--adjustment"]),
                "env" => 1 + env_prefix(rest),
                "timeout" => {
                    let skip = 1 + options(rest, &["-s", "-k", "--signal", "--kill-after"]);
                    skip + usize::from(words.get(at + skip).is_some())
                }
                _ => break,
            }
        };
        at += skip;
    }
    words.split_off(at.min(words.len()))
}

fn describes(words: &[String]) -> bool {
    words
        .get(..options(words, &[]))
        .unwrap_or_default()
        .iter()
        .any(|word| word != "--" && word.contains(['v', 'V']))
}

fn options(words: &[String], valued: &[&str]) -> usize {
    let mut at = 0;
    while let Some(word) = words.get(at) {
        if word == "--" {
            return at + 1;
        }
        if !word.starts_with('-') || word.len() < 2 {
            break;
        }
        at += if valued.contains(&word.as_str()) {
            2
        } else {
            1
        };
    }
    at.min(words.len())
}

fn env_prefix(words: &[String]) -> usize {
    let mut at = 0;
    loop {
        let rest = words.get(at..).unwrap_or_default();
        let skipped = options(
            rest,
            &["-u", "--unset", "-C", "--chdir", "-S", "--split-string"],
        );
        let assigned = rest
            .get(skipped..)
            .unwrap_or_default()
            .iter()
            .take_while(|word| is_assignment(word))
            .count();
        if skipped + assigned == 0 {
            return at;
        }
        at += skipped + assigned;
    }
}

fn is_assignment(word: &str) -> bool {
    let Some((name, _)) = word.split_once('=') else {
        return false;
    };
    let name = name.strip_suffix('+').unwrap_or(name);
    let mut chars = name.chars();
    chars
        .next()
        .is_some_and(|c| c.is_ascii_alphabetic() || c == '_')
        && chars.all(|c| c.is_ascii_alphanumeric() || c == '_')
}

fn program(word: &str) -> &str {
    word.rsplit('/').next().unwrap_or(word)
}

struct Parsed {
    flags: Vec<(String, Option<String>)>,
    positional: Vec<String>,
}

impl Parsed {
    fn has(&self, names: &[&str]) -> bool {
        self.flags
            .iter()
            .any(|(name, _)| names.contains(&name.as_str()))
    }

    fn values<'a>(&'a self, names: &'a [&str]) -> impl Iterator<Item = &'a str> {
        self.flags
            .iter()
            .filter(move |(name, _)| names.contains(&name.as_str()))
            .filter_map(|(_, value)| value.as_deref())
    }
}

fn parse(args: &[String], short_valued: &str, long_valued: &[&str]) -> Parsed {
    let mut parsed = Parsed {
        flags: Vec::new(),
        positional: Vec::new(),
    };
    let mut words = args.iter();
    while let Some(word) = words.next() {
        if word == "--" {
            parsed.positional.extend(words.by_ref().cloned());
            break;
        }
        if let Some(long) = word.strip_prefix("--") {
            let (name, value) = match long.split_once('=') {
                Some((name, value)) => (format!("--{name}"), Some(value.to_owned())),
                None if long_valued.contains(&word.as_str()) => {
                    (word.clone(), words.next().cloned())
                }
                None => (word.clone(), None),
            };
            parsed.flags.push((name, value));
            continue;
        }
        let Some(cluster) = word.strip_prefix('-').filter(|cluster| !cluster.is_empty()) else {
            parsed.positional.push(word.clone());
            continue;
        };
        for (index, c) in cluster.char_indices() {
            if short_valued.contains(c) {
                let rest = cluster.get(index + c.len_utf8()..).unwrap_or_default();
                let value = if rest.is_empty() {
                    words.next().cloned()
                } else {
                    Some(rest.to_owned())
                };
                parsed.flags.push((format!("-{c}"), value));
                break;
            }
            parsed.flags.push((format!("-{c}"), None));
        }
    }
    parsed
}

fn search_of(words: &[String]) -> Option<Search> {
    let name = program(words.first()?);
    let args = words.get(1..).unwrap_or_default();
    match name {
        "grep" | "egrep" | "fgrep" | "ugrep" | "ug" => grep_search(name, args),
        "git" => git_search(args),
        "rg" | "ag" | "ack" => rg_search(name, args),
        "find" | "bfs" => Some(find_search(name, args)),
        "fd" | "fdfind" => Some(fd_search(name, args)),
        _ => None,
    }
}

fn with_default_path(mut paths: Vec<String>) -> Vec<String> {
    if paths.is_empty() {
        paths.push(".".to_owned());
    }
    paths
}

fn pattern_and_paths(parsed: &Parsed) -> (Option<String>, Vec<String>) {
    if let Some(pattern) = parsed.values(&["-e", "--regexp"]).next() {
        (Some(pattern.to_owned()), parsed.positional.clone())
    } else if parsed.has(&["-f", "--file"]) {
        (None, parsed.positional.clone())
    } else {
        let mut positional = parsed.positional.iter().cloned();
        (positional.next(), positional.collect())
    }
}

fn grep_search(name: &str, args: &[String]) -> Option<Search> {
    let parsed = parse(args, "efmABCdD", GREP_LONG);
    let recursive = parsed.flags.iter().any(|(flag, value)| {
        matches!(
            flag.as_str(),
            "-r" | "-R" | "--recursive" | "--dereference-recursive"
        ) || (matches!(flag.as_str(), "-d" | "--directories")
            && value.as_deref() == Some("recurse"))
    });
    if !recursive {
        return None;
    }
    let (pattern, paths) = pattern_and_paths(&parsed);
    Some(Search {
        program: name.to_owned(),
        pattern,
        paths: with_default_path(paths),
        filters: parsed
            .values(&["--include"])
            .map(|value| Filter::Glob(value.to_owned()))
            .collect(),
    })
}

fn git_search(args: &[String]) -> Option<Search> {
    let mut base: Option<String> = None;
    let mut at = 0;
    while let Some(word) = args.get(at) {
        if !word.starts_with('-') {
            break;
        }
        if GIT_VALUED.contains(&word.as_str()) {
            if word == "-C"
                && let Some(dir) = args.get(at + 1)
            {
                base = Some(match base {
                    Some(base) if !dir.starts_with('/') => format!("{base}/{dir}"),
                    _ => dir.clone(),
                });
            }
            at += 2;
        } else {
            at += 1;
        }
    }
    if args.get(at).map(String::as_str) != Some("grep") {
        return None;
    }
    let parsed = parse(
        args.get(at + 1..).unwrap_or_default(),
        "efmABC",
        GIT_GREP_LONG,
    );
    let (pattern, specs) = pattern_and_paths(&parsed);
    let filters = specs
        .iter()
        .filter_map(|spec| {
            spec.strip_prefix(":(glob)")
                .or_else(|| spec.starts_with('*').then_some(spec.as_str()))
                .map(|glob| Filter::Glob(glob.to_owned()))
        })
        .collect();
    let paths = with_default_path(specs.iter().map(|spec| pathspec_path(spec)).collect());
    let paths = paths
        .into_iter()
        .map(|path| match &base {
            Some(base) if !path.starts_with('/') && !path.starts_with('~') => {
                if path == "." {
                    base.clone()
                } else {
                    format!("{base}/{path}")
                }
            }
            _ => path,
        })
        .collect();
    Some(Search {
        program: "git grep".to_owned(),
        pattern,
        paths,
        filters,
    })
}

fn pathspec_path(spec: &str) -> String {
    let path = if let Some(magic) = spec.strip_prefix(":(") {
        magic.split_once(')').map_or("", |(_, path)| path)
    } else if let Some(magic) = spec.strip_prefix(':') {
        magic.get(1..).unwrap_or_default()
    } else {
        spec
    };
    if path.is_empty() {
        ".".to_owned()
    } else {
        path.to_owned()
    }
}

fn rg_search(name: &str, args: &[String]) -> Option<Search> {
    let short_valued = match name {
        "rg" => "ABCEMTdefgjmrt",
        "ag" => "ABCGgmp",
        _ => "ABCmt",
    };
    let parsed = parse(args, short_valued, RG_LONG);
    let (pattern, paths) = if name == "rg" && parsed.has(&["--files"]) {
        (None, parsed.positional.clone())
    } else {
        pattern_and_paths(&parsed)
    };
    let filters = parsed
        .flags
        .iter()
        .filter_map(|(flag, value)| {
            let value = value.as_deref()?;
            match flag.as_str() {
                "-g" | "--glob" | "--iglob" if !value.starts_with('!') => {
                    Some(Filter::Glob(value.to_owned()))
                }
                "-t" | "--type" => Some(Filter::Type(value.to_owned())),
                _ => None,
            }
        })
        .collect();
    Some(Search {
        program: name.to_owned(),
        pattern,
        paths: with_default_path(paths),
        filters,
    })
}

fn find_search(name: &str, args: &[String]) -> Search {
    let paths = args
        .iter()
        .take_while(|word| !word.starts_with(['-', '(', ')', '!']))
        .cloned()
        .collect();
    let filters: Vec<String> = args
        .windows(2)
        .filter(|pair| {
            pair.first()
                .is_some_and(|test| FIND_TESTS.contains(&test.as_str()))
        })
        .filter_map(|pair| pair.get(1).cloned())
        .collect();
    Search {
        program: name.to_owned(),
        pattern: filters.first().cloned(),
        paths: with_default_path(paths),
        filters: filters.into_iter().map(Filter::Glob).collect(),
    }
}

fn fd_search(name: &str, args: &[String]) -> Search {
    let end = args
        .iter()
        .position(|word| FD_EXEC.contains(&word.as_str()))
        .unwrap_or(args.len());
    let parsed = parse(args.get(..end).unwrap_or_default(), "eEtdcjSo", FD_LONG);
    let mut positional = parsed.positional.iter().cloned();
    let pattern = positional.next();
    let mut paths: Vec<String> = positional.collect();
    paths.extend(parsed.values(&["--search-path"]).map(str::to_owned));
    let filters = parsed
        .flags
        .iter()
        .filter_map(|(flag, value)| match flag.as_str() {
            "-e" | "--extension" => value
                .as_deref()
                .map(|ext| Filter::Glob(format!("*.{}", ext.trim_start_matches('.')))),
            "-g" | "--glob" => pattern.clone().map(Filter::Glob),
            _ => None,
        })
        .collect();
    Search {
        program: name.to_owned(),
        pattern,
        paths: with_default_path(paths),
        filters,
    }
}

fn normalise(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            Component::RootDir => out.push("/"),
            Component::CurDir | Component::Prefix(_) => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(part) => out.push(part),
        }
    }
    out
}

fn resolve(word: &str, dir: Option<&Path>, home: &Path) -> Resolved {
    let joined = if word == "~" {
        home.to_path_buf()
    } else if let Some(rest) = word.strip_prefix("~/") {
        home.join(rest)
    } else if word.starts_with('~') {
        return Resolved::Elsewhere;
    } else if word.starts_with('/') {
        PathBuf::from(word)
    } else if let Some(dir) = dir {
        dir.join(word)
    } else {
        return Resolved::Unknown;
    };
    Resolved::At(normalise(&joined))
}

enum Resolved {
    At(PathBuf),
    Unknown,
    Elsewhere,
}

fn changed_dir(args: &[String], dir: Option<&Path>, home: &Path) -> Option<PathBuf> {
    let target = args.get(options(args, &[])..)?.first()?;
    if target == "-" || target.contains(['$', '`']) {
        return None;
    }
    match resolve(target, dir, home) {
        Resolved::At(path) => Some(path),
        Resolved::Unknown | Resolved::Elsewhere => None,
    }
}

fn inside(word: &str, dir: Option<&Path>, root: &Path, home: &Path) -> bool {
    if word.contains(['$', '`']) {
        return true;
    }
    let kept: Vec<&str> = word
        .split('/')
        .take_while(|segment| !segment.contains(['*', '?', '[']))
        .collect();
    let kept = kept.join("/");
    let kept = if kept.is_empty() && !word.starts_with('/') {
        "."
    } else if kept.is_empty() {
        "/"
    } else {
        kept.as_str()
    };
    match resolve(kept, dir, home) {
        Resolved::At(path) => path.starts_with(root),
        Resolved::Unknown => true,
        Resolved::Elsewhere => false,
    }
}

fn filtered_away(filters: &[Filter]) -> bool {
    !filters.is_empty() && filters.iter().all(not_indexed)
}

fn not_indexed(filter: &Filter) -> bool {
    match filter {
        Filter::Type(name) => NOT_INDEXED_TYPES.contains(&name.to_ascii_lowercase().as_str()),
        Filter::Glob(glob) => extensions(glob).is_some_and(|extensions| {
            extensions
                .iter()
                .all(|ext| NOT_INDEXED_EXTENSIONS.contains(&ext.as_str()))
        }),
    }
}

fn extensions(glob: &str) -> Option<Vec<String>> {
    let name = glob.rsplit('/').next().unwrap_or(glob);
    let listed: Vec<&str> = match name.rsplit_once(".{") {
        Some((_, braced)) if name.ends_with('}') => braced
            .strip_suffix('}')
            .unwrap_or(braced)
            .split(',')
            .collect(),
        _ => vec![name.rsplit_once('.')?.1],
    };
    listed
        .iter()
        .map(|ext| {
            (!ext.is_empty() && ext.chars().all(|c| c.is_ascii_alphanumeric() || c == '_'))
                .then(|| ext.to_ascii_lowercase())
        })
        .collect()
}
