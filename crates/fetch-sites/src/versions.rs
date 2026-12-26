use std::fs::{self, File};
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;

use team_clock::Timestamp;
use team_fetch::failure::Failure;
use team_platform::Platform;
use team_platform::files::rename_over;

use crate::pins::{Pin, sha256};
use crate::stage::local_error;
use crate::{install, state};

pub(crate) const LAST_LOOK: &str = "yt-dlp.last";
const TAKEN: &str = "yt-dlp.versions";
const PREFIX: &str = "yt-dlp-";

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Release {
    parts: Vec<u64>,
    name: String,
}

impl Release {
    pub(crate) fn read(name: &str) -> Option<Self> {
        let parts: Vec<_> = name.split('.').collect();
        let (date, fix) = parts.split_at_checked(3)?;
        let dated = date.iter().map(|part| part.len()).eq([4, 2, 2]);
        let fixed = matches!(fix, [] | [_]) && fix.iter().all(|part| (1..=6).contains(&part.len()));
        let digits = name
            .bytes()
            .all(|byte| byte == b'.' || byte.is_ascii_digit());
        if !(dated && fixed && digits) {
            return None;
        }
        Some(Self {
            parts: parts
                .iter()
                .map(|part| part.parse().ok())
                .collect::<Option<_>>()?,
            name: name.to_owned(),
        })
    }

    pub(crate) fn name(&self) -> &str {
        &self.name
    }

    fn place(&self) -> String {
        format!("{PREFIX}{}", self.name)
    }
}

#[derive(Debug, Clone)]
pub struct Version {
    pub(crate) release: Release,
    pub(crate) path: PathBuf,
    sha256: String,
}

impl Version {
    #[must_use]
    pub fn name(&self) -> &str {
        self.release.name()
    }

    fn is_whole(&self) -> bool {
        fs::metadata(&self.path)
            .is_ok_and(|found| found.is_file() && found.permissions().mode() & 0o111 != 0)
            && File::open(&self.path)
                .and_then(|file| sha256(&file))
                .is_ok_and(|read| read == self.sha256)
    }
}

pub struct Versions<'a> {
    platform: &'a dyn Platform,
    pin: Pin,
    tools: PathBuf,
}

impl<'a> Versions<'a> {
    #[must_use]
    pub fn new(platform: &'a dyn Platform, pin: &Pin) -> Self {
        Self {
            platform,
            pin: *pin,
            tools: install::tools(platform),
        }
    }

    #[must_use]
    pub fn in_use(&self) -> Option<Version> {
        let installed = self.pin.installed(&self.tools);
        let pinned = Release::read(self.pin.version).map(|release| Version {
            release,
            path: installed.path,
            sha256: installed.sha256.to_owned(),
        });
        let mut versions: Vec<_> = self.taken().into_iter().chain(pinned).collect();
        versions.sort_by(|one, other| other.release.cmp(&one.release));
        versions.into_iter().find(Version::is_whole)
    }

    #[must_use]
    pub fn last_look(&self) -> Option<Timestamp> {
        let place = state::directory(self.platform).join(LAST_LOOK);
        state::last(self.platform, &place).ok().flatten()
    }

    pub(crate) fn partial(&self) -> PathBuf {
        self.tools.join(".yt-dlp.update")
    }

    pub(crate) fn take(
        &self,
        release: &Release,
        sha256: &str,
        before: &Version,
    ) -> Result<(), Failure> {
        let place = self.tools.join(release.place());
        rename_over(&self.partial(), &place).map_err(local_error)?;
        let taken = format!(
            "{} {sha256}\n{} {}\n",
            release.name,
            before.name(),
            before.sha256
        );
        self.platform
            .replace_atomically(&self.tools.join(TAKEN), taken.as_bytes())
            .map_err(local_error)?;
        self.remove_all_but([release, &before.release]);
        Ok(())
    }

    fn remove_all_but(&self, kept: [&Release; 2]) {
        for entry in fs::read_dir(&self.tools).into_iter().flatten().flatten() {
            let name = entry.file_name();
            let release = name
                .to_str()
                .and_then(|name| Release::read(name.strip_prefix(PREFIX)?));
            if release.is_some_and(|release| !kept.contains(&&release)) {
                let _ = fs::remove_file(entry.path());
            }
        }
    }

    fn taken(&self) -> Vec<Version> {
        let kept = self.platform.read(&self.tools.join(TAKEN));
        let kept = kept.ok().flatten().unwrap_or_default();
        String::from_utf8_lossy(&kept)
            .lines()
            .filter_map(|line| {
                let (name, sha256) = line.split_once(' ')?;
                let release = Release::read(name)?;
                Some(Version {
                    path: self.tools.join(release.place()),
                    release,
                    sha256: sha256.to_owned(),
                })
            })
            .collect()
    }
}
