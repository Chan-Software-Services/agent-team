use std::ffi::OsStr;
use std::fs::File;
use std::io::{self, Read};
use std::os::fd::OwnedFd;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};

use rustix::fs::{AtFlags, CWD, FileType, Mode, OFlags, openat, statat};
use rustix::io::Errno;
use team_model::error::Error;

use crate::wire::home_digest;

pub fn directory(runtime_dir: &Path, home: &Path) -> Result<PathBuf, Error> {
    Ok(runtime_dir.join(format!("teamd-{}.staged", home_digest(home)?)))
}

#[cfg(target_os = "linux")]
const SEARCH: OFlags = OFlags::PATH;
#[cfg(not(target_os = "linux"))]
const SEARCH: OFlags = OFlags::from_bits_retain(0x4000_0000);

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Opened {
    pub path: PathBuf,
    pub bytes: Vec<u8>,
    pub links: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Unread {
    Missing,
    Link,
    TooLong(u64),
}

pub fn read_once(path: &Path, limit: u64) -> Result<Opened, Unread> {
    let name = path.file_name().ok_or(Unread::Missing)?;
    let parent = match path.parent() {
        Some(parent) if !parent.as_os_str().is_empty() => parent,
        _ => Path::new("."),
    };
    let parent = parent.canonicalize().map_err(|_| Unread::Missing)?;
    let directory = open_directory(&parent).map_err(|_| Unread::Missing)?;
    let file = open_regular(&directory, name)?;
    let metadata = file.metadata().map_err(|_| Unread::Missing)?;
    if !metadata.is_file() {
        return Err(Unread::Missing);
    }
    if metadata.len() > limit {
        return Err(Unread::TooLong(metadata.len()));
    }
    let mut bytes = Vec::new();
    file.take(limit.saturating_add(1))
        .read_to_end(&mut bytes)
        .map_err(|_| Unread::Missing)?;
    let read = u64::try_from(bytes.len()).unwrap_or(u64::MAX);
    if read > limit {
        return Err(Unread::TooLong(read));
    }
    Ok(Opened {
        path: parent.join(name),
        bytes,
        links: metadata.nlink(),
    })
}

fn open_directory(canonical: &Path) -> io::Result<OwnedFd> {
    let flags = SEARCH | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC;
    let mut directory = openat(CWD, "/", flags, Mode::empty())?;
    for component in canonical.components() {
        if let Component::Normal(name) = component {
            directory = openat(&directory, name, flags, Mode::empty())?;
        }
    }
    Ok(directory)
}

fn open_regular(directory: &OwnedFd, name: &OsStr) -> Result<File, Unread> {
    let found = statat(directory, name, AtFlags::SYMLINK_NOFOLLOW).map_err(|_| Unread::Missing)?;
    match FileType::from_raw_mode(found.st_mode) {
        FileType::RegularFile => {}
        FileType::Symlink => return Err(Unread::Link),
        FileType::Directory
        | FileType::Fifo
        | FileType::Socket
        | FileType::CharacterDevice
        | FileType::BlockDevice
        | FileType::Unknown => return Err(Unread::Missing),
    }
    let flags =
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::NOCTTY | OFlags::CLOEXEC;
    openat(directory, name, flags, Mode::empty())
        .map(File::from)
        .map_err(|error| {
            if error == Errno::LOOP {
                Unread::Link
            } else {
                Unread::Missing
            }
        })
}
