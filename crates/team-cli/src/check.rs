use std::ffi::OsString;
use std::path::{Path, PathBuf};

use team_model::check::{self, Problem, Tree};
use team_model::error::{Error, PlatformReason};
use team_model::rules::{self, Rule};
use team_vcs::vcs::Vcs;
use vcs_github::gh::{GitHub, Settings as GitHubSettings};
use vcs_github::git::SharedPlatform;

use crate::Out;

const USAGE: &str = "usage: team check [--root <dir>] [--rule <id>]";

pub const HELP: &str = "Forms:
team check [--root <dir>] [--rule <id>]
                    check the rule registry (crates/team-model/rules/) against the checkout at <dir>, the code checkout above TEAM_LIB when it is not given, and print one line a problem, \"<path>:<line>: <rule id>: <problem>\", on stdout:
                    a rule whose home, a table of team-model with a row carrying its id or a symbol of a file, does not exist; a rule whose test, a file and the name of a test in it, does not exist; a row of a table whose id names no rule; an [R:<id>] citation, in any Markdown file the checkout lists, that names no rule; and a line that begins with [R:<id>] and does not say the rule's sentence after it
                    A citation inside a fenced block or a code span is an example and is not read. The checkout's files are what git lists, tracked and untracked but not ignored.
                    A symbol is found in a Rust or Python file by comment-check's resolver, and in other files by a line form: a bash function \"<name>()\", a jq \"def <name>\" and a bats test's @test \"<name>\".
                    --rule <id> prints that rule, its sentence, its home and its test, and checks it alone.
It needs no team home and writes nothing.
Exit 0 clean, 1 with problems (or a --root that is no directory, or git refusing the listing), 2 a malformed command line or a --rule that names no rule, 75 when git does not answer.";

#[derive(Debug, Default)]
pub struct Settings {
    pub home: Option<PathBuf>,
}

impl Settings {
    #[must_use]
    pub fn from_process() -> Self {
        Self {
            home: std::env::var_os("HOME")
                .filter(|home| !home.is_empty())
                .map(PathBuf::from),
        }
    }
}

struct Asked {
    root: Option<PathBuf>,
    rule: Option<String>,
}

fn asked(words: &[String]) -> Option<Asked> {
    let mut asked = Asked {
        root: None,
        rule: None,
    };
    let mut rest = words.iter();
    while let Some(word) = rest.next() {
        let value = rest.next()?;
        match word.as_str() {
            "--root" if asked.root.is_none() && !value.is_empty() => {
                asked.root = Some(PathBuf::from(value));
            }
            "--rule" if asked.rule.is_none() && !value.is_empty() => {
                asked.rule = Some(value.clone());
            }
            _ => return None,
        }
    }
    Some(asked)
}

fn default_root() -> Option<PathBuf> {
    let lib = crate::ask::lib();
    Some(lib.parent()?.parent()?.to_path_buf())
}

struct Checkout {
    root: PathBuf,
    files: Vec<String>,
}

impl Tree for Checkout {
    fn files(&self) -> Vec<String> {
        self.files.clone()
    }

    fn text(&self, path: &str) -> Option<String> {
        std::fs::read_to_string(self.root.join(path)).ok()
    }

    fn has_symbol(&self, path: &str, symbol: &str) -> bool {
        match Path::new(path)
            .extension()
            .and_then(|ending| ending.to_str())
        {
            Some("rs" | "py") => {
                comment_check::resolve(&self.root, &format!("{path}#{symbol}")).is_ok()
            }
            Some("bats") => self.lines_hold(path, |line| bats_test(line, symbol)),
            Some("jq") => self.lines_hold(path, |line| jq_def(line, symbol)),
            _ => self.lines_hold(path, |line| bash_function(line, symbol)),
        }
    }
}

impl Checkout {
    fn lines_hold(&self, path: &str, holds: impl Fn(&str) -> bool) -> bool {
        self.text(path).is_some_and(|text| text.lines().any(holds))
    }
}

fn bash_function(line: &str, name: &str) -> bool {
    let line = line.trim_start();
    let line = line.strip_prefix("function ").map_or(line, str::trim_start);
    line.strip_prefix(name)
        .is_some_and(|rest| rest.trim_start().starts_with("()"))
}

fn jq_def(line: &str, name: &str) -> bool {
    let mut rest = line;
    while let Some(at) = rest.find("def ") {
        let before = rest[..at].chars().next_back();
        let after = &rest[at + 4..];
        if before.is_none_or(|letter| matches!(letter, ' ' | '\t' | ';' | '|' | '(' | '{'))
            && let Some(tail) = after.trim_start().strip_prefix(name)
            && tail.starts_with([':', '('])
        {
            return true;
        }
        rest = after;
    }
    false
}

fn bats_test(line: &str, name: &str) -> bool {
    let Some(rest) = line.trim_start().strip_prefix("@test ") else {
        return false;
    };
    let rest = rest.trim_start();
    ['"', '\''].iter().any(|quote| {
        rest.strip_prefix(*quote)
            .and_then(|inside| inside.strip_prefix(name))
            .is_some_and(|after| after.starts_with(*quote))
    })
}

fn say(out: &mut Out<'_>, text: &str) -> Result<(), Error> {
    writeln!(out.stdout, "{text}").map_err(|error| {
        Error::from(PlatformReason::PathUnavailable {
            action: team_model::error::FileAction::Append,
            path: PathBuf::from("/dev/stdout"),
            cause: error.to_string(),
        })
    })
}

fn refuse(error: &Error, out: &mut Out<'_>) -> u8 {
    for line in error.to_string().lines() {
        let _ignored = writeln!(out.stderr, "team check: {line}");
    }
    error.exit_code()
}

fn rule_text(rule: &Rule) -> String {
    format!(
        "{}: {}\n  home: {}\n  test: {} of {}",
        rule.id, rule.sentence, rule.home, rule.test.name, rule.test.file
    )
}

pub fn run(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    words: &[OsString],
    out: &mut Out<'_>,
) -> u8 {
    let words: Vec<String> = words
        .iter()
        .map(|word| word.to_string_lossy().into_owned())
        .collect();
    let Some(asked) = asked(&words) else {
        let _ignored = writeln!(out.stderr, "team check: {USAGE}");
        return 2;
    };
    match look(settings, platform, &asked, out) {
        Ok(code) => code,
        Err(error) => refuse(&error, out),
    }
}

fn look(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    asked: &Asked,
    out: &mut Out<'_>,
) -> Result<u8, Error> {
    let registry = match rules::all() {
        Ok(registry) => registry,
        Err(problems) => {
            for problem in problems {
                say(out, &problem.to_string())?;
            }
            return Ok(1);
        }
    };
    let chosen = match &asked.rule {
        None => None,
        Some(id) => {
            let Some(rule) = registry.iter().find(|rule| rule.id == *id) else {
                let _ignored = writeln!(out.stderr, "team check: no rule {id}");
                return Ok(2);
            };
            Some(rule)
        }
    };
    let root = match &asked.root {
        Some(root) => root.clone(),
        None => default_root().ok_or_else(|| {
            Error::from(PlatformReason::PathUnavailable {
                action: team_model::error::FileAction::Read,
                path: crate::ask::lib(),
                cause: "TEAM_LIB names no directory inside a checkout".to_owned(),
            })
        })?,
    };
    if !root.is_dir() {
        let _ignored = writeln!(
            out.stderr,
            "team check: {} is not a directory",
            root.display()
        );
        return Ok(1);
    }
    let home = settings
        .home
        .clone()
        .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
    let vcs = GitHub::new(&GitHubSettings::new(&home, &root), platform()?)?;
    let tree = Checkout {
        files: vcs.files(&root)?,
        root,
    };
    let rows = rules::rows();
    if let Some(rule) = chosen {
        say(out, &rule_text(rule))?;
    }
    let found: Vec<Problem> = match chosen {
        Some(rule) => check::problems_of_rule(registry, &rows, &tree, &rule.id),
        None => check::problems(registry, &rows, &tree),
    };
    for problem in &found {
        say(out, &problem.to_string())?;
    }
    Ok(u8::from(!found.is_empty()))
}

#[cfg(test)]
mod tests;
