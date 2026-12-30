use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::Path;

use regex::Regex;
use serde_json::{Map, Number, Value};
use toml::Table;

use crate::canonical::RepoMoves;
use crate::error::ConfigReason;

pub const FILE: &str = "projects.toml";
pub const UPTIME_LIMIT: usize = 10;

const RESERVED: &[(&str, &str)] = &[
    (
        "coordinator",
        "the team home's auto memory, memory/coordinator/",
    ),
    (
        "task",
        "the stops of merges, whose scope=task is the task they are logged under",
    ),
    (
        "all",
        "the stops of merges, whose scope=all is every project",
    ),
    (
        "own",
        "the team's own project in bin/lib/guarded's @own lines",
    ),
];
const PROJECT_STRINGS: &[&str] = &[
    "repo",
    "path",
    "base",
    "delivery",
    "merge_method",
    "task_dir",
];
const PROJECT_LISTS: &[&str] = &["required_checks", "docs", "toolkits", "test_commands"];
const PROJECT_REQUIRED: &[&str] = &[
    "repo",
    "path",
    "base",
    "delivery",
    "merge_method",
    "task_dir",
    "required_checks",
    "docs",
    "toolkits",
    "pool",
];
const PROJECT_OPTIONAL: &[&str] = &[
    "local_checks",
    "test_commands",
    "changed_tests",
    "docs_check",
    "branch_ci",
    "kept_pictures",
    "uptime",
    "visibility",
    "confine",
    "design_watch",
    "notes_look",
];
const RETIRED: &[(&str, &str)] = &[
    (
        "merge_with_plan",
        "retired by T276, since a PR merges once its gates pass: remove the key",
    ),
    (
        "models",
        "moved to the team home's models.toml (sops/models.md)",
    ),
];
const MOST_TEST_COMMANDS: usize = 32;
const MOST_TEST_WORDS: usize = 4;
const DEFAULT_TEST_COMMANDS: &[&str] = &[
    "cargo test",
    "cargo nextest",
    "cargo build",
    "cargo check",
    "cargo clippy",
    "bats",
    "shellcheck",
    "pytest",
    "go test",
    "npm test",
    "npm run test",
    "node --test",
    "vitest",
    "jest",
    "tsc",
    "make test",
    "npx vitest",
    "npx jest",
    "npx tsc",
    "python -m pytest",
    "python3 -m pytest",
    "uv run pytest",
];
const UPTIME_KEYS: &[&str] = &["name", "url", "expect"];
const LOOPBACK: &[&str] = &["127.0.0.1", "localhost", "::1"];
const VISIBILITIES: &[&str] = &["public", "private"];
const CONFINES: &[&str] = &["off", "on"];
const DELIVERIES: &[&str] = &["no-mistakes", "direct-pr"];
const MERGE_METHODS: &[&str] = &["merge", "squash", "rebase"];
const PROVIDERS: &[&str] = &["treehouse", "git"];
const POOL_KEYS: &[&str] = &["provider", "lease", "return", "slots"];
const TREEHOUSE_ONLY: &[&str] = &["lease", "return"];
const STACK_KEYS: &[&str] = &[
    "compose",
    "seed",
    "log_services",
    "images",
    "legacy_images",
    "legacy_gate",
];
const STACK_REQUIRED: &[&str] = &["compose", "seed", "log_services"];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Delivery {
    NoMistakes,
    DirectPr,
}

impl Delivery {
    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            Delivery::NoMistakes => "no-mistakes",
            Delivery::DirectPr => "direct-pr",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MergeMethod {
    Merge,
    Squash,
    Rebase,
}

impl MergeMethod {
    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            MergeMethod::Merge => "merge",
            MergeMethod::Squash => "squash",
            MergeMethod::Rebase => "rebase",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Provider {
    Treehouse,
    Git,
}

impl Provider {
    #[must_use]
    pub fn word(self) -> &'static str {
        match self {
            Provider::Treehouse => "treehouse",
            Provider::Git => "git",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Visibility {
    Public,
    Private,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Confine {
    Off,
    On,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Uptime {
    pub name: String,
    pub url: String,
    pub expect: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Pool {
    pub provider: Provider,
    pub lease: Option<String>,
    pub give_back: Option<String>,
    pub slots: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Stack {
    pub compose: String,
    pub seed: String,
    pub log_services: Vec<String>,
    pub images: Vec<String>,
    pub legacy_images: Vec<String>,
    pub legacy_gate: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Project {
    pub name: String,
    pub repo: String,
    pub path: String,
    pub base: String,
    pub delivery: Delivery,
    pub merge_method: MergeMethod,
    pub required_checks: Vec<String>,
    pub local_checks: Vec<String>,
    pub test_commands: Vec<String>,
    pub changed_tests: Option<String>,
    pub docs_check: Option<String>,
    pub branch_ci: Option<String>,
    pub kept_pictures: Option<String>,
    pub uptime: Vec<Uptime>,
    pub task_dir: String,
    pub docs: Vec<String>,
    pub toolkits: Vec<String>,
    pub visibility: Visibility,
    pub confine: Confine,
    pub design_watch: bool,
    pub notes_look: bool,
    pub pool: Pool,
    pub stack: Option<Stack>,
    written: Map<String, Value>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Triage {
    Architecture,
    Notes,
    Nobody,
}

#[derive(Debug, Clone, PartialEq, Default)]
pub struct Registry {
    pub projects: Vec<Project>,
}

pub const OWN: &str = "agent-team";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CodeCheckout {
    pub dir: String,
    pub main_worktree: Option<String>,
    pub origin: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem {
    pub text: String,
    pub ignorable: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NoKey {
    pub at: String,
    pub has: Option<Vec<String>>,
}

impl Registry {
    pub fn parse(path: &Path, text: &str) -> Result<Registry, ConfigReason> {
        let (table, mut problems) = analyse(path, text)?;
        problems.retain(|problem| !problem.ignorable);
        refuse(
            path,
            &problems
                .iter()
                .map(|problem| problem.text.clone())
                .collect::<Vec<_>>(),
        )?;
        Ok(build(&table))
    }

    pub fn check(path: &Path, text: &str, moves: &RepoMoves) -> Result<Registry, ConfigReason> {
        let (table, mut problems) = analyse(path, text)?;
        problems.extend(moved(&table, moves));
        refuse(
            path,
            &problems
                .iter()
                .map(|problem| problem.text.clone())
                .collect::<Vec<_>>(),
        )?;
        Ok(build(&table))
    }

    #[must_use]
    pub fn names(&self) -> Vec<&str> {
        self.projects
            .iter()
            .map(|project| project.name.as_str())
            .collect()
    }

    #[must_use]
    pub fn get(&self, name: &str) -> Option<&Project> {
        self.projects.iter().find(|project| project.name == name)
    }

    pub fn project(&self, name: &str) -> Result<&Project, ConfigReason> {
        self.get(name).ok_or_else(|| ConfigReason::ProjectUnknown {
            name: name.to_owned(),
            known: self.names().into_iter().map(str::to_owned).collect(),
        })
    }

    #[must_use]
    pub fn own(
        &self,
        name: &str,
        home: &Path,
        code: &CodeCheckout,
        moves: &RepoMoves,
        same_path: &dyn Fn(&str, &str) -> bool,
    ) -> bool {
        if name == OWN {
            return true;
        }
        let Some(project) = self.get(name) else {
            return false;
        };
        let primary = project.primary(home);
        if same_path(&primary, &code.dir) {
            return true;
        }
        if code
            .main_worktree
            .as_deref()
            .is_some_and(|main| same_path(&primary, main))
        {
            return true;
        }
        code.origin.as_deref().is_some_and(|origin| {
            moves.canonical_repo(origin).to_lowercase()
                == moves.canonical_repo(&project.repo).to_lowercase()
        })
    }

    pub fn find(
        &self,
        home: &Path,
        key: &str,
        value: &str,
        moves: &RepoMoves,
        same_path: &dyn Fn(&str, &str) -> bool,
    ) -> Result<Vec<&str>, String> {
        let wanted = moves.canonical_repo(value).to_lowercase();
        let same = |held: &str| match key {
            "repo" => moves.canonical_repo(held).to_lowercase() == wanted,
            "path" | "pool.slots" | "pool.lease" | "pool.return" => same_path(held, value),
            _ => held == value,
        };
        let mut found = Vec::new();
        let mut known = false;
        for project in &self.projects {
            let mut held = Some(project.resolved(home));
            for part in key.split('.') {
                held = held.and_then(|held| match held {
                    Value::Object(mut map) => map.remove(part),
                    Value::Null
                    | Value::Bool(_)
                    | Value::Number(_)
                    | Value::String(_)
                    | Value::Array(_) => None,
                });
            }
            let Some(held) = held else {
                continue;
            };
            known = true;
            let items = match held {
                Value::Array(items) => items,
                other @ (Value::Null
                | Value::Bool(_)
                | Value::Number(_)
                | Value::String(_)
                | Value::Object(_)) => vec![other],
            };
            let held = items.iter().any(|item| match item {
                Value::Bool(flag) => same(if *flag { "true" } else { "false" }),
                Value::String(text) => same(text),
                Value::Null | Value::Number(_) | Value::Array(_) | Value::Object(_) => false,
            });
            if held {
                found.push(project.name.as_str());
            }
        }
        if known {
            Ok(found)
        } else {
            Err(key.to_owned())
        }
    }
}

impl Project {
    #[must_use]
    pub fn triage(&self) -> Triage {
        if self.design_watch {
            Triage::Architecture
        } else if self.notes_look {
            Triage::Notes
        } else {
            Triage::Nobody
        }
    }

    #[must_use]
    pub fn primary(&self, home: &Path) -> String {
        normpath(&format!("{}/{}", home.display(), self.path))
    }

    #[must_use]
    pub fn resolved(&self, home: &Path) -> Value {
        let mut project = self.written.clone();
        for (key, default) in [
            ("local_checks", Value::Array(Vec::new())),
            ("changed_tests", Value::String(String::new())),
            ("docs_check", Value::String(String::new())),
            ("branch_ci", Value::String(String::new())),
            ("kept_pictures", Value::String(String::new())),
            ("uptime", Value::Array(Vec::new())),
            ("visibility", Value::String("public".to_owned())),
            ("confine", Value::String("off".to_owned())),
            ("design_watch", Value::Bool(false)),
            ("notes_look", Value::Bool(false)),
            ("test_commands", Value::from(self.test_commands.clone())),
        ] {
            if !project.contains_key(key) {
                project.insert(key.to_owned(), default);
            }
        }
        if let Some(Value::Object(stack)) = project.get_mut("stack") {
            for key in ["images", "legacy_images"] {
                if !stack.contains_key(key) {
                    stack.insert(key.to_owned(), Value::Array(Vec::new()));
                }
            }
        }
        let primary = self.primary(home);
        project.insert("path".to_owned(), Value::String(primary.clone()));
        if let Some(Value::Object(pool)) = project.get_mut("pool") {
            let slots: Vec<Value> = self
                .pool
                .slots
                .iter()
                .map(|slot| Value::String(normpath(&format!("{}/{slot}", home.display()))))
                .collect();
            pool.insert("slots".to_owned(), Value::Array(slots));
            for key in TREEHOUSE_ONLY {
                if let Some(Value::String(command)) = pool.get(*key) {
                    let rooted = normpath(&format!("{primary}/{command}"));
                    pool.insert((*key).to_owned(), Value::String(rooted));
                }
            }
        }
        Value::Object(project)
    }

    pub fn lookup(&self, home: &Path, dotted: &str) -> Result<Value, NoKey> {
        let mut value = self.resolved(home);
        let mut at = self.name.clone();
        for part in dotted.split('.') {
            let Value::Object(map) = value else {
                return Err(NoKey { at, has: None });
            };
            let Some(next) = map.get(part) else {
                return Err(NoKey {
                    at,
                    has: Some(map.keys().cloned().collect()),
                });
            };
            at = part.to_owned();
            value = next.clone();
        }
        Ok(value)
    }
}

fn refuse(path: &Path, problems: &[String]) -> Result<(), ConfigReason> {
    if problems.is_empty() {
        Ok(())
    } else {
        Err(ConfigReason::RegistryProblems {
            path: path.to_path_buf(),
            problems: problems.to_vec(),
        })
    }
}

pub(crate) fn locate(text: &str, error: &toml::de::Error) -> (usize, usize) {
    let start = error.span().map_or(0, |span| span.start).min(text.len());
    let before = text.get(..start).unwrap_or("");
    let line = before.matches('\n').count() + 1;
    let column = before
        .rsplit('\n')
        .next()
        .map_or(1, |last| last.chars().count() + 1);
    (line, column)
}

fn analyse(path: &Path, text: &str) -> Result<(Table, Vec<Problem>), ConfigReason> {
    let table: Table = text.parse().map_err(|error: toml::de::Error| {
        let (line, column) = locate(text, &error);
        ConfigReason::RegistryNotToml {
            path: path.to_path_buf(),
            line,
            column,
            why: error.message().to_owned(),
        }
    })?;
    let problems = problems_of(&table);
    Ok((table, problems))
}

fn hard(text: String) -> Problem {
    Problem {
        text,
        ignorable: false,
    }
}

fn soft(text: String) -> Problem {
    Problem {
        text,
        ignorable: true,
    }
}

fn is_relative_path(value: &str) -> bool {
    !value.is_empty()
        && !value.starts_with(['/', '~'])
        && !value.split('/').any(|part| part == "..")
}

fn test_commands_problems(name: &str, commands: &[toml::Value]) -> Vec<Problem> {
    let mut problems = Vec::new();
    if commands.len() > MOST_TEST_COMMANDS {
        problems.push(hard(format!(
            "{name}.test_commands: must list at most {MOST_TEST_COMMANDS} commands"
        )));
    }
    problems.extend(
        commands
            .iter()
            .filter_map(toml::Value::as_str)
            .filter(|command| !test_command_like(command))
            .map(|command| {
                hard(format!(
                    "{name}.test_commands: {command:?} must be one to four words separated by single spaces, each of A-Z a-z 0-9 _ . / : = @ % + -"
                ))
            }),
    );
    problems
}

fn test_command_like(command: &str) -> bool {
    let word = |word: &str| {
        !word.is_empty()
            && word
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || b"_./:=@%+-".contains(&byte))
    };
    command.split(' ').count() <= MOST_TEST_WORDS && command.split(' ').all(word)
}

fn strings(value: &toml::Value) -> bool {
    matches!(value, toml::Value::Array(items) if items.iter().all(toml::Value::is_str))
}

fn name_like(text: &str) -> bool {
    let mut characters = text.chars();
    characters
        .next()
        .is_some_and(|first| first.is_ascii_lowercase() || first.is_ascii_digit())
        && characters.all(|next| next.is_ascii_lowercase() || next.is_ascii_digit() || next == '-')
}

fn repo_like(text: &str) -> bool {
    let part = |part: &str| {
        !part.is_empty()
            && part
                .chars()
                .all(|letter| letter.is_alphanumeric() || matches!(letter, '_' | '.' | '-'))
    };
    text.split_once('/')
        .is_some_and(|(owner, name)| part(owner) && part(name))
}

fn workflow_like(text: &str) -> bool {
    let stem = text
        .strip_suffix(".yml")
        .or_else(|| text.strip_suffix(".yaml"));
    stem.is_some_and(|stem| {
        !stem.is_empty()
            && text
                .chars()
                .all(|letter| letter.is_ascii_alphanumeric() || matches!(letter, '.' | '_' | '-'))
    })
}

fn check_string(place: &str, key: &str, value: &toml::Value, problems: &mut Vec<Problem>) {
    let Some(text) = value.as_str() else {
        problems.push(hard(format!("{place}.{key}: must be a string")));
        return;
    };
    let enumerated = match key {
        "delivery" => Some(DELIVERIES),
        "merge_method" => Some(MERGE_METHODS),
        "provider" => Some(PROVIDERS),
        _ => None,
    };
    if let Some(words) = enumerated
        && !words.contains(&text)
    {
        problems.push(hard(format!(
            "{place}.{key}: '{text}' is not one of {}",
            words.join(", ")
        )));
    } else if matches!(key, "path" | "task_dir" | "lease" | "return") && !is_relative_path(text) {
        problems.push(hard(format!(
            "{place}.{key}: '{text}' must be a relative path"
        )));
    } else if key == "repo" && !repo_like(text) {
        problems.push(hard(format!("{place}.{key}: '{text}' is not owner/name")));
    }
}

fn check_keys(
    place: &str,
    table: &Table,
    known: &[&str],
    required: &[&str],
    problems: &mut Vec<Problem>,
) {
    for key in required {
        if !table.contains_key(*key) {
            problems.push(hard(format!("{place}: missing required key '{key}'")));
        }
    }
    for key in table.keys() {
        if !known.contains(&key.as_str()) {
            problems.push(soft(format!("{place}: unknown key '{key}'")));
        }
    }
}

fn check_pool(
    name: &str,
    pool: &toml::Value,
    owners: &mut BTreeMap<String, String>,
    problems: &mut Vec<Problem>,
) {
    let place = format!("{name}.pool");
    let Some(pool) = pool.as_table() else {
        problems.push(hard(format!("{place}: must be a table")));
        return;
    };
    check_keys(&place, pool, POOL_KEYS, &["provider"], problems);
    for key in ["provider", "lease", "return"] {
        if let Some(value) = pool.get(key) {
            check_string(&place, key, value, problems);
        }
    }
    let provider = pool.get("provider").and_then(toml::Value::as_str);
    for key in TREEHOUSE_ONLY {
        if provider == Some("treehouse") && !pool.contains_key(*key) {
            problems.push(hard(format!("{place}: a treehouse pool needs '{key}'")));
        }
        if provider == Some("git") && pool.contains_key(*key) {
            problems.push(hard(format!(
                "{place}: '{key}' is for treehouse pools only"
            )));
        }
    }
    if provider == Some("treehouse") && !pool.contains_key("slots") {
        problems.push(hard(format!("{place}: a treehouse pool needs 'slots'")));
    }
    let empty = toml::Value::Array(Vec::new());
    let slots = pool.get("slots").unwrap_or(&empty);
    if !strings(slots) {
        problems.push(hard(format!("{place}.slots: must be a list of strings")));
        return;
    }
    let mut seen: Vec<String> = Vec::new();
    for slot in slots
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(toml::Value::as_str)
    {
        if !is_relative_path(slot) {
            problems.push(hard(format!(
                "{place}.slots: '{slot}' must be a relative path"
            )));
            continue;
        }
        let key = normpath(slot);
        let owner = owners
            .entry(key.clone())
            .or_insert_with(|| name.to_owned())
            .clone();
        if owner != name {
            problems.push(hard(format!(
                "{place}.slots: '{slot}' is already a slot of {owner}"
            )));
        } else if seen.contains(&key) {
            problems.push(hard(format!("{place}.slots: '{slot}' is listed twice")));
        }
        seen.push(key);
    }
}

fn has_backslash_class(pattern: &str) -> bool {
    let mut characters = pattern.chars().peekable();
    while let Some(letter) = characters.next() {
        if letter == '\\' && characters.peek().is_some_and(char::is_ascii_alphanumeric) {
            return true;
        }
    }
    false
}

fn pattern_problem(place: &str, pattern: &str) -> Option<String> {
    if has_backslash_class(pattern) {
        return Some(format!(
            "{place}: '{pattern}' uses a backslash class, which Bash and jq read differently; use a bracket expression such as [0-9]"
        ));
    }
    if pattern.contains("(?") {
        return Some(format!(
            "{place}: '{pattern}' uses a (?...) group, a lookaround or another extension Bash does not read"
        ));
    }
    match Regex::new(pattern) {
        Ok(_) => None,
        Err(error) => {
            let said = error.to_string();
            let words = said
                .rsplit_once("error: ")
                .map_or(said.as_str(), |(_, words)| words)
                .trim();
            Some(format!(
                "{place}: '{pattern}' is not a valid pattern: {words}"
            ))
        }
    }
}

fn check_stack(name: &str, stack: &toml::Value, problems: &mut Vec<Problem>) {
    let place = format!("{name}.stack");
    let Some(stack) = stack.as_table() else {
        problems.push(hard(format!("{place}: must be a table")));
        return;
    };
    check_keys(&place, stack, STACK_KEYS, STACK_REQUIRED, problems);
    for key in ["compose", "seed"] {
        match stack.get(key) {
            None => {}
            Some(toml::Value::String(text)) if is_relative_path(text) => {}
            Some(toml::Value::String(text)) => problems.push(hard(format!(
                "{place}.{key}: '{text}' must be a relative path"
            ))),
            Some(_) => problems.push(hard(format!("{place}.{key}: must be a string"))),
        }
    }
    let mut patterns: Vec<(&str, String)> = Vec::new();
    for key in ["log_services", "images", "legacy_images"] {
        match stack.get(key) {
            Some(value) if !strings(value) => {
                problems.push(hard(format!("{place}.{key}: must be a list of strings")));
            }
            Some(value) if key == "legacy_images" => {
                patterns.extend(
                    value
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter_map(toml::Value::as_str)
                        .map(|pattern| (key, pattern.to_owned())),
                );
            }
            Some(_) | None => {}
        }
    }
    match stack.get("legacy_gate") {
        Some(toml::Value::String(pattern)) => patterns.push(("legacy_gate", pattern.clone())),
        Some(_) => problems.push(hard(format!("{place}.legacy_gate: must be a string"))),
        None => {}
    }
    for (key, pattern) in patterns {
        if let Some(problem) = pattern_problem(&format!("{place}.{key}"), &pattern) {
            problems.push(hard(problem));
        }
    }
}

struct Split<'a> {
    scheme: &'a str,
    host: Option<String>,
    userinfo: bool,
}

fn split_url(url: &str) -> Option<Split<'_>> {
    let (scheme, rest) = match url.split_once(':') {
        Some((scheme, rest))
            if scheme
                .chars()
                .next()
                .is_some_and(|first| first.is_ascii_alphabetic())
                && scheme.chars().all(|letter| {
                    letter.is_ascii_alphanumeric() || matches!(letter, '+' | '-' | '.')
                }) =>
        {
            (scheme, rest)
        }
        Some(_) | None => ("", url),
    };
    let netloc = rest.strip_prefix("//").map_or("", |after| {
        after
            .split_once(['/', '?', '#'])
            .map_or(after, |(netloc, _)| netloc)
    });
    if netloc.contains('[') != netloc.contains(']') {
        return None;
    }
    let (userinfo, info) = match netloc.rsplit_once('@') {
        Some((_, info)) => (true, info),
        None => (false, netloc),
    };
    let host = if let Some((_, bracketed)) = info.split_once('[') {
        let (inside, _) = bracketed.split_once(']').unwrap_or((bracketed, ""));
        if !is_ipv6(inside) {
            return None;
        }
        inside
    } else {
        info.split_once(':').map_or(info, |(host, _)| host)
    };
    Some(Split {
        scheme,
        host: (!host.is_empty()).then(|| host.to_lowercase()),
        userinfo,
    })
}

fn is_ipv4(text: &str) -> bool {
    let parts: Vec<&str> = text.split('.').collect();
    parts.len() == 4
        && parts.iter().all(|part| {
            !part.is_empty()
                && part.len() <= 3
                && part.bytes().all(|byte| byte.is_ascii_digit())
                && (part.len() == 1 || !part.starts_with('0'))
                && part.parse::<u16>().is_ok_and(|number| number <= 255)
        })
}

fn is_ipv6(text: &str) -> bool {
    let (head, tail) = match text.split_once("::") {
        Some((head, tail)) if !tail.contains("::") => (head, Some(tail)),
        Some(_) => return false,
        None => (text, None),
    };
    let groups = |part: &str| -> Option<usize> {
        if part.is_empty() {
            return Some(0);
        }
        let pieces: Vec<&str> = part.split(':').collect();
        let mut count = 0;
        for (index, piece) in pieces.iter().enumerate() {
            if index + 1 == pieces.len() && piece.contains('.') {
                if !is_ipv4(piece) {
                    return None;
                }
                count += 2;
            } else if !piece.is_empty()
                && piece.len() <= 4
                && piece.bytes().all(|byte| byte.is_ascii_hexdigit())
            {
                count += 1;
            } else {
                return None;
            }
        }
        Some(count)
    };
    match tail {
        None => groups(head) == Some(8),
        Some(tail) => {
            if tail.contains('.') && head.contains('.') {
                return false;
            }
            match (groups(head), groups(tail)) {
                (Some(before), Some(after)) => before + after <= 7,
                _ => false,
            }
        }
    }
}

fn uptime_url_problem(url: &str) -> Option<String> {
    if url
        .chars()
        .any(|letter| letter.is_whitespace() || letter.is_ascii_control())
    {
        return Some("must be one line with no spaces".to_owned());
    }
    let parts = split_url(url);
    let accepted = parts.as_ref().is_some_and(|parts| {
        let scheme = parts.scheme.to_ascii_lowercase();
        (scheme == "https" && parts.host.is_some())
            || (scheme == "http"
                && parts
                    .host
                    .as_deref()
                    .is_some_and(|host| LOOPBACK.contains(&host)))
    });
    if !accepted {
        return Some(format!(
            "'{url}' must be https://, or http:// to this machine's loopback"
        ));
    }
    if parts.is_some_and(|parts| parts.userinfo) {
        return Some("must carry no user name or password".to_owned());
    }
    None
}

fn check_uptime(name: &str, checks: Option<&toml::Value>, problems: &mut Vec<Problem>) -> usize {
    let Some(checks) = checks else {
        return 0;
    };
    let Some(items) = checks.as_array() else {
        problems.push(hard(format!("{name}.uptime: must be a list of tables")));
        return 0;
    };
    if !items.iter().all(toml::Value::is_table) {
        problems.push(hard(format!("{name}.uptime: must be a list of tables")));
    }
    let mut names: Vec<&str> = Vec::new();
    for (index, item) in items.iter().enumerate() {
        let Some(item) = item.as_table() else {
            continue;
        };
        let place = format!("{name}.uptime[{index}]");
        check_keys(&place, item, UPTIME_KEYS, UPTIME_KEYS, problems);
        for key in UPTIME_KEYS {
            if item.get(*key).is_some_and(|value| !value.is_str()) {
                problems.push(hard(format!("{place}.{key}: must be a string")));
            }
        }
        if let Some(check_name) = item.get("name").and_then(toml::Value::as_str) {
            if !name_like(check_name) {
                problems.push(hard(format!(
                    "{place}.name: '{check_name}' is lowercase letters, digits and dashes"
                )));
            } else if names.contains(&check_name) {
                problems.push(hard(format!(
                    "{place}.name: '{check_name}' is listed twice"
                )));
            }
            names.push(check_name);
        }
        if let Some(url) = item.get("url").and_then(toml::Value::as_str)
            && let Some(problem) = uptime_url_problem(url)
        {
            problems.push(hard(format!("{place}.url: {problem}")));
        }
        if let Some(expect) = item.get("expect").and_then(toml::Value::as_str)
            && !((1..=200).contains(&expect.chars().count())
                && !expect.contains('\n')
                && !expect.contains('\r'))
        {
            problems.push(hard(format!(
                "{place}.expect: must be one line, 1 to 200 characters"
            )));
        }
    }
    items.len()
}

fn problems_of(registry: &Table) -> Vec<Problem> {
    let mut problems = Vec::new();
    if registry.is_empty() {
        problems.push(hard("defines no projects".to_owned()));
    }
    let mut owners = BTreeMap::new();
    let mut uptime_checks = 0;
    for (name, project) in registry {
        if !name_like(name) {
            problems.push(hard(format!(
                "{name}: a project name is lowercase letters, digits and dashes"
            )));
        }
        if let Some((_, why)) = RESERVED.iter().find(|(word, _)| word == name) {
            problems.push(hard(format!("{name}: the name is reserved for {why}")));
        }
        let Some(project) = project.as_table() else {
            problems.push(hard(format!("{name}: must be a table")));
            continue;
        };
        let known: Vec<&str> = PROJECT_REQUIRED
            .iter()
            .chain(PROJECT_OPTIONAL)
            .copied()
            .chain(RETIRED.iter().map(|(key, _)| *key))
            .chain(["stack"])
            .collect();
        check_keys(name, project, &known, PROJECT_REQUIRED, &mut problems);
        for (key, why) in RETIRED {
            if project.contains_key(*key) {
                problems.push(soft(format!("{name}.{key}: {why}")));
            }
        }
        for key in PROJECT_STRINGS {
            if let Some(value) = project.get(*key) {
                check_string(name, key, value, &mut problems);
            }
        }
        for key in PROJECT_LISTS {
            if project.get(*key).is_some_and(|value| !strings(value)) {
                problems.push(hard(format!("{name}.{key}: must be a list of strings")));
            }
        }
        match project.get("local_checks") {
            Some(checks) if !strings(checks) => problems.push(hard(format!(
                "{name}.local_checks: must be a list of strings"
            ))),
            Some(checks)
                if checks
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(toml::Value::as_str)
                    .any(|command| command.trim().is_empty() || command.contains('\n')) =>
            {
                problems.push(hard(format!(
                    "{name}.local_checks: each command must be one line, not empty"
                )));
            }
            Some(_) | None => {}
        }
        if let Some(commands) = project.get("test_commands").and_then(toml::Value::as_array) {
            problems.extend(test_commands_problems(name, commands));
        }
        for key in ["changed_tests", "docs_check"] {
            if project.get(key).is_some_and(|value| {
                value
                    .as_str()
                    .is_none_or(|text| text.trim().is_empty() || text.contains('\n'))
            }) {
                problems.push(hard(format!(
                    "{name}.{key}: must be one line of text, not empty"
                )));
            }
        }
        if let Some(workflow) = project.get("branch_ci") {
            if workflow
                .as_str()
                .is_none_or(|workflow| !workflow_like(workflow))
            {
                problems.push(hard(format!(
                    "{name}.branch_ci: must be a workflow's file name under .github/workflows/, such as \"ci.yml\""
                )));
            }
            if !project.contains_key("changed_tests") {
                problems.push(hard(format!(
                    "{name}.branch_ci: needs changed_tests, the tests a builder still runs on the machine"
                )));
            }
            if project.get("delivery").and_then(toml::Value::as_str) != Some("direct-pr") {
                let shown = project.get("delivery").map_or_else(
                    || "null".to_owned(),
                    |value| python_json(&json_of(value), false),
                );
                problems.push(hard(format!(
                    "{name}.branch_ci: needs delivery = \"direct-pr\", not {shown}"
                )));
            }
        }
        if let Some(kept) = project.get("kept_pictures")
            && kept.as_str().is_none_or(|kept| {
                !is_relative_path(kept)
                    || kept.split('/').any(|part| part.is_empty() || part == ".")
            })
        {
            problems.push(hard(format!(
                "{name}.kept_pictures: must be a directory's path from the repository's root, with no / at its end and no empty or . part"
            )));
        }
        uptime_checks += check_uptime(name, project.get("uptime"), &mut problems);
        if let Some(value) = project.get("visibility")
            && value
                .as_str()
                .is_none_or(|word| !VISIBILITIES.contains(&word))
        {
            problems.push(hard(format!(
                "{name}.visibility: must be one of {}",
                VISIBILITIES.join(", ")
            )));
        }
        if let Some(value) = project.get("confine")
            && value.as_str().is_none_or(|word| !CONFINES.contains(&word))
        {
            problems.push(hard(format!(
                "{name}.confine: must be one of {}",
                CONFINES.join(", ")
            )));
        }
        if project
            .get("design_watch")
            .is_some_and(|value| !value.is_bool())
        {
            problems.push(hard(format!("{name}.design_watch: must be true or false")));
        }
        if project
            .get("notes_look")
            .is_some_and(|value| !value.is_bool())
        {
            problems.push(hard(format!("{name}.notes_look: must be true or false")));
        }
        if ["design_watch", "notes_look"]
            .iter()
            .all(|key| project.get(*key).and_then(toml::Value::as_bool) == Some(true))
        {
            problems.push(soft(format!(
                "{name}: design_watch and notes_look are both true: a project's notes are triaged by one of them, so set one to false"
            )));
        }
        if let Some(docs) = project.get("docs")
            && strings(docs)
        {
            for doc in docs
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(toml::Value::as_str)
            {
                if !is_relative_path(doc) {
                    problems.push(hard(format!(
                        "{name}.docs: '{doc}' must be a relative path"
                    )));
                }
            }
        }
        if let Some(pool) = project.get("pool") {
            check_pool(name, pool, &mut owners, &mut problems);
        }
        if let Some(stack) = project.get("stack") {
            check_stack(name, stack, &mut problems);
        }
    }
    if uptime_checks > UPTIME_LIMIT {
        problems.push(hard(format!(
            "uptime: {uptime_checks} checks in all; at most {UPTIME_LIMIT} fit one round of teamd's production checks"
        )));
    }
    problems
}

fn moved(registry: &Table, moves: &RepoMoves) -> Vec<Problem> {
    registry
        .iter()
        .filter_map(|(name, project)| {
            let repo = project.as_table()?.get("repo")?.as_str()?;
            moves
                .moves
                .iter()
                .any(|one| one.from.eq_ignore_ascii_case(repo))
                .then(|| {
                    let to = moves.canonical_repo(repo);
                    hard(format!(
                        "{name}: repo {repo} moved to {to} (bin/lib/repo-moves.json): set repo = \"{to}\""
                    ))
                })
        })
        .collect()
}

fn text_of(table: &Table, key: &str) -> String {
    table
        .get(key)
        .and_then(toml::Value::as_str)
        .unwrap_or_default()
        .to_owned()
}

fn list_of(table: &Table, key: &str) -> Vec<String> {
    table
        .get(key)
        .and_then(toml::Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(toml::Value::as_str)
        .map(str::to_owned)
        .collect()
}

fn word_in(table: &Table, key: &str, words: &[&str], otherwise: usize) -> usize {
    table
        .get(key)
        .and_then(toml::Value::as_str)
        .and_then(|word| words.iter().position(|one| *one == word))
        .unwrap_or(otherwise)
}

fn build(registry: &Table) -> Registry {
    let projects = registry
        .iter()
        .filter_map(|(name, project)| {
            let project = project.as_table()?;
            let pool = project.get("pool")?.as_table()?;
            let provider = match word_in(pool, "provider", PROVIDERS, 1) {
                0 => Provider::Treehouse,
                _ => Provider::Git,
            };
            let stack = project
                .get("stack")
                .and_then(toml::Value::as_table)
                .map(|stack| Stack {
                    compose: text_of(stack, "compose"),
                    seed: text_of(stack, "seed"),
                    log_services: list_of(stack, "log_services"),
                    images: list_of(stack, "images"),
                    legacy_images: list_of(stack, "legacy_images"),
                    legacy_gate: stack
                        .get("legacy_gate")
                        .and_then(toml::Value::as_str)
                        .map(str::to_owned),
                });
            let uptime = project
                .get("uptime")
                .and_then(toml::Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(toml::Value::as_table)
                .map(|check| Uptime {
                    name: text_of(check, "name"),
                    url: text_of(check, "url"),
                    expect: text_of(check, "expect"),
                })
                .collect();
            let Value::Object(written) = json_of(&toml::Value::Table(project.clone())) else {
                return None;
            };
            Some(Project {
                name: name.clone(),
                repo: text_of(project, "repo"),
                path: text_of(project, "path"),
                base: text_of(project, "base"),
                delivery: match word_in(project, "delivery", DELIVERIES, 0) {
                    0 => Delivery::NoMistakes,
                    _ => Delivery::DirectPr,
                },
                merge_method: match word_in(project, "merge_method", MERGE_METHODS, 0) {
                    0 => MergeMethod::Merge,
                    1 => MergeMethod::Squash,
                    _ => MergeMethod::Rebase,
                },
                required_checks: list_of(project, "required_checks"),
                local_checks: list_of(project, "local_checks"),
                test_commands: if project.contains_key("test_commands") {
                    list_of(project, "test_commands")
                } else {
                    DEFAULT_TEST_COMMANDS
                        .iter()
                        .map(ToString::to_string)
                        .collect()
                },
                changed_tests: project
                    .get("changed_tests")
                    .and_then(toml::Value::as_str)
                    .map(str::to_owned),
                docs_check: project
                    .get("docs_check")
                    .and_then(toml::Value::as_str)
                    .map(str::to_owned),
                branch_ci: project
                    .get("branch_ci")
                    .and_then(toml::Value::as_str)
                    .map(str::to_owned),
                kept_pictures: project
                    .get("kept_pictures")
                    .and_then(toml::Value::as_str)
                    .map(str::to_owned),
                uptime,
                task_dir: text_of(project, "task_dir"),
                docs: list_of(project, "docs"),
                toolkits: list_of(project, "toolkits"),
                visibility: match word_in(project, "visibility", VISIBILITIES, 0) {
                    0 => Visibility::Public,
                    _ => Visibility::Private,
                },
                confine: match word_in(project, "confine", CONFINES, 0) {
                    0 => Confine::Off,
                    _ => Confine::On,
                },
                design_watch: project
                    .get("design_watch")
                    .and_then(toml::Value::as_bool)
                    .unwrap_or(false),
                notes_look: project
                    .get("notes_look")
                    .and_then(toml::Value::as_bool)
                    .unwrap_or(false),
                pool: Pool {
                    provider,
                    lease: pool
                        .get("lease")
                        .and_then(toml::Value::as_str)
                        .map(str::to_owned),
                    give_back: pool
                        .get("return")
                        .and_then(toml::Value::as_str)
                        .map(str::to_owned),
                    slots: list_of(pool, "slots"),
                },
                stack,
                written,
            })
        })
        .collect();
    Registry { projects }
}

fn json_of(value: &toml::Value) -> Value {
    match value {
        toml::Value::String(text) => Value::String(text.clone()),
        toml::Value::Integer(number) => Value::Number(Number::from(*number)),
        toml::Value::Float(number) => Number::from_f64(*number)
            .map_or_else(|| Value::String(number.to_string()), Value::Number),
        toml::Value::Boolean(flag) => Value::Bool(*flag),
        toml::Value::Datetime(when) => Value::String(when.to_string()),
        toml::Value::Array(items) => Value::Array(items.iter().map(json_of).collect()),
        toml::Value::Table(table) => Value::Object(
            table
                .iter()
                .map(|(key, value)| (key.clone(), json_of(value)))
                .collect(),
        ),
    }
}

#[must_use]
pub fn normpath(path: &str) -> String {
    let slashes = path.chars().take_while(|letter| *letter == '/').count();
    let mut parts: Vec<&str> = Vec::new();
    for part in path.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                if parts.last().is_some_and(|last| *last != "..") {
                    parts.pop();
                } else if slashes == 0 {
                    parts.push("..");
                }
            }
            other => parts.push(other),
        }
    }
    let prefix = match slashes {
        0 => "",
        2 => "//",
        _ => "/",
    };
    let joined = format!("{prefix}{}", parts.join("/"));
    if joined.is_empty() {
        ".".to_owned()
    } else {
        joined
    }
}

#[must_use]
pub fn python_json(value: &Value, indent: bool) -> String {
    let mut out = String::new();
    write_json(&mut out, value, indent, 0);
    out
}

fn write_json(out: &mut String, value: &Value, indent: bool, level: usize) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(flag) => out.push_str(if *flag { "true" } else { "false" }),
        Value::Number(number) => out.push_str(&number.to_string()),
        Value::String(text) => write_string(out, text),
        Value::Array(items) if items.is_empty() => out.push_str("[]"),
        Value::Object(map) if map.is_empty() => out.push_str("{}"),
        Value::Array(items) => {
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                separate(out, index, indent, level + 1);
                write_json(out, item, indent, level + 1);
            }
            close(out, ']', indent, level);
        }
        Value::Object(map) => {
            out.push('{');
            for (index, (key, item)) in map.iter().enumerate() {
                separate(out, index, indent, level + 1);
                write_string(out, key);
                out.push_str(": ");
                write_json(out, item, indent, level + 1);
            }
            close(out, '}', indent, level);
        }
    }
}

fn separate(out: &mut String, index: usize, indent: bool, level: usize) {
    if index > 0 {
        out.push_str(if indent { "," } else { ", " });
    }
    if indent {
        out.push('\n');
        out.push_str(&"  ".repeat(level));
    }
}

fn close(out: &mut String, bracket: char, indent: bool, level: usize) {
    if indent {
        out.push('\n');
        out.push_str(&"  ".repeat(level));
    }
    out.push(bracket);
}

fn write_string(out: &mut String, text: &str) {
    out.push('"');
    for letter in text.chars() {
        match letter {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            ' '..='~' => out.push(letter),
            other => {
                let mut units = [0u16; 2];
                for unit in other.encode_utf16(&mut units) {
                    let _written = write!(out, "\\u{unit:04x}");
                }
            }
        }
    }
    out.push('"');
}
