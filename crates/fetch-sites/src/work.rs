use std::fs::File;
use std::io::{self, Read};
use std::os::fd::OwnedFd;
use std::path::{Component, Path};

use rustix::fs::{FileType, Mode, OFlags, fstat, open as open_directory, openat};

pub fn open(work: &Path, name: &Path) -> io::Result<File> {
    let flags = OFlags::RDONLY | OFlags::CLOEXEC | OFlags::NOFOLLOW | OFlags::NONBLOCK;
    let mut at: OwnedFd = open_directory(
        work,
        OFlags::RDONLY | OFlags::CLOEXEC | OFlags::DIRECTORY,
        Mode::empty(),
    )?;
    for part in name.components() {
        let Component::Normal(part) = part else {
            return Err(io::ErrorKind::InvalidInput.into());
        };
        at = openat(&at, part, flags, Mode::empty())?;
    }
    if FileType::from_raw_mode(fstat(&at)?.st_mode) != FileType::RegularFile {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    Ok(File::from(at))
}

pub fn read(work: &Path, name: &Path, most: u64) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    open(work, name)?.take(most).read_to_end(&mut bytes)?;
    Ok(bytes)
}

pub fn length(work: &Path, name: &Path) -> io::Result<u64> {
    Ok(open(work, name)?.metadata()?.len())
}
