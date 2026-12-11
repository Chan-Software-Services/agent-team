use std::env;
use std::path::{Path, PathBuf};

use team_model::error::{Error, Reason};
use team_vcs::vcs::Vcs;
use vcs_github::gh::{GitHub, Settings};
use vcs_github::git::SharedPlatform;

use crate::{Streams, json_line, say};

fn print(vcs: &impl Vcs, url: &str, streams: &mut Streams<'_>) -> Result<(), Error> {
    let pr = vcs.pr(url)?;
    say(streams.stdout, &json_line(&pr))
}

/// The GitHub adapter of the checkout at `code`, whose `bin/lib/worker-login` names its login.
pub fn github(code: &Path, platform: SharedPlatform) -> Result<GitHub, Error> {
    let home = env::var_os("HOME")
        .filter(|home| !home.is_empty())
        .map(PathBuf::from)
        .ok_or_else(|| Error::refused(Reason::HomeUnset))?;
    let worker_login = code.join("bin/lib/worker-login");
    GitHub::new(&Settings::new(&home, &worker_login), platform)
}

pub fn boxed(code: &Path, platform: SharedPlatform) -> Result<Box<dyn Vcs>, Error> {
    Ok(Box::new(github(code, platform)?))
}

pub fn pr(
    url: &str,
    code: &Path,
    platform: SharedPlatform,
    streams: &mut Streams<'_>,
) -> Result<(), Error> {
    print(&github(code, platform)?, url, streams)
}

#[cfg(test)]
mod tests {
    use super::*;
    use team_model::error::Class;
    use team_vcs::fake::{FakeVcs, ScriptedGithub};
    use team_vcs::types::{Login, LoginKind, Pr, PrState, RateLimit};

    fn fake() -> FakeVcs {
        FakeVcs::new(ScriptedGithub {
            prs: vec![Pr {
                url: "https://github.com/some-owner/a-repo/pull/7".to_owned(),
                number: 7,
                state: PrState::Merged,
                head_sha: "a".repeat(40),
                head_branch: "feat/a-branch".to_owned(),
                base_branch: "dev".to_owned(),
                repo: "some-owner/a-repo".to_owned(),
            }],
            reachable: true,
            rate_limit: RateLimit {
                limit: 5000,
                remaining: 5000,
                used: 0,
                reset: 0,
            },
            login: Login {
                name: "some-worker".to_owned(),
                kind: LoginKind::Worker,
            },
        })
    }

    fn printed(url: &str) -> (Result<(), Error>, String) {
        let (mut stdin, mut stdout, mut stderr) = (&b""[..], Vec::new(), Vec::new());
        let outcome = print(
            &fake(),
            url,
            &mut Streams {
                stdin: &mut stdin,
                stdout: &mut stdout,
                stderr: &mut stderr,
            },
        );
        assert!(stderr.is_empty());
        (outcome, String::from_utf8(stdout).expect("UTF-8"))
    }

    #[test]
    fn a_pr_prints_as_one_json_line() {
        let (outcome, stdout) = printed("https://github.com/some-owner/a-repo/pull/7");
        assert!(outcome.is_ok());
        assert_eq!(
            stdout,
            format!(
                "{{\"url\":\"https://github.com/some-owner/a-repo/pull/7\",\"number\":7,\"state\":\"merged\",\"head_sha\":\"{}\",\"head_branch\":\"feat/a-branch\",\"base_branch\":\"dev\",\"repo\":\"some-owner/a-repo\"}}\n",
                "a".repeat(40)
            )
        );
    }

    #[test]
    fn a_missing_pr_prints_nothing() {
        let (outcome, stdout) = printed("https://github.com/some-owner/a-repo/pull/8");
        let error = outcome.expect_err("no such PR");
        assert_eq!(
            (error.class, error.to_string(), stdout),
            (
                Class::Refused,
                "no PR https://github.com/some-owner/a-repo/pull/8 on GitHub".to_owned(),
                String::new()
            )
        );
    }
}
