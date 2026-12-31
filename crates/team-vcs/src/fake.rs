use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, PoisonError};

use team_model::canonical::RepoMoves;
use team_model::error::{Error, PlatformReason, VcsReason};

use crate::lineage::{self, Git, GitOutput};
use crate::types::{
    Capabilities, ChangedFile, Login, Pr, PrUrl, RateLimit, Record, RecordRead, RecordWrite,
};
use crate::vcs::Vcs;

pub const UNREACHABLE: &str = "the scripted GitHub is unreachable";
pub const STALE: &str = "[rejected] (fetch first)";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScriptedGithub {
    pub prs: Vec<Pr>,
    pub reachable: bool,
    pub rate_limit: RateLimit,
    pub login: Login,
    pub capabilities: Capabilities,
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
                Error::from(PlatformReason::SpawnFailed {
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

#[derive(Debug, Default)]
struct Records {
    tips: BTreeMap<(String, String), String>,
    commits: BTreeMap<String, BTreeMap<String, Vec<u8>>>,
    reject_next: Option<String>,
    login_refused: Option<String>,
}

impl Records {
    fn commit(&mut self, file: &str, bytes: &[u8]) -> String {
        let id = format!("{:040x}", self.commits.len() + 1);
        let files = BTreeMap::from([(file.to_owned(), bytes.to_vec())]);
        self.commits.insert(id.clone(), files);
        id
    }
}

#[derive(Debug)]
pub struct FakeVcs {
    github: Mutex<ScriptedGithub>,
    records: Mutex<Records>,
}

impl FakeVcs {
    #[must_use]
    pub fn new(github: ScriptedGithub) -> Self {
        Self {
            github: Mutex::new(github),
            records: Mutex::default(),
        }
    }

    pub fn set_login_refused(&self, reason: Option<&str>) {
        self.kept(|records| records.login_refused = reason.map(str::to_owned));
    }

    pub fn reject_next_write(&self, reason: &str) {
        self.kept(|records| records.reject_next = Some(reason.to_owned()));
    }

    fn kept<T>(&self, action: impl FnOnce(&mut Records) -> T) -> T {
        action(&mut self.records.lock().unwrap_or_else(PoisonError::into_inner))
    }

    fn remote_reachable(&self) -> bool {
        self.scripted(|github| github.reachable)
    }

    pub fn set_reachable(&self, reachable: bool) {
        self.scripted(|github| github.reachable = reachable);
    }

    pub fn set_capabilities(&self, capabilities: Capabilities) {
        self.scripted(|github| github.capabilities = capabilities);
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
                Err(Error::from(VcsReason::CommandFailed {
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
                .ok_or_else(|| Error::from(VcsReason::NoPr(wanted.url())))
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

    fn read_record(
        &self,
        _repo: &Path,
        remote: &str,
        ref_name: &str,
        file: &str,
    ) -> Result<RecordRead, Error> {
        if !self.remote_reachable() {
            return Ok(RecordRead::Unreachable(UNREACHABLE.to_owned()));
        }
        self.kept(|records| {
            if let Some(reason) = &records.login_refused {
                return Ok(RecordRead::LoginRefused(reason.clone()));
            }
            let Some(tip) = records.tips.get(&(remote.to_owned(), ref_name.to_owned())) else {
                return Ok(RecordRead::Absent);
            };
            let bytes = records
                .commits
                .get(tip)
                .and_then(|files| files.get(file))
                .cloned()
                .ok_or_else(|| missing(tip, file))?;
            Ok(RecordRead::Found {
                tip: tip.clone(),
                bytes,
            })
        })
    }

    fn write_record(
        &self,
        _repo: &Path,
        remote: &str,
        ref_name: &str,
        record: Record<'_>,
    ) -> Result<RecordWrite, Error> {
        if !self.remote_reachable() {
            return Ok(RecordWrite::Unreachable(UNREACHABLE.to_owned()));
        }
        self.kept(|records| {
            if let Some(reason) = &records.login_refused {
                return Ok(RecordWrite::LoginRefused(reason.clone()));
            }
            if let Some(reason) = records.reject_next.take() {
                return Ok(RecordWrite::Rejected(reason));
            }
            let key = (remote.to_owned(), ref_name.to_owned());
            if records.tips.get(&key).map(String::as_str) != record.parent {
                return Ok(RecordWrite::Rejected(STALE.to_owned()));
            }
            let tip = records.commit(record.file, record.bytes);
            records.tips.insert(key, tip.clone());
            Ok(RecordWrite::Written(tip))
        })
    }

    fn file_at(&self, _repo: &Path, commit: &str, path: &str) -> Result<Vec<u8>, Error> {
        self.kept(|records| {
            records
                .commits
                .get(commit)
                .and_then(|files| files.get(path))
                .cloned()
                .ok_or_else(|| missing(commit, path))
        })
    }

    fn capabilities(&self) -> Result<Capabilities, Error> {
        self.scripted(|github| Ok(github.capabilities.clone()))
    }

    fn origin(&self, dir: &Path) -> Result<Option<String>, Error> {
        lineage::origin(&PlainGit, dir, RepoMoves::embedded())
    }

    fn main_worktree(&self, dir: &Path) -> Result<Option<PathBuf>, Error> {
        lineage::main_worktree(&PlainGit, dir)
    }

    fn files(&self, dir: &Path) -> Result<Vec<String>, Error> {
        lineage::files(&PlainGit, dir)
    }

    fn changed_files(
        &self,
        repo: &Path,
        before: &str,
        after: &str,
        under: &str,
    ) -> Result<Vec<ChangedFile>, Error> {
        lineage::changed_files(&PlainGit, repo, before, after, under)
    }
}

fn missing(commit: &str, path: &str) -> Error {
    Error::from(VcsReason::GitFailed {
        command: format!("git cat-file blob {commit}:{path}"),
        cause: format!("the fake holds no '{path}' at {commit}"),
    })
}
