use std::path::{Path, PathBuf};

use team_model::canonical::RepoMoves;
use team_model::error::{Error, VcsReason};

use crate::types::{Change, ChangedFile};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GitOutput {
    pub code: Option<i32>,
    pub stdout: String,
    pub stderr: String,
}

pub trait Git {
    fn git(&self, repo_dir: &Path, arguments: &[&str]) -> Result<GitOutput, Error>;
}

#[must_use]
pub fn command_text(repo_dir: &Path, arguments: &[&str]) -> String {
    format!("git -C {} {}", repo_dir.display(), arguments.join(" "))
}

#[must_use]
pub fn cause_of(output: &GitOutput) -> String {
    output
        .stderr
        .lines()
        .find(|line| !line.trim().is_empty())
        .map_or_else(
            || {
                output.code.map_or_else(
                    || "killed by a signal".to_owned(),
                    |code| format!("exit {code}"),
                )
            },
            str::to_owned,
        )
}

fn failed(repo_dir: &Path, arguments: &[&str], output: &GitOutput) -> Error {
    Error::from(VcsReason::GitFailed {
        command: command_text(repo_dir, arguments),
        cause: cause_of(output),
    })
}

fn succeeded(git: &impl Git, repo_dir: &Path, arguments: &[&str]) -> Result<String, Error> {
    let output = git.git(repo_dir, arguments)?;
    if output.code == Some(0) {
        Ok(output.stdout)
    } else {
        Err(failed(repo_dir, arguments, &output))
    }
}

pub fn is_ancestor(
    git: &impl Git,
    repo_dir: &Path,
    ancestor: &str,
    descendant: &str,
) -> Result<bool, Error> {
    let arguments = [
        "merge-base",
        "--is-ancestor",
        "--end-of-options",
        ancestor,
        descendant,
    ];
    let output = git.git(repo_dir, &arguments)?;
    match output.code {
        Some(0) => Ok(true),
        Some(1) => Ok(false),
        _ => Err(failed(repo_dir, &arguments, &output)),
    }
}

fn is_object_id(text: &str) -> bool {
    matches!(text.len(), 40 | 64) && text.chars().all(|one| one.is_ascii_hexdigit())
}

fn merges_cleanly(
    git: &impl Git,
    repo_dir: &Path,
    commit: &str,
    first: &str,
    second: &str,
) -> Result<bool, Error> {
    let arguments = [
        "merge-tree",
        "--write-tree",
        "--name-only",
        "--no-messages",
        "--end-of-options",
        first,
        second,
    ];
    let output = git.git(repo_dir, &arguments)?;
    let tree = output.stdout.lines().next().unwrap_or_default();
    match output.code {
        Some(0) if is_object_id(tree) => {
            let own = succeeded(
                git,
                repo_dir,
                &[
                    "rev-parse",
                    "--verify",
                    "--end-of-options",
                    &format!("{commit}^{{tree}}"),
                ],
            )?;
            Ok(own.trim() == tree)
        }
        Some(1) if is_object_id(tree) => Ok(false),
        _ => Err(failed(repo_dir, &arguments, &output)),
    }
}

pub fn adds_only_clean_merges(
    git: &impl Git,
    repo_dir: &Path,
    from: &str,
    to: &str,
    base: &str,
) -> Result<bool, Error> {
    if !is_ancestor(git, repo_dir, from, to)? {
        return Ok(false);
    }
    let added = succeeded(
        git,
        repo_dir,
        &[
            "rev-list",
            "--reverse",
            "--end-of-options",
            to,
            &format!("^{from}"),
            &format!("^{base}"),
        ],
    )?;
    for commit in added.lines().filter(|line| !line.is_empty()) {
        let parents = succeeded(
            git,
            repo_dir,
            &[
                "rev-list",
                "--parents",
                "-n",
                "1",
                "--end-of-options",
                commit,
            ],
        )?;
        let [_, first, second] = parents.split_whitespace().collect::<Vec<_>>()[..] else {
            return Ok(false);
        };
        if !is_ancestor(git, repo_dir, second, base)?
            || !merges_cleanly(git, repo_dir, commit, first, second)?
        {
            return Ok(false);
        }
    }
    Ok(true)
}

pub fn origin(git: &impl Git, dir: &Path, moves: &RepoMoves) -> Result<Option<String>, Error> {
    let output = git.git(dir, &["remote", "get-url", "origin"])?;
    if output.code != Some(0) {
        return Ok(None);
    }
    let url = output.stdout.trim_end_matches(['\n', '\r']);
    let url = url.strip_suffix('/').unwrap_or(url);
    let url = url.strip_suffix(".git").unwrap_or(url);
    Ok(repo_of(url).map(|repo| moves.canonical_repo(&repo)))
}

fn repo_of(url: &str) -> Option<String> {
    let (head, name) = url.rsplit_once('/')?;
    if name.contains(':') {
        return None;
    }
    let (_, owner) = head.rsplit_once([':', '/'])?;
    (!owner.is_empty() && !name.is_empty()).then(|| format!("{owner}/{name}"))
}

pub fn main_worktree(git: &impl Git, dir: &Path) -> Result<Option<PathBuf>, Error> {
    let output = git.git(
        dir,
        &["rev-parse", "--path-format=absolute", "--git-common-dir"],
    )?;
    if output.code != Some(0) {
        return Ok(None);
    }
    let common = PathBuf::from(output.stdout.trim_end_matches(['\n', '\r']));
    if common.file_name().is_some_and(|name| name == ".git") {
        Ok(common.parent().map(Path::to_path_buf))
    } else {
        Ok(None)
    }
}

pub fn files(git: &impl Git, dir: &Path) -> Result<Vec<String>, Error> {
    let arguments = [
        "ls-files",
        "-z",
        "--cached",
        "--others",
        "--exclude-standard",
    ];
    let listed = succeeded(git, dir, &arguments)?;
    let mut paths: Vec<String> = listed
        .split('\0')
        .filter(|path| !path.is_empty())
        .map(str::to_owned)
        .collect();
    paths.sort();
    paths.dedup();
    Ok(paths)
}

fn change_of(status: &str) -> Option<Change> {
    match status {
        "A" => Some(Change::Added),
        "D" => Some(Change::Removed),
        "M" | "T" => Some(Change::Changed),
        _ => None,
    }
}

pub fn changed_files(
    git: &impl Git,
    repo_dir: &Path,
    before: &str,
    after: &str,
    under: &str,
) -> Result<Vec<ChangedFile>, Error> {
    let arguments = [
        "--literal-pathspecs",
        "diff",
        "--no-ext-diff",
        "--no-renames",
        "--name-status",
        "-z",
        "--end-of-options",
        before,
        after,
        "--",
        under,
    ];
    let listed = succeeded(git, repo_dir, &arguments)?;
    let mut fields = listed.split_terminator('\0');
    let mut changed = Vec::new();
    while let Some(status) = fields.next() {
        let (Some(change), Some(path)) = (change_of(status), fields.next()) else {
            return Err(Error::from(VcsReason::GitFailed {
                command: command_text(repo_dir, &arguments),
                cause: format!("its list does not read at the status '{status}'"),
            }));
        };
        changed.push(ChangedFile {
            path: path.to_owned(),
            change,
        });
    }
    changed.sort_by(|one, other| one.path.cmp(&other.path));
    Ok(changed)
}

#[cfg(test)]
mod tests {
    use super::{Git, GitOutput, changed_files, repo_of};
    use std::path::Path;
    use team_model::error::{Class, Error};

    struct Lists(&'static str);

    impl Git for Lists {
        fn git(&self, _repo_dir: &Path, _arguments: &[&str]) -> Result<GitOutput, Error> {
            Ok(GitOutput {
                code: Some(0),
                stdout: self.0.to_owned(),
                stderr: String::new(),
            })
        }
    }

    #[test]
    fn a_list_of_changed_files_that_does_not_read_is_refused() {
        for listed in ["X\0kept/a.png\0", "M\0kept/a.png\0A\0"] {
            let error = changed_files(&Lists(listed), Path::new("/repo"), "one", "two", "kept")
                .expect_err(listed);
            assert_eq!(error.class, Class::Refused, "{error}");
        }
    }

    #[test]
    fn a_remote_url_names_its_last_owner_and_name() {
        for (url, repo) in [
            (
                "https://github.com/some-owner/a-repo",
                Some("some-owner/a-repo"),
            ),
            (
                "git@github.com:some-owner/a.repo",
                Some("some-owner/a.repo"),
            ),
            (
                "ssh://git@github.com/some-owner/a-repo",
                Some("some-owner/a-repo"),
            ),
            ("/srv/git/some-owner/a-repo", Some("some-owner/a-repo")),
            ("some-owner:a-repo", None),
            ("some-owner/a-repo", None),
            ("https://github.com/a-repo", Some("github.com/a-repo")),
            ("https://github.com//a-repo", None),
            ("", None),
        ] {
            assert_eq!(repo_of(url).as_deref(), repo, "{url}");
        }
    }
}
