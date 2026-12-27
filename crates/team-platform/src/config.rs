use std::ffi::OsString;
use std::path::{Path, PathBuf};

use team_model::error::{ConfigReason, Error};
use team_model::registry::{self, Registry};

use crate::Platform;

pub fn registry_text(
    platform: &dyn Platform,
    team_home: &Path,
) -> Result<(PathBuf, String), Error> {
    let path = team_home.join(registry::FILE);
    let unreadable = |cause: String| {
        Error::from(ConfigReason::RegistryUnreadable {
            path: path.clone(),
            cause,
        })
    };
    let bytes = platform
        .read(&path)
        .map_err(|error| unreadable(error.to_string()))?
        .ok_or_else(|| Error::from(ConfigReason::RegistryMissing(path.clone())))?;
    let text = String::from_utf8(bytes).map_err(|_| unreadable("it is not UTF-8".to_owned()))?;
    Ok((path, text))
}

pub fn registry(platform: &dyn Platform, team_home: &Path) -> Result<Registry, Error> {
    let (path, text) = registry_text(platform, team_home)?;
    Registry::parse(&path, &text).map_err(Error::from)
}

fn lax_real(platform: &dyn Platform, path: &Path) -> PathBuf {
    let mut tail: Vec<OsString> = Vec::new();
    let mut at = path.to_path_buf();
    loop {
        if let Ok(Some(real)) = platform.real_path(&at) {
            return tail.iter().rev().fold(real, |whole, part| whole.join(part));
        }
        let (Some(parent), Some(name)) = (at.parent(), at.file_name()) else {
            return path.to_path_buf();
        };
        tail.push(name.to_owned());
        at = if parent.as_os_str().is_empty() {
            PathBuf::from(".")
        } else {
            parent.to_path_buf()
        };
    }
}

fn same_file(platform: &dyn Platform, a: &Path, b: &Path) -> bool {
    match (
        platform.file_state(a).ok().flatten(),
        platform.file_state(b).ok().flatten(),
    ) {
        (Some(one), Some(other)) => one.identity == other.identity,
        (Some(_), None) | (None, Some(_)) => false,
        (None, None) => {
            let (a, b) = (lax_real(platform, a), lax_real(platform, b));
            a.file_name() == b.file_name()
                && match (a.parent(), b.parent()) {
                    (Some(a), Some(b)) => same_file(platform, a, b),
                    (None, None) => true,
                    (Some(_), None) | (None, Some(_)) => false,
                }
        }
    }
}

pub fn same_path(platform: &dyn Platform, a: &str, b: &str) -> bool {
    if a.is_empty() || b.is_empty() {
        return false;
    }
    same_file(platform, Path::new(a), Path::new(b))
}
