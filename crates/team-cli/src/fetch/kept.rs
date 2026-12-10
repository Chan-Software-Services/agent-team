use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use team_clock::Timestamp;
use team_fetch::record::RecordId;
use team_fetch::text::Text;
use team_model::error::{Error, FileAction};
use team_platform::Platform;
use team_platform::files::{rename_over, unavailable};

const RECORD: &str = "record.json";
const LOG: &str = "log.jsonl";
const HOUR: i64 = 60 * 60;
const KEPT_FOR: i64 = 90 * 24 * HOUR;
const UNFINISHED_FOR: i64 = 2 * HOUR;

pub(super) fn log_file(platform: &dyn Platform) -> PathBuf {
    root(platform).join(LOG)
}

fn root(platform: &dyn Platform) -> PathBuf {
    platform.state_dir().join("fetches")
}

pub(super) struct Store {
    root: PathBuf,
}

impl Store {
    pub(super) fn open(platform: &dyn Platform) -> Result<Self, Error> {
        let state = platform.state_dir();
        fs::create_dir_all(&state)
            .map_err(|error| unavailable(FileAction::CreateDirectory, &state, &error))?;
        let root = root(platform);
        match private_directory(&root) {
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Ok(()),
            made => made.map_err(|error| unavailable(FileAction::CreateDirectory, &root, &error)),
        }?;
        Ok(Self { root })
    }

    pub(super) fn tidy(&self, now: Timestamp) -> Vec<Error> {
        let entries = match fs::read_dir(&self.root) {
            Ok(entries) => entries,
            Err(error) => return vec![unavailable(FileAction::Read, &self.root, &error)],
        };
        entries
            .flatten()
            .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
            .filter(|entry| {
                entry
                    .file_name()
                    .to_str()
                    .and_then(RecordId::time_in)
                    .and_then(|at| at.as_str().parse::<Timestamp>().ok())
                    .is_some_and(|at| {
                        let age = now.as_second() - at.as_second();
                        age > KEPT_FOR
                            || (age > UNFINISHED_FOR && !entry.path().join(RECORD).exists())
                    })
            })
            .filter_map(|entry| remove(&entry.path()).err())
            .collect()
    }

    pub(super) fn begin(&self, id: &RecordId) -> Result<Kept, Error> {
        let kept = Kept {
            directory: self.root.join(id.as_str()),
        };
        for directory in [&kept.directory, &kept.work()] {
            private_directory(directory)
                .map_err(|error| unavailable(FileAction::CreateDirectory, directory, &error))?;
        }
        Ok(kept)
    }

    pub(super) fn log(&self, platform: &dyn Platform, line: &str) -> Result<(), Error> {
        platform.append_line(&self.root.join(LOG), line.as_bytes())
    }
}

pub(super) struct Kept {
    directory: PathBuf,
}

impl Kept {
    pub(super) fn work(&self) -> PathBuf {
        self.directory.join("work")
    }

    pub(super) fn text_file(&self) -> PathBuf {
        self.directory.join("text.md")
    }

    pub(super) fn clear_work(&self) -> Result<(), Error> {
        remove(&self.work())
    }

    pub(super) fn keep(&self, record: &str, text: &Text) -> Result<(), Error> {
        write_private(&self.text_file(), text.as_str())?;
        let unfinished = self.directory.join("record.json.unfinished");
        write_private(&unfinished, record)?;
        rename_over(&unfinished, &self.directory.join(RECORD))
    }

    pub(super) fn discard(&self) -> Result<(), Error> {
        remove(&self.directory)
    }
}

fn private_directory(path: &Path) -> io::Result<()> {
    DirBuilder::new().mode(0o700).create(path)
}

fn write_private(path: &Path, text: &str) -> Result<(), Error> {
    OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)
        .and_then(|mut file| file.write_all(text.as_bytes()))
        .map_err(|error| unavailable(FileAction::Replace, path, &error))
}

fn remove(directory: &Path) -> Result<(), Error> {
    match fs::remove_dir_all(directory) {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        removed => removed.map_err(|error| unavailable(FileAction::Remove, directory, &error)),
    }
}
