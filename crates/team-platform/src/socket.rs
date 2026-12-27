use std::fs::{self, DirBuilder, Permissions};
use std::io;
use std::os::fd::{AsFd, OwnedFd};
use std::os::unix::fs::{DirBuilderExt, FileTypeExt, PermissionsExt};
use std::os::unix::net::{UnixListener as StdUnixListener, UnixStream as StdUnixStream};
use std::path::{Path, PathBuf};

use rustix::io::Errno;
use rustix::net::{RecvFlags, recv};
use team_model::error::{Error, FileAction, PlatformReason};

use crate::files::unavailable;

pub use tokio::net::{UnixListener, UnixStream};

pub const LINUX_SOCKET_PATH_MAX: usize = 107;
const DIRECTORY_MODE: u32 = 0o700;
const SOCKET_MODE: u32 = 0o600;

#[derive(Debug)]
pub struct Listener {
    listener: StdUnixListener,
    path: PathBuf,
}

impl Listener {
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn into_tokio(self) -> Result<UnixListener, Error> {
        if tokio::runtime::Handle::try_current().is_err() {
            return Err(Error::from(PlatformReason::ListenerNotAdopted {
                path: self.path.clone(),
                cause: "no tokio runtime is running".to_owned(),
            }));
        }
        self.listener
            .set_nonblocking(true)
            .map_err(|error| unavailable(FileAction::Listen, &self.path, &error))?;
        UnixListener::from_std(self.listener)
            .map_err(|error| unavailable(FileAction::Listen, &self.path, &error))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Peer {
    pub uid: u32,
    pub gid: u32,
    pub pid: Option<u32>,
}

pub fn listen(path: &Path, limit: usize) -> Result<Listener, Error> {
    if path.as_os_str().len() > limit {
        return Err(Error::from(PlatformReason::SocketPathTooLong {
            path: path.to_path_buf(),
            limit,
        }));
    }
    if let Some(parent) = path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
    {
        create_directory(parent)?;
    }
    let listener = match StdUnixListener::bind(path) {
        Ok(listener) => listener,
        Err(error) if error.kind() == io::ErrorKind::AddrInUse => replace_stale(path)?,
        Err(error) => return Err(unavailable(FileAction::Listen, path, &error)),
    };
    fs::set_permissions(path, Permissions::from_mode(SOCKET_MODE))
        .map_err(|error| unavailable(FileAction::Listen, path, &error))?;
    Ok(Listener {
        listener,
        path: path.to_path_buf(),
    })
}

fn create_directory(directory: &Path) -> Result<(), Error> {
    if directory.is_dir() {
        return Ok(());
    }
    let fail = |error: io::Error| unavailable(FileAction::CreateDirectory, directory, &error);
    DirBuilder::new()
        .recursive(true)
        .mode(DIRECTORY_MODE)
        .create(directory)
        .map_err(fail)?;
    fs::set_permissions(directory, Permissions::from_mode(DIRECTORY_MODE)).map_err(fail)
}

fn replace_stale(path: &Path) -> Result<StdUnixListener, Error> {
    let fail = |error: io::Error| unavailable(FileAction::Listen, path, &error);
    let metadata = fs::symlink_metadata(path).map_err(fail)?;
    if !metadata.file_type().is_socket() {
        return Err(Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Listen,
            path: path.to_path_buf(),
            cause: "it is not a socket".to_owned(),
        }));
    }
    match StdUnixStream::connect(path) {
        Ok(_) => Err(Error::from(PlatformReason::SocketServed(
            path.to_path_buf(),
        ))),
        Err(error) if error.kind() == io::ErrorKind::ConnectionRefused => {
            fs::remove_file(path).map_err(fail)?;
            StdUnixListener::bind(path).map_err(fail)
        }
        Err(error) => Err(fail(error)),
    }
}

fn peer_unreadable(error: &io::Error) -> Error {
    Error::from(PlatformReason::PeerUnreadable(format!(
        "could not read the socket peer's credentials: {error}"
    )))
}

pub fn peer(stream: &UnixStream) -> Result<Peer, Error> {
    let credentials = stream
        .peer_cred()
        .map_err(|error| peer_unreadable(&error))?;
    Ok(Peer {
        uid: credentials.uid(),
        gid: credentials.gid(),
        pid: credentials.pid().and_then(|pid| u32::try_from(pid).ok()),
    })
}

#[derive(Debug)]
pub struct Hangup(OwnedFd);

impl Hangup {
    pub fn of(stream: &UnixStream) -> Result<Hangup, Error> {
        let watched = stream
            .as_fd()
            .try_clone_to_owned()
            .map_err(|error| peer_unreadable(&error))?;
        Ok(Hangup(watched))
    }

    #[must_use]
    pub fn hung_up(&self) -> bool {
        let mut byte = [0_u8; 1];
        match recv(&self.0, &mut byte, RecvFlags::PEEK | RecvFlags::DONTWAIT) {
            Ok((_, 0)) => true,
            Ok(_) => false,
            Err(error) => !matches!(error, Errno::AGAIN | Errno::INTR),
        }
    }
}
