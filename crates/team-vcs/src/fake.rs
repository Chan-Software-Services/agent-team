use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, PoisonError};

use team_model::error::{Error, Reason};

use crate::lineage::{self, Git, GitOutput};
use crate::types::{Login, Pr, PrUrl, RateLimit};
use crate::vcs::Vcs;

pub const UNREACHABLE: &str = "the scripted GitHub is unreachable";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScriptedGithub {
    pub prs: Vec<Pr>,
    pub reachable: bool,
    pub rate_limit: RateLimit,
    pub login: Login,
}

#[derive(Debug, Clone, Copy, Default)]
pub struct PlainGit;

impl Git for PlainGit {
    fn git(&self, repo_dir: &Path, arguments: &[&str]) -> Result<GitOutput, Error> {
        let output = Command::new("git")
            .arg("-C")
            .arg(repo_dir)
            .args(arguments)
            .stdin(Stdio::null())
            .output()
            .map_err(|cause| {
                Error::unavailable(Reason::SpawnFailed {
                    program: PathBuf::from("git"),
                    cause: cause.to_string(),
                })
            })?;
        Ok(GitOutput {
            code: output.status.code(),
            stdout: String::from_utf8_lossy(&output.stdout).into_owned(),
            stderr: String::from_utf8_lossy(&output.stderr).into_owned(),
        })
    }
}

#[derive(Debug)]
pub struct FakeVcs {
    github: Mutex<ScriptedGithub>,
}

impl FakeVcs {
    #[must_use]
    pub fn new(github: ScriptedGithub) -> Self {
        Self {
            github: Mutex::new(github),
        }
    }

    pub fn set_reachable(&self, reachable: bool) {
        self.scripted(|github| github.reachable = reachable);
    }

    pub fn set_pr(&self, pr: Pr) {
        self.scripted(|github| {
            github.prs.retain(|held| held.url != pr.url);
            github.prs.push(pr);
        });
    }

    fn scripted<T>(&self, action: impl FnOnce(&mut ScriptedGithub) -> T) -> T {
        action(&mut self.github.lock().unwrap_or_else(PoisonError::into_inner))
    }

    fn reached<T>(
        &self,
        endpoint: &str,
        answer: impl FnOnce(&ScriptedGithub) -> Result<T, Error>,
    ) -> Result<T, Error> {
        self.scripted(|github| {
            if github.reachable {
                answer(github)
            } else {
                Err(Error::unavailable(Reason::CommandFailed {
                    command: format!("gh api {endpoint}"),
                    cause: UNREACHABLE.to_owned(),
                }))
            }
        })
    }
}

impl Vcs for FakeVcs {
    fn pr(&self, url: &str) -> Result<Pr, Error> {
        let wanted = PrUrl::parse(url)?;
        let endpoint = format!("repos/{}/pulls/{}", wanted.repo, wanted.number);
        self.reached(&endpoint, |github| {
            github
                .prs
                .iter()
                .find(|pr| pr.url == wanted.url())
                .cloned()
                .ok_or_else(|| Error::refused(Reason::NoPr(wanted.url())))
        })
    }

    fn is_ancestor(
        &self,
        repo_dir: &Path,
        ancestor: &str,
        descendant: &str,
    ) -> Result<bool, Error> {
        lineage::is_ancestor(&PlainGit, repo_dir, ancestor, descendant)
    }

    fn adds_only_clean_merges(
        &self,
        repo_dir: &Path,
        from: &str,
        to: &str,
        base: &str,
    ) -> Result<bool, Error> {
        lineage::adds_only_clean_merges(&PlainGit, repo_dir, from, to, base)
    }

    fn rate_limit(&self) -> Result<RateLimit, Error> {
        self.reached("rate_limit", |github| Ok(github.rate_limit))
    }

    fn login(&self) -> Result<Login, Error> {
        self.scripted(|github| Ok(github.login.clone()))
    }
}
