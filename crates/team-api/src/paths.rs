use std::env;
use std::ffi::OsString;
use std::fs;
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU8, Ordering};

use team_model::error::{Error, FileAction, PlatformReason};

const CODE_DIR_MARK: &[u8] = b"agent-team code directory slot: ";
const CODE_DIR_BYTES: usize = 4096;
const CODE_DIR_SLOT_BYTES: usize = CODE_DIR_MARK.len() + CODE_DIR_BYTES + CODE_DIR_MARK.len();

#[used]
static CODE_DIR_SLOT: [AtomicU8; CODE_DIR_SLOT_BYTES] =
    code_dir_slot(match option_env!("TEAM_BUILD_CODE_DIR") {
        Some(checkout) => checkout,
        None => concat!(env!("CARGO_MANIFEST_DIR"), "/../.."),
    });

const fn code_dir_slot(built: &str) -> [AtomicU8; CODE_DIR_SLOT_BYTES] {
    assert!(
        built.len() < CODE_DIR_BYTES,
        "the code directory's path is longer than its slot"
    );
    let mut slot = [const { AtomicU8::new(0) }; CODE_DIR_SLOT_BYTES];
    let (opening, rest) = slot.split_at_mut(CODE_DIR_MARK.len());
    let (path, closing) = rest.split_at_mut(CODE_DIR_BYTES);
    fill(opening, CODE_DIR_MARK);
    fill(path, built.as_bytes());
    fill(closing, CODE_DIR_MARK);
    slot
}

const fn fill(mut places: &mut [AtomicU8], mut bytes: &[u8]) {
    while let (Some((place, places_left)), Some((byte, bytes_left))) =
        (places.split_first_mut(), bytes.split_first())
    {
        *place = AtomicU8::new(*byte);
        places = places_left;
        bytes = bytes_left;
    }
}

#[must_use]
pub fn code_dir() -> PathBuf {
    let bytes = CODE_DIR_SLOT
        .iter()
        .skip(CODE_DIR_MARK.len())
        .map(|byte| byte.load(Ordering::Relaxed))
        .take_while(|byte| *byte != 0)
        .collect();
    let built = PathBuf::from(OsString::from_vec(bytes));
    built.canonicalize().unwrap_or(built)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Paths {
    pub home: PathBuf,
    pub team_home: Option<OsString>,
    pub runtime_dir: PathBuf,
}

impl Paths {
    pub fn from_process() -> Result<Paths, Error> {
        let home = env::var_os("HOME")
            .filter(|home| !home.is_empty())
            .map(PathBuf::from)
            .ok_or_else(|| Error::from(PlatformReason::HomeUnset))?;
        let runtime_dir = env::var_os("TEAM_RUNTIME_DIR")
            .map(PathBuf::from)
            .filter(|runtime_dir| runtime_dir.is_absolute())
            .ok_or_else(|| Error::from(PlatformReason::RuntimeDirUnnamed))?;
        Ok(Paths {
            home,
            team_home: env::var_os("TEAM_HOME"),
            runtime_dir,
        })
    }

    #[must_use]
    pub fn config_dir(&self) -> PathBuf {
        self.home.join(".config").join("agent-team")
    }

    #[must_use]
    pub fn state_dir(&self) -> PathBuf {
        self.home.join(".local").join("state").join("agent-team")
    }

    pub fn team_home(&self) -> Result<PathBuf, Error> {
        if let Some(named) = self.team_home.as_ref().filter(|named| !named.is_empty()) {
            let named = PathBuf::from(named);
            return if named.is_dir() {
                Ok(named)
            } else {
                Err(PlatformReason::TeamHomeVariableNotADirectory(named).into())
            };
        }
        let setting = self.config_dir().join("home");
        if !setting.is_file() {
            return Err(Error::from(PlatformReason::TeamHomeUnnamed));
        }
        let named = first_line(&setting)?;
        if named.is_empty() {
            return Err(Error::from(PlatformReason::TeamHomeSettingEmpty));
        }
        let team_home = if named.starts_with('/') {
            PathBuf::from(named)
        } else {
            self.home.join(named)
        };
        if team_home.is_dir() {
            Ok(team_home)
        } else {
            Err(Error::from(PlatformReason::TeamHomeNotADirectory(
                team_home,
            )))
        }
    }
}

fn first_line(path: &Path) -> Result<String, Error> {
    let bytes = fs::read(path).map_err(|error| {
        Error::from(PlatformReason::PathUnavailable {
            action: FileAction::Read,
            path: path.to_path_buf(),
            cause: error.to_string(),
        })
    })?;
    let line = bytes
        .split(|byte| *byte == b'\n')
        .next()
        .unwrap_or_default();
    Ok(String::from_utf8_lossy(line).into_owned())
}
