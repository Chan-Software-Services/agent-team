use serde::{Deserialize, Serialize};
use team_model::canonical::RepoMoves;
use team_model::error::{Error, VcsReason};

const GITHUB: &str = "https://github.com/";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PrState {
    Open,
    Closed,
    Merged,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Pr {
    pub url: String,
    pub number: u64,
    pub state: PrState,
    pub head_sha: String,
    pub head_branch: String,
    pub base_branch: String,
    pub repo: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Change {
    Added,
    Removed,
    Changed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChangedFile {
    pub path: String,
    pub change: Change,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct RateLimit {
    pub limit: u64,
    pub remaining: u64,
    pub used: u64,
    pub reset: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LoginKind {
    Worker,
    Owner,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Login {
    pub name: String,
    pub kind: LoginKind,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReviewerApp {
    pub id: u64,
    pub name: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Capabilities {
    pub reviewer_app: Option<ReviewerApp>,
    pub reviewer_app_repos: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecordRead {
    Unreachable(String),
    LoginRefused(String),
    NoRemote,
    Absent,
    Found { tip: String, bytes: Vec<u8> },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecordWrite {
    Written(String),
    Rejected(String),
    Unreachable(String),
    LoginRefused(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Record<'a> {
    pub file: &'a str,
    pub bytes: &'a [u8],
    pub parent: Option<&'a str>,
    pub message: &'a str,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrUrl {
    pub repo: String,
    pub number: u64,
}

impl PrUrl {
    pub fn parse(url: &str) -> Result<PrUrl, Error> {
        let refused = || Error::from(VcsReason::NotAPrUrl(url.to_owned()));
        let canonical = RepoMoves::embedded().canonical_url(url);
        let path = canonical.strip_prefix(GITHUB).ok_or_else(refused)?;
        let [owner, name, "pull", number] = path.split('/').collect::<Vec<_>>()[..] else {
            return Err(refused());
        };
        let owner_ok = !owner.is_empty()
            && owner
                .chars()
                .all(|one| one.is_ascii_alphanumeric() || one == '-');
        let name_ok = !name.is_empty()
            && !matches!(name, "." | "..")
            && name
                .chars()
                .all(|one| one.is_ascii_alphanumeric() || matches!(one, '.' | '_' | '-'));
        let digits_ok = !number.is_empty()
            && !number.starts_with('0')
            && number.chars().all(|one| one.is_ascii_digit());
        if !(owner_ok && name_ok && digits_ok) {
            return Err(refused());
        }
        let number = number.parse().map_err(|_| refused())?;
        Ok(PrUrl {
            repo: format!("{owner}/{name}"),
            number,
        })
    }

    #[must_use]
    pub fn url(&self) -> String {
        format!("{GITHUB}{}/pull/{}", self.repo, self.number)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::Class;

    #[test]
    fn a_pr_url_parses_to_its_repo_and_number() {
        assert_eq!(
            PrUrl::parse("https://github.com/some-owner/a.repo_name-2/pull/17").ok(),
            Some(PrUrl {
                repo: "some-owner/a.repo_name-2".to_owned(),
                number: 17,
            })
        );
    }

    #[test]
    fn a_moved_repository_parses_under_its_canonical_name() {
        let moves = RepoMoves::embedded();
        let moved = moves.moves.first().expect("the embedded moves name one");
        let parsed = PrUrl::parse(&format!("{GITHUB}{}/pull/3", moved.from)).expect("parses");
        assert_eq!(
            (parsed.repo.clone(), parsed.url()),
            (
                moves.canonical_repo(&moved.from),
                format!("{GITHUB}{}/pull/3", moves.canonical_repo(&moved.from))
            )
        );
    }

    #[test]
    fn what_is_not_a_pr_url_is_refused_with_its_form() {
        for url in [
            "https://github.com/o/r/issues/1",
            "https://github.com/o/r/pull/",
            "https://github.com/o/r/pull/01",
            "https://github.com/o/r/pull/1/files",
            "https://github.com/o/r/pull/x",
            "https://github.com/o/../pull/1",
            "https://github.com/o_x/r/pull/1",
            "https://gitlab.com/o/r/pull/1",
            &format!("https://github.com/o/r/pull/{}", "9".repeat(23)),
            "o/r#1",
        ] {
            let error = PrUrl::parse(url).expect_err(url);
            assert_eq!(
                (error.class, error.to_string()),
                (
                    Class::Refused,
                    format!(
                        "'{url}' is not a PR's URL, which looks like https://github.com/<owner>/<name>/pull/<number>"
                    )
                )
            );
        }
    }
}
