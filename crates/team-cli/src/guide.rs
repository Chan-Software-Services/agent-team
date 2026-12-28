mod parse;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

use clap::Subcommand;
use team_model::error::{Class, Error, FileAction, PlatformReason};
use team_model::guide::{self, AtBase, EDITIONS, Edition, File, LAYOUT, LIST};
use team_platform::Platform;
use team_vcs::vcs::Vcs;
use vcs_github::gh::{GitHub, Settings as GitHubSettings};
use vcs_github::git::SharedPlatform;

use crate::Out;

pub const HELP: &str = "Forms:
team guide check <date> [--root <dir>] [--write]
                    check the edition docs/guide/<date>/ of the checkout at <dir>, the code checkout above TEAM_LIB when it is not given, and print one line a finding, \"<path>:<line>: <kind>: <what>\", on stdout, or, with none, \"team guide: <date> is clean: <n> pages, <m> statements, <k> sources\"
                    A statement is each p, li, dd, figcaption and row with a td inside <main>, unless it only wraps another of these, a lead (<p class=\"lead\">, one a section) or in a <nav>. Each names its source in a <cite> as path:line or path:first-last, read at the commit the pages name in <meta name=\"guide-base\">.
                    The kinds of finding:
                    form       a page that does not parse or has an element with no end tag (no other check reads that page), a file an edition does not hold, no index.html or <main>, a style sheet but guide.css, a script but guide.js, an on* handler, or a guide-base that is missing, not a full sha, unlike another page's or no commit
                    source     a cite that is not path:line or path:first-last, names no file at the commit or lines not in it, or spans more than 30 lines
                    unsourced  a statement with no cite, a second lead in a section, text in no allowed element, or a figure with no figcaption
                    changed    a cite marked data-changed, with the git diff to read
                    uncovered  a part of LAYOUT.md's Layout section that no statement cites, itself or a path under it
                    parts      a parts table that is not what --write makes or is not there, or a bullet of LAYOUT.md in an unknown form
                    link       a link to no page or section of the edition, an id used twice, a <section> with no id, or an address other than this repository's on GitHub
                    outside    something loaded from outside, a data: address, or a page that sends its reader on
                    private    an e-mail address, a run of 17 or more digits, a path under /home/ or /Users/, or a task number but T0
                    --write first fills the parts table of index.html from LAYOUT.md at the commit, then checks, and with no finding writes or renews the edition's line in docs/guide/index.html with the digest of its files; a second run changes no byte. It refuses every edition but the newest, one already on origin/dev, and a docs/guide/index.html with no <ul id=\"editions\">.
It reads the checkout itself, never needs a team home, and writes only with --write.
Exit 0 clean, 1 with findings or refused (no such edition, a --root that is no directory), 2 a malformed command line, 75 when git does not answer, with nothing written.";

#[derive(Debug, Subcommand)]
pub enum Command {
    #[command(
        about = "Check an edition of the guide, and with --write fill its parts table and list it.",
        after_long_help = HELP
    )]
    Check {
        #[arg(
            value_name = "DATE",
            value_parser = date,
            help = "The edition, docs/guide/<DATE>/, as YYYY-MM-DD"
        )]
        date: String,
        #[arg(
            long,
            value_name = "DIR",
            help = "The checkout that holds it, else the code checkout above TEAM_LIB"
        )]
        root: Option<PathBuf>,
        #[arg(long, help = "Fill the parts table and, when clean, list the edition")]
        write: bool,
    },
}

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

enum Stop {
    Refused(String),
    Failed(Error),
}

impl From<Error> for Stop {
    fn from(error: Error) -> Self {
        Self::Failed(error)
    }
}

fn date(word: &str) -> Result<String, &'static str> {
    if is_date(word) {
        Ok(word.to_owned())
    } else {
        Err("an edition's date is YYYY-MM-DD")
    }
}

fn is_date(word: &str) -> bool {
    word.len() == 10
        && word.bytes().enumerate().all(|(index, byte)| match index {
            4 | 7 => byte == b'-',
            _ => byte.is_ascii_digit(),
        })
}

pub fn run(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    command: &Command,
    out: &mut Out<'_>,
) -> u8 {
    let Command::Check { date, root, write } = command;
    let stop = match look(settings, platform, date, root.as_deref(), *write, out) {
        Ok(code) => return code,
        Err(stop) => stop,
    };
    let (text, code) = match stop {
        Stop::Refused(text) => (text, 1),
        Stop::Failed(error) => (error.to_string(), error.exit_code()),
    };
    for line in text.lines() {
        let _ignored = writeln!(out.stderr, "team guide: {line}");
    }
    code
}

fn unavailable(action: FileAction, path: &Path, cause: &dyn std::fmt::Display) -> Error {
    Error::from(PlatformReason::PathUnavailable {
        action,
        path: path.to_path_buf(),
        cause: cause.to_string(),
    })
}

fn say(out: &mut Out<'_>, text: &str) -> Result<(), Error> {
    writeln!(out.stdout, "{text}")
        .map_err(|error| unavailable(FileAction::Append, Path::new("/dev/stdout"), &error))
}

fn read(path: &Path) -> Result<Option<Vec<u8>>, Error> {
    match std::fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(unavailable(FileAction::Read, path, &error)),
    }
}

fn found<T>(answer: Result<T, Error>) -> Result<Option<T>, Error> {
    match answer {
        Ok(found) => Ok(Some(found)),
        Err(error) if error.class == Class::Refused => Ok(None),
        Err(error) => Err(error),
    }
}

fn file(name: &str, bytes: Vec<u8>) -> File {
    File {
        name: name.to_owned(),
        page: guide::is_page(name).then(|| parse::page(&bytes)),
        bytes,
    }
}

struct Checkout<'a> {
    vcs: &'a dyn Vcs,
    root: &'a Path,
}

impl Checkout<'_> {
    fn edition(&self, files: &[String], date: &str) -> Result<Edition, Stop> {
        let directory = format!("{EDITIONS}{date}/");
        let mut held = Vec::new();
        for path in files {
            if let Some(name) = path.strip_prefix(&directory)
                && let Some(bytes) = read(&self.root.join(path))?
            {
                held.push(file(name, bytes));
            }
        }
        if held.is_empty() {
            let directory = self.root.join(directory);
            return Err(Stop::Refused(format!(
                "{} holds no edition",
                directory.display()
            )));
        }
        Ok(Edition {
            date: date.to_owned(),
            files: held,
        })
    }

    fn writable(&self, files: &[String], date: &str) -> Result<String, Stop> {
        let list = read(&self.root.join(LIST))?
            .and_then(|bytes| String::from_utf8(bytes).ok())
            .ok_or_else(|| {
                Stop::Refused(format!(
                    "{LIST} is not there; copy templates/guide/list.html to it"
                ))
            })?;
        let newer = files
            .iter()
            .filter_map(|path| path.strip_prefix(EDITIONS)?.split_once('/'))
            .map(|(directory, _)| directory.to_owned())
            .chain(guide::listed(&list).into_iter().map(|listed| listed.date))
            .find(|other| is_date(other) && other.as_str() > date);
        if let Some(newer) = newer {
            return Err(Stop::Refused(format!(
                "--write takes the newest edition alone, and {newer} is newer than {date}"
            )));
        }
        let merged = format!("{EDITIONS}{date}/index.html");
        let at_dev = self
            .vcs
            .file_at(self.root, "refs/remotes/origin/dev", &merged);
        if found(at_dev)?.is_some() {
            return Err(Stop::Refused(format!(
                "{date} is on origin/dev, and a merged edition is never changed"
            )));
        }
        if guide::with_listed(&list, date, "", "").is_none() {
            return Err(Stop::Refused(format!(
                "{LIST} has no <ul id=\"editions\"> to list it in"
            )));
        }
        Ok(list)
    }

    fn at_base(&self, edition: &Edition) -> Result<Option<AtBase>, Error> {
        let Some(base) = edition.base() else {
            return Ok(None);
        };
        if found(self.vcs.is_ancestor(self.root, &base, &base))?.is_none() {
            return Ok(None);
        }
        let layout = found(self.vcs.file_at(self.root, &base, LAYOUT))?
            .and_then(|bytes| String::from_utf8(bytes).ok());
        let mut lines = BTreeMap::new();
        for path in edition.cited() {
            if let Some(bytes) = found(self.vcs.file_at(self.root, &base, &path))? {
                let ends = bytes.iter().filter(|byte| **byte == b'\n').count();
                let open = bytes.last().is_some_and(|byte| *byte != b'\n');
                lines.insert(path, ends + usize::from(open));
            }
        }
        Ok(Some(AtBase { layout, lines }))
    }
}

fn fill(
    root: &Path,
    platform: &(dyn Platform + Send + Sync),
    edition: &mut Edition,
    layout: &str,
) -> Result<(), Error> {
    let Some(filled) = edition.filled_index(layout) else {
        return Ok(());
    };
    let path = root.join(edition.path("index.html"));
    for held in &mut edition.files {
        if held.name == "index.html" && held.bytes != filled.as_bytes() {
            platform.replace_atomically(&path, filled.as_bytes())?;
            *held = file("index.html", filled.clone().into_bytes());
        }
    }
    Ok(())
}

fn look(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    date: &str,
    root: Option<&Path>,
    write: bool,
    out: &mut Out<'_>,
) -> Result<u8, Stop> {
    let code = crate::check::default_root().ok_or_else(|| {
        unavailable(
            FileAction::Read,
            &crate::ask::lib(),
            &"TEAM_LIB names no directory inside a checkout",
        )
    })?;
    let root = root.unwrap_or(&code);
    if !root.is_dir() {
        return Err(Stop::Refused(format!(
            "{} is not a directory",
            root.display()
        )));
    }
    let home = settings
        .home
        .clone()
        .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
    let platform = platform()?;
    let vcs = GitHub::new(&GitHubSettings::new(&home, &code), platform.clone())?;
    let checkout = Checkout { vcs: &vcs, root };
    let files = vcs.files(root)?;
    let mut edition = checkout.edition(&files, date)?;
    let list = if write {
        Some(checkout.writable(&files, date)?)
    } else {
        None
    };
    let at = checkout.at_base(&edition)?;
    if write && let Some(layout) = at.as_ref().and_then(|at| at.layout.as_deref()) {
        fill(root, platform.as_ref(), &mut edition, layout)?;
    }
    let report = edition.check(at.as_ref());
    for finding in &report.findings {
        say(out, &finding.to_string())?;
    }
    if !report.findings.is_empty() {
        return Ok(1);
    }
    if let (Some(list), Some(base)) = (list, edition.base())
        && let Some(listed) = guide::with_listed(&list, date, &base, &edition.digest())
        && listed != list
    {
        platform.replace_atomically(&root.join(LIST), listed.as_bytes())?;
    }
    say(
        out,
        &format!(
            "team guide: {date} is clean: {} pages, {} statements, {} sources",
            report.pages, report.statements, report.sources
        ),
    )?;
    Ok(0)
}
