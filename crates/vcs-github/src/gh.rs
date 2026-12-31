use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Deserialize;
use serde::de::DeserializeOwned;
use team_model::canonical::RepoMoves;
use team_model::error::{Error, VcsReason};
use team_platform::ProcessSpec;
use team_vcs::lineage;
use team_vcs::types::{
    Capabilities, ChangedFile, Login, LoginKind, Pr, PrState, PrUrl, RateLimit, Record, RecordRead,
    RecordWrite,
};
use team_vcs::vcs::Vcs;

use crate::git::{BoundedGit, SharedPlatform, bounded};
use crate::login::Identity;
use crate::record;
use crate::reviewer;

pub const LIMIT: Duration = Duration::from_secs(20);
pub const RECORD_LIMIT: Duration = Duration::from_secs(60);
const NOT_FOUND: &str = "(HTTP 404)";

#[derive(Debug, Clone)]
pub struct Settings {
    pub gh: PathBuf,
    pub git: PathBuf,
    pub home: PathBuf,
    pub worker_login_file: PathBuf,
    pub reviewer_app_file: PathBuf,
    pub reviewer_app_repos_file: PathBuf,
    pub limit: Duration,
    pub record_limit: Duration,
}

impl Settings {
    #[must_use]
    pub fn new(home: &Path, code: &Path) -> Self {
        let lib = code.join("bin/lib");
        Self {
            gh: PathBuf::from("gh"),
            git: PathBuf::from("git"),
            home: home.to_path_buf(),
            worker_login_file: lib.join("worker-login"),
            reviewer_app_file: lib.join("review-app"),
            reviewer_app_repos_file: lib.join("review-app-repos"),
            limit: LIMIT,
            record_limit: RECORD_LIMIT,
        }
    }
}

#[derive(Debug, Clone)]
pub struct GitHub {
    gh: PathBuf,
    git: BoundedGit,
    record_limit: Duration,
    reviewer_app_file: PathBuf,
    reviewer_app_repos_file: PathBuf,
}

#[derive(Deserialize)]
struct Branch {
    sha: String,
    #[serde(rename = "ref")]
    name: String,
}

#[derive(Deserialize)]
struct Repository {
    full_name: String,
}

#[derive(Deserialize)]
struct Base {
    #[serde(rename = "ref")]
    name: String,
    repo: Repository,
}

#[derive(Deserialize)]
struct PullAnswer {
    html_url: String,
    number: u64,
    state: String,
    merged_at: Option<String>,
    head: Branch,
    base: Base,
}

#[derive(Deserialize)]
struct RateAnswer {
    resources: Resources,
}

#[derive(Deserialize)]
struct Resources {
    core: RateLimit,
}

#[derive(Deserialize)]
struct UserAnswer {
    login: String,
}

fn pr_state(command: &str, state: &str, merged_at: Option<&str>) -> Result<PrState, Error> {
    match (state, merged_at) {
        ("open", _) => Ok(PrState::Open),
        ("closed", Some(_)) => Ok(PrState::Merged),
        ("closed", None) => Ok(PrState::Closed),
        _ => Err(Error::from(VcsReason::UnreadableAnswer {
            command: command.to_owned(),
            cause: format!("a PR's state is open or closed, not '{state}'"),
        })),
    }
}

impl GitHub {
    pub fn new(settings: &Settings, platform: SharedPlatform) -> Result<Self, Error> {
        let identity = Identity::read(&settings.worker_login_file, &settings.home)?;
        Ok(Self {
            gh: settings.gh.clone(),
            git: BoundedGit {
                git: settings.git.clone(),
                identity,
                limit: settings.limit,
                platform,
            },
            record_limit: settings.record_limit,
            reviewer_app_file: settings.reviewer_app_file.clone(),
            reviewer_app_repos_file: settings.reviewer_app_repos_file.clone(),
        })
    }

    fn api<T: DeserializeOwned>(&self, endpoint: &str, missing: Option<&str>) -> Result<T, Error> {
        let command_text = format!("gh api {endpoint}");
        let mut spec = ProcessSpec::new(&self.gh).args(["api", endpoint]);
        self.git.identity.apply(&mut spec);
        let output = bounded(
            self.git.platform.as_ref(),
            spec,
            &command_text,
            self.git.limit,
        )?;
        match (output.code, missing) {
            (Some(0), _) => serde_json::from_str(&output.stdout).map_err(|cause| {
                Error::from(VcsReason::UnreadableAnswer {
                    command: command_text,
                    cause: cause.to_string(),
                })
            }),
            (Some(_), Some(url)) if output.stderr.contains(NOT_FOUND) => {
                Err(Error::from(VcsReason::NoPr(url.to_owned())))
            }
            _ => Err(Error::from(VcsReason::CommandFailed {
                cause: lineage::cause_of(&output),
                command: command_text,
            })),
        }
    }
}

impl Vcs for GitHub {
    fn pr(&self, url: &str) -> Result<Pr, Error> {
        let wanted = PrUrl::parse(url)?;
        let endpoint = format!("repos/{}/pulls/{}", wanted.repo, wanted.number);
        let answer: PullAnswer = self.api(&endpoint, Some(&wanted.url()))?;
        let moves = RepoMoves::embedded();
        Ok(Pr {
            url: moves.canonical_url(&answer.html_url),
            number: answer.number,
            state: pr_state(
                &format!("gh api {endpoint}"),
                &answer.state,
                answer.merged_at.as_deref(),
            )?,
            head_sha: answer.head.sha,
            head_branch: answer.head.name,
            base_branch: answer.base.name,
            repo: moves.canonical_repo(&answer.base.repo.full_name),
        })
    }

    fn is_ancestor(
        &self,
        repo_dir: &Path,
        ancestor: &str,
        descendant: &str,
    ) -> Result<bool, Error> {
        lineage::is_ancestor(&self.git, repo_dir, ancestor, descendant)
    }

    fn adds_only_clean_merges(
        &self,
        repo_dir: &Path,
        from: &str,
        to: &str,
        base: &str,
    ) -> Result<bool, Error> {
        lineage::adds_only_clean_merges(&self.git, repo_dir, from, to, base)
    }

    fn rate_limit(&self) -> Result<RateLimit, Error> {
        self.api::<RateAnswer>("rate_limit", None)
            .map(|answer| answer.resources.core)
    }

    fn login(&self) -> Result<Login, Error> {
        match &self.git.identity {
            Identity::Worker { name, .. } => Ok(Login {
                name: name.clone(),
                kind: LoginKind::Worker,
            }),
            Identity::Owner => self.api::<UserAnswer>("user", None).map(|answer| Login {
                name: answer.login,
                kind: LoginKind::Owner,
            }),
        }
    }

    fn read_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        file: &str,
    ) -> Result<RecordRead, Error> {
        record::read(&self.git, self.record_limit, repo, remote, ref_name, file)
    }

    fn write_record(
        &self,
        repo: &Path,
        remote: &str,
        ref_name: &str,
        record: Record<'_>,
    ) -> Result<RecordWrite, Error> {
        record::write(&self.git, self.record_limit, repo, remote, ref_name, record)
    }

    fn file_at(&self, repo: &Path, commit: &str, path: &str) -> Result<Vec<u8>, Error> {
        record::file_at(&self.git, self.record_limit, repo, commit, path)
    }

    fn capabilities(&self) -> Result<Capabilities, Error> {
        reviewer::capabilities(
            self.git.platform.as_ref(),
            &self.reviewer_app_file,
            &self.reviewer_app_repos_file,
        )
    }

    fn origin(&self, dir: &Path) -> Result<Option<String>, Error> {
        lineage::origin(&self.git, dir, RepoMoves::embedded())
    }

    fn main_worktree(&self, dir: &Path) -> Result<Option<PathBuf>, Error> {
        lineage::main_worktree(&self.git, dir)
    }

    fn files(&self, dir: &Path) -> Result<Vec<String>, Error> {
        lineage::files(&self.git, dir)
    }

    fn changed_files(
        &self,
        repo: &Path,
        before: &str,
        after: &str,
        under: &str,
    ) -> Result<Vec<ChangedFile>, Error> {
        lineage::changed_files(&self.git, repo, before, after, under)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::Class;

    #[test]
    fn a_closed_pr_with_a_merge_time_is_merged() {
        assert_eq!(
            [
                pr_state("c", "open", None).ok(),
                pr_state("c", "closed", None).ok(),
                pr_state("c", "closed", Some("2026-12-03T00:00:00Z")).ok(),
            ],
            [
                Some(PrState::Open),
                Some(PrState::Closed),
                Some(PrState::Merged)
            ]
        );
    }

    #[test]
    fn an_unknown_state_is_unreadable() {
        let error = pr_state("gh api repos/o/r/pulls/1", "draft", None).expect_err("unknown");
        assert_eq!(
            (error.class, error.to_string()),
            (
                Class::Unavailable,
                "gh api repos/o/r/pulls/1 answered what cannot be read: a PR's state is open or closed, not 'draft'".to_owned()
            )
        );
    }
}
