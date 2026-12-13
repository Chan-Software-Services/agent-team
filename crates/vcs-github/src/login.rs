use std::ffi::OsString;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};

use team_model::error::{Error, FileAction, PlatformReason, VcsReason};
use team_platform::ProcessSpec;

const LOGIN_MAX: usize = 39;
const LOGIN_VARIABLES: [&str; 3] = ["GH_CONFIG_DIR", "GH_TOKEN", "GITHUB_TOKEN"];

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Identity {
    Worker { name: String, config_dir: PathBuf },
    Owner,
}

#[must_use]
pub fn worker_config_dir(home: &Path) -> PathBuf {
    home.join(".config/agent-team/gh-worker")
}

fn is_login(name: &str) -> bool {
    name.len() <= LOGIN_MAX
        && name
            .split('-')
            .all(|part| !part.is_empty() && part.chars().all(|one| one.is_ascii_alphanumeric()))
}

fn named_login(path: &Path, text: &str) -> Result<String, Error> {
    let lines: Vec<&str> = text
        .strip_suffix('\n')
        .unwrap_or(text)
        .split('\n')
        .collect();
    match lines[..] {
        [line] => line
            .strip_prefix("login=")
            .filter(|name| is_login(name))
            .map(str::to_owned)
            .ok_or_else(|| Error::from(VcsReason::InvalidWorkerLogin(path.to_path_buf()))),
        _ => Err(Error::from(VcsReason::InvalidWorkerLogin(
            path.to_path_buf(),
        ))),
    }
}

impl Identity {
    pub fn read(worker_login_file: &Path, home: &Path) -> Result<Self, Error> {
        let unreadable = |cause: std::io::Error| {
            Error::from(PlatformReason::PathUnavailable {
                action: FileAction::Read,
                path: worker_login_file.to_path_buf(),
                cause: cause.to_string(),
            })
        };
        let metadata = match fs::metadata(worker_login_file) {
            Ok(metadata) => metadata,
            Err(cause) if cause.kind() == ErrorKind::NotFound => return Ok(Self::Owner),
            Err(cause) => return Err(unreadable(cause)),
        };
        if !metadata.is_file() {
            return Err(Error::from(VcsReason::InvalidWorkerLogin(
                worker_login_file.to_path_buf(),
            )));
        }
        let text = fs::read_to_string(worker_login_file).map_err(unreadable)?;
        Ok(Self::Worker {
            name: named_login(worker_login_file, &text)?,
            config_dir: worker_config_dir(home),
        })
    }

    pub fn apply(&self, spec: &mut ProcessSpec) {
        spec.unset_environment
            .extend(LOGIN_VARIABLES.map(OsString::from));
        if let Self::Worker { config_dir, .. } = self {
            spec.environment.extend([
                ("GH_CONFIG_DIR".into(), config_dir.into()),
                ("GH_TOKEN".into(), OsString::new()),
                ("GITHUB_TOKEN".into(), OsString::new()),
            ]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_login_line_names_the_worker() {
        for (text, name) in [
            ("login=example-agents\n", "example-agents"),
            ("login=a1\n", "a1"),
            ("login=solo", "solo"),
        ] {
            assert_eq!(
                named_login(Path::new("/w"), text).ok().as_deref(),
                Some(name)
            );
        }
    }

    #[test]
    fn what_is_not_one_login_line_is_refused() {
        let too_long = format!("login={}\n", "a".repeat(LOGIN_MAX + 1));
        for text in [
            "",
            "\n",
            "login=\n",
            "login=-a\n",
            "login=a-\n",
            "login=a--b\n",
            "login=a_b\n",
            "login=a\nlogin=b\n",
            "name=a\n",
            too_long.as_str(),
        ] {
            assert_eq!(
                named_login(Path::new("/code/bin/lib/worker-login"), text)
                    .map_err(|error| (error.class, error.to_string())),
                Err((
                    team_model::error::Class::Refused,
                    "/code/bin/lib/worker-login is not one login=<a GitHub login> line".to_owned()
                )),
                "{text:?}"
            );
        }
    }

    #[test]
    fn the_longest_login_is_taken() {
        let name = "a".repeat(LOGIN_MAX);
        assert_eq!(
            named_login(Path::new("/w"), &format!("login={name}")).ok(),
            Some(name)
        );
    }
}
