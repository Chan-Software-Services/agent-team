mod picture;

use std::ffi::OsString;
use std::fmt;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use team_core::screens::{self, ChangedPicture};
use team_model::error::{ConfigReason, Error, FileAction, PlatformReason};
use team_model::registry::Registry;
use team_platform::Platform;
use team_platform::config::registry_text;
use team_vcs::types::Change;
use team_vcs::vcs::Vcs;
use vcs_github::gh::{GitHub, Settings as GitHubSettings};
use vcs_github::git::SharedPlatform;

use self::picture::{Picture, PictureError};
use crate::project::Settings;
use crate::{Out, check};

const USAGE: &str =
    "usage: team screens <project> --before <commit> --after <commit> --out <directory>";

pub const HELP: &str = "Forms:
team screens <project> --before <commit> --after <commit> --out <directory>
                    compare the pictures <project> keeps of its screens at two commits, and write the text of a post about them and at most three images into <directory>

It prints nothing and posts nothing, and needs no teamd, so it can be run on any past merge.
--before <commit>   the commit to compare from, such as a merge's first parent
--after <commit>    the commit to compare to, such as the merge
--out <directory>   where to write: made when missing, and refused when it holds anything
What it reads: projects.toml in the team home, for the project's primary checkout and its kept_pictures, the directory of its kept pictures; and, from git in that checkout, the list of the files under that directory whose name ends in .png and that the two commits do not share, and both versions of each one that both commits have. It fetches nothing, so both commits must be in the checkout.
A picture has changed when both commits have it and at least one pixel differs: other bytes with the same pixels are no change. The changed ones are ranked by the share of their pixels that differ, ties by path, and three are shown, no screen twice while another is left. A new or removed picture is counted in the text alone. A file's name says its screen and, after a last -, its width in pixels: gift-card-390.png is Gift card on a phone, and a width over 640 is on a computer.
What it writes: <directory>/<n>-<file name> for each shown picture, <n> its number in the text, its before and after joined with a grey gap, side by side up to 640 pixels wide and one above the other when wider; then <directory>/post.md, the text, last, so a post.md means that all of it is there. With nothing changed, new or removed, or a project with no kept_pictures, it writes nothing and exits 0.
What it refuses, with one line on stderr: a project projects.toml does not name; a commit git does not know; a <directory> that holds anything or is no directory; and, naming its path, a changed picture that is no PNG image inside, is cut short, has over 40 million pixels, or, when it is shown, would have over 120 million once joined. One such picture fails the whole run, and no post.md is written.
Exit 0 done, 1 refused, 2 a malformed command line, 75 git did not answer or <directory> cannot be read or written.";

struct Asked {
    project: String,
    before: String,
    after: String,
    out: PathBuf,
}

fn asked(words: &[OsString]) -> Result<Asked, String> {
    let (mut project, mut before, mut after, mut directory) = (None, None, None, None);
    let mut words = words.iter();
    while let Some(word) = words.next() {
        let text = word.to_string_lossy();
        let slot = match text.as_ref() {
            "--before" => &mut before,
            "--after" => &mut after,
            "--out" => &mut directory,
            option if option.starts_with('-') => return Err(format!("unknown option '{option}'")),
            _ if project.is_none() => {
                project = Some(text.into_owned());
                continue;
            }
            extra => return Err(format!("unexpected word '{extra}'")),
        };
        if slot.is_some() {
            return Err(format!("{text} is given once"));
        }
        let value = words
            .next()
            .filter(|value| !value.is_empty() && !value.to_string_lossy().starts_with('-'))
            .ok_or_else(|| format!("{text} takes a value"))?;
        *slot = Some(value.clone());
    }
    let commit = |value: Option<OsString>, option: &str| {
        value
            .map(|value| value.to_string_lossy().into_owned())
            .ok_or_else(|| format!("{option} is missing"))
    };
    Ok(Asked {
        project: project.ok_or("the project is missing")?,
        before: commit(before, "--before")?,
        after: commit(after, "--after")?,
        out: directory.ok_or("--out is missing")?.into(),
    })
}

#[derive(Debug)]
enum Failure {
    Team(Error),
    Picture { path: String, error: PictureError },
    DirectoryInUse { path: PathBuf },
    NoDirectory { path: PathBuf },
}

impl Failure {
    fn exit_code(&self) -> u8 {
        match self {
            Self::Team(error) => error.exit_code(),
            Self::Picture { .. } | Self::DirectoryInUse { .. } | Self::NoDirectory { .. } => 1,
        }
    }
}

impl fmt::Display for Failure {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Team(error) => write!(formatter, "{error}"),
            Self::Picture { path, error } => write!(formatter, "{path} {error}"),
            Self::DirectoryInUse { path } => write!(
                formatter,
                "{} already holds something: name a new or empty directory",
                path.display()
            ),
            Self::NoDirectory { path } => write!(
                formatter,
                "{} is no directory: name a new or empty one",
                path.display()
            ),
        }
    }
}

impl std::error::Error for Failure {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Self::Team(error) => Some(error),
            Self::Picture { error, .. } => Some(error),
            Self::DirectoryInUse { .. } | Self::NoDirectory { .. } => None,
        }
    }
}

impl From<Error> for Failure {
    fn from(error: Error) -> Self {
        Self::Team(error)
    }
}

impl From<PlatformReason> for Failure {
    fn from(reason: PlatformReason) -> Self {
        Self::Team(reason.into())
    }
}

impl From<ConfigReason> for Failure {
    fn from(reason: ConfigReason) -> Self {
        Self::Team(reason.into())
    }
}

pub fn run(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    words: &[OsString],
    out: &mut Out<'_>,
) -> u8 {
    let asked = match asked(words) {
        Ok(asked) => asked,
        Err(message) => {
            let _ignored = writeln!(out.stderr, "team screens: {message}\n{USAGE}");
            return 2;
        }
    };
    match make(settings, platform, &asked) {
        Ok(()) => 0,
        Err(failure) => {
            let reason = failure.to_string();
            let line: Vec<&str> = reason.lines().map(str::trim).collect();
            let _ignored = writeln!(out.stderr, "team screens: {}", line.join(" "));
            failure.exit_code()
        }
    }
}

fn make(
    settings: &Settings,
    platform: impl FnOnce() -> Result<SharedPlatform, Error>,
    asked: &Asked,
) -> Result<(), Failure> {
    refuse_a_directory_in_use(&asked.out)?;
    let home = settings.home.clone().ok_or(PlatformReason::HomeUnset)?;
    let platform = platform()?;
    let (path, text) = registry_text(platform.as_ref(), &platform.team_home()?)?;
    let registry = Registry::parse(&path, &text)?;
    let project = registry.project(&asked.project)?;
    let Some(kept) = &project.kept_pictures else {
        return Ok(());
    };
    let code = check::default_root().ok_or_else(|| PlatformReason::PathUnavailable {
        action: FileAction::Read,
        path: crate::ask::lib(),
        cause: "TEAM_LIB names no directory inside a checkout".to_owned(),
    })?;
    let pairs = Pairs {
        vcs: &GitHub::new(&GitHubSettings::new(&home, &code), platform.clone())?,
        repo: PathBuf::from(project.primary(&home)),
        asked,
    };

    let (mut changed, mut new, mut gone) = (Vec::new(), 0, 0);
    for file in pairs
        .vcs
        .changed_files(&pairs.repo, &asked.before, &asked.after, kept)?
    {
        if !file.path.ends_with(".png") {
            continue;
        }
        match file.change {
            Change::Added => new += 1,
            Change::Removed => gone += 1,
            Change::Changed => changed.extend(pairs.measure(file.path)?),
        }
    }
    let Some(post) = screens::post(&changed, new, gone) else {
        return Ok(());
    };

    let mut files = Vec::new();
    for (path, number) in post.shown.iter().zip(1..) {
        let name = format!("{number}-{}.png", screens::stem(path));
        files.push((name, pairs.joined(path)?));
    }
    files.push((
        "post.md".to_owned(),
        format!("{}\n", post.text).into_bytes(),
    ));
    write_all(platform.as_ref(), &asked.out, &files)
}

struct Pairs<'a> {
    vcs: &'a GitHub,
    repo: PathBuf,
    asked: &'a Asked,
}

impl Pairs<'_> {
    fn measure(&self, path: String) -> Result<Option<ChangedPicture>, Failure> {
        let (before, after) = self.decoded(&path)?;
        Ok(
            picture::parts_per_million_changed(&before, &after).map(|parts_per_million| {
                ChangedPicture {
                    path,
                    parts_per_million,
                    layout: picture::layout(&before, &after),
                }
            }),
        )
    }

    fn joined(&self, path: &str) -> Result<Vec<u8>, Failure> {
        let (before, after) = self.decoded(path)?;
        picture::join(&before, &after, picture::layout(&before, &after))
            .and_then(|joined| picture::encode(&joined))
            .map_err(|error| unusable(path, error))
    }

    fn decoded(&self, path: &str) -> Result<(Picture, Picture), Failure> {
        let at = |commit: &str| {
            let bytes = self.vcs.file_at(&self.repo, commit, path)?;
            picture::decode(&bytes).map_err(|error| unusable(path, error))
        };
        Ok((at(&self.asked.before)?, at(&self.asked.after)?))
    }
}

fn unusable(path: &str, error: PictureError) -> Failure {
    Failure::Picture {
        path: path.to_owned(),
        error,
    }
}

fn refuse_a_directory_in_use(directory: &Path) -> Result<(), Failure> {
    match std::fs::read_dir(directory) {
        Ok(mut entries) => match entries.next() {
            None => Ok(()),
            Some(_) => Err(Failure::DirectoryInUse {
                path: directory.to_path_buf(),
            }),
        },
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
        Err(error) if error.kind() == ErrorKind::NotADirectory => Err(Failure::NoDirectory {
            path: directory.to_path_buf(),
        }),
        Err(error) => Err(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: directory.to_path_buf(),
            cause: error.to_string(),
        }
        .into()),
    }
}

fn write_all(
    platform: &dyn Platform,
    directory: &Path,
    files: &[(String, Vec<u8>)],
) -> Result<(), Failure> {
    platform.create_dir_all(directory)?;
    for (name, bytes) in files {
        platform.replace_atomically(&directory.join(name), bytes)?;
    }
    Ok(())
}
