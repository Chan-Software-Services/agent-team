use std::ffi::OsString;
use std::io::Write;

use clap::{Arg, ArgAction, Command};
use serde_json::{Map, Value};

const MALFORMED: u8 = 2;
const UNWRITABLE: u8 = 75;

const HELP_FLAG: &str = "-h, --help[=brief|full] [--json]";
const HELP_TEXT: &str = "Print this help at brief or full detail, as one JSON object with --json";

const EXIT_CODES: &str = "Exit codes:
  0   it did what was asked
  1   refused: the request breaks a rule, and asking again will not help
  2   the command line is malformed
  70  a bug in the agent team's code
  75  a conflict, or something it needs is unavailable: try again later
";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Detail {
    Brief,
    Full,
}

impl Detail {
    #[must_use]
    pub fn name(self) -> &'static str {
        match self {
            Detail::Brief => "brief",
            Detail::Full => "full",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub path: Vec<String>,
    pub detail: Detail,
    pub json: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Asked {
    Nothing,
    Help(Request),
    UnknownLevel { path: Vec<String>, level: String },
}

#[must_use]
pub fn without_clap_help(command: Command) -> Command {
    command
        .disable_help_flag(true)
        .disable_help_subcommand(true)
        .mut_subcommands(without_clap_help)
}

#[must_use]
pub fn asked(root: &Command, args: &[OsString]) -> Asked {
    let mut current = root;
    let mut path = vec![root.get_name().to_owned()];
    let mut detail = None;
    let mut unknown = None;
    let mut json = false;
    for arg in args.iter().skip(1).map(|arg| arg.to_string_lossy()) {
        match arg.as_ref() {
            "--" => break,
            "-h" | "--help" | "--help=brief" => detail = Some(Detail::Brief),
            "--help=full" => detail = Some(Detail::Full),
            "--json" => json = true,
            word => {
                if let Some(level) = word.strip_prefix("--help=") {
                    unknown = Some(level.to_owned());
                } else if !word.starts_with('-') && current.has_subcommands() {
                    let Some(sub) = current.find_subcommand(word) else {
                        return Asked::Nothing;
                    };
                    current = sub;
                    path.push(sub.get_name().to_owned());
                }
            }
        }
    }
    match (unknown, detail) {
        (Some(level), _) => Asked::UnknownLevel { path, level },
        (None, Some(detail)) => Asked::Help(Request { path, detail, json }),
        (None, None) => Asked::Nothing,
    }
}

pub fn answer(
    root: &Command,
    args: &[OsString],
    stdout: &mut dyn Write,
    stderr: &mut dyn Write,
) -> Option<u8> {
    match asked(root, args) {
        Asked::Nothing => None,
        Asked::Help(request) => Some(
            stdout
                .write_all(render(root, &request).as_bytes())
                .map_or(UNWRITABLE, |()| 0),
        ),
        Asked::UnknownLevel { path, level } => {
            let _ignored = writeln!(
                stderr,
                "{}: --help={level} is not a help level: give --help, --help=brief or --help=full",
                path.join(" ")
            );
            Some(MALFORMED)
        }
    }
}

#[must_use]
pub fn render(root: &Command, request: &Request) -> String {
    let command = command_at(root, &request.path);
    let words = request.path.join(" ");
    let summary = summary(command);
    let usage = usage(&words, command);
    let added = (request.detail == Detail::Full).then(|| full_text(command));
    if request.json {
        let mut object = Map::new();
        object.insert("command".to_owned(), Value::from(words));
        object.insert("detail".to_owned(), Value::from(request.detail.name()));
        object.insert("summary".to_owned(), Value::from(summary));
        object.insert("usage".to_owned(), Value::from(usage));
        if let Some(text) = added {
            object.insert("text".to_owned(), Value::from(text));
        }
        return format!("{}\n", Value::Object(object));
    }
    let mut text = format!("{summary}\n\nUsage:\n");
    for line in &usage {
        text.push_str(&format!("  {line}\n"));
    }
    text.push('\n');
    match added {
        Some(added) => text.push_str(&added),
        None => text.push_str(&format!("Full help: {words} --help=full\n")),
    }
    text
}

#[must_use]
pub fn paths(root: &Command) -> Vec<Vec<String>> {
    let mut found = Vec::new();
    walk(root, &mut Vec::new(), &mut |path, _| {
        found.push(path.to_vec())
    });
    found
}

#[must_use]
pub fn gaps(root: &Command) -> Vec<String> {
    let mut found = Vec::new();
    walk(root, &mut Vec::new(), &mut |path, command| {
        let words = path.join(" ");
        let about = command.get_about().map(ToString::to_string);
        match about.as_deref().map(str::trim) {
            None | Some("") => found.push(format!("{words}: it has no summary")),
            Some(about) if about.contains('\n') => {
                found.push(format!("{words}: its summary is not one line"));
            }
            Some(_) => {}
        }
        for arg in shown(command) {
            if arg.get_help().is_none() {
                found.push(format!("{words}: {} has no help", label(arg)));
            }
        }
        if !command.has_subcommands() && command.get_after_long_help().is_none() {
            found.push(format!(
                "{words}: it does not say what it reads, writes and refuses"
            ));
        }
    });
    found
}

fn walk<'c>(
    command: &'c Command,
    path: &mut Vec<String>,
    visit: &mut dyn FnMut(&[String], &'c Command),
) {
    path.push(command.get_name().to_owned());
    visit(path, command);
    for sub in command.get_subcommands().filter(|sub| !sub.is_hide_set()) {
        walk(sub, path, visit);
    }
    path.pop();
}

fn command_at<'c>(root: &'c Command, path: &[String]) -> &'c Command {
    path.iter()
        .skip(1)
        .try_fold(root, |command, word| command.find_subcommand(word))
        .unwrap_or(root)
}

fn summary(command: &Command) -> String {
    command
        .get_about()
        .map(|about| about.to_string().trim().to_owned())
        .unwrap_or_default()
}

fn shown(command: &Command) -> impl Iterator<Item = &Arg> {
    command.get_arguments().filter(|arg| !arg.is_hide_set())
}

fn value_name(arg: &Arg) -> String {
    arg.get_value_names()
        .and_then(|names| names.first())
        .map_or_else(|| arg.get_id().as_str().to_uppercase(), ToString::to_string)
}

fn takes_no_value(arg: &Arg) -> bool {
    matches!(
        arg.get_action(),
        ArgAction::SetTrue
            | ArgAction::SetFalse
            | ArgAction::Count
            | ArgAction::Help
            | ArgAction::HelpShort
            | ArgAction::HelpLong
            | ArgAction::Version
    )
}

fn label(arg: &Arg) -> String {
    if arg.is_positional() {
        return format!("<{}>", value_name(arg));
    }
    let flag = arg.get_long().map_or_else(
        || format!("-{}", arg.get_short().unwrap_or('?')),
        |long| format!("--{long}"),
    );
    if takes_no_value(arg) {
        flag
    } else {
        format!("{flag} <{}>", value_name(arg))
    }
}

fn form(arg: &Arg) -> String {
    let shown = if arg.is_positional() && !arg.is_required_set() {
        format!("[{}]", value_name(arg))
    } else if arg.is_required_set() {
        label(arg)
    } else {
        format!("[{}]", label(arg))
    };
    if matches!(arg.get_action(), ArgAction::Append) {
        format!("{shown}...")
    } else {
        shown
    }
}

fn call(words: &str, command: &Command) -> String {
    let options = shown(command).filter(|arg| !arg.is_positional());
    let positionals = shown(command).filter(|arg| arg.is_positional());
    options
        .chain(positionals)
        .fold(words.to_owned(), |line, arg| {
            format!("{line} {}", form(arg))
        })
}

fn positionals(words: &str, command: &Command) -> String {
    shown(command)
        .filter(|arg| arg.is_positional())
        .fold(words.to_owned(), |line, arg| {
            format!("{line} {}", form(arg))
        })
}

fn usage(words: &str, command: &Command) -> Vec<String> {
    if !command.has_subcommands() {
        return vec![call(words, command)];
    }
    let words = positionals(words, command);
    command
        .get_subcommands()
        .filter(|sub| !sub.is_hide_set())
        .map(|sub| {
            let words = format!("{words} {}", sub.get_name());
            if sub.has_subcommands() {
                format!("{} <command>", positionals(&words, sub))
            } else {
                call(&words, sub)
            }
        })
        .collect()
}

fn table(rows: &[(String, String)]) -> String {
    let width = rows.iter().map(|(left, _)| left.len()).max().unwrap_or(0);
    rows.iter()
        .map(|(left, right)| format!("  {left:width$}  {right}\n"))
        .collect()
}

fn full_text(command: &Command) -> String {
    let mut text = String::new();
    if command.has_subcommands() {
        let rows: Vec<(String, String)> = command
            .get_subcommands()
            .filter(|sub| !sub.is_hide_set())
            .map(|sub| (sub.get_name().to_owned(), summary(sub)))
            .collect();
        text.push_str(&format!("Commands:\n{}\n", table(&rows)));
    }
    let rows: Vec<(String, String)> = shown(command)
        .map(|arg| {
            let help = arg.get_help().map(ToString::to_string).unwrap_or_default();
            (label(arg), help)
        })
        .collect();
    let width = rows.iter().map(|(left, _)| left.len()).max().unwrap_or(0);
    text.push_str("Flags:\n");
    text.push_str(&table(&rows));
    text.push_str(&format!("  {HELP_FLAG}\n  {:width$}  {HELP_TEXT}\n\n", ""));
    text.push_str(EXIT_CODES);
    if let Some(after) = command.get_after_long_help() {
        text.push_str(&format!("\n{}\n", after.to_string().trim_end()));
    }
    text
}
