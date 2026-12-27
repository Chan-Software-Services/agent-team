use std::collections::BTreeSet;
use std::ffi::OsString;
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};
use std::time::Duration;

use team_guard::lead::Moment;
use team_platform::{Platform, ProcessSpec, Stdio};

const GIT_LIMIT: Duration = Duration::from_secs(10);
const SCRATCH: &str = ".scratch";

pub(super) struct Tree<'a> {
    pub(super) platform: &'a dyn Platform,
    pub(super) worktree: &'a Path,
}

impl Tree<'_> {
    pub(super) fn files(&self) -> Result<BTreeSet<String>, String> {
        let listed = self.listed(&["-c", "-o", "--exclude-standard"])?;
        Ok(listed
            .split('\0')
            .map(|name| name.trim_end_matches('/'))
            .filter(|name| inside(name))
            .map(str::to_owned)
            .collect())
    }

    pub(super) fn existing_files(&self) -> Result<BTreeSet<String>, String> {
        let mut files = self.files()?;
        files.retain(|name| self.changed_at(name).is_some());
        Ok(files)
    }

    pub(super) fn changed(
        &self,
        before: &BTreeSet<String>,
        start: Moment,
    ) -> Result<BTreeSet<String>, String> {
        let after = self.files()?;
        Ok(before
            .union(&after)
            .filter(|name| {
                let known = before.contains(*name);
                self.changed_at(name)
                    .map_or(known, |changed| !known || changed >= start)
            })
            .filter_map(|name| self.worktree.join(name).to_str().map(str::to_owned))
            .collect())
    }

    pub(super) fn ignored_directories(&self, owner: u32) -> Result<Vec<PathBuf>, String> {
        let listed = self.listed(&["-o", "-i", "--exclude-standard", "--directory"])?;
        Ok(listed
            .split('\0')
            .filter_map(|name| name.strip_suffix('/'))
            .filter(|name| inside(name))
            .map(|name| self.worktree.join(name))
            .filter(|path| {
                self.own(path)
                    && std::fs::symlink_metadata(path)
                        .is_ok_and(|found| found.is_dir() && found.uid() == owner)
            })
            .collect())
    }

    pub(super) fn regular_file(&self, path: &Path) -> bool {
        path.starts_with(self.worktree)
            && self.own(path)
            && std::fs::symlink_metadata(path).is_ok_and(|found| found.is_file())
    }

    fn own(&self, path: &Path) -> bool {
        matches!(self.platform.real_path(path), Ok(Some(real)) if real == path)
    }

    fn changed_at(&self, name: &str) -> Option<Moment> {
        let found = std::fs::symlink_metadata(self.worktree.join(name)).ok()?;
        Some(changed_at(&found))
    }

    fn listed(&self, what: &[&str]) -> Result<String, String> {
        let mut args: Vec<OsString> = vec!["-C".into(), self.worktree.into()];
        args.extend(["-c", "core.fsmonitor=false", "ls-files", "-z"].map(OsString::from));
        args.extend(what.iter().map(OsString::from));
        let spec = ProcessSpec {
            args,
            environment: vec![
                ("GIT_NO_LAZY_FETCH".into(), "1".into()),
                ("GIT_OPTIONAL_LOCKS".into(), "0".into()),
            ],
            unset_environment: ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"]
                .map(OsString::from)
                .to_vec(),
            stdout: Stdio::Capture,
            ..ProcessSpec::new("git")
        };
        let ended = self
            .platform
            .spawn(&spec)
            .and_then(|child| self.platform.finish(child, Some(GIT_LIMIT)))
            .map_err(|error| format!("git ls-files did not run ({error})"))?;
        match ended.status {
            Some(status) if status.success() => Ok(ended.stdout),
            Some(status) => Err(format!("git ls-files failed ({status})")),
            None => Err(format!(
                "git ls-files did not end within {} seconds",
                GIT_LIMIT.as_secs()
            )),
        }
    }
}

pub(super) fn changed_at(found: &std::fs::Metadata) -> Moment {
    Moment {
        secs: found.ctime(),
        nanos: found.ctime_nsec(),
    }
}

fn inside(name: &str) -> bool {
    let path = Path::new(name);
    !name.is_empty()
        && !path.starts_with(SCRATCH)
        && path
            .components()
            .all(|part| matches!(part, Component::Normal(_)))
}
