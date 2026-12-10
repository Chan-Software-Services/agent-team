use std::env;
use std::env::consts;
use std::ffi::OsString;
use std::fmt;
use std::fs::{self, File, Permissions};
use std::io::{self, Read};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

use sha2::{Digest, Sha256};
use team_fetch::text::Line;
use team_model::error::{Class, Error, FileAction, Reason};
use team_platform::files::{rename_over, unavailable};
use team_platform::{Platform, ProcessSpec, Stdio};

use crate::inside::code;
use crate::pins::{Contents, PINS, Pin};

pub const LOCK: &str = "install.lock";

const PINNED_MACHINE: [&str; 2] = ["linux", "x86_64"];
const LOCK_WAIT: Duration = Duration::from_secs(1);
const MOST_REDIRECTS: &str = "5";
const CONNECT_SECONDS: &str = "30";
const LEAST_BYTES_A_SECOND: &str = "1024";
const SLOW_SECONDS: &str = "60";
const DOWNLOAD_LIMIT: Duration = Duration::from_secs(60 * 60);
const UNPACK_LIMIT: Duration = Duration::from_secs(5 * 60);
const SYSTEM_PATH: &str = "/usr/bin:/bin";

pub trait Download {
    fn download(&self, address: &str, most: u64, to: &Path) -> Result<(), String>;
}

pub struct Curl<'a> {
    platform: &'a dyn Platform,
}

impl<'a> Curl<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform) -> Self {
        Self { platform }
    }
}

impl Download for Curl<'_> {
    fn download(&self, address: &str, most: u64, to: &Path) -> Result<(), String> {
        let most = most.to_string();
        let seconds = DOWNLOAD_LIMIT.as_secs().to_string();
        let args = [
            ["-q", "--silent"].as_slice(),
            &["--show-error", "--fail", "--location"],
            &["--proto", "=https", "--proto-redir", "=https"],
            &["--max-redirs", MOST_REDIRECTS],
            &["--max-filesize", &most],
            &["--connect-timeout", CONNECT_SECONDS],
            &["--speed-limit", LEAST_BYTES_A_SECOND],
            &["--speed-time", SLOW_SECONDS],
            &["--max-time", &seconds],
        ]
        .concat()
        .into_iter()
        .map(OsString::from)
        .chain(["--output".into(), to.into(), "--".into(), address.into()]);
        run(self.platform, "curl", args, DOWNLOAD_LIMIT)
    }
}

fn run(
    platform: &dyn Platform,
    program: &str,
    args: impl IntoIterator<Item = OsString>,
    limit: Duration,
) -> Result<(), String> {
    let found = platform
        .find_program(program)
        .ok_or_else(|| format!("{program} is not on PATH"))?;
    let spec = ProcessSpec {
        environment: vec![("PATH".into(), SYSTEM_PATH.into())],
        unset_environment: env::vars_os()
            .map(|(name, _)| name)
            .filter(|name| name != "PATH")
            .collect(),
        stderr: Stdio::Capture,
        ..ProcessSpec::new(found).args(args)
    };
    let finished = platform
        .spawn(&spec)
        .and_then(|child| platform.finish(child, Some(limit)))
        .map_err(|error| error.to_string())?;
    let Some(status) = finished.status else {
        return Err(format!(
            "{program} took longer than {} seconds",
            limit.as_secs()
        ));
    };
    if status.success() {
        return Ok(());
    }
    Err(Line::read(&finished.stderr).map_or_else(
        || format!("{program} exited {}", code(status)),
        |line| line.to_string(),
    ))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Installed,
    AlreadyThere,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Step {
    pub name: &'static str,
    pub version: &'static str,
    pub outcome: Outcome,
}

impl fmt::Display for Step {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        let outcome = match self.outcome {
            Outcome::Installed => "installed",
            Outcome::AlreadyThere => "already there",
        };
        write!(formatter, "{} {}: {outcome}", self.name, self.version)
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum NotInstalled {
    NoPinnedBuild {
        tool: &'static str,
    },
    NotDownloaded {
        tool: &'static str,
        reason: String,
    },
    WrongSize {
        tool: &'static str,
        size: u64,
        pinned: u64,
    },
    WrongBytes {
        tool: &'static str,
    },
    NotUnpacked {
        tool: &'static str,
        reason: String,
    },
    Machine(Error),
}

impl fmt::Display for NotInstalled {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            NotInstalled::NoPinnedBuild { tool } => {
                write!(formatter, "no pinned build of {tool} for this machine")
            }
            NotInstalled::NotDownloaded { tool, reason } => {
                write!(formatter, "{tool} was not downloaded: {reason}")
            }
            NotInstalled::WrongSize { tool, size, pinned } => write!(
                formatter,
                "{tool} was not installed: the download is {size} bytes, and the pinned one is {pinned}"
            ),
            NotInstalled::WrongBytes { tool } => write!(
                formatter,
                "{tool} was not installed: the download's sha256 is not the pinned one"
            ),
            NotInstalled::NotUnpacked { tool, reason } => {
                write!(formatter, "{tool} was not unpacked: {reason}")
            }
            NotInstalled::Machine(error) => error.fmt(formatter),
        }
    }
}

impl std::error::Error for NotInstalled {}

impl From<Error> for NotInstalled {
    fn from(error: Error) -> Self {
        NotInstalled::Machine(error)
    }
}

impl From<NotInstalled> for Error {
    fn from(refused: NotInstalled) -> Self {
        let words = refused.to_string();
        match refused {
            NotInstalled::Machine(error) => error,
            NotInstalled::NoPinnedBuild { .. }
            | NotInstalled::NotDownloaded { .. }
            | NotInstalled::WrongSize { .. }
            | NotInstalled::WrongBytes { .. }
            | NotInstalled::NotUnpacked { .. } => {
                Error::new(Class::Unavailable, Reason::FetchUnavailable(words))
            }
        }
    }
}

#[must_use]
pub fn tools(platform: &dyn Platform) -> PathBuf {
    platform.data_dir().join("fetch")
}

pub struct Installer<'a> {
    platform: &'a dyn Platform,
    download: &'a dyn Download,
    pins: &'a [Pin],
    machine: [&'static str; 2],
}

impl<'a> Installer<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform, download: &'a dyn Download) -> Self {
        Self {
            platform,
            download,
            pins: &PINS,
            machine: [consts::OS, consts::ARCH],
        }
    }

    #[must_use]
    pub fn of(self, pins: &'a [Pin]) -> Self {
        Self { pins, ..self }
    }

    #[must_use]
    pub fn on(self, os: &'static str, processor: &'static str) -> Self {
        Self {
            machine: [os, processor],
            ..self
        }
    }

    pub fn install(&self, tell: &mut dyn FnMut(Step)) -> Result<(), NotInstalled> {
        if self.machine != PINNED_MACHINE
            && let Some(pin) = self.pins.first()
        {
            return Err(NotInstalled::NoPinnedBuild { tool: pin.name });
        }
        let tools = tools(self.platform);
        fs::create_dir_all(&tools).map_err(failed(FileAction::CreateDirectory, &tools))?;
        let _held = self
            .platform
            .lock_exclusive(&tools.join(LOCK), Some(LOCK_WAIT))?;
        for pin in self.pins {
            tell(Step {
                name: pin.name,
                version: pin.version,
                outcome: self.put(pin, &tools)?,
            });
        }
        Ok(())
    }

    fn put(&self, pin: &Pin, tools: &Path) -> Result<Outcome, NotInstalled> {
        let place = tools.join(pin.place);
        let partial = tools.join(format!(".{}.partial", pin.place));
        let unpacking = tools.join(format!(".{}.unpacking", pin.place));
        let clear = || clear_at(&partial).and_then(|()| clear_at(&unpacking));
        clear()?;
        if is_right(pin, &place) {
            return Ok(Outcome::AlreadyThere);
        }
        clear_at(&place)?;
        let put = self.fetched(pin, &partial).and_then(|()| {
            let ready = match pin.contents {
                Contents::Program | Contents::Model => &partial,
                Contents::Archive { .. } => {
                    self.unpack(pin, &partial, &unpacking)?;
                    &unpacking
                }
            };
            Ok(rename_over(ready, &place)?)
        });
        let cleared = clear();
        put?;
        cleared?;
        Ok(Outcome::Installed)
    }

    fn fetched(&self, pin: &Pin, to: &Path) -> Result<(), NotInstalled> {
        self.download
            .download(pin.address, pin.size, to)
            .map_err(|reason| NotInstalled::NotDownloaded {
                tool: pin.name,
                reason,
            })?;
        let read = failed(FileAction::Read, to);
        let file = File::open(to).map_err(&read)?;
        let size = file.metadata().map_err(&read)?.len();
        if size != pin.size {
            return Err(NotInstalled::WrongSize {
                tool: pin.name,
                size,
                pinned: pin.size,
            });
        }
        if sha256(&file).map_err(&read)? != pin.sha256 {
            return Err(NotInstalled::WrongBytes { tool: pin.name });
        }
        let mode = if matches!(pin.contents, Contents::Program) {
            0o755
        } else {
            0o644
        };
        file.set_permissions(Permissions::from_mode(mode))
            .and_then(|()| file.sync_all())
            .map_err(failed(FileAction::Replace, to))
    }

    fn unpack(&self, pin: &Pin, archive: &Path, to: &Path) -> Result<(), NotInstalled> {
        let refused = |reason| NotInstalled::NotUnpacked {
            tool: pin.name,
            reason,
        };
        fs::create_dir(to).map_err(failed(FileAction::CreateDirectory, to))?;
        let args = [
            "--no-same-owner".into(),
            "--strip-components=1".into(),
            "-C".into(),
            to.into(),
            "-xzf".into(),
            archive.into(),
        ];
        run(self.platform, "tar", args, UNPACK_LIMIT).map_err(refused)?;
        if !is_right(pin, to) {
            return Err(refused(
                "the archive does not hold the pinned program".to_owned(),
            ));
        }
        sync_files(to).map_err(failed(FileAction::Replace, to))
    }
}

fn failed(action: FileAction, path: &Path) -> impl Fn(io::Error) -> NotInstalled {
    move |error| NotInstalled::Machine(unavailable(action, path, &error))
}

fn clear_at(path: &Path) -> Result<(), NotInstalled> {
    let removed = match fs::symlink_metadata(path) {
        Ok(found) if found.is_dir() => fs::remove_dir_all(path),
        Ok(_) => fs::remove_file(path),
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(error) => Err(error),
    };
    removed.map_err(failed(FileAction::Remove, path))
}

fn is_right(pin: &Pin, place: &Path) -> bool {
    let installed = pin.at(place);
    pin.is_at(place)
        && File::open(installed.path)
            .and_then(|file| sha256(&file))
            .is_ok_and(|read| read == installed.sha256)
}

fn sha256(mut file: &File) -> io::Result<String> {
    let mut digest = Sha256::new();
    let mut buffer = vec![0; 1024 * 1024];
    loop {
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        digest.update(buffer.get(..read).unwrap_or_default());
    }
    Ok(digest
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

fn sync_files(directory: &Path) -> io::Result<()> {
    for entry in fs::read_dir(directory)? {
        let entry = entry?;
        if entry.file_type()?.is_file() {
            File::open(entry.path())?.sync_all()?;
        }
    }
    Ok(())
}
