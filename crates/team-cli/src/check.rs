use std::ffi::OsString;
use std::path::{Path, PathBuf};

use team_model::check::doc::DOC;
use team_model::check::{self, Problem, Tree, tables};
use team_model::error::{Error, PlatformReason};
use team_model::rules::{self, Rule};
use team_platform::Platform;
use team_vcs::vcs::Vcs;
use vcs_github::gh::{GitHub, Settings as GitHubSettings};
use vcs_github::git::SharedPlatform;

use crate::Out;

const USAGE: &str = "usage: team check [--root <dir>] [--rule <id> | --write]";

pub const HELP: &str = "Forms:
team check [--root <dir>] [--rule <id> | --write]
                    check the rule registry (crates/team-model/rules/) against the checkout at <dir>, the code checkout above TEAM_LIB when it is not given, and print one line a problem, \"<path>:<line>: <rule id>: <problem>\", on stdout:
                    a rule whose home, a table of team-model with a row carrying its id or a symbol of a file, does not exist; a rule whose test, a file and the name of a test in it, does not exist; a row of a table whose id names no rule; an [R:<id>] citation, in any Markdown file the checkout lists, that names no rule; and a line that begins with [R:<id>] and does not say the rule's sentence after it
                    A citation inside a fenced block that stands alone or in a list item, or inside a code span that closes on its line, is an example and is not read. The checkout's files are what git lists, tracked and untracked but not ignored.
                    A symbol is found in a Rust or Python file by comment-check's resolver, and in a shell script (a .sh or .bash file, or a file with no extension whose #! line names bash or sh), a jq file and a bats file by a line form: a bash function \"<name>()\", a jq \"def <name>\" and a bats test's @test \"<name>\"; no other file defines one.
                    The doc's tables are held too: docs/rust-core.md's port-map-kinds Kind and Writers the contract allows cells and its machines table's Machine and States cells for each machine team-model holds are the ones the event enum, the contract and the machines give, each path of the three script and library tables is in the checkout, each file under bin/ but bin/lib/vendor/ has a row or is under a directory's row, each path of a records row of the code is in the checkout, and a kind of port-map-new-kinds the enum has is in a row whose Step cell says in parentheses what is still to build. A Writers the contract allows or States cell that differs is named with \"run team check --write\".
                    --rule <id> prints that rule, its sentence, its home and its test, and checks it alone.
                    --write first rewrites the generated cells of docs/rust-core.md, those cells alone, by one atomic replace of the file, and prints \"team check: wrote docs/rust-core.md\" when it changed; a second run leaves the bytes as they are. It then checks as above, so a problem it cannot write (a kind with no row, rows out of order) is still named. It takes no --rule.
It never needs a team home, and writes only with --write.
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
    write: bool,
}

fn asked(words: &[String]) -> Option<Asked> {
    let mut asked = Asked {
        root: None,
        rule: None,
        write: false,
    };
    let mut rest = words.iter();
    while let Some(word) = rest.next() {
        if word == "--write" && !asked.write {
            asked.write = true;
            continue;
        }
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
    (!(asked.write && asked.rule.is_some())).then_some(asked)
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
            Some("sh" | "bash") => self.lines_hold(path, |line| bash_function(line, symbol)),
            None => self.text(path).is_some_and(|text| {
                shell_script(&text) && text.lines().any(|line| bash_function(line, symbol))
            }),
            Some(_) => false,
        }
    }
}

impl Checkout {
    fn lines_hold(&self, path: &str, holds: impl Fn(&str) -> bool) -> bool {
        self.text(path).is_some_and(|text| text.lines().any(holds))
    }
}

fn shell_script(text: &str) -> bool {
    text.lines()
        .next()
        .and_then(|first| first.strip_prefix("#!"))
        .is_some_and(|command| {
            command
                .split_whitespace()
                .any(|word| matches!(word.rsplit('/').next(), Some("bash" | "sh")))
        })
}

fn bash_function(line: &str, name: &str) -> bool {
    let line = line.trim_start();
    let line = line.strip_prefix("function ").map_or(line, str::trim_start);
    line.strip_prefix(name)
        .is_some_and(|rest| rest.trim_start().starts_with("()"))
}

fn jq_def(line: &str, name: &str) -> bool {
    let mut rest = line;
    while let Some((ahead, after)) = rest.split_once("def ") {
        let before = ahead.chars().next_back();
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

fn write_generated(
    tree: &Checkout,
    platform: &(dyn Platform + Send + Sync),
    out: &mut Out<'_>,
) -> Result<(), Error> {
    let Some(text) = tree.text(DOC) else {
        return Ok(());
    };
    let rewritten = tables::written(&tables::Source::real(), &text);
    if rewritten == text {
        return Ok(());
    }
    platform.replace_atomically(&tree.root.join(DOC), rewritten.as_bytes())?;
    let _ignored = writeln!(out.stderr, "team check: wrote {DOC}");
    Ok(())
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
    let code = default_root().ok_or_else(|| {
        Error::from(PlatformReason::PathUnavailable {
            action: team_model::error::FileAction::Read,
            path: crate::ask::lib(),
            cause: "TEAM_LIB names no directory inside a checkout".to_owned(),
        })
    })?;
    let root = asked.root.clone().unwrap_or_else(|| code.clone());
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
    let platform = platform()?;
    let vcs = GitHub::new(&GitHubSettings::new(&home, &code), platform.clone())?;
    let tree = Checkout {
        files: vcs.files(&root)?,
        root,
    };
    if asked.write {
        write_generated(&tree, platform.as_ref(), out)?;
    }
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
