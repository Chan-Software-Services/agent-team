use std::error::Error;
use std::io::{ErrorKind, Write};
use std::path::Path;
use std::process::ExitCode;

use clap::{Parser, Subcommand};
use std::fmt::Display;

use comment_check::Listing;

#[derive(Parser)]
#[command(
    name = "comment-check",
    version,
    about = "Holds a repository's comments: its baseline of comment lines, which only goes down, and the width of its `#` comment lines"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    #[command(
        about = "Fail when a file's comment lines differ from its baseline",
        long_about = CHECK_HELP
    )]
    Check {
        #[arg(
            long,
            value_name = "REV",
            help = "Also fail on an entry above the one in the baseline at this commit"
        )]
        base: Option<String>,
    },
    #[command(
        about = "Rewrite the baseline to the current counts, refusing one above what is allowed",
        after_help = WHICH_FILES_ARE_READ
    )]
    Baseline {
        #[arg(
            long,
            value_name = "REV",
            help = "Allow each file its entry at this commit, a renamed file its old path's"
        )]
        base: Option<String>,
        #[arg(
            long,
            conflicts_with = "base",
            help = "Write the first baseline, when there is none"
        )]
        init: bool,
    },
    #[command(
        about = "Print every counted comment with its place",
        after_help = WHICH_FILES_ARE_READ
    )]
    List {
        #[arg(
            help = "Files or directories, from the repository root; with none, every checked file"
        )]
        paths: Vec<String>,
        #[arg(long, help = "Print one JSON object with each comment's whole text")]
        json: bool,
    },
    #[command(
        about = "Fail on a comment line over 100 characters or cut short mid-sentence, in the paths [width] names",
        long_about = WIDTH_HELP
    )]
    Width {
        #[arg(
            conflicts_with = "staged",
            help = "Files or directories, from the repository root; with none, every covered file"
        )]
        paths: Vec<String>,
        #[arg(
            long,
            help = "Judge the index's copy of each covered file it adds or changes, whatever the working tree holds"
        )]
        staged: bool,
        #[arg(
            long,
            value_name = "REV",
            help = "Also refuse a file the [width] table at this commit covers and this one does not"
        )]
        base: Option<String>,
        #[arg(
            long,
            conflicts_with_all = ["staged", "base"],
            help = "Rewrap in place the runs with findings that can be rewrapped, then print what is left"
        )]
        fix: bool,
    },
}

const CHECK_HELP: &str = r"Fail when a file's comment lines differ from its baseline

A file is read when include names it and exclude does not, and it is Rust (.rs), Python (.py, .pyi),
TypeScript (.ts, .mts, .cts, .tsx), JavaScript (.js, .mjs, .cjs, .jsx), CSS (.css), Vue (.vue) or
shell.
A shell file is one named .sh or .bash, or one with no extension whose #! line names sh or bash.
A .bats file is not one.

In a shell file a comment is what bash reads as one, a comment after code included: never a # in a
string, a word or an expansion.
None is counted in a here-document's body, not one in a $( ) or backticks there, which bash runs.
Exempt there are the #! line, the license header (the file's first comment, with no code before it,
naming an SPDX license or starting with Copyright) and a ShellCheck directive (shellcheck and then
disable=, enable=, source=, source-path=, shell=, external-sources= or extended-analysis=), any
words after the directive on its line included.

In any language a file with @generated or DO NOT EDIT in a comment of its first five lines is
skipped.
A file that cannot be read fails the check by name, a shell file with a quote, a parenthesis, a
here-document or a case left open among them.
Some bash is refused too: a ${ command; }, a here-document's word with an unquoted $( or backtick,
a ${ } that holds a blank or an operator or a $' ' that holds a backslash, a here-document whose
substitution, a $( ), a <( ), a >( ) or backticks, closes before its body, and an esac after a | in
a case pattern with no ( before it.
So are backticks that hold a backslash, and those whose first closing backtick is in a quote or a
here-document's body: write $( ) in place of the backticks.
So is a substitution between single quotes, or a $' ' escape that can write one, in arithmetic, a
subscript or a ${ } that takes no pattern, where bash may run it.
Rewrite the line it names, or name the file in exclude.";

const WHICH_FILES_ARE_READ: &str = "comment-check check --help says which files are read and which comments of a shell file are exempt.";

const WIDTH_HELP: &str = r"Fail on a comment line over 100 characters or cut short mid-sentence, in the paths the [width]
table of comment-check.toml names.

A comment line is a line of a shell, Python, jq or awk file whose first non-blank characters are
`#` and then a blank or the line's end.
A shebang is none, a shell file's heredoc bodies are data, and a Python file's comment lines are
the grammar's, a trailing comment after code not judged.
The module docstring of a Python file is judged line by line as a comment line, its lines read
under the indent its body shares, so that a line indented deeper is a usage line.

A line is wide when it holds more than 100 characters in more than one word.
A line is cut short mid-sentence when its run goes on and the next line's first word would fit
on it within 94 characters.

A run is the consecutive comment lines with one prefix.
It breaks before an empty, indented or list-item line and before a line that stands alone, and
after a line that ends in `.`, `:`, `;`, `?` or `!` and after one that stands alone.
A line stands alone when it starts a directive (shellcheck, bats, zizmor:, type: ignore, pylint:,
fmt:, vim:, pragma:, noqa), is shaped like code (`$(`, `${`, a backtick, ` && `, ` || `, ` | `,
`=` right after a word, or a trailing backslash) or is a heading rule (three of one of `-=#*~_`
at its start or end).
A line starting with an uppercase letter breaks a run only after a line that is short of the bound
and ends in no open word (a, the, of, to, with, and, or, ...).

A finding names the file, the line and the way to fix it: comment-check width --fix <file> rewraps
a run of plain prose whose rewrap leaves no line standing alone, starting as a list item or flagged,
and no last line that ends mid-sentence with room for the first word of a line that stands alone
right after it under the same prefix.
Any other run (one with an indented, list, directive, code-shaped, heading or docstring line among
them) is rewrapped by hand.
--fix [<path>...] fills each run of the first kind that holds a finding, greedily to at most
100 characters under its prefix (a longer word stays alone on its line), changing no word and no
other line, then prints what is left; it takes neither --staged nor --base.

Exit 0 with no finding, 1 with any, 2 when it cannot run, as with no [width] table.";

fn main() -> ExitCode {
    run(Cli::parse().command).unwrap_or_else(|error| {
        let _ = writeln!(std::io::stderr(), "comment-check: {error}");
        ExitCode::from(2)
    })
}

fn run(command: Command) -> Result<ExitCode, Box<dyn Error>> {
    let here = Path::new(".");
    let violations = match command {
        Command::Check { base } => comment_check::check(here, base.as_deref())?,
        Command::Baseline { init: true, .. } => comment_check::first_baseline(here)?,
        Command::Baseline { base, init: false } => {
            comment_check::lower_baseline(here, base.as_deref())?
        }
        Command::List { paths, json } => return print(&comment_check::list(here, &paths)?, json),
        Command::Width {
            paths,
            staged,
            base,
            fix,
        } => {
            let findings = if fix {
                comment_check::fix_width(here, &paths)?
            } else {
                comment_check::width(here, &paths, staged, base.as_deref())?
            };
            return Ok(report(std::io::stdout().lock(), &findings));
        }
    };
    Ok(report(std::io::stdout().lock(), &violations))
}

fn print(listing: &Listing, json: bool) -> Result<ExitCode, Box<dyn Error>> {
    let text = if json {
        listing.to_json()?
    } else {
        listing.to_string()
    };
    if let Err(why) = std::io::stdout().lock().write_all(text.as_bytes())
        && why.kind() != ErrorKind::BrokenPipe
    {
        return Err(format!("cannot print: {why}").into());
    }
    Ok(report(std::io::stderr().lock(), listing.unreadable()))
}

fn report(mut to: impl Write, violations: &[impl Display]) -> ExitCode {
    for violation in violations {
        if writeln!(to, "{violation}").is_err() {
            break;
        }
    }
    if violations.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    }
}
