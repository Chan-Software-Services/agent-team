use std::fs::{self, File, Metadata, OpenOptions, Permissions};
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::SystemTime;

use team_model::error::{Error, FileAction, PlatformReason};

const READ_PART_BYTES: usize = 64 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileIdentity {
    pub device: u64,
    pub inode: u64,
}

impl FileIdentity {
    #[must_use]
    pub fn of(path: &Path) -> Option<FileIdentity> {
        fs::metadata(path)
            .ok()
            .map(|metadata| FileIdentity::in_metadata(&metadata))
    }

    fn in_metadata(metadata: &Metadata) -> FileIdentity {
        FileIdentity {
            device: metadata.dev(),
            inode: metadata.ino(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FileKind {
    File,
    Directory,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FileState {
    pub identity: FileIdentity,
    pub kind: FileKind,
    pub length: u64,
    pub modified: SystemTime,
}

pub const PRIVATE_FILE_MODE: u32 = 0o600;
const PRIVATE_DIRECTORY_MODE: u32 = 0o700;

static TEMPORARY_COUNTER: AtomicU64 = AtomicU64::new(0);

#[must_use]
pub fn unavailable(action: FileAction, path: &Path, error: &io::Error) -> Error {
    Error::from(PlatformReason::PathUnavailable {
        action,
        path: path.to_path_buf(),
        cause: error.to_string(),
    })
}

pub fn line(path: &Path, bytes: &[u8]) -> Result<Vec<u8>, Error> {
    if bytes.contains(&b'\n') {
        return Err(Error::from(PlatformReason::LineHoldsNewline(
            path.to_path_buf(),
        )));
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

pub fn read_from(
    path: &Path,
    from: u64,
    take: &mut dyn FnMut(&[u8]),
) -> Result<Option<FileState>, Error> {
    let fail = |error: io::Error| unavailable(FileAction::Read, path, &error);
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(fail(error)),
    };
    let state = stated(&file.metadata().map_err(fail)?).map_err(fail)?;
    file.seek(SeekFrom::Start(from)).map_err(fail)?;
    let mut parts = BufReader::with_capacity(
        READ_PART_BYTES,
        file.take(state.length.saturating_sub(from)),
    );
    loop {
        let part = match parts.fill_buf() {
            Ok(part) => part,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(fail(error)),
        };
        if part.is_empty() {
            return Ok(Some(state));
        }
        take(part);
        let taken = part.len();
        parts.consume(taken);
    }
}

pub fn state(path: &Path) -> Result<Option<FileState>, Error> {
    let fail = |error: io::Error| unavailable(FileAction::Read, path, &error);
    let metadata = match fs::metadata(path) {
        Ok(metadata) => metadata,
        Err(error)
            if error.kind() == io::ErrorKind::NotFound
                && !fs::symlink_metadata(path).is_ok_and(|there| there.is_symlink()) =>
        {
            return Ok(None);
        }
        Err(error) => return Err(fail(error)),
    };
    stated(&metadata).map(Some).map_err(fail)
}

fn stated(metadata: &Metadata) -> io::Result<FileState> {
    let kind = if metadata.is_file() {
        FileKind::File
    } else if metadata.is_dir() {
        FileKind::Directory
    } else {
        FileKind::Other
    };
    Ok(FileState {
        identity: FileIdentity::in_metadata(metadata),
        kind,
        length: metadata.len(),
        modified: metadata.modified()?,
    })
}

pub fn real(path: &Path) -> Result<Option<PathBuf>, Error> {
    match fs::canonicalize(path) {
        Ok(real) => Ok(Some(real)),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(unavailable(FileAction::Read, path, &error)),
    }
}

pub fn files_in(directory: &Path) -> Result<Vec<PathBuf>, Error> {
    let fail = |error: io::Error| unavailable(FileAction::Read, directory, &error);
    let entries = match fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(fail(error)),
    };
    let mut files = Vec::new();
    for entry in entries {
        let entry = entry.map_err(fail)?;
        match entry.file_type() {
            Ok(kind) if kind.is_file() => files.push(entry.path()),
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(fail(error)),
        }
    }
    files.sort_unstable();
    Ok(files)
}

pub fn directories_in(directory: &Path) -> Result<Vec<PathBuf>, Error> {
    let fail = |path: &Path, error: io::Error| unavailable(FileAction::Read, path, &error);
    let entries = match fs::read_dir(directory) {
        Ok(entries) => entries,
        Err(error)
            if error.kind() == io::ErrorKind::NotFound
                && fs::symlink_metadata(directory).is_err() =>
        {
            return Ok(Vec::new());
        }
        Err(error) => return Err(fail(directory, error)),
    };
    let mut directories = Vec::new();
    for entry in entries {
        let path = entry.map_err(|error| fail(directory, error))?.path();
        match fs::metadata(&path) {
            Ok(metadata) if metadata.is_dir() => directories.push(path),
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => directories.push(path),
            Err(error) => return Err(fail(&path, error)),
        }
    }
    directories.sort_unstable();
    Ok(directories)
}

pub fn remove(path: &Path) -> Result<(), Error> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(unavailable(FileAction::Remove, path, &error)),
    }
}

pub fn create_dir_all(path: &Path) -> Result<(), Error> {
    fs::create_dir_all(path).map_err(|error| unavailable(FileAction::CreateDirectory, path, &error))
}

pub fn make_private(path: &Path) -> Result<(), Error> {
    let metadata =
        fs::metadata(path).map_err(|error| unavailable(FileAction::Replace, path, &error))?;
    let (mode, action) = if metadata.is_dir() {
        (PRIVATE_DIRECTORY_MODE, FileAction::CreateDirectory)
    } else {
        (PRIVATE_FILE_MODE, FileAction::Replace)
    };
    fs::set_permissions(path, Permissions::from_mode(mode))
        .map_err(|error| unavailable(action, path, &error))
}

pub fn write_temporary_beside(
    path: &Path,
    bytes: &[u8],
    mode: Option<u32>,
) -> Result<PathBuf, Error> {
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
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    if let Some(mode) = mode {
        options.mode(mode);
    }
    let written = options.open(&temporary).and_then(|mut file| {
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
