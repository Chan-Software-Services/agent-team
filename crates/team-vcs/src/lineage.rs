use std::path::Path;

use team_model::error::{Error, Reason};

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
    Error::refused(Reason::CommandFailed {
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
