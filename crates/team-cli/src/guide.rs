mod parse;

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};

use clap::Subcommand;
use jiff::civil::Date;
use team_model::error::{Class, Error, FileAction, PlatformReason};
use team_model::guide::{
    self, AtBase, Carried, EDITIONS, Edition, File, INDEX, LAYOUT, LIST, Versions,
};
use team_platform::Platform;
use team_vcs::vcs::Vcs;
use vcs_github::gh::{GitHub, Settings as GitHubSettings};
use vcs_github::git::SharedPlatform;

use crate::Out;
use crate::check::say;

const SKELETON: &str = "templates/guide/";
const SKELETON_DATE: &str = "EDITION-DATE";
const SKELETON_FILES: [(&str, &str); 4] = [
    ("index.html", INDEX),
    ("chapter.html", "01-chapter.html"),
    ("guide.css", "guide.css"),
    ("guide.js", "guide.js"),
];
const SKELETON_LIST: &str = "list.html";
const IGNORE: &str = ".ignore";
const IGNORE_ALL: &[u8] = b"*\n";

pub const HELP: &str = "Forms:
team guide check <date> [--root <dir>] [--write]
                    check the edition docs/guide/<date>/ of the checkout at <dir>, the code checkout above TEAM_LIB when it is not given, and print one line a finding, \"<path>:<line>: <kind>: <what>\", on stdout, or, with none, \"team guide: <date> is clean: <n> pages, <m> statements, <k> sources\"
                    A statement is each p, li, dd, figcaption and row with a td inside <main>, unless it only wraps another of these, a lead (<p class=\"lead\">, one a section), in a <nav> or in the parts table of index.html. Each names its source in a <cite> as path:line or path:first-last, read at the commit the pages name in <meta name=\"guide-base\">.
                    The kinds of finding:
                    form       a page that does not parse or has an element with no end tag (no other check reads that page), a file an edition does not hold, an entry that is not a regular file, no index.html or <main>, a style sheet but guide.css, a script but guide.js, an on* handler, or a guide-base that is missing, not a full sha, unlike another page's or no commit
                    source     a cite that is not path:line or path:first-last, names no file at the commit or lines not in it, or spans more than 30 lines
                    unsourced  a statement with no cite, a second lead in a section, text in no allowed element, or a figure with no figcaption
                    changed    a cite marked data-changed, with the git diff to read
                    uncovered  a part of LAYOUT.md's Layout section, but one under tests/ or with a <placeholder> in its path, that no statement cites, itself or a path under it
                    parts      a parts table that is not what --write makes or is not there, or a bullet of LAYOUT.md in an unknown form
                    link       a link to no page or section of the edition, an id used twice, a <section> with no id, or an address other than this repository's on GitHub
                    outside    something loaded from outside, a data: address, or a page that sends its reader on
                    private    an e-mail address, a run of 17 or more digits, a path under /home/ or /Users/, or a task number but T0 (not looked for in the parts table or a drawing's path)
                    --write first fills the parts table of index.html from LAYOUT.md at the commit, then checks, and with no finding writes or renews the edition's line in docs/guide/index.html with the digest of its files; a second run changes no byte. It refuses every edition but the newest, one already on origin/dev, and a docs/guide/index.html with no <ul id=\"editions\">.
team guide new <date> --at <sha> [--root <dir>]
                    start docs/guide/<date>/ of the same checkout from the newest edition, its cites carried over to the commit <sha>, or, with no edition yet, from templates/guide/ (chapter.html as 01-chapter.html), with docs/guide/index.html and docs/guide/.ignore
                    Each page's guide-base becomes <sha> and the date and commit its header shows become the new ones. A cite whose lines stand at the same place is kept, one whose lines stand in exactly one other place has its numbers rewritten, and any other (the lines changed or stand twice, the file is gone) gets data-changed=\"<the old commit>\", which check names. The parts table is left as it is, for check --write to make anew.
                    It prints, for each page, how many cites were kept, moved and have changed, then the check to run next. The edition is built in docs/guide/.new-<date> and renamed into place last, so a run that dies leaves no edition; a second run replaces what it left.
                    It refuses, changing no file: a date that has an edition or is not later than the newest; a --at that is not the checkout's HEAD or not on origin/dev; a newest edition that docs/guide/index.html does not list, that differs from its digest there or whose guide-base is no commit of this checkout; and, with no edition yet, a file of templates/guide/ that is not there. A date that is no real day written YYYY-MM-DD, or a --at that is not 40 hex digits, is a malformed command line.
Both read the checkout itself and never need a team home; check writes only with --write.
Exit 0 done or clean, 1 with findings or refused (no such edition, a --root that is no directory, what new refuses), 2 a malformed command line, 75 when git does not answer, with nothing written.";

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
    #[command(
        about = "Start the edition of a date from the newest one, or from the skeleton when there is none.",
        after_long_help = HELP
    )]
    New {
        #[arg(value_parser = date, help = "The new edition's date, YYYY-MM-DD")]
        date: String,
        #[arg(
            long,
            value_name = "SHA",
            value_parser = sha,
            help = "The full sha the edition is written at"
        )]
        at: String,
        #[arg(
            long,
            value_name = "DIR",
            help = "The checkout, the code checkout above TEAM_LIB when not given"
        )]
        root: Option<PathBuf>,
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

fn sha(word: &str) -> Result<String, &'static str> {
    if guide::is_commit(word) {
        Ok(word.to_ascii_lowercase())
    } else {
        Err("--at takes a full sha, 40 hex digits")
    }
}

fn is_date(word: &str) -> bool {
    word.parse::<Date>()
        .is_ok_and(|date| date.to_string() == word)
}

pub fn run(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    command: &Command,
    out: &mut Out<'_>,
) -> u8 {
    let done = match command {
        Command::Check { date, root, write } => open(settings, platform, root.as_deref())
            .and_then(|opened| look(&opened, date, *write, out)),
        Command::New { date, at, root } => open(settings, platform, root.as_deref())
            .and_then(|opened| start(&opened, date, at, root.as_deref(), out)),
    };
    let stop = match done {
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

fn utf8(bytes: Option<Vec<u8>>) -> Option<String> {
    bytes.and_then(|bytes| String::from_utf8(bytes).ok())
}

fn no_list() -> Stop {
    Stop::Refused(format!(
        "{LIST} is not there; copy templates/guide/{SKELETON_LIST} to it"
    ))
}

fn editions(files: &[String], list: &str) -> BTreeSet<String> {
    files
        .iter()
        .filter_map(|path| path.strip_prefix(EDITIONS)?.split_once('/'))
        .map(|(directory, _)| directory.to_owned())
        .chain(guide::listed(list).into_iter().map(|listed| listed.date))
        .filter(|date| is_date(date))
        .collect()
}

struct Checkout<'a> {
    vcs: &'a dyn Vcs,
    root: &'a Path,
}

impl Checkout<'_> {
    fn edition(&self, files: &[String], date: &str) -> Result<Edition, Stop> {
        let directory = format!("{EDITIONS}{date}/");
        let mut held = Vec::new();
        let mut irregular = Vec::new();
        for path in files {
            let Some(name) = path.strip_prefix(&directory) else {
                continue;
            };
            let at = self.root.join(path);
            if crate::check::irregular(&at) {
                irregular.push(name.to_owned());
            } else if let Some(bytes) = read(&at)? {
                held.push(file(name, bytes));
            }
        }
        if held.is_empty() && irregular.is_empty() {
            let directory = self.root.join(directory);
            return Err(Stop::Refused(format!(
                "{} holds no edition",
                directory.display()
            )));
        }
        Ok(Edition {
            date: date.to_owned(),
            files: held,
            irregular,
        })
    }

    fn writable(&self, files: &[String], date: &str) -> Result<String, Stop> {
        let list = utf8(read(&self.root.join(LIST))?).ok_or_else(no_list)?;
        let newer = editions(files, &list)
            .into_iter()
            .find(|other| other.as_str() > date);
        if let Some(newer) = newer {
            return Err(Stop::Refused(format!(
                "--write takes the newest edition alone, and {newer} is newer than {date}"
            )));
        }
        let merged = format!("{EDITIONS}{date}/{INDEX}");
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

    fn published(&self, commit: &str) -> Result<(), Stop> {
        let within = |ancestor: &str, descendant: &str| {
            found(self.vcs.is_ancestor(self.root, ancestor, descendant))
                .map(|answer| answer == Some(true))
        };
        if !(within(commit, "HEAD")? && within("HEAD", commit)?) {
            return Err(Stop::Refused(format!(
                "{commit} is not the checkout's HEAD"
            )));
        }
        if !within(commit, "refs/remotes/origin/dev")? {
            return Err(Stop::Refused(format!("{commit} is not on origin/dev")));
        }
        Ok(())
    }

    fn newest(&self, files: &[String], date: &str, list: Option<&str>) -> Result<Edition, Stop> {
        let edition = self.edition(files, date)?;
        let listed = guide::listed(list.ok_or_else(no_list)?)
            .into_iter()
            .find(|listed| listed.date == date)
            .ok_or_else(|| {
                Stop::Refused(format!(
                    "{date} is not in {LIST}; run team guide check {date} --write first"
                ))
            })?;
        if listed.digest != edition.digest() {
            return Err(Stop::Refused(format!(
                "{EDITIONS}{date}/ differs from the digest {LIST} holds for it"
            )));
        }
        Ok(edition)
    }

    fn versions(&self, edition: &Edition, at: &str) -> Result<BTreeMap<String, Versions>, Stop> {
        let mut versions = BTreeMap::new();
        let cited = edition.cited();
        if cited.is_empty() {
            return Ok(versions);
        }
        let base = edition.base().ok_or_else(|| no_commit(&edition.date))?;
        if !self.has_commit(&base)? {
            return Err(no_commit(&edition.date));
        }
        for path in cited {
            let old = found(self.vcs.file_at(self.root, &base, &path))?;
            let new = found(self.vcs.file_at(self.root, at, &path))?;
            versions.insert(path, Versions { old, new });
        }
        Ok(versions)
    }

    fn has_commit(&self, commit: &str) -> Result<bool, Error> {
        Ok(found(self.vcs.is_ancestor(self.root, commit, commit))?.is_some())
    }
    fn at_base(&self, edition: &Edition) -> Result<Option<AtBase>, Error> {
        let Some(base) = edition.base() else {
            return Ok(None);
        };
        if !self.has_commit(&base)? {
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
    let path = root.join(edition.path(INDEX));
    for held in &mut edition.files {
        if held.name == INDEX && held.bytes != filled.as_bytes() {
            platform.replace_atomically(&path, filled.as_bytes())?;
            *held = file(INDEX, filled.clone().into_bytes());
        }
    }
    Ok(())
}

fn no_commit(date: &str) -> Stop {
    Stop::Refused(format!(
        "the pages of {date} name no commit of this checkout"
    ))
}

struct Opened {
    code: PathBuf,
    root: PathBuf,
    platform: SharedPlatform,
    vcs: GitHub,
}

fn open(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    root: Option<&Path>,
) -> Result<Opened, Stop> {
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
    let root = root.to_path_buf();
    Ok(Opened {
        code,
        root,
        platform,
        vcs,
    })
}

fn look(opened: &Opened, date: &str, write: bool, out: &mut Out<'_>) -> Result<u8, Stop> {
    let Opened {
        root,
        platform,
        vcs,
        ..
    } = opened;
    let checkout = Checkout { vcs, root };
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

fn skeleton(code: &Path) -> Result<Edition, Stop> {
    let mut files = Vec::new();
    for (name, copy) in SKELETON_FILES {
        files.push(file(copy, held(&code.join(SKELETON).join(name))?));
    }
    Ok(Edition {
        date: SKELETON_DATE.to_owned(),
        files,
        irregular: Vec::new(),
    })
}

fn held(path: &Path) -> Result<Vec<u8>, Stop> {
    read(path)?.ok_or_else(|| Stop::Refused(format!("{} is not there", path.display())))
}

fn build(
    platform: &(dyn Platform + Send + Sync),
    building: &Path,
    files: &[Carried],
) -> Result<(), Error> {
    match std::fs::remove_dir_all(building) {
        Ok(()) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => return Err(unavailable(FileAction::Remove, building, &error)),
    }
    platform.create_dir_all(building)?;
    for carried in files {
        platform.replace_atomically(&building.join(&carried.name), &carried.bytes)?;
    }
    Ok(())
}

fn start(
    opened: &Opened,
    date: &str,
    at: &str,
    asked: Option<&Path>,
    out: &mut Out<'_>,
) -> Result<u8, Stop> {
    let Opened {
        code,
        root,
        platform,
        vcs,
    } = opened;
    let checkout = Checkout { vcs, root };
    let files = vcs.files(root)?;
    checkout.published(at)?;
    let list = utf8(read(&root.join(LIST))?);
    let dates = editions(&files, list.as_deref().unwrap_or_default());
    let target = root.join(format!("{EDITIONS}{date}"));
    if dates.contains(date) || target.exists() {
        return Err(Stop::Refused(format!("{date} already has an edition")));
    }
    let (previous, first_list) = match dates.last() {
        Some(newest) if date < newest.as_str() => {
            return Err(Stop::Refused(format!(
                "{date} is not later than {newest}, the newest edition"
            )));
        }
        Some(newest) => (checkout.newest(&files, newest, list.as_deref())?, None),
        None => {
            let list = held(&code.join(SKELETON).join(SKELETON_LIST))?;
            (skeleton(code)?, Some(list))
        }
    };
    let versions = checkout.versions(&previous, at)?;
    let carried = previous.carried(date, at, &versions);
    let building = root.join(format!("{EDITIONS}.new-{date}"));
    build(platform.as_ref(), &building, &carried)?;
    if let Some(list) = first_list {
        platform.replace_atomically(&root.join(LIST), &list)?;
        platform.replace_atomically(&root.join(EDITIONS).join(IGNORE), IGNORE_ALL)?;
    }
    std::fs::rename(&building, &target)
        .map_err(|error| unavailable(FileAction::Replace, &target, &error))?;
    for page in &carried {
        if let Some(tally) = page.tally {
            say(
                out,
                &format!(
                    "team guide: {EDITIONS}{date}/{}: {} kept, {} moved, {} changed",
                    page.name, tally.kept, tally.moved, tally.changed
                ),
            )?;
        }
    }
    let root_flag = asked.map_or_else(String::new, |root| format!(" --root {}", root.display()));
    say(
        out,
        &format!("team guide: next, team guide check {date} --write{root_flag}"),
    )?;
    Ok(0)
}
