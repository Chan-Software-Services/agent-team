use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::process;
use std::sync::atomic::{AtomicU64, Ordering};

use team_model::error::{Error, FileAction, Reason};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileIdentity {
    pub device: u64,
    pub inode: u64,
}

impl FileIdentity {
    #[must_use]
    pub fn of(path: &Path) -> Option<FileIdentity> {
        let metadata = fs::metadata(path).ok()?;
        Some(FileIdentity {
            device: metadata.dev(),
            inode: metadata.ino(),
        })
    }
}

static TEMPORARY_COUNTER: AtomicU64 = AtomicU64::new(0);

#[must_use]
pub fn unavailable(action: FileAction, path: &Path, error: &io::Error) -> Error {
    Error::unavailable(Reason::PathUnavailable {
        action,
        path: path.to_path_buf(),
        cause: error.to_string(),
    })
}

pub fn line(path: &Path, bytes: &[u8]) -> Result<Vec<u8>, Error> {
    if bytes.contains(&b'\n') {
        return Err(Error::bug(Reason::LineHoldsNewline(path.to_path_buf())));
    }
    let mut line = Vec::with_capacity(bytes.len() + 1);
    line.extend_from_slice(bytes);
    line.push(b'\n');
    Ok(line)
}

pub fn lines(path: &Path, lines: &[&[u8]]) -> Result<Vec<u8>, Error> {
    let mut joined = Vec::with_capacity(lines.iter().map(|line| line.len() + 1).sum());
    for bytes in lines {
        joined.extend(line(path, bytes)?);
    }
    Ok(joined)
}

pub fn open_append(path: &Path) -> Result<File, Error> {
    OpenOptions::new()
        .append(true)
        .create(true)
        .open(path)
        .map_err(|error| unavailable(FileAction::Append, path, &error))
}

pub fn read(path: &Path) -> Result<Option<Vec<u8>>, Error> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(unavailable(FileAction::Read, path, &error)),
    }
}

pub fn read_tail(path: &Path, max: u64) -> Result<Option<Vec<u8>>, Error> {
    let fail = |error: io::Error| unavailable(FileAction::Read, path, &error);
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(fail(error)),
    };
    let length = file.metadata().map_err(fail)?.len();
    let start = length.saturating_sub(max);
    file.seek(SeekFrom::Start(start)).map_err(fail)?;
    let mut tail = Vec::new();
    file.take(max).read_to_end(&mut tail).map_err(fail)?;
    Ok(Some(tail))
}

pub fn write_temporary_beside(path: &Path, bytes: &[u8]) -> Result<PathBuf, Error> {
    let fail = |error: io::Error| unavailable(FileAction::Replace, path, &error);
    let name = path
        .file_name()
        .ok_or_else(|| fail(io::Error::from(io::ErrorKind::InvalidInput)))?;
    let mut temporary_name = std::ffi::OsString::from(".");
    temporary_name.push(name);
    temporary_name.push(format!(
        ".{}.{}.tmp",
        process::id(),
        TEMPORARY_COUNTER.fetch_add(1, Ordering::Relaxed)
    ));
    let temporary = path.with_file_name(temporary_name);
    let written = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temporary)
        .and_then(|mut file| {
            file.write_all(bytes)?;
            file.sync_all()
        });
    match written {
        Ok(()) => Ok(temporary),
        Err(error) => {
            let _ignored = fs::remove_file(&temporary);
            Err(fail(error))
        }
    }
}

pub fn rename_over(temporary: &Path, path: &Path) -> Result<(), Error> {
    fs::rename(temporary, path).map_err(|error| {
        let _ignored = fs::remove_file(temporary);
        unavailable(FileAction::Replace, path, &error)
    })
}
