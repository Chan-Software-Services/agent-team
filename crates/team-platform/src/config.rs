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
